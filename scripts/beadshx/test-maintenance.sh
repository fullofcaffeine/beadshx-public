#!/usr/bin/env bash
# Two-clone differential parity suite for deterministic maintenance & GC
# commands (`beadshx-m12-06` Slice 1):
#   - `bd purge` (`--help`, empty, `--dry-run`, unconfirmed stderr JSON, `--force`,
#     `--pattern`, `--older-than`, pinned skip, `--readonly`)
#   - `bd prune` (`--help`, missing-filter stderr JSON with HTML-escaped `<glob>`,
#     reference protection vs `--ignore-references`, `--pattern`, `--older-than`,
#     `--dry-run` vs `--force` key asymmetry, pinned skip, `--readonly`)
#   - `bd compact` (`--help`, `--dry-run`, `--days 0`, unconfirmed stderr JSON,
#     `--force` squash + post-squash `DOLT_GC`, `--days -1`, `--readonly`)
#   - `bd gc` (`--help`, `--dry-run`, unconfirmed stdout JSON, `--force`,
#     `--skip-decay`, `--skip-dolt`, `--older-than -1`, `--readonly`)
#   - `bd admin` (`--help`, bare `bd admin`), `bd admin cleanup` (embedded refusal),
#     and `bd admin compact --dolt --dry-run` (missing `.beads/dolt` & present dir)
# Usage: test-maintenance.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-maintenance.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE BD_JSON_ENVELOPE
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
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
touch "$fixture_root/.beadshx-disposable-fixture"
"$guard" "$fixture_root" >/dev/null

cleanup() {
	local status=$?
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'maintenance parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
	git -C "$dir" config user.email "fixture@example.invalid"
	git -C "$dir" config beads.role maintainer
}

seed_workspace() {
	local dir="$1"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix mnt --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
	)
}

clone_pair() {
	local seed="$1" left="$2" right="$3"
	rm -rf -- "$left" "$right"
	cp -R "$seed" "$left"
	cp -R "$seed" "$right"
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

assert_pair_equal() {
	local name="$1"
	local lrc rrc
	lrc="$(cat "$fixture_root/$name.left.rc")"
	rrc="$(cat "$fixture_root/$name.right.rc")"
	if [[ "$lrc" != "$rrc" ]]; then
		printf '=== %s left stdout ===\n' "$name" >&2
		cat "$fixture_root/$name.left.out" >&2
		printf '=== %s right stdout ===\n' "$name" >&2
		cat "$fixture_root/$name.right.out" >&2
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

compare_exact() {
	local name="$1" left_dir="$2" right_dir="$3"
	shift 3
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	assert_pair_equal "$name"
}

compare_normalized_json() {
	local name="$1" left_dir="$2" right_dir="$3" jq_filter="$4"
	shift 4
	run_capture "$left_dir" "$fixture_root/$name.left.raw.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.raw.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	jq -S "$jq_filter" "$fixture_root/$name.left.raw.out" >"$fixture_root/$name.left.out"
	jq -S "$jq_filter" "$fixture_root/$name.right.raw.out" >"$fixture_root/$name.right.out"
	assert_pair_equal "$name"
}

assert_logical_db_equal() {
	local name="$1" left_dir="$2" right_dir="$3"
	(cd "$left_dir" && "$upstream_bin" export --all) | jq -c 'del(.row_lock)' >"$fixture_root/$name.db.left.jsonl"
	(cd "$right_dir" && "$upstream_bin" export --all) | jq -c 'del(.row_lock)' >"$fixture_root/$name.db.right.jsonl"
	if ! diff -u "$fixture_root/$name.db.left.jsonl" "$fixture_root/$name.db.right.jsonl"; then
		fail "$name logical DB mismatch"
	fi
}

# 1. Help pages and bare `bd admin`
help_dir="$fixture_root/help"
init_git_repo "$help_dir"
compare_exact "purge-help" "$help_dir" "$help_dir" purge --help
compare_exact "prune-help" "$help_dir" "$help_dir" prune --help
compare_exact "compact-help" "$help_dir" "$help_dir" compact --help
compare_exact "gc-help" "$help_dir" "$help_dir" gc --help
compare_exact "admin-help" "$help_dir" "$help_dir" admin --help
compare_exact "admin-bare" "$help_dir" "$help_dir" admin
compare_exact "admin-cleanup-help" "$help_dir" "$help_dir" admin cleanup --help
compare_exact "admin-compact-help" "$help_dir" "$help_dir" admin compact --help

# 2. Seed rich maintenance workspace (closed wisps, closed durable beads, pinned, referenced)
seed_dir="$fixture_root/seed"
seed_workspace "$seed_dir"
(
	cd "$seed_dir"
	"$upstream_bin" --actor alice create "Closed wisp one" --id mnt-wisp-1 --ephemeral --labels "w1" --json >/dev/null
	"$upstream_bin" --actor alice create "Closed wisp two" --id mnt-wisp-2 --ephemeral --json >/dev/null
	"$upstream_bin" --actor alice create "Open wisp" --id mnt-wisp-open --ephemeral --json >/dev/null
	"$upstream_bin" --actor alice close mnt-wisp-1 mnt-wisp-2 --reason "done" >/dev/null

	"$upstream_bin" --actor alice create "Closed durable alpha" --id mnt-old-1 --labels "legacy" --json >/dev/null
	"$upstream_bin" --actor alice create "Closed durable beta" --id mnt-old-2 --json >/dev/null
	"$upstream_bin" --actor alice create "Closed durable referenced" --id mnt-ref-1 --json >/dev/null
	"$upstream_bin" --actor alice create "Closed pinned durable" --id mnt-pin-1 --json >/dev/null
	"$upstream_bin" --actor alice create "Open citing bead" --id mnt-live-1 \
		--description "See ADR mnt-ref-1 for rationale" --json >/dev/null
	"$upstream_bin" --actor alice close mnt-old-1 mnt-old-2 mnt-ref-1 mnt-pin-1 --reason "done" >/dev/null
	"$upstream_bin" --actor alice update mnt-pin-1 --status pinned >/dev/null
	"$upstream_bin" --actor alice close mnt-pin-1 --reason "closed pinned" >/dev/null || true
)

# 3. `bd purge` parity
clone_pair "$seed_dir" "$fixture_root/purge-left" "$fixture_root/purge-right"
compare_exact "purge-readonly-dry" "$fixture_root/purge-left" "$fixture_root/purge-right" --readonly purge --dry-run
compare_exact "purge-dry-human" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --dry-run
compare_exact "purge-dry-json" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --dry-run --json
compare_exact "purge-unconfirmed-human" "$fixture_root/purge-left" "$fixture_root/purge-right" purge
compare_exact "purge-unconfirmed-json" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --json
compare_exact "purge-pattern-dry-json" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --pattern "*-wisp-1" --dry-run --json
compare_exact "purge-older-than-empty-json" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --older-than 7d --json
compare_exact "purge-bad-duration-json" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --older-than 5x --json
compare_exact "purge-force-json" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --force --json
compare_exact "purge-empty-after-json" "$fixture_root/purge-left" "$fixture_root/purge-right" purge --force --json
assert_logical_db_equal "purge-after" "$fixture_root/purge-left" "$fixture_root/purge-right"

# 4. `bd prune` parity (including stderr JSON for missing filter + reference protection)
clone_pair "$seed_dir" "$fixture_root/prune-left" "$fixture_root/prune-right"
compare_exact "prune-readonly-dry" "$fixture_root/prune-left" "$fixture_root/prune-right" --readonly prune --pattern "*" --dry-run
compare_exact "prune-missing-filter-human" "$fixture_root/prune-left" "$fixture_root/prune-right" prune
compare_exact "prune-missing-filter-json" "$fixture_root/prune-left" "$fixture_root/prune-right" prune --json
compare_exact "prune-dry-refs-human" "$fixture_root/prune-left" "$fixture_root/prune-right" prune --pattern "*" --dry-run
compare_exact "prune-dry-refs-json" "$fixture_root/prune-left" "$fixture_root/prune-right" prune --pattern "*" --dry-run --json
compare_exact "prune-unconfirmed-json" "$fixture_root/prune-left" "$fixture_root/prune-right" prune --pattern "*" --json
compare_exact "prune-force-refs-json" "$fixture_root/prune-left" "$fixture_root/prune-right" prune --pattern "*" --force --json
assert_logical_db_equal "prune-refs-after" "$fixture_root/prune-left" "$fixture_root/prune-right"
# Remaining closed referenced bead is swept when --ignore-references is set.
compare_exact "prune-ignore-refs-dry-json" "$fixture_root/prune-left" "$fixture_root/prune-right" prune --pattern "mnt-ref-*" --ignore-references --dry-run --json
compare_exact "prune-ignore-refs-force-json" "$fixture_root/prune-left" "$fixture_root/prune-right" prune --pattern "mnt-ref-*" --ignore-references --force --json
assert_logical_db_equal "prune-ignore-refs-after" "$fixture_root/prune-left" "$fixture_root/prune-right"

# 5. `bd compact` parity (dry-run, unconfirmed stderr JSON, --days -1, --days 0 squash + DOLT_GC)
clone_pair "$seed_dir" "$fixture_root/compact-left" "$fixture_root/compact-right"
compare_exact "compact-neg-days" "$fixture_root/compact-left" "$fixture_root/compact-right" compact --days -1
compare_exact "compact-readonly" "$fixture_root/compact-left" "$fixture_root/compact-right" --readonly compact
compare_normalized_json "compact-dry-json" "$fixture_root/compact-left" "$fixture_root/compact-right" \
	'del(.initial_hash, .boundary_hash)' compact --days 0 --dry-run --json
compare_exact "compact-unconfirmed-json" "$fixture_root/compact-left" "$fixture_root/compact-right" compact --days 0 --json
compare_normalized_json "compact-force-json" "$fixture_root/compact-left" "$fixture_root/compact-right" \
	'del(.elapsed_ms, .size_before_bytes, .size_after_bytes, .freed_bytes)' compact --days 0 --force --json
assert_logical_db_equal "compact-after" "$fixture_root/compact-left" "$fixture_root/compact-right"

# 6. `bd gc` parity (dry-run, unconfirmed stdout JSON, --skip-decay, --skip-dolt, --force)
clone_pair "$seed_dir" "$fixture_root/gc-left" "$fixture_root/gc-right"
compare_exact "gc-neg-older-than-json" "$fixture_root/gc-left" "$fixture_root/gc-right" gc --older-than -1 --json
compare_exact "gc-readonly" "$fixture_root/gc-left" "$fixture_root/gc-right" --readonly gc
compare_normalized_json "gc-dry-json" "$fixture_root/gc-left" "$fixture_root/gc-right" \
	'del(.elapsed_ms)' gc --older-than 0 --dry-run --json
compare_exact "gc-unconfirmed-json" "$fixture_root/gc-left" "$fixture_root/gc-right" gc --older-than 0 --json
compare_normalized_json "gc-skip-both-json" "$fixture_root/gc-left" "$fixture_root/gc-right" \
	'del(.elapsed_ms)' gc --skip-decay --skip-dolt --json
compare_normalized_json "gc-force-json" "$fixture_root/gc-left" "$fixture_root/gc-right" \
	'del(.elapsed_ms) | if .dolt_gc then .dolt_gc |= del(.size_before_bytes, .size_after_bytes, .freed_bytes) else . end | .phases |= map(if (.detail? // "" | startswith("complete:")) then .detail = "complete" else . end)' \
	gc --older-than 0 --force --json
assert_logical_db_equal "gc-after" "$fixture_root/gc-left" "$fixture_root/gc-right"

# 7. `bd admin cleanup` embedded refusal & `bd admin compact --dolt --dry-run`
clone_pair "$seed_dir" "$fixture_root/admin-left" "$fixture_root/admin-right"
compare_exact "admin-cleanup-embedded-refusal" "$fixture_root/admin-left" "$fixture_root/admin-right" admin cleanup --dry-run
compare_exact "admin-compact-embedded-refusal" "$fixture_root/admin-left" "$fixture_root/admin-right" admin compact --dolt
compare_exact "admin-compact-dolt-missing-dry-shadow-json" "$fixture_root/admin-left" "$fixture_root/admin-left" admin compact --dolt --dry-run --json
compare_normalized_json "admin-compact-dolt-missing-dry-format-json" "$fixture_root/admin-left" "$fixture_root/admin-right" \
	'.dolt_path = "<dolt_path>"' admin compact --dolt --dry-run --format json
mkdir -p "$fixture_root/admin-left/.beads/dolt" "$fixture_root/admin-right/.beads/dolt"
printf 'hello dolt\n' >"$fixture_root/admin-left/.beads/dolt/sample.txt"
printf 'hello dolt\n' >"$fixture_root/admin-right/.beads/dolt/sample.txt"
compare_exact "admin-compact-dolt-present-dry-shadow-json" "$fixture_root/admin-left" "$fixture_root/admin-left" admin compact --dolt --dry-run --json
compare_normalized_json "admin-compact-dolt-present-dry-format-json" "$fixture_root/admin-left" "$fixture_root/admin-right" \
	'.dolt_path = "<dolt_path>"' admin compact --dolt --dry-run --format json

printf 'PASS: maintenance parity checks matched upstream\n'
