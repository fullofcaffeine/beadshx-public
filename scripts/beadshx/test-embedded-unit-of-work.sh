#!/usr/bin/env bash
# Prove real embedded Dolt unit-of-work fault injection AND two-clone
# bd-upstream vs bdhx `label add` write parity (BHX-M09-01 / ADR 0009 clause 5).
#
# Usage: test-embedded-unit-of-work.sh [BDHX [ORACLE]]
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

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-embedded-uow.XXXXXX")"
backup_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-embedded-uow-gen.XXXXXX")"
generated_root="$repository_root/generated/go"
touch "$work_root/.beadshx-disposable-fixture"
"$guard" "$work_root" >/dev/null

cleanup() {
	if [[ -d "$backup_root/go" ]]; then
		if [[ -d "$generated_root" ]]; then
			rm -rf -- "$generated_root"
		fi
		mv -f "$backup_root/go" "$generated_root"
	fi
	rm -rf -- "$backup_root" "$work_root"
}
trap cleanup EXIT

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
			BD_DISABLE_METRICS=1 BD_DISABLE_EVENT_FLUSH=1 NO_COLOR=1 BEADS_ACTOR=parity-tester "$@"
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

# Seed one disposable embedded Dolt workspace with one durable issue and one wisp.
run_isolated "$work_root/seed" "$oracle" init --prefix test --non-interactive --skip-agents --skip-hooks --quiet >/dev/null
issue_id="$(run_isolated "$work_root/seed" "$oracle" create "UOW tracer target" --id test-uow1 --type task --priority 2 --json | jq -er '.id')"
wisp_id="$(run_isolated "$work_root/seed" "$oracle" create "UOW wisp target" --id test-wisp1 --type task --ephemeral --json | jq -er '.id')"
db_name="$(jq -er '.dolt_database // "beads"' "$work_root/seed/.beads/metadata.json")"
"$logical_state" export "$work_root/seed" >"$work_root/base.state.json"

# Clone 1: Real embedded Dolt fault injection via test/embedded_unit_of_work.
cp -a "$work_root/seed" "$work_root/fault-clone"

(
	cd "$repository_root"
	if [[ ! -f generated/go/bdhx/.reflaxe-go-owned.json ]]; then
		./scripts/beadshx/generate-source.sh >/dev/null
	fi
	cp -rf generated/go "$backup_root/go"
	npx --no-install haxe test/embedded_unit_of_work/compile.hxml -D go_no_build
	(cd "$repository_root/generated/go" && CGO_ENABLED=1 \
		go run -mod=readonly -tags=gms_pure_go ./bdhx \
		"$work_root/fault-clone/.beads" "$db_name" "$issue_id")
)

# Clones 2 & 3: Two-clone differential parity for `label add` (bd-upstream vs bdhx).
cp -a "$work_root/seed" "$work_root/oracle-clone"
cp -a "$work_root/seed" "$work_root/candidate-clone"

compare_cmd() {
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

since="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
compare_cmd help label add --help
compare_cmd missing-args label add "$issue_id"
compare_cmd empty-label label add "$issue_id" ","
compare_cmd reserved-provides label add "$issue_id" "provides:auth"
compare_cmd readonly-refusal --readonly label add "$issue_id" denied
compare_cmd add-multi-json label add "$issue_id" alpha,beta --json
compare_cmd add-idempotent-human label add "$issue_id" alpha
compare_cmd add-wisp-json label add "$wisp_id" ephemeral-tag --json
compare_cmd add-batch-deferred --dolt-auto-commit batch label add "$issue_id" deferred-tag --json
compare_cmd list-durable label list "$issue_id" --json
compare_cmd list-wisp label list "$wisp_id" --json
until_ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Compare full logical database state across EVERY table (normalising only
# run timestamps, commit hashes, and derived row IDs whose timestamp differs).
"$logical_state" export "$work_root/oracle-clone" >"$work_root/oracle.state.json"
"$logical_state" export "$work_root/candidate-clone" >"$work_root/candidate.state.json"
"$logical_state" compare \
	--rules commit-hash,run-time,derived-row-id,random-token \
	--baseline "$work_root/base.state.json" \
	--since "$since" \
	--until "$until_ts" \
	"$work_root/oracle.state.json" \
	"$work_root/candidate.state.json"

echo "Embedded unit-of-work + two-clone label add parity: PASS"
