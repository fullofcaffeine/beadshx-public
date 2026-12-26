#!/usr/bin/env bash
# Decide whether CI should run the full upstream Go / multi-OS / embedded-Dolt
# / Nix / cross-version-smoke suites.
#
# Fail-closed allowlist policy (beadshx-cs4l):
# - push, merge_group, workflow_dispatch, non-PR events, missing PR bounds,
#   empty diffs, diff errors, and any unrecognized/unmapped path ALWAYS fail
#   closed to full_embedded=true.
# - Only explicitly allowlisted BeadsHX-only paths (gated on every PR by
#   beadshx-bootstrap.yml) and pure docs/metadata paths skip unchanged upstream
#   jobs in pr.yml, pr-risk.yml, and cross-version-smoke.yml.

set -euo pipefail

event_name="${GITHUB_EVENT_NAME:-}"
base_sha="${PR_BASE_SHA:-}"
head_sha="${PR_HEAD_SHA:-}"

full_embedded=false
reason=""
diff_file=""

cleanup() {
  if [ -n "$diff_file" ]; then
    rm -f "$diff_file"
  fi
}
trap cleanup EXIT

write_outputs() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    {
      echo "full_embedded=$full_embedded"
      echo "reason=$reason"
    } >> "$GITHUB_OUTPUT"
  fi
}

case "$event_name" in
  push)
    full_embedded=true
    reason="push to main runs full embedded Dolt coverage"
    write_outputs
    echo "$reason"
    exit 0
    ;;
  merge_group)
    full_embedded=true
    reason="merge queue runs full embedded Dolt coverage"
    write_outputs
    echo "$reason"
    exit 0
    ;;
esac

if [ "$event_name" != "pull_request" ]; then
  full_embedded=true
  reason="non-PR event runs full embedded Dolt coverage"
  write_outputs
  echo "$reason"
  exit 0
fi

if [ -z "$base_sha" ] || [ -z "$head_sha" ]; then
  full_embedded=true
  reason="PR diff bounds unavailable; defaulting to full embedded Dolt coverage"
  write_outputs
  echo "$reason"
  exit 0
fi

diff_file="$(mktemp)"
if ! git -c core.quotePath=false diff --name-only -z "$base_sha" "$head_sha" -- > "$diff_file"; then
  full_embedded=true
  reason="PR diff failed; defaulting to full embedded Dolt coverage"
  write_outputs
  echo "$reason"
  exit 0
fi

changed_paths=()
while IFS= read -r -d '' path; do
  changed_paths+=("$path")
done < "$diff_file"

if [ "${#changed_paths[@]}" -eq 0 ]; then
  full_embedded=true
  reason="no changed files detected; defaulting to full embedded Dolt coverage"
  write_outputs
  echo "$reason"
  exit 0
fi

for path in "${changed_paths[@]}"; do
  case "$path" in
    # Upstream Go test packages under test/ are exercised by upstream CI
    # (pr.yml / pr-risk.yml / conformance.yml) and must never be skipped.
    test/docsync|test/docsync/*|test/conformance|test/conformance/*)
      full_embedded=true
      reason="changed $path"
      break
      ;;
    # BeadsHX-owned Haxe/Go-module/script/governance/Caf paths are gated on
    # every PR by beadshx-bootstrap.yml and never imported by upstream Go
    # cmd/bd or internal/storage/embeddeddolt.
    src/beadshx/*|test/*|scripts/beadshx/*|generated/go/*|native/go/*|compatibility/*|upstream/*|caf/*|engdocs/beadshx/*|haxe_libraries/*|compile.bootstrap.hxml|compile.bdhx.json|beadshx-prd-sha256.txt|beadshx-complete-backlog.json|package.json|package-lock.json)
      continue
      ;;
    # Pure documentation and non-build metadata (deliberately excluding
    # AGENTS.md, AGENT_INSTRUCTIONS.md, CONTRIBUTING.md, RELEASING.md,
    # integrations/beads-mcp/*, .buildflags, overlay.nix,
    # .github/workflows/*, .github/scripts/*, and .github/actions/* which
    # fall through to fail-closed full_embedded=true).
    docs/*|engdocs/*.md|engdocs/*.mdx|README.md|CHANGELOG.md|ARTICLES.md|BENCHMARKS.md|NEWSLETTER.md|LICENSE|THIRD_PARTY_LICENSES|SECURITY.md|.gitignore|.gitleaksignore|.pre-commit-config.yaml|.golangci.yml|.claude/*|.github/CODEOWNERS)
      continue
      ;;
    *)
      full_embedded=true
      reason="changed $path"
      break
      ;;
  esac
done

if [ "$full_embedded" = true ]; then
  reason="risk path detected: $reason; running full embedded Dolt coverage"
else
  reason="docs/metadata/BeadsHX-only PR; skipping upstream embedded Dolt storage/cmd matrix"
fi

write_outputs

echo "$reason"
echo "Changed files:"
for path in "${changed_paths[@]}"; do
  printf '  %s\n' "$path"
done
