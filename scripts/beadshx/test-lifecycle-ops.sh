#!/usr/bin/env bash
# Two-clone differential parity test for the five issue-lifecycle commands
# (`beadshx-m10-01`): `bd assign`, `bd priority`, `bd defer`, `bd undefer`,
# and `bd reclaim`.
#
# Compares bd-upstream vs bdhx across exact --help pages, arg/flag errors,
# --readonly refusals, assign live-claim fence + --force + claim.pools +
# unassign + last-touched, priority 0-4/P0-P4 + invalid values + last-touched,
# defer --until (future/past warning/invalid) + --reason (append/empty) +
# multi-ID single-commit batch + JSON, undefer clearing defer_until +
# non-deferred stderr exit-0 quirk, reclaim empty/scoped/grace-window/
# supplied-empty-scope hard errors/foreign-replica skip + --any-replica
# override + --quiet + events journal, BD_JSON_ENVELOPE=1, and full
# logical-state database comparison across every table.
#
# Usage: test-lifecycle-ops.sh [ORACLE [CANDIDATE]]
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

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-lifecycle-ops.XXXXXX")"
trap 'rm -rf -- "$work_root"' EXIT
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE BEADS_NODE_ID BD_NODE_ID BD_EVENTS_JOURNAL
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
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=lifecycle-tester "$@"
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

run_isolated "$work_root/seed" "$oracle" init --prefix lc --non-interactive --skip-agents --skip-hooks --quiet >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Assign target" --id lc-asg --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Held live claim" --id lc-held --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" --actor holder update lc-held --assignee holder --status in_progress >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Pool queued item" --id lc-pool --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" config set claim.pools "queue-pool" >/dev/null
run_isolated "$work_root/seed" "$oracle" --actor dispatcher update lc-pool --assignee queue-pool --status in_progress >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Priority target" --id lc-pri --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Template target" --id lc-tpl --type epic --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Defer single" --id lc-df1 --type task --priority 2 --notes "initial note" --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Defer batch 2" --id lc-df2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Defer snooze" --id lc-df3 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Ambiguous A" --id lc-amb1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Ambiguous B" --id lc-amb2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Reclaim local lane-a" --id lc-rc1 --type task --priority 1 --label lane-a --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Reclaim local lane-b pinned" --id lc-rc2 --type task --priority 1 --label lane-b --label pinned --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Reclaim foreign replica" --id lc-rc3 --type task --priority 1 --label lane-a --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Reclaim fresh lease" --id lc-rc4 --type task --priority 1 --label lane-a --json >/dev/null

# Mark template and seed active claims + expired/fresh/foreign leases.
run_isolated "$work_root/seed" "$oracle" --actor worker-a update lc-rc1 --claim >/dev/null
run_isolated "$work_root/seed" "$oracle" --actor worker-b update lc-rc2 --claim >/dev/null
run_isolated "$work_root/seed" "$oracle" --actor worker-c update lc-rc3 --claim >/dev/null
run_isolated "$work_root/seed" "$oracle" --actor worker-d update lc-rc4 --claim >/dev/null

cat <<'SQL' | TZ=UTC "$fixture_sql" "$work_root/seed" >/dev/null
UPDATE issues SET is_template = 1 WHERE id = 'lc-tpl';
UPDATE leases SET lease_expires_at = '2020-01-01 00:00:00', granted_node = 'node-local' WHERE issue_id = 'lc-rc1';
UPDATE leases SET lease_expires_at = '2020-01-01 00:00:00', granted_node = 'node-local' WHERE issue_id = 'lc-rc2';
UPDATE leases SET lease_expires_at = '2020-01-01 00:00:00', granted_node = 'node-remote' WHERE issue_id = 'lc-rc3';
UPDATE leases SET lease_expires_at = '2099-01-01 00:00:00', granted_node = 'node-local' WHERE issue_id = 'lc-rc4';
SQL

"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"

cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

normalize_json_timestamps() {
	python3 - "$1" <<'PY'
import json, sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
if not text.strip():
    sys.exit(0)
def scrub(v):
    if isinstance(v, dict):
        for k in list(v.keys()):
            if k in ("ts", "updated_at", "created_at", "started_at", "lease_expires_at", "heartbeat_at"):
                v[k] = "<TS>"
            else:
                scrub(v[k])
    elif isinstance(v, list):
        for x in v:
            scrub(x)
try:
    obj = json.loads(text)
except Exception:
    out_lines = []
    for line in text.splitlines():
        if not line.strip():
            continue
        item = json.loads(line)
        scrub(item)
        out_lines.append(json.dumps(item, sort_keys=False, separators=(",", ":")))
    p.write_text("\n".join(out_lines) + "\n", encoding="utf-8")
    sys.exit(0)
scrub(obj)
p.write_text(json.dumps(obj, indent=2, sort_keys=False) + "\n", encoding="utf-8")
PY
}

compare_cmd() {
	local name="$1"
	local mode="$2" # exact | json-ts
	shift 2
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" </dev/null || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" </dev/null || c_rc=$?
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

compare_env_cmd() {
	local name="$1"
	local mode="$2"
	local env_pair="$3"
	shift 3
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" env "$env_pair" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" </dev/null || o_rc=$?
	run_isolated "$work_root/candidate-clone" env "$env_pair" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" </dev/null || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		exit 1
	fi
	if [[ "$mode" == "json-ts" ]]; then
		normalize_json_timestamps "$work_root/$name.oracle.out"
		normalize_json_timestamps "$work_root/$name.candidate.out"
	fi
	diff -u "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" >&2
	diff -u "$work_root/$name.oracle.err" "$work_root/$name.candidate.err" >&2
}

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# 1. Exact --help parity for all 5 commands.
compare_cmd help-assign exact assign --help
compare_cmd help-priority exact priority --help
compare_cmd help-defer exact defer --help
compare_cmd help-undefer exact undefer --help
compare_cmd help-reclaim exact reclaim --help

# 2. Arg counts, unknown flags, and --readonly refusals.
compare_cmd assign-args-0 exact assign
compare_cmd assign-args-1 exact assign lc-asg
compare_cmd assign-args-3 exact assign lc-asg alice extra
compare_cmd assign-readonly exact --readonly assign lc-asg alice
compare_cmd priority-args-1 exact priority lc-pri
compare_cmd priority-readonly exact --readonly priority lc-pri 1
compare_cmd defer-args-0 exact defer
compare_cmd defer-readonly exact --readonly defer lc-df1
compare_cmd undefer-args-0 exact undefer
compare_cmd undefer-readonly exact --readonly undefer lc-df1
compare_cmd reclaim-extra-arg exact reclaim bogus
compare_cmd reclaim-readonly exact --readonly reclaim

# 3. bd assign: assign, unassign, fence, --force, claim.pools, template, missing/ambiguous, JSON + envelope, last-touched.
compare_cmd assign-basic exact assign lc-asg alice
compare_cmd assign-unassign exact assign lc-asg ""
compare_cmd assign-json json-ts assign lc-asg bob --json
compare_env_cmd assign-envelope json-ts "BD_JSON_ENVELOPE=1" assign lc-asg carol --json
compare_cmd assign-template exact assign lc-tpl alice
compare_cmd assign-missing exact assign lc-nope alice
compare_cmd assign-ambiguous exact assign lc-amb alice
compare_cmd assign-fence-human exact --actor thief assign lc-held thief
compare_cmd assign-fence-json exact --actor thief assign lc-held thief --json
compare_cmd assign-fence-unassign exact --actor thief assign lc-held ""
compare_cmd assign-fence-force exact --actor thief assign lc-held thief --force
compare_cmd assign-pool-exempt exact --actor worker-1 assign lc-pool worker-1
diff -u "$work_root/oracle-clone/.beads/last-touched" "$work_root/candidate-clone/.beads/last-touched" >&2

# 4. bd priority: 0-4, P0-P4, invalid, template, JSON + envelope, last-touched.
compare_cmd priority-num exact priority lc-pri 0
compare_cmd priority-prefix json-ts priority lc-pri P3 --json
compare_env_cmd priority-envelope json-ts "BD_JSON_ENVELOPE=1" priority lc-pri p1 --json
compare_cmd priority-invalid-word exact priority lc-pri high
compare_cmd priority-invalid-json exact priority lc-pri 5 --json
compare_cmd priority-template exact priority lc-tpl 1
diff -u "$work_root/oracle-clone/.beads/last-touched" "$work_root/candidate-clone/.beads/last-touched" >&2

# 5. bd defer: invalid --until, blank --reason, past-date warning (human vs json), --reason append, multi-ID, idempotent, missing ID.
compare_cmd defer-bad-until exact defer lc-df1 --until=not-a-date
compare_cmd defer-empty-reason exact defer lc-df1 --reason="   "
compare_cmd defer-missing-id exact defer lc-doesnotexist
compare_cmd defer-past-warn exact defer lc-df3 --until=2020-01-01
compare_cmd defer-past-json json-ts defer lc-df3 --until=2020-01-01 --json
compare_cmd defer-reason-future json-ts defer lc-df1 --until=2099-12-31 --reason="waiting on API" --json
compare_env_cmd defer-envelope json-ts "BD_JSON_ENVELOPE=1" defer lc-df2 --until=2099-06-01 --json
compare_cmd defer-multi exact defer lc-df1 lc-df2

# 6. bd undefer: non-deferred stderr + exit 0 (human & json empty stdout), undefer multi-ID, missing ID.
compare_cmd undefer-not-deferred exact undefer lc-pri
compare_cmd undefer-not-deferred-json exact undefer lc-pri --json
compare_cmd undefer-missing exact undefer lc-doesnotexist
compare_cmd undefer-multi exact undefer lc-df1 lc-df2
compare_env_cmd undefer-single-envelope json-ts "BD_JSON_ENVELOPE=1" undefer lc-df3 --json

# 7. bd reclaim: invalid/negative --older-than, supplied-but-empty scope flags, foreign-replica skip, scoped sweep, --any-replica override + quiet + journal.
compare_cmd reclaim-bad-duration exact reclaim --older-than=notaduration
compare_cmd reclaim-neg-human exact reclaim --older-than=-1m
compare_cmd reclaim-neg-json exact reclaim --older-than=-1m --json
compare_cmd reclaim-empty-id exact reclaim --id ""
compare_cmd reclaim-empty-assignee exact reclaim --assignee ""
compare_cmd reclaim-empty-label exact reclaim --label ""
compare_cmd reclaim-empty-label-any exact reclaim --label-any "  "
compare_cmd reclaim-empty-exclude exact reclaim --exclude-label ""
compare_cmd reclaim-empty-scoped exact reclaim --label nonexistent
compare_cmd reclaim-empty-scoped-json exact reclaim --label nonexistent --json
compare_env_cmd reclaim-empty-envelope exact "BD_JSON_ENVELOPE=1" reclaim --label nonexistent --json

# Reclaim scoped to lane-a on node-local: reclaims lc-rc1, skips lc-rc3 (foreign) with stderr warning, leaves lc-rc2 (lane-b) and lc-rc4 (fresh).
compare_env_cmd reclaim-local-scoped-json exact "BEADS_NODE_ID=node-local" reclaim --label lane-a --exclude-label pinned --older-than 10m --json

# Reclaim lc-rc2 via assignee + exclude-label check (first excluded, then reclaimed without exclusion).
compare_env_cmd reclaim-excluded exact "BEADS_NODE_ID=node-local" reclaim --assignee worker-b --exclude-label pinned
compare_env_cmd reclaim-by-assignee exact "BEADS_NODE_ID=node-local" reclaim --assignee worker-b --older-than 0s

# Reclaim foreign lc-rc3: first skipped under node-local (verbose and --quiet), then reverted with --any-replica (and journal enabled!).
compare_env_cmd reclaim-foreign-skip exact "BEADS_NODE_ID=node-local" reclaim --id lc-rc3 --older-than 0s
compare_env_cmd reclaim-foreign-skip-quiet exact "BEADS_NODE_ID=node-local" reclaim --id lc-rc3 --older-than 0s --quiet
o_rc=0 c_rc=0
run_isolated "$work_root/oracle-clone" env BEADS_NODE_ID=node-local BD_EVENTS_JOURNAL=1 BD_EVENTS_JOURNAL_AUTO_PRUNE=0 "$oracle" reclaim --id lc-rc3 --older-than 0s --any-replica --json >"$work_root/reclaim-foreign-any.oracle.out" 2>"$work_root/reclaim-foreign-any.oracle.err" </dev/null || o_rc=$?
run_isolated "$work_root/candidate-clone" env BEADS_NODE_ID=node-local BD_EVENTS_JOURNAL=1 BD_EVENTS_JOURNAL_AUTO_PRUNE=0 "$candidate" reclaim --id lc-rc3 --older-than 0s --any-replica --json >"$work_root/reclaim-foreign-any.candidate.out" 2>"$work_root/reclaim-foreign-any.candidate.err" </dev/null || c_rc=$?
test "$o_rc" -eq "$c_rc"
diff -u "$work_root/reclaim-foreign-any.oracle.out" "$work_root/reclaim-foreign-any.candidate.out" >&2
diff -u "$work_root/reclaim-foreign-any.oracle.err" "$work_root/reclaim-foreign-any.candidate.err" >&2

# Global sweep when nothing stale remains.
compare_cmd reclaim-none-left exact reclaim --older-than 0s

# Verify bd_events_journal received the EventUpdate row for lc-rc3.
compare_cmd journal-export-after-reclaim json-ts events export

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

printf 'BeadsHX lifecycle ops (assign/priority/defer/undefer/reclaim) differential parity: PASS\n'
