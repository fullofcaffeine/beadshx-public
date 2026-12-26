#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tier_script="$repository_root/.github/scripts/ci-embedded-tier.sh"

test_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-ci-embedded-tier.XXXXXX")"
trap 'rm -rf -- "$test_root"' EXIT

fixture="$test_root/repo"
mkdir -p "$fixture"
git -C "$fixture" init --quiet
git -C "$fixture" config user.email ci-tier-test@example.invalid
git -C "$fixture" config user.name 'CI tier test'
printf 'baseline\n' >"$fixture/README.md"
git -C "$fixture" add -- README.md
git -C "$fixture" commit --quiet -m baseline
base_sha="$(git -C "$fixture" rev-parse HEAD)"

run_case() {
	local name="$1"
	local event_name="$2"
	local expected="$3"
	shift 3

	git -C "$fixture" checkout --quiet --detach "$base_sha"
	git -C "$fixture" clean -fdq

	local rel_path
	for rel_path in "$@"; do
		mkdir -p "$fixture/$(dirname "$rel_path")"
		printf 'change for %s\n' "$name" >"$fixture/$rel_path"
		git -C "$fixture" add -- "$rel_path"
	done
	git -C "$fixture" commit --quiet --allow-empty -m "$name"
	local head_sha
	head_sha="$(git -C "$fixture" rev-parse HEAD)"

	local out_file="$test_root/${name}.out"
	rm -f "$out_file"
	(
		cd "$fixture"
		GITHUB_EVENT_NAME="$event_name" \
			PR_BASE_SHA="$base_sha" \
			PR_HEAD_SHA="$head_sha" \
			GITHUB_OUTPUT="$out_file" \
			bash "$tier_script" >/dev/null
	)

	local actual
	actual="$(sed -n 's/^full_embedded=//p' "$out_file" | tail -n 1)"
	if [[ "$actual" != "$expected" ]]; then
		printf 'ci-embedded-tier case %s: expected full_embedded=%s, got %s\n' \
			"$name" "$expected" "${actual:-missing}" >&2
		cat "$out_file" >&2
		exit 1
	fi
}

# BeadsHX-only paths on PR must skip the 44 upstream Go embedded Dolt shards
# (they remain gated by beadshx-bootstrap.yml on every PR).
run_case beadshx-scripts-only pull_request false \
	scripts/beadshx/bench-vs-upstream.py \
	scripts/beadshx/package-bootstrap/main.go
run_case beadshx-src-and-scripts pull_request false \
	src/beadshx/cli/Application.hx \
	scripts/beadshx/test-write-roundtrip.sh \
	engdocs/beadshx/generated/bootstrap-fixture.json
run_case beadshx-generated-and-native pull_request false \
	generated/go/go.mod \
	generated/go/go.sum \
	native/go/README.md \
	caf/workspace.cml.json \
	caf/continuation.cml.json
run_case beadshx-test-hx-only pull_request false \
	test/todo_view/Main.hx

# Upstream paths, mixed PRs, workflow changes, and non-PR events must stay fail-closed.
run_case upstream-test-docsync pull_request true \
	test/docsync/foo_test.go
run_case mixed-beadshx-test-and-docsync pull_request true \
	test/todo_view/Main.hx \
	test/docsync/docsync_test.go
run_case upstream-test-conformance pull_request true \
	test/conformance/e2e_test.go
run_case upstream-mcp-package pull_request true \
	integrations/beads-mcp/src/beads_mcp/server.py
run_case mixed-beadshx-and-upstream-cmd pull_request true \
	scripts/beadshx/test-write-roundtrip.sh \
	cmd/bd/main.go
run_case upstream-root-script pull_request true \
	scripts/sql_contract_fixture_test.go
run_case upstream-go-mod pull_request true \
	go.mod
run_case workflow-change pull_request true \
	.github/workflows/beadshx-bootstrap.yml
run_case ci-tier-script-change pull_request true \
	.github/scripts/ci-embedded-tier.sh
run_case github-action-change pull_request true \
	.github/actions/custom/action.yml
run_case buildflags-change pull_request true \
	.buildflags
run_case overlay-nix-change pull_request true \
	overlay.nix
run_case unknown-top-level-file pull_request true \
	new-risk-config.toml
run_case non-ascii-cmd-path pull_request true \
	"cmd/bd/café.go"
run_case push-always-full push true \
	scripts/beadshx/bench-vs-upstream.py
run_case merge-group-always-full merge_group true \
	scripts/beadshx/bench-vs-upstream.py
run_case workflow-dispatch-always-full workflow_dispatch true \
	scripts/beadshx/bench-vs-upstream.py
run_case empty-diff-fails-closed pull_request true

# Missing PR bounds must fail closed to full_embedded=true.
missing_bounds_out="$test_root/missing-bounds.out"
(
	cd "$fixture"
	GITHUB_EVENT_NAME=pull_request \
		PR_BASE_SHA="" \
		PR_HEAD_SHA="" \
		GITHUB_OUTPUT="$missing_bounds_out" \
		bash "$tier_script" >/dev/null
)
if [[ "$(sed -n 's/^full_embedded=//p' "$missing_bounds_out" | tail -n 1)" != "true" ]]; then
	printf 'ci-embedded-tier missing PR bounds did not fail closed\n' >&2
	exit 1
fi

# Diff failures must fail closed to full_embedded=true.
diff_failed_out="$test_root/diff-failed.out"
(
	cd "$fixture"
	GITHUB_EVENT_NAME=pull_request \
		PR_BASE_SHA="$base_sha" \
		PR_HEAD_SHA="0000000000000000000000000000000000000000" \
		GITHUB_OUTPUT="$diff_failed_out" \
		bash "$tier_script" >/dev/null 2>&1
)
if [[ "$(sed -n 's/^full_embedded=//p' "$diff_failed_out" | tail -n 1)" != "true" ]]; then
	printf 'ci-embedded-tier diff failure did not fail closed\n' >&2
	exit 1
fi

printf 'ci-embedded-tier scoping tests: PASS (24 cases)\n'
