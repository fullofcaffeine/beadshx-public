#!/usr/bin/env bash
# Admit the Dolt server test image (ADR 0011). The lock entry
# testFixtures.doltSqlServer in engdocs/beadshx/program/toolchain-locks.json
# names upstream's own test image and its reviewed index and platform digests.
#
#   check-dolt-server-image.sh              check the lock entry, pull the image
#                                           with upstream's retry helper when it
#                                           is missing, and fail unless the local
#                                           image has a locked digest
#   check-dolt-server-image.sh --lock-only  check the lock entry only
#
# Upstream's tests start the image by its tag, so a lane runs this check
# before it starts them. A changed digest, another tag or another Dolt
# artifact is an owner question; this script never re-tags or replaces an
# image.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
locks_path=engdocs/beadshx/program/toolchain-locks.json
locks="$repository_root/$locks_path"
lock_only=0
case "${1:-}" in
    "") ;;
    --lock-only) lock_only=1 ;;
    *)
        printf 'usage: %s [--lock-only]\n' "$0" >&2
        exit 2
        ;;
esac

if ! jq -e '
    try (
        .testFixtures.doltSqlServer
        | (keys == ["image", "indexDigest", "linuxAmd64Digest", "linuxArm64Digest", "reviewedAt", "source", "tag"])
        and (.image | test("^[a-z0-9]+([._-][a-z0-9]+)*(/[a-z0-9]+([._-][a-z0-9]+)*)+$"))
        and (.tag | test("^[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}$"))
        and ([.indexDigest, .linuxAmd64Digest, .linuxArm64Digest]
            | all(test("^sha256:[0-9a-f]{64}$")) and (unique | length) == 3)
        and (.reviewedAt | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))
        and (.source | test("^[A-Za-z0-9_][A-Za-z0-9_./-]*:[1-9][0-9]*$")
            and (test("(^|/)[.][.](/|:)") | not))
    ) catch false' "$locks" >/dev/null; then
    printf 'toolchain lock testFixtures.doltSqlServer is missing or malformed: %s\n' "$locks_path" >&2
    exit 1
fi

fixture_field() {
    jq -er --arg field "$1" '.testFixtures.doltSqlServer[$field]' "$locks"
}
image="$(fixture_field image)"
reference="$image:$(fixture_field tag)"
source_ref="$(fixture_field source)"
source_path="${source_ref%:*}"
source_line="${source_ref##*:}"
source_text="$(sed -n "${source_line}p" "$repository_root/$source_path" 2>/dev/null)" || source_text=""
if [[ "$source_text" != *"\"$reference\""* ]]; then
    printf 'toolchain lock testFixtures.doltSqlServer: %s does not name "%s"\n' \
        "$source_ref" "$reference" >&2
    exit 1
fi
if [[ "$lock_only" -eq 1 ]]; then
    printf 'Dolt server image lock: %s (%s)\n' "$reference" "$source_ref"
    exit 0
fi

locked_references="$(jq -c --arg image "$image" \
    '.testFixtures.doltSqlServer | [.indexDigest, .linuxAmd64Digest, .linuxArm64Digest] | map($image + "@" + .)' \
    "$locks")"
inspect() {
    docker image inspect --format '{{json .RepoDigests}}' "$reference"
}
if ! repository_digests="$(inspect 2>/dev/null)"; then
    "$repository_root/scripts/ci/pull-dolt-image.sh"
    repository_digests="$(inspect)"
fi
if ! admitted="$(jq -er --argjson locked "$locked_references" \
    'first((. // [])[] | select(IN($locked[])))' <<<"$repository_digests" 2>/dev/null)"; then
    printf '%s has no locked digest.\n' "$reference" >&2
    printf '  local repository digests: %s\n' "$repository_digests" >&2
    printf '  locked (testFixtures.doltSqlServer in %s): %s\n' \
        "$locks_path" "$locked_references" >&2
    printf 'Remove the local image and run this check again to pull it. A changed digest is an owner question (ADR 0011).\n' >&2
    exit 1
fi
printf 'Dolt server image: %s (%s)\n' "$reference" "$admitted"
