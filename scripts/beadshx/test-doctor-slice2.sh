#!/usr/bin/env bash
# Differential parity suite for `bd doctor` Slice 2 (`beadshx-m12-07`).
# Compares `bd-upstream` against `bdhx` inside isolated two-clone disposable
# workspaces across:
#   - `--check=artifacts --clean` (`--yes`, `--json`, cancel on "n", and #4692
#     co-located redirect + metadata.json / issues.jsonl / non-empty
#     interactions.jsonl / beads.db safety preservation)
#   - `--check=pollution --clean` (`--yes`, `.beads/pollution-backup.jsonl`,
#     cancel on "n", and upstream `--json` non-clean quirk)
#   - Embedded-mode `--server`, `--deep`, `--fix`, `--dry-run`,
#     `--check=validate`, and `--agent` exact exit-0 refusal parity
# Usage: test-doctor-slice2.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-doctor-slice2.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT
unset BD_BACKUP_ENABLED BD_BACKUP_INTERVAL BD_BACKUP_GIT_REPO BD_JSON_ENVELOPE
unset BEADS_DOLT_SERVER_HOST BEADS_DOLT_SERVER_MODE BEADS_DOLT_SHARED_SERVER
unset BEADS_MAX_ROWS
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
		printf 'doctor slice2 parity failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
	local dir="$1" prefix="${2:-doc}"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix "$prefix" --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
	)
}

run_capture_stdin() {
	local dir="$1" stdin_text="$2" out_file="$3" err_file="$4" rc_file="$5"
	shift 5
	local rc=0
	(cd "$dir" && printf '%s' "$stdin_text" | "$@") >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

normalize_paths() {
	local left_token="$1" right_token="$2"
	sed -E \
		-e "s|$left_token|<SIDE>|g" \
		-e "s|$right_token|<SIDE>|g" \
		-e "s|/private<SIDE>|<SIDE>|g"
}

compare_with_stdin() {
	local name="$1" left_dir="$2" right_dir="$3" stdin_text="$4"
	shift 4
	run_capture_stdin "$left_dir" "$stdin_text" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture_stdin "$right_dir" "$stdin_text" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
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
	if ! diff -u <(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.left.out") \
		<(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.right.out"); then
		fail "$name stdout mismatch"
	fi
	if ! diff -u <(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.left.err") \
		<(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.right.err"); then
		fail "$name stderr mismatch"
	fi
}

seed_clean="$fixture_root/seed-clean"
seed_workspace "$seed_clean" doc

# 1. `--check=artifacts --clean`: human --yes, #4692 redirect+metadata preservation,
#    non-empty interactions.jsonl / issues.jsonl / beads.db preservation, and cancel on "n".
setup_artifacts_pair() {
	local left="$1" right="$2"
	cp -a "$seed_clean" "$left"
	cp -a "$seed_clean" "$right"
	for side in "$left" "$right"; do
		mkdir -p "$side/.beads/dolt"
		printf 'sqlite-stub' >"$side/.beads/beads.db"
		printf 'wal-stub' >"$side/.beads/beads.db-wal"
		printf 'shm-stub' >"$side/.beads/beads.db-shm"
		printf 'bak-stub' >"$side/.beads/beads.backup-20260401.db"
		printf '{"id":"keep"}\n' >"$side/.beads/issues.jsonl"
		printf '{"id":"tmp"}\n' >"$side/.beads/issues.jsonl.new"
		printf '{"event":"keep"}\n' >"$side/.beads/interactions.jsonl"
		mkdir -p "$side/polecats/worker-a/.beads"
		printf '../../.beads\n' >"$side/polecats/worker-a/.beads/redirect"
		printf '{"dolt_database":"source_rig"}\n' >"$side/polecats/worker-a/.beads/metadata.json"
		: >"$side/polecats/worker-a/.beads/.gitkeep"
		printf 'stale-cruft\n' >"$side/polecats/worker-a/.beads/config.yaml"
	done
}

# 1a. Cancel on "n" leaves all artifacts untouched.
art_cancel_left="$fixture_root/art-cancel-left"
art_cancel_right="$fixture_root/art-cancel-right"
setup_artifacts_pair "$art_cancel_left" "$art_cancel_right"
compare_with_stdin "artifacts-clean-cancel" "$art_cancel_left" "$art_cancel_right" $'n\n' doctor --check=artifacts --clean
[[ -f "$art_cancel_right/.beads/beads.db-wal" ]] || fail "canceled artifacts --clean deleted beads.db-wal"

# 1b. `--yes` cleans safe artifacts while preserving #4692 metadata.json, redirect, .gitkeep, beads.db, issues.jsonl, non-empty interactions.jsonl.
art_yes_left="$fixture_root/art-yes-left"
art_yes_right="$fixture_root/art-yes-right"
setup_artifacts_pair "$art_yes_left" "$art_yes_right"
compare_with_stdin "artifacts-clean-yes" "$art_yes_left" "$art_yes_right" "" doctor --check=artifacts --clean --yes

for side in "$art_yes_left" "$art_yes_right"; do
	[[ ! -e "$side/.beads/beads.db-wal" ]] || fail "expected beads.db-wal removed in $side"
	[[ ! -e "$side/.beads/beads.db-shm" ]] || fail "expected beads.db-shm removed in $side"
	[[ ! -e "$side/.beads/beads.backup-20260401.db" ]] || fail "expected backup db removed in $side"
	[[ ! -e "$side/.beads/issues.jsonl.new" ]] || fail "expected issues.jsonl.new removed in $side"
	[[ ! -e "$side/polecats/worker-a/.beads/config.yaml" ]] || fail "expected cruft config.yaml removed in $side"
	[[ -f "$side/.beads/beads.db" ]] || fail "beads.db must be preserved in $side"
	[[ -f "$side/.beads/issues.jsonl" ]] || fail "issues.jsonl must be preserved in $side"
	[[ -f "$side/.beads/interactions.jsonl" ]] || fail "non-empty interactions.jsonl must be preserved in $side"
	[[ -f "$side/polecats/worker-a/.beads/redirect" ]] || fail "redirect must be preserved in $side"
	[[ -f "$side/polecats/worker-a/.beads/.gitkeep" ]] || fail ".gitkeep must be preserved in $side"
	[[ -f "$side/polecats/worker-a/.beads/metadata.json" ]] || fail "#4692 co-located metadata.json must be preserved in $side"
done

# 1c. `--json --clean` skips prompt, removes safe artifacts, and emits post-clean JSON report.
art_json_left="$fixture_root/art-json-left"
art_json_right="$fixture_root/art-json-right"
setup_artifacts_pair "$art_json_left" "$art_json_right"
compare_with_stdin "artifacts-clean-json" "$art_json_left" "$art_json_right" "" doctor --check=artifacts --clean --json
[[ ! -e "$art_json_right/.beads/beads.db-wal" ]] || fail "artifacts --clean --json did not remove beads.db-wal"
[[ -f "$art_json_right/polecats/worker-a/.beads/metadata.json" ]] || fail "#4692 metadata.json lost under --json --clean"

# 2. `--check=pollution --clean`: JSON non-clean quirk, cancel on "n", and `--yes` backup + delete.
pol_seed="$fixture_root/pol-seed"
seed_workspace "$pol_seed" pol
(
	cd "$pol_seed"
	"$upstream_bin" --actor alice create "Real feature request" --id pol-a1b2 -t feature -p 2 --description "Detailed specification with more than twenty bytes." --json >/dev/null
	"$upstream_bin" --actor alice create "test-ephemeral check" --id pol-c3d4 -t task -p 2 --json >/dev/null
	"$upstream_bin" --actor alice create "Test issue for smoke" --id pol-42 -t task -p 2 --json >/dev/null
)

# 2a. JSON quirk: `--check=pollution --clean --json` outputs JSON and MUST NOT clean or write backup.
pol_json_left="$fixture_root/pol-json-left"
pol_json_right="$fixture_root/pol-json-right"
cp -a "$pol_seed" "$pol_json_left"
cp -a "$pol_seed" "$pol_json_right"
compare_with_stdin "pollution-clean-json-quirk" "$pol_json_left" "$pol_json_right" "" doctor --check=pollution --clean --json --yes
[[ ! -e "$pol_json_right/.beads/pollution-backup.jsonl" ]] || fail "pollution --clean --json unexpectedly created backup"
compare_with_stdin "pollution-after-json-still-present" "$pol_json_left" "$pol_json_right" "" list --all --json

# 2b. Cancel on "n" preserves all issues and does not create backup.
pol_cancel_left="$fixture_root/pol-cancel-left"
pol_cancel_right="$fixture_root/pol-cancel-right"
cp -a "$pol_seed" "$pol_cancel_left"
cp -a "$pol_seed" "$pol_cancel_right"
compare_with_stdin "pollution-clean-cancel" "$pol_cancel_left" "$pol_cancel_right" $'n\n' doctor --check=pollution --clean
[[ ! -e "$pol_cancel_right/.beads/pollution-backup.jsonl" ]] || fail "canceled pollution --clean created backup"

# 2c. `--yes` backs up to `.beads/pollution-backup.jsonl`, deletes polluted issues, and leaves real issue intact.
pol_yes_left="$fixture_root/pol-yes-left"
pol_yes_right="$fixture_root/pol-yes-right"
cp -a "$pol_seed" "$pol_yes_left"
cp -a "$pol_seed" "$pol_yes_right"
compare_with_stdin "pollution-clean-yes" "$pol_yes_left" "$pol_yes_right" "" doctor --check=pollution --clean --yes
[[ -f "$pol_yes_right/.beads/pollution-backup.jsonl" ]] || fail "pollution --clean --yes did not write .beads/pollution-backup.jsonl"
left_backup_lines="$(wc -l <"$pol_yes_left/.beads/pollution-backup.jsonl" | tr -d ' ')"
right_backup_lines="$(wc -l <"$pol_yes_right/.beads/pollution-backup.jsonl" | tr -d ' ')"
[[ "$left_backup_lines" == "$right_backup_lines" ]] || fail "pollution backup line count mismatch: upstream=$left_backup_lines bdhx=$right_backup_lines"
compare_with_stdin "pollution-post-clean-list" "$pol_yes_left" "$pol_yes_right" "" list --all --json
compare_with_stdin "pollution-post-clean-recheck" "$pol_yes_left" "$pol_yes_right" "" doctor --check=pollution

# 3. Embedded-mode refusal parity for `--server`, `--deep`, `--fix`, `--dry-run`, `--check=validate`, and `--agent`.
emb_left="$fixture_root/emb-left"
emb_right="$fixture_root/emb-right"
cp -a "$seed_clean" "$emb_left"
cp -a "$seed_clean" "$emb_right"
compare_with_stdin "embedded-refuse-server" "$emb_left" "$emb_right" "" doctor --server
compare_with_stdin "embedded-refuse-server-json" "$emb_left" "$emb_right" "" doctor --server --json
compare_with_stdin "embedded-refuse-deep" "$emb_left" "$emb_right" "" doctor --deep
compare_with_stdin "embedded-refuse-deep-json" "$emb_left" "$emb_right" "" doctor --deep --json
compare_with_stdin "embedded-refuse-fix" "$emb_left" "$emb_right" "" doctor --fix --yes
compare_with_stdin "embedded-refuse-fix-json" "$emb_left" "$emb_right" "" doctor --fix --json
compare_with_stdin "embedded-refuse-dry-run" "$emb_left" "$emb_right" "" doctor --dry-run
compare_with_stdin "embedded-refuse-dry-run-json" "$emb_left" "$emb_right" "" doctor --dry-run --json
compare_with_stdin "embedded-refuse-validate" "$emb_left" "$emb_right" "" doctor --check=validate
compare_with_stdin "embedded-refuse-validate-json" "$emb_left" "$emb_right" "" doctor --check=validate --json
compare_with_stdin "embedded-refuse-agent" "$emb_left" "$emb_right" "" doctor --agent

# 4. Regression guards (`bdhx` candidate): `--readonly` + `--dry-run` MUST NEVER mutate DB or disk.
ro_pol="$fixture_root/ro-pol"
cp -a "$pol_seed" "$ro_pol"
(cd "$ro_pol" && "$bdhx_bin" --readonly doctor --check=pollution --clean --dry-run --yes >/dev/null) || fail "readonly pollution --clean --dry-run --yes failed unexpectedly"
[[ ! -e "$ro_pol/.beads/pollution-backup.jsonl" ]] || fail "readonly pollution --clean --dry-run --yes created pollution-backup.jsonl"
ro_pol_count="$(cd "$ro_pol" && "$bdhx_bin" list --all --json | jq 'length')"
[[ "$ro_pol_count" == "3" ]] || fail "readonly pollution --clean --dry-run --yes deleted issues (remaining=$ro_pol_count)"
if (cd "$ro_pol" && "$bdhx_bin" --readonly doctor --check=pollution --clean --yes >/dev/null 2>&1); then
	fail "readonly pollution --clean --yes without --dry-run unexpectedly succeeded"
fi
[[ ! -e "$ro_pol/.beads/pollution-backup.jsonl" ]] || fail "readonly pollution --clean --yes wrote backup despite refusal"
ro_pol_count2="$(cd "$ro_pol" && "$bdhx_bin" list --all --json | jq 'length')"
[[ "$ro_pol_count2" == "3" ]] || fail "readonly pollution --clean --yes deleted issues despite refusal (remaining=$ro_pol_count2)"

ro_art_dummy="$fixture_root/ro-art-dummy"
ro_art="$fixture_root/ro-art"
setup_artifacts_pair "$ro_art_dummy" "$ro_art"
(cd "$ro_art" && "$bdhx_bin" --readonly doctor --check=artifacts --clean --dry-run --json >/dev/null) || fail "readonly artifacts --clean --dry-run --json failed unexpectedly"
[[ -f "$ro_art/.beads/beads.db-wal" ]] || fail "readonly artifacts --clean --dry-run --json deleted beads.db-wal"
[[ -f "$ro_art/polecats/worker-a/.beads/config.yaml" ]] || fail "readonly artifacts --clean --dry-run --json deleted cruft config.yaml"
(cd "$ro_art" && "$bdhx_bin" --readonly doctor --check=artifacts --clean --dry-run --yes >/dev/null) || fail "readonly artifacts --clean --dry-run --yes failed unexpectedly"
[[ -f "$ro_art/.beads/beads.db-wal" ]] || fail "readonly artifacts --clean --dry-run --yes deleted beads.db-wal"
if (cd "$ro_art" && "$bdhx_bin" --readonly doctor --check=artifacts --clean --json >/dev/null 2>&1); then
	fail "readonly artifacts --clean --json without --dry-run unexpectedly succeeded"
fi
[[ -f "$ro_art/.beads/beads.db-wal" ]] || fail "readonly artifacts --clean --json deleted beads.db-wal despite refusal"

(cd "$ro_pol" && "$bdhx_bin" --readonly doctor --check=validate --fix --dry-run --yes >/dev/null) || fail "readonly validate --fix --dry-run --yes failed unexpectedly"
ro_pol_count3="$(cd "$ro_pol" && "$bdhx_bin" list --all --json | jq 'length')"
[[ "$ro_pol_count3" == "3" ]] || fail "readonly validate --fix --dry-run --yes mutated DB (remaining=$ro_pol_count3)"

printf 'BeadsHX doctor Slice 2 differential parity: PASS\n'
