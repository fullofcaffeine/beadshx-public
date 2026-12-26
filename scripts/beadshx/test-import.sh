#!/usr/bin/env bash
# Two-clone differential parity suite for `bd import` (`beadshx-m10-06`):
# compares `bd-upstream import` vs `bdhx import` on `--help`, CLI flags,
# redirected-stdin guard, empty file, `bd export | bd import -` round-trip
# (issues, wisps, labels, comments, dependencies, external deps, metadata,
# memories), `--dry-run`, `--readonly --dry-run` vs `--readonly`, `--dedup`,
# stale rejection + `--allow-stale`, same-second ties, 13-field diffing,
# orphan/missing-target deps, `_schema` + `tombstone` skipping, default
# `import.path`, `--json` / `BD_JSON_ENVELOPE=1`, and DB logical equality.
# Usage: test-import.sh [ORACLE [CANDIDATE]]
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
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-import.XXXXXX")"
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
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'import parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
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

seed_empty_workspace() {
	local dir="$1" prefix="${2:-imp}"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix "$prefix" --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
	)
}

seed_source_workspace() {
	local dir="$1"
	seed_empty_workspace "$dir" "imp"
	(
		cd "$dir"
		"$upstream_bin" --actor alice create "Priority zero critical" --id imp-p0 -t bug -p 0 \
			--description "Body with <tag> & café" --labels "alpha,beta" \
			--metadata '{"team":"core","count":2}' --json >/dev/null
		"$upstream_bin" --actor bob create "Blocked feature" --id imp-feat -t feature -p 1 \
			--design "Clean design" --acceptance "Tests pass" --notes "Initial note" --json >/dev/null
		"$upstream_bin" --actor carol create "No-history wisp" --id imp-nh --no-history --labels "nl" --json >/dev/null
		"$upstream_bin" --actor alice create "Ephemeral wisp" --id imp-wisp --ephemeral --labels "wl" --json >/dev/null
		"$upstream_bin" dep add imp-feat imp-p0 >/dev/null
		"$upstream_bin" dep add imp-p0 external:other:cap >/dev/null
		"$upstream_bin" comments add imp-p0 "First comment" >/dev/null
		"$upstream_bin" comments add imp-feat "Second comment" >/dev/null
		"$upstream_bin" remember "Remembered value" --key arch-note >/dev/null
		"$upstream_bin" remember "Second memory" --key ops-note >/dev/null
	)
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

run_capture_stdin() {
	local dir="$1" in_file="$2" out_file="$3" err_file="$4" rc_file="$5"
	shift 5
	local rc=0
	(cd "$dir" && "$@" <"$in_file") >"$out_file" 2>"$err_file" || rc=$?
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

compare_normalized() {
	local name="$1" left_dir="$2" right_dir="$3"
	shift 3
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	python3 - "$left_dir" "$right_dir" \
		"$fixture_root/$name.left.out" "$fixture_root/$name.right.out" \
		"$fixture_root/$name.left.err" "$fixture_root/$name.right.err" <<'PY'
from pathlib import Path
import os, sys

left_dir, right_dir = sys.argv[1], sys.argv[2]
roots = []
for raw in (left_dir, right_dir):
    for cand in (os.path.realpath(raw), os.path.normpath(raw), raw):
        if cand and cand not in roots:
            roots.append(cand)
roots.sort(key=len, reverse=True)
for f in sys.argv[3:]:
    p = Path(f)
    text = p.read_text(encoding="utf-8")
    for r in roots:
        text = text.replace(r, "<REPO>")
    p.write_text(text, encoding="utf-8")
PY
	assert_pair_equal "$name"
}

compare_stdin() {
	local name="$1" left_dir="$2" right_dir="$3" in_file="$4"
	shift 4
	run_capture_stdin "$left_dir" "$in_file" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture_stdin "$right_dir" "$in_file" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	assert_pair_equal "$name"
}

assert_logical_db_equal() {
	local name="$1" left_dir="$2" right_dir="$3"
	(cd "$left_dir" && "$upstream_bin" export --all --include-memories) | jq -c 'del(.row_lock)' >"$fixture_root/$name.db.left.jsonl"
	(cd "$right_dir" && "$upstream_bin" export --all --include-memories) | jq -c 'del(.row_lock)' >"$fixture_root/$name.db.right.jsonl"
	if ! diff -u "$fixture_root/$name.db.left.jsonl" "$fixture_root/$name.db.right.jsonl"; then
		fail "$name logical DB mismatch after import"
	fi
}

# 1. Exact --help and CLI flag parsing parity (no workspace needed).
no_ws_dir="$fixture_root/no-workspace"
mkdir -p "$no_ws_dir"
compare_exact "help-import" "$no_ws_dir" "$no_ws_dir" import --help
compare_exact "help-cmd-import" "$no_ws_dir" "$no_ws_dir" help import
compare_exact "flag-input-missing-arg" "$no_ws_dir" "$no_ws_dir" import -i
compare_exact "flag-dry-run-bogus" "$no_ws_dir" "$no_ws_dir" import --dry-run=bogus
compare_exact "flag-dedup-bogus" "$no_ws_dir" "$no_ws_dir" import --dedup=bogus
compare_exact "flag-allow-stale-bogus" "$no_ws_dir" "$no_ws_dir" import --allow-stale=bogus
compare_exact "flag-unknown" "$no_ws_dir" "$no_ws_dir" import --does-not-exist

# 2. Build a canonical exported snapshot from a seeded source workspace.
source_dir="$fixture_root/source"
seed_source_workspace "$source_dir"
snapshot_file="$fixture_root/snapshot.jsonl"
(cd "$source_dir" && "$upstream_bin" export --all --include-memories) >"$snapshot_file"

# 3. Create two identical empty destination clones.
empty_seed="$fixture_root/dest-seed"
left_dir="$fixture_root/left"
right_dir="$fixture_root/right"
seed_empty_workspace "$empty_seed" "imp"
cp -R "$empty_seed" "$left_dir"
cp -R "$empty_seed" "$right_dir"

# 4. Input resolution, conflict, missing file, redirected stdin, and empty-file parity.
compare_exact "conflict-input-positional-human" "$left_dir" "$right_dir" import -i a.jsonl b.jsonl
compare_exact "conflict-input-positional-json" "$left_dir" "$right_dir" import --json --input a.jsonl b.jsonl
compare_exact "missing-file-human" "$left_dir" "$right_dir" import does-not-exist.jsonl
compare_exact "missing-file-json" "$left_dir" "$right_dir" import --json does-not-exist.jsonl

pipe_guard_in="$fixture_root/pipe-guard.jsonl"
printf '{"title":"piped"}\n' >"$pipe_guard_in"
compare_stdin "redirected-stdin-guard-human" "$left_dir" "$right_dir" "$pipe_guard_in" import
compare_stdin "redirected-stdin-guard-json" "$left_dir" "$right_dir" "$pipe_guard_in" import --json

empty_file="$fixture_root/empty.jsonl"
: >"$empty_file"
compare_exact "empty-file-human" "$left_dir" "$right_dir" import "$empty_file"
compare_exact "empty-file-json" "$left_dir" "$right_dir" import --json "$empty_file"
compare_exact "empty-file-readonly" "$left_dir" "$right_dir" --readonly import "$empty_file"

# 5. --dry-run (including --readonly --dry-run) and --readonly refusal on write.
compare_stdin "dry-run-stdin-human" "$left_dir" "$right_dir" "$snapshot_file" import --dry-run -
compare_stdin "dry-run-stdin-json" "$left_dir" "$right_dir" "$snapshot_file" import --dry-run --json -
BD_JSON_ENVELOPE=1 compare_stdin "dry-run-stdin-envelope" "$left_dir" "$right_dir" "$snapshot_file" import --dry-run --json -
compare_exact "readonly-dry-run" "$left_dir" "$right_dir" --readonly import --dry-run "$snapshot_file"
compare_exact "readonly-write-refused-human" "$left_dir" "$right_dir" --readonly import "$snapshot_file"
compare_exact "readonly-write-refused-json" "$left_dir" "$right_dir" --readonly import --json "$snapshot_file"

# Ensure --dry-run and --readonly left both clones clean.
assert_logical_db_equal "after-dry-run" "$left_dir" "$right_dir"

# 6. Full round-trip: `bd export | bd import -` (issues, wisps, labels, comments, deps, memories).
compare_stdin "roundtrip-stdin-human" "$left_dir" "$right_dir" "$snapshot_file" import -
assert_logical_db_equal "after-roundtrip" "$left_dir" "$right_dir"

# Re-running the exact same import converges cleanly (idempotent upsert + nothing to commit).
compare_exact "reimport-idempotent-json" "$left_dir" "$right_dir" import --json -i "$snapshot_file"
assert_logical_db_equal "after-reimport" "$left_dir" "$right_dir"

# 7. --dedup (case-insensitive match against open issue; closed title is allowed).
dedup_file="$fixture_root/dedup.jsonl"
cat >"$dedup_file" <<'EOF'
{"_schema":"beads-jsonl/1","_dolt_branch":"main","_sort":"stable-v1"}
{"id":"imp-tomb","title":"Skipped tombstone","status":"tombstone"}
{"id":"imp-dup1","title":"priority zero critical","status":"open","priority":2,"issue_type":"task","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T10:00:00Z"}
{"id":"imp-fresh","title":"Brand new unique issue","status":"open","priority":2,"issue_type":"task","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T10:00:00Z","dependencies":[{"issue_id":"imp-fresh","depends_on_id":"imp-missing-target","type":"blocks"}]}
EOF
compare_exact "dedup-and-orphan-dep-human" "$left_dir" "$right_dir" import --dedup "$dedup_file"
assert_logical_db_equal "after-dedup" "$left_dir" "$right_dir"

# 8. Stale rejection, same-second tie handling, newer update 13-field diff, and --allow-stale restore.
guard_seed="$fixture_root/guard-seed.jsonl"
cat >"$guard_seed" <<'EOF'
{"id":"imp-g1","title":"Guard Base 1","description":"v1","status":"open","priority":2,"issue_type":"task","assignee":"alice","notes":"keep me","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T12:00:00Z"}
{"id":"imp-g2","title":"Guard Base 2","description":"v1","status":"open","priority":2,"issue_type":"task","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T12:00:00Z"}
{"id":"imp-g3","title":"Guard Base 3","description":"v1","status":"open","priority":2,"issue_type":"task","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T12:00:00Z"}
EOF
compare_exact "guard-seed-import" "$left_dir" "$right_dir" import "$guard_seed"

guard_update="$fixture_root/guard-update.jsonl"
cat >"$guard_update" <<'EOF'
{"id":"imp-g1","title":"Stale Overwrite Attempt","description":"old","status":"open","priority":3,"issue_type":"task","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T11:00:00Z"}
{"id":"imp-g2","title":"Same-Second Tie Different Title","description":"tie","status":"open","priority":1,"issue_type":"task","labels":["tie-merged-label"],"created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T12:00:00Z"}
{"id":"imp-g3","title":"Newer Updated Title","description":"v2","status":"in_progress","priority":0,"issue_type":"bug","assignee":"bob","notes":"","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T13:00:00Z"}
EOF
compare_exact "stale-tie-newer-dryrun-json" "$left_dir" "$right_dir" import --dry-run --json "$guard_update"
compare_exact "stale-tie-newer-human" "$left_dir" "$right_dir" import "$guard_update"
assert_logical_db_equal "after-stale-tie-newer" "$left_dir" "$right_dir"

# --allow-stale restores the older snapshot row.
stale_restore="$fixture_root/stale-restore.jsonl"
cat >"$stale_restore" <<'EOF'
{"id":"imp-g1","title":"Restored Older Snapshot","description":"restored","status":"open","priority":4,"issue_type":"chore","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T11:00:00Z"}
EOF
compare_exact "allow-stale-json" "$left_dir" "$right_dir" import --allow-stale --json "$stale_restore"
assert_logical_db_equal "after-allow-stale" "$left_dir" "$right_dir"

# 9. Configured import.path default resolution (bare `bd import` with /dev/null stdin).
printf '\nimport:\n  path: "custom-import.jsonl"\n' >>"$left_dir/.beads/config.yaml"
printf '\nimport:\n  path: "custom-import.jsonl"\n' >>"$right_dir/.beads/config.yaml"
cat >"$left_dir/.beads/custom-import.jsonl" <<'EOF'
{"id":"imp-cfg","title":"Imported via import.path","status":"open","priority":2,"issue_type":"task","created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T10:00:00Z"}
EOF
cp "$left_dir/.beads/custom-import.jsonl" "$right_dir/.beads/custom-import.jsonl"
compare_normalized "configured-import-path-json" "$left_dir" "$right_dir" import --json
assert_logical_db_equal "after-configured-import-path" "$left_dir" "$right_dir"

# 10. Chunked (>250 rows) import with an ID-less issue in chunk 1 carrying a forward
# deferred `related` dependency onto an issue in chunk 2: must NOT mint a phantom
# duplicate issue in Phase 2, and must wire the edge onto the Phase-1 generated ID.
chunk_seed="$fixture_root/chunk-seed"
chunk_left="$fixture_root/chunk-left"
chunk_right="$fixture_root/chunk-right"
seed_empty_workspace "$chunk_seed" "chk"
cp -R "$chunk_seed" "$chunk_left"
cp -R "$chunk_seed" "$chunk_right"
chunk_file="$fixture_root/chunk-252.jsonl"
python3 - "$chunk_file" <<'PY'
import json, pathlib, sys

out = pathlib.Path(sys.argv[1])
lines = []
# Row 0: ID-less issue with a forward `related` dep targeting chk-251 in chunk 2.
lines.append(json.dumps({
    "title": "ID-less deferred source",
    "status": "open",
    "priority": 2,
    "issue_type": "task",
    "created_at": "2026-04-02T10:00:00Z",
    "updated_at": "2026-04-02T10:00:00Z",
    "dependencies": [{"depends_on_id": "chk-251", "type": "related"}],
}))
for i in range(1, 252):
    lines.append(json.dumps({
        "id": f"chk-{i}",
        "title": f"Chunk filler {i}",
        "status": "open",
        "priority": 2,
        "issue_type": "task",
        "created_at": "2026-04-02T10:00:00Z",
        "updated_at": "2026-04-02T10:00:00Z",
    }))
out.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

run_capture "$chunk_left" "$fixture_root/chunk.left.out" "$fixture_root/chunk.left.err" "$fixture_root/chunk.left.rc" "$upstream_bin" import --json "$chunk_file"
run_capture "$chunk_right" "$fixture_root/chunk.right.out" "$fixture_root/chunk.right.err" "$fixture_root/chunk.right.rc" "$bdhx_bin" import --json "$chunk_file"
[[ "$(cat "$fixture_root/chunk.left.rc")" == "0" && "$(cat "$fixture_root/chunk.right.rc")" == "0" ]] || fail "chunked import exited non-zero"
python3 - "$chunk_left" "$chunk_right" "$upstream_bin" "$fixture_root/chunk.right.out" <<'PY'
import json, subprocess, sys

left_dir, right_dir, upstream, right_json_path = sys.argv[1:5]
right_summary = json.loads(open(right_json_path, encoding="utf-8").read())
if right_summary.get("created") != 252:
    sys.exit(f"expected created=252, got {right_summary.get('created')}")
if len(right_summary.get("ids", [])) != 252:
    sys.exit(f"expected 252 ids, got {len(right_summary.get('ids', []))}")
gen_id = right_summary["ids"][0]
if not gen_id.startswith("chk-"):
    sys.exit(f"unexpected generated ID: {gen_id}")

def load_export(d):
    raw = subprocess.check_output([upstream, "export", "--all"], cwd=d, text=True)
    return [json.loads(line) for line in raw.splitlines() if line.strip() and not line.startswith('{"_schema"')]

left_rows = load_export(left_dir)
right_rows = load_export(right_dir)
if len(left_rows) != 252 or len(right_rows) != 252:
    sys.exit(f"expected 252 exported rows (no phantom duplicate), got left={len(left_rows)} right={len(right_rows)}")
right_gen = [r for r in right_rows if r["id"] == gen_id]
if len(right_gen) != 1:
    sys.exit(f"missing generated row {gen_id}")
deps = right_gen[0].get("dependencies") or []
if not any(d.get("issue_id") == gen_id and d.get("depends_on_id") == "chk-251" and d.get("type") == "related" for d in deps):
    sys.exit(f"missing deferred related dep on {gen_id} -> chk-251: {deps}")
PY

# 11. Malformed JSONL type mismatch on non-persisted types.Issue tags fails with exit 1 matching upstream.
bad_tag_file="$fixture_root/bad-source-formula.jsonl"
printf '{"id":"imp-bad-sf","title":"Bad tag","source_formula":123}\n' >"$bad_tag_file"
run_capture "$left_dir" "$fixture_root/bad-sf.left.out" "$fixture_root/bad-sf.left.err" "$fixture_root/bad-sf.left.rc" "$upstream_bin" import "$bad_tag_file"
run_capture "$right_dir" "$fixture_root/bad-sf.right.out" "$fixture_root/bad-sf.right.err" "$fixture_root/bad-sf.right.rc" "$bdhx_bin" import "$bad_tag_file"
[[ "$(cat "$fixture_root/bad-sf.left.rc")" == "1" && "$(cat "$fixture_root/bad-sf.right.rc")" == "1" ]] || fail "malformed source_formula must exit 1"

printf 'BeadsHX import differential parity: PASS\n'
