#!/usr/bin/env bash
# Differential parity suite for `bd backup restore` and `bd admin` / `bd admin reset`
# (`beadshx-m12-05`).
# Compares `bd-upstream` against `bdhx` inside isolated disposable workspaces
# across help pages, flag/arg errors, backup restore lifecycle (missing dir,
# unconfigured default backup dir, without --force refusal, --force recovery of
# exact logical state, --json silent success, cross-project _project_id sync,
# --readonly refusal, exclusive workspace gate contention), and `bd admin` /
# `bd admin reset` (group help, reset help, top-level reset unknown-command,
# unported cleanup/compact, no-workspace refusal, embedded-mode refusal without
# mutating .beads or user hooks, linked worktree safety, and --readonly parity).
# Usage: test-restore-reset.sh [ORACLE [CANDIDATE]]
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
upstream_bin="${1:-${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}}"
bdhx_bin="${2:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
for binary in "$upstream_bin" "$bdhx_bin"; do
	if [[ ! -x "$binary" ]]; then
		printf 'required binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
upstream_bin="$(cd "$(dirname "$upstream_bin")" && pwd -P)/$(basename "$upstream_bin")"
bdhx_bin="$(cd "$(dirname "$bdhx_bin")" && pwd -P)/$(basename "$bdhx_bin")"

guard="$repository_root/scripts/beadshx/assert-disposable-workspace.sh"
tmp_base="${TMPDIR:-/tmp}"
tmp_base="${tmp_base%/}"
fixture_root="$(mktemp -d "$tmp_base/beadshx-restore-reset.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT
unset BD_BACKUP_ENABLED BD_BACKUP_INTERVAL BD_BACKUP_GIT_REPO BD_JSON_ENVELOPE
unset BEADS_DOLT_SERVER_HOST BEADS_DOLT_SERVER_MODE BEADS_DOLT_SHARED_SERVER
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES
unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export GOWORK=off
export TZ=UTC
export NO_COLOR=1
export BEADS_TELEMETRY_DISABLED=1
export BEADS_NO_AUTO_FLUSH=1
export BD_DISABLE_METRICS=1
export BD_DISABLE_EVENT_FLUSH=1
export HOME="$fixture_root/home"
export XDG_CONFIG_HOME="$fixture_root/config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
touch "$fixture_root/.beadshx-disposable-fixture"
"$guard" "$fixture_root" >/dev/null

gate_pids=()
cleanup() {
	local status=$?
	for pid in "${gate_pids[@]}"; do
		kill -TERM "$pid" 2>/dev/null || true
		wait "$pid" 2>/dev/null || true
	done
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'restore/reset parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
	git -C "$dir" config --local user.name "Fixture User"
	git -C "$dir" config --local user.email "fixture@example.invalid"
	git -C "$dir" config --local beads.role maintainer
}

seed_workspace() {
	local dir="$1" prefix="${2:-rr}"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix "$prefix" --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Original item one" --id "${prefix}-1" -t task -p 2 --json >/dev/null
		"$upstream_bin" --actor alice create "Original item two" --id "${prefix}-2" -t bug -p 1 --json >/dev/null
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

normalize_paths() {
	local left_token="$1" right_token="$2"
	sed -E \
		-e "s|$left_token|<SIDE>|g" \
		-e "s|$right_token|<SIDE>|g" \
		-e "s|/private<SIDE>|<SIDE>|g" \
		-e 's/Backup synced in [^[:space:]]+/Backup synced in <DUR>/g'
}

compare_list_scrub_ts() {
	local name="$1" left_dir="$2" right_dir="$3"
	shift 3
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	local lrc rrc
	lrc="$(cat "$fixture_root/$name.left.rc")"
	rrc="$(cat "$fixture_root/$name.right.rc")"
	[[ "$lrc" == "$rrc" ]] || fail "$name exit code mismatch: upstream=$lrc bdhx=$rrc"
	diff -u \
		<(sed -E 's/"(created_at|updated_at|closed_at)": "[^"]+"/"\1": "<TS>"/g' "$fixture_root/$name.left.out") \
		<(sed -E 's/"(created_at|updated_at|closed_at)": "[^"]+"/"\1": "<TS>"/g' "$fixture_root/$name.right.out") \
		|| fail "$name stdout mismatch"
	diff -u "$fixture_root/$name.left.err" "$fixture_root/$name.right.err" || fail "$name stderr mismatch"
}

hold_shared_gate() {
	local lock_path="$1" ready_file="$2"
	: >"$lock_path"
	python3 -I -c '
import fcntl, signal, sys
path = sys.argv[1]
with open(path, "rb") as handle:
    fcntl.flock(handle, fcntl.LOCK_SH)
    print("locked", flush=True)
    signal.pause()
' "$lock_path" >"$ready_file" &
	local pid=$!
	gate_pids+=("$pid")
	for _ in {1..200}; do
		if grep -qx locked "$ready_file" 2>/dev/null; then
			printf '%s' "$pid"
			return 0
		fi
		sleep 0.05
	done
	fail "gate helper did not lock $lock_path"
}

stop_gate_pid() {
	local pid="$1"
	kill -TERM "$pid" 2>/dev/null || true
	wait "$pid" 2>/dev/null || true
}

# 1. Exact help, flag, and argument error parity (no workspace needed).
no_ws="$fixture_root/no-workspace"
mkdir -p "$no_ws"
compare_exact "help-backup-restore" "$no_ws" "$no_ws" backup restore --help
compare_exact "help-cmd-backup-restore" "$no_ws" "$no_ws" help backup restore
compare_exact "backup-restore-two-args" "$no_ws" "$no_ws" backup restore one two
compare_exact "backup-restore-unknown-flag" "$no_ws" "$no_ws" backup restore --bogus-flag
compare_exact "backup-restore-short-f" "$no_ws" "$no_ws" backup restore -f
compare_exact "backup-restore-no-ws" "$no_ws" "$no_ws" backup restore

compare_exact "help-admin" "$no_ws" "$no_ws" admin --help
compare_exact "bare-admin" "$no_ws" "$no_ws" admin
compare_exact "admin-unknown-subcmd" "$no_ws" "$no_ws" admin unknown-subcmd
compare_exact "admin-unknown-flag" "$no_ws" "$no_ws" admin --bogus-flag
compare_exact "help-cmd-admin" "$no_ws" "$no_ws" help admin
compare_exact "help-admin-reset" "$no_ws" "$no_ws" admin reset --help
compare_exact "help-cmd-admin-reset" "$no_ws" "$no_ws" help admin reset
compare_exact "admin-reset-unknown-flag" "$no_ws" "$no_ws" admin reset --bogus-flag
compare_exact "admin-reset-short-f" "$no_ws" "$no_ws" admin reset -f
compare_exact "admin-reset-no-ws" "$no_ws" "$no_ws" admin reset
compare_exact "top-level-reset-unknown" "$no_ws" "$no_ws" reset --help

# Unported admin subcommands refuse cleanly without Usage spam.
for sub in cleanup compact; do
	rc=0
	(cd "$no_ws" && "$bdhx_bin" admin "$sub" </dev/null) >"$fixture_root/admin-$sub.out" 2>"$fixture_root/admin-$sub.err" || rc=$?
	[[ "$rc" -eq 1 ]] || fail "admin $sub expected exit 1, got $rc"
	[[ ! -s "$fixture_root/admin-$sub.out" ]] || fail "admin $sub expected empty stdout"
	[[ "$(<"$fixture_root/admin-$sub.err")" == "Error: admin $sub is not available yet in this build" ]] \
		|| fail "admin $sub unexpected stderr: $(<"$fixture_root/admin-$sub.err")"
done

# 2. Seed and clone two identical embedded workspaces for backup restore parity.
seed_dir="$fixture_root/seed"
left_dir="$fixture_root/left"
right_dir="$fixture_root/right"
seed_workspace "$seed_dir" rr
cp -a "$seed_dir" "$left_dir"
cp -a "$seed_dir" "$right_dir"

# 2a. Pre-flight missing backup directory refusal leaves existing workspace intact.
compare_exact "restore-missing-dir" "$left_dir" "$right_dir" backup restore "$fixture_root/does-not-exist"
compare_exact "after-missing-dir-list" "$left_dir" "$right_dir" list --all --json

# 2b. Unconfigured default backup restore (empty .beads/backup) fails cleanly and leaves workspace intact.
run_capture "$left_dir" "$fixture_root/unconf.left.out" "$fixture_root/unconf.left.err" "$fixture_root/unconf.left.rc" "$upstream_bin" backup restore
run_capture "$right_dir" "$fixture_root/unconf.right.out" "$fixture_root/unconf.right.err" "$fixture_root/unconf.right.rc" "$bdhx_bin" backup restore
[[ "$(cat "$fixture_root/unconf.left.rc")" == "1" && "$(cat "$fixture_root/unconf.right.rc")" == "1" ]] \
	|| fail "unconfigured backup restore should exit 1"
diff -u <(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/unconf.left.err") \
	<(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/unconf.right.err") \
	|| fail "unconfigured backup restore stderr mismatch"
compare_exact "after-unconf-list" "$left_dir" "$right_dir" list --all --json

# 2c. backup init + sync, then mutate workspace, then refuse restore without --force, then restore --force!
left_dest="$fixture_root/left-backup-dest"
right_dest="$fixture_root/right-backup-dest"
(cd "$left_dir" && "$upstream_bin" backup init "$left_dest" >/dev/null && "$upstream_bin" backup sync >/dev/null)
(cd "$right_dir" && "$bdhx_bin" backup init "$right_dest" >/dev/null && "$bdhx_bin" backup sync >/dev/null)

# Mutate both workspaces after backup: add rr-3 and close rr-1.
(cd "$left_dir" && "$upstream_bin" --actor bob create "Ephemeral post-backup item" --id rr-3 -t task -p 3 --json >/dev/null && "$upstream_bin" --actor bob close rr-1 --reason "mutated" --json >/dev/null)
(cd "$right_dir" && "$bdhx_bin" --actor bob create "Ephemeral post-backup item" --id rr-3 -t task -p 3 --json >/dev/null && "$bdhx_bin" --actor bob close rr-1 --reason "mutated" --json >/dev/null)
compare_list_scrub_ts "pre-restore-mutated-list" "$left_dir" "$right_dir" list --all --json

# Without --force: refuses because database already exists, leaving mutated state untouched.
run_capture "$left_dir" "$fixture_root/noforce.left.out" "$fixture_root/noforce.left.err" "$fixture_root/noforce.left.rc" "$upstream_bin" backup restore "$left_dest"
run_capture "$right_dir" "$fixture_root/noforce.right.out" "$fixture_root/noforce.right.err" "$fixture_root/noforce.right.rc" "$bdhx_bin" backup restore "$right_dest"
[[ "$(cat "$fixture_root/noforce.left.rc")" == "1" && "$(cat "$fixture_root/noforce.right.rc")" == "1" ]] \
	|| fail "backup restore without --force should exit 1"
diff -u <(normalize_paths "$left_dest" "$right_dest" <"$fixture_root/noforce.left.err") \
	<(normalize_paths "$left_dest" "$right_dest" <"$fixture_root/noforce.right.err") \
	|| fail "backup restore without --force stderr mismatch"
compare_list_scrub_ts "after-noforce-still-mutated" "$left_dir" "$right_dir" list --all --json

# With --readonly: refuses cleanly.
run_capture "$left_dir" "$fixture_root/ro.left.out" "$fixture_root/ro.left.err" "$fixture_root/ro.left.rc" "$upstream_bin" --readonly backup restore --force "$left_dest"
run_capture "$right_dir" "$fixture_root/ro.right.out" "$fixture_root/ro.right.err" "$fixture_root/ro.right.rc" "$bdhx_bin" --readonly backup restore --force "$right_dest"
[[ "$(cat "$fixture_root/ro.left.rc")" == "1" && "$(cat "$fixture_root/ro.right.rc")" == "1" ]] \
	|| fail "--readonly backup restore should exit 1"
diff -u <(normalize_paths "$left_dest" "$right_dest" <"$fixture_root/ro.left.err") \
	<(normalize_paths "$left_dest" "$right_dest" <"$fixture_root/ro.right.err") \
	|| fail "--readonly backup restore stderr mismatch"

# With --force (human mode): prints exact `✓ Restore complete`, restores logical state (rr-3 gone, rr-1 open),
# writes .beads/dolt-backup.json, and allows subsequent `bd backup sync`.
run_capture "$left_dir" "$fixture_root/restore-h.left.out" "$fixture_root/restore-h.left.err" "$fixture_root/restore-h.left.rc" "$upstream_bin" backup restore --force "$left_dest"
run_capture "$right_dir" "$fixture_root/restore-h.right.out" "$fixture_root/restore-h.right.err" "$fixture_root/restore-h.right.rc" "$bdhx_bin" backup restore --force "$right_dest"
[[ "$(cat "$fixture_root/restore-h.left.rc")" == "0" && "$(cat "$fixture_root/restore-h.right.rc")" == "0" ]] \
	|| fail "backup restore --force (human) failed"
diff -u "$fixture_root/restore-h.left.out" "$fixture_root/restore-h.right.out" || fail "backup restore --force stdout mismatch"
diff -u "$fixture_root/restore-h.left.err" "$fixture_root/restore-h.right.err" || fail "backup restore --force stderr mismatch"
[[ -f "$right_dir/.beads/dolt-backup.json" ]] || fail "backup restore did not register .beads/dolt-backup.json"
compare_exact "post-restore-human-list" "$left_dir" "$right_dir" list --all --json
if grep -Fq '"rr-3"' "$fixture_root/post-restore-human-list.right.out"; then
	fail "post-restore workspace still contains mutated issue rr-3"
fi
if ! grep -Fq '"rr-1"' "$fixture_root/post-restore-human-list.right.out"; then
	fail "post-restore workspace missing restored issue rr-1"
fi

# Verify backup sync works immediately after restore without separate `backup init`.
run_capture "$left_dir" "$fixture_root/postsync.left.out" "$fixture_root/postsync.left.err" "$fixture_root/postsync.left.rc" "$upstream_bin" backup sync
run_capture "$right_dir" "$fixture_root/postsync.right.out" "$fixture_root/postsync.right.err" "$fixture_root/postsync.right.rc" "$bdhx_bin" backup sync
[[ "$(cat "$fixture_root/postsync.left.rc")" == "0" && "$(cat "$fixture_root/postsync.right.rc")" == "0" ]] \
	|| fail "backup sync after restore failed"
diff -u <(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/postsync.left.out") \
	<(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/postsync.right.out") \
	|| fail "backup sync after restore stdout mismatch"

# Mutate again and test `backup restore --force --json`: matches upstream exact stdout (no JSON payload).
(cd "$left_dir" && "$upstream_bin" --actor bob create "Transient json item" --id rr-4 -t task -p 2 --json >/dev/null)
(cd "$right_dir" && "$bdhx_bin" --actor bob create "Transient json item" --id rr-4 -t task -p 2 --json >/dev/null)
run_capture "$left_dir" "$fixture_root/restore-j.left.out" "$fixture_root/restore-j.left.err" "$fixture_root/restore-j.left.rc" "$upstream_bin" backup restore --force --json "$left_dest"
run_capture "$right_dir" "$fixture_root/restore-j.right.out" "$fixture_root/restore-j.right.err" "$fixture_root/restore-j.right.rc" "$bdhx_bin" backup restore --force --json "$right_dest"
[[ "$(cat "$fixture_root/restore-j.left.rc")" == "0" && "$(cat "$fixture_root/restore-j.right.rc")" == "0" ]] \
	|| fail "backup restore --force --json failed"
diff -u "$fixture_root/restore-j.left.out" "$fixture_root/restore-j.right.out" || fail "backup restore --force --json stdout mismatch"
diff -u "$fixture_root/restore-j.left.err" "$fixture_root/restore-j.right.err" || fail "backup restore --force --json stderr mismatch"
[[ -z "$(tr -d '\n' <"$fixture_root/restore-j.right.out")" ]] || fail "backup restore --json must emit no JSON payload on stdout"
compare_exact "post-restore-json-list" "$left_dir" "$right_dir" list --all --json

# 2d. Cross-project _project_id sync on `backup restore --force`:
# Restore a backup from workspace rr into a freshly initialized workspace dst with a distinct project_id.
dst_left="$fixture_root/dst-left"
dst_right="$fixture_root/dst-right"
seed_workspace "$dst_left" dst
cp -a "$dst_left" "$dst_right"
old_pid="$(jq -er '.project_id' "$dst_right/.beads/metadata.json")"
src_pid="$(jq -er '.project_id' "$seed_dir/.beads/metadata.json")"
[[ "$old_pid" != "$src_pid" ]] || fail "seed workspaces unexpectedly shared project_id"

run_capture "$dst_left" "$fixture_root/xproj.left.out" "$fixture_root/xproj.left.err" "$fixture_root/xproj.left.rc" "$upstream_bin" backup restore --force "$left_dest"
run_capture "$dst_right" "$fixture_root/xproj.right.out" "$fixture_root/xproj.right.err" "$fixture_root/xproj.right.rc" "$bdhx_bin" backup restore --force "$right_dest"
[[ "$(cat "$fixture_root/xproj.left.rc")" == "0" && "$(cat "$fixture_root/xproj.right.rc")" == "0" ]] \
	|| fail "cross-project backup restore --force failed"
diff -u "$fixture_root/xproj.left.out" "$fixture_root/xproj.right.out" || fail "cross-project restore stdout mismatch"
diff -u "$fixture_root/xproj.left.err" "$fixture_root/xproj.right.err" || fail "cross-project restore stderr mismatch"
new_left_pid="$(jq -er '.project_id' "$dst_left/.beads/metadata.json")"
new_right_pid="$(jq -er '.project_id' "$dst_right/.beads/metadata.json")"
[[ "$new_right_pid" == "$src_pid" && "$new_left_pid" == "$src_pid" ]] \
	|| fail "cross-project restore did not sync project_id (want $src_pid, got left=$new_left_pid right=$new_right_pid)"
# Subsequent read must pass identity validation without mismatch.
compare_exact "xproj-post-list" "$dst_left" "$dst_right" list --all --json

# 2e. Exclusive workspace gate contention: a live shared holder blocks `backup restore --force` with exact refusal.
gate_left="$fixture_root/gate-left"
gate_right="$fixture_root/gate-right"
cp -a "$seed_dir" "$gate_left"
cp -a "$seed_dir" "$gate_right"
pid_l="$(hold_shared_gate "$gate_left/.beads.gate.lock" "$fixture_root/gate-left.ready")"
pid_r="$(hold_shared_gate "$gate_right/.beads.gate.lock" "$fixture_root/gate-right.ready")"
run_capture "$gate_left" "$fixture_root/gbusy.left.out" "$fixture_root/gbusy.left.err" "$fixture_root/gbusy.left.rc" "$upstream_bin" backup restore --force "$left_dest"
run_capture "$gate_right" "$fixture_root/gbusy.right.out" "$fixture_root/gbusy.right.err" "$fixture_root/gbusy.right.rc" "$bdhx_bin" backup restore --force "$right_dest"
stop_gate_pid "$pid_l"
stop_gate_pid "$pid_r"
[[ "$(cat "$fixture_root/gbusy.left.rc")" == "1" && "$(cat "$fixture_root/gbusy.right.rc")" == "1" ]] \
	|| fail "exclusive gate contention should exit 1"
diff -u "$fixture_root/gbusy.left.out" "$fixture_root/gbusy.right.out" || fail "exclusive gate busy stdout mismatch"
diff -u <(normalize_paths "$gate_left" "$gate_right" <"$fixture_root/gbusy.left.err") \
	<(normalize_paths "$gate_left" "$gate_right" <"$fixture_root/gbusy.right.err") \
	|| fail "exclusive gate busy stderr mismatch"
[[ ! -e "$gate_right/.beads.gate.lock.info" ]] || fail "exclusive gate left stale .info sidecar behind"

# 3. `bd admin reset` differential parity in embedded mode, linked worktrees, and hook preservation.
reset_left="$fixture_root/reset-left"
reset_right="$fixture_root/reset-right"
cp -a "$seed_dir" "$reset_left"
cp -a "$seed_dir" "$reset_right"

# Plant a user-owned hook and a bd-owned hook in both repos to confirm zero mutations on refusal.
for side in "$reset_left" "$reset_right"; do
	mkdir -p "$side/.git/hooks"
	printf '#!/bin/sh\necho user-owned-hook\n' >"$side/.git/hooks/pre-commit"
	chmod +x "$side/.git/hooks/pre-commit"
	printf '#!/bin/sh\n# bd-shim v2\nexec bd hooks run post-merge "$@"\n' >"$side/.git/hooks/post-merge"
	chmod +x "$side/.git/hooks/post-merge"
done

compare_exact "admin-reset-embedded-dryrun" "$reset_left" "$reset_right" admin reset
compare_exact "admin-reset-embedded-dryrun-json" "$reset_left" "$reset_right" admin reset --json
compare_exact "admin-reset-embedded-force" "$reset_left" "$reset_right" admin reset --force
compare_exact "admin-reset-embedded-readonly" "$reset_left" "$reset_right" --readonly admin reset --force
[[ -d "$reset_right/.beads" ]] || fail "embedded admin reset unexpectedly deleted .beads"
[[ -f "$reset_right/.git/hooks/pre-commit" && -f "$reset_right/.git/hooks/post-merge" ]] \
	|| fail "embedded admin reset unexpectedly modified git hooks"

# Linked git worktree parity: running `admin reset` inside a linked worktree matches upstream
# and leaves the main repository's .beads and shared hooks intact.
for side in "$reset_left" "$reset_right"; do
	printf '# test\n' >"$side/README.md"
	git -C "$side" add README.md
	git -C "$side" commit -q --no-verify -m "init"
done
wt_left="$fixture_root/wt-left"
wt_right="$fixture_root/wt-right"
git -C "$reset_left" worktree add -q "$wt_left" HEAD
git -C "$reset_right" worktree add -q "$wt_right" HEAD
compare_exact "admin-reset-worktree" "$wt_left" "$wt_right" admin reset
compare_exact "admin-reset-worktree-force" "$wt_left" "$wt_right" admin reset --force
[[ -d "$reset_right/.beads" ]] || fail "worktree admin reset unexpectedly touched main repo .beads"
[[ -f "$reset_right/.git/hooks/pre-commit" ]] || fail "worktree admin reset unexpectedly touched user hook"

printf 'BeadsHX backup restore & admin reset differential parity: PASS\n'
