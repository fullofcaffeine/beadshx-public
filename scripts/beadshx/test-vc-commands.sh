#!/usr/bin/env bash
# Differential parity suite for Slice 1 of `beadshx-m13-05`:
# `bd branch`, `bd diff`, `bd vc`, `bd vc status`, `bd vc commit`,
# `bd vc merge`, and `bd dolt clean-databases`.
#
# Compares `bd-upstream` (oracle) against `bdhx` (candidate) inside isolated
# disposable workspaces, including a two-clone `file://` remote setup that
# produces a real divergent branch conflict for `bd vc merge --strategy ours|theirs`.
#
# Usage: test-vc-commands.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-vc-commands.XXXXXX")"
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
		printf 'vc commands parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
		"$upstream_bin" init --prefix vc --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Initial task" --id vc-1 -t task -p 2 --json >/dev/null
	)
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

run_capture_stdin() {
	local dir="$1" stdin_data="$2" out_file="$3" err_file="$4" rc_file="$5"
	shift 5
	local rc=0
	(cd "$dir" && printf '%s' "$stdin_data" | "$@") >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

normalize_paths() {
	local left_token="$1" right_token="$2" file="$3"
	sed -E \
		-e "s|$left_token|<WS>|g" \
		-e "s|$right_token|<WS>|g" \
		"$file"
}

normalize_hashes() {
	local file="$1"
	sed -E \
		-e 's/"hash": "[0-9a-v]{32}"/"hash": "<HASH32>"/g' \
		-e 's/"commit": "[0-9a-v]{32}"/"commit": "<HASH32>"/g' \
		-e 's/Created commit [0-9a-v]{8}/Created commit <HASH8>/g' \
		-e 's/  Commit: [0-9a-v]{8}/  Commit: <HASH8>/g' \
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

compare_normalized_hash() {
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
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.left.out" >"$fixture_root/$name.left.p.out"
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.right.out" >"$fixture_root/$name.right.p.out"
	normalize_hashes "$fixture_root/$name.left.p.out" >"$fixture_root/$name.left.norm.out"
	normalize_hashes "$fixture_root/$name.right.p.out" >"$fixture_root/$name.right.norm.out"
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.left.err" >"$fixture_root/$name.left.norm.err"
	normalize_paths "$left_dir" "$right_dir" "$fixture_root/$name.right.err" >"$fixture_root/$name.right.norm.err"
	if ! diff -u "$fixture_root/$name.left.norm.out" "$fixture_root/$name.right.norm.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.norm.err" "$fixture_root/$name.right.norm.err"; then
		fail "$name stderr mismatch"
	fi
}

compare_stdin_normalized_hash() {
	local name="$1" left_dir="$2" right_dir="$3" stdin_data="$4"
	shift 4
	run_capture_stdin "$left_dir" "$stdin_data" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture_stdin "$right_dir" "$stdin_data" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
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
	normalize_hashes "$fixture_root/$name.left.out" >"$fixture_root/$name.left.norm.out"
	normalize_hashes "$fixture_root/$name.right.out" >"$fixture_root/$name.right.norm.out"
	if ! diff -u "$fixture_root/$name.left.norm.out" "$fixture_root/$name.right.norm.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.err" "$fixture_root/$name.right.err"; then
		fail "$name stderr mismatch"
	fi
}

# 1. Exact Cobra help pages across all 7 commands + bare `vc`.
help_ws="$fixture_root/help-ws"
seed_workspace "$help_ws"
for cmd_args in \
	"branch --help" \
	"diff --help" \
	"vc --help" \
	"vc" \
	"vc status --help" \
	"vc commit --help" \
	"vc merge --help" \
	"dolt clean-databases --help"; do
	safe_name="help_${cmd_args// /_}"
	# shellcheck disable=SC2086
	compare_exact "$safe_name" "$help_ws" "$help_ws" $cmd_args
done

# 2. `bd dolt clean-databases` embedded-mode refusal (human, --dry-run, --purge-dropped, --json).
compare_exact "clean_databases_embedded_human" "$help_ws" "$help_ws" dolt clean-databases
compare_exact "clean_databases_embedded_flags" "$help_ws" "$help_ws" dolt clean-databases --dry-run --purge-dropped
compare_exact "clean_databases_embedded_json" "$help_ws" "$help_ws" dolt clean-databases --json

# 3. `bd branch` (list, create, JSON, error handling).
br_left="$fixture_root/br-left"
br_right="$fixture_root/br-right"
seed_workspace "$br_left"
cp -R "$br_left" "$br_right"

compare_exact "branch_list_initial_human" "$br_left" "$br_right" branch
compare_exact "branch_list_initial_json" "$br_left" "$br_right" branch --json
compare_exact "branch_create_human" "$br_left" "$br_right" branch feature-alpha
compare_exact "branch_create_json" "$br_left" "$br_right" branch feature-beta --json
compare_exact "branch_list_multi_human" "$br_left" "$br_right" branch
compare_exact "branch_list_multi_json" "$br_left" "$br_right" branch --json
compare_exact "branch_too_many_args" "$br_left" "$br_right" branch a b

# 4. `bd diff` (empty text even under --json, added/modified/removed human + PascalCase JSON, invalid ref).
diff_ws="$fixture_root/diff-ws"
init_git_repo "$diff_ws"
(
	cd "$diff_ws"
	"$upstream_bin" init --prefix df --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
)
hash0="$(cd "$diff_ws" && "$upstream_bin" vc status --json | jq -r '.commit')"
(
	cd "$diff_ws"
	"$upstream_bin" --actor alice create "Issue one" --id df-1 -t task -p 2 --json >/dev/null
	"$upstream_bin" --actor alice create "Issue two" --id df-2 -t bug -p 1 --json >/dev/null
)
hash1="$(cd "$diff_ws" && "$upstream_bin" vc status --json | jq -r '.commit')"
(
	cd "$diff_ws"
	"$upstream_bin" --actor alice update df-1 --title "Issue one renamed" --status in_progress --priority 0 --description "Updated body" >/dev/null
	"$upstream_bin" --actor alice delete df-2 --force >/dev/null
	"$upstream_bin" --actor alice create "Issue three" --id df-3 -t feature -p 3 --json >/dev/null
)
hash2="$(cd "$diff_ws" && "$upstream_bin" vc status --json | jq -r '.commit')"

compare_exact "diff_empty_human" "$diff_ws" "$diff_ws" diff "$hash1" "$hash1"
compare_exact "diff_empty_json" "$diff_ws" "$diff_ws" diff "$hash1" "$hash1" --json
compare_exact "diff_added_human" "$diff_ws" "$diff_ws" diff "$hash0" "$hash1"
compare_exact "diff_added_json" "$diff_ws" "$diff_ws" diff "$hash0" "$hash1" --json
compare_exact "diff_all_changes_human" "$diff_ws" "$diff_ws" diff "$hash1" "$hash2"
compare_exact "diff_all_changes_json" "$diff_ws" "$diff_ws" diff "$hash1" "$hash2" --json
BD_JSON_ENVELOPE=1 compare_exact "diff_all_changes_envelope" "$diff_ws" "$diff_ws" diff "$hash1" "$hash2" --json
compare_exact "diff_invalid_from_ref" "$diff_ws" "$diff_ws" diff "not@valid!" "$hash1"
compare_exact "diff_invalid_to_ref_json" "$diff_ws" "$diff_ws" diff "$hash1" "not@valid!" --json
compare_exact "diff_too_few_args" "$diff_ws" "$diff_ws" diff "$hash0"
compare_exact "diff_too_many_args" "$diff_ws" "$diff_ws" diff "$hash0" "$hash1" "$hash2"

# 5. `bd vc status` and `bd vc commit` (-m, --stdin, nothing-to-commit, empty msg, mutex error).
vc_left="$fixture_root/vc-left"
vc_right="$fixture_root/vc-right"
seed_workspace "$vc_left"
cp -R "$vc_left" "$vc_right"

compare_exact "vc_status_human" "$vc_left" "$vc_right" vc status
compare_exact "vc_status_json" "$vc_left" "$vc_right" vc status --json
compare_exact "vc_commit_nothing_human" "$vc_left" "$vc_right" vc commit -m "no-op"
compare_exact "vc_commit_nothing_json" "$vc_left" "$vc_right" vc commit -m "no-op" --json
compare_exact "vc_commit_empty_msg_human" "$vc_left" "$vc_right" vc commit
compare_exact "vc_commit_empty_msg_json" "$vc_left" "$vc_right" vc commit --json
compare_exact "vc_commit_mutex_human" "$vc_left" "$vc_right" vc commit --stdin -m "both"
compare_exact "vc_commit_mutex_json" "$vc_left" "$vc_right" vc commit --stdin -m "both" --json

# Dirty working set commit via -m (human + JSON).
(cd "$vc_left" && "$upstream_bin" --dolt-auto-commit=off --actor alice update vc-1 --title "Pending change 1" >/dev/null)
(cd "$vc_right" && "$bdhx_bin" --dolt-auto-commit=off --actor alice update vc-1 --title "Pending change 1" >/dev/null)
compare_normalized_hash "vc_commit_m_human" "$vc_left" "$vc_right" vc commit -m "Commit from -m"

(cd "$vc_left" && "$upstream_bin" --dolt-auto-commit=off --actor alice update vc-1 --title "Pending change 2" >/dev/null)
(cd "$vc_right" && "$bdhx_bin" --dolt-auto-commit=off --actor alice update vc-1 --title "Pending change 2" >/dev/null)
compare_normalized_hash "vc_commit_m_json" "$vc_left" "$vc_right" vc commit --message "Commit from --message" --json

# Dirty working set commit via --stdin (multi-line message with trailing newlines).
(cd "$vc_left" && "$upstream_bin" --dolt-auto-commit=off --actor alice update vc-1 --title "Pending stdin change" >/dev/null)
(cd "$vc_right" && "$bdhx_bin" --dolt-auto-commit=off --actor alice update vc-1 --title "Pending stdin change" >/dev/null)
compare_stdin_normalized_hash "vc_commit_stdin_json" "$vc_left" "$vc_right" $'Line one\nLine two\n\n' vc commit --stdin --json
compare_normalized_hash "vc_status_after_commit" "$vc_left" "$vc_right" vc status --json

# 6. `bd vc merge`: clean branch merge + two-clone divergent conflict merge (`--strategy ours|theirs`).
m_clean_left="$fixture_root/m-clean-left"
m_clean_right="$fixture_root/m-clean-right"
seed_workspace "$m_clean_left"
cp -R "$m_clean_left" "$m_clean_right"
(cd "$m_clean_left" && "$upstream_bin" branch topic-clean >/dev/null)
(cd "$m_clean_right" && "$bdhx_bin" branch topic-clean >/dev/null)
compare_exact "vc_merge_clean_human" "$m_clean_left" "$m_clean_right" vc merge topic-clean
compare_exact "vc_merge_clean_json" "$m_clean_left" "$m_clean_right" vc merge topic-clean --json
compare_exact "vc_merge_invalid_strategy" "$m_clean_left" "$m_clean_right" vc merge topic-clean --strategy bogus
compare_exact "vc_merge_missing_arg" "$m_clean_left" "$m_clean_right" vc merge

# Two-clone conflict setup: Clone A pushes a contested `notes` edit; Clone B edits `notes`
# locally and attempts `dolt pull` (which fetches `origin/main` and aborts the unresolvable
# merge), leaving `origin/main` as a divergent branch ready for `bd vc merge --strategy`.
clone_a_left="$fixture_root/clone-a-left"
clone_a_right="$fixture_root/clone-a-right"
remote_left="$fixture_root/remote-left"
remote_right="$fixture_root/remote-right"
mkdir -p "$remote_left" "$remote_right"
seed_workspace "$clone_a_left"
cp -R "$clone_a_left" "$clone_a_right"
(cd "$clone_a_left" && "$upstream_bin" dolt remote add origin "file://$remote_left" >/dev/null && "$upstream_bin" dolt push >/dev/null)
(cd "$clone_a_right" && "$bdhx_bin" dolt remote add origin "file://$remote_right" >/dev/null && "$bdhx_bin" dolt push >/dev/null)

clone_b_left="$fixture_root/clone-b-left"
clone_b_right="$fixture_root/clone-b-right"
cp -R "$clone_a_left" "$clone_b_left"
cp -R "$clone_a_right" "$clone_b_right"

(cd "$clone_a_left" && "$upstream_bin" --actor alice update vc-1 --notes "Remote note A" >/dev/null && "$upstream_bin" dolt push >/dev/null)
(cd "$clone_a_right" && "$bdhx_bin" --actor alice update vc-1 --notes "Remote note A" >/dev/null && "$bdhx_bin" dolt push >/dev/null)
(cd "$clone_b_left" && "$upstream_bin" --actor bob update vc-1 --notes "Local note B" >/dev/null)
(cd "$clone_b_right" && "$bdhx_bin" --actor bob update vc-1 --notes "Local note B" >/dev/null)

# Fetch `origin/main` via failing `dolt pull` (aborts merge cleanly, keeping `origin/main` ref).
(cd "$clone_b_left" && "$upstream_bin" dolt pull >/dev/null 2>&1 || true)
(cd "$clone_b_right" && "$bdhx_bin" dolt pull >/dev/null 2>&1 || true)

# Copy Clone B so we can exercise both `--strategy ours` and `--strategy theirs`.
clone_c_left="$fixture_root/clone-c-left"
clone_c_right="$fixture_root/clone-c-right"
cp -R "$clone_b_left" "$clone_c_left"
cp -R "$clone_b_right" "$clone_c_right"

compare_exact "vc_merge_strategy_ours_human" "$clone_b_left" "$clone_b_right" vc merge origin/main --strategy ours
compare_exact "vc_merge_strategy_theirs_json" "$clone_c_left" "$clone_c_right" vc merge origin/main --strategy theirs --json

# Verify resolved issue contents match between oracle and candidate for both strategies.
ours_left_notes="$(cd "$clone_b_left" && "$upstream_bin" show vc-1 --json | jq -r '.[0].notes')"
ours_right_notes="$(cd "$clone_b_right" && "$bdhx_bin" show vc-1 --json | jq -r '.[0].notes')"
[[ "$ours_left_notes" == "Local note B" && "$ours_right_notes" == "Local note B" ]] || fail "strategy ours notes mismatch: left='$ours_left_notes' right='$ours_right_notes'"

theirs_left_notes="$(cd "$clone_c_left" && "$upstream_bin" show vc-1 --json | jq -r '.[0].notes')"
theirs_right_notes="$(cd "$clone_c_right" && "$bdhx_bin" show vc-1 --json | jq -r '.[0].notes')"
[[ "$theirs_left_notes" == "Remote note A" && "$theirs_right_notes" == "Remote note A" ]] || fail "strategy theirs notes mismatch: left='$theirs_left_notes' right='$theirs_right_notes'"

# 7. Compiled-CLI security regression (`bdhx` candidate): reject leading-dash branch flag injection.
br_before="$(cd "$br_right" && "$bdhx_bin" branch --json)"
if (cd "$br_right" && "$bdhx_bin" branch -- -dfeature >/dev/null 2>&1); then
	fail "bdhx branch -- -dfeature unexpectedly succeeded"
fi
br_after="$(cd "$br_right" && "$bdhx_bin" branch --json)"
[[ "$br_before" == "$br_after" ]] || fail "bdhx branch -- -dfeature mutated branches"

printf 'vc commands parity: PASS\n'
