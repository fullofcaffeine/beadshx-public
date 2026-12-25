#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
lane="${1:-}"

case "$lane" in
    bootstrap) evidence_name=bootstrap ;;
    upstream-oracle) evidence_name=oracle ;;
    parity-smoke) evidence_name=parity ;;
    write-roundtrip) evidence_name=write-roundtrip ;;
    proxied-readonly) evidence_name=proxied-readonly ;;
    direct-server-readonly) evidence_name=direct-server-readonly ;;
    nocgo-smoke) evidence_name=nocgo-smoke ;;
    license) evidence_name=license ;;
    output-contracts) evidence_name=output-contracts ;;
    performance-baseline) evidence_name=performance-baseline ;;
    secret-scan) evidence_name=secrets ;;
    evidence-gate) evidence_name=gate ;;
    *)
        printf 'usage: %s {bootstrap|upstream-oracle|parity-smoke|write-roundtrip|proxied-readonly|direct-server-readonly|nocgo-smoke|license|output-contracts|performance-baseline|secret-scan|evidence-gate}\n' \
            "$0" >&2
        exit 2
        ;;
esac

evidence_root="$repository_root/build/evidence/$evidence_name"
log="$evidence_root/lane.log"
mkdir -p "$evidence_root"

lane_status=0
if {
    "$repository_root/scripts/beadshx/verify-runner.sh" --profile=linux-ci
    if [[ "$lane" == parity-smoke || "$lane" == write-roundtrip || "$lane" == proxied-readonly || "$lane" == direct-server-readonly ]]; then
        chmod +x "$repository_root/build/evidence/candidate/bdhx" \
            "$repository_root/build/evidence/oracle/bd-upstream"
    fi
    if [[ "$lane" == nocgo-smoke && ! -f "$repository_root/generated/go/bdhx/.reflaxe-go-owned.json" && -f "$repository_root/build/evidence/bootstrap/generated/go/bdhx/.reflaxe-go-owned.json" ]]; then
        mkdir -p "$repository_root/generated/go"
        rm -rf -- "$repository_root/generated/go/bdhx" "$repository_root/generated/go/hxrt"
        cp -R "$repository_root/build/evidence/bootstrap/generated/go/bdhx" \
            "$repository_root/generated/go/bdhx"
        if [[ -d "$repository_root/build/evidence/bootstrap/generated/go/hxrt" ]]; then
            cp -R "$repository_root/build/evidence/bootstrap/generated/go/hxrt" \
                "$repository_root/generated/go/hxrt"
        fi
    fi
    "$repository_root/scripts/beadshx/ci-lane.sh" "$lane"
} >"$log" 2>&1; then
    lane_result=success
else
    lane_status=$?
    lane_result=failure
fi

case "$lane" in
    bootstrap)
        if [[ -f "$repository_root/build/bin/bdhx" ]]; then
            cp "$repository_root/build/bin/bdhx" "$evidence_root/bdhx"
        fi
        if [[ -d "$repository_root/build/evidence/generated-drift" ]]; then
            mkdir -p "$evidence_root/generated-drift"
            for evidence in candidate.json diff.txt; do
                if [[ -f "$repository_root/build/evidence/generated-drift/$evidence" ]]; then
                    cp "$repository_root/build/evidence/generated-drift/$evidence" \
                        "$evidence_root/generated-drift/$evidence"
                fi
            done
            if [[ -d "$repository_root/build/evidence/generated-drift/files" ]]; then
                cp -R "$repository_root/build/evidence/generated-drift/files" \
                    "$evidence_root/generated-drift/files"
            fi
        fi
        if [[ -d "$repository_root/generated/go/LICENSES" ]]; then
            mkdir -p "$evidence_root/LICENSES"
            cp "$repository_root"/generated/go/LICENSES/* \
                "$evidence_root/LICENSES/"
        fi
        if [[ -f "$repository_root/generated/go/bdhx/.reflaxe-go-owned.json" ]]; then
            mkdir -p "$evidence_root/generated/go"
            rm -rf -- "$evidence_root/generated/go/bdhx" "$evidence_root/generated/go/hxrt"
            cp -R "$repository_root/generated/go/bdhx" \
                "$evidence_root/generated/go/bdhx"
            if [[ -d "$repository_root/generated/go/hxrt" ]]; then
                cp -R "$repository_root/generated/go/hxrt" \
                    "$evidence_root/generated/go/hxrt"
            fi
        fi
        ;;
    upstream-oracle)
        if [[ -f "$repository_root/build/bin/bd-upstream" ]]; then
            cp "$repository_root/build/bin/bd-upstream" "$evidence_root/bd-upstream"
        fi
        # The parity lanes check the oracle against this manifest, next to the downloaded binary.
        if [[ -f "$repository_root/build/bin/bd-upstream.manifest.json" ]]; then
            cp "$repository_root/build/bin/bd-upstream.manifest.json" "$evidence_root/bd-upstream.manifest.json"
        fi
        ;;
    license)
        if [[ -f "$repository_root/build/evidence/bootstrap/SHA256SUMS" ]]; then
            cp "$repository_root/build/evidence/bootstrap/SHA256SUMS" \
                "$evidence_root/bootstrap-SHA256SUMS"
        fi
        ;;
esac

checksum_status=0
case "$lane" in
    bootstrap)
        checksum_inputs=()
        [[ -f "$evidence_root/bdhx" ]] && checksum_inputs+=(bdhx)
        if [[ -d "$evidence_root/LICENSES" ]]; then
            while IFS= read -r -d '' license; do
                checksum_inputs+=("${license#"$evidence_root/"}")
            done < <(find "$evidence_root/LICENSES" -type f -print0)
        fi
        if [[ ${#checksum_inputs[@]} -ne 0 ]]; then
            (cd "$evidence_root" && sha256sum "${checksum_inputs[@]}" >SHA256SUMS) || \
                checksum_status=$?
        fi
        ;;
    upstream-oracle)
        if [[ -f "$evidence_root/bd-upstream" ]]; then
            (cd "$evidence_root" && sha256sum bd-upstream >SHA256SUMS) || \
                checksum_status=$?
        fi
        ;;
esac

locks_status=0
if "$repository_root/scripts/beadshx/report-locks.sh" \
    "$lane" "$evidence_root/locks.json" >>"$log" 2>&1; then
    :
else
    locks_status=$?
fi

final_status="$lane_status"
if [[ "$final_status" -eq 0 && "$checksum_status" -ne 0 ]]; then
    final_status="$checksum_status"
    lane_result=failure
fi
if [[ "$final_status" -eq 0 && "$locks_status" -ne 0 ]]; then
    final_status="$locks_status"
    lane_result=failure
fi

jq -n \
    --argjson schemaVersion 1 \
    --arg revision "$(git -C "$repository_root" rev-parse HEAD)" \
    --arg lane "$lane" \
    --arg status "$lane_result" \
    --argjson exitCode "$final_status" \
    --argjson laneExitCode "$lane_status" \
    --argjson evidenceExitCode "$checksum_status" \
    --argjson locksExitCode "$locks_status" \
    '{
        schemaVersion:$schemaVersion,
        revision:$revision,
        statusVocabulary:["success", "failure"],
        lane:$lane,
        status:$status,
        exitCode:$exitCode,
        laneExitCode:$laneExitCode,
        evidenceExitCode:$evidenceExitCode,
        locksExitCode:$locksExitCode
    }' >"$evidence_root/result.json"

cat "$log"
exit "$final_status"
