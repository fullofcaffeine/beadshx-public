#!/usr/bin/env bash
set -euo pipefail

# Tests scripts/beadshx/oracle-manifest.sh, which writes and checks the build manifest of the upstream
# oracle. Go builds a tiny fake oracle with the tags and ldflags of upstream's make build, into a
# fixture root that holds its own copies of the lock and the pinned checksum.

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
test_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-oracle-manifest.XXXXXX")"
trap 'rm -rf -- "$test_root"' EXIT

fail() {
	printf 'oracle manifest: %s\n' "$1" >&2
	if [[ $# -ge 2 && -f "$2" ]]; then
		cat "$2" >&2
	fi
	exit 1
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

# The parity harness checks the oracle against its manifest before it trusts the oracle, the oracle
# build writes the manifest, and CI keeps the manifest with the oracle evidence.
parity="$repository_root/scripts/beadshx/test-parity-smoke.sh"
check_line="$(grep -n -F '"$repository_root/scripts/beadshx/oracle-manifest.sh" check "$oracle"' \
	"$parity" | cut -d: -f1 | head -n 1 || true)"
identity_line="$(grep -n -F 'oracle_identity="$(parity_identity "$oracle")"' "$parity" | cut -d: -f1 || true)"
if [[ -z "$check_line" || -z "$identity_line" || "$check_line" -ge "$identity_line" ]]; then
	fail 'the parity harness does not check the oracle manifest before it reads the oracle identity'
fi
grep -Fq '"$repository_root/scripts/beadshx/oracle-manifest.sh" write "$output" "$source_commit"' \
	"$repository_root/scripts/beadshx/build-upstream-oracle.sh" ||
	fail 'the oracle build does not write the manifest'
grep -Fq 'cp "$repository_root/build/bin/bd-upstream.manifest.json" "$evidence_root/bd-upstream.manifest.json"' \
	"$repository_root/scripts/beadshx/ci-hosted.sh" ||
	fail 'the hosted upstream-oracle lane does not keep the manifest'

fixture="$test_root/fixture"
mkdir -p "$fixture/scripts/beadshx" "$fixture/upstream/locks" "$fixture/engdocs/beadshx/program" \
	"$fixture/build/bin" "$test_root/fake"
/bin/cp -f "$repository_root/scripts/beadshx/oracle-manifest.sh" "$fixture/scripts/beadshx/oracle-manifest.sh"
/bin/cp -f "$repository_root/upstream/locks/beads-v1.2.1.json" "$fixture/upstream/locks/beads-v1.2.1.json"
manifest_tool="$fixture/scripts/beadshx/oracle-manifest.sh"
baseline="$fixture/engdocs/beadshx/program/upstream-build-baseline.json"
toolchain_pin="$fixture/.beads-toolchain"
locked_commit="$(jq -er '.commit' "$repository_root/upstream/locks/beads-v1.2.1.json")"

# Usage: write_pins SHA256 PROFILE-JSON
# Writes the fixture's pinned checksum, in both pin files, for the given build profile.
write_pins() {
	jq --arg sha256 "$1" --argjson profile "$2" '.binary.sha256 = $sha256 | .profile = $profile' \
		"$repository_root/engdocs/beadshx/program/upstream-build-baseline.json" >"$baseline"
	printf 'format=1\nsha256=%s\n' "$1" >"$toolchain_pin"
}

# A fake oracle that prints the identity line of the pinned upstream build.
cat >"$test_root/fake/go.mod" <<'EOF'
module example.invalid/fakeoracle

go 1.23
EOF
cat >"$test_root/fake/main.go" <<'EOF'
package main

import (
	"fmt"
	"os"
)

// Build is set with -ldflags, as upstream's make build sets it.
var Build = "dev"

func main() {
	if len(os.Args) == 2 && os.Args[1] == "version" {
		fmt.Printf("bd version 1.2.1 (%s)\n", Build)
		return
	}
	os.Exit(2)
}
EOF
oracle="$fixture/build/bin/bd-upstream"
manifest="$oracle.manifest.json"
(
	cd "$test_root/fake"
	GOWORK=off CGO_ENABLED=0 go build -tags gms_pure_go -ldflags '-X main.Build=634cbbc4b' -o "$oracle" .
)
/bin/cp -f "$oracle" "$test_root/oracle.original"
oracle_sha="$(sha256_of "$oracle")"
go_facts=()
while IFS= read -r fact; do
	go_facts+=("$fact")
done < <(cd "$test_root/fake" && go env GOVERSION GOOS GOARCH)
go_version="${go_facts[0]}"
goos="${go_facts[1]}"
goarch="${go_facts[2]}"
fake_profile="$(jq -cn --arg go "${go_version#go}" --arg goos "$goos" --arg goarch "$goarch" \
	'{go:$go, cgoEnabled:false, buildTags:["gms_pure_go"], goos:$goos, goarch:$goarch}')"

# The repository's own pin is a CGO build, so no pinned checksum exists for this build.
/bin/cp -f "$repository_root/engdocs/beadshx/program/upstream-build-baseline.json" "$baseline"
/bin/cp -f "$repository_root/.beads-toolchain" "$toolchain_pin"
"$manifest_tool" write "$oracle" "$locked_commit" >"$test_root/write.stdout" 2>"$test_root/write.stderr" ||
	fail 'the writer failed for an unpinned build' "$test_root/write.stderr"
[[ -f "$manifest" ]] || fail 'the writer did not write the manifest next to the binary'
jq -e \
	--arg sha256 "$oracle_sha" \
	--arg commit "$locked_commit" \
	--arg go "$go_version" \
	--arg goos "$goos" \
	--arg goarch "$goarch" \
	--slurpfile pin "$repository_root/engdocs/beadshx/program/upstream-build-baseline.json" '
	.schemaVersion == 1 and
	.sha256 == $sha256 and
	.identity == "bd version 1.2.1 (634cbbc4b)" and
	(.builtAt | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
	.source == {
		commit: $commit,
		lock: {path: "upstream/locks/beads-v1.2.1.json", commit: $commit, version: "v1.2.1"}
	} and
	.build == {
		go: $go,
		goos: $goos,
		goarch: $goarch,
		cgoEnabled: false,
		buildTags: ["gms_pure_go"],
		ldflags: "-X main.Build=634cbbc4b"
	} and
	.pinnedChecksum.status == "unpinned" and
	(.pinnedChecksum.detail | contains("no pinned checksum exists")) and
	.pinnedChecksum.pin.sha256 == $pin[0].binary.sha256 and
	.pinnedChecksum.pin.go == ("go" + $pin[0].profile.go) and
	.pinnedChecksum.pin.cgoEnabled == $pin[0].profile.cgoEnabled
' "$manifest" >/dev/null || fail 'the unpinned manifest does not record the build' "$manifest"
if [[ -s "$test_root/write.stderr" ]]; then
	fail 'the writer warned about an unpinned build' "$test_root/write.stderr"
fi

# The check accepts the binary that its manifest describes.
"$manifest_tool" check "$oracle" 2>"$test_root/check.stderr" ||
	fail 'the check refused the binary that its manifest describes' "$test_root/check.stderr"

# The check refuses a changed binary.
printf '\n' >>"$oracle"
if "$manifest_tool" check "$oracle" 2>"$test_root/check.stderr"; then
	fail 'the check accepted a binary that differs from its manifest'
fi
grep -Fq 'does not match its manifest' "$test_root/check.stderr" ||
	fail 'the check did not name the checksum difference' "$test_root/check.stderr"
/bin/cp -f "$test_root/oracle.original" "$oracle"

# The check refuses a manifest for another upstream commit.
/bin/cp -f "$manifest" "$test_root/manifest.original"
jq '.source.commit = "0000000000000000000000000000000000000000"' "$test_root/manifest.original" >"$manifest"
if "$manifest_tool" check "$oracle" 2>"$test_root/check.stderr"; then
	fail 'the check accepted a manifest for another upstream commit'
fi
grep -Fq 'not the locked commit' "$test_root/check.stderr" ||
	fail 'the check did not name the commit difference' "$test_root/check.stderr"

# The check refuses a binary without a manifest.
rm -f -- "$manifest"
if "$manifest_tool" check "$oracle" 2>"$test_root/check.stderr"; then
	fail 'the check accepted a binary without a manifest'
fi
grep -Fq 'manifest is missing' "$test_root/check.stderr" ||
	fail 'the check did not name the missing manifest' "$test_root/check.stderr"

# The same platform and toolchain as the pin: the writer compares the checksums.
write_pins "$oracle_sha" "$fake_profile"
"$manifest_tool" write "$oracle" "$locked_commit" >"$test_root/write.stdout" 2>"$test_root/write.stderr" ||
	fail 'the writer failed for a pinned build' "$test_root/write.stderr"
jq -e --arg sha256 "$oracle_sha" '
	.pinnedChecksum.status == "match" and .pinnedChecksum.pin.sha256 == $sha256
' "$manifest" >/dev/null || fail 'the manifest does not record the matching pinned checksum' "$manifest"
if [[ -s "$test_root/write.stderr" ]]; then
	fail 'the writer warned about a build that matches its pin' "$test_root/write.stderr"
fi

# A different checksum for the same platform and toolchain is recorded and reported, but the build
# stays usable: the oracle build is not byte-reproducible.
zero_sha="0000000000000000000000000000000000000000000000000000000000000000"
write_pins "$zero_sha" "$fake_profile"
"$manifest_tool" write "$oracle" "$locked_commit" >"$test_root/write.stdout" 2>"$test_root/write.stderr" ||
	fail 'the writer failed for a build that differs from its pin' "$test_root/write.stderr"
jq -e --arg sha256 "$oracle_sha" '
	.sha256 == $sha256 and .pinnedChecksum.status == "mismatch" and
	(.pinnedChecksum.detail | contains("not byte-reproducible"))
' "$manifest" >/dev/null || fail 'the manifest does not record the pinned checksum difference' "$manifest"
grep -Fq 'differs from the pinned checksum' "$test_root/write.stderr" ||
	fail 'the writer did not warn about the pinned checksum difference' "$test_root/write.stderr"
"$manifest_tool" check "$oracle" 2>"$test_root/check.stderr" ||
	fail 'the check refused a build that differs only from its pin' "$test_root/check.stderr"

# Another build tag is another toolchain profile.
write_pins "$oracle_sha" "$(jq -c '.buildTags = ["gms_pure_go", "other"]' <<<"$fake_profile")"
"$manifest_tool" write "$oracle" "$locked_commit" >"$test_root/write.stdout" 2>"$test_root/write.stderr" ||
	fail 'the writer failed for a build with other tags than its pin' "$test_root/write.stderr"
jq -e '.pinnedChecksum.status == "unpinned"' "$manifest" >/dev/null ||
	fail 'the writer compared checksums of different build tags' "$manifest"

# The two pin files must name the same checksum; the writer then leaves no manifest.
write_pins "$oracle_sha" "$fake_profile"
printf 'format=1\nsha256=%s\n' "$zero_sha" >"$toolchain_pin"
if "$manifest_tool" write "$oracle" "$locked_commit" >"$test_root/write.stdout" 2>"$test_root/write.stderr"; then
	fail 'the writer accepted pin files with different checksums'
fi
grep -Fq 'pinned oracle checksums disagree' "$test_root/write.stderr" ||
	fail 'the writer did not name the pin difference' "$test_root/write.stderr"
[[ ! -e "$manifest" ]] || fail 'the writer left a manifest after it failed'

printf 'oracle build manifest: PASS\n'
