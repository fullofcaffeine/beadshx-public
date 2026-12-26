#!/usr/bin/env bash
# End-to-end regression suite for BHX-M12-11 (beadshx-m12.1):
# 1. .beads-toolchain schema= pin fails closed BEFORE opening embedded Dolt,
#    leaving .beads/embeddeddolt untouched (0 bytes modified), even when
#    BD_IGNORE_SCHEMA_SKEW=1 is set.
# 2. Conflicting or invalid CLI flags (e.g. unclaim --force --if-assignee,
#    unclaim --if-assignee "") fail at parse time BEFORE opening Dolt.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
candidate="${1:-$repository_root/build/bin/bdhx}"
case "$candidate" in
	/*) ;;
	*) candidate="$PWD/$candidate" ;;
esac

if [[ ! -x "$candidate" ]]; then
	printf 'bdhx binary is missing or not executable: %s\n' "$candidate" >&2
	exit 1
fi

test_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-schema-pin.XXXXXX")"
trap 'rm -rf -- "$test_root"' EXIT

ws="$test_root/ws"
mkdir -p "$ws/.beads/embeddeddolt/beads/.dolt"
chmod 700 "$ws/.beads"
printf '{"database":"beads","backend":"dolt","dolt_mode":"embedded"}\n' >"$ws/.beads/metadata.json"
printf 'sentinel-unopened-dolt\n' >"$ws/.beads/embeddeddolt/beads/.dolt/repo_state.json"
before_hash="$(shasum -a 256 "$ws/.beads/embeddeddolt/beads/.dolt/repo_state.json" | awk '{print $1}')"

# 1. Pin workspace to schema=53 (older than binary v65).
cat >"$ws/.beads-toolchain" <<'PIN'
format=1
client=stock-1.1.2-fixture
schema=53
PIN

expect_pin_refusal() {
	local label="$1"
	shift
	local out_err="$test_root/${label}.stderr"
	local status=0
	(cd "$ws" && "$@" >/dev/null 2>"$out_err") || status=$?
	if [[ "$status" -eq 0 ]]; then
		printf 'case %s unexpectedly succeeded on schema=53 pinned workspace\n' "$label" >&2
		exit 1
	fi
	if ! grep -Fq 'toolchain schema pin mismatch' "$out_err"; then
		printf 'case %s did not report toolchain schema pin mismatch:\n' "$label" >&2
		cat "$out_err" >&2
		exit 1
	fi
	if ! grep -Fq 'schema=53' "$out_err"; then
		printf 'case %s did not name pinned schema=53:\n' "$label" >&2
		cat "$out_err" >&2
		exit 1
	fi
}

expect_pin_refusal list "$candidate" list
expect_pin_refusal ready "$candidate" ready
expect_pin_refusal show "$candidate" show test-aaa
expect_pin_refusal create "$candidate" create "Should not open Dolt"
expect_pin_refusal unclaim "$candidate" unclaim test-aaa
expect_pin_refusal export-to-file "$candidate" export -o "$ws/out.jsonl"
if [[ -e "$ws/out.jsonl" ]] || find "$ws" -maxdepth 1 -name '.~out.jsonl.*' | grep -q .; then
	printf 'export -o leaked output or temp file after toolchain schema pin refusal\n' >&2
	ls -la "$ws" >&2
	exit 1
fi

# BD_IGNORE_SCHEMA_SKEW=1 must NOT bypass .beads-toolchain!
expect_pin_refusal ignore-skew-still-blocked env BD_IGNORE_SCHEMA_SKEW=1 "$candidate" list

# Malformed, corrupt non-k=v, missing-schema, unsupported format=2, and directory
# .beads-toolchain files MUST ALL fail closed even with BD_ALLOW_SCHEMA_PIN_OVERRIDE=1.
expect_invalid_pin() {
	local label="$1"
	local err_file="$test_root/${label}.stderr"
	local status=0
	(cd "$ws" && env BD_ALLOW_SCHEMA_PIN_OVERRIDE=1 "$candidate" list >/dev/null 2>"$err_file") || status=$?
	if [[ "$status" -eq 0 ]] || ! grep -Fq 'invalid .beads-toolchain' "$err_file"; then
		printf 'case %s did not fail closed with invalid .beads-toolchain:\n' "$label" >&2
		cat "$err_file" >&2
		exit 1
	fi
}

printf 'format=1\nschema=not-a-number\n' >"$ws/.beads-toolchain"
expect_invalid_pin malformed-schema
printf 'schema: 53\n' >"$ws/.beads-toolchain"
expect_invalid_pin corrupt-yaml
printf 'format=1\nclient=stock-1.1.2\n' >"$ws/.beads-toolchain"
expect_invalid_pin missing-schema
printf 'format=2\nschema=65\n' >"$ws/.beads-toolchain"
expect_invalid_pin unsupported-format
rm -f "$ws/.beads-toolchain"
mkdir -p "$ws/.beads-toolchain"
expect_invalid_pin directory-shaped-pin
rmdir "$ws/.beads-toolchain"

# Relative BEADS_DIR=".beads" must still enforce ./.beads-toolchain.
printf 'format=1\nschema=53\n' >"$ws/.beads-toolchain"
expect_pin_refusal relative-beads-dir env BEADS_DIR=".beads" "$candidate" list

# Redirected sidecar workspace: .beads/redirect in checkout points to out-of-tree
# storage without its own .beads-toolchain; checkout's .beads-toolchain MUST still block open.
sidecar="$test_root/sidecar-storage"
mkdir -p "$sidecar/.beads/embeddeddolt/beads/.dolt"
chmod 700 "$sidecar/.beads"
printf '{"database":"beads","backend":"dolt","dolt_mode":"embedded"}\n' >"$sidecar/.beads/metadata.json"
printf 'sentinel-sidecar-dolt\n' >"$sidecar/.beads/embeddeddolt/beads/.dolt/repo_state.json"
checkout="$test_root/redirect-checkout"
mkdir -p "$checkout/.beads"
chmod 700 "$checkout/.beads"
printf '%s\n' "$sidecar/.beads" >"$checkout/.beads/redirect"
printf 'format=1\nschema=53\n' >"$checkout/.beads-toolchain"
redirect_err="$test_root/redirect-pin.stderr"
redirect_status=0
(cd "$checkout" && "$candidate" list >/dev/null 2>"$redirect_err") || redirect_status=$?
if [[ "$redirect_status" -eq 0 ]] || ! grep -Fq 'toolchain schema pin mismatch' "$redirect_err"; then
	printf 'redirected sidecar checkout did not enforce checkout-root .beads-toolchain:\n' >&2
	cat "$redirect_err" >&2
	exit 1
fi
redirect_c_err="$test_root/redirect-pin-dash-c.stderr"
redirect_c_status=0
(cd "$test_root" && "$candidate" -C "$checkout" list >/dev/null 2>"$redirect_c_err") || redirect_c_status=$?
if [[ "$redirect_c_status" -eq 0 ]] || ! grep -Fq 'toolchain schema pin mismatch' "$redirect_c_err"; then
	printf 'redirected sidecar via -C did not enforce checkout-root .beads-toolchain:\n' >&2
	cat "$redirect_c_err" >&2
	exit 1
fi
redirect_env_err="$test_root/redirect-pin-env.stderr"
redirect_env_status=0
(cd "$test_root" && env BEADS_DIR="$checkout/.beads" "$candidate" list >/dev/null 2>"$redirect_env_err") || redirect_env_status=$?
if [[ "$redirect_env_status" -eq 0 ]] || ! grep -Fq 'toolchain schema pin mismatch' "$redirect_env_err"; then
	printf 'redirected sidecar via BEADS_DIR did not enforce checkout-root .beads-toolchain:\n' >&2
	cat "$redirect_env_err" >&2
	exit 1
fi
# Cross-workspace -C isolation: a schema=53 pin in CWD must NOT block -C into a schema=65 workspace.
ws65="$test_root/ws65"
mkdir -p "$ws65/.beads/embeddeddolt/beads/.dolt"
chmod 700 "$ws65/.beads"
printf '{"database":"beads","backend":"dolt","dolt_mode":"embedded"}\n' >"$ws65/.beads/metadata.json"
printf 'format=1\nschema=65\n' >"$ws65/.beads-toolchain"
cross_c_err="$test_root/cross-dash-c.stderr"
(cd "$ws" && "$candidate" -C "$ws65" list >/dev/null 2>"$cross_c_err") || true
if grep -Fq 'toolchain schema pin mismatch' "$cross_c_err"; then
	printf 'CWD schema=53 pin leaked into unrelated -C schema=65 workspace:\n' >&2
	cat "$cross_c_err" >&2
	exit 1
fi
sidecar_count="$(find "$sidecar/.beads/embeddeddolt" -type f | wc -l | tr -d ' ')"
if [[ "$sidecar_count" -ne 1 ]]; then
	printf 'sidecar embeddeddolt was modified despite checkout-root schema pin refusal (count=%s)\n' "$sidecar_count" >&2
	exit 1
fi

# Verify .beads/embeddeddolt had zero files added or modified.
after_hash="$(shasum -a 256 "$ws/.beads/embeddeddolt/beads/.dolt/repo_state.json" | awk '{print $1}')"
after_count="$(find "$ws/.beads/embeddeddolt" -type f | wc -l | tr -d ' ')"
if [[ "$before_hash" != "$after_hash" || "$after_count" -ne 1 ]]; then
	printf 'embeddeddolt directory was modified despite schema pin refusal (count=%s)\n' "$after_count" >&2
	exit 1
fi

# 2. Pre-open CLI flag validation must reject conflicting/invalid unclaim flags
#    BEFORE workspace discovery or Dolt open (even when .beads-toolchain pins schema=53).
printf 'format=1\nschema=53\n' >"$ws/.beads-toolchain"

mutex_err="$test_root/unclaim-mutex.stderr"
mutex_status=0
(cd "$ws" && "$candidate" unclaim test-aaa --force --if-assignee alice >/dev/null 2>"$mutex_err") || mutex_status=$?
if [[ "$mutex_status" -eq 0 ]] || ! grep -Fq 'if any flags in the group [force if-assignee]' "$mutex_err"; then
	printf 'unclaim --force --if-assignee did not fail at parse time before schema pin:\n' >&2
	cat "$mutex_err" >&2
	exit 1
fi

empty_err="$test_root/unclaim-empty-if-assignee.stderr"
empty_status=0
(cd "$ws" && "$candidate" unclaim test-aaa --if-assignee "" >/dev/null 2>"$empty_err") || empty_status=$?
if [[ "$empty_status" -eq 0 ]] || ! grep -Fq -- '--if-assignee requires a non-empty assignee' "$empty_err"; then
	printf 'unclaim --if-assignee "" did not fail before opening Dolt:\n' >&2
	cat "$empty_err" >&2
	exit 1
fi

# Confirm embeddeddolt is still completely untouched.
final_count="$(find "$ws/.beads/embeddeddolt" -type f | wc -l | tr -d ' ')"
if [[ "$final_count" -ne 1 ]]; then
	printf 'embeddeddolt directory was touched by invalid CLI flag invocations (count=%s)\n' "$final_count" >&2
	exit 1
fi

printf 'toolchain schema pin & pre-open CLI flag guard tests: PASS\n'
