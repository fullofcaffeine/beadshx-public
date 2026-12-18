#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
bdhx_bin="${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}"
if [[ -n "${BEADSHX_UPSTREAM_BIN:-}" ]]; then
	upstream_bin="$BEADSHX_UPSTREAM_BIN"
elif [[ -x "$repository_root/build/bin/bd-upstream" ]]; then
	upstream_bin="$repository_root/build/bin/bd-upstream"
elif [[ -x "$repository_root/../beadshx/build/bin/bd-upstream" ]]; then
	upstream_bin="$repository_root/../beadshx/build/bin/bd-upstream"
else
	printf 'missing bd-upstream oracle binary\n' >&2
	exit 1
fi
if [[ ! -x "$bdhx_bin" ]]; then
	printf 'missing bdhx candidate binary: %s\n' "$bdhx_bin" >&2
	exit 1
fi

guard="$repository_root/scripts/beadshx/assert-disposable-workspace.sh"
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-claim-unclaim.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
export GOMODCACHE="${GOMODCACHE:-$(go env GOMODCACHE)}"
export GOCACHE="${GOCACHE:-$(go env GOCACHE)}"
export NO_COLOR=1
export HOME="$fixture_root/home"
export XDG_CONFIG_HOME="$fixture_root/config"
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
touch "$fixture_root/.beadshx-disposable-fixture"
"$guard" "$fixture_root" >/dev/null

cleanup() {
	local status=$?
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'claim-unclaim test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
	fi
	exit "$status"
}
trap cleanup EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

init_git_repo() {
	local dir="$1"
	mkdir -p "$dir"
	touch "$dir/.beadshx-disposable-fixture"
	git -C "$dir" init -q
	git -C "$dir" config user.name "Fixture User"
	git -C "$dir" config user.email "fixture@example.com"
	git -C "$dir" config beads.role maintainer
}

seed_workspace() {
	local dir="$1"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix test --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" create --id test-aaa --title "First ready task" --type task --priority 1 --json >/dev/null
		"$upstream_bin" create --id test-bbb --title "Second ready task" --type task --priority 2 --json >/dev/null
		"$upstream_bin" create --id test-epic --title "Parent epic" --type epic --priority 4 --json >/dev/null
		"$upstream_bin" create --id test-ccc --title "Third ready task" --type task --priority 3 --json >/dev/null
		"$upstream_bin" dep add test-ccc test-epic --type parent-child >/dev/null
		"$upstream_bin" create --id test-done --title "Already closed task" --type task --priority 2 --json >/dev/null
		"$upstream_bin" close test-done --reason "done" >/dev/null
		"$upstream_bin" create --id test-blk --title "Blocked assigned task" --type task --priority 2 --assignee alice --json >/dev/null
		"$upstream_bin" update test-blk --status blocked >/dev/null
		"$upstream_bin" dep add test-ccc test-done --type relates-to >/dev/null
	)
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

compare_exact() {
	local name="$1" left_dir="$2" right_dir="$3"
	shift 3
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	local lrc rrc
	lrc="$(cat "$fixture_root/$name.left.rc")"
	rrc="$(cat "$fixture_root/$name.right.rc")"
	if [[ "$lrc" != "$rrc" ]]; then
		printf '=== %s left stderr ===\n' "$name" >&2
		cat "$fixture_root/$name.left.err" >&2
		printf '=== %s right stderr ===\n' "$name" >&2
		cat "$fixture_root/$name.right.err" >&2
		fail "$name exit code mismatch: upstream=$lrc bdhx=$rrc"
	fi
	if ! diff -u "$fixture_root/$name.left.out" "$fixture_root/$name.right.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.err" "$fixture_root/$name.right.err"; then
		fail "$name stderr mismatch"
	fi
}

# 1. Exact --help parity (no workspace needed).
empty_dir="$fixture_root/empty"
mkdir -p "$empty_dir"
compare_exact "help-unclaim" "$empty_dir" "$empty_dir" unclaim --help
compare_exact "help-update" "$empty_dir" "$empty_dir" update --help

# 2. Seed and clone two identical embedded Dolt workspaces.
seed_dir="$fixture_root/seed"
left_dir="$fixture_root/left"
right_dir="$fixture_root/right"
seed_workspace "$seed_dir"
cp -R "$seed_dir" "$left_dir"
cp -R "$seed_dir" "$right_dir"

logical_state_bin="$fixture_root/logical-state"
(cd "$repository_root" && go build -tags=gms_pure_go -o "$logical_state_bin" ./scripts/beadshx/logical-state)
"$logical_state_bin" export "$seed_dir" >"$fixture_root/baseline.json"
since_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# 3. CLI flag/guard/readonly parity before mutations.
compare_exact "unclaim-mutex" "$left_dir" "$right_dir" unclaim test-aaa --force --if-assignee alice
compare_exact "unclaim-empty-if-assignee" "$left_dir" "$right_dir" unclaim test-aaa --if-assignee ""
compare_exact "unclaim-no-args" "$left_dir" "$right_dir" unclaim
compare_exact "readonly-unclaim" "$left_dir" "$right_dir" --readonly unclaim test-aaa
compare_exact "readonly-update-claim" "$left_dir" "$right_dir" --readonly update test-aaa --claim
compare_exact "readonly-ready-claim" "$left_dir" "$right_dir" --readonly ready --claim
compare_exact "unclaim-unassigned" "$left_dir" "$right_dir" --actor alice unclaim test-aaa
compare_exact "unclaim-closed" "$left_dir" "$right_dir" --actor alice unclaim test-done
compare_exact "unclaim-blocked-assigned" "$left_dir" "$right_dir" --actor alice unclaim test-blk
compare_exact "unclaim-missing" "$left_dir" "$right_dir" --actor alice unclaim test-nope
compare_exact "update-claim-missing-human" "$left_dir" "$right_dir" --actor alice update test-nope --claim
compare_exact "update-claim-missing-json" "$left_dir" "$right_dir" --actor alice update test-nope --claim --json
BD_JSON_ENVELOPE=1 compare_exact "update-claim-missing-envelope" "$left_dir" "$right_dir" --actor alice update test-nope --claim --json
compare_exact "update-mutex" "$left_dir" "$right_dir" update test-aaa --claim --force --if-assignee alice
compare_exact "update-claim-if-assignee" "$left_dir" "$right_dir" update test-aaa --claim --if-assignee alice
compare_exact "update-claim-if-status-bogus" "$left_dir" "$right_dir" update test-aaa --claim --if-status bogus
compare_exact "update-claim-if-status-open" "$left_dir" "$right_dir" update test-aaa --claim --if-status open
compare_exact "update-claim-no-args" "$left_dir" "$right_dir" update --claim
compare_exact "readonly-update-claim-no-args" "$left_dir" "$right_dir" --readonly update --claim
compare_exact "update-claim-stray-eq" "$left_dir" "$right_dir" update test-bbb status=open --claim

# 4. Claim, idempotent re-claim, foreign actor conflict (human + JSON + partial ID).
compare_exact "update-claim-aaa" "$left_dir" "$right_dir" --actor alice update test-aaa --claim
compare_exact "update-claim-aaa-idempotent" "$left_dir" "$right_dir" --actor alice update test-aaa --claim
compare_exact "update-claim-aaa-foreign-human" "$left_dir" "$right_dir" --actor bob update test-aaa --claim
compare_exact "update-claim-aaa-foreign-json" "$left_dir" "$right_dir" --actor bob update test-aaa --claim --json
compare_exact "update-claim-partial-foreign-json" "$left_dir" "$right_dir" --actor bob update aaa --claim --json

# 5. Unclaim wrong actor, --if-assignee mismatch, --if-assignee match + -r reason.
compare_exact "unclaim-wrong-actor" "$left_dir" "$right_dir" --actor bob unclaim test-aaa
compare_exact "unclaim-if-assignee-mismatch" "$left_dir" "$right_dir" --actor supervisor unclaim test-aaa --if-assignee bob
compare_exact "unclaim-if-assignee-match-reason" "$left_dir" "$right_dir" --actor supervisor unclaim -r "Agent crashed" test-aaa --if-assignee alice

# 6. Re-claim, --force unclaim, and multi-ID single-commit unclaim.
compare_exact "reclaim-aaa" "$left_dir" "$right_dir" --actor bob update test-aaa --claim
compare_exact "unclaim-force-aaa" "$left_dir" "$right_dir" --actor reaper unclaim test-aaa --force
compare_exact "claim-multi-aaa" "$left_dir" "$right_dir" --actor alice update test-aaa --claim
compare_exact "claim-multi-bbb" "$left_dir" "$right_dir" --actor alice update test-bbb --claim
compare_exact "unclaim-multi-id" "$left_dir" "$right_dir" --actor alice unclaim test-aaa test-bbb

# 7. ready --claim human + JSON (with dependencies + parent hydration) + empty front.
compare_exact "ready-claim-first" "$left_dir" "$right_dir" --actor worker1 ready --claim
compare_exact "ready-claim-second-human" "$left_dir" "$right_dir" --actor worker2 ready --claim
# test-ccc has parent test-epic + relates-to test-done: verify hydrated JSON fields!
(
	cd "$left_dir" && "$upstream_bin" --actor worker3 ready --claim --json >"$fixture_root/ready-ccc.left.json"
	cd "$right_dir" && "$bdhx_bin" --actor worker3 ready --claim --json >"$fixture_root/ready-ccc.right.json"
	grep -Fq '"parent": "test-epic"' "$fixture_root/ready-ccc.right.json" || fail "ready --claim --json missing parent test-epic"
	grep -Fq '"type": "parent-child"' "$fixture_root/ready-ccc.right.json" || fail "ready --claim --json missing parent-child dependency record"
	grep -Fq '"type": "relates-to"' "$fixture_root/ready-ccc.right.json" || fail "ready --claim --json missing relates-to dependency record"
	diff -u \
		<(jq 'map(del(.updated_at, .started_at, .lease_expires_at, .heartbeat_at, .dependencies[].created_at))' "$fixture_root/ready-ccc.left.json") \
		<(jq 'map(del(.updated_at, .started_at, .lease_expires_at, .heartbeat_at, .dependencies[].created_at))' "$fixture_root/ready-ccc.right.json") \
		|| fail "ready --claim --json hydrated IssueWithCounts mismatch on test-ccc"
)
compare_exact "ready-claim-fourth-epic" "$left_dir" "$right_dir" --actor worker4 ready --claim
compare_exact "ready-claim-empty-human" "$left_dir" "$right_dir" --actor worker5 ready --claim
compare_exact "ready-claim-empty-json" "$left_dir" "$right_dir" --actor worker5 ready --claim --json

# 8. Logical-state comparison across all tables (issues, events, comments, leases, dolt commits).
until_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
"$logical_state_bin" export "$left_dir" >"$fixture_root/left.json"
"$logical_state_bin" export "$right_dir" >"$fixture_root/right.json"
"$logical_state_bin" compare \
	--rules commit-hash,run-time,derived-row-id,random-token \
	--since "$since_ts" \
	--until "$until_ts" \
	--baseline "$fixture_root/baseline.json" \
	"$fixture_root/left.json" \
	"$fixture_root/right.json"

# 9. Cross-binary readback: bd-upstream reads bdhx claims/unclaims cleanly.
(
	cd "$right_dir"
	"$upstream_bin" show test-aaa --json >/dev/null
	"$upstream_bin" comments test-aaa --json | grep -Fq "Agent crashed" || fail "upstream did not observe bdhx unclaim reason comment"
	"$bdhx_bin" --actor worker1 unclaim test-aaa --json >/dev/null
	"$upstream_bin" show test-aaa --json | grep -Fq '"status": "open"' || fail "upstream did not observe bdhx unclaim status=open"
	"$bdhx_bin" --actor worker9 ready --claim --json | grep -Fq '"dependency_count": 0' || fail "ready --claim --json missing IssueWithCounts fields"
)

# 10. Real two-process concurrent claim contention test (acceptance criterion!).
race_dir="$fixture_root/race"
cp -R "$seed_dir" "$race_dir"
(
	cd "$race_dir"
	"$bdhx_bin" --actor worker-a update test-aaa --claim >"$fixture_root/race-a.out" 2>"$fixture_root/race-a.err" &
	pid_a=$!
	"$bdhx_bin" --actor worker-b update test-aaa --claim >"$fixture_root/race-b.out" 2>"$fixture_root/race-b.err" &
	pid_b=$!
	rc_a=0
	rc_b=0
	wait "$pid_a" || rc_a=$?
	wait "$pid_b" || rc_b=$?
	printf 'Concurrent claim race exits: worker-a=%d worker-b=%d\n' "$rc_a" "$rc_b"
	wins=0
	[[ "$rc_a" == 0 ]] && wins=$((wins + 1))
	[[ "$rc_b" == 0 ]] && wins=$((wins + 1))
	if [[ "$wins" != 1 ]]; then
		cat "$fixture_root/race-a.out" "$fixture_root/race-a.err" >&2
		cat "$fixture_root/race-b.out" "$fixture_root/race-b.err" >&2
		fail "expected strictly 1 concurrent claim winner, got $wins (rc_a=$rc_a rc_b=$rc_b)"
	fi
	winner="worker-a"
	[[ "$rc_b" == 0 ]] && winner="worker-b"
	show_json="$("$upstream_bin" show test-aaa --json)"
	grep -Fq "\"assignee\": \"$winner\"" <<<"$show_json" || fail "upstream show did not observe winner $winner"
	grep -Fq '"status": "in_progress"' <<<"$show_json" || fail "upstream show did not observe status=in_progress"
	claimed_count="$("$upstream_bin" history test-aaa --events --json | grep -c '"event_type": "claimed"' || true)"
	if [[ "$claimed_count" != 1 ]]; then
		fail "expected exactly 1 claimed event in history, got $claimed_count"
	fi
)

printf 'BeadsHX claim/unclaim parity & concurrency: PASS\n'
