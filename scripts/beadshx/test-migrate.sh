#!/usr/bin/env bash
# Two-clone differential parity suite for `bd migrate`, `bd migrate schema`,
# `bd migrate sync <branch>`, `--readonly`, `--force --dry-run`/`--inspect`
# conflict checks, `-C` repo-ID isolation (GH#4361), and live v50 -> v65 schema
# migration (`beadshx-m12-02`).
# Usage: test-migrate.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-migrate.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE BD_JSON_ENVELOPE BD_ALLOW_REMOTE_MIGRATE BD_SMART_GATE BD_IGNORE_SCHEMA_SKEW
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
	chmod -R u+rwx "$fixture_root" 2>/dev/null || true
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'migrate parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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

compare_pair() {
	local label="$1" dir_u="$2" dir_h="$3"
	shift 3
	local u_out="$fixture_root/${label}.u.out" u_err="$fixture_root/${label}.u.err"
	local h_out="$fixture_root/${label}.h.out" h_err="$fixture_root/${label}.h.err"
	local u_rc=0 h_rc=0
	(cd "$dir_u" && run_capture "$u_out" "$u_err" "$upstream_bin" "$@") || u_rc=$?
	(cd "$dir_h" && run_capture "$h_out" "$h_err" "$bdhx_bin" "$@") || h_rc=$?
	if [[ "$u_rc" != "$h_rc" ]]; then
		fail "$label: exit code mismatch (upstream=$u_rc, bdhx=$h_rc)\nupstream stderr:\n$(cat "$u_err")\nbdhx stderr:\n$(cat "$h_err")"
	fi
	if ! diff -u "$u_out" "$h_out"; then
		fail "$label: stdout mismatch"
	fi
	if ! diff -u "$u_err" "$h_err"; then
		fail "$label: stderr mismatch"
	fi
}

# 1. Exact --help parity for migrate, migrate schema, migrate sync.
help_dir="$fixture_root/help"
mkdir -p "$help_dir"
compare_pair "help-migrate" "$help_dir" "$help_dir" migrate --help
compare_pair "help-migrate-schema" "$help_dir" "$help_dir" migrate schema --help
compare_pair "help-migrate-sync" "$help_dir" "$help_dir" migrate sync --help

# 2. Initialize twin repos (clone U for upstream oracle, clone H for bdhx candidate).
clone_u="$fixture_root/clone-u"
clone_h="$fixture_root/clone-h"
init_git_repo "$clone_u"
init_git_repo "$clone_h"
git -C "$clone_u" remote add origin "https://example.invalid/org/migrate-fixture.git"
git -C "$clone_h" remote add origin "https://example.invalid/org/migrate-fixture.git"

(cd "$clone_u" && "$upstream_bin" init --prefix mg --quiet --skip-hooks --skip-agents </dev/null)
(cd "$clone_h" && "$upstream_bin" init --prefix mg --quiet --skip-hooks --skip-agents </dev/null)
(cd "$clone_u" && "$upstream_bin" create "Migrate parity item" --type task --quiet </dev/null)
(cd "$clone_h" && "$upstream_bin" create "Migrate parity item" --type task --quiet </dev/null)

# 3. --force + preview conflict parity (refused before store open).
compare_pair "force-dry-run" "$clone_u" "$clone_h" migrate --force --dry-run
compare_pair "force-inspect" "$clone_u" "$clone_h" migrate --force --inspect

# 4. Baseline current-state parity (human, shadowed --json quirk, and --format json).
compare_pair "migrate-current-human" "$clone_u" "$clone_h" migrate
compare_pair "migrate-current-shadow-json" "$clone_u" "$clone_h" migrate --json
compare_pair "migrate-current-json" "$clone_u" "$clone_h" migrate --format json
compare_pair "migrate-inspect-human" "$clone_u" "$clone_h" migrate --inspect
compare_pair "migrate-inspect-json" "$clone_u" "$clone_h" migrate --inspect --format json
compare_pair "migrate-schema-human" "$clone_u" "$clone_h" migrate schema
compare_pair "migrate-schema-json" "$clone_u" "$clone_h" migrate schema --format json

# 5. --readonly guards: mutating routes refuse, preview routes succeed.
compare_pair "migrate-readonly" "$clone_u" "$clone_h" migrate --readonly
compare_pair "migrate-schema-readonly" "$clone_u" "$clone_h" migrate schema --readonly
compare_pair "migrate-sync-readonly" "$clone_u" "$clone_h" migrate sync beads-sync --readonly
compare_pair "migrate-dry-run-readonly" "$clone_u" "$clone_h" migrate --dry-run --readonly --format json
compare_pair "migrate-inspect-readonly" "$clone_u" "$clone_h" migrate --inspect --readonly --format json
compare_pair "migrate-sync-dry-run-readonly" "$clone_u" "$clone_h" migrate sync beads-sync --dry-run --readonly --format json

# 6. `bd migrate sync <branch>`: invalid branch, dry-run, apply, and idempotent noop.
compare_pair "sync-invalid-human" "$clone_u" "$clone_h" migrate sync "bad branch"
compare_pair "sync-invalid-json" "$clone_u" "$clone_h" migrate sync "bad branch" --format json
compare_pair "sync-dry-run-human" "$clone_u" "$clone_h" migrate sync beads-sync --dry-run
compare_pair "sync-dry-run-json" "$clone_u" "$clone_h" migrate sync beads-sync --dry-run --format json
compare_pair "sync-apply-human" "$clone_u" "$clone_h" migrate sync beads-sync
compare_pair "sync-noop-human" "$clone_u" "$clone_h" migrate sync beads-sync
compare_pair "sync-noop-json" "$clone_u" "$clone_h" migrate sync beads-sync --format json
compare_pair "sync-change-json" "$clone_u" "$clone_h" migrate sync beads-sync-v2 --format json

# 7. `bd migrate --update-repo-id` parity + GH#4361 `-C` isolation + path-hash warning.
compare_pair "repo-id-dry-run-human" "$clone_u" "$clone_h" migrate --update-repo-id --dry-run
compare_pair "repo-id-dry-run-json" "$clone_u" "$clone_h" migrate --update-repo-id --dry-run --format json
compare_pair "repo-id-apply-json" "$clone_u" "$clone_h" migrate --update-repo-id --yes --format json

# Remove origin remote on both clones so new ID becomes path-derived; verify path-hash notice & JSON warning.
no_remote_u="$fixture_root/noremote-u"
no_remote_h="$fixture_root/noremote-h"
init_git_repo "$no_remote_u"
init_git_repo "$no_remote_h"
git -C "$no_remote_u" remote add origin "https://example.invalid/org/path-warn-fixture.git"
git -C "$no_remote_h" remote add origin "https://example.invalid/org/path-warn-fixture.git"
(cd "$no_remote_u" && "$upstream_bin" init --prefix pw --quiet --skip-hooks --skip-agents </dev/null)
(cd "$no_remote_h" && "$upstream_bin" init --prefix pw --quiet --skip-hooks --skip-agents </dev/null)
git -C "$no_remote_u" remote remove origin
git -C "$no_remote_h" remote remove origin

u_pw_out="$fixture_root/pw.u.out" u_pw_err="$fixture_root/pw.u.err"
h_pw_out="$fixture_root/pw.h.out" h_pw_err="$fixture_root/pw.h.err"
(cd "$no_remote_u" && run_capture "$u_pw_out" "$u_pw_err" "$upstream_bin" migrate --update-repo-id --yes --format json) || fail "upstream path-hash update failed"
(cd "$no_remote_h" && run_capture "$h_pw_out" "$h_pw_err" "$bdhx_bin" migrate --update-repo-id --yes --format json) || fail "bdhx path-hash update failed"
jq -er '.status == "success" and .repo_id_source == "path" and (.warning | contains("path hash"))' "$h_pw_out" >/dev/null || fail "missing path-hash warning in JSON"
diff -u "$u_pw_err" "$h_pw_err" || fail "path-hash stderr notice mismatch"

# GH#4361: running `bd -C <target> migrate --update-repo-id --dry-run --format json` from another repo uses target's repo_id.
target_from_self="$(cd "$clone_h" && "$bdhx_bin" migrate --update-repo-id --dry-run --format json </dev/null | jq -er '.new_repo_id')"
target_from_other="$(cd "$no_remote_h" && "$bdhx_bin" -C "$clone_h" migrate --update-repo-id --dry-run --format json </dev/null | jq -er '.new_repo_id')"
[[ "$target_from_self" == "$target_from_other" ]] || fail "GH#4361 regression: -C target repo_id ($target_from_other) != self ($target_from_self)"

# 8. Live v50 -> v65 schema migration (requires `dolt` CLI in PATH to construct historical v50 DB).
if command -v dolt >/dev/null 2>&1; then
	v50_repo="$fixture_root/v50-live"
	init_git_repo "$v50_repo"
	mkdir -p "$v50_repo/.beads/embeddeddolt/v50db"
	cat >"$v50_repo/.beads/metadata.json" <<'EOF'
{
  "database": "dolt",
  "backend": "dolt",
  "dolt_mode": "embedded",
  "dolt_database": "v50db"
}
EOF
	cat >"$v50_repo/.beads/config.yaml" <<'EOF'
issue-prefix: v50
EOF
	(
		cd "$v50_repo/.beads/embeddeddolt/v50db"
		dolt init --name "beads" --email "beads@local" >/dev/null
		dolt sql -q "CREATE TABLE IF NOT EXISTS schema_migrations (version INT PRIMARY KEY, applied_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, content_hash CHAR(64));" >/dev/null
		for f in "$repository_root"/internal/storage/schema/migrations/*.up.sql; do
			base="$(basename "$f")"
			ver="$((10#${base%%_*}))"
			if ((ver > 50)); then
				break
			fi
			dolt sql <"$f" >/dev/null
			hash="$(shasum -a 256 "$f" | awk '{print $1}')"
			dolt sql -q "INSERT IGNORE INTO schema_migrations (version, content_hash) VALUES ($ver, '$hash');" >/dev/null
		done
		dolt sql -q "REPLACE INTO config (\`key\`, value) VALUES ('issue_prefix', 'v50');" >/dev/null
		dolt sql -q "REPLACE INTO local_metadata (\`key\`, value) VALUES ('bd_version', '0.50.0');" >/dev/null
		dolt add -A >/dev/null
		dolt commit --allow-empty -m "seed v50 historical schema" >/dev/null
	)

	# First verify --readonly refuses behind DB cleanly before migrating.
	if run_capture "$fixture_root/v50-ro.out" "$fixture_root/v50-ro.err" "$bdhx_bin" -C "$v50_repo" list --readonly; then
		fail "v50 DB should refuse --readonly before migration"
	fi
	grep -q "database is at v50, binary expects v65" "$fixture_root/v50-ro.err" || fail "unexpected v50 --readonly error: $(cat "$fixture_root/v50-ro.err")"

	# Run `bdhx migrate schema --format json` -> auto-migrates v50 -> v65 and reports latest_version == 65.
	run_capture "$fixture_root/v50-mig.out" "$fixture_root/v50-mig.err" "$bdhx_bin" -C "$v50_repo" migrate schema --format json || fail "v50 -> v65 migrate schema failed: $(cat "$fixture_root/v50-mig.err")"
	jq -er '.latest_version == 65 and (.status == "applied" or .status == "current")' "$fixture_root/v50-mig.out" >/dev/null || fail "unexpected v50 migrate schema JSON: $(cat "$fixture_root/v50-mig.out")"

	# Verify resulting schema is at main:65, ignored:24, and upstream `bd` reads & writes cleanly!
	main_ver="$(cd "$v50_repo/.beads/embeddeddolt/v50db" && dolt sql -r csv -q "SELECT MAX(version) FROM schema_migrations;" | tail -n 1)"
	ign_ver="$(cd "$v50_repo/.beads/embeddeddolt/v50db" && dolt sql -r csv -q "SELECT MAX(version) FROM ignored_schema_migrations;" | tail -n 1)"
	[[ "$main_ver" == "65" ]] || fail "expected main schema version 65 after migration, got $main_ver"
	[[ "$ign_ver" == "24" ]] || fail "expected ignored schema version 24 after migration, got $ign_ver"

	created_v50="$(cd "$v50_repo" && "$upstream_bin" create "Post-migration upstream issue" --json </dev/null | jq -er '.id')" || fail "upstream create failed on bdhx-migrated v50->v65 DB"
	(cd "$v50_repo" && "$bdhx_bin" show "$created_v50" --json </dev/null | jq -er '.[0].title == "Post-migration upstream issue"' >/dev/null) || fail "bdhx show failed after v50->v65 migration"

	# Update stale bd_version (0.50.0 -> 1.2.1) via `bdhx migrate --format json` and verify dry-run + apply.
	run_capture "$fixture_root/v50-meta-dry.out" "$fixture_root/v50-meta-dry.err" "$bdhx_bin" -C "$v50_repo" migrate --dry-run --format json || fail "v50 metadata dry-run failed"
	jq -er '.dry_run == true and .needs_version_update == true and .current_version == "0.50.0" and .target_version == "1.2.1"' "$fixture_root/v50-meta-dry.out" >/dev/null || fail "unexpected metadata dry-run JSON"

	run_capture "$fixture_root/v50-meta-apply.out" "$fixture_root/v50-meta-apply.err" "$bdhx_bin" -C "$v50_repo" migrate --format json || fail "v50 metadata apply failed"
	jq -er '.status == "success" and .version == "1.2.1" and .version_updated == true' "$fixture_root/v50-meta-apply.out" >/dev/null || fail "unexpected metadata apply JSON"
fi

printf 'PASS: test-migrate.sh\n'
