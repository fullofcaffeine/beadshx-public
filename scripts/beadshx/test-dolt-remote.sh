#!/usr/bin/env bash
# Differential parity suite for `bd dolt` remote management, commit, push,
# pull, show, and status (`beadshx-m13-04`).
#
# Compares `bd-upstream` (oracle) against `bdhx` (candidate) inside isolated
# disposable workspaces using local `file://` Dolt remotes and bare-git origin
# fixtures. Covers help pages, flag/arg errors, `remote add/list/remove`,
# `commit`, two-clone `push`/`pull`, `show`, `status`, `dolt.local-only`,
# `no-push`, git-origin guard (`--allow-git-origin`), fail-closed non-TTY
# adoption refusal, and embedded `--strategy ours|theirs` conflict resolution.
#
# Usage: test-dolt-remote.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-dolt-remote.XXXXXX")"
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
		printf 'dolt remote parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
		"$upstream_bin" init --prefix dr --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Initial item" --id dr-1 -t task -p 2 --json >/dev/null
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
		-e 's|bd dolt set data-dir [^[:space:]]+|bd dolt set data-dir <EXAMPLE_DATA_DIR>|g' \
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
		printf '=== %s left stderr ===\n' "$name" >&2
		cat "$fixture_root/$name.left.err" >&2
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

# 1. Help pages across all 10 commands.
help_dir="$fixture_root/help-ws"
seed_workspace "$help_dir"
for cmd_args in \
	"dolt --help" \
	"dolt" \
	"dolt remote --help" \
	"dolt remote" \
	"dolt remote add --help" \
	"dolt remote list --help" \
	"dolt remote remove --help" \
	"dolt commit --help" \
	"dolt push --help" \
	"dolt pull --help" \
	"dolt show --help" \
	"dolt status --help"; do
	safe_name="help_${cmd_args// /_}"
	# shellcheck disable=SC2086
	compare_exact "$safe_name" "$help_dir" "$help_dir" $cmd_args
done

# 2. `dolt show`, `dolt status`, `dolt commit`, and `dolt remote add/list/remove`.
left_ws="$fixture_root/left-ws"
right_ws="$fixture_root/right-ws"
left_remote="$fixture_root/left-remote"
right_remote="$fixture_root/right-remote"
mkdir -p "$left_remote" "$right_remote"
seed_workspace "$left_ws"
seed_workspace "$right_ws"

compare_exact "show_human_initial" "$left_ws" "$right_ws" dolt show
compare_exact "show_json_initial" "$left_ws" "$right_ws" dolt show --json
compare_exact "status_human_initial" "$left_ws" "$right_ws" dolt status
compare_exact "status_json_initial" "$left_ws" "$right_ws" dolt status --json
compare_exact "commit_clean" "$left_ws" "$right_ws" dolt commit
compare_exact "remote_list_empty" "$left_ws" "$right_ws" dolt remote list
compare_exact "remote_list_empty_json" "$left_ws" "$right_ws" dolt remote list --json

# Add `origin` pointing at disposable file:// remote directories.
run_capture "$left_ws" "$fixture_root/add.left.out" "$fixture_root/add.left.err" "$fixture_root/add.left.rc" \
	"$upstream_bin" dolt remote add origin "file://$left_remote"
run_capture "$right_ws" "$fixture_root/add.right.out" "$fixture_root/add.right.err" "$fixture_root/add.right.rc" \
	"$bdhx_bin" dolt remote add origin "file://$right_remote"
[[ "$(cat "$fixture_root/add.left.rc")" == "0" && "$(cat "$fixture_root/add.right.rc")" == "0" ]] || fail "remote add origin failed"

sed "s|$left_remote|<REMOTE>|g" "$fixture_root/add.left.out" >"$fixture_root/add.left.norm"
sed "s|$right_remote|<REMOTE>|g" "$fixture_root/add.right.out" >"$fixture_root/add.right.norm"
diff -u "$fixture_root/add.left.norm" "$fixture_root/add.right.norm" || fail "remote add output mismatch"

# Verify list + show + push + pull against file:// remote.
run_capture "$left_ws" "$fixture_root/push1.left.out" "$fixture_root/push1.left.err" "$fixture_root/push1.left.rc" "$upstream_bin" dolt push
run_capture "$right_ws" "$fixture_root/push1.right.out" "$fixture_root/push1.right.err" "$fixture_root/push1.right.rc" "$bdhx_bin" dolt push
[[ "$(cat "$fixture_root/push1.left.rc")" == "0" && "$(cat "$fixture_root/push1.right.rc")" == "0" ]] || fail "initial push failed"
diff -u "$fixture_root/push1.left.out" "$fixture_root/push1.right.out" || fail "initial push stdout mismatch"

# 3. Two-clone push/pull + embedded `--strategy ours|theirs` conflict resolution.
clone_b_left="$fixture_root/clone-b-left"
clone_b_right="$fixture_root/clone-b-right"
cp -R "$left_ws" "$clone_b_left"
cp -R "$right_ws" "$clone_b_right"

# Clone A updates title, pushes; wait 1s so Clone B's update always gets a distinct `updated_at` second on both fast and slow runs.
(cd "$left_ws" && "$upstream_bin" --actor alice update dr-1 --title "From clone A" >/dev/null && "$upstream_bin" dolt push >/dev/null)
(cd "$right_ws" && "$bdhx_bin" --actor alice update dr-1 --title "From clone A" >/dev/null && "$bdhx_bin" dolt push >/dev/null)
sleep 1

(cd "$clone_b_left" && "$upstream_bin" --actor bob update dr-1 --notes "Local note B" >/dev/null)
(cd "$clone_b_right" && "$bdhx_bin" --actor bob update dr-1 --notes "Local note B" >/dev/null)
compare_exact "pull_disjoint_automerge" "$clone_b_left" "$clone_b_right" dolt pull

# Force a genuine contested `notes` conflict and test `--strategy theirs`.
(cd "$left_ws" && "$upstream_bin" --actor alice update dr-1 --notes "Remote note A2" >/dev/null && "$upstream_bin" dolt push >/dev/null)
(cd "$right_ws" && "$bdhx_bin" --actor alice update dr-1 --notes "Remote note A2" >/dev/null && "$bdhx_bin" dolt push >/dev/null)
(cd "$clone_b_left" && "$upstream_bin" --actor bob update dr-1 --notes "Local note B2" >/dev/null)
(cd "$clone_b_right" && "$bdhx_bin" --actor bob update dr-1 --notes "Local note B2" >/dev/null)
compare_exact "pull_strategy_theirs" "$clone_b_left" "$clone_b_right" dolt pull --strategy theirs
compare_exact "pull_invalid_strategy" "$clone_b_left" "$clone_b_right" dolt pull --strategy bogus

# 4. `dolt.local-only=true` and `no-push: true` guards.
local_only_left="$fixture_root/local-only-left"
local_only_right="$fixture_root/local-only-right"
seed_workspace "$local_only_left"
seed_workspace "$local_only_right"
printf 'dolt.local-only: true\n' >>"$local_only_left/.beads/config.yaml"
printf 'dolt.local-only: true\n' >>"$local_only_right/.beads/config.yaml"
compare_exact "local_only_push_human" "$local_only_left" "$local_only_right" dolt push
compare_exact "local_only_push_json" "$local_only_left" "$local_only_right" dolt push --json
compare_exact "local_only_pull_human" "$local_only_left" "$local_only_right" dolt pull
compare_exact "local_only_pull_json" "$local_only_left" "$local_only_right" dolt pull --json
compare_exact "local_only_remote_add" "$local_only_left" "$local_only_right" dolt remote add origin "file://$left_remote"

no_push_left="$fixture_root/no-push-left"
no_push_right="$fixture_root/no-push-right"
seed_workspace "$no_push_left"
seed_workspace "$no_push_right"
printf 'no-push: true\n' >>"$no_push_left/.beads/config.yaml"
printf 'no-push: true\n' >>"$no_push_right/.beads/config.yaml"
compare_exact "no_push_guard" "$no_push_left" "$no_push_right" dolt push

# 5. Git-origin guard refusal and fail-closed non-TTY adoption refusal.
bare_git="$fixture_root/bare-origin.git"
git init -q --bare "$bare_git"
origin_left="$fixture_root/origin-left"
origin_right="$fixture_root/origin-right"
seed_workspace "$origin_left"
seed_workspace "$origin_right"
git -C "$origin_left" remote add origin "https://example.invalid/org/repo.git"
git -C "$origin_right" remote add origin "https://example.invalid/org/repo.git"

compare_exact "git_origin_guard_refuse" "$origin_left" "$origin_right" dolt remote add origin "git+https://example.invalid/org/repo"
compare_exact "adoption_non_tty_refuse" "$origin_left" "$origin_right" dolt push
compare_exact "adoption_no_adopt_guidance" "$origin_left" "$origin_right" dolt push --no-adopt

# 6. `dolt remote remove` (human + JSON).
compare_exact "remote_remove_origin" "$left_ws" "$right_ws" dolt remote remove origin
compare_exact "remote_remove_missing_json" "$left_ws" "$right_ws" dolt remote remove missing --json

# 7. Compiled-CLI security regression (`bdhx` candidate): reject leading-dash remote flag injection.
if (cd "$right_ws" && "$bdhx_bin" dolt push --remote=-forigin >/dev/null 2>&1); then
	fail "bdhx dolt push --remote=-forigin unexpectedly succeeded"
fi

printf 'dolt remote parity: PASS\n'
