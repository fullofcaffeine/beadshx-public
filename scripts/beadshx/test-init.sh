#!/usr/bin/env bash
# Integration and cross-binary interoperability suite for `bd init` and
# `bd bootstrap` (`beadshx-m11-01` Slice 1: embedded Dolt v65 bootstrap):
# verifies `--help`, flag/tombstone validation, fresh `bdhx init`, full
# `bdhx init` -> `bd-upstream` create/list/show interoperability, Git-free
# `BEADS_DIR`, `--stealth` + leaked `.gitignore` cleanup, `--init-if-missing`
# (match, mismatch, and unreadable dir), `--reinit-local` ADR-0002 exit 12 /
# no-echo / `--destroy-token`, `--from-jsonl`, partial `.beads/`, and
# `bd bootstrap --dry-run --json` + local `init`/`jsonl-import` execution.
# Usage: test-init.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-init.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE BD_JSON_ENVELOPE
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
	chmod -R u+rwx "$fixture_root" 2>/dev/null || true
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'init parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
}

run_capture() {
	local out_file="$1" err_file="$2"
	shift 2
	set +e
	"$@" </dev/null >"$out_file" 2>"$err_file"
	local rc=$?
	set -e
	return "$rc"
}

# 1. Help pages and flag/tombstone validation.
run_capture "$fixture_root/init-help.out" "$fixture_root/init-help.err" "$bdhx_bin" init --help || fail "init --help failed"
grep -q -- "--reinit-local" "$fixture_root/init-help.out" || fail "init --help missing --reinit-local"
grep -q -- "--destroy-token" "$fixture_root/init-help.out" || fail "init --help missing --destroy-token"

run_capture "$fixture_root/boot-help.out" "$fixture_root/boot-help.err" "$bdhx_bin" bootstrap --help || fail "bootstrap --help failed"
grep -q -- "--dry-run" "$fixture_root/boot-help.out" || fail "bootstrap --help missing --dry-run"

for flag in --pg-url=postgres://x --pg-schema=public --mysql-url=mysql://x --mysql-database=db --sqlite-path=a.db; do
	if run_capture "$fixture_root/tomb.out" "$fixture_root/tomb.err" "$bdhx_bin" init "$flag"; then
		fail "tombstone $flag should fail"
	fi
	grep -q "no longer supported" "$fixture_root/tomb.err" || fail "tombstone $flag missing rollback message"
done

if run_capture "$fixture_root/role.out" "$fixture_root/role.err" "$bdhx_bin" init --role admin; then
	fail "invalid --role should fail"
fi
if run_capture "$fixture_root/dashdb.out" "$fixture_root/dashdb.err" "$bdhx_bin" init --database bad-name; then
	fail "hyphenated embedded --database should fail"
fi
grep -q "hyphens are not allowed" "$fixture_root/dashdb.err" || fail "missing embedded hyphen guidance"

# 2. Fresh bdhx init --prefix demo --quiet --skip-hooks --skip-agents.
repo_fresh="$fixture_root/fresh"
init_git_repo "$repo_fresh"
(
	cd "$repo_fresh"
	"$bdhx_bin" init --prefix demo --quiet --skip-hooks --skip-agents </dev/null
) || fail "fresh bdhx init failed"

[[ -f "$repo_fresh/.beads/metadata.json" ]] || fail "missing .beads/metadata.json"
[[ -f "$repo_fresh/.beads/config.yaml" ]] || fail "missing .beads/config.yaml"
[[ -f "$repo_fresh/.beads/README.md" ]] || fail "missing .beads/README.md"
[[ -f "$repo_fresh/.beads/.gitignore" ]] || fail "missing .beads/.gitignore"
[[ -f "$repo_fresh/.beads/.local_version" ]] || fail "missing .beads/.local_version"
[[ -f "$repo_fresh/.gitignore" ]] || fail "missing project root .gitignore"
[[ -d "$repo_fresh/.beads/embeddeddolt/demo/.dolt" ]] || fail "missing embeddeddolt/demo/.dolt"
[[ ! -f "$repo_fresh/AGENTS.md" ]] || fail "--skip-agents should not create AGENTS.md"
[[ ! -d "$repo_fresh/.beads/hooks" ]] || fail "--skip-hooks should not create .beads/hooks"

jq -er '.dolt_mode == "embedded" and .dolt_database == "demo" and .backend == "dolt" and (.project_id | length > 0)' \
	"$repo_fresh/.beads/metadata.json" >/dev/null || fail "unexpected metadata.json content"
[[ "$(git -C "$repo_fresh" config --get beads.role)" == "maintainer" ]] || fail "beads.role not set to maintainer"
git -C "$repo_fresh" log -1 --pretty=%s | grep -q "bd init: initialize beads issue tracking" || fail "missing bootstrap git commit"

# 3. bdhx init -> bd-upstream create/list/show interoperability (proves schema v65 + dolt_ignore + identity).
created_id="$(
	cd "$repo_fresh"
	"$upstream_bin" create "Interop issue from upstream" --priority 1 --json </dev/null | jq -er '.id'
)" || fail "bd-upstream create failed on bdhx-initialized database"
[[ "$created_id" == demo-* ]] || fail "expected demo-* id, got $created_id"

(
	cd "$repo_fresh"
	"$upstream_bin" list --json </dev/null | jq -er --arg id "$created_id" 'map(select(.id == $id)) | length == 1' >/dev/null
	"$upstream_bin" show "$created_id" --json </dev/null | jq -er '.[0].title == "Interop issue from upstream"' >/dev/null
	"$bdhx_bin" show "$created_id" --json </dev/null | jq -er '.[0].title == "Interop issue from upstream"' >/dev/null
) || fail "interop list/show failed"

# 4. Git-free BEADS_DIR (must not run git init).
nogit_dir="$fixture_root/nogit"
mkdir -p "$nogit_dir"
touch "$nogit_dir/.beadshx-disposable-fixture"
(
	cd "$nogit_dir"
	BEADS_DIR="$nogit_dir/custom-beads" "$bdhx_bin" init --prefix solo --quiet --skip-hooks --skip-agents </dev/null
) || fail "git-free BEADS_DIR init failed"
[[ ! -d "$nogit_dir/.git" ]] || fail "BEADS_DIR init should not create .git"
[[ -d "$nogit_dir/custom-beads/embeddeddolt/solo/.dolt" ]] || fail "missing BEADS_DIR embeddeddolt/solo/.dolt"
(
	cd "$nogit_dir"
	BEADS_DIR="$nogit_dir/custom-beads" "$bdhx_bin" list --json </dev/null >/dev/null
) || fail "bdhx list failed on git-free BEADS_DIR"

# 4b. Missing-parent BEADS_DIR fails closed via exclusive workspace gate without creating parent directories.
missing_parent_beads="$fixture_root/nonexistent-parent/custom-beads"
if (
	cd "$nogit_dir"
	BEADS_DIR="$missing_parent_beads" "$bdhx_bin" init --prefix solo --quiet --skip-hooks --skip-agents </dev/null >"$fixture_root/missing-parent.out" 2>"$fixture_root/missing-parent.err"
); then
	fail "missing-parent BEADS_DIR must fail closed"
fi
[[ ! -e "$fixture_root/nonexistent-parent" ]] || fail "missing-parent BEADS_DIR created missing parent directory"

# 5. --stealth mode + cleaning leaked project .gitignore section.
repo_stealth="$fixture_root/stealth"
init_git_repo "$repo_stealth"
cat >"$repo_stealth/.gitignore" <<'EOF'
# user ignore
dist/

# Beads / Dolt files (added by bd init)
.dolt/
*.db
.beads-credential-key
.beads/proxieddb/
*.gate.lock*
EOF
(
	cd "$repo_stealth"
	"$bdhx_bin" init --prefix hidden --stealth --quiet </dev/null
) || fail "stealth init failed"
grep -q "no-git-ops: true" "$repo_stealth/.beads/config.yaml" || fail "stealth missing no-git-ops: true"
grep -qx ".beads/" "$repo_stealth/.git/info/exclude" || fail "stealth missing .beads/ in .git/info/exclude"
grep -qx "\*\.gate\.lock\*" "$repo_stealth/.git/info/exclude" || fail "stealth missing project patterns in .git/info/exclude"
if grep -q "added by bd init" "$repo_stealth/.gitignore"; then
	fail "stealth failed to remove leaked beads section from .gitignore"
fi
grep -qx "dist/" "$repo_stealth/.gitignore" || fail "stealth damaged user .gitignore lines"
[[ ! -f "$repo_stealth/AGENTS.md" ]] || fail "stealth should skip AGENTS.md"
[[ ! -d "$repo_stealth/.beads/hooks" ]] || fail "stealth should skip hooks"

# 6. --init-if-missing (match -> 0, prefix mismatch -> 1, database mismatch -> 1, unreadable dir -> 1).
(
	cd "$repo_fresh"
	"$bdhx_bin" init --init-if-missing --prefix demo --quiet </dev/null
) || fail "--init-if-missing with matching prefix should exit 0"

if (cd "$repo_fresh" && "$bdhx_bin" init --init-if-missing --prefix other --quiet </dev/null 2>/dev/null); then
	fail "--init-if-missing with mismatched --prefix must fail"
fi
if (cd "$repo_fresh" && "$bdhx_bin" init --init-if-missing --database other --quiet </dev/null 2>/dev/null); then
	fail "--init-if-missing with mismatched --database must fail"
fi

if [[ "$(id -u)" != "0" ]]; then
	repo_unreadable="$fixture_root/unreadable"
	init_git_repo "$repo_unreadable"
	mkdir -p "$repo_unreadable/.beads/embeddeddolt"
	chmod 000 "$repo_unreadable/.beads/embeddeddolt"
	if (cd "$repo_unreadable" && "$bdhx_bin" init --init-if-missing --quiet </dev/null 2>/dev/null); then
		chmod 700 "$repo_unreadable/.beads/embeddeddolt"
		fail "--init-if-missing must not mask unreadable embeddeddolt directory"
	fi
	chmod 700 "$repo_unreadable/.beads/embeddeddolt"
fi

# 7. --reinit-local ADR-0002 guard over existing issues: exit 12 without token (no DESTROY- echo), exit 12 wrong token, exit 0 valid token.
rc=0
(cd "$repo_fresh" && "$bdhx_bin" init --reinit-local --prefix demo --quiet </dev/null >"$fixture_root/reinit1.out" 2>"$fixture_root/reinit1.err") || rc=$?
[[ "$rc" == "12" ]] || fail "--reinit-local without token expected exit 12, got $rc"
if grep -q "DESTROY-" "$fixture_root/reinit1.err"; then
	fail "ADR-0002 violation: stderr echoed DESTROY- token"
fi

rc=0
(cd "$repo_fresh" && "$bdhx_bin" init --reinit-local --prefix demo --destroy-token=DESTROY-wrong --quiet </dev/null >"$fixture_root/reinit2.out" 2>"$fixture_root/reinit2.err") || rc=$?
[[ "$rc" == "12" ]] || fail "--reinit-local with wrong token expected exit 12, got $rc"

(
	cd "$repo_fresh"
	"$bdhx_bin" init --reinit-local --prefix demo --destroy-token=DESTROY-demo --skip-hooks --skip-agents --quiet </dev/null
) || fail "--reinit-local with valid destroy token should exit 0"

# 8. --from-jsonl: fails cleanly before FS mutation when missing, imports when present.
repo_jsonl_missing="$fixture_root/jsonl-missing"
init_git_repo "$repo_jsonl_missing"
if (cd "$repo_jsonl_missing" && "$bdhx_bin" init --prefix imp --from-jsonl --skip-hooks --skip-agents --quiet </dev/null 2>/dev/null); then
	fail "--from-jsonl with missing file must fail"
fi
[[ ! -d "$repo_jsonl_missing/.beads" ]] || fail "--from-jsonl failure should not create .beads/"

repo_jsonl="$fixture_root/jsonl-present"
init_git_repo "$repo_jsonl"
mkdir -p "$repo_jsonl/.beads"
cat >"$repo_jsonl/.beads/issues.jsonl" <<'EOF'
{"id":"imp-1","title":"Seeded from JSONL","status":"open","priority":2,"issue_type":"task"}
EOF
(
	cd "$repo_jsonl"
	"$bdhx_bin" init --prefix imp --from-jsonl --skip-hooks --skip-agents --quiet </dev/null
	"$upstream_bin" show imp-1 --json </dev/null | jq -er '.[0].title == "Seeded from JSONL"' >/dev/null
) || fail "--from-jsonl import or upstream read failed"

# 9. Partial .beads/ (config.yaml only, no embeddeddolt/) succeeds cleanly.
repo_partial="$fixture_root/partial"
init_git_repo "$repo_partial"
mkdir -p "$repo_partial/.beads"
printf '# partial config\n' >"$repo_partial/.beads/config.yaml"
(
	cd "$repo_partial"
	"$bdhx_bin" init --prefix part --skip-hooks --skip-agents --quiet </dev/null
) || fail "partial .beads/ init failed"
[[ -d "$repo_partial/.beads/embeddeddolt/part/.dolt" ]] || fail "partial init missing embeddeddolt/part/.dolt"

# 10. bd bootstrap --dry-run --json (init, jsonl-import, none) + local execution.
repo_boot_init="$fixture_root/boot-init"
init_git_repo "$repo_boot_init"
mkdir -p "$repo_boot_init/.beads"
printf '{"database":"dolt","backend":"dolt","dolt_mode":"embedded","dolt_database":"bootdemo"}\n' >"$repo_boot_init/.beads/metadata.json"
(
	cd "$repo_boot_init"
	"$bdhx_bin" bootstrap --dry-run --json </dev/null | jq -er '.action == "init" and .database == "bootdemo" and .has_existing == false' >/dev/null
	[[ ! -d "$repo_boot_init/.beads/embeddeddolt" ]]
	"$bdhx_bin" bootstrap --yes </dev/null >/dev/null
	"$bdhx_bin" bootstrap --dry-run --json </dev/null | jq -er '.action == "none" and .has_existing == true' >/dev/null
) || fail "bootstrap init dry-run/execute/none failed"

repo_boot_jsonl="$fixture_root/boot-jsonl"
init_git_repo "$repo_boot_jsonl"
mkdir -p "$repo_boot_jsonl/.beads"
printf '{"database":"dolt","backend":"dolt","dolt_mode":"embedded","dolt_database":"bootimp"}\n' >"$repo_boot_jsonl/.beads/metadata.json"
cat >"$repo_boot_jsonl/.beads/issues.jsonl" <<'EOF'
{"id":"bootimp-1","title":"Bootstrapped from JSONL","status":"open","priority":1,"issue_type":"task"}
EOF
(
	cd "$repo_boot_jsonl"
	"$bdhx_bin" bootstrap --dry-run --json </dev/null | jq -er '.action == "jsonl-import" and .database == "bootimp" and (.jsonl_file | endswith("issues.jsonl"))' >/dev/null
	"$bdhx_bin" bootstrap -y </dev/null >/dev/null
	"$upstream_bin" show bootimp-1 --json </dev/null | jq -er '.[0].title == "Bootstrapped from JSONL"' >/dev/null
) || fail "bootstrap jsonl-import dry-run/execute/upstream verify failed"

# 11. Symlink-escape refusals (live and dangling symlinks for .beads, .beads/config.yaml, .gitignore, AGENTS.md).
sym_beads_live="$fixture_root/sym-beads-live"
victim_beads_dir="$fixture_root/victim-beads-dir"
mkdir -p "$victim_beads_dir"
init_git_repo "$sym_beads_live"
ln -s "$victim_beads_dir" "$sym_beads_live/.beads"
if (cd "$sym_beads_live" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks --skip-agents </dev/null 2>/dev/null); then
	fail "symlinked .beads (live) must fail"
fi
[[ -z "$(ls -A "$victim_beads_dir")" ]] || fail "symlinked .beads (live) wrote into external victim directory"

sym_beads_dangling="$fixture_root/sym-beads-dangling"
victim_beads_dangling="$fixture_root/victim-beads-dangling"
init_git_repo "$sym_beads_dangling"
ln -s "$victim_beads_dangling" "$sym_beads_dangling/.beads"
if (cd "$sym_beads_dangling" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks --skip-agents </dev/null 2>/dev/null); then
	fail "symlinked .beads (dangling) must fail"
fi
[[ ! -e "$victim_beads_dangling" ]] || fail "symlinked .beads (dangling) created external target directory"

sym_cfg_live="$fixture_root/sym-cfg-live"
victim_cfg_live="$fixture_root/victim-cfg-live.yaml"
printf 'sentinel-cfg-live\n' >"$victim_cfg_live"
init_git_repo "$sym_cfg_live"
mkdir -p "$sym_cfg_live/.beads"
ln -s "$victim_cfg_live" "$sym_cfg_live/.beads/config.yaml"
if (cd "$sym_cfg_live" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks --skip-agents </dev/null 2>/dev/null); then
	fail "symlinked .beads/config.yaml (live) must fail"
fi
[[ "$(cat "$victim_cfg_live")" == "sentinel-cfg-live" ]] || fail "symlinked .beads/config.yaml (live) modified external victim"

sym_cfg_dangling="$fixture_root/sym-cfg-dangling"
victim_cfg_dangling="$fixture_root/victim-cfg-dangling.yaml"
init_git_repo "$sym_cfg_dangling"
mkdir -p "$sym_cfg_dangling/.beads"
ln -s "$victim_cfg_dangling" "$sym_cfg_dangling/.beads/config.yaml"
if (cd "$sym_cfg_dangling" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks --skip-agents </dev/null 2>/dev/null); then
	fail "symlinked .beads/config.yaml (dangling) must fail"
fi
[[ ! -e "$victim_cfg_dangling" ]] || fail "symlinked .beads/config.yaml (dangling) created external victim"

sym_gi_live="$fixture_root/sym-gi-live"
victim_gi_live="$fixture_root/victim-gi-live"
printf 'sentinel-gi-live\n' >"$victim_gi_live"
init_git_repo "$sym_gi_live"
ln -s "$victim_gi_live" "$sym_gi_live/.gitignore"
if (cd "$sym_gi_live" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks --skip-agents </dev/null 2>/dev/null); then
	fail "symlinked .gitignore (live) must fail"
fi
[[ "$(cat "$victim_gi_live")" == "sentinel-gi-live" ]] || fail "symlinked .gitignore (live) modified external victim"

sym_gi_dangling="$fixture_root/sym-gi-dangling"
victim_gi_dangling="$fixture_root/victim-gi-dangling"
init_git_repo "$sym_gi_dangling"
ln -s "$victim_gi_dangling" "$sym_gi_dangling/.gitignore"
if (cd "$sym_gi_dangling" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks --skip-agents </dev/null 2>/dev/null); then
	fail "symlinked .gitignore (dangling) must fail"
fi
[[ ! -e "$victim_gi_dangling" ]] || fail "symlinked .gitignore (dangling) created external victim"

sym_agents_live="$fixture_root/sym-agents-live"
victim_agents_live="$fixture_root/victim-agents-live.md"
printf 'sentinel-agents-live\n' >"$victim_agents_live"
init_git_repo "$sym_agents_live"
ln -s "$victim_agents_live" "$sym_agents_live/AGENTS.md"
if (cd "$sym_agents_live" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks </dev/null 2>/dev/null); then
	fail "symlinked AGENTS.md (live) must fail"
fi
[[ "$(cat "$victim_agents_live")" == "sentinel-agents-live" ]] || fail "symlinked AGENTS.md (live) modified external victim"

sym_agents_dangling="$fixture_root/sym-agents-dangling"
victim_agents_dangling="$fixture_root/victim-agents-dangling.md"
init_git_repo "$sym_agents_dangling"
ln -s "$victim_agents_dangling" "$sym_agents_dangling/AGENTS.md"
if (cd "$sym_agents_dangling" && "$bdhx_bin" init --prefix sym --quiet --skip-hooks </dev/null 2>/dev/null); then
	fail "symlinked AGENTS.md (dangling) must fail"
fi
[[ ! -e "$victim_agents_dangling" ]] || fail "symlinked AGENTS.md (dangling) created external victim"

printf 'PASS: init and bootstrap parity suite (%s vs %s)\n' "$upstream_bin" "$bdhx_bin"
