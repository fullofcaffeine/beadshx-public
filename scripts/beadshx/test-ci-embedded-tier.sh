#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tier_script="$repository_root/.github/scripts/ci-embedded-tier.sh"

test_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-ci-embedded-tier.XXXXXX")"
trap 'rm -rf -- "$test_root"' EXIT

fixture="$test_root/repo"
mkdir -p "$fixture/cmd/bd" "$fixture/test/time_parsing"
git -C "$fixture" init --quiet
git -C "$fixture" config user.email ci-tier-test@example.invalid
git -C "$fixture" config user.name 'CI tier test'
printf 'baseline\n' >"$fixture/README.md"
printf 'package main\n' >"$fixture/cmd/bd/secret.go"
printf '%s\n' '--interp' >"$fixture/test/time_parsing/compile.hxml"
git -C "$fixture" add -- README.md cmd/bd/secret.go test/time_parsing/compile.hxml
git -C "$fixture" commit --quiet -m baseline
base_sha="$(git -C "$fixture" rev-parse HEAD)"

assert_output_clean() {
	local name="$1"
	local out_file="$2"
	local expected="$3"

	local line_count
	line_count="$(wc -l <"$out_file" | tr -d ' ')"
	if [[ "$line_count" != "2" ]]; then
		printf 'ci-embedded-tier case %s: expected exactly 2 GITHUB_OUTPUT lines, got %s\n' "$name" "$line_count" >&2
		cat "$out_file" >&2
		exit 1
	fi
	local full_count
	full_count="$(grep -c '^full_embedded=' "$out_file" || true)"
	if [[ "$full_count" != "1" ]]; then
		printf 'ci-embedded-tier case %s: expected 1 full_embedded= line, got %s\n' "$name" "$full_count" >&2
		cat "$out_file" >&2
		exit 1
	fi
	local actual
	actual="$(sed -n 's/^full_embedded=//p' "$out_file" | tail -n 1)"
	if [[ "$actual" != "$expected" ]]; then
		printf 'ci-embedded-tier case %s: expected full_embedded=%s, got %s\n' \
			"$name" "$expected" "${actual:-missing}" >&2
		cat "$out_file" >&2
		exit 1
	fi
}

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

	assert_output_clean "$name" "$out_file" "$expected"
}

# BeadsHX-only paths on PR must skip unchanged upstream Go/OS/embedded-Dolt jobs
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
	test/todo_view/Main.hx \
	test/todo_view/compile.hxml
run_case beadshx-test-fixture-with-hxml pull_request false \
	test/time_parsing/cases.txt

# Upstream paths, docs/lint config, Go tests under test/, mixed PRs, workflow
# changes, and non-PR events must stay fail-closed.
run_case upstream-test-docsync pull_request true \
	test/docsync/foo_test.go
run_case mixed-beadshx-test-and-docsync pull_request true \
	test/todo_view/Main.hx \
	test/docsync/docsync_test.go
run_case upstream-test-conformance pull_request true \
	test/conformance/e2e_test.go
run_case test-top-level-go-file pull_request true \
	test/top_level_test.go
run_case test-subdir-go-file pull_request true \
	test/create_write/create_parity_test.go
run_case test-unmapped-dir-without-hxml pull_request true \
	test/unknown_upstream/fixture.json
run_case golangci-config-runs-full pull_request true \
	.golangci.yml
run_case pre-commit-config-runs-full pull_request true \
	.pre-commit-config.yaml
run_case docs-md-runs-full pull_request true \
	docs/guide.md
run_case engdocs-root-md-runs-full pull_request true \
	engdocs/notes.md
run_case readme-runs-full pull_request true \
	README.md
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

# Regression P1-1: git mv from upstream cmd/bd/ into an allowlisted path must
# still report cmd/bd/ (--no-renames) and fail closed to full_embedded=true.
git -C "$fixture" checkout --quiet --detach "$base_sha"
git -C "$fixture" clean -fdq
mkdir -p "$fixture/engdocs/beadshx"
git -C "$fixture" mv cmd/bd/secret.go engdocs/beadshx/secret.md
git -C "$fixture" commit --quiet -m rename-upstream-into-allowed
rename_head="$(git -C "$fixture" rev-parse HEAD)"
rename_out="$test_root/rename-bypass.out"
(
	cd "$fixture"
	GITHUB_EVENT_NAME=pull_request \
		PR_BASE_SHA="$base_sha" \
		PR_HEAD_SHA="$rename_head" \
		GITHUB_OUTPUT="$rename_out" \
		bash "$tier_script" >/dev/null
)
assert_output_clean "git-mv-no-renames" "$rename_out" "true"

# Regression P1-2: filename containing embedded newline trying to inject
# full_embedded=false into GITHUB_OUTPUT must never alter GITHUB_OUTPUT.
git -C "$fixture" checkout --quiet --detach "$base_sha"
git -C "$fixture" clean -fdq
evil_path=$'cmd/bd/evil.go\nfull_embedded=false\nx=1'
printf 'evil\n' >"$fixture/$evil_path"
git -C "$fixture" add -- "$evil_path"
git -C "$fixture" commit --quiet -m newline-filename-injection
evil_head="$(git -C "$fixture" rev-parse HEAD)"
evil_out="$test_root/newline-injection.out"
(
	cd "$fixture"
	GITHUB_EVENT_NAME=pull_request \
		PR_BASE_SHA="$base_sha" \
		PR_HEAD_SHA="$evil_head" \
		GITHUB_OUTPUT="$evil_out" \
		bash "$tier_script" >/dev/null
)
assert_output_clean "newline-filename-injection" "$evil_out" "true"

# Regression P2-2: three-dot diff ignores unrelated upstream commits added on
# base after the PR branched, keeping a pure BeadsHX PR scoped (false).
git -C "$fixture" checkout --quiet --detach "$base_sha"
git -C "$fixture" clean -fdq
printf 'main drift\n' >>"$fixture/cmd/bd/secret.go"
git -C "$fixture" add -- cmd/bd/secret.go
git -C "$fixture" commit --quiet -m main-drift
drifted_base="$(git -C "$fixture" rev-parse HEAD)"
git -C "$fixture" checkout --quiet --detach "$base_sha"
mkdir -p "$fixture/src/beadshx/cli"
printf 'class Demo {}\n' >"$fixture/src/beadshx/cli/Demo.hx"
git -C "$fixture" add -- src/beadshx/cli/Demo.hx
git -C "$fixture" commit --quiet -m pure-beadshx-pr
pr_head="$(git -C "$fixture" rev-parse HEAD)"
three_dot_out="$test_root/three-dot-drift.out"
(
	cd "$fixture"
	GITHUB_EVENT_NAME=pull_request \
		PR_BASE_SHA="$drifted_base" \
		PR_HEAD_SHA="$pr_head" \
		GITHUB_OUTPUT="$three_dot_out" \
		bash "$tier_script" >/dev/null
)
assert_output_clean "three-dot-ignores-main-drift" "$three_dot_out" "false"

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
assert_output_clean "missing-pr-bounds" "$missing_bounds_out" "true"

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
assert_output_clean "diff-failure" "$diff_failed_out" "true"

printf 'ci-embedded-tier scoping tests: PASS (36 cases)\n'
