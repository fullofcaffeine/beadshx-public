package beadshx.store;

import beadshx.config.ConfigDrift.isFalsyBool;
import beadshx.config.ConfigDrift.testDatabaseRefusal;
import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.METADATA_CONFIG;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.DeprecatedServerPort;
import beadshx.config.DotEnv;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.bytes.Buffer;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue.decodeGoStruct;
import beadshx.store.ServerOpenRules.CIRCUIT_OPEN_ERROR;
import beadshx.store.ServerOpenRules.DEFAULT_DATABASE;
import beadshx.store.ServerOpenRules.DEFAULT_SERVER_PORT;
import beadshx.store.ServerOpenRules.DEFAULT_SERVER_USER;
import beadshx.store.ServerOpenRules.DEFAULT_SHARED_SERVER_PORT;
import beadshx.store.ServerOpenRules.ServerLifecycleMode;
import beadshx.store.ServerOpenRules.ServerPortSource;
import beadshx.store.ServerOpenRules.applyCentralServerDefaults;
import beadshx.store.ServerOpenRules.credentialsPermissionWarning;
import beadshx.store.ServerOpenRules.doltDataDirWarning;
import beadshx.store.ServerOpenRules.fnv64aHex;
import beadshx.store.ServerOpenRules.gatewayIdentityError;
import beadshx.store.ServerOpenRules.isExternalServerHost;
import beadshx.store.ServerOpenRules.parseCredentialOutput;
import beadshx.store.ServerOpenRules.parseCredentialsPassword;
import beadshx.store.ServerOpenRules.productionPortReasons;
import beadshx.store.ServerOpenRules.requireDoltBackendError;
import beadshx.store.ServerOpenRules.resolveServerHost;
import beadshx.store.ServerOpenRules.testModeProductionPortPanic;
import beadshx.store.ServerOpenRules.unreachableServerError;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;

/** Caller options mirroring `dolt.Config` inputs to `NewFromConfigWithOptions`. */
typedef ServerOpenOptions = {
	final readOnly:Bool;
	final disableAutoStart:Bool;
	final emitWarningsOnReachable:Bool;
}

/** Resolved Dolt SQL server connection credentials for maintenance operations such as stop-flush. */
typedef ResolvedServerCredentials = {
	final host:String;
	final port:Int;
	final user:String;
	final password:String;
	final tls:Bool;
}

/** Resolved Dolt SQL server connection settings after open checks pass. */
typedef ResolvedServerConfig = {
	final beadsDir:String;
	final path:String;
	final database:String;
	final host:String;
	final port:Int;
	final portSource:ServerPortSource;
	final portSharedServer:Bool;
	final socket:String;
	final user:String;
	final password:String;
	final tls:Bool;
	final gateway:Bool;
	final autoStart:Bool;
	final disableAutoStart:Bool;
}

/** Outcome of `ServerOpen.checkWorkspace` / `ServerOpen.preflightReadOnly`. */
enum ServerOpenOutcome {
	/** Every open check and the fail-fast dial probe passed; ready to open a MySQL session. */
	ServerOpenReachable(config:ResolvedServerConfig);

	/**
		Open failed before reaching SQL; `message` is the exact error text
		(already prefixed with `failed to open database: ` when the failure
		occurs inside `dolt.NewFromConfigWithOptions`, matching `readonlyfacade.openStore`).
	**/
	ServerOpenFailed(message:String);
}

private typedef ResolvedDefaultPort = {
	final port:Int;
	final source:ServerPortSource;
	final sharedServer:Bool;
}

private typedef CachedGatewayCredential = {
	final token:String;
	final expires:Time;
}

private enum GatewayCredentialOutcome {
	GatewayNotConfigured;
	GatewayToken(token:String);
	GatewayFailed(message:String);
}

/**
	Haxe port of upstream's read-only Dolt SQL server open checks and failure
	path (`internal/storage/dolt/open.go`, `store.go`, `gateway_credential.go`,
	`internal/doltserver/doltserver.go`, `internal/configfile/central_config.go`,
	`internal/configfile/credentials.go`).

	Why: every direct-server command runs `ValidateOpen` first, and every
	direct-server failure in the read-only profile happens in these checks
	(config/backend validation, central defaults, host/port/port-source
	resolution, gateway credentials, password/TLS lookup, test-mode and
	test-database firewalls, circuit breaker, socket-first/TCP-fallback, and
	the 500ms dial precheck). Owning them in Haxe serves all failing direct-
	server opens without calling `internal/beadshx/readonlyfacade`, and hands
	a resolved `ResolvedServerConfig` to the live MySQL session in
	`beadshx-93q9.6.7`.
**/
@:goNative
final class ServerOpen {
	static final gatewayCache = new Map<String, CachedGatewayCredential>();

	/**
		Runs the read-only server open checks for `beadsDir` (`ReadOnly: true`,
		`DisableAutoStart: true`). Warnings are buffered and emitted to stderr
		only when this call handles the failure, so reachability probes do not
		double-print deprecation or config warnings.
	**/
	public static function preflightReadOnly(beadsDir:String):ServerOpenOutcome {
		return checkWorkspace(beadsDir, {
			readOnly: true,
			disableAutoStart: true,
			emitWarningsOnReachable: false
		});
	}

	/**
		Full port of `readonlyfacade.openStore`'s server branch ->
		`dolt.NewFromConfigWithOptions` -> `applyResolvedConfig` -> `dolt.New`
		-> `applyConfigDefaults` -> `newServerMode` up to and including the
		fail-fast dial and handshake drain.
	**/
	public static function checkWorkspace(beadsDir:String, options:ServerOpenOptions):ServerOpenOutcome {
		final config = LayeredConfig.forWorkspace(beadsDir);
		final warnings = new Array<String>();
		final loadedDisk = loadWorkspaceMetadata(beadsDir);
		if (loadedDisk.error != null)
			return ServerOpenFailed(loadedDisk.error);
		final diskMetadata = loadedDisk.fields;
		final mergedMetadata = copyMap(diskMetadata);
		final backend = field(mergedMetadata, "backend");
		if (backend == "postgres" || backend == "mysql" || backend == "sqlite")
			return ServerOpenFailed('configured storage backend ${StrconvPkg.quote(backend)} cannot be opened as Dolt');

		final backendError = requireDoltBackendError(backend, value -> StrconvPkg.quote(value));
		if (backendError != null)
			return failWithWarnings(warnings, 'failed to open database: ${backendError}');

		applyCentralConfig(mergedMetadata, warnings);

		final path = ConfigProbes.doltDirectory(beadsDir, mergedMetadata);
		if (path == "")
			return failWithWarnings(warnings, "failed to open database: database path is required");

		final serverMode = doltServerMode(mergedMetadata, config);
		final doltDataDir = field(mergedMetadata, "dolt_data_dir");
		if (doltDataDir != "" && serverMode)
			warnings.push(doltDataDirWarning(doltDataDir));

		// Database name: BEADS_DOLT_SERVER_DATABASE > metadata.dolt_database > default "beads"
		// (fileCfg.GetDoltDatabase() always returns DefaultDoltDatabase when unset; if a direct
		// caller ever left Database empty, applyConfigDefaults falls back to FNV-64a in test mode
		// or DefaultDoltDatabase with a warning).
		var database = environmentValue("BEADS_DOLT_SERVER_DATABASE");
		if (database == "")
			database = field(mergedMetadata, "dolt_database");
		if (database == "")
			database = DEFAULT_DATABASE;

		final host = resolveServerHost(environmentValue("BEADS_DOLT_SERVER_HOST"), field(mergedMetadata, "dolt_server_host"), config.getString("dolt.host"));

		var socket = environmentValue("BEADS_DOLT_SERVER_SOCKET");
		if (socket == "")
			socket = field(mergedMetadata, "dolt_server_socket");

		// Step 1 of port resolution (`applyResolvedConfig` -> `doltserver.DefaultConfig`):
		// runs BEFORE `applyConfigDefaults`'s legacy `BEADS_DOLT_PORT` override so a deprecated
		// `dolt_server_port` in metadata.json still emits its warning when `BEADS_DOLT_SERVER_PORT`
		// is unset (matching upstream `deprecated-port-server`).
		final defaultPort = resolveDefaultPort(beadsDir, diskMetadata, config, warnings);
		var port = defaultPort.port;
		var portSource = defaultPort.source;
		final portSharedServer = defaultPort.sharedServer;

		// Gateway credential command (server / shared-server mode only, fail-closed).
		var user = "";
		var gateway = false;
		var disableAutoStart = options.disableAutoStart;
		if (serverMode || config.sharedServerMode()) {
			switch resolveGatewayCredential() {
				case GatewayNotConfigured:
				case GatewayToken(token):
					user = token;
					gateway = true;
					disableAutoStart = true;
				case GatewayFailed(message):
					return failWithWarnings(warnings, 'failed to open database: resolving dolt credential command: ${message}');
			}
		}
		if (user == "") {
			user = environmentValue("BEADS_DOLT_SERVER_USER");
			if (user == "")
				user = field(mergedMetadata, "dolt_server_user");
			if (user == "")
				user = DEFAULT_SERVER_USER;
		}

		// Password: BEADS_DOLT_PASSWORD > credentials file `[host:port]` (using DefaultConfig's port,
		// as `applyResolvedConfig` runs before `applyConfigDefaults`).
		var password = environmentValue("BEADS_DOLT_PASSWORD");
		if (password == "")
			password = lookupCredentialsPassword(host, port, warnings);

		final tlsEnv = environmentValue("BEADS_DOLT_SERVER_TLS");
		final tls = tlsEnv != "" ? (tlsEnv == "1" || tlsEnv.toLowerCase() == "true") : field(mergedMetadata, "dolt_server_tls") == "true";

		// `applyConfigDefaults` port override: BEADS_DOLT_SERVER_PORT > legacy BEADS_DOLT_PORT.
		var envPort = environmentValue("BEADS_DOLT_SERVER_PORT");
		if (envPort == "")
			envPort = environmentValue("BEADS_DOLT_PORT");
		if (envPort != "") {
			final parsed = StrconvPkg.atoi(envPort);
			if (parsed.value2 == null && parsed.value1 > 0) {
				port = parsed.value1;
				portSource = PortSourceEnv;
			}
		}

		// `applyConfigDefaults` BEADS_TEST_MODE=1 production-port guard: forces port 1.
		final testMode = environmentValue("BEADS_TEST_MODE") == "1";
		final testServer = environmentValue("BEADS_TEST_SERVER") == "1";
		if (testMode) {
			final reasons = productionPortReasons(port, beadsDir, testServer, environmentValue("BEADS_PRODUCTION_PORT"), readPortFile(beadsDir));
			if (port == 0 || reasons.length > 0)
				port = 1;
		}

		// Defense-in-depth hard guard in `dolt.New`.
		if (testMode) {
			final postReasons = productionPortReasons(port, beadsDir, testServer, environmentValue("BEADS_PRODUCTION_PORT"), readPortFile(beadsDir));
			if (postReasons.length > 0) {
				final guardAddr = socket != "" ? socket : NetPkg.joinHostPort(host, Std.string(port));
				throw testModeProductionPortPanic(database, path, guardAddr, port, postReasons);
			}
		}

		// Database-name firewall (`dolt.New`).
		final firewallAddr = socket != "" ? socket : NetPkg.joinHostPort(host, Std.string(port));
		final refusal = testDatabaseRefusal(database, firewallAddr, testServer, value -> StrconvPkg.quote(value));
		if (refusal != null)
			return failWithWarnings(warnings, 'failed to open database: ${refusal}');

		// Circuit breaker (`initializeServerCircuitBreaker` + `Allow`).
		var breaker:Null<ServerCircuitBreaker> = null;
		if (!disableAutoStart && !testMode) {
			ServerCircuitBreaker.cleanStaleFiles();
			breaker = ServerCircuitBreaker.maybeNew(host, port, database);
		}
		if (breaker != null && !breaker.allow())
			return failWithWarnings(warnings, 'failed to open database: ${CIRCUIT_OPEN_ERROR}');

		// Socket-first / TCP-fallback (`ResolveSocketTransport`).
		final bdDebugEnv = environmentValue("BD_DEBUG") != "";
		final debugActive = bdDebugEnv || ServerOpenRules.verboseLogging;
		final dialTimeout = TimePkg.parseDuration("500ms").value1;
		var socketFallbackDebug:Null<String> = null;
		socket = ServerProbe.resolveSocketTransport(socket, host, port, dialTimeout, line -> {
			if (debugActive)
				socketFallbackDebug = line;
		});

		// Fail-fast dial precheck (`newServerMode`).
		final network = socket != "" ? "unix" : "tcp";
		final addr = socket != "" ? socket : NetPkg.joinHostPort(host, Std.string(port));
		final dialed = NetPkg.dialTimeout(network, addr, dialTimeout);
		final dialError = dialed.value2;
		if (dialError != null) {
			if (socketFallbackDebug != null)
				writeStderr(socketFallbackDebug);
			if (breaker != null)
				breaker.recordFailure();
			final autoStartDisabled = isFalsyBool(environmentValue("BEADS_DOLT_AUTO_START"))
				|| isFalsyBool(config.getString("dolt.auto-start"));
			final message = unreachableServerError(addr, dialError.text(), socket, host, port, false, autoStartDisabled);
			return failWithWarnings(warnings, 'failed to open database: ${message}');
		}

		// Drain MySQL handshake before closing so the server sees FIN, not RST.
		final conn = dialed.value1;
		if (conn != null)
			ServerProbe.drainAndCloseProbe(conn);
		if (breaker != null)
			breaker.recordSuccess();

		if (options.emitWarningsOnReachable) {
			flushWarnings(warnings);
			if (socketFallbackDebug != null)
				writeStderr(socketFallbackDebug);
		} else if (socketFallbackDebug != null && !bdDebugEnv && ServerOpenRules.verboseLogging) {
			// When a caller suppresses warnings on reachable probes, still emit the
			// socket fallback notice if --verbose alone enabled debug logging.
			writeStderr(socketFallbackDebug);
		}

		return ServerOpenReachable({
			beadsDir: beadsDir,
			path: path,
			database: database,
			host: host,
			port: port,
			portSource: portSource,
			portSharedServer: portSharedServer,
			socket: socket,
			user: user,
			password: password,
			tls: tls,
			gateway: gateway,
			autoStart: false,
			disableAutoStart: disableAutoStart
		});
	}

	/**
		Upstream `doltserver.DefaultConfig(beadsDir)` port-resolution chain
		(`internal/doltserver/doltserver.go:681-849`).
	**/
	public static function resolveDefaultPort(beadsDir:String, diskMetadata:Map<String, String>, config:LayeredConfig,
			warnings:Array<String>):ResolvedDefaultPort {
		var resolvedDir = beadsDir;
		var sharedMode = false;
		if (config.sharedServerMode()) {
			final shared = sharedServerPath();
			if (shared != "") {
				resolvedDir = shared;
				sharedMode = true;
			}
		}
		final dirMetadata = resolvedDir == beadsDir ? diskMetadata : loadMetadataQuietly(resolvedDir);
		final mode = resolveServerMode(dirMetadata, config);
		var first = walkPortSources(resolvedDir, dirMetadata, config, false, warnings);
		var port = first.port;
		var source = first.source;
		var portSharedServer = first.port > 0 ? sharedMode : false;

		if (port == 0 && config.sharedServerMode()) {
			port = DEFAULT_SHARED_SERVER_PORT;
			portSharedServer = true;
		}

		if (mode == ServerModeExternal) {
			final effectiveHost = resolveServerHost(environmentValue("BEADS_DOLT_SERVER_HOST"), field(dirMetadata, "dolt_server_host"),
				config.getString("dolt.host"));
			if (isExternalServerHost(effectiveHost)) {
				if (source != PortSourceEnv) {
					final legacy = goTrimSpace(environmentValue("BEADS_DOLT_PORT"));
					if (legacy != "") {
						final parsed = StrconvPkg.atoi(legacy);
						if (parsed.value2 == null && parsed.value1 > 0) {
							port = parsed.value1;
							source = PortSourceEnv;
						}
					}
				}
				if (source == PortSourcePortFile) {
					final retry = walkPortSources(resolvedDir, dirMetadata, config, true, warnings);
					port = retry.port;
					source = retry.source;
					portSharedServer = retry.port > 0 ? sharedMode : false;
				}
				if (port == 0) {
					port = DEFAULT_SERVER_PORT;
					source = PortSourceExternalHostDefault;
				}
			}
		}

		return {
			port: port,
			source: source,
			sharedServer: portSharedServer
		};
	}

	/** Upstream `doltserver.ResolveServerMode` (`internal/doltserver/servermode.go:61-112`). */
	public static function resolveServerMode(diskMetadata:Map<String, String>, config:LayeredConfig):ServerLifecycleMode {
		if (environmentValue("BEADS_DOLT_SERVER_MODE") == "1")
			return ServerModeExternal;
		if (config.sharedServerMode())
			return ServerModeExternal;
		final doltMode = field(diskMetadata, "dolt_mode");
		final metadataHost = field(diskMetadata, "dolt_server_host");
		if (config.hostImpliesServerMode(doltMode, metadataHost))
			return ServerModeExternal;
		if (doltMode != "" && doltMode.toLowerCase() == "embedded")
			return ServerModeEmbedded;
		final parsedPort = StrconvPkg.atoi(field(diskMetadata, "dolt_server_port"));
		if (parsedPort.value2 == null && parsedPort.value1 > 0)
			return ServerModeExternal;
		return ServerModeOwned;
	}

	/**
		Resolves layered Dolt SQL server connection credentials (`host`, `port`,
		`user`, `password`, `tls`) for maintenance operations such as stop-flush,
		covering process env, `.beads/.env`, central config, `metadata.json`,
		`config.yaml` (`dolt.host`, `dolt.user`, `dolt.tls`), and the credentials
		file (`$BEADS_CREDENTIALS_FILE` or `~/.config/beads/credentials`).

		@param beadsDir Resolved `.beads` workspace directory.
		@param portOverride Explicit runtime port (e.g. from running server state), or `0` to resolve from config.
		@param warnings Optional sink array receiving non-fatal config/credential warnings.
		@return Resolved connection credentials.
	**/
	public static function resolveConnectionCredentials(beadsDir:String, portOverride:Int = 0, ?warnings:Array<String>):ResolvedServerCredentials {
		var warnList = new Array<String>();
		if (warnings != null)
			warnList = warnings;
		final dotEnv = readDotEnvQuiet(beadsDir);
		final config = LayeredConfig.forWorkspace(beadsDir);
		final diskMetadata = loadWorkspaceMetadataQuiet(beadsDir);
		final mergedMetadata = copyMap(diskMetadata);
		applyCentralConfigWithPath(mergedMetadata, envOrDotEnv("BEADS_CENTRAL_CONFIG", dotEnv), warnList);

		final host = resolveServerHost(envOrDotEnv("BEADS_DOLT_SERVER_HOST", dotEnv), field(mergedMetadata, "dolt_server_host"), config.getString("dolt.host"));

		var port = portOverride;
		if (port <= 0) {
			final resolvedPort = resolveDefaultPort(beadsDir, diskMetadata, config, warnList);
			port = resolvedPort.port;
		}
		if (port <= 0) {
			var envPort = envOrDotEnv("BEADS_DOLT_SERVER_PORT", dotEnv);
			if (envPort == "")
				envPort = envOrDotEnv("BEADS_DOLT_PORT", dotEnv);
			if (envPort != "") {
				final parsed = StrconvPkg.atoi(envPort);
				if (parsed.value2 == null && parsed.value1 > 0)
					port = parsed.value1;
			}
		}
		if (port <= 0)
			port = DEFAULT_SERVER_PORT;

		var user = envOrDotEnv("BEADS_DOLT_SERVER_USER", dotEnv);
		if (user == "")
			user = field(mergedMetadata, "dolt_server_user");
		if (user == "")
			user = config.getString("dolt.user");
		if (user == "")
			user = DEFAULT_SERVER_USER;

		var password = envOrDotEnv("BEADS_DOLT_PASSWORD", dotEnv);
		if (password == "")
			password = lookupCredentialsPasswordWithPath(envOrDotEnv("BEADS_CREDENTIALS_FILE", dotEnv), host, port, warnList);

		final tlsEnv = envOrDotEnv("BEADS_DOLT_SERVER_TLS", dotEnv);
		var tls = false;
		if (tlsEnv != "") {
			tls = tlsEnv == "1" || tlsEnv.toLowerCase() == "true";
		} else {
			final metaTls = field(mergedMetadata, "dolt_server_tls");
			if (metaTls != "") {
				tls = metaTls == "true";
			} else {
				final yamlTls = goTrimSpace(config.getString("dolt.tls")).toLowerCase();
				tls = yamlTls == "1" || yamlTls == "true";
			}
		}

		return {
			host: host,
			port: port,
			user: user,
			password: password,
			tls: tls
		};
	}

	/**
		Derives an isolated test database name from `path` in `BEADS_TEST_MODE=1`
		(`internal/storage/dolt/store.go:1381-1388`), exposed for callers and tests.
	**/
	public static function testModeDatabaseName(path:String):String {
		return 'testdb_${fnv64aHex(path)}';
	}

	static function walkPortSources(beadsDir:String, metadata:Map<String, String>, config:LayeredConfig, skipPortFile:Bool,
			warnings:Array<String>):{port:Int, source:ServerPortSource} {
		// 1. BEADS_DOLT_SERVER_PORT (any Atoi-parseable integer stops the walk, including <= 0).
		final envPort = environmentValue("BEADS_DOLT_SERVER_PORT");
		if (envPort != "") {
			final parsed = StrconvPkg.atoi(envPort);
			if (parsed.value2 == null)
				return {port: parsed.value1, source: PortSourceEnv};
		}
		// 2. .beads/dolt-server.port (skipped when discarding local port file for a remote host).
		if (!skipPortFile) {
			final filePort = readPortFile(beadsDir);
			if (filePort > 0)
				return {port: filePort, source: PortSourcePortFile};
		}
		// 3. Dolt server's own config.yaml (listener.port) in the dolt data directory.
		final doltYamlPort = DoltConfigPort.read(ConfigProbes.doltDirectory(beadsDir, metadata));
		if (doltYamlPort > 0)
			return {port: doltYamlPort, source: PortSourceDoltConfigYaml};
		// 4. Beads config.yaml / global config (dolt.port).
		final yamlPortText = config.getString("dolt.port");
		if (yamlPortText != "") {
			final parsed = StrconvPkg.atoi(yamlPortText);
			if (parsed.value2 == null && parsed.value1 > 0)
				return {port: parsed.value1, source: PortSourceConfigYaml};
		}
		// 5. Deprecated metadata.json dolt_server_port fallback.
		final metaPortText = field(metadata, "dolt_server_port");
		if (metaPortText != "") {
			final parsed = StrconvPkg.atoi(metaPortText);
			if (parsed.value2 == null && parsed.value1 > 0) {
				warnings.push(DeprecatedServerPort.WARNING);
				return {port: parsed.value1, source: PortSourceMetadataJSON};
			}
		}
		return {port: 0, source: PortSourceUnset};
	}

	static function readPortFile(beadsDir:String):Int {
		final read = OsPkg.readFile(FilepathPkg.join(beadsDir, "dolt-server.port"));
		if (read.value2 != null)
			return 0;
		final parsed = StrconvPkg.atoi(goTrimSpace(BytesPkg.newBuffer(read.value1).stringValue()));
		return parsed.value2 == null && parsed.value1 > 0 ? parsed.value1 : 0;
	}

	static function sharedServerPath():String {
		final overrideDir = environmentValue("BEADS_SHARED_SERVER_DIR");
		if (overrideDir != "")
			return overrideDir;
		final home = OsPkg.userHomeDir();
		return home.value2 == null ? FilepathPkg.join(home.value1, ".beads", "shared-server") : "";
	}

	static function loadWorkspaceMetadata(beadsDir:String):{fields:Map<String, String>, error:Null<String>} {
		return switch readMetadataFields(beadsDir) {
			case MetadataAbsent:
				final defaults = new Map<String, String>();
				defaults.set("database", "beads.db");
				{fields: defaults, error: null};
			case MetadataFields(fields):
				{fields: fields, error: null};
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				legacy == null ? {fields: new Map(), error: "loading config: parsing legacy config"} : {fields: legacy, error: null};
			case MetadataFieldsUndecodable(message):
				{fields: new Map(), error: 'loading config: parsing config: ${message}'};
			case MetadataFieldsUnsupported:
				{fields: new Map(), error: "loading config: parsing config"};
		};
	}

	static function loadMetadataQuietly(beadsDir:String):Map<String, String> {
		if (OsPkg.stat(FilepathPkg.join(beadsDir, "metadata.json")).value2 != null)
			return new Map<String, String>();
		return switch readMetadataFields(beadsDir) {
			case MetadataFields(fields): fields;
			case MetadataAbsent | MetadataFieldsLegacyOnly | MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported: new Map<String, String>();
		};
	}

	static function loadWorkspaceMetadataQuiet(beadsDir:String):Map<String, String> {
		return switch readMetadataFields(beadsDir) {
			case MetadataFields(fields): fields;
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				if (legacy != null)
					return legacy;
				new Map<String, String>();
			case MetadataAbsent | MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported:
				new Map<String, String>();
		};
	}

	static function readDotEnvQuiet(beadsDir:String):Null<Map<String, String>> {
		if (beadsDir == "")
			return null;
		final path = FilepathPkg.join(beadsDir, ".env");
		if (OsPkg.stat(path).value2 != null)
			return null;
		return DotEnv.read(path, name -> {
			if (name == "BEADS_DIR")
				return beadsDir;
			return Sys.getEnv(name);
		});
	}

	static function envOrDotEnv(key:String, dotEnv:Null<Map<String, String>>):String {
		final fromEnv = environmentValue(key);
		if (fromEnv != "")
			return fromEnv;
		if (dotEnv != null) {
			final fromFile = dotEnv.get(key);
			if (fromFile != null)
				return fromFile;
		}
		return "";
	}

	static function applyCentralConfig(project:Map<String, String>, warnings:Array<String>):Void {
		applyCentralConfigWithPath(project, environmentValue("BEADS_CENTRAL_CONFIG"), warnings);
	}

	static function applyCentralConfigWithPath(project:Map<String, String>, overridePath:String, warnings:Array<String>):Void {
		var centralPath = overridePath;
		if (centralPath == "")
			centralPath = defaultCentralConfigPath();
		if (centralPath == "")
			return;
		final read = OsPkg.readFile(centralPath);
		final readErr = read.value2;
		if (readErr != null) {
			if (!OsPkg.isNotExist(readErr))
				warnings.push('Warning: failed to load central config ${centralPath}: reading central config: ${readErr.text()}\n');
			return;
		}
		switch decodeGoStruct(BytesPkg.newBuffer(read.value1).stringValue(), METADATA_CONFIG) {
			case GoJsonDecoded(central):
				applyCentralServerDefaults(project, central);
			case GoJsonFailed(message):
				warnings.push('Warning: failed to load central config ${centralPath}: parsing central config ${centralPath}: ${message}\n');
			case GoJsonUnsupported:
				warnings.push('Warning: failed to load central config ${centralPath}: parsing central config ${centralPath}\n');
		}
	}

	static function defaultCentralConfigPath():String {
		if (Sys.systemName() == "Windows") {
			final appdata = environmentValue("APPDATA");
			if (appdata != "")
				return FilepathPkg.join(appdata, "beads", "server.json");
		}
		final home = OsPkg.userHomeDir();
		return home.value2 == null ? FilepathPkg.join(home.value1, ".config", "beads", "server.json") : "";
	}

	static function lookupCredentialsPassword(host:String, port:Int, warnings:Array<String>):String {
		return lookupCredentialsPasswordWithPath(environmentValue("BEADS_CREDENTIALS_FILE"), host, port, warnings);
	}

	static function lookupCredentialsPasswordWithPath(overridePath:String, host:String, port:Int, warnings:Array<String>):String {
		var credPath = overridePath;
		if (credPath == "")
			credPath = defaultCredentialsPath();
		if (credPath == "")
			return "";
		final read = OsPkg.readFile(credPath);
		if (read.value2 != null)
			return "";
		if (Sys.systemName() != "Windows") {
			final stat = OsPkg.stat(credPath);
			if (stat.value2 == null && stat.value1 != null) {
				final warning = credentialsPermissionWarning(credPath, stat.value1.mode().perm().toString());
				if (warning != null)
					warnings.push(warning);
			}
		}
		return parseCredentialsPassword(BytesPkg.newBuffer(read.value1).stringValue(), '${host}:${port}');
	}

	static function defaultCredentialsPath():String {
		if (Sys.systemName() == "Windows") {
			final appdata = environmentValue("APPDATA");
			if (appdata != "")
				return FilepathPkg.join(appdata, "beads", "credentials");
		}
		final home = OsPkg.userHomeDir();
		return home.value2 == null ? FilepathPkg.join(home.value1, ".config", "beads", "credentials") : "";
	}

	static function resolveGatewayCredential():GatewayCredentialOutcome {
		final command = environmentValue("BEADS_DOLT_CREDENTIAL_COMMAND");
		if (command == "")
			return GatewayNotConfigured;
		final now = TimePkg.now();
		final skew = TimePkg.parseDuration("-10s").value1;
		final cached = gatewayCache.get(command);
		if (cached != null && now.before(cached.expires.add(skew))) {
			final bad = gatewayIdentityError(cached.token, "BEADS_DOLT_CREDENTIAL_COMMAND");
			return bad != null ? GatewayFailed(bad) : GatewayToken(cached.token);
		}
		final timeout = TimePkg.parseDuration("30s").value1;
		final timed = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final cmd = Sys.systemName() == "Windows" ? ExecPkg.commandContext(timed.context, "cmd.exe", "/C",
			command) : ExecPkg.commandContext(timed.context, "sh", "-c", command);
		final stdout = new Buffer();
		final stderr = new Buffer();
		cmd.stdout = stdout;
		cmd.stderr = stderr;
		final runError = cmd.run();
		timed.cancel();
		if (runError != null) {
			final errText = goTrimSpace(stderr.stringValue());
			return
				GatewayFailed(errText != "" ? 'credential command failed: ${runError.toString()}: ${errText}' : 'credential command failed: ${runError.toString()}');
		}
		return switch parseCredentialOutput(stdout.stringValue()) {
			case CredentialParseFailed(message):
				GatewayFailed(message);
			case CredentialParsed(token, _, expirationTimestamp, expiresInSeconds):
				final bad = gatewayIdentityError(token, "BEADS_DOLT_CREDENTIAL_COMMAND");
				if (bad != null)
					return GatewayFailed(bad);
				var expires:Null<Time> = null;
				if (expirationTimestamp != "") {
					final parsed = TimePkg.parse("2006-01-02T15:04:05Z07:00", expirationTimestamp);
					if (parsed.value2 == null)
						expires = parsed.value1;
				} else if (expiresInSeconds > 0) {
					final span = TimePkg.parseDuration('${expiresInSeconds}s');
					if (span.value2 == null)
						expires = TimePkg.now().add(span.value1);
				}
				if (expires == null)
					expires = now.add(TimePkg.parseDuration("60s").value1);
				gatewayCache.set(command, {token: token, expires: expires});
				GatewayToken(token);
		};
	}

	static function failWithWarnings(warnings:Array<String>, message:String):ServerOpenOutcome {
		flushWarnings(warnings);
		return ServerOpenFailed(message);
	}

	static function flushWarnings(warnings:Array<String>):Void {
		for (warning in warnings)
			writeStderr(warning);
	}

	static function writeStderr(text:String):Void {
		final stream = OsPkg.stderr;
		if (stream != null && text != "")
			stream.writeString(text);
	}

	static function copyMap(source:Map<String, String>):Map<String, String> {
		final copy = new Map<String, String>();
		for (key => value in source)
			copy.set(key, value);
		return copy;
	}

	static function field(fields:Map<String, String>, tag:String):String {
		final value = fields.get(tag);
		return value == null ? "" : value;
	}
}
