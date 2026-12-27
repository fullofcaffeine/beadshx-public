#!/usr/bin/env bash
# Differential parity suite for `bd prime`, `bd context`, `bd rules`,
# `bd rules audit`, and `bd rules compact` (`beadshx-m10-07`).
# Compares `bd-upstream` against `bdhx` inside disposable, fully isolated git
# repositories (no inherited HOME, XDG_CONFIG_HOME, global or system git config).
# Usage: test-prime-context-rules.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-prime-context-rules.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT BD_JSON_ENVELOPE
unset BD_AGENT_PROFILE BEADS_PRIME_TIMEOUT BEADS_DOLT_SERVER_MODE BEADS_DOLT_SERVER_HOST
unset BEADS_DOLT_SERVER_PORT BEADS_DOLT_PORT BEADS_DOLT_SERVER_DATABASE BEADS_DOLT_DATA_DIR
unset BEADS_DOLT_SHARED_SERVER BEADS_PROXIED_SERVER_ROOT_PATH
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES
unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export NO_COLOR=1
export BD_DISABLE_METRICS=1
export BD_DISABLE_EVENT_FLUSH=1
export BEADS_TELEMETRY_DISABLED=1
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
		printf 'prime-context-rules test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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

# 1. Help pages, bare group usage, invalid flags, and no-workspace exit codes.
nowork_left="$fixture_root/nowork-left"
nowork_right="$fixture_root/nowork-right"
init_isolated_repo "$nowork_left"
init_isolated_repo "$nowork_right"

compare_exact "prime-help" "$nowork_left" "$nowork_right" prime --help
compare_exact "context-help" "$nowork_left" "$nowork_right" context --help
compare_exact "rules-bare" "$nowork_left" "$nowork_right" rules
compare_exact "rules-help" "$nowork_left" "$nowork_right" rules --help
compare_exact "rules-audit-help" "$nowork_left" "$nowork_right" rules audit --help
compare_exact "rules-compact-help" "$nowork_left" "$nowork_right" rules compact --help
compare_exact "rules-bare-bogus-flag" "$nowork_left" "$nowork_right" rules --bogus
compare_exact "rules-audit-bad-threshold" "$nowork_left" "$nowork_right" rules audit --threshold=not-a-float
compare_exact "prime-bad-max-memories" "$nowork_left" "$nowork_right" prime --max-memories=abc

# No-workspace behavior: `prime` silently exits 0 (empty envelope under --hook-json);
# `context` exits 1 (stderr in human mode, JSON {"error":...} on stdout under --json).
compare_exact "prime-no-workspace" "$nowork_left" "$nowork_right" prime
[[ "$(cat "$fixture_root/prime-no-workspace.right.rc")" == "0" ]] || fail "prime without workspace must exit 0"
compare_exact "prime-no-workspace-hook-json" "$nowork_left" "$nowork_right" prime --hook-json
[[ "$(cat "$fixture_root/prime-no-workspace-hook-json.right.rc")" == "0" ]] || fail "prime --hook-json without workspace must exit 0"
compare_exact "context-no-workspace-human" "$nowork_left" "$nowork_right" context
[[ "$(cat "$fixture_root/context-no-workspace-human.right.rc")" == "1" ]] || fail "context without workspace must exit 1"
compare_exact "context-no-workspace-json" "$nowork_left" "$nowork_right" context --json
[[ "$(cat "$fixture_root/context-no-workspace-json.right.rc")" == "1" ]] || fail "context --json without workspace must exit 1"

# 2. Seed one clean initialized Dolt workspace and clone it for symmetric testing.
seed_repo="$fixture_root/seed-repo"
init_isolated_repo "$seed_repo"
printf 'seed\n' >"$seed_repo/README.md"
git -C "$seed_repo" add README.md
git -C "$seed_repo" commit -q -m "init"
(cd "$seed_repo" && "$upstream_bin" init --prefix test --skip-hooks --skip-agents --non-interactive --quiet >/dev/null 2>&1)

clone_seed_pair() {
	local left="$1" right="$2"
	cp -R "$seed_repo" "$left"
	cp -R "$seed_repo" "$right"
}

# 3. `bd prime` parity: default, --stealth, --mcp, --full, --export, --hook-json,
#    --memories-only, --no-memories, custom PRIME.md, global PRIME.md, MCP detection,
#    and AGENTS.md + CLAUDE.md divergence reminder.
prime_left="$fixture_root/prime-left"
prime_right="$fixture_root/prime-right"
clone_seed_pair "$prime_left" "$prime_right"

compare_exact "prime-default" "$prime_left" "$prime_right" prime
compare_exact "prime-stealth" "$prime_left" "$prime_right" prime --stealth
compare_exact "prime-mcp" "$prime_left" "$prime_right" prime --mcp
compare_exact "prime-full" "$prime_left" "$prime_right" prime --full
compare_exact "prime-export" "$prime_left" "$prime_right" prime --export
compare_exact "prime-hook-json" "$prime_left" "$prime_right" prime --hook-json
compare_exact "prime-memories-only" "$prime_left" "$prime_right" prime --memories-only
compare_exact "prime-no-memories" "$prime_left" "$prime_right" prime --no-memories

# Agent profile override via env
BD_AGENT_PROFILE=team-maintainer compare_exact "prime-team-maintainer" "$prime_left" "$prime_right" prime

# Custom local .beads/PRIME.md override and --export bypass
for d in "$prime_left" "$prime_right"; do
	printf '# Custom Project Prime\nFollow repository checks.\n' >"$d/.beads/PRIME.md"
done
compare_exact "prime-custom-local" "$prime_left" "$prime_right" prime
compare_exact "prime-custom-hook-json" "$prime_left" "$prime_right" prime --hook-json
compare_exact "prime-custom-export-bypass" "$prime_left" "$prime_right" prime --export
compare_exact "prime-custom-memories-only-wins" "$prime_left" "$prime_right" prime --memories-only
rm -f "$prime_left/.beads/PRIME.md" "$prime_right/.beads/PRIME.md"

# Global PRIME.md fallback
if [[ "$(uname -s)" == "Darwin" ]]; then
	global_prime_dir="$HOME/Library/Application Support/beads"
else
	global_prime_dir="$XDG_CONFIG_HOME/beads"
fi
mkdir -p "$global_prime_dir"
printf '# Global Prime Template\n' >"$global_prime_dir/PRIME.md"
compare_exact "prime-custom-global" "$prime_left" "$prime_right" prime
rm -f "$global_prime_dir/PRIME.md"

# MCP auto-detection via $HOME/.claude/settings.json
mkdir -p "$HOME/.claude"
printf '{"mcpServers":{"beads":{"command":"bd"}}}\n' >"$HOME/.claude/settings.json"
compare_exact "prime-mcp-autodetect" "$prime_left" "$prime_right" prime
compare_exact "prime-mcp-override-full" "$prime_left" "$prime_right" prime --full
rm -f "$HOME/.claude/settings.json"

# AGENTS.md + CLAUDE.md divergence reminder: independent regulars trigger note;
# symlink suppresses note; hardlink suppresses note.
for d in "$prime_left" "$prime_right"; do
	printf '# Agents\n<!-- BEGIN BEADS INTEGRATION -->\n' >"$d/AGENTS.md"
	printf '# Claude\n<!-- BEGIN BEADS INTEGRATION -->\n' >"$d/CLAUDE.md"
done
compare_exact "prime-divergence-independent" "$prime_left" "$prime_right" prime
grep -Fq "independent files (not symlinked and not sharing an inode)" "$fixture_root/prime-divergence-independent.right.out" ||
	fail "expected divergence note for independent AGENTS.md and CLAUDE.md"

for d in "$prime_left" "$prime_right"; do
	rm -f "$d/CLAUDE.md"
	ln -s AGENTS.md "$d/CLAUDE.md"
done
compare_exact "prime-divergence-symlink" "$prime_left" "$prime_right" prime
if grep -Fq "independent files (not symlinked" "$fixture_root/prime-divergence-symlink.right.out"; then
	fail "symlink CLAUDE.md must suppress divergence note"
fi

for d in "$prime_left" "$prime_right"; do
	rm -f "$d/CLAUDE.md"
	ln "$d/AGENTS.md" "$d/CLAUDE.md"
done
compare_exact "prime-divergence-hardlink" "$prime_left" "$prime_right" prime
if grep -Fq "independent files (not symlinked" "$fixture_root/prime-divergence-hardlink.right.out"; then
	fail "hardlinked CLAUDE.md must suppress divergence note"
fi

# 4. `bd context` parity: human, --json, BD_JSON_ENVELOPE=1, role, sync.remote.
ctx_left="$fixture_root/ctx-left"
ctx_right="$fixture_root/ctx-right"
clone_seed_pair "$ctx_left" "$ctx_right"

for d in "$ctx_left" "$ctx_right"; do
	git -C "$d" config --local beads.role maintainer
	printf 'sync:\n  remote: https://example.invalid/beads-remote\n' >>"$d/.beads/config.yaml"
done
compare_normalized "context-human" "$ctx_left" "$ctx_right" context
compare_normalized "context-json" "$ctx_left" "$ctx_right" context --json
BD_JSON_ENVELOPE=1 compare_normalized "context-json-envelope" "$ctx_left" "$ctx_right" context --json

# 5. `bd rules audit` & `bd rules compact` parity: missing dir, contradictions +
#    merge candidates, readonly refusal, --dry-run, and live merge (0600 perms & source deletion).
rules_left="$fixture_root/rules-left"
rules_right="$fixture_root/rules-right"
clone_seed_pair "$rules_left" "$rules_right"

compare_exact "rules-audit-missing-dir-human" "$rules_left" "$rules_right" rules audit
compare_exact "rules-audit-missing-dir-json" "$rules_left" "$rules_right" rules audit --json

populate_rules() {
	local dir="$1"
	mkdir -p "$dir/.claude/rules"
	cat >"$dir/.claude/rules/dolt-backup-port.md" <<'EOF'
# Dolt Backup Port
**Do:** Always verify dolt server port timeout backup recovery
- Inspect dolt server port timeout config
**Don't:** Never leave stale dolt lock files behind
EOF
	cat >"$dir/.claude/rules/dolt-backup-timeout.md" <<'EOF'
# Dolt Backup Timeout
**Do:** Always verify dolt server port timeout backup cleanup
- Check dolt server port timeout status
**Don't:** Never ignore dolt backup timeout errors
EOF
	cat >"$dir/.claude/rules/tests-run.md" <<'EOF'
# Run Unit Tests
**Do:** Run unit coverage suite before commit merge
EOF
	cat >"$dir/.claude/rules/tests-skip.md" <<'EOF'
# Skip Unit Tests
**Don't:** Never skip unit coverage suite before commit merge
EOF
}

populate_rules "$rules_left"
populate_rules "$rules_right"

compare_exact "rules-audit-human" "$rules_left" "$rules_right" rules audit
compare_exact "rules-audit-json" "$rules_left" "$rules_right" rules audit --json
BD_JSON_ENVELOPE=1 compare_exact "rules-audit-json-envelope" "$rules_left" "$rules_right" rules audit --json
compare_exact "rules-audit-threshold" "$rules_left" "$rules_right" rules audit --threshold 0.9

# `rules compact` validation, --readonly refusal, --dry-run preview, and live merge
compare_exact "rules-compact-missing-mode" "$rules_left" "$rules_right" rules compact
compare_exact "rules-compact-readonly" "$rules_left" "$rules_right" --readonly rules compact --auto
compare_exact "rules-compact-group-too-few" "$rules_left" "$rules_right" rules compact --group dolt-backup-port
compare_exact "rules-compact-group-dry-run" "$rules_left" "$rules_right" rules compact --group dolt-backup-port,dolt-backup-timeout --dry-run
compare_exact "rules-compact-group-json" "$rules_left" "$rules_right" rules compact --group dolt-backup-port,dolt-backup-timeout --json
compare_exact "rules-compact-auto-dry-run" "$rules_left" "$rules_right" rules compact --auto --dry-run
compare_exact "rules-compact-auto-dry-run-json" "$rules_left" "$rules_right" rules compact --auto --dry-run --json

# Live `--group` merge: verify merged file content, 0600 permissions, and source removal.
compare_exact "rules-compact-group-live" "$rules_left" "$rules_right" rules compact --group dolt-backup-port,dolt-backup-timeout
if [[ -f "$rules_right/.claude/rules/dolt-backup-port.md" || -f "$rules_right/.claude/rules/dolt-backup-timeout.md" ]]; then
	fail "live rules compact --group must remove source files"
fi
left_merged_list="$(ls -1 "$rules_left/.claude/rules" | LC_ALL=C sort)"
right_merged_list="$(ls -1 "$rules_right/.claude/rules" | LC_ALL=C sort)"
[[ "$left_merged_list" == "$right_merged_list" ]] || fail "rules directory listing mismatch after live merge"
for f in "$rules_right/.claude/rules"/*.md; do
	base="$(basename "$f")"
	diff -u "$rules_left/.claude/rules/$base" "$f" || fail "merged rule content mismatch for $base"
	if [[ "$base" != "tests-run.md" && "$base" != "tests-skip.md" ]]; then
		perm="$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$f")"
		[[ "$perm" == "0o600" ]] || fail "merged rule $base expected mode 0o600, got $perm"
	fi
done

# 6. Bare `bd rules` group command skips pre-run/post-run (parity with `bd-upstream` under BD_BACKEND / BD_DEBUG).
BD_BACKEND=bogus compare_exact "rules-bare-blocked-env" "$rules_left" "$rules_right" rules
BD_DEBUG=1 compare_normalized "rules-bare-debug-env" "$rules_left" "$rules_right" rules

# 7. Security regressions: path traversal refusal, symlinked rule file/dir refusal, and symlinked PRIME.md refusal.
printf '# Outside Secret\nTOP_SECRET_MARKER_DO_NOT_LEAK\n' >"$fixture_root/outside-secret.md"
for extra_args in "--dry-run" "--json"; do
	run_capture "$rules_right" "$fixture_root/sec-trav.out" "$fixture_root/sec-trav.err" "$fixture_root/sec-trav.rc" \
		"$bdhx_bin" rules compact --group "../../outside-secret.md,tests-run.md" "$extra_args"
	[[ "$(<"$fixture_root/sec-trav.rc")" -ne 0 ]] || fail "rules compact traversal ($extra_args) must fail closed"
	if grep -Fq "TOP_SECRET_MARKER_DO_NOT_LEAK" "$fixture_root/sec-trav.out" "$fixture_root/sec-trav.err"; then
		fail "rules compact traversal ($extra_args) leaked outside file content"
	fi
done

ln -s "$fixture_root/outside-secret.md" "$rules_right/.claude/rules/evil-link.md"
run_capture "$rules_right" "$fixture_root/sec-sym-file.out" "$fixture_root/sec-sym-file.err" "$fixture_root/sec-sym-file.rc" \
	"$bdhx_bin" rules audit --json
[[ "$(<"$fixture_root/sec-sym-file.rc")" -eq 0 ]] || fail "rules audit with symlinked rule entry must skip safely"
if grep -Fq "TOP_SECRET_MARKER_DO_NOT_LEAK" "$fixture_root/sec-sym-file.out"; then
	fail "rules audit leaked symlink target content"
fi
grep -Fq "Warning: skipping evil-link.md" "$fixture_root/sec-sym-file.err" || fail "rules audit must warn when skipping symlinked rule"
rm -f "$rules_right/.claude/rules/evil-link.md"

ln -s "$fixture_root" "$fixture_root/link-rules-dir"
run_capture "$rules_right" "$fixture_root/sec-sym-dir.out" "$fixture_root/sec-sym-dir.err" "$fixture_root/sec-sym-dir.rc" \
	"$bdhx_bin" rules audit --path "$fixture_root/link-rules-dir"
[[ "$(<"$fixture_root/sec-sym-dir.rc")" -ne 0 ]] || fail "rules audit must refuse symlinked --path directory"

ln -s "$fixture_root/outside-secret.md" "$prime_right/.beads/PRIME.md"
for prime_flag in "" "--hook-json"; do
	if [[ -n "$prime_flag" ]]; then
		run_capture "$prime_right" "$fixture_root/sec-prime.out" "$fixture_root/sec-prime.err" "$fixture_root/sec-prime.rc" "$bdhx_bin" prime "$prime_flag"
	else
		run_capture "$prime_right" "$fixture_root/sec-prime.out" "$fixture_root/sec-prime.err" "$fixture_root/sec-prime.rc" "$bdhx_bin" prime
	fi
	[[ "$(<"$fixture_root/sec-prime.rc")" -eq 0 ]] || fail "prime with symlinked PRIME.md must fall back cleanly"
	if grep -Fq "TOP_SECRET_MARKER_DO_NOT_LEAK" "$fixture_root/sec-prime.out"; then
		fail "prime leaked symlinked .beads/PRIME.md target"
	fi
done
rm -f "$prime_right/.beads/PRIME.md"

# 8. Data-loss regression: `rules compact` (--group and --auto) must keep merged output when outName collides with a source file.
for mode in group auto; do
	cdir="$fixture_root/collision-$mode"
	cp -a "$rules_right" "$cdir"
	rm -rf "$cdir/.claude/rules"
	mkdir -p "$cdir/.claude/rules"
	cat >"$cdir/.claude/rules/agent.md" <<'EOF'
# Agent Workflow
**Do:** Always keep agent state agent synced agent before agent handoff
- Verify agent handoff checklist
EOF
	cat >"$cdir/.claude/rules/agent-loop.md" <<'EOF'
# Agent Loop
**Do:** Always keep agent state agent synced agent before agent check
- Verify agent loop checklist
EOF
	if [[ "$mode" == "group" ]]; then
		run_capture "$cdir" "$fixture_root/col-$mode.out" "$fixture_root/col-$mode.err" "$fixture_root/col-$mode.rc" \
			"$bdhx_bin" rules compact --group agent.md,agent-loop.md
	else
		run_capture "$cdir" "$fixture_root/col-$mode.out" "$fixture_root/col-$mode.err" "$fixture_root/col-$mode.rc" \
			"$bdhx_bin" rules compact --auto
	fi
	[[ "$(<"$fixture_root/col-$mode.rc")" -eq 0 ]] || fail "rules compact ($mode) collision run failed: $(<"$fixture_root/col-$mode.err")"
	[[ -f "$cdir/.claude/rules/agent.md" ]] || fail "rules compact ($mode) deleted colliding merged output agent.md"
	[[ ! -f "$cdir/.claude/rules/agent-loop.md" ]] || fail "rules compact ($mode) failed to delete non-colliding source agent-loop.md"
	grep -Fq "handoff" "$cdir/.claude/rules/agent.md" && grep -Fq "loop" "$cdir/.claude/rules/agent.md" ||
		fail "rules compact ($mode) colliding agent.md missing merged content"
	perm="$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$cdir/.claude/rules/agent.md")"
	[[ "$perm" == "0o600" ]] || fail "rules compact ($mode) colliding agent.md expected mode 0o600, got $perm"
done

printf 'PASS: test-prime-context-rules.sh\n'
