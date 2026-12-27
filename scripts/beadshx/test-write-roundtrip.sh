#!/usr/bin/env bash
# Run the M09 differential write-parity, bidirectional cross-binary round-trip,
# and failed-write non-mutation fault-injection harness (BHX-M09-10 / ADR 0009).
#
# Modes:
#   test-write-roundtrip.sh --oracle-self-test [--scenarios=all|CSV]
#       Runs bd-upstream against bd-upstream to prove all declared M09 write
#       scenarios pass differential parity, bidirectional round trips, and
#       fault-injection non-mutation checks with zero false positives.
#
#   test-write-roundtrip.sh --red-baseline [ORACLE [CANDIDATE]] [--scenarios=all|CSV]
#       Runs bd-upstream against bdhx with --expect-fail (2026-11-22 M09 step 4):
#       proves unported write commands fail cleanly while failed/refused writes
#       leave the database strictly unchanged.
#
#   test-write-roundtrip.sh --scenarios=CSV [ORACLE [CANDIDATE]]
#       Runs real bd-upstream <-> bdhx differential parity, bidirectional round
#       trips (candidate->oracle->candidate and oracle->candidate->oracle), and
#       fault injection expecting PASS on every named scenario.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
oracle_self_test=0
red_baseline=0
scenarios="all"
modes="differential,roundtrip,fault-injection,qualification"
report_path=""
positional=()

while [[ $# -gt 0 ]]; do
	case "$1" in
	--oracle-self-test)
		oracle_self_test=1
		shift
		;;
	--red-baseline)
		red_baseline=1
		shift
		;;
	--scenarios=*)
		scenarios="${1#--scenarios=}"
		shift
		;;
	--modes=*)
		modes="${1#--modes=}"
		shift
		;;
	--report=*)
		report_path="${1#--report=}"
		shift
		;;
	-h|--help)
		sed -n '2,22p' "$0"
		exit 0
		;;
	*)
		positional+=("$1")
		shift
		;;
	esac
done

oracle="${positional[0]:-${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}}"
candidate="${positional[1]:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
if [[ "$oracle_self_test" -eq 1 ]]; then
	candidate="$oracle"
fi

for binary in "$oracle" "$candidate"; do
	if [[ ! -x "$binary" ]]; then
		printf 'write-roundtrip: required binary is missing or not executable: %s\n' "$binary" >&2
		exit 1
	fi
done

oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"

identity="$("$oracle" version)"
[[ "$identity" == *'1.2.1'* && "$identity" == *'634cbbc4b'* ]] || {
	printf 'write-roundtrip: unexpected upstream oracle identity: %s\n' "$identity" >&2
	exit 1
}

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-write-roundtrip-run.XXXXXX")"
cleanup() {
	rm -rf -- "$work_root"
}
trap cleanup EXIT

cd "$repository_root"
GOTOOLCHAIN="$(jq -er '.common.go' engdocs/beadshx/program/toolchain-locks.json)"
export GOTOOLCHAIN
export GOWORK=off

mkdir -p "$work_root/bin"
go test -mod=readonly -tags gms_pure_go ./scripts/beadshx/write-roundtrip
go build -mod=readonly -tags gms_pure_go -o "$work_root/bin/" \
	./scripts/beadshx/logical-state \
	./scripts/beadshx/write-roundtrip

args=(
	--oracle "$oracle"
	--candidate "$candidate"
	--logical-state "$work_root/bin/logical-state"
	--guard "$repository_root/scripts/beadshx/assert-disposable-workspace.sh"
	--scenarios "$scenarios"
	--modes "$modes"
	--work-root "$work_root/fixtures"
)
if [[ "$red_baseline" -eq 1 ]]; then
	args+=(--expect-fail)
fi
if [[ -n "$report_path" ]]; then
	args+=(--report "$report_path")
fi

"$work_root/bin/write-roundtrip" "${args[@]}"
