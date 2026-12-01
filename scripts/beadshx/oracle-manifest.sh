#!/usr/bin/env bash
set -euo pipefail

# Writes and checks the build manifest of the upstream oracle, BINARY.manifest.json next to the binary.
# engdocs/beadshx/operations/build-commands.md#upstream-oracle-build-manifest describes its fields.
#
#   write BINARY SOURCE-COMMIT  Records the checksum, the identity line and the Go build facts of a
#                               fresh build of SOURCE-COMMIT, and compares the checksum with the
#                               pinned one when the build has the pin's platform and toolchain.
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

# Prints the sha256 that .beads-toolchain pins.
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
	local build_info identity sha256 pinned_sha256 toolchain_sha256
	rm -f -- "$manifest" "$manifest.tmp"

	pinned_sha256="$(jq -er '.binary.sha256' "$repository_root/$baseline_path")"
	toolchain_sha256="$(toolchain_pin_sha256)"
	if [[ "$toolchain_sha256" != "$pinned_sha256" ]]; then
		printf 'the pinned oracle checksums disagree: %s pins %s, %s pins %s\n' \
			"$baseline_path" "$pinned_sha256" "$toolchain_pin_path" "$toolchain_sha256" >&2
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
		--slurpfile baselineFile "$repository_root/$baseline_path" \
		--arg lockPath "$lock_path" \
		--arg baselinePath "$baseline_path" \
		--arg toolchainPinPath "$toolchain_pin_path" \
		--arg sha256 "$sha256" \
		--arg identity "$identity" \
		--arg sourceCommit "$source_commit" \
		--arg builtAt "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
		def setting($key): [$buildInfo.Settings[] | select(.Key == $key) | .Value // ""] | first // "";
		def profile_text: "\(.go) \(.goos)/\(.goarch) with CGO_ENABLED=\(if .cgoEnabled then 1 else 0 end) and tags [\(.buildTags | join(","))]";
		{
			go: $buildInfo.GoVersion,
			goos: setting("GOOS"),
			goarch: setting("GOARCH"),
			cgoEnabled: (setting("CGO_ENABLED") == "1"),
			buildTags: (setting("-tags") | if . == "" then [] else split(",") end),
			ldflags: setting("-ldflags")
		} as $build |
		$baselineFile[0] as $baseline |
		{
			sha256: $baseline.binary.sha256,
			go: ("go" + $baseline.profile.go),
			goos: $baseline.profile.goos,
			goarch: $baseline.profile.goarch,
			cgoEnabled: $baseline.profile.cgoEnabled,
			buildTags: $baseline.profile.buildTags,
			sources: [$baselinePath, $toolchainPinPath]
		} as $pin |
		(
			[$build.go, $build.goos, $build.goarch, $build.cgoEnabled, ($build.buildTags | sort)] ==
			[$pin.go, $pin.goos, $pin.goarch, $pin.cgoEnabled, ($pin.buildTags | sort)]
		) as $samePlatform |
		{
			schemaVersion: 1,
			sha256: $sha256,
			identity: $identity,
			builtAt: $builtAt,
			source: {
				commit: $sourceCommit,
				lock: {path: $lockPath, commit: $lock[0].commit, version: $lock[0].version}
			},
			build: $build,
			pinnedChecksum: ((
				if ($samePlatform | not) then
					{status: "unpinned", detail: "no pinned checksum exists for \($build | profile_text)"}
				elif $pin.sha256 == $sha256 then
					{status: "match", detail: "the checksum is the pinned checksum for \($build | profile_text)"}
				else
					{status: "mismatch", detail: "the checksum differs from the pinned checksum for \($build | profile_text); the oracle build is not byte-reproducible"}
				end
			) + {pin: $pin})
		}' >"$manifest.tmp"
	mv -f -- "$manifest.tmp" "$manifest"

	local status detail
	status="$(jq -r '.pinnedChecksum.status' "$manifest")"
	detail="$(jq -r '.pinnedChecksum.detail' "$manifest")"
	if [[ "$status" == mismatch ]]; then
		printf 'warning: %s\n' "$detail" >&2
	fi
	printf 'oracle manifest: %s (pinned checksum: %s)\n' "$manifest" "$status"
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
