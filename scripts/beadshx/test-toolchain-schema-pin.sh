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

# BD_IGNORE_SCHEMA_SKEW=1 must NOT bypass .beads-toolchain!
expect_pin_refusal ignore-skew-still-blocked env BD_IGNORE_SCHEMA_SKEW=1 "$candidate" list

# Malformed .beads-toolchain must fail closed even with BD_ALLOW_SCHEMA_PIN_OVERRIDE=1.
printf 'format=1\nschema=not-a-number\n' >"$ws/.beads-toolchain"
malformed_err="$test_root/malformed.stderr"
malformed_status=0
(cd "$ws" && env BD_ALLOW_SCHEMA_PIN_OVERRIDE=1 "$candidate" list >/dev/null 2>"$malformed_err") || malformed_status=$?
if [[ "$malformed_status" -eq 0 ]] || ! grep -Fq 'invalid .beads-toolchain' "$malformed_err"; then
	printf 'malformed .beads-toolchain did not fail closed under override:\n' >&2
	cat "$malformed_err" >&2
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
