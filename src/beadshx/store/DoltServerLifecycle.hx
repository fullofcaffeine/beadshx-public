package beadshx.store;

import beadshx.config.ConfigShow.METADATA_CONFIG;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue.decodeGoStruct;
import beadshx.store.ServerOpenRules.DEFAULT_DATABASE;
import beadshx.store.ServerOpenRules.DEFAULT_SERVER_HOST;
import beadshx.store.ServerOpenRules.DEFAULT_SERVER_PORT;
import beadshx.store.ServerOpenRules.DEFAULT_SHARED_SERVER_PORT;
import beadshx.store.ServerOpenRules.isExternalServerHost;
import beadshx.store.ServerOpenRules.parseStrictDecimalInt;
import beadshx.workspace.VersionTrackingRules.encodeMetadataConfigJson;
import beadshx.workspace.VersionTrackingRules.patchMetadataJson;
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
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.syscall.SyscallPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.uow.ServerWriteSession;
import beadshx.workspace.GateLocks.GateLock;
import beadshx.workspace.GateLocks.GateLockAccess;
import haxe.Int64;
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

	/** Refusal message returned when `bd dolt start` is invoked in `proxied-server` mode. */
	public static inline final ERR_SERVER_START_PROXIED = "'bd dolt start' is not supported in proxied-server mode; the proxy manages its own Dolt server lifecycle";

	/** Maximum byte size for `.beads/dolt-server.pid` and `.beads/dolt-server.port` reads. */
	static inline final MAX_PID_OR_PORT_FILE_BYTES = 64;

	/** Maximum byte size for bounded small-file reads in server lifecycle helpers. */
	static inline final MAX_LIFECYCLE_FILE_BYTES = 64 * 1024;

	/** Valid keys advertised by `bd dolt set` error messages (`cmd/bd/dolt.go:2129`). */
	public static final VALID_SET_KEYS:Array<String> = ["database", "host", "port", "socket", "user", "data-dir", "shared-server"];

	/**
		Refuses `bd dolt start` when the workspace uses `proxied-server` mode
		(where the proxy owns the backend `dolt sql-server` lifecycle).

		@param isProxied Whether the workspace uses `proxied-server` mode.
		@return Refusal message in proxied mode, or `null` when direct start is allowed.
	**/
	public static function validateStartMode(isProxied:Bool):Null<String> {
		if (isProxied)
			return ERR_SERVER_START_PROXIED;
		return null;
	}

	/**
		Validates a CLI/config value passed to `dolt sql-server` or saved via
		`bd dolt set` (`host`, `user`, `socket`, `profDir`).

		Rejects leading `-` (CLI flag injection), ASCII whitespace, and ASCII
		control characters (`< 0x20` or `0x7F`).

		@param fieldName Field label used in validation errors.
		@param value Candidate string value.
		@param allowEmpty Whether `""` is permitted (e.g. clearing `socket`).
		@return Validation error message, or `null` when safe.
	**/
	public static function validateDoltCliValue(fieldName:String, value:String, allowEmpty:Bool = false):Null<String> {
		if (value == "") {
			if (allowEmpty)
				return null;
			return '${fieldName} cannot be empty';
		}
		if (StringTools.startsWith(value, "-"))
			return '${fieldName} cannot start with \'-\'';
		for (i in 0...value.length) {
			final c = StringTools.fastCodeAt(value, i);
			if (c == " ".code || c == "\t".code || c == "\r".code || c == "\n".code)
				return '${fieldName} cannot contain whitespace';
			if (c < 0x20 || c == 0x7F)
				return '${fieldName} contains control characters';
		}
		return null;
	}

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
				final dbErr = ServerSessionRules.validateDatabaseName(value);
				if (dbErr != null) DoltSetInvalid(dbErr); else DoltSetValid("dolt.database", value, false, null);

			case "host":
				final hostErr = validateDoltCliValue("host", value, false);
				if (hostErr != null) DoltSetInvalid(hostErr); else DoltSetValid("dolt.host", value, false, null);

			case "port":
				final parsed = parseStrictDecimalInt(value);
				if (parsed == null || parsed <= 0 || parsed > 65535) DoltSetInvalid("port must be a valid port number (1-65535)"); else
					DoltSetValid("dolt.port", Std.string(parsed), false, null);

			case "socket":
				final socketErr = validateDoltCliValue("socket", value, true);
				if (socketErr != null) DoltSetInvalid(socketErr); else DoltSetValid("dolt.socket", value, false, null);

			case "user":
				final userErr = validateDoltCliValue("user", value, false);
				if (userErr != null) DoltSetInvalid(userErr); else DoltSetValid("dolt.user", value, false, null);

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
		applyDoltSetToMetadataInPlace(copy, key, value);
		return copy;
	}

	/**
		Validates `existingRaw` against `configfile.Config` (or synthesizes
		`DefaultConfig()` when `existingRaw == null`), applies one validated
		`bd dolt set` mutation, and renders `.beads/metadata.json` using the
		shared `configfile.Config` serializer while preserving unknown top-level
		JSON keys.

		Fails closed on corrupt or wrong-typed `existingRaw` — never synthesizing
		defaults over unreadable or malformed `metadata.json`.

		@param existingRaw Raw UTF-8 contents of `metadata.json`, or `null` when absent.
		@param key Validated `bd dolt set` key.
		@param value Validated value string.
		@param isAbs Platform predicate reporting whether a path is absolute.
		@return Pretty-printed JSON on success, or Go-compatible parse error text.
	**/
	public static function patchMetadataJsonForSet(existingRaw:Null<String>, key:String, value:String, isAbs:String->Bool):StoreResult<String> {
		return patchMetadataJson(existingRaw, fields -> applyDoltSetToMetadataInPlace(fields, key, value), isAbs);
	}

	/**
		Renders a `metadata.json` field map as deterministic 2-space-indented JSON
		matching upstream `configfile.Config.Save` (struct field order, `"database":
		"beads.db"` default when absent, all four int fields and both bool fields
		encoded with Go `omitempty`, and Go HTML escaping).

		@param fields Tag->value map for `metadata.json`.
		@return Pretty-printed JSON matching `configfile.Config.Save`.
	**/
	public static function renderMetadataJsonFromFields(fields:Map<String, String>):String {
		final knownTags = new Map<String, Bool>();
		for (f in METADATA_CONFIG.fields)
			knownTags.set(f.tag, true);
		final extraKeys = new Array<String>();
		for (k in fields.keys()) {
			if (!knownTags.exists(k))
				extraKeys.push(k);
		}
		extraKeys.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		final extraMembers = new Array<{key:String, raw:String}>();
		for (k in extraKeys) {
			final rawVal = fields.get(k);
			if (rawVal != null && rawVal != "")
				extraMembers.push({key: k, raw: Json.stringify(rawVal)});
		}
		return encodeMetadataConfigJson(fields, extraMembers, isAbsolutePathHeuristic);
	}

	static function applyDoltSetToMetadataInPlace(fields:Map<String, String>, key:String, value:String):Void {
		switch key {
			case "database":
				fields.set("dolt_database", value);
			case "host":
				fields.set("dolt_server_host", value);
			case "port":
				fields.set("dolt_server_port", value);
			case "socket":
				if (value == "")
					fields.remove("dolt_server_socket");
				else
					fields.set("dolt_server_socket", value);
			case "user":
				fields.set("dolt_server_user", value);
			case "data-dir":
				if (value == "")
					fields.remove("dolt_data_dir");
			// Absolute data-dir values are intentionally omitted from metadata.json (GH#2251).
			case _:
		}
	}

	static function isAbsolutePathHeuristic(path:String):Bool {
		if (path == "")
			return false;
		if (StringTools.startsWith(path, "/") || StringTools.startsWith(path, "\\"))
			return true;
		if (path.length >= 3 && path.charAt(1) == ":") {
			final drive = StringTools.fastCodeAt(path, 0);
			final isLetter = (drive >= "A".code && drive <= "Z".code) || (drive >= "a".code && drive <= "z".code);
			final sep = path.charAt(2);
			if (isLetter && (sep == "\\" || sep == "/"))
				return true;
		}
		return false;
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
		final cleanActor = stripAuditNewlines(actor);
		final effectiveActor = cleanActor != "" ? cleanActor : "unknown";
		final cleanKey = stripAuditNewlines(key);
		final cleanValue = stripAuditNewlines(value);
		final cleanBeadsDir = stripAuditNewlines(beadsDir);
		return '${utcRfc3339} actor=${effectiveActor} key=${cleanKey} value=${cleanValue} beads_dir=${cleanBeadsDir}\n';
	}

	/**
		Parses matching, non-defunct `dolt sql-server` PIDs from a Unix
		`ps -axo pid=,state=,command=` snapshot (`doltserver_unix.go:58-89`).

		Requires `pid > 1`, executable basename equal to `dolt` (never matching
		commands such as `grep dolt sql-server`), and an exact `sql-server`
		subcommand token.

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
			if (pid == null || pid <= 1)
				continue;
			final stateChar = second.field.charAt(0);
			if (stateChar == "Z" || stateChar == "X")
				continue;

			final cmdSplit = splitPsField(second.rest);
			if (cmdSplit == null)
				continue;
			if (!isDoltExecutableToken(cmdSplit.field))
				continue;
			if (isSqlServerSubcommand(cmdSplit.rest))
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
			if (pid <= 1 || pid == selfPid || pid == canonicalPid)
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

	static function stripAuditNewlines(text:String):String {
		if (text == null || text == "")
			return "";
		return StringTools.replace(StringTools.replace(text, "\r", ""), "\n", "");
	}

	static function isDoltExecutableToken(token:String):Bool {
		var base = token;
		final slash = base.lastIndexOf("/");
		if (slash >= 0)
			base = base.substr(slash + 1);
		final backslash = base.lastIndexOf("\\");
		if (backslash >= 0)
			base = base.substr(backslash + 1);
		return base == "dolt" || base.toLowerCase() == "dolt.exe";
	}

	/**
		Matches `"sql-server"` ONLY as the `dolt` subcommand token — the first
		positional token after the `dolt` executable and any top-level `dolt`
		flags — so commit messages (`dolt commit -m "fix sql-server"`) and SQL
		queries (`dolt sql -q "SELECT 'sql-server'"`) are never misclassified.
	**/
	static function isSqlServerSubcommand(argsText:String):Bool {
		var rest = goTrimSpace(argsText);
		var expectFlagValue = false;
		var endOfFlags = false;
		while (rest != "") {
			final next = splitPsField(rest);
			var token = "";
			if (next != null) {
				token = next.field;
				rest = next.rest;
			} else {
				token = rest;
				rest = "";
			}

			if (expectFlagValue) {
				expectFlagValue = false;
				continue;
			}
			if (!endOfFlags && token == "--") {
				endOfFlags = true;
				continue;
			}
			if (!endOfFlags && StringTools.startsWith(token, "-") && token.length > 1) {
				if (token.indexOf("=") >= 0)
					continue;
				if (isTopLevelDoltValueFlag(token))
					expectFlagValue = true;
				continue;
			}
			return token == "sql-server";
		}
		return false;
	}

	static function isTopLevelDoltValueFlag(flag:String):Bool {
		return switch flag {
			case "--prof", "--prof-path", "--data-dir", "--doltcfg-dir", "--privilege-file", "--branch-control-file", "--config", "--host", "--port",
				"--user", "-u", "--password", "-p", "--use-db", "--branch", "--profile", "--loglevel", "-l":
				true;
			case _:
				false;
		};
	}

	#if (go || go_output)
	/**
		Resolves the canonical server directory (`beadsDir` or shared server dir)
		matching `doltserver.ResolveServerDir`.

		@param beadsDir Resolved `.beads` directory.
		@return Directory holding `dolt-server.{pid,port,lock,log}`.
	**/
	public static function resolveServerDir(beadsDir:String):String {
		return resolveServerDirWithConfig(beadsDir, LayeredConfig.forWorkspace(beadsDir));
	}

	static function resolveServerDirWithConfig(beadsDir:String, cfg:LayeredConfig):String {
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

	static function resolveDoltDataDir(beadsDir:String, serverDir:String, metadata:Map<String, String>, shared:Bool):String {
		if (shared && serverDir != beadsDir)
			return FilepathPkg.join(serverDir, "dolt");
		return ConfigProbes.doltDirectory(beadsDir, metadata);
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
		Checks whether a managed Dolt SQL server for workspace `beadsDir` is
		currently alive (`doltserver.IsRunning`).

		Reads workspace config (`config.yaml` and `metadata.json`) from
		`beadsDir` and resolves `serverDir` once via `resolveServerDirWithConfig`
		so shared-server mode always consults workspace settings while inspecting
		PID/port files in the shared server directory.

		@param beadsDir Resolved `.beads` workspace directory.
		@return Running state snapshot.
	**/
	public static function isRunning(beadsDir:String):StoreResult<DoltServerState> {
		final cfg = LayeredConfig.forWorkspace(beadsDir);
		final metadata = loadMetadataQuiet(beadsDir);
		final shared = cfg.sharedServerMode();
		final serverDir = resolveServerDirWithConfig(beadsDir, cfg);
		final dataDir = resolveDoltDataDir(beadsDir, serverDir, metadata, shared);
		final debug = isDebugMode();
		final profDir = debugProfileDir(serverDir);
		final pidFile = FilepathPkg.join(serverDir, PID_FILE_NAME);
		final pidText = switch readRegularFileBoundedNative(pidFile, MAX_PID_OR_PORT_FILE_BYTES) {
			case Success(content) if (content != null): content;
			case Success(_) | Failure(_):
				return Success(notRunningState(resolveConfiguredPort(beadsDir, metadata, cfg), dataDir, serverDir, shared, debug, profDir));
		};
		final pid = parsePidFileText(pidText);
		if (pid <= 1 || pid == OsPkg.getpid() || !isManagedDoltProcessNative(pid, dataDir)) {
			return Success(notRunningState(resolveConfiguredPort(beadsDir, metadata, cfg), dataDir, serverDir, shared, debug, profDir));
		}
		var port = readPortFileNative(serverDir);
		if (port <= 0)
			port = resolveConfiguredPort(beadsDir, metadata, cfg);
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
		final modeRefusal = validateStartMode(isProxied);
		if (modeRefusal != null)
			return Failure(modeRefusal);
		final hostRefusal = validateStartHostOwnership(host, isProxied);
		if (hostRefusal != null)
			return Failure(hostRefusal);

		final serverDir = resolveServerDirWithConfig(beadsDir, layered);
		final mkServerErr = OsPkg.mkdirAll(serverDir, FsPkg.fileMode(0x1c0));
		if (mkServerErr != null)
			return Failure('creating server directory: ${mkServerErr.text()}');

		final lock = switch acquireStartLock(FilepathPkg.join(serverDir, LOCK_FILE_NAME)) {
			case Failure(message): return Failure(message);
			case Success(held): held;
		};

		final outcome = try {
			startServerLocked(beadsDir, serverDir, metadata, layered, host);
		} catch (thrown:haxe.Exception) {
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
		   `ServerWriteSession.flushWorkingSet` using `ServerOpen`'s layered
		   credential resolver.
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

		final serverDir = resolveServerDirWithConfig(beadsDir, layered);
		final state = switch isRunning(beadsDir) {
			case Failure(message): return message;
			case Success(s): s;
		};
		if (!state.running || state.pid <= 1 || state.pid == OsPkg.getpid()) {
			cleanupStateFiles(serverDir);
			return ERR_SERVER_NOT_RUNNING;
		}

		// Best-effort flush before stopping so uncommitted writes survive shutdown.
		final flushWarnings = new Array<String>();
		final flushCreds = ServerOpen.resolveConnectionCredentials(beadsDir, state.port, flushWarnings);
		if (warnSink != null) {
			for (w in flushWarnings)
				warnSink(w);
		}
		switch ServerWriteSession.flushWorkingSet(flushCreds.host, flushCreds.port, flushCreds.user, flushCreds.password, flushCreds.tls) {
			case Success(_):
			case Failure(flushErr):
				if (warnSink != null)
					warnSink('Warning: could not flush working set before stop: $flushErr\n');
		}

		// Re-verify process ownership right before signaling so a recycled PID is never signaled.
		if (state.pid <= 1 || state.pid == OsPkg.getpid() || !isManagedDoltProcessNative(state.pid, state.dataDir)) {
			cleanupStateFiles(serverDir);
			return ERR_SERVER_NOT_RUNNING;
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

		final serverDir = resolveServerDirWithConfig(beadsDir, layered);
		final pidText = switch readRegularFileBoundedNative(FilepathPkg.join(serverDir, PID_FILE_NAME), MAX_PID_OR_PORT_FILE_BYTES) {
			case Success(content) if (content != null): content;
			case Success(_) | Failure(_): return Success([]);
		};
		final canonicalPid = parsePidFileText(pidText);
		if (canonicalPid <= 1)
			return Success([]);

		final doltDir = resolveDoltDataDir(beadsDir, serverDir, metadata, layered.sharedServerMode());
		final resolvedDoltDir = canonicalizeDirNative(doltDir);

		final psOut = ExecPkg.command("ps", "-axo", "pid=,state=,command=").output();
		if (psOut.value2 != null)
			return Success([]);
		final allPids = parseDoltProcessPids(BytesPkg.newBuffer(psOut.value1).stringValue());
		final orphans = selectOrphanDoltPids(allPids, OsPkg.getpid(), canonicalPid, pid -> isProcessInDirNative(pid, resolvedDoltDir));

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
		if (AtomicFileWriter.refuseSymlink(path) != null)
			return;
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
		final loaded = loadMetadataForSet(beadsDir);
		final metadata = switch loaded {
			case MetadataSetLoadFailed(message):
				return DoltSetFailed(message);
			case MetadataSetLoaded(fields, _, _):
				fields;
		};
		var existingRaw:Null<String> = null;
		var fromLegacy = false;
		switch loaded {
			case MetadataSetLoaded(_, raw, legacy):
				existingRaw = raw;
				fromLegacy = legacy;
			case MetadataSetLoadFailed(_):
		}

		final layered = LayeredConfig.forWorkspace(beadsDir);
		final isServerMode = ServerOpen.resolveServerMode(metadata, layered) != ServerModeEmbedded;
		final dbField = mapField(metadata, "dolt_database");
		final currentDb = dbField != "" ? dbField : DEFAULT_DATABASE;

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

				final rendered = switch patchMetadataJsonForSet(existingRaw, key, normalizedValue, FilepathPkg.isAbs) {
					case Failure(patchErr):
						return DoltSetFailed('saving config: $patchErr');
					case Success(text):
						text;
				};

				appendConfigAuditLog(beadsDir, actor, key, normalizedValue);

				final saveErr = InitRunner.writeMetadataJsonAtomic(beadsDir, rendered);
				if (saveErr != null)
					return DoltSetFailed('saving config: $saveErr');
				if (fromLegacy)
					OsPkg.remove(FilepathPkg.join(beadsDir, "config.json"));

				var yamlUpdated = false;
				var yamlWarning:Null<String> = null;
				if (updateConfig && yamlKey != "") {
					final renderedScalar = (key == "port") ? normalizedValue : Json.stringify(normalizedValue);
					final yamlErr = InitRunner.setConfigYamlKey(beadsDir, yamlKey, renderedScalar);
					if (yamlErr != null) {
						yamlWarning = yamlErr;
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

	static function loadMetadataForSet(beadsDir:String):MetadataSetLoadOutcome {
		final metaPath = FilepathPkg.join(beadsDir, "metadata.json");
		switch readRegularFileBoundedNative(metaPath, MAX_LIFECYCLE_FILE_BYTES) {
			case Failure(err):
				return MetadataSetLoadFailed('loading config: reading config: $err');
			case Success(raw) if (raw != null):
				return switch decodeGoStruct(raw, METADATA_CONFIG) {
					case GoJsonDecoded(fields): MetadataSetLoaded(fields, raw, false);
					case GoJsonFailed(msg): MetadataSetLoadFailed('loading config: parsing config: $msg');
					case GoJsonUnsupported: MetadataSetLoadFailed("loading config: parsing config");
				};
			case Success(_):
		}

		final legacyPath = FilepathPkg.join(beadsDir, "config.json");
		switch readRegularFileBoundedNative(legacyPath, MAX_LIFECYCLE_FILE_BYTES) {
			case Failure(err):
				return MetadataSetLoadFailed('loading config: reading legacy config: $err');
			case Success(raw) if (raw != null):
				return switch decodeGoStruct(raw, METADATA_CONFIG) {
					case GoJsonDecoded(fields): MetadataSetLoaded(fields, raw, true);
					case GoJsonFailed(msg): MetadataSetLoadFailed('loading config: parsing legacy config: $msg');
					case GoJsonUnsupported: MetadataSetLoadFailed("loading config: parsing legacy config");
				};
			case Success(_):
		}

		final defaults = new Map<String, String>();
		defaults.set("database", "beads.db");
		return MetadataSetLoaded(defaults, null, false);
	}

	static function startServerLocked(beadsDir:String, serverDir:String, metadata:Map<String, String>, layered:LayeredConfig,
			host:String):StoreResult<DoltServerState> {
		final hostArgErr = validateDoltCliValue("host", host, false);
		if (hostArgErr != null)
			return Failure('invalid server host: ${hostArgErr}');

		final envDb = environmentValue("BEADS_DOLT_SERVER_DATABASE");
		final configuredDb = envDb != "" ? envDb : (mapField(metadata, "dolt_database") != "" ? mapField(metadata, "dolt_database") : DEFAULT_DATABASE);
		final dbErr = ServerSessionRules.validateDatabaseName(configuredDb);
		if (dbErr != null)
			return Failure('invalid database name: ${dbErr}');

		final envUser = environmentValue("BEADS_DOLT_SERVER_USER");
		final configuredUser = envUser != "" ? envUser : mapField(metadata, "dolt_server_user");
		if (configuredUser != "") {
			final userErr = validateDoltCliValue("user", configuredUser, false);
			if (userErr != null)
				return Failure('invalid server user: ${userErr}');
		}

		final envSocket = environmentValue("BEADS_DOLT_SERVER_SOCKET");
		final configuredSocket = envSocket != "" ? envSocket : mapField(metadata, "dolt_server_socket");
		if (configuredSocket != "") {
			final socketErr = validateDoltCliValue("socket", configuredSocket, false);
			if (socketErr != null)
				return Failure('invalid server socket: ${socketErr}');
		}

		// Double-check running state under lock using workspace beadsDir.
		switch isRunning(beadsDir) {
			case Success(existing) if (existing.running):
				return Failure('dolt server is already running (PID ${existing.pid}, port ${existing.port})');
			case _:
		}

		// Clean up orphans inside the lock (GH#2430) using workspace beadsDir.
		killStaleServers(beadsDir);

		final looked = DoltExecExtra.lookPath("dolt");
		if (looked.value2 != null)
			return Failure("dolt is not installed (not found in PATH)\n\nInstall from: https://docs.dolthub.com/introduction/installation");
		final doltBin = looked.value1;

		final dataDir = resolveDoltDataDir(beadsDir, serverDir, metadata, layered.sharedServerMode());
		final mkDataErr = OsPkg.mkdirAll(dataDir, FsPkg.fileMode(0x1c0));
		if (mkDataErr != null)
			return Failure('creating dolt data directory: ${mkDataErr.text()}');

		final debug = isDebugMode();
		final profDir = debugProfileDir(serverDir);
		if (debug) {
			final profErr = validateDoltCliValue("profile directory", profDir, false);
			if (profErr != null)
				return Failure('invalid pprof directory: ${profErr}');
			final mkProfErr = OsPkg.mkdirAll(profDir, FsPkg.fileMode(0x1c0));
			if (mkProfErr != null)
				return Failure('creating pprof directory ${profDir}: ${mkProfErr.text()}');
		}

		var port = resolveConfiguredPort(beadsDir, metadata, layered);
		final explicitPort = port > 0;
		final attempts = explicitPort ? 1 : 5;
		final logFilePath = logPath(serverDir);
		final logLinkErr = AtomicFileWriter.refuseSymlink(logFilePath);
		if (logLinkErr != null)
			return Failure('opening log file: ${logLinkErr}');
		final openedLog = DoltOsOpenFile.openFile(logFilePath, DoltOsOpenFile.oCreate | DoltOsOpenFile.oAppend | DoltOsOpenFile.oWronly, FsPkg.fileMode(0x180));
		if (openedLog.value2 != null || openedLog.value1 == null) {
			var openMsg = logFilePath;
			if (openedLog.value2 != null)
				openMsg = openedLog.value2.text();
			return Failure('opening log file: ${openMsg}');
		}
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
			final procAttr = new DoltSysProcAttr();
			procAttr.setpgid = true;
			cmd.sysProcAttr = procAttr;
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

		if (lastErr != null || pid <= 1)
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
		final portFilePath = FilepathPkg.join(serverDir, PORT_FILE_NAME);
		return switch readRegularFileBoundedNative(portFilePath, MAX_PID_OR_PORT_FILE_BYTES) {
			case Success(content) if (content != null): parsePortFileText(content);
			case Success(_) | Failure(_): 0;
		};
	}

	static function readRegularFileBoundedNative(path:String, maxBytes:Int):StoreResult<Null<String>> {
		final limit = maxBytes > 0 && maxBytes <= MAX_LIFECYCLE_FILE_BYTES ? maxBytes : MAX_LIFECYCLE_FILE_BYTES;
		final cleaned = FilepathPkg.clean(path);
		final lstat = OsPkg.lstat(cleaned);
		if (lstat.value2 != null) {
			if (OsPkg.isNotExist(lstat.value2))
				return Success(null);
			return Failure(lstat.value2.text());
		}
		final info = lstat.value1;
		if (info == null)
			return Failure('missing file metadata for ${cleaned}');
		final mode = info.mode();
		if (mode.isSymlink() || !mode.isRegular())
			return Failure('refusing non-regular or symlinked file: ${cleaned}');
		final size = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
		if (Int64.compare(size, Int64.ofInt(0)) < 0 || Int64.compare(size, Int64.ofInt(limit)) > 0)
			return Failure('file exceeds ${limit} bytes: ${cleaned}');
		final read = OsPkg.readFile(cleaned);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return Success(null);
			return Failure(read.value2.text());
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		if (raw.length > limit)
			return Failure('file exceeds ${limit} bytes: ${cleaned}');
		return Success(raw);
	}

	static function notRunningState(port:Int, dataDir:String, serverDir:String, shared:Bool, debug:Bool, profDir:String):DoltServerState {
		return {
			running: false,
			pid: 0,
			port: port,
			dataDir: dataDir,
			logPath: logPath(serverDir),
			sharedServer: shared,
			debugMode: debug,
			profileDir: profDir
		};
	}

	static function canonicalizeDirNative(dir:String):String {
		final absRes = FilepathPkg.abs(dir);
		final absDir = absRes.value2 == null ? absRes.value1 : dir;
		final evalRes = FilepathPkg.evalSymlinks(absDir);
		return evalRes.value2 == null ? evalRes.value1 : absDir;
	}

	static function isManagedDoltProcessNative(pid:Int, doltDir:String):Bool {
		if (pid <= 1 || pid == OsPkg.getpid())
			return false;
		if (!isProcessAlive(pid))
			return false;
		final psOut = ExecPkg.command("ps", "-axo", "pid=,state=,command=").output();
		if (psOut.value2 != null)
			return false;
		final liveDoltPids = parseDoltProcessPids(BytesPkg.newBuffer(psOut.value1).stringValue());
		var matched = false;
		for (candidate in liveDoltPids) {
			if (candidate == pid) {
				matched = true;
				break;
			}
		}
		if (!matched)
			return false;
		return isProcessInDirNative(pid, canonicalizeDirNative(doltDir));
	}

	static function cleanupStateFiles(serverDir:String):Void {
		OsPkg.remove(FilepathPkg.join(serverDir, PID_FILE_NAME));
		OsPkg.remove(FilepathPkg.join(serverDir, PORT_FILE_NAME));
	}

	static function isProcessAlive(pid:Int):Bool {
		if (pid <= 1)
			return false;
		final found = OsPkg.findProcess(pid);
		if (found.value2 != null || found.value1 == null)
			return false;
		return found.value1.signal(SyscallPkg.signal(0)) == null;
	}

	static function gracefulStopProcess(pid:Int, timeoutSeconds:Float):Null<String> {
		if (pid <= 1 || pid == OsPkg.getpid())
			return 'refusing to signal protected PID ${pid}';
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
		if (pid <= 1 || pid == OsPkg.getpid())
			return false;
		final found = OsPkg.findProcess(pid);
		if (found.value2 != null || found.value1 == null)
			return false;
		return found.value1.signal(SyscallPkg.signal(9)) == null;
	}

	static function isProcessInDirNative(pid:Int, absDir:String):Bool {
		if (pid <= 1 || pid == OsPkg.getpid())
			return false;
		final expectedDir = canonicalizeDirNative(absDir);
		final out = ExecPkg.command("lsof", "-a", "-p", Std.string(pid), "-d", "cwd", "-Fn").output();
		if (out.value2 != null)
			return false;
		final raw = BytesPkg.newBuffer(out.value1).stringValue();
		if (lsofOutputMatchesDir(raw, expectedDir))
			return true;
		final want = stripTrailingSlash(expectedDir);
		for (line in raw.split("\n")) {
			if (StringTools.startsWith(line, "n")) {
				final cwd = goTrimSpace(line.substr(1));
				if (cwd != "" && stripTrailingSlash(canonicalizeDirNative(cwd)) == want)
					return true;
			}
		}
		return false;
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
private enum MetadataSetLoadOutcome {
	MetadataSetLoaded(fields:Map<String, String>, raw:Null<String>, fromLegacy:Bool);
	MetadataSetLoadFailed(message:String);
}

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

@:go.import("syscall")
@:go.package("syscall")
@:go.name("SysProcAttr")
@:go.struct
@:goNative
private extern class DoltSysProcAttr {
	public function new();

	@:go.name("Setpgid") public var setpgid:Bool;
}

@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
private extern class DoltExecCmd {
	@:go.name("Dir") public var dir:String;
	@:go.name("Stdout") public var stdoutFile:File;
	@:go.name("Stderr") public var stderrFile:File;
	@:go.name("SysProcAttr") public var sysProcAttr:DoltSysProcAttr;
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
