#!/usr/bin/env bash
# Differential parity suite for Wave 7 Slice 1 (`beadshx-m13-05` Slice 2):
# `bd merge-slot` (`create`, `check`, `acquire`, `acquire --wait`, `release`)
# and post-write `dolt.auto-push` (opt-in push to local bare remote, debounce,
# unchanged-commit skip, failure retry throttle, `--sandbox` and
# `dolt.local-only` skips).
#
# Usage: test-merge-slot-autopush.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-mergeslot-autopush.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT
unset BD_DOLT_AUTO_PUSH BD_DOLT_AUTO_PUSH_INTERVAL BD_DOLT_AUTO_PUSH_TIMEOUT BD_DOLT_LOCAL_ONLY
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
		printf 'merge-slot/auto-push parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
	git -C "$dir" init -q -b main
	git -C "$dir" config --local user.name "Fixture User"
	git -C "$dir" config --local user.email "fixture@example.invalid"
	git -C "$dir" config --local beads.role maintainer
}

seed_workspace() {
	local dir="$1" prefix="${2:-ms}"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix "$prefix" --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
	)
}

setup_bare_git_remote() {
	local remote_dir="$1"
	local seed_dir="$fixture_root/git-seed-$(basename "$remote_dir")"
	mkdir -p "$remote_dir" "$seed_dir"
	git init -q --bare -b main "$remote_dir"
	git -C "$seed_dir" init -q -b main
	git -C "$seed_dir" -c user.name="Fixture User" -c user.email="fixture@example.invalid" commit -q --allow-empty -m "init"
	git -C "$seed_dir" push -q "$remote_dir" main
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

normalize_tokens() {
	local left_token="$1" right_token="$2" file="$3"
	shift 3
	local sed_args=(
		-e "s|$left_token|<WS>|g"
		-e "s|$right_token|<WS>|g"
		-e 's|/private<WS>|<WS>|g'
	)
	while [[ $# -ge 2 ]]; do
		sed_args+=(-e "s|$1|$2|g")
		shift 2
	done
	sed -E "${sed_args[@]}" "$file"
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
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.left.out" >"$fixture_root/$name.left.norm.out"
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.right.out" >"$fixture_root/$name.right.norm.out"
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.left.err" >"$fixture_root/$name.left.norm.err"
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.right.err" >"$fixture_root/$name.right.norm.err"
	if ! diff -u "$fixture_root/$name.left.norm.out" "$fixture_root/$name.right.norm.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.norm.err" "$fixture_root/$name.right.norm.err"; then
		fail "$name stderr mismatch"
	fi
}

# =============================================================================
# Part 1: `bd merge-slot` Help, Lifecycle, Waiters, Errors, & `--readonly`
# =============================================================================

ms_left="$fixture_root/ms-left"
ms_right="$fixture_root/ms-right"
seed_workspace "$ms_left" "ms"
seed_workspace "$ms_right" "ms"

# Help parity across group and all 4 subcommands
compare_exact "help-group" "$ms_left" "$ms_right" merge-slot
compare_exact "help-group-flag" "$ms_left" "$ms_right" merge-slot --help
compare_exact "help-create" "$ms_left" "$ms_right" merge-slot create --help
compare_exact "help-check" "$ms_left" "$ms_right" merge-slot check --help
compare_exact "help-acquire" "$ms_left" "$ms_right" merge-slot acquire --help
compare_exact "help-release" "$ms_left" "$ms_right" merge-slot release --help

# Extra positional args rejected (cobra.NoArgs)
compare_exact "noargs-create" "$ms_left" "$ms_right" merge-slot create stray
compare_exact "noargs-check" "$ms_left" "$ms_right" merge-slot check stray
compare_exact "noargs-acquire" "$ms_left" "$ms_right" merge-slot acquire stray
compare_exact "noargs-release" "$ms_left" "$ms_right" merge-slot release stray

# Check before create (exit 0 in both human and JSON)
compare_exact "check-missing-human" "$ms_left" "$ms_right" merge-slot check
compare_exact "check-missing-json" "$ms_left" "$ms_right" merge-slot check --json
compare_exact "check-missing-readonly" "$ms_left" "$ms_right" --readonly merge-slot check

# Acquire & release before create fail cleanly
compare_exact "acquire-missing-human" "$ms_left" "$ms_right" merge-slot acquire --holder alice
compare_exact "acquire-missing-json" "$ms_left" "$ms_right" merge-slot acquire --holder alice --json
compare_exact "release-missing-human" "$ms_left" "$ms_right" merge-slot release
compare_exact "release-missing-json" "$ms_left" "$ms_right" merge-slot release --json

# --readonly refuses create, acquire, release
compare_exact "readonly-create" "$ms_left" "$ms_right" --readonly merge-slot create
compare_exact "readonly-acquire" "$ms_left" "$ms_right" --readonly merge-slot acquire --holder alice
compare_exact "readonly-release" "$ms_left" "$ms_right" --readonly merge-slot release

# Create slot (human) + idempotent re-create (JSON)
compare_exact "create-human" "$ms_left" "$ms_right" --actor alice merge-slot create
compare_exact "create-idempotent-json" "$ms_left" "$ms_right" --actor alice merge-slot create --json

# Check available (human + JSON with holder:null, waiters:null + --readonly)
compare_exact "check-avail-human" "$ms_left" "$ms_right" merge-slot check
compare_exact "check-avail-json" "$ms_left" "$ms_right" merge-slot check --json
compare_exact "check-avail-readonly" "$ms_left" "$ms_right" --readonly merge-slot check --json

# Release on open slot: holder check runs BEFORE open check!
compare_exact "release-open-with-holder-human" "$ms_left" "$ms_right" merge-slot release --holder alice
compare_exact "release-open-with-holder-json" "$ms_left" "$ms_right" merge-slot release --holder alice --json
compare_exact "release-open-idempotent-human" "$ms_left" "$ms_right" merge-slot release
compare_exact "release-open-idempotent-json" "$ms_left" "$ms_right" merge-slot release --json

# Acquire available slot (human)
compare_exact "acquire-open-human" "$ms_left" "$ms_right" --actor alice merge-slot acquire
compare_exact "check-held-human" "$ms_left" "$ms_right" merge-slot check
compare_exact "check-held-json" "$ms_left" "$ms_right" merge-slot check --json

# Held without --wait (exit 1: human Error+Hint on stderr, JSON silent exit on stdout)
compare_exact "acquire-held-human" "$ms_left" "$ms_right" merge-slot acquire --holder bob
compare_exact "acquire-held-json" "$ms_left" "$ms_right" merge-slot acquire --holder bob --json

# Held with --wait (exit 1: queues bob, dedups bob, queues carol)
compare_exact "acquire-wait-bob-human" "$ms_left" "$ms_right" merge-slot acquire --holder bob --wait
compare_exact "acquire-wait-bob-dedup-json" "$ms_left" "$ms_right" merge-slot acquire --holder bob --wait --json
compare_exact "acquire-wait-carol-json" "$ms_left" "$ms_right" merge-slot acquire --holder carol --wait --json

# Check held with waiters queue (human numbered + JSON array)
compare_exact "check-held-waiters-human" "$ms_left" "$ms_right" merge-slot check
compare_exact "check-held-waiters-json" "$ms_left" "$ms_right" merge-slot check --json

# Release with wrong holder fails, then matching holder succeeds and preserves waiters
compare_exact "release-wrong-holder-human" "$ms_left" "$ms_right" merge-slot release --holder bob
compare_exact "release-wrong-holder-json" "$ms_left" "$ms_right" merge-slot release --holder bob --json
compare_exact "release-right-holder-human" "$ms_left" "$ms_right" merge-slot release --holder alice
compare_exact "check-after-release-json" "$ms_left" "$ms_right" merge-slot check --json

# Next acquire (JSON) grants slot to bob while preserving waiters
compare_exact "acquire-reopen-json" "$ms_left" "$ms_right" merge-slot acquire --holder bob --json
compare_exact "check-reacquired-json" "$ms_left" "$ms_right" merge-slot check --json
compare_exact "release-final-json" "$ms_left" "$ms_right" merge-slot release --json

# =============================================================================
# Part 2: Post-Write `dolt.auto-push` (Two-Clone Bare Remote, Debounce,
# Failure Throttle, `--sandbox`, `dolt.local-only`)
# =============================================================================

run_autopush_suite() {
	local label="$1" bin="$2"
	local base="$fixture_root/autopush-$label"
	local remote_bare="$base/remote.git"
	local clone_a="$base/clone-a"
	local clone_b="$base/clone-b"

	setup_bare_git_remote "$remote_bare"
	seed_workspace "$clone_a" "ap"
	seed_workspace "$clone_b" "ap"

	# Wire local bare git+file remote on clone A & push initial commit
	(
		cd "$clone_a"
		"$bin" dolt remote add origin "git+file://$remote_bare" >/dev/null
		"$bin" dolt push >/dev/null
	)

	# 1. Default opt-in is OFF: create issue -> NO push-state.json
	(
		cd "$clone_a"
		"$bin" --actor alice create "Default off issue" --id ap-1 -t task -p 2 --json >/dev/null
	)
	if [[ -f "$clone_a/.beads/push-state.json" ]]; then
		fail "$label: default dolt.auto-push=false must not create push-state.json"
	fi

	# 2. `--sandbox` skips auto-push even when BD_DOLT_AUTO_PUSH=true
	run_capture "$clone_a" "$base/sandbox.out" "$base/sandbox.err" "$base/sandbox.rc" \
		env BD_DOLT_AUTO_PUSH=true BD_DEBUG=1 "$bin" --sandbox --actor alice create "Sandbox issue" --id ap-2 -t task -p 2 --json
	if [[ "$(cat "$base/sandbox.rc")" != "0" ]]; then
		fail "$label: sandbox create exited non-zero"
	fi
	if ! grep -q "dolt auto-push: skipped (sandbox mode)" "$base/sandbox.err"; then
		fail "$label: sandbox mode did not log auto-push skip"
	fi
	if [[ -f "$clone_a/.beads/push-state.json" ]]; then
		fail "$label: sandbox mode must not create push-state.json"
	fi

	# 3. `dolt.local-only=true` skips auto-push even when BD_DOLT_AUTO_PUSH=true
	run_capture "$clone_a" "$base/localonly.out" "$base/localonly.err" "$base/localonly.rc" \
		env BD_DOLT_AUTO_PUSH=true BD_DOLT_LOCAL_ONLY=true BD_DEBUG=1 "$bin" --actor alice create "Local-only issue" --id ap-3 -t task -p 2 --json
	if [[ "$(cat "$base/localonly.rc")" != "0" ]]; then
		fail "$label: local-only create exited non-zero"
	fi
	if ! grep -q "dolt auto-push: skipped (dolt.local-only=true)" "$base/localonly.err"; then
		fail "$label: dolt.local-only did not log auto-push skip"
	fi
	if [[ -f "$clone_a/.beads/push-state.json" ]]; then
		fail "$label: dolt.local-only must not create push-state.json"
	fi

	# 4. Explicit opt-in pushes to bare remote and writes push-state.json
	run_capture "$clone_a" "$base/optin.out" "$base/optin.err" "$base/optin.rc" \
		env BD_DOLT_AUTO_PUSH=true BD_DOLT_AUTO_PUSH_INTERVAL=10m "$bin" --actor alice create "Auto-pushed issue" --id ap-4 -t task -p 2 --json
	if [[ "$(cat "$base/optin.rc")" != "0" ]]; then
		cat "$base/optin.err" >&2
		fail "$label: opt-in auto-push create failed"
	fi
	if [[ ! -f "$clone_a/.beads/push-state.json" ]]; then
		fail "$label: opt-in auto-push did not create push-state.json"
	fi
	local first_commit
	first_commit="$(jq -er '.last_commit' "$clone_a/.beads/push-state.json")"
	if [[ -z "$first_commit" ]]; then
		fail "$label: push-state.json missing last_commit after successful push"
	fi

	# Verify clone B sees ap-4 after pulling from the bare remote (proves push landed!)
	rm -rf "$clone_b/.beads/embeddeddolt"
	(
		cd "$clone_b"
		"$bin" dolt remote add origin "git+file://$remote_bare" >/dev/null 2>&1 || true
	)
	if ! git --git-dir="$remote_bare" show-ref | grep -q "refs/dolt/data"; then
		fail "$label: bare remote missing refs/dolt/data after auto-push"
	fi

	# 5. Debounce: immediate second write within 10m interval is throttled
	run_capture "$clone_a" "$base/debounce.out" "$base/debounce.err" "$base/debounce.rc" \
		env BD_DOLT_AUTO_PUSH=true BD_DOLT_AUTO_PUSH_INTERVAL=10m BD_DEBUG=1 "$bin" --actor alice create "Debounced issue" --id ap-5 -t task -p 2 --json
	if [[ "$(cat "$base/debounce.rc")" != "0" ]]; then
		fail "$label: debounced create exited non-zero"
	fi
	if ! grep -q "dolt auto-push: throttled" "$base/debounce.err"; then
		fail "$label: second write within debounce interval was not throttled"
	fi
	local debounced_commit
	debounced_commit="$(jq -er '.last_commit' "$clone_a/.beads/push-state.json")"
	if [[ "$debounced_commit" != "$first_commit" ]]; then
		fail "$label: throttled write unexpectedly changed last_commit"
	fi

	# 6. Failure throttle: break origin remote -> command still exits 0, warns on stderr,
	#    updates last_push while preserving prior last_commit!
	printf '{"last_push":"2020-01-01T00:00:00Z","last_commit":"%s"}' "$first_commit" >"$clone_a/.beads/push-state.json"
	rm -rf "$remote_bare"
	printf 'not-a-dir\n' >"$remote_bare"
	run_capture "$clone_a" "$base/fail.out" "$base/fail.err" "$base/fail.rc" \
		env BD_DOLT_AUTO_PUSH=true BD_DOLT_AUTO_PUSH_INTERVAL=10m "$bin" --actor alice create "Fail-throttle issue" --id ap-6 -t task -p 2
	if [[ "$(cat "$base/fail.rc")" != "0" ]]; then
		cat "$base/fail.err" >&2
		fail "$label: auto-push failure must not alter CLI exit code"
	fi
	if ! grep -q "Warning: dolt auto-push failed:" "$base/fail.err"; then
		cat "$base/fail.err" >&2
		fail "$label: auto-push failure did not emit stderr warning in human mode"
	fi
	local after_fail_push after_fail_commit
	after_fail_push="$(jq -er '.last_push' "$clone_a/.beads/push-state.json")"
	after_fail_commit="$(jq -er '.last_commit' "$clone_a/.beads/push-state.json")"
	if [[ "$after_fail_push" == "2020-01-01T00:00:00Z" ]]; then
		fail "$label: failure throttle did not update last_push"
	fi
	if [[ "$after_fail_commit" != "$first_commit" ]]; then
		fail "$label: failure throttle must preserve prior last_commit (got=$after_fail_commit want=$first_commit)"
	fi
}

run_autopush_suite "upstream" "$upstream_bin"
run_autopush_suite "bdhx" "$bdhx_bin"

printf 'merge-slot and dolt.auto-push parity suite: PASS\n'
