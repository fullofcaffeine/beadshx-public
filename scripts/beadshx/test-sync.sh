#!/usr/bin/env bash
# Differential parity suite for `bd sync` (`cmd:bd/sync`, Tier D1, `beadshx-m13-04`).
#
# Compares `bd-upstream` (oracle) against `bdhx` (candidate) inside isolated
# disposable workspaces using local `file://` Dolt remotes. Covers `bd sync`
# help, `--attempts 0` / `--attempts -1` / `--attempts bogus` errors,
# `--readonly`, `dolt.local-only`, `no-push`, no-remote (`-q` vs default and
# `--json`), named missing `--remote`, fail-closed non-TTY git-origin adoption
# refusal, two-clone push/pull convergence + `is_blocked` repair, `BD_JSON_ENVELOPE=1`,
# and merge conflict exit `2` (human, `-q`, and `--json`).
#
# Usage: test-sync.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-sync.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT
unset BD_NO_REMOTE_ADOPT BD_JSON_ENVELOPE DOLT_REMOTE_USER DOLT_REMOTE_PASSWORD
unset BEADS_DOLT_SERVER_HOST BEADS_DOLT_SERVER_MODE BEADS_DOLT_SHARED_SERVER BEADS_DOLT_SERVER_PORT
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
export GOPATH="${GOPATH:-$(go env GOPATH)}"
export GOMODCACHE="${GOMODCACHE:-$(go env GOMODCACHE)}"
export GOCACHE="${GOCACHE:-$(go env GOCACHE)}"
export HOME="$fixture_root/home"
export XDG_CONFIG_HOME="$fixture_root/config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
touch "$fixture_root/.beadshx-disposable-fixture"
"$guard" "$fixture_root" >/dev/null

cleanup() {
	local status=$?
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'sync parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
	local dir="$1"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix sy --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Blocker item" --id sy-1 -t task -p 1 --json >/dev/null
		"$upstream_bin" --actor alice create "Dependent item" --id sy-2 -t task -p 2 --json >/dev/null
	)
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

normalize_paths() {
	local left_token="$1" right_token="$2" file="$3"
	sed -E \
		-e "s|$left_token|<WS>|g" \
		-e "s|$right_token|<WS>|g" \
		-e 's|/private<WS>|<WS>|g' \
		-e 's/"(created_at|updated_at|closed_at)": "[^"]*"/"\1": "<TS>"/g' \
		"$file"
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
		printf '=== %s left stdout ===\n' "$name" >&2
		cat "$fixture_root/$name.left.out" >&2
		printf '=== %s left stderr ===\n' "$name" >&2
		cat "$fixture_root/$name.left.err" >&2
		printf '=== %s right stdout ===\n' "$name" >&2
		cat "$fixture_root/$name.right.out" >&2
		printf '=== %s right stderr ===\n' "$name" >&2
		cat "$fixture_root/$name.right.err" >&2
		fail "$name exit code mismatch: upstream=$lrc bdhx=$rrc"
	fi
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.left.out" >"$fixture_root/$name.left.norm.out"
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.right.out" >"$fixture_root/$name.right.norm.out"
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.left.err" >"$fixture_root/$name.left.norm.err"
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.right.err" >"$fixture_root/$name.right.norm.err"
	if ! diff -u "$fixture_root/$name.left.norm.out" "$fixture_root/$name.right.norm.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.norm.err" "$fixture_root/$name.right.norm.err"; then
		fail "$name stderr mismatch"
	fi
}

# 1. Help page and flag validation errors (`--attempts 0`, `-1`, `bogus`, `--readonly`).
help_ws="$fixture_root/help-ws"
seed_workspace "$help_ws"
compare_exact "sync_help" "$help_ws" "$help_ws" sync --help
compare_exact "sync_attempts_zero_human" "$help_ws" "$help_ws" sync --attempts 0
compare_exact "sync_attempts_zero_json" "$help_ws" "$help_ws" sync --attempts 0 --json
compare_exact "sync_attempts_neg_human" "$help_ws" "$help_ws" sync --attempts -1
compare_exact "sync_attempts_bogus" "$help_ws" "$help_ws" sync --attempts bogus
compare_exact "sync_readonly_human" "$help_ws" "$help_ws" --readonly sync
compare_exact "sync_readonly_json" "$help_ws" "$help_ws" --readonly sync --json

# 2. `dolt.local-only=true` (human + JSON, exit 0).
local_left="$fixture_root/local-left"
local_right="$fixture_root/local-right"
seed_workspace "$local_left"
seed_workspace "$local_right"
printf 'dolt.local-only: true\n' >>"$local_left/.beads/config.yaml"
printf 'dolt.local-only: true\n' >>"$local_right/.beads/config.yaml"
compare_exact "sync_local_only_human" "$local_left" "$local_right" sync
compare_exact "sync_local_only_json" "$local_left" "$local_right" sync --json

# 3. No-remote solo workspace (`-q` vs default, `--json`, named missing `--remote`).
norem_left="$fixture_root/norem-left"
norem_right="$fixture_root/norem-right"
seed_workspace "$norem_left"
seed_workspace "$norem_right"
compare_exact "sync_no_remote_human" "$norem_left" "$norem_right" sync
compare_exact "sync_no_remote_quiet" "$norem_left" "$norem_right" sync -q
compare_exact "sync_no_remote_json" "$norem_left" "$norem_right" sync --json
compare_exact "sync_named_missing_remote" "$norem_left" "$norem_right" sync --remote missing

# 4. Fail-closed git-origin adoption refusal (non-TTY) and `--no-adopt`.
adopt_left="$fixture_root/adopt-left"
adopt_right="$fixture_root/adopt-right"
seed_workspace "$adopt_left"
seed_workspace "$adopt_right"
git -C "$adopt_left" remote add origin "https://example.invalid/org/repo.git"
git -C "$adopt_right" remote add origin "https://example.invalid/org/repo.git"
compare_exact "sync_adopt_refuse_human" "$adopt_left" "$adopt_right" sync
compare_exact "sync_adopt_refuse_json" "$adopt_left" "$adopt_right" sync --json
compare_exact "sync_no_adopt_quiet" "$adopt_left" "$adopt_right" sync --no-adopt -q

# 5. Two-clone push/pull convergence, `no-push`, `is_blocked` repair, and JSON envelope.
clone_a_left="$fixture_root/clone-a-left"
clone_a_right="$fixture_root/clone-a-right"
remote_left="$fixture_root/remote-left"
remote_right="$fixture_root/remote-right"
mkdir -p "$remote_left" "$remote_right"
seed_workspace "$clone_a_left"
seed_workspace "$clone_a_right"
(cd "$clone_a_left" && "$upstream_bin" dolt remote add origin "file://$remote_left" >/dev/null && "$upstream_bin" dolt push >/dev/null)
(cd "$clone_a_right" && "$bdhx_bin" dolt remote add origin "file://$remote_right" >/dev/null && "$bdhx_bin" dolt push >/dev/null)

clone_b_left="$fixture_root/clone-b-left"
clone_b_right="$fixture_root/clone-b-right"
cp -R "$clone_a_left" "$clone_b_left"
cp -R "$clone_a_right" "$clone_b_right"

# Clone A adds blocking edge sy-2 -> sy-1 and syncs.
(cd "$clone_a_left" && "$upstream_bin" --actor alice dep add sy-2 sy-1 --type blocks >/dev/null)
(cd "$clone_a_right" && "$bdhx_bin" --actor alice dep add sy-2 sy-1 --type blocks >/dev/null)
compare_exact "sync_clone_a_push_human" "$clone_a_left" "$clone_a_right" sync

# Clone B pulls via `bd sync --json` and sees sy-2 blocked in `bd ready --json`.
compare_exact "sync_clone_b_pull_json" "$clone_b_left" "$clone_b_right" sync --json
compare_exact "sync_clone_b_ready_after_block" "$clone_b_left" "$clone_b_right" ready --json

# Clone A closes sy-1 and pushes via quiet `bd sync -q`; Clone B pulls under BD_JSON_ENVELOPE=1 and sees sy-2 unblocked.
(cd "$clone_a_left" && "$upstream_bin" --actor alice close sy-1 -r "done" >/dev/null)
(cd "$clone_a_right" && "$bdhx_bin" --actor alice close sy-1 -r "done" >/dev/null)
compare_exact "sync_clone_a_quiet" "$clone_a_left" "$clone_a_right" sync -q

BD_JSON_ENVELOPE=1 compare_exact "sync_clone_b_envelope_json" "$clone_b_left" "$clone_b_right" sync --json
compare_exact "sync_clone_b_ready_after_unblock" "$clone_b_left" "$clone_b_right" ready --json

# `no-push: true` clone still pulls and repairs is_blocked, skips push, exits 0.
nopush_left="$fixture_root/nopush-left"
nopush_right="$fixture_root/nopush-right"
cp -R "$clone_b_left" "$nopush_left"
cp -R "$clone_b_right" "$nopush_right"
printf '\nno-push: true\n' >>"$nopush_left/.beads/config.yaml"
printf '\nno-push: true\n' >>"$nopush_right/.beads/config.yaml"
compare_exact "sync_no_push_human" "$nopush_left" "$nopush_right" sync
compare_exact "sync_no_push_json" "$nopush_left" "$nopush_right" sync --json

# 6. Merge conflict -> exit 2 (human, `-q`, and `--json`).
# Both clones edit non-scalar `notes` on sy-2 concurrently; auto-merge declines and halts with exit 2.
(cd "$clone_a_left" && "$upstream_bin" --actor alice update sy-2 --notes "Remote note A" >/dev/null && "$upstream_bin" sync -q)
(cd "$clone_a_right" && "$bdhx_bin" --actor alice update sy-2 --notes "Remote note A" >/dev/null && "$bdhx_bin" sync -q)
(cd "$clone_b_left" && "$upstream_bin" --actor bob update sy-2 --notes "Local note B" >/dev/null)
(cd "$clone_b_right" && "$bdhx_bin" --actor bob update sy-2 --notes "Local note B" >/dev/null)

compare_exact "sync_conflict_human_exit2" "$clone_b_left" "$clone_b_right" sync
[[ "$(cat "$fixture_root/sync_conflict_human_exit2.right.rc")" == "2" ]] || fail "expected exit 2 on conflict (human)"

compare_exact "sync_conflict_quiet_exit2" "$clone_b_left" "$clone_b_right" sync -q
[[ "$(cat "$fixture_root/sync_conflict_quiet_exit2.right.rc")" == "2" ]] || fail "expected exit 2 on conflict (-q)"

compare_exact "sync_conflict_json_exit2" "$clone_b_left" "$clone_b_right" sync --json
[[ "$(cat "$fixture_root/sync_conflict_json_exit2.right.rc")" == "2" ]] || fail "expected exit 2 on conflict (--json)"

printf 'sync parity: PASS\n'
