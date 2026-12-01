#!/usr/bin/env bash
set -euo pipefail
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
locks="$repository_root/engdocs/beadshx/program/toolchain-locks.json"
image="$(jq -er '.testFixtures.doltSqlServer.image' "$locks")"
tag="$(jq -er '.testFixtures.doltSqlServer.tag' "$locks")"
index_digest="$(jq -er '.testFixtures.doltSqlServer.indexDigest' "$locks")"
amd64_digest="$(jq -er '.testFixtures.doltSqlServer.linuxAmd64Digest' "$locks")"
unlocked_digest="sha256:0000000000000000000000000000000000000000000000000000000000000000"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-proxied-contract.XXXXXX")"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bin"
# The fake Docker host has the image once FAKE_IMAGE_PRESENT exists, and a
# pull creates that file. Its image inspect prints the case's repository
# digests.
cat >"$fixture/bin/docker" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_DOCKER_LOG"
case "$1" in
image)
    [ -f "$FAKE_IMAGE_PRESENT" ] || exit 1
    printf '%s\n' "$FAKE_REPO_DIGESTS"
    ;;
pull) : >"$FAKE_IMAGE_PRESENT" ;;
esac
STUB
printf '#!/bin/sh\nexit 0\n' >"$fixture/bin/binary"
cat >"$fixture/bin/go" <<'STUB'
#!/bin/sh
: >"$FAKE_GO_RAN"
printf '{"Action":"%s","Test":"TestBeadsHXProxiedReadonly"}\n' "$QUALIFICATION_ACTION"
STUB
chmod +x "$fixture/bin/"*

# run_case NAME ACTION IMAGE_STATE REPO_DIGESTS runs the wrapper against the
# fake hosts and sets case_status to its exit status.
case_status=0
run_case() {
    local name="$1" action="$2" image_state="$3" repo_digests="$4"
    rm -f "$fixture/present" "$fixture/go-ran" "$fixture/docker.log"
    if [[ "$image_state" == present ]]; then
        : >"$fixture/present"
    fi
    case_status=0
    PATH="$fixture/bin:$PATH" QUALIFICATION_ACTION="$action" \
        FAKE_DOCKER_LOG="$fixture/docker.log" FAKE_IMAGE_PRESENT="$fixture/present" \
        FAKE_REPO_DIGESTS="$repo_digests" FAKE_GO_RAN="$fixture/go-ran" \
        BEADSHX_CANDIDATE_BIN="$fixture/bin/binary" \
        BEADSHX_ORACLE_BIN="$fixture/bin/binary" \
        "$repository_root/scripts/beadshx/test-proxied-readonly.sh" >"$fixture/$name.log" 2>&1 || case_status=$?
}
fail_case() {
    printf 'proxied qualification wrapper %s\n' "$1" >&2
    sed -n '1,20p' "$fixture/$2.log" >&2
    exit 1
}

for action in pass skip fail; do
    run_case "$action" "$action" present "[\"$image@$index_digest\"]"
    if [[ "$action" == pass && "$case_status" != 0 ]] || [[ "$action" != pass && "$case_status" == 0 ]]; then
        fail_case "accepted the wrong outcome: $action (exit $case_status)" "$action"
    fi
done

# ADR 0011: the lane starts only an image with a locked digest, the index
# digest or a platform digest.
run_case platform-digest pass present "[\"$image@$amd64_digest\"]"
if [[ "$case_status" != 0 ]]; then
    fail_case "refused the locked linux/amd64 digest (exit $case_status)" platform-digest
fi
for unlocked in "[\"$image@$unlocked_digest\"]" '[]'; do
    run_case unlocked pass present "$unlocked"
    if [[ "$case_status" == 0 ]]; then
        fail_case "accepted an image without a locked digest: $unlocked" unlocked
    fi
    if [[ -e "$fixture/go-ran" ]]; then
        fail_case "ran the server tests before it refused the image: $unlocked" unlocked
    fi
    if ! grep -Fq "$image:$tag has no locked digest" "$fixture/unlocked.log"; then
        fail_case "did not name the image without a locked digest: $unlocked" unlocked
    fi
done

# A missing image is pulled with upstream's retry helper, then checked.
run_case pulled pass missing "[\"$image@$index_digest\"]"
if [[ "$case_status" != 0 ]]; then
    fail_case "did not pull and accept a missing image (exit $case_status)" pulled
fi
if ! grep -Fxq "pull $image:$tag" "$fixture/docker.log"; then
    fail_case "did not pull $image:$tag" pulled
fi

printf 'proxied qualification requires an executed passing test and a locked Dolt server image: PASS\n'
