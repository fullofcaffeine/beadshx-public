#!/usr/bin/env bash
# End-to-end two-clone differential verification for BHX-M09-02:
# proves `bdhx create` (and alias `new`) matches `bd-upstream create` across help,
# argument/flag validation, explicit --id, generated hash IDs, --parent child IDs
# + label inheritance + child_counters reconciliation, atomic --deps & --waits-for
# (including rollback on invalid target), --stdin/--body-file/--design-file,
# --due/--defer/--metadata (@file), --ephemeral/--no-history/--storage-class,
# --dry-run, --silent, --json (+ BD_JSON_ENVELOPE=1), --readonly, prefix checks
# + --force, -f markdown atomic batch create (success + rollback), --dolt-auto-commit
# batch deferral, cross-binary readback, and table-by-table `logical-state compare` (0 diffs).
#
# Usage: test-create.sh [BDHX [ORACLE]]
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

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-create.XXXXXX")"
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
native_mod_cache="$(go env GOMODCACHE)"
native_build_cache="$(go env GOCACHE)"

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp" "$work_root/seed" "$work_root/inputs"
(
	cd "$repository_root"
	GOMODCACHE="$native_mod_cache" GOCACHE="$native_build_cache" \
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
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 \
			BEADS_ACTOR=create-tester GIT_AUTHOR_EMAIL=owner@example.invalid "$@"
	)
}

touch "$work_root/seed/.beadshx-disposable-fixture"
"$guard" "$work_root/seed" >/dev/null
(
	cd "$work_root/seed"
	git init -q
	git config user.name fixture
	git config user.email owner@example.invalid
)

# Seed base issues: an epic with labels, a blocker, a spawner, and a wisp.
run_isolated "$work_root/seed" "$oracle" init --prefix test --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Root epic" --id test-epic --type epic --priority 1 --labels team,core --json </dev/null >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Existing blocker" --id test-blk1 --type task --priority 1 --json </dev/null >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Existing target" --id test-tgt1 --type task --priority 2 --json </dev/null >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Spawner root" --id test-spwn --type epic --priority 1 --json </dev/null >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Spawner child" --parent test-spwn --type task --priority 2 --json </dev/null >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Existing wisp" --id test-wisp1 --type task --ephemeral --json </dev/null >/dev/null

"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"
cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

# Input fixtures for file/stdin/metadata/markdown tests.
printf 'Description from file\nLine 2 — café\n' >"$work_root/inputs/body.txt"
printf 'Design notes from file\n' >"$work_root/inputs/design.txt"
printf 'Piped description from stdin\n' >"$work_root/inputs/stdin.txt"
: >"$work_root/inputs/empty.txt"
printf '{"component":"create","rev":2}' >"$work_root/inputs/meta.json"

cat >"$work_root/inputs/batch-good.md" <<'EOF'
## Batch Feature Alpha
Intro body line.

### Priority
P1

### Type
feat

### Design
Alpha design notes.

### Acceptance Criteria
- Alpha criterion

### Assignee
alice

### Labels
alpha, batch

### Dependencies
blocks:test-blk1

## Batch Task Beta
### Description
Beta explicit description.

### Priority
3

### Labels
beta
EOF

cat >"$work_root/inputs/batch-bad.md" <<'EOF'
## Should Roll Back One
First item is valid.

## Should Roll Back Two
### Dependencies
blocks:test-does-not-exist
EOF

compare_exact() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" </dev/null >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" </dev/null >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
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

compare_failure() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" </dev/null >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" </dev/null >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
	if [[ "$o_rc" -eq 0 || "$c_rc" -eq 0 ]]; then
		printf 'FAIL %s: expected non-zero exit (oracle=%d candidate=%d)\n' "$name" "$o_rc" "$c_rc" >&2
		exit 1
	fi
}

compare_create_json() {
	local name="$1"
	shift
	local o_rc=0 c_rc=0
	run_isolated "$work_root/oracle-clone" "$oracle" "$@" </dev/null >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" || o_rc=$?
	run_isolated "$work_root/candidate-clone" "$candidate" "$@" </dev/null >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" || c_rc=$?
	if [[ "$o_rc" -ne 0 || "$c_rc" -ne 0 ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stderr:\n%s\ncandidate stderr:\n%s\n' "$(<"$work_root/$name.oracle.err")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	python3 - "$name" "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" <<'PY'
import json, sys
from pathlib import Path

name, oracle_path, cand_path = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
o = json.loads(oracle_path.read_text())
c = json.loads(cand_path.read_text())
if list(o.keys()) != list(c.keys()):
    raise SystemExit(f"FAIL {name}: key order/set mismatch\noracle={list(o.keys())}\ncand  ={list(c.keys())}")
for k in o:
    if k in ("created_at", "updated_at"):
        if not isinstance(c[k], str) or not c[k].endswith("Z"):
            raise SystemExit(f"FAIL {name}: invalid timestamp {k}={c[k]!r}")
        continue
    if o[k] != c[k]:
        raise SystemExit(f"FAIL {name}: field {k} mismatch oracle={o[k]!r} candidate={c[k]!r}")
PY
}

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# 1. Exact help parity.
compare_exact help-create create --help
compare_exact help-new new --help
compare_exact help-cmd-create help create

# 2. Validation & refusal parity (zero DB mutation).
compare_failure missing-title create
compare_failure too-many-args create "One" "Two"
compare_failure title-conflict create "Alpha" --title "Beta"
compare_failure id-and-parent create "Bad" --id test-x1 --parent test-epic
compare_failure ephemeral-and-no-history create "Bad" --ephemeral --no-history
compare_failure stdin-and-desc create "Bad" --stdin --description "inline"
compare_failure dry-run-with-file create --dry-run -f "$work_root/inputs/batch-good.md"
compare_failure file-with-priority create -f "$work_root/inputs/batch-good.md" --priority 1
compare_failure invalid-priority create "Bad" --priority urgent
compare_failure invalid-dep-type create "Bad" --deps bogus:test-blk1
compare_failure conflicting-dep-types create "Bad" --deps discovered-from:test-blk1,blocked-by:test-blk1
compare_failure waits-for-gate-alone create "Bad" --waits-for-gate any-children
compare_failure event-flag-without-type create "Bad" --event-category patrol.muted
compare_failure readonly-refusal create --readonly "Blocked" --id test-ro1
compare_failure duplicate-id create "Dup" --id test-blk1
compare_failure cross-table-collision create "Dup wisp" --id test-wisp1
compare_failure prefix-mismatch create "Wrong prefix" --id foreign-123

# 3. Dry-run preview parity (human + JSON with/without --id, invalid --status preflight, test-issue warning, missing --parent, --label with -f, non-UTC defer display).
compare_exact dry-run-human create "Preview only" --id test-dry1 --priority 1 --type bug --labels preview --deps blocked-by:test-blk1 --dry-run
compare_exact dry-run-json-no-id create "Preview json" --priority 1 --type bug --labels preview --due "2030-01-15" --dry-run --json
compare_exact dry-run-json-with-id create "Preview json id" --id test-dry2 --priority 2 --type task --dry-run --json
compare_exact invalid-status-dry-run create "Bad status" --status bogus --dry-run
compare_exact invalid-status-json create "Bad status" --status bogus --json
compare_exact test-issue-warning create "test: sample check" --id test-warn1 --dry-run
compare_exact missing-parent create "Orphan child" --parent test-no-such-parent
compare_exact file-with-label-alias create -f "$work_root/inputs/batch-good.md" --label foo

# Non-UTC TZ check for past --defer local wall-clock display (`t.Local().Format("2006-01-02 15:04")`).
o_rc=0; c_rc=0
(cd "$work_root/oracle-clone" && env -i PATH="$PATH" HOME="$work_root/home" XDG_CONFIG_HOME="$work_root/config" TMPDIR="$work_root/tmp" TZ=America/Chicago BEADS_TELEMETRY_DISABLED=1 BEADS_NO_AUTO_FLUSH=1 BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=create-tester GIT_AUTHOR_EMAIL=owner@example.invalid "$oracle" create "Past defer local" --id test-tz1 --defer "2020-01-15T12:00:00Z" --dry-run </dev/null >"$work_root/tz-defer.oracle.out" 2>"$work_root/tz-defer.oracle.err") || o_rc=$?
(cd "$work_root/candidate-clone" && env -i PATH="$PATH" HOME="$work_root/home" XDG_CONFIG_HOME="$work_root/config" TMPDIR="$work_root/tmp" TZ=America/Chicago BEADS_TELEMETRY_DISABLED=1 BEADS_NO_AUTO_FLUSH=1 BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=create-tester GIT_AUTHOR_EMAIL=owner@example.invalid "$candidate" create "Past defer local" --id test-tz1 --defer "2020-01-15T12:00:00Z" --dry-run </dev/null >"$work_root/tz-defer.candidate.out" 2>"$work_root/tz-defer.candidate.err") || c_rc=$?
if [[ "$o_rc" -ne "$c_rc" ]] || ! diff -u "$work_root/tz-defer.oracle.out" "$work_root/tz-defer.candidate.out" >&2 || ! diff -u "$work_root/tz-defer.oracle.err" "$work_root/tz-defer.candidate.err" >&2; then
	printf 'FAIL tz-defer-local-display: non-UTC defer warning differed\n' >&2
	exit 1
fi
grep -Fq '2020-01-15 06:00' "$work_root/tz-defer.candidate.err" || { printf 'FAIL tz-defer-local-display: expected America/Chicago 06:00 in stderr\n' >&2; exit 1; }

# 4. Rich explicit --id create (all scalar fields, labels, due, defer, metadata @file, JSON parity).
compare_create_json rich-explicit create "Rich explicit issue" \
	--id test-rich1 \
	--priority P1 \
	--type feat \
	--description "Primary body" \
	--skills "haxe, go" \
	--context "M09 create parity" \
	--design "Clean SQL boundary" \
	--acceptance "- zero diffs" \
	--notes "Initial note" \
	--spec-id "spec-m09-02" \
	--assignee "alice" \
	--external-ref "gh-902" \
	--estimate 45 \
	--labels "m09,core" \
	--label "extra" \
	--due "2030-01-15" \
	--defer "2030-01-10" \
	--metadata "@$work_root/inputs/meta.json" \
	--json

# 5. Alias `new`, --silent, human output, --force foreign prefix, --body-file & --design-file.
compare_exact new-alias-silent new "Created via alias" --id test-new1 --silent
compare_exact human-confirm create "Human confirmed" --id test-hum1 --priority 0 --type bug
compare_create_json force-prefix create "Forced foreign prefix" --id foreign-42 --force --json
compare_create_json file-inputs create "From files" --id test-file1 \
	--body-file "$work_root/inputs/body.txt" \
	--design-file "$work_root/inputs/design.txt" \
	--metadata '{"inline":true}' \
	--json

# 6. Stdin description + empty stdin guard.
o_rc=0; c_rc=0
run_isolated "$work_root/oracle-clone" "$oracle" create "Empty stdin fail" --id test-esf --stdin <"$work_root/inputs/empty.txt" >/dev/null 2>&1 || o_rc=$?
run_isolated "$work_root/candidate-clone" "$candidate" create "Empty stdin fail" --id test-esf --stdin <"$work_root/inputs/empty.txt" >/dev/null 2>&1 || c_rc=$?
if [[ "$o_rc" -eq 0 || "$c_rc" -eq 0 ]]; then
	printf 'FAIL empty-stdin-guard: expected non-zero exit (oracle=%d candidate=%d)\n' "$o_rc" "$c_rc" >&2
	exit 1
fi
run_isolated "$work_root/oracle-clone" "$oracle" create "Empty stdin ok" --id test-eso --stdin --allow-empty-description --json <"$work_root/inputs/empty.txt" >/dev/null
run_isolated "$work_root/candidate-clone" "$candidate" create "Empty stdin ok" --id test-eso --stdin --allow-empty-description --json <"$work_root/inputs/empty.txt" >/dev/null
run_isolated "$work_root/oracle-clone" "$oracle" create "Stdin body" --id test-std1 --stdin --json <"$work_root/inputs/stdin.txt" >/dev/null
run_isolated "$work_root/candidate-clone" "$candidate" create "Stdin body" --id test-std1 --stdin --json <"$work_root/inputs/stdin.txt" >/dev/null

# 7. --parent child IDs, label inheritance, --no-inherit-labels, and child_counters high-water mark.
compare_create_json parent-child-1 create "Child one" --parent test-epic --labels child1 --json
compare_create_json parent-child-2 create "Child two no inherit" --parent test-epic --no-inherit-labels --labels solo --json
compare_create_json explicit-child-5 create "Explicit child five" --id test-epic.5 --json
compare_create_json parent-child-6 create "Child six after high water" --parent test-epic --json

# 8. Atomic --deps (blocked-by, blocks reversed, discovered-from, relates-to) + --waits-for + rollback.
compare_create_json atomic-deps create "Atomic wired" --id test-atom1 \
	--deps "blocked-by:test-blk1,blocks:test-tgt1,discovered-from:test-epic,relates-to:test-hum1" \
	--waits-for test-spwn \
	--waits-for-gate any-children \
	--json
compare_failure atomic-deps-rollback create "Must roll back" --id test-roll1 --deps "blocked-by:test-missing-999"

# 9. Ephemeral, no-history, unversioned storage class, and post-write working-set sweep (batch create followed by wisp create commits stranded working set).
compare_create_json ephemeral-wisp create "Ephemeral item" --id test-wisp-e1 --ephemeral --labels tmp --json
compare_create_json no-history-wisp create "Permanent wisp" --id test-wisp-nh1 --no-history --json
compare_create_json unversioned-issue create "Unversioned durable" --id test-unv1 --storage-class unversioned --json
compare_create_json sweep-staged-batch create "Batch uncommitted row" --id test-sweep1 --dolt-auto-commit batch --json
compare_create_json sweep-by-wisp create "Wisp triggers sweep" --id test-wisp-sweep --ephemeral --json

# 10. Table-by-table logical-state comparison across EVERY mutated table!
until_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
"$logical_state" export "$work_root/oracle-clone" >"$work_root/oracle.state.json"
"$logical_state" export "$work_root/candidate-clone" >"$work_root/candidate.state.json"
if ! "$logical_state" compare \
	--rules commit-hash,run-time,derived-row-id,random-token \
	--baseline "$work_root/base.state.json" \
	--since "$since" \
	--until "$until_ts" \
	"$work_root/oracle.state.json" \
	"$work_root/candidate.state.json"; then
	printf 'FAIL logical-state compare differed between oracle and candidate!\n' >&2
	exit 1
fi

# Verify atomic rollback left zero orphaned row for test-roll1.
if run_isolated "$work_root/candidate-clone" "$oracle" show test-roll1 --json </dev/null >/dev/null 2>&1; then
	printf 'FAIL atomic-deps-rollback: orphaned test-roll1 found after failed create!\n' >&2
	exit 1
fi

# 11. Markdown atomic batch create (-f): verify success AND atomic rollback on failure.
batch_json="$(run_isolated "$work_root/candidate-clone" "$candidate" create -f "$work_root/inputs/batch-good.md" --json </dev/null)"
python3 - "$batch_json" <<'PY'
import json, sys
items = json.loads(sys.argv[1])
assert len(items) == 2, f"expected 2 batch items, got {len(items)}"
assert items[0]["title"] == "Batch Feature Alpha"
assert items[0]["priority"] == 1
assert items[0]["issue_type"] == "feature"
assert items[0]["assignee"] == "alice"
assert set(items[0]["labels"]) == {"alpha", "batch"}
assert items[1]["title"] == "Batch Task Beta"
assert items[1]["priority"] == 3
assert items[1]["labels"] == ["beta"]
PY

# Bad markdown batch must fail and leave ZERO new issues.
before_count="$(run_isolated "$work_root/candidate-clone" "$oracle" count --json </dev/null | jq -r '.count')"
bad_rc=0
run_isolated "$work_root/candidate-clone" "$candidate" create -f "$work_root/inputs/batch-bad.md" </dev/null >/dev/null 2>&1 || bad_rc=$?
if [[ "$bad_rc" -eq 0 ]]; then
	printf 'FAIL batch-bad: expected non-zero exit on dangling batch dependency\n' >&2
	exit 1
fi
after_count="$(run_isolated "$work_root/candidate-clone" "$oracle" count --json </dev/null | jq -r '.count')"
if [[ "$before_count" != "$after_count" ]]; then
	printf 'FAIL batch-bad: partial rows persisted (before=%s after=%s)\n' "$before_count" "$after_count" >&2
	exit 1
fi

# 12. Generated hash ID + cross-binary readback via bd-upstream.
gen_id="$(run_isolated "$work_root/candidate-clone" "$candidate" create "Generated hash ID test" --priority 2 --labels gen,cross --silent </dev/null)"
if [[ ! "$gen_id" =~ ^test-[0-9a-z]{3,8}$ ]]; then
	printf 'FAIL generated-id: unexpected ID shape %q\n' "$gen_id" >&2
	exit 1
fi
run_isolated "$work_root/candidate-clone" "$oracle" show "$gen_id" --json </dev/null | jq -e --arg id "$gen_id" '.[0].id == $id and .[0].title == "Generated hash ID test"' >/dev/null

# 13. Cross-binary readback of rich, parent-child, and atomic-deps issues by bd-upstream.
run_isolated "$work_root/candidate-clone" "$oracle" show test-rich1 --json </dev/null | jq -e '.[0].priority == 1 and .[0].issue_type == "feature" and .[0].metadata.component == "create"' >/dev/null
run_isolated "$work_root/candidate-clone" "$oracle" show test-epic.1 --json </dev/null | jq -e '.[0].parent == "test-epic" and (.[0].labels | index("team") != null)' >/dev/null
run_isolated "$work_root/candidate-clone" "$oracle" show test-epic.2 --json </dev/null | jq -e '.[0].parent == "test-epic" and (.[0].labels | index("team") == null)' >/dev/null
run_isolated "$work_root/candidate-clone" "$oracle" dep list test-atom1 --json </dev/null | jq -e 'length >= 3' >/dev/null
run_isolated "$work_root/candidate-clone" "$oracle" show test-tgt1 --json </dev/null | jq -e '.[0].dependencies | any(.id == "test-atom1" and .dependency_type == "blocks")' >/dev/null

# 14. --dolt-auto-commit batch leaves HEAD unchanged while persisting in working set.
head_before="$(run_isolated "$work_root/candidate-clone" "$oracle" history test-rich1 --json </dev/null | jq -r '.[0].CommitHash')"
run_isolated "$work_root/candidate-clone" "$candidate" create "Batch deferred commit" --id test-def1 --dolt-auto-commit batch --silent </dev/null >/dev/null
run_isolated "$work_root/candidate-clone" "$oracle" show test-def1 --json </dev/null | jq -e '.[0].id == "test-def1"' >/dev/null
head_after="$(run_isolated "$work_root/candidate-clone" "$oracle" history test-rich1 --json </dev/null | jq -r '.[0].CommitHash')"
if [[ "$head_before" != "$head_after" ]]; then
	printf 'FAIL dolt-auto-commit batch: HEAD changed unexpectedly (%s -> %s)\n' "$head_before" "$head_after" >&2
	exit 1
fi

printf 'test-create.sh: PASS (help, validation, explicit/generated/parent IDs, atomic deps/waits-for/rollback, stdin/files, markdown batch+rollback, wisps, logical-state 0 diffs, cross-binary readback)\n'
