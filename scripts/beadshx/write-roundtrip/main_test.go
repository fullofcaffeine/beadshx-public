package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestScenarioCatalogIntegrity(t *testing.T) {
	all := AllScenarios()
	if len(all) < 10 {
		t.Fatalf("expected at least 10 M09 scenarios, got %d", len(all))
	}
	seen := map[string]bool{}
	for _, sc := range all {
		if sc.Name == "" || sc.MilestoneTask == "" || sc.Description == "" {
			t.Fatalf("incomplete scenario metadata: %+v", sc)
		}
		if seen[sc.Name] {
			t.Fatalf("duplicate scenario name %q", sc.Name)
		}
		seen[sc.Name] = true
		if len(sc.PrimaryStep.Args) == 0 || len(sc.FollowUpStep.Args) == 0 {
			t.Fatalf("scenario %s missing primary or follow-up args", sc.Name)
		}
		if len(sc.ReadbackChecks) == 0 {
			t.Fatalf("scenario %s missing readback checks", sc.Name)
		}
	}

	got, err := SelectScenarios("label-add,create-generated-id,label-add")
	if err != nil {
		t.Fatalf("SelectScenarios failed: %v", err)
	}
	if len(got) != 2 || got[0].Name != "label-add" || got[1].Name != "create-generated-id" {
		t.Fatalf("unexpected selected scenarios: %+v", got)
	}
	if _, err := SelectScenarios("nonexistent-scenario"); err == nil {
		t.Fatal("SelectScenarios accepted an unknown scenario")
	}

	var out, errBuf bytes.Buffer
	if code := runCLI(context.Background(), []string{"--list"}, &out, &errBuf); code != 0 {
		t.Fatalf("--list exited %d: %s", code, errBuf.String())
	}
	for _, want := range []string{"label-add", "create-generated-id", "claim-unclaim", "close-reopen"} {
		if !strings.Contains(out.String(), want) {
			t.Fatalf("--list output missing %q:\n%s", want, out.String())
		}
	}
}

func TestHarnessPassesWithIdenticalStubsAndCatchesDivergence(t *testing.T) {
	env := setupFakeHarnessEnv(t)

	// 1. Identical oracle and candidate stubs pass differential, roundtrip, and fault-injection.
	reportPath := filepath.Join(t.TempDir(), "pass-report.json")
	var out, errBuf bytes.Buffer
	code := runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.goodCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "label-add,create-generated-id",
		"--report", reportPath,
	}, &out, &errBuf)
	if code != 0 {
		t.Fatalf("identical stubs failed (code %d):\nstdout:\n%s\nstderr:\n%s", code, out.String(), errBuf.String())
	}
	summary := readSummary(t, reportPath)
	wantCases := 2*2 + len(DefaultFaultProbes())
	if summary.Passed != wantCases || summary.Failed != 0 {
		t.Fatalf("unexpected summary for identical stubs: %+v", summary)
	}

	// 2. Candidate that fails mutating writes passes --expect-fail while fault-injection stays clean.
	out.Reset()
	errBuf.Reset()
	redReportPath := filepath.Join(t.TempDir(), "red-report.json")
	code = runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.unportedCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "label-add",
		"--expect-fail",
		"--report", redReportPath,
	}, &out, &errBuf)
	if code != 0 {
		t.Fatalf("--expect-fail with unported candidate failed (code %d):\nstdout:\n%s\nstderr:\n%s", code, out.String(), errBuf.String())
	}
	redSummary := readSummary(t, redReportPath)
	if !redSummary.ExpectFail || redSummary.Failed != 0 {
		t.Fatalf("unexpected red-baseline summary: %+v", redSummary)
	}

	// 3. --expect-fail FAILS when a mutating scenario unexpectedly passes (forces promotion).
	out.Reset()
	errBuf.Reset()
	code = runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.goodCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "label-add",
		"--modes", "differential",
		"--expect-fail",
	}, &out, &errBuf)
	if code == 0 {
		t.Fatalf("--expect-fail unexpectedly exited 0 when scenario passed:\n%s", out.String())
	}

	// 4. Candidate that diverges in logical DB state is caught by differential and roundtrip.
	out.Reset()
	errBuf.Reset()
	code = runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.divergentStateCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "label-add",
		"--modes", "differential,roundtrip",
	}, &out, &errBuf)
	if code == 0 {
		t.Fatalf("divergent logical state was not caught:\n%s", out.String())
	}
	if !strings.Contains(out.String(), "logical-state diff") || !strings.Contains(out.String(), "logical state differs") {
		t.Fatalf("expected logical-state diff reports in stdout:\n%s", out.String())
	}

	// 5. Candidate that mutates state during a failed write is caught by fault-injection.
	out.Reset()
	errBuf.Reset()
	code = runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.leakyFaultCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "label-add",
		"--modes", "fault-injection",
	}, &out, &errBuf)
	if code == 0 {
		t.Fatalf("fault-injection did not catch state mutation on failed write:\n%s", out.String())
	}
	if !strings.Contains(out.String(), "mutated logical database state") {
		t.Fatalf("expected fault-injection mutation message, got:\n%s", out.String())
	}
}

func TestDisposableGuardRefusalIsEnforced(t *testing.T) {
	env := setupFakeHarnessEnv(t)
	rejectGuard := writeExecScript(t, filepath.Join(t.TempDir(), "reject-guard.sh"), `#!/usr/bin/env bash
echo "refusing non-disposable workspace" >&2
exit 1
`)
	var out, errBuf bytes.Buffer
	code := runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.goodCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", rejectGuard,
		"--scenarios", "label-add",
	}, &out, &errBuf)
	if code == 0 {
		t.Fatal("harness ran even though disposable guard rejected the workspace")
	}
	if !strings.Contains(errBuf.String(), "disposable workspace guard rejected") {
		t.Fatalf("expected disposable guard error, got:\n%s", errBuf.String())
	}
}

type fakeEnv struct {
	oracleBin                  string
	goodCandidateBin           string
	unportedCandidateBin       string
	divergentStateCandidateBin string
	leakyFaultCandidateBin     string
	logicalStateBin            string
	guardScript                string
}

func setupFakeHarnessEnv(t *testing.T) fakeEnv {
	t.Helper()
	binDir := t.TempDir()

	guard := writeExecScript(t, filepath.Join(binDir, "guard.sh"), `#!/usr/bin/env bash
set -euo pipefail
test -f "$1/.beadshx-disposable-fixture"
`)

	logicalState := writeExecScript(t, filepath.Join(binDir, "logical-state.sh"), `#!/usr/bin/env bash
set -euo pipefail
cmd="$1"
shift
case "$cmd" in
export)
	ws="$1"
	if [[ -f "$ws/.fake-db" ]]; then
		cat "$ws/.fake-db"
	else
		printf 'empty\n'
	fi
	;;
compare)
	rules=""
	while [[ $# -gt 2 ]]; do
		case "$1" in
		--rules) rules="$2"; shift 2 ;;
		--since|--until|--baseline|--max) shift 2 ;;
		*) shift ;;
		esac
	done
	left="$1"
	right="$2"
	if [[ "$rules" == *generated-id* ]]; then
		sed 's/test-gen-[a-z0-9]*/test-<generated-1:4>/g' "$left" >"$left.norm"
		sed 's/test-gen-[a-z0-9]*/test-<generated-1:4>/g' "$right" >"$right.norm"
		if cmp -s "$left.norm" "$right.norm"; then
			exit 0
		fi
		diff -u "$left.norm" "$right.norm" || true
		exit 1
	fi
	if cmp -s "$left" "$right"; then
		exit 0
	fi
	diff -u "$left" "$right" || true
	exit 1
	;;
esac
`)

	makeFakeBD := func(name, mode string) string {
		script := `#!/usr/bin/env bash
set -euo pipefail
mode="` + mode + `"
db=".fake-db"
if [[ "${1:-}" == "--readonly" ]]; then
	if [[ "$mode" == "leaky-fault" ]]; then
		printf 'LEAKED_WRITE\n' >>"$db"
	fi
	echo "Error: read-only mode" >&2
	exit 1
fi
case "${1:-}" in
init|config)
	touch "$db"
	printf 'op:%s\n' "$*" >>"$db"
	;;
create)
	if [[ "$mode" == "unported" ]]; then
		echo "Error: unknown command \"create\" for \"bdhx\"" >&2
		exit 1
	fi
	if [[ "$*" == *"--silent"* ]]; then
		id="test-gen-${mode:0:3}1"
		printf 'create:%s:%s\n' "$id" "$2" >>"$db"
		printf '%s\n' "$id"
	else
		printf 'op:%s\n' "$*" >>"$db"
		printf '{"id":"test-id","created_at":"2026-12-16T00:00:00Z"}\n'
	fi
	;;
label)
	if [[ "${2:-}" == "list" ]]; then
		printf '["smoke"]\n'
		exit 0
	fi
	if [[ "${4:-}" == "," ]]; then
		if [[ "$mode" == "leaky-fault" ]]; then
			printf 'LEAKED_EMPTY_LABEL\n' >>"$db"
		fi
		echo "Error: empty label" >&2
		exit 1
	fi
	if [[ "$mode" == "unported" ]]; then
		echo "Error: unknown command \"label\" for \"bdhx\"" >&2
		exit 1
	fi
	if [[ "$mode" == "divergent-state" ]]; then
		printf 'op:divergent:%s\n' "$*" >>"$db"
	else
		printf 'op:%s\n' "$*" >>"$db"
	fi
	printf '{"ok":true}\n'
	;;
comments)
	if [[ "${2:-}" == "add" ]]; then
		if [[ "$mode" == "unported" ]]; then
			echo "Error: unknown command \"comments\" for \"bdhx\"" >&2
			exit 1
		fi
		printf 'op:%s\n' "$*" >>"$db"
		printf '{"id":"c1","author":"fixture","text":"ok","created_at":"2026-12-16T00:00:00Z"}\n'
	else
		printf '[{"id":"c1","author":"fixture","text":"ok","created_at":"2026-12-16T00:00:00Z"}]\n'
	fi
	;;
dep)
	if [[ "${2:-}" == "add" && "${3:-}" == "${4:-}" ]]; then
		echo "Error: self dependency" >&2
		exit 1
	fi
	printf 'op:%s\n' "$*" >>"$db"
	;;
update)
	if [[ "${2:-}" == "test-missing-999" || "$*" == *"--if-status closed"* ]]; then
		echo "Error: update refused" >&2
		exit 1
	fi
	printf 'op:%s\n' "$*" >>"$db"
	printf '{"ok":true}\n'
	;;
show|list|ready|status)
	rev="12345"
	if [[ "$mode" == "good" ]]; then
		rev="67890"
	fi
	printf '[{"id":"%s","updated_at":"2026-12-16T00:00:00Z","content_hash":"abc","revision":%s}]\n' "${2:-all}" "$rev"
	;;
*)
	echo "Error: unknown command" >&2
	exit 1
	;;
esac
`
		return writeExecScript(t, filepath.Join(binDir, name), script)
	}

	return fakeEnv{
		oracleBin:                  makeFakeBD("bd-oracle", "oracle"),
		goodCandidateBin:           makeFakeBD("bd-good", "good"),
		unportedCandidateBin:       makeFakeBD("bd-unported", "unported"),
		divergentStateCandidateBin: makeFakeBD("bd-divergent", "divergent-state"),
		leakyFaultCandidateBin:     makeFakeBD("bd-leaky", "leaky-fault"),
		logicalStateBin:            logicalState,
		guardScript:                guard,
	}
}

func writeExecScript(t *testing.T, path, content string) string {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o700); err != nil {
		t.Fatalf("write %s: %v", path, err)
	}
	return path
}

func readSummary(t *testing.T, path string) Summary {
	t.Helper()
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read summary %s: %v", path, err)
	}
	var s Summary
	if err := json.Unmarshal(raw, &s); err != nil {
		t.Fatalf("decode summary %s: %v", path, err)
	}
	return s
}
