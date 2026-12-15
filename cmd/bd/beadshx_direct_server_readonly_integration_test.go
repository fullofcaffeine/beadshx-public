//go:build cgo

package main

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"strconv"
	"sync/atomic"
	"testing"

	_ "github.com/go-sql-driver/mysql"
	"github.com/steveyegge/beads/internal/configfile"
	"github.com/steveyegge/beads/internal/storage/depid"
)

var directServerDBSeq atomic.Int64

type directServerProject struct {
	dir      string
	beadsDir string
	homeDir  string
	xdgDir   string
	database string
	port     int
}

type beadshxDirectServerState struct {
	Head        string
	WorkingHash string
	WorkingSet  []string
	Metadata    string
	WorkspaceFS []string
}

// TestBeadsHXDirectServerReadonly is the direct Dolt SQL server parity lane
// for BeadsHX (beadshx-93q9.6.5). Upstream bd owns fixture creation against
// the ADR 0011 locked Dolt server container; BeadsHX runs the read-only
// command set against the same running server and must match upstream output
// without changing the workspace or database state.
func TestBeadsHXDirectServerReadonly(t *testing.T) {
	if os.Getenv("BEADS_TEST_DIRECT_SERVER") != "1" {
		t.Skip("set BEADS_TEST_DIRECT_SERVER=1 to run the BeadsHX direct-server parity lane")
	}
	candidate := os.Getenv("BEADSHX_CANDIDATE_BIN")
	if candidate == "" {
		t.Skip("set BEADSHX_CANDIDATE_BIN to run the BeadsHX direct-server parity lane")
	}
	if _, err := os.Stat(candidate); err != nil {
		t.Fatalf("BEADSHX_CANDIDATE_BIN=%q: %v", candidate, err)
	}

	port := sharedProxiedServerPort(t)
	upstream := buildEmbeddedBD(t)
	project := newDirectServerProject(t, upstream, port, "bhxd")

	issue := bdDirectCreate(t, upstream, project, "Direct Haxe tracer", "--type", "task", "--description", "direct server details", "--label", "server-lane")
	child := bdDirectCreate(t, upstream, project, "Child direct tracer", "--parent", issue.ID)
	blocker := bdDirectCreate(t, upstream, project, "Blocker direct tracer", "--type", "bug")
	runDirectCommand(t, upstream, project, "dep", "add", child.ID, blocker.ID)

	commit := exec.Command("git", "commit", "--allow-empty", "-m", "feat: implement ("+issue.ID+")")
	commit.Dir = project.dir
	if output, err := commit.CombinedOutput(); err != nil {
		t.Fatalf("create orphan tracer commit: %v\n%s", err, output)
	}

	cases := []struct {
		name          string
		args          []string
		normalizePing bool
	}{
		{"where", []string{"where", "--json"}, false},
		{"info", []string{"info", "--json"}, false},
		{"info-schema", []string{"info", "--schema", "--json"}, false},
		{"ping", []string{"ping", "--json"}, true},
		{"status", []string{"status", "--json"}, false},
		{"list", []string{"list", "--json", "--all"}, false},
		{"ready", []string{"ready", "--json", "--limit", "0"}, false},
		{"count", []string{"count", "--json"}, false},
		{"count-by-status", []string{"count", "--by-status", "--json"}, false},
		{"search", []string{"search", "--json", "Direct"}, false},
		{"stale", []string{"stale", "--json", "--days", "1"}, false},
		{"orphans", []string{"orphans", "--json"}, false},
		{"show", []string{"show", "--json", issue.ID}, false},
		{"children", []string{"children", issue.ID, "--json"}, false},
		{"blocked", []string{"blocked", "--json"}, false},
		{"dep-cycles", []string{"dep", "cycles", "--json"}, false},
		{"dep-tree", []string{"dep", "tree", child.ID, "--json"}, false},
		{"graph", []string{"graph", issue.ID, "--json"}, false},
		{"graph-all", []string{"graph", "--all", "--json"}, false},
		{"graph-check", []string{"graph", "check", "--json"}, false},
		{"ready-explain", []string{"ready", "--explain", "--json"}, false},
		{"dep-list", []string{"dep", "list", child.ID, "--json"}, false},
		{"label-list", []string{"label", "list", issue.ID, "--json"}, false},
		{"query", []string{"query", "status=open", "--json"}, false},
	}

	want := make([]any, len(cases))
	for i, tc := range cases {
		value := runDirectJSON(t, upstream, project, tc.args...)
		if tc.normalizePing {
			value = normalizeDirectPingJSON(t, value)
		}
		want[i] = value
	}

	before := snapshotBeadsHXDirectServerState(t, project)
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := runDirectJSON(t, candidate, project, tc.args...)
			if tc.normalizePing {
				got = normalizeDirectPingJSON(t, got)
			}
			if !reflect.DeepEqual(got, want[i]) {
				t.Fatalf("BeadsHX direct-server read differs from upstream\nwant: %#v\n got: %#v", want[i], got)
			}
		})
	}

	after := snapshotBeadsHXDirectServerState(t, project)
	if !reflect.DeepEqual(after, before) {
		t.Fatalf("BeadsHX direct-server reads changed persistent state\nbefore: %#v\n after: %#v", before, after)
	}

	t.Run("graph-dependency-order", func(t *testing.T) {
		verifyDirectServerGraphDependencyOrder(t, upstream, candidate, port)
	})
}

// verifyDirectServerGraphDependencyOrder deterministically constructs two
// blocking edges on one source issue whose Dolt primary-key id order disagrees
// with alphabetical depends_on_id order, proving both `graph <id>` and
// `graph --all` match upstream DoltStore.GetDependencyRecords (beadshx-tauv).
func verifyDirectServerGraphDependencyOrder(t *testing.T, upstream string, candidate string, port int) {
	t.Helper()
	project := newDirectServerProject(t, upstream, port, "bhxd")
	src := bdDirectCreate(t, upstream, project, "Order source", "--id", "bhxd-ord-src")
	targetA := "bhxd-ord-a"
	var targetB string
	for i := 1; i <= 100; i++ {
		candidateID := fmt.Sprintf("bhxd-ord-b%02d", i)
		if depid.New(src.ID, candidateID) < depid.New(src.ID, targetA) {
			targetB = candidateID
			break
		}
	}
	if targetB == "" {
		t.Fatalf("failed to find explicit target ID with depid < depid(%q, %q)", src.ID, targetA)
	}
	bdDirectCreate(t, upstream, project, "Order target A", "--id", targetA)
	bdDirectCreate(t, upstream, project, "Order target B", "--id", targetB)
	runDirectCommand(t, upstream, project, "dep", "add", src.ID, targetA)
	runDirectCommand(t, upstream, project, "dep", "add", src.ID, targetB)

	db := openDirectServerDB(t, project)
	rows, err := db.Query(`SELECT COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external) FROM dependencies WHERE issue_id = ?`, src.ID)
	if err != nil {
		t.Fatalf("query natural dependency order: %v", err)
	}
	var naturalTargets []string
	for rows.Next() {
		var target string
		if err := rows.Scan(&target); err != nil {
			_ = rows.Close()
			t.Fatalf("scan natural dependency order: %v", err)
		}
		naturalTargets = append(naturalTargets, target)
	}
	_ = rows.Close()
	if err := rows.Err(); err != nil {
		t.Fatalf("iterate natural dependency order: %v", err)
	}
	if !reflect.DeepEqual(naturalTargets, []string{targetB, targetA}) {
		t.Fatalf("expected Dolt natural order [%s %s] (opposite alphabetical), got %v", targetB, targetA, naturalTargets)
	}

	before := snapshotBeadsHXDirectServerState(t, project)
	for _, tc := range []struct {
		name string
		args []string
	}{
		{"graph", []string{"graph", src.ID, "--json"}},
		{"graph-all", []string{"graph", "--all", "--json"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			want := runDirectJSON(t, upstream, project, tc.args...)
			got := runDirectJSON(t, candidate, project, tc.args...)
			if !reflect.DeepEqual(got, want) {
				t.Fatalf("BeadsHX direct-server %s differs from upstream\nwant: %#v\n got: %#v", tc.name, want, got)
			}
		})
	}
	after := snapshotBeadsHXDirectServerState(t, project)
	if !reflect.DeepEqual(after, before) {
		t.Fatalf("BeadsHX direct-server graph order reads changed persistent state\nbefore: %#v\n after: %#v", before, after)
	}
}

func newDirectServerProject(t *testing.T, upstream string, port int, prefix string) directServerProject {
	t.Helper()
	root := t.TempDir()
	workDir := filepath.Join(root, "work")
	homeDir := filepath.Join(root, "home")
	xdgDir := filepath.Join(root, "config")
	for _, dir := range []string{workDir, homeDir, xdgDir} {
		if err := os.MkdirAll(dir, 0750); err != nil {
			t.Fatalf("mkdir %s: %v", dir, err)
		}
	}

	for _, args := range [][]string{
		{"init", "--quiet"},
		{"config", "user.name", "fullofcaffeine"},
		{"config", "user.email", "beadshx-test@example.invalid"},
		{"commit", "--allow-empty", "-m", "initial commit"},
	} {
		cmd := exec.Command("git", args...)
		cmd.Dir = workDir
		if output, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, output)
		}
	}

	database := fmt.Sprintf("bhxdirect_%d_%d", os.Getpid(), directServerDBSeq.Add(1))
	project := directServerProject{
		dir:      workDir,
		beadsDir: filepath.Join(workDir, ".beads"),
		homeDir:  homeDir,
		xdgDir:   xdgDir,
		database: database,
		port:     port,
	}
	runDirectCommand(t, upstream, project,
		"init",
		"--server",
		"--external",
		"--server-host", "127.0.0.1",
		"--server-port", strconv.Itoa(port),
		"--database", database,
		"--prefix", prefix,
		"--skip-hooks",
	)
	return project
}

func directServerEnv(t *testing.T, project directServerProject) []string {
	t.Helper()
	tmpDir := t.TempDir()
	return []string{
		"PATH=" + os.Getenv("PATH"),
		"HOME=" + project.homeDir,
		"XDG_CONFIG_HOME=" + project.xdgDir,
		"TMPDIR=" + tmpDir,
		"BEADS_DOLT_AUTO_START=0",
		"BEADS_DOLT_SERVER_HOST=127.0.0.1",
		"BEADS_DOLT_SERVER_PORT=" + strconv.Itoa(project.port),
		"BEADS_TEST_IGNORE_REPO_CONFIG=1",
		"BEADS_TELEMETRY_DISABLED=1",
		"BEADS_NO_AUTO_FLUSH=1",
		"BD_DISABLE_METRICS=1",
		"BD_DISABLE_EVENT_FLUSH=1",
		"NO_COLOR=1",
	}
}

func runDirectCommand(t *testing.T, binary string, project directServerProject, args ...string) string {
	t.Helper()
	cmd := exec.Command(binary, args...)
	cmd.Dir = project.dir
	cmd.Env = directServerEnv(t, project)
	stdout, stderr, err := runCommandBuffers(t, cmd)
	if err != nil {
		t.Fatalf("%s %v: %v\nstdout:\n%s\nstderr:\n%s", binary, args, err, stdout.String(), stderr.String())
	}
	return stdout.String()
}

func bdDirectCreate(t *testing.T, binary string, project directServerProject, title string, extra ...string) struct {
	ID string `json:"id"`
} {
	t.Helper()
	args := append([]string{"create", title, "--json"}, extra...)
	raw := runDirectCommand(t, binary, project, args...)
	var created struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal([]byte(raw), &created); err != nil || created.ID == "" {
		t.Fatalf("parse create output: err=%v raw=%q", err, raw)
	}
	return created
}

func runDirectJSON(t *testing.T, binary string, project directServerProject, args ...string) any {
	t.Helper()
	cmd := exec.Command(binary, args...)
	cmd.Dir = project.dir
	cmd.Env = directServerEnv(t, project)
	stdout, stderr, err := runCommandBuffers(t, cmd)
	if err != nil {
		t.Fatalf("%s %v: %v\nstdout:\n%s\nstderr:\n%s", binary, args, err, stdout.String(), stderr.String())
	}
	if stderr.Len() != 0 {
		t.Fatalf("%s %v wrote stderr:\n%s", binary, args, stderr.String())
	}
	var value any
	decoder := json.NewDecoder(bytes.NewReader(stdout.Bytes()))
	decoder.UseNumber()
	if err := decoder.Decode(&value); err != nil {
		t.Fatalf("decode %s %v JSON: %v\n%s", binary, args, err, stdout.String())
	}
	return value
}

func normalizeDirectPingJSON(t *testing.T, value any) any {
	t.Helper()
	m, ok := value.(map[string]any)
	if !ok {
		t.Fatalf("ping JSON is not an object: %#v", value)
	}
	normalized := make(map[string]any, len(m))
	for key, item := range m {
		switch key {
		case "resolve_ms", "store_ms", "query_ms", "total_ms":
			number, ok := item.(json.Number)
			if !ok {
				t.Fatalf("ping field %s is not a number: %#v", key, item)
			}
			parsed, err := number.Int64()
			if err != nil || parsed < 0 {
				t.Fatalf("ping field %s is not a non-negative integer: %q (%v)", key, number, err)
			}
			normalized[key] = json.Number("0")
		default:
			normalized[key] = item
		}
	}
	return normalized
}

func openDirectServerDB(t *testing.T, project directServerProject) *sql.DB {
	t.Helper()
	dsn := fmt.Sprintf("root@tcp(127.0.0.1:%d)/%s?parseTime=true", project.port, project.database)
	db, err := sql.Open("mysql", dsn)
	if err != nil {
		t.Fatalf("open direct server observer DB: %v", err)
	}
	t.Cleanup(func() { _ = db.Close() })
	return db
}

func snapshotBeadsHXDirectServerState(t *testing.T, project directServerProject) beadshxDirectServerState {
	t.Helper()
	db := openDirectServerDB(t, project)
	return beadshxDirectServerState{
		Head:        proxiedHead(t, db),
		WorkingHash: proxiedWorkingHash(t, db),
		WorkingSet:  proxiedWorkingSet(t, db),
		Metadata:    readProxiedFile(t, configfile.ConfigPath(project.beadsDir)),
		WorkspaceFS: proxiedPathSet(t, project.dir, ""),
	}
}
