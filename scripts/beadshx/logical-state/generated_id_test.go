package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/binary"
	"fmt"
	"slices"
	"strconv"
	"strings"
	"testing"

	"github.com/steveyegge/beads/internal/storage/depid"
	"github.com/steveyegge/beads/internal/storage/issueops"
	"github.com/steveyegge/beads/internal/storage/rowid"
	"github.com/steveyegge/beads/internal/types"
)

// seedTime is a creation time before the run window of window().
const seedTime = "2026-08-20 10:00:00"

// upstreamShard is the shard of an ID in the issue-create and
// dependency-coordination keys (issueops.issueCreateCoordinationKey and
// dependencyCoordinationShard): the first 12 bits of its SHA-256.
func upstreamShard(id string) string {
	sum := sha256.Sum256([]byte(id))
	return fmt.Sprintf("%03x", uint16(sum[0])<<4|uint16(sum[1])>>4)
}

// randomValue stands for a random number that upstream stores, such as a row
// lock or a coordination value: another seed gives another value.
func randomValue(seed string) *string {
	sum := sha256.Sum256([]byte(seed))
	return text(strconv.FormatInt(int64(binary.BigEndian.Uint64(sum[:8])), 10))
}

func addRow(state *State, name string, cells ...*string) {
	target := table(state, name)
	if len(cells) != len(target.Columns) {
		panic(fmt.Sprintf("table %s takes %d cells, got %d", name, len(target.Columns), len(cells)))
	}
	target.Rows = append(target.Rows, cells)
}

// setMetadata writes a local_metadata value as REPLACE INTO does.
func setMetadata(state *State, key string, value *string) {
	metadata := table(state, "local_metadata")
	for _, row := range metadata.Rows {
		if *row[0] == key {
			row[1] = value
			return
		}
	}
	metadata.Rows = append(metadata.Rows, []*string{text(key), value})
}

// commit adds a commit on top of main, with a hash that depends on its
// parent, message and time, as a Dolt hash does.
func commit(state *State, message, at string) {
	revision := &state.Revision
	parents := []string{}
	if len(revision.Branches) > 0 {
		parents = []string{revision.Branches[0].Head}
	}
	sum := sha256.Sum256([]byte(strings.Join(parents, ",") + "|" + message + "|" + at))
	hash := fmt.Sprintf("%x", sum[:16])
	revision.Commits = append(revision.Commits, Commit{
		Hash: hash, Parents: parents, Committer: "beads", Email: "beads@local", Date: at, Message: message,
		Tables: []TableChange{},
	})
	revision.Branches = []Branch{{Name: "main", Head: hash}}
}

// derivedEvent builds an events row whose id is upstream's content-derived id.
func derivedEvent(issue, eventType, newValue, at string) []*string {
	value := sql.NullString{String: newValue, Valid: newValue != ""}
	digest := rowid.Digest([]sql.NullString{
		{String: issue, Valid: true}, {String: eventType, Valid: true}, {String: "fixture", Valid: true},
		{}, value, {}, {String: at, Valid: true},
	})
	var newCell *string
	if value.Valid {
		newCell = text(newValue)
	}
	return []*string{text(issue), text(eventType), text("fixture"), nil, newCell, nil, text(at), text(rowid.New("events", 0, digest))}
}

// derivedComment builds a comments row whose id is upstream's content-derived id.
func derivedComment(issue, body, at string) []*string {
	digest := rowid.Digest([]sql.NullString{
		{String: issue, Valid: true}, {String: "fixture", Valid: true}, {String: body, Valid: true}, {String: at, Valid: true},
	})
	return []*string{text(issue), text("fixture"), text(body), text(at), text(rowid.New("comments", 0, digest))}
}

// seedState is the state before a run: two issues that upstream created
// before the run window, with the rows and commits that a create writes.
func seedState() State {
	state := State{Format: stateFormat, Database: "test", Revision: Revision{ActiveBranch: "main", WorkingSet: WorkingSet{Changes: []StatusChange{}}}}
	define := func(name string, primaryKey []string, columns ...string) {
		defined := Table{Name: name, Create: "CREATE TABLE `" + name + "` (...)", PrimaryKey: primaryKey}
		for _, column := range columns {
			defined.Columns = append(defined.Columns, Column{Name: column, Type: "VARCHAR"})
		}
		state.Tables = append(state.Tables, defined)
	}
	define("child_counters", []string{"parent_id"}, "parent_id", "last_child")
	define("comments", []string{"id"}, "issue_id", "author", "text", "created_at", "id")
	define("config", []string{"key"}, "key", "value")
	define("dependencies", []string{"id"}, "id", "issue_id", "type", "created_at", "depends_on_issue_id", "depends_on_wisp_id", "depends_on_external")
	define("events", []string{"id"}, "issue_id", "event_type", "actor", "old_value", "new_value", "comment", "created_at", "id")
	define("issues", []string{"id"}, "id", "title", "description", "created_by", "created_at", "updated_at", "row_lock")
	define("labels", []string{"issue_id", "label"}, "issue_id", "label")
	define("local_metadata", []string{"key"}, "key", "value")
	define("provenance_events", []string{"id"}, "id", "issue_id", "kind", "ref", "source", "occurred_at")
	define("wisps", []string{"id"}, "id", "title", "description", "created_by", "created_at", "updated_at", "row_lock")
	addRow(&state, "config", text("issue_prefix"), text("test"))
	addRow(&state, "local_metadata", text("bd_version"), text("1.2.1"))
	commit(&state, "bd init", seedTime)
	addIssue(&state, "issues", "test-aaa", "First issue", seedTime)
	addIssue(&state, "issues", "test-bbb", "Second issue", seedTime)
	return state
}

// addIssue writes what an upstream create of one issue or wisp writes: the
// row with a fresh row lock, the created event, the issue-create
// coordination key of its shard, and a commit.
func addIssue(state *State, tableName, id, title, at string) {
	addRow(state, tableName, text(id), text(title), text(""), text("fixture"), text(at), text(at), randomValue(id+at))
	if tableName == "issues" {
		addRow(state, "events", derivedEvent(id, "created", "", at)...)
	}
	setMetadata(state, "issue-create/v1/"+upstreamShard(id), randomValue("create "+id+at))
	commit(state, "bd: create issue", at)
}

// addDependency writes an upstream dependency edge with its derived id.
func addDependency(state *State, issue, target, kind, at string) {
	addRow(state, "dependencies", text(depid.New(issue, target)), text(issue), text(kind), text(at), text(target), nil, nil)
}

// depAdd writes what `dep add` writes: the edge, and the dependency
// coordination key of the issue's shard.
func depAdd(state *State, issue, target, at string) {
	addDependency(state, issue, target, "blocks", at)
	setMetadata(state, "dependency-coordination/v1/dependencies/"+upstreamShard(issue), randomValue("dep "+issue+at))
}

// create is one upstream create without --id inside the run.
type create struct{ id, title, at string }

// applyCreate writes a create of id with a label, a child made with --parent,
// a comment, and a dependency on the seed issue test-aaa, as upstream does.
func applyCreate(state *State, made create) {
	child := made.id + ".1"
	addIssue(state, "issues", made.id, made.title, made.at)
	addRow(state, "labels", text(made.id), text("later"))
	addIssue(state, "issues", child, "Child issue", made.at)
	addRow(state, "labels", text(child), text("later"))
	addDependency(state, child, made.id, "parent-child", made.at)
	addRow(state, "child_counters", text(made.id), text("1"))
	addRow(state, "comments", derivedComment(made.id, "On the new issue", made.at)...)
	commit(state, "bd: comment "+made.id, made.at)
	depAdd(state, made.id, "test-aaa", made.at)
	addRow(state, "events", derivedEvent(made.id, "dependency_added", "Added dependency: "+made.id+" blocks test-aaa", made.at)...)
	commit(state, "bd: dep add "+made.id+" test-aaa", made.at)
	ids := []string{made.id, "test-aaa"}
	slices.Sort(ids)
	commit(state, "bd: dep add (auto-commit) by fixture ["+strings.Join(ids, ", ")+"]", made.at)
}

// writeOptions are the parity harness's write rules, with the extra rules.
func writeOptions(t *testing.T, baseline *State, extra ...string) Options {
	t.Helper()
	return Options{
		Rules:    append([]string{ruleCommitHash, ruleRunTime, ruleDerivedRowID, ruleRandomToken}, extra...),
		Window:   window(t),
		Baseline: baseline,
	}
}

func columnValues(state State, tableName, column string) []string {
	found := table(&state, tableName)
	index := columnIndex(*found, column)
	values := make([]string, 0, len(found.Rows))
	for _, row := range found.Rows {
		values = append(values, *row[index])
	}
	slices.Sort(values)
	return values
}

func requireEqualViews(t *testing.T, left, right State, options Options) State {
	t.Helper()
	normalizedLeft := mustNormalize(t, left, options)
	if differences := compare(normalizedLeft, mustNormalize(t, right, options)); len(differences) != 0 {
		t.Fatalf("normalized states differ:\n%s", differenceText(differences))
	}
	return normalizedLeft
}

func TestUpstreamShardMatchesTheKeysOfARealRun(t *testing.T) {
	// The issue-create and dependency-coordination keys that bd-upstream 1.2.1
	// wrote for these IDs.
	for id, want := range map[string]string{"test-a2l": "e3f", "test-a2l.1": "1a5", "test-lxt": "579", "test-aaa": "65e", "test-bbb": "3b7"} {
		if got := upstreamShard(id); got != want {
			t.Fatalf("shard of %s = %s, want %s", id, got, want)
		}
	}
}

func TestGeneratedIDComparesTwoRunsOfTheSameCreateEqual(t *testing.T) {
	baseline := seedState()
	left, right := seedState(), seedState()
	applyCreate(&left, create{id: "test-a2l", title: "Third issue", at: "2026-11-26 15:00:02"})
	applyCreate(&right, create{id: "test-lxt", title: "Third issue", at: "2026-11-26 15:00:07"})
	without := writeOptions(t, &baseline)
	differences := compare(mustNormalize(t, left, without), mustNormalize(t, right, without))
	requireDifference(t, differences, "table issues")
	requireDifference(t, differences, "table local_metadata")
	requireDifference(t, differences, "message")

	normalized := requireEqualViews(t, left, right, writeOptions(t, &baseline, ruleGeneratedID))
	want := []string{"test-<generated-1:3>", "test-<generated-1:3>.1", "test-aaa", "test-bbb"}
	if got := columnValues(normalized, "issues", "id"); !slices.Equal(got, want) {
		t.Fatalf("issue ids = %q, want %q", got, want)
	}
	wantKeys := []string{
		"bd_version",
		"dependency-coordination/v1/dependencies/shard(test-<generated-1:3>)",
		"issue-create/v1/" + upstreamShard("test-aaa"),
		"issue-create/v1/" + upstreamShard("test-bbb"),
		"issue-create/v1/shard(test-<generated-1:3>)",
		"issue-create/v1/shard(test-<generated-1:3>.1)",
	}
	slices.Sort(wantKeys)
	if got := columnValues(normalized, "local_metadata", "key"); !slices.Equal(got, wantKeys) {
		t.Fatalf("local_metadata keys = %q, want %q", got, wantKeys)
	}
	last := normalized.Revision.Commits[len(normalized.Revision.Commits)-1].Message
	if want := "bd: dep add (auto-commit) by fixture [test-<generated-1:3>, test-aaa]"; last != want {
		t.Fatalf("auto-commit message = %q, want %q", last, want)
	}
}

func TestGeneratedIDKeepsACreateWithOtherContentApart(t *testing.T) {
	baseline := seedState()
	left, right := seedState(), seedState()
	applyCreate(&left, create{id: "test-a2l", title: "Third issue", at: "2026-11-26 15:00:02"})
	applyCreate(&right, create{id: "test-lxt", title: "Other issue", at: "2026-11-26 15:00:07"})
	options := writeOptions(t, &baseline, ruleGeneratedID)
	differences := compare(mustNormalize(t, left, options), mustNormalize(t, right, options))
	requireDifference(t, differences, `only in left: id="test-<generated-1:3>" title="Third issue"`)
	requireDifference(t, differences, `only in right: id="test-<generated-1:3>" title="Other issue"`)

	// A create that writes a dependency on another seed issue differs too.
	other := seedState()
	applyCreate(&other, create{id: "test-lxt", title: "Third issue", at: "2026-11-26 15:00:07"})
	dependencies := table(&other, "dependencies")
	for _, row := range dependencies.Rows {
		if *row[4] == "test-aaa" {
			row[4] = text("test-bbb")
		}
	}
	requireDifference(t, compare(mustNormalize(t, left, options), mustNormalize(t, other, options)), `depends_on_issue_id="test-bbb"`)
}

func TestGeneratedIDNeverRenamesAnIDThatExistedBeforeTheRun(t *testing.T) {
	// The baseline has an issue created inside the window, just before the run,
	// and a child whose parent ID the run happens to generate.
	baseline := seedState()
	addIssue(&baseline, "issues", "test-ccc", "Seeded in the window", "2026-11-26 15:00:01")
	addIssue(&baseline, "issues", "test-a2l.7", "Child of a deleted parent", seedTime)
	state := cloneState(baseline)
	applyCreate(&state, create{id: "test-a2l", title: "Third issue", at: "2026-11-26 15:00:02"})
	// IDs that the run writes but upstream does not make from the moment: a
	// child of a seed issue (from its child counter), an issue that keeps the
	// time it was given, and an ID that is not the shape upstream makes.
	addIssue(&state, "issues", "test-aaa.1", "Child of a seed issue", "2026-11-26 15:00:03")
	addIssue(&state, "issues", "test-ddd", "Imported with its own time", seedTime)
	addIssue(&state, "issues", "test-my_issue", "Explicit ID", "2026-11-26 15:00:03")
	normalized := mustNormalize(t, state, writeOptions(t, &baseline, ruleGeneratedID))
	want := []string{
		"test-<generated-1:3>", "test-<generated-1:3>.1", "test-a2l.7", "test-aaa", "test-aaa.1", "test-bbb",
		"test-ccc", "test-ddd", "test-my_issue",
	}
	if got := columnValues(normalized, "issues", "id"); !slices.Equal(got, want) {
		t.Fatalf("issue ids = %q, want %q", got, want)
	}

	// In counter mode upstream counts issue IDs, so they stay; wisp IDs are still made from the moment.
	counted := seedState()
	addRow(&counted, "config", text("issue_id_mode"), text("counter"))
	countedBaseline := cloneState(counted)
	addIssue(&counted, "issues", "test-100", "Counted issue", "2026-11-26 15:00:02")
	addIssue(&counted, "wisps", "test-wisp-k2x", "Wisp", "2026-11-26 15:00:02")
	normalized = mustNormalize(t, counted, writeOptions(t, &countedBaseline, ruleGeneratedID))
	if got, want := columnValues(normalized, "issues", "id"), []string{"test-100", "test-aaa", "test-bbb"}; !slices.Equal(got, want) {
		t.Fatalf("counted issue ids = %q, want %q", got, want)
	}
	if got, want := columnValues(normalized, "wisps", "id"), []string{"test-wisp-<generated-1:3>"}; !slices.Equal(got, want) {
		t.Fatalf("wisp ids = %q, want %q", got, want)
	}
}

func TestGeneratedIDNumbersIDsWithoutTheirRandomValues(t *testing.T) {
	baseline := seedState()
	left, right := seedState(), seedState()
	// Alpha and Beta: their raw IDs sort the other way on each side, and only
	// the right side stamps them in different seconds.
	addIssue(&left, "issues", "test-z9k", "Alpha", "2026-11-26 15:00:01")
	addIssue(&left, "issues", "test-0m1", "Beta", "2026-11-26 15:00:01")
	addIssue(&right, "issues", "test-y7w", "Beta", "2026-11-26 15:00:05")
	addIssue(&right, "issues", "test-0q2", "Alpha", "2026-11-26 15:00:06")
	// Two creates of the same issue that only a label tells apart.
	addIssue(&left, "issues", "test-k00", "Same", "2026-11-26 15:00:02")
	addIssue(&left, "issues", "test-k11", "Same", "2026-11-26 15:00:02")
	addRow(&left, "labels", text("test-k11"), text("picked"))
	addIssue(&right, "issues", "test-k00", "Same", "2026-11-26 15:00:07")
	addIssue(&right, "issues", "test-k99", "Same", "2026-11-26 15:00:08")
	addRow(&right, "labels", text("test-k00"), text("picked"))
	// Two creates of the same parent that only the issue each one depends on
	// tells apart, two steps away.
	addIssue(&left, "issues", "test-p01", "Parent", "2026-11-26 15:00:03")
	addIssue(&left, "issues", "test-p02", "Parent", "2026-11-26 15:00:03")
	depAdd(&left, "test-p01", "test-z9k", "2026-11-26 15:00:03")
	depAdd(&left, "test-p02", "test-0m1", "2026-11-26 15:00:03")
	addIssue(&right, "issues", "test-p01", "Parent", "2026-11-26 15:00:08")
	addIssue(&right, "issues", "test-p02", "Parent", "2026-11-26 15:00:09")
	depAdd(&right, "test-p01", "test-y7w", "2026-11-26 15:00:09")
	depAdd(&right, "test-p02", "test-0q2", "2026-11-26 15:00:09")
	normalized := requireEqualViews(t, left, right, writeOptions(t, &baseline, ruleGeneratedID))
	issues := table(&normalized, "issues")
	for _, row := range issues.Rows {
		if *row[1] == "Alpha" && *row[0] != "test-<generated-1:3>" {
			t.Fatalf("Alpha is %s, want the first name: the title orders before the rows", *row[0])
		}
	}
}

// idsWithShard returns count minted three-character IDs whose shard is
// shard, in base36 order, leaving out the IDs in skip.
func idsWithShard(t *testing.T, shard string, count int, skip ...string) []string {
	t.Helper()
	const alphabet = "0123456789abcdefghijklmnopqrstuvwxyz"
	var found []string
	for _, first := range alphabet {
		for _, second := range alphabet {
			for _, third := range alphabet {
				id := "test-" + string([]rune{first, second, third})
				if upstreamShard(id) == shard && !slices.Contains(skip, id) {
					if found = append(found, id); len(found) == count {
						return found
					}
				}
			}
		}
	}
	t.Fatalf("no %d IDs with shard %s", count, shard)
	return nil
}

func TestGeneratedIDKeepsAShardSharedByChanceEqual(t *testing.T) {
	baseline := seedState()
	// The left create's ID has the seed issue test-aaa's shard, so its
	// issue-create key rewrites the seed's row; the right one has its own.
	collider := idsWithShard(t, upstreamShard("test-aaa"), 1, "test-aaa")[0]
	left, right := seedState(), seedState()
	applyCreate(&left, create{id: collider, title: "Third issue", at: "2026-11-26 15:00:02"})
	applyCreate(&right, create{id: "test-lxt", title: "Third issue", at: "2026-11-26 15:00:07"})
	requireEqualViews(t, left, right, writeOptions(t, &baseline, ruleGeneratedID))

	// Two creates whose IDs share one shard on the left and not on the right.
	pair := idsWithShard(t, "abc", 2)
	left, right = seedState(), seedState()
	addIssue(&left, "issues", pair[0], "Alpha", "2026-11-26 15:00:02")
	addIssue(&left, "issues", pair[1], "Beta", "2026-11-26 15:00:02")
	addIssue(&right, "issues", "test-lxt", "Alpha", "2026-11-26 15:00:07")
	addIssue(&right, "issues", "test-a2l", "Beta", "2026-11-26 15:00:07")
	requireEqualViews(t, left, right, writeOptions(t, &baseline, ruleGeneratedID))

	// A create that forgets its issue-create key still differs.
	forgetful := seedState()
	applyCreate(&forgetful, create{id: "test-lxt", title: "Third issue", at: "2026-11-26 15:00:07"})
	metadata := table(&forgetful, "local_metadata")
	metadata.Rows = slices.DeleteFunc(metadata.Rows, func(row []*string) bool { return *row[0] == "issue-create/v1/"+upstreamShard("test-lxt") })
	options := writeOptions(t, &baseline, ruleGeneratedID)
	requireDifference(t, compare(mustNormalize(t, right, options), mustNormalize(t, forgetful, options)), `issue-create/v1/shard(test-<generated-1:3>)`)
}

func TestGeneratedIDFollowsIntoDerivedIDs(t *testing.T) {
	provenance := func(state *State, issue string) {
		ref := strings.Repeat("a", 40)
		id := issueops.ProvenanceEventID(types.ProvenanceEvent{IssueID: issue, Kind: types.ProvCommit, Ref: &ref, Source: "git-hook"})
		addRow(state, "provenance_events", text(id), text(issue), text(string(types.ProvCommit)), text(ref), text("git-hook"), nil)
	}
	baseline := seedState()
	left, right := seedState(), seedState()
	applyCreate(&left, create{id: "test-a2l", title: "Third issue", at: "2026-11-26 15:00:02"})
	applyCreate(&right, create{id: "test-lxt", title: "Third issue", at: "2026-11-26 15:00:07"})
	provenance(&left, "test-a2l")
	provenance(&right, "test-lxt")
	provenance(&left, "test-aaa")
	provenance(&right, "test-aaa")
	options := writeOptions(t, &baseline, ruleGeneratedID)
	normalized := requireEqualViews(t, left, right, options)
	ids := columnValues(normalized, "provenance_events", "id")
	seedID := issueops.ProvenanceEventID(types.ProvenanceEvent{IssueID: "test-aaa", Kind: types.ProvCommit, Ref: text(strings.Repeat("a", 40)), Source: "git-hook"})
	if !slices.Contains(ids, derivedToken) || !slices.Contains(ids, seedID) {
		t.Fatalf("provenance ids = %q, want %s and the seed issue's exact id", ids, derivedToken)
	}

	// A dependency id that is not the derivation of its edge stays exact.
	forged := cloneState(right)
	for _, row := range table(&forged, "dependencies").Rows {
		if *row[1] == "test-lxt" {
			row[0] = text("00000000-0000-5000-8000-000000000000")
		}
	}
	normalizedForged := mustNormalize(t, forged, options)
	if ids := columnValues(normalizedForged, "dependencies", "id"); !slices.Contains(ids, "00000000-0000-5000-8000-000000000000") {
		t.Fatalf("dependency ids = %q, want the forged id kept", ids)
	}
	requireDifference(t, compare(normalized, normalizedForged), `id="00000000-0000-5000-8000-000000000000"`)
}

func TestGeneratedIDNeedsTheWindowAndTheBaseline(t *testing.T) {
	baseline := seedState()
	if _, err := normalize(seedState(), Options{Rules: []string{ruleGeneratedID}, Baseline: &baseline}); err == nil ||
		!strings.Contains(err.Error(), "rule generated-id needs --since and --until") {
		t.Fatalf("err = %v, want the missing-window refusal", err)
	}
	if _, err := normalize(seedState(), Options{Rules: []string{ruleGeneratedID}, Window: window(t)}); err == nil ||
		!strings.Contains(err.Error(), "rule generated-id needs --baseline") {
		t.Fatalf("err = %v, want the missing-baseline refusal", err)
	}
	var stdout, stderr bytes.Buffer
	if status := run(context.Background(), []string{"rules"}, &stdout, &stderr); status != 0 ||
		!strings.Contains(stdout.String(), "generated-id\n  A create without --id") {
		t.Fatalf("rules = %d\n%s%s", status, stdout.String(), stderr.String())
	}
}
