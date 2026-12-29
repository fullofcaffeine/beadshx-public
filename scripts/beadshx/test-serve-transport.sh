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
unset BEADS_DOLT_SERVER_HOST BEADS_DOLT_SERVER_PORT BEADS_DOLT_PORT BEADS_DOLT_SERVER_MODE BEADS_DOLT_SHARED_SERVER
unset BEADS_DOLT_DATA_DIR BEADS_DOLT_AUTO_START BEADS_DOLT_PASSWORD BEADS_DOLT_SERVER_TLS BEADS_SHARED_SERVER_DIR
unset BEADS_DOLT_SERVER_DATABASE BEADS_DOLT_SERVER_USER BEADS_DOLT_SERVER_SOCKET BEADS_DOLT_DEBUG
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

bg_pids=()
live_workspaces=()

stop_background_processes() {
	local pid i ws pidfile dpid
	if ((${#bg_pids[@]} > 0)); then
		for pid in "${bg_pids[@]}"; do
			if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
				kill -TERM "$pid" 2>/dev/null || true
			fi
		done
		for pid in "${bg_pids[@]}"; do
			if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
				for ((i = 0; i < 20; i++)); do
					kill -0 "$pid" 2>/dev/null || break
					sleep 0.1
				done
				if kill -0 "$pid" 2>/dev/null; then
					kill -KILL "$pid" 2>/dev/null || true
				fi
			fi
		done
	fi
	if ((${#live_workspaces[@]} > 0)); then
		for ws in "${live_workspaces[@]}"; do
			pidfile="$ws/.beads/dolt-server.pid"
			if [[ -f "$pidfile" ]]; then
				dpid="$(tr -d '[:space:]' <"$pidfile" 2>/dev/null || true)"
				if [[ "$dpid" =~ ^[0-9]+$ ]] && ((dpid > 1)) && kill -0 "$dpid" 2>/dev/null; then
					kill -TERM "$dpid" 2>/dev/null || true
					for ((i = 0; i < 25; i++)); do
						kill -0 "$dpid" 2>/dev/null || break
						sleep 0.1
					done
					if kill -0 "$dpid" 2>/dev/null; then
						kill -KILL "$dpid" 2>/dev/null || true
					fi
				fi
			fi
		done
	fi
}

cleanup() {
	local status=$?
	stop_background_processes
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

# Helpers for live integration tests (ephemeral loopback ports + pinned dolt CLI).
pick_free_port() {
	python3 - <<'PY'
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
}

resolve_dolt_bin() {
	if [[ -n "${BEADSHX_DOLT_BIN:-}" && -x "${BEADSHX_DOLT_BIN}" ]]; then
		printf '%s\n' "$BEADSHX_DOLT_BIN"
		return 0
	fi
	if command -v dolt >/dev/null 2>&1; then
		command -v dolt
		return 0
	fi
	local cached="$repository_root/build/bin/dolt-fixture"
	if [[ ! -x "$cached" ]] || ! "$cached" version >/dev/null 2>&1; then
		mkdir -p "$(dirname "$cached")"
		local shim_dir="$fixture_root/dolt-fixture-src"
		local shim_src="$shim_dir/main.go"
		mkdir -p "$shim_dir"
		cat >"$shim_src" <<'GOEOF'
package main

import (
	"context"
	"database/sql"
	"fmt"
	"net/url"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/dolthub/dolt/go/cmd/dolt/commands"
	"github.com/dolthub/dolt/go/cmd/dolt/commands/sqlserver"
	"github.com/dolthub/dolt/go/cmd/dolt/doltversion"
	"github.com/dolthub/dolt/go/libraries/doltcore/env"
	"github.com/dolthub/dolt/go/libraries/doltcore/sqle/dsess"
	"github.com/dolthub/dolt/go/libraries/utils/filesys"
	"github.com/dolthub/dolt/go/libraries/utils/svcs"
	doltembed "github.com/dolthub/driver/v2"
)

func execEmbeddedSQL(ctx context.Context, statements []string) int {
	cwd, err := os.Getwd()
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	parentDir := filepath.Dir(cwd)
	dbName := filepath.Base(cwd)
	q := url.Values{}
	q.Set("commitname", "Fixture User")
	q.Set("commitemail", "fixture@example.invalid")
	q.Set("database", dbName)
	q.Set("multistatements", "true")
	dsn := "file://" + filepath.ToSlash(parentDir) + "?" + q.Encode()
	cfg, err := doltembed.ParseDSN(dsn)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	connector, err := doltembed.NewConnector(cfg)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	defer connector.Close()
	db := sql.OpenDB(connector)
	defer db.Close()
	for _, stmt := range statements {
		if strings.TrimSpace(stmt) == "" {
			continue
		}
		if _, err := db.ExecContext(ctx, stmt); err != nil {
			fmt.Fprintln(os.Stderr, err)
			return 1
		}
	}
	return 0
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "dolt-fixture: missing subcommand")
		os.Exit(1)
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	sub := os.Args[1]
	rest := os.Args[2:]
	switch sub {
	case "version":
		fmt.Printf("dolt version %s\n", doltversion.Version)
	case "config":
		dEnv := env.LoadWithoutDB(ctx, env.GetCurrentUserHomeDir, filesys.LocalFS, "", doltversion.Version)
		os.Exit(commands.ConfigCmd{}.Exec(ctx, "dolt config", rest, dEnv, nil))
	case "sql-server":
		dEnv := env.LoadWithoutDB(ctx, env.GetCurrentUserHomeDir, filesys.LocalFS, "", doltversion.Version)
		mrEnv, err := env.MultiEnvForDirectory(ctx, filesys.LocalFS, dEnv)
		if err != nil {
			fmt.Fprintln(os.Stderr, "failed to load database names:", err)
			os.Exit(1)
		}
		_ = mrEnv.Iter(func(dbName string, _ *env.DoltEnv) (bool, error) {
			dsess.DefineSystemVariablesForDB(dbName)
			return false, nil
		})
		_ = dsess.InitPersistedSystemVars(dEnv)
		controller := svcs.NewController()
		srvCtx, cancel := context.WithCancel(context.Background())
		go func() {
			if controller.WaitForStart() == nil {
				<-ctx.Done()
				controller.Stop()
				cancel()
			}
		}()
		if err := sqlserver.StartServer(srvCtx, doltversion.Version, "dolt sql-server", rest, dEnv, filesys.LocalFS, controller); err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
	case "sql":
		var query string
		for i := 0; i < len(rest); i++ {
			if (rest[i] == "-q" || rest[i] == "--query") && i+1 < len(rest) {
				query = rest[i+1]
				i++
			}
		}
		if query == "" {
			fmt.Fprintln(os.Stderr, "dolt-fixture sql: missing -q query")
			os.Exit(1)
		}
		os.Exit(execEmbeddedSQL(ctx, []string{query}))
	default:
		fmt.Fprintf(os.Stderr, "dolt-fixture: unsupported subcommand %q\n", sub)
		os.Exit(1)
	}
}
GOEOF
		local tmp_bin="${cached}.tmp.$$"
		(
			cd "$repository_root"
			go build -mod=readonly -tags gms_pure_go -o "$tmp_bin" "$shim_src"
		) || {
			rm -f -- "$tmp_bin"
			return 1
		}
		mv -f -- "$tmp_bin" "$cached"
	fi
	printf '%s\n' "$cached"
}

wait_for_http_health() {
	local port="$1" pid="$2" err_log="$3" label="$4"
	local i
	for ((i = 0; i < 150; i++)); do
		if ! kill -0 "$pid" 2>/dev/null; then
			printf '=== %s stderr ===\n' "$label" >&2
			cat "$err_log" >&2 || true
			fail "$label exited before becoming healthy on 127.0.0.1:$port"
		fi
		if python3 - "$port" <<'PY' 2>/dev/null
import http.client, sys
conn = http.client.HTTPConnection("127.0.0.1", int(sys.argv[1]), timeout=1)
try:
    conn.request("GET", "/healthz")
    resp = conn.getresponse()
    sys.exit(0 if resp.status == 200 else 1)
finally:
    conn.close()
PY
		then
			return 0
		fi
		sleep 0.1
	done
	printf '=== %s stderr ===\n' "$label" >&2
	cat "$err_log" >&2 || true
	fail "$label did not become healthy on 127.0.0.1:$port within 15s"
}

stop_serve_and_assert_clean_exit() {
	local pid="$1" err_log="$2" label="$3"
	kill -TERM "$pid" 2>/dev/null || fail "$label (PID $pid) was not running before SIGTERM"
	local rc=0
	wait "$pid" || rc=$?
	if [[ "$rc" != "0" ]]; then
		printf '=== %s stderr ===\n' "$label" >&2
		cat "$err_log" >&2 || true
		fail "$label exited with $rc after SIGTERM (want 0)"
	fi
}

# 6. `dolt set` metadata round-trip (JSON integer preservation + unknown key preservation) and corrupt metadata guard (`P0-1`).
set_left="$fixture_root/set-left"
set_right="$fixture_root/set-right"
cp -a "$seed_dir" "$set_left"
cp -a "$seed_dir" "$set_right"
set_port="$(pick_free_port)"
python3 - "$set_left/.beads/metadata.json" "$set_right/.beads/metadata.json" <<'PY'
import json, sys
for path in sys.argv[1:]:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
    data["dolt_mode"] = "server"
    data["dolt_server_host"] = "127.0.0.1"
    data["dolt_server_port"] = 3307
    data["stale_closed_issues_days"] = 30
    data["dolt_remotesapi_port"] = 8081
    data["deletions_retention_days"] = 7
    data["custom_extra"] = "keep-me"
    with open(path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
PY

compare_exact "dolt-set-port-roundtrip" "$set_left" "$set_right" dolt set port "$set_port"

python3 - "$set_left/.beads/metadata.json" "$set_right/.beads/metadata.json" "$set_port" <<'PY'
import json, sys
left_path, right_path, want_port = sys.argv[1], sys.argv[2], int(sys.argv[3])
for label, path in [("upstream", left_path), ("bdhx", right_path)]:
    with open(path, "r", encoding="utf-8") as f:
        data = json.load(f)
    for k, want in [
        ("dolt_server_port", want_port),
        ("stale_closed_issues_days", 30),
        ("dolt_remotesapi_port", 8081),
        ("deletions_retention_days", 7),
    ]:
        val = data.get(k)
        if type(val) is not int or val != want:
            raise SystemExit(f"{label} metadata.json[{k!r}] = {val!r} (type {type(val).__name__}), want int {want}")
with open(right_path, "r", encoding="utf-8") as f:
    rdata = json.load(f)
if rdata.get("custom_extra") != "keep-me":
    raise SystemExit(f"bdhx metadata.json dropped unknown key custom_extra: {rdata!r}")
PY

# Verify subsequent metadata-reading commands parse cleanly on both upstream and bdhx after `dolt set`.
for pair in "upstream:$upstream_bin:$set_left" "bdhx:$bdhx_bin:$set_right"; do
	IFS=":" read -r label bin dir <<<"$pair"
	run_capture "$dir" "$fixture_root/postset-where-$label.out" "$fixture_root/postset-where-$label.err" "$fixture_root/postset-where-$label.rc" "$bin" where
	[[ "$(cat "$fixture_root/postset-where-$label.rc")" == "0" ]] || fail "$label where failed after dolt set: $(cat "$fixture_root/postset-where-$label.err")"
	run_capture "$dir" "$fixture_root/postset-dolt-show-$label.out" "$fixture_root/postset-dolt-show-$label.err" "$fixture_root/postset-dolt-show-$label.rc" "$bin" dolt show --json
	[[ "$(cat "$fixture_root/postset-dolt-show-$label.rc")" == "0" ]] || fail "$label dolt show --json failed after dolt set: $(cat "$fixture_root/postset-dolt-show-$label.err")"
done
diff -u "$fixture_root/postset-dolt-show-upstream.out" "$fixture_root/postset-dolt-show-bdhx.out" || fail "post-set dolt show --json stdout mismatch"

# Corrupt metadata.json guard: must exit non-zero and must NOT wipe or overwrite the corrupt file.
corrupt_ws="$fixture_root/corrupt-meta"
cp -a "$seed_dir" "$corrupt_ws"
printf '{broken' >"$corrupt_ws/.beads/metadata.json"
run_capture "$corrupt_ws" "$fixture_root/corrupt-set.out" "$fixture_root/corrupt-set.err" "$fixture_root/corrupt-set.rc" "$bdhx_bin" dolt set port 3308
if [[ "$(cat "$fixture_root/corrupt-set.rc")" == "0" ]]; then
	fail "bdhx dolt set port unexpectedly succeeded on corrupt metadata.json"
fi
if [[ "$(cat "$corrupt_ws/.beads/metadata.json")" != "{broken" ]]; then
	fail "bdhx dolt set corrupted/overwrote invalid metadata.json: got $(cat "$corrupt_ws/.beads/metadata.json")"
fi

# 7. Resolve/build pinned `dolt` CLI in isolated DOLT_ROOT_PATH and exercise live Dolt server lifecycle + ServerWriteSession (`P1-1`, `P1-3`).
dolt_bin="$(resolve_dolt_bin)" || fail "could not resolve or build pinned dolt CLI binary"
mkdir -p "$fixture_root/bin" "$fixture_root/dolt-root"
ln -sf "$dolt_bin" "$fixture_root/bin/dolt"
export PATH="$fixture_root/bin:$PATH"
export DOLT_ROOT_PATH="$fixture_root/dolt-root"
"$fixture_root/bin/dolt" config --global --add user.name "Fixture User" >/dev/null
"$fixture_root/bin/dolt" config --global --add user.email "fixture@example.invalid" >/dev/null

live_ws="$fixture_root/live-server-ws"
cp -a "$seed_dir" "$live_ws"
mkdir -p "$live_ws/.beads/dolt"
cp -a "$live_ws/.beads/embeddeddolt/." "$live_ws/.beads/dolt/"
rm -rf -- "$live_ws/.beads/embeddeddolt"
live_port="$(pick_free_port)"
live_meta_info="$(python3 - "$live_ws/.beads/metadata.json" "$live_port" <<'PY'
import json, sys
path, port = sys.argv[1], int(sys.argv[2])
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
data["dolt_mode"] = "server"
data["dolt_server_host"] = "127.0.0.1"
data["dolt_server_port"] = port
with open(path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)
    f.write("\n")
print(data.get("dolt_database", "beads"))
print(data.get("project_id", ""))
PY
)"
live_db="$(printf '%s\n' "$live_meta_info" | sed -n '1p')"
live_project_id="$(printf '%s\n' "$live_meta_info" | sed -n '2p')"
[[ -n "$live_db" ]] || fail "missing dolt_database in live workspace metadata.json"
[[ -n "$live_project_id" ]] || fail "missing project_id in live workspace metadata.json"
live_workspaces+=("$live_ws")

# Start managed Dolt SQL server via `bdhx dolt start`.
run_capture "$live_ws" "$fixture_root/live-start.out" "$fixture_root/live-start.err" "$fixture_root/live-start.rc" "$bdhx_bin" dolt start
if [[ "$(cat "$fixture_root/live-start.rc")" != "0" ]]; then
	cat "$fixture_root/live-start.err" >&2
	fail "bdhx dolt start failed"
fi
[[ -f "$live_ws/.beads/dolt-server.pid" ]] || fail "bdhx dolt start did not create dolt-server.pid"
live_dolt_pid="$(tr -d '[:space:]' <"$live_ws/.beads/dolt-server.pid")"
[[ "$live_dolt_pid" =~ ^[0-9]+$ ]] && kill -0 "$live_dolt_pid" 2>/dev/null || fail "dolt-server.pid ($live_dolt_pid) is not alive"

# Compare live `dolt test --json` parity between `bd-upstream` and `bdhx`.
compare_exact "live-dolt-test-json" "$live_ws" "$live_ws" dolt test --json
python3 - "$fixture_root/live-dolt-test-json.right.out" "$live_port" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
want_port = int(sys.argv[2])
if data.get("connection_ok") is not True or data.get("host") != "127.0.0.1" or data.get("port") != want_port:
    raise SystemExit(f"unexpected dolt test --json payload: {data!r}")
PY

# Seed 6 live server issues via upstream `bd create` and verify live `bdhx` server-mode reads (`list`, `show`).
created_ids=()
for i in 1 2 3 4 5 6; do
	run_capture "$live_ws" "$fixture_root/live-create-$i.out" "$fixture_root/live-create-$i.err" "$fixture_root/live-create-$i.rc" \
		"$upstream_bin" create "Live server issue $i" --json
	if [[ "$(cat "$fixture_root/live-create-$i.rc")" != "0" ]]; then
		cat "$fixture_root/live-create-$i.err" >&2
		fail "live seed create #$i failed"
	fi
	cid="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$fixture_root/live-create-$i.out")"
	[[ -n "$cid" ]] || fail "live seed create #$i returned empty id"
	created_ids+=("$cid")
done
first_issue_id="${created_ids[0]}"

run_capture "$live_ws" "$fixture_root/live-list.out" "$fixture_root/live-list.err" "$fixture_root/live-list.rc" "$bdhx_bin" list --json
[[ "$(cat "$fixture_root/live-list.rc")" == "0" ]] || fail "live bdhx list --json failed: $(cat "$fixture_root/live-list.err")"
python3 - "$fixture_root/live-list.out" "${created_ids[@]}" <<'PY'
import json, sys
items = json.load(open(sys.argv[1], "r", encoding="utf-8"))
got = sorted(x["id"] for x in items)
want = sorted(sys.argv[2:])
if got != want:
    raise SystemExit(f"live list --json IDs mismatch: got={got} want={want}")
PY

run_capture "$live_ws" "$fixture_root/live-show.out" "$fixture_root/live-show.err" "$fixture_root/live-show.rc" "$bdhx_bin" show "$first_issue_id" --json
[[ "$(cat "$fixture_root/live-show.rc")" == "0" ]] || fail "live bdhx show failed: $(cat "$fixture_root/live-show.err")"
python3 - "$fixture_root/live-show.out" "$first_issue_id" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
row = data[0] if isinstance(data, list) else data
if row.get("id") != sys.argv[2] or row.get("title") != "Live server issue 1":
    raise SystemExit(f"unexpected live show payload: {data!r}")
PY

# Stop server cleanly, pin all 6 issues to identical same-second `created_at` offline, and restart cleanly.
run_capture "$live_ws" "$fixture_root/live-stop-mid.out" "$fixture_root/live-stop-mid.err" "$fixture_root/live-stop-mid.rc" "$bdhx_bin" dolt stop
[[ "$(cat "$fixture_root/live-stop-mid.rc")" == "0" ]] || fail "bdhx dolt stop failed: $(cat "$fixture_root/live-stop-mid.err")"
[[ ! -f "$live_ws/.beads/dolt-server.pid" ]] || fail "dolt-server.pid remained after bdhx dolt stop"

(
	cd "$live_ws/.beads/dolt/$live_db"
	dolt sql -q "UPDATE issues SET created_at = '2026-04-01 12:00:00'; CALL DOLT_COMMIT('-Am', 'pin same-second created_at for cursor pagination');" >/dev/null
)

run_capture "$live_ws" "$fixture_root/live-restart.out" "$fixture_root/live-restart.err" "$fixture_root/live-restart.rc" "$bdhx_bin" dolt start
[[ "$(cat "$fixture_root/live-restart.rc")" == "0" ]] || fail "bdhx dolt start (restart) failed: $(cat "$fixture_root/live-restart.err")"

# 8. Live `bdhx serve` HTTP integration across ALL 6 Slice 1 routes (`P1-1`, `P1-2`, `P1-4`).
serve_tokens="$fixture_root/live-tokens.txt"
printf 'token-alpha\n' >"$serve_tokens"
serve_loop_port="$(pick_free_port)"
(
	cd "$live_ws"
	exec "$bdhx_bin" serve --addr "127.0.0.1:$serve_loop_port" --auth-token-file "$serve_tokens"
) >"$fixture_root/serve-loop.out" 2>"$fixture_root/serve-loop.err" &
serve_loop_pid=$!
bg_pids+=("$serve_loop_pid")
wait_for_http_health "$serve_loop_port" "$serve_loop_pid" "$fixture_root/serve-loop.err" "bdhx serve (loopback)"

python3 - "$serve_loop_port" "$serve_tokens" "$live_project_id" "$first_issue_id" "${created_ids[@]}" <<'PY'
import http.client
import json
import os
import sys
import time
import urllib.parse

port = int(sys.argv[1])
token_path = sys.argv[2]
project_id = sys.argv[3]
target_id = sys.argv[4]
all_ids = sorted(sys.argv[5:])

def req(method, path, headers=None, body=None, raw_host=None):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
    try:
        conn.putrequest(method, path, skip_host=(raw_host is not None))
        if raw_host is not None:
            conn.putheader("Host", raw_host)
        if headers:
            for k, v in headers.items():
                conn.putheader(k, v)
        payload = None
        if body is not None:
            payload = body.encode("utf-8") if isinstance(body, str) else body
            conn.putheader("Content-Length", str(len(payload)))
        conn.endheaders()
        if payload is not None:
            conn.send(payload)
        resp = conn.getresponse()
        raw = resp.read().decode("utf-8")
        hdrs = {k.lower(): v for k, v in resp.getheaders()}
        return resp.status, hdrs, json.loads(raw)
    finally:
        conn.close()

# 1. GET /healthz + Host allowlist rejection + empty query key rejection.
st, _, body = req("GET", "/healthz")
assert st == 200 and body == {"status": "ok"}, f"/healthz: {st} {body}"

st, _, body = req("GET", "/healthz", raw_host="evil.example")
assert st == 400 and body.get("code") == "invalid_argument" and body.get("param") == "Host" and body.get("reason") == "invalid_value", f"evil host: {st} {body}"
assert body.get("detail") == "Host header is not one this server answers to", f"evil host detail: {body}"

st, _, body = req("GET", "/healthz?=1")
assert st == 400 and "param" in body and body["param"] == "" and body.get("reason") == "unknown_parameter", f"/healthz?=1: {st} {body}"
assert body.get("detail") == "this operation takes no query parameters", f"/healthz?=1 detail: {body}"

# 2. Bearer auth enforcement + token file rotation.
st, hdrs, body = req("GET", "/v0/beads/context")
assert st == 401 and body.get("code") == "unauthenticated" and hdrs.get("www-authenticate") == "Bearer", f"unauth context: {st} {hdrs} {body}"

st, _, body = req("GET", "/v0/beads/context", headers={"Authorization": "Bearer wrong-token"})
assert st == 401 and body.get("code") == "unauthenticated", f"wrong token: {st} {body}"

auth_alpha = {"Authorization": "Bearer token-alpha"}
st, _, body = req("GET", "/v0/beads/context", headers=auth_alpha)
assert st == 200 and body.get("api_version") == "v0" and body.get("schema_version") == 1, f"context alpha: {st} {body}"
assert body.get("project_id") == project_id, f"context project_id: {body}"
assert body.get("capabilities") == ["issues.claim", "issues.get", "issues.list", "project.enforce", "ready.list"], f"capabilities: {body}"

# Rotate token file after >1s so TokenFileVerifier reloads atomically.
time.sleep(1.2)
tmp_tok = token_path + ".tmp"
with open(tmp_tok, "w", encoding="utf-8") as f:
    f.write("token-beta-rotated\n")
os.replace(tmp_tok, token_path)

auth_beta = {"Authorization": "Bearer token-beta-rotated"}
st, _, body = req("GET", "/v0/beads/context", headers=auth_beta)
assert st == 200 and body.get("project_id") == project_id, f"context rotated beta: {st} {body}"

st, _, body = req("GET", "/v0/beads/context", headers=auth_alpha)
assert st == 401 and body.get("code") == "unauthenticated", f"stale alpha after rotation: {st} {body}"

# 3. Bd-Project-Id enforcement.
st, _, body = req("GET", "/v0/beads/ready", headers={**auth_beta, "Bd-Project-Id": "wrong-project-id"})
assert st == 400 and body.get("code") == "invalid_argument" and body.get("param") == "Bd-Project-Id", f"wrong project id: {st} {body}"
assert body.get("reason") == "project_mismatch" and body.get("server_project_id") == project_id, f"project_mismatch body: {body}"

st, _, body = req("GET", "/v0/beads/ready", headers={**auth_beta, "Bd-Project-Id": project_id})
assert st == 200 and len(body.get("items", [])) == len(all_ids), f"matching project id ready: {st} {body}"

# 4. GET /v0/beads/ready on loopback (limit=0 unlimited + limit=2).
st, _, body = req("GET", "/v0/beads/ready?limit=0", headers=auth_beta)
assert st == 200 and len(body["items"]) == len(all_ids) and body["has_more"] is False, f"ready limit=0: {st} {body}"

st, _, body = req("GET", "/v0/beads/ready?limit=2", headers=auth_beta)
assert st == 200 and len(body["items"]) == 2 and body["has_more"] is True, f"ready limit=2: {st} {body}"

# 5. GET /v0/beads/issues?limit=2 same-second cursor pagination across all 6 issues (`P1-2`).
seen_ids = []
cursor = None
page1_cursor = None
pages = 0
while True:
    pages += 1
    assert pages <= 10, f"cursor pagination failed to terminate after {pages} pages"
    path = "/v0/beads/issues?limit=2" if cursor is None else "/v0/beads/issues?limit=2&cursor=" + urllib.parse.quote(cursor, safe="")
    st, _, body = req("GET", path, headers=auth_beta)
    assert st == 200, f"page {pages}: {st} {body}"
    has_more = body["has_more"]
    next_cursor = body.get("next_cursor")
    # Strict biconditional: has_more <==> (next_cursor present and non-empty).
    assert has_more == (isinstance(next_cursor, str) and next_cursor != ""), f"biconditional broken on page {pages}: {body}"
    if pages == 1:
        page1_cursor = next_cursor
    for item in body["items"]:
        seen_ids.append(item["id"])
    if not has_more:
        break
    cursor = next_cursor

assert pages == 3, f"expected 3 pages of 2 across 6 same-second issues, got {pages}"
assert len(seen_ids) == len(all_ids) and len(set(seen_ids)) == len(all_ids), f"duplicate or missing IDs: {seen_ids} vs {all_ids}"
assert seen_ids == all_ids, f"expected exact id ASC tie-breaking within same second: got={seen_ids} want={all_ids}"

# Loopback limit=0 (with and without cursor) must return all remaining items with has_more=false and no next_cursor.
st, _, body = req("GET", "/v0/beads/issues?limit=0", headers=auth_beta)
assert st == 200 and [x["id"] for x in body["items"]] == all_ids and body["has_more"] is False and "next_cursor" not in body, f"issues limit=0: {st} {body}"

st, _, body = req("GET", "/v0/beads/issues?limit=0&cursor=" + urllib.parse.quote(page1_cursor, safe=""), headers=auth_beta)
assert st == 200 and [x["id"] for x in body["items"]] == all_ids[2:] and body["has_more"] is False and "next_cursor" not in body, f"issues limit=0+cursor: {st} {body}"

# 6. GET /v0/beads/issues/{id}.
st, _, body = req("GET", f"/v0/beads/issues/{target_id}", headers=auth_beta)
assert st == 200 and body.get("id") == target_id and body.get("title") == "Live server issue 1", f"get issue: {st} {body}"

st, _, body = req("GET", "/v0/beads/issues/sv-missing-9999", headers=auth_beta)
assert st == 404 and body.get("code") == "not_found" and body.get("detail") == "no issue or wisp with that id", f"get missing: {st} {body}"

st, _, body = req("GET", f"/v0/beads/issues/{target_id}?bogus=1", headers=auth_beta)
assert st == 400 and body.get("param") == "bogus" and body.get("reason") == "unknown_parameter", f"get unknown param: {st} {body}"
assert body.get("detail") == "this server does not know that parameter for this operation", f"get unknown detail: {body}"

# 7. POST /v0/beads/issues/{id}:claim.
st, _, body = req("POST", f"/v0/beads/issues/{target_id}:claim", headers={**auth_beta, "Content-Type": "text/plain"}, body='{"actor":"worker-alpha"}')
assert st == 400 and body.get("param") == "Content-Type" and body.get("reason") == "invalid_value", f"wrong content-type: {st} {body}"

st, _, body = req("POST", f"/v0/beads/issues/{target_id}:claim", headers={**auth_beta, "Content-Type": "application/json"}, body='{"actor":"worker-alpha","extra":1}')
assert st == 400 and body.get("param") == "extra" and body.get("reason") == "unknown_parameter", f"extra claim field: {st} {body}"

st, _, body = req("POST", f"/v0/beads/issues/{target_id}:claim", headers={**auth_beta, "Content-Type": "application/json"}, body='{"actor":"worker-alpha"}')
assert st == 200 and body.get("already_claimed") is False and body["issue"]["assignee"] == "worker-alpha", f"first claim: {st} {body}"

st, _, body = req("POST", f"/v0/beads/issues/{target_id}:claim", headers={**auth_beta, "Content-Type": "application/json"}, body='{"actor":"worker-alpha"}')
assert st == 200 and body.get("already_claimed") is True and body["issue"]["assignee"] == "worker-alpha", f"idempotent reclaim: {st} {body}"

st, _, body = req("POST", f"/v0/beads/issues/{target_id}:claim", headers={**auth_beta, "Content-Type": "application/json"}, body='{"actor":"worker-beta"}')
assert st == 409 and body.get("code") == "already_claimed" and body.get("assignee") == "worker-alpha" and body.get("detail") == "issue is claimed by another actor", f"conflicting claim: {st} {body}"
PY

stop_serve_and_assert_clean_exit "$serve_loop_pid" "$fixture_root/serve-loop.err" "bdhx serve (loopback)"

# Verify the live `POST /v0/beads/issues/{id}:claim` mutation via `ServerWriteSession` persisted in Dolt.
run_capture "$live_ws" "$fixture_root/live-show-claimed.out" "$fixture_root/live-show-claimed.err" "$fixture_root/live-show-claimed.rc" "$bdhx_bin" show "$first_issue_id" --json
[[ "$(cat "$fixture_root/live-show-claimed.rc")" == "0" ]] || fail "live bdhx show after :claim failed: $(cat "$fixture_root/live-show-claimed.err")"
python3 - "$fixture_root/live-show-claimed.out" "$first_issue_id" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
row = data[0] if isinstance(data, list) else data
if row.get("id") != sys.argv[2] or row.get("assignee") != "worker-alpha" or row.get("status") != "in_progress":
    raise SystemExit(f"expected persisted ServerWriteSession claim (worker-alpha / in_progress), got: {data!r}")
PY

# 9. Non-loopback bind posture + query validation order + RFC 9457 detail parity (`P1-4`, differential against `bd-upstream serve`).
run_nonloopback_parity_checks() {
	local label="$1" bin="$2" port="$3"
	local out_log="$fixture_root/serve-nl-$label.out"
	local err_log="$fixture_root/serve-nl-$label.err"
	(
		cd "$live_ws"
		exec "$bin" serve --allow-non-loopback --addr "127.0.0.1:$port" --auth-token-file "$serve_tokens"
	) >"$out_log" 2>"$err_log" &
	local spid=$!
	bg_pids+=("$spid")
	wait_for_http_health "$port" "$spid" "$err_log" "$label serve (non-loopback)"

	python3 - "$label" "$port" "$live_project_id" "${created_ids[@]}" <<'PY'
import http.client
import json
import sys
import urllib.parse

label = sys.argv[1]
port = int(sys.argv[2])
project_id = sys.argv[3]
all_ids = sorted(sys.argv[4:])
auth = {"Authorization": "Bearer token-beta-rotated"}

def get_json(path, extra_headers=None, raw_host=None):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=15)
    try:
        conn.putrequest("GET", path, skip_host=(raw_host is not None))
        if raw_host is not None:
            conn.putheader("Host", raw_host)
        hdrs = dict(auth)
        if extra_headers:
            hdrs.update(extra_headers)
        for k, v in hdrs.items():
            conn.putheader(k, v)
        conn.endheaders()
        resp = conn.getresponse()
        return resp.status, json.loads(resp.read().decode("utf-8"))
    finally:
        conn.close()

# Non-loopback refuses limit=0 on both ready and issues, and ALLOWS explicit limit > 1000.
for ep in ["/v0/beads/ready?limit=0", "/v0/beads/issues?limit=0"]:
    st, body = get_json(ep)
    assert st == 400 and body.get("param") == "limit" and body.get("reason") == "invalid_value", f"{label} {ep}: {st} {body}"
    assert body.get("detail") == "unlimited reads are loopback-only; pass an explicit limit", f"{label} {ep} detail: {body}"

for ep in ["/v0/beads/ready?limit=1500", "/v0/beads/issues?limit=1500"]:
    st, body = get_json(ep)
    assert st == 200 and isinstance(body.get("items"), list), f"{label} {ep}: {st} {body}"

# Malformed known parameter MUST report invalid_value BEFORE unknown_parameter (`query.go:223-227`).
st, body = get_json("/v0/beads/ready?limit=-1&bogus=1")
assert st == 400 and body.get("param") == "limit" and body.get("reason") == "invalid_value", f"{label} order: {st} {body}"
assert body.get("detail") == "limit must be zero or greater; 0 means unlimited", f"{label} order detail: {body}"

# Empty query key `?=1` MUST preserve `"param": ""` (`query.go:245-251`).
st, body = get_json("/v0/beads/ready?=1")
assert st == 400 and "param" in body and body["param"] == "" and body.get("reason") == "unknown_parameter", f"{label} ?=1: {st} {body}"
assert body.get("detail") == "this server does not know that parameter for this operation", f"{label} ?=1 detail: {body}"

# Exact RFC 9457 detail parity with internal/httpapi/query.go and problem.go.
st, body = get_json("/v0/beads/ready?sort=newest")
assert st == 400 and body.get("param") == "sort" and body.get("reason") == "invalid_value", f"{label} sort: {st} {body}"
assert body.get("detail") == '"newest" is not one of hybrid, priority, oldest', f"{label} sort detail: {body}"

st, body = get_json("/v0/beads/issues?metadata_field=badentry")
assert st == 400 and body.get("param") == "metadata_field" and body.get("reason") == "invalid_value", f"{label} meta: {st} {body}"
assert body.get("detail") == '"badentry" is not key=value', f"{label} meta detail: {body}"

st, body = get_json("/v0/beads/issues?created_before=not-a-time")
assert st == 400 and body.get("param") == "created_before" and body.get("reason") == "invalid_value", f"{label} ts: {st} {body}"
assert body.get("detail") == '"not-a-time" is not an RFC 3339 timestamp', f"{label} ts detail: {body}"

st, body = get_json("/v0/beads/issues?cursor=not-a-cursor")
assert st == 400 and body.get("code") == "invalid_cursor", f"{label} cursor: {st} {body}"
assert body.get("detail") == "cursor is not valid for this server; restart paging without it", f"{label} cursor detail: {body}"

# Same-second cursor pagination parity across non-loopback server.
seen = []
cur = None
while True:
    path = "/v0/beads/issues?limit=2" if cur is None else "/v0/beads/issues?limit=2&cursor=" + urllib.parse.quote(cur, safe="")
    st, body = get_json(path)
    assert st == 200, f"{label} page: {st} {body}"
    hm = body["has_more"]
    nc = body.get("next_cursor")
    assert hm == (isinstance(nc, str) and nc != ""), f"{label} biconditional: {body}"
    seen.extend(x["id"] for x in body["items"])
    if not hm:
        break
    cur = nc
assert seen == all_ids, f"{label} pagination ids: got={seen} want={all_ids}"
PY

	stop_serve_and_assert_clean_exit "$spid" "$err_log" "$label serve (non-loopback)"
}

up_nl_port="$(pick_free_port)"
hx_nl_port="$(pick_free_port)"
run_nonloopback_parity_checks "upstream" "$upstream_bin" "$up_nl_port"
run_nonloopback_parity_checks "bdhx" "$bdhx_bin" "$hx_nl_port"
grep -q "NO TLS" "$fixture_root/serve-nl-bdhx.err" || fail "bdhx non-loopback serve missing NO TLS posture warning"

# 10. `bdhx dolt killall` (canonical server preserved, 0 orphans) and final `bdhx dolt stop`.
run_capture "$live_ws" "$fixture_root/live-killall.out" "$fixture_root/live-killall.err" "$fixture_root/live-killall.rc" "$bdhx_bin" dolt killall
[[ "$(cat "$fixture_root/live-killall.rc")" == "0" ]] || fail "bdhx dolt killall failed: $(cat "$fixture_root/live-killall.err")"
grep -q "No orphan dolt servers found." "$fixture_root/live-killall.out" || fail "unexpected killall output: $(cat "$fixture_root/live-killall.out")"

run_capture "$live_ws" "$fixture_root/live-stop-final.out" "$fixture_root/live-stop-final.err" "$fixture_root/live-stop-final.rc" "$bdhx_bin" dolt stop
[[ "$(cat "$fixture_root/live-stop-final.rc")" == "0" ]] || fail "final bdhx dolt stop failed: $(cat "$fixture_root/live-stop-final.err")"
[[ ! -f "$live_ws/.beads/dolt-server.pid" ]] || fail "dolt-server.pid remained after final bdhx dolt stop"

run_capture "$live_ws" "$fixture_root/live-test-after-stop.out" "$fixture_root/live-test-after-stop.err" "$fixture_root/live-test-after-stop.rc" "$bdhx_bin" dolt test --json
[[ "$(cat "$fixture_root/live-test-after-stop.rc")" == "1" ]] || fail "bdhx dolt test --json after stop should exit 1"
python3 - "$fixture_root/live-test-after-stop.out" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
if data.get("connection_ok") is not False:
    raise SystemExit(f"expected connection_ok=false after stop, got {data!r}")
PY

printf 'BeadsHX serve & dolt-server differential parity: PASS\n'
