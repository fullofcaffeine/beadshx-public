package beadshx.store.uow;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.errors.Errors.ErrorMatch;
import beadshx.nativeextern.mysql.MySqlError;
import beadshx.nativeextern.mysql.MysqlPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.SchemaSkewRefusal;
import beadshx.store.SchemaSkew.schemaSkewRefusalError;
import beadshx.store.ServerOpen;
import beadshx.store.ServerOpen.ResolvedServerConfig;
import beadshx.store.ServerOpen.ServerOpenOutcome;
import beadshx.store.ServerSession;
import beadshx.store.ServerSessionRules.DEFAULT_CONN_MAX_IDLE_TIME;
import beadshx.store.ServerSessionRules.DEFAULT_CONN_MAX_LIFETIME;
import beadshx.store.ServerSessionRules.DEFAULT_MAX_IDLE_CONNS;
import beadshx.store.ServerSessionRules.DEFAULT_MAX_OPEN_CONNS;
import beadshx.store.ServerSessionRules.PING_RETRY_INITIAL_SECONDS;
import beadshx.store.ServerSessionRules.PING_RETRY_MAX_SECONDS;
import beadshx.store.ServerSessionRules.clampedMaxIdle;
import beadshx.store.ServerSessionRules.isRetryableServerErrorText;
import beadshx.store.ServerSessionRules.validateDatabaseName;
import beadshx.store.StoreResult;
import beadshx.store.uow.ServerUnitOfWorkRunner.ServerUnitOfWorkOptions;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.UnitOfWorkTypes.RetryPolicy;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;

/** Configuration for a one-shot direct Dolt SQL-server write transaction. */
typedef ServerWriteConfig = {
	final beadsDir:String;
	final ?selectedDatabase:String;
	final ?readOnly:Bool;
	final ?closed:Bool;
	final ?context:Context;
	final ?retryPolicy:RetryPolicy;
	final ?ephemeral:Bool;
	final ?disableAutoStart:Bool;
	final ?emitWarningsOnReachable:Bool;
	final ?captureHeadRevisionOnNoOp:Bool;
}

/**
	CGO-free direct Dolt SQL-server write session built on `ServerOpen`,
	`ServerSession.buildMysqlConfig`, `WriteSqlPkg.openWriteMysqlDB`, and
	`ServerUnitOfWorkRunner`.

	Why: direct server-mode writes (CLI commands and `bd serve`) need a real
	MySQL write pool that compiles identically in both `portable-nocgo` and
	`release-cgo` builds without adding any method to `EmbeddedWritePort`.

	What: validates the workspace through `ServerOpen.checkWorkspace`, opens a
	write-capable `*sql.DB` pool over `go-sql-driver/mysql`, applies pool
	limits, and executes pinned-connection Dolt transactions via
	`ServerUnitOfWorkRunner`.
**/
@:goNative
final class ServerWriteSession {
	final database:WriteDB;

	/** Resolved connection configuration for this open write pool. */
	public final config:ResolvedServerConfig;

	var closed:Bool;

	function new(database:WriteDB, config:ResolvedServerConfig) {
		this.database = database;
		this.config = config;
		this.closed = false;
	}

	/**
		Opens a live CGO-free write session against the configured direct Dolt
		SQL server for `beadsDir`.

		@param beadsDir Target `.beads` workspace directory.
		@param databaseOverride Optional database name override.
		@param disableAutoStart When true, suppresses auto-start attempts during open.
		@param emitWarningsOnReachable Whether to flush buffered warnings when reachable.
		@return Opened `ServerWriteSession` or an error string.
	**/
	public static function open(beadsDir:String, ?databaseOverride:String, disableAutoStart:Bool = true,
			emitWarningsOnReachable:Bool = true):StoreResult<ServerWriteSession> {
		return switch ServerOpen.checkWorkspace(beadsDir, {
			readOnly: false,
			disableAutoStart: disableAutoStart,
			emitWarningsOnReachable: emitWarningsOnReachable
		}) {
			case ServerOpenFailed(message):
				Failure(message);
			case ServerOpenReachable(resolved):
				final effectiveConfig = if (databaseOverride != null && databaseOverride != "" && databaseOverride != resolved.database) {
					overrideDatabase(resolved, databaseOverride);
				} else {
					resolved;
				};
				openResolved(effectiveConfig);
		};
	}

	/**
		Opens a live write-capable MySQL pool from an already-validated
		`ResolvedServerConfig`.

		@param resolved Pre-validated direct server connection parameters.
		@return Opened `ServerWriteSession` or an error string.
	**/
	public static function openResolved(resolved:ResolvedServerConfig):StoreResult<ServerWriteSession> {
		if (!resolved.gateway) {
			final nameErr = validateDatabaseName(resolved.database);
			if (nameErr != null)
				return Failure('failed to open database: invalid database name ${StrconvPkg.quote(resolved.database)}: $nameErr');
		}

		final ctx = ContextPkg.background();
		final mysqlCfg = ServerSession.buildMysqlConfig(resolved, resolved.database);
		final connectorResult = MysqlPkg.newConnector(mysqlCfg);
		if (connectorResult.value2 != null)
			return Failure('failed to open database: failed to open Dolt server connection: ${connectorResult.value2.text()}');

		final db = WriteSqlPkg.openWriteMysqlDB(connectorResult.value1);
		applyDefaultPoolLimits(db);

		final pingErr = pingWithBackoff(ctx, db);
		if (pingErr != null) {
			db.closeNative();
			return Failure('failed to open database: failed to ping Dolt database: ${pingErr.text()}');
		}

		// Enforce direct-server forward schema drift check (same check as ServerSession.checkDirectServerSchema).
		if (resolved.beadsDir == "" || !SchemaSkewChecks.isChecked(resolved.beadsDir)) {
			final begun = db.beginWriteTx(ctx, new TxOptions());
			if (begun.error != null) {
				db.closeNative();
				return Failure('failed to open database: failed to check schema drift: ${begun.error.text()}');
			}
			final tx = begun.tx;
			final refusal = try {
				ServerSession.checkDirectServerSchemaInTx(ctx, tx, resolved.beadsDir);
			} catch (thrown:haxe.Exception) {
				tx.rollbackNative();
				db.closeNative();
				throw thrown;
			};
			tx.rollbackNative();
			if (refusal != null) {
				db.closeNative();
				switch refusal {
					case DatabaseAhead(_, _):
						throw new SchemaSkewAbort(refusal);
					case _:
						return Failure('failed to open database: ${schemaSkewRefusalError(refusal)}');
				}
			}
		}

		return Success(new ServerWriteSession(db, resolved));
	}

	/**
		Tunes connection pool limits on this session (mirrors `uow.PoolTuner`
		for `bd serve`, `internal/httpapi/server.go:82-87`).

		@param maxOpen Maximum open connections in the pool.
		@param maxIdle Maximum idle connections in the pool.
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
		Runs `body` inside one pinned-connection unit-of-work transaction on
		this session's pool, with bounded retries on serialization conflicts.

		@param body Transaction callback against a confined `UnitOfWorkTx`.
		@param context Optional Go context (defaults to `context.Background()`).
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
		Commits any uncommitted working-set changes on this server session via
		`CALL DOLT_COMMIT('-Am', ?)`, treating "nothing to commit" as a clean no-op.

		@param message Dolt commit message.
		@param context Optional Go context.
		@return `UoWCommitted(true, ...)` when a commit landed, `false` on no-op, or failure.
	**/
	public function commitPending(message:String, ?context:Context):UnitOfWorkResult<Bool> {
		final effectiveMessage = message != "" ? message : "bd: commit";
		return switch runTx(_ -> TxCommit(true, effectiveMessage), context, UnitOfWorkRetry.NO_RETRY_POLICY, false) {
			case UoWCommitted(_, revision, doltCommitted):
				UoWCommitted(doltCommitted, revision, doltCommitted);
			case UoWFailed(failure):
				UoWFailed(failure);
		};
	}

	/**
		Closes the underlying MySQL connection pool. Repeated calls are no-ops.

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
		One-shot convenience helper: opens a direct server write session for
		`config`, runs `body` with retry policy, and closes the pool on exit.

		@param config Workspace, database, guard, and retry settings.
		@param body Transaction callback.
		@return Committed outcome or structured unit-of-work failure.
	**/
	public static function run<T>(config:ServerWriteConfig, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>):UnitOfWorkResult<T> {
		final ctx = config.context != null ? config.context : ContextPkg.background();
		if (config.closed == true)
			return UoWFailed(new UnitOfWorkFailure(StoreClosed, ServerUnitOfWorkRunner.ERR_CLOSED, false));
		if (config.readOnly == true)
			return UoWFailed(new UnitOfWorkFailure(ReadOnly, ServerUnitOfWorkRunner.ERR_READ_ONLY, false));
		final ctxErr = ctx.errNative();
		if (ctxErr != null)
			return UoWFailed(new UnitOfWorkFailure(Cancelled, ctxErr.text(), false));

		final session = switch open(config.beadsDir, config.selectedDatabase, config.disableAutoStart != false, config.emitWarningsOnReachable != false) {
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
						'${ServerUnitOfWorkRunner.ERR_COMMIT_INDETERMINATE}: close server write pool: $closeErr', false, [closeErr]));
				case UoWFailed(_):
					outcome;
			};
		}
		return outcome;
	}

	/**
		Best-effort port of upstream `doltserver.FlushWorkingSet`
		(`internal/doltserver/doltserver.go:1547-1626`): connects to `host:port`
		without selecting a database, lists non-system databases, checks
		`dolt_status`, and commits any uncommitted changes before `bd dolt stop`.

		Confined to `beadshx.store.uow` so `WriteSqlPkg` never escapes ADR 0009.

		@param host Server hostname or IP.
		@param port Server TCP port.
		@param user MySQL user (defaults to `"root"`).
		@param password MySQL password (may be empty).
		@param tls Whether TLS is enabled.
		@return Count of flushed databases on success, or an error string.
	**/
	public static function flushWorkingSet(host:String, port:Int, user:String = "root", password:String = "", tls:Bool = false):StoreResult<Int> {
		final timeout = TimePkg.parseDuration("10s").value1;
		final timed = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final ctx = timed.context;

		final cfg = MysqlPkg.newConfig();
		cfg.user = user != "" ? user : "root";
		cfg.passwd = password;
		cfg.net = "tcp";
		cfg.addr = NetPkg.joinHostPort(host, Std.string(port));
		cfg.dbName = "";
		cfg.parseTime = true;
		cfg.multiStatements = false;
		cfg.allowNativePasswords = true;
		cfg.tlsConfig = tls ? "true" : "false";
		cfg.timeout = TimePkg.parseDuration("5s").value1;

		final connectorRes = MysqlPkg.newConnector(cfg);
		if (connectorRes.value2 != null) {
			timed.cancel();
			return Failure('flush: failed to open connection: ${connectorRes.value2.text()}');
		}
		final db = WriteSqlPkg.openWriteMysqlDB(connectorRes.value1);
		db.setMaxOpenConns(1);
		db.setConnMaxLifetime(timeout);

		final pingErr = db.pingNativeContext(ctx);
		if (pingErr != null) {
			db.closeNative();
			timed.cancel();
			return Failure('flush: server not reachable: ${pingErr.text()}');
		}

		final queried = db.queryNativeContext(ctx, "SHOW DATABASES");
		if (queried.error != null) {
			db.closeNative();
			timed.cancel();
			return Failure('flush: failed to list databases: ${queried.error.text()}');
		}

		final databases = new Array<String>();
		final rows = queried.rows;
		while (rows.next()) {
			final name = new NullString();
			if (rows.scanNative(name) == null && name.valid) {
				final dbName = name.string;
				if (dbName != "information_schema" && dbName != "mysql" && dbName != "performance_schema" && validateDatabaseName(dbName) == null)
					databases.push(dbName);
			}
		}
		rows.closeNative();

		var flushed = 0;
		for (dbName in databases) {
			final statusQuery = db.queryNativeContext(ctx, 'SELECT COUNT(*) FROM `$dbName`.dolt_status');
			if (statusQuery.error != null)
				continue;
			final statusRows = statusQuery.rows;
			var dirtyCount = 0;
			if (statusRows.next()) {
				final countPtr = go.NativePointer.of(0);
				if (statusRows.scanNative(countPtr) == null)
					dirtyCount = countPtr.get();
			}
			statusRows.closeNative();
			if (dirtyCount <= 0)
				continue;

			final useRes = db.execNativeContext(ctx, 'USE `$dbName`');
			if (useRes.error != null)
				continue;
			final commitRes = db.execNativeContext(ctx, "CALL DOLT_COMMIT('-Am', 'auto-flush: commit working set before server stop')");
			if (commitRes.error == null)
				flushed++;
		}

		db.closeNative();
		timed.cancel();
		return Success(flushed);
	}

	static function applyDefaultPoolLimits(db:WriteDB):Void {
		final maxOpen = DEFAULT_MAX_OPEN_CONNS;
		final maxIdle = clampedMaxIdle(maxOpen, DEFAULT_MAX_IDLE_CONNS);
		db.setMaxOpenConns(maxOpen);
		db.setMaxIdleConns(maxIdle);
		db.setConnMaxLifetime(TimePkg.parseDuration(DEFAULT_CONN_MAX_LIFETIME).value1);
		db.setConnMaxIdleTime(TimePkg.parseDuration(DEFAULT_CONN_MAX_IDLE_TIME).value1);
	}

	static function pingWithBackoff(ctx:Context, db:WriteDB):Null<go.NativeError> {
		final started = TimePkg.now();
		var delay = PING_RETRY_INITIAL_SECONDS;
		while (true) {
			final err = db.pingNativeContext(ctx);
			if (err == null)
				return null;
			if (!isRetryablePingError(err))
				return err;
			final elapsed = TimePkg.since(started).seconds();
			if (elapsed + delay >= PING_RETRY_MAX_SECONDS)
				return err;
			Sys.sleep(delay);
			delay = delay * 1.5;
			if (delay > 1.0)
				delay = 1.0;
		}
	}

	static function isRetryablePingError(error:go.NativeError):Bool {
		if (error == null)
			return false;
		final matched:ErrorMatch<MySqlError> = Errors.asType(error);
		if (matched.matched && matched.value.number == 1105)
			return isRetryableServerErrorText(matched.value.message.toLowerCase(), true);
		return isRetryableServerErrorText(error.text().toLowerCase(), false);
	}

	static function overrideDatabase(base:ResolvedServerConfig, database:String):ResolvedServerConfig {
		return {
			beadsDir: base.beadsDir,
			path: base.path,
			database: database,
			host: base.host,
			port: base.port,
			portSource: base.portSource,
			portSharedServer: base.portSharedServer,
			socket: base.socket,
			user: base.user,
			password: base.password,
			tls: base.tls,
			gateway: base.gateway,
			autoStart: base.autoStart,
			disableAutoStart: base.disableAutoStart
		};
	}
}
