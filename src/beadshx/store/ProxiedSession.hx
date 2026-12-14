package beadshx.store;

import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.bytes.Buffer;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.crypto.tls.Config as TlsConfig;
import beadshx.nativeextern.crypto.tls.TlsPkg;
import beadshx.nativeextern.crypto.x509.X509Pkg;
import beadshx.nativeextern.database.sql.DB;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.SqlPkg;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.io.IoPkg;
import beadshx.nativeextern.mysql.Config as MysqlConfig;
import beadshx.nativeextern.mysql.MysqlPkg;
import beadshx.nativeextern.net.Conn;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.Procid.ProcidAccess;
import beadshx.store.ProxiedServerRules.ExternalDoltConfig;
import beadshx.store.ProxiedServerRules.PROXIED_DEFAULT_USER;
import beadshx.store.ProxiedServerRules.PROXIED_EXTERNAL_PASSWORD_ENV;
import beadshx.store.ProxiedServerRules.PROXIED_IDENT_NONCE_BYTES;
import beadshx.store.ProxiedServerRules.PROXIED_LATEST_SCHEMA_VERSION;
import beadshx.store.ProxiedServerRules.PROXIED_MAX_IDENT_REPLY_BYTES;
import beadshx.store.ProxiedServerRules.PROXIED_PID_FILE;
import beadshx.store.ProxiedServerRules.PROXIED_ROOT_PATH_ENV;
import beadshx.store.ProxiedServerRules.PROXIED_SECRET_FILE;
import beadshx.store.ProxiedServerRules.PROXIED_SIDECAR_FILE;
import beadshx.store.ProxiedServerRules.ProxiedClientInfo;
import beadshx.store.ProxiedServerRules.ProxiedMetadataState;
import beadshx.store.ProxiedServerRules.ProxiedTopology;
import beadshx.store.ProxiedServerRules.ProxyIdentReply;
import beadshx.store.ProxiedServerRules.ProxyPidFile;
import beadshx.store.ProxiedServerRules.bytesToLowerHex;
import beadshx.store.ProxiedServerRules.checkUpstreamMatch;
import beadshx.store.ProxiedServerRules.decodeIdentReply;
import beadshx.store.ProxiedServerRules.decodeProxiedClientInfo;
import beadshx.store.ProxiedServerRules.decodeProxyPidFile;
import beadshx.store.ProxiedServerRules.externalDoltServerId;
import beadshx.store.ProxiedServerRules.identReplyMatchesPidFile;
import beadshx.store.ProxiedServerRules.proxiedDatabaseNotFoundError;
import beadshx.store.ProxiedServerRules.resolveProxiedTopologyForInspection;
import beadshx.store.ProxiedServerRules.resolveSidecarPath;
import beadshx.store.ProxiedServerRules.resolvedExternalUser;
import beadshx.store.ProxiedServerRules.sha256HexString;
import beadshx.store.ProxiedServerRules.teamServerIdentityError;
import beadshx.store.ProxiedServerRules.teamServerSchemaError;
import beadshx.store.ProxiedServerRules.validateExternalDoltConfig;
import beadshx.store.ProxiedServerRules.validateProxyPidFileV2;
import beadshx.store.ProxiedServerRules.validateProxySecret;
import beadshx.store.ProxiedServerRules.validateSqlIdentifier;
import beadshx.store.ProxiedServerRules.verifyIdentReply;
import beadshx.store.SchemaSkew.ignoresSchemaSkew;
import beadshx.store.ServerOpen.ResolvedServerConfig;
import beadshx.store.ServerSession.ServerSessionOpen;

private typedef ProxyEndpoint = {
	final host:String;
	final port:Int;
}

private enum ProxyDatabaseExists {
	ProxyDbExists;
	ProxyDbMissing;
	ProxyDbCheckFailed(message:String);
}

/**
	Haxe port of upstream's strict read-only proxied-server attachment
	(`internal/proxiedworkspace.AttachForInspection`,
	`internal/doltserver.ResolveProxiedServerRootPath`,
	`internal/storage/uow.AttachDoltServerUOWProvider` /
	`AttachExternalDoltServerUOWProvider`,
	`internal/storage/dbproxy/proxy.GetExistingDatabaseProxyServerEndpoint`,
	and `internal/storage/dbproxy/identity.Identify`).

	Why: replaces `readonlyfacade.OpenProxiedQuerySession` and its upstream Go
	dependencies (`internal/proxiedworkspace`, `internal/storage/uow`,
	`internal/storage/dbproxy`) with authored Haxe over standard-library and
	`go-sql-driver/mysql` externs (`beadshx-93q9.6.12`).

	What: attaches to an already-running managed or external db-proxy without
	migrating legacy config, creating directories, acquiring lifecycle locks,
	starting/repairing a proxy, creating a database, or mutating schema.
	Returns a live read-only `ServerSession` whose `Tx` always rolls back.
**/
@:goNative
final class ProxiedSession {
	static inline final IDENTITY_PROBE_TIMEOUT = "500ms";
	static inline final PROXY_DIAL_TIMEOUT = "5s";

	/**
		Attaches to an already-running proxied workspace and returns a live
		read-only `ServerSession`.
	**/
	public static function open(beadsDir:String, databaseOverride:String):ServerSessionOpen {
		final topology = switch resolveForInspection(beadsDir, databaseOverride) {
			case Failure(message): return ServerSessionUnavailable(message, []);
			case Success(value): value;
		};
		final rootPath = switch resolveProxiedServerRootPath(beadsDir, topology.sidecarRootPath) {
			case Failure(message): return ServerSessionUnavailable('strict proxied attach: resolve root path: ${message}', []);
			case Success(value): value;
		};
		final absRoot = switch existingServerRoot(rootPath) {
			case Failure(message): return ServerSessionUnavailable(message, []);
			case Success(value): value;
		};
		if (topology.database == "")
			return ServerSessionUnavailable('uow: database name must not be empty (caller should default to "beads")', []);

		final rootUser = topology.external != null ? resolvedExternalUser(topology.external) : PROXIED_DEFAULT_USER;
		if (rootUser == "")
			return ServerSessionUnavailable("uow: rootUser must not be empty", []);

		var tlsConfigName = "";
		var wantUpstreamId = "";
		final external = topology.external;
		if (external != null) {
			final validationErr = validateExternalDoltConfig(external, FilepathPkg.isAbs, StrconvPkg.quote);
			if (validationErr != null)
				return ServerSessionUnavailable('uow: external: ${validationErr}', []);
			tlsConfigName = switch registerExternalTlsConfig(external) {
				case Failure(message): return ServerSessionUnavailable('uow: external TLS: ${message}', []);
				case Success(name): name;
			};
			wantUpstreamId = externalDoltServerId(external, NetPkg.joinHostPort);
		}

		final endpoint = switch getExistingProxyEndpoint(absRoot, wantUpstreamId) {
			case Failure(message): return ServerSessionUnavailable('uow: attach existing proxy endpoint: ${message}', []);
			case Success(ep): ep;
		};

		return openAndCheckSchema(beadsDir, absRoot, endpoint, topology, rootUser, tlsConfigName);
	}

	/** Proves a proxied workspace can attach and close cleanly. */
	public static function validateOpen(beadsDir:String, databaseOverride:String):StoreResult<Bool> {
		return switch open(beadsDir, databaseOverride) {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _):
				final cleanup = session.close();
				final closeMessage = ServerSession.joinReadErrors(null, cleanup);
				closeMessage != null ? Failure(closeMessage) : Success(true);
		};
	}

	/** Upstream `proxiedworkspace.ResolveForInspection` (never migrates legacy config.json). */
	static function resolveForInspection(beadsDir:String, databaseOverride:String):StoreResult<ProxiedTopology> {
		if (beadsDir == "")
			return Failure("proxied workspace: beadsDir must be set");
		final configPath = FilepathPkg.join(beadsDir, "metadata.json");
		final metadataState:ProxiedMetadataState = switch readMetadataFields(beadsDir) {
			case MetadataAbsent:
				ProxiedMetadataAbsent;
			case MetadataFields(fields):
				ProxiedMetadataPresent(fields);
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				if (legacy == null)
					return
						Failure('corrupt workspace config ${configPath}: parsing legacy config — refusing to fall back to a fresh database; repair or remove the file to proceed');
				ProxiedMetadataPresent(legacy);
			case MetadataFieldsUndecodable(message):
				return
					Failure('corrupt workspace config ${configPath}: parsing config: ${message} — refusing to fall back to a fresh database; repair or remove the file to proceed');
			case MetadataFieldsUnsupported:
				return
					Failure('corrupt workspace config ${configPath}: parsing config — refusing to fall back to a fresh database; repair or remove the file to proceed');
		};
		final sidecar = switch loadSidecar(beadsDir) {
			case Failure(message): return Failure(message);
			case Success(info): info;
		};
		return resolveProxiedTopologyForInspection(beadsDir, metadataState, sidecar, databaseOverride, environmentValue("BEADS_DOLT_SERVER_DATABASE"),
			environmentValue(PROXIED_EXTERNAL_PASSWORD_ENV));
	}

	/** Upstream `configfile.LoadProxiedServerClientInfo` with `proxiedworkspace` error wrapping. */
	static function loadSidecar(beadsDir:String):StoreResult<Null<ProxiedClientInfo>> {
		final path = FilepathPkg.join(beadsDir, PROXIED_SIDECAR_FILE);
		final read = OsPkg.readFile(path);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return Success(null);
			return
				Failure('corrupt proxied-server sidecar ${path}: reading ${PROXIED_SIDECAR_FILE}: ${read.value2.text()} — refusing to fall back to a fresh database; repair or remove the file to proceed');
		}
		return switch decodeProxiedClientInfo(BytesPkg.newBuffer(read.value1).stringValue()) {
			case Failure(message):
				Failure('corrupt proxied-server sidecar ${path}: parsing ${PROXIED_SIDECAR_FILE}: ${message} — refusing to fall back to a fresh database; repair or remove the file to proceed');
			case Success(info):
				Success(info);
		};
	}

	/**
		Upstream `doltserver.ResolveProxiedServerRootPath`:
		1. `BEADS_PROXIED_SERVER_ROOT_PATH` (abs as-is, relative joined to `beadsDir`);
		2. sidecar `root_path` (abs as-is, relative joined to `beadsDir`);
		3. side-effect-free `DoltDirPath` (shared server dir -> `BEADS_DOLT_DATA_DIR` -> metadata `dolt_data_dir` -> `<beadsDir>/dolt`).
	**/
	static function resolveProxiedServerRootPath(beadsDir:String, sidecarRootPath:String):StoreResult<String> {
		final envRoot = environmentValue(PROXIED_ROOT_PATH_ENV);
		if (envRoot != "")
			return Success(resolveSidecarPath(beadsDir, envRoot, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));
		if (sidecarRootPath != "")
			return Success(resolveSidecarPath(beadsDir, sidecarRootPath, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));
		return Success(sideEffectFreeDoltDirPath(beadsDir));
	}

	static function sideEffectFreeDoltDirPath(beadsDir:String):String {
		if (LayeredConfig.forWorkspace(beadsDir).sharedServerMode()) {
			final overrideDir = environmentValue("BEADS_SHARED_SERVER_DIR");
			if (overrideDir != "")
				return FilepathPkg.join(overrideDir, "dolt");
			final home = OsPkg.userHomeDir();
			if (home.value2 == null && home.value1 != "")
				return FilepathPkg.join(home.value1, ".beads", "shared-server", "dolt");
		}
		final envDataDir = environmentValue("BEADS_DOLT_DATA_DIR");
		if (envDataDir != "")
			return resolveSidecarPath(beadsDir, envDataDir, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b));
		if (OsPkg.stat(FilepathPkg.join(beadsDir, "metadata.json")).value2 == null) {
			switch readMetadataFields(beadsDir) {
				case MetadataFields(fields):
					return ConfigProbes.doltDirectory(beadsDir, fields);
				case MetadataAbsent | MetadataFieldsLegacyOnly | MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported:
			}
		}
		return FilepathPkg.join(beadsDir, "dolt");
	}

	/** Upstream `uow.existingServerRoot`. */
	static function existingServerRoot(serverRootDir:String):StoreResult<String> {
		final abs = FilepathPkg.abs(serverRootDir);
		if (abs.value2 != null)
			return Failure('uow: resolving server root dir: ${abs.value2.message}');
		final root = abs.value1;
		final info = OsPkg.stat(root);
		if (info.value2 != null)
			return Failure('uow: existing server root directory: ${info.value2.text()}');
		if (info.value1 == null || !info.value1.isDir())
			return Failure('uow: existing server root directory ${root}: not a directory');
		return Success(root);
	}

	/** Upstream `uow.registerExternalTLSConfig` + `ExternalDoltConfig.TLSClientConfig`. */
	static function registerExternalTlsConfig(external:ExternalDoltConfig):StoreResult<String> {
		if (!external.tlsRequired)
			return Success("");
		final cfg = new TlsConfig();
		cfg.minVersion = TlsPkg.versionTLS12;
		if (external.tlsSkipVerify) {
			cfg.insecureSkipVerify = true;
		} else {
			cfg.serverName = external.tlsServerName != "" ? external.tlsServerName : external.host;
		}
		if (external.tlsCaCert != "") {
			final pem = OsPkg.readFile(external.tlsCaCert);
			if (pem.value2 != null)
				return Failure('ExternalDoltConfig: read TLSCACert: ${pem.value2.text()}');
			final pool = X509Pkg.newCertPool();
			if (!pool.appendCertsFromPEM(pem.value1))
				return Failure('ExternalDoltConfig: TLSCACert ${StrconvPkg.quote(external.tlsCaCert)}: no certificates parsed');
			cfg.rootCAs = pool;
		}
		if (external.tlsCert != "") {
			final loaded = TlsPkg.loadX509KeyPair(external.tlsCert, external.tlsKey);
			if (loaded.value2 != null)
				return Failure('ExternalDoltConfig: load client cert/key: ${loaded.value2.text()}');
			return Failure("ExternalDoltConfig: client mTLS certificates (tls_cert/tls_key) are not supported yet in this build");
		}
		final name = "beads-external-" + externalDoltServerId(external, NetPkg.joinHostPort);
		final regErr = MysqlPkg.registerTLSConfig(name, cfg);
		if (regErr != null)
			return Failure('register TLS config: ${regErr.text()}');
		return Success(name);
	}

	/**
		Upstream `proxy.GetExistingDatabaseProxyServerEndpoint` (`readAndDial` +
		`adoptedEndpoint`), strictly read-only: never takes `proxy.lock` or
		quarantines/replaces records.
	**/
	static function getExistingProxyEndpoint(rootDir:String, wantUpstreamId:String):StoreResult<ProxyEndpoint> {
		final pidPath = FilepathPkg.join(rootDir, PROXIED_PID_FILE);
		final read = OsPkg.readFile(pidPath);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return Failure('attach existing proxy from ${pidPath}: no record');
			return Failure('attach existing proxy from ${pidPath}: I/O error: ${read.value2.text()}');
		}
		final pf = switch decodeProxyPidFile(BytesPkg.newBuffer(read.value1).stringValue()) {
			case Failure(message):
				return Failure('attach existing proxy from ${pidPath}: malformed: ${message}');
			case Success(value): value;
		};
		switch validateProxyPidFileV2(pf) {
			case PidFileLegacy(message):
				return Failure('attach existing proxy from ${pidPath}: legacy: ${message}');
			case PidFileMalformed(message):
				return Failure('attach existing proxy from ${pidPath}: malformed: ${message}');
			case PidFileValid:
		}
		switch ProcidAccess.verify(pf.pid, pf.birth) {
			case ProcidUnverifiable(message):
				return Failure('attach existing proxy from ${pidPath}: identity unverifiable: verify proxy pid ${pf.pid}: ${message}');
			case ProcidNotMatched:
				return Failure('attach existing proxy from ${pidPath}: stale dead');
			case ProcidMatched:
		}
		final expectedRootId = switch resolveRootId(rootDir) {
			case Failure(message):
				return Failure('attach existing proxy from ${pidPath}: identity unverifiable: ${message}');
			case Success(value): value;
		};
		final secret = switch readControlSecret(rootDir) {
			case Failure(message):
				return Failure('attach existing proxy from ${pidPath}: identity unverifiable: ${message}');
			case Success(value): value;
		};
		final reply = switch identifyProxy("127.0.0.1", pf.controlPort, secret) {
			case Failure(message):
				return Failure('attach existing proxy from ${pidPath}: identity mismatch: ${message}');
			case Success(value): value;
		};
		if (!identReplyMatchesPidFile(reply, pf, expectedRootId))
			return Failure('attach existing proxy from ${pidPath}: identity mismatch: authenticated proxy identity does not match its pidfile or workspace');

		final endpoint:ProxyEndpoint = {host: "127.0.0.1", port: pf.port};
		if (!probeTcpPort(endpoint.host, endpoint.port))
			return Failure('attach existing proxy from ${pidPath}: identity mismatch: authenticated proxy data port ${pf.port} is not accepting connections');

		final mismatch = checkUpstreamMatch(rootDir, wantUpstreamId, pf.upstreamId);
		if (mismatch != null)
			return Failure(mismatch);

		return Success(endpoint);
	}

	/** Upstream `identity.RootID`: SHA-256 of symlink-resolved absolute root path. */
	static function resolveRootId(rootDir:String):StoreResult<String> {
		final abs = FilepathPkg.abs(rootDir);
		if (abs.value2 != null)
			return Failure('identity: absolute root path: ${abs.value2.message}');
		final resolved = FilepathPkg.evalSymlinks(abs.value1);
		if (resolved.value2 != null)
			return Failure('identity: resolve root path: ${resolved.value2.message}');
		return Success(sha256HexString(resolved.value1));
	}

	/** Upstream `identity.ReadSecret`. */
	static function readControlSecret(rootDir:String):StoreResult<String> {
		final read = OsPkg.readFile(FilepathPkg.join(rootDir, PROXIED_SECRET_FILE));
		if (read.value2 != null)
			return Failure('identity: read proxy secret: ${read.value2.text()}');
		return validateProxySecret(BytesPkg.newBuffer(read.value1).stringValue());
	}

	/** Upstream `identity.Identify` over TCP control listener with HMAC-SHA256 verification. */
	static function identifyProxy(host:String, controlPort:Int, secret:String):StoreResult<ProxyIdentReply> {
		final timeout = TimePkg.parseDuration(IDENTITY_PROBE_TIMEOUT).value1;
		final addr = NetPkg.joinHostPort(host, Std.string(controlPort));
		final dialed = NetPkg.dialTimeout("tcp", addr, timeout);
		if (dialed.value2 != null)
			return Failure('identity: dial control listener: ${dialed.value2.text()}');
		final conn = dialed.value1;
		if (conn == null)
			return Failure("identity: dial control listener: nil connection");
		final outcome = try {
			exchangeIdent(conn, secret, timeout);
		} catch (thrown:haxe.Exception) {
			conn.close();
			throw thrown;
		}
		conn.close();
		return outcome;
	}

	static function exchangeIdent(conn:Conn, secret:String, timeout:beadshx.nativeextern.time.Duration):StoreResult<ProxyIdentReply> {
		final deadlineErr = conn.setDeadline(TimePkg.now().add(timeout));
		if (deadlineErr != null)
			return Failure('identity: set control deadline: ${deadlineErr.text()}');

		final nonce = sha256HexString('${UuidPkg.newString()}:${UuidPkg.newString()}').substr(0, PROXIED_IDENT_NONCE_BYTES * 2);

		final wrote = IoPkg.writeString(conn, 'IDENT ${secret} ${nonce}\n');
		if (wrote.value2 != null)
			return Failure('identity: write request: ${wrote.value2.text()}');

		final line = switch readLineBounded(conn, PROXIED_MAX_IDENT_REPLY_BYTES) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		final reply = switch decodeIdentReply(line) {
			case Failure(message): return Failure('identity: decode reply: ${message}');
			case Success(value): value;
		};
		final verifyErr = verifyIdentReply(reply, secret, nonce);
		if (verifyErr != null)
			return Failure(verifyErr);
		return Success(reply);
	}

	static function readLineBounded(conn:Conn, maxBytes:Int):StoreResult<String> {
		final out = new Buffer();
		final zero = BytesPkg.newBufferString("\x00").bytes();
		final newlineByte = BytesPkg.newBufferString("\n").bytes()[0];
		final chunk = BytesPkg.repeat(zero, 256);
		var total = 0;
		while (true) {
			final read = conn.read(chunk);
			if (read.value1 > 0) {
				final partBuf = BytesPkg.newBuffer(chunk);
				partBuf.truncate(read.value1);
				final part = partBuf.bytes();
				final nl = BytesPkg.indexByte(part, newlineByte);
				if (nl >= 0) {
					final needed = nl + 1;
					if (total + needed > maxBytes)
						return Failure("identity: oversized reply");
					partBuf.truncate(needed);
					out.write(partBuf.bytes());
					return Success(out.stringValue());
				}
				total += read.value1;
				if (total > maxBytes)
					return Failure("identity: oversized reply");
				out.write(part);
			}
			final err = read.value2;
			if (err != null) {
				if (Errors.matches(err, IoPkg.eof) && total == 0)
					return Failure("identity: request refused");
				return Failure('identity: read reply: ${err.text()}');
			}
		}
	}

	static function probeTcpPort(host:String, port:Int):Bool {
		final timeout = TimePkg.parseDuration(IDENTITY_PROBE_TIMEOUT).value1;
		final dialed = NetPkg.dialTimeout("tcp", NetPkg.joinHostPort(host, Std.string(port)), timeout);
		if (dialed.value2 != null)
			return false;
		if (dialed.value1 != null)
			dialed.value1.close();
		return true;
	}

	/**
		Opens the read-only proxied MySQL pool, verifies database existence
		without creating or migrating, and runs team-server schema + identity
		checks when `topology.teamServer` is true.
	**/
	static function openAndCheckSchema(beadsDir:String, absRoot:String, endpoint:ProxyEndpoint, topology:ProxiedTopology, rootUser:String,
			tlsConfigName:String):ServerSessionOpen {
		final ctx = ContextPkg.background();
		final identErr = validateSqlIdentifier(topology.database, StrconvPkg.quote);
		if (identErr != null)
			return ServerSessionUnavailable(proxiedDatabaseNotFoundError(topology.database, topology.teamServer, 'db: UseDatabase: ${identErr}',
				StrconvPkg.quote), []);

		// Step 1: verify database exists on the proxy without creating/migrating.
		final initOpen = openProxiedDb(ctx, endpoint, "", rootUser, topology.rootPassword, tlsConfigName);
		final initDb = switch initOpen {
			case Failure(message): return ServerSessionUnavailable(message, []);
			case Success(db): db;
		};
		final existence = checkDatabaseExists(ctx, initDb, topology.database);
		final initCloseErr = initDb.close();
		switch existence {
			case ProxyDbExists:
			case ProxyDbMissing:
				return ServerSessionUnavailable(proxiedDatabaseNotFoundError(topology.database, topology.teamServer, 'unknown database ${topology.database}',
					StrconvPkg.quote), []);
			case ProxyDbCheckFailed(message):
				return ServerSessionUnavailable('uow: init schema: ${message}', []);
		}
		if (initCloseErr != null)
			return ServerSessionUnavailable('uow: close init db: ${initCloseErr.message}', []);

		// Step 2: open target database pool.
		final targetDb = switch openProxiedDb(ctx, endpoint, topology.database, rootUser, topology.rootPassword, tlsConfigName) {
			case Failure(message): return ServerSessionUnavailable(message, []);
			case Success(db): db;
		};

		// Step 3: team-server schema + project-identity checks (schema before identity).
		if (topology.teamServer) {
			final checkErr = verifyTeamServerDatabase(ctx, targetDb, topology.database, topology.expectedProjectId);
			if (checkErr != null) {
				final closeErr = targetDb.close();
				final cleanup = closeErr != null ? [ServerSession.ServerSessionCleanupFailure.ServerCloseDatabaseFailed(closeErr)] : [];
				return ServerSessionUnavailable(checkErr, cleanup);
			}
		}

		final resolved:ResolvedServerConfig = {
			beadsDir: beadsDir,
			path: absRoot,
			database: topology.database,
			host: endpoint.host,
			port: endpoint.port,
			portSource: PortSourceUnset,
			portSharedServer: false,
			socket: "",
			user: rootUser,
			password: topology.rootPassword,
			tls: tlsConfigName != "",
			gateway: false,
			autoStart: false,
			disableAutoStart: true
		};
		return ServerSessionOpened(ServerSession.fromDatabase(targetDb, resolved), resolved);
	}

	static function openProxiedDb(ctx:Context, endpoint:ProxyEndpoint, database:String, user:String, password:String, tlsConfigName:String):StoreResult<DB> {
		final cfg = buildProxiedMysqlConfig(endpoint, database, user, password, tlsConfigName);
		final connectorResult = MysqlPkg.newConnector(cfg);
		if (connectorResult.value2 != null)
			return Failure('uow: open db: ${connectorResult.value2.text()}');
		final db = SqlPkg.openDB(connectorResult.value1);
		final pingErr = db.pingContext(ctx);
		if (pingErr != null) {
			final closeErr = db.close();
			if (closeErr != null)
				return Failure('uow: ping db: ${pingErr.message}\n${closeErr.message}');
			return Failure('uow: ping db: ${pingErr.message}');
		}
		return Success(db);
	}

	static function buildProxiedMysqlConfig(endpoint:ProxyEndpoint, database:String, user:String, password:String, tlsConfigName:String):MysqlConfig {
		final cfg = MysqlPkg.newConfig();
		cfg.user = user;
		cfg.passwd = password;
		cfg.net = "tcp";
		cfg.addr = NetPkg.joinHostPort(endpoint.host, Std.string(endpoint.port));
		cfg.dbName = database;
		cfg.parseTime = true;
		cfg.multiStatements = true;
		cfg.allowNativePasswords = true;
		cfg.clientFoundRows = true;
		cfg.timeout = TimePkg.parseDuration(PROXY_DIAL_TIMEOUT).value1;
		cfg.tlsConfig = tlsConfigName != "" ? tlsConfigName : "false";
		return cfg;
	}

	static function checkDatabaseExists(ctx:Context, initDb:DB, database:String):ProxyDatabaseExists {
		final begun = initDb.beginTx(ctx, new TxOptions());
		if (begun.value2 != null)
			return ProxyDbCheckFailed('uow: pin connection: ${begun.value2.message}');
		final tx = begun.value1;
		final query = tx.queryContext(ctx, "SHOW DATABASES");
		if (query.value2 != null) {
			tx.rollback();
			return ProxyDbCheckFailed('uow: switching to database: ${query.value2.message}');
		}
		final rows = query.value1;
		var found = false;
		while (rows.next()) {
			final name = new NullString();
			final scanError = rows.scan(name);
			if (scanError != null) {
				rows.close();
				tx.rollback();
				return ProxyDbCheckFailed('uow: switching to database: ${scanError.message}');
			}
			if (name.valid && name.string == database) {
				found = true;
				break;
			}
		}
		final rowsError = rows.err();
		rows.close();
		tx.rollback();
		if (rowsError != null)
			return ProxyDbCheckFailed('uow: switching to database: ${rowsError.message}');
		return found ? ProxyDbExists : ProxyDbMissing;
	}

	/**
		Upstream `checkTeamServerSchema` followed by `checkTeamServerIdentity`
		(`internal/storage/uow/team_server_schema.go`).
	**/
	static function verifyTeamServerDatabase(ctx:Context, db:DB, database:String, expectedProjectId:String):Null<String> {
		final begun = db.beginTx(ctx, new TxOptions());
		if (begun.value2 != null)
			return 'uow: init schema: uow: pin connection: ${begun.value2.message}';
		final tx = begun.value1;
		final result = verifyTeamServerInTx(ctx, tx, database, expectedProjectId);
		tx.rollback();
		return result;
	}

	static function verifyTeamServerInTx(ctx:Context, tx:Tx, database:String, expectedProjectId:String):Null<String> {
		// 1. Schema version check.
		final version = switch readSchemaVersion(ctx, tx) {
			case Failure(message): return 'uow: init schema: uow: team-server schema check: ${message}';
			case Success(v): v;
		};
		final schemaErr = teamServerSchemaError(database, version, PROXIED_LATEST_SCHEMA_VERSION, StrconvPkg.quote);
		if (schemaErr != null)
			return schemaErr;
		if (version > PROXIED_LATEST_SCHEMA_VERSION && !ignoresSchemaSkew())
			return 'uow: init schema: schema version mismatch: database is at v${version}, binary expects v${PROXIED_LATEST_SCHEMA_VERSION}';

		// 2. Project identity check (only after schema check proves metadata table exists).
		if (expectedProjectId == "")
			return null;
		final dbProjectId = switch readProjectId(ctx, tx) {
			case Failure(message): return 'uow: init schema: uow: team-server identity check on database ${StrconvPkg.quote(database)}: ${message}';
			case Success(v): v;
		};
		return teamServerIdentityError(database, expectedProjectId, dbProjectId, StrconvPkg.quote);
	}

	static function readSchemaVersion(ctx:Context, tx:Tx):StoreResult<Int> {
		final queried = tx.queryNativeContext(ctx, "SELECT COALESCE(MAX(version), 0) FROM schema_migrations");
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return Success(0);
			return Failure(queried.error.text());
		}
		final rows = queried.rows;
		var version = 0;
		if (rows.next()) {
			final v = new NullInt64();
			final scanErr = rows.scanNative(v);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			if (v.valid) {
				final parsed = Std.parseInt(StrconvPkg.formatInt(v.value, 10));
				if (parsed != null)
					version = parsed;
			}
		}
		final rowsErr = rows.errNative();
		rows.closeNative();
		if (rowsErr != null)
			return Failure(rowsErr.text());
		return Success(version);
	}

	static function readProjectId(ctx:Context, tx:Tx):StoreResult<String> {
		final queried = tx.queryNativeContext(ctx, "SELECT value FROM metadata WHERE key = ?", "_project_id");
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		var found = "";
		if (rows.next()) {
			final value = new NullString();
			final scanErr = rows.scanNative(value);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			if (value.valid)
				found = value.string;
		}
		final rowsErr = rows.errNative();
		rows.closeNative();
		if (rowsErr != null)
			return Failure(rowsErr.text());
		return Success(found);
	}
}
