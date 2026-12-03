#!/usr/bin/env bash
# Compiles the domain contract tests through the locked haxe.go and runs the
# native binaries.
#
# Why: test/identifiers and test/issue_model also run under --interp, but no
# bdhx command reaches most of the domain modules yet, so no other gate
# compiles them to Go. This lane shows a compiler defect in the domain code
# before the typed ports (BHX-M07-08) use it.
# What: one haxe run of test/domain_native/compile.hxml writes a standalone Go
# module for each test under build/domain-native/, never under generated/.
# Each module is built and run. A test passes when its binary exits 0 and
# prints exactly the PASS line that its --interp run prints.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# test/domain_native/compile.hxml writes each module below this directory.
output_root="$repository_root/build/domain-native"
export GOWORK=off
GOTOOLCHAIN="$(jq -er '.common.go' \
	"$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN

# Each entry is a test directory and the line that its Main prints on success.
tests=(
	"identifiers|identifier Haxe contracts: PASS"
	"issue_model|issue model Haxe contracts: PASS"
)

# The lane owns this directory. A module from an earlier run must not build.
rm -rf -- "$output_root"
mkdir -p "$output_root/bin"
cd "$repository_root"
"$repository_root/node_modules/.bin/haxe" test/domain_native/compile.hxml 2>&1 |
	tee "$output_root/haxe.log"
# The same rule as generate-source.sh: typed go.* use belongs in a @:goNative
# extern module.
if grep -q 'NativeAuthorityGate' "$output_root/haxe.log"; then
	printf 'domain native: haxe.go reported a native authority warning; move typed go.* use into a @:goNative extern module\n' >&2
	exit 1
fi

for entry in "${tests[@]}"; do
	name="${entry%%|*}"
	expected="${entry#*|}"
	status=0
	(cd "$output_root/$name" && go build -tags=gms_pure_go -o "$output_root/bin/$name" .) ||
		status=$?
	if [[ "$status" -ne 0 ]]; then
		printf 'domain native: the Go that haxe.go generated for %s does not build\n' "$name" >&2
		exit "$status"
	fi
	actual="$("$output_root/bin/$name")" || status=$?
	if [[ "$status" -ne 0 || "$actual" != "$expected" ]]; then
		printf 'domain native: %s failed with exit status %d\n' "$name" "$status" >&2
		printf '  expected output: %s\n  actual output:   %s\n' "$expected" "$actual" >&2
		printf 'Run test/%s/compile.hxml (--interp) too. If it passes, the native failure points at haxe.go.\n' \
			"$name" >&2
		exit 1
	fi
	printf '%s (native)\n' "$actual"
done
