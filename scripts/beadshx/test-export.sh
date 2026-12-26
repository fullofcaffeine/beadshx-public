#!/usr/bin/env bash
# Two-clone differential parity suite for `bd export` (`beadshx-m10-06` Slice 1):
# compares `bd-upstream export` vs `bdhx export` on stdout, `-o file`, `--all`,
# `--include-infra`, `--scrub`, `--include-memories`, `--no-memories` (empty
# early exit without creating or overwriting `-o`), `--exclude-owner` +
# `--verbose`, YAML `export.exclude_owners`, `--readonly`, flag errors, and
# verifies the embedded workspace is untouched.
# Usage: test-export.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-export.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
export TZ=UTC
export NO_COLOR=1
export BEADS_TELEMETRY_DISABLED=1
export BEADS_NO_AUTO_FLUSH=1
export BD_DISABLE_METRICS=1
export BD_DISABLE_EVENT_FLUSH=1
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
		printf 'export parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
		"$upstream_bin" init --prefix exp --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Core <feature> & café 日本" --id exp-a -t feature -p 1 \
			--description "Desc with <b>html</b> & quotes" --labels "zeta,alpha,<lbl>" \
			--metadata '{"k":"<v>&","n":[1,2]}' --json >/dev/null
		"$upstream_bin" --actor bob create "Bug fix" --id exp-b -t bug -p 2 --json >/dev/null
		"$upstream_bin" --actor carol create "testing-real-issue not scrubbed" --id exp-keep -t task -p 2 --json >/dev/null
		"$upstream_bin" --actor alice create "test-pollution item" --id exp-poll1 -t task -p 3 --json >/dev/null
		"$upstream_bin" --actor bob create "TMP_throwaway scratch" --id exp-poll2 -t task -p 3 --json >/dev/null
		"$upstream_bin" --actor carol create "Debug note" --id exp-poll3 -t task -p 3 --json >/dev/null
		"$upstream_bin" --actor alice create "Infra message" --id exp-msg -t message -p 2 --json >/dev/null
		"$upstream_bin" --actor alice create "Ephemeral wisp" --id exp-wisp --ephemeral --labels wl --json >/dev/null
		"$upstream_bin" --actor alice create "No-history wisp" --id exp-nh --no-history --labels nl --json >/dev/null
		"$upstream_bin" dep add exp-a exp-b >/dev/null
		"$upstream_bin" dep add exp-b external:other:cap >/dev/null
		"$upstream_bin" dep add exp-a exp-nh >/dev/null
		"$upstream_bin" comments add exp-a "First <comment> & note" >/dev/null
		"$upstream_bin" comments add exp-nh "No-history comment" >/dev/null
		"$upstream_bin" remember "Value with <tag> & ampersand" --key zeta-mem >/dev/null
		"$upstream_bin" remember "Second memory" --key alpha-mem >/dev/null
	)
}

seed_empty_workspace() {
	local dir="$1"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix emp --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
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

compare_file_export() {
	local name="$1" left_dir="$2" right_dir="$3" rel_file="$4"
	shift 4
	compare_exact "$name" "$left_dir" "$right_dir" "$@"
	if [[ -f "$left_dir/$rel_file" || -f "$right_dir/$rel_file" ]]; then
		if [[ ! -f "$left_dir/$rel_file" || ! -f "$right_dir/$rel_file" ]]; then
			fail "$name output file existence mismatch for $rel_file"
		fi
		if ! diff -u "$left_dir/$rel_file" "$right_dir/$rel_file"; then
			fail "$name exported file $rel_file content mismatch"
		fi
	fi
	# Ensure no temporary atomicfile artifacts were left behind.
	if compgen -G "$right_dir/.~*" >/dev/null 2>&1; then
		fail "$name left behind temporary atomicfile artifact in $right_dir"
	fi
}

# 1. Exact --help and CLI flag parsing parity (no workspace needed).
no_ws_dir="$fixture_root/no-workspace"
mkdir -p "$no_ws_dir"
compare_exact "help-export" "$no_ws_dir" "$no_ws_dir" export --help
compare_exact "help-cmd-export" "$no_ws_dir" "$no_ws_dir" help export
compare_exact "flag-unknown-short-v" "$no_ws_dir" "$no_ws_dir" export -v
compare_exact "flag-prefix-short-v" "$no_ws_dir" "$no_ws_dir" -v export --help
compare_exact "flag-verbose-bogus" "$no_ws_dir" "$no_ws_dir" export --verbose=bogus
compare_exact "flag-output-missing-arg" "$no_ws_dir" "$no_ws_dir" export -o
compare_exact "flag-all-bogus" "$no_ws_dir" "$no_ws_dir" export --all=bogus
compare_exact "flag-unknown-long" "$no_ws_dir" "$no_ws_dir" export --does-not-exist

# 2. Seed and clone two identical embedded Dolt workspaces.
seed_dir="$fixture_root/seed"
left_dir="$fixture_root/left"
right_dir="$fixture_root/right"
seed_workspace "$seed_dir"
cp -R "$seed_dir" "$left_dir"
cp -R "$seed_dir" "$right_dir"

# Record baseline snapshot via upstream oracle before any bdhx invocations.
(cd "$right_dir" && "$upstream_bin" export --all) >"$fixture_root/right-before.jsonl"

# 3. Core stdout & file export parity across flag matrix.
compare_exact "default-stdout" "$left_dir" "$right_dir" export
compare_exact "readonly-stdout" "$left_dir" "$right_dir" --readonly export
compare_file_export "default-file" "$left_dir" "$right_dir" "default.jsonl" export -o default.jsonl
compare_file_export "all-file" "$left_dir" "$right_dir" "all.jsonl" export --all --output all.jsonl
compare_exact "all-stdout" "$left_dir" "$right_dir" export --all
compare_exact "all-no-memories" "$left_dir" "$right_dir" export --all --no-memories
compare_exact "include-infra" "$left_dir" "$right_dir" export --include-infra
compare_exact "scrub" "$left_dir" "$right_dir" export --scrub
compare_exact "include-memories-stdout" "$left_dir" "$right_dir" export --include-memories
compare_file_export "include-memories-file" "$left_dir" "$right_dir" "with-mem.jsonl" export --include-memories -o with-mem.jsonl

# Verify scrubbed & filtered semantics explicitly on candidate output.
grep -Fq '"id":"exp-keep"' "$fixture_root/scrub.right.out" || fail "scrub incorrectly removed testing-real-issue"
if grep -Fq '"id":"exp-poll1"' "$fixture_root/scrub.right.out"; then
	fail "scrub failed to remove exp-poll1"
fi
if grep -Fq '"_type":"memory"' "$fixture_root/default-stdout.right.out"; then
	fail "default export leaked memory lines"
fi
grep -Fq '"_type":"memory","key":"alpha-mem"' "$fixture_root/include-memories-stdout.right.out" || fail "--include-memories missing alpha-mem"
grep -Fq '"wisp_plane":true' "$fixture_root/default-stdout.right.out" || fail "default export missing no_history wisp_plane marker"
if grep -Fq '"id":"exp-wisp"' "$fixture_root/default-stdout.right.out"; then
	fail "default export leaked ephemeral wisp"
fi
grep -Fq '"id":"exp-wisp"' "$fixture_root/all-stdout.right.out" || fail "--all export missing ephemeral wisp"

# 4. Owner exclusion (--exclude-owner repeatable + --verbose on file and stdout).
compare_exact "exclude-owner-stdout-verbose" "$left_dir" "$right_dir" export --exclude-owner alice --verbose
compare_file_export "exclude-owner-file-verbose" "$left_dir" "$right_dir" "filtered.jsonl" \
	export --exclude-owner alice --exclude-owner=bob --verbose -o filtered.jsonl
compare_file_export "exclude-owner-file-quiet" "$left_dir" "$right_dir" "filtered-quiet.jsonl" \
	export --exclude-owner alice -o filtered-quiet.jsonl

# 5. YAML export.exclude_owners config parity (comma-separated).
printf '\nexport:\n  exclude_owners: "alice, bob"\n' >>"$left_dir/.beads/config.yaml"
printf '\nexport:\n  exclude_owners: "alice, bob"\n' >>"$right_dir/.beads/config.yaml"
compare_file_export "yaml-exclude-owners" "$left_dir" "$right_dir" "yaml-filtered.jsonl" \
	export --verbose -o yaml-filtered.jsonl

# 6. Early empty exit with --no-memories (must not create or overwrite -o target).
empty_seed="$fixture_root/empty-seed"
empty_left="$fixture_root/empty-left"
empty_right="$fixture_root/empty-right"
seed_empty_workspace "$empty_seed"
cp -R "$empty_seed" "$empty_left"
cp -R "$empty_seed" "$empty_right"

compare_file_export "empty-no-memories-new-file" "$empty_left" "$empty_right" "should-not-exist.jsonl" \
	export --no-memories -o should-not-exist.jsonl
if [[ -e "$empty_right/should-not-exist.jsonl" ]]; then
	fail "empty --no-memories created output file"
fi

printf 'sentinel\n' >"$empty_left/existing.jsonl"
printf 'sentinel\n' >"$empty_right/existing.jsonl"
compare_file_export "empty-no-memories-preserve-existing" "$empty_left" "$empty_right" "existing.jsonl" \
	export --no-memories -o existing.jsonl
if [[ "$(cat "$empty_right/existing.jsonl")" != "sentinel" ]]; then
	fail "empty --no-memories overwrote existing output file"
fi

compare_file_export "empty-default-creates-file" "$empty_left" "$empty_right" "empty-ok.jsonl" \
	export -o empty-ok.jsonl
if [[ ! -f "$empty_right/empty-ok.jsonl" ]]; then
	fail "empty default export without --no-memories did not create output file"
fi

# 7. Output error parity (unwritable/missing parent directory, human and --json).
# Normalize Go's random os.CreateTemp suffix before diffing stderr.
compare_normalized_error() {
	local name="$1" left_dir="$2" right_dir="$3"
	shift 3
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	local lrc rrc
	lrc="$(cat "$fixture_root/$name.left.rc")"
	rrc="$(cat "$fixture_root/$name.right.rc")"
	if [[ "$lrc" != "$rrc" ]]; then
		fail "$name exit code mismatch: upstream=$lrc bdhx=$rrc"
	fi
	if ! diff -u \
		<(sed -E 's/\.~out\.jsonl\.[0-9]+/.~out.jsonl.<RAND>/g' "$fixture_root/$name.left.out") \
		<(sed -E 's/\.~out\.jsonl\.[0-9]+/.~out.jsonl.<RAND>/g' "$fixture_root/$name.right.out"); then
		fail "$name stdout mismatch"
	fi
	if ! diff -u \
		<(sed -E 's/\.~out\.jsonl\.[0-9]+/.~out.jsonl.<RAND>/g' "$fixture_root/$name.left.err") \
		<(sed -E 's/\.~out\.jsonl\.[0-9]+/.~out.jsonl.<RAND>/g' "$fixture_root/$name.right.err"); then
		fail "$name stderr mismatch"
	fi
}
compare_normalized_error "bad-output-dir-human" "$left_dir" "$right_dir" export -o nonexistent-dir/out.jsonl
compare_normalized_error "bad-output-dir-json" "$left_dir" "$right_dir" export --json -o nonexistent-dir/out.jsonl
compare_normalized_error "empty-no-memories-bad-dir-human" "$empty_left" "$empty_right" export --no-memories -o nonexistent-dir/out.jsonl
compare_normalized_error "empty-no-memories-bad-dir-json" "$empty_left" "$empty_right" export --no-memories --json -o nonexistent-dir/out.jsonl

# 8. Verify bdhx export did not mutate the workspace database.
# Restore original config.yaml from seed before comparing the full DB snapshot.
cp -f "$seed_dir/.beads/config.yaml" "$right_dir/.beads/config.yaml"
(cd "$right_dir" && "$upstream_bin" export --all) >"$fixture_root/right-after.jsonl"
if ! cmp -s "$fixture_root/right-before.jsonl" "$fixture_root/right-after.jsonl"; then
	diff -u "$fixture_root/right-before.jsonl" "$fixture_root/right-after.jsonl" >&2 || true
	fail "bdhx export mutated the embedded workspace"
fi

printf 'BeadsHX export differential parity: PASS\n'
