package main

import (
	"crypto/sha256"
	"fmt"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/steveyegge/beads/internal/storage/depid"
	"github.com/steveyegge/beads/internal/storage/issueops"
	"github.com/steveyegge/beads/internal/types"
)

// The coordination keys that upstream writes for an ID: issue-create/v1/<shard>
// for each created issue or wisp (issueops.EnsureIssueIDAvailableInTx), and
// dependency-coordination/v1/<table>/<shard> for each issue whose dependencies
// change (issueops.TouchDependencyCoordinationTableInTx).
const (
	issueCreatePrefix            = "issue-create/v1/"
	dependencyCoordinationPrefix = "dependency-coordination/v1/"
)

var (
	// idRun matches a maximal run of the characters of an ID other than the dot
	// of a child ID, so a whole match is an ID or the parent part of a child ID.
	idRun = regexp.MustCompile(`[A-Za-z0-9_-]+`)
	// mintedHash matches the part after the last hyphen of an ID that
	// idgen.GenerateHashID makes.
	mintedHash = regexp.MustCompile(`^[0-9a-z]{3,8}$`)
	// childPart matches one ".N" part of a child ID.
	childPart = regexp.MustCompile(`^\.[0-9]+`)
	// coordinationShard matches the shard at the end of a coordination key.
	coordinationShard = regexp.MustCompile(`^[0-9a-f]{3}$`)
	// autoCommitIDs matches the sorted ID list of an auto-commit message
	// (formatDoltAutoCommitMessage in cmd/bd).
	autoCommitIDs = regexp.MustCompile(`^(bd: .* \(auto-commit\) by .* \[)([^\]]*)(\])$`)
)

// idDerivedTables lists the tables whose id upstream derives from an issue
// ID: depid.New for dependencies and issueops.ProvenanceEventID for
// provenance events. derivedIDColumns lists the others, which derived-row-id
// covers.
var idDerivedTables = []string{"dependencies", "wisp_dependencies", "provenance_events"}

// generatedID is one ID that a create in the run made from its moment.
type generatedID struct {
	raw, prefix, createdAt string
	// header holds the table, prefix and hash length, then the title,
	// description and creator cells: what upstream hashes besides the moment.
	header []string
	name   string
}

// applyGeneratedID is the generated-id rule. It decides from the raw state,
// the baseline and the window, and writes the names into the normalized view.
func applyGeneratedID(state *State, raw, baseline State, window Window) {
	existing := issueIDs(baseline)
	ids := findGeneratedIDs(raw, existing, window)
	if len(ids) == 0 {
		return
	}
	numberGeneratedIDs(raw, ids, window)
	names := make(map[string]string, len(ids))
	for _, id := range ids {
		names[id.raw] = id.name
	}
	rename := func(text string) string { return renameIDs(text, names, existing) }
	markDerivedIDs(state, raw, rename)
	for _, table := range state.Tables {
		for _, row := range table.Rows {
			for index, cell := range row {
				if cell == nil {
					continue
				}
				if renamed := rename(*cell); renamed != *cell {
					row[index] = &renamed
				}
			}
		}
	}
	splitCoordinationRows(state, raw, baseline, rename)
	for index := range state.Revision.Commits {
		commit := &state.Revision.Commits[index]
		renamed := rename(commit.Message)
		if renamed == commit.Message {
			continue
		}
		// Upstream sorts the IDs of an auto-commit message, so the place of a
		// generated ID in the list depends on its random text. It also keeps
		// only the first five, and which five can depend on that text too:
		// sorting again cannot restore a cut list.
		if parts := autoCommitIDs.FindStringSubmatch(renamed); parts != nil {
			list := strings.Split(parts[2], ", ")
			slices.Sort(list)
			renamed = parts[1] + strings.Join(list, ", ") + parts[3]
		}
		commit.Message = renamed
	}
}

// issueIDs returns the IDs of a state's issues and wisps.
func issueIDs(state State) map[string]bool {
	ids := make(map[string]bool)
	for _, name := range []string{"issues", "wisps"} {
		table, ok := findTable(state, name)
		if column := columnIndex(table, "id"); ok && column >= 0 {
			for _, row := range table.Rows {
				if row[column] != nil {
					ids[*row[column]] = true
				}
			}
		}
	}
	return ids
}

func configValue(state State, key string) string {
	table, ok := findTable(state, "config")
	keyColumn, valueColumn := columnIndex(table, "key"), columnIndex(table, "value")
	if !ok || keyColumn < 0 || valueColumn < 0 {
		return ""
	}
	for _, row := range table.Rows {
		if row[keyColumn] != nil && *row[keyColumn] == key && row[valueColumn] != nil {
			return *row[valueColumn]
		}
	}
	return ""
}

// findGeneratedIDs returns the issue and wisp IDs that upstream made from the
// moment of the run: not in the baseline, created inside the window, of the
// minted shape, and in a table that does not count IDs.
func findGeneratedIDs(raw State, existing map[string]bool, window Window) []generatedID {
	counted := configValue(raw, "issue_id_mode") == "counter"
	var ids []generatedID
	for _, name := range []string{"issues", "wisps"} {
		table, ok := findTable(raw, name)
		// Upstream counts issue IDs in counter mode; wisps always hash.
		if !ok || (name == "issues" && counted) {
			continue
		}
		idColumn, createdColumn := columnIndex(table, "id"), columnIndex(table, "created_at")
		if idColumn < 0 || createdColumn < 0 {
			continue
		}
		for _, row := range table.Rows {
			id, created := row[idColumn], row[createdColumn]
			if id == nil || created == nil || existing[*id] || replaceRunTimes(*created, window) != runTimeToken {
				continue
			}
			cut := strings.LastIndexByte(*id, '-')
			if cut <= 0 || !mintedHash.MatchString((*id)[cut+1:]) {
				continue
			}
			header := []string{name, (*id)[:cut], strconv.Itoa(len(*id) - cut - 1)}
			for _, column := range []string{"title", "description", "created_by"} {
				header = append(header, orderText(row, columnIndex(table, column), window))
			}
			ids = append(ids, generatedID{raw: *id, prefix: (*id)[:cut], createdAt: *created, header: header})
		}
	}
	return ids
}

// orderText renders a cell for an order: NULL and a missing column as a NUL
// byte, and the times inside the window as <run-time>.
func orderText(row []*string, column int, window Window) string {
	if column < 0 || row[column] == nil {
		return "\x00"
	}
	return replaceRunTimes(*row[column], window)
}

// hiddenColumns marks the columns that an order leaves out: ids that upstream
// derives from an issue ID or from a time, and random values.
func hiddenColumns(table Table) []bool {
	hidden := make([]bool, len(table.Columns))
	if _, derived := derivedIDColumns[table.Name]; derived || slices.Contains(idDerivedTables, table.Name) {
		if column := columnIndex(table, "id"); column >= 0 {
			hidden[column] = true
		}
	}
	for _, target := range randomTargets {
		if column := columnIndex(table, target.column); target.table == table.Name && column >= 0 {
			hidden[column] = true
		}
	}
	return hidden
}

// numberGeneratedIDs names each generated ID <prefix>-<generated-N:L>, with L
// the length of its hash. N orders the IDs by what the state holds about each
// one, never by its random text: first the header, then every row that names
// the ID, with the ID as <self>, each other generated ID as its class from the
// round before, the times inside the window as <run-time>, and hidden columns
// left out. The rounds repeat until one splits no class further (color
// refinement), so IDs that differ only through other generated IDs come
// apart too. Only IDs that stay in one class, which the state cannot tell
// apart, fall back to the stored time and then the raw ID.
func numberGeneratedIDs(raw State, ids []generatedID, window Window) {
	index := make(map[string]int, len(ids))
	for position, id := range ids {
		index[id.raw] = position
	}
	// A naming row is one row that names generated IDs: its table and cell
	// texts, and the positions of the IDs that it names.
	type namingRow struct {
		texts []string
		names []int
	}
	var rows []namingRow
	for _, table := range raw.Tables {
		hidden := hiddenColumns(table)
		for _, row := range table.Rows {
			texts := []string{table.Name}
			var names []int
			for column := range row {
				if hidden[column] {
					continue
				}
				text := orderText(row, column, window)
				for _, run := range idRun.FindAllString(text, -1) {
					if position, ok := index[run]; ok && !slices.Contains(names, position) {
						names = append(names, position)
					}
				}
				texts = append(texts, text)
			}
			if len(names) > 0 {
				rows = append(rows, namingRow{texts: texts, names: names})
			}
		}
	}
	class := make([]string, len(ids))
	for position := range class {
		class[position] = "generated"
	}
	render := func(text string, self int) string {
		return idRun.ReplaceAllStringFunc(text, func(run string) string {
			switch position, ok := index[run]; {
			case !ok:
				return run
			case position == self:
				return "<self>"
			default:
				return "<" + class[position] + ">"
			}
		})
	}
	signature := make([]string, len(ids))
	// Each round splits classes or ends; the bound only stops a malformed state.
	for round, classes := 0, 0; round <= len(ids); round++ {
		mentions := make([][]string, len(ids))
		for _, row := range rows {
			for _, self := range row.names {
				parts := make([]string, len(row.texts))
				for position, text := range row.texts {
					parts[position] = render(text, self)
				}
				mentions[self] = append(mentions[self], strings.Join(parts, "\x1f"))
			}
		}
		for self, id := range ids {
			header := make([]string, len(id.header))
			for position, text := range id.header {
				header[position] = render(text, self)
			}
			slices.Sort(mentions[self])
			signature[self] = strings.Join(header, "\x1f") + "\x1e" + strings.Join(mentions[self], "\x1d")
		}
		distinct := slices.Compact(slices.Sorted(slices.Values(signature)))
		for self := range ids {
			rank, _ := slices.BinarySearch(distinct, signature[self])
			class[self] = strconv.Itoa(rank)
		}
		if len(distinct) == classes {
			break
		}
		classes = len(distinct)
	}
	order := make([]int, len(ids))
	for position := range order {
		order[position] = position
	}
	sort.SliceStable(order, func(left, right int) bool {
		a, b := order[left], order[right]
		if signature[a] != signature[b] {
			return signature[a] < signature[b]
		}
		if ids[a].createdAt != ids[b].createdAt {
			return ids[a].createdAt < ids[b].createdAt
		}
		return ids[a].raw < ids[b].raw
	})
	for position, self := range order {
		id := &ids[self]
		id.name = fmt.Sprintf("%s-<generated-%d:%d>", id.prefix, position+1, len(id.raw)-len(id.prefix)-1)
	}
}

// renameIDs replaces each generated ID in text by its name: as a whole ID,
// or as the parent part of a child ID unless that child ID existed before
// the run.
func renameIDs(text string, names map[string]string, existing map[string]bool) string {
	var builder strings.Builder
	last := 0
	for _, match := range idRun.FindAllStringIndex(text, -1) {
		name, ok := names[text[match[0]:match[1]]]
		if !ok || extendsExisting(text, match[0], match[1], existing) {
			continue
		}
		builder.WriteString(text[last:match[0]])
		builder.WriteString(name)
		last = match[1]
	}
	if last == 0 {
		return text
	}
	builder.WriteString(text[last:])
	return builder.String()
}

// extendsExisting reports whether the ID at text[start:end] is the parent
// part of a child ID that existed before the run.
func extendsExisting(text string, start, end int, existing map[string]bool) bool {
	for {
		part := childPart.FindString(text[end:])
		if part == "" {
			return false
		}
		end += len(part)
		if existing[text[start:end]] {
			return true
		}
	}
}

// markDerivedIDs writes <derived> for each id that upstream derives from an
// issue ID that the rule renames, when the id equals that derivation from
// its own raw row. Any other id stays exact.
func markDerivedIDs(state *State, raw State, rename func(string) string) {
	renamed := func(cell *string) bool { return cell != nil && rename(*cell) != *cell }
	for index, table := range raw.Tables {
		if !slices.Contains(idDerivedTables, table.Name) {
			continue
		}
		column := func(name string) int { return columnIndex(table, name) }
		idColumn, issueColumn := column("id"), column("issue_id")
		if idColumn < 0 || issueColumn < 0 {
			continue
		}
		for rowIndex, row := range table.Rows {
			id, issue := row[idColumn], row[issueColumn]
			if id == nil || issue == nil {
				continue
			}
			want := ""
			if table.Name == "provenance_events" {
				if renamed(issue) {
					want = provenanceEventID(table, row, *issue)
				}
			} else if target := dependencyTarget(table, row); target != nil && (renamed(issue) || renamed(target)) {
				want = depid.New(*issue, *target)
			}
			if want != "" && want == *id {
				token := derivedToken
				state.Tables[index].Rows[rowIndex][idColumn] = &token
			}
		}
	}
}

// dependencyTarget returns the edge's target as depid.New takes it: the one
// non-null of the issue, wisp and external target columns.
func dependencyTarget(table Table, row []*string) *string {
	for _, name := range []string{"depends_on_issue_id", "depends_on_wisp_id", "depends_on_external"} {
		if column := columnIndex(table, name); column >= 0 && row[column] != nil {
			return row[column]
		}
	}
	return nil
}

// provenanceEventID derives a provenance event's id from its raw row with
// issueops.ProvenanceEventID, or returns "" when a column is missing.
func provenanceEventID(table Table, row []*string, issue string) string {
	kind, source := columnIndex(table, "kind"), columnIndex(table, "source")
	ref, occurred := columnIndex(table, "ref"), columnIndex(table, "occurred_at")
	if kind < 0 || source < 0 || ref < 0 || occurred < 0 || row[kind] == nil || row[source] == nil {
		return ""
	}
	event := types.ProvenanceEvent{IssueID: issue, Kind: types.ProvKind(*row[kind]), Ref: row[ref], Source: *row[source]}
	if row[occurred] != nil {
		moment, err := time.ParseInLocation(time.DateTime, *row[occurred], time.UTC)
		if err != nil {
			return ""
		}
		event.OccurredAt = &moment
	}
	return issueops.ProvenanceEventID(event)
}

// shardOf is the shard of an ID in a coordination key: the first 12 bits of
// its SHA-256 (issueops.issueCreateCoordinationKey and
// dependencyCoordinationShard).
func shardOf(id string) string {
	sum := sha256.Sum256([]byte(id))
	return fmt.Sprintf("%03x", uint16(sum[0])<<4|uint16(sum[1])>>4)
}

// splitCoordinationKey splits a coordination key into its prefix and shard.
func splitCoordinationKey(key *string) (prefix, shard string, ok bool) {
	if key == nil {
		return "", "", false
	}
	var cut int
	switch {
	case strings.HasPrefix(*key, issueCreatePrefix):
		cut = len(issueCreatePrefix)
	case strings.HasPrefix(*key, dependencyCoordinationPrefix):
		cut = strings.LastIndexByte(*key, '/') + 1
	default:
		return "", "", false
	}
	return (*key)[:cut], (*key)[cut:], coordinationShard.MatchString((*key)[cut:])
}

// splitCoordinationRows rewrites the coordination rows that the run wrote for
// a renamed ID. Such a row stands for the renamed IDs whose shard it holds:
// the view lists one <prefix>shard(<name>) row with <fresh> for each, and
// keeps a baseline row with that shard, which the run rewrote, as <kept>. So
// a shard that a renamed ID shares by chance with another ID does not show.
func splitCoordinationRows(state *State, raw, baseline State, rename func(string) string) {
	owners := make(map[string][]string)
	for _, name := range []string{"issues", "wisps"} {
		table, ok := findTable(raw, name)
		if column := columnIndex(table, "id"); ok && column >= 0 {
			for _, row := range table.Rows {
				if row[column] == nil {
					continue
				}
				if renamed := rename(*row[column]); renamed != *row[column] {
					owners[shardOf(*row[column])] = append(owners[shardOf(*row[column])], renamed)
				}
			}
		}
	}
	for _, names := range owners {
		slices.Sort(names)
	}
	before := make(map[string]*string)
	if table, ok := findTable(baseline, "local_metadata"); ok {
		keyColumn, valueColumn := columnIndex(table, "key"), columnIndex(table, "value")
		for _, row := range table.Rows {
			if keyColumn >= 0 && valueColumn >= 0 && row[keyColumn] != nil {
				before[*row[keyColumn]] = row[valueColumn]
			}
		}
	}
	for index, table := range raw.Tables {
		keyColumn, valueColumn := columnIndex(table, "key"), columnIndex(table, "value")
		if table.Name != "local_metadata" || keyColumn < 0 || valueColumn < 0 {
			continue
		}
		var rows [][]*string
		for rowIndex, row := range table.Rows {
			normalized := state.Tables[index].Rows[rowIndex]
			prefix, shard, ok := splitCoordinationKey(row[keyColumn])
			if !ok || len(owners[shard]) == 0 {
				rows = append(rows, normalized)
				continue
			}
			value, existed := before[*row[keyColumn]]
			if existed && sameCell(value, row[valueColumn]) {
				rows = append(rows, normalized)
				continue
			}
			for _, name := range owners[shard] {
				key, fresh := prefix+"shard("+name+")", freshToken
				split := slices.Clone(normalized)
				split[keyColumn], split[valueColumn] = &key, &fresh
				rows = append(rows, split)
			}
			if existed {
				kept := keptToken
				restored := slices.Clone(normalized)
				restored[valueColumn] = &kept
				rows = append(rows, restored)
			}
		}
		state.Tables[index].Rows = rows
	}
}
