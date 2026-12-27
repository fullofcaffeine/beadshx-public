#!/usr/bin/env bash
# Differential parity suite for `bd serve` Slice 1 and `bd dolt start/stop/test/set/killall`
# (`beadshx-m13-03`).
# Compares `bd-upstream` against `bdhx` inside isolated disposable workspaces
# across help pages, bind/auth/host/readonly/embedded refusals, and `dolt set`
# key/arg validation.
# Usage: test-serve-transport.sh [ORACLE [CANDIDATE]]
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
upstream_bin="${1:-${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}}"
bdhx_bin="${2:-${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}}"
for binary in "$upstream_bin" "$bdhx_bin"; do
	if [[ ! -x "$binary" ]]; then
		printf 'required binary is missing: %s\n' "$binary" >&2
		exit 1
	fi
done
upstream_bin="$(cd "$(dirname "$upstream_bin")" && pwd -P)/$(basename "$upstream_bin")"
bdhx_bin="$(cd "$(dirname "$bdhx_bin")" && pwd -P)/$(basename "$bdhx_bin")"

guard="$repository_root/scripts/beadshx/assert-disposable-workspace.sh"
tmp_base="${TMPDIR:-/tmp}"
fixture_root="$(mktemp -d "${tmp_base%/}/beadshx-serve-transport.XXXXXX")"
unset BEADS_DB BEADS_DIR BD_DB BD_ACTOR BEADS_ACTOR BD_GIT_HOOK GT_ROOT
unset BEADS_SERVE_TOKEN_FILE BD_JSON_ENVELOPE
unset BEADS_DOLT_SERVER_HOST BEADS_DOLT_SERVER_MODE BEADS_DOLT_SHARED_SERVER
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_PREFIX
unset GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES
unset GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
export GOWORK=off
export TZ=UTC
export NO_COLOR=1
export BEADS_TELEMETRY_DISABLED=1
export BEADS_NO_AUTO_FLUSH=1
export BD_DISABLE_METRICS=1
export BD_DISABLE_EVENT_FLUSH=1
export GOPATH="${GOPATH:-$(go env GOPATH)}"
export GOMODCACHE="${GOMODCACHE:-$(go env GOMODCACHE)}"
export GOCACHE="${GOCACHE:-$(go env GOCACHE)}"
export HOME="$fixture_root/home"
export XDG_CONFIG_HOME="$fixture_root/config"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME" "$XDG_CONFIG_HOME"
touch "$fixture_root/.beadshx-disposable-fixture"
"$guard" "$fixture_root" >/dev/null

cleanup() {
	local status=$?
	if [[ "$status" == 0 ]]; then
		"$guard" "$fixture_root" >/dev/null
		rm -rf -- "$fixture_root"
	else
		printf 'serve/dolt-server parity test failure; disposable evidence retained: %s\n' "$fixture_root" >&2
	fi
	exit "$status"
}
trap cleanup EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

init_git_repo() {
	local dir="$1"
	mkdir -p "$dir"
	touch "$dir/.beadshx-disposable-fixture"
	git -C "$dir" init -q
	git -C "$dir" config --local user.name "Fixture User"
	git -C "$dir" config --local user.email "fixture@example.invalid"
	git -C "$dir" config --local beads.role maintainer
}

seed_embedded_workspace() {
	local dir="$1"
	init_git_repo "$dir"
	(
		cd "$dir"
		"$upstream_bin" init --prefix sv --non-interactive --skip-agents --skip-hooks --quiet </dev/null >/dev/null
	)
}

run_capture() {
	local dir="$1" out_file="$2" err_file="$3" rc_file="$4"
	shift 4
	local rc=0
	(cd "$dir" && "$@" </dev/null) >"$out_file" 2>"$err_file" || rc=$?
	printf '%d' "$rc" >"$rc_file"
}

compare_exact() {
	local name="$1" left_dir="$2" right_dir="$3"
	shift 3
	run_capture "$left_dir" "$fixture_root/$name.left.out" "$fixture_root/$name.left.err" "$fixture_root/$name.left.rc" "$upstream_bin" "$@"
	run_capture "$right_dir" "$fixture_root/$name.right.out" "$fixture_root/$name.right.err" "$fixture_root/$name.right.rc" "$bdhx_bin" "$@"
	local lrc rrc
	lrc="$(cat "$fixture_root/$name.left.rc")"
	rrc="$(cat "$fixture_root/$name.right.rc")"
	if [[ "$lrc" != "$rrc" ]]; then
		printf '=== %s left stderr ===\n' "$name" >&2
		cat "$fixture_root/$name.left.err" >&2
		printf '=== %s right stderr ===\n' "$name" >&2
		cat "$fixture_root/$name.right.err" >&2
		fail "$name exit code mismatch: upstream=$lrc bdhx=$rrc"
	fi
	if ! diff -u "$fixture_root/$name.left.out" "$fixture_root/$name.right.out"; then
		fail "$name stdout mismatch"
	fi
	if ! diff -u "$fixture_root/$name.left.err" "$fixture_root/$name.right.err"; then
		fail "$name stderr mismatch"
	fi
}

# 1. Help pages (no workspace needed).
no_ws="$fixture_root/no-workspace"
mkdir -p "$no_ws"
compare_exact "help-serve" "$no_ws" "$no_ws" serve --help
compare_exact "help-cmd-serve" "$no_ws" "$no_ws" help serve
compare_exact "help-dolt-start" "$no_ws" "$no_ws" dolt start --help
compare_exact "help-dolt-stop" "$no_ws" "$no_ws" dolt stop --help
compare_exact "help-dolt-test" "$no_ws" "$no_ws" dolt test --help
compare_exact "help-dolt-set" "$no_ws" "$no_ws" dolt set --help
compare_exact "help-dolt-killall" "$no_ws" "$no_ws" dolt killall --help
compare_exact "help-cmd-dolt-start" "$no_ws" "$no_ws" help dolt start
compare_exact "help-cmd-dolt-stop" "$no_ws" "$no_ws" help dolt stop
compare_exact "help-cmd-dolt-test" "$no_ws" "$no_ws" help dolt test
compare_exact "help-cmd-dolt-set" "$no_ws" "$no_ws" help dolt set
compare_exact "help-cmd-dolt-killall" "$no_ws" "$no_ws" help dolt killall

# 2. Seed two identical embedded workspaces for refusal parity checks.
seed_dir="$fixture_root/seed"
left_dir="$fixture_root/left"
right_dir="$fixture_root/right"
seed_embedded_workspace "$seed_dir"
cp -a "$seed_dir" "$left_dir"
cp -a "$seed_dir" "$right_dir"

token_file="$fixture_root/tokens.txt"
printf 'fixture-token-alpha\n' >"$token_file"

# 3. `bd serve` flag, bind, auth posture, allowed-host, readonly, and embedded refusals.
compare_exact "serve-bad-localhost" "$left_dir" "$right_dir" serve --addr localhost:8080
compare_exact "serve-bad-unix-sock" "$left_dir" "$right_dir" serve --addr /tmp/beads-test.sock
compare_exact "serve-bad-port-high" "$left_dir" "$right_dir" serve --addr 127.0.0.1:99999
compare_exact "serve-nonloopback-refused" "$left_dir" "$right_dir" serve --addr 0.0.0.0:8080
compare_exact "serve-nonloopback-no-auth" "$left_dir" "$right_dir" serve --allow-non-loopback --addr 0.0.0.0:8080
compare_exact "serve-insecure-on-loopback" "$left_dir" "$right_dir" serve --insecure-no-auth
compare_exact "serve-insecure-and-token" "$left_dir" "$right_dir" serve --allow-non-loopback --addr 0.0.0.0:8080 --insecure-no-auth --auth-token-file "$token_file"
compare_exact "serve-allowed-host-url" "$left_dir" "$right_dir" serve --allowed-host http://example.invalid
compare_exact "serve-allowed-host-port" "$left_dir" "$right_dir" serve --allowed-host service.invalid:8080
compare_exact "serve-readonly-refusal" "$left_dir" "$right_dir" --readonly serve
compare_exact "serve-embedded-refusal" "$left_dir" "$right_dir" serve

# 4. `bd dolt start/stop/test/set/killall` embedded-mode refusals and `dolt set` arg/key checks.
compare_exact "dolt-start-embedded" "$left_dir" "$right_dir" dolt start
compare_exact "dolt-stop-embedded" "$left_dir" "$right_dir" dolt stop
compare_exact "dolt-stop-force-embedded" "$left_dir" "$right_dir" dolt stop --force
compare_exact "dolt-test-embedded" "$left_dir" "$right_dir" dolt test
compare_exact "dolt-set-embedded" "$left_dir" "$right_dir" dolt set port 3307
compare_exact "dolt-set-missing-args" "$left_dir" "$right_dir" dolt set
compare_exact "dolt-set-one-arg" "$left_dir" "$right_dir" dolt set port
compare_exact "dolt-set-too-many-args" "$left_dir" "$right_dir" dolt set port 3307 extra
compare_exact "dolt-killall-embedded" "$left_dir" "$right_dir" dolt killall

# 5. Server-mode `dolt set` validation checks (metadata flipped to dolt_mode=server; no live server required for refusal cases).
srv_left="$fixture_root/srv-left"
srv_right="$fixture_root/srv-right"
cp -a "$seed_dir" "$srv_left"
cp -a "$seed_dir" "$srv_right"
python3 - "$srv_left/.beads/metadata.json" "$srv_right/.beads/metadata.json" <<'PY'
import json, sys
for path in sys.argv[1:]:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
    data["dolt_mode"] = "server"
    data["dolt_server_host"] = "127.0.0.1"
    data["dolt_server_port"] = 3307
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
PY

compare_exact "dolt-set-mode-refusal" "$srv_left" "$srv_right" dolt set mode embedded
compare_exact "dolt-set-bad-port" "$srv_left" "$srv_right" dolt set port 99999
compare_exact "dolt-set-data-dir-server-mode" "$srv_left" "$srv_right" dolt set data-dir /tmp/dolt-data
compare_exact "dolt-set-unknown-key" "$srv_left" "$srv_right" dolt set password secret
compare_exact "dolt-set-bad-shared-server" "$srv_left" "$srv_right" dolt set shared-server maybe

printf 'BeadsHX serve & dolt-server differential parity: PASS\n'
