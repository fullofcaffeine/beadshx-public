#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
lane="${1:-}"
go_toolchain="$(jq -er '.common.go' \
    "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOWORK=off
export GOTOOLCHAIN="$go_toolchain"

if [[ $# -ne 1 ]]; then
    printf 'usage: %s {bootstrap|upstream-oracle|parity-smoke|write-roundtrip|m09-qualify|proxied-readonly|direct-server-readonly|nocgo-smoke|license|output-contracts|performance-baseline|secret-scan|evidence-gate}\n' \
        "$0" >&2
    exit 2
fi

case "$lane" in
    bootstrap)
        if [[ -n "${BEADSHX_TOOLCHAIN_PROFILE:-}" ]]; then
            export BEADSHX_TOOLCHAIN_PROFILE
        fi
        "$repository_root/scripts/beadshx/check-bootstrap.sh"
        ;;
    upstream-oracle)
        "$repository_root/scripts/beadshx/build-upstream-oracle.sh"
        ;;
    parity-smoke)
        candidate="${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}"
        oracle="${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}"
        "$repository_root/scripts/beadshx/test-parity-smoke.sh" \
            "$oracle" "$candidate"
        ;;
    write-roundtrip)
        candidate="${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}"
        oracle="${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}"
        report="${BEADSHX_WRITE_ROUNDTRIP_REPORT:-$repository_root/build/evidence/write-roundtrip/report.json}"
        mkdir -p "$(dirname "$report")"
        "$repository_root/scripts/beadshx/test-write-roundtrip.sh" \
            --scenarios=all --report="$report" "$oracle" "$candidate"
        ;;
    m09-qualify)
        candidate="${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}"
        oracle="${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}"
        evidence_dir="${BEADSHX_M09_EVIDENCE_DIR:-$repository_root/build/evidence/m09-qualification}"
        BEADSHX_ORACLE_BIN="$oracle" \
        BEADSHX_CANDIDATE_BIN="$candidate" \
        BEADSHX_M09_EVIDENCE_DIR="$evidence_dir" \
            "$repository_root/scripts/beadshx/qualify-m09-write-lifecycle.sh"
        "$repository_root/scripts/beadshx/verify-m09-qualification.sh" "$evidence_dir"
        ;;
    proxied-readonly)
        "$repository_root/scripts/beadshx/test-proxied-readonly-contract.sh"
        "$repository_root/scripts/beadshx/test-proxied-readonly.sh"
        ;;
    direct-server-readonly)
        "$repository_root/scripts/beadshx/test-direct-server-readonly-contract.sh"
        "$repository_root/scripts/beadshx/test-direct-server-readonly.sh"
        ;;
    nocgo-smoke)
        "$repository_root/scripts/beadshx/test-nocgo-smoke-contract.sh"
        "$repository_root/scripts/beadshx/test-nocgo-smoke.sh"
        ;;
    license)
        "$repository_root/scripts/beadshx/check-license-plan.sh"
        ;;
    output-contracts)
        "$repository_root/scripts/beadshx/test-output-contracts.sh"
        ;;
    performance-baseline)
        "$repository_root/scripts/beadshx/performance-baseline.sh" check
        ;;
    secret-scan)
        report="${BEADSHX_SECRET_REPORT:-$repository_root/build/evidence/secrets/gitleaks.json}"
        "$repository_root/scripts/beadshx/scan-secrets.sh" "$report"
        python3 "$repository_root/scripts/beadshx/test_privacy_guards.py"
        ;;
    evidence-gate)
        gate_report="${BEADSHX_GATE_REPORT:-$repository_root/build/evidence/gate/results.json}"
        mkdir -p "$(dirname "$gate_report")"
        jq -n \
            --argjson schemaVersion 1 \
            --arg revision "$(git -C "$repository_root" rev-parse HEAD)" \
            --arg bootstrap "${BOOTSTRAP:-missing}" \
            --arg oracle "${ORACLE:-missing}" \
            --arg parity "${PARITY:-missing}" \
            --arg writeRoundtrip "${WRITE_ROUNDTRIP:-missing}" \
            --arg proxiedReadonly "${PROXIED_READONLY:-missing}" \
            --arg directServerReadonly "${DIRECT_SERVER_READONLY:-missing}" \
            --arg nocgoSmoke "${NOCGO_SMOKE:-missing}" \
            --arg license "${LICENSE_RESULT:-missing}" \
            --arg outputContracts "${OUTPUT_CONTRACTS:-missing}" \
            --arg performanceBaseline "${PERFORMANCE_BASELINE:-missing}" \
            --arg secrets "${SECRETS:-missing}" \
            '{
                schemaVersion:$schemaVersion,
                revision:$revision,
                statusVocabulary:["success", "failure", "skipped", "cancelled", "missing"],
                lanes:{
                    bootstrap:$bootstrap,
                    "upstream-oracle":$oracle,
                    "parity-smoke":$parity,
                    "write-roundtrip":$writeRoundtrip,
                    "proxied-readonly":$proxiedReadonly,
                    "direct-server-readonly":$directServerReadonly,
                    "nocgo-smoke":$nocgoSmoke,
                    license:$license,
                    "output-contracts":$outputContracts,
                    "performance-baseline":$performanceBaseline,
                    "secret-scan":$secrets
                }
            }' \
            | tee "$gate_report"
        jq -e 'all(.lanes[]; . == "success")' "$gate_report" >/dev/null
        ;;
    *)
        printf 'unknown CI lane: %s\n' "$lane" >&2
        exit 2
        ;;
esac
