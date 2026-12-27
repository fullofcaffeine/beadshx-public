#!/usr/bin/env bash
# Differential parity suite for `bd doctor` Slice 1 (`beadshx-m12-07`).
# Compares `bd-upstream` against `bdhx` inside isolated disposable workspaces
# across help pages, flag errors, embedded-mode unsupported gate (prose, --json,
# BD_JSON_ENVELOPE=1, --agent, --perf, --check=validate, --deep, --server,
# --migration), --check-health (healthy & outdated legacy hooks),
# --check=artifacts (clean, SQLite/cruft/redirect findings, manual-only --clean),
# --check=conventions (passing, lint/orphan warnings, BEADS_MAX_ROWS, no-db),
# --check=pollution (clean, high/medium confidence scoring, BEADS_MAX_ROWS, no-db),
# unknown --check, orchestrator root --fix refusal, and legacy/corrupt/removed
# backend metadata guards without mutating workspaces.
# Usage: test-doctor.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-doctor.XXXXXX")"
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
		printf 'doctor parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

normalize_paths() {
	local left_token="$1" right_token="$2"
	sed -E \
		-e "s|$left_token|<SIDE>|g" \
		-e "s|$right_token|<SIDE>|g" \
		-e "s|/private<SIDE>|<SIDE>|g"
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
	if ! diff -u <(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.left.out") \
		<(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.right.out"); then
		fail "$name stdout mismatch"
	fi
	if ! diff -u <(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.left.err") \
		<(normalize_paths "$left_dir" "$right_dir" <"$fixture_root/$name.right.err"); then
		fail "$name stderr mismatch"
	fi
}

compare_env() {
	local name="$1" left_dir="$2" right_dir="$3" env_pair="$4"
	shift 4
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" env "$env_pair" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" env "$env_pair" "$bdhx_bin" "$@"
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

# 1. Help, flag errors, and no-workspace checks.
no_ws="$fixture_root/no-workspace"
mkdir -p "$no_ws"
compare_exact "help-doctor" "$no_ws" "$no_ws" doctor --help
compare_exact "help-cmd-doctor" "$no_ws" "$no_ws" help doctor
compare_exact "flag-unknown" "$no_ws" "$no_ws" doctor --bogus-flag
compare_exact "flag-unknown-short-f" "$no_ws" "$no_ws" doctor -f
compare_exact "flag-bad-threshold" "$no_ws" "$no_ws" doctor --orchestrator-duplicates-threshold=abc
compare_exact "flag-missing-check" "$no_ws" "$no_ws" doctor --check
compare_exact "no-ws-check-health" "$no_ws" "$no_ws" doctor --check-health
compare_exact "no-ws-conventions" "$no_ws" "$no_ws" doctor --check=conventions
compare_exact "no-ws-pollution" "$no_ws" "$no_ws" doctor --check=pollution

# 2. Embedded-mode gate parity on cloned clean workspaces.
seed_clean="$fixture_root/seed-clean"
left_clean="$fixture_root/left-clean"
right_clean="$fixture_root/right-clean"
seed_workspace "$seed_clean" doc
cp -a "$seed_clean" "$left_clean"
cp -a "$seed_clean" "$right_clean"

compare_exact "embedded-bare" "$left_clean" "$right_clean" doctor
compare_exact "embedded-bare-verbose" "$left_clean" "$right_clean" doctor -v
compare_exact "embedded-bare-json" "$left_clean" "$right_clean" doctor --json
compare_env "embedded-bare-json-env" "$left_clean" "$right_clean" "BD_JSON_ENVELOPE=1" doctor --json
compare_exact "embedded-agent" "$left_clean" "$right_clean" doctor --agent
compare_exact "embedded-agent-json" "$left_clean" "$right_clean" doctor --agent --json
compare_exact "embedded-perf" "$left_clean" "$right_clean" doctor --perf
compare_exact "embedded-perf-json" "$left_clean" "$right_clean" doctor --perf --json
compare_exact "embedded-validate" "$left_clean" "$right_clean" doctor --check=validate
compare_exact "embedded-validate-json" "$left_clean" "$right_clean" doctor --check=validate --json
compare_exact "embedded-deep" "$left_clean" "$right_clean" doctor --deep
compare_exact "embedded-server" "$left_clean" "$right_clean" doctor --server
compare_exact "embedded-migration-pre" "$left_clean" "$right_clean" doctor --migration=pre
compare_exact "embedded-migration-bogus" "$left_clean" "$right_clean" doctor --migration=bogus
compare_exact "unknown-check" "$left_clean" "$right_clean" doctor --check=bogus
compare_exact "unknown-check-json" "$left_clean" "$right_clean" doctor --check=bogus --json
compare_env "unknown-check-json-env" "$left_clean" "$right_clean" "BD_JSON_ENVELOPE=1" doctor --check=bogus --json

# 3. --check-health parity (healthy silent exit 0, outdated legacy hook exit 1 + hint).
compare_exact "check-health-clean" "$left_clean" "$right_clean" doctor --check-health

health_left="$fixture_root/health-left"
health_right="$fixture_root/health-right"
cp -a "$seed_clean" "$health_left"
cp -a "$seed_clean" "$health_right"
for side in "$health_left" "$health_right"; do
	mkdir -p "$side/.git/hooks"
	printf '#!/bin/sh\n# bd-hooks-version: 0.49.0\nbd sync\n' >"$side/.git/hooks/pre-commit"
	chmod +x "$side/.git/hooks/pre-commit"
done
compare_exact "check-health-single-outdated" "$health_left" "$health_right" doctor --check-health

for side in "$health_left" "$health_right"; do
	printf '#!/bin/sh\n# bd-hooks-version: 0.42.0\nbd sync\n' >"$side/.git/hooks/pre-push"
	chmod +x "$side/.git/hooks/pre-push"
done
compare_exact "check-health-multi-outdated" "$health_left" "$health_right" doctor --check-health

# 4. --check=artifacts parity (clean, SQLite/cruft/redirect findings, manual-only --clean).
compare_exact "artifacts-clean" "$left_clean" "$right_clean" doctor --check=artifacts
compare_exact "artifacts-clean-json" "$left_clean" "$right_clean" doctor --check=artifacts --json

art_left="$fixture_root/art-left"
art_right="$fixture_root/art-right"
cp -a "$seed_clean" "$art_left"
cp -a "$seed_clean" "$art_right"
for side in "$art_left" "$art_right"; do
	printf 'sqlite-stub' >"$side/.beads/beads.db"
	printf 'wal-stub' >"$side/.beads/beads.db-wal"
	printf 'shm-stub' >"$side/.beads/beads.db-shm"
	printf 'bak-stub' >"$side/.beads/beads.backup-20260101.db"
	mkdir -p "$side/polecats/worker-a/.beads"
	printf '../../.beads\n' >"$side/polecats/worker-a/.beads/redirect"
	printf 'cruft' >"$side/polecats/worker-a/.beads/issues.jsonl"
	mkdir -p "$side/wt-broken/.beads"
	printf '../does-not-exist/.beads\n' >"$side/wt-broken/.beads/redirect"
done
compare_exact "artifacts-populated" "$art_left" "$art_right" doctor --check=artifacts
compare_exact "artifacts-populated-json" "$art_left" "$art_right" doctor --check=artifacts --json
compare_env "artifacts-populated-json-env" "$art_left" "$art_right" "BD_JSON_ENVELOPE=1" doctor --check=artifacts --json

# Manual-only artifact (beads.db only, safe_delete_count == 0) with --clean stays read-only and matches upstream.
manual_left="$fixture_root/manual-left"
manual_right="$fixture_root/manual-right"
cp -a "$seed_clean" "$manual_left"
cp -a "$seed_clean" "$manual_right"
for side in "$manual_left" "$manual_right"; do
	printf 'sqlite-stub' >"$side/.beads/beads.db"
done
compare_exact "artifacts-manual-clean" "$manual_left" "$manual_right" doctor --check=artifacts --clean
compare_exact "artifacts-manual-clean-json" "$manual_left" "$manual_right" doctor --check=artifacts --clean --json

# 5. --check=conventions parity (passing, lint & orphan warnings, BEADS_MAX_ROWS=1 exit 2).
conv_seed="$fixture_root/conv-seed"
conv_left="$fixture_root/conv-left"
conv_right="$fixture_root/conv-right"
seed_workspace "$conv_seed" conv
(
	cd "$conv_seed"
	printf '# demo\n' >README.md
	git add README.md
	git commit -q -m "initial commit"
	"$upstream_bin" --actor alice create "Clean task" --id conv-1 -t task -p 2 --description "## Acceptance Criteria\nDone" --json >/dev/null
)
cp -a "$conv_seed" "$conv_left"
cp -a "$conv_seed" "$conv_right"
compare_exact "conventions-pass" "$conv_left" "$conv_right" doctor --check=conventions
compare_exact "conventions-pass-json" "$conv_left" "$conv_right" doctor --check=conventions --json
compare_env "conventions-pass-json-env" "$conv_left" "$conv_right" "BD_JSON_ENVELOPE=1" doctor --check=conventions --json

# Add an under-documented bug and reference conv-1 in a git commit to trigger lint + orphan warnings.
for side in "$conv_left" "$conv_right"; do
	(
		cd "$side"
		"$upstream_bin" --actor alice create "Sparse bug" --id conv-2 -t bug -p 1 --description "short" --json >/dev/null
		printf 'work\n' >>README.md
		git add README.md
		git commit -q -m "feat: implement change (conv-1)"
	)
done
compare_exact "conventions-warn" "$conv_left" "$conv_right" doctor --check=conventions
compare_exact "conventions-warn-json" "$conv_left" "$conv_right" doctor --check=conventions --json
compare_env "conventions-warn-json-env" "$conv_left" "$conv_right" "BD_JSON_ENVELOPE=1" doctor --check=conventions --json
compare_env "conventions-max-rows" "$conv_left" "$conv_right" "BEADS_MAX_ROWS=1" doctor --check=conventions

# 6. --check=pollution parity (clean, polluted high + medium confidence, BEADS_MAX_ROWS=1 exit 2).
compare_exact "pollution-clean" "$left_clean" "$right_clean" doctor --check=pollution
compare_exact "pollution-clean-json" "$left_clean" "$right_clean" doctor --check=pollution --json

pol_seed="$fixture_root/pol-seed"
pol_left="$fixture_root/pol-left"
pol_right="$fixture_root/pol-right"
seed_workspace "$pol_seed" pol
(
	cd "$pol_seed"
	"$upstream_bin" --actor alice create "Real feature request" --id pol-a1b2 -t feature -p 2 --description "Detailed specification with more than twenty bytes." --json >/dev/null
	"$upstream_bin" --actor alice create "test-ephemeral check" --id pol-c3d4 -t task -p 2 --json >/dev/null
	"$upstream_bin" --actor alice create "Test issue for smoke" --id pol-42 -t task -p 2 --json >/dev/null
)
cp -a "$pol_seed" "$pol_left"
cp -a "$pol_seed" "$pol_right"
compare_exact "pollution-detected" "$pol_left" "$pol_right" doctor --check=pollution
compare_exact "pollution-detected-json" "$pol_left" "$pol_right" doctor --check=pollution --json
compare_env "pollution-detected-json-env" "$pol_left" "$pol_right" "BD_JSON_ENVELOPE=1" doctor --check=pollution --json
compare_env "pollution-max-rows" "$pol_left" "$pol_right" "BEADS_MAX_ROWS=1" doctor --check=pollution

# 7. Orchestrator root --fix refusal parity.
orch_left="$fixture_root/orch-left"
orch_right="$fixture_root/orch-right"
cp -a "$seed_clean" "$orch_left"
cp -a "$seed_clean" "$orch_right"
for side in "$orch_left" "$orch_right"; do
	printf '{"prefix":"a","path":"a"}\n' >"$side/.beads/routes.jsonl"
	mkdir -p "$side/mayor"
	printf '{}\n' >"$side/mayor/town.json"
done
compare_exact "orchestrator-fix" "$orch_left" "$orch_right" doctor --fix
compare_exact "orchestrator-fix-json" "$orch_left" "$orch_right" doctor --fix --json

# 8. Pre-flight legacy SQLite warning, corrupt metadata.json refusal, and removed backend refusal.
legacy_left="$fixture_root/legacy-left"
legacy_right="$fixture_root/legacy-right"
for side in "$legacy_left" "$legacy_right"; do
	mkdir -p "$side/.beads"
	printf 'SQLite format 3\0padding-bytes-for-nonempty-file' >"$side/.beads/beads.db"
done
compare_exact "legacy-sqlite-human" "$legacy_left" "$legacy_right" doctor
compare_exact "legacy-sqlite-json" "$legacy_left" "$legacy_right" doctor --json
[[ ! -e "$legacy_right/.beads/metadata.json" ]] || fail "legacy SQLite doctor unexpectedly wrote metadata.json"

corrupt_left="$fixture_root/corrupt-left"
corrupt_right="$fixture_root/corrupt-right"
for side in "$corrupt_left" "$corrupt_right"; do
	mkdir -p "$side/.beads"
	printf '{bad json' >"$side/.beads/metadata.json"
done
compare_exact "corrupt-metadata" "$corrupt_left" "$corrupt_right" doctor

removed_left="$fixture_root/removed-left"
removed_right="$fixture_root/removed-right"
for side in "$removed_left" "$removed_right"; do
	mkdir -p "$side/.beads"
	printf '{"backend":"postgres"}\n' >"$side/.beads/metadata.json"
done
compare_exact "removed-backend-postgres" "$removed_left" "$removed_right" doctor

printf 'BeadsHX doctor Slice 1 differential parity: PASS\n'
