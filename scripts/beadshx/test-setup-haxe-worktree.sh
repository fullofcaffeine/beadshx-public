#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
setup_script="$repository_root/scripts/beadshx/setup-haxe.sh"

test_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-setup-haxe-worktree.XXXXXX")"
trap 'rm -rf -- "$test_root"' EXIT

# 1. Create a disposable upstream haxe.go repo with two commits and add a linked git worktree.
upstream_compiler="$test_root/haxe.go"
mkdir -p "$upstream_compiler"
git -C "$upstream_compiler" init --quiet -b master
git -C "$upstream_compiler" config user.email setup-test@example.invalid
git -C "$upstream_compiler" config user.name 'Setup Haxe test'
printf 'v1\n' >"$upstream_compiler/README.md"
git -C "$upstream_compiler" add -- README.md
git -C "$upstream_compiler" commit --quiet -m 'commit one'
first_commit="$(git -C "$upstream_compiler" rev-parse HEAD)"

printf 'v2\n' >"$upstream_compiler/README.md"
git -C "$upstream_compiler" add -- README.md
git -C "$upstream_compiler" commit --quiet -m 'commit two'
locked_commit="$(git -C "$upstream_compiler" rev-parse HEAD)"

# 2. Build a disposable beadshx checkout whose .toolchains/haxe.go is a linked git worktree
#    (its .git is a regular file, not a directory), starting at first_commit.
fixture="$test_root/beadshx"
mkdir -p \
	"$fixture/scripts/beadshx" \
	"$fixture/upstream/locks" \
	"$fixture/engdocs/beadshx/program" \
	"$fixture/haxe_libraries" \
	"$fixture/node_modules" \
	"$fixture/.toolchains" \
	"$test_root/stub-bin"

cp "$setup_script" "$fixture/scripts/beadshx/setup-haxe.sh"
chmod +x "$fixture/scripts/beadshx/setup-haxe.sh"
printf '{"name":"fixture"}\n' >"$fixture/package-lock.json"
jq -n --arg commit "$locked_commit" \
	'{project:"haxe.go", remote:"origin", requiredCommit:$commit, requiredHaxe:"4.3.7"}' \
	>"$fixture/upstream/locks/haxe-go.json"
jq -n '{common:{haxeFormatter:"1.18.0"}}' \
	>"$fixture/engdocs/beadshx/program/toolchain-locks.json"

git -C "$upstream_compiler" worktree add --quiet --detach \
	"$fixture/.toolchains/haxe.go" "$first_commit"

if [[ ! -f "$fixture/.toolchains/haxe.go/.git" ]]; then
	printf 'expected linked worktree .git to be a regular file\n' >&2
	exit 1
fi

# 3. Stub npm and npx so we exercise setup-haxe.sh's real git worktree logic offline.
cat >"$test_root/stub-bin/npm" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat >"$test_root/stub-bin/npx" <<'STUB'
#!/usr/bin/env bash
case "$*" in
	'haxe --version') printf '4.3.7\n' ;;
	'lix run formatter --help') printf 'Haxe Formatter 1.18.0\n' ;;
	*) exit 0 ;;
esac
STUB
chmod +x "$test_root/stub-bin/npm" "$test_root/stub-bin/npx"

# 4. Run setup-haxe.sh: it must reuse the linked git worktree and advance HEAD to locked_commit.
PATH="$test_root/stub-bin:$PATH" "$fixture/scripts/beadshx/setup-haxe.sh"

resolved="$(git -C "$fixture/.toolchains/haxe.go" rev-parse HEAD)"
if [[ "$resolved" != "$locked_commit" ]]; then
	printf 'expected linked worktree HEAD %s, got %s\n' "$locked_commit" "$resolved" >&2
	exit 1
fi
if [[ ! -f "$fixture/.toolchains/haxe.go/.git" ]]; then
	printf 'setup-haxe.sh replaced the linked worktree .git file\n' >&2
	exit 1
fi

# 5. Dirty linked worktree must still fail closed and preserve user edits.
printf 'dirty\n' >"$fixture/.toolchains/haxe.go/untracked.txt"
if PATH="$test_root/stub-bin:$PATH" "$fixture/scripts/beadshx/setup-haxe.sh" >/dev/null 2>&1; then
	printf 'setup-haxe.sh did not reject a dirty linked worktree\n' >&2
	exit 1
fi
if [[ ! -f "$fixture/.toolchains/haxe.go/untracked.txt" ]]; then
	printf 'setup-haxe.sh removed untracked file in dirty linked worktree\n' >&2
	exit 1
fi

printf 'setup-haxe linked-worktree tests: PASS\n'
