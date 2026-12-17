#!/usr/bin/env bash
# End-to-end two-clone differential verification for BHX-M09-03:
# proves mutation commands (`label add`) resolve simple, hierarchical
# (including the cafetera-o0sg dotted grandparent/parent/grandchild regression),
# partial, ambiguous, missing, and wisp IDs identically to `show` and to
# `bd-upstream`, with zero partial writes on ambiguity or miss.
#
# Usage: test-write-resolution.sh [BDHX [ORACLE]]
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
candidate="${1:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
oracle="${2:-${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}}"
guard="$repository_root/scripts/beadshx/assert-disposable-workspace.sh"

for binary in "$candidate" "$oracle"; do
	if [[ ! -x "$binary" ]]; then
		printf 'required binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"
oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-write-resolution.XXXXXX")"
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null
cleanup() {
	rm -rf -- "$work_root"
}
trap cleanup EXIT

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp" "$work_root/seed"
(
	cd "$repository_root"
	go build -mod=readonly -tags gms_pure_go -o "$work_root/bin/logical-state" ./scripts/beadshx/logical-state
)
logical_state="$work_root/bin/logical-state"

run_isolated() {
	local dir="$1"
	shift
	(
		cd "$dir"
		env -i PATH="$PATH" HOME="$work_root/home" XDG_CONFIG_HOME="$work_root/config" \
			TMPDIR="$work_root/tmp" TZ=UTC BEADS_TELEMETRY_DISABLED=1 BEADS_NO_AUTO_FLUSH=1 \
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=resolution-tester "$@"
	)
}

touch "$work_root/seed/.beadshx-disposable-fixture"
"$guard" "$work_root/seed" >/dev/null
(
	cd "$work_root/seed"
	git init -q
	git config user.name fixture
	git config user.email fixture@example.invalid
)

# Seed simple, hierarchical (cafetera-o0sg dotted tree), ambiguous, and wisp issues.
run_isolated "$work_root/seed" "$oracle" init --prefix test --non-interactive --skip-agents --skip-hooks --quiet >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Simple target" --id test-a1b2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Hierarchical root" --id test-4vzs --type epic --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Hierarchical parent" --id test-4vzs.71 --type task --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Human decision grandchild" --id test-4vzs.71.1 --type task --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Hierarchical sibling" --id test-4vzs.72 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Ambiguous one" --id test-amb1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Ambiguous two" --id test-amb2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Wisp target" --id test-wisp-q7za --type task --ephemeral --json >/dev/null
"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"

cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

compare_cmd() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stderr:\n%s\ncandidate stderr:\n%s\n' "$(<"$work_root/$name.oracle.err")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" >&2; then
		printf 'FAIL %s: stdout differs\n' "$name" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.err" "$work_root/$name.candidate.err" >&2; then
		printf 'FAIL %s: stderr differs\n' "$name" >&2
		exit 1
	fi
}

assert_show_matches_mutation() {
	local input="$1" expected_id="$2"
	local shown
	shown="$(run_isolated "$work_root/candidate-clone" "$candidate" show "$input" --json | jq -er '.[0].id')"
	if [[ "$shown" != "$expected_id" ]]; then
		printf 'FAIL show("%s") resolved to %s, expected %s\n' "$input" "$shown" "$expected_id" >&2
		exit 1
	fi
}

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# 1. Hierarchical grandchild (exact + unprefixed) — cafetera-o0sg regression shape.
assert_show_matches_mutation "test-4vzs.71.1" "test-4vzs.71.1"
compare_cmd hier-grandchild-full label add test-4vzs.71.1 human --json
assert_show_matches_mutation "4vzs.71.1" "test-4vzs.71.1"
compare_cmd hier-grandchild-bare label add 4vzs.71.1 responded --json

# 2. Hierarchical parent & root must NOT collide with dotted children.
assert_show_matches_mutation "test-4vzs.71" "test-4vzs.71"
compare_cmd hier-parent-exact label add test-4vzs.71 parent-only --json
assert_show_matches_mutation "4vzs" "test-4vzs"
compare_cmd hier-root-bare label add 4vzs root-only --json

# 3. Simple partial ID resolution matches show.
assert_show_matches_mutation "a1b" "test-a1b2"
compare_cmd simple-partial label add a1b via-partial --json

# 4. Partial wisp ID resolution matches show.
assert_show_matches_mutation "q7z" "test-wisp-q7za"
compare_cmd wisp-partial label add q7z wisp-tag --json

# 5. Ambiguous IDs (simple + hierarchical) refuse identically with zero writes.
compare_cmd ambiguous-simple-human label add amb denied
compare_cmd ambiguous-simple-json label add amb denied --json
compare_cmd ambiguous-hier-json label add 4vzs.7 denied --json
compare_cmd batch-second-ambiguous label add test-a1b2 amb denied --json

# 6. Missing / invalid IDs refuse identically with zero writes.
compare_cmd missing-id-human label add test-missing denied
compare_cmd missing-id-json label add test-missing denied --json
compare_cmd truncated-prefix-json label add test- denied --json

# 7. Verify isolation: grandchild labels did NOT leak to parent/root and vice versa.
compare_cmd verify-root-labels label list test-4vzs --json
compare_cmd verify-parent-labels label list test-4vzs.71 --json
compare_cmd verify-grandchild-labels label list test-4vzs.71.1 --json
compare_cmd verify-simple-labels label list test-a1b2 --json
compare_cmd verify-wisp-labels label list test-wisp-q7za --json

until_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

"$logical_state" export "$work_root/oracle-clone" >"$work_root/oracle.state.json"
"$logical_state" export "$work_root/candidate-clone" >"$work_root/candidate.state.json"
"$logical_state" compare \
	--rules commit-hash,run-time,derived-row-id,random-token \
	--baseline "$work_root/base.state.json" \
	--since "$since" \
	--until "$until_ts" \
	"$work_root/oracle.state.json" \
	"$work_root/candidate.state.json"

echo "Write-resolution two-clone parity (BHX-M09-03): PASS"
