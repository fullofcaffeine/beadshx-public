#!/usr/bin/env bash
# Fail-closed verifier for BHX-M09-11 (beadshx-m09-11) signed qualification bundles.
#
# Usage:
#   verify-m09-qualification.sh [--allowed-signers FILE] [--require-external-key] <BUNDLE_DIR>
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
allowed_signers="${BEADSHX_ALLOWED_SIGNERS_FILE:-}"
require_external_key=0
positional=()

while [[ $# -gt 0 ]]; do
	case "$1" in
	--allowed-signers)
		if [[ $# -lt 2 ]]; then
			printf 'verify-m09-qualification: --allowed-signers requires a file path\n' >&2
			exit 2
		fi
		allowed_signers="$2"
		shift 2
		;;
	--allowed-signers=*)
		allowed_signers="${1#--allowed-signers=}"
		shift
		;;
	--require-external-key)
		require_external_key=1
		shift
		;;
	-h|--help)
		sed -n '2,6p' "$0"
		exit 0
		;;
	*)
		positional+=("$1")
		shift
		;;
	esac
done

if [[ "${#positional[@]}" -ne 1 ]]; then
	printf 'usage: %s [--allowed-signers FILE] [--require-external-key] <BUNDLE_DIR>\n' "$0" >&2
	exit 2
fi

bundle_dir="${positional[0]}"
fail() {
	printf 'verify-m09-qualification: FAIL: %s\n' "$*" >&2
	exit 1
}

if [[ "$require_external_key" -eq 1 && -z "$allowed_signers" ]]; then
	fail "--require-external-key requires --allowed-signers FILE (or BEADSHX_ALLOWED_SIGNERS_FILE); refusing to trust in-bundle bundle-signing.pub"
fi

if [[ -L "$bundle_dir" || ! -d "$bundle_dir" ]]; then
	fail "bundle directory does not exist or is a symlink: $bundle_dir"
fi

for required_file in manifest.json SHA256SUMS SHA256SUMS.sig bundle-signing.pub locks.json write-roundtrip-report.json; do
	target="$bundle_dir/$required_file"
	if [[ -L "$target" || ! -f "$target" ]]; then
		fail "missing required bundle file (or symlink): $required_file"
	fi
done

manifest="$bundle_dir/manifest.json"
sums="$bundle_dir/SHA256SUMS"
sig="$bundle_dir/SHA256SUMS.sig"
pub="$bundle_dir/bundle-signing.pub"
report="$bundle_dir/write-roundtrip-report.json"
locks="$bundle_dir/locks.json"

# 1. Validate manifest.json schema, signing metadata, verdict == PASS, and ALL required M09-11 requirements.
jq -e --argjson requireExternal "$require_external_key" '
	. as $root |
	.schemaVersion == 1 and
	.task == "beadshx-m09-11" and
	.code == "BHX-M09-11" and
	(.gitCommit | type == "string" and test("^[0-9a-f]{40}$")) and
	(.gitTree | type == "string" and test("^[0-9a-f]{40}$")) and
	(.oracleSha256 | type == "string" and test("^[0-9a-f]{64}$")) and
	(.candidateSha256 | type == "string" and test("^[0-9a-f]{64}$")) and
	(.signingPublicKeySha256 | type == "string" and test("^[0-9a-f]{64}$")) and
	(.signingMode == "ephemeral-ed25519" or .signingMode == "external-ed25519") and
	(($requireExternal == 0) or .signingMode == "external-ed25519") and
	.signingNamespace == "beadshx-m09-qualification" and
	.signingPrincipal == "beadshx-m09-qualification" and
	.signingPublicKeyFile == "bundle-signing.pub" and
	.verdict == "PASS" and
	(.checks | type == "object" and length >= 6) and
	all(.checks[]; .status == "PASS" and .exitCode == 0) and
	(.artifacts | type == "array" and length >= 4) and
	(.artifacts == (.artifacts | unique | sort)) and
	(.artifacts | index("manifest.json") != null) and
	(.artifacts | index("bundle-signing.pub") != null) and
	(.artifacts | index("locks.json") != null) and
	(.artifacts | index("write-roundtrip-report.json") != null) and
	(.requirements | type == "object") and
	all([
		"core-write-lifecycle",
		"cross-binary-roundtrip",
		"rollback-non-mutation",
		"stale-revision-cas",
		"duplicate-request-semantics",
		"concurrent-claim-safety",
		"export-import-roundtrip",
		"backup-restore-drill",
		"schema-pin-preopen-guard",
		"privacy-and-locks"
	][]; . as $req |
		($root.requirements[$req] | type == "object" and .status == "PASS" and (.check | type == "string" and length > 0)))
' "$manifest" >/dev/null || fail "manifest.json failed schema, verdict, check, or required M09-11 requirement verification"

# 2. Verify every SHA-256 digest in SHA256SUMS, completeness against manifest.json, and absence of unhashed files or symlinks.
python3 - "$bundle_dir" <<'PY'
import hashlib
import json
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
manifest = json.loads((root / "manifest.json").read_text(encoding="utf-8"))
sums_text = (root / "SHA256SUMS").read_text(encoding="utf-8")

line_re = re.compile(r"^([0-9a-f]{64})  (.+)$")
recorded = {}
lines = sums_text.splitlines()
if not lines:
    raise SystemExit("SHA256SUMS is empty")

for idx, line in enumerate(lines, start=1):
    m = line_re.match(line)
    if not m:
        raise SystemExit(f"SHA256SUMS line {idx} is malformed")
    digest, rel = m.group(1), m.group(2)
    if rel.startswith("/") or ".." in Path(rel).parts or rel in ("SHA256SUMS", "SHA256SUMS.sig"):
        raise SystemExit(f"SHA256SUMS line {idx} contains illegal path: {rel}")
    if rel in recorded:
        raise SystemExit(f"SHA256SUMS contains duplicate entry for {rel}")
    recorded[rel] = digest

# Ensure every artifact named in manifest.json is covered by SHA256SUMS.
manifest_artifacts = set(manifest["artifacts"])
missing_from_sums = sorted(manifest_artifacts - set(recorded))
if missing_from_sums:
    raise SystemExit(f"manifest artifacts missing from SHA256SUMS: {missing_from_sums}")

# Ensure every file on disk (except SHA256SUMS and SHA256SUMS.sig) is covered by SHA256SUMS, and no symlinks exist.
disk_files = set()
for path in root.rglob("*"):
    if path.is_symlink():
        raise SystemExit(f"bundle contains symbolic link: {path.relative_to(root)}")
    if path.is_dir():
        continue
    if not path.is_file():
        raise SystemExit(f"bundle contains non-regular file: {path.relative_to(root)}")
    rel = path.relative_to(root).as_posix()
    if rel in ("SHA256SUMS", "SHA256SUMS.sig"):
        continue
    disk_files.add(rel)

unhashed = sorted(disk_files - set(recorded))
if unhashed:
    raise SystemExit(f"bundle contains unhashed files not listed in SHA256SUMS: {unhashed}")
missing_on_disk = sorted(set(recorded) - disk_files)
if missing_on_disk:
    raise SystemExit(f"SHA256SUMS references missing files: {missing_on_disk}")

# Verify actual SHA-256 bytes of every file.
for rel, want in sorted(recorded.items()):
    got = hashlib.sha256((root / rel).read_bytes()).hexdigest()
    if got != want:
        raise SystemExit(f"SHA-256 mismatch for {rel}: expected {want}, got {got}")

# Verify bundle-signing.pub digest matches manifest.signingPublicKeySha256.
pub_got = hashlib.sha256((root / "bundle-signing.pub").read_bytes()).hexdigest()
if pub_got != manifest["signingPublicKeySha256"]:
    raise SystemExit("bundle-signing.pub SHA-256 does not match manifest.signingPublicKeySha256")
PY

# 3. Cryptographically verify SHA256SUMS.sig using ssh-keygen -Y verify.
namespace="$(jq -er '.signingNamespace' "$manifest")"
principal="$(jq -er '.signingPrincipal' "$manifest")"

verify_scratch="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-m09-verify.XXXXXX")"
cleanup() {
	rm -rf -- "$verify_scratch"
}
trap cleanup EXIT

if [[ -n "$allowed_signers" ]]; then
	if [[ ! -r "$allowed_signers" ]]; then
		fail "allowed-signers file is not readable: $allowed_signers"
	fi
	signers_file="$allowed_signers"
elif [[ "$require_external_key" -eq 1 ]]; then
	fail "--require-external-key requires --allowed-signers FILE (or BEADSHX_ALLOWED_SIGNERS_FILE)"
else
	key_type="$(awk 'NR==1 {print $1}' "$pub")"
	key_blob="$(awk 'NR==1 {print $2}' "$pub")"
	if [[ "$key_type" != "ssh-ed25519" || -z "$key_blob" ]]; then
		fail "bundle-signing.pub is not a valid ssh-ed25519 public key"
	fi
	signers_file="$verify_scratch/allowed_signers"
	printf '%s %s %s\n' "$principal" "$key_type" "$key_blob" >"$signers_file"
fi

if ! ssh-keygen -Y verify \
	-f "$signers_file" \
	-I "$principal" \
	-n "$namespace" \
	-s "$sig" \
	<"$sums" >/dev/null 2>"$verify_scratch/verify.err"; then
	fail "cryptographic signature verification failed: $(cat "$verify_scratch/verify.err")"
fi

# 4. Validate write-roundtrip-report.json schema, zero unexplained mismatches, and ALL 45 required M09-11 cases.
jq -e '
	. as $root |
	.schemaVersion == 1 and
	.verdict == "PASS" and
	.expectFail == false and
	.failed == 0 and
	.total >= 45 and
	.total == (.cases | length) and
	.passed == .total and
	all(.cases[]; .passed == true and ((.failureReason // "") == "")) and
	all([
		"label-add",
		"label-remove",
		"create-explicit-id",
		"create-generated-id",
		"update",
		"claim-unclaim",
		"close-reopen",
		"comment-add",
		"dep-add-remove",
		"batch-deferred",
		"wisp-write",
		"lifecycle-stitched"
	][]; . as $name |
		any($root.cases[]; .mode == "differential" and .scenario == $name and .passed == true) and
		any($root.cases[]; .mode == "roundtrip" and .scenario == $name and .passed == true)) and
	all([
		"readonly-label-add",
		"readonly-update",
		"missing-issue-update",
		"empty-label-add",
		"self-cycle-dep-add",
		"stale-unclaim-if-assignee",
		"duplicate-explicit-create",
		"conflict-other-actor-claim",
		"rollback-invalid-parent-create",
		"rollback-invalid-metadata-update",
		"rollback-blocked-close",
		"rollback-invalid-dep-create"
	][]; . as $name |
		any($root.cases[]; .mode == "fault-injection" and .scenario == $name and .passed == true and .oracleExitCode == .candidateExitCode and .candidateExitCode != 0)) and
	any(.cases[]; .mode == "fault-injection" and .scenario == "stale-if-status-update" and .passed == true and .oracleExitCode == 13 and .candidateExitCode == 13) and
	any(.cases[]; .mode == "fault-injection" and .scenario == "stale-if-assignee-update" and .passed == true and .oracleExitCode == 13 and .candidateExitCode == 13) and
	all([
		"idempotent-same-actor-claim",
		"repeat-close-closed",
		"repeat-label-add",
		"repeat-dep-add"
	][]; . as $name |
		any($root.cases[]; .mode == "fault-injection" and .scenario == $name and .passed == true and .oracleExitCode == .candidateExitCode)) and
	all([
		"concurrent-claim-race",
		"export-import-roundtrip",
		"backup-restore-drill"
	][]; . as $name |
		any($root.cases[]; .mode == "qualification" and .scenario == $name and .passed == true))
' "$report" >/dev/null || fail "write-roundtrip-report.json failed verdict, unexplained-mismatch, or required-case verification"

# 5. Validate locks.json structure.
jq -e '
	.lane == "m09-qualify" and
	(.sourceLocks | type == "object") and
	(.toolchainLocks | type == "object")
' "$locks" >/dev/null || fail "locks.json is invalid or missing pinned locks"

# 6. Privacy & secret scan over the complete bundle tree.
python3 "$repository_root/scripts/beadshx/check_local_paths_staged.py" \
	--repository "$repository_root" \
	--tree "$bundle_dir" >/dev/null || fail "bundle failed machine-local path / privacy scan"

# Reject accidental private key material anywhere inside the bundle.
priv_marker="BEGIN ""OPENSSH ""PRIVATE KEY|BEGIN ""PRIVATE KEY|BEGIN ""RSA ""PRIVATE KEY|BEGIN ""EC ""PRIVATE KEY|BEGIN ""DSA ""PRIVATE KEY"
if grep -REq "$priv_marker" "$bundle_dir"; then
	fail "bundle contains private key material"
fi

printf 'verify-m09-qualification: PASS (%s)\n' "$bundle_dir"
