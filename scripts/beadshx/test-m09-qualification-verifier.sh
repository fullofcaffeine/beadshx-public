#!/usr/bin/env bash
# Fast unit test for scripts/beadshx/verify-m09-qualification.sh (BHX-M09-11).
#
# Builds a synthetic signed M09-11 qualification bundle in a temporary directory
# using ssh-keygen -Y sign, proves verify-m09-qualification.sh PASSES on the
# valid bundle (including external allowed-signers verification), and proves it
# FAILS CLOSED on:
#   1. tampered artifact bytes
#   2. tampered manifest.json
#   3. missing signature
#   4. forged signature (signed by a different Ed25519 key)
#   5. verdict: "FAIL" (even when freshly re-signed)
#   6. missing required M09-11 requirement (even when freshly re-signed)
#   7. machine-local path leaked inside a bundle artifact
#   8. unhashed extra file smuggled into the bundle
#   9. unexplained mismatch (failureReason on a passing report case)
#  10. --require-external-key without --allowed-signers
#  11. rogue-signed bundle claiming external-ed25519 against pinned allowed-signers
#  12. partial 18-case report missing required differential/roundtrip/fault cases
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
verifier="$repository_root/scripts/beadshx/verify-m09-qualification.sh"

test_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-m09-verifier-test.XXXXXX")"
cleanup() {
	rm -rf -- "$test_root"
}
trap cleanup EXIT

fail() {
	printf 'test-m09-qualification-verifier: FAIL: %s\n' "$*" >&2
	exit 1
}

expect_fail() {
	local label="$1"
	shift
	if "$@" >/dev/null 2>&1; then
		fail "case '$label' unexpectedly passed"
	fi
	printf '[PASS] rejected %s\n' "$label"
}

sha256_file() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | awk '{print $1}'
	else
		shasum -a 256 "$1" | awk '{print $1}'
	fi
}

key_dir="$test_root/keys"
mkdir -p "$key_dir"
ssh-keygen -q -t ed25519 -N "" -C "beadshx-m09-qualification" -f "$key_dir/primary_key"
ssh-keygen -q -t ed25519 -N "" -C "beadshx-m09-qualification" -f "$key_dir/rogue_key"

allowed_signers="$key_dir/allowed_signers"
printf 'beadshx-m09-qualification %s %s\n' \
	"$(awk '{print $1}' "$key_dir/primary_key.pub")" \
	"$(awk '{print $2}' "$key_dir/primary_key.pub")" >"$allowed_signers"

rebuild_sums_and_sign() {
	local bundle="$1"
	local sign_key="$2"
	python3 - "$bundle" <<'PY'
import hashlib
from pathlib import Path
import sys

root = Path(sys.argv[1])
entries = []
for path in sorted(root.rglob("*"), key=lambda p: p.relative_to(root).as_posix()):
    if not path.is_file() or path.is_symlink():
        continue
    rel = path.relative_to(root).as_posix()
    if rel in ("SHA256SUMS", "SHA256SUMS.sig"):
        continue
    digest = hashlib.sha256(path.read_bytes()).hexdigest()
    entries.append(f"{digest}  {rel}\n")
(root / "SHA256SUMS").write_text("".join(entries), encoding="utf-8")
PY
	rm -f "$bundle/SHA256SUMS.sig"
	ssh-keygen -q -Y sign -f "$sign_key" -n "beadshx-m09-qualification" "$bundle/SHA256SUMS"
}

build_valid_bundle() {
	local bundle="$1"
	rm -rf -- "$bundle"
	mkdir -p "$bundle/logs"

	cp "$key_dir/primary_key.pub" "$bundle/bundle-signing.pub"
	local pub_sha
	pub_sha="$(sha256_file "$bundle/bundle-signing.pub")"

	for log_name in write-roundtrip claim-unclaim toolchain-schema-pin unit-of-work-proof locks-report privacy-check; do
		printf '[PASS] %s\n' "$log_name" >"$bundle/logs/${log_name}.log"
	done

	jq -n '{
		lane: "m09-qualify",
		commit: "0123456789abcdef0123456789abcdef01234567",
		runtime: {imageOS: "local", imageVersion: "local", kernel: "synthetic", go: "go1.26.11", node: "v24.18.1", gcc: "13"},
		sourceLocks: {schemaVersion: 1},
		toolchainLocks: {common: {go: "go1.26.11"}}
	}' >"$bundle/locks.json"

	jq -n '{
		schemaVersion: 1,
		verdict: "PASS",
		expectFail: false,
		total: 45,
		passed: 45,
		failed: 0,
		cases: [
			{mode: "differential", scenario: "label-add", milestoneTask: "beadshx-m09-01", passed: true},
			{mode: "differential", scenario: "label-remove", milestoneTask: "beadshx-m09-08", passed: true},
			{mode: "differential", scenario: "create-explicit-id", milestoneTask: "beadshx-m09-02", passed: true},
			{mode: "differential", scenario: "create-generated-id", milestoneTask: "beadshx-m09-02", passed: true},
			{mode: "differential", scenario: "update", milestoneTask: "beadshx-m09-05", passed: true},
			{mode: "differential", scenario: "claim-unclaim", milestoneTask: "beadshx-m09-04", passed: true},
			{mode: "differential", scenario: "close-reopen", milestoneTask: "beadshx-m09-06", passed: true},
			{mode: "differential", scenario: "comment-add", milestoneTask: "beadshx-m09-07", passed: true},
			{mode: "differential", scenario: "dep-add-remove", milestoneTask: "beadshx-m09-08", passed: true},
			{mode: "differential", scenario: "batch-deferred", milestoneTask: "beadshx-m09-01", passed: true},
			{mode: "differential", scenario: "wisp-write", milestoneTask: "beadshx-m09-01", passed: true},
			{mode: "differential", scenario: "lifecycle-stitched", milestoneTask: "beadshx-m09-11", passed: true},
			{mode: "roundtrip", scenario: "label-add", milestoneTask: "beadshx-m09-01", passed: true},
			{mode: "roundtrip", scenario: "label-remove", milestoneTask: "beadshx-m09-08", passed: true},
			{mode: "roundtrip", scenario: "create-explicit-id", milestoneTask: "beadshx-m09-02", passed: true},
			{mode: "roundtrip", scenario: "create-generated-id", milestoneTask: "beadshx-m09-02", passed: true},
			{mode: "roundtrip", scenario: "update", milestoneTask: "beadshx-m09-05", passed: true},
			{mode: "roundtrip", scenario: "claim-unclaim", milestoneTask: "beadshx-m09-04", passed: true},
			{mode: "roundtrip", scenario: "close-reopen", milestoneTask: "beadshx-m09-06", passed: true},
			{mode: "roundtrip", scenario: "comment-add", milestoneTask: "beadshx-m09-07", passed: true},
			{mode: "roundtrip", scenario: "dep-add-remove", milestoneTask: "beadshx-m09-08", passed: true},
			{mode: "roundtrip", scenario: "batch-deferred", milestoneTask: "beadshx-m09-01", passed: true},
			{mode: "roundtrip", scenario: "wisp-write", milestoneTask: "beadshx-m09-01", passed: true},
			{mode: "roundtrip", scenario: "lifecycle-stitched", milestoneTask: "beadshx-m09-11", passed: true},
			{mode: "fault-injection", scenario: "readonly-label-add", category: "fault", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "readonly-update", category: "fault", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "missing-issue-update", category: "fault", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "empty-label-add", category: "fault", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "self-cycle-dep-add", category: "fault", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "stale-if-status-update", category: "stale-cas", oracleExitCode: 13, candidateExitCode: 13, passed: true},
			{mode: "fault-injection", scenario: "stale-if-assignee-update", category: "stale-cas", oracleExitCode: 13, candidateExitCode: 13, passed: true},
			{mode: "fault-injection", scenario: "stale-unclaim-if-assignee", category: "stale-cas", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "duplicate-explicit-create", category: "duplicate", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "idempotent-same-actor-claim", category: "duplicate", oracleExitCode: 0, candidateExitCode: 0, passed: true},
			{mode: "fault-injection", scenario: "conflict-other-actor-claim", category: "duplicate", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "repeat-close-closed", category: "duplicate", oracleExitCode: 0, candidateExitCode: 0, passed: true},
			{mode: "fault-injection", scenario: "repeat-label-add", category: "duplicate", oracleExitCode: 0, candidateExitCode: 0, passed: true},
			{mode: "fault-injection", scenario: "repeat-dep-add", category: "duplicate", oracleExitCode: 0, candidateExitCode: 0, passed: true},
			{mode: "fault-injection", scenario: "rollback-invalid-parent-create", category: "rollback", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "rollback-invalid-metadata-update", category: "rollback", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "rollback-blocked-close", category: "rollback", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "fault-injection", scenario: "rollback-invalid-dep-create", category: "rollback", oracleExitCode: 1, candidateExitCode: 1, passed: true},
			{mode: "qualification", scenario: "concurrent-claim-race", category: "concurrency", passed: true},
			{mode: "qualification", scenario: "export-import-roundtrip", category: "export-import", passed: true},
			{mode: "qualification", scenario: "backup-restore-drill", category: "backup-restore", binaryRoles: {mutator: "candidate", backupSync: "candidate", backupRestore: "candidate"}, passed: true}
		]
	}' >"$bundle/write-roundtrip-report.json"

	jq -n --arg pubSha "$pub_sha" '{
		schemaVersion: 1,
		task: "beadshx-m09-11",
		code: "BHX-M09-11",
		gitCommit: "0123456789abcdef0123456789abcdef01234567",
		gitTree: "fedcba9876543210fedcba9876543210fedcba98",
		oracleSha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
		candidateSha256: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
		signingMode: "external-ed25519",
		signingNamespace: "beadshx-m09-qualification",
		signingPrincipal: "beadshx-m09-qualification",
		signingPublicKeyFile: "bundle-signing.pub",
		signingPublicKeySha256: $pubSha,
		checks: {
			"write-roundtrip": {status: "PASS", exitCode: 0, artifact: "write-roundtrip-report.json", log: "logs/write-roundtrip.log"},
			"claim-unclaim": {status: "PASS", exitCode: 0, log: "logs/claim-unclaim.log"},
			"toolchain-schema-pin": {status: "PASS", exitCode: 0, log: "logs/toolchain-schema-pin.log"},
			"unit-of-work-proof": {status: "PASS", exitCode: 0, log: "logs/unit-of-work-proof.log"},
			"locks-report": {status: "PASS", exitCode: 0, artifact: "locks.json", log: "logs/locks-report.log"},
			"privacy-check": {status: "PASS", exitCode: 0, log: "logs/privacy-check.log"}
		},
		requirements: {
			"core-write-lifecycle": {check: "write-roundtrip:lifecycle-stitched", status: "PASS"},
			"cross-binary-roundtrip": {check: "write-roundtrip:roundtrip", status: "PASS"},
			"rollback-non-mutation": {check: "write-roundtrip:rollback+unit-of-work-proof", status: "PASS"},
			"stale-revision-cas": {check: "write-roundtrip:stale-cas", status: "PASS"},
			"duplicate-request-semantics": {check: "write-roundtrip:duplicate", status: "PASS"},
			"concurrent-claim-safety": {check: "write-roundtrip:concurrent-claim-race+claim-unclaim", status: "PASS"},
			"export-import-roundtrip": {check: "write-roundtrip:export-import-roundtrip", status: "PASS"},
			"backup-restore-drill": {check: "write-roundtrip:backup-restore-drill", status: "PASS"},
			"schema-pin-preopen-guard": {check: "toolchain-schema-pin", status: "PASS"},
			"privacy-and-locks": {check: "privacy-check+locks-report", status: "PASS"}
		},
		artifacts: [
			"bundle-signing.pub",
			"locks.json",
			"logs/claim-unclaim.log",
			"logs/locks-report.log",
			"logs/privacy-check.log",
			"logs/toolchain-schema-pin.log",
			"logs/unit-of-work-proof.log",
			"logs/write-roundtrip.log",
			"manifest.json",
			"write-roundtrip-report.json"
		],
		verdict: "PASS"
	}' >"$bundle/manifest.json"

	rebuild_sums_and_sign "$bundle" "$key_dir/primary_key"
}

# 0. Valid signed bundle PASSES both self-contained and pinned allowed-signers verification.
valid_bundle="$test_root/valid"
build_valid_bundle "$valid_bundle"
"$verifier" "$valid_bundle" >/dev/null || fail "valid bundle failed default verification"
"$verifier" --allowed-signers "$allowed_signers" --require-external-key "$valid_bundle" >/dev/null ||
	fail "valid bundle failed pinned external allowed-signers verification"
printf '[PASS] verified valid signed bundle\n'

# 1. Tampered artifact bytes fail closed.
b1="$test_root/tampered-artifact"
cp -R "$valid_bundle" "$b1"
printf 'tampered\n' >>"$b1/logs/write-roundtrip.log"
expect_fail "tampered artifact bytes" "$verifier" "$b1"

# 2. Tampered manifest.json fails closed.
b2="$test_root/tampered-manifest"
cp -R "$valid_bundle" "$b2"
jq '.gitCommit = "ffffffffffffffffffffffffffffffffffffffff"' "$b2/manifest.json" >"$b2/manifest.tmp"
mv "$b2/manifest.tmp" "$b2/manifest.json"
expect_fail "tampered manifest.json" "$verifier" "$b2"

# 3. Missing signature fails closed.
b3="$test_root/missing-sig"
cp -R "$valid_bundle" "$b3"
rm -f "$b3/SHA256SUMS.sig"
expect_fail "missing signature" "$verifier" "$b3"

# 4. Forged signature (signed with rogue key) fails closed.
b4="$test_root/forged-sig"
cp -R "$valid_bundle" "$b4"
rm -f "$b4/SHA256SUMS.sig"
ssh-keygen -q -Y sign -f "$key_dir/rogue_key" -n "beadshx-m09-qualification" "$b4/SHA256SUMS"
expect_fail "forged signature (rogue key)" "$verifier" "$b4"
expect_fail "forged signature (pinned allowed-signers)" "$verifier" --allowed-signers "$allowed_signers" "$b4"

# 5. verdict: "FAIL" fails closed even when freshly re-signed.
b5="$test_root/verdict-fail"
cp -R "$valid_bundle" "$b5"
jq '.verdict = "FAIL"' "$b5/manifest.json" >"$b5/manifest.tmp"
mv "$b5/manifest.tmp" "$b5/manifest.json"
rebuild_sums_and_sign "$b5" "$key_dir/primary_key"
expect_fail "verdict=FAIL" "$verifier" "$b5"

# 6. Missing required M09-11 requirement fails closed even when freshly re-signed.
b6="$test_root/missing-req"
cp -R "$valid_bundle" "$b6"
jq 'del(.requirements["backup-restore-drill"])' "$b6/manifest.json" >"$b6/manifest.tmp"
mv "$b6/manifest.tmp" "$b6/manifest.json"
rebuild_sums_and_sign "$b6" "$key_dir/primary_key"
expect_fail "missing M09-11 requirement" "$verifier" "$b6"

# 7. Machine-local path leaked inside bundle fails closed even when freshly re-signed.
b7="$test_root/local-path-leak"
cp -R "$valid_bundle" "$b7"
printf 'leaked path: /%s/%s/private/checkout\n' Users example >>"$b7/logs/write-roundtrip.log"
rebuild_sums_and_sign "$b7" "$key_dir/primary_key"
expect_fail "machine-local path leak" "$verifier" "$b7"

# 8. Unhashed extra file smuggled into bundle fails closed.
b8="$test_root/unhashed-extra"
cp -R "$valid_bundle" "$b8"
printf 'unverified extra file\n' >"$b8/smuggled.txt"
expect_fail "unhashed extra file" "$verifier" "$b8"

# 9. Unexplained mismatch (failureReason set on a passing case) fails closed even when re-signed.
b9="$test_root/unexplained-mismatch"
cp -R "$valid_bundle" "$b9"
jq '.cases[0].failureReason = "ignored unexplained diff"' "$b9/write-roundtrip-report.json" >"$b9/report.tmp"
mv "$b9/report.tmp" "$b9/write-roundtrip-report.json"
rebuild_sums_and_sign "$b9" "$key_dir/primary_key"
expect_fail "unexplained mismatch in report" "$verifier" "$b9"

# 10. --require-external-key WITHOUT --allowed-signers (even when manifest claims external-ed25519) fails closed.
expect_fail "--require-external-key without --allowed-signers" \
	env -u BEADSHX_ALLOWED_SIGNERS_FILE "$verifier" --require-external-key "$valid_bundle"

# 11. Rogue self-signed bundle claiming external-ed25519 fails closed without --allowed-signers AND against trusted allowed-signers.
b11="$test_root/rogue-external-claim"
cp -R "$valid_bundle" "$b11"
cp "$key_dir/rogue_key.pub" "$b11/bundle-signing.pub"
rogue_pub_sha="$(sha256_file "$b11/bundle-signing.pub")"
jq --arg pubSha "$rogue_pub_sha" '.signingMode = "external-ed25519" | .signingPublicKeySha256 = $pubSha' \
	"$b11/manifest.json" >"$b11/manifest.tmp"
mv "$b11/manifest.tmp" "$b11/manifest.json"
rebuild_sums_and_sign "$b11" "$key_dir/rogue_key"
expect_fail "rogue external-ed25519 without --allowed-signers" \
	env -u BEADSHX_ALLOWED_SIGNERS_FILE "$verifier" --require-external-key "$b11"
expect_fail "rogue external-ed25519 against pinned allowed-signers" \
	"$verifier" --allowed-signers "$allowed_signers" --require-external-key "$b11"

# 12. Partial 18-case report (missing required differential/roundtrip/fault cases) fails closed even when freshly re-signed.
b12="$test_root/partial-18-case-report"
cp -R "$valid_bundle" "$b12"
jq '
	.cases = [
		.cases[] | select(
			(.mode == "differential" and .scenario == "lifecycle-stitched") or
			(.mode == "roundtrip" and .scenario == "lifecycle-stitched") or
			(.mode == "fault-injection" and .category != "fault") or
			(.mode == "qualification")
		)
	] |
	.total = (.cases | length) |
	.passed = .total |
	.failed = 0
' "$b12/write-roundtrip-report.json" >"$b12/report.tmp"
mv "$b12/report.tmp" "$b12/write-roundtrip-report.json"
rebuild_sums_and_sign "$b12" "$key_dir/primary_key"
expect_fail "partial 18-case report" "$verifier" "$b12"

printf 'M09-11 qualification verifier tests: PASS (1 valid + 12 negative fail-closed cases)\n'
