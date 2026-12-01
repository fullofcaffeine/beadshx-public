#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
fixture_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-tool-lock.XXXXXX")"
trap 'rm -rf -- "$fixture_root"' EXIT

printf '%s\n' '#!/usr/bin/env bash' 'printf "v0.0.0\\n"' >"$fixture_root/node"
chmod +x "$fixture_root/node"

if PATH="$fixture_root:$PATH" \
    "$repository_root/scripts/beadshx/verify-toolchains.sh" \
    >"$fixture_root/stdout" 2>"$fixture_root/stderr"; then
    printf 'toolchain verifier accepted an unapproved Node version\n' >&2
    exit 1
fi

if ! grep -Fq 'Node mismatch: expected 24.18.1, got 0.0.0' \
    "$fixture_root/stderr"; then
    printf 'toolchain verifier did not report the expected Node mismatch\n' >&2
    sed -n '1,20p' "$fixture_root/stderr" >&2
    exit 1
fi

if "$repository_root/scripts/beadshx/verify-toolchains.sh" --profile=unknown \
    >"$fixture_root/stdout" 2>"$fixture_root/stderr"; then
    printf 'toolchain verifier accepted an unknown profile\n' >&2
    exit 1
fi

# The Dolt server test image (ADR 0011) is a required, well-formed lock entry
# that names upstream's own image. The verifier checks it before it looks at
# the host, so a tree with the verifier, the image check, a changed lock and
# upstream's source file proves each rejection.
image_tree="$fixture_root/image-lock"
mkdir -p "$image_tree/scripts/beadshx" "$image_tree/engdocs/beadshx/program" \
    "$image_tree/internal/testutil"
/bin/cp -f "$repository_root/scripts/beadshx/verify-toolchains.sh" \
    "$repository_root/scripts/beadshx/check-dolt-server-image.sh" \
    "$image_tree/scripts/beadshx/"
/bin/cp -f "$repository_root/internal/testutil/testdoltcommon.go" \
    "$image_tree/internal/testutil/"
write_image_lock() {
    jq "$1" "$repository_root/engdocs/beadshx/program/toolchain-locks.json" \
        >"$image_tree/engdocs/beadshx/program/toolchain-locks.json"
}
write_image_lock .
if ! "$image_tree/scripts/beadshx/check-dolt-server-image.sh" --lock-only \
    >"$fixture_root/stdout" 2>"$fixture_root/stderr"; then
    printf 'Dolt server image check refused the committed lock\n' >&2
    sed -n '1,20p' "$fixture_root/stderr" >&2
    exit 1
fi
expect_image_lock_rejection() {
    local name="$1"
    local filter="$2"
    local message="$3"
    write_image_lock "$filter"
    if "$image_tree/scripts/beadshx/verify-toolchains.sh" \
        >"$fixture_root/stdout" 2>"$fixture_root/stderr"; then
        printf 'toolchain verifier accepted a Dolt server image lock with %s\n' "$name" >&2
        exit 1
    fi
    if ! grep -Fq -- "$message" "$fixture_root/stderr"; then
        printf 'toolchain verifier did not reject the Dolt server image lock with %s\n' "$name" >&2
        sed -n '1,20p' "$fixture_root/stderr" >&2
        exit 1
    fi
}
malformed='toolchain lock testFixtures.doltSqlServer is missing or malformed'
expect_image_lock_rejection 'no entry' 'del(.testFixtures)' "$malformed"
expect_image_lock_rejection 'a short digest' \
    '.testFixtures.doltSqlServer.linuxArm64Digest = "sha256:f2e4401b"' "$malformed"
expect_image_lock_rejection 'a repeated digest' \
    '.testFixtures.doltSqlServer.linuxAmd64Digest = .testFixtures.doltSqlServer.indexDigest' "$malformed"
expect_image_lock_rejection 'an unknown field' \
    '.testFixtures.doltSqlServer.platform = "linux/amd64"' "$malformed"
expect_image_lock_rejection 'no review date' \
    'del(.testFixtures.doltSqlServer.reviewedAt)' "$malformed"
expect_image_lock_rejection 'a source outside the repository' \
    '.testFixtures.doltSqlServer.source = "../testdoltcommon.go:14"' "$malformed"
expect_image_lock_rejection 'another tag' \
    '.testFixtures.doltSqlServer.tag = "latest"' \
    'internal/testutil/testdoltcommon.go:14 does not name "dolthub/dolt-sql-server:latest"'
expect_image_lock_rejection 'a wrong source line' \
    '.testFixtures.doltSqlServer.source = "internal/testutil/testdoltcommon.go:13"' \
    'internal/testutil/testdoltcommon.go:13 does not name "dolthub/dolt-sql-server:2.2.0"'

printf 'toolchain lock rejection: PASS\n'
