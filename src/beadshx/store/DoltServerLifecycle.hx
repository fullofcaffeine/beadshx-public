package beadshx.store;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.ServerOpenRules.DEFAULT_DATABASE;
import beadshx.store.ServerOpenRules.DEFAULT_SERVER_HOST;
import beadshx.store.ServerOpenRules.DEFAULT_SERVER_PORT;
import beadshx.store.ServerOpenRules.DEFAULT_SHARED_SERVER_PORT;
import beadshx.store.ServerOpenRules.isExternalServerHost;
import beadshx.store.ServerOpenRules.parseStrictDecimalInt;
import haxe.Json;
#if (go || go_output)
import beadshx.cli.InitRunner;
import beadshx.config.ConfigDrift.isFalsyBool;
import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FileMode;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.File;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.syscall.SyscallPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.uow.ServerWriteSession;
import beadshx.workspace.GateLocks.GateLock;
import beadshx.workspace.GateLocks.GateLockAccess;
#end

/** Snapshot of a locally managed `dolt sql-server` process (`doltserver.State`). */
typedef DoltServerState = {
	final running:Bool;
	final pid:Int;
	final port:Int;
	final dataDir:String;
	final logPath:String;
	final sharedServer:Bool;
	final debugMode:Bool;
	final profileDir:String;
}

/** Pure validation verdict for `bd dolt set <key> <value>`. */
enum DoltSetValidation {
	/** Key and value are valid; `yamlOnly` means write only `config.yaml` (`shared-server`). */
	DoltSetValid(yamlKey:String, normalizedValue:String, yamlOnly:Bool, noteStderr:Null<String>);

	/** Standard `HandleError` refusal. */
	DoltSetInvalid(message:String);

	/** Pre-formatted multi-line stderr refusal followed by `SilentExit` (unknown key, GH#2438). */
	DoltSetSilentStderr(stderrText:String);
}

/** Result of applying `bd dolt set <key> <value> [--update-config]`. */
typedef DoltSetApplyResult = {
	final key:String;
	final value:String;
	final location:String;
	final yamlKey:String;
	final yamlUpdated:Bool;
	final yamlWarning:Null<String>;
	final noteStderr:Null<String>;
}

/** Outcome of `DoltServerLifecycle.applySetConfig`. */
enum DoltSetApplyOutcome {
	DoltSetApplied(result:DoltSetApplyResult);
	DoltSetFailed(message:String);
	DoltSetFailedSilent(stderrText:String);
}

/**
	Pure rules and Go-native lifecycle controller for `bd dolt start`,
	`bd dolt stop [--force]`, `bd dolt test`, `bd dolt set <k> <v>`, and
	`bd dolt killall` (`internal/doltserver/doltserver.go`,
	`doltserver_unix.go`, `cmd/bd/dolt.go`).

	Why: pure validation, key/port/audit formatting, process-table parsing, and
	orphan PID selection run directly under `--interp` while Go-native builds
	manage the real lockfile, detached `dolt sql-server` process, MySQL
	greeting readiness poll, working-set flush, and `SIGTERM`/`SIGKILL` stop.
**/
final class DoltServerLifecycle {
	/** File name for the managed server PID file inside `.beads/`. */
	public static inline final PID_FILE_NAME = "dolt-server.pid";

	/** File name for the managed server port file inside `.beads/`. */
	public static inline final PORT_FILE_NAME = "dolt-server.port";

	/** File name for the exclusive server-start flock inside `.beads/`. */
	public static inline final LOCK_FILE_NAME = "dolt-server.lock";

	/** File name for the managed server stdout/stderr log inside `.beads/`. */
	public static inline final LOG_FILE_NAME = "dolt-server.log";

	/** File name for the `bd dolt set` audit trail inside `.beads/`. */
	public static inline final CONFIG_AUDIT_LOG_NAME = "dolt-config.log";

	/** Default TCP dial timeout for `bd dolt test` (`cmd/bd/dolt.go:2248`). */
	public static inline final DEFAULT_TEST_TIMEOUT_MS = 3000;

	/** Default readiness wait timeout after spawning `dolt sql-server`. */
	public static inline final DEFAULT_READY_TIMEOUT_SECONDS = 30;

	/** Sentinel message returned when `bd dolt stop` finds no running server. */
	public static inline final ERR_SERVER_NOT_RUNNING = "dolt server is not running";

	/** Valid keys advertised by `bd dolt set` error messages (`cmd/bd/dolt.go:2129`). */
	public static final VALID_SET_KEYS:Array<String> = ["database", "host", "port", "socket", "user", "data-dir", "shared-server"];

	/**
		Refuses `bd dolt start` when a non-proxied workspace points at a remote
		(non-local) server host (`GH#3545`, `cmd/bd/dolt.go:787-789`).

		@param host Configured `dolt_server_host`.
		@param isProxied Whether the workspace uses `proxied-server` mode.
		@return Exact upstream error message, or `null` when starting locally is allowed.
	**/
	public static function validateStartHostOwnership(host:String, isProxied:Bool):Null<String> {
		if (!isProxied && isExternalServerHost(host)) {
			return 'the configured Dolt server host is remote (${host}); \'bd dolt start\' only manages a local server.\n'
				+ "Start the server on that host, or clear dolt_server_host / dolt.host / BEADS_DOLT_SERVER_HOST to run one locally";
		}
		return null;
	}

	/**
		Refuses `bd dolt stop` when a non-proxied workspace points at a remote
		(non-local) server host (`GH#3545`, `cmd/bd/dolt.go:848-850`).

		@param host Configured `dolt_server_host`.
		@param isProxied Whether the workspace uses `proxied-server` mode.
		@return Exact upstream error message, or `null` when stopping locally is allowed.
	**/
	public static function validateStopHostOwnership(host:String, isProxied:Bool):Null<String> {
		if (!isProxied && isExternalServerHost(host)) {
			return 'the configured Dolt server host is remote (${host}); \'bd dolt stop\' only manages a local server.\n'
				+ "Stop the server on that host, or clear dolt_server_host / dolt.host / BEADS_DOLT_SERVER_HOST to manage one locally";
		}
		return null;
	}

	/**
		Validates one `bd dolt set <key> <value>` request against upstream's
		exact key list, port bounds (`1..65535`), `mode` refusal, `data-dir`
		server-mode refusal (`GH#2438`) and absolute-path requirement (`GH#2251`),
		and `shared-server` boolean check (`cmd/bd/dolt.go:2028-2131`).

		@param key Configuration key name.
		@param value Configuration value string.
		@param isServerMode Whether the workspace is currently in server mode.
		@param currentDatabase Currently configured database name (used in GH#2438 text).
		@param isAbs Predicate reporting whether a path is absolute.
		@return Structured validation verdict.
	**/
	public static function validateDoltSetKeyValue(key:String, value:String, isServerMode:Bool, currentDatabase:String, isAbs:String->Bool):DoltSetValidation {
		return switch key {
			case "mode":
				DoltSetInvalid("mode is not yet configurable; embedded mode is coming soon");

			case "database":
				if (value == "") DoltSetInvalid("database name cannot be empty"); else DoltSetValid("dolt.database", value, false, null);

			case "host":
				if (value == "") DoltSetInvalid("host cannot be empty"); else DoltSetValid("dolt.host", value, false, null);

			case "port":
				final parsed = parseStrictDecimalInt(value);
				if (parsed == null || parsed <= 0 || parsed > 65535) DoltSetInvalid("port must be a valid port number (1-65535)"); else
					DoltSetValid("dolt.port", Std.string(parsed), false, null);

			case "socket":
				DoltSetValid("dolt.socket", value, false, null);

			case "user":
				if (value == "") DoltSetInvalid("user cannot be empty"); else DoltSetValid("dolt.user", value, false, null);

			case "data-dir":
				if (value != "" && isServerMode) {
					final dbLabel = currentDatabase != "" ? currentDatabase : DEFAULT_DATABASE;
					DoltSetSilentStderr("Error: setting data-dir in server mode is not supported (GH#2438).\n"
						+ "In server mode, the database is determined by the 'database' config key,\n"
						+ "not the local data directory. Setting data-dir would silently disconnect\n"
						+ 'from the configured database \'${dbLabel}\'.\n'
						+ "\nTo change which database to use:\n"
						+ "  bd dolt set database <name>\n");
				} else if (value == "") {
					DoltSetValid("dolt.data-dir", "", false, null);
				} else if (!isAbs(value)) {
					DoltSetInvalid("data-dir must be an absolute path");
				} else {
					final note = "Note: absolute paths are not saved to metadata.json (it propagates via git).\n"
						+ "For persistence, add to your shell profile:\n"
						+ '  export BEADS_DOLT_DATA_DIR=${value}\n';
					DoltSetValid("dolt.data-dir", value, false, note);
				}

			case "shared-server":
				final lower = value.toLowerCase();
				if (lower != "true" && lower != "false") DoltSetInvalid("shared-server must be 'true' or 'false'"); else DoltSetValid("dolt.shared-server",
					lower, true, null);

			case _:
				DoltSetSilentStderr('Error: unknown key \'${key}\'\n' + 'Valid keys: ${VALID_SET_KEYS.join(", ")}\n');
		};
	}

	/**
		Applies one validated `bd dolt set` mutation to a copy of the decoded
		`metadata.json` field map.

		Note: matches upstream `configfile.Config.Save` (`GH#2251`), where an
		absolute `dolt_data_dir` is NOT persisted into `metadata.json`.

		@param existing Decoded `metadata.json` tag->value map.
		@param key Validated `bd dolt set` key.
		@param value Validated value string.
		@return Updated copy of the field map.
	**/
	public static function applyDoltSetToMetadata(existing:Map<String, String>, key:String, value:String):Map<String, String> {
		final copy = new Map<String, String>();
		for (k => v in existing)
			copy.set(k, v);

		switch key {
			case "database":
				copy.set("dolt_database", value);
			case "host":
				copy.set("dolt_server_host", value);
			case "port":
				copy.set("dolt_server_port", value);
			case "socket":
				if (value == "")
					copy.remove("dolt_server_socket");
				else
					copy.set("dolt_server_socket", value);
			case "user":
				copy.set("dolt_server_user", value);
			case "data-dir":
				if (value == "")
					copy.remove("dolt_data_dir");
			// Absolute data-dir values are intentionally omitted from metadata.json (GH#2251).
			case _:
		}
		return copy;
	}

	/**
		Renders a `metadata.json` field map as deterministic 2-space-indented JSON
		matching upstream `configfile.Config.Save`.

		@param fields Tag->value map for `metadata.json`.
		@return Pretty-printed JSON ending with a newline.
	**/
	public static function renderMetadataJsonFromFields(fields:Map<String, String>):String {
		final keys = [for (k in fields.keys()) k];
		keys.sort((a, b) -> a < b ? -1 : a == b ? 1 : 0);
		final lines = new Array<String>();
		for (k in keys) {
			final raw = fields.get(k);
			if (raw == null || raw == "")
				continue;
			final encoded = if (k == "dolt_server_port" || k == "deletions_retention_days") {
				final parsed = parseStrictDecimalInt(raw);
				parsed != null ? Std.string(parsed) : Json.stringify(raw);
			} else if (k == "dolt_server_tls" || k == "dolt_team_server") {
				raw == "true" ? "true" : "false";
			} else {
				Json.stringify(raw);
			};
			lines.push('  ${Json.stringify(k)}: ${encoded}');
		}
		if (lines.length == 0)
			return "{}\n";
		return '{\n${lines.join(",\n")}\n}\n';
	}

	/**
		Formats one `.beads/dolt-config.log` audit entry matching upstream
		`logDoltConfigChange` (`cmd/bd/dolt.go:2380-2397`).

		@param utcRfc3339 Timestamp in UTC RFC3339 format.
		@param actor Actor identity (`BEADS_ACTOR` / `BD_ACTOR`, defaults to `"unknown"`).
		@param key Changed configuration key.
		@param value New value.
		@param beadsDir Resolved `.beads` directory path.
		@return Single newline-terminated audit log entry.
	**/
	public static function formatDoltConfigAuditEntry(utcRfc3339:String, actor:String, key:String, value:String, beadsDir:String):String {
		final effectiveActor = actor != "" ? actor : "unknown";
		return '${utcRfc3339} actor=${effectiveActor} key=${key} value=${value} beads_dir=${beadsDir}\n';
	}

	/**
		Parses matching, non-defunct `dolt sql-server` PIDs from a Unix
		`ps -axo pid=,state=,command=` snapshot (`doltserver_unix.go:58-89`).

		@param snapshot Raw stdout from `ps -axo pid=,state=,command=`.
		@return PIDs in snapshot order, excluding zombie (`Z`) and dead (`X`) entries.
	**/
	public static function parseDoltProcessPids(snapshot:String):Array<Int> {
		final pids = new Array<Int>();
		for (rawLine in snapshot.split("\n")) {
			final line = goTrimSpace(rawLine);
			if (line == "")
				continue;
			final first = splitPsField(line);
			if (first == null)
				continue;
			final second = splitPsField(first.rest);
			if (second == null)
				continue;

			final pid = parseStrictDecimalInt(first.field);
			if (pid == null || pid <= 0)
				continue;
			final stateChar = second.field.charAt(0);
			if (stateChar == "Z" || stateChar == "X")
				continue;

			final command = second.rest;
			final doltIdx = command.indexOf("dolt");
			if (doltIdx >= 0 && command.substr(doltIdx + 4).indexOf("sql-server") >= 0)
				pids.push(pid);
		}
		return pids;
	}

	/**
		Selects orphan `dolt sql-server` PIDs eligible for cleanup inside a
		project's Dolt data directory (`killStaleServersForDir`,
		`internal/doltserver/doltserver.go:1737-1790`).

		Preserves:
		- everything when `canonicalPid <= 0` (no beads-owned PID file);
		- the caller's own `selfPid`;
		- `canonicalPid` itself;
		- any PID whose CWD is outside the owned Dolt data directory.

		@param allPids All live `dolt sql-server` PIDs on the host.
		@param selfPid Current process PID.
		@param canonicalPid PID recorded in `.beads/dolt-server.pid` (`0` when absent).
		@param inOwnedDir Predicate verifying a PID's working directory matches this project's Dolt dir.
		@return Eligible orphan PIDs in input order.
	**/
	public static function selectOrphanDoltPids(allPids:Array<Int>, selfPid:Int, canonicalPid:Int, inOwnedDir:Int->Bool):Array<Int> {
		final orphans = new Array<Int>();
		if (allPids.length == 0 || canonicalPid <= 0)
			return orphans;
		for (pid in allPids) {
			if (pid == selfPid || pid == canonicalPid)
				continue;
			if (!inOwnedDir(pid))
				continue;
			orphans.push(pid);
		}
		return orphans;
	}

	/**
		Builds the CLI arguments for spawning `dolt sql-server`
		(`buildDoltServerArgs`, `internal/doltserver/doltserver.go:1040-1060`).

		@param host Listen address (e.g. `"127.0.0.1"`).
		@param port Listen TCP port.
		@param debug Whether `BEADS_DOLT_DEBUG=1` debug profiling is enabled.
		@param profDir Output directory for CPU profile when `debug` is true.
		@return Argument vector to pass to `dolt`.
	**/
	public static function buildDoltServerArgs(host:String, port:Int, debug:Bool, profDir:String):Array<String> {
		final args = ["sql-server", "-H", host, "-P", Std.string(port)];
		if (debug) {
			args.push("--loglevel=debug");
			args.push("--prof");
			args.push("cpu");
			if (profDir != "") {
				args.push("--prof-path");
				args.push(profDir);
			}
		}
		return args;
	}

	/**
		Parses a positive decimal PID from a PID file's contents, or `0` if invalid.

		@param raw Raw PID file text.
		@return Parsed positive PID, or `0`.
	**/
	public static function parsePidFileText(raw:String):Int {
		final parsed = parseStrictDecimalInt(goTrimSpace(raw));
		return parsed != null && parsed > 0 ? parsed : 0;
	}

	/**
		Parses a valid TCP port (`1..65535`) from a port file's contents, or `0` if invalid.

		@param raw Raw port file text.
		@return Parsed port in `1..65535`, or `0`.
	**/
	public static function parsePortFileText(raw:String):Int {
		final parsed = parseStrictDecimalInt(goTrimSpace(raw));
		return parsed != null && parsed > 0 && parsed <= 65535 ? parsed : 0;
	}

	/**
		Checks whether `lsof -a -p <pid> -d cwd -Fn` output places the process's
		CWD at `expectedAbsDir` (`isProcessInDir`, `doltserver_unix.go:106-125`).

		@param lsofOutput Raw stdout of `lsof -a -p <pid> -d cwd -Fn`.
		@param expectedAbsDir Normalized absolute Dolt data directory path.
		@return `true` when an `n<path>` entry matches `expectedAbsDir`.
	**/
	public static function lsofOutputMatchesDir(lsofOutput:String, expectedAbsDir:String):Bool {
		final want = stripTrailingSlash(expectedAbsDir);
		for (line in lsofOutput.split("\n")) {
			if (StringTools.startsWith(line, "n")) {
				final cwd = stripTrailingSlash(goTrimSpace(line.substr(1)));
				if (cwd == want)
					return true;
			}
		}
		return false;
	}

	/**
		Priority-ordered port source labels matching `doltserver.PortSourceLabels()`.

		@return Ordered list of port configuration sources.
	**/
	public static function portSourceLabels():Array<String> {
		return [
			"BEADS_DOLT_SERVER_PORT env var (highest)",
			".beads/dolt-server.port file",
			".beads/dolt/config.yaml (listener.port)",
			".beads/config.yaml (dolt.port)",
			".beads/metadata.json (dolt_server_port, deprecated)"
		];
	}

	static function splitPsField(line:String):Null<{final field:String; final rest:String;}> {
		var end = -1;
		for (i in 0...line.length) {
			final c = StringTools.fastCodeAt(line, i);
			if (c == " ".code || c == "\t".code || c == "\r".code || c == "\n".code) {
				end = i;
				break;
			}
		}
		if (end < 0)
			return null;
		final field = line.substr(0, end);
		final rest = goTrimSpace(line.substr(end));
		if (rest == "")
			return null;
		return {field: field, rest: rest};
	}

	static function stripTrailingSlash(path:String):String {
		var out = path;
		while (out.length > 1 && StringTools.endsWith(out, "/"))
			out = out.substr(0, out.length - 1);
		return out;
	}

	#if (go || go_output)
	/**
		Resolves the canonical server directory (`beadsDir` or shared server dir)
		matching `doltserver.ResolveServerDir`.

		@param beadsDir Resolved `.beads` directory.
		@return Directory holding `dolt-server.{pid,port,lock,log}`.
	**/
	public static function resolveServerDir(beadsDir:String):String {
		final cfg = LayeredConfig.forWorkspace(beadsDir);
		if (cfg.sharedServerMode()) {
			final overrideDir = environmentValue("BEADS_SHARED_SERVER_DIR");
			if (overrideDir != "")
				return overrideDir;
			final home = OsPkg.userHomeDir();
			if (home.value2 == null && home.value1 != "")
				return FilepathPkg.join(home.value1, ".beads", "shared-server");
		}
		return beadsDir;
	}

	/**
		Returns `<serverDir>/dolt-server.log` (`doltserver.LogPath`).

		@param serverDir Resolved server directory.
		@return Log file path.
	**/
	public static function logPath(serverDir:String):String {
		return FilepathPkg.join(serverDir, LOG_FILE_NAME);
	}

	/**
		Returns `<serverDir>/dolt-profiles` (`doltserver.DebugProfileDir`).

		@param serverDir Resolved server directory.
		@return Debug profile directory path.
	**/
	public static function debugProfileDir(serverDir:String):String {
		return FilepathPkg.join(serverDir, "dolt-profiles");
	}

	/** Reports whether `BEADS_DOLT_DEBUG=1` is active (`doltserver.IsDebugMode`). */
	public static function isDebugMode():Bool {
		final v = environmentValue("BEADS_DOLT_DEBUG").toLowerCase();
		return v == "1" || v == "true";
	}

	/**
		Checks whether a managed Dolt SQL server recorded under `serverDir` is
		currently alive (`doltserver.IsRunning`).

		@param serverDir Resolved server directory.
		@return Running state snapshot.
	**/
	public static function isRunning(serverDir:String):StoreResult<DoltServerState> {
		final metadata = loadMetadataQuiet(serverDir);
		final dataDir = ConfigProbes.doltDirectory(serverDir, metadata);
		final cfg = LayeredConfig.forWorkspace(serverDir);
		final shared = cfg.sharedServerMode();
		final debug = isDebugMode();
		final profDir = debugProfileDir(serverDir);
		final pidFile = FilepathPkg.join(serverDir, PID_FILE_NAME);
		final read = OsPkg.readFile(pidFile);
		if (read.value2 != null) {
			return Success({
				running: false,
				pid: 0,
				port: resolveConfiguredPort(serverDir, metadata, cfg),
				dataDir: dataDir,
				logPath: logPath(serverDir),
				sharedServer: shared,
				debugMode: debug,
				profileDir: profDir
			});
		}
		final pid = parsePidFileText(BytesPkg.newBuffer(read.value1).stringValue());
		if (pid <= 0 || !isProcessAlive(pid)) {
			return Success({
				running: false,
				pid: 0,
				port: resolveConfiguredPort(serverDir, metadata, cfg),
				dataDir: dataDir,
				logPath: logPath(serverDir),
				sharedServer: shared,
				debugMode: debug,
				profileDir: profDir
			});
		}
		var port = readPortFileNative(serverDir);
		if (port <= 0)
			port = resolveConfiguredPort(serverDir, metadata, cfg);
		return Success({
			running: true,
			pid: pid,
			port: port,
			dataDir: dataDir,
			logPath: logPath(serverDir),
			sharedServer: shared,
			debugMode: debug,
			profileDir: profDir
		});
	}

	/**
		Starts the local managed `dolt sql-server` for `beadsDir`:
		1. Refuses non-local hosts (`GH#3545`).
		2. Acquires exclusive flock on `dolt-server.lock` (waiting on contention).
		3. Double-checks `isRunning`, cleans orphan servers inside the lock.
		4. Locates `dolt` in `PATH`, launches detached `dolt sql-server` logging
		   to `dolt-server.log`, writes `dolt-server.pid` and `dolt-server.port`.
		5. Polls TCP + MySQL handshake greeting via `ServerProbe.probeSqlServer`
		   until ready or timeout.

		@param beadsDir Resolved `.beads` workspace directory.
		@return Started `DoltServerState` or a descriptive error.
	**/
	public static function startServer(beadsDir:String):StoreResult<DoltServerState> {
		final metadata = loadMetadataQuiet(beadsDir);
		final layered = LayeredConfig.forWorkspace(beadsDir);
		final host = ServerOpenRules.resolveServerHost(environmentValue("BEADS_DOLT_SERVER_HOST"), mapField(metadata, "dolt_server_host"),
			layered.getString("dolt.host"));
		final isProxied = mapField(metadata, "dolt_mode").toLowerCase() == "proxied-server";
		final hostRefusal = validateStartHostOwnership(host, isProxied);
		if (hostRefusal != null)
			return Failure(hostRefusal);

		final serverDir = resolveServerDir(beadsDir);
		final mkServerErr = OsPkg.mkdirAll(serverDir, FsPkg.fileMode(0x1c0));
		if (mkServerErr != null)
			return Failure('creating server directory: ${mkServerErr.text()}');

		final lock = switch acquireStartLock(FilepathPkg.join(serverDir, LOCK_FILE_NAME)) {
			case Failure(message): return Failure(message);
			case Success(held): held;
		};

		final outcome = try {
			startServerLocked(serverDir, metadata, layered, host);
		} catch (thrown:Dynamic) {
			if (lock != null)
				lock.release();
			throw thrown;
		};
		if (lock != null)
			lock.release();
		return outcome;
	}

	/**
		Stops the locally managed `dolt sql-server` for `beadsDir`:
		1. Refuses non-local hosts (`GH#3545`).
		2. If not running, removes leftover `pid`/`port` state files and returns
		   `ERR_SERVER_NOT_RUNNING`.
		3. Best-effort flushes uncommitted working-set changes via
		   `ServerWriteSession.flushWorkingSet`.
		4. Sends `SIGTERM`, polls up to 5 seconds, falls back to `SIGKILL`, and
		   removes `pid`/`port` files.

		@param beadsDir Resolved `.beads` directory.
		@param force Whether `--force` was requested.
		@param warnSink Optional stderr warning callback for non-fatal flush errors.
		@return `null` on clean stop, or an error string.
	**/
	public static function stopServer(beadsDir:String, force:Bool, ?warnSink:String->Void):Null<String> {
		final metadata = loadMetadataQuiet(beadsDir);
		final layered = LayeredConfig.forWorkspace(beadsDir);
		final host = ServerOpenRules.resolveServerHost(environmentValue("BEADS_DOLT_SERVER_HOST"), mapField(metadata, "dolt_server_host"),
			layered.getString("dolt.host"));
		final isProxied = mapField(metadata, "dolt_mode").toLowerCase() == "proxied-server";
		final hostRefusal = validateStopHostOwnership(host, isProxied);
		if (hostRefusal != null)
			return hostRefusal;

		final serverDir = resolveServerDir(beadsDir);
		final state = switch isRunning(serverDir) {
			case Failure(message): return message;
			case Success(s): s;
		};
		if (!state.running) {
			cleanupStateFiles(serverDir);
			return ERR_SERVER_NOT_RUNNING;
		}

		// Best-effort flush before stopping so uncommitted writes survive shutdown.
		final user = mapField(metadata, "dolt_server_user") != "" ? mapField(metadata, "dolt_server_user") : "root";
		final password = environmentValue("BEADS_DOLT_PASSWORD");
		final tls = mapField(metadata, "dolt_server_tls") == "true";
		switch ServerWriteSession.flushWorkingSet(host, state.port, user, password, tls) {
			case Success(_):
			case Failure(flushErr):
				if (warnSink != null)
					warnSink('Warning: could not flush working set before stop: $flushErr\n');
		}

		final stopErr = gracefulStopProcess(state.pid, force ? 1.0 : 5.0);
		cleanupStateFiles(serverDir);
		return stopErr;
	}

	/**
		Probes TCP reachability to `host:port` with a 3-second default timeout
		and drains any MySQL greeting before closing cleanly (`cmd/bd/dolt.go:2250`).

		@param host Target Dolt server hostname or IP.
		@param port Target TCP port.
		@param timeoutMs Probe timeout in milliseconds (defaults to `3000`).
		@return `true` when TCP dial succeeds.
	**/
	public static function testConnection(host:String, port:Int, timeoutMs:Int = DEFAULT_TEST_TIMEOUT_MS):Bool {
		final effectiveMs = timeoutMs > 0 ? timeoutMs : DEFAULT_TEST_TIMEOUT_MS;
		final timeout = TimePkg.parseDuration('${effectiveMs}ms').value1;
		final addr = NetPkg.joinHostPort(host, Std.string(port));
		return switch ServerProbe.probeSqlServer("tcp", addr, timeout) {
			case ProbeReachable(_): true;
			case ProbeUnreachable(_): false;
		};
	}

	/**
		Finds and kills orphan `dolt sql-server` processes in `beadsDir`'s Dolt
		data directory that are not tracked by `.beads/dolt-server.pid`
		(`doltserver.KillStaleServers`, `doltserver.go:1799-1816`).

		No-op when `auto-start` is disabled or the server is externally managed.

		@param beadsDir Resolved `.beads` workspace directory.
		@return List of killed orphan PIDs, or an error string.
	**/
	public static function killStaleServers(beadsDir:String):StoreResult<Array<Int>> {
		final layered = LayeredConfig.forWorkspace(beadsDir);
		if (isFalsyBool(environmentValue("BEADS_DOLT_AUTO_START")) || isFalsyBool(layered.getString("dolt.auto-start")))
			return Success([]);

		final metadata = loadMetadataQuiet(beadsDir);
		if (ServerOpen.resolveServerMode(metadata, layered) == ServerModeExternal)
			return Success([]);

		final serverDir = resolveServerDir(beadsDir);
		final pidRead = OsPkg.readFile(FilepathPkg.join(serverDir, PID_FILE_NAME));
		if (pidRead.value2 != null)
			return Success([]);
		final canonicalPid = parsePidFileText(BytesPkg.newBuffer(pidRead.value1).stringValue());
		if (canonicalPid <= 0)
			return Success([]);

		final doltDir = ConfigProbes.doltDirectory(serverDir, metadata);
		final absDoltDirRes = FilepathPkg.abs(doltDir);
		final absDoltDir = absDoltDirRes.value2 == null ? absDoltDirRes.value1 : doltDir;

		final psOut = ExecPkg.command("ps", "-axo", "pid=,state=,command=").output();
		if (psOut.value2 != null)
			return Success([]);
		final allPids = parseDoltProcessPids(BytesPkg.newBuffer(psOut.value1).stringValue());
		final orphans = selectOrphanDoltPids(allPids, OsPkg.getpid(), canonicalPid, pid -> isProcessInDirNative(pid, absDoltDir));

		final killed = new Array<Int>();
		for (pid in orphans) {
			if (killProcessHard(pid))
				killed.push(pid);
		}
		return Success(killed);
	}

	/**
		Appends one audit entry to `<beadsDir>/dolt-config.log` with mode `0600`
		(best-effort, matching `logDoltConfigChange` in `cmd/bd/dolt.go:2380-2397`).

		@param beadsDir Resolved `.beads` directory.
		@param actor Actor name (`BEADS_ACTOR` / `BD_ACTOR`, or `"unknown"`).
		@param key Changed key.
		@param value Changed value.
	**/
	public static function appendConfigAuditLog(beadsDir:String, actor:String, key:String, value:String):Void {
		final effectiveActor = if (actor != "") actor; else {
			final envActor = environmentValue("BEADS_ACTOR");
			envActor != "" ? envActor : environmentValue("BD_ACTOR");
		};
		final ts = TimePkg.now().utc().format("2006-01-02T15:04:05Z07:00");
		final line = formatDoltConfigAuditEntry(ts, effectiveActor, key, value, beadsDir);
		final path = FilepathPkg.join(beadsDir, CONFIG_AUDIT_LOG_NAME);
		final opened = DoltOsOpenFile.openFile(path, DoltOsOpenFile.oAppend | DoltOsOpenFile.oCreate | DoltOsOpenFile.oWronly, FsPkg.fileMode(0x180));
		if (opened.value2 != null || opened.value1 == null)
			return;
		opened.value1.writeString(line);
		opened.value1.close();
	}

	/**
		Validates and applies `bd dolt set <key> <value> [--update-config]`,
		writing `.beads/dolt-config.log`, atomically updating `metadata.json`
		(or `config.yaml` for `shared-server`), and optionally updating
		`config.yaml` when `--update-config` is set.

		@param beadsDir Resolved `.beads` directory.
		@param key Configuration key.
		@param value New value.
		@param updateConfig Whether `--update-config` was passed.
		@param actor Actor identity for `dolt-config.log`.
		@return Applied result or structured error.
	**/
	public static function applySetConfig(beadsDir:String, key:String, value:String, updateConfig:Bool, actor:String):DoltSetApplyOutcome {
		final metadata = loadMetadataQuiet(beadsDir);
		final layered = LayeredConfig.forWorkspace(beadsDir);
		final isServerMode = ServerOpen.resolveServerMode(metadata, layered) != ServerModeEmbedded;
		final currentDb = mapField(metadata, "dolt_database") != "" ? mapField(metadata, "dolt_database") : DEFAULT_DATABASE;

		return switch validateDoltSetKeyValue(key, value, isServerMode, currentDb, FilepathPkg.isAbs) {
			case DoltSetInvalid(message):
				DoltSetFailed(message);

			case DoltSetSilentStderr(stderrText):
				DoltSetFailedSilent(stderrText);

			case DoltSetValid(yamlKey, normalizedValue, yamlOnly, noteStderr):
				if (yamlOnly) {
					final err = InitRunner.setConfigYamlKey(beadsDir, yamlKey, normalizedValue);
					if (err != null)
						return DoltSetFailed('setting shared-server: $err');
					return DoltSetApplied({
						key: key,
						value: normalizedValue,
						location: "config.yaml",
						yamlKey: yamlKey,
						yamlUpdated: true,
						yamlWarning: null,
						noteStderr: noteStderr
					});
				}

				appendConfigAuditLog(beadsDir, actor, key, normalizedValue);

				final updatedFields = applyDoltSetToMetadata(metadata, key, normalizedValue);
				final rendered = renderMetadataJsonFromFields(updatedFields);
				final saveErr = InitRunner.writeMetadataJsonAtomic(beadsDir, rendered);
				if (saveErr != null)
					return DoltSetFailed('saving config: $saveErr');

				var yamlUpdated = false;
				var yamlWarning:Null<String> = null;
				if (updateConfig && yamlKey != "") {
					final renderedScalar = (key == "port") ? normalizedValue : Json.stringify(normalizedValue);
					final yamlErr = InitRunner.setConfigYamlKey(beadsDir, yamlKey, renderedScalar);
					if (yamlErr != null) {
						yamlWarning = 'Warning: failed to update config.yaml: $yamlErr';
					} else {
						yamlUpdated = true;
					}
				}

				DoltSetApplied({
					key: key,
					value: normalizedValue,
					location: "metadata.json",
					yamlKey: yamlKey,
					yamlUpdated: yamlUpdated,
					yamlWarning: yamlWarning,
					noteStderr: noteStderr
				});
		};
	}

	static function startServerLocked(serverDir:String, metadata:Map<String, String>, layered:LayeredConfig, host:String):StoreResult<DoltServerState> {
		// Double-check running state under lock.
		switch isRunning(serverDir) {
			case Success(existing) if (existing.running):
				return Failure('dolt server is already running (PID ${existing.pid}, port ${existing.port})');
			case _:
		}

		// Clean up orphans inside the lock (GH#2430).
		killStaleServers(serverDir);

		final looked = DoltExecExtra.lookPath("dolt");
		if (looked.value2 != null)
			return Failure("dolt is not installed (not found in PATH)\n\nInstall from: https://docs.dolthub.com/introduction/installation");
		final doltBin = looked.value1;

		final dataDir = ConfigProbes.doltDirectory(serverDir, metadata);
		final mkDataErr = OsPkg.mkdirAll(dataDir, FsPkg.fileMode(0x1c0));
		if (mkDataErr != null)
			return Failure('creating dolt data directory: ${mkDataErr.text()}');

		final debug = isDebugMode();
		final profDir = debugProfileDir(serverDir);
		if (debug) {
			final mkProfErr = OsPkg.mkdirAll(profDir, FsPkg.fileMode(0x1c0));
			if (mkProfErr != null)
				return Failure('creating pprof directory ${profDir}: ${mkProfErr.text()}');
		}

		var port = resolveConfiguredPort(serverDir, metadata, layered);
		final explicitPort = port > 0;
		final attempts = explicitPort ? 1 : 5;
		final logFilePath = logPath(serverDir);
		final openedLog = DoltOsOpenFile.openFile(logFilePath, DoltOsOpenFile.oCreate | DoltOsOpenFile.oAppend | DoltOsOpenFile.oWronly, FsPkg.fileMode(0x180));
		if (openedLog.value2 != null || openedLog.value1 == null)
			return Failure('opening log file: ${openedLog.value2 != null ? openedLog.value2.text() : logFilePath}');
		final logFile = openedLog.value1;

		var pid = 0;
		var actualPort = port;
		var lastErr:Null<String> = null;
		for (attempt in 0...attempts) {
			if (!explicitPort) {
				final allocated = allocateEphemeralPort(host);
				if (allocated <= 0) {
					lastErr = 'failed to allocate ephemeral port on ${host}';
					continue;
				}
				actualPort = allocated;
			}
			final args = buildDoltServerArgs(host, actualPort, debug, profDir);
			final cmd = DoltExecExtra.command(doltBin, ...args);
			cmd.dir = dataDir;
			cmd.stdoutFile = logFile;
			cmd.stderrFile = logFile;
			final startErr = cmd.startNative();
			if (startErr != null) {
				lastErr = startErr.text();
				continue;
			}
			pid = cmd.process.pid;
			cmd.process.release();

			Sys.sleep(0.2);
			if (!isProcessAlive(pid)) {
				lastErr = 'dolt sql-server exited immediately on port ${actualPort} (attempt ${attempt + 1}/${attempts})';
				pid = 0;
				continue;
			}
			lastErr = null;
			break;
		}
		logFile.close();

		if (lastErr != null || pid <= 0)
			return Failure('failed to start dolt server after ${attempts} attempts: ${lastErr}\nCheck logs: ${logFilePath}');

		final pidPath = FilepathPkg.join(serverDir, PID_FILE_NAME);
		switch AtomicFileWriter.writeStringNoSymlink(pidPath, Std.string(pid), 0x180) {
			case AtomicWritten:
			case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg):
				killProcessHard(pid);
				return Failure('writing PID file: ${msg}');
		}
		final portPath = FilepathPkg.join(serverDir, PORT_FILE_NAME);
		switch AtomicFileWriter.writeStringNoSymlink(portPath, Std.string(actualPort), 0x180) {
			case AtomicWritten:
			case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg):
				killProcessHard(pid);
				OsPkg.remove(pidPath);
				return Failure('writing port file: ${msg}');
		}

		final readyErr = waitForServerReady(host, actualPort, DEFAULT_READY_TIMEOUT_SECONDS);
		if (readyErr != null) {
			killProcessHard(pid);
			cleanupStateFiles(serverDir);
			return Failure('server started (PID ${pid}) but not accepting connections on port ${actualPort}: ${readyErr}\nCheck logs: ${logFilePath}');
		}

		return Success({
			running: true,
			pid: pid,
			port: actualPort,
			dataDir: dataDir,
			logPath: logFilePath,
			sharedServer: layered.sharedServerMode(),
			debugMode: debug,
			profileDir: profDir
		});
	}

	static function acquireStartLock(lockFilePath:String):StoreResult<Null<GateLock>> {
		final deadline = TimePkg.now().add(TimePkg.parseDuration("30s").value1);
		while (true) {
			switch GateLockAccess.tryExclusive(lockFilePath) {
				case GateLockHeld(held):
					return Success(held);
				case GateLockUnsupported:
					return Success(null);
				case GateLockBusy:
					if (!TimePkg.now().before(deadline))
						return Failure('timeout waiting for server start lock: ${lockFilePath}');
					Sys.sleep(0.1);
				case GateLockOpenFailed(err):
					return Failure('creating lock file: $err');
				case GateLockFailed(err):
					return Failure('acquiring start lock: $err');
				case GateLockFileMissing:
					return Success(null);
			}
		}
	}

	static function waitForServerReady(host:String, port:Int, timeoutSeconds:Int):Null<String> {
		final addr = NetPkg.joinHostPort(host, Std.string(port));
		final probeTimeout = TimePkg.parseDuration("500ms").value1;
		final deadline = TimePkg.now().add(TimePkg.parseDuration('${timeoutSeconds}s').value1);
		while (TimePkg.now().before(deadline)) {
			switch ServerProbe.probeSqlServer("tcp", addr, probeTimeout) {
				case ProbeReachable(true):
					return null;
				case ProbeReachable(false) | ProbeUnreachable(_):
					Sys.sleep(0.5);
			}
		}
		return 'timeout after ${timeoutSeconds}s waiting for server at ${addr}';
	}

	static function allocateEphemeralPort(host:String):Int {
		final addr = NetPkg.joinHostPort(host, "0");
		final listened = beadshx.nativeextern.http.NetListenPkg.listen("tcp", addr);
		if (listened.value2 != null || listened.value1 == null)
			return 0;
		final bound = listened.value1.addr().stringValue();
		listened.value1.close();
		final colon = bound.lastIndexOf(":");
		if (colon < 0)
			return 0;
		return parsePortFileText(bound.substr(colon + 1));
	}

	static function resolveConfiguredPort(serverDir:String, metadata:Map<String, String>, layered:LayeredConfig):Int {
		final resolved = ServerOpen.resolveDefaultPort(serverDir, metadata, layered, []);
		if (resolved.port > 0)
			return resolved.port;
		return layered.sharedServerMode() ? DEFAULT_SHARED_SERVER_PORT : 0;
	}

	static function readPortFileNative(serverDir:String):Int {
		final read = OsPkg.readFile(FilepathPkg.join(serverDir, PORT_FILE_NAME));
		if (read.value2 != null)
			return 0;
		return parsePortFileText(BytesPkg.newBuffer(read.value1).stringValue());
	}

	static function cleanupStateFiles(serverDir:String):Void {
		OsPkg.remove(FilepathPkg.join(serverDir, PID_FILE_NAME));
		OsPkg.remove(FilepathPkg.join(serverDir, PORT_FILE_NAME));
	}

	static function isProcessAlive(pid:Int):Bool {
		final found = OsPkg.findProcess(pid);
		if (found.value2 != null || found.value1 == null)
			return false;
		return found.value1.signal(SyscallPkg.signal(0)) == null;
	}

	static function gracefulStopProcess(pid:Int, timeoutSeconds:Float):Null<String> {
		final found = OsPkg.findProcess(pid);
		if (found.value2 != null || found.value1 == null)
			return 'finding process ${pid}: ${found.value2 != null ? found.value2.text() : "not found"}';
		final proc = found.value1;
		final sigErr = proc.signal(SyscallPkg.signal(15));
		if (sigErr != null)
			return 'sending SIGTERM to PID ${pid}: ${sigErr.text()}';
		final steps = Std.int(timeoutSeconds / 0.25);
		for (_ in 0...steps) {
			Sys.sleep(0.25);
			if (proc.signal(SyscallPkg.signal(0)) != null)
				return null;
		}
		proc.signal(SyscallPkg.signal(9));
		Sys.sleep(0.1);
		return null;
	}

	static function killProcessHard(pid:Int):Bool {
		final found = OsPkg.findProcess(pid);
		if (found.value2 != null || found.value1 == null)
			return false;
		return found.value1.signal(SyscallPkg.signal(9)) == null;
	}

	static function isProcessInDirNative(pid:Int, absDir:String):Bool {
		final out = ExecPkg.command("lsof", "-a", "-p", Std.string(pid), "-d", "cwd", "-Fn").output();
		if (out.value2 != null)
			return false;
		return lsofOutputMatchesDir(BytesPkg.newBuffer(out.value1).stringValue(), absDir);
	}

	static function loadMetadataQuiet(beadsDir:String):Map<String, String> {
		return switch readMetadataFields(beadsDir) {
			case MetadataFields(fields): fields;
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				legacy != null ? legacy : new Map<String, String>();
			case MetadataAbsent | MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported:
				new Map<String, String>();
		};
	}

	static function mapField(fields:Map<String, String>, key:String):String {
		final v = fields.get(key);
		return v != null ? v : "";
	}
	#end
}

#if (go || go_output)
@:go.import("os")
@:go.package("os")
@:goNative
private extern class DoltOsOpenFile {
	@:go.name("O_APPEND") public static var oAppend(default, never):Int;
	@:go.name("O_CREATE") public static var oCreate(default, never):Int;
	@:go.name("O_WRONLY") public static var oWronly(default, never):Int;

	@:go.tupleReturn
	@:go.valueArgs("2")
	@:go.name("OpenFile") public static function openFile(name:String, flag:Int, perm:FileMode):beadshx.nativeextern.os.CreateResult;
}

@:go.import("os")
@:go.package("os")
@:go.name("Process")
@:goNative
private extern class DoltOsProcess {
	@:go.name("Pid") public var pid(default, never):Int;
	@:go.name("Release") public function release():Null<go.NativeError>;
}

@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
private extern class DoltExecCmd {
	@:go.name("Dir") public var dir:String;
	@:go.name("Stdout") public var stdoutFile:File;
	@:go.name("Stderr") public var stderrFile:File;
	@:go.name("Process") public var process(default, never):DoltOsProcess;

	@:go.name("Start") public function startNative():Null<go.NativeError>;
}

@:go.import("os/exec")
@:go.package("exec")
@:goNative
private extern class DoltExecExtra {
	@:go.tupleReturn
	@:go.name("LookPath") public static function lookPath(file:String):beadshx.nativeextern.os.PathResult;

	@:go.name("Command") public static function command(name:String, arguments:haxe.Rest<String>):DoltExecCmd;
}
#end
