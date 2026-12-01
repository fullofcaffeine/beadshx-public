#!/usr/bin/env bash
set -euo pipefail

# Writes and checks the build manifest of the upstream oracle, BINARY.manifest.json next to the binary.
# engdocs/beadshx/operations/build-commands.md#upstream-oracle-build-manifest describes its fields.
#
#   write BINARY SOURCE-COMMIT  Records the checksum, the identity line and the Go build facts of a
#                               fresh build of SOURCE-COMMIT, and that the build is not
#                               byte-reproducible. It compares no build with the baseline artifact
#                               checksum, but fails unless the two files that record that checksum agree.
#   check BINARY                Fails unless the manifest exists, names the locked upstream commit,
#                               and records the sha256 of BINARY.

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
lock_path=upstream/locks/beads-v1.2.1.json
baseline_path=engdocs/beadshx/program/upstream-build-baseline.json
toolchain_pin_path=.beads-toolchain

usage() {
	printf 'usage: %s {write BINARY SOURCE-COMMIT|check BINARY}\n' "$0" >&2
	exit 2
}

sha256_of() {
	local digest
	if command -v sha256sum >/dev/null 2>&1; then
		digest="$(sha256sum <"$1")"
	else
		digest="$(shasum -a 256 <"$1")"
	fi
	printf '%s\n' "${digest%% *}"
}

# Prints the sha256 that .beads-toolchain records.
toolchain_pin_sha256() {
	local key value
	while IFS='=' read -r key value; do
		if [[ "$key" == sha256 ]]; then
			printf '%s\n' "$value"
			return 0
		fi
	done <"$repository_root/$toolchain_pin_path"
	printf '%s has no sha256 line\n' "$toolchain_pin_path" >&2
	return 1
}

write_manifest() {
	local binary="$1" source_commit="$2"
	local manifest="$binary.manifest.json"
	local build_info identity sha256 baseline_sha256 toolchain_sha256
	rm -f -- "$manifest" "$manifest.tmp"

	# Both files record the checksum of one artifact, the M00 baseline build, which the bd dispatcher
	# verifies. That checksum is not the expected checksum of a new build, but the files must agree.
	baseline_sha256="$(jq -er '.binary.sha256' "$repository_root/$baseline_path")"
	toolchain_sha256="$(toolchain_pin_sha256)"
	if [[ "$toolchain_sha256" != "$baseline_sha256" ]]; then
		printf 'the pinned oracle checksums disagree: %s pins %s, %s pins %s\n' \
			"$baseline_path" "$baseline_sha256" "$toolchain_pin_path" "$toolchain_sha256" >&2
		return 1
	fi

	# The build information in the binary records what upstream's make build used, which can differ
	# from the go command here: upstream's Makefile selects the Go version of upstream's go.mod.
	build_info="$(go version -m -json "$binary")"
	identity="$("$binary" version)"
	sha256="$(sha256_of "$binary")"

	jq -n \
		--argjson buildInfo "$build_info" \
		--slurpfile lock "$repository_root/$lock_path" \
		--arg lockPath "$lock_path" \
		--arg sha256 "$sha256" \
		--arg identity "$identity" \
		--arg sourceCommit "$source_commit" \
		--arg builtAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
		--arg reason "upstream's make build has no -trimpath, so each binary embeds the path of its build directory" '
		def setting($key): [$buildInfo.Settings[] | select(.Key == $key) | .Value // ""] | first // "";
		{
			schemaVersion: 1,
			sha256: $sha256,
			identity: $identity,
			builtAt: $builtAt,
			source: {
				commit: $sourceCommit,
				lock: {path: $lockPath, commit: $lock[0].commit, version: $lock[0].version}
			},
			build: {
				go: $buildInfo.GoVersion,
				goos: setting("GOOS"),
				goarch: setting("GOARCH"),
				cgoEnabled: (setting("CGO_ENABLED") == "1"),
				buildTags: (setting("-tags") | if . == "" then [] else split(",") end),
				ldflags: setting("-ldflags")
			},
			reproducible: false,
			reason: $reason
		}' >"$manifest.tmp"
	mv -f -- "$manifest.tmp" "$manifest"
	printf 'oracle manifest: %s\n' "$manifest"
}

check_manifest() {
	local binary="$1"
	local manifest="$binary.manifest.json"
	local locked_commit recorded_sha256 recorded_commit sha256
	if [[ ! -f "$manifest" ]]; then
		printf 'the upstream oracle build manifest is missing: %s\nRebuild the oracle with npm run build:oracle.\n' \
			"$manifest" >&2
		return 1
	fi
	if ! recorded_sha256="$(jq -er 'select(.schemaVersion == 1) | .sha256 | strings' "$manifest")" ||
		! recorded_commit="$(jq -er '.source.commit | strings' "$manifest")"; then
		printf 'the upstream oracle build manifest is not readable: %s\n' "$manifest" >&2
		return 1
	fi
	locked_commit="$(jq -er '.commit' "$repository_root/$lock_path")"
	if [[ "$recorded_commit" != "$locked_commit" ]]; then
		printf 'the upstream oracle was built from %s, not the locked commit %s: %s\nRebuild the oracle with npm run build:oracle.\n' \
			"$recorded_commit" "$locked_commit" "$manifest" >&2
		return 1
	fi
	sha256="$(sha256_of "$binary")"
	if [[ "$sha256" != "$recorded_sha256" ]]; then
		printf 'the upstream oracle sha256 %s does not match its manifest (%s): %s\nRebuild the oracle with npm run build:oracle.\n' \
			"$sha256" "$recorded_sha256" "$binary" >&2
		return 1
	fi
}

case "${1:-}" in
write)
	[[ $# -eq 3 ]] || usage
	write_manifest "$2" "$3"
	;;
check)
	[[ $# -eq 2 ]] || usage
	check_manifest "$2"
	;;
*) usage ;;
esac
