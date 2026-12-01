#!/usr/bin/env bash
# Tests the case selector and the failure evidence bundles of scripts/beadshx/test-parity-smoke.sh
# (BHX-M06-08).
#
# 1. A selection that names an unknown family stops before the suite builds anything.
# 2. A selection of exact scenario IDs and one pattern, in every family, runs the database seed and
#    exactly the selected cases. An entry that selects no case fails the run at its end, and that
#    failure, which is outside every case, writes no bundle.
# 3. A candidate that prints one more line for `count --json` makes the selected case fail. The
#    failure writes bundle/<case>/ in the kept test root and copies it to BEADSHX_PARITY_EVIDENCE.
#    The bundle holds the case facts, the outputs, the diffs, the locks and replay.sh, and passes the
#    privacy check with no machine-local value in it.
# 4. replay.sh, run from a copy of the bundle with an empty HOME after the failed run's test root is
#    deleted, runs only that case again and reproduces the same mismatch. With the real candidate it
#    reports that the case passes.
#
# Usage: test-parity-bundle.sh [ORACLE] [CANDIDATE]
set -euo pipefail
umask 022

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
suite="$repository_root/scripts/beadshx/test-parity-smoke.sh"
oracle="${1:-$repository_root/build/bin/bd-upstream}"
candidate="${2:-$repository_root/build/bin/bdhx}"
for binary in "$oracle" "$candidate"; do
	if [[ ! -x "$binary" ]]; then
		printf 'parity binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-parity-bundle.XXXXXX")"
cleanup() {
	local status=$?
	if [[ "$status" -ne 0 ]]; then
		printf 'parity bundle test failed (exit %s); disposable evidence retained: %s\n' "$status" "$scratch" >&2
		return "$status"
	fi
	find "$scratch" -mindepth 1 -delete
	rmdir "$scratch"
}
trap cleanup EXIT

fail() {
	printf 'parity bundle test: %s\n' "$*" >&2
	exit 1
}

# Usage: run_suite LOG LIMIT-SECONDS COMMAND...
# Runs COMMAND with its output in LOG, and stops it with TERM when it runs longer than the limit.
run_suite() {
	local log="$1" limit="$2" pid watchdog status=0
	shift 2
	"$@" >"$log" 2>&1 &
	pid=$!
	(
		for ((second = 0; second < limit; second++)); do
			sleep 1
			kill -0 "$pid" 2>/dev/null || exit 0
		done
		printf 'parity bundle test: stopping a run that took longer than %s s\n' "$limit" >&2
		kill -TERM "$pid" 2>/dev/null || true
	) &
	watchdog=$!
	wait "$pid" || status=$?
	wait "$watchdog" 2>/dev/null || true
	return "$status"
}

# The case IDs that a suite log starts, in order.
started_cases() {
	sed -n 's/^parity \[[0-9]*s\]: START \([a-z-]*\/.*\)$/\1/p' "$1"
}

# The case IDs that a suite log passes, in order.
passed_cases() {
	sed -n 's/^parity \[[0-9]*s\]: PASS \([a-z-]*\/.*\)$/\1/p' "$1"
}

sha256_of() {
	shasum -a 256 "$1" | cut -d ' ' -f 1
}

# 1. An unknown family fails at once, before the tools build and the seed.
status=0
run_suite "$scratch/unknown-family.log" 120 \
	env TMPDIR="$scratch" BEADSHX_PARITY_CASE='nowhere/where' "$suite" "$oracle" "$candidate" || status=$?
[[ "$status" -eq 2 ]] || fail "an unknown family exited $status, want 2 (log: $scratch/unknown-family.log)"
grep -Fq "BEADSHX_PARITY_CASE names an unknown family: nowhere/where" "$scratch/unknown-family.log" ||
	fail "an unknown family did not name the entry"
[[ -z "$(started_cases "$scratch/unknown-family.log")" ]] || fail 'an unknown family started cases'
[[ -z "$(find "$scratch" -maxdepth 1 -name 'beadshx-parity-smoke.*' -print -quit)" ]] ||
	fail 'an unknown family left a test root'

# 2. Exact IDs of each family, one pattern, and one entry that selects nothing. Commas, spaces and
#    line feeds all separate the entries.
mkdir -p "$scratch/select"
selection='no-workspace/where, store-failure/missing-embedded/info
database/count-json,candidate-only/count-shared-server-unported extension/check_snapshot_extension
terminal/oracle-json-legacy  no-workspace/count_invalid_priority_m*
database/no-such-case'
status=0
run_suite "$scratch/select.log" 1800 \
	env TMPDIR="$scratch/select" BEADSHX_PARITY_CASE="$selection" BEADSHX_PARITY_EVIDENCE="$scratch/select-evidence" \
	"$suite" "$oracle" "$candidate" || status=$?
[[ "$status" -eq 1 ]] || fail "the selection run exited $status, want 1 (log: $scratch/select.log)"
grep -Fq 'parity selection: no case matches database/no-such-case' "$scratch/select.log" ||
	fail 'the selection run did not name the entry that selects no case'
grep -Fq 'START database fixture setup' "$scratch/select.log" || fail 'the selection run did not build the seed'
pattern_count=0
while IFS= read -r case_id; do
	passed_cases "$scratch/select.log" | grep -Fxq "$case_id" || fail "selected case $case_id did not pass"
	case "$case_id" in
	no-workspace/where | store-failure/missing-embedded/info | database/count-json | \
		candidate-only/count-shared-server-unported | extension/check_snapshot_extension | terminal/oracle-json-legacy) ;;
	no-workspace/count_invalid_priority_m*) pattern_count=$((pattern_count + 1)) ;;
	*) fail "the selection run started a case that it does not select: $case_id" ;;
	esac
done < <(started_cases "$scratch/select.log")
for case_id in no-workspace/where store-failure/missing-embedded/info database/count-json \
	candidate-only/count-shared-server-unported extension/check_snapshot_extension terminal/oracle-json-legacy; do
	[[ "$(started_cases "$scratch/select.log" | grep -Fxc "$case_id")" -eq 1 ]] ||
		fail "the selection run did not start $case_id once"
done
[[ "$pattern_count" -ge 2 ]] || fail "the pattern selected $pattern_count cases, want at least 2"
[[ ! -e "$scratch/select-evidence/bundle" ]] || fail 'a failure outside every case wrote a bundle'

# 3. A candidate that prints one more line for count --json.
mkdir -p "$scratch/bin" "$scratch/fault"
drift_candidate="$scratch/bin/bdhx-drift"
{
	printf '#!/usr/bin/env bash\ncandidate=%q\n' "$candidate"
	cat <<'WRAPPER'
# Runs bdhx, and prints one more stdout line for count --json.
if [[ "$*" == 'count --json' ]]; then
	status=0
	"$candidate" "$@" || status=$?
	printf 'injected drift\n'
	exit "$status"
fi
exec "$candidate" "$@"
WRAPPER
} >"$drift_candidate"
chmod +x "$drift_candidate"
case_id=database/state-unchanged-count-json
status=0
run_suite "$scratch/fault.log" 1800 \
	env TMPDIR="$scratch/fault" BEADSHX_PARITY_CASE="$case_id" BEADSHX_PARITY_EVIDENCE="$scratch/fault-evidence" \
	"$suite" "$oracle" "$drift_candidate" || status=$?
[[ "$status" -eq 1 ]] || fail "the drifted case exited $status, want 1 (log: $scratch/fault.log)"
grep -Fq 'state-unchanged-count-json stdout differs from upstream after the work-path normalizers' "$scratch/fault.log" ||
	fail 'the drifted case did not fail on its stdout'
grep -Fq "parity: evidence bundle of $case_id: " "$scratch/fault.log" || fail 'the failure did not name its bundle'
fault_root="$(find "$scratch/fault" -mindepth 1 -maxdepth 1 -name 'beadshx-parity-smoke.*' -print -quit)"
[[ -n "$fault_root" ]] || fail 'the failed run did not keep its test root'
bundle="$scratch/fault-evidence/bundle/$case_id"
[[ -d "$bundle" ]] || fail "the failure did not copy its bundle to the evidence directory: $bundle"
diff -r "$fault_root/bundle/$case_id" "$bundle" >/dev/null || fail 'the evidence copy differs from the bundle in the test root'
for file in case.json locks.json replay.sh outputs/normalizers outputs/oracle.stdout outputs/candidate.stdout \
	outputs/oracle.stderr outputs/candidate.stderr outputs/oracle.normalized outputs/candidate.normalized \
	outputs/oracle.stderr.normalized outputs/candidate.stderr.normalized outputs/before.state.json \
	outputs/oracle.state.json outputs/candidate.state.json outputs/oracle.state.report outputs/candidate.state.report \
	diff/normalized.diff diff/stdout.diff; do
	[[ -f "$bundle/$file" ]] || fail "the bundle has no $file"
done
[[ -x "$bundle/replay.sh" ]] || fail 'replay.sh is not executable'
[[ ! -e "$bundle/diff/stderr.diff" ]] || fail 'the bundle has a diff of two equal stderr outputs'
grep -Fxq '+injected drift' "$bundle/diff/normalized.diff" || fail 'the stdout diff does not show the drift'
[[ "$(tail -n 1 "$bundle/outputs/candidate.stdout")" == 'injected drift' ]] || fail 'the raw candidate stdout is not the run output'
jq -e --arg id "$case_id" --arg oracle "$(sha256_of "$oracle")" --arg candidate "$(sha256_of "$drift_candidate")" \
	--arg commit "$(git -C "$repository_root" rev-parse HEAD)" --arg suite "$(sha256_of "$suite")" '
	.schemaVersion == 1 and .id == $id and .family == "database" and .exitStatus == 1 and
	.comparison == "exact" and .normalizers == {stderr: "work-path,log-time", stdout: "work-path"} and
	.setup.real_database_logical_state == "unchanged" and .setup.real_database_beads_mode == "700" and
	(.suite.line | type) == "number" and (.suite.site | startswith("compare_real_database_state state-unchanged-count-json")) and
	.suite.sha256 == $suite and .repository.commit == $commit and
	.binaries.oracle.sha256 == $oracle and .binaries.candidate.sha256 == $candidate and
	(.binaries.oracle.identity | startswith("bd version 1.2.1")) and (.binaries.candidate.identity | startswith("BeadsHX")) and
	.sides.oracle.argv == ["count", "--json"] and .sides.candidate.argv == ["count", "--json"] and
	(.sides.candidate.environment | index("BEADS_ACTOR=fixture") != null) and
	(.sides.candidate.environment | index("HOME=<candidate-home>") != null) and
	(.sides.oracle.environment | index("HOME=<oracle-home>") != null) and
	.sides.candidate.cwd == "<test-root>/real-database-state-unchanged-count-json/candidate-state/work" and
	.harness.selection == [$id] and (.harness.inheritedVariables | type) == "array"' \
	"$bundle/case.json" >/dev/null ||
	fail "case.json does not hold the case facts: $(cat "$bundle/case.json")"
jq -e --arg stdout "$(sha256_of "$bundle/outputs/candidate.stdout")" '
	.sides.candidate.program == "<candidate>" and .sides.oracle.program == "<oracle>" and
	(.redactions | index("<test-root>") != null) and (.redactions | index("<home>") != null) and
	[.files[] | select(.path == "outputs/candidate.stdout") | .sha256] == [$stdout] and
	all(.files[]; (.sha256 | test("^[0-9a-f]{64}$")))' "$bundle/case.json" >/dev/null ||
	fail "case.json does not name the programs, redactions and files: $(cat "$bundle/case.json")"
jq -e '.lane == "parity-smoke" and (.sourceLocks | type) == "object" and (.toolchainLocks | type) == "object"' \
	"$bundle/locks.json" >/dev/null || fail 'locks.json does not hold the locks'
# No value from this machine: its HOME, the scratch and test roots, the repository and the host name.
machine_values=("$HOME" "$(cd "$HOME" && pwd -P)" "$scratch" "$(cd "$scratch" && pwd -P)" "$repository_root")
host="$(hostname)"
if [[ "${#host}" -ge 4 && "$host" != localhost ]]; then
	machine_values+=("$host")
fi
for value in "${machine_values[@]}"; do
	if grep -rFq -e "$value" "$bundle"; then
		fail 'the bundle holds a machine-local value'
	fi
done
python3 "$repository_root/scripts/beadshx/check_local_paths_staged.py" --repository "$repository_root" \
	--tree "$bundle" >/dev/null || fail 'the bundle does not pass the privacy check'

# 4. Replay from a copy of the bundle, with the failed test root gone and an empty HOME.
mkdir -p "$scratch/clean/home" "$scratch/replay"
cp -R "$bundle" "$scratch/clean/bundle"
find "$fault_root" -mindepth 1 -delete
rmdir "$fault_root"
go_environment=(GOENV="$(go env GOENV)" GOCACHE="$(go env GOCACHE)" GOMODCACHE="$(go env GOMODCACHE)"
	GOPATH="$(go env GOPATH)")
status=0
run_suite "$scratch/replay.log" 1800 \
	env HOME="$scratch/clean/home" "${go_environment[@]}" TMPDIR="$scratch/replay" BEADSHX_REPOSITORY="$repository_root" \
	BEADSHX_PARITY_EVIDENCE="$scratch/replay-evidence" "$scratch/clean/bundle/replay.sh" "$oracle" "$drift_candidate" ||
	status=$?
[[ "$status" -eq 1 ]] || fail "the replay exited $status, want 1 (log: $scratch/replay.log)"
grep -Fxq "replay: $case_id failed again (exit 1); the mismatch reproduces" "$scratch/replay.log" ||
	fail 'the replay did not report the mismatch'
[[ "$(started_cases "$scratch/replay.log")" == "$case_id" ]] || fail 'the replay ran other cases'
replayed="$scratch/replay-evidence/bundle/$case_id"
cmp -s "$bundle/diff/normalized.diff" "$replayed/diff/normalized.diff" || fail 'the replay found another stdout difference'
[[ "$(jq -S '.sides, .setup, .normalizers, .binaries' "$bundle/case.json")" == \
	"$(jq -S '.sides, .setup, .normalizers, .binaries' "$replayed/case.json")" ]] || fail 'the replay ran another case'
status=0
run_suite "$scratch/replay-pass.log" 1800 \
	env TMPDIR="$scratch/replay" BEADSHX_REPOSITORY="$repository_root" BEADSHX_PARITY_EVIDENCE="$scratch/replay-pass-evidence" \
	"$scratch/clean/bundle/replay.sh" "$oracle" "$candidate" || status=$?
[[ "$status" -eq 0 ]] || fail "the replay with the real candidate exited $status, want 0 (log: $scratch/replay-pass.log)"
grep -Fxq "replay: $case_id passes; the mismatch does not reproduce" "$scratch/replay-pass.log" ||
	fail 'the passing replay did not report the pass'
grep -Fq 'replay: the candidate is not the binary that the bundle records' "$scratch/replay-pass.log" ||
	fail 'the passing replay did not note the other candidate'
[[ ! -e "$scratch/replay-pass-evidence/bundle" ]] || fail 'a passing replay wrote a bundle'
printf 'parity case selector and evidence bundles: PASS\n'
