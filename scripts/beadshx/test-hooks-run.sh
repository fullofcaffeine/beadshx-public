#!/usr/bin/env bash
# Differential parity suite for `bd hooks` and `bd hooks run` (`beadshx-m11-03` Slice 1).
# Compares `bd-upstream` against `bdhx` inside disposable, fully isolated git
# repositories (no inherited HOME, XDG_CONFIG_HOME, global or system git config).
# Usage: test-hooks-run.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-hooks-run.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT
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
		printf 'hooks-run test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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

# 1. Exact help, usage, and error parity (no .beads directory, proving zero DB open).
plain_left="$fixture_root/plain-left"
plain_right="$fixture_root/plain-right"
init_isolated_repo "$plain_left"
init_isolated_repo "$plain_right"

compare_exact "hooks-help" "$plain_left" "$plain_right" hooks --help
compare_exact "hooks-bare" "$plain_left" "$plain_right" hooks
compare_exact "hooks-unknown-subcmd" "$plain_left" "$plain_right" hooks unknown-subcmd
compare_exact "hooks-unknown-flag" "$plain_left" "$plain_right" hooks --bogus-flag
compare_exact "hooks-run-help" "$plain_left" "$plain_right" hooks run --help
compare_exact "hooks-run-missing-arg" "$plain_left" "$plain_right" hooks run
compare_exact "hooks-run-missing-arg-json" "$plain_left" "$plain_right" hooks run --json
compare_exact "hooks-run-bogus" "$plain_left" "$plain_right" hooks run bogus
compare_exact "hooks-run-bogus-json" "$plain_left" "$plain_right" hooks run bogus --json
compare_exact "hooks-run-unknown-flag" "$plain_left" "$plain_right" hooks run --bogus-flag

# 2. All 5 hooks with NO .old hook in a repository with NO .beads directory.
compare_exact "no-old-pre-commit" "$plain_left" "$plain_right" hooks run pre-commit
compare_exact "no-old-post-merge" "$plain_left" "$plain_right" hooks run post-merge
compare_exact "no-old-pre-push" "$plain_left" "$plain_right" hooks run pre-push origin https://example.invalid/repo.git
compare_exact "no-old-post-checkout" "$plain_left" "$plain_right" hooks run post-checkout 0000000 1111111 1
compare_exact "no-old-prepare-commit-msg" "$plain_left" "$plain_right" hooks run prepare-commit-msg

# 3. Executable .old hooks returning 0: verify arg passthrough and BD_GIT_HOOK=1.
install_echo_old_hook() {
	local repo="$1" hook="$2" exit_code="$3"
	local target="$repo/.git/hooks/$hook.old"
	cat >"$target" <<EOF
#!/bin/sh
printf 'hook=%s bd_git_hook=%s argc=%s args=%s\n' "$hook" "\${BD_GIT_HOOK:-}" "\$#" "\$*"
exit $exit_code
EOF
	chmod 0755 "$target"
}

for hook in pre-commit post-merge pre-push post-checkout; do
	install_echo_old_hook "$plain_left" "$hook" 0
	install_echo_old_hook "$plain_right" "$hook" 0
done

compare_exact "old-ok-pre-commit" "$plain_left" "$plain_right" hooks run pre-commit
grep -Fq 'bd_git_hook=1' "$fixture_root/old-ok-pre-commit.right.out" || fail "pre-commit.old did not observe BD_GIT_HOOK=1"

compare_exact "old-ok-post-merge" "$plain_left" "$plain_right" hooks run post-merge
grep -Fq 'bd_git_hook=1' "$fixture_root/old-ok-post-merge.right.out" || fail "post-merge.old did not observe BD_GIT_HOOK=1"

compare_exact "old-ok-pre-push" "$plain_left" "$plain_right" hooks run pre-push origin https://example.invalid/repo.git
grep -Fq 'args=origin https://example.invalid/repo.git' "$fixture_root/old-ok-pre-push.right.out" || fail "pre-push.old missing forwarded args"

compare_exact "old-ok-pre-push-dashdash" "$plain_left" "$plain_right" hooks run pre-push -- --flag-arg value2
grep -Fq 'args=--flag-arg value2' "$fixture_root/old-ok-pre-push-dashdash.right.out" || fail "pre-push.old missing -- forwarded args"

compare_exact "old-ok-post-checkout" "$plain_left" "$plain_right" hooks run post-checkout aaa111 bbb222 1
grep -Fq 'args=aaa111 bbb222 1' "$fixture_root/old-ok-post-checkout.right.out" || fail "post-checkout.old missing forwarded args"

# 4. Executable .old hooks returning non-zero: exact exit code propagation.
install_echo_old_hook "$plain_left" pre-commit 7
install_echo_old_hook "$plain_right" pre-commit 7
compare_exact "old-fail-pre-commit" "$plain_left" "$plain_right" hooks run pre-commit
[[ "$(cat "$fixture_root/old-fail-pre-commit.right.rc")" == "7" ]] || fail "pre-commit did not propagate exit code 7"

install_echo_old_hook "$plain_left" post-merge 9
install_echo_old_hook "$plain_right" post-merge 9
compare_exact "old-fail-post-merge" "$plain_left" "$plain_right" hooks run post-merge
[[ "$(cat "$fixture_root/old-fail-post-merge.right.rc")" == "9" ]] || fail "post-merge did not propagate exit code 9"

install_echo_old_hook "$plain_left" pre-push 42
install_echo_old_hook "$plain_right" pre-push 42
compare_exact "old-fail-pre-push" "$plain_left" "$plain_right" hooks run pre-push origin https://example.invalid/repo.git
[[ "$(cat "$fixture_root/old-fail-pre-push.right.rc")" == "42" ]] || fail "pre-push did not propagate exit code 42"

install_echo_old_hook "$plain_left" post-checkout 13
install_echo_old_hook "$plain_right" post-checkout 13
compare_exact "old-fail-post-checkout" "$plain_left" "$plain_right" hooks run post-checkout aaa bbb 1
[[ "$(cat "$fixture_root/old-fail-post-checkout.right.rc")" == "13" ]] || fail "post-checkout did not propagate exit code 13"

# 5. Non-executable .old hook is skipped cleanly (exit 0, no output).
chmod 0644 "$plain_left/.git/hooks/pre-commit.old" "$plain_right/.git/hooks/pre-commit.old"
compare_exact "old-nonexec-skipped" "$plain_left" "$plain_right" hooks run pre-commit
[[ ! -s "$fixture_root/old-nonexec-skipped.right.out" ]] || fail "non-executable pre-commit.old should not have executed"

# 6. .old hook containing `# bd-shim ` is skipped (no recursion!).
for repo in "$plain_left" "$plain_right"; do
	cat >"$repo/.git/hooks/pre-push.old" <<'EOF'
#!/bin/sh
# bd-shim v1
echo "RECURSED" >&2
exit 99
EOF
	chmod 0755 "$repo/.git/hooks/pre-push.old"
done
compare_exact "old-bd-shim-skipped" "$plain_left" "$plain_right" hooks run pre-push origin https://example.invalid/repo.git
[[ "$(cat "$fixture_root/old-bd-shim-skipped.right.rc")" == "0" ]] || fail "bd-shim .old hook must be skipped"
[[ ! -s "$fixture_root/old-bd-shim-skipped.right.err" ]] || fail "bd-shim .old hook should not have run"

# 7. prepare-commit-msg: Executed-By trailer, merge skip, duplicate skip, unset BD_ACTOR skip.
msg_left="$fixture_root/msg-left.txt"
msg_right="$fixture_root/msg-right.txt"

# 7a. Appends Executed-By: <BD_ACTOR> and trims trailing whitespace.
printf 'feat: add hooks run   \t\n\n' >"$msg_left"
printf 'feat: add hooks run   \t\n\n' >"$msg_right"
(cd "$plain_left" && BD_ACTOR=agent-worker "$upstream_bin" hooks run prepare-commit-msg "$msg_left" message)
(cd "$plain_right" && BD_ACTOR=agent-worker "$bdhx_bin" hooks run prepare-commit-msg "$msg_right" message)
diff -u "$msg_left" "$msg_right" || fail "prepare-commit-msg trailer append mismatch"
grep -Fq 'Executed-By: agent-worker' "$msg_right" || fail "prepare-commit-msg missing Executed-By trailer"

# 7b. Idempotent when Executed-By: already present.
(cd "$plain_left" && BD_ACTOR=second-agent "$upstream_bin" hooks run prepare-commit-msg "$msg_left" commit HEAD)
(cd "$plain_right" && BD_ACTOR=second-agent "$bdhx_bin" hooks run prepare-commit-msg "$msg_right" commit HEAD)
diff -u "$msg_left" "$msg_right" || fail "prepare-commit-msg duplicate guard mismatch"
[[ "$(grep -c '^Executed-By:' "$msg_right")" == "1" ]] || fail "prepare-commit-msg duplicated Executed-By trailer"

# 7c. Skips when source == merge.
printf 'Merge branch feature into main\n' >"$msg_left"
printf 'Merge branch feature into main\n' >"$msg_right"
(cd "$plain_left" && BD_ACTOR=agent-worker "$upstream_bin" hooks run prepare-commit-msg "$msg_left" merge)
(cd "$plain_right" && BD_ACTOR=agent-worker "$bdhx_bin" hooks run prepare-commit-msg "$msg_right" merge)
diff -u "$msg_left" "$msg_right" || fail "prepare-commit-msg merge skip mismatch"
if grep -Fq 'Executed-By:' "$msg_right"; then
	fail "prepare-commit-msg should skip merge commits"
fi

# 7d. Skips when BD_ACTOR is unset.
printf 'chore: manual commit\n' >"$msg_left"
printf 'chore: manual commit\n' >"$msg_right"
(cd "$plain_left" && env -u BD_ACTOR "$upstream_bin" hooks run prepare-commit-msg "$msg_left" message)
(cd "$plain_right" && env -u BD_ACTOR "$bdhx_bin" hooks run prepare-commit-msg "$msg_right" message)
diff -u "$msg_left" "$msg_right" || fail "prepare-commit-msg unset BD_ACTOR mismatch"
if grep -Fq 'Executed-By:' "$msg_right"; then
	fail "prepare-commit-msg should skip when BD_ACTOR is unset"
fi

# 7e. prepare-commit-msg.old chaining: runs before trailer append and aborts on non-zero exit.
cat >"$plain_left/.git/hooks/prepare-commit-msg.old" <<'EOF'
#!/bin/sh
printf 'chained-prep-ok\n' >>"$1"
exit 0
EOF
cp "$plain_left/.git/hooks/prepare-commit-msg.old" "$plain_right/.git/hooks/prepare-commit-msg.old"
chmod 0755 "$plain_left/.git/hooks/prepare-commit-msg.old" "$plain_right/.git/hooks/prepare-commit-msg.old"
printf 'feat: chained ok\n' >"$msg_left"
printf 'feat: chained ok\n' >"$msg_right"
(cd "$plain_left" && BD_ACTOR=chain-actor "$upstream_bin" hooks run prepare-commit-msg "$msg_left" message)
(cd "$plain_right" && BD_ACTOR=chain-actor "$bdhx_bin" hooks run prepare-commit-msg "$msg_right" message)
diff -u "$msg_left" "$msg_right" || fail "prepare-commit-msg.old chained ok mismatch"
grep -Fq 'chained-prep-ok' "$msg_right" || fail "prepare-commit-msg.old did not run"
grep -Fq 'Executed-By: chain-actor' "$msg_right" || fail "prepare-commit-msg trailer missing after chained ok"

cat >"$plain_left/.git/hooks/prepare-commit-msg.old" <<'EOF'
#!/bin/sh
exit 9
EOF
cp "$plain_left/.git/hooks/prepare-commit-msg.old" "$plain_right/.git/hooks/prepare-commit-msg.old"
chmod 0755 "$plain_left/.git/hooks/prepare-commit-msg.old" "$plain_right/.git/hooks/prepare-commit-msg.old"
printf 'feat: chained abort\n' >"$msg_left"
printf 'feat: chained abort\n' >"$msg_right"
lrc=0 rrc=0
(cd "$plain_left" && BD_ACTOR=chain-actor "$upstream_bin" hooks run prepare-commit-msg "$msg_left" message) || lrc=$?
(cd "$plain_right" && BD_ACTOR=chain-actor "$bdhx_bin" hooks run prepare-commit-msg "$msg_right" message) || rrc=$?
[[ "$lrc" == "9" && "$rrc" == "9" ]] || fail "prepare-commit-msg.old abort exit mismatch: upstream=$lrc bdhx=$rrc"
diff -u "$msg_left" "$msg_right" || fail "prepare-commit-msg.old abort file mismatch"
if grep -Fq 'Executed-By:' "$msg_right"; then
	fail "prepare-commit-msg appended trailer despite chained hook abort"
fi
rm -f "$plain_left/.git/hooks/prepare-commit-msg.old" "$plain_right/.git/hooks/prepare-commit-msg.old"

# 8. Custom relative core.hooksPath (resolved relative to repo root even from a nested subdir).
custom_left="$fixture_root/custom-left"
custom_right="$fixture_root/custom-right"
init_isolated_repo "$custom_left"
init_isolated_repo "$custom_right"
for repo in "$custom_left" "$custom_right"; do
	mkdir -p "$repo/.custom-hooks" "$repo/nested/sub"
	git -C "$repo" config --local core.hooksPath .custom-hooks
	cat >"$repo/.custom-hooks/pre-push.old" <<'EOF'
#!/bin/sh
printf 'custom-hooks-path bd_git_hook=%s args=%s\n' "${BD_GIT_HOOK:-}" "$*"
exit 5
EOF
	chmod 0755 "$repo/.custom-hooks/pre-push.old"
done
compare_exact "custom-hooks-path-nested" "$custom_left/nested/sub" "$custom_right/nested/sub" hooks run pre-push origin https://example.invalid/custom.git
[[ "$(cat "$fixture_root/custom-hooks-path-nested.right.rc")" == "5" ]] || fail "custom core.hooksPath did not run pre-push.old"
grep -Fq 'custom-hooks-path bd_git_hook=1 args=origin https://example.invalid/custom.git' "$fixture_root/custom-hooks-path-nested.right.out" \
	|| fail "custom core.hooksPath output mismatch"

# 9. Zero-DB-open check: repo with a .beads directory + .beads-toolchain pin and sentinel DB runs hooks cleanly without touching Dolt.
pinned_left="$fixture_root/pinned-left"
pinned_right="$fixture_root/pinned-right"
init_isolated_repo "$pinned_left"
init_isolated_repo "$pinned_right"
for repo in "$pinned_left" "$pinned_right"; do
	mkdir -p "$repo/.beads/embeddeddolt/beads/.dolt"
	chmod 0700 "$repo/.beads"
	printf '{"database":"beads","backend":"dolt","dolt_mode":"embedded"}\n' >"$repo/.beads/metadata.json"
	printf 'sentinel-unopened-dolt\n' >"$repo/.beads/embeddeddolt/beads/.dolt/repo_state.json"
	cat >"$repo/.beads-toolchain" <<'PIN'
format=1
client=stock-1.1.2-fixture
schema=53
PIN
done
before_hash="$(shasum -a 256 "$pinned_right/.beads/embeddeddolt/beads/.dolt/repo_state.json" | awk '{print $1}')"
compare_exact "pinned-no-db-open" "$pinned_left" "$pinned_right" hooks run pre-commit
[[ "$(cat "$fixture_root/pinned-no-db-open.right.rc")" == "0" ]] || fail "hooks run opened DB or failed under .beads-toolchain pin"
after_hash="$(shasum -a 256 "$pinned_right/.beads/embeddeddolt/beads/.dolt/repo_state.json" | awk '{print $1}')"
[[ "$before_hash" == "$after_hash" ]] || fail "hooks run modified embedded Dolt state"

# 10. -C <target> isolation under export.auto=true: running from caller repo with -C <target>
#     must export <target>/.beads/issues.jsonl and must NEVER create or mutate caller's issues.jsonl.
dash_c_seed="$fixture_root/dash-c-seed"
dash_c_caller_left="$fixture_root/dash-c-caller-left"
dash_c_caller_right="$fixture_root/dash-c-caller-right"
dash_c_target_left="$fixture_root/dash-c-target-left"
dash_c_target_right="$fixture_root/dash-c-target-right"
init_isolated_repo "$dash_c_seed"
(cd "$dash_c_seed" && "$upstream_bin" init --prefix dc --non-interactive --skip-agents --skip-hooks --quiet >/dev/null)
(cd "$dash_c_seed" && "$upstream_bin" create "Dash C target issue" --id dc-1 --type task --priority 2 >/dev/null)
printf 'export:\n  auto: true\n  git-add: false\nno-git-ops: true\n' >>"$dash_c_seed/.beads/config.yaml"
printf 'staged-marker\n' >"$dash_c_seed/.beads/staged.txt"
git -C "$dash_c_seed" add -f .beads/staged.txt
cp -a "$dash_c_seed" "$dash_c_caller_left"
cp -a "$dash_c_seed" "$dash_c_caller_right"
cp -a "$dash_c_seed" "$dash_c_target_left"
cp -a "$dash_c_seed" "$dash_c_target_right"
(cd "$dash_c_target_left" && "$upstream_bin" create "Target only" --id dc-2 --type task --priority 1 >/dev/null)
(cd "$dash_c_target_right" && "$upstream_bin" create "Target only" --id dc-2 --type task --priority 1 >/dev/null)
rm -f "$dash_c_caller_left/.beads/issues.jsonl" "$dash_c_caller_right/.beads/issues.jsonl" \
	"$dash_c_target_left/.beads/issues.jsonl" "$dash_c_target_right/.beads/issues.jsonl"

lrc=0 rrc=0
(cd "$dash_c_caller_left" && "$upstream_bin" -C "$dash_c_target_left" hooks run pre-commit >/dev/null 2>"$fixture_root/dash-c.left.err") || lrc=$?
(cd "$dash_c_caller_right" && "$bdhx_bin" -C "$dash_c_target_right" hooks run pre-commit >/dev/null 2>"$fixture_root/dash-c.right.err") || rrc=$?
[[ "$lrc" == "0" && "$rrc" == "0" ]] || fail "-C pre-commit export.auto exit mismatch: upstream=$lrc bdhx=$rrc"
[[ -f "$dash_c_target_right/.beads/issues.jsonl" ]] || fail "-C pre-commit did not export target .beads/issues.jsonl"
grep -Fq '"id":"dc-2"' "$dash_c_target_right/.beads/issues.jsonl" || fail "-C pre-commit exported wrong workspace into target"
if [[ -e "$dash_c_caller_right/.beads/issues.jsonl" ]]; then
	fail "-C pre-commit mutated caller CWD .beads/issues.jsonl"
fi

printf 'BeadsHX hooks/hooks-run differential parity: PASS\n'
