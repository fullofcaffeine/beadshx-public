#!/usr/bin/env bash
# Build bdhx with CGO_ENABLED=0 and the repository build tags, then run the
# ADR 0010 clause 8 no-CGO smoke suite (version, help, and upstream's exact
# embedded-requires-CGO refusal in a disposable workspace).
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
export CGO_ENABLED=0
# shellcheck source=../../.buildflags
source "$repository_root/.buildflags"

go_toolchain="$(jq -er '.common.go' \
	"$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOWORK=off
export GOTOOLCHAIN="$go_toolchain"

generated_root="$repository_root/generated/go/bdhx"
if [[ ! -f "$generated_root/.reflaxe-go-owned.json" ]]; then
	printf 'generated bootstrap source is missing; run the generate command first\n' >&2
	exit 1
fi

policy="$repository_root/release/identity-policy.json"
expected_identity="$(jq -er '.binaries.developmentIdentity' "$policy")"

test_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-nocgo-smoke.XXXXXX")"
trap 'rm -rf -- "$test_root"' EXIT

binary="$test_root/bdhx-nocgo"
(
	if [[ -n "$(find "$repository_root/internal/beadshx" -type f -name '*.go' 2>/dev/null)" ]]; then
		(cd "$repository_root" && CGO_ENABLED=0 go test -tags "$BEADS_BUILD_TAGS" ./internal/beadshx/...)
	fi
	cd "$repository_root/generated/go"
	CGO_ENABLED=0 go test -mod=readonly -tags "$BEADS_BUILD_TAGS" ./bdhx
	CGO_ENABLED=0 go build -mod=readonly -tags "$BEADS_BUILD_TAGS" -trimpath -ldflags='-s -w' \
		-o "$binary" ./bdhx
)

build_info="$test_root/build-info.txt"
go version -m "$binary" >"$build_info"
if ! grep -Eq '^[[:space:]]+build[[:space:]]+CGO_ENABLED=0$' "$build_info"; then
	printf 'no-CGO binary did not record CGO_ENABLED=0 in go version -m:\n' >&2
	cat "$build_info" >&2
	exit 1
fi
if grep -Eq '^[[:space:]]+build[[:space:]]+CGO_ENABLED=1$' "$build_info"; then
	printf 'no-CGO binary unexpectedly recorded CGO_ENABLED=1 in go version -m\n' >&2
	exit 1
fi
if ! grep -Eq "^[[:space:]]+build[[:space:]]+-tags=.*${BEADS_BUILD_TAGS}" "$build_info"; then
	printf 'no-CGO binary did not record -tags=%s in go version -m:\n' "$BEADS_BUILD_TAGS" >&2
	cat "$build_info" >&2
	exit 1
fi

workspace="$test_root/work"
mkdir -p "$workspace" "$test_root/home" "$test_root/user-config" "$test_root/tmp"
: >"$workspace/.beadshx-disposable-fixture"
"$repository_root/scripts/beadshx/assert-disposable-workspace.sh" "$workspace" >/dev/null

run_case() {
	local name="$1"
	shift
	local stdout="$test_root/$name.stdout"
	local stderr="$test_root/$name.stderr"
	local exit_file="$test_root/$name.exit"

	set +e
	(
		cd "$workspace"
		env \
			-u BEADS_DB \
			-u BEADS_DIR \
			-u BD_DB \
			-u GT_ROOT \
			-u BEADS_DOLT_SERVER_MODE \
			-u BEADS_DOLT_SHARED_SERVER \
			-u BD_JSON_ENVELOPE \
			-u GIT_DIR \
			-u GIT_WORK_TREE \
			-u GIT_INDEX_FILE \
			HOME="$test_root/home" \
			XDG_CONFIG_HOME="$test_root/user-config" \
			TMPDIR="$test_root/tmp" \
			BEADS_TELEMETRY_DISABLED=1 \
			BEADS_NO_AUTO_FLUSH=1 \
			NO_COLOR=1 \
			"$binary" "$@"
	) >"$stdout" 2>"$stderr"
	printf '%s\n' "$?" >"$exit_file"
	set -e
}

# 1. Version identity smoke
run_case version version
[[ "$(<"$test_root/version.exit")" == 0 ]]
[[ "$(<"$test_root/version.stdout")" == "$expected_identity" ]]
[[ ! -s "$test_root/version.stderr" ]]

run_case version_flag --version
[[ "$(<"$test_root/version_flag.exit")" == 0 ]]
[[ ! -s "$test_root/version_flag.stderr" ]]
cmp -s "$test_root/version.stdout" "$test_root/version_flag.stdout"

run_case version_json version --json
[[ "$(<"$test_root/version_json.exit")" == 0 ]]
[[ ! -s "$test_root/version_json.stderr" ]]
jq -e --arg identity "$expected_identity" '
	.schema_version == 1 and
	.identity == $identity and
	.compatibility.project == "Beads" and
	.compatibility.version == "v1.2.1"
' "$test_root/version_json.stdout" >/dev/null

# 2. Help smoke
run_case help help
[[ "$(<"$test_root/help.exit")" == 0 ]]
[[ ! -s "$test_root/help.stderr" ]]
grep -Fq 'Usage:' "$test_root/help.stdout"
grep -Fq 'bdhx [command]' "$test_root/help.stdout"

run_case help_flag --help
[[ "$(<"$test_root/help_flag.exit")" == 0 ]]
[[ ! -s "$test_root/help_flag.stderr" ]]
cmp -s "$test_root/help.stdout" "$test_root/help_flag.stdout"

# 3. No-CGO embedded open refusal matching pinned upstream nocgoEmbeddedErrMsg
mkdir -p "$workspace/.beads/embeddeddolt"
chmod 700 "$workspace/.beads"
cat >"$workspace/.beads/metadata.json" <<'JSON'
{"database":"dolt","backend":"dolt","dolt_mode":"embedded","dolt_database":"beads"}
JSON

expected_refusal="$test_root/expected-nocgo-refusal.stderr"
python3 - "$repository_root/cmd/bd/store_factory_nocgo.go" "$expected_refusal" <<'PY'
import pathlib, re, sys

source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
match = re.search(r"const\s+nocgoEmbeddedErrMsg\s*=\s*`([^`]*)`", source, re.S)
if not match:
    sys.stderr.write(f"could not extract nocgoEmbeddedErrMsg from {sys.argv[1]}\n")
    sys.exit(1)
pathlib.Path(sys.argv[2]).write_text(
    f"Error: failed to open database: {match.group(1)}\n",
    encoding="utf-8",
)
PY

workspace_snapshot() {
	(
		cd "$workspace"
		find .beads -print | LC_ALL=C sort
		shasum -a 256 .beads/metadata.json
	)
}
before_state="$(workspace_snapshot)"

# Strict --readonly must not touch workspace state at all (not even .local_version).
run_case embedded_readonly_list --readonly list
[[ "$(<"$test_root/embedded_readonly_list.exit")" == 1 ]]
[[ ! -s "$test_root/embedded_readonly_list.stdout" ]]
cmp -s "$expected_refusal" "$test_root/embedded_readonly_list.stderr"
if [[ "$before_state" != "$(workspace_snapshot)" ]]; then
	printf 'no-CGO --readonly smoke modified disposable workspace state\n' >&2
	exit 1
fi

for command_name in list info status ready ping; do
	run_case "embedded_${command_name}" "$command_name"
	if [[ "$(<"$test_root/embedded_${command_name}.exit")" != 1 ]]; then
		printf 'no-CGO embedded %s exited %s (want 1)\n' \
			"$command_name" "$(<"$test_root/embedded_${command_name}.exit")" >&2
		cat "$test_root/embedded_${command_name}.stderr" >&2
		exit 1
	fi
	if [[ -s "$test_root/embedded_${command_name}.stdout" ]]; then
		printf 'no-CGO embedded %s wrote unexpected stdout:\n' "$command_name" >&2
		cat "$test_root/embedded_${command_name}.stdout" >&2
		exit 1
	fi
	if ! cmp -s "$expected_refusal" "$test_root/embedded_${command_name}.stderr"; then
		printf 'no-CGO embedded %s refusal differed from upstream nocgoEmbeddedErrMsg:\n' \
			"$command_name" >&2
		diff -u "$expected_refusal" "$test_root/embedded_${command_name}.stderr" >&2 || true
		exit 1
	fi
done

run_case embedded_where where
[[ "$(<"$test_root/embedded_where.exit")" == 0 ]]
[[ ! -s "$test_root/embedded_where.stderr" ]]
grep -Fq '.beads' "$test_root/embedded_where.stdout"

# Non-readonly commands run upstream's pre-run trackBdVersion (writing .beads/.local_version)
# before opening the store; no other workspace file or metadata.json may change.
rm -f -- "$workspace/.beads/.local_version"
after_state="$(workspace_snapshot)"
if [[ "$before_state" != "$after_state" ]]; then
	printf 'no-CGO smoke modified disposable workspace state beyond .local_version\n' >&2
	exit 1
fi

printf 'BeadsHX no-CGO compile and smoke: PASS\n'
