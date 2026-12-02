#!/usr/bin/env bash
# Tests the declared environment and the teardown report of scripts/beadshx/test-parity-smoke.sh
# (BHX-M06-04 and BHX-M06-05). A probe candidate records what each run of it gets, then runs bdhx.
#
# 1. One case of each family runs with ambient BD_*, BEADS_* and other variables, an ambient TZ, a
#    file as the suite's stdin, and a HOME whose global Git config names a template directory. No
#    ambient variable reaches the candidate, BEADS_ACTOR and TZ included. Its stdin is /dev/null, or
#    the terminal of a terminal case. It gets a TMPDIR of its own in the test root, an empty global
#    Git config with the system config off, and TZ=UTC, unless its case declares another TZ, which
#    then wins. The database seed has no file from the template. The run reports that it leaked
#    nothing.
# 2. A candidate that leaves a process running fails the run, which names and stops that process: the
#    one of the case, and the one of the identity check that the harness runs first.
# 3. A candidate that leaves a file in its TMPDIR fails its case, which names that file. The file that
#    the identity check leaves in the TMPDIR of the harness fails the run.
# 4. A watch case that fails while its watch runs fails the run, which names and stops the watch.
# 5. A human stale view prints how many whole days ago each issue that it lists was updated, and each
#    side counts the days on its own clock, the oracle first (beadshx-m06.13). So when the candidate
#    of a stale case starts, each issue that its view lists is half a day from a whole number of days
#    old, within an hour, as the clock rule asks ("Time and the clock" in
#    engdocs/beadshx/compatibility/README.md).
# 6. Two runs at the same time, from one caller TMPDIR, HOME and evidence directory, share no state
#    (BHX-M06-04). Each run has its own test root. Each command of a run, the candidate and the oracle
#    side of its case, runs in that root, with its HOME, Dolt global state, TMPDIR and global Git config
#    there too. Both runs pass and report that they leaked nothing. Neither writes outside its root:
#    nothing stays in the shared TMPDIR or evidence directory, under build/ in the repository, or in the
#    shared HOME, but the telemetry of the go command that builds the helpers.
#
# Usage: test-parity-hygiene.sh [ORACLE] [CANDIDATE]
set -euo pipefail
umask 022

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
suite="$repository_root/scripts/beadshx/test-parity-smoke.sh"
oracle="${1:-$repository_root/build/bin/bd-upstream}"
candidate="${2:-$repository_root/build/bin/bdhx}"
for binary in "$oracle" "$candidate"; do
	if [[ ! -x "$binary" ]]; then
		printf 'parity binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
oracle="$(cd "$(dirname "$oracle")" && pwd -P)/$(basename "$oracle")"
candidate="$(cd "$(dirname "$candidate")" && pwd -P)/$(basename "$candidate")"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/beadshx-parity-hygiene.XXXXXX")"
scratch="$(cd "$scratch" && pwd -P)"
# The name of each process that a probe candidate leaks, unique to this test.
leak_tag="beadshx-hygiene-leak-${scratch##*.}"
cleanup() {
	local status=$?
	# A leaked process that the suite did not stop must not outlive the test.
	pkill -f "$leak_tag" 2>/dev/null || true
	if [[ "$status" -ne 0 ]]; then
		printf 'parity hygiene test failed (exit %s); disposable evidence retained: %s\n' "$status" "$scratch" >&2
		return "$status"
	fi
	find "$scratch" -mindepth 1 -delete
	rmdir "$scratch"
}
trap cleanup EXIT

# Each check that fails adds a problem, and the test goes on, so that one run names every problem.
problems=0
problem() {
	printf 'parity hygiene test: %s\n' "$*" >&2
	problems=$((problems + 1))
}

# Usage: run_suite LOG LIMIT-SECONDS STDIN COMMAND...
# Runs COMMAND with STDIN as its stdin and its output in LOG, and stops it with TERM when it runs
# longer than the limit.
run_suite() {
	local log="$1" limit="$2" input="$3" pid watchdog status=0
	shift 3
	"$@" <"$input" >"$log" 2>&1 &
	pid=$!
	(
		for ((second = 0; second < limit; second++)); do
			sleep 1
			kill -0 "$pid" 2>/dev/null || exit 0
		done
		printf 'parity hygiene test: stopping a run that took longer than %s s\n' "$limit" >&2
		kill -TERM "$pid" 2>/dev/null || true
	) &
	watchdog=$!
	wait "$pid" || status=$?
	wait "$watchdog" 2>/dev/null || true
	return "$status"
}

# Usage: write_candidate PATH MODE [PROBE]
# Writes a probe candidate. Each run records in PROBE/<pid>.*, by default probe/<pid>.*, its
# arguments, the names of its environment variables, some of their values, the directory where it
# runs, its stdin, and whether the .git directory where it runs holds the template file. Then MODE
# decides: probe runs bdhx; leak-process first starts a process that outlives the candidate; leak-file
# first leaves a file in its TMPDIR; watch-stall runs a process that never starts the watch instead of
# a --watch command; stale-age first records, for a human stale view, the time and the issues that the
# view lists, from its --json view; parallel first records the invocation of the oracle side of its
# case, and the first show waits until the test writes PROBE/go.
write_candidate() {
	local path="$1" mode="$2" probe="${3:-$scratch/probe}"
	{
		printf '#!/usr/bin/env bash\ncandidate=%q\nprobe=%q\nmode=%q\nleak_tag=%q\n' \
			"$candidate" "$probe" "$mode" "$leak_tag"
		cat <<'WRAPPER'
record="$probe/$$"
printf '%s\n' "$*" >"$record.argv"
compgen -e | LC_ALL=C sort >"$record.names"
{
	for name in BEADS_ACTOR TMPDIR GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM TZ HOME XDG_CONFIG_HOME DOLT_ROOT_PATH \
		BEADS_DIR; do
		printf '%s=%s\n' "$name" "${!name-<unset>}"
	done
	printf 'PWD=%s\n' "$(pwd -P)"
	if [[ -n "${GIT_CONFIG_GLOBAL:-}" && -f "$GIT_CONFIG_GLOBAL" && ! -s "$GIT_CONFIG_GLOBAL" ]]; then
		printf 'git-global=empty\n'
	fi
	if [[ -t 0 ]]; then
		printf 'stdin=terminal\n'
	elif [[ /dev/stdin -ef /dev/null ]]; then
		printf 'stdin=null\n'
	else
		printf 'stdin=other\n'
	fi
	if [[ -d .git ]]; then
		if [[ -e .git/hygiene-template-file ]]; then
			printf 'seed=template\n'
		else
			printf 'seed=clean\n'
		fi
	fi
} >"$record.facts"
case "$mode" in
leak-process)
	(exec -a "$leak_tag" sleep 600) </dev/null >/dev/null 2>&1 &
	;;
leak-file)
	: >"$TMPDIR/$leak_tag"
	;;
watch-stall)
	if [[ " $* " == *' --watch '* ]]; then
		exec -a "$leak_tag" sleep 600
	fi
	;;
stale-age)
	# The --json view lists the same issues. It leaves out --cpu-profile and the memory profile
	# variables, which write files that the case compares.
	if [[ " $* " == *' stale '* && " $* " != *' --json '* ]]; then
		listing_arguments=()
		for argument in "$@"; do
			[[ "$argument" == --cpu-profile ]] || listing_arguments+=("$argument")
		done
		date -u +%s >"$record.time"
		(
			unset BEADS_MEM_PROFILE BEADS_MEM_STATS
			"$candidate" "${listing_arguments[@]}" --json
		) >"$record.listing" 2>/dev/null || true
	fi
	;;
parallel)
	# The oracle side of a case runs first, and writes its invocation in the case root, which holds
	# this TMPDIR.
	if [[ -f "${TMPDIR%/*}/oracle.invocation" ]]; then
		cp -f "${TMPDIR%/*}/oracle.invocation" "$record.oracle"
	fi
	# The first show waits for the test, 5 minutes at most.
	if [[ "${1-}" == show && ! -e "$probe/arrived" ]]; then
		: >"$probe/arrived"
		for ((tick = 0; tick < 600; tick++)); do
			[[ -e "$probe/go" ]] && break
			sleep 0.5
		done
	fi
	;;
esac
exec "$candidate" "$@"
WRAPPER
	} >"$path"
	chmod +x "$path"
}

# The Go settings of this machine, for a run whose HOME is the fake HOME.
go_environment=(GOENV="$(go env GOENV)" GOCACHE="$(go env GOCACHE)" GOMODCACHE="$(go env GOMODCACHE)"
	GOPATH="$(go env GOPATH)")
mkdir -p "$scratch/bin" "$scratch/probe" "$scratch/caller-home" "$scratch/git-template"
: >"$scratch/git-template/hygiene-template-file"
printf '[init]\n\ttemplateDir = %s\n' "$scratch/git-template" >"$scratch/caller-home/.gitconfig"
printf 'input that no side may read\n' >"$scratch/stdin"
for mode in probe leak-process leak-file watch-stall stale-age; do
	write_candidate "$scratch/bin/bdhx-$mode" "$mode"
done

# 1. One case of each family, with ambient variables, a file as stdin and a global Git config. The
#    history case declares TZ=Asia/Kathmandu.
mkdir -p "$scratch/probe-run"
selection='no-workspace/where store-failure/missing-embedded/info database/count-json
database/history-local-zone-human candidate-only/count-shared-server-unported extension/check_snapshot_extension
terminal/candidate-json-legacy watch/show'
status=0
run_suite "$scratch/probe.log" 1800 "$scratch/stdin" \
	env HOME="$scratch/caller-home" "${go_environment[@]}" TMPDIR="$scratch/probe-run" BEADSHX_PARITY_CASE="$selection" \
	BEADSHX_PARITY_EVIDENCE="$scratch/probe-evidence" BEADS_ACTOR=ambient-actor BD_HYGIENE_PROBE=ambient \
	BEADS_HYGIENE_PROBE=ambient HYGIENE_AMBIENT_PROBE=ambient TZ=Pacific/Chatham \
	"$suite" "$oracle" "$scratch/bin/bdhx-probe" || status=$?
[[ "$status" -eq 0 ]] || problem "the probe run exited $status, want 0 (log: $scratch/probe.log)"
grep -Fxq 'parity teardown: no leaked process or file' "$scratch/probe.log" ||
	problem 'the probe run did not report its teardown'
seen_arguments=()
for argv_file in "$scratch/probe"/*.argv; do
	[[ -f "$argv_file" ]] || continue
	record="${argv_file%.argv}"
	arguments="$(cat "$argv_file")"
	seen_arguments+=("$arguments")
	for name in BD_HYGIENE_PROBE BEADS_HYGIENE_PROBE HYGIENE_AMBIENT_PROBE; do
		if grep -Fxq "$name" "$record.names"; then
			problem "the ambient $name reached the candidate running '$arguments'"
		fi
	done
	if grep -Fxq 'BEADS_ACTOR=ambient-actor' "$record.facts"; then
		problem "the ambient BEADS_ACTOR reached the candidate running '$arguments'"
	fi
	# The identity check of the harness runs version with the TMPDIR of the harness, in the test root too.
	tmpdir="$(sed -n 's/^TMPDIR=//p' "$record.facts")"
	if [[ "$tmpdir" != "$scratch/probe-run/beadshx-parity-smoke."*/candidate-tmp &&
		! ("$arguments" == version && "$tmpdir" == "$scratch/probe-run/beadshx-parity-smoke."*/tmp) ]]; then
		problem "the candidate running '$arguments' did not get its own TMPDIR in the test root: $tmpdir"
	fi
	grep -Fxq 'GIT_CONFIG_NOSYSTEM=1' "$record.facts" ||
		problem "the candidate running '$arguments' reads the system Git config"
	expected_tz=UTC
	[[ "$arguments" == 'history '*' --limit 3' ]] && expected_tz=Asia/Kathmandu
	grep -Fxq "TZ=$expected_tz" "$record.facts" ||
		problem "the candidate running '$arguments' did not get TZ=$expected_tz: $(grep '^TZ=' "$record.facts")"
	grep -Fxq 'git-global=empty' "$record.facts" ||
		problem "the candidate running '$arguments' did not get an empty global Git config"
	expected_stdin=null
	[[ "$arguments" == 'version --json' ]] && expected_stdin=terminal
	grep -Fxq "stdin=$expected_stdin" "$record.facts" ||
		problem "the candidate running '$arguments' did not get stdin $expected_stdin: $(grep '^stdin=' "$record.facts")"
	if grep -Fxq 'seed=template' "$record.facts"; then
		problem "the database seed of the candidate running '$arguments' has the template file of the caller's Git config"
	fi
done
# The cases run where, info, count --json, history --limit 3, count, snapshot --help, --help,
# version --json and show --watch.
for arguments in where info 'count --json' count 'snapshot --help' --help 'version --json'; do
	printf '%s\n' "${seen_arguments[@]}" | grep -Fxq -- "$arguments" ||
		problem "the probe candidate did not run '$arguments'"
done
printf '%s\n' "${seen_arguments[@]}" | grep -q -- '^history .* --limit 3$' ||
	problem 'the probe candidate did not run history --limit 3'
printf '%s\n' "${seen_arguments[@]}" | grep -q -- '^show .* --watch$' ||
	problem 'the probe candidate did not run show --watch'
grep -rlx 'seed=clean' "$scratch/probe" >/dev/null || problem 'no probe ran in a copy of the database seed'
if [[ -n "$(find "$scratch/probe-run" -mindepth 1 -print -quit)" ]]; then
	problem "the probe run left files in its TMPDIR: $(find "$scratch/probe-run" -mindepth 1 -print | tr '\n' ' ')"
fi

# 2. A candidate that leaves a process running.
mkdir -p "$scratch/process-run"
status=0
run_suite "$scratch/process.log" 1800 /dev/null \
	env TMPDIR="$scratch/process-run" BEADSHX_PARITY_CASE=no-workspace/where \
	BEADSHX_PARITY_EVIDENCE="$scratch/process-evidence" "$suite" "$oracle" "$scratch/bin/bdhx-leak-process" ||
	status=$?
[[ "$status" -eq 1 ]] || problem "the run with a leaked process exited $status, want 1 (log: $scratch/process.log)"
grep -Fq 'PASS no-workspace/where' "$scratch/process.log" || problem 'the leaked process changed the case result'
for directory in where/candidate/work identity; do
	grep -q "^parity teardown: process [0-9]* is still running: $leak_tag 600 (in <test-root>/$directory)\$" \
		"$scratch/process.log" || problem "the run did not name the process that was leaked in $directory"
done
grep -Fxq 'parity teardown: FAIL (2 leaks)' "$scratch/process.log" ||
	problem 'the run did not count the leaked processes'
if pgrep -f "$leak_tag" >/dev/null; then
	problem 'the run did not stop the leaked processes'
	pkill -f "$leak_tag" || true
fi

# 3. A candidate that leaves a file in its TMPDIR.
mkdir -p "$scratch/file-run"
status=0
run_suite "$scratch/file.log" 1800 /dev/null \
	env TMPDIR="$scratch/file-run" BEADSHX_PARITY_CASE=no-workspace/where \
	BEADSHX_PARITY_EVIDENCE="$scratch/file-evidence" "$suite" "$oracle" "$scratch/bin/bdhx-leak-file" ||
	status=$?
[[ "$status" -eq 1 ]] || problem "the run with a leaked file exited $status, want 1 (log: $scratch/file.log)"
grep -Fxq "parity teardown: no-workspace/where: candidate left a file in its TMPDIR: <test-root>/where/candidate-tmp/$leak_tag" \
	"$scratch/file.log" || problem 'the run did not name the file that the case leaked'
grep -Fxq "parity teardown: a command left a file in the TMPDIR of the harness: <test-root>/tmp/$leak_tag" \
	"$scratch/file.log" || problem 'the run did not name the file that the identity check leaked'
grep -Fxq 'parity teardown: FAIL (1 leak)' "$scratch/file.log" || problem 'the run did not count the leaked file'
if grep -Fq 'PASS no-workspace/where' "$scratch/file.log"; then
	problem 'the case with a leaked file passed'
fi
if [[ -e "$scratch/file-run/$leak_tag" ]]; then
	problem 'the candidate left its file outside the test root'
fi

# 4. A watch case that fails while its watch runs.
mkdir -p "$scratch/watch-run"
status=0
run_suite "$scratch/watch.log" 1800 /dev/null \
	env TMPDIR="$scratch/watch-run" BEADSHX_PARITY_CASE=watch/show \
	BEADSHX_PARITY_EVIDENCE="$scratch/watch-evidence" "$suite" "$oracle" "$scratch/bin/bdhx-watch-stall" ||
	status=$?
[[ "$status" -eq 1 ]] || problem "the stalled watch run exited $status, want 1 (log: $scratch/watch.log)"
grep -q '^parity teardown: watch helper [0-9]* of <test-root>/real-database-show-watch-refresh/candidate.watch.pid is still running; stopping it$' \
	"$scratch/watch.log" || problem 'the run did not name the watch helper'
if pgrep -f "$leak_tag" >/dev/null; then
	problem 'the run did not stop the watch helper'
	pkill -f "$leak_tag" || true
fi

# 5. The stale cases. Only the stale-age mode writes a listing.
mkdir -p "$scratch/stale-run"
status=0
run_suite "$scratch/stale.log" 1800 /dev/null \
	env TMPDIR="$scratch/stale-run" BEADSHX_PARITY_CASE='database/*stale*' \
	BEADSHX_PARITY_EVIDENCE="$scratch/stale-evidence" "$suite" "$oracle" "$scratch/bin/bdhx-stale-age" ||
	status=$?
[[ "$status" -eq 0 ]] || problem "the stale run exited $status, want 0 (log: $scratch/stale.log)"
stale_ids=()
for listing in "$scratch/probe"/*.listing; do
	[[ -f "$listing" ]] || continue
	record="${listing%.listing}"
	# A view that fails lists nothing.
	jq -e 'type == "array"' "$listing" >/dev/null 2>&1 || continue
	arguments="$(cat "$record.argv")"
	# Each issue, and how many seconds past a whole number of days old it is.
	if ! ages="$(jq -r --argjson now "$(cat "$record.time")" \
		'.[] | "\(.id) \(($now - (.updated_at | fromdateiso8601)) % 86400)"' "$listing")"; then
		problem "could not read the update times that the stale view '$arguments' lists"
		continue
	fi
	while read -r id offset; do
		[[ -n "$id" ]] || continue
		stale_ids+=("$id")
		if ((offset < 39600 || offset > 46800)); then
			problem "the stale view '$arguments' lists $id, which is $((offset / 3600)) h $((offset % 3600 / 60)) min past a whole number of days old as the candidate starts; want 12 h, within an hour"
		fi
	done <<<"$ages"
done
# The views list the open messages of the seed, the color records and the labeled stale records.
for id in test-msg-root test-msg-reply test-cl test-ls-old; do
	printf '%s\n' "${stale_ids[@]}" | grep -Fxq -- "$id" || problem "no human stale view listed $id"
done

# 6. Two runs at the same time. Both start from one caller environment: one TMPDIR, one HOME, one
#    evidence directory, and an ambient Dolt root, Beads directory and global Git config, which would
#    join the two runs if a command used them. Each run takes the same three cases: a database case
#    that compares the logical state, a case whose setup writes rows with fixture-sql, and a watch case
#    in which the oracle writes issues while the watch runs, which a write of the other run would show.
#    The first show of each run waits until the candidates of both runs reach it, so both runs are
#    inside a case at once.
parallel_tmp="$scratch/parallel-tmp"
parallel_home="$scratch/parallel-home"
parallel_selection='database/state-equal-show database/types-many-json watch/list-cap'
mkdir -p "$parallel_tmp" "$parallel_home" "$scratch/parallel-a" "$scratch/parallel-b"
: >"$scratch/parallel-git-config"
# A file of the repository that a run writes is newer than this mark.
: >"$scratch/parallel.mark"
parallel_pids=()
for run in a b; do
	write_candidate "$scratch/bin/bdhx-parallel-$run" parallel "$scratch/parallel-$run"
	run_suite "$scratch/parallel-$run.log" 1800 /dev/null \
		env HOME="$parallel_home" "${go_environment[@]}" TMPDIR="$parallel_tmp" \
		BEADSHX_PARITY_CASE="$parallel_selection" BEADSHX_PARITY_EVIDENCE="$scratch/parallel-evidence" \
		DOLT_ROOT_PATH="$scratch/parallel-dolt" BEADS_DIR="$scratch/parallel-beads" \
		GIT_CONFIG_GLOBAL="$scratch/parallel-git-config" \
		"$suite" "$oracle" "$scratch/bin/bdhx-parallel-$run" &
	parallel_pids+=("$!")
done
# While both runs wait at the show, the shared TMPDIR must hold their two test roots and nothing else.
parallel_met=0
parallel_entries=()
while kill -0 "${parallel_pids[0]}" 2>/dev/null && kill -0 "${parallel_pids[1]}" 2>/dev/null; do
	if [[ -e "$scratch/parallel-a/arrived" && -e "$scratch/parallel-b/arrived" ]]; then
		parallel_met=1
		while IFS= read -r -d '' entry; do
			parallel_entries+=("${entry##*/}")
		done < <(find "$parallel_tmp" -mindepth 1 -maxdepth 1 -print0 | LC_ALL=C sort -z)
		break
	fi
	sleep 0.2
done
[[ "$parallel_met" -eq 1 ]] || problem 'the two parallel runs were not inside a case at the same time'
: >"$scratch/parallel-a/go"
: >"$scratch/parallel-b/go"
for index in 0 1; do
	run=a
	[[ "$index" -eq 1 ]] && run=b
	status=0
	wait "${parallel_pids[index]}" || status=$?
	[[ "$status" -eq 0 ]] || problem "parallel run $run exited $status, want 0 (log: $scratch/parallel-$run.log)"
	grep -Fxq 'parity teardown: no leaked process or file' "$scratch/parallel-$run.log" ||
		problem "parallel run $run did not report its teardown"
done

# Usage: invocation_facts FILE
# Prints the directory and the path variables of the invocation file of a side as a probe records
# them: NAME=VALUE lines, with <unset> for a variable that the side lacks.
invocation_facts() {
	local name value
	printf 'PWD=%s\n' "$(tr '\0' '\n' <"$1" | head -n 1)"
	for name in HOME TMPDIR XDG_CONFIG_HOME GIT_CONFIG_GLOBAL DOLT_ROOT_PATH BEADS_DIR; do
		value="$(tr '\0' '\n' <"$1" | sed -n "2,\$s/^$name=//p" | tail -n 1)"
		printf '%s=%s\n' "$name" "${value:-<unset>}"
	done
}

# Usage: check_inside RUN ROOT DESCRIPTION <FACTS
# Reads the NAME=VALUE lines of a command and adds a problem for each directory or path variable that is
# not ROOT or a path in it. Only XDG_CONFIG_HOME, DOLT_ROOT_PATH and BEADS_DIR may be <unset>.
check_inside() {
	local run="$1" root="$2" description="$3" name value
	while IFS='=' read -r name value; do
		case "$name" in
		PWD | HOME | TMPDIR | GIT_CONFIG_GLOBAL | XDG_CONFIG_HOME | DOLT_ROOT_PATH | BEADS_DIR) ;;
		*) continue ;;
		esac
		case "$value" in
		"$root" | "$root"/*) ;;
		'<unset>')
			case "$name" in
			XDG_CONFIG_HOME | DOLT_ROOT_PATH | BEADS_DIR) ;;
			*) problem "parallel run $run: $description runs without $name" ;;
			esac
			;;
		*) problem "parallel run $run: $description has $name outside its test root: $value" ;;
		esac
	done
}

# Each command of a run, the candidate and the oracle side of its case, runs in the test root of that
# run, with its HOME, TMPDIR, XDG_CONFIG_HOME and global Git config there too. Dolt keeps its global
# state in $HOME/.dolt, unless DOLT_ROOT_PATH names another directory, which no command gets outside
# that root, and no command gets BEADS_DIR outside it. The test root of a run is the directory of the
# shared TMPDIR that holds the TMPDIR of its first command.
parallel_roots=()
for run in a b; do
	root=""
	oracles=0
	for facts in "$scratch/parallel-$run"/*.facts; do
		[[ -f "$facts" ]] || continue
		record="${facts%.facts}"
		arguments="$(cat "$record.argv")"
		if [[ -z "$root" ]]; then
			tmpdir="$(sed -n 's/^TMPDIR=//p' "$facts")"
			relative="${tmpdir#"$parallel_tmp"/}"
			if [[ "$relative" == "$tmpdir" || "$relative" != beadshx-parity-smoke.?*/?* ]]; then
				problem "parallel run $run: the candidate running '$arguments' has a TMPDIR outside a test root: $tmpdir"
				break
			fi
			root="$parallel_tmp/${relative%%/*}"
			parallel_roots+=("$root")
		fi
		check_inside "$run" "$root" "the candidate running '$arguments'" <"$facts"
		if [[ -f "$record.oracle" ]]; then
			oracles=$((oracles + 1))
			check_inside "$run" "$root" "the oracle of the case where the candidate ran '$arguments'" \
				< <(invocation_facts "$record.oracle")
		fi
	done
	[[ -n "$root" ]] || problem "parallel run $run: no candidate command ran in a test root"
	[[ "$oracles" -gt 0 ]] || problem "parallel run $run: no oracle invocation was recorded"
done
if [[ ${#parallel_roots[@]} -eq 2 ]]; then
	[[ "${parallel_roots[0]}" != "${parallel_roots[1]}" ]] ||
		problem "the two parallel runs share the test root ${parallel_roots[0]##*/}"
	if [[ "$parallel_met" -eq 1 &&
		"$(printf '%s\n' "${parallel_entries[@]}")" != "$(printf '%s\n' "${parallel_roots[@]##*/}" | LC_ALL=C sort)" ]]; then
		problem "while both parallel runs were inside a case, the shared TMPDIR held $(printf '%s ' "${parallel_entries[@]}")instead of their two test roots"
	fi
fi

# A run that passes removes its test root and leaves nothing else in the shared TMPDIR. In the shared
# HOME it writes only the telemetry of the go command that builds its helpers. It writes no evidence
# bundle, nothing in the ambient Dolt root, Beads directory or Git config, and no file under build/ in
# the repository, other than the log of a command.sh command that runs this test.
if [[ -n "$(find "$parallel_tmp" -mindepth 1 -print -quit)" ]]; then
	problem "the parallel runs left files in the shared TMPDIR: $(cd "$parallel_tmp" && find . -mindepth 1 | tr '\n' ' ')"
fi
go_telemetry="$(env HOME="$parallel_home" "${go_environment[@]}" go env GOTELEMETRYDIR)"
while IFS= read -r -d '' path; do
	[[ "$go_telemetry" == "$path" || "$go_telemetry" == "$path"/* || "$path" == "$go_telemetry"/* ]] && continue
	problem "a parallel run wrote in the shared HOME: ${path#"$parallel_home"/}"
done < <(find "$parallel_home" -mindepth 1 -print0)
for path in parallel-evidence parallel-dolt parallel-beads; do
	[[ ! -e "$scratch/$path" ]] || problem "a parallel run wrote $scratch/$path"
done
[[ ! -s "$scratch/parallel-git-config" ]] || problem 'a parallel run wrote the ambient global Git config'
while IFS= read -r -d '' path; do
	problem "a parallel run wrote in the repository: ${path#"$repository_root"/}"
done < <(find "$repository_root/build" -newer "$scratch/parallel.mark" ! -path "$repository_root/build/evidence/commands" \
	! -path "$repository_root/build/evidence/commands/*" -print0)

if [[ "$problems" -ne 0 ]]; then
	printf 'parity hygiene test: %s problem(s)\n' "$problems" >&2
	exit 1
fi
printf 'parity environment, zone, stdin, Git config, TMPDIR, teardown report, stale ages and parallel isolation: PASS\n'
