#!/usr/bin/env bash
# BHX-M09-11 (beadshx-m09-11): Core write lifecycle qualification gate.
#
# Runs the upgraded write-roundtrip suite (including stitched lifecycle,
# expanded stale-CAS/rollback/duplicate probes, concurrent claim race, two-way
# export/import roundtrip, and Dolt backup/restore drill), claim/unclaim parity,
# toolchain schema pin guards, embedded unit-of-work rollback proofs, lock
# inventory, and privacy checks, then emits a cryptographically signed
# qualification evidence bundle under BEADSHX_M09_EVIDENCE_DIR.
#
# Environment:
#   BEADSHX_ORACLE_BIN        Pinned upstream oracle binary (default: build/bin/bd-upstream)
#   BEADSHX_CANDIDATE_BIN     Candidate bdhx binary (default: build/bin/bdhx)
#   BEADSHX_M09_EVIDENCE_DIR  Bundle output directory (default: build/evidence/m09-qualification)
#   BEADSHX_SIGNING_KEY_FILE  Optional external Ed25519 SSH private key for signing SHA256SUMS
set -euo pipefail
umask 022

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
oracle="${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}"
candidate="${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}"
evidence_dir="${BEADSHX_M09_EVIDENCE_DIR:-$repository_root/build/evidence/m09-qualification}"
signing_key_file="${BEADSHX_SIGNING_KEY_FILE:-}"

for binary in "$oracle" "$candidate"; do
	if [[ ! -x "$binary" ]]; then
		printf 'm09-qualify: required binary is missing or not executable: %s\n' "$binary" >&2
		exit 1
	fi
done

oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"

case "$evidence_dir" in
	/*) ;;
	*) evidence_dir="$repository_root/$evidence_dir" ;;
esac

sha256_file() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum "$1" | awk '{print $1}'
	else
		shasum -a 256 "$1" | awk '{print $1}'
	fi
}

key_scratch="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-m09-sign.XXXXXX")"
cleanup() {
	rm -rf -- "$key_scratch"
}
trap cleanup EXIT

# Prepare a clean evidence directory so no stale artifacts enter SHA256SUMS.
rm -rf -- "$evidence_dir"
mkdir -p "$evidence_dir/logs"

redact_log() {
	local src="$1" dst="$2"
	python3 - "$src" "$dst" "$repository_root" "${HOME:-}" "${TMPDIR:-/tmp}" "$oracle" "$candidate" "$evidence_dir" <<'PY'
from pathlib import Path
import re
import sys

src, dst = Path(sys.argv[1]), Path(sys.argv[2])
repo, home, tmpdir, oracle, candidate, evid = sys.argv[3:9]
text = src.read_text(encoding="utf-8", errors="replace")

replacements = [
    (oracle, "<oracle>"),
    (candidate, "<candidate>"),
    (evid, "<evidence-dir>"),
    (repo, "<repo>"),
    (home, "<home>"),
    (tmpdir.rstrip("/"), "<tmp>"),
]
for raw, token in sorted(replacements, key=lambda pair: len(pair[0]), reverse=True):
    if raw and raw != "/":
        text = text.replace(raw, token)

# Scrub any remaining machine-local home/temp paths so check_local_paths_staged --tree passes cleanly.
text = re.sub(r"/(?:Users|home|var/folders|private/var/folders)/[^\s\"'<>()\[\]{}]+", "<local-path>", text)
text = re.sub(r"[A-Za-z]:\\+Users\\+[^\s\"'<>()\[\]{}]+", "<local-path>", text, flags=re.IGNORECASE)
dst.write_text(text, encoding="utf-8")
PY
}

run_check() {
	local name="$1"
	shift
	local raw_log="$key_scratch/${name}.raw.log"
	local out_log="$evidence_dir/logs/${name}.log"
	local rc=0
	"$@" >"$raw_log" 2>&1 || rc=$?
	redact_log "$raw_log" "$out_log"
	printf '%d' "$rc" >"$key_scratch/${name}.rc"
	if [[ "$rc" -eq 0 ]]; then
		printf '[PASS] m09-qualify/%s\n' "$name"
	else
		printf '[FAIL] m09-qualify/%s (exit %d)\n' "$name" "$rc" >&2
	fi
}

cd "$repository_root"
GOTOOLCHAIN="$(jq -er '.common.go' "$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOTOOLCHAIN
export GOWORK=off

report_path="$evidence_dir/write-roundtrip-report.json"

# (a) Upgraded write-roundtrip suite (differential, alternating roundtrip, strict fault/CAS/duplicate/rollback, concurrency/export-import/backup-restore drills).
run_check write-roundtrip \
	"$repository_root/scripts/beadshx/test-write-roundtrip.sh" \
	--scenarios=all \
	--modes=differential,roundtrip,fault-injection,qualification \
	--report="$report_path" \
	"$oracle" "$candidate"

# (b) Claim/unclaim parity & concurrent contention suite.
run_check claim-unclaim \
	env BEADSHX_UPSTREAM_BIN="$oracle" BEADSHX_CANDIDATE_BIN="$candidate" \
	"$repository_root/scripts/beadshx/test-claim-unclaim.sh"

# (c) Toolchain schema pin & pre-open CLI flag guard suite.
run_check toolchain-schema-pin \
	"$repository_root/scripts/beadshx/test-toolchain-schema-pin.sh" \
	"$candidate"

# (d) UoW rollback / derived-rowid parity unit proof (pure Go + real embedded Dolt UoW fault injection).
run_check unit-of-work-proof \
	bash -euo pipefail -c '
		go test -mod=readonly -tags=gms_pure_go ./test/unit_of_work -count=1
		"$1/scripts/beadshx/test-embedded-unit-of-work.sh" "$2" "$3"
	' _ "$repository_root" "$candidate" "$oracle"

# (e) Lock inventory snapshot.
locks_rc=0
"$repository_root/scripts/beadshx/report-locks.sh" m09-qualify "$evidence_dir/locks.json" >/dev/null 2>"$key_scratch/locks-report.raw.log" || locks_rc=$?
redact_log "$key_scratch/locks-report.raw.log" "$evidence_dir/logs/locks-report.log"
printf '%d' "$locks_rc" >"$key_scratch/locks-report.rc"
if [[ "$locks_rc" -eq 0 ]]; then
	printf '[PASS] m09-qualify/locks-report\n'
else
	printf '[FAIL] m09-qualify/locks-report (exit %d)\n' "$locks_rc" >&2
fi

# Prepare Ed25519 signing key material (external key if provided, otherwise ephemeral).
signing_namespace="beadshx-m09-qualification"
signing_principal="beadshx-m09-qualification"
pub_key_path="$evidence_dir/bundle-signing.pub"
if [[ -n "$signing_key_file" ]]; then
	if [[ ! -r "$signing_key_file" ]]; then
		printf 'm09-qualify: BEADSHX_SIGNING_KEY_FILE is not readable: %s\n' "$signing_key_file" >&2
		exit 1
	fi
	derived_pub="$(ssh-keygen -y -f "$signing_key_file")"
	key_type="$(awk '{print $1}' <<<"$derived_pub")"
	key_blob="$(awk '{print $2}' <<<"$derived_pub")"
	if [[ "$key_type" != "ssh-ed25519" || -z "$key_blob" ]]; then
		printf 'm09-qualify: BEADSHX_SIGNING_KEY_FILE must be an Ed25519 key (got %q)\n' "$key_type" >&2
		exit 1
	fi
	printf '%s %s %s\n' "$key_type" "$key_blob" "$signing_principal" >"$pub_key_path"
	signing_mode="external-ed25519"
	active_signing_key="$signing_key_file"
else
	active_signing_key="$key_scratch/qual_ed25519"
	ssh-keygen -q -t ed25519 -N "" -C "$signing_principal" -f "$active_signing_key"
	cp "$active_signing_key.pub" "$pub_key_path"
	signing_mode="ephemeral-ed25519"
fi
chmod 0644 "$pub_key_path"

# (f) Privacy check on all bundle contents generated so far.
run_check privacy-check \
	python3 "$repository_root/scripts/beadshx/check_local_paths_staged.py" \
	--repository "$repository_root" \
	--tree "$evidence_dir"

wr_rc="$(cat "$key_scratch/write-roundtrip.rc")"
claim_rc="$(cat "$key_scratch/claim-unclaim.rc")"
pin_rc="$(cat "$key_scratch/toolchain-schema-pin.rc")"
uow_rc="$(cat "$key_scratch/unit-of-work-proof.rc")"
priv_rc="$(cat "$key_scratch/privacy-check.rc")"

status_for_rc() {
	if [[ "$1" -eq 0 ]]; then
		printf 'PASS'
	else
		printf 'FAIL'
	fi
}

# Evaluate each PRD M09-11 requirement directly from report JSON and exit codes.
report_eval() {
	local expr="$1"
	if [[ "$wr_rc" -ne 0 || ! -f "$report_path" ]]; then
		printf 'FAIL'
		return 0
	fi
	if jq -e "$expr" "$report_path" >/dev/null 2>&1; then
		printf 'PASS'
	else
		printf 'FAIL'
	fi
}

req_core_lifecycle="$(report_eval '
	.schemaVersion == 1 and .verdict == "PASS" and .expectFail == false and .failed == 0 and
	any(.cases[]; .mode == "differential" and .scenario == "lifecycle-stitched" and .passed == true and ((.failureReason // "") == "")) and
	any(.cases[]; .mode == "roundtrip" and .scenario == "lifecycle-stitched" and .passed == true and ((.failureReason // "") == ""))
')"

req_cross_binary_rt="$(report_eval '
	.schemaVersion == 1 and .verdict == "PASS" and .failed == 0 and
	([.cases[] | select(.mode == "roundtrip")] | length) >= 12 and
	all(.cases[] | select(.mode == "roundtrip"); .passed == true and ((.failureReason // "") == ""))
')"

req_rollback_probes="$(report_eval '
	. as $root |
	.schemaVersion == 1 and .verdict == "PASS" and .failed == 0 and
	all(["rollback-invalid-parent-create", "rollback-invalid-metadata-update", "rollback-blocked-close", "rollback-invalid-dep-create"][];
		. as $name | any($root.cases[]; .mode == "fault-injection" and .scenario == $name and .passed == true and ((.failureReason // "") == "") and .oracleExitCode == .candidateExitCode and .candidateExitCode != 0))
')"
if [[ "$uow_rc" -eq 0 && "$req_rollback_probes" == "PASS" ]]; then
	req_rollback="PASS"
else
	req_rollback="FAIL"
fi

req_stale_cas="$(report_eval '
	.schemaVersion == 1 and .verdict == "PASS" and .failed == 0 and
	any(.cases[]; .mode == "fault-injection" and .scenario == "stale-if-status-update" and .passed == true and .oracleExitCode == 13 and .candidateExitCode == 13) and
	any(.cases[]; .mode == "fault-injection" and .scenario == "stale-if-assignee-update" and .passed == true and .oracleExitCode == 13 and .candidateExitCode == 13) and
	any(.cases[]; .mode == "fault-injection" and .scenario == "stale-unclaim-if-assignee" and .passed == true and .oracleExitCode == .candidateExitCode and .candidateExitCode != 0)
')"

req_duplicate="$(report_eval '
	. as $root |
	.schemaVersion == 1 and .verdict == "PASS" and .failed == 0 and
	all(["duplicate-explicit-create", "idempotent-same-actor-claim", "conflict-other-actor-claim", "repeat-close-closed", "repeat-label-add", "repeat-dep-add"][];
		. as $name | any($root.cases[]; .mode == "fault-injection" and .scenario == $name and .passed == true and ((.failureReason // "") == "") and .oracleExitCode == .candidateExitCode))
')"

req_race_probe="$(report_eval '
	.schemaVersion == 1 and .verdict == "PASS" and .failed == 0 and
	any(.cases[]; .mode == "qualification" and .scenario == "concurrent-claim-race" and .passed == true and ((.failureReason // "") == ""))
')"
if [[ "$claim_rc" -eq 0 && "$req_race_probe" == "PASS" ]]; then
	req_concurrent_claim="PASS"
else
	req_concurrent_claim="FAIL"
fi

req_export_import="$(report_eval '
	.schemaVersion == 1 and .verdict == "PASS" and .failed == 0 and
	any(.cases[]; .mode == "qualification" and .scenario == "export-import-roundtrip" and .passed == true and ((.failureReason // "") == ""))
')"

req_backup_restore="$(report_eval '
	.schemaVersion == 1 and .verdict == "PASS" and .failed == 0 and
	any(.cases[]; .mode == "qualification" and .scenario == "backup-restore-drill" and .passed == true and ((.failureReason // "") == ""))
')"

req_schema_pin="$(status_for_rc "$pin_rc")"
if [[ "$priv_rc" -eq 0 && "$locks_rc" -eq 0 ]]; then
	req_privacy_locks="PASS"
else
	req_privacy_locks="FAIL"
fi

verdict="PASS"
for st in \
	"$(status_for_rc "$wr_rc")" \
	"$(status_for_rc "$claim_rc")" \
	"$(status_for_rc "$pin_rc")" \
	"$(status_for_rc "$uow_rc")" \
	"$(status_for_rc "$locks_rc")" \
	"$(status_for_rc "$priv_rc")" \
	"$req_core_lifecycle" \
	"$req_cross_binary_rt" \
	"$req_rollback" \
	"$req_stale_cas" \
	"$req_duplicate" \
	"$req_concurrent_claim" \
	"$req_export_import" \
	"$req_backup_restore" \
	"$req_schema_pin" \
	"$req_privacy_locks"; do
	if [[ "$st" != "PASS" ]]; then
		verdict="FAIL"
		break
	fi
done

git_commit="$(git -C "$repository_root" rev-parse HEAD)"
git_tree="$(git -C "$repository_root" rev-parse 'HEAD^{tree}')"
oracle_sha="$(sha256_file "$oracle")"
candidate_sha="$(sha256_file "$candidate")"
pub_key_sha="$(sha256_file "$pub_key_path")"

# Collect deterministic sorted artifact list (including manifest.json, excluding SHA256SUMS*).
artifacts_json="$(python3 - "$evidence_dir" <<'PY'
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
rels = {"manifest.json"}
for path in root.rglob("*"):
    if path.is_file():
        rel = path.relative_to(root).as_posix()
        if rel not in ("SHA256SUMS", "SHA256SUMS.sig"):
            rels.add(rel)
print(json.dumps(sorted(rels)))
PY
)"

jq -n \
	--argjson schemaVersion 1 \
	--arg task "beadshx-m09-11" \
	--arg code "BHX-M09-11" \
	--arg gitCommit "$git_commit" \
	--arg gitTree "$git_tree" \
	--arg oracleSha256 "$oracle_sha" \
	--arg candidateSha256 "$candidate_sha" \
	--arg signingMode "$signing_mode" \
	--arg signingNamespace "$signing_namespace" \
	--arg signingPrincipal "$signing_principal" \
	--arg signingPublicKeyFile "bundle-signing.pub" \
	--arg signingPublicKeySha256 "$pub_key_sha" \
	--arg verdict "$verdict" \
	--arg wrStatus "$(status_for_rc "$wr_rc")" --argjson wrRc "$wr_rc" \
	--arg claimStatus "$(status_for_rc "$claim_rc")" --argjson claimRc "$claim_rc" \
	--arg pinStatus "$(status_for_rc "$pin_rc")" --argjson pinRc "$pin_rc" \
	--arg uowStatus "$(status_for_rc "$uow_rc")" --argjson uowRc "$uow_rc" \
	--arg locksStatus "$(status_for_rc "$locks_rc")" --argjson locksRc "$locks_rc" \
	--arg privStatus "$(status_for_rc "$priv_rc")" --argjson privRc "$priv_rc" \
	--arg reqCore "$req_core_lifecycle" \
	--arg reqCrossRT "$req_cross_binary_rt" \
	--arg reqRollback "$req_rollback" \
	--arg reqStaleCAS "$req_stale_cas" \
	--arg reqDup "$req_duplicate" \
	--arg reqRace "$req_concurrent_claim" \
	--arg reqExpImp "$req_export_import" \
	--arg reqBackup "$req_backup_restore" \
	--arg reqPin "$req_schema_pin" \
	--arg reqPrivLocks "$req_privacy_locks" \
	--argjson artifacts "$artifacts_json" \
	'{
		schemaVersion: $schemaVersion,
		task: $task,
		code: $code,
		gitCommit: $gitCommit,
		gitTree: $gitTree,
		oracleSha256: $oracleSha256,
		candidateSha256: $candidateSha256,
		signingMode: $signingMode,
		signingNamespace: $signingNamespace,
		signingPrincipal: $signingPrincipal,
		signingPublicKeyFile: $signingPublicKeyFile,
		signingPublicKeySha256: $signingPublicKeySha256,
		checks: {
			"write-roundtrip": {status: $wrStatus, exitCode: $wrRc, artifact: "write-roundtrip-report.json", log: "logs/write-roundtrip.log"},
			"claim-unclaim": {status: $claimStatus, exitCode: $claimRc, log: "logs/claim-unclaim.log"},
			"toolchain-schema-pin": {status: $pinStatus, exitCode: $pinRc, log: "logs/toolchain-schema-pin.log"},
			"unit-of-work-proof": {status: $uowStatus, exitCode: $uowRc, log: "logs/unit-of-work-proof.log"},
			"locks-report": {status: $locksStatus, exitCode: $locksRc, artifact: "locks.json", log: "logs/locks-report.log"},
			"privacy-check": {status: $privStatus, exitCode: $privRc, log: "logs/privacy-check.log"}
		},
		requirements: {
			"core-write-lifecycle": {
				description: "create -> show -> ready -> claim -> update (notes/priority/assignee) -> comment -> label -> dep -> close -> final read in differential and alternating roundtrip modes",
				check: "write-roundtrip:lifecycle-stitched",
				status: $reqCore
			},
			"cross-binary-roundtrip": {
				description: "bidirectional candidate<->oracle write round trips across all core M09 mutation families without repair",
				check: "write-roundtrip:roundtrip",
				status: $reqCrossRT
			},
			"rollback-non-mutation": {
				description: "failed writes, invalid parent/metadata/dep, blocked close, and UoW rollback/panic containment leave zero partial state with exact exit parity",
				check: "write-roundtrip:rollback+unit-of-work-proof",
				status: $reqRollback
			},
			"stale-revision-cas": {
				description: "stale --if-status/--if-assignee updates exit 13 and stale unclaim --if-assignee matches oracle exit with zero state mutation",
				check: "write-roundtrip:stale-cas",
				status: $reqStaleCAS
			},
			"duplicate-request-semantics": {
				description: "duplicate explicit create, idempotent same-actor claim, foreign claim conflict, and repeat close/label/dep preserve oracle exit and state invariants",
				check: "write-roundtrip:duplicate",
				status: $reqDup
			},
			"concurrent-claim-safety": {
				description: "two concurrent candidate claim processes yield strictly one winner, identical dual readback, and valid logical state",
				check: "write-roundtrip:concurrent-claim-race+claim-unclaim",
				status: $reqRace
			},
			"export-import-roundtrip": {
				description: "two-way JSONL export/import round trip across candidate and oracle directions preserves full logical state",
				check: "write-roundtrip:export-import-roundtrip",
				status: $reqExpImp
			},
			"backup-restore-drill": {
				description: "Dolt backup sync and force-restore drill on a candidate-mutated workspace reads back identically via candidate and oracle and matches reference logical state",
				check: "write-roundtrip:backup-restore-drill",
				status: $reqBackup
			},
			"schema-pin-preopen-guard": {
				description: ".beads-toolchain schema pin and pre-open CLI flag guards fail closed before opening Dolt",
				check: "toolchain-schema-pin",
				status: $reqPin
			},
			"privacy-and-locks": {
				description: "qualification bundle contains zero machine-local paths or secrets and records pinned toolchain/source locks",
				check: "privacy-check+locks-report",
				status: $reqPrivLocks
			}
		},
		artifacts: $artifacts,
		verdict: $verdict
	}' >"$evidence_dir/manifest.json"

# Generate deterministic SHA256SUMS across every bundle artifact (sorted by relative path).
python3 - "$evidence_dir" <<'PY'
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

# Cryptographically sign SHA256SUMS using OpenSSH Ed25519 signatures.
ssh-keygen -q -Y sign -f "$active_signing_key" -n "$signing_namespace" "$evidence_dir/SHA256SUMS"

# Final privacy verification over the complete signed bundle.
python3 "$repository_root/scripts/beadshx/check_local_paths_staged.py" \
	--repository "$repository_root" \
	--tree "$evidence_dir" >/dev/null

if [[ "$verdict" != "PASS" ]]; then
	printf 'm09-qualify: FAIL (signed failure bundle written to %s)\n' "$evidence_dir" >&2
	exit 1
fi

"$repository_root/scripts/beadshx/verify-m09-qualification.sh" "$evidence_dir"
printf 'm09-qualify: PASS (signed bundle verified at %s)\n' "$evidence_dir"
