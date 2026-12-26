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
	if len(all) < 12 {
		t.Fatalf("expected at least 12 M09 scenarios, got %d", len(all))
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
		steps := sc.EffectiveSteps()
		if len(steps) < 2 {
			t.Fatalf("scenario %s has fewer than 2 steps: %d", sc.Name, len(steps))
		}
		for _, st := range steps {
			if st.Name == "" || len(st.Args) == 0 {
				t.Fatalf("scenario %s has incomplete step: %+v", sc.Name, st)
			}
		}
		if len(sc.ReadbackChecks) == 0 {
			t.Fatalf("scenario %s missing readback checks", sc.Name)
		}
	}
	if !seen["lifecycle-stitched"] {
		t.Fatal("missing required lifecycle-stitched scenario")
	}

	// Verify lifecycle-stitched exercises the full stitched M09-11 flow.
	var stitched Scenario
	for _, sc := range all {
		if sc.Name == "lifecycle-stitched" {
			stitched = sc
		}
	}
	if len(stitched.EffectiveSteps()) < 9 {
		t.Fatalf("lifecycle-stitched should have at least 9 steps, got %d", len(stitched.EffectiveSteps()))
	}
	if len(stitched.ReadbackChecks) < 4 {
		t.Fatalf("lifecycle-stitched should have at least 4 final readback checks, got %d", len(stitched.ReadbackChecks))
	}

	// Verify expanded fault, stale-CAS, duplicate, and rollback probes.
	probes := DefaultFaultProbes()
	probeByName := make(map[string]FaultProbe, len(probes))
	for _, p := range probes {
		if p.Name == "" || p.Category == "" || p.MilestoneTask == "" || len(p.Args) == 0 {
			t.Fatalf("incomplete fault probe: %+v", p)
		}
		if _, dup := probeByName[p.Name]; dup {
			t.Fatalf("duplicate fault probe %q", p.Name)
		}
		probeByName[p.Name] = p
	}
	requiredProbes := []string{
		"readonly-label-add",
		"readonly-update",
		"missing-issue-update",
		"empty-label-add",
		"self-cycle-dep-add",
		"stale-if-status-update",
		"stale-if-assignee-update",
		"stale-unclaim-if-assignee",
		"duplicate-explicit-create",
		"idempotent-same-actor-claim",
		"conflict-other-actor-claim",
		"repeat-close-closed",
		"repeat-label-add",
		"repeat-dep-add",
		"rollback-invalid-parent-create",
		"rollback-invalid-metadata-update",
		"rollback-blocked-close",
		"rollback-invalid-dep-create",
	}
	for _, want := range requiredProbes {
		if _, ok := probeByName[want]; !ok {
			t.Fatalf("DefaultFaultProbes missing required probe %q", want)
		}
	}
	if probeByName["stale-if-status-update"].ExpectedExitCode != 13 {
		t.Fatalf("stale-if-status-update ExpectedExitCode=%d, want 13", probeByName["stale-if-status-update"].ExpectedExitCode)
	}
	if probeByName["stale-if-assignee-update"].ExpectedExitCode != 13 {
		t.Fatalf("stale-if-assignee-update ExpectedExitCode=%d, want 13", probeByName["stale-if-assignee-update"].ExpectedExitCode)
	}
	for _, zeroProbe := range []string{"idempotent-same-actor-claim", "repeat-close-closed", "repeat-label-add", "repeat-dep-add"} {
		if !probeByName[zeroProbe].AllowZeroExit {
			t.Fatalf("expected AllowZeroExit=true on %q", zeroProbe)
		}
	}

	// Verify qualification drills catalog.
	drills := DefaultQualificationDrills()
	drillByName := make(map[string]QualificationDrill, len(drills))
	for _, d := range drills {
		if d.Name == "" || d.Category == "" || d.MilestoneTask == "" || d.Description == "" {
			t.Fatalf("incomplete qualification drill: %+v", d)
		}
		drillByName[d.Name] = d
	}
	for _, want := range []string{"concurrent-claim-race", "export-import-roundtrip", "backup-restore-drill"} {
		if _, ok := drillByName[want]; !ok {
			t.Fatalf("DefaultQualificationDrills missing required drill %q", want)
		}
	}

	gotScenarios, gotDrills, err := SelectTargets("label-add,export-import-roundtrip,create-generated-id,label-add")
	if err != nil {
		t.Fatalf("SelectTargets failed: %v", err)
	}
	if len(gotScenarios) != 2 || gotScenarios[0].Name != "label-add" || gotScenarios[1].Name != "create-generated-id" {
		t.Fatalf("unexpected selected scenarios: %+v", gotScenarios)
	}
	if len(gotDrills) != 1 || gotDrills[0].Name != "export-import-roundtrip" {
		t.Fatalf("unexpected selected drills: %+v", gotDrills)
	}
	if _, err := SelectScenarios("nonexistent-scenario"); err == nil {
		t.Fatal("SelectScenarios accepted an unknown scenario")
	}

	var out, errBuf bytes.Buffer
	if code := runCLI(context.Background(), []string{"--list"}, &out, &errBuf); code != 0 {
		t.Fatalf("--list exited %d: %s", code, errBuf.String())
	}
	for _, want := range []string{
		"label-add",
		"create-generated-id",
		"claim-unclaim",
		"close-reopen",
		"lifecycle-stitched",
		"concurrent-claim-race",
		"export-import-roundtrip",
		"backup-restore-drill",
		"stale-if-assignee-update",
		"rollback-blocked-close",
	} {
		if !strings.Contains(out.String(), want) {
			t.Fatalf("--list output missing %q:\n%s", want, out.String())
		}
	}
}

func TestSummarySchemaAndVerdictEnforcement(t *testing.T) {
	validPass := Summary{
		SchemaVersion: 1,
		Verdict:       "PASS",
		Total:         2,
		Passed:        2,
		Failed:        0,
		Cases: []CaseResult{
			{Mode: ModeDifferential, Scenario: "lifecycle-stitched", Passed: true},
			{Mode: ModeFaultInjection, Scenario: "stale-if-status-update", Passed: true},
		},
	}
	if err := EnforcePassingSummary(validPass); err != nil {
		t.Fatalf("valid passing summary rejected: %v", err)
	}

	// Failing case with honest FAIL verdict fails EnforcePassingSummary.
	validFail := Summary{
		SchemaVersion: 1,
		Verdict:       "FAIL",
		Total:         2,
		Passed:        1,
		Failed:        1,
		Cases: []CaseResult{
			{Mode: ModeDifferential, Scenario: "lifecycle-stitched", Passed: true},
			{Mode: ModeFaultInjection, Scenario: "stale-if-status-update", Passed: false, FailureReason: "exit code mismatch"},
		},
	}
	if err := ValidateSummarySchema(validFail); err != nil {
		t.Fatalf("valid FAIL summary rejected by schema check: %v", err)
	}
	if err := EnforcePassingSummary(validFail); err == nil {
		t.Fatal("EnforcePassingSummary accepted a FAIL summary")
	}

	// Forged PASS verdict on a failing report is rejected.
	forgedPass := validFail
	forgedPass.Verdict = "PASS"
	if err := ValidateSummarySchema(forgedPass); err == nil {
		t.Fatal("ValidateSummarySchema accepted verdict=PASS with failed=1")
	}

	// Unexplained mismatch (passed=true with failureReason set) is rejected.
	unexplained := Summary{
		SchemaVersion: 1,
		Verdict:       "PASS",
		Total:         1,
		Passed:        1,
		Failed:        0,
		Cases: []CaseResult{
			{Mode: ModeDifferential, Scenario: "label-add", Passed: true, FailureReason: "unexplained diff ignored"},
		},
	}
	if err := ValidateSummarySchema(unexplained); err == nil {
		t.Fatal("ValidateSummarySchema accepted passed case with non-empty failureReason")
	}

	// Empty summary is rejected.
	empty := Summary{SchemaVersion: 1, Verdict: "PASS", Total: 0}
	if err := EnforcePassingSummary(empty); err == nil {
		t.Fatal("EnforcePassingSummary accepted 0-case report")
	}

	// ExpectFail summary cannot pass qualification enforcement.
	expFail := validPass
	expFail.ExpectFail = true
	if err := EnforcePassingSummary(expFail); err == nil {
		t.Fatal("EnforcePassingSummary accepted expectFail=true summary")
	}

	// Unsupported schemaVersion is rejected.
	badSchema := validPass
	badSchema.SchemaVersion = 99
	if err := ValidateSummarySchema(badSchema); err == nil {
		t.Fatal("ValidateSummarySchema accepted schemaVersion=99")
	}
}

func TestStrictFaultExitCodeMismatchRejected(t *testing.T) {
	env := setupFakeHarnessEnv(t)

	// Candidate exits 1 on stale-if-status-update while oracle exits 13.
	// Even with zero DB mutation and non-zero exit, strict parity MUST reject it.
	reportPath := filepath.Join(t.TempDir(), "exit-mismatch-report.json")
	var out, errBuf bytes.Buffer
	code := runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.wrongExitCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "label-add",
		"--modes", "fault-injection",
		"--report", reportPath,
	}, &out, &errBuf)
	if code == 0 {
		t.Fatalf("fault-injection unexpectedly passed when candidate returned wrong exit code:\n%s", out.String())
	}
	if !strings.Contains(out.String(), "exit code mismatch") {
		t.Fatalf("expected exit code mismatch diagnostic, got:\n%s", out.String())
	}
	summary := readSummary(t, reportPath)
	if summary.Verdict != "FAIL" || summary.Failed == 0 {
		t.Fatalf("expected FAIL summary, got: %+v", summary)
	}
	if err := EnforcePassingSummary(summary); err == nil {
		t.Fatal("EnforcePassingSummary unexpectedly passed exit-mismatch report")
	}

	// Also confirm direct probe with non-CAS distinct exit codes (oracle=2, candidate=1) fails.
	customOut := &bytes.Buffer{}
	_, err := runHarness(context.Background(), Config{
		OracleBin:       env.oracleBin,
		CandidateBin:    env.wrongExitCandidateBin,
		LogicalStateBin: env.logicalStateBin,
		GuardScript:     env.guardScript,
		Modes:           []Mode{ModeFaultInjection},
		FaultProbes: []FaultProbe{
			{Name: "custom-exit2", Category: "fault", MilestoneTask: "beadshx-m09-11", Args: []string{"--readonly", "update", "test-aaa", "--title", "exit2"}},
		},
	}, customOut)
	if err == nil {
		t.Fatalf("non-CAS distinct exit code (oracle=2 vs candidate=1) was not rejected:\n%s", customOut.String())
	}
	if !strings.Contains(customOut.String(), "oracle=2 candidate=1") {
		t.Fatalf("expected oracle=2 candidate=1 in output, got:\n%s", customOut.String())
	}
}

func TestHarnessPassesWithIdenticalStubsAndCatchesDivergence(t *testing.T) {
	env := setupFakeHarnessEnv(t)

	// 1. Full suite (lifecycle-stitched, all fault/CAS/duplicate/rollback probes,
	// and all 3 qualification drills) passes with identical stubs and honest binary roles.
	reportPath := filepath.Join(t.TempDir(), "pass-report.json")
	var out, errBuf bytes.Buffer
	code := runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.goodCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "label-add,create-generated-id,lifecycle-stitched,concurrent-claim-race,export-import-roundtrip,backup-restore-drill",
		"--report", reportPath,
	}, &out, &errBuf)
	if code != 0 {
		t.Fatalf("identical stubs failed (code %d):\nstdout:\n%s\nstderr:\n%s", code, out.String(), errBuf.String())
	}
	summary := readSummary(t, reportPath)
	if err := EnforcePassingSummary(summary); err != nil {
		t.Fatalf("EnforcePassingSummary failed on passing report: %v", err)
	}
	wantCases := 3*2 + len(DefaultFaultProbes()) + 3
	if summary.Passed != wantCases || summary.Failed != 0 || summary.Verdict != "PASS" {
		t.Fatalf("unexpected summary for identical stubs: %+v (want %d cases)", summary, wantCases)
	}
	// Verify backup-restore-drill recorded honest fallback binary role when candidate lacks backup.
	foundBackup := false
	for _, c := range summary.Cases {
		if c.Scenario == "backup-restore-drill" {
			foundBackup = true
			if !strings.Contains(c.BinaryRoles["backupSync"], "oracle") {
				t.Fatalf("expected honest oracle fallback role for backupSync, got: %+v", c.BinaryRoles)
			}
		}
	}
	if !foundBackup {
		t.Fatal("backup-restore-drill missing from report cases")
	}

	// 2. Candidate that fails mutating writes passes --expect-fail while refusal probes stay clean.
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
	if !redSummary.ExpectFail || redSummary.Failed != 0 || redSummary.Verdict != "PASS" {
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

	// 6. Candidate that lets BOTH concurrent claim contenders succeed is caught by concurrent-claim-race.
	out.Reset()
	errBuf.Reset()
	code = runCLI(context.Background(), []string{
		"--oracle", env.oracleBin,
		"--candidate", env.racyClaimCandidateBin,
		"--logical-state", env.logicalStateBin,
		"--guard", env.guardScript,
		"--scenarios", "concurrent-claim-race",
		"--modes", "qualification",
	}, &out, &errBuf)
	if code == 0 {
		t.Fatalf("concurrent-claim-race did not reject double-winner candidate:\n%s", out.String())
	}
	if !strings.Contains(out.String(), "expected strictly 1 concurrent claim winner") {
		t.Fatalf("expected concurrent winner error, got:\n%s", out.String())
	}
}

func TestNormalizeReadbackTextHandlesEventsAndLeadTime(t *testing.T) {
	evA := `[
		{"id":"uuid-2","issue_id":"test-life","event_type":"claimed","actor":"fixture","new_value":"{\"status\":\"in_progress\",\"updated_at\":\"2026-12-26T01:00:01Z\",\"row_lock\":111}","created_at":"2026-12-26T01:00:01Z"},
		{"id":"uuid-1","issue_id":"test-life","event_type":"created","actor":"fixture","created_at":"2026-12-26T01:00:01Z"}
	]`
	evB := `[
		{"id":"uuid-9","issue_id":"test-life","event_type":"created","actor":"fixture","created_at":"2026-12-26T01:00:02Z"},
		{"id":"uuid-8","issue_id":"test-life","event_type":"claimed","actor":"fixture","new_value":"{\"status\":\"in_progress\",\"updated_at\":\"2026-12-26T01:00:02Z\",\"row_lock\":222}","created_at":"2026-12-26T01:00:02Z"}
	]`
	if normalizeReadbackText(evA, "") != normalizeReadbackText(evB, "") {
		t.Fatalf("equivalent event arrays normalized differently:\nA=%s\nB=%s",
			normalizeReadbackText(evA, ""), normalizeReadbackText(evB, ""))
	}

	statusA := `{"schema_version":1,"summary":{"total_issues":3,"closed_issues":1,"average_lead_time_hours":0.000277}}`
	statusB := `{"schema_version":1,"summary":{"total_issues":3,"closed_issues":1,"average_lead_time_hours":0.000833}}`
	if normalizeReadbackText(statusA, "") != normalizeReadbackText(statusB, "") {
		t.Fatalf("status lead time normalization failed:\nA=%s\nB=%s",
			normalizeReadbackText(statusA, ""), normalizeReadbackText(statusB, ""))
	}
}

func TestZeroDomainMutationIgnoringCoord(t *testing.T) {
	dir := t.TempDir()
	pre := filepath.Join(dir, "pre.json")
	postCoordOnly := filepath.Join(dir, "post-coord.json")
	postMutated := filepath.Join(dir, "post-mutated.json")

	base := `{"tables":[{"name":"issues","columns":[{"name":"id"}],"rows":[["test-aaa"]]},{"name":"local_metadata","columns":[{"name":"key"},{"name":"value"}],"rows":[["bd_version","1.2.1"],["dependency-coordination/v1/dependencies/abc","111"]]}],"revision":{"commits":["c1"]}}`
	coord := `{"tables":[{"name":"issues","columns":[{"name":"id"}],"rows":[["test-aaa"]]},{"name":"local_metadata","columns":[{"name":"key"},{"name":"value"}],"rows":[["bd_version","1.2.1"],["dependency-coordination/v1/dependencies/abc","999"]]}],"revision":{"commits":["c1"]}}`
	mut := `{"tables":[{"name":"issues","columns":[{"name":"id"}],"rows":[["test-aaa"],["test-leak"]]},{"name":"local_metadata","columns":[{"name":"key"},{"name":"value"}],"rows":[["bd_version","1.2.1"],["dependency-coordination/v1/dependencies/abc","999"]]}],"revision":{"commits":["c1"]}}`

	for path, body := range map[string]string{pre: base, postCoordOnly: coord, postMutated: mut} {
		if err := os.WriteFile(path, []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := assertZeroDomainMutationIgnoringCoord(pre, postCoordOnly); err != nil {
		t.Fatalf("expected coord-only touch to pass: %v", err)
	}
	if err := assertZeroDomainMutationIgnoringCoord(pre, postMutated); err == nil {
		t.Fatal("expected domain mutation to fail")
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
	wrongExitCandidateBin      string
	racyClaimCandidateBin      string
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
actor="${BEADS_ACTOR:-fixture}"
readonly_flag=0

# Parse leading global flags (--readonly, --actor <name>, --dolt-auto-commit <mode>)
while [[ $# -gt 0 ]]; do
	case "$1" in
	--readonly)
		readonly_flag=1
		shift
		;;
	--actor)
		actor="$2"
		shift 2
		;;
	--dolt-auto-commit)
		shift 2
		;;
	*)
		break
		;;
	esac
done

cmd="${1:-}"
if [[ "$readonly_flag" == 1 ]]; then
	if [[ "$mode" == "leaky-fault" ]]; then
		printf 'LEAKED_WRITE\n' >>"$db"
	fi
	if [[ "$*" == *"exit2"* ]]; then
		if [[ "$mode" == "oracle" ]]; then
			echo "Error: read-only mode exit 2" >&2
			exit 2
		fi
		echo "Error: read-only mode exit 1" >&2
		exit 1
	fi
	echo "Error: read-only mode" >&2
	exit 1
fi

case "$cmd" in
init|config)
	touch "$db"
	printf 'op:%s\n' "$*" >>"$db"
	;;
create)
	if [[ "$mode" == "unported" ]]; then
		if [[ "$*" == *"--id test-aaa"* || "$*" == *"test-missing-parent-999"* || "$*" == *"test-missing-999"* ]]; then
			echo "Error: create refused" >&2
			exit 1
		fi
		echo "Error: unknown command \"create\" for \"bdhx\"" >&2
		exit 1
	fi
	if [[ "$*" == *"test-missing-parent-999"* || "$*" == *"test-missing-999"* ]]; then
		echo "Error: create invalid ref" >&2
		exit 1
	fi
	if [[ "$*" == *"--id test-aaa"* ]] && grep -Fq -- "--id test-aaa" "$db" 2>/dev/null; then
		echo "Error: already exists: test-aaa" >&2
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
	if [[ "${2:-}" == "add" && "${3:-}" == "test-aaa" && "${4:-}" == "smoke" ]]; then
		# Idempotent no-op when smoke already present in seed.
		if grep -Fq 'op:label add test-aaa smoke' "$db" 2>/dev/null; then
			printf '{"ok":true}\n'
			exit 0
		fi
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
	if [[ "${2:-}" == "list" ]]; then
		printf '[{"id":"test-aaa","dependency_type":"blocks"}]\n'
		exit 0
	fi
	if [[ "${2:-}" == "add" && "${3:-}" == "${4:-}" ]]; then
		echo "Error: self dependency" >&2
		exit 1
	fi
	if [[ "$mode" == "unported" ]]; then
		echo "Error: unknown command \"dep\" for \"bdhx\"" >&2
		exit 1
	fi
	if [[ "${2:-}" == "add" && "${3:-}" == "test-bbb" && "${4:-}" == "test-aaa" ]]; then
		if grep -Fq 'op:dep add test-bbb test-aaa' "$db" 2>/dev/null; then
			printf '{"ok":true}\n'
			exit 0
		fi
	fi
	printf 'op:%s\n' "$*" >>"$db"
	printf '{"ok":true}\n'
	;;
update)
	if [[ "${2:-}" == "test-missing-999" || "$*" == *"{not-valid-json"* ]]; then
		echo "Error: update refused" >&2
		exit 1
	fi
	if [[ "$*" == *"--if-status closed"* || "$*" == *"--if-assignee bob"* ]]; then
		if [[ "$mode" == "wrong-exit" ]]; then
			echo "Error: guard mismatch (wrong exit)" >&2
			exit 1
		fi
		echo "Error: guard mismatch" >&2
		exit 13
	fi
	if [[ "$*" == *"--claim"* ]]; then
		if [[ "$mode" == "unported" ]]; then
			echo "Error: unknown command \"update\" for \"bdhx\"" >&2
			exit 1
		fi
		if [[ "$mode" == "racy-claim" ]]; then
			printf 'claim:%s:%s\n' "${2:-}" "$actor" >>"$db"
			printf '{"ok":true}\n'
			exit 0
		fi
		# Atomic lock via mkdir for concurrent claim contention in tests.
		lockdir=".claim-lock"
		while ! mkdir "$lockdir" 2>/dev/null; do
			sleep 0.01
		done
		holder=""
		if [[ -f ".claimed-${2:-}" ]]; then
			holder="$(cat ".claimed-${2:-}")"
		fi
		if [[ -z "$holder" ]]; then
			printf '%s' "$actor" >".claimed-${2:-}"
			printf 'claim:%s:%s\n' "${2:-}" "$actor" >>"$db"
			rmdir "$lockdir"
			printf '[{"id":"%s","status":"in_progress","assignee":"%s","updated_at":"2026-12-16T00:00:00Z"}]\n' "${2:-}" "$actor"
			exit 0
		elif [[ "$holder" == "$actor" ]]; then
			rmdir "$lockdir"
			printf '[{"id":"%s","status":"in_progress","assignee":"%s","updated_at":"2026-12-16T00:00:00Z"}]\n' "${2:-}" "$actor"
			exit 0
		else
			rmdir "$lockdir"
			echo "Error: issue already claimed by $holder" >&2
			exit 1
		fi
	fi
	if [[ "$mode" == "unported" ]]; then
		echo "Error: unknown command \"update\" for \"bdhx\"" >&2
		exit 1
	fi
	printf 'op:%s\n' "$*" >>"$db"
	printf '[{"id":"%s","updated_at":"2026-12-16T00:00:00Z"}]\n' "${2:-}"
	;;
unclaim)
	if [[ "$*" == *"--if-assignee bob"* ]]; then
		echo "Error: unclaim assignee mismatch" >&2
		exit 1
	fi
	if [[ "$mode" == "unported" ]]; then
		echo "Error: unknown command \"unclaim\" for \"bdhx\"" >&2
		exit 1
	fi
	rm -f ".claimed-${2:-}"
	printf 'op:%s\n' "$*" >>"$db"
	printf '{"ok":true}\n'
	;;
close)
	if [[ "${2:-}" == "test-bbb" ]]; then
		echo "Error: cannot close blocked issue" >&2
		exit 1
	fi
	if [[ "$mode" == "unported" ]]; then
		echo "Error: unknown command \"close\" for \"bdhx\"" >&2
		exit 1
	fi
	if [[ -f ".closed-${2:-}" ]]; then
		printf '[{"id":"%s","status":"closed"}]\n' "${2:-}"
		exit 0
	fi
	touch ".closed-${2:-}"
	printf 'op:%s\n' "$*" >>"$db"
	printf '[{"id":"%s","status":"closed","closed_at":"2026-12-16T00:00:00Z"}]\n' "${2:-}"
	;;
reopen)
	rm -f ".closed-${2:-}"
	printf 'op:%s\n' "$*" >>"$db"
	printf '[{"id":"%s","status":"open"}]\n' "${2:-}"
	;;
export)
	# Deterministic JSONL snapshot of fake db.
	python3 -c '
import json, pathlib
p = pathlib.Path(".fake-db")
lines = p.read_text().splitlines() if p.exists() else []
print(json.dumps({"id":"snapshot","ops":lines,"row_lock":42}, sort_keys=True))
'
	;;
import)
	# Read JSONL from stdin and materialize into .fake-db.
	python3 -c '
import json, pathlib, sys
raw = sys.stdin.read().strip()
obj = json.loads(raw)
pathlib.Path(".fake-db").write_text("\n".join(obj["ops"]) + "\n")
'
	;;
backup)
	if [[ "$mode" != "oracle" ]]; then
		echo "Error: backup not registered" >&2
		exit 1
	fi
	case "${2:-}" in
	--help)
		printf 'bd backup init / sync / restore\n'
		;;
	init)
		printf '%s\n' "${3:-}" >".backup-dest"
		;;
	sync)
		dest="$(cat .backup-dest)"
		mkdir -p "$dest"
		cp -f "$db" "$dest/backup.db"
		if [[ -f ".claimed-test-bk1" ]]; then
			cp -f ".claimed-test-bk1" "$dest/claimed-test-bk1"
		fi
		;;
	restore)
		dest="${4:-${3:-}}"
		cp -f "$dest/backup.db" "$db"
		if [[ -f "$dest/claimed-test-bk1" ]]; then
			cp -f "$dest/claimed-test-bk1" ".claimed-test-bk1"
		fi
		;;
	*)
		exit 1
		;;
	esac
	;;
history)
	target="${2:-all}"
	holder="fixture"
	if [[ -f ".claimed-$target" ]]; then
		holder="$(cat ".claimed-$target")"
		printf '[{"id":"ev-1","issue_id":"%s","event_type":"claimed","actor":"%s","created_at":"2026-12-16T00:00:00Z"}]\n' "$target" "$holder"
	else
		printf '[{"id":"ev-1","issue_id":"%s","event_type":"created","actor":"fixture","created_at":"2026-12-16T00:00:00Z"}]\n' "$target"
	fi
	;;
show)
	target="${2:-all}"
	rev="12345"
	if [[ "$mode" == "good" ]]; then
		rev="67890"
	fi
	if [[ -f ".claimed-$target" ]]; then
		holder="$(cat ".claimed-$target")"
		printf '[{"id":"%s","status":"in_progress","assignee":"%s","updated_at":"2026-12-16T00:00:00Z","content_hash":"abc","revision":%s}]\n' "$target" "$holder" "$rev"
	else
		printf '[{"id":"%s","status":"open","updated_at":"2026-12-16T00:00:00Z","content_hash":"abc","revision":%s}]\n' "$target" "$rev"
	fi
	;;
list|ready)
	rev="12345"
	if [[ "$mode" == "good" ]]; then
		rev="67890"
	fi
	printf '[{"id":"all","updated_at":"2026-12-16T00:00:00Z","content_hash":"abc","revision":%s}]\n' "$rev"
	;;
status)
	lead="0.0001"
	if [[ "$mode" == "good" ]]; then
		lead="0.0009"
	fi
	printf '{"schema_version":1,"summary":{"total_issues":3,"closed_issues":1,"average_lead_time_hours":%s}}\n' "$lead"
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
		wrongExitCandidateBin:      makeFakeBD("bd-wrong-exit", "wrong-exit"),
		racyClaimCandidateBin:      makeFakeBD("bd-racy", "racy-claim"),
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
