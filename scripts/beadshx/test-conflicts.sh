#!/usr/bin/env bash
# Differential parity suite for `beadshx-m13-06`:
# `bd conflicts`, `bd conflicts list`, `bd conflicts show`, `bd conflicts resolve`,
# and `bd dolt remote reset-data`.
#
# Compares `bd-upstream` (oracle) against `bdhx` (candidate) inside isolated
# disposable workspaces, including two-clone `file://` and bare-git `git+file://`
# remotes for `reset-data` and live working-set merge conflicts (modify/modify +
# delete/modify) for `conflicts list/show/resolve/--conclude`.
#
# Usage: test-conflicts.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-conflicts.XXXXXX")"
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
		printf 'conflicts parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
	local dir="$1"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix cf --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Conflict seed one" --id cf-1 -t task -p 2 --json >/dev/null
		"$upstream_bin" --actor alice create "Conflict seed two" --id cf-2 -t task -p 2 --json >/dev/null
		"$upstream_bin" --actor alice create "Conflict seed three" --id cf-3 -t task -p 2 --json >/dev/null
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
	sed_args+=(-e 's|/private<REMOTE>|<REMOTE>|g')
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

compare_with_remote_tokens() {
	local name="$1" left_dir="$2" right_dir="$3" left_rem="$4" right_rem="$5"
	shift 5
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
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.left.out" "$left_rem" "<REMOTE>" "$right_rem" "<REMOTE>" >"$fixture_root/$name.left.norm.out"
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.right.out" "$left_rem" "<REMOTE>" "$right_rem" "<REMOTE>" >"$fixture_root/$name.right.norm.out"
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.left.err" "$left_rem" "<REMOTE>" "$right_rem" "<REMOTE>" >"$fixture_root/$name.left.norm.err"
	normalize_tokens "$left_dir" "$right_dir" "$fixture_root/$name.right.err" "$left_rem" "<REMOTE>" "$right_rem" "<REMOTE>" >"$fixture_root/$name.right.norm.err"
	if ! diff -u "$fixture_root/$name.left.norm.out" "$fixture_root/$name.right.norm.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.norm.err" "$fixture_root/$name.right.norm.err"; then
		fail "$name stderr mismatch"
	fi
}

# Build the repo's disposable fixture-sql helper to wedge live working-set conflicts.
fixture_sql="$fixture_root/fixture-sql"
(
	cd "$repository_root"
	# shellcheck source=../../.buildflags
	source "$repository_root/.buildflags"
	go build -mod=readonly -tags gms_pure_go -o "$fixture_sql" ./scripts/beadshx/fixture-sql
)

# 1. Exact Cobra help pages across all 5 commands + bare `conflicts`.
help_ws="$fixture_root/help-ws"
seed_workspace "$help_ws"
for cmd_args in \
	"conflicts --help" \
	"conflicts" \
	"conflicts list --help" \
	"conflicts show --help" \
	"conflicts resolve --help" \
	"dolt remote reset-data --help"; do
	safe_name="help_${cmd_args// /_}"
	# shellcheck disable=SC2086
	compare_exact "$safe_name" "$help_ws" "$help_ws" $cmd_args
done

# 2. Clean workspace `conflicts list` / `show` / `resolve` / `--conclude` and validation errors.
compare_exact "clean_list_human" "$help_ws" "$help_ws" conflicts list
compare_exact "clean_list_json" "$help_ws" "$help_ws" conflicts list --json
BD_JSON_ENVELOPE=1 compare_exact "clean_list_envelope" "$help_ws" "$help_ws" conflicts list --json
compare_exact "clean_show_human" "$help_ws" "$help_ws" conflicts show
compare_exact "clean_show_key_human" "$help_ws" "$help_ws" conflicts show cf-1
compare_exact "clean_show_json" "$help_ws" "$help_ws" conflicts show --json
compare_exact "clean_show_all_fields_json" "$help_ws" "$help_ws" conflicts show --all-fields --json
compare_exact "clean_resolve_all_ours" "$help_ws" "$help_ws" conflicts resolve --all --ours
compare_exact "clean_conclude_human" "$help_ws" "$help_ws" conflicts resolve --conclude
compare_exact "clean_conclude_json" "$help_ws" "$help_ws" conflicts resolve --conclude --json
BD_JSON_ENVELOPE=1 compare_exact "clean_conclude_envelope" "$help_ws" "$help_ws" conflicts resolve --conclude --json

# Validation error parity (human & JSON).
compare_exact "err_list_extra_arg" "$help_ws" "$help_ws" conflicts list extra
compare_exact "err_show_too_many_args" "$help_ws" "$help_ws" conflicts show cf-1 cf-2
compare_exact "err_resolve_missing_strategy_human" "$help_ws" "$help_ws" conflicts resolve --all
compare_exact "err_resolve_missing_strategy_json" "$help_ws" "$help_ws" conflicts resolve --all --json
compare_exact "err_resolve_both_sides" "$help_ws" "$help_ws" conflicts resolve --ours --theirs --all
compare_exact "err_resolve_contradiction" "$help_ws" "$help_ws" conflicts resolve --ours --strategy theirs --all --json
compare_exact "err_resolve_invalid_strategy" "$help_ws" "$help_ws" conflicts resolve --strategy mine --all
compare_exact "err_resolve_no_target" "$help_ws" "$help_ws" conflicts resolve --ours
compare_exact "err_resolve_both_targets" "$help_ws" "$help_ws" conflicts resolve --ours --all cf-1
compare_exact "err_resolve_conclude_with_ours" "$help_ws" "$help_ws" conflicts resolve --conclude --ours
compare_exact "err_resolve_conclude_with_table" "$help_ws" "$help_ws" conflicts resolve --conclude --table issues --json
compare_exact "err_resolve_conclude_with_no_commit" "$help_ws" "$help_ws" conflicts resolve --conclude --no-commit
compare_exact "err_resolve_unsupported_table_row" "$help_ws" "$help_ws" conflicts resolve --ours --table config cf-1 --json
compare_exact "err_reset_data_missing_arg" "$help_ws" "$help_ws" dolt remote reset-data
compare_exact "err_reset_data_too_many_args" "$help_ws" "$help_ws" dolt remote reset-data a b

# 3. `bd dolt remote reset-data`: missing remote, cloud remote, --readonly, local-only, non-TTY, file://, git+file://, dirty refusal.
rd_left="$fixture_root/rd-left"
rd_right="$fixture_root/rd-right"
rd_file_left="$fixture_root/rd-file-left"
rd_file_right="$fixture_root/rd-file-right"
rd_git_left="$fixture_root/rd-git-left.git"
rd_git_right="$fixture_root/rd-git-right.git"
mkdir -p "$rd_file_left" "$rd_file_right"
setup_bare_git_remote "$rd_git_left"
setup_bare_git_remote "$rd_git_right"

seed_workspace "$rd_left"
cp -R "$rd_left" "$rd_right"

(
	cd "$rd_left"
	"$upstream_bin" dolt remote add origin "file://$rd_file_left" >/dev/null
	"$upstream_bin" dolt remote add gitrem "git+file://$rd_git_left" >/dev/null
	"$upstream_bin" dolt remote add cloud "gs://bucket/db" >/dev/null
	"$upstream_bin" dolt push >/dev/null
	"$upstream_bin" dolt push --remote gitrem >/dev/null
)
(
	cd "$rd_right"
	"$bdhx_bin" dolt remote add origin "file://$rd_file_right" >/dev/null
	"$bdhx_bin" dolt remote add gitrem "git+file://$rd_git_right" >/dev/null
	"$bdhx_bin" dolt remote add cloud "gs://bucket/db" >/dev/null
	"$bdhx_bin" dolt push >/dev/null
	"$bdhx_bin" dolt push --remote gitrem >/dev/null
)

compare_exact "rd_missing_remote_human" "$rd_left" "$rd_right" dolt remote reset-data nosuch --yes
compare_exact "rd_missing_remote_json" "$rd_left" "$rd_right" dolt remote reset-data nosuch --yes --json
compare_exact "rd_cloud_refused_human" "$rd_left" "$rd_right" dolt remote reset-data cloud --yes
compare_exact "rd_cloud_refused_json" "$rd_left" "$rd_right" dolt remote reset-data cloud --yes --json
compare_exact "rd_readonly_refused" "$rd_left" "$rd_right" --readonly dolt remote reset-data origin --yes

# Non-TTY refusal without --yes (must not touch remote refs/files).
git_ref_before="$(git ls-remote "$rd_git_right" refs/dolt/data | awk '{print $1}')"
[[ -n "$git_ref_before" ]] || fail "expected refs/dolt/data on git remote before reset-data"
compare_with_remote_tokens "rd_nontty_refused_human" "$rd_left" "$rd_right" "$rd_git_left" "$rd_git_right" dolt remote reset-data gitrem
compare_with_remote_tokens "rd_nontty_refused_json" "$rd_left" "$rd_right" "$rd_git_left" "$rd_git_right" dolt remote reset-data gitrem --json
git_ref_after_refusal="$(git ls-remote "$rd_git_right" refs/dolt/data | awk '{print $1}')"
[[ "$git_ref_before" == "$git_ref_after_refusal" ]] || fail "non-TTY refused reset-data mutated refs/dolt/data"

# dolt.local-only=true refusal.
rd_lo_left="$fixture_root/rd-lo-left"
rd_lo_right="$fixture_root/rd-lo-right"
cp -R "$rd_left" "$rd_lo_left"
cp -R "$rd_right" "$rd_lo_right"
printf '\ndolt.local-only: true\n' >>"$rd_lo_left/.beads/config.yaml"
printf '\ndolt.local-only: true\n' >>"$rd_lo_right/.beads/config.yaml"
compare_exact "rd_local_only_human" "$rd_lo_left" "$rd_lo_right" dolt remote reset-data origin --yes
compare_exact "rd_local_only_json" "$rd_lo_left" "$rd_lo_right" dolt remote reset-data origin --yes --json

# Dirty working-set refusal on candidate (bdhx enforces HasCommittablePending even in embedded mode).
rd_dirty="$fixture_root/rd-dirty"
rd_dirty_rem="$fixture_root/rd-dirty-rem"
mkdir -p "$rd_dirty_rem"
cp -R "$rd_right" "$rd_dirty"
(
	cd "$rd_dirty"
	"$bdhx_bin" dolt remote remove origin >/dev/null
	"$bdhx_bin" dolt remote add origin "file://$rd_dirty_rem" >/dev/null
	"$bdhx_bin" dolt push >/dev/null
	"$bdhx_bin" --dolt-auto-commit=off --actor alice update cf-1 --title "Uncommitted dirty edit" >/dev/null
)
run_capture "$rd_dirty" "$fixture_root/rd_dirty.out" "$fixture_root/rd_dirty.err" "$fixture_root/rd_dirty.rc" "$bdhx_bin" dolt remote reset-data origin --yes
[[ "$(cat "$fixture_root/rd_dirty.rc")" == "1" ]] || fail "expected exit 1 for dirty working-set reset-data"
grep -q "working set has uncommitted changes; refusing to reset remote data" "$fixture_root/rd_dirty.err" || fail "missing dirty working-set refusal text"
grep -q "bd dolt commit" "$fixture_root/rd_dirty.err" || fail "missing dirty working-set hint"
(cd "$rd_dirty" && "$bdhx_bin" dolt commit -m "commit dirty edit" >/dev/null)
run_capture "$rd_dirty" "$fixture_root/rd_clean.out" "$fixture_root/rd_clean.err" "$fixture_root/rd_clean.rc" "$bdhx_bin" dolt remote reset-data origin -y
[[ "$(cat "$fixture_root/rd_clean.rc")" == "0" ]] || fail "expected reset-data to succeed after dolt commit"

# Live `file://` store reset with -y (human + JSON).
compare_with_remote_tokens "rd_file_store_human" "$rd_left" "$rd_right" "$rd_file_left" "$rd_file_right" dolt remote reset-data origin -y
compare_with_remote_tokens "rd_file_store_json" "$rd_left" "$rd_right" "$rd_file_left" "$rd_file_right" dolt remote reset-data origin --yes --json
[[ -f "$rd_file_right/manifest" ]] || fail "file:// remote store manifest missing after reset-data"

# Live bare-git `git+file://` reset with --yes (human + JSON); code branch `refs/heads/main` preserved.
compare_with_remote_tokens "rd_git_store_human" "$rd_left" "$rd_right" "$rd_git_left" "$rd_git_right" dolt remote reset-data gitrem --yes
compare_with_remote_tokens "rd_git_store_json" "$rd_left" "$rd_right" "$rd_git_left" "$rd_git_right" dolt remote reset-data gitrem --yes --json
[[ -n "$(git ls-remote "$rd_git_right" refs/dolt/data | awk '{print $1}')" ]] || fail "refs/dolt/data missing after git reset-data"
[[ -n "$(git ls-remote "$rd_git_right" refs/heads/main | awk '{print $1}')" ]] || fail "refs/heads/main lost during git reset-data"

# 4. Live conflict discovery & resolution parity (`list`, `show`, per-row `resolve`, delete/modify refusal, `--all --no-commit`, `--conclude`).
# Build one wedged working set and copy it identically to left/right so timestamps and row_lock values match byte-for-byte.
cf_a="$fixture_root/cf-a"
cf_b_seed="$fixture_root/cf-b-seed"
cf_rem="$fixture_root/cf-rem"
mkdir -p "$cf_rem"
seed_workspace "$cf_a"
(cd "$cf_a" && "$upstream_bin" dolt remote add origin "file://$cf_rem" >/dev/null && "$upstream_bin" dolt push >/dev/null)
cp -R "$cf_a" "$cf_b_seed"

# Clone A (remote): modify cf-1 notes, modify cf-2 notes, delete cf-3.
(
	cd "$cf_a"
	"$upstream_bin" --actor alice update cf-1 --notes "Remote note 1" >/dev/null
	"$upstream_bin" --actor alice update cf-2 --notes "Remote note 2" >/dev/null
	"$upstream_bin" --actor alice delete cf-3 --force >/dev/null
	"$upstream_bin" dolt push >/dev/null
)

# Clone B (local): modify cf-1 notes, modify cf-2 notes, modify cf-3 notes (creates delete/modify on cf-3!).
(
	cd "$cf_b_seed"
	"$upstream_bin" --actor bob update cf-1 --notes "Local note 1" >/dev/null
	"$upstream_bin" --actor bob update cf-2 --notes "Local note 2" >/dev/null
	"$upstream_bin" --actor bob update cf-3 --notes "Local note 3" >/dev/null
	"$upstream_bin" dolt pull >/dev/null 2>&1 || true
)

# Wedge the conflicted merge LIVE into the seed working set via fixture-sql, then clone identically to left & right.
"$fixture_sql" --no-commit "$cf_b_seed" <<'SQL'
SET @@dolt_allow_commit_conflicts = 1
SET @@dolt_force_transaction_commit = 1
CALL DOLT_MERGE('origin/main')
SQL

cf_b_left="$fixture_root/cf-b-left"
cf_b_right="$fixture_root/cf-b-right"
cp -R "$cf_b_seed" "$cf_b_left"
cp -R "$cf_b_seed" "$cf_b_right"

# Inspect live conflicts (`list` and `show`).
compare_exact "live_list_human" "$cf_b_left" "$cf_b_right" conflicts list
compare_exact "live_list_json" "$cf_b_left" "$cf_b_right" conflicts list --json
BD_JSON_ENVELOPE=1 compare_exact "live_list_envelope" "$cf_b_left" "$cf_b_right" conflicts list --json
compare_exact "live_show_one_human" "$cf_b_left" "$cf_b_right" conflicts show cf-1
compare_exact "live_show_one_json" "$cf_b_left" "$cf_b_right" conflicts show cf-1 --json
compare_exact "live_show_one_all_fields_json" "$cf_b_left" "$cf_b_right" conflicts show cf-1 --all-fields --json
compare_exact "live_show_delmod_human" "$cf_b_left" "$cf_b_right" conflicts show cf-3

# Refuse --conclude while conflicts are live.
compare_exact "live_conclude_refused_json" "$cf_b_left" "$cf_b_right" conflicts resolve --conclude --json

# Refuse per-row resolution on delete/modify row cf-3 (modify/modify-only guard!).
compare_exact "live_resolve_delmod_refused_human" "$cf_b_left" "$cf_b_right" conflicts resolve cf-3 --ours
compare_exact "live_resolve_delmod_refused_json" "$cf_b_left" "$cf_b_right" conflicts resolve cf-3 --theirs --json

# Verify bdhx honors --readonly on conflicts resolve without mutating conflicts.
run_capture "$cf_b_right" "$fixture_root/cf_ro.out" "$fixture_root/cf_ro.err" "$fixture_root/cf_ro.rc" "$bdhx_bin" --readonly conflicts resolve cf-1 --ours
[[ "$(cat "$fixture_root/cf_ro.rc")" == "1" ]] || fail "expected exit 1 on --readonly conflicts resolve"
grep -q "not allowed in read-only mode" "$fixture_root/cf_ro.err" || fail "missing readonly refusal on conflicts resolve"

# Per-row resolve cf-1 (--ours) and cf-2 (--theirs), leaving cf-3 live.
compare_exact "live_resolve_cf1_ours_json" "$cf_b_left" "$cf_b_right" conflicts resolve cf-1 --ours --json
compare_exact "live_resolve_cf2_theirs_human" "$cf_b_left" "$cf_b_right" conflicts resolve cf-2 --theirs

# Resolve remaining cf-3 wholesale with --all --ours --no-commit, then inspect & conclude.
compare_exact "live_resolve_all_nocommit_json" "$cf_b_left" "$cf_b_right" conflicts resolve --all --ours --no-commit --json
compare_exact "live_list_open_resolved_human" "$cf_b_left" "$cf_b_right" conflicts list
compare_exact "live_conclude_commit_json" "$cf_b_left" "$cf_b_right" conflicts resolve --conclude --json
compare_exact "live_conclude_noop_json" "$cf_b_left" "$cf_b_right" conflicts resolve --conclude --json

# Verify final resolved issue values match between oracle and candidate.
cf1_left="$(cd "$cf_b_left" && "$upstream_bin" show cf-1 --json | jq -r '.[0].notes')"
cf1_right="$(cd "$cf_b_right" && "$bdhx_bin" show cf-1 --json | jq -r '.[0].notes')"
[[ "$cf1_left" == "Local note 1" && "$cf1_right" == "Local note 1" ]] || fail "cf-1 --ours notes mismatch: left='$cf1_left' right='$cf1_right'"

cf2_left="$(cd "$cf_b_left" && "$upstream_bin" show cf-2 --json | jq -r '.[0].notes')"
cf2_right="$(cd "$cf_b_right" && "$bdhx_bin" show cf-2 --json | jq -r '.[0].notes')"
[[ "$cf2_left" == "Remote note 2" && "$cf2_right" == "Remote note 2" ]] || fail "cf-2 --theirs notes mismatch: left='$cf2_left' right='$cf2_right'"

printf 'conflicts and reset-data parity: PASS\n'
