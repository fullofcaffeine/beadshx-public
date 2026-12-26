#!/usr/bin/env bash
# Decide whether CI should run the full upstream Go / multi-OS / embedded-Dolt
# / Nix / cross-version-smoke suites.
#
# Fail-closed allowlist policy (beadshx-cs4l):
# - push, merge_group, workflow_dispatch, non-PR events, missing PR bounds,
#   empty diffs, diff errors, and any unrecognized/unmapped path ALWAYS fail
#   closed to full_embedded=true.
# - Only explicitly allowlisted BeadsHX-only paths (gated on every PR by
#   beadshx-bootstrap.yml) and narrow non-validator metadata paths skip
#   unchanged upstream jobs in pr.yml, pr-risk.yml, and cross-version-smoke.yml.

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
    local safe_reason
    safe_reason="${reason//$'\r'/ }"
    safe_reason="${safe_reason//$'\n'/ }"
    {
      # Never interpolate untrusted filenames into GITHUB_OUTPUT, and write
      # full_embedded last so no earlier output line can shadow it.
      printf 'reason=%s\n' "$safe_reason"
      printf 'full_embedded=%s\n' "$full_embedded"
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
# Use --no-ext-diff --no-renames so git mv from an upstream path to an allowed
# path always reports the upstream source path, and three-dot diff so unrelated
# commits merged to main after PR branch creation do not perturb the PR diff.
if ! git -c core.quotePath=false diff --no-ext-diff --no-renames --name-only -z "$base_sha...$head_sha" -- > "$diff_file"; then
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
    # Tighten test/*: fail closed on upstream Go test packages, any *.go file
    # under test/, and any non-BeadsHX directory without a compile.hxml marker.
    test/*)
      case "$path" in
        test/docsync|test/docsync/*|test/conformance|test/conformance/*|*.go)
          full_embedded=true
          reason="upstream Go test path detected; running full embedded Dolt coverage"
          break
          ;;
        test/*/*.hx|test/*/compile.hxml)
          continue
          ;;
        *)
          suite_dir="${path#test/}"
          suite_dir="${suite_dir%%/*}"
          if [ -n "$suite_dir" ] && [ "$suite_dir" != "$path" ] && [ -f "test/$suite_dir/compile.hxml" ]; then
            continue
          fi
          full_embedded=true
          reason="unmapped test path detected; running full embedded Dolt coverage"
          break
          ;;
      esac
      ;;
    # BeadsHX-owned Haxe/Go-module/script/governance/Caf paths are gated on
    # every PR by beadshx-bootstrap.yml and never imported by upstream Go
    # cmd/bd or internal/storage/embeddeddolt.
    src/beadshx/*|scripts/beadshx/*|generated/go/*|native/go/*|compatibility/*|upstream/*|caf/*|engdocs/beadshx/*|haxe_libraries/*|compile.bootstrap.hxml|compile.bdhx.json|beadshx-prd-sha256.txt|beadshx-complete-backlog.json|package.json|package-lock.json)
      continue
      ;;
    # Narrow non-build metadata that is not validated by pr.yml lint/doc-flags/
    # doc-freshness jobs (deliberately excluding docs/*, engdocs/*.md, README.md,
    # .golangci.yml, .pre-commit-config.yaml, AGENTS.md, AGENT_INSTRUCTIONS.md,
    # CONTRIBUTING.md, RELEASING.md, integrations/beads-mcp/*, .buildflags,
    # overlay.nix, and .github/{workflows,scripts,actions}/*).
    CHANGELOG.md|ARTICLES.md|BENCHMARKS.md|NEWSLETTER.md|LICENSE|THIRD_PARTY_LICENSES|SECURITY.md|.gitignore|.gitleaksignore|.claude/*|.github/CODEOWNERS)
      continue
      ;;
    *)
      full_embedded=true
      reason="risk path detected; running full embedded Dolt coverage"
      break
      ;;
  esac
done

if [ "$full_embedded" = false ]; then
  reason="BeadsHX-only PR; skipping unchanged upstream Go/OS/embedded-Dolt jobs"
fi

write_outputs

echo "$reason"
echo "Changed files:"
for path in "${changed_paths[@]}"; do
  printf '  %q\n' "$path"
done
