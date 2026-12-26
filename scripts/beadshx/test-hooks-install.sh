#!/usr/bin/env bash
# Differential parity suite for `bd hooks install`, `bd hooks uninstall`, and
# `bd hooks list` (`beadshx-m11-03` completion).
# Compares `bd-upstream` against `bdhx` inside disposable, fully isolated git
# repositories (no inherited HOME, XDG_CONFIG_HOME, global or system git config).
# Usage: test-hooks-install.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}"/beadshx-hooks-install.XXXXXX)"
fixture_root="${fixture_root//\/\//\/}"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT BD_JSON_ENVELOPE
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES
unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export NO_COLOR=1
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
		printf 'hooks-install test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
	fi
	exit "$status"
}
trap cleanup EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

init_isolated_repo() {
	local dir="$1"
	mkdir -p "$dir"
	touch "$dir/.beadshx-disposable-fixture"
	git -C "$dir" init -q
	git -C "$dir" config --local user.name "Fixture User"
	git -C "$dir" config --local user.email "fixture@example.invalid"
}

init_minimal_beads_workspace() {
	local dir="$1"
	mkdir -p "$dir/.beads"
	chmod 0700 "$dir/.beads"
	printf '{"database":"beads","backend":"dolt","dolt_mode":"embedded"}\n' >"$dir/.beads/metadata.json"
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

normalize_pair() {
	local file="$1" left_root="$2" right_root="$3"
	python3 - "$file" "$left_root" "$right_root" <<'PY'
from pathlib import Path
import os, sys

path = Path(sys.argv[1])
left_root = sys.argv[2]
right_root = sys.argv[3]
text = path.read_text(encoding="utf-8")
for root in (os.path.realpath(left_root), os.path.normpath(left_root), left_root, os.path.realpath(right_root), os.path.normpath(right_root), right_root):
    if root:
        text = text.replace(root, "<REPO>")
path.write_text(text, encoding="utf-8")
PY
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

compare_normalized() {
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
	normalize_pair "$fixture_root/$name.left.out" "$left_dir" "$right_dir"
	normalize_pair "$fixture_root/$name.right.out" "$left_dir" "$right_dir"
	normalize_pair "$fixture_root/$name.left.err" "$left_dir" "$right_dir"
	normalize_pair "$fixture_root/$name.right.err" "$left_dir" "$right_dir"
	if ! diff -u "$fixture_root/$name.left.out" "$fixture_root/$name.right.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.err" "$fixture_root/$name.right.err"; then
		fail "$name stderr mismatch"
	fi
}

compare_hook_files() {
	local label="$1" left_hooks="$2" right_hooks="$3"
	for hook in pre-commit post-merge pre-push post-checkout prepare-commit-msg; do
		[[ -f "$left_hooks/$hook" ]] || fail "$label: missing left hook $hook"
		[[ -f "$right_hooks/$hook" ]] || fail "$label: missing right hook $hook"
		[[ -x "$right_hooks/$hook" ]] || fail "$label: right hook $hook is not executable"
		diff -u "$left_hooks/$hook" "$right_hooks/$hook" || fail "$label: hook content mismatch for $hook"
	done
}

# 1. Exact help and flag-validation parity (no .beads directory, zero DB open).
plain_left="$fixture_root/plain-left"
plain_right="$fixture_root/plain-right"
init_isolated_repo "$plain_left"
init_isolated_repo "$plain_right"

compare_exact "hooks-install-help" "$plain_left" "$plain_right" hooks install --help
compare_exact "hooks-uninstall-help" "$plain_left" "$plain_right" hooks uninstall --help
compare_exact "hooks-list-help" "$plain_left" "$plain_right" hooks list --help
compare_exact "hooks-install-unknown-flag" "$plain_left" "$plain_right" hooks install --bogus-flag
compare_exact "hooks-install-bad-bool" "$plain_left" "$plain_right" hooks install --beads=bogus
compare_exact "hooks-uninstall-unknown-flag" "$plain_left" "$plain_right" hooks uninstall --force
compare_exact "hooks-list-unknown-flag" "$plain_left" "$plain_right" hooks list --beads

# 2. Outside a git repository: list exits 0 (all false); install & uninstall fail cleanly.
nogit_left="$fixture_root/nogit-left"
nogit_right="$fixture_root/nogit-right"
mkdir -p "$nogit_left" "$nogit_right"
compare_exact "nogit-list-human" "$nogit_left" "$nogit_right" hooks list
compare_exact "nogit-list-json" "$nogit_left" "$nogit_right" hooks list --json
compare_exact "nogit-install-human" "$nogit_left" "$nogit_right" hooks install
compare_exact "nogit-install-json" "$nogit_left" "$nogit_right" hooks install --json
compare_exact "nogit-uninstall-human" "$nogit_left" "$nogit_right" hooks uninstall
compare_exact "nogit-uninstall-json" "$nogit_left" "$nogit_right" hooks uninstall --json

# Verify BD_JSON_ENVELOPE=1 does NOT wrap raw hooks list JSON.
run_capture "$nogit_left" "$fixture_root/env-list.left.out" "$fixture_root/env-list.left.err" "$fixture_root/env-list.left.rc" \
	env BD_JSON_ENVELOPE=1 "$upstream_bin" hooks list --json
run_capture "$nogit_right" "$fixture_root/env-list.right.out" "$fixture_root/env-list.right.err" "$fixture_root/env-list.right.rc" \
	env BD_JSON_ENVELOPE=1 "$bdhx_bin" hooks list --json
diff -u "$fixture_root/env-list.left.out" "$fixture_root/env-list.right.out" || fail "BD_JSON_ENVELOPE list JSON mismatch"
if grep -Fq '"schema_version"' "$fixture_root/env-list.right.out"; then
	fail "hooks list --json must not include schema_version"
fi

# 3. Default install into .git/hooks/, idempotent re-install, list, and clean uninstall.
compare_exact "default-list-empty-human" "$plain_left" "$plain_right" hooks list
compare_exact "default-list-empty-json" "$plain_left" "$plain_right" hooks list --json

compare_exact "default-install-human" "$plain_left" "$plain_right" hooks install
compare_hook_files "default-install" "$plain_left/.git/hooks" "$plain_right/.git/hooks"

compare_exact "default-reinstall-json" "$plain_left" "$plain_right" hooks install --force --chain --json
compare_hook_files "default-reinstall" "$plain_left/.git/hooks" "$plain_right/.git/hooks"
if grep -Fq '"schema_version"' "$fixture_root/default-reinstall-json.right.out"; then
	fail "hooks install --json must not include schema_version"
fi

compare_exact "default-list-installed-human" "$plain_left" "$plain_right" hooks list
compare_exact "default-list-installed-json" "$plain_left" "$plain_right" hooks list --json

compare_exact "default-uninstall-human" "$plain_left" "$plain_right" hooks uninstall
for hook in pre-commit post-merge pre-push post-checkout prepare-commit-msg; do
	[[ ! -e "$plain_right/.git/hooks/$hook" ]] || fail "default uninstall left $hook behind"
done
compare_exact "default-uninstall-again-json" "$plain_left" "$plain_right" hooks uninstall --json

# 4. hooks list mixed statuses (shim, outdated legacy, current legacy, inline, foreign).
mixed_left="$fixture_root/mixed-left"
mixed_right="$fixture_root/mixed-right"
init_isolated_repo "$mixed_left"
init_isolated_repo "$mixed_right"
for repo in "$mixed_left" "$mixed_right"; do
	mkdir -p "$repo/.git/hooks"
	printf '#!/bin/sh\n# bd-shim v2\nexec bd hooks run pre-commit "$@"\n' >"$repo/.git/hooks/pre-commit"
	printf '#!/bin/sh\n# bd-hooks-version: 0.9.0\n' >"$repo/.git/hooks/post-merge"
	printf '#!/bin/sh\n# bd-hooks-version: 1.2.1\n' >"$repo/.git/hooks/pre-push"
	printf '#!/bin/sh\n# bd (beads)\n' >"$repo/.git/hooks/post-checkout"
	printf '#!/bin/sh\necho foreign-user-hook\n' >"$repo/.git/hooks/prepare-commit-msg"
done
compare_exact "mixed-list-human" "$mixed_left" "$mixed_right" hooks list
compare_exact "mixed-list-json" "$mixed_left" "$mixed_right" hooks list --json

# Uninstall on mixed legacy hooks: removes legacy bd hooks + restores .backup, leaves foreign hook alone.
for repo in "$mixed_left" "$mixed_right"; do
	printf '#!/bin/sh\necho restored-from-backup\n' >"$repo/.git/hooks/post-merge.backup"
	chmod 0755 "$repo/.git/hooks/post-merge.backup"
done
compare_exact "mixed-uninstall" "$mixed_left" "$mixed_right" hooks uninstall
[[ ! -e "$mixed_right/.git/hooks/pre-commit" ]] || fail "legacy shim pre-commit not removed"
[[ ! -e "$mixed_right/.git/hooks/pre-push" ]] || fail "legacy versioned pre-push not removed"
[[ ! -e "$mixed_right/.git/hooks/post-checkout" ]] || fail "legacy inline post-checkout not removed"
diff -u "$mixed_left/.git/hooks/post-merge" "$mixed_right/.git/hooks/post-merge" || fail "backup restore mismatch"
grep -Fq 'restored-from-backup' "$mixed_right/.git/hooks/post-merge" || fail "post-merge backup was not restored"
diff -u "$mixed_left/.git/hooks/prepare-commit-msg" "$mixed_right/.git/hooks/prepare-commit-msg" || fail "foreign hook modified by uninstall"

# 5. User hook preservation, one-time .backup creation, tail exec injection, and section-strip uninstall.
user_left="$fixture_root/user-left"
user_right="$fixture_root/user-right"
init_isolated_repo "$user_left"
init_isolated_repo "$user_right"
for repo in "$user_left" "$user_right"; do
	cat >"$repo/.git/hooks/pre-commit" <<'EOF'
#!/usr/bin/env bash
INSTALL_PYTHON=/usr/bin/python3
if [ -x "$INSTALL_PYTHON" ]; then
    exec "$INSTALL_PYTHON" -mpre_commit "$@"
else
    echo 'pre-commit not found' 1>&2
    exit 1
fi
EOF
	cat >"$repo/.git/hooks/pre-push" <<'EOF'
#!/bin/sh
echo "custom pre-push check"
EOF
	chmod 0755 "$repo/.git/hooks/pre-commit" "$repo/.git/hooks/pre-push"
done
compare_exact "user-inject-install" "$user_left" "$user_right" hooks install
compare_hook_files "user-inject" "$user_left/.git/hooks" "$user_right/.git/hooks"
diff -u "$user_left/.git/hooks/pre-commit.backup" "$user_right/.git/hooks/pre-commit.backup" || fail "pre-commit.backup mismatch"
diff -u "$user_left/.git/hooks/pre-push.backup" "$user_right/.git/hooks/pre-push.backup" || fail "pre-push.backup mismatch"

# Verify beads section was injected ABOVE `if [ -x` in pre-commit!
begin_line="$(grep -n '^# --- BEGIN BEADS INTEGRATION' "$user_right/.git/hooks/pre-commit" | cut -d: -f1)"
if_line="$(grep -n '^if \[ -x' "$user_right/.git/hooks/pre-commit" | cut -d: -f1)"
[[ -n "$begin_line" && -n "$if_line" && "$begin_line" -lt "$if_line" ]] || fail "beads section not injected above tail exec block"

# Re-install must not overwrite existing .backup.
compare_exact "user-inject-reinstall" "$user_left" "$user_right" hooks install
diff -u "$user_left/.git/hooks/pre-commit.backup" "$user_right/.git/hooks/pre-commit.backup" || fail "re-install overwrote pre-commit.backup"

# Uninstall strips only beads section, preserving both user hooks.
compare_exact "user-inject-uninstall" "$user_left" "$user_right" hooks uninstall
diff -u "$user_left/.git/hooks/pre-commit" "$user_right/.git/hooks/pre-commit" || fail "uninstall stripped pre-commit mismatch"
diff -u "$user_left/.git/hooks/pre-push" "$user_right/.git/hooks/pre-push" || fail "uninstall stripped pre-push mismatch"
if grep -Fq 'BEADS INTEGRATION' "$user_right/.git/hooks/pre-commit"; then
	fail "uninstall left beads markers in pre-commit"
fi
grep -Fq 'custom pre-push check' "$user_right/.git/hooks/pre-push" || fail "uninstall lost user pre-push content"

# 6. Upfront write guard: broken symlink refusal + zero partial writes.
sym_left="$fixture_root/sym-left"
sym_right="$fixture_root/sym-right"
init_isolated_repo "$sym_left"
init_isolated_repo "$sym_right"
ln -s /nonexistent/dangling-target "$sym_left/.git/hooks/pre-push"
ln -s /nonexistent/dangling-target "$sym_right/.git/hooks/pre-push"
compare_normalized "broken-symlink-refusal" "$sym_left" "$sym_right" hooks install
[[ "$(cat "$fixture_root/broken-symlink-refusal.right.rc")" == "1" ]] || fail "broken symlink must exit 1"
[[ ! -e "$sym_right/.git/hooks/pre-commit" ]] || fail "broken symlink refusal caused partial write of pre-commit"
[[ ! -e "$sym_right/.git/hooks/post-merge" ]] || fail "broken symlink refusal caused partial write of post-merge"
compare_normalized "broken-symlink-refusal-json" "$sym_left" "$sym_right" hooks install --json

# 7. Tracked non-bd file refusal when !shared, allowed when --shared.
trk_left="$fixture_root/trk-left"
trk_right="$fixture_root/trk-right"
init_isolated_repo "$trk_left"
init_isolated_repo "$trk_right"
for repo in "$trk_left" "$trk_right"; do
	mkdir -p "$repo/tracked-hooks"
	printf '#!/bin/sh\necho committed-hook\n' >"$repo/tracked-hooks/pre-commit"
	chmod 0755 "$repo/tracked-hooks/pre-commit"
	git -C "$repo" add tracked-hooks/pre-commit
	git -C "$repo" commit -q -m "commit foreign hook"
	git -C "$repo" config --local core.hooksPath tracked-hooks
done
compare_normalized "tracked-non-bd-refusal" "$trk_left" "$trk_right" hooks install
[[ "$(cat "$fixture_root/tracked-non-bd-refusal.right.rc")" == "1" ]] || fail "tracked non-bd hook must be refused"
[[ ! -e "$trk_right/tracked-hooks/post-merge" ]] || fail "tracked non-bd refusal caused partial write"

# 8. --beads mode: fails without .beads; succeeds with .beads (0700, preserves user hook, zero DB open under pin).
nobeads_left="$fixture_root/nobeads-left"
nobeads_right="$fixture_root/nobeads-right"
init_isolated_repo "$nobeads_left"
init_isolated_repo "$nobeads_right"
compare_exact "beads-missing-workspace-human" "$nobeads_left" "$nobeads_right" hooks install --beads
compare_exact "beads-missing-workspace-json" "$nobeads_left" "$nobeads_right" hooks install --beads --json

beads_left="$fixture_root/beads-left"
beads_right="$fixture_root/beads-right"
init_isolated_repo "$beads_left"
init_isolated_repo "$beads_right"
for repo in "$beads_left" "$beads_right"; do
	init_minimal_beads_workspace "$repo"
	mkdir -p "$repo/.beads/embeddeddolt/beads/.dolt"
	printf 'sentinel-unopened-dolt\n' >"$repo/.beads/embeddeddolt/beads/.dolt/repo_state.json"
	cat >"$repo/.beads-toolchain" <<'PIN'
format=1
client=stock-1.1.2-fixture
schema=53
PIN
	printf '#!/bin/sh\necho preexisting-user-hook\n' >"$repo/.git/hooks/pre-commit"
	chmod 0755 "$repo/.git/hooks/pre-commit"
	git -C "$repo" config --local beads.role maintainer
done
before_hash="$(shasum -a 256 "$beads_right/.beads/embeddeddolt/beads/.dolt/repo_state.json" | awk '{print $1}')"
compare_normalized "beads-install-preserve" "$beads_left" "$beads_right" hooks install --beads
after_hash="$(shasum -a 256 "$beads_right/.beads/embeddeddolt/beads/.dolt/repo_state.json" | awk '{print $1}')"
[[ "$before_hash" == "$after_hash" ]] || fail "hooks install --beads touched embedded Dolt state"
compare_hook_files "beads-install" "$beads_left/.beads/hooks" "$beads_right/.beads/hooks"
grep -Fq 'preexisting-user-hook' "$beads_right/.beads/hooks/pre-commit" || fail "--beads did not preserve preexisting pre-commit hook"

left_hp="$(git -C "$beads_left" config --get core.hooksPath)"
right_hp="$(git -C "$beads_right" config --get core.hooksPath)"
[[ "$(basename "$(dirname "$right_hp")")/$(basename "$right_hp")" == ".beads/hooks" ]] || fail "--beads core.hooksPath wrong: $right_hp"
[[ "${right_hp#*/.beads/hooks}" == "" && "${left_hp#*/.beads/hooks}" == "" ]] || fail "--beads core.hooksPath suffix mismatch"

compare_exact "beads-list-installed" "$beads_left" "$beads_right" hooks list --json
compare_exact "beads-uninstall-reset" "$beads_left" "$beads_right" hooks uninstall
if git -C "$beads_right" config --get core.hooksPath >/dev/null 2>&1; then
	fail "hooks uninstall did not unset beads-managed core.hooksPath"
fi
if git -C "$beads_right" config --get beads.role >/dev/null 2>&1; then
	fail "hooks uninstall did not unset beads.role"
fi

# 9. --shared mode and --beads > --shared precedence.
shared_left="$fixture_root/shared-left"
shared_right="$fixture_root/shared-right"
init_isolated_repo "$shared_left"
init_isolated_repo "$shared_right"
compare_exact "shared-install-human" "$shared_left" "$shared_right" hooks install --shared
compare_hook_files "shared-install" "$shared_left/.beads-hooks" "$shared_right/.beads-hooks"
shared_hp="$(git -C "$shared_right" config --get core.hooksPath)"
[[ "$(basename "$shared_hp")" == ".beads-hooks" ]] || fail "--shared core.hooksPath wrong: $shared_hp"
compare_exact "shared-uninstall" "$shared_left" "$shared_right" hooks uninstall
if git -C "$shared_right" config --get core.hooksPath >/dev/null 2>&1; then
	fail "hooks uninstall did not unset .beads-hooks core.hooksPath"
fi

# --beads > --shared precedence when both flags are passed.
prec_left="$fixture_root/prec-left"
prec_right="$fixture_root/prec-right"
init_isolated_repo "$prec_left"
init_isolated_repo "$prec_right"
init_minimal_beads_workspace "$prec_left"
init_minimal_beads_workspace "$prec_right"
compare_exact "precedence-beads-over-shared" "$prec_left" "$prec_right" hooks install --beads --shared
compare_hook_files "precedence" "$prec_left/.beads/hooks" "$prec_right/.beads/hooks"
[[ ! -e "$prec_right/.beads-hooks" ]] || fail "--beads must take precedence over --shared"

# 10. Worktree shared common-dir: install/list/uninstall from linked worktree.
wt_main_left="$fixture_root/wt-main-left"
wt_main_right="$fixture_root/wt-main-right"
wt_link_left="$fixture_root/wt-link-left"
wt_link_right="$fixture_root/wt-link-right"
init_isolated_repo "$wt_main_left"
init_isolated_repo "$wt_main_right"
for repo in "$wt_main_left" "$wt_main_right"; do
	printf 'seed\n' >"$repo/README.md"
	git -C "$repo" add README.md
	git -C "$repo" commit -q -m "initial commit"
done
git -C "$wt_main_left" worktree add -q -b wt-branch "$wt_link_left"
git -C "$wt_main_right" worktree add -q -b wt-branch "$wt_link_right"

compare_exact "worktree-install" "$wt_link_left" "$wt_link_right" hooks install
compare_hook_files "worktree-install" "$wt_main_left/.git/hooks" "$wt_main_right/.git/hooks"
compare_exact "worktree-list" "$wt_link_left" "$wt_link_right" hooks list --json
compare_exact "worktree-uninstall" "$wt_link_left" "$wt_link_right" hooks uninstall
[[ ! -e "$wt_main_right/.git/hooks/pre-commit" ]] || fail "worktree uninstall did not remove shared pre-commit hook"

# 11. -C <target> isolation: bdhx -C <target> installs/lists/uninstalls target
# without mutating caller repo, matching bd-upstream run inside <target>
# (upstream -C sets BEADS_DIR without chdir, so hooks uses cwd there).
dc_caller_right="$fixture_root/dc-caller-right"
dc_target_left="$fixture_root/dc-target-left"
dc_target_right="$fixture_root/dc-target-right"
init_isolated_repo "$dc_caller_right"
init_isolated_repo "$dc_target_left"
init_isolated_repo "$dc_target_right"
init_minimal_beads_workspace "$dc_target_left"
init_minimal_beads_workspace "$dc_target_right"

run_capture "$dc_target_left" "$fixture_root/dc-install.left.out" "$fixture_root/dc-install.left.err" "$fixture_root/dc-install.left.rc" \
	"$upstream_bin" hooks install --json
run_capture "$dc_caller_right" "$fixture_root/dc-install.right.out" "$fixture_root/dc-install.right.err" "$fixture_root/dc-install.right.rc" \
	"$bdhx_bin" -C "$dc_target_right" hooks install --json
[[ "$(cat "$fixture_root/dc-install.left.rc")" == "0" && "$(cat "$fixture_root/dc-install.right.rc")" == "0" ]] || fail "-C hooks install exited non-zero"
diff -u "$fixture_root/dc-install.left.out" "$fixture_root/dc-install.right.out" || fail "-C hooks install JSON mismatch"
compare_hook_files "dash-c-install" "$dc_target_left/.git/hooks" "$dc_target_right/.git/hooks"
[[ ! -e "$dc_caller_right/.git/hooks/pre-commit" ]] || fail "-C hooks install mutated caller repo"

run_capture "$dc_target_left" "$fixture_root/dc-list.left.out" "$fixture_root/dc-list.left.err" "$fixture_root/dc-list.left.rc" \
	"$upstream_bin" hooks list --json
run_capture "$dc_caller_right" "$fixture_root/dc-list.right.out" "$fixture_root/dc-list.right.err" "$fixture_root/dc-list.right.rc" \
	"$bdhx_bin" -C "$dc_target_right" hooks list --json
[[ "$(cat "$fixture_root/dc-list.left.rc")" == "0" && "$(cat "$fixture_root/dc-list.right.rc")" == "0" ]] || fail "-C hooks list exited non-zero"
diff -u "$fixture_root/dc-list.left.out" "$fixture_root/dc-list.right.out" || fail "-C hooks list JSON mismatch"

run_capture "$dc_target_left" "$fixture_root/dc-uninstall.left.out" "$fixture_root/dc-uninstall.left.err" "$fixture_root/dc-uninstall.left.rc" \
	"$upstream_bin" hooks uninstall --json
run_capture "$dc_caller_right" "$fixture_root/dc-uninstall.right.out" "$fixture_root/dc-uninstall.right.err" "$fixture_root/dc-uninstall.right.rc" \
	"$bdhx_bin" -C "$dc_target_right" hooks uninstall --json
[[ "$(cat "$fixture_root/dc-uninstall.left.rc")" == "0" && "$(cat "$fixture_root/dc-uninstall.right.rc")" == "0" ]] || fail "-C hooks uninstall exited non-zero"
diff -u "$fixture_root/dc-uninstall.left.out" "$fixture_root/dc-uninstall.right.out" || fail "-C hooks uninstall JSON mismatch"
[[ ! -e "$dc_target_right/.git/hooks/pre-commit" ]] || fail "-C hooks uninstall did not remove target hook"

# 12. Husky v8 preservation (sanitizes husky.sh + symlinks _/) and non-beads core.hooksPath preservation on uninstall.
husky_left="$fixture_root/husky-left"
husky_right="$fixture_root/husky-right"
init_isolated_repo "$husky_left"
init_isolated_repo "$husky_right"
for repo in "$husky_left" "$husky_right"; do
	init_minimal_beads_workspace "$repo"
	mkdir -p "$repo/.husky/_"
	printf '#!/usr/bin/env sh\n# husky helper stub\n' >"$repo/.husky/_/husky.sh"
	cat >"$repo/.husky/pre-commit" <<'EOF'
#!/usr/bin/env sh
. "$(dirname -- "$0")/_/husky.sh"

npx lint-staged
EOF
	chmod 0755 "$repo/.husky/pre-commit" "$repo/.husky/_/husky.sh"
	git -C "$repo" config --local core.hooksPath .husky
done
compare_normalized "husky-v8-beads-install" "$husky_left" "$husky_right" hooks install --beads
compare_hook_files "husky-v8-beads-install" "$husky_left/.beads/hooks" "$husky_right/.beads/hooks"
grep -Fq 'node_modules/.bin' "$husky_right/.beads/hooks/pre-commit" || fail "husky v8 pre-commit missing PATH export"
[[ -L "$husky_right/.beads/hooks/_" ]] || fail "husky v8 helper _/ symlink not created"

# Non-beads core.hooksPath must NOT be unset by hooks uninstall.
custom_left="$fixture_root/custom-left"
custom_right="$fixture_root/custom-right"
init_isolated_repo "$custom_left"
init_isolated_repo "$custom_right"
for repo in "$custom_left" "$custom_right"; do
	mkdir -p "$repo/.custom-hooks"
	git -C "$repo" config --local core.hooksPath .custom-hooks
done
compare_exact "custom-hooks-path-install" "$custom_left" "$custom_right" hooks install
compare_hook_files "custom-hooks-path-install" "$custom_left/.custom-hooks" "$custom_right/.custom-hooks"
compare_exact "custom-hooks-path-uninstall" "$custom_left" "$custom_right" hooks uninstall
[[ "$(git -C "$custom_right" config --get core.hooksPath)" == ".custom-hooks" ]] || fail "uninstall unexpectedly modified non-beads core.hooksPath"

# 13. Symlink-traversal regression guards (`preservePreexistingHooks`, `fixHuskyHookLayout`, `uninstallHooks`).
# 13a. Dangling symlink in `.beads-hooks/` under `--shared` must NOT create an external target file.
sym_shared="$fixture_root/sym-shared-right"
outside_dangling="$fixture_root/outside-dangling-target"
init_isolated_repo "$sym_shared"
printf '#!/usr/bin/env sh\necho existing commit-msg\n' >"$sym_shared/.git/hooks/commit-msg"
chmod 0755 "$sym_shared/.git/hooks/commit-msg"
mkdir -p "$sym_shared/.beads-hooks"
ln -s "$outside_dangling" "$sym_shared/.beads-hooks/commit-msg"
run_capture "$sym_shared" "$fixture_root/sym-shared.out" "$fixture_root/sym-shared.err" "$fixture_root/sym-shared.rc" "$bdhx_bin" hooks install --shared
[[ "$(cat "$fixture_root/sym-shared.rc")" == "0" ]] || fail "sym-shared install failed unexpectedly: $(cat "$fixture_root/sym-shared.err")"
[[ ! -e "$outside_dangling" ]] || fail "preservePreexistingHooks followed dangling symlink and created external target"

# 13b. Husky v9 existing symlink in `.beads/hooks/` must NOT overwrite the external symlink target.
sym_husky="$fixture_root/sym-husky-right"
outside_husky="$fixture_root/outside-husky-target"
printf 'SENTINEL-UNTOUCHED\n' >"$outside_husky"
init_isolated_repo "$sym_husky"
init_minimal_beads_workspace "$sym_husky"
mkdir -p "$sym_husky/.husky/_" "$sym_husky/.beads/hooks"
printf '#!/usr/bin/env sh\n# husky v9 helper dirname "$(dirname "$0")"\n' >"$sym_husky/.husky/_/h"
printf '#!/usr/bin/env sh\necho shim\n' >"$sym_husky/.husky/_/commit-msg"
printf '#!/usr/bin/env sh\necho user commit-msg\n' >"$sym_husky/.husky/commit-msg"
chmod 0755 "$sym_husky/.husky/_/h" "$sym_husky/.husky/_/commit-msg" "$sym_husky/.husky/commit-msg"
git -C "$sym_husky" config --local core.hooksPath .husky/_
ln -s "$outside_husky" "$sym_husky/.beads/hooks/commit-msg"
run_capture "$sym_husky" "$fixture_root/sym-husky.out" "$fixture_root/sym-husky.err" "$fixture_root/sym-husky.rc" "$bdhx_bin" hooks install --beads
[[ "$(cat "$fixture_root/sym-husky.rc")" == "0" ]] || fail "sym-husky install failed unexpectedly: $(cat "$fixture_root/sym-husky.err")"
[[ "$(cat "$outside_husky")" == "SENTINEL-UNTOUCHED" ]] || fail "fixHuskyHookLayout followed symlink and overwrote external target"

# 13c. Symlinked mixed hook on `bd hooks uninstall` must refuse rather than clobber external target.
sym_uninst="$fixture_root/sym-uninst-right"
outside_mixed="$fixture_root/outside-mixed-target"
cat >"$outside_mixed" <<'EOF'
#!/usr/bin/env sh
echo user hook logic
# --- BEGIN BEADS INTEGRATION v1.2.1 ---
bd hooks run pre-commit "$@"
# --- END BEADS INTEGRATION ---
EOF
chmod 0755 "$outside_mixed"
mixed_before="$(cat "$outside_mixed")"
init_isolated_repo "$sym_uninst"
ln -s "$outside_mixed" "$sym_uninst/.git/hooks/pre-commit"
run_capture "$sym_uninst" "$fixture_root/sym-uninst.out" "$fixture_root/sym-uninst.err" "$fixture_root/sym-uninst.rc" "$bdhx_bin" hooks uninstall
[[ "$(cat "$fixture_root/sym-uninst.rc")" != "0" ]] || fail "uninstallHooks must refuse symlinked mixed hook rewrite"
grep -Fq "is a symlink to" "$fixture_root/sym-uninst.err" || fail "uninstallHooks symlink refusal missing expected message"
[[ "$(cat "$outside_mixed")" == "$mixed_before" ]] || fail "uninstallHooks modified external symlink target"

printf 'BeadsHX hooks install/uninstall/list differential parity: PASS\n'
