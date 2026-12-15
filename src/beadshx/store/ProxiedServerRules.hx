package beadshx.store;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue.GoJsonDecode;
import beadshx.store.JsonValue.GoJsonFieldKind;
import beadshx.store.JsonValue.GoJsonStruct;
import beadshx.store.JsonValue.decodeGoStruct;
import haxe.crypto.Sha256;
import haxe.io.Bytes;

/** Pure rules and wire codecs for proxied-server topology, sidecar, pidfile, identity, and team-server checks. */
final PROXIED_DEFAULT_DATABASE = "beads";

final PROXIED_DEFAULT_USER = "root";
final PROXIED_EXTERNAL_PASSWORD_ENV = "BEADS_PROXIED_SERVER_EXTERNAL_PASSWORD";
final PROXIED_ROOT_PATH_ENV = "BEADS_PROXIED_SERVER_ROOT_PATH";
final PROXIED_SIDECAR_FILE = "proxied_server_client_info.json";
final PROXIED_PID_FILE = "proxy.pid";
final PROXIED_SECRET_FILE = "proxy.secret";
final PROXIED_SCHEMA_V2 = 2;
final PROXIED_KIND_PROXY = "db-proxy";
final PROXIED_MAX_IDENT_REPLY_BYTES = 4096;
final PROXIED_IDENT_NONCE_BYTES = 16;
final PROXIED_LATEST_SCHEMA_VERSION = 65;

/** Upstream `configfile.ExternalDoltConfig`. */
typedef ExternalDoltConfig = {
	final host:String;
	final port:Int;
	final socket:String;
	final user:String;
	final tlsRequired:Bool;
	final tlsCaCert:String;
	final tlsCert:String;
	final tlsKey:String;
	final tlsServerName:String;
	final tlsSkipVerify:Bool;
	final keepAliveNanos:String;
}

/** Upstream `configfile.ProxiedServerClientInfo`. */
typedef ProxiedClientInfo = {
	final rootPath:String;
	final configPath:String;
	final logPath:String;
	final port:Int;
	final idleTimeoutNanos:String;
	final external:Null<ExternalDoltConfig>;
}

/** Whether `.beads/metadata.json` (or legacy `config.json`) existed when resolving proxied topology. */
enum ProxiedMetadataState {
	ProxiedMetadataAbsent;
	ProxiedMetadataPresent(fields:Map<String, String>);
}

/** Resolved proxied-server attachment topology (`internal/proxiedworkspace.Topology`). */
typedef ProxiedTopology = {
	final database:String;
	final teamServer:Bool;
	final expectedProjectId:String;
	final proxyPort:Int;
	final external:Null<ExternalDoltConfig>;
	final rootPassword:String;
	final sidecarRootPath:String;
}

/** Upstream `pidfile.PidFile`. */
typedef ProxyPidFile = {
	final pid:Int;
	final port:Int;
	final upstreamId:String;
	final schema:Int;
	final kind:String;
	final birth:String;
	final rootId:String;
	final controlPort:Int;
}

/** Classification of `pidfile.ValidateV2`. */
enum PidFileValidation {
	PidFileValid;
	PidFileLegacy(message:String);
	PidFileMalformed(message:String);
}

/** Upstream `identity.IdentReply`. */
typedef ProxyIdentReply = {
	final schema:Int;
	final role:String;
	final rootId:String;
	final upstreamId:String;
	final pid:Int;
	final birth:String;
	final dataPort:Int;
	final controlPort:Int;
	final mac:String;
}

/** Result of parsing Linux `/proc/<pid>/stat` for a process start time (`procid_linux.go`). */
enum LinuxProcStatResult {
	LinuxProcStartTime(value:String);
	LinuxProcGone;
	LinuxProcMalformed(message:String);
}

final EXTERNAL_DOLT_CONFIG_STRUCT:GoJsonStruct = {
	packageName: "configfile",
	name: "ExternalDoltConfig",
	fields: [
		{tag: "host", kind: GoStringField},
		{tag: "port", kind: GoIntField},
		{tag: "socket", kind: GoStringField},
		{tag: "user", kind: GoStringField},
		{tag: "tls_required", kind: GoBoolField},
		{tag: "tls_ca_cert", kind: GoStringField},
		{tag: "tls_cert", kind: GoStringField},
		{tag: "tls_key", kind: GoStringField},
		{tag: "tls_server_name", kind: GoStringField},
		{tag: "tls_skip_verify", kind: GoBoolField},
		{tag: "keep_alive_period", kind: GoIntField}
	]
};

final PROXIED_CLIENT_INFO_STRUCT:GoJsonStruct = {
	packageName: "configfile",
	name: "ProxiedServerClientInfo",
	fields: [
		{tag: "root_path", kind: GoStringField},
		{tag: "config_path", kind: GoStringField},
		{tag: "log_path", kind: GoStringField},
		{tag: "port", kind: GoIntField},
		{tag: "idle_timeout", kind: GoIntField},
		{tag: "external", kind: GoObjectField("configfile.ExternalDoltConfig")}
	]
};

final PROXY_PID_FILE_STRUCT:GoJsonStruct = {
	packageName: "pidfile",
	name: "PidFile",
	fields: [
		{tag: "pid", kind: GoIntField},
		{tag: "port", kind: GoIntField},
		{tag: "upstream_id", kind: GoStringField},
		{tag: "schema", kind: GoIntField},
		{tag: "kind", kind: GoStringField},
		{tag: "birth", kind: GoStringField},
		{tag: "root_id", kind: GoStringField},
		{tag: "control_port", kind: GoIntField}
	]
};

final PROXY_IDENT_REPLY_STRUCT:GoJsonStruct = {
	packageName: "identity",
	name: "IdentReply",
	fields: [
		{tag: "schema", kind: GoIntField},
		{tag: "role", kind: GoStringField},
		{tag: "root_id", kind: GoStringField},
		{tag: "upstream_id", kind: GoStringField},
		{tag: "pid", kind: GoIntField},
		{tag: "birth", kind: GoStringField},
		{tag: "data_port", kind: GoIntField},
		{tag: "control_port", kind: GoIntField},
		{tag: "mac", kind: GoStringField}
	]
};

/** Upstream `ExternalDoltConfig.ResolvedUser`. */
function resolvedExternalUser(cfg:ExternalDoltConfig):String {
	return cfg.user == "" ? PROXIED_DEFAULT_USER : cfg.user;
}

/** Upstream `ExternalDoltConfig.Validate`. */
function validateExternalDoltConfig(cfg:ExternalDoltConfig, isAbs:String->Bool, quote:String->String):Null<String> {
	final hasHost = cfg.host != "";
	final hasPort = cfg.port != 0;
	final hasSocket = cfg.socket != "";

	if (hasSocket && (hasHost || hasPort))
		return "ExternalDoltConfig: set either Socket OR (Host, Port), not both";
	if (!hasSocket && !hasHost && !hasPort)
		return "ExternalDoltConfig: must set Socket or (Host, Port)";
	if (hasHost && !hasPort)
		return "ExternalDoltConfig: Host requires Port";
	if (!hasHost && hasPort)
		return "ExternalDoltConfig: Port requires Host";

	if (hasHost && (cfg.port < 1 || cfg.port > 65535))
		return 'ExternalDoltConfig: Port ${cfg.port} out of range [1, 65535]';

	if (hasSocket && !isAbs(cfg.socket))
		return 'ExternalDoltConfig: Socket ${quote(cfg.socket)} is not absolute';

	if (cfg.tlsCert != "" && cfg.tlsKey == "")
		return "ExternalDoltConfig: TLSCert set without TLSKey";
	if (cfg.tlsCert == "" && cfg.tlsKey != "")
		return "ExternalDoltConfig: TLSKey set without TLSCert";

	if (cfg.tlsCert != "" && !isAbs(cfg.tlsCert))
		return 'ExternalDoltConfig: TLSCert ${quote(cfg.tlsCert)} is not absolute';
	if (cfg.tlsKey != "" && !isAbs(cfg.tlsKey))
		return 'ExternalDoltConfig: TLSKey ${quote(cfg.tlsKey)} is not absolute';
	if (cfg.tlsCaCert != "" && !isAbs(cfg.tlsCaCert))
		return 'ExternalDoltConfig: TLSCACert ${quote(cfg.tlsCaCert)} is not absolute';

	if (!cfg.tlsRequired) {
		if (cfg.tlsCaCert != "")
			return "ExternalDoltConfig: TLSCACert set without TLSRequired";
		if (cfg.tlsCert != "" || cfg.tlsKey != "")
			return "ExternalDoltConfig: TLSCert/TLSKey set without TLSRequired";
		if (cfg.tlsServerName != "")
			return "ExternalDoltConfig: TLSServerName set without TLSRequired";
		if (cfg.tlsSkipVerify)
			return "ExternalDoltConfig: TLSSkipVerify set without TLSRequired";
	}

	if (cfg.tlsRequired && hasSocket && cfg.tlsServerName == "" && !cfg.tlsSkipVerify)
		return "ExternalDoltConfig: TLSRequired over Socket needs TLSServerName or TLSSkipVerify";

	if (StringTools.startsWith(cfg.keepAliveNanos, "-") && cfg.keepAliveNanos != "-0")
		return 'ExternalDoltConfig: KeepAlivePeriod ${cfg.keepAliveNanos} is negative';

	return null;
}

/** Upstream `server.externalDoltServerTarget`. */
function externalDoltServerTarget(cfg:ExternalDoltConfig, joinHostPort:(String, String) -> String):String {
	if (cfg.socket != "")
		return "unix://" + cfg.socket;
	return "tcp://" + joinHostPort(cfg.host, Std.string(cfg.port));
}

/** Upstream `server.ExternalDoltServerID`: lowercase hex SHA-256 of the external target URI. */
function externalDoltServerId(cfg:ExternalDoltConfig, joinHostPort:(String, String) -> String):String {
	return Sha256.encode(externalDoltServerTarget(cfg, joinHostPort));
}

/** Upstream `identity.RootID` hash step: lowercase hex SHA-256 of the resolved root path. */
function sha256HexString(text:String):String {
	return Sha256.encode(text);
}

/** Decodes `.beads/proxied_server_client_info.json`. */
function decodeProxiedClientInfo(raw:String):StoreResult<ProxiedClientInfo> {
	return switch decodeGoStruct(raw, PROXIED_CLIENT_INFO_STRUCT) {
		case GoJsonFailed(message): Failure(message);
		case GoJsonUnsupported: Failure("invalid JSON");
		case GoJsonDecoded(fields):
			var external:Null<ExternalDoltConfig> = null;
			final rawExternal = fields.get("external");
			if (rawExternal != null) {
				switch decodeGoStruct(rawExternal, EXTERNAL_DOLT_CONFIG_STRUCT) {
					case GoJsonFailed(message):
						return Failure(message);
					case GoJsonUnsupported:
						return Failure("invalid JSON in external");
					case GoJsonDecoded(ext):
						external = {
							host: strField(ext, "host"),
							port: intField(ext, "port"),
							socket: strField(ext, "socket"),
							user: strField(ext, "user"),
							tlsRequired: boolField(ext, "tls_required"),
							tlsCaCert: strField(ext, "tls_ca_cert"),
							tlsCert: strField(ext, "tls_cert"),
							tlsKey: strField(ext, "tls_key"),
							tlsServerName: strField(ext, "tls_server_name"),
							tlsSkipVerify: boolField(ext, "tls_skip_verify"),
							keepAliveNanos: strField(ext, "keep_alive_period")
						};
				}
			}
			Success({
				rootPath: strField(fields, "root_path"),
				configPath: strField(fields, "config_path"),
				logPath: strField(fields, "log_path"),
				port: intField(fields, "port"),
				idleTimeoutNanos: strField(fields, "idle_timeout"),
				external: external
			});
	};
}

/** Upstream `resolveSidecarPath`: empty stays empty, absolute stays as-is, relative joins to `beadsDir`. */
function resolveSidecarPath(beadsDir:String, path:String, isAbs:String->Bool, join:(String, String) -> String):String {
	if (path == "")
		return "";
	return isAbs(path) ? path : join(beadsDir, path);
}

/**
	Pure topology resolution for strict proxied inspection (`internal/proxiedworkspace.ResolveForInspection`
	and `beadshx-bu7v`).

	Preserves exact precedence:
	- absent metadata fails inspection;
	- metadata must select `backend` Dolt (or empty) and `dolt_mode` = `proxied-server`;
	- database = `databaseOverride` > `envDatabase` (`BEADS_DOLT_SERVER_DATABASE`) > `metadata.dolt_database` > `"beads"`;
	- `expectedProjectId` is preserved from `metadata.project_id` even when `databaseOverride` is set;
	- team-server workspace without `project_id` fails immediately before any network or SQL call.
**/
function resolveProxiedTopologyForInspection(beadsDir:String, metadata:ProxiedMetadataState, sidecar:Null<ProxiedClientInfo>, databaseOverride:String,
		envDatabase:String, externalPassword:String):StoreResult<ProxiedTopology> {
	if (beadsDir == "")
		return Failure("proxied workspace: beadsDir must be set");
	final fields = switch metadata {
		case ProxiedMetadataAbsent:
			return Failure("strict proxied attach requires a dolt proxied-server workspace");
		case ProxiedMetadataPresent(map):
			map;
	};
	final backend = strField(fields, "backend").toLowerCase();
	final doltMode = strField(fields, "dolt_mode").toLowerCase();
	final isDolt = backend == "" || backend == "dolt";
	if (!isDolt || doltMode != "proxied-server")
		return Failure("strict proxied attach requires a dolt proxied-server workspace");

	var database = envDatabase != "" ? envDatabase : strField(fields, "dolt_database");
	if (database == "")
		database = PROXIED_DEFAULT_DATABASE;
	if (databaseOverride != "")
		database = databaseOverride;

	final teamServer = boolField(fields, "dolt_team_server");
	final expectedProjectId = strField(fields, "project_id");
	if (teamServer && expectedProjectId == "") {
		return Failure("newProxiedServerUOWProvider: this team-server workspace has no project identity in metadata.json; "
			+ "re-run 'bd init --team-server' to adopt the identity provisioned in the shared database (it never writes to that database)");
	}

	var proxyPort = 0;
	var external:Null<ExternalDoltConfig> = null;
	var rootPassword = "";
	var sidecarRootPath = "";
	if (sidecar != null) {
		proxyPort = sidecar.port;
		sidecarRootPath = sidecar.rootPath;
		if (sidecar.external != null) {
			external = sidecar.external;
			rootPassword = externalPassword;
		}
	}
	return Success({
		database: database,
		teamServer: teamServer,
		expectedProjectId: expectedProjectId,
		proxyPort: proxyPort,
		external: external,
		rootPassword: rootPassword,
		sidecarRootPath: sidecarRootPath
	});
}

/** Decodes `proxy.pid` JSON. */
function decodeProxyPidFile(raw:String):StoreResult<ProxyPidFile> {
	return switch decodeGoStruct(raw, PROXY_PID_FILE_STRUCT) {
		case GoJsonFailed(message): Failure(message);
		case GoJsonUnsupported: Failure("invalid JSON");
		case GoJsonDecoded(fields):
			Success({
				pid: intField(fields, "pid"),
				port: intField(fields, "port"),
				upstreamId: strField(fields, "upstream_id"),
				schema: intField(fields, "schema"),
				kind: strField(fields, "kind"),
				birth: strField(fields, "birth"),
				rootId: strField(fields, "root_id"),
				controlPort: intField(fields, "control_port")
			});
	};
}

/** Upstream `pidfile.PidFile.ValidateV2(KindProxy)`. */
function validateProxyPidFileV2(pf:ProxyPidFile):PidFileValidation {
	if (pf.schema < PROXIED_SCHEMA_V2)
		return PidFileLegacy("pidfile: legacy schema");
	if (pf.pid <= 0)
		return PidFileMalformed("pidfile: invalid pid");
	if (pf.port < 1 || pf.port > 65535 || (pf.controlPort != 0 && (pf.controlPort < 1 || pf.controlPort > 65535)))
		return PidFileMalformed("pidfile: invalid port");
	if (pf.kind != PROXIED_KIND_PROXY)
		return PidFileMalformed("pidfile: kind mismatch");
	if (pf.birth == "")
		return PidFileMalformed("pidfile: missing birth token");
	return PidFileValid;
}

/** Upstream `identity.ReadSecret` validation: trimmed 64-character hex string. */
function validateProxySecret(raw:String):StoreResult<String> {
	final secret = goTrimSpace(raw);
	if (secret.length != 64 || decodeHexBytes(secret) == null)
		return Failure("identity: invalid proxy secret");
	return Success(secret);
}

/** Decodes the JSON line returned by a proxy control listener (`identity.IdentReply`). */
function decodeIdentReply(raw:String):StoreResult<ProxyIdentReply> {
	return switch decodeGoStruct(raw, PROXY_IDENT_REPLY_STRUCT) {
		case GoJsonFailed(message): Failure(message);
		case GoJsonUnsupported: Failure("invalid JSON");
		case GoJsonDecoded(fields):
			Success({
				schema: intField(fields, "schema"),
				role: strField(fields, "role"),
				rootId: strField(fields, "root_id"),
				upstreamId: strField(fields, "upstream_id"),
				pid: intField(fields, "pid"),
				birth: strField(fields, "birth"),
				dataPort: intField(fields, "data_port"),
				controlPort: intField(fields, "control_port"),
				mac: strField(fields, "mac")
			});
	};
}

/**
	Canonical JSON representation of `IdentReply` without `mac`, matching
	Go's `identity.canonicalIdentReply` (`json.Marshal` of the fixed-order struct).
**/
function canonicalIdentReplyJson(reply:ProxyIdentReply):String {
	return '{"schema":' + Std.string(reply.schema) + ',"role":' + goJsonString(reply.role) + ',"root_id":' + goJsonString(reply.rootId) + ',"upstream_id":'
		+ goJsonString(reply.upstreamId) + ',"pid":' + Std.string(reply.pid) + ',"birth":' + goJsonString(reply.birth) + ',"data_port":'
		+ Std.string(reply.dataPort) + ',"control_port":' + Std.string(reply.controlPort) + '}';
}

/** Computes the lowercase hex HMAC-SHA256 matching `identity.SignIdentReply`. */
function signIdentReplyMac(reply:ProxyIdentReply, secret:String, nonceHex:String):StoreResult<String> {
	final nonceBytes = decodeHexBytes(nonceHex);
	if (nonceBytes == null || nonceBytes.length != PROXIED_IDENT_NONCE_BYTES)
		return Failure("identity: invalid request nonce");
	final payloadBytes = Bytes.ofString(canonicalIdentReplyJson(reply));
	final message = Bytes.alloc(nonceBytes.length + payloadBytes.length);
	message.blit(0, nonceBytes, 0, nonceBytes.length);
	message.blit(nonceBytes.length, payloadBytes, 0, payloadBytes.length);
	final macBytes = hmacSha256(Bytes.ofString(secret), message);
	return Success(bytesToLowerHex(macBytes));
}

/** Pure RFC 2104 HMAC-SHA256 over `haxe.crypto.Sha256.make` (portable across Haxe interpreter and haxe.go). */
function hmacSha256(key:Bytes, message:Bytes):Bytes {
	final blockSize = 64;
	final k = key.length > blockSize ? Sha256.make(key) : key;
	final inner = Bytes.alloc(blockSize + message.length);
	final outer = Bytes.alloc(blockSize + 32);
	for (index in 0...blockSize) {
		final kb = index < k.length ? k.get(index) : 0;
		inner.set(index, kb ^ 0x36);
		outer.set(index, kb ^ 0x5c);
	}
	inner.blit(blockSize, message, 0, message.length);
	final innerDigest = Sha256.make(inner);
	outer.blit(blockSize, innerDigest, 0, 32);
	return Sha256.make(outer);
}

/** Verifies an authenticated `IdentReply` in constant time (`identity.VerifyIdentReply`). */
function verifyIdentReply(reply:ProxyIdentReply, secret:String, nonceHex:String):Null<String> {
	final got = decodeHexBytes(reply.mac);
	if (got == null)
		return "identity: invalid reply MAC";
	final expectedHex = switch signIdentReplyMac(reply, secret, nonceHex) {
		case Failure(message): return 'identity: authenticate reply: ${message}';
		case Success(value): value;
	};
	final want = decodeHexBytes(expectedHex);
	if (want == null)
		return "identity: decode expected reply MAC: invalid hex";
	if (!constantTimeBytesEqual(got, want))
		return "identity: reply authentication failed";
	return null;
}

/** Verifies every field of an authenticated `IdentReply` against the pidfile and workspace `rootId`. */
function identReplyMatchesPidFile(reply:ProxyIdentReply, pf:ProxyPidFile, expectedRootId:String):Bool {
	return reply.schema >= PROXIED_SCHEMA_V2 && reply.role == PROXIED_KIND_PROXY && reply.rootId == expectedRootId && reply.rootId == pf.rootId
		&& reply.pid == pf.pid && reply.birth == pf.birth && reply.dataPort == pf.port && reply.controlPort == pf.controlPort
		&& reply.upstreamId == pf.upstreamId;
}

/** Upstream `proxy.adoptedEndpoint` upstream-ID check (`ErrUpstreamMismatch`). */
function checkUpstreamMatch(rootDir:String, wantUpstreamId:String, pidUpstreamId:String):Null<String> {
	if (wantUpstreamId != "" && pidUpstreamId != "" && pidUpstreamId != wantUpstreamId)
		return 'proxy at ${rootDir} fronts upstream ${pidUpstreamId}, not ${wantUpstreamId}';
	return null;
}

/** Upstream `db.ValidateIdentifier`: `^[a-zA-Z_][a-zA-Z0-9_]*$`, max 64 chars. */
function validateSqlIdentifier(name:String, quote:String->String):Null<String> {
	if (name.length > 64)
		return 'identifier too long: ${quote(name)} (max 64 chars)';
	if (name.length == 0)
		return 'invalid identifier: ${quote(name)}';
	final first = name.charCodeAt(0);
	if (!isIdentifierStart(first))
		return 'invalid identifier: ${quote(name)}';
	for (index in 1...name.length) {
		if (!isIdentifierContinue(name.charCodeAt(index)))
			return 'invalid identifier: ${quote(name)}';
	}
	return null;
}

/** Upstream `procid_linux.go` `parseStartTime`. */
function parseLinuxProcStatStartTime(stat:String):LinuxProcStatResult {
	final endComm = stat.lastIndexOf(")");
	if (endComm == -1)
		return LinuxProcMalformed("procid: malformed proc stat: missing comm terminator");
	final fields = splitAsciiWhitespace(stat.substr(endComm + 1));
	if (fields.length < 20)
		return LinuxProcMalformed("procid: malformed proc stat: missing starttime");
	final state = fields[0];
	if (state == "Z" || state == "X" || state == "x")
		return LinuxProcGone;
	final startTime = fields[19];
	if (!isUnsignedDecimal(startTime))
		return LinuxProcMalformed('procid: malformed proc stat starttime: invalid syntax ${startTime}');
	return LinuxProcStartTime(startTime);
}

/**
	Formats an unsigned 64-bit Windows FILETIME (`(uint64(high) << 32) | uint64(low)`)
	as `windows-v1:<uint64>`.

	Accepts either unsigned `[0, 0xFFFFFFFF]` values (from 64-bit Go `int(uint32)`)
	or signed 32-bit two's-complement values (from 32-bit targets / Haxe `--interp`),
	splitting each 32-bit half into unsigned 16-bit limbs before base-10 conversion
	so bit 31 never corrupts or sign-flips the decimal token.
**/
function formatWindowsBirthToken(highDateTime:Int, lowDateTime:Int):String {
	return "windows-v1:" + formatUint64Halves(highDateTime, lowDateTime);
}

/** Formats the unsigned 64-bit integer `(uint32(high) << 32) | uint32(low)` in base 10. */
function formatUint64Halves(high:Int, low:Int):String {
	final limbs = [(high >>> 16) & 0xFFFF, high & 0xFFFF, (low >>> 16) & 0xFFFF, low & 0xFFFF];
	if (limbs[0] == 0 && limbs[1] == 0 && limbs[2] == 0 && limbs[3] == 0)
		return "0";
	final digits = new Array<String>();
	while (limbs[0] != 0 || limbs[1] != 0 || limbs[2] != 0 || limbs[3] != 0) {
		var rem = 0;
		for (index in 0...4) {
			final current = (rem << 16) | limbs[index];
			limbs[index] = Std.int(current / 10);
			rem = current % 10;
		}
		digits.push(Std.string(rem));
	}
	digits.reverse();
	return digits.join("");
}

/** Formats the preview/team-server database-not-found error (`dolt_sql_provider.go:260, 289`). */
function proxiedDatabaseNotFoundError(database:String, teamServer:Bool, detail:String, quote:String->String):String {
	if (teamServer)
		return
			'uow: init schema: uow: database ${quote(database)} not found — the schema is managed by beads-team-server; ask your operator to run \'bts init\' first: ${detail}';
	return
		'uow: init schema: uow: database ${quote(database)} not found — preview commands (--dry-run, --inspect) never create or migrate a database; run the command without the preview flag first: ${detail}';
}

/** Formats team-server schema version check failures (`team_server_schema.go:20-34`). */
function teamServerSchemaError(database:String, currentVersion:Int, latestVersion:Int, quote:String->String):Null<String> {
	if (currentVersion == 0)
		return
			'uow: init schema: uow: database ${quote(database)} has no beads schema — the schema is managed by beads-team-server; ask your operator to run \'bts init\' first';
	if (currentVersion < latestVersion)
		return
			'uow: init schema: uow: database ${quote(database)} is at schema v${currentVersion}, this bd expects v${latestVersion}; the schema is managed by beads-team-server — ask your operator to run \'bts migrate\', or use a bd built against schema v${currentVersion}';
	return null;
}

/** Formats team-server project-identity failures (`team_server_schema.go:76-95`). */
function teamServerIdentityError(database:String, expectedProjectId:String, dbProjectId:String, quote:String->String):Null<String> {
	if (expectedProjectId == "")
		return null;
	if (dbProjectId == "")
		return
			'uow: init schema: uow: database ${quote(database)} has no project identity (metadata._project_id) — the schema is managed by beads-team-server; ask your operator to provision it with \'bts init\' (or heal an older bts database with \'bts migrate\')';
	if (dbProjectId != expectedProjectId)
		return 'uow: init schema: PROJECT IDENTITY MISMATCH — refusing to connect\n\n'
			+ '  Local project ID (metadata.json):  ${expectedProjectId}\n'
			+ '  Database ${quote(database)} project ID:            ${dbProjectId}\n\n'
			+ 'The team server is serving a DIFFERENT project\'s database.\n'
			+ 'This can happen when:\n'
			+ '  - --database (or a --db name override) points at another project\n'
			+ '  - the configured dolt_database was repointed after \'bd init\'\n'
			+ '  - the operator re-provisioned this database for another project\n\n'
			+ 'Check dolt_database in .beads/metadata.json and any --database/--db\n'
			+ 'override. \'bd init --team-server\' re-adopts the provisioned identity\n'
			+ 'and never writes to the shared database, so it is safe to re-run.';
	return null;
}

/** Lowercase hex encoding of raw bytes. */
function bytesToLowerHex(bytes:Bytes):String {
	final digits = "0123456789abcdef";
	final out = new StringBuf();
	for (index in 0...bytes.length) {
		final b = bytes.get(index);
		out.addChar(digits.charCodeAt((b >> 4) & 0xF));
		out.addChar(digits.charCodeAt(b & 0xF));
	}
	return out.toString();
}

/** Decodes an even-length hex string to bytes, or returns null on invalid hex. */
function decodeHexBytes(hex:String):Null<Bytes> {
	if ((hex.length & 1) != 0)
		return null;
	final out = Bytes.alloc(hex.length >> 1);
	var index = 0;
	while (index < hex.length) {
		final hi = hexNibble(hex.charCodeAt(index));
		final lo = hexNibble(hex.charCodeAt(index + 1));
		if (hi < 0 || lo < 0)
			return null;
		out.set(index >> 1, (hi << 4) | lo);
		index += 2;
	}
	return out;
}

/** Constant-time byte slice equality matching `crypto/hmac.Equal`. */
function constantTimeBytesEqual(left:Bytes, right:Bytes):Bool {
	if (left.length != right.length)
		return false;
	var diff = 0;
	for (index in 0...left.length)
		diff |= left.get(index) ^ right.get(index);
	return diff == 0;
}

/** Encodes a string matching Go's `encoding/json.Marshal` (including `<`, `>`, `&` escaping). */
function goJsonString(text:String):String {
	final out = new StringBuf();
	out.addChar('"'.code);
	for (index in 0...text.length) {
		final code = text.charCodeAt(index);
		switch code {
			case '"'.code:
				out.add('\\"');
			case '\\'.code:
				out.add('\\\\');
			case '\n'.code:
				out.add('\\n');
			case '\r'.code:
				out.add('\\r');
			case '\t'.code:
				out.add('\\t');
			case '<'.code:
				out.add('\\u003c');
			case '>'.code:
				out.add('\\u003e');
			case '&'.code:
				out.add('\\u0026');
			case _ if (code < 0x20):
				out.add('\\u00');
				final digits = "0123456789abcdef";
				out.addChar(digits.charCodeAt((code >> 4) & 0xF));
				out.addChar(digits.charCodeAt(code & 0xF));
			case _:
				out.add(text.charAt(index));
		}
	}
	out.addChar('"'.code);
	return out.toString();
}

private function hexNibble(code:Int):Int {
	if (code >= '0'.code && code <= '9'.code)
		return code - '0'.code;
	if (code >= 'a'.code && code <= 'f'.code)
		return code - 'a'.code + 10;
	if (code >= 'A'.code && code <= 'F'.code)
		return code - 'A'.code + 10;
	return -1;
}

private function isIdentifierStart(code:Int):Bool {
	return (code >= 'a'.code && code <= 'z'.code) || (code >= 'A'.code && code <= 'Z'.code) || code == '_'.code;
}

private function isIdentifierContinue(code:Int):Bool {
	return isIdentifierStart(code) || (code >= '0'.code && code <= '9'.code);
}

private function splitAsciiWhitespace(text:String):Array<String> {
	final parts = new Array<String>();
	var start = -1;
	for (index in 0...text.length) {
		final code = text.charCodeAt(index);
		final space = code == ' '.code || code == '\t'.code || code == '\n'.code || code == '\r'.code || code == 0x0b || code == 0x0c;
		if (space) {
			if (start >= 0) {
				parts.push(text.substring(start, index));
				start = -1;
			}
		} else if (start < 0) {
			start = index;
		}
	}
	if (start >= 0)
		parts.push(text.substr(start));
	return parts;
}

private function isUnsignedDecimal(text:String):Bool {
	if (text.length == 0)
		return false;
	for (index in 0...text.length) {
		final code = text.charCodeAt(index);
		if (code < '0'.code || code > '9'.code)
			return false;
	}
	return true;
}

private function strField(fields:Map<String, String>, key:String):String {
	final value = fields.get(key);
	return value == null ? "" : value;
}

private function intField(fields:Map<String, String>, key:String):Int {
	final value = fields.get(key);
	if (value == null || value == "")
		return 0;
	final parsed = Std.parseInt(value);
	return parsed == null ? 0 : parsed;
}

private function boolField(fields:Map<String, String>, key:String):Bool {
	return fields.get(key) == "true";
}
