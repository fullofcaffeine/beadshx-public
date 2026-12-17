#!/usr/bin/env bash
# End-to-end two-clone differential verification for BHX-M09-07:
# proves `bdhx comments add` matches `bd-upstream comments add` across help,
# argument/flag validation, text sources (positional, -f/--file, -f - stdin,
# verbatim trailing newlines), explicit -a/--author vs default actor,
# --readonly refusal, simple/partial/hierarchical/ambiguous/missing/wisp IDs,
# monotonic same-second ordering, --dolt-auto-commit batch deferral,
# cross-binary readback, and table-by-table `logical-state compare` (0 diffs).
#
# Usage: test-comments-add.sh [BDHX [ORACLE]]
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
candidate="${1:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
oracle="${2:-${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}}"
guard="$repository_root/scripts/beadshx/assert-disposable-workspace.sh"

for binary in "$candidate" "$oracle"; do
	if [[ ! -x "$binary" ]]; then
		printf 'required binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"
oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-comments-add.XXXXXX")"
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null
cleanup() {
	rm -rf -- "$work_root"
}
trap cleanup EXIT

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp" "$work_root/seed" "$work_root/inputs"
(
	cd "$repository_root"
	go build -mod=readonly -tags gms_pure_go -o "$work_root/bin/logical-state" ./scripts/beadshx/logical-state
)
logical_state="$work_root/bin/logical-state"

run_isolated() {
	local dir="$1"
	shift
	(
		cd "$dir"
		env -i PATH="$PATH" HOME="$work_root/home" XDG_CONFIG_HOME="$work_root/config" \
			TMPDIR="$work_root/tmp" TZ=UTC BEADS_TELEMETRY_DISABLED=1 BEADS_NO_AUTO_FLUSH=1 \
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=comment-tester "$@"
	)
}

touch "$work_root/seed/.beadshx-disposable-fixture"
"$guard" "$work_root/seed" >/dev/null
(
	cd "$work_root/seed"
	git init -q
	git config user.name fixture
	git config user.email fixture@example.invalid
)

# Seed simple, hierarchical (cafetera-o0sg dotted shape), ambiguous, and wisp issues.
run_isolated "$work_root/seed" "$oracle" init --prefix test --non-interactive --skip-agents --skip-hooks --quiet >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Simple comment target" --id test-a1b2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Hierarchical root" --id test-4vzs --type epic --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Hierarchical parent" --id test-4vzs.71 --type task --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Hierarchical grandchild" --id test-4vzs.71.1 --type task --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Ambiguous one" --id test-amb1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Ambiguous two" --id test-amb2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Wisp comment target" --id test-wisp-q7za --type task --ephemeral --json >/dev/null
"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"

cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

# Prepare verbatim file inputs (including leading/trailing newlines & UTF-8) and blank file.
printf '\nEvidence line 1\nLine 2 — café\n\n' >"$work_root/inputs/evidence.txt"
printf '   \n\t  \n' >"$work_root/inputs/blank.txt"
printf 'Piped from stdin\nsecond line\n' >"$work_root/inputs/stdin.txt"

compare_exact() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stderr:\n%s\ncandidate stderr:\n%s\n' "$(<"$work_root/$name.oracle.err")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" >&2; then
		printf 'FAIL %s: stdout differs\n' "$name" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.err" "$work_root/$name.candidate.err" >&2; then
		printf 'FAIL %s: stderr differs\n' "$name" >&2
		exit 1
	fi
}

compare_comment_json() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
	if [[ "$o_rc" -ne 0 || "$c_rc" -ne 0 ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stderr:\n%s\ncandidate stderr:\n%s\n' "$(<"$work_root/$name.oracle.err")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.err" "$work_root/$name.candidate.err" >&2; then
		printf 'FAIL %s: stderr differs\n' "$name" >&2
		exit 1
	fi
	# Compare exact key set and non-timestamp fields; verify id & RFC3339 UTC timestamp formats.
	python3 - "$name" "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" <<'PY'
import json, re, sys
from pathlib import Path

name, oracle_path, cand_path = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
o = json.loads(oracle_path.read_text())
c = json.loads(cand_path.read_text())
want_keys = ["author", "created_at", "id", "issue_id", "schema_version", "text"]
if list(o.keys()) != want_keys or list(c.keys()) != want_keys:
    raise SystemExit(f"FAIL {name}: keys mismatch oracle={list(o.keys())} candidate={list(c.keys())}")
for field in ("issue_id", "author", "text", "schema_version"):
    if o[field] != c[field]:
        raise SystemExit(f"FAIL {name}: field {field} mismatch oracle={o[field]!r} candidate={c[field]!r}")
uuid_re = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")
ts_re = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")
if not uuid_re.match(c["id"]):
    raise SystemExit(f"FAIL {name}: candidate id {c['id']!r} is not UUIDv5")
if not ts_re.match(c["created_at"]):
    raise SystemExit(f"FAIL {name}: candidate created_at {c['created_at']!r} is not whole-second RFC3339 UTC")
PY
}

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# 1. Exact help and usage/flag/text validation parity.
compare_exact help-flag comments add --help
compare_exact help-cmd help comments add
compare_exact missing-args comments add
compare_exact no-text-human comments add test-a1b2
compare_exact no-text-json comments add test-a1b2 --json
compare_exact blank-text-json comments add test-a1b2 "   " --json
compare_exact blank-file-json comments add test-a1b2 -f "$work_root/inputs/blank.txt" --json
compare_exact conflict-text-file-json comments add test-a1b2 "inline" -f "$work_root/inputs/evidence.txt" --json
compare_exact missing-file-json comments add test-a1b2 -f "$work_root/inputs/does-not-exist.txt" --json
compare_exact readonly-human --readonly comments add test-a1b2 "blocked"
compare_exact readonly-json --readonly comments add test-a1b2 "blocked" --json

# 2. Ambiguous and missing issue refusals leave zero writes.
compare_exact ambiguous-human comments add amb "denied"
compare_exact ambiguous-json comments add amb "denied" --json
compare_exact missing-id-human comments add test-missing "denied"
compare_exact missing-id-json comments add test-missing "denied" --json

# 3. Positional multi-word text (human + JSON) and rapid same-second ordering.
compare_exact pos-human comments add test-a1b2 first evidence line
compare_comment_json pos-rapid-2 comments add a1b "second rapid comment" --json
compare_comment_json pos-rapid-3 comments add test-a1b2 "third rapid comment" --json

# 4. File input (-f / --file=), verbatim newlines, explicit -a / --author=, and -f - stdin.
compare_comment_json file-short comments add test-4vzs.71.1 -f "$work_root/inputs/evidence.txt" -a reviewer-one --json
compare_comment_json file-long-eq comments add 4vzs.71.1 --file="$work_root/inputs/evidence.txt" --author=reviewer-two --json
# Flags placed before `add` and before `comments` (including grouped shorthands) must match Cobra exactly.
compare_comment_json author-before-add comments -a alice add test-a1b2 "author before add" --json
compare_comment_json author-before-comments -a bob comments add test-a1b2 "author before comments" --json
compare_comment_json author-grouped-before-add comments -acarol add test-a1b2 "grouped author before add" --json
compare_comment_json file-before-add comments -f "$work_root/inputs/evidence.txt" add test-4vzs.71.1 --json
compare_comment_json file-before-comments -f "$work_root/inputs/evidence.txt" comments add test-4vzs.71.1 --json
compare_comment_json file-eq-before-add comments -f="$work_root/inputs/evidence.txt" add test-4vzs.71.1 --json
compare_exact local-time-before-add comments --local-time add test-a1b2 "rejected flag" --json
o_rc=0; c_rc=0
run_isolated "$work_root/oracle-clone" "$oracle" comments add test-4vzs.71 -f - -a stdin-author --json <"$work_root/inputs/stdin.txt" >"$work_root/stdin.oracle.out" 2>"$work_root/stdin.oracle.err" || o_rc=$?
run_isolated "$work_root/candidate-clone" "$candidate" comments add test-4vzs.71 -f - -a stdin-author --json <"$work_root/inputs/stdin.txt" >"$work_root/stdin.candidate.out" 2>"$work_root/stdin.candidate.err" || c_rc=$?
if [[ "$o_rc" -ne 0 || "$c_rc" -ne 0 ]]; then
	printf 'FAIL stdin-file: exit code oracle=%d candidate=%d\n' "$o_rc" "$c_rc" >&2
	exit 1
fi
python3 - "$work_root/stdin.oracle.out" "$work_root/stdin.candidate.out" <<'PY'
import json, sys
from pathlib import Path
o = json.loads(Path(sys.argv[1]).read_text())
c = json.loads(Path(sys.argv[2]).read_text())
for f in ("issue_id", "author", "text"):
    assert o[f] == c[f], f"stdin mismatch on {f}: {o[f]!r} != {c[f]!r}"
PY

# 5. Wisp comment (partial wisp ID, routed to wisp_comments without Dolt version commit).
compare_comment_json wisp-comment comments add q7z "ephemeral evidence" --json

# 6. Batch auto-commit deferral on durable issue.
compare_comment_json batch-comment --dolt-auto-commit batch comments add test-4vzs "deferred commit comment" --json

# 7. Verify strict monotonic timestamps and exact ordered readback (including cross-binary!).
for target in test-a1b2 test-4vzs.71.1 test-4vzs.71 test-4vzs test-wisp-q7za; do
	run_isolated "$work_root/oracle-clone" "$oracle" comments "$target" --json >"$work_root/read-$target.oracle.json"
	run_isolated "$work_root/candidate-clone" "$candidate" comments "$target" --json >"$work_root/read-$target.candidate.json"
	# Cross-binary readback: oracle reads candidate's DB, candidate reads oracle's DB.
	run_isolated "$work_root/candidate-clone" "$oracle" comments "$target" --json >"$work_root/xread-$target.oracle-on-cand.json"
	run_isolated "$work_root/oracle-clone" "$candidate" comments "$target" --json >"$work_root/xread-$target.cand-on-oracle.json"
	diff -u "$work_root/read-$target.candidate.json" "$work_root/xread-$target.oracle-on-cand.json" >&2
	diff -u "$work_root/read-$target.oracle.json" "$work_root/xread-$target.cand-on-oracle.json" >&2
	python3 - "$target" "$work_root/read-$target.oracle.json" "$work_root/read-$target.candidate.json" <<'PY'
import json, sys
from pathlib import Path
target, o_path, c_path = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
o = json.loads(o_path.read_text())
c = json.loads(c_path.read_text())
assert len(o) == len(c) and len(c) > 0, f"{target}: count mismatch oracle={len(o)} cand={len(c)}"
prev_ts = ""
for idx, (oc, cc) in enumerate(zip(o, c)):
    for field in ("issue_id", "author", "text"):
        assert oc[field] == cc[field], f"{target}[{idx}].{field}: {oc[field]!r} != {cc[field]!r}"
    if prev_ts:
        assert cc["created_at"] > prev_ts, f"{target}[{idx}]: non-monotonic created_at {cc['created_at']} <= {prev_ts}"
    prev_ts = cc["created_at"]
PY
done

until_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

"$logical_state" export "$work_root/oracle-clone" >"$work_root/oracle.state.json"
"$logical_state" export "$work_root/candidate-clone" >"$work_root/candidate.state.json"
"$logical_state" compare \
	--rules commit-hash,run-time,derived-row-id,random-token \
	--baseline "$work_root/base.state.json" \
	--since "$since" \
	--until "$until_ts" \
	"$work_root/oracle.state.json" \
	"$work_root/candidate.state.json"

# 8. Routing parity regressions (BHX-M09-07 R2):
# (a) Unconfigured beads.role must emit upstream's role warning on local miss.
cp -a "$work_root/seed" "$work_root/oracle-norole"
cp -a "$work_root/seed" "$work_root/candidate-norole"
git -C "$work_root/oracle-norole" config --unset-all beads.role >/dev/null 2>&1 || true
git -C "$work_root/candidate-norole" config --unset-all beads.role >/dev/null 2>&1 || true
o_rc=0; c_rc=0
run_isolated "$work_root/oracle-norole" "$oracle" comments add test-missing "denied" >"$work_root/norole.oracle.out" 2>"$work_root/norole.oracle.err" || o_rc=$?
run_isolated "$work_root/candidate-norole" "$candidate" comments add test-missing "denied" >"$work_root/norole.candidate.out" 2>"$work_root/norole.candidate.err" || c_rc=$?
if [[ "$o_rc" -ne "$c_rc" ]]; then
	printf 'FAIL norole-missing: exit code oracle=%d candidate=%d\n' "$o_rc" "$c_rc" >&2
	exit 1
fi
diff -u "$work_root/norole.oracle.out" "$work_root/norole.candidate.out" >&2
diff -u "$work_root/norole.oracle.err" "$work_root/norole.candidate.err" >&2
grep -q "beads.role not configured" "$work_root/norole.candidate.err"

# (b) Cross-repo prefix route in .beads/routes.jsonl must trigger routed-lookup refusal, not NotFoundIssue.
cp -a "$work_root/seed" "$work_root/candidate-routed"
mkdir -p "$work_root/candidate-routed/rig/.beads"
printf '{"backend":"dolt","dolt_mode":"embedded","dolt_database":"rig"}\n' >"$work_root/candidate-routed/rig/.beads/metadata.json"
printf '{"prefix":"other-","path":"rig"}\n' >"$work_root/candidate-routed/.beads/routes.jsonl"
r_rc=0
run_isolated "$work_root/candidate-routed" "$candidate" comments add other-f1 "routed" >"$work_root/routed.out" 2>"$work_root/routed.err" || r_rc=$?
if [[ "$r_rc" -eq 0 ]]; then
	printf 'FAIL routed-refusal: expected non-zero exit for cross-repo routed comment\n' >&2
	exit 1
fi
want_routed_err="Error: comments add of an issue in another repository is not available yet in this build"
if [[ "$(<"$work_root/routed.err")" != "$want_routed_err" ]]; then
	printf 'FAIL routed-refusal: got:\n%s\nwant:\n%s\n' "$(<"$work_root/routed.err")" "$want_routed_err" >&2
	exit 1
fi

printf 'PASS test-comments-add.sh (exact CLI + pre-add flags + routing + monotonic ordering + cross-binary readback + logical-state 0 diffs)\n'
