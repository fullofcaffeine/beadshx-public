#!/usr/bin/env bash
set -euo pipefail

# Tests scripts/beadshx/oracle-manifest.sh, which writes and checks the build manifest of the upstream
# oracle. Go builds a tiny fake oracle with the tags and ldflags of upstream's make build, into a
# fixture root that holds its own copies of the lock and the baseline artifact checksum.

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
# Writes the fixture's baseline artifact checksum, in both pin files, with the given build profile.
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

# The oracle build is not byte-reproducible: upstream's make build has no -trimpath. So the manifest
# records that fact and no comparison with the baseline artifact checksum.
manifest_keys='["build","builtAt","identity","reason","reproducible","schemaVersion","sha256","source"]'
/bin/cp -f "$repository_root/engdocs/beadshx/program/upstream-build-baseline.json" "$baseline"
/bin/cp -f "$repository_root/.beads-toolchain" "$toolchain_pin"
"$manifest_tool" write "$oracle" "$locked_commit" >"$test_root/write.stdout" 2>"$test_root/write.stderr" ||
	fail 'the writer failed' "$test_root/write.stderr"
[[ -f "$manifest" ]] || fail 'the writer did not write the manifest next to the binary'
jq -e \
	--arg sha256 "$oracle_sha" \
	--arg commit "$locked_commit" \
	--arg go "$go_version" \
	--arg goos "$goos" \
	--arg goarch "$goarch" \
	--argjson keys "$manifest_keys" '
	(keys == $keys) and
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
	.reproducible == false and
	(.reason | contains("-trimpath"))
' "$manifest" >/dev/null || fail 'the manifest does not record the build' "$manifest"
if [[ -s "$test_root/write.stderr" ]]; then
	fail 'the writer warned about a build' "$test_root/write.stderr"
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

# The baseline artifact checksum identifies one artifact, not the expected checksum of a new build. So
# the writer compares no build with it, even a build with the platform and toolchain of that artifact:
# it neither records a match nor warns about a difference.
zero_sha="0000000000000000000000000000000000000000000000000000000000000000"
for pinned_sha in "$oracle_sha" "$zero_sha"; do
	write_pins "$pinned_sha" "$fake_profile"
	"$manifest_tool" write "$oracle" "$locked_commit" >"$test_root/write.stdout" 2>"$test_root/write.stderr" ||
		fail "the writer failed with the baseline artifact checksum $pinned_sha" "$test_root/write.stderr"
	jq -e --arg sha256 "$oracle_sha" --argjson keys "$manifest_keys" '
		(keys == $keys) and .sha256 == $sha256 and .reproducible == false
	' "$manifest" >/dev/null ||
		fail "the manifest compares the build with the baseline artifact checksum $pinned_sha" "$manifest"
	if [[ -s "$test_root/write.stderr" ]]; then
		fail "the writer warned about the baseline artifact checksum $pinned_sha" "$test_root/write.stderr"
	fi
	if grep -Fq 'pinned checksum' "$test_root/write.stdout"; then
		fail "the writer reported a comparison with the baseline artifact checksum $pinned_sha" "$test_root/write.stdout"
	fi
	"$manifest_tool" check "$oracle" 2>"$test_root/check.stderr" ||
		fail "the check refused a build with the baseline artifact checksum $pinned_sha" "$test_root/check.stderr"
done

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
