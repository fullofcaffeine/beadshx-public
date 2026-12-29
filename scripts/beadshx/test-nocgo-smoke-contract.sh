#!/usr/bin/env bash
# Verify that scripts/beadshx/test-nocgo-smoke.sh rejects missing generated
# source, a CGO-enabled build, and a wrong embedded refusal, while accepting a
# conforming no-CGO build.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-nocgo-contract.XXXXXX")"
trap 'rm -rf -- "$fixture"' EXIT

repo="$fixture/repo"
bin="$fixture/bin"
mkdir -p \
	"$repo/scripts/beadshx" \
	"$repo/engdocs/beadshx/program" \
	"$repo/release" \
	"$repo/cmd/bd" \
	"$repo/generated/go/bdhx" \
	"$bin"

cp -f "$repository_root/.buildflags" "$repo/.buildflags"
cp -f "$repository_root/engdocs/beadshx/program/toolchain-locks.json" \
	"$repo/engdocs/beadshx/program/toolchain-locks.json"
cp -f "$repository_root/release/identity-policy.json" \
	"$repo/release/identity-policy.json"
cp -f "$repository_root/cmd/bd/store_factory_nocgo.go" \
	"$repo/cmd/bd/store_factory_nocgo.go"
cp -f "$repository_root/scripts/beadshx/assert-disposable-workspace.sh" \
	"$repo/scripts/beadshx/assert-disposable-workspace.sh"
cp -f "$repository_root/scripts/beadshx/test-nocgo-smoke.sh" \
	"$repo/scripts/beadshx/test-nocgo-smoke.sh"
chmod +x "$repo/scripts/beadshx/"*.sh

expected_identity="$(jq -er '.binaries.developmentIdentity' "$repo/release/identity-policy.json")"
expected_refusal="$fixture/expected-refusal.txt"
python3 - "$repo/cmd/bd/store_factory_nocgo.go" "$expected_refusal" <<'PY'
import pathlib, re, sys
source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
match = re.search(r"const\s+nocgoEmbeddedErrMsg\s*=\s*`([^`]*)`", source, re.S)
assert match is not None
pathlib.Path(sys.argv[2]).write_text(
    f"Error: failed to open database: {match.group(1)}\n",
    encoding="utf-8",
)
PY

cat >"$bin/go" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
: >"$FAKE_GO_RAN"
case "${1:-}" in
test)
	if [[ "${CGO_ENABLED:-}" != "0" ]]; then
		printf 'expected CGO_ENABLED=0 for go test, got %s\n' "${CGO_ENABLED:-unset}" >&2
		exit 1
	fi
	exit 0
	;;
build)
	if [[ "${CGO_ENABLED:-}" != "0" ]]; then
		printf 'expected CGO_ENABLED=0 for go build, got %s\n' "${CGO_ENABLED:-unset}" >&2
		exit 1
	fi
	out=""
	shift
	while [[ $# -gt 0 ]]; do
		if [[ "$1" == "-o" ]]; then
			out="$2"
			shift 2
		else
			shift
		fi
	done
	cat >"$out" <<'BIN'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "--readonly" ]]; then
	shift
fi
case "${1:-}" in
version|--version)
	if [[ "${2:-}" == "--json" ]]; then
		printf '{"schema_version":1,"identity":"%s","compatibility":{"project":"Beads","version":"v1.2.1"}}\n' "$FAKE_IDENTITY"
	else
		printf '%s\n' "$FAKE_IDENTITY"
	fi
	;;
help|--help)
	printf 'Usage:\n  bdhx [command]\n'
	;;
where)
	printf '%s/.beads\n' "$PWD"
	;;
list|info|status|ready|ping)
	if [[ "$FAKE_REFUSAL_MODE" == "wrong" ]]; then
		printf 'Error: wrong refusal\n' >&2
		exit 1
	fi
	if [[ "$FAKE_REFUSAL_MODE" == "zero" ]]; then
		exit 0
	fi
	cat "$FAKE_REFUSAL_FILE" >&2
	exit 1
	;;
*)
	printf 'unexpected arg: %s\n' "${1:-}" >&2
	exit 2
	;;
esac
BIN
	chmod +x "$out"
	exit 0
	;;
version)
	printf '\tpath\tgithub.com/fullofcaffeine/beadshx/generated/go/bdhx\n'
	printf '\tbuild\t-tags=gms_pure_go\n'
	printf '\tbuild\tCGO_ENABLED=%s\n' "$FAKE_CGO_META"
	exit 0
	;;
*)
	printf 'unexpected go invocation: %s\n' "$*" >&2
	exit 2
	;;
esac
STUB
chmod +x "$bin/go"

run_case() {
	local name="$1" cgo_meta="$2" refusal_mode="$3"
	rm -f "$fixture/go-ran"
	case_status=0
	PATH="$bin:$PATH" \
		FAKE_GO_RAN="$fixture/go-ran" \
		FAKE_IDENTITY="$expected_identity" \
		FAKE_REFUSAL_FILE="$expected_refusal" \
		FAKE_CGO_META="$cgo_meta" \
		FAKE_REFUSAL_MODE="$refusal_mode" \
		"$repo/scripts/beadshx/test-nocgo-smoke.sh" >"$fixture/$name.log" 2>&1 || case_status=$?
}

fail_case() {
	printf 'no-CGO smoke contract %s\n' "$1" >&2
	sed -n '1,30p' "$fixture/$2.log" >&2
	exit 1
}

# 1. Missing generated ownership manifest fails before running go
run_case missing-generated 0 exact
if [[ "$case_status" == 0 ]]; then
	fail_case "accepted missing generated Go source" missing-generated
fi
if [[ -e "$fixture/go-ran" ]]; then
	fail_case "invoked go before rejecting missing generated source" missing-generated
fi
if ! grep -Fq 'generated bootstrap source is missing' "$fixture/missing-generated.log"; then
	fail_case "did not report missing generated source" missing-generated
fi

printf '{}\n' >"$repo/generated/go/bdhx/.reflaxe-go-owned.json"

# 2. Conforming no-CGO binary passes
run_case conforming 0 exact
if [[ "$case_status" != 0 ]]; then
	fail_case "rejected conforming no-CGO binary (exit $case_status)" conforming
fi

# 3. Binary built with CGO_ENABLED=1 is rejected
run_case cgo-enabled 1 exact
if [[ "$case_status" == 0 ]]; then
	fail_case "accepted a binary with CGO_ENABLED=1 metadata" cgo-enabled
fi

# 4. Wrong refusal message is rejected
run_case wrong-refusal 0 wrong
if [[ "$case_status" == 0 ]]; then
	fail_case "accepted wrong embedded refusal text" wrong-refusal
fi

# 5. Zero exit on embedded command is rejected
run_case zero-exit 0 zero
if [[ "$case_status" == 0 ]]; then
	fail_case "accepted exit 0 for embedded open in no-CGO build" zero-exit
fi

printf 'no-CGO compile-and-smoke contract: PASS\n'
