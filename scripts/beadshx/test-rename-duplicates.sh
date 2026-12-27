#!/usr/bin/env bash
# Two-clone differential parity test for Slice 2 of BHX-M10-02:
#   - `bd rename <old> <new>`
#   - `bd rename-prefix <new-prefix>` (--dry-run, live, --json, prefix shortening, --repair)
#   - `bd duplicates` (detect, --dry-run, --auto-merge, --json, BD_JSON_ENVELOPE=1)
#   - `bd find-duplicates` / `bd find-dups` (mechanical, --threshold, --status, --limit, --json, --max-rows, --method)
#
# Compares bd-upstream vs bdhx stdout, stderr, exit codes, and full logical-state
# database exports across every table.
#
# Usage: test-rename-duplicates.sh [ORACLE [CANDIDATE]]
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
oracle="${1:-${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}}"
candidate="${2:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
guard="$repository_root/scripts/beadshx/assert-disposable-workspace.sh"

for binary in "$oracle" "$candidate"; do
	if [[ ! -x "$binary" ]]; then
		printf 'required binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-rename-dups.XXXXXX")"
trap 'rm -rf -- "$work_root"' EXIT
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE BEADS_MAX_ROWS ANTHROPIC_API_KEY MINIMAX_API_KEY
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp"
(
	cd "$repository_root"
	go build -mod=readonly -tags gms_pure_go -o "$work_root/bin/logical-state" ./scripts/beadshx/logical-state
	go build -mod=readonly -tags gms_pure_go -o "$work_root/bin/fixture-sql" ./scripts/beadshx/fixture-sql
)
logical_state="$work_root/bin/logical-state"
fixture_sql="$work_root/bin/fixture-sql"

run_isolated() {
	local dir="$1"
	shift
	(
		cd "$dir"
		env -i PATH="$PATH" HOME="$work_root/home" XDG_CONFIG_HOME="$work_root/config" \
			TMPDIR="$work_root/tmp" TZ=UTC BEADS_TELEMETRY_DISABLED=1 BEADS_NO_AUTO_FLUSH=1 \
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=rename-dups-tester "$@"
	)
}

init_fixture() {
	local dir="$1"
	local prefix="$2"
	mkdir -p "$dir"
	touch "$dir/.beadshx-disposable-fixture"
	"$guard" "$dir" >/dev/null
	(
		cd "$dir"
		git init -q
		git config user.name fixture
		git config user.email fixture@example.invalid
	)
	run_isolated "$dir" "$oracle" init --prefix "$prefix" --non-interactive --skip-agents --skip-hooks --quiet >/dev/null
}

compare_pair() {
	local pair="$1"
	local name="$2"
	shift 2
	local o_dir="$work_root/$pair-oracle"
	local c_dir="$work_root/$pair-candidate"
	local o_rc=0 c_rc=0
	run_isolated "$o_dir" "$oracle" "$@" >"$work_root/$pair-$name.oracle.out" 2>"$work_root/$pair-$name.oracle.err" </dev/null || o_rc=$?
	run_isolated "$c_dir" "$candidate" "$@" >"$work_root/$pair-$name.candidate.out" 2>"$work_root/$pair-$name.candidate.err" </dev/null || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s/%s: exit code oracle=%d candidate=%d\n' "$pair" "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stdout:\n%s\noracle stderr:\n%s\ncandidate stdout:\n%s\ncandidate stderr:\n%s\n' \
			"$(<"$work_root/$pair-$name.oracle.out")" "$(<"$work_root/$pair-$name.oracle.err")" \
			"$(<"$work_root/$pair-$name.candidate.out")" "$(<"$work_root/$pair-$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$pair-$name.oracle.out" "$work_root/$pair-$name.candidate.out" >&2; then
		printf 'FAIL %s/%s: stdout differs\n' "$pair" "$name" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$pair-$name.oracle.err" "$work_root/$pair-$name.candidate.err" >&2; then
		printf 'FAIL %s/%s: stderr differs\n' "$pair" "$name" >&2
		exit 1
	fi
}

# Upstream `cmd/bd/rename_prefix.go` prints detected multiple-prefix bullets by
# iterating an unsorted Go `map[string]int`. Sort only those bullet lines so
# differential comparison checks exact set equality without Go map-order flakes.
normalize_prefix_bullets() {
	python3 - "$1" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
lines = p.read_text(encoding="utf-8").splitlines(keepends=True)
out = []
i = 0
while i < len(lines):
    line = lines[i]
    out.append(line)
    i += 1
    if "Multiple prefixes detected in database:" in line:
        bullets = []
        while i < len(lines) and lines[i].startswith("  - "):
            bullets.append(lines[i])
            i += 1
        bullets.sort()
        out.extend(bullets)
p.write_text("".join(out), encoding="utf-8")
PY
}

compare_pair_repair() {
	local pair="$1"
	local name="$2"
	shift 2
	local o_dir="$work_root/$pair-oracle"
	local c_dir="$work_root/$pair-candidate"
	local o_rc=0 c_rc=0
	run_isolated "$o_dir" "$oracle" "$@" >"$work_root/$pair-$name.oracle.out" 2>"$work_root/$pair-$name.oracle.err" </dev/null || o_rc=$?
	run_isolated "$c_dir" "$candidate" "$@" >"$work_root/$pair-$name.candidate.out" 2>"$work_root/$pair-$name.candidate.err" </dev/null || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s/%s: exit code oracle=%d candidate=%d\n' "$pair" "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stdout:\n%s\noracle stderr:\n%s\ncandidate stdout:\n%s\ncandidate stderr:\n%s\n' \
			"$(<"$work_root/$pair-$name.oracle.out")" "$(<"$work_root/$pair-$name.oracle.err")" \
			"$(<"$work_root/$pair-$name.candidate.out")" "$(<"$work_root/$pair-$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$pair-$name.oracle.out" "$work_root/$pair-$name.candidate.out" >&2; then
		printf 'FAIL %s/%s: stdout differs\n' "$pair" "$name" >&2
		exit 1
	fi
	normalize_prefix_bullets "$work_root/$pair-$name.oracle.err"
	normalize_prefix_bullets "$work_root/$pair-$name.candidate.err"
	if ! diff -u "$work_root/$pair-$name.oracle.err" "$work_root/$pair-$name.candidate.err" >&2; then
		printf 'FAIL %s/%s: stderr differs\n' "$pair" "$name" >&2
		exit 1
	fi
}

compare_pair_env() {
	local pair="$1"
	local name="$2"
	local env_kv="$3"
	shift 3
	local o_dir="$work_root/$pair-oracle"
	local c_dir="$work_root/$pair-candidate"
	local o_rc=0 c_rc=0
	run_isolated "$o_dir" env "$env_kv" "$oracle" "$@" >"$work_root/$pair-$name.oracle.out" 2>"$work_root/$pair-$name.oracle.err" </dev/null || o_rc=$?
	run_isolated "$c_dir" env "$env_kv" "$candidate" "$@" >"$work_root/$pair-$name.candidate.out" 2>"$work_root/$pair-$name.candidate.err" </dev/null || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s/%s: exit code oracle=%d candidate=%d\n' "$pair" "$name" "$o_rc" "$c_rc" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$pair-$name.oracle.out" "$work_root/$pair-$name.candidate.out" >&2; then
		printf 'FAIL %s/%s: stdout differs\n' "$pair" "$name" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$pair-$name.oracle.err" "$work_root/$pair-$name.candidate.err" >&2; then
		printf 'FAIL %s/%s: stderr differs\n' "$pair" "$name" >&2
		exit 1
	fi
}

compare_logical_state() {
	local pair="$1"
	local since_ts="$2"
	local until_ts
	until_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	"$logical_state" export "$work_root/$pair-oracle" >"$work_root/$pair.oracle.state.json"
	"$logical_state" export "$work_root/$pair-candidate" >"$work_root/$pair.candidate.state.json"
	"$logical_state" compare \
		--rules commit-hash,run-time,derived-row-id,random-token \
		--baseline "$work_root/$pair.base.state.json" \
		--since "$since_ts" \
		--until "$until_ts" \
		"$work_root/$pair.oracle.state.json" \
		"$work_root/$pair.candidate.state.json"
}

# ---------------------------------------------------------------------------
# Suite 1: `bd rename` (help, validation, readonly, live durable+wisp+deps+refs)
# ---------------------------------------------------------------------------
init_fixture "$work_root/rename-seed" "rn"
run_isolated "$work_root/rename-seed" "$oracle" create "Target issue" --id rn-1 --type task --priority 2 -d "Original body" --labels alpha,beta >/dev/null
run_isolated "$work_root/rename-seed" "$oracle" create "Referencing issue" --id rn-2 --type task --priority 2 -d "Depends on rn-1 and keeps rn-10" --notes "See rn-1" >/dev/null
run_isolated "$work_root/rename-seed" "$oracle" create "Sibling rn-10" --id rn-10 --type task --priority 2 >/dev/null
run_isolated "$work_root/rename-seed" "$oracle" create "Wisp target" --id rn-w1 --type task --ephemeral >/dev/null
run_isolated "$work_root/rename-seed" "$oracle" dep add rn-2 rn-1 >/dev/null
run_isolated "$work_root/rename-seed" "$oracle" dep add rn-1 rn-10 >/dev/null
"$logical_state" export "$work_root/rename-seed" >"$work_root/rename.base.state.json"
cp -a "$work_root/rename-seed" "$work_root/rename-oracle"
cp -a "$work_root/rename-seed" "$work_root/rename-candidate"

since_rename="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
compare_pair rename help rename --help
compare_pair rename missing-args rename
compare_pair rename one-arg rename rn-1
compare_pair rename too-many-args rename rn-1 rn-auth extra
compare_pair rename same-id rename rn-1 rn-1
compare_pair rename bad-format rename rn-1 INVALID
compare_pair rename not-found rename rn-missing rn-auth
compare_pair rename already-exists rename rn-1 rn-2
compare_pair rename readonly --readonly rename rn-1 rn-auth
compare_pair rename live-durable rename rn-1 rn-auth
compare_pair rename live-wisp rename rn-w1 rn-wisp
compare_logical_state rename "$since_rename"

# ---------------------------------------------------------------------------
# Suite 2: `bd rename-prefix` (--dry-run, live, --json, shortening, --repair)
# ---------------------------------------------------------------------------
init_fixture "$work_root/prefix-seed" "long-proj"
run_isolated "$work_root/prefix-seed" "$oracle" create "First task" --id long-proj-1 --type task --priority 2 -d "See long-proj-2" >/dev/null
run_isolated "$work_root/prefix-seed" "$oracle" create "Second task" --id long-proj-2 --type task --priority 2 -d "Blocks long-proj-1" >/dev/null
run_isolated "$work_root/prefix-seed" "$oracle" dep add long-proj-1 long-proj-2 >/dev/null
"$logical_state" export "$work_root/prefix-seed" >"$work_root/prefix.base.state.json"
cp -a "$work_root/prefix-seed" "$work_root/prefix-oracle"
cp -a "$work_root/prefix-seed" "$work_root/prefix-candidate"

since_prefix="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
compare_pair prefix help rename-prefix --help
compare_pair prefix missing-args rename-prefix
compare_pair prefix invalid-prefix rename-prefix 123bad
compare_pair prefix same-prefix rename-prefix long-proj-
compare_pair prefix readonly-live --readonly rename-prefix long-
compare_pair prefix readonly-dry-run --readonly rename-prefix long- --dry-run
compare_pair prefix dry-run rename-prefix long- --dry-run
compare_pair prefix live-shorten-json rename-prefix long- --json
compare_logical_state prefix "$since_prefix"

# Multi-prefix repair suite
init_fixture "$work_root/repair-seed" "mtg"
run_isolated "$work_root/repair-seed" "$oracle" create "Good prefix issue" --id mtg-1 --type task --priority 2 >/dev/null
run_isolated "$work_root/repair-seed" "$oracle" create "Corrupt prefix issue A" --id mtg-2 --type task --priority 2 -d "Refs mtg-3" >/dev/null
run_isolated "$work_root/repair-seed" "$oracle" create "Corrupt prefix issue B" --id mtg-3 --type task --priority 2 >/dev/null
printf "UPDATE issues SET id = 'old-1' WHERE id = 'mtg-2';\nUPDATE issues SET id = 'legacy-2' WHERE id = 'mtg-3';\nUPDATE issues SET description = 'Refs legacy-2' WHERE id = 'old-1';\n" | TZ=UTC "$fixture_sql" "$work_root/repair-seed" >/dev/null
"$logical_state" export "$work_root/repair-seed" >"$work_root/repair.base.state.json"
cp -a "$work_root/repair-seed" "$work_root/repair-oracle"
cp -a "$work_root/repair-seed" "$work_root/repair-candidate"

since_repair="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
compare_pair_repair repair refuse-without-flag rename-prefix mtg-
compare_pair_repair repair refuse-without-flag-json rename-prefix mtg- --json
compare_pair_repair repair dry-run rename-prefix mtg- --repair --dry-run
compare_pair_repair repair live-json rename-prefix mtg- --repair --json
compare_logical_state repair "$since_repair"

# ---------------------------------------------------------------------------
# Suite 3: `bd duplicates` & `bd find-duplicates` / `find-dups`
# ---------------------------------------------------------------------------
init_fixture "$work_root/dups-seed" "dp"
run_isolated "$work_root/dups-seed" "$oracle" create "Auth & Login Bug" --id dp-1 --type bug --priority 1 -d "OAuth token refresh crashes on retry" >/dev/null
run_isolated "$work_root/dups-seed" "$oracle" create "Auth & Login Bug" --id dp-2 --type bug --priority 2 -d "OAuth token refresh crashes on retry" >/dev/null
run_isolated "$work_root/dups-seed" "$oracle" create "Child of dup source" --id dp-child --type task --priority 2 >/dev/null
run_isolated "$work_root/dups-seed" "$oracle" dep add dp-child dp-2 --type parent-child >/dev/null
run_isolated "$work_root/dups-seed" "$oracle" create "Blocker dependent on winner" --id dp-dep --type task --priority 2 -d "Tracks dp-1" >/dev/null
run_isolated "$work_root/dups-seed" "$oracle" dep add dp-dep dp-1 >/dev/null
run_isolated "$work_root/dups-seed" "$oracle" create "Auth & Login Crash" --id dp-3 --type bug --priority 2 -d "OAuth token refresh fails on retry" >/dev/null
run_isolated "$work_root/dups-seed" "$oracle" create "Unrelated footer styling" --id dp-4 --type task --priority 3 -d "Adjust footer CSS padding" >/dev/null
"$logical_state" export "$work_root/dups-seed" >"$work_root/dups.base.state.json"
cp -a "$work_root/dups-seed" "$work_root/dups-oracle"
cp -a "$work_root/dups-seed" "$work_root/dups-candidate"

since_dups="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
compare_pair dups duplicates-help duplicates --help
compare_pair dups find-dups-help find-duplicates --help
compare_pair dups find-dups-alias-help find-dups --help

# Exact duplicates detection (human, JSON, envelope, dry-run, readonly refusal)
compare_pair dups detect-human duplicates
compare_pair dups detect-json duplicates --json
compare_pair_env dups detect-envelope BD_JSON_ENVELOPE=1 duplicates --json
compare_pair dups dry-run duplicates --dry-run
compare_pair dups auto-merge-dry-run duplicates --auto-merge --dry-run
compare_pair dups auto-merge-dry-run-json duplicates --auto-merge --dry-run --json
compare_pair dups readonly-auto-merge --readonly duplicates --auto-merge

# Mechanical find-duplicates & alias find-dups (before auto-merge closes dp-2)
compare_pair dups find-mech-human find-duplicates
compare_pair dups find-mech-alias find-dups --threshold 0.4 --limit 5
compare_pair dups find-mech-json find-duplicates --threshold 0.4 --json
compare_pair_env dups find-mech-envelope BD_JSON_ENVELOPE=1 find-duplicates --threshold 0.4 --json
compare_pair dups find-status find-duplicates -s open -n 2 --json
compare_pair dups find-invalid-method find-duplicates --method bogus --json
compare_pair dups find-ai-no-key find-duplicates --method ai --json
compare_pair dups find-bad-threshold find-duplicates --threshold nope
compare_pair dups find-neg-max-rows find-duplicates --max-rows -1
compare_pair dups find-max-rows-exceeded find-duplicates --max-rows 2

# Live --auto-merge (reparents dp-child -> dp-1, closes dp-2, links dp-2 -> dp-1)
compare_pair dups auto-merge-live duplicates --auto-merge --json
compare_pair dups after-merge-none duplicates
compare_pair dups after-merge-none-json duplicates --json
compare_logical_state dups "$since_dups"

# ---------------------------------------------------------------------------
# Suite 4: `bd rename` journal snapshot parity (`is_blocked`, `metadata`, `external_ref`)
# ---------------------------------------------------------------------------
init_fixture "$work_root/jrn-seed" "jrn"
run_isolated "$work_root/jrn-seed" "$oracle" create "Blocker" --id jrn-blk --type task --priority 1 >/dev/null
run_isolated "$work_root/jrn-seed" "$oracle" create "Blocked issue" --id jrn-1 --type task --priority 2 --external-ref "gh-77" --metadata '{"tier":"gold"}' >/dev/null
run_isolated "$work_root/jrn-seed" "$oracle" dep add jrn-1 jrn-blk >/dev/null
"$logical_state" export "$work_root/jrn-seed" >"$work_root/jrn.base.state.json"
cp -a "$work_root/jrn-seed" "$work_root/jrn-oracle"
cp -a "$work_root/jrn-seed" "$work_root/jrn-candidate"

since_jrn="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
o_rc=0 c_rc=0
run_isolated "$work_root/jrn-oracle" env BD_EVENTS_JOURNAL=1 BD_EVENTS_JOURNAL_AUTO_PRUNE=0 "$oracle" rename jrn-1 jrn-renamed >"$work_root/jrn.oracle.out" 2>"$work_root/jrn.oracle.err" </dev/null || o_rc=$?
run_isolated "$work_root/jrn-candidate" env BD_EVENTS_JOURNAL=1 BD_EVENTS_JOURNAL_AUTO_PRUNE=0 "$candidate" rename jrn-1 jrn-renamed >"$work_root/jrn.candidate.out" 2>"$work_root/jrn.candidate.err" </dev/null || c_rc=$?
test "$o_rc" -eq "$c_rc"
diff -u "$work_root/jrn.oracle.out" "$work_root/jrn.candidate.out" >&2
diff -u "$work_root/jrn.oracle.err" "$work_root/jrn.candidate.err" >&2
compare_logical_state jrn "$since_jrn"
grep -Fq 'is_blocked\":true' "$work_root/jrn.candidate.state.json" || {
	printf 'FAIL: rename journal snapshot missing is_blocked:true\n' >&2
	exit 1
}

printf 'BeadsHX rename & duplicates differential parity: PASS\n'
