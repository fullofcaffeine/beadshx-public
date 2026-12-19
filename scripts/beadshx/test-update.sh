#!/usr/bin/env bash
# End-to-end two-clone differential verification for BHX-M09-05:
# proves `bdhx update` matches `bd-upstream update` across exact --help,
# argument/flag validation, mutual exclusion (--force + --if-assignee),
# stray key=val positional guard, No updates specified, scalar updates and clears,
# --stdin / --body-file / --design-file / --allow-empty-description,
# --notes replacement warning & --append-notes, --metadata (@file & inline) /
# --set-metadata / --unset-metadata, --due / --defer + non-UTC America/Chicago
# past warning + --defer="" clearing deferred -> open, --add-label / --remove-label /
# --set-labels, --parent reparenting & clearing, close-policy refusal + --force +
# reopen clearing closed_at, live-claim reassign fence + --force, --claim,
# conditional CAS guards (--if-status / --if-assignee -> exit 13 & guard_mismatch JSON),
# multi-ID partial failure (exit 1), true no-op elision, persistence moves
# (--ephemeral / --persistent / --no-history / --history), --dolt-auto-commit batch,
# cross-binary readback, and table-by-table `logical-state compare` (0 diffs).
#
# Usage: test-update.sh [BDHX [ORACLE]]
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

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-update.XXXXXX")"
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null
cleanup() {
	local status=$?
	if [[ "$status" == 0 ]]; then
		rm -rf -- "$work_root"
	else
		printf 'update differential failure; disposable evidence retained: %s\n' "$work_root" >&2
	fi
	exit "$status"
}
trap cleanup EXIT

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp" "$work_root/seed" "$work_root/inputs"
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
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=update-tester "$@"
	)
}

run_isolated_tz() {
	local tz="$1"
	local dir="$2"
	shift 2
	(
		cd "$dir"
		env -i PATH="$PATH" HOME="$work_root/home" XDG_CONFIG_HOME="$work_root/config" \
			TMPDIR="$work_root/tmp" TZ="$tz" BEADS_TELEMETRY_DISABLED=1 BEADS_NO_AUTO_FLUSH=1 \
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=update-tester "$@"
	)
}

touch "$work_root/seed/.beadshx-disposable-fixture"
"$guard" "$work_root/seed" >/dev/null
(
	cd "$work_root/seed"
	git init -q
	git config user.name fixture
	git config user.email fixture@example.invalid
	git config beads.role maintainer
)

# Seed issues covering scalar updates, hierarchy, blocking, live claims, and wisps.
run_isolated "$work_root/seed" "$oracle" init --prefix test --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Primary target" --id test-u1 --type task --priority 2 --description "initial desc" --notes "initial notes" --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Parent epic" --id test-ep1 --type epic --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Child task" --id test-ch1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" update test-ch1 --parent test-ep1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Blocker issue" --id test-blk1 --type task --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Blocked target" --id test-blk2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" dep add test-blk2 test-blk1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Claimable task" --id test-clm1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Held by bob" --id test-held1 --type task --priority 2 --assignee bob --json >/dev/null
run_isolated "$work_root/seed" "$oracle" update test-held1 --status in_progress --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "CAS target" --id test-cas1 --type task --priority 2 --assignee alice --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Wisp target" --id test-wisp-u1 --type task --ephemeral --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Promote me" --id test-prom1 --type task --priority 3 --json >/dev/null
"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"

cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

printf 'Body from file\nline 2\n' >"$work_root/inputs/body.md"
printf 'Design from file\n' >"$work_root/inputs/design.md"
: >"$work_root/inputs/empty.md"
printf '{"team":"core","tier":1}\n' >"$work_root/inputs/meta.json"
printf 'Piped description from stdin\n' >"$work_root/inputs/stdin.md"

compare_exact() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" </dev/null >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" </dev/null >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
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

compare_update_json() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" </dev/null >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" </dev/null >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stderr:\n%s\ncandidate stderr:\n%s\n' "$(<"$work_root/$name.oracle.err")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.err" "$work_root/$name.candidate.err" >&2; then
		printf 'FAIL %s: stderr differs\n' "$name" >&2
		exit 1
	fi
	python3 - "$name" "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" <<'PY'
import json, sys
from pathlib import Path

name, o_path, c_path = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
o_text, c_text = o_path.read_text(), c_path.read_text()
if not o_text.strip() and not c_text.strip():
    sys.exit(0)
o = json.loads(o_text)
c = json.loads(c_text)
def strip_volatile(obj):
    if isinstance(obj, list):
        return [strip_volatile(x) for x in obj]
    if isinstance(obj, dict):
        return {k: strip_volatile(v) for k, v in obj.items() if k not in ("updated_at", "started_at", "closed_at", "lease_expires_at", "heartbeat_at", "content_hash")}
    return obj
so, sc = strip_volatile(o), strip_volatile(c)
if so != sc:
    raise SystemExit(f"FAIL {name}: JSON mismatch\noracle={json.dumps(so, indent=2, sort_keys=True)}\ncand={json.dumps(sc, indent=2, sort_keys=True)}")
PY
}

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# 1. Exact help & usage / validation refusals.
compare_exact help-flag update --help
compare_exact help-cmd help update
compare_exact no-id-non-tty update --title "Nope"
compare_exact no-id-non-tty-json update --title "Nope" --json
compare_exact mutex-force-if-assignee update test-u1 --force --if-assignee alice --title "Nope"
compare_exact mutex-force-false-if-assignee update test-u1 --force=false --if-assignee alice --title "Nope"
compare_exact mutex-stdin-desc update test-u1 --stdin -d "hi"
compare_exact mutex-stdin-bodyfile update test-u1 --stdin --body-file "$work_root/inputs/body.md"
compare_exact mutex-stdin-descfile update test-u1 --stdin --description-file "$work_root/inputs/body.md"
compare_exact mutex-stdin-body update test-u1 --stdin --body "hi"
compare_exact mutex-stdin-msg update test-u1 --stdin -m "hi"
compare_exact mutex-stdin-false-desc update test-u1 --stdin=false -d "hi"
compare_exact mutex-design-designfile update test-u1 --design "a" --design-file "$work_root/inputs/design.md"
compare_exact bad-status-preloop update test-u1 test-cas1 --status bogus
compare_exact bad-status-preloop-json update test-u1 --status bogus --json
compare_exact stray-positional update test-u1 a=1 --title "Nope"
compare_exact readonly-human --readonly update test-u1 --title "Blocked"
compare_exact readonly-json --readonly update test-u1 --title "Blocked" --json
compare_exact no-updates update test-u1
compare_exact bad-priority update test-u1 -p high --json
compare_exact empty-title update test-u1 --title "   " --json
compare_exact negative-estimate update test-u1 -e -5 --json
compare_exact conflict-notes update test-u1 --notes "a" --append-notes "b" --json
compare_exact conflict-ephemeral-persistent update test-u1 --ephemeral --persistent --json
compare_exact conflict-metadata update test-u1 --metadata '{}' --set-metadata a=1 --json
compare_exact guard-with-claim update test-cas1 --claim --if-status open --json
compare_exact guard-label-only update test-cas1 --add-label x --if-status open --json
compare_exact empty-body-file-refused update test-u1 --body-file "$work_root/inputs/empty.md" --json

# 2. Scalar updates, clears, files, stdin, notes warning, --append-notes.
compare_exact scalar-human update test-u1 --title "  Updated title  " -p P1 -t feat -e 45 --external-ref "gh-42" --spec-id "spec-9" --acceptance "Done when green"
compare_update_json scalar-clear update test-u1 --external-ref "" --body-file "$work_root/inputs/body.md" --design-file "$work_root/inputs/design.md" --json
compare_update_json allow-empty-desc update test-u1 --body-file "$work_root/inputs/empty.md" --allow-empty-description --json

# Stdin description
o_rc=0; c_rc=0
run_isolated "$work_root/oracle-clone" "$oracle" update test-u1 --stdin --json <"$work_root/inputs/stdin.md" >"$work_root/stdin.oracle.out" 2>"$work_root/stdin.oracle.err" || o_rc=$?
run_isolated "$work_root/candidate-clone" "$candidate" update test-u1 --stdin --json <"$work_root/inputs/stdin.md" >"$work_root/stdin.candidate.out" 2>"$work_root/stdin.candidate.err" || c_rc=$?
if [[ "$o_rc" -ne 0 || "$c_rc" -ne 0 ]]; then
	printf 'FAIL stdin-desc: exit code oracle=%d candidate=%d\n' "$o_rc" "$c_rc" >&2
	exit 1
fi

compare_update_json append-notes update test-u1 --append-notes "second note" --json
compare_update_json replace-notes-warns update test-u1 --notes "replaced note" --json

# 3. Metadata: @file, --set-metadata, --unset-metadata.
compare_update_json meta-file update test-u1 --metadata "@$work_root/inputs/meta.json" --json
compare_update_json meta-set-unset update test-u1 --set-metadata owner=infra --set-metadata env=stage --unset-metadata tier --json

# 4. --due and --defer (future sets deferred; past warns in America/Chicago local TZ; "" clears deferred -> open).
compare_update_json due-and-future-defer update test-u1 --due "2027-01-15" --defer "2027-02-01" --json
compare_update_json clear-due-and-defer update test-u1 --due "" --defer "" --json
o_rc=0; c_rc=0
run_isolated_tz America/Chicago "$work_root/oracle-clone" "$oracle" update test-u1 --defer "2020-01-15T18:30:00Z" </dev/null >"$work_root/past-defer.oracle.out" 2>"$work_root/past-defer.oracle.err" || o_rc=$?
run_isolated_tz America/Chicago "$work_root/candidate-clone" "$candidate" update test-u1 --defer "2020-01-15T18:30:00Z" </dev/null >"$work_root/past-defer.candidate.out" 2>"$work_root/past-defer.candidate.err" || c_rc=$?
if [[ "$o_rc" -ne "$c_rc" ]]; then
	printf 'FAIL past-defer-tz: exit code oracle=%d candidate=%d\n' "$o_rc" "$c_rc" >&2
	exit 1
fi
diff -u "$work_root/past-defer.oracle.out" "$work_root/past-defer.candidate.out" >&2
diff -u "$work_root/past-defer.oracle.err" "$work_root/past-defer.candidate.err" >&2
compare_update_json clear-past-defer update test-u1 --defer "" --json

# 5. Labels & --parent reparenting + clear.
compare_update_json labels-add update test-u1 --add-label alpha,beta --json
compare_update_json labels-remove update test-u1 --remove-label alpha --json
compare_update_json labels-set update test-u1 --set-labels gamma,delta --json
compare_update_json labels-clear update test-u1 --set-labels "" --json
compare_update_json parent-reparent update test-u1 --parent test-ep1 --json
compare_update_json parent-clear update test-u1 --parent "" --json

# 6. Close policy (open child + live blocker), --force override, and reopen clearing closed_at.
compare_update_json close-open-child-refused update test-ep1 -s closed --json
compare_update_json close-blocked-refused update test-blk2 -s closed --json
compare_update_json close-blocked-force update test-blk2 -s closed --force --session sess-123 --json
compare_update_json reopen-clears-closed-at update test-blk2 -s open --json

# 7. Live-claim reassign fence + --force + --claim.
compare_update_json reassign-held-refused update test-held1 -a charlie --json
compare_update_json reassign-held-force update test-held1 -a charlie --force --json
compare_update_json claim-open update test-clm1 --claim --json
compare_update_json claim-idempotent update test-clm1 --claim --json

# 8. Conditional CAS guards (--if-status / --if-assignee): pass, stale exit 13 + guard_mismatch JSON.
compare_update_json cas-pass update test-cas1 --if-status open --if-assignee alice --title "CAS updated" --json
compare_update_json cas-status-stale-exit13 update test-cas1 --if-status closed --title "Should fail" --json
if [[ "$(run_isolated "$work_root/candidate-clone" "$candidate" update test-cas1 --if-status closed --title "Should fail" --json </dev/null >/dev/null 2>&1; echo $?)" -ne 13 ]]; then
	printf 'FAIL cas-status-stale-exit13: candidate did not exit 13\n' >&2
	exit 1
fi
compare_update_json cas-assignee-stale-exit13 update test-cas1 --if-assignee bob --title "Should fail" --json

# 9. Multi-ID partial failure (1 ok + 1 missing -> exit 1; 1 ok + 1 stale guard -> exit 13).
compare_update_json multi-partial-missing update test-cas1 test-does-not-exist --priority 1 --json
compare_update_json multi-partial-guard update test-cas1 test-held1 --if-assignee alice --priority 0 --json

# 10. True no-op elision (same title/priority must not write a new commit).
compare_update_json true-noop update test-u1 --title "Updated title" --priority 1 --json

# 11. Persistence moves (--ephemeral / --persistent / --no-history / --history) & wisp update.
compare_update_json wisp-scalar update test-wisp-u1 --title "Updated wisp" --json
compare_update_json move-to-no-history update test-prom1 --no-history --json
compare_update_json move-back-persistent update test-prom1 --history --json

# 12. Batch auto-commit deferral + no-op flush + BD_LAST_TOUCHED_FALLBACK & 0600 mode.
compare_update_json batch-update --dolt-auto-commit batch update test-u1 --notes "batch note" --json
compare_update_json batch-flush-noop update test-u1 --notes "batch note" --json

# Verify BD_LAST_TOUCHED_FALLBACK=0 / false refuses and =1 allows last-touched fallback.
for fb_val in 0 false; do
	o_rc=0; c_rc=0
	run_isolated "$work_root/oracle-clone" env "BD_LAST_TOUCHED_FALLBACK=$fb_val" "$oracle" update --title "Denied" </dev/null >"$work_root/fb-$fb_val.oracle.out" 2>"$work_root/fb-$fb_val.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" env "BD_LAST_TOUCHED_FALLBACK=$fb_val" "$candidate" update --title "Denied" </dev/null >"$work_root/fb-$fb_val.candidate.out" 2>"$work_root/fb-$fb_val.candidate.err" || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL fb-%s: exit code oracle=%d candidate=%d\n' "$fb_val" "$o_rc" "$c_rc" >&2
		exit 1
	fi
	diff -u "$work_root/fb-$fb_val.oracle.out" "$work_root/fb-$fb_val.candidate.out" >&2
	diff -u "$work_root/fb-$fb_val.oracle.err" "$work_root/fb-$fb_val.candidate.err" >&2
done

o_rc=0; c_rc=0
run_isolated "$work_root/oracle-clone" env BD_LAST_TOUCHED_FALLBACK=1 "$oracle" update --notes "batch note" --json </dev/null >"$work_root/fb-1.oracle.out" 2>"$work_root/fb-1.oracle.err" || o_rc=$?
run_isolated "$work_root/candidate-clone" env BD_LAST_TOUCHED_FALLBACK=1 "$candidate" update --notes "batch note" --json </dev/null >"$work_root/fb-1.candidate.out" 2>"$work_root/fb-1.candidate.err" || c_rc=$?
if [[ "$o_rc" -ne 0 || "$c_rc" -ne 0 ]]; then
	printf 'FAIL fb-1: exit code oracle=%d candidate=%d\n' "$o_rc" "$c_rc" >&2
	exit 1
fi
diff -u "$work_root/fb-1.oracle.err" "$work_root/fb-1.candidate.err" >&2

# Verify .beads/last-touched has restrictive 0600 permissions.
lt_mode="$(stat -f '%Lp' "$work_root/candidate-clone/.beads/last-touched" 2>/dev/null || stat -c '%a' "$work_root/candidate-clone/.beads/last-touched")"
if [[ "$lt_mode" != "600" ]]; then
	printf 'FAIL last-touched-mode: expected 600, got %s\n' "$lt_mode" >&2
	exit 1
fi

# 13. Cross-binary readback check!
for target in test-u1 test-ep1 test-blk2 test-clm1 test-held1 test-cas1 test-wisp-u1 test-prom1; do
	run_isolated "$work_root/candidate-clone" "$oracle" show "$target" --json >"$work_root/xshow-$target.oracle.json"
	run_isolated "$work_root/candidate-clone" "$candidate" show "$target" --json >"$work_root/xshow-$target.cand.json"
	diff -u "$work_root/xshow-$target.oracle.json" "$work_root/xshow-$target.cand.json" >&2
done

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

printf 'test-update.sh: all differential, CAS exit-13, cross-binary readback, and logical-state checks PASSED (0 diffs)\n'
