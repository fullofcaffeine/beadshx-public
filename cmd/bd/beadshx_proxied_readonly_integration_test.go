//go:build cgo

package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/steveyegge/beads/internal/configfile"
	"github.com/steveyegge/beads/internal/storage/dbproxy/pidfile"
	"github.com/steveyegge/beads/internal/storage/dbproxy/proxy"
)

// TestBeadsHXProxiedReadonly is the server-backed tracer for the Haxe port.
// Upstream bd owns fixture writes; BeadsHX attaches to the already-running
// external proxy and must produce the same logical reads without persistent
// workspace or database changes, except append-only upstream connection logs.
func TestBeadsHXProxiedReadonly(t *testing.T) {
	candidate := os.Getenv("BEADSHX_CANDIDATE_BIN")
	if candidate == "" {
		t.Skip("set BEADSHX_CANDIDATE_BIN to run the BeadsHX proxied read tracer")
	}
	if _, err := os.Stat(candidate); err != nil {
		t.Fatalf("BEADSHX_CANDIDATE_BIN=%q: %v", candidate, err)
	}

	requireSharedProxiedServer(t)
	upstream := buildEmbeddedBD(t)
	project := newSharedProxiedProject(t, upstream, "bhxp")
	issue := bdProxiedCreate(t, upstream, project.dir, "Proxied Haxe tracer", "--type", "task", "--description", "server-backed details", "--label", "proxied-lane")
	child := bdProxiedCreate(t, upstream, project.dir, "Child Haxe tracer", "--parent", issue.ID)
	blocker := bdProxiedCreate(t, upstream, project.dir, "Blocker Haxe tracer", "--type", "bug")
	depAdd := exec.Command(upstream, "dep", "add", child.ID, blocker.ID)
	depAdd.Dir = project.dir
	depAdd.Env = bdProxiedEnv(project.dir)
	if stdout, stderr, err := runCommandBuffers(t, depAdd); err != nil {
		t.Fatalf("create proxied blocker dependency: %v\nstdout:\n%s\nstderr:\n%s", err, stdout.String(), stderr.String())
	}
	// Define custom status and type in config.yaml only (after fixture creation
	// so they are absent from the database) to verify beadshx-93q9.6.2 parity.
	configPath := filepath.Join(project.beadsDir, "config.yaml")
	existingConfig, err := os.ReadFile(configPath)
	if err != nil && !os.IsNotExist(err) {
		t.Fatalf("read %s: %v", configPath, err)
	}
	customConfig := string(existingConfig) + "\nstatus:\n  custom: \"reviewing\"\ntypes:\n  custom: \"decision\"\n"
	if err := os.WriteFile(configPath, []byte(customConfig), 0600); err != nil {
		t.Fatalf("write %s: %v", configPath, err)
	}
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
		{"list-config-custom-status", []string{"list", "--status", "reviewing", "--json"}, false},
		{"list-config-custom-type", []string{"list", "--type", "decision", "--json"}, false},
		{"show", []string{"show", "--json", issue.ID}, false},
		{"count", []string{"count", "--json"}, false},
		{"count-by-status", []string{"count", "--by-status", "--json"}, false},
		{"count-config-custom-status", []string{"count", "--status", "reviewing", "--json"}, false},
		{"ready", []string{"ready", "--json", "--limit", "0"}, false},
		{"ready-explain", []string{"ready", "--explain", "--json"}, false},
		{"search", []string{"search", "--json", "Proxied"}, false},
		{"query", []string{"query", "status=open", "--json"}, false},
		{"stale", []string{"stale", "--json", "--days", "1"}, false},
		{"orphans", []string{"orphans", "--json"}, false},
		{"children", []string{"children", issue.ID, "--json"}, false},
		{"blocked", []string{"blocked", "--json"}, false},
		{"dep-cycles", []string{"dep", "cycles", "--json"}, false},
		{"dep-tree", []string{"dep", "tree", child.ID, "--json"}, false},
		{"graph", []string{"graph", issue.ID, "--json"}, false},
		{"graph-all", []string{"graph", "--all", "--json"}, false},
		{"graph-check", []string{"graph", "check", "--json"}, false},
		{"dep-list", []string{"dep", "list", child.ID, "--json"}, false},
		{"label-list", []string{"label", "list", issue.ID, "--json"}, false},
	}
	// Run oracle reads before the candidate snapshot: only candidate effects
	// are under qualification, while the oracle owns fixture preparation.
	want := make([]any, len(cases))
	for i, tc := range cases {
		value := runProxiedJSON(t, upstream, project, tc.args...)
		if tc.normalizePing {
			value = normalizeDirectPingJSON(t, value)
		}
		want[i] = value
	}
	before := snapshotBeadsHXProxiedState(t, project)
	proxyLogBefore := readProxiedFile(t, filepath.Join(project.proxyRoot, proxy.LogFileName))
	for i, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			got := runProxiedJSON(t, candidate, project, tc.args...)
			if tc.normalizePing {
				got = normalizeDirectPingJSON(t, got)
			}
			if !reflect.DeepEqual(got, want[i]) {
				t.Fatalf("BeadsHX proxied read differs from upstream\nwant: %#v\n got: %#v", want[i], got)
			}
		})
	}

	// These admitted commands do not yet support the proxied backend. Keep
	// their explicit refusal visible instead of counting it as parity.
	for _, refusal := range []struct {
		args   []string
		stderr string
	}{
		{[]string{"label", "list-all"}, "Error: label list-all is not available yet for proxied workspaces in this build\n"},
		{[]string{"history", issue.ID}, "Error: history is not available yet for server-mode or proxied workspaces in this build\n"},
		{[]string{"events", "tail"}, "Error: events tail is not available yet for server-mode or proxied workspaces in this build\n"},
		{[]string{"events", "export"}, "Error: events export is not available yet for server-mode or proxied workspaces in this build\n"},
		{[]string{"config", "list"}, "Error: config is not available yet for server-mode or proxied workspaces in this build\n"},
		{[]string{"config", "get", "issue_prefix"}, "Error: config is not available yet for server-mode or proxied workspaces in this build\n"},
		{[]string{"config", "show"}, "Error: config is not available yet for server-mode or proxied workspaces in this build\n"},
		{[]string{"config", "validate"}, "Error: config is not available yet for server-mode or proxied workspaces in this build\n"},
		{[]string{"config", "drift"}, "Error: config is not available yet for server-mode or proxied workspaces in this build\n"},
	} {
		t.Run(refusal.args[0]+"-unsupported", func(t *testing.T) {
			cmd := exec.Command(candidate, refusal.args...)
			cmd.Dir = project.dir
			cmd.Env = bdProxiedEnv(project.dir)
			stdout, stderr, err := runCommandBuffers(t, cmd)
			exit, ok := err.(*exec.ExitError)
			if !ok || exit.ExitCode() != 1 || stdout.Len() != 0 || stderr.String() != refusal.stderr {
				t.Fatalf("unexpected unsupported-backend result: exit=%v stdout=%q stderr=%q", err, stdout.String(), stderr.String())
			}
		})
	}
	// The upstream proxy logs every connection, including the observer's SQL
	// connection. Its existing bytes must survive; all other files are exact.
	after := snapshotBeadsHXProxiedState(t, project)
	proxyLogAfter := readProxiedFile(t, filepath.Join(project.proxyRoot, proxy.LogFileName))
	if !strings.HasPrefix(proxyLogAfter, proxyLogBefore) {
		t.Fatal("upstream proxy log was truncated or rewritten")
	}
	if !reflect.DeepEqual(after, before) {
		t.Fatalf("BeadsHX proxied reads changed persistent or lifecycle state\nbefore: %#v\n after: %#v", before, after)
	}

	// Verify dolt_team_server: true identity checks end-to-end against live Dolt:
	// matching metadata._project_id succeeds identically to upstream; mismatched
	// project_id refuses identically to upstream.
	t.Run("team-server-identity", func(t *testing.T) {
		db := openProxiedDB(t, project)
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()

		var dbProjectID string
		err := db.QueryRowContext(ctx, "SELECT value FROM metadata WHERE `key` = ?", "_project_id").Scan(&dbProjectID)
		if errors.Is(err, sql.ErrNoRows) || (err == nil && dbProjectID == "") {
			dbProjectID = "bhxp-team-server-project-id"
			if _, execErr := db.ExecContext(ctx, "REPLACE INTO metadata (`key`, value) VALUES (?, ?)", "_project_id", dbProjectID); execErr != nil {
				t.Fatalf("seed metadata._project_id: %v", execErr)
			}
		} else if err != nil {
			t.Fatalf("read metadata._project_id: %v", err)
		}

		metadataPath := configfile.ConfigPath(project.beadsDir)
		rawMeta, err := os.ReadFile(metadataPath)
		if err != nil {
			t.Fatalf("read %s: %v", metadataPath, err)
		}
		var meta map[string]any
		if err := json.Unmarshal(rawMeta, &meta); err != nil {
			t.Fatalf("decode %s: %v", metadataPath, err)
		}
		writeMeta := func(projectID string) {
			t.Helper()
			meta["dolt_team_server"] = true
			meta["project_id"] = projectID
			encoded, err := json.MarshalIndent(meta, "", "  ")
			if err != nil {
				t.Fatalf("encode %s: %v", metadataPath, err)
			}
			if err := os.WriteFile(metadataPath, append(encoded, '\n'), 0600); err != nil {
				t.Fatalf("write %s: %v", metadataPath, err)
			}
		}

		t.Run("matching-project-id", func(t *testing.T) {
			writeMeta(dbProjectID)
			for _, tc := range []struct {
				name string
				args []string
			}{
				{"list", []string{"list", "--json", "--all"}},
				{"count", []string{"count", "--json"}},
			} {
				wantOut := runProxiedJSON(t, upstream, project, tc.args...)
				gotOut := runProxiedJSON(t, candidate, project, tc.args...)
				if !reflect.DeepEqual(gotOut, wantOut) {
					t.Fatalf("team-server %s differs from upstream\nwant: %#v\n got: %#v", tc.name, wantOut, gotOut)
				}
			}
		})

		t.Run("mismatched-project-id", func(t *testing.T) {
			writeMeta("mismatched-project-id-00000000")
			runFail := func(binary string) (int, string, string) {
				t.Helper()
				cmd := exec.Command(binary, "list", "--json", "--all")
				cmd.Dir = project.dir
				cmd.Env = bdProxiedEnv(project.dir)
				stdout, stderr, err := runCommandBuffers(t, cmd)
				exitErr, ok := err.(*exec.ExitError)
				if !ok {
					t.Fatalf("%s team-server mismatch expected non-zero exit, got err=%v stdout=%q stderr=%q",
						binary, err, stdout.String(), stderr.String())
				}
				return exitErr.ExitCode(), stdout.String(), stderr.String()
			}
			upCode, upStdout, upStderr := runFail(upstream)
			gotCode, gotStdout, gotStderr := runFail(candidate)
			if gotCode != upCode || gotStdout != upStdout || !strings.Contains(upStderr, "PROJECT IDENTITY MISMATCH") || !strings.Contains(gotStderr, "PROJECT IDENTITY MISMATCH") {
				t.Fatalf("team-server mismatch refusal differs\nupstream: exit=%d stdout=%q stderr=%q\ncandidate: exit=%d stdout=%q stderr=%q",
					upCode, upStdout, upStderr, gotCode, gotStdout, gotStderr)
			}
			if gotStderr != upStderr {
				t.Fatalf("team-server mismatch stderr differs\nwant:\n%s\ngot:\n%s", upStderr, gotStderr)
			}
		})
	})
}

func runProxiedJSON(t *testing.T, binary string, project proxiedProject, args ...string) any {
	t.Helper()
	cmd := exec.Command(binary, args...)
	cmd.Dir = project.dir
	cmd.Env = bdProxiedEnv(project.dir)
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

type beadshxProxiedState struct {
	Head        string
	WorkingHash string
	WorkingSet  []string
	ProxyPID    pidfile.PidFile
	Metadata    string
	ClientInfo  string
	WorkspaceFS []string
}

func snapshotBeadsHXProxiedState(t *testing.T, project proxiedProject) beadshxProxiedState {
	t.Helper()
	db := openProxiedDB(t, project)
	return beadshxProxiedState{
		Head:        proxiedHead(t, db),
		WorkingHash: proxiedWorkingHash(t, db),
		WorkingSet:  proxiedWorkingSet(t, db),
		ProxyPID:    readProxiedPID(t, project.proxyRoot),
		Metadata:    readProxiedFile(t, configfile.ConfigPath(project.beadsDir)),
		ClientInfo:  readProxiedFile(t, configfile.ProxiedServerClientInfoPath(project.beadsDir)),
		WorkspaceFS: proxiedPathSet(t, project.dir, filepath.Join(project.proxyRoot, proxy.LogFileName)),
	}
}

// Include uncommitted row values, not only the names of dirty tables.
func proxiedWorkingHash(t *testing.T, db *sql.DB) string {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var hash string
	if err := db.QueryRowContext(ctx, "SELECT DOLT_HASHOF_DB()").Scan(&hash); err != nil {
		t.Fatalf("read proxied working database hash: %v", err)
	}
	return hash
}

func proxiedHead(t *testing.T, db *sql.DB) string {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	var head string
	if err := db.QueryRowContext(ctx, "SELECT HASHOF('HEAD')").Scan(&head); err != nil {
		t.Fatalf("read proxied HEAD: %v", err)
	}
	return head
}

func proxiedWorkingSet(t *testing.T, db *sql.DB) []string {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	rows, err := db.QueryContext(ctx, "SELECT table_name, staged, status FROM dolt_status ORDER BY table_name, staged, status")
	if err != nil {
		t.Fatalf("read proxied working set: %v", err)
	}
	defer func() { _ = rows.Close() }()
	var values []string
	for rows.Next() {
		var table, status string
		var staged bool
		if err := rows.Scan(&table, &staged, &status); err != nil {
			t.Fatalf("scan proxied working set: %v", err)
		}
		values = append(values, table+"|"+status+"|"+map[bool]string{false: "unstaged", true: "staged"}[staged])
	}
	if err := rows.Err(); err != nil {
		t.Fatalf("iterate proxied working set: %v", err)
	}
	return values
}

func readProxiedPID(t *testing.T, root string) pidfile.PidFile {
	t.Helper()
	value, err := pidfile.Read(root, proxy.PIDFileName)
	if err != nil || value == nil {
		t.Fatalf("read existing proxy PID at %s: value=%v err=%v", root, value, err)
	}
	return *value
}

func readProxiedFile(t *testing.T, path string) string {
	t.Helper()
	value, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", path, err)
	}
	return string(value)
}

func proxiedPathSet(t *testing.T, root, appendOnlyLog string) []string {
	t.Helper()
	var paths []string
	err := filepath.WalkDir(root, func(path string, entry os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		relative, err := filepath.Rel(root, path)
		if err != nil {
			return err
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		value := relative + "|" + info.Mode().String()
		if info.Mode().IsRegular() && path != appendOnlyLog {
			content, err := os.ReadFile(path)
			if err != nil {
				return err
			}
			value += fmt.Sprintf("|%x", sha256.Sum256(content))
		} else if info.Mode()&os.ModeSymlink != 0 {
			target, err := os.Readlink(path)
			if err != nil {
				return err
			}
			value += "|" + target
		}
		paths = append(paths, value)
		return nil
	})
	if err != nil {
		t.Fatalf("snapshot paths under %s: %v", root, err)
	}
	sort.Strings(paths)
	return paths
}

func TestBeadsHXReadonlySnapshotDetectsContentChange(t *testing.T) {
	root := t.TempDir()
	path := filepath.Join(root, "config.yaml")
	if err := os.WriteFile(path, []byte("mode: before\n"), 0600); err != nil {
		t.Fatal(err)
	}
	before := proxiedPathSet(t, root, "")
	if err := os.WriteFile(path, []byte("mode: after!\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if reflect.DeepEqual(before, proxiedPathSet(t, root, "")) {
		t.Fatal("read-only snapshot missed a same-path, same-size content change")
	}
}
