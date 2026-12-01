#!/usr/bin/env bash
# Prove the command ownership registry on the bdhx binary (BHX-M06-03): bdhx
# rejects every command path and alias that the compatibility manifest marks
# not_started, and runs the help of every started one.
#
#   - A not_started command, and every path below it, gets upstream's
#     unknown-command error for its first word.
#   - A not_started subcommand of a started group (label add, dep remove) gets
#     this build's refusal, which diff:write-subcommands-refused records.
#   - A started path prints its help with --help. A started path that refuses
#     to run in this build names the difference that records the refusal.
#
# scripts/beadshx/check-compatibility-manifest.sh compares the parser's
# declared registry with the manifest; this test checks what the binary does.
# Each case is one process in an empty directory, so the cases run in
# parallel: one bdhx start takes about 0.1 seconds.
#
# Usage: test-command-registry.sh [BDHX [MANIFEST]]
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
candidate="${1:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
manifest="${2:-$repository_root/compatibility/manifests/beads-v1.2.1.json}"
if [[ ! -x "$candidate" ]]; then
	printf 'bdhx candidate is missing: %s\n' "$candidate" >&2
	exit 1
fi
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"
work_root="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-command-registry.XXXXXX")"
cleanup() {
	: "${work_root:?}"
	rm -rf -- "$work_root"
}
trap cleanup EXIT

# Started paths that refuse even their help in this build, each with the
# difference that records the refusal. The test fails when the difference no
# longer affects the command, so a fixed refusal leaves this list.
refused_started=("events prune=diff:events-follow-and-prune")
for entry in "${refused_started[@]}"; do
	path="${entry%%=*}"
	difference="${entry#*=}"
	jq -e --arg id "cmd:bd/${path// //}" --arg difference "$difference" '
		any(.differences[]; .id == $difference and (.affects | index($id)) != null and .disposition != "waived")' \
		"$manifest" >/dev/null || {
		printf 'command registry: %s no longer records the refusal of %s; remove it from refused_started\n' \
			"$difference" "$path" >&2
		exit 1
	}
done

# One case per line: the expectation, then the words of the path.
jq -r --argjson refused "$(printf '%s\n' "${refused_started[@]%%=*}" | jq -R . | jq -s .)" '
	(.commands | map(select(.implementationState != "not_started") | .id)) as $started
	| .commands[]
	| select(.id != "cmd:bd")
	| (.id | ltrimstr("cmd:bd/") | split("/")) as $words
	| .implementationState as $state
	| ([$words] + [.aliases[] as $alias | $words[:-1] + [$alias]])[]
	| . as $path
	| if $state != "not_started" then
		(if ($refused | index($path | join(" "))) != null then "refused-started" else "help" end)
	elif ($path | length) > 1 and ($started | index("cmd:bd/" + $path[0])) != null then "refused"
	else "unknown" end
	| [., $path[]] | join(" ")' "$manifest" >"$work_root/cases"

# Usage: check_case EXPECTATION WORD...
check_case() {
	local expectation="$1"
	shift
	local path="$*" case_root status=0 expected
	case_root="$(mktemp -d "$work_root/case.XXXXXX")"
	mkdir -p "$case_root/home" "$case_root/config" "$case_root/tmp" "$case_root/work"
	local arguments=("$@")
	if [[ "$expectation" == help ]]; then
		arguments+=(--help)
	fi
	(cd "$case_root/work" && env -i PATH="$PATH" HOME="$case_root/home" XDG_CONFIG_HOME="$case_root/config" \
		TMPDIR="$case_root/tmp" BEADS_TELEMETRY_DISABLED=1 BD_DISABLE_METRICS=1 NO_COLOR=1 \
		"$candidate" "${arguments[@]}") >"$case_root/stdout" 2>"$case_root/stderr" || status=$?
	case "$expectation" in
	help)
		if [[ "$status" -eq 0 && -s "$case_root/stdout" && ! -s "$case_root/stderr" ]]; then
			return 0
		fi
		printf 'FAIL bdhx does not accept the started path "%s": %s --help exited %s\n' "$path" "$path" "$status"
		;;
	unknown | refused | refused-started)
		if [[ "$expectation" == unknown ]]; then
			expected="Error: unknown command \"$1\" for \"bd\""$'\n'"Run 'bd --help' for usage."
		elif [[ "$1" == dep ]]; then
			expected="Error: dep requires the read-only subcommand 'list', 'cycles' or 'tree'"
		else
			expected="Error: $path is not available yet in this build"
		fi
		if [[ "$status" -eq 1 && ! -s "$case_root/stdout" && "$(<"$case_root/stderr")" == "$expected" ]]; then
			return 0
		fi
		printf 'FAIL bdhx does not reject "%s" as %s: exit %s, stderr %q\n' "$path" "$expectation" "$status" "$(<"$case_root/stderr")"
		;;
	*)
		printf 'FAIL unknown expectation %s for "%s"\n' "$expectation" "$path"
		;;
	esac
	return 1
}
export -f check_case
export candidate work_root

jobs="$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '4')"
xargs -L 1 -P "$jobs" bash -c 'check_case "$@" || true' _ <"$work_root/cases" >"$work_root/failures"
if [[ -s "$work_root/failures" ]]; then
	LC_ALL=C sort "$work_root/failures" >&2
	printf 'command registry: FAIL (%d of %d cases)\n' "$(wc -l <"$work_root/failures")" "$(wc -l <"$work_root/cases")" >&2
	exit 1
fi
summary=""
while read -r count expectation; do
	summary+="${summary:+, }$count $expectation"
done < <(cut -d ' ' -f 1 "$work_root/cases" | LC_ALL=C sort | uniq -c)
printf 'command registry: PASS (%d cases: %s)\n' "$(wc -l <"$work_root/cases")" "$summary"
