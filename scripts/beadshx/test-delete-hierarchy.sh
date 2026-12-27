#!/usr/bin/env bash
# Two-clone differential parity test for Wave 4 Slice 1 (`beadshx-m10-02`):
# `bd delete`, `bd duplicate`, `bd supersede`, `bd link`, `bd promote`,
# `bd epic`, `bd epic status`, and `bd epic close-eligible`.
#
# Compares bd-upstream vs bdhx across help pages, parse/flag errors, --readonly
# refusals, preview/dry-run/refusal/cascade/force/from-file/reference-rewrite
# deletes, duplicate/supersede links + unchecked closes, link types/deadlocks/
# last-touched, wisp promotion with labels/deps/comments/inbound-retarget, epic
# status + close-eligible (dry-run & live with actor "system"), and full
# logical-state comparison across all tables.
#
# Usage: test-delete-hierarchy.sh [ORACLE [CANDIDATE]]
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
oracle="${1:-${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}}"
candidate="${2:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
guard="$repository_root/scripts/beadshx/assert-disposable-workspace.sh"

for binary in "$oracle" "$candidate"; do
	if [[ ! -x "$binary" ]]; then
		printf 'required binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-delete-hierarchy.XXXXXX")"
trap 'rm -rf -- "$work_root"' EXIT
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null

unset BEADS_DB BEADS_DIR BD_DB GT_ROOT GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

mkdir -p "$work_root/bin" "$work_root/home" "$work_root/config" "$work_root/tmp" "$work_root/seed"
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
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=dh-tester "$@"
	)
}

init_repo() {
	local dir="$1"
	local prefix="$2"
	touch "$dir/.beadshx-disposable-fixture"
	"$guard" "$dir" >/dev/null
	(
		cd "$dir"
		git init -q
		git config user.name fixture
		git config user.email fixture@example.invalid
	)
	run_isolated "$dir" "$oracle" init --prefix "$prefix" --non-interactive --skip-agents --skip-hooks --quiet >/dev/null
}

normalize_json_timestamps() {
	python3 - "$1" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
if not text.strip():
    sys.exit(0)
obj = json.loads(text)
def scrub(v):
    if isinstance(v, dict):
        for k in list(v.keys()):
            if k in ("created_at", "updated_at", "closed_at"):
                v[k] = f"<{k.upper()}>"
            else:
                scrub(v[k])
    elif isinstance(v, list):
        for item in v:
            scrub(item)
scrub(obj)
p.write_text(json.dumps(obj, indent=2, sort_keys=False) + "\n", encoding="utf-8")
PY
}

compare_pair() {
	local oracle_dir="$1"
	local candidate_dir="$2"
	local name="$3"
	local mode="$4" # exact | json-ts
	shift 4
	local o_rc=0 c_rc=0
	run_isolated "$oracle_dir" "$oracle" "$@" >"$work_root/$name.oracle.out" 2>"$work_root/$name.oracle.err" </dev/null || o_rc=$?
	run_isolated "$candidate_dir" "$candidate" "$@" >"$work_root/$name.candidate.out" 2>"$work_root/$name.candidate.err" </dev/null || c_rc=$?
	if [[ "$o_rc" -ne "$c_rc" ]]; then
		printf 'FAIL %s: exit code oracle=%d candidate=%d\n' "$name" "$o_rc" "$c_rc" >&2
		printf 'oracle stdout:\n%s\noracle stderr:\n%s\ncandidate stdout:\n%s\ncandidate stderr:\n%s\n' \
			"$(<"$work_root/$name.oracle.out")" "$(<"$work_root/$name.oracle.err")" \
			"$(<"$work_root/$name.candidate.out")" "$(<"$work_root/$name.candidate.err")" >&2
		exit 1
	fi
	if ! diff -u "$work_root/$name.oracle.err" "$work_root/$name.candidate.err" >&2; then
		printf 'FAIL %s: stderr differs\n' "$name" >&2
		exit 1
	fi
	case "$mode" in
	exact)
		if ! diff -u "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" >&2; then
			printf 'FAIL %s: stdout differs\n' "$name" >&2
			exit 1
		fi
		;;
	json-ts)
		normalize_json_timestamps "$work_root/$name.oracle.out"
		normalize_json_timestamps "$work_root/$name.candidate.out"
		if ! diff -u "$work_root/$name.oracle.out" "$work_root/$name.candidate.out" >&2; then
			printf 'FAIL %s: normalized JSON differs\n' "$name" >&2
			exit 1
		fi
		;;
	*)
		printf 'unknown compare mode: %s\n' "$mode" >&2
		exit 2
		;;
	esac
}

# Seed workspace with fixtures covering all 8 commands.
init_repo "$work_root/seed" dh

# Epics & children (one eligible, one partial, one empty).
run_isolated "$work_root/seed" "$oracle" create "Eligible epic" --id dh-ep1 --type epic --priority 1 -l release --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Eligible child A" --type task --parent dh-ep1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Eligible child B" --type task --parent dh-ep1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" close dh-ep1.1 --reason "Done A" >/dev/null
run_isolated "$work_root/seed" "$oracle" close dh-ep1.2 --reason "Done B" >/dev/null

run_isolated "$work_root/seed" "$oracle" create "Partial epic" --id dh-ep2 --type epic --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Partial child closed" --type task --parent dh-ep2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Partial child open" --type task --parent dh-ep2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" close dh-ep2.1 --reason "Done 1" >/dev/null

run_isolated "$work_root/seed" "$oracle" create "Childless epic" --id dh-ep3 --type epic --priority 2 --json >/dev/null

# Link / duplicate / supersede fixtures.
run_isolated "$work_root/seed" "$oracle" create "Canonical bug" --id dh-canon --type bug --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Duplicate bug" --id dh-dup1 --type bug --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Duplicate bug JSON" --id dh-dup2 --type bug --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Old spec" --id dh-old1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Old spec JSON" --id dh-old2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "New spec" --id dh-new --type task --priority 1 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Link source" --id dh-lnk1 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Link target" --id dh-lnk2 --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Link parent" --id dh-hier --type task --priority 2 --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Link child" --type task --parent dh-hier --json >/dev/null

# Wisp fixtures for `bd promote` (with labels, outbound dep, inbound dep from durable issue, comment).
run_isolated "$work_root/seed" "$oracle" create "Ephemeral wisp one" --id dh-wisp-1 --type task --ephemeral -l temp,ops --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Ephemeral wisp two" --id dh-wisp-2 --type task --ephemeral -l proto --json >/dev/null
run_isolated "$work_root/seed" "$oracle" dep add dh-wisp-1 dh-canon --type related >/dev/null
run_isolated "$work_root/seed" "$oracle" dep add dh-lnk1 dh-wisp-1 --type blocks >/dev/null
run_isolated "$work_root/seed" "$oracle" comments add dh-wisp-1 "Initial wisp note" >/dev/null

# Delete fixtures: single leaf + reference rewrite, blocked-by-dependent refusal, --force orphan, --cascade chain, --from-file batch.
run_isolated "$work_root/seed" "$oracle" create "Leaf to delete" --id dh-del-leaf --type task -l stale --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Neighbor citing leaf" --id dh-del-nbr --type task \
	--description "Follow up on dh-del-leaf (not dh-del-leaf2)." \
	--notes "See dh-del-leaf!" --json >/dev/null
run_isolated "$work_root/seed" "$oracle" dep add dh-del-leaf dh-del-nbr --type related >/dev/null

run_isolated "$work_root/seed" "$oracle" create "Base with dependent" --id dh-del-base --type task --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Dependent of base" --id dh-del-dep --type task --json >/dev/null
run_isolated "$work_root/seed" "$oracle" dep add dh-del-dep dh-del-base --type blocks >/dev/null

run_isolated "$work_root/seed" "$oracle" create "Cascade root" --id dh-cas-1 --type task --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Cascade mid" --id dh-cas-2 --type task --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "Cascade tip" --id dh-cas-3 --type task --json >/dev/null
run_isolated "$work_root/seed" "$oracle" dep add dh-cas-2 dh-cas-1 --type blocks >/dev/null
run_isolated "$work_root/seed" "$oracle" dep add dh-cas-3 dh-cas-2 --type blocks >/dev/null

run_isolated "$work_root/seed" "$oracle" create "File batch A" --id dh-fb-1 --type task --json >/dev/null
run_isolated "$work_root/seed" "$oracle" create "File batch B" --id dh-fb-2 --type task --json >/dev/null

cat >"$work_root/deletions.txt" <<'EOF'
# Batch delete file
dh-fb-1

  dh-fb-2
dh-fb-1
EOF

"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"
cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

compare_cmd() {
	compare_pair "$work_root/oracle-clone" "$work_root/candidate-clone" "$@"
}

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# 1. Help pages (--help and help <topic>).
compare_cmd delete-help exact delete --help
compare_cmd duplicate-help exact duplicate --help
compare_cmd supersede-help exact supersede --help
compare_cmd link-help exact link --help
compare_cmd promote-help exact promote --help
compare_cmd epic-help exact epic --help
compare_cmd epic-bare exact epic
compare_cmd epic-status-help exact epic status --help
compare_cmd epic-close-eligible-help exact epic close-eligible --help
compare_cmd help-delete exact help delete
compare_cmd help-duplicate exact help duplicate
compare_cmd help-supersede exact help supersede
compare_cmd help-link exact help link
compare_cmd help-promote exact help promote
compare_cmd help-epic exact help epic
compare_cmd help-epic-status exact help epic status
compare_cmd help-epic-close-eligible exact help epic close-eligible

# 2. Parse, required-flag, and --readonly refusals.
compare_cmd delete-no-args exact delete
compare_cmd delete-readonly exact --readonly delete dh-del-leaf
compare_cmd delete-readonly-dry-run exact --readonly delete dh-del-leaf --dry-run
compare_cmd delete-missing-file exact delete --from-file "$work_root/does-not-exist.txt"
compare_cmd delete-not-found exact delete dh-missing-id
compare_cmd duplicate-no-args exact duplicate
compare_cmd duplicate-missing-of exact duplicate dh-dup1
compare_cmd duplicate-self exact duplicate dh-dup1 --of dh-dup1
compare_cmd duplicate-readonly exact --readonly duplicate dh-dup1 --of dh-canon
compare_cmd supersede-no-args exact supersede
compare_cmd supersede-missing-with exact supersede dh-old1
compare_cmd supersede-self exact supersede dh-old1 --with dh-old1
compare_cmd supersede-readonly exact --readonly supersede dh-old1 --with dh-new
compare_cmd link-one-arg exact link dh-lnk1
compare_cmd link-empty-type exact link dh-lnk1 dh-lnk2 --type ""
compare_cmd link-empty-type-json exact link dh-lnk1 dh-lnk2 --type "" --json
compare_cmd link-deadlock exact link dh-hier.1 dh-hier
compare_cmd link-deadlock-json exact link dh-hier.1 dh-hier --json
compare_cmd link-readonly exact --readonly link dh-lnk1 dh-lnk2
compare_cmd promote-no-args exact promote
compare_cmd promote-not-wisp exact promote dh-canon
compare_cmd promote-not-wisp-json exact promote dh-canon --json
compare_cmd promote-readonly exact --readonly promote dh-wisp-1
compare_cmd epic-close-readonly exact --readonly epic close-eligible

# 3. `bd link` (default blocks + custom --type related + --json + last-touched parity).
compare_cmd link-default-human exact link dh-lnk1 dh-lnk2
compare_cmd link-related-json exact link dh-lnk2 dh-canon --type related --json
diff -u "$work_root/oracle-clone/.beads/last-touched" "$work_root/candidate-clone/.beads/last-touched" >&2

# 4. `bd duplicate` and `bd supersede` (human & --json).
compare_cmd duplicate-human exact duplicate dh-dup1 --of dh-canon
compare_cmd duplicate-json exact duplicate dh-dup2 --of dh-canon --json
compare_cmd supersede-human exact supersede dh-old1 --with dh-new
compare_cmd supersede-json exact supersede dh-old2 --with dh-new --json

# 5. `bd promote` (human with --reason & --json without reason).
compare_cmd promote-human exact promote dh-wisp-1 --reason "Worth tracking long-term"
compare_cmd promote-json json-ts promote dh-wisp-2 --json

# 6. `bd epic status` & `bd epic close-eligible` (human, --eligible-only, --dry-run, live, post-close empty).
compare_cmd epic-status-human exact epic status
compare_cmd epic-status-eligible-human exact epic status --eligible-only
compare_cmd epic-status-json json-ts epic status --json
compare_cmd epic-status-eligible-json json-ts epic status --eligible-only --json
compare_cmd epic-close-dry-run-human exact epic close-eligible --dry-run
compare_cmd epic-close-dry-run-json json-ts epic close-eligible --dry-run --json
compare_cmd epic-close-readonly-dry-run exact --readonly epic close-eligible --dry-run
compare_cmd epic-close-live-json exact epic close-eligible -r "All release tasks finished" --json
compare_cmd epic-close-none-human exact epic close-eligible
compare_cmd epic-close-none-json exact epic close-eligible --json

# 7. `bd delete`: previews, external-dep refusal (human & JSON), single live w/ ref rewrite,
#    force-orphan live, cascade live, and --from-file batch live.
compare_cmd delete-preview-unconfirmed exact delete dh-del-leaf
compare_cmd delete-preview-dry-run exact delete dh-del-leaf --dry-run
compare_cmd delete-preview-json exact delete dh-del-leaf --dry-run --json
compare_cmd delete-refuse-ext-human exact delete dh-del-base
compare_cmd delete-refuse-ext-json exact delete dh-del-base --json
compare_cmd delete-preview-force-dry-run exact delete dh-del-base --force --dry-run --json
compare_cmd delete-single-live-human exact delete dh-del-leaf --force
compare_cmd delete-force-orphan-json exact delete dh-del-base --force --json
compare_cmd delete-cascade-preview-json exact delete dh-cas-1 --cascade --dry-run --json
compare_cmd delete-cascade-live-human exact delete dh-cas-1 --cascade --force
compare_cmd delete-from-file-live-json exact delete --from-file "$work_root/deletions.txt" --force --json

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

# 8. Journal snapshot completeness regression (`BD_EVENTS_JOURNAL=1`) for promote, duplicate, and epic close-eligible
#    carrying metadata, external_ref, and is_blocked=true.
mkdir -p "$work_root/j-seed"
init_repo "$work_root/j-seed" "dj"
run_isolated "$work_root/j-seed" "$oracle" create "Blocker" --id dj-blk --type task --priority 1 >/dev/null
run_isolated "$work_root/j-seed" "$oracle" create "Canonical" --id dj-canon --type task --priority 2 >/dev/null
run_isolated "$work_root/j-seed" "$oracle" create "Blocked dup with metadata" --id dj-dup --type task --priority 2 --external-ref "gh-42" --metadata '{"tier":"gold"}' >/dev/null
run_isolated "$work_root/j-seed" "$oracle" dep add dj-dup dj-blk >/dev/null
run_isolated "$work_root/j-seed" "$oracle" create "Wisp with metadata" --id dj-wisp --ephemeral --type task --priority 2 --external-ref "gh-99" --metadata '{"origin":"wisp"}' >/dev/null
run_isolated "$work_root/j-seed" "$oracle" create "Eligible epic" --id dj-epic --type epic --priority 2 --external-ref "gh-100" --metadata '{"release":"v1"}' >/dev/null
run_isolated "$work_root/j-seed" "$oracle" create "Done child" --id dj-child --type task --priority 2 >/dev/null
run_isolated "$work_root/j-seed" "$oracle" dep add dj-child dj-epic --type parent-child >/dev/null
run_isolated "$work_root/j-seed" "$oracle" close dj-child --reason "done" >/dev/null
"$logical_state" export "$work_root/j-seed" >"$work_root/j-base.state.json"
cp -a "$work_root/j-seed" "$work_root/j-oracle"
cp -a "$work_root/j-seed" "$work_root/j-candidate"

j_since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
for op_args in "promote dj-wisp" "duplicate dj-dup --of dj-canon" "epic close-eligible"; do
	read -r -a args_arr <<<"$op_args"
	o_rc=0 c_rc=0
	run_isolated "$work_root/j-oracle" env BD_EVENTS_JOURNAL=1 BD_EVENTS_JOURNAL_AUTO_PRUNE=0 "$oracle" "${args_arr[@]}" >"$work_root/j.oracle.out" 2>"$work_root/j.oracle.err" </dev/null || o_rc=$?
	run_isolated "$work_root/j-candidate" env BD_EVENTS_JOURNAL=1 BD_EVENTS_JOURNAL_AUTO_PRUNE=0 "$candidate" "${args_arr[@]}" >"$work_root/j.candidate.out" 2>"$work_root/j.candidate.err" </dev/null || c_rc=$?
	test "$o_rc" -eq "$c_rc"
	diff -u "$work_root/j.oracle.out" "$work_root/j.candidate.out" >&2
	diff -u "$work_root/j.oracle.err" "$work_root/j.candidate.err" >&2
done
j_until="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
"$logical_state" export "$work_root/j-oracle" >"$work_root/j-oracle.state.json"
"$logical_state" export "$work_root/j-candidate" >"$work_root/j-candidate.state.json"
python3 - "$work_root/j-oracle.state.json" "$work_root/j-candidate.state.json" <<'PY'
import json, pathlib, sys

for arg in sys.argv[1:]:
    p = pathlib.Path(arg)
    state = json.loads(p.read_text(encoding="utf-8"))
    tables = {t["name"]: t for t in state["tables"]}
    ev = tables["events"]
    ev_cols = {c["name"]: i for i, c in enumerate(ev["columns"])}
    comment_event_ids = {
        r[ev_cols["id"]]
        for r in ev["rows"]
        if r[ev_cols["event_type"]] == "commented" and r[ev_cols["issue_id"]] == "dj-wisp"
    }
    j = tables["bd_events_journal"]
    j_cols = {c["name"]: i for i, c in enumerate(j["columns"])}
    matched = 0
    for r in j["rows"]:
        if r[j_cols["op"]] == "comment":
            raw = r[j_cols["comment_json"]]
            assert raw is not None, f"missing comment_json in {arg}"
            payload = json.loads(raw)
            cid = payload.get("id", "")
            assert cid in comment_event_ids, f"comment_json.id {cid!r} not in events {comment_event_ids!r}"
            r[j_cols["comment_json"]] = raw.replace(cid, "<derived-comment-id>", 1)
            matched += 1
    assert matched == 1, f"expected 1 comment journal row in {arg}, got {matched}"
    p.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
PY
"$logical_state" compare \
	--rules commit-hash,run-time,derived-row-id,random-token \
	--baseline "$work_root/j-base.state.json" \
	--since "$j_since" \
	--until "$j_until" \
	"$work_root/j-oracle.state.json" \
	"$work_root/j-candidate.state.json"
for expected_tok in 'gh-42' 'gh-99' 'gh-100' 'gold' 'is_blocked'; do
	grep -Fq "$expected_tok" "$work_root/j-candidate.state.json" || {
		printf 'FAIL: journal snapshot missing expected field token %s\n' "$expected_tok" >&2
		exit 1
	}
done

printf 'BeadsHX delete/relation/hierarchy differential parity: PASS\n'
