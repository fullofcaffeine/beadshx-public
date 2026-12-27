#!/usr/bin/env bash
# Two-clone differential parity suite for CLI version tracking, cross-version
# downgrade guards, and `bd upgrade` (`status`, `review`, `ack`) (`beadshx-m12-03`).
# Compares `bd-upstream` against `bdhx` inside isolated disposable workspaces
# across help/parse errors, `bd upgrade status` (fresh/upgraded/no-upgrade/
# --json/--readonly), `bd upgrade review` (human/--json/BD_JSON_ENVELOPE/no-prev),
# `bd upgrade ack` (human/--json/extra metadata.json key preservation/idempotent
# re-ack), preview non-consumption of `.local_version`, one-shot upgrade
# notification on `bd list --flat` and `bd ready` (human vs `--json`), and
# `local_metadata` reconciliation + downgrade guard (`bd_version_max = "2.0.0"`).
# Usage: test-upgrade.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-upgrade.XXXXXX")"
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
export GOPATH="${GOPATH:-$(go env GOPATH)}"
export GOMODCACHE="${GOMODCACHE:-$(go env GOMODCACHE)}"
export GOCACHE="${GOCACHE:-$(go env GOCACHE)}"
export HOME="$fixture_root/home"
export XDG_CONFIG_HOME="$fixture_root/config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$fixture_root/bin"
touch "$fixture_root/.beadshx-disposable-fixture"
"$guard" "$fixture_root" >/dev/null

cleanup() {
	local status=$?
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'upgrade parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
	fi
	exit "$status"
}
trap cleanup EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

if [[ -n "${BEADSHX_FIXTURE_SQL_BIN:-}" && -x "$BEADSHX_FIXTURE_SQL_BIN" ]]; then
	fixture_sql="$BEADSHX_FIXTURE_SQL_BIN"
else
	GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
	export GOTOOLCHAIN
	fixture_sql="$fixture_root/bin/fixture-sql"
	(
		cd "$repository_root"
		go build -mod=readonly -tags gms_pure_go -o "$fixture_sql" ./scripts/beadshx/fixture-sql
	)
fi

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
	local dir="$1" prefix="${2:-up}"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix "$prefix" --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
		"$upstream_bin" --actor alice create "Seed upgrade parity issue" --id "${prefix}-1" -t task -p 2 --json >/dev/null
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

compare_exact_env() {
	local name="$1" left_dir="$2" right_dir="$3" env_pair="$4"
	shift 4
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" env "$env_pair" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" env "$env_pair" "$bdhx_bin" "$@"
	local lrc rrc
	lrc="$(cat "$fixture_root/$name.left.rc")"
	rrc="$(cat "$fixture_root/$name.right.rc")"
	if [[ "$lrc" != "$rrc" ]]; then
		fail "$name exit code mismatch: upstream=$lrc bdhx=$rrc"
	fi
	if ! diff -u "$fixture_root/$name.left.out" "$fixture_root/$name.right.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.err" "$fixture_root/$name.right.err"; then
		fail "$name stderr mismatch"
	fi
}

set_local_version_both() {
	local value="$1" left_dir="$2" right_dir="$3"
	printf '%s\n' "$value" >"$left_dir/.beads/.local_version"
	printf '%s\n' "$value" >"$right_dir/.beads/.local_version"
	chmod 0600 "$left_dir/.beads/.local_version" "$right_dir/.beads/.local_version"
}

assert_local_version() {
	local dir="$1" expected="$2" label="$3"
	local path="$dir/.beads/.local_version"
	[[ -f "$path" ]] || fail "$label: missing $path"
	local actual
	actual="$(tr -d '[:space:]' <"$path")"
	[[ "$actual" == "$expected" ]] || fail "$label: .local_version=$actual want $expected"
}

query_local_metadata() {
	local dir="$1" key="$2"
	"$fixture_sql" --query "$dir" <<<"SELECT value FROM local_metadata WHERE \`key\` = '${key}';"
}

# 1. Exact help, flag, and no-workspace parity.
no_ws="$fixture_root/no-workspace"
mkdir -p "$no_ws"
compare_exact "help-upgrade" "$no_ws" "$no_ws" upgrade --help
compare_exact "bare-upgrade" "$no_ws" "$no_ws" upgrade
compare_exact "help-cmd-upgrade" "$no_ws" "$no_ws" help upgrade
compare_exact "help-upgrade-status" "$no_ws" "$no_ws" upgrade status --help
compare_exact "help-cmd-upgrade-status" "$no_ws" "$no_ws" help upgrade status
compare_exact "help-upgrade-review" "$no_ws" "$no_ws" upgrade review --help
compare_exact "help-cmd-upgrade-review" "$no_ws" "$no_ws" help upgrade review
compare_exact "help-upgrade-ack" "$no_ws" "$no_ws" upgrade ack --help
compare_exact "help-cmd-upgrade-ack" "$no_ws" "$no_ws" help upgrade ack
compare_exact "upgrade-unknown-subcmd" "$no_ws" "$no_ws" upgrade unknown-subcmd
compare_exact "upgrade-unknown-flag" "$no_ws" "$no_ws" upgrade --bogus-flag
compare_exact "upgrade-status-unknown-flag" "$no_ws" "$no_ws" upgrade status --bogus-flag
compare_exact "upgrade-review-unknown-flag" "$no_ws" "$no_ws" upgrade review --bogus-flag
compare_exact "upgrade-ack-unknown-flag" "$no_ws" "$no_ws" upgrade ack --bogus-flag
compare_exact "upgrade-status-no-ws" "$no_ws" "$no_ws" upgrade status
compare_exact "upgrade-review-no-ws" "$no_ws" "$no_ws" upgrade review
compare_exact "upgrade-ack-no-ws" "$no_ws" "$no_ws" upgrade ack

# 2. Seed and clone two identical embedded workspaces.
seed_dir="$fixture_root/seed"
left_dir="$fixture_root/left"
right_dir="$fixture_root/right"
seed_workspace "$seed_dir" up
cp -a "$seed_dir" "$left_dir"
cp -a "$seed_dir" "$right_dir"

# 3. `bd upgrade status`: fresh, no-upgrade, upgraded, --json, BD_JSON_ENVELOPE=1, --readonly.
rm -f "$left_dir/.beads/.local_version" "$right_dir/.beads/.local_version"
compare_exact "status-fresh-human" "$left_dir" "$right_dir" upgrade status
assert_local_version "$left_dir" "1.2.1" "left status-fresh"
assert_local_version "$right_dir" "1.2.1" "right status-fresh"

compare_exact "status-same-human" "$left_dir" "$right_dir" upgrade status
compare_exact "status-same-json" "$left_dir" "$right_dir" upgrade status --json
compare_exact_env "status-same-json-env" "$left_dir" "$right_dir" "BD_JSON_ENVELOPE=1" upgrade status --json

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "status-upgraded-human" "$left_dir" "$right_dir" upgrade status
assert_local_version "$left_dir" "1.2.1" "left status-upgraded"
assert_local_version "$right_dir" "1.2.1" "right status-upgraded"

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "status-upgraded-json" "$left_dir" "$right_dir" upgrade status --json
assert_local_version "$right_dir" "1.2.1" "right status-upgraded-json"

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact_env "status-upgraded-json-env" "$left_dir" "$right_dir" "BD_JSON_ENVELOPE=1" upgrade status --json

# Strict --readonly must NOT read/report upgrade or mutate .local_version.
set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "status-readonly-human" "$left_dir" "$right_dir" --readonly upgrade status
assert_local_version "$left_dir" "1.1.0" "left status-readonly"
assert_local_version "$right_dir" "1.1.0" "right status-readonly"
compare_exact "status-readonly-json" "$left_dir" "$right_dir" --readonly upgrade status --json
assert_local_version "$right_dir" "1.1.0" "right status-readonly-json"

# 4. `bd upgrade review`: no-prev (human + --json quirk), upgraded human, upgraded --json (+ envelope), unknown prev.
set_local_version_both "1.2.1" "$left_dir" "$right_dir"
compare_exact "review-noprev-human" "$left_dir" "$right_dir" upgrade review
compare_exact "review-noprev-json-quirk" "$left_dir" "$right_dir" upgrade review --json

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "review-upgraded-human" "$left_dir" "$right_dir" upgrade review
assert_local_version "$right_dir" "1.2.1" "right review-upgraded-human"

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "review-upgraded-json" "$left_dir" "$right_dir" upgrade review --json

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact_env "review-upgraded-json-env" "$left_dir" "$right_dir" "BD_JSON_ENVELOPE=1" upgrade review --json

set_local_version_both "0.1.0" "$left_dir" "$right_dir"
compare_exact "review-unknown-old-json" "$left_dir" "$right_dir" upgrade review --json

# 5. `bd upgrade ack`: preserves metadata.json keys, human + --json, idempotent re-ack.
for side in "$left_dir" "$right_dir"; do
	tmp_meta="$fixture_root/meta.tmp.json"
	jq '. + {"deletions_retention_days": 7, "stale_closed_issues_days": 30} | del(.last_bd_version)' \
		"$side/.beads/metadata.json" >"$tmp_meta"
	mv "$tmp_meta" "$side/.beads/metadata.json"
done

compare_exact "ack-first-human" "$left_dir" "$right_dir" upgrade ack
diff -u "$left_dir/.beads/metadata.json" "$right_dir/.beads/metadata.json" || fail "ack-first metadata.json mismatch"
[[ "$(jq -er '.last_bd_version' "$right_dir/.beads/metadata.json")" == "1.2.1" ]] || fail "ack did not set last_bd_version"
[[ "$(jq -er '.deletions_retention_days' "$right_dir/.beads/metadata.json")" == "7" ]] || fail "ack dropped deletions_retention_days"
[[ "$(jq -er '.stale_closed_issues_days' "$right_dir/.beads/metadata.json")" == "30" ]] || fail "ack dropped stale_closed_issues_days"
[[ "$(jq -er '.project_id' "$right_dir/.beads/metadata.json")" == "$(jq -er '.project_id' "$seed_dir/.beads/metadata.json")" ]] || fail "ack altered project_id"

# Idempotent re-ack (human + --json).
compare_exact "ack-idempotent-human" "$left_dir" "$right_dir" upgrade ack
compare_exact "ack-idempotent-json" "$left_dir" "$right_dir" upgrade ack --json

# Ack upgrading from older last_bd_version in metadata.json (human + --json).
for side in "$left_dir" "$right_dir"; do
	tmp_meta="$fixture_root/meta.tmp.json"
	jq '.last_bd_version = "1.1.0"' "$side/.beads/metadata.json" >"$tmp_meta"
	mv "$tmp_meta" "$side/.beads/metadata.json"
done
compare_exact "ack-upgrade-human" "$left_dir" "$right_dir" upgrade ack
diff -u "$left_dir/.beads/metadata.json" "$right_dir/.beads/metadata.json" || fail "ack-upgrade metadata.json mismatch"

for side in "$left_dir" "$right_dir"; do
	tmp_meta="$fixture_root/meta.tmp.json"
	jq '.last_bd_version = "1.0.5"' "$side/.beads/metadata.json" >"$tmp_meta"
	mv "$tmp_meta" "$side/.beads/metadata.json"
done
compare_exact "ack-upgrade-json" "$left_dir" "$right_dir" upgrade ack --json
compare_exact_env "ack-upgrade-json-env" "$left_dir" "$right_dir" "BD_JSON_ENVELOPE=1" upgrade ack --json

# 6. Preview command non-consumption of `.local_version`.
empty_jsonl="$fixture_root/empty.jsonl"
: >"$empty_jsonl"
set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "preview-import-dryrun" "$left_dir" "$right_dir" import --dry-run -i "$empty_jsonl"
assert_local_version "$left_dir" "1.1.0" "left preview did not consume .local_version"
assert_local_version "$right_dir" "1.1.0" "right preview did not consume .local_version"
# Next non-preview command still sees the upgrade and consumes it.
compare_exact "post-preview-status" "$left_dir" "$right_dir" upgrade status
assert_local_version "$right_dir" "1.2.1" "post-preview status updated .local_version"

# 7. One-shot upgrade notification on `bd list --flat` and `bd ready` (human vs --json).
set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "list-flat-upgrade-notice" "$left_dir" "$right_dir" list --flat
grep -Fq "🔄 bd upgraded from v1.1.0 to v1.2.1 since last use" "$fixture_root/list-flat-upgrade-notice.right.out" \
	|| fail "list --flat missing one-shot upgrade notification"
# Second invocation does NOT repeat the notification.
compare_exact "list-flat-second-no-notice" "$left_dir" "$right_dir" list --flat
if grep -Fq "🔄 bd upgraded" "$fixture_root/list-flat-second-no-notice.right.out"; then
	fail "list --flat repeated upgrade notification on second run"
fi

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "ready-upgrade-notice" "$left_dir" "$right_dir" ready
grep -Fq "🔄 bd upgraded from v1.1.0 to v1.2.1 since last use" "$fixture_root/ready-upgrade-notice.right.out" \
	|| fail "ready missing one-shot upgrade notification"
compare_exact "ready-second-no-notice" "$left_dir" "$right_dir" ready
if grep -Fq "🔄 bd upgraded" "$fixture_root/ready-second-no-notice.right.out"; then
	fail "ready repeated upgrade notification on second run"
fi

# JSON output must never be polluted by upgrade notification text.
set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "list-json-no-notice" "$left_dir" "$right_dir" list --json
jq -e 'type == "array"' "$fixture_root/list-json-no-notice.right.out" >/dev/null || fail "list --json invalid JSON under upgrade"

set_local_version_both "1.1.0" "$left_dir" "$right_dir"
compare_exact "ready-json-no-notice" "$left_dir" "$right_dir" ready --json
jq -e 'type == "array"' "$fixture_root/ready-json-no-notice.right.out" >/dev/null || fail "ready --json invalid JSON under upgrade"

# 8. Embedded `local_metadata` downgrade guard (`bd_version_max = "2.0.0"`),
# read-only non-mutation parity, and explicit `bd migrate` forward version bump.
guard_left="$fixture_root/guard-left"
guard_right="$fixture_root/guard-right"
cp -a "$seed_dir" "$guard_left"
cp -a "$seed_dir" "$guard_right"

for side in "$guard_left" "$guard_right"; do
	"$fixture_sql" --no-commit "$side" <<'SQL'
REPLACE INTO local_metadata (`key`, value) VALUES ('bd_version', '1.1.0')
REPLACE INTO local_metadata (`key`, value) VALUES ('bd_version_max', '2.0.0')
SQL
done
set_local_version_both "1.1.0" "$guard_left" "$guard_right"
compare_exact "downgrade-guard-list-json" "$guard_left" "$guard_right" list --json
assert_local_version "$guard_left" "1.2.1" "left downgrade-guard .local_version"
assert_local_version "$guard_right" "1.2.1" "right downgrade-guard .local_version"

left_ver="$(query_local_metadata "$guard_left" "bd_version")"
right_ver="$(query_local_metadata "$guard_right" "bd_version")"
left_max="$(query_local_metadata "$guard_left" "bd_version_max")"
right_max="$(query_local_metadata "$guard_right" "bd_version_max")"
[[ "$left_ver" == "1.1.0" && "$right_ver" == "1.1.0" ]] \
	|| fail "downgrade guard failed: bd_version left=$left_ver right=$right_ver (want 1.1.0)"
[[ "$left_max" == "2.0.0" && "$right_max" == "2.0.0" ]] \
	|| fail "downgrade guard failed: bd_version_max left=$left_max right=$right_max (want 2.0.0)"

# Embedded read-only `bd list --json` updates `.local_version` without mutating
# `embeddeddolt` `local_metadata` (upstream `autoMigrateOnVersionBump` skips
# embedded workspaces because `<beadsDir>/dolt` does not exist).
for side in "$guard_left" "$guard_right"; do
	"$fixture_sql" --no-commit "$side" <<'SQL'
REPLACE INTO local_metadata (`key`, value) VALUES ('bd_version', '1.1.0')
REPLACE INTO local_metadata (`key`, value) VALUES ('bd_version_max', '1.1.0')
SQL
done
set_local_version_both "1.1.0" "$guard_left" "$guard_right"
compare_exact "embedded-list-no-reconcile" "$guard_left" "$guard_right" list --json
assert_local_version "$guard_left" "1.2.1" "left list-no-reconcile .local_version"
assert_local_version "$guard_right" "1.2.1" "right list-no-reconcile .local_version"

left_ver="$(query_local_metadata "$guard_left" "bd_version")"
right_ver="$(query_local_metadata "$guard_right" "bd_version")"
left_max="$(query_local_metadata "$guard_left" "bd_version_max")"
right_max="$(query_local_metadata "$guard_right" "bd_version_max")"
[[ "$left_ver" == "1.1.0" && "$right_ver" == "1.1.0" ]] \
	|| fail "embedded list unexpectedly mutated bd_version: left=$left_ver right=$right_ver (want 1.1.0)"
[[ "$left_max" == "1.1.0" && "$right_max" == "1.1.0" ]] \
	|| fail "embedded list unexpectedly mutated bd_version_max: left=$left_max right=$right_max (want 1.1.0)"

# Preview `bd migrate --dry-run` leaves both `.local_version` and `local_metadata` untouched.
set_local_version_both "1.1.0" "$guard_left" "$guard_right"
compare_exact "embedded-migrate-dryrun" "$guard_left" "$guard_right" migrate --dry-run
assert_local_version "$guard_left" "1.1.0" "left migrate-dryrun .local_version"
assert_local_version "$guard_right" "1.1.0" "right migrate-dryrun .local_version"
left_ver="$(query_local_metadata "$guard_left" "bd_version")"
right_ver="$(query_local_metadata "$guard_right" "bd_version")"
[[ "$left_ver" == "1.1.0" && "$right_ver" == "1.1.0" ]] \
	|| fail "migrate --dry-run mutated bd_version: left=$left_ver right=$right_ver (want 1.1.0)"

# Explicit writable `bd migrate` advances `local_metadata.bd_version` to 1.2.1 on both sides.
run_capture "$guard_left" "$fixture_root/embedded-migrate-forward.left.out" "$fixture_root/embedded-migrate-forward.left.err" "$fixture_root/embedded-migrate-forward.left.rc" "$upstream_bin" migrate
run_capture "$guard_right" "$fixture_root/embedded-migrate-forward.right.out" "$fixture_root/embedded-migrate-forward.right.err" "$fixture_root/embedded-migrate-forward.right.rc" "$bdhx_bin" migrate
[[ "$(cat "$fixture_root/embedded-migrate-forward.left.rc")" == "0" && "$(cat "$fixture_root/embedded-migrate-forward.right.rc")" == "0" ]] \
	|| fail "embedded migrate forward failed: left=$(cat "$fixture_root/embedded-migrate-forward.left.rc") right=$(cat "$fixture_root/embedded-migrate-forward.right.rc")"
grep -Fq "Updating Dolt schema version: 1.1.0 → 1.2.1" "$fixture_root/embedded-migrate-forward.left.out" \
	|| fail "upstream migrate missing version update line"
grep -Fq "Updating Dolt schema version: 1.1.0 → 1.2.1" "$fixture_root/embedded-migrate-forward.right.out" \
	|| fail "bdhx migrate missing version update line"
grep -Fq "✓ Version updated" "$fixture_root/embedded-migrate-forward.right.out" \
	|| fail "bdhx migrate missing Version updated confirmation"
assert_local_version "$guard_left" "1.2.1" "left migrate-forward .local_version"
assert_local_version "$guard_right" "1.2.1" "right migrate-forward .local_version"

left_ver="$(query_local_metadata "$guard_left" "bd_version")"
right_ver="$(query_local_metadata "$guard_right" "bd_version")"
left_max="$(query_local_metadata "$guard_left" "bd_version_max")"
right_max="$(query_local_metadata "$guard_right" "bd_version_max")"
[[ "$left_ver" == "1.2.1" && "$right_ver" == "1.2.1" ]] \
	|| fail "forward migrate failed: bd_version left=$left_ver right=$right_ver (want 1.2.1)"
[[ "$left_max" == "1.1.0" && "$right_max" == "1.1.0" ]] \
	|| fail "forward migrate unexpectedly altered bd_version_max: left=$left_max right=$right_max (want 1.1.0)"

# Subsequent `bd migrate` reports current version identically on both sides.
compare_exact "embedded-migrate-current" "$guard_left" "$guard_right" migrate

printf 'BeadsHX upgrade, version tracking & downgrade guard differential parity: PASS\n'
