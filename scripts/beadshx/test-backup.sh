#!/usr/bin/env bash
# Differential parity suite for `bd backup` (`init`/`add`, `sync`, `remove`/`rm`,
# `status`) and post-run auto-backup (`beadshx-m12-04`).
# Compares `bd-upstream` against `bdhx` inside isolated disposable workspaces
# across help pages, flag/arg errors, Dolt backup lifecycle, JSON envelope vs
# raw status JSON quirks, proxied-server refusals, and auto-backup triggers.
# Usage: test-backup.sh [ORACLE [CANDIDATE]]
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
tmp_base="${tmp_base%/}"
fixture_root="$(mktemp -d "$tmp_base/beadshx-backup.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT
unset BD_BACKUP_ENABLED BD_BACKUP_INTERVAL BD_BACKUP_GIT_REPO BD_JSON_ENVELOPE
unset BEADS_DOLT_SERVER_HOST BEADS_DOLT_SERVER_MODE BEADS_DOLT_SHARED_SERVER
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
		printf 'backup parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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
	local dir="$1"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix bk --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Backup parity item" --id bk-1 -t task -p 2 --json >/dev/null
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

normalize_human_status() {
	sed -E \
		-e 's/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z/<TS>/g' \
		-e 's/\([0-9a-zA-Z.]+ ago, took [^)]+\)/(<AGO> ago, took <DUR>)/g' \
		-e 's/\([0-9a-zA-Z.]+ ago\)/(<AGO> ago)/g' \
		-e 's/Backup synced in [^[:space:]]+/Backup synced in <DUR>/g' \
		-e 's/Database size: [0-9.]+ [KMGTP]?B/Database size: <SIZE>/g' \
		-e 's/Dolt commit: [0-9a-z]+/Dolt commit: <HASH>/g' \
		-e "s|/private$fixture_root|$fixture_root|g" \
		-e "s|$fixture_root/auto-left|<AUTO>|g" \
		-e "s|$fixture_root/auto-right|<AUTO>|g" \
		-e "s|$fixture_root/left-dest2|<DEST2>|g" \
		-e "s|$fixture_root/right-dest2|<DEST2>|g" \
		-e "s|$fixture_root/left-dest|<DEST>|g" \
		-e "s|$fixture_root/right-dest|<DEST>|g" \
		-e "s|$fixture_root/left|<WORK>|g" \
		-e "s|$fixture_root/right|<WORK>|g"
}

normalize_json() {
	local side_root="$1"
	python3 - "$side_root" <<'PY'
import json, re, sys
root = sys.argv[1]
raw = sys.stdin.read()
if not raw.strip():
    sys.exit(0)
obj = json.loads(raw)
ts_re = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$")
def scrub(v, key=None):
    if isinstance(v, dict):
        return {k: scrub(val, k) for k, val in v.items()}
    if isinstance(v, list):
        return [scrub(x) for x in v]
    if isinstance(v, str):
        s = v.replace(root, "<SIDE>")
        if key in ("duration", "sync_duration") and s:
            return "<DUR>"
        if key == "last_dolt_commit" and s:
            return "<HASH>"
        if key == "human" and s:
            return "<SIZE>"
        if ts_re.match(s) and s != "0001-01-01T00:00:00Z":
            return "<TS>"
        return s
    if isinstance(v, int) and key == "bytes":
        return 1 if v > 0 else 0
    return v
print(json.dumps(scrub(obj), indent=2, sort_keys=False))
PY
}

# 1. Exact help, alias help, and parse/flag/arg error parity (no workspace needed).
no_ws="$fixture_root/no-workspace"
mkdir -p "$no_ws"
compare_exact "help-backup" "$no_ws" "$no_ws" backup --help
compare_exact "bare-backup" "$no_ws" "$no_ws" backup
compare_exact "backup-unknown-subcmd" "$no_ws" "$no_ws" backup unknown-subcmd
compare_exact "backup-unknown-flag" "$no_ws" "$no_ws" backup --bogus-flag
compare_exact "help-backup-init" "$no_ws" "$no_ws" backup init --help
compare_exact "help-backup-add" "$no_ws" "$no_ws" backup add --help
compare_exact "backup-init-no-args" "$no_ws" "$no_ws" backup init
compare_exact "backup-init-two-args" "$no_ws" "$no_ws" backup init one two
compare_exact "backup-init-unknown-flag" "$no_ws" "$no_ws" backup init --bogus-flag
compare_exact "help-backup-sync" "$no_ws" "$no_ws" backup sync --help
compare_exact "backup-sync-unknown-flag" "$no_ws" "$no_ws" backup sync --bogus-flag
compare_exact "help-backup-remove" "$no_ws" "$no_ws" backup remove --help
compare_exact "help-backup-rm" "$no_ws" "$no_ws" backup rm --help
compare_exact "backup-remove-unknown-flag" "$no_ws" "$no_ws" backup remove --bogus-flag
compare_exact "help-backup-status" "$no_ws" "$no_ws" backup status --help
compare_exact "backup-status-unknown-flag" "$no_ws" "$no_ws" backup status --bogus-flag
compare_exact "help-cmd-backup" "$no_ws" "$no_ws" help backup
compare_exact "help-cmd-backup-init" "$no_ws" "$no_ws" help backup init
compare_exact "help-cmd-backup-sync" "$no_ws" "$no_ws" help backup sync
compare_exact "help-cmd-backup-remove" "$no_ws" "$no_ws" help backup remove
compare_exact "help-cmd-backup-status" "$no_ws" "$no_ws" help backup status

# Verify backup restore help parity (full restore parity runs in test-restore-reset.sh).
compare_exact "help-backup-restore" "$no_ws" "$no_ws" backup restore --help
compare_exact "help-cmd-backup-restore" "$no_ws" "$no_ws" help backup restore

# 2. Seed and clone two identical embedded workspaces (no git remote initially).
seed_dir="$fixture_root/seed"
left_dir="$fixture_root/left"
right_dir="$fixture_root/right"
seed_workspace "$seed_dir"
cp -a "$seed_dir" "$left_dir"
cp -a "$seed_dir" "$right_dir"

# 3. Unconfigured status (human + --json + BD_JSON_ENVELOPE=1 raw quirk) + sync/remove errors.
run_capture "$left_dir" "$fixture_root/status0.left.out" "$fixture_root/status0.left.err" "$fixture_root/status0.left.rc" "$upstream_bin" backup status
run_capture "$right_dir" "$fixture_root/status0.right.out" "$fixture_root/status0.right.err" "$fixture_root/status0.right.rc" "$bdhx_bin" backup status
[[ "$(cat "$fixture_root/status0.left.rc")" == "0" && "$(cat "$fixture_root/status0.right.rc")" == "0" ]] || fail "status0 non-zero exit"
diff -u <(normalize_human_status <"$fixture_root/status0.left.out") <(normalize_human_status <"$fixture_root/status0.right.out") || fail "status0 human mismatch"
diff -u "$fixture_root/status0.left.err" "$fixture_root/status0.right.err" || fail "status0 stderr mismatch"
[[ -d "$right_dir/.beads/backup" ]] || fail "backup status did not create .beads/backup directory"

# Critical quirk: backup status --json MUST NOT emit schema_version or BD_JSON_ENVELOPE wrapper.
run_capture "$left_dir" "$fixture_root/status0j.left.out" "$fixture_root/status0j.left.err" "$fixture_root/status0j.left.rc" env BD_JSON_ENVELOPE=1 "$upstream_bin" backup status --json
run_capture "$right_dir" "$fixture_root/status0j.right.out" "$fixture_root/status0j.right.err" "$fixture_root/status0j.right.rc" env BD_JSON_ENVELOPE=1 "$bdhx_bin" backup status --json
[[ "$(cat "$fixture_root/status0j.left.rc")" == "0" && "$(cat "$fixture_root/status0j.right.rc")" == "0" ]] || fail "status0j non-zero exit"
if grep -Fq '"schema_version"' "$fixture_root/status0j.right.out"; then
	fail "backup status --json must NOT emit schema_version"
fi
if grep -Fq '"data"' "$fixture_root/status0j.right.out"; then
	fail "backup status --json must NOT wrap in BD_JSON_ENVELOPE"
fi
diff -u <(normalize_json "$left_dir" <"$fixture_root/status0j.left.out") <(normalize_json "$right_dir" <"$fixture_root/status0j.right.out") || fail "status0j JSON mismatch"
diff -u "$fixture_root/status0j.left.err" "$fixture_root/status0j.right.err" || fail "status0j stderr mismatch"

compare_exact "sync-unconfigured" "$left_dir" "$right_dir" backup sync
compare_exact "remove-unconfigured" "$left_dir" "$right_dir" backup remove
compare_exact "rm-unconfigured" "$left_dir" "$right_dir" backup rm

# 4. backup init, backup add (replace existing), outputJSON + BD_JSON_ENVELOPE=1.
left_dest="$fixture_root/left-dest"
right_dest="$fixture_root/right-dest"
left_dest2="$fixture_root/left-dest2"
right_dest2="$fixture_root/right-dest2"

run_capture "$left_dir" "$fixture_root/init1.left.out" "$fixture_root/init1.left.err" "$fixture_root/init1.left.rc" "$upstream_bin" backup init "$left_dest"
run_capture "$right_dir" "$fixture_root/init1.right.out" "$fixture_root/init1.right.err" "$fixture_root/init1.right.rc" "$bdhx_bin" backup init "$right_dest"
[[ "$(cat "$fixture_root/init1.left.rc")" == "0" && "$(cat "$fixture_root/init1.right.rc")" == "0" ]] || fail "init1 failed"
diff -u <(normalize_human_status <"$fixture_root/init1.left.out") <(normalize_human_status <"$fixture_root/init1.right.out") || fail "init1 human mismatch"
diff -u "$fixture_root/init1.left.err" "$fixture_root/init1.right.err" || fail "init1 stderr mismatch"
[[ -f "$right_dir/.beads/dolt-backup.json" ]] || fail "init1 did not create .beads/dolt-backup.json"

# Replace existing destination via alias `add` with --json and BD_JSON_ENVELOPE=1.
run_capture "$left_dir" "$fixture_root/init2.left.out" "$fixture_root/init2.left.err" "$fixture_root/init2.left.rc" env BD_JSON_ENVELOPE=1 "$upstream_bin" backup add "$left_dest2" --json
run_capture "$right_dir" "$fixture_root/init2.right.out" "$fixture_root/init2.right.err" "$fixture_root/init2.right.rc" env BD_JSON_ENVELOPE=1 "$bdhx_bin" backup add "$right_dest2" --json
[[ "$(cat "$fixture_root/init2.left.rc")" == "0" && "$(cat "$fixture_root/init2.right.rc")" == "0" ]] || fail "init2 envelope failed"
diff -u <(normalize_json "$left_dest2" <"$fixture_root/init2.left.out") <(normalize_json "$right_dest2" <"$fixture_root/init2.right.out") || fail "init2 envelope JSON mismatch"
diff -u "$fixture_root/init2.left.err" "$fixture_root/init2.right.err" || fail "init2 stderr mismatch"

# Status configured but never synced (human + --json).
run_capture "$left_dir" "$fixture_root/status1.left.out" "$fixture_root/status1.left.err" "$fixture_root/status1.left.rc" "$upstream_bin" backup status
run_capture "$right_dir" "$fixture_root/status1.right.out" "$fixture_root/status1.right.err" "$fixture_root/status1.right.rc" "$bdhx_bin" backup status
diff -u <(normalize_human_status <"$fixture_root/status1.left.out") <(normalize_human_status <"$fixture_root/status1.right.out") || fail "status1 human mismatch"
diff -u "$fixture_root/status1.left.err" "$fixture_root/status1.right.err" || fail "status1 stderr mismatch"

run_capture "$left_dir" "$fixture_root/status1j.left.out" "$fixture_root/status1j.left.err" "$fixture_root/status1j.left.rc" "$upstream_bin" backup status --json
run_capture "$right_dir" "$fixture_root/status1j.right.out" "$fixture_root/status1j.right.err" "$fixture_root/status1j.right.rc" "$bdhx_bin" backup status --json
diff -u <(normalize_json "$left_dest2" <"$fixture_root/status1j.left.out") <(normalize_json "$right_dest2" <"$fixture_root/status1j.right.out") || fail "status1j JSON mismatch"

# 5. backup sync (human, --json, BD_JSON_ENVELOPE=1) and post-sync status.
run_capture "$left_dir" "$fixture_root/sync1.left.out" "$fixture_root/sync1.left.err" "$fixture_root/sync1.left.rc" "$upstream_bin" backup sync
run_capture "$right_dir" "$fixture_root/sync1.right.out" "$fixture_root/sync1.right.err" "$fixture_root/sync1.right.rc" "$bdhx_bin" backup sync
[[ "$(cat "$fixture_root/sync1.left.rc")" == "0" && "$(cat "$fixture_root/sync1.right.rc")" == "0" ]] || fail "sync1 failed"
diff -u <(normalize_human_status <"$fixture_root/sync1.left.out") <(normalize_human_status <"$fixture_root/sync1.right.out") || fail "sync1 human mismatch"
diff -u "$fixture_root/sync1.left.err" "$fixture_root/sync1.right.err" || fail "sync1 stderr mismatch"
[[ -d "$right_dest2" ]] || fail "sync1 did not write backup directory"
[[ -f "$right_dir/.beads/dolt-backup-state.json" ]] || fail "sync1 did not create .beads/dolt-backup-state.json"

run_capture "$left_dir" "$fixture_root/sync2.left.out" "$fixture_root/sync2.left.err" "$fixture_root/sync2.left.rc" env BD_JSON_ENVELOPE=1 "$upstream_bin" backup sync --json
run_capture "$right_dir" "$fixture_root/sync2.right.out" "$fixture_root/sync2.right.err" "$fixture_root/sync2.right.rc" env BD_JSON_ENVELOPE=1 "$bdhx_bin" backup sync --json
[[ "$(cat "$fixture_root/sync2.left.rc")" == "0" && "$(cat "$fixture_root/sync2.right.rc")" == "0" ]] || fail "sync2 envelope failed"
diff -u <(normalize_json "$left_dest2" <"$fixture_root/sync2.left.out") <(normalize_json "$right_dest2" <"$fixture_root/sync2.right.out") || fail "sync2 envelope JSON mismatch"

run_capture "$left_dir" "$fixture_root/status2.left.out" "$fixture_root/status2.left.err" "$fixture_root/status2.left.rc" "$upstream_bin" backup status
run_capture "$right_dir" "$fixture_root/status2.right.out" "$fixture_root/status2.right.err" "$fixture_root/status2.right.rc" "$bdhx_bin" backup status
diff -u <(normalize_human_status <"$fixture_root/status2.left.out") <(normalize_human_status <"$fixture_root/status2.right.out") || fail "status2 human mismatch"

run_capture "$left_dir" "$fixture_root/status2j.left.out" "$fixture_root/status2j.left.err" "$fixture_root/status2j.left.rc" "$upstream_bin" backup status --json
run_capture "$right_dir" "$fixture_root/status2j.right.out" "$fixture_root/status2j.right.err" "$fixture_root/status2j.right.rc" "$bdhx_bin" backup status --json
diff -u <(normalize_json "$left_dest2" <"$fixture_root/status2j.left.out") <(normalize_json "$right_dest2" <"$fixture_root/status2j.right.out") || fail "status2j JSON mismatch"

# 6. backup remove / rm (human + --json + BD_JSON_ENVELOPE=1).
run_capture "$left_dir" "$fixture_root/rm1.left.out" "$fixture_root/rm1.left.err" "$fixture_root/rm1.left.rc" env BD_JSON_ENVELOPE=1 "$upstream_bin" backup remove --json
run_capture "$right_dir" "$fixture_root/rm1.right.out" "$fixture_root/rm1.right.err" "$fixture_root/rm1.right.rc" env BD_JSON_ENVELOPE=1 "$bdhx_bin" backup remove --json
[[ "$(cat "$fixture_root/rm1.left.rc")" == "0" && "$(cat "$fixture_root/rm1.right.rc")" == "0" ]] || fail "rm1 failed"
diff -u "$fixture_root/rm1.left.out" "$fixture_root/rm1.right.out" || fail "rm1 envelope JSON mismatch"
diff -u "$fixture_root/rm1.left.err" "$fixture_root/rm1.right.err" || fail "rm1 stderr mismatch"
[[ ! -e "$right_dir/.beads/dolt-backup.json" && ! -e "$right_dir/.beads/dolt-backup-state.json" ]] \
	|| fail "backup remove left local backup metadata files behind"

# Re-init and test `rm` alias human output.
(cd "$left_dir" && "$upstream_bin" backup init "$left_dest" >/dev/null)
(cd "$right_dir" && "$bdhx_bin" backup init "$right_dest" >/dev/null)
compare_exact "rm-alias-human" "$left_dir" "$right_dir" backup rm

# 6b. Strict --readonly refuses mutating backup operations with upstream's exact ErrReadOnly wording.
compare_exact "readonly-init" "$left_dir" "$right_dir" --readonly backup init "$fixture_root/ro-dest"
compare_exact "readonly-sync" "$left_dir" "$right_dir" --readonly backup sync
compare_exact "readonly-remove" "$left_dir" "$right_dir" --readonly backup remove

# 7. Auto-backup post-run parity: no remote, disabled, BD_GIT_HOOK=1, --readonly, and git remote enabled.
auto_left="$fixture_root/auto-left"
auto_right="$fixture_root/auto-right"
cp -a "$seed_dir" "$auto_left"
cp -a "$seed_dir" "$auto_right"

# 7a. No git remote: auto-backup must NOT run.
compare_exact "auto-no-remote" "$auto_left" "$auto_right" status
[[ ! -e "$auto_left/.beads/backup/backup_state.json" && ! -e "$auto_right/.beads/backup/backup_state.json" ]] \
	|| fail "auto-backup ran without git remote"

# Add a git remote to both clones.
git -C "$auto_left" remote add origin https://example.invalid/team/repo.git
git -C "$auto_right" remote add origin https://example.invalid/team/repo.git

# 7b. BD_BACKUP_ENABLED=false suppresses auto-backup even with git remote.
run_capture "$auto_left" "$fixture_root/auto-off.left.out" "$fixture_root/auto-off.left.err" "$fixture_root/auto-off.left.rc" env BD_BACKUP_ENABLED=false "$upstream_bin" status
run_capture "$auto_right" "$fixture_root/auto-off.right.out" "$fixture_root/auto-off.right.err" "$fixture_root/auto-off.right.rc" env BD_BACKUP_ENABLED=false "$bdhx_bin" status
diff -u "$fixture_root/auto-off.left.out" "$fixture_root/auto-off.right.out" || fail "auto-off stdout mismatch"
[[ ! -e "$auto_left/.beads/backup/backup_state.json" && ! -e "$auto_right/.beads/backup/backup_state.json" ]] \
	|| fail "auto-backup ran despite BD_BACKUP_ENABLED=false"

# 7c. BD_GIT_HOOK=1 suppresses auto-backup even with git remote.
run_capture "$auto_left" "$fixture_root/auto-hook.left.out" "$fixture_root/auto-hook.left.err" "$fixture_root/auto-hook.left.rc" env BD_GIT_HOOK=1 "$upstream_bin" status
run_capture "$auto_right" "$fixture_root/auto-hook.right.out" "$fixture_root/auto-hook.right.err" "$fixture_root/auto-hook.right.rc" env BD_GIT_HOOK=1 "$bdhx_bin" status
diff -u "$fixture_root/auto-hook.left.out" "$fixture_root/auto-hook.right.out" || fail "auto-hook stdout mismatch"
[[ ! -e "$auto_left/.beads/backup/backup_state.json" && ! -e "$auto_right/.beads/backup/backup_state.json" ]] \
	|| fail "auto-backup ran despite BD_GIT_HOOK=1"

# 7d. --readonly suppresses auto-backup even with git remote.
compare_exact "auto-readonly" "$auto_left" "$auto_right" --readonly status
[[ ! -e "$auto_left/.beads/backup/backup_state.json" && ! -e "$auto_right/.beads/backup/backup_state.json" ]] \
	|| fail "auto-backup ran under --readonly"

# 7d2. Preview --dry-run commands must NEVER trigger post-run auto-backup or create .beads/backup.
run_capture "$auto_right" "$fixture_root/auto-create-dry.right.out" "$fixture_root/auto-create-dry.right.err" "$fixture_root/auto-create-dry.right.rc" "$bdhx_bin" create "Preview dry-run item" --dry-run
[[ "$(cat "$fixture_root/auto-create-dry.right.rc")" == "0" ]] || fail "create --dry-run failed in auto-backup repo"
[[ ! -e "$auto_right/.beads/backup" ]] || fail "create --dry-run unexpectedly created .beads/backup"

preview_jsonl="$fixture_root/preview-import.jsonl"
printf '{"id":"bk-preview","title":"Preview import item","status":"open","priority":2,"issue_type":"task"}\n' >"$preview_jsonl"
run_capture "$auto_right" "$fixture_root/auto-import-dry.right.out" "$fixture_root/auto-import-dry.right.err" "$fixture_root/auto-import-dry.right.rc" "$bdhx_bin" import --dry-run "$preview_jsonl"
[[ "$(cat "$fixture_root/auto-import-dry.right.rc")" == "0" ]] || fail "import --dry-run failed in auto-backup repo"
[[ ! -e "$auto_right/.beads/backup" ]] || fail "import --dry-run unexpectedly created .beads/backup"

# 7e. Default backup.enabled + git remote triggers auto-backup on post-run!
compare_exact "auto-remote-enabled" "$auto_left" "$auto_right" status
[[ -f "$auto_left/.beads/backup/backup_state.json" ]] || fail "upstream did not write auto-backup state"
[[ -f "$auto_right/.beads/backup/backup_state.json" ]] || fail "bdhx did not write auto-backup state"
diff -u <(normalize_json "$auto_left" <"$auto_left/.beads/backup/backup_state.json") \
	<(normalize_json "$auto_right" <"$auto_right/.beads/backup/backup_state.json") \
	|| fail "auto-backup backup_state.json mismatch"

# 7f. backup status now reports Backup section + auto git-remote config note.
run_capture "$auto_left" "$fixture_root/auto-st.left.out" "$fixture_root/auto-st.left.err" "$fixture_root/auto-st.left.rc" "$upstream_bin" backup status
run_capture "$auto_right" "$fixture_root/auto-st.right.out" "$fixture_root/auto-st.right.err" "$fixture_root/auto-st.right.rc" "$bdhx_bin" backup status
diff -u <(normalize_human_status <"$fixture_root/auto-st.left.out") <(normalize_human_status <"$fixture_root/auto-st.right.out") \
	|| fail "auto-backup status human mismatch"

# 7g. Address conflict retry: backup init pointing at .beads/backup (already registered as backup_export).
run_capture "$auto_left" "$fixture_root/conflict.left.out" "$fixture_root/conflict.left.err" "$fixture_root/conflict.left.rc" "$upstream_bin" backup init "$auto_left/.beads/backup"
run_capture "$auto_right" "$fixture_root/conflict.right.out" "$fixture_root/conflict.right.err" "$fixture_root/conflict.right.rc" "$bdhx_bin" backup init "$auto_right/.beads/backup"
[[ "$(cat "$fixture_root/conflict.left.rc")" == "0" && "$(cat "$fixture_root/conflict.right.rc")" == "0" ]] \
	|| fail "address-conflict backup init failed"
diff -u <(normalize_human_status <"$fixture_root/conflict.left.out") <(normalize_human_status <"$fixture_root/conflict.right.out") \
	|| fail "address-conflict backup init stdout mismatch"
diff -u "$fixture_root/conflict.left.err" "$fixture_root/conflict.right.err" \
	|| fail "address-conflict backup init stderr mismatch"

# 8. Symlinked .beads/backup directory (live and dangling) is refused cleanly without writing to external target.
sym_live_repo="$fixture_root/sym-backup-live"
sym_victim_dir="$fixture_root/sym-backup-victim"
mkdir -p "$sym_victim_dir"
cp -a "$seed_dir" "$sym_live_repo"
git -C "$sym_live_repo" remote add origin https://example.invalid/team/repo.git
rm -rf "$sym_live_repo/.beads/backup"
ln -s "$sym_victim_dir" "$sym_live_repo/.beads/backup"

run_capture "$sym_live_repo" "$fixture_root/sym-status-live.out" "$fixture_root/sym-status-live.err" "$fixture_root/sym-status-live.rc" "$bdhx_bin" backup status
[[ "$(cat "$fixture_root/sym-status-live.rc")" != "0" ]] || fail "backup status must refuse live .beads/backup symlink"
grep -qi "symlink" "$fixture_root/sym-status-live.err" || fail "backup status symlink refusal missing symlink diagnostic"
[[ -z "$(ls -A "$sym_victim_dir")" ]] || fail "backup status wrote through live .beads/backup symlink"

run_capture "$sym_live_repo" "$fixture_root/sym-auto-live.out" "$fixture_root/sym-auto-live.err" "$fixture_root/sym-auto-live.rc" "$bdhx_bin" status
[[ "$(cat "$fixture_root/sym-auto-live.rc")" == "0" ]] || fail "status should succeed while skipping symlinked auto-backup"
grep -qi "symlink" "$fixture_root/sym-auto-live.err" || fail "auto-backup symlink refusal missing warning diagnostic"
[[ -z "$(ls -A "$sym_victim_dir")" ]] || fail "auto-backup wrote through live .beads/backup symlink"

sym_dangling_repo="$fixture_root/sym-backup-dangling"
sym_dangling_target="$fixture_root/sym-backup-dangling-target"
cp -a "$seed_dir" "$sym_dangling_repo"
git -C "$sym_dangling_repo" remote add origin https://example.invalid/team/repo.git
rm -rf "$sym_dangling_repo/.beads/backup"
ln -s "$sym_dangling_target" "$sym_dangling_repo/.beads/backup"

run_capture "$sym_dangling_repo" "$fixture_root/sym-status-dangling.out" "$fixture_root/sym-status-dangling.err" "$fixture_root/sym-status-dangling.rc" "$bdhx_bin" backup status
[[ "$(cat "$fixture_root/sym-status-dangling.rc")" != "0" ]] || fail "backup status must refuse dangling .beads/backup symlink"
[[ ! -e "$sym_dangling_target" ]] || fail "backup status created target of dangling .beads/backup symlink"

run_capture "$sym_dangling_repo" "$fixture_root/sym-auto-dangling.out" "$fixture_root/sym-auto-dangling.err" "$fixture_root/sym-auto-dangling.rc" "$bdhx_bin" status
[[ "$(cat "$fixture_root/sym-auto-dangling.rc")" == "0" ]] || fail "status should succeed while skipping dangling symlinked auto-backup"
[[ ! -e "$sym_dangling_target" ]] || fail "auto-backup created target of dangling .beads/backup symlink"

printf 'BeadsHX backup differential parity: PASS\n'
