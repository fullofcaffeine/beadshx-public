#!/usr/bin/env bash
# Validate the compatibility manifest (BHX-M02-10): its JSON Schema, the
# semantic and drift rules, and the freshness of the generated report. Then
# prove that the gate rejects every negative fixture in compatibility/testdata,
# or passes with the warning that a fixture expects. Every run also compares
# the started commands with the command registry that bdhx's parser accepts
# (BHX-M06-03), which test/command_registry prints from
# src/beadshx/cli/CommandRegistry.hx.
#
#   check-compatibility-manifest.sh                      check the manifest and run the fixtures; a
#                                                        waiver past its review date only warns
#   check-compatibility-manifest.sh --release            the same for release qualification, where
#                                                        a waiver past its review date fails
#   check-compatibility-manifest.sh --write-report       regenerate the report, then check
#   check-compatibility-manifest.sh --write-attribution  rewrite the parity scenarios that each
#                                                        command cites from the differential
#                                                        suites, regenerate the report, then check
#   check-compatibility-manifest.sh -- <flags>           run the gate once with its own flags,
#                                                        for example -command-inventory <file>
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
go_toolchain="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
manifest="compatibility/manifests/beads-v1.2.1.json"
inventory="compatibility/upstream-v1.2.1-command-inventory.json.gz"
fixture_root="compatibility/testdata/invalid"
# The audit's minimum negative set, then the cases of the owner's waiver policy of
# 2026-11-30, then the command registry cases (BHX-M06-03), then the read-only profile
# rule of ADR 0011. Each must exist and fail (or warn) for its own reason.
required_fixtures=(missing-command extra-command dangling-id false-none stale-evidence
	wildcard-waiver pending-waiver d0-full-coverage inventory-drift report-drift
	waiver-without-review-task waiver-review-date-too-late waiver-decision-not-in-source
	waiver-id-not-in-source waiver-past-review waiver-past-review-warns
	registry-accepts-not-started registry-misses-started registry-misses-alias
	registry-extension-without-waiver readonly-claim-without-storage-mode)

work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-compatibility-manifest.XXXXXX")"
cleanup() {
	: "${work_root:?}"
	rm -rf -- "$work_root"
}
trap cleanup EXIT

gate="$work_root/compatibility-manifest"
(
	cd "$repository_root"
	GOWORK=off GOTOOLCHAIN="$go_toolchain" GOFLAGS=-mod=readonly CGO_ENABLED=0 \
		go test -tags=gms_pure_go ./scripts/beadshx/compatibility-manifest >"$work_root/go-test.log" 2>&1 ||
		{
			cat "$work_root/go-test.log" >&2
			exit 1
		}
	GOWORK=off GOTOOLCHAIN="$go_toolchain" GOFLAGS=-mod=readonly CGO_ENABLED=0 \
		go build -tags=gms_pure_go -o "$gate" ./scripts/beadshx/compatibility-manifest
)
# The parser's own tables, evaluated by Haxe, so the gate reads no Haxe text.
registry="$work_root/command-registry.json"
(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/command_registry/compile.hxml) \
	>"$registry" 2>"$work_root/command-registry.log" ||
	{
		cat "$work_root/command-registry.log" >&2
		exit 1
	}
run_gate() {
	"$gate" -repository "$repository_root" -command-registry "$registry" "$@"
}

case "${1:-}" in
--)
	shift
	run_gate "$@"
	exit
	;;
--write-report)
	run_gate -write-report
	run_gate
	;;
--write-attribution)
	# A command cites exactly the parity scenarios that the suite runs for it. A command that gains
	# its first scenario becomes a sampled pass; one that loses its last becomes unknown. The gate
	# still rejects a pass of a command that is not started, so that decision stays with a person.
	attribution="$work_root/attribution.json"
	run_gate -print-attribution >"$attribution"
	jq --slurpfile attribution "$attribution" '
		($attribution[0] | to_entries) as $suites
		| .commands |= map(. as $command | .verification |= map(. as $result
			| [$suites[] | select(.value.profile == $result.profile)] as $profile_suites
			| ([$profile_suites[] | (.value.scenarios[$command.id] // [])[]] | unique) as $scenarios
			| ([$profile_suites[] | select((.value.scenarios[$command.id] // []) != []) | .key]) as $evidence
			| if $profile_suites == [] then $result
			elif $scenarios != [] and $result.state == "pass" then
				$result + {evidence: (($result.evidence + $evidence) | unique), scenarios: $scenarios}
			elif $scenarios != [] then
				{profile: $result.profile, state: "pass", coverage: "sampled", evidence: $evidence, scenarios: $scenarios}
			elif $result.state == "pass" and ($result.evidence - [$profile_suites[].key]) == [] then
				{profile: $result.profile, state: "unknown"}
			else $result end))' "$repository_root/$manifest" >"$work_root/attributed.json"
	/bin/cp -f "$work_root/attributed.json" "$repository_root/$manifest"
	run_gate -write-report
	run_gate
	;;
--release)
	run_gate -release
	;;
"")
	run_gate
	;;
*)
	printf 'usage: %s [--release | --write-report | --write-attribution | -- <gate flags>]\n' "$0" >&2
	exit 2
	;;
esac

for name in "${required_fixtures[@]}"; do
	if [[ ! -f "$repository_root/$fixture_root/$name.json" ]]; then
		printf 'compatibility manifest fixture is missing: %s/%s.json\n' "$fixture_root" "$name" >&2
		exit 1
	fi
done

# A fixture filter can use $suite_sha256, the digest of the differential suite as checked out.
suite_path="$(jq -er '[.evidence[] | select(.kind == "differential-suite") | .path] | first' "$repository_root/$manifest")"
suite_sha256="$(shasum -a 256 "$repository_root/$suite_path" | cut -d ' ' -f 1)"
rejected_count=0
warned_count=0
for fixture in "$repository_root/$fixture_root"/*.json; do
	name="$(basename "$fixture" .json)"
	case_manifest="$work_root/$name.manifest.json"
	jq --arg suite_sha256 "$suite_sha256" "$(jq -er '.filter' "$fixture")" "$repository_root/$manifest" >"$case_manifest"
	arguments=(-manifest "$case_manifest" -fixture "$fixture")
	changed=0
	if ! cmp -s "$case_manifest" <(jq . "$repository_root/$manifest"); then
		changed=1
	fi
	if inventory_filter="$(jq -er '.inventoryFilter // empty' "$fixture")" && [[ -n "$inventory_filter" ]]; then
		case_inventory="$work_root/$name.inventory.json.gz"
		gzip -dc "$repository_root/$inventory" | jq -c "$inventory_filter" | gzip -n >"$case_inventory"
		arguments+=(-command-inventory "$case_inventory")
		changed=1
	fi
	if [[ "$changed" -ne 1 ]]; then
		printf 'compatibility manifest fixture changes nothing: %s\n' "$name" >&2
		exit 1
	fi
	# The gate reads the fixture's own options (checkReport, release, outcome) and
	# prints rejected or warned only when the run matches the fixture's expect list.
	if ! outcome="$(run_gate "${arguments[@]}" 2>"$work_root/$name.stderr")"; then
		cat "$work_root/$name.stderr" >&2
		exit 1
	fi
	case "$outcome" in
	rejected) rejected_count=$((rejected_count + 1)) ;;
	warned) warned_count=$((warned_count + 1)) ;;
	*)
		printf 'compatibility manifest fixture %s has an unknown outcome: %s\n' "$name" "$outcome" >&2
		exit 1
		;;
	esac
done

printf 'compatibility manifest fixtures: PASS (%d rejected, %d warned)\n' "$rejected_count" "$warned_count"
