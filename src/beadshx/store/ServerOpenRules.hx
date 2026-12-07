package beadshx.store;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue.GoJsonFieldKind;
import beadshx.store.JsonValue.GoJsonStruct;
import beadshx.store.JsonValue.decodeGoStruct;
import haxe.Int64;
import haxe.io.Bytes;

/**
	Which step of upstream doltserver's port-resolution precedence chain
	produced the server port (`internal/doltserver/doltserver.go:624-666`).
**/
enum ServerPortSource {
	/** No source resolved a port (port 0). */
	PortSourceUnset;

	/** `BEADS_DOLT_SERVER_PORT` or legacy `BEADS_DOLT_PORT`. */
	PortSourceEnv;

	/** The gitignored `.beads/dolt-server.port` bookkeeping file. */
	PortSourcePortFile;

	/** Dolt's own `config.yaml` (`listener.port`) in the dolt data directory. */
	PortSourceDoltConfigYaml;

	/** Beads' project or global `config.yaml` (`dolt.port`). */
	PortSourceConfigYaml;

	/** The deprecated `metadata.json` `dolt_server_port` fallback. */
	PortSourceMetadataJSON;

	/** Default port 3307 assumed for a host-inferred external server when no source resolved. */
	PortSourceExternalHostDefault;
}

/**
	Who owns and manages the `dolt sql-server` lifecycle
	(`internal/doltserver/servermode.go`).
**/
enum ServerLifecycleMode {
	ServerModeOwned;
	ServerModeExternal;
	ServerModeEmbedded;
}

/** Parsed stdout of a `BEADS_DOLT_CREDENTIAL_COMMAND` helper (`internal/creds/command.go`). */
enum CredentialParseResult {
	CredentialParsed(token:String, username:String, expirationTimestamp:String, expiresInSeconds:Int);
	CredentialParseFailed(message:String);
}

/** Decoded shared circuit-breaker state (`internal/storage/dolt/circuit.go`). */
typedef CircuitStateRecord = {
	final state:String;
	final failures:Int;
	final firstFailure:String;
	final lastFailure:String;
	final trippedAt:String;
}

/**
	Pure Haxe rules for upstream's Dolt SQL server open checks, config
	precedence, credential parsing, test-mode guards, unreachable-server hints
	and circuit-breaker state encoding.

	Why: keeping the parsing, precedence and formatting rules pure lets fast
	interpreter tests verify every branch alongside native Go dial and file
	tests, without duplicating upstream's error wording.
**/
final class ServerOpenRules {
	/** Default Dolt SQL server host (`configfile.DefaultDoltServerHost`). */
	public static inline final DEFAULT_SERVER_HOST = "127.0.0.1";

	/** Default Dolt SQL server port (`configfile.DefaultDoltServerPort`, `dolt.DefaultSQLPort`). */
	public static inline final DEFAULT_SERVER_PORT = 3307;

	/** Default shared-server port (`doltserver.DefaultSharedServerPort`). */
	public static inline final DEFAULT_SHARED_SERVER_PORT = 3308;

	/** Default MySQL user (`configfile.DefaultDoltServerUser`). */
	public static inline final DEFAULT_SERVER_USER = "root";

	/** Default Dolt SQL database (`configfile.DefaultDoltDatabase`). */
	public static inline final DEFAULT_DATABASE = "beads";

	/** Circuit breaker states (`internal/storage/dolt/circuit.go`). */
	public static inline final CIRCUIT_CLOSED = "closed";

	public static inline final CIRCUIT_OPEN = "open";
	public static inline final CIRCUIT_HALF_OPEN = "half-open";

	/** Consecutive failures in the failure window needed to trip the breaker. */
	public static inline final CIRCUIT_FAILURE_THRESHOLD = 5;

	/** Upstream `dolt.ErrCircuitOpen` wording (`cooldown 5s`). */
	public static inline final CIRCUIT_OPEN_ERROR = "dolt circuit breaker is open: server appears down, failing fast (cooldown 5s)";

	/**
		Process-scoped `--verbose` flag mirrored from `Application` so server
		transport probes emit upstream's `debug.Logf` lines under `--verbose`
		as well as `BD_DEBUG`.
	**/
	public static var verboseLogging:Bool = false;

	/** Schema for `internal/creds/command.go`'s `execCredential` JSON envelope. */
	static final EXEC_CREDENTIAL_SCHEMA:GoJsonStruct = {
		packageName: "creds",
		name: "execCredential",
		fields: [
			{tag: "token", kind: GoStringField},
			{tag: "access_token", kind: GoStringField},
			{tag: "username", kind: GoStringField},
			{tag: "expirationTimestamp", kind: GoStringField},
			{tag: "expires_in", kind: GoIntField}
		]
	};

	/** Schema for `internal/storage/dolt/circuit.go`'s `circuitState` JSON file. */
	static final CIRCUIT_STATE_SCHEMA:GoJsonStruct = {
		packageName: "dolt",
		name: "circuitState",
		fields: [
			{tag: "state", kind: GoStringField},
			{tag: "failures", kind: GoIntField},
			{tag: "first_failure", kind: GoStringField},
			{tag: "last_failure", kind: GoStringField},
			{tag: "tripped_at", kind: GoStringField}
		]
	};

	static inline final REMOVED_BACKEND_RATIONALE = "direct support for general-purpose server databases was rolled back to keep Beads simple and resource-light";
	static inline final REMOVED_SQLITE_RATIONALE = "the SQLite backend was rolled back to consolidate storage on a single engine and dialect and keep Beads simple and robust";
	static inline final BACKEND_NOT_OPENED_GUARANTEE = "no storage database was opened or modified";

	/** Wire label matching `doltserver.PortSource` string values. */
	public static function portSourceName(source:ServerPortSource):String {
		return switch source {
			case PortSourceUnset: "";
			case PortSourceEnv: "env";
			case PortSourcePortFile: "port_file";
			case PortSourceDoltConfigYaml: "dolt_config_yaml";
			case PortSourceConfigYaml: "config_yaml";
			case PortSourceMetadataJSON: "metadata_json";
			case PortSourceExternalHostDefault: "external_host_default";
		};
	}

	/** Upstream `PortSource.IsAuthoritative` (`internal/doltserver/doltserver.go:659`). */
	public static function isAuthoritativePortSource(source:ServerPortSource):Bool {
		return switch source {
			case PortSourceEnv | PortSourceDoltConfigYaml | PortSourceConfigYaml | PortSourceMetadataJSON: true;
			case PortSourceUnset | PortSourcePortFile | PortSourceExternalHostDefault: false;
		};
	}

	/**
		Upstream `dolt.requireDoltBackend` (`internal/storage/dolt/open.go:55-68`):
		returns the refusal text when `backend` cannot be opened as Dolt, or null.
	**/
	public static function requireDoltBackendError(backend:String, quote:String->String):Null<String> {
		if (backend == "postgres" || backend == "mysql" || backend == "sqlite") {
			final rationale = backend == "sqlite" ? REMOVED_SQLITE_RATIONALE : REMOVED_BACKEND_RATIONALE;
			final detail = '${rationale}; the configured ${backend} database was not opened or modified; '
				+
				'export it with a bd version that supports ${backend}, then follow bd help init-safety to reinitialize with Dolt and import the exported data';
			return 'configured storage backend ${quote(backend)} is no longer supported and cannot be opened as Dolt: ${detail}';
		}
		if (backend != "" && backend != "dolt")
			return
				'configured storage backend ${quote(backend)} in metadata.json is not recognized and cannot be opened as Dolt; ${BACKEND_NOT_OPENED_GUARANTEE}';
		return null;
	}

	/**
		Upstream `configfile.ApplyCentralDefaults` (`internal/configfile/central_config.go:59-86`):
		fills zero-valued server connection fields in `project` from `central`.
	**/
	public static function applyCentralServerDefaults(project:Map<String, String>, central:Null<Map<String, String>>):Void {
		if (central == null)
			return;
		if (field(project, "dolt_mode") == "" && field(central, "dolt_mode") != "")
			project.set("dolt_mode", field(central, "dolt_mode"));
		if (field(project, "dolt_server_host") == "" && field(central, "dolt_server_host") != "")
			project.set("dolt_server_host", field(central, "dolt_server_host"));
		final projectPort = field(project, "dolt_server_port");
		final centralPort = field(central, "dolt_server_port");
		if ((projectPort == "" || projectPort == "0") && centralPort != "" && centralPort != "0")
			project.set("dolt_server_port", centralPort);
		if (field(project, "dolt_server_user") == "" && field(central, "dolt_server_user") != "")
			project.set("dolt_server_user", field(central, "dolt_server_user"));
		if (field(project, "dolt_server_tls") != "true" && field(central, "dolt_server_tls") == "true")
			project.set("dolt_server_tls", "true");
	}

	/**
		Upstream `dolt.isLocalHost` (`internal/storage/dolt/store.go:2108`):
		exact host match for local auto-start eligibility.
	**/
	public static function isLocalHostExact(host:String):Bool {
		return host == "" || host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]";
	}

	/**
		Upstream `dolt.isExternalServerHost` and `configfile.IsLocalHostString`
		(`internal/storage/dolt/store.go:2122`): case- and whitespace-normalized,
		treating `0.0.0.0` as local.
	**/
	public static function isExternalServerHost(host:String):Bool {
		return !["", "localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"].contains(goTrimSpace(host).toLowerCase());
	}

	/**
		Upstream `configfile.GetDoltServerHost`:
		`BEADS_DOLT_SERVER_HOST` > `metadata.dolt_server_host` > `dolt.host` > `127.0.0.1`.
	**/
	public static function resolveServerHost(envHost:String, metadataHost:String, yamlHost:String):String {
		if (envHost != "")
			return envHost;
		if (metadataHost != "")
			return metadataHost;
		if (yamlHost != "")
			return yamlHost;
		return DEFAULT_SERVER_HOST;
	}

	/**
		Upstream `open.go:236-239` warning when `dolt_data_dir` is set in
		`metadata.json` while Dolt runs in server mode.
	**/
	public static function doltDataDirWarning(dataDir:String):String {
		return 'Warning: dolt_data_dir is set (${dataDir}) but Dolt is in server mode.\n'
			+ "In server mode, data-dir does not control which database is used.\n"
			+ "This may cause commands to operate on the wrong database.\n"
			+ "Fix: bd dolt set data-dir ''   (clear the data-dir setting)\n\n";
	}

	/**
		Upstream `fnv.New64a()` rendered as lowercase hex without leading zeros,
		matching `fmt.Sprintf("testdb_%x", h.Sum64())` (`internal/storage/dolt/store.go:1385-1387`).
	**/
	public static function fnv64aHex(input:String):String {
		final bytes = Bytes.ofString(input);
		final prime = Int64.make(0x00000100, 0x000001b3);
		var hash = Int64.make(0xcbf29ce4, 0x84222325);
		for (index in 0...bytes.length) {
			hash = Int64.xor(hash, Int64.ofInt(bytes.get(index)));
			hash = Int64.mul(hash, prime);
		}
		final hexDigits = "0123456789abcdef";
		final buffer = new StringBuf();
		var started = false;
		for (word in [hash.high, hash.low]) {
			var shift = 28;
			while (shift >= 0) {
				final nibble = (word >>> shift) & 0xf;
				if (nibble != 0 || started) {
					buffer.addChar(hexDigits.charCodeAt(nibble));
					started = true;
				}
				shift -= 4;
			}
		}
		return started ? buffer.toString() : "0";
	}

	/**
		Upstream `configfile.readPasswordFromFile` (`internal/configfile/credentials.go:56-102`):
		INI-style `[host:port]` section lookup with `#` inline comments stripped.
	**/
	public static function parseCredentialsPassword(content:String, sectionKey:String):String {
		final lines = content.split("\n");
		var inSection = false;
		for (raw in lines) {
			var line = goTrimSpace(raw);
			final comment = line.indexOf("#");
			if (comment >= 0)
				line = goTrimSpace(line.substr(0, comment));
			if (line == "")
				continue;
			if (StringTools.startsWith(line, "[") && StringTools.endsWith(line, "]")) {
				final section = line.substr(1, line.length - 2);
				if (section == sectionKey)
					inSection = true;
				else if (inSection)
					break;
				continue;
			}
			if (inSection) {
				final eq = line.indexOf("=");
				if (eq >= 0 && goTrimSpace(line.substr(0, eq)) == "password")
					return goTrimSpace(line.substr(eq + 1));
			}
		}
		return "";
	}

	/**
		Upstream `configfile.warnIfInsecurePermissions` (`internal/configfile/credentials_unix.go:12-22`):
		returns the warning when group or other bits are set, or null.
	**/
	public static function credentialsPermissionWarning(path:String, permissions:String):Null<String> {
		var mode = 0;
		for (index in 1...10)
			mode = (mode << 1) | (permissions.charAt(index) == "-" ? 0 : 1);
		if ((mode & 63) == 0)
			return null;
		final octal = '0${mode >> 6}${(mode >> 3) & 7}${mode & 7}';
		return 'WARNING: credentials file ${path} has overly permissive permissions (${octal}).\n' + 'Consider running: chmod 600 ${path}\n';
	}

	/**
		Upstream `creds.parseCredential` (`internal/creds/command.go:144-178`):
		reads either a JSON `{token|access_token, username, expirationTimestamp, expires_in}`
		envelope or a bare token without whitespace.
	**/
	public static function parseCredentialOutput(raw:String):CredentialParseResult {
		final trimmed = goTrimSpace(raw);
		if (trimmed == "")
			return CredentialParseFailed("credential command produced no output");
		if (StringTools.startsWith(trimmed, "{")) {
			return switch decodeGoStruct(trimmed, EXEC_CREDENTIAL_SCHEMA) {
				case GoJsonDecoded(fields):
					var token = field(fields, "token");
					if (token == "")
						token = field(fields, "access_token");
					if (token == "")
						return CredentialParseFailed("credential command JSON has no token/access_token field");
					final expiresIn = Std.parseInt(field(fields, "expires_in"));
					CredentialParsed(token, field(fields, "username"), field(fields, "expirationTimestamp"), expiresIn == null ? 0 : expiresIn);
				case GoJsonFailed(message):
					CredentialParseFailed('credential command returned unparseable JSON: ${message}');
				case GoJsonUnsupported:
					CredentialParseFailed("credential command returned unparseable JSON");
			};
		}
		for (ch in [" ", "\t", "\r", "\n"])
			if (trimmed.indexOf(ch) >= 0)
				return
					CredentialParseFailed("credential command output is not a bare token (contains whitespace); expected a token or a JSON {token,expirationTimestamp} envelope");
		return CredentialParsed(trimmed, "", "", 0);
	}

	/**
		Upstream `ApplyGatewayCredential` DSN safety check (`internal/storage/dolt/gateway_credential.go:53-55`):
		refuses tokens containing `:`, `@`, or `/`.
	**/
	public static function gatewayIdentityError(token:String, source:String):Null<String> {
		if (token.indexOf(":") >= 0 || token.indexOf("@") >= 0 || token.indexOf("/") >= 0)
			return 'dolt: credential from ${source} contains a character (:, @, or /) that cannot be placed in the connection username';
		return null;
	}

	/**
		Upstream `dolt.productionPortReasons` (`internal/storage/dolt/store.go:130-156`):
		labels every rule flagging `port` as a production port.
	**/
	public static function productionPortReasons(port:Int, beadsDir:String, testServer:Bool, envProductionPort:String, portFilePort:Int):Array<String> {
		final reasons = new Array<String>();
		if (port <= 0)
			return reasons;
		if (port == DEFAULT_SERVER_PORT)
			reasons.push('port ${port} == DefaultSQLPort');
		if (testServer)
			return reasons;
		if (envProductionPort != "") {
			final parsed = parseStrictDecimalInt(envProductionPort);
			if (parsed != null && parsed > 0 && parsed == port)
				reasons.push('BEADS_PRODUCTION_PORT=${parsed} matches');
		}
		if (beadsDir != "" && portFilePort > 0 && portFilePort == port)
			reasons.push('${beadsDir}/dolt-server.port contains ${portFilePort}');
		return reasons;
	}

	/**
		Upstream `buildTestModeProductionPortPanic` (`internal/storage/dolt/store.go:1563-1605`).
	**/
	public static function testModeProductionPortPanic(database:String, path:String, addr:String, port:Int, reasons:Array<String>):String {
		final effectiveReasons = reasons.length > 0 ? reasons : ["production-port heuristic matched"];
		final rules = new StringBuf();
		for (reason in effectiveReasons)
			rules.add('    - ${reason}\n');
		final fixLines = new StringBuf();
		fixLines.add("    - point BEADS_DOLT_SERVER_PORT at a non-production port (test server)\n");
		fixLines.add("    - or use test helpers in internal/storage/dolt/testserver\n");
		if (port != DEFAULT_SERVER_PORT)
			fixLines.add("    - or set BEADS_TEST_SERVER=1 on the spawned test server's env\n");
		return 'refusing to connect: BEADS_TEST_MODE=1 but resolved server port is production\n\n'
			+ '  database: ${database}\n'
			+ '  path:     ${path}\n'
			+ '  server:   ${addr}\n'
			+ '  detected as production via:\n'
			+ rules.toString()
			+ '  fix:\n'
			+ fixLines.toString();
	}

	/**
		Upstream `newServerMode` unreachable-server error with all four hint
		branches (`internal/storage/dolt/store.go:1826-1851`).
	**/
	public static function unreachableServerError(addr:String, dialErr:String, socket:String, host:String, port:Int, autoStart:Bool,
			autoStartDisabled:Bool):String {
		final hint = if (socket != "") {'The Dolt server is not listening on socket ${socket}.\n'
			+ "Ensure the server is started with --socket:\n"
			+ '  dolt sql-server --socket ${socket}\n'
			+ "Auto-start is not supported in socket mode.";
		} else if (isExternalServerHost(host)) {
			'Configured Dolt server at ${host}:${port} is unreachable.\n' + "Verify the external server is running and reachable from this host:\n" +
			'  nc -zv ${host} ${port}  # or curl ${host}:${port} for an HTTP-style check';
		} else if (!autoStart && autoStartDisabled) {
			"Dolt server auto-start is disabled (dolt.auto-start: false).\n" + "Start the server manually:\n  bd dolt start";
		} else {
			"The Dolt server may not be running. Try:\n  bd dolt start";
		};
		return 'Dolt server unreachable at ${addr}: ${dialErr}\n\n${hint}';
	}

	/**
		Upstream `newCircuitBreaker` filename sanitization
		(`internal/storage/dolt/circuit.go:135-148`).
	**/
	public static function circuitBreakerFilename(host:String, port:Int, database:String):String {
		final safeHost = sanitizeBreakerToken(host);
		final safeDb = sanitizeBreakerToken(database);
		return safeDb != "" ? 'beads-dolt-circuit-${safeHost}-${port}-${safeDb}.json' : 'beads-dolt-circuit-${safeHost}-${port}.json';
	}

	/** Decodes a circuit-breaker state JSON file, or returns null when corrupt. */
	public static function decodeCircuitState(raw:String):Null<CircuitStateRecord> {
		return switch decodeGoStruct(raw, CIRCUIT_STATE_SCHEMA) {
			case GoJsonDecoded(fields):
				final stateName = field(fields, "state");
				final failures = Std.parseInt(field(fields, "failures"));
				{
					state: stateName == "" ? CIRCUIT_CLOSED : stateName,
					failures: failures == null ? 0 : failures,
					firstFailure: field(fields, "first_failure"),
					lastFailure: field(fields, "last_failure"),
					trippedAt: field(fields, "tripped_at")
				};
			case GoJsonFailed(_) | GoJsonUnsupported:
				null;
		};
	}

	/** Encodes a circuit-breaker state record as JSON matching Go's `circuitState` tags. */
	public static function encodeCircuitState(record:CircuitStateRecord):String {
		final parts = new Array<String>();
		parts.push('"state":"${escapeJsonString(record.state)}"');
		parts.push('"failures":${record.failures}');
		if (record.firstFailure != "")
			parts.push('"first_failure":"${escapeJsonString(record.firstFailure)}"');
		if (record.lastFailure != "")
			parts.push('"last_failure":"${escapeJsonString(record.lastFailure)}"');
		if (record.trippedAt != "")
			parts.push('"tripped_at":"${escapeJsonString(record.trippedAt)}"');
		return '{${parts.join(",")}}';
	}

	/**
		Upstream `dolt.isConnectionError` (`internal/storage/dolt/circuit.go:475-516`):
		returns true only for transport/disconnect errors, never for MySQL 1105.
	**/
	public static function isConnectionErrorMessage(message:String, isMysql1105:Bool):Bool {
		if (message == "" || isMysql1105)
			return false;
		final lower = message.toLowerCase();
		for (needle in [
			"connection refused",
			"connection reset",
			"broken pipe",
			"i/o timeout",
			"bad connection",
			"invalid connection",
			"lost connection",
			"gone away"
		])
			if (lower.indexOf(needle) >= 0)
				return true;
		return false;
	}

	/** Parses an exact base-10 signed integer as Go's `strconv.Atoi` does, or null. */
	public static function parseStrictDecimalInt(text:String):Null<Int> {
		if (text == "")
			return null;
		var index = 0;
		var sign = 1;
		final first = text.charAt(0);
		if (first == "-") {
			sign = -1;
			index = 1;
		} else if (first == "+") {
			index = 1;
		}
		if (index == text.length)
			return null;
		var value = 0;
		while (index < text.length) {
			final code = StringTools.fastCodeAt(text, index);
			if (code < "0".code || code > "9".code)
				return null;
			value = value * 10 + (code - "0".code);
			index++;
		}
		return sign * value;
	}

	static function sanitizeBreakerToken(value:String):String {
		return StringTools.replace(StringTools.replace(StringTools.replace(value, ".", "-"), ":", "-"), "/", "-");
	}

	static function escapeJsonString(value:String):String {
		return StringTools.replace(StringTools.replace(value, "\\", "\\\\"), "\"", "\\\"");
	}

	static function field(fields:Map<String, String>, tag:String):String {
		final value = fields.get(tag);
		return value == null ? "" : value;
	}
}
