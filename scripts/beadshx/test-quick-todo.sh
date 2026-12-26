#!/usr/bin/env bash
# Two-clone differential parity test for `bd q` and `bd todo`
# (`todo`, `todo add`, `todo list`, `todo done`, beadshx-m10-03):
# compares bd-upstream vs bdhx across help, parse/flag errors, --readonly
# refusals, empty-list null JSON, deterministic list/done parity (sorting,
# truncation, --all, multi-ID partial failure exit 0, --reason HTML escaping,
# BD_JSON_ENVELOPE=1 non-wrapping), bd q (basic, multi-word, -p/-t/-l,
# --parent child ID & label inheritance, missing parent, --json/--quiet),
# bd todo add (human, --quiet, -p/-d, --json), last-touched non-mutation,
# --dolt-auto-commit batch, and full logical-state comparison across all tables.
#
# Usage: test-quick-todo.sh [ORACLE [CANDIDATE]]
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

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-quick-todo.XXXXXX")"
trap 'rm -rf -- "$work_root"' EXIT
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp" "$work_root/empty-seed" "$work_root/seed"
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
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=qt-tester "$@"
	)
}

init_repo() {
	local dir="$1"
	local prefix="$2"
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

normalize_json_issue() {
	python3 - "$1" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
if not text.strip():
    sys.exit(0)
obj = json.loads(text)
def scrub(v):
    if isinstance(v, dict):
        for k in list(v.keys()):
            if k in ("id", "created_at", "updated_at"):
                v[k] = f"<{k.upper()}>"
            else:
                scrub(v[k])
    elif isinstance(v, list):
        for item in v:
            scrub(item)
scrub(obj)
p.write_text(json.dumps(obj, indent=2, sort_keys=False) + "\n", encoding="utf-8")
PY
}

compare_pair() {
	local oracle_dir="$1"
	local candidate_dir="$2"
	local name="$3"
	local mode="$4" # exact | id-only | created-human | json-issue
	shift 4
	local o_rc=0 c_rc=0
	run_isolated "$oracle_dir" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" </dev/null || o_rc=$?
	run_isolated "$candidate_dir" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" </dev/null || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stdout:\n%s\noracle stderr:\n%s\ncandidate stdout:\n%s\ncandidate stderr:\n%s\n' \
			"$(<"$work_root/$name.oracle.out")" "$(<"$work_root/$name.oracle.err")" \
			"$(<"$work_root/$name.candidate.out")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.err" "$work_root/$name.candidate.err" >&2; then
		printf 'FAIL %s: stderr differs\n' "$name" >&2
		exit 1
	fi
	case "$mode" in
	exact)
		if ! diff -u "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" >&2; then
			printf 'FAIL %s: stdout differs\n' "$name" >&2
			exit 1
		fi
		;;
	id-only)
		local o_id c_id
		o_id="$(<"$work_root/$name.oracle.out")"
		c_id="$(<"$work_root/$name.candidate.out")"
		if [[ ! "$o_id" =~ ^qt-[0-9a-z]{3,8}$ || ! "$c_id" =~ ^qt-[0-9a-z]{3,8}$ ]]; then
			printf 'FAIL %s: expected single hash ID, got oracle=%q candidate=%q\n' "$name" "$o_id" "$c_id" >&2
			exit 1
		fi
		# Verify exact single trailing newline and no extra lines.
		if [[ "$(wc -l <"$work_root/$name.oracle.out" | tr -d ' ')" != "1" || "$(wc -l <"$work_root/$name.candidate.out" | tr -d ' ')" != "1" ]]; then
			printf 'FAIL %s: expected 1 line output\n' "$name" >&2
			exit 1
		fi
		;;
	created-human)
		sed -E 's/^Created qt-[0-9a-z]{3,8}: /Created <ID>: /' "$work_root/$name.oracle.out" >"$work_root/$name.oracle.norm"
		sed -E 's/^Created qt-[0-9a-z]{3,8}: /Created <ID>: /' "$work_root/$name.candidate.out" >"$work_root/$name.candidate.norm"
		if ! diff -u "$work_root/$name.oracle.norm" "$work_root/$name.candidate.norm" >&2; then
			printf 'FAIL %s: normalized stdout differs\n' "$name" >&2
			exit 1
		fi
		;;
	json-issue)
		# Verify raw HTML escapes before json.loads normalizes them.
		local o_raw c_raw
		o_raw="$(sed -E 's/"(id|created_at|updated_at)": "[^"]*"/"\1": "<NORM>"/g' "$work_root/$name.oracle.out")"
		c_raw="$(sed -E 's/"(id|created_at|updated_at)": "[^"]*"/"\1": "<NORM>"/g' "$work_root/$name.candidate.out")"
		if [[ "$o_raw" != "$c_raw" ]]; then
			diff -u <(printf '%s\n' "$o_raw") <(printf '%s\n' "$c_raw") >&2 || true
			printf 'FAIL %s: raw JSON output differs\n' "$name" >&2
			exit 1
		fi
		normalize_json_issue "$work_root/$name.oracle.out"
		normalize_json_issue "$work_root/$name.candidate.out"
		if ! diff -u "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" >&2; then
			printf 'FAIL %s: normalized JSON differs\n' "$name" >&2
			exit 1
		fi
		;;
	*)
		printf 'unknown compare mode: %s\n' "$mode" >&2
		exit 2
		;;
	esac
}

# Phase 0: Empty workspace parity (empty list -> "No TODOs found" and "null\n").
init_repo "$work_root/empty-seed" qt
cp -a "$work_root/empty-seed" "$work_root/empty-oracle"
cp -a "$work_root/empty-seed" "$work_root/empty-candidate"

compare_pair "$work_root/empty-oracle" "$work_root/empty-candidate" empty-todo exact todo
compare_pair "$work_root/empty-oracle" "$work_root/empty-candidate" empty-todo-list exact todo list
compare_pair "$work_root/empty-oracle" "$work_root/empty-candidate" empty-todo-json exact todo --json
compare_pair "$work_root/empty-oracle" "$work_root/empty-candidate" empty-todo-list-json exact todo list --json
compare_pair "$work_root/empty-oracle" "$work_root/empty-candidate" empty-todo-readonly exact --readonly todo
compare_pair "$work_root/empty-oracle" "$work_root/empty-candidate" empty-todo-list-readonly exact --readonly todo list

# Phase 1: Seeded deterministic workspace for help, diagnostics, list, done, and q --parent.
init_repo "$work_root/seed" qt
run_isolated "$work_root/seed" "$oracle" create "Parent epic" --id qt-epic --type epic --priority 1 -l team-q,inherited --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Natural ten task" --id qt-e.10 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Natural four task" --id qt-e.4 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "High priority <alpha> & beta task with a very long title exceeding forty bytes" --id qt-1 --type task --priority 0 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Bug excluded from todo" --id qt-bug1 --type bug --priority 0 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Completed task" --id qt-done0 --type task --priority 3 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" close qt-done0 --reason "Already done" >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Close target one" --id qt-t1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Close target two" --id qt-t2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Close target three" --id qt-t3 --type task --priority 2 --json >/dev/null
# Remove last-touched from seed so we can assert `bd q` never creates it.
rm -f "$work_root/seed/.beads/last-touched"

"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"
cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

compare_cmd() {
	compare_pair "$work_root/oracle-clone" "$work_root/candidate-clone" "$@"
}

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Help pages (both --help and help <topic>).
compare_cmd q-help exact q --help
compare_cmd todo-help exact todo --help
compare_cmd todo-add-help exact todo add --help
compare_cmd todo-list-help exact todo list --help
compare_cmd todo-done-help exact todo done --help
compare_cmd help-q exact help q
compare_cmd help-todo exact help todo
compare_cmd help-todo-add exact help todo add
compare_cmd help-todo-list exact help todo list
compare_cmd help-todo-done exact help todo done

# Parse, flag, and read-only diagnostics.
compare_cmd q-no-args exact q
compare_cmd q-unknown-label-flag exact q --label foo "Bad flag"
compare_cmd q-bad-priority exact q -p high "Bad prio"
compare_cmd q-bad-priority-json exact q -p high "Bad prio" --json
compare_cmd q-readonly exact --readonly q "Blocked"
compare_cmd q-readonly-json exact --readonly q "Blocked" --json
compare_cmd q-missing-parent exact q "Orphan" --parent qt-doesnotexist
compare_cmd q-missing-parent-json exact q "Orphan" --parent qt-doesnotexist --json
compare_cmd todo-bad-all-on-root exact todo --all
compare_cmd todo-bad-all-before-list exact todo --all list
compare_cmd todo-add-no-args exact todo add
compare_cmd todo-add-p2-int-fail exact todo add -p P2 "Int flag rejects P2"
compare_cmd todo-add-prio-oob exact todo add -p 9 "Out of range"
compare_cmd todo-add-readonly exact --readonly todo add "Blocked"
compare_cmd todo-add-readonly-json exact --readonly todo add "Blocked" --json
compare_cmd todo-done-no-args exact todo done
compare_cmd todo-done-bad-short-r exact todo done -r "Bad" qt-t1
compare_cmd todo-done-readonly exact --readonly todo done qt-t1
compare_cmd todo-done-readonly-json exact --readonly todo done qt-t1 --json

# Deterministic bd todo / todo list (human, --all, --json, extra args ignored).
compare_cmd todo-bare-human exact todo
compare_cmd todo-bare-extra-arg exact todo ignored-extra
compare_cmd todo-list-human exact todo list
compare_cmd todo-list-extra-arg exact todo list ignored-extra
compare_cmd todo-list-all-human exact todo list --all
compare_cmd todo-bare-json exact todo --json
compare_cmd todo-list-json exact todo list --json
compare_cmd todo-list-all-json exact todo list --all --json

# Verify BD_JSON_ENVELOPE=1 does NOT wrap todo list --json or emit deprecation stderr.
o_rc=0 c_rc=0
run_isolated "$work_root/oracle-clone" env BD_JSON_ENVELOPE=1 "$oracle" todo list --json >"$work_root/todo-list-env.oracle.out" 2>"$work_root/todo-list-env.oracle.err" </dev/null || o_rc=$?
run_isolated "$work_root/candidate-clone" env BD_JSON_ENVELOPE=1 "$candidate" todo list --json >"$work_root/todo-list-env.candidate.out" 2>"$work_root/todo-list-env.candidate.err" </dev/null || c_rc=$?
test "$o_rc" -eq "$c_rc"
diff -u "$work_root/todo-list-env.oracle.out" "$work_root/todo-list-env.candidate.out" >&2
diff -u "$work_root/todo-list-env.oracle.err" "$work_root/todo-list-env.candidate.err" >&2

# Deterministic bd todo done (single human, multi partial-failure exit 0, all-missing null JSON, --reason HTML escape).
compare_cmd todo-done-single-human exact todo done qt-t1
compare_cmd todo-done-multi-partial-json exact todo done qt-t2 qt-missing-1 qt-t3 --reason "Shipped <v1&2>" --json
compare_cmd todo-done-all-missing-json exact todo done qt-missing-only --json
compare_cmd todo-done-already-closed exact todo done qt-t1

# Deterministic bd q --parent (child ID qt-epic.1 + inherited labels + own label).
compare_cmd q-parent-child exact q "Quick child" --parent qt-epic -l own,extra --json --quiet

# Phase 2: Hash-generated bd q and bd todo add mutations + logical-state parity.
compare_cmd q-basic id-only q "Basic quick capture"
compare_cmd q-multi-word-flags id-only q Multi word title -p P1 -t feat -l alpha,beta -l gamma --json --quiet
compare_cmd q-batch-deferred id-only --dolt-auto-commit batch q "Deferred batch quick"

# Confirm `bd q` did not create `.beads/last-touched` on either clone.
if [[ -e "$work_root/oracle-clone/.beads/last-touched" || -e "$work_root/candidate-clone/.beads/last-touched" ]]; then
	printf 'FAIL q-last-touched: unexpected .beads/last-touched file\n' >&2
	exit 1
fi

compare_cmd todo-add-human created-human todo add Buy groceries --quiet
compare_cmd todo-add-multi-word created-human todo add Multi word todo item -p 1 -d "Detailed notes"
compare_cmd todo-add-json json-issue todo add "JSON <todo> & item" -p 0 -d "Desc <x&y>" --json

# Verify BD_JSON_ENVELOPE=1 does NOT wrap todo add --json or emit deprecation stderr.
o_rc=0 c_rc=0
run_isolated "$work_root/oracle-clone" env BD_JSON_ENVELOPE=1 "$oracle" todo add "Envelope check <tag>" --json >"$work_root/todo-add-env.oracle.out" 2>"$work_root/todo-add-env.oracle.err" </dev/null || o_rc=$?
run_isolated "$work_root/candidate-clone" env BD_JSON_ENVELOPE=1 "$candidate" todo add "Envelope check <tag>" --json >"$work_root/todo-add-env.candidate.out" 2>"$work_root/todo-add-env.candidate.err" </dev/null || c_rc=$?
test "$o_rc" -eq "$c_rc"
diff -u "$work_root/todo-add-env.oracle.err" "$work_root/todo-add-env.candidate.err" >&2
normalize_json_issue "$work_root/todo-add-env.oracle.out"
normalize_json_issue "$work_root/todo-add-env.candidate.out"
diff -u "$work_root/todo-add-env.oracle.out" "$work_root/todo-add-env.candidate.out" >&2

until_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

"$logical_state" export "$work_root/oracle-clone" >"$work_root/oracle.state.json"
"$logical_state" export "$work_root/candidate-clone" >"$work_root/candidate.state.json"
"$logical_state" compare \
	--rules commit-hash,run-time,derived-row-id,random-token,generated-id \
	--baseline "$work_root/base.state.json" \
	--since "$since" \
	--until "$until_ts" \
	"$work_root/oracle.state.json" \
	"$work_root/candidate.state.json"

printf 'BeadsHX quick/todo differential parity: PASS\n'
