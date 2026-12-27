package beadshx.store.uow;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.mysql.Config as MysqlConfig;
import beadshx.nativeextern.mysql.MysqlPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.ProxiedServerRules.PROXIED_SIDECAR_FILE;
import beadshx.store.ProxiedServerRules.decodeProxiedClientInfo;
import beadshx.store.ProxiedServerRules.externalDoltServerId;
import beadshx.store.ProxiedSession;
import beadshx.store.ServerOpen.ResolvedServerConfig;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.ServerSessionRules.clampedMaxIdle;
import beadshx.store.StoreResult;
import beadshx.store.uow.ServerUnitOfWorkRunner.ServerUnitOfWorkOptions;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.UnitOfWorkTypes.RetryPolicy;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;

/** Configuration for a one-shot proxied-server write transaction. */
typedef ProxiedWriteConfig = {
	final beadsDir:String;
	final ?databaseOverride:String;
	final ?readOnly:Bool;
	final ?closed:Bool;
	final ?context:Context;
	final ?retryPolicy:RetryPolicy;
	final ?ephemeral:Bool;
	final ?captureHeadRevisionOnNoOp:Bool;
}

/**
	CGO-free proxied Dolt server write session built by composing
	`ProxiedSession.open` (topology, sidecar, PID v2 + `ProcidAccess`,
	HMAC-SHA256 `IDENT`, external TLS registration, and team-server schema +
	project-identity checks) with `WriteSqlPkg.openWriteMysqlDB` and
	`ServerUnitOfWorkRunner`.

	Why: proxied-server writes (including `bd serve` over a proxied workspace)
	must authenticate the running proxy and enforce team-server identity checks
	before opening a write-capable MySQL pool, without touching CGO or adding
	any method to `EmbeddedWritePort`.
**/
@:goNative
final class ProxiedWriteSession {
	static inline final PROXY_DIAL_TIMEOUT = "5s";

	final database:WriteDB;

	/** Resolved proxied connection parameters verified during open. */
	public final config:ResolvedServerConfig;

	var closed:Bool;

	function new(database:WriteDB, config:ResolvedServerConfig) {
		this.database = database;
		this.config = config;
		this.closed = false;
	}

	/**
		Verifies and attaches to an already-running proxied Dolt server for
		`beadsDir` and opens a write-capable MySQL pool targeting `databaseOverride`
		(or the workspace's configured database when empty).

		@param beadsDir Target `.beads` workspace directory.
		@param databaseOverride Optional `--database` override.
		@return Opened `ProxiedWriteSession` or an exact upstream-compatible error string.
	**/
	public static function open(beadsDir:String, databaseOverride:String = ""):StoreResult<ProxiedWriteSession> {
		final resolved:ResolvedServerConfig = switch ProxiedSession.open(beadsDir, databaseOverride) {
			case ServerSessionUnavailable(message, _):
				return Failure(message);
			case ServerSessionOpened(readSession, cfg):
				readSession.close();
				cfg;
		};

		final tlsConfigName = resolveRegisteredTlsName(beadsDir, resolved.tls);
		final mysqlCfg = buildProxiedWriteMysqlConfig(resolved, tlsConfigName);
		final connectorResult = MysqlPkg.newConnector(mysqlCfg);
		if (connectorResult.value2 != null)
			return Failure('failed to open uow provider: uow: open db: ${connectorResult.value2.text()}');

		final db = WriteSqlPkg.openWriteMysqlDB(connectorResult.value1);
		final pingErr = db.pingNativeContext(ContextPkg.background());
		if (pingErr != null) {
			final closeErr = db.closeNative();
			if (closeErr != null)
				return Failure('failed to open uow provider: uow: ping db: ${pingErr.text()}\n${closeErr.text()}');
			return Failure('failed to open uow provider: uow: ping db: ${pingErr.text()}');
		}

		return Success(new ProxiedWriteSession(db, resolved));
	}

	/**
		Tunes connection pool limits on this proxied write pool (mirrors
		`uow.PoolTuner` for `bd serve`, `internal/httpapi/server.go:82-87`).

		@param maxOpen Maximum open connections.
		@param maxIdle Maximum idle connections.
		@param idleTimeSpec Go duration string for `SetConnMaxIdleTime`.
		@param lifetimeSpec Go duration string for `SetConnMaxLifetime`.
	**/
	public function setPoolLimits(maxOpen:Int, maxIdle:Int, idleTimeSpec:String, lifetimeSpec:String):Void {
		final effectiveIdle = clampedMaxIdle(maxOpen, maxIdle);
		database.setMaxOpenConns(maxOpen);
		database.setMaxIdleConns(effectiveIdle);
		final idleDur = TimePkg.parseDuration(idleTimeSpec);
		if (idleDur.value2 == null)
			database.setConnMaxIdleTime(idleDur.value1);
		final lifeDur = TimePkg.parseDuration(lifetimeSpec);
		if (lifeDur.value2 == null)
			database.setConnMaxLifetime(lifeDur.value1);
	}

	/**
		Runs `body` inside one pinned-connection Dolt unit-of-work transaction
		over the proxied MySQL pool, with bounded retries on serialization errors.

		@param body Transaction callback against a confined `UnitOfWorkTx`.
		@param context Optional Go context.
		@param retryPolicy Optional retry policy (defaults to `ServerUnitOfWorkRunner.DEFAULT_RETRY_POLICY`).
		@param ephemeral When true, commits with plain SQL `COMMIT` instead of `DOLT_COMMIT`.
		@param captureHeadRevisionOnNoOp When true, reads `DOLT_HASHOF('HEAD')` on no-op commit.
		@return Committed result or structured unit-of-work failure.
	**/
	public function runTx<T>(body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>, ?context:Context, ?retryPolicy:RetryPolicy, ephemeral:Bool = false,
			captureHeadRevisionOnNoOp:Bool = false):UnitOfWorkResult<T> {
		final effectiveCtx = context != null ? context : ContextPkg.background();
		final policy = retryPolicy != null ? retryPolicy : ServerUnitOfWorkRunner.DEFAULT_RETRY_POLICY;
		final opts:ServerUnitOfWorkOptions = {
			context: effectiveCtx,
			readOnly: false,
			closed: closed,
			validate: null,
			captureHeadRevisionOnNoOp: captureHeadRevisionOnNoOp,
			keepDatabaseOpen: true,
			ephemeral: ephemeral
		};
		return ServerUnitOfWorkRunner.runOnPool(database, policy, opts, body, delayMs -> Sys.sleep(delayMs / 1000.0));
	}

	/**
		Closes the underlying proxied MySQL pool. Repeated calls are no-ops.

		@return `null` on clean close, or the close error message.
	**/
	public function close():Null<String> {
		if (closed)
			return null;
		closed = true;
		final err = database.closeNative();
		var errText:Null<String> = null;
		if (err != null)
			errText = err.text();
		return errText;
	}

	/**
		One-shot convenience helper: attaches to the proxied server for `config`,
		runs `body` inside a pinned unit-of-work transaction, and closes the pool.

		@param config Proxied workspace, database override, guard, and retry settings.
		@param body Transaction callback.
		@return Committed result or structured unit-of-work failure.
	**/
	public static function run<T>(config:ProxiedWriteConfig, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>):UnitOfWorkResult<T> {
		final ctx = config.context != null ? config.context : ContextPkg.background();
		if (config.closed == true)
			return UoWFailed(new UnitOfWorkFailure(StoreClosed, ServerUnitOfWorkRunner.ERR_CLOSED, false));
		if (config.readOnly == true)
			return UoWFailed(new UnitOfWorkFailure(ReadOnly, ServerUnitOfWorkRunner.ERR_READ_ONLY, false));
		final ctxErr = ctx.errNative();
		if (ctxErr != null)
			return UoWFailed(new UnitOfWorkFailure(Cancelled, ctxErr.text(), false));

		final session = switch open(config.beadsDir, config.databaseOverride != null ? config.databaseOverride : "") {
			case Failure(message):
				return UoWFailed(new UnitOfWorkFailure(StorageError, message, false));
			case Success(opened):
				opened;
		};

		final outcome = try {
			session.runTx(body, ctx, config.retryPolicy, config.ephemeral == true, config.captureHeadRevisionOnNoOp == true);
		} catch (thrown:haxe.Exception) {
			session.close();
			throw thrown;
		};
		final closeErr = session.close();
		if (closeErr != null) {
			return switch outcome {
				case UoWCommitted(_, _, _):
					UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(PostCommitCleanup),
						'${ServerUnitOfWorkRunner.ERR_COMMIT_INDETERMINATE}: close proxied write pool: $closeErr', false, [closeErr]));
				case UoWFailed(_):
					outcome;
			};
		}
		return outcome;
	}

	static function buildProxiedWriteMysqlConfig(resolved:ResolvedServerConfig, tlsConfigName:String):MysqlConfig {
		final cfg = MysqlPkg.newConfig();
		cfg.user = resolved.user;
		cfg.passwd = resolved.password;
		cfg.net = "tcp";
		cfg.addr = NetPkg.joinHostPort(resolved.host, Std.string(resolved.port));
		cfg.dbName = resolved.database;
		cfg.parseTime = true;
		cfg.multiStatements = false;
		cfg.allowNativePasswords = true;
		cfg.clientFoundRows = true;
		cfg.timeout = TimePkg.parseDuration(PROXY_DIAL_TIMEOUT).value1;
		cfg.tlsConfig = tlsConfigName != "" ? tlsConfigName : "false";
		return cfg;
	}

	static function resolveRegisteredTlsName(beadsDir:String, tlsEnabled:Bool):String {
		if (!tlsEnabled || beadsDir == "")
			return "";
		final read = OsPkg.readFile(FilepathPkg.join(beadsDir, PROXIED_SIDECAR_FILE));
		if (read.value2 != null)
			return "true";
		return switch decodeProxiedClientInfo(BytesPkg.newBuffer(read.value1).stringValue()) {
			case Success(info) if (info.external != null && info.external.tlsRequired):
				"beads-external-" + externalDoltServerId(info.external, NetPkg.joinHostPort);
			case _:
				"true";
		};
	}
}
