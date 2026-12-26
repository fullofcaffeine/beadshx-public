#!/usr/bin/env bash
# Two-clone differential parity test for `bd note <id> [text...]` (BHX-M10-03):
# compares bd-upstream vs bdhx across help, parse errors, subcommand typo
# denylist (human & JSON), text sources (positional, --stdin, --file, conflicts,
# empty/missing text), --readonly refusal, durable & wisp appends, --json
# (bare + BD_JSON_ENVELOPE=1), --dolt-auto-commit batch, last-touched update,
# and full logical-state database comparison across every table.
#
# Usage: test-note.sh [ORACLE [CANDIDATE]]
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

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-note.XXXXXX")"
trap 'rm -rf -- "$work_root"' EXIT
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp" "$work_root/seed"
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
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=note-tester "$@"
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

run_isolated "$work_root/seed" "$oracle" init --prefix nt --non-interactive --skip-agents --skip-hooks --quiet >/dev/null
issue_id="$(run_isolated "$work_root/seed" "$oracle" create "Note parity target" --id nt-1 --type task --priority 2 --json | jq -er '.id')"
ambig_a="$(run_isolated "$work_root/seed" "$oracle" create "Ambiguity sibling A" --id nt-ab1 --type task --priority 2 --json | jq -er '.id')"
ambig_b="$(run_isolated "$work_root/seed" "$oracle" create "Ambiguity sibling B" --id nt-ab2 --type task --priority 2 --json | jq -er '.id')"
tpl_id="$(run_isolated "$work_root/seed" "$oracle" create "Template target" --id nt-tpl --type epic --priority 2 --json | jq -er '.id')"
wisp_id="$(run_isolated "$work_root/seed" "$oracle" create "Note wisp target" --id nt-w1 --type task --ephemeral --json | jq -er '.id')"
test -n "$ambig_a" && test -n "$ambig_b"
printf "UPDATE issues SET is_template = 1 WHERE id = '%s'\n" "$tpl_id" | TZ=UTC "$fixture_sql" "$work_root/seed" >/dev/null
"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"

cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

printf 'file note line 1\nfile note line 2\n' >"$work_root/note.txt"
printf '   \n\t ' >"$work_root/blank.txt"

normalize_json_timestamps() {
	python3 - "$1" <<'PY'
import json, sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
if not text.strip():
    sys.exit(0)
try:
    obj = json.loads(text)
except Exception:
    sys.exit(0)
def scrub(v):
    if isinstance(v, dict):
        for k in list(v.keys()):
            if k in ("updated_at", "created_at"):
                v[k] = "<TS>"
            else:
                scrub(v[k])
    elif isinstance(v, list):
        for x in v:
            scrub(x)
scrub(obj)
p.write_text(json.dumps(obj, indent=2, sort_keys=False) + "\n", encoding="utf-8")
PY
}

compare_cmd() {
	local name="$1"
	local mode="$2" # exact | json-ts
	local stdin_payload="$3"
	shift 3
	local o_rc=0 c_rc=0
	if [[ -n "$stdin_payload" ]]; then
		printf '%s' "$stdin_payload" | run_isolated "$work_root/oracle-clone" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
		printf '%s' "$stdin_payload" | run_isolated "$work_root/candidate-clone" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
	else
		run_isolated "$work_root/oracle-clone" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" </dev/null || o_rc=$?
		run_isolated "$work_root/candidate-clone" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" </dev/null || c_rc=$?
	fi
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stdout:\n%s\noracle stderr:\n%s\ncandidate stdout:\n%s\ncandidate stderr:\n%s\n' \
			"$(<"$work_root/$name.oracle.out")" "$(<"$work_root/$name.oracle.err")" \
			"$(<"$work_root/$name.candidate.out")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	if [[ "$mode" == "json-ts" ]]; then
		normalize_json_timestamps "$work_root/$name.oracle.out"
		normalize_json_timestamps "$work_root/$name.candidate.out"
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

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Help and pre-open parse / denylist diagnostics.
compare_cmd help exact "" note --help
compare_cmd missing-args exact "" note
compare_cmd typo-list exact "" note list
compare_cmd typo-list-json exact "" note list --json
compare_cmd typo-add exact "" note add "hello"
compare_cmd typo-show exact "" note show
compare_cmd typo-edit exact "" note edit
compare_cmd typo-rm exact "" note rm
compare_cmd typo-remove exact "" note remove
compare_cmd typo-delete exact "" note delete
compare_cmd typo-update exact "" note update
compare_cmd mutex-stdin-file exact "" note "$issue_id" --stdin --file "$work_root/note.txt"
compare_cmd conflict-pos-file exact "" note "$issue_id" "inline" --file "$work_root/note.txt"
compare_cmd conflict-pos-stdin exact "piped" note "$issue_id" "inline" --stdin
compare_cmd missing-text exact "" note "$issue_id"
compare_cmd empty-pos exact "" note "$issue_id" "   "
compare_cmd blank-file exact "" note "$issue_id" --file "$work_root/blank.txt"
compare_cmd empty-stdin exact "" note "$issue_id" --stdin
compare_cmd readonly-refusal exact "" --readonly note "$issue_id" "denied"
compare_cmd missing-issue exact "" note nt-doesnotexist "nope"
compare_cmd ambiguous-id exact "" note nt-ab "ambiguous"
compare_cmd template-refusal exact "" note "$tpl_id" "cannot update template"
compare_cmd partial-id-match exact "" note "ab2" "partial prefix note"

# Live mutations: positional, second append, --stdin (CRLF trim), --file (verbatim), --json, wisp, batch.
compare_cmd pos-multi exact "" note "$issue_id" Fixed the flaky test
compare_cmd append-json json-ts "" note "$issue_id" "Second note line" --json
compare_cmd stdin-trim json-ts $'from stdin line\r\n\n' note "$issue_id" --stdin --json
compare_cmd file-verbatim exact "" note "$issue_id" --file "$work_root/note.txt"
compare_cmd wisp-json json-ts "" note "$wisp_id" "wisp note body" --json
compare_cmd batch-deferred exact "" --dolt-auto-commit batch note "$issue_id" "deferred batch note"

# Verify last-touched parity.
if ! diff -u "$work_root/oracle-clone/.beads/last-touched" "$work_root/candidate-clone/.beads/last-touched" >&2; then
	printf 'FAIL last-touched differs\n' >&2
	exit 1
fi

# Verify BD_JSON_ENVELOPE=1 single-issue JSON shape parity.
o_rc=0 c_rc=0
run_isolated "$work_root/oracle-clone" env BD_JSON_ENVELOPE=1 "$oracle" note "$issue_id" "envelope note" --json >"$work_root/env.oracle.out" 2>"$work_root/env.oracle.err" || o_rc=$?
run_isolated "$work_root/candidate-clone" env BD_JSON_ENVELOPE=1 "$candidate" note "$issue_id" "envelope note" --json >"$work_root/env.candidate.out" 2>"$work_root/env.candidate.err" || c_rc=$?
test "$o_rc" -eq "$c_rc"
normalize_json_timestamps "$work_root/env.oracle.out"
normalize_json_timestamps "$work_root/env.candidate.out"
diff -u "$work_root/env.oracle.out" "$work_root/env.candidate.out" >&2
diff -u "$work_root/env.oracle.err" "$work_root/env.candidate.err" >&2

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

printf 'BeadsHX note differential parity: PASS\n'
