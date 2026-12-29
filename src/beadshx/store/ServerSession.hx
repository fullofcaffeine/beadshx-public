package beadshx.store;

import beadshx.config.LayeredConfig;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.DB;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.SqlPkg;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.errors.Errors.ErrorMatch;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.mysql.Config;
import beadshx.nativeextern.mysql.MySqlError;
import beadshx.nativeextern.mysql.MysqlPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.DatabaseErrors.isDatabaseNotFound;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SchemaSkew.SchemaCursorRead;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.SchemaSkewRefusal;
import beadshx.store.SchemaSkew.checkForwardDriftCursor;
import beadshx.store.SchemaSkew.checkTeamServerCursor;
import beadshx.store.SchemaSkew.schemaSkewRefusalError;
import beadshx.store.SchemaSkewRules;
import beadshx.store.ServerOpen.ResolvedServerConfig;
import beadshx.store.ServerOpen.ServerOpenOutcome;
import beadshx.store.ServerSessionRules.DEFAULT_CONNECT_TIMEOUT;
import beadshx.store.ServerSessionRules.DEFAULT_CONN_MAX_IDLE_TIME;
import beadshx.store.ServerSessionRules.DEFAULT_CONN_MAX_LIFETIME;
import beadshx.store.ServerSessionRules.DEFAULT_MAX_IDLE_CONNS;
import beadshx.store.ServerSessionRules.DEFAULT_MAX_OPEN_CONNS;
import beadshx.store.ServerSessionRules.DEFAULT_POOL_READ_TIMEOUT;
import beadshx.store.ServerSessionRules.DEFAULT_POOL_WRITE_TIMEOUT;
import beadshx.store.ServerSessionRules.PING_RETRY_INITIAL_SECONDS;
import beadshx.store.ServerSessionRules.PING_RETRY_MAX_SECONDS;
import beadshx.store.ServerSessionRules.clampedMaxIdle;
import beadshx.store.ServerSessionRules.databaseNotFoundError;
import beadshx.store.ServerSessionRules.isRetryableServerErrorText;
import beadshx.store.ServerSessionRules.mysqlNetwork;
import beadshx.store.ServerSessionRules.mysqlTlsConfig;
import beadshx.store.ServerSessionRules.validateDatabaseName;

/** One release step that failed on a server session. */
enum ServerSessionCleanupFailure {
	ServerRollbackFailed(error:go.Error);
	ServerCloseDatabaseFailed(error:go.Error);
}

/** The result of `ServerSession.open`. */
enum ServerSessionOpen {
	ServerSessionOpened(session:ServerSession, config:ResolvedServerConfig);
	ServerSessionUnavailable(message:String, cleanup:Array<ServerSessionCleanupFailure>);
}

/** The result of one server read transaction. */
enum ServerRead<T> {
	ServerReadNotStarted(message:String, cleanup:Array<ServerSessionCleanupFailure>);
	ServerReadFinished(value:T, cleanup:Array<ServerSessionCleanupFailure>);
}

private enum DatabaseExistenceCheck {
	DatabaseExists;
	DatabaseMissing;
	DatabaseCheckFailed(message:String);
}

/**
	One live read-only Dolt SQL server session, owned by authored Haxe with no
	CGO requirement.

	Why: `ServerOpen` (beadshx-93q9.6.6) owns the direct-server open checks and
	fail-fast dial precheck; this module owns the live half (`beadshx-93q9.6.7`):
	opening a `database/sql` pool over the independent `go-sql-driver/mysql`
	externs with upstream's pool limits, verifying database existence via
	`SHOW DATABASES`, pinging with exponential backoff, and running read-only
	transactions that every route-neutral `Sql*` reader (`(Context, Tx)`) can
	use on both CGO and no-CGO builds.

	What: a read-only port of upstream `internal/storage/dolt/store.go`'s
	`openServerConnection` and `applyPoolLimits`:
	- `open` runs `ServerOpen.checkWorkspace`, validates `database`, verifies
	  database existence (skipped for gateway servers, matching upstream),
	  opens the pooled `*sql.DB` with upstream's limits (`10` max open, `5` max
	  idle, `1h` max lifetime, `20s` max idle time, `5s` dial timeout, `10s`
	  read/write timeouts), and pings with retryable-error backoff;
	- `read` begins a transaction (`BeginTx`), runs the caller's body, and
	  always rolls back (neither `DB` nor `Tx` exposes exec or commit);
	- `close` closes the `*sql.DB` pool cleanly;
	- `withRead` opens, reads, and closes, releasing resources on every path;
	- server-mode schema forward-drift guard (`internal/storage/dolt/store.go:1922`)
	  runs once per `beadsDir` via `SchemaSkewChecks` after ping succeeds, and
	  proxied/team-server exact-v65 enforcement (`internal/storage/uow/team_server_schema.go`)
	  is available through `checkTeamServerSchema` / `openProxiedResolved`.

	Later (outside `beadshx-m12-01`): server project-identity check (`beadshx-m08.76`).
**/
@:goNative
final class ServerSession {
	final database:DB;

	/** The resolved connection parameters for this open session. */
	public final config:ResolvedServerConfig;

	function new(database:DB, config:ResolvedServerConfig) {
		this.database = database;
		this.config = config;
	}

	/** Wraps an already-opened read-only `database/sql.DB` pool (used by `ProxiedSession`). */
	public static function fromDatabase(database:DB, config:ResolvedServerConfig):ServerSession {
		return new ServerSession(database, config);
	}

	/**
		Wraps an already-opened proxied-server `database/sql.DB` pool after
		enforcing the appropriate schema guard (cached per `config.beadsDir` via
		`SchemaSkewChecks`):
		- `teamServer == true`: exact v65 via `checkTeamServerSchema` (`current == 0`
		  -> `TeamServerNoSchema` (`bts init`), `current < 65` -> `TeamServerBehind`
		  (`bts migrate`, no `BD_IGNORE_SCHEMA_SKEW` hatch), `current > 65` ->
		  `DatabaseAhead` honoring `BD_IGNORE_SCHEMA_SKEW=1`);
		- `teamServer == false`: forward-drift guard via `checkDirectServerSchema`.

		On refusal, closes `database` before aborting or returning unavailable.
	**/
	public static function openProxiedResolved(database:DB, config:ResolvedServerConfig, teamServer:Bool):ServerSessionOpen {
		final ctx = ContextPkg.background();
		final refusal = teamServer ? checkTeamServerSchema(ctx, database, config.beadsDir,
			config.database) : checkDirectServerSchema(ctx, database, config.beadsDir);
		if (refusal != null) {
			final cleanup = closeDatabase(database);
			switch refusal {
				case DatabaseAhead(_, _) | TeamServerNoSchema(_) | TeamServerBehind(_, _, _):
					throw new SchemaSkewAbort(refusal);
				case ForwardCheckFailed(error) if (teamServer):
					return ServerSessionUnavailable(SchemaSkewRules.formatTeamServerCheckFailedError(error), cleanup);
				case _:
					return ServerSessionUnavailable('failed to open database: ${schemaSkewRefusalError(refusal)}', cleanup);
			}
		}
		return ServerSessionOpened(new ServerSession(database, config), config);
	}

	/**
		Opens a live read-only Dolt SQL server session for `beadsDir`.
		Returns `ServerSessionUnavailable` with upstream's exact
		`failed to open database: ...` error wording on any failure.
	**/
	public static function open(beadsDir:String, emitWarningsOnReachable = true, databaseOverride:String = ""):ServerSessionOpen {
		return switch ServerOpen.checkWorkspace(beadsDir, {
			readOnly: true,
			disableAutoStart: true,
			emitWarningsOnReachable: emitWarningsOnReachable
		}) {
			case ServerOpenFailed(message): ServerSessionUnavailable(message, []);
			case ServerOpenReachable(resolved):
				final effective = if (databaseOverride != null && databaseOverride != "" && databaseOverride != resolved.database) {
					overrideDatabase(resolved, databaseOverride);
				} else {
					resolved;
				};
				openResolved(effective);
		};
	}

	/**
		Opens a live read-only Dolt SQL server pool from an already-validated
		`ResolvedServerConfig` (useful for both `open` and targeted tests).
	**/
	public static function openResolved(resolved:ResolvedServerConfig):ServerSessionOpen {
		final ctx = ContextPkg.background();
		final targetConfig = buildMysqlConfig(resolved, resolved.database);
		final connectorResult = MysqlPkg.newConnector(targetConfig);
		if (connectorResult.value2 != null) {
			return ServerSessionUnavailable('failed to open database: failed to open Dolt server connection: ${connectorResult.value2.text()}', []);
		}
		final db = SqlPkg.openDB(connectorResult.value1);
		applyPoolLimits(db);

		if (resolved.gateway) {
			final gatewayPingError = db.pingContext(ctx);
			if (gatewayPingError != null) {
				final cleanup = closeDatabase(db);
				return
					ServerSessionUnavailable('failed to open database: failed to connect to gateway server ${resolved.host}:${resolved.port} (database ${StrconvPkg.quote(resolved.database)}): ${gatewayPingError.message}',
					cleanup);
			}
			return enforceDirectServerSchema(ctx, db, resolved);
		}

		final nameError = validateDatabaseName(resolved.database);
		if (nameError != null) {
			final cleanup = closeDatabase(db);
			return ServerSessionUnavailable('failed to open database: invalid database name ${StrconvPkg.quote(resolved.database)}: ${nameError}', cleanup);
		}

		switch checkDatabaseExists(ctx, resolved) {
			case DatabaseExists:
			case DatabaseMissing:
				final cleanup = closeDatabase(db);
				final syncRemote = resolved.beadsDir == "" ? "" : LayeredConfig.forWorkspace(resolved.beadsDir).getString("sync.remote");
				final message = databaseNotFoundError(resolved.host, resolved.port, resolved.database, hasBackupFiles(resolved.beadsDir), syncRemote);
				return ServerSessionUnavailable('failed to open database: ${message}', cleanup);
			case DatabaseCheckFailed(message):
				final cleanup = closeDatabase(db);
				return ServerSessionUnavailable('failed to open database: ${message}', cleanup);
		}

		final retryPingError = pingWithBackoff(ctx, db);
		if (retryPingError != null) {
			final cleanup = closeDatabase(db);
			return
				ServerSessionUnavailable('failed to open database: database ${StrconvPkg.quote(resolved.database)} not available after CREATE DATABASE: ${retryPingError.text()}',
				cleanup);
		}

		final pingError = db.pingContext(ctx);
		if (pingError != null) {
			final cleanup = closeDatabase(db);
			return ServerSessionUnavailable('failed to open database: failed to ping Dolt database: ${pingError.message}', cleanup);
		}

		return enforceDirectServerSchema(ctx, db, resolved);
	}

	/**
		Runs upstream `schema.CheckForwardDrift` (`internal/storage/dolt/store.go:1922`)
		against an open direct-server or gateway `db` pool, cached per `beadsDir`
		via `SchemaSkewChecks`. Returns `null` when allowed, or the refusal.
	**/
	public static function checkDirectServerSchema(ctx:Context, db:DB, beadsDir:String):Null<SchemaSkewRefusal> {
		if (beadsDir != "" && SchemaSkewChecks.isChecked(beadsDir))
			return null;
		final cursor = readSchemaCursor(ctx, db);
		return finishDirectServerSchemaCheck(cursor, beadsDir);
	}

	/**
		Runs upstream `schema.CheckForwardDrift` inside an active read transaction
		`tx`, cached per `beadsDir` via `SchemaSkewChecks`.
	**/
	public static function checkDirectServerSchemaInTx(ctx:Context, tx:Tx, beadsDir:String):Null<SchemaSkewRefusal> {
		if (beadsDir != "" && SchemaSkewChecks.isChecked(beadsDir))
			return null;
		final cursor = readSchemaCursorInTx(ctx, tx);
		return finishDirectServerSchemaCheck(cursor, beadsDir);
	}

	/**
		Runs upstream `uow.checkTeamServerSchema` (`internal/storage/uow/team_server_schema.go:13-35`)
		against an open proxied/team-server `db` pool, cached per `beadsDir` via
		`SchemaSkewChecks`: enforces exact v65 (`current == 0` -> `TeamServerNoSchema`,
		`current < 65` -> `TeamServerBehind` with NO `BD_IGNORE_SCHEMA_SKEW` hatch,
		`current > 65` -> `DatabaseAhead` honoring `BD_IGNORE_SCHEMA_SKEW=1`).
	**/
	public static function checkTeamServerSchema(ctx:Context, db:DB, beadsDir:String, database:String):Null<SchemaSkewRefusal> {
		if (beadsDir != "" && SchemaSkewChecks.isChecked(beadsDir))
			return null;
		final cursor = readSchemaCursor(ctx, db);
		return finishTeamServerSchemaCheck(cursor, beadsDir, database);
	}

	/**
		Runs upstream `uow.checkTeamServerSchema` inside an active read transaction
		`tx`, cached per `beadsDir` via `SchemaSkewChecks`.
	**/
	public static function checkTeamServerSchemaInTx(ctx:Context, tx:Tx, beadsDir:String, database:String):Null<SchemaSkewRefusal> {
		if (beadsDir != "" && SchemaSkewChecks.isChecked(beadsDir))
			return null;
		final cursor = readSchemaCursorInTx(ctx, tx);
		return finishTeamServerSchemaCheck(cursor, beadsDir, database);
	}

	/**
		Reads `SELECT COALESCE(MAX(version), 0) FROM schema_migrations` in an
		active read transaction `tx`, classifying missing database / missing
		table / empty result / SQL errors cleanly for `SchemaSkew` evaluators.
	**/
	public static function readSchemaCursorInTx(ctx:Context, tx:Tx):SchemaCursorRead {
		final queried = tx.queryNativeContext(ctx, "SELECT COALESCE(MAX(version), 0) FROM schema_migrations");
		if (queried.error != null)
			return classifyCursorError(queried.error);
		final rows = queried.rows;
		if (!rows.next()) {
			final rowError = rows.errNative();
			rows.closeNative();
			return rowError != null ? classifyCursorError(rowError) : CursorNoRow;
		}
		final version = new NullInt64();
		final scanError = rows.scanNative(version);
		final closeError = rows.closeNative();
		if (scanError != null)
			return classifyCursorError(scanError);
		if (closeError != null)
			return classifyCursorError(closeError);
		if (!version.valid)
			return CursorVersion(0);
		final formatted = StrconvPkg.formatInt(version.value, 10);
		final parsed = Std.parseInt(formatted);
		return parsed == null ? CursorReadFailed('invalid schema_migrations version: ${formatted}') : CursorVersion(parsed);
	}

	static function enforceDirectServerSchema(ctx:Context, db:DB, resolved:ResolvedServerConfig):ServerSessionOpen {
		final refusal = checkDirectServerSchema(ctx, db, resolved.beadsDir);
		if (refusal != null) {
			final cleanup = closeDatabase(db);
			switch refusal {
				case DatabaseAhead(_, _):
					throw new SchemaSkewAbort(refusal);
				case _:
					return ServerSessionUnavailable('failed to open database: ${schemaSkewRefusalError(refusal)}', cleanup);
			}
		}
		return ServerSessionOpened(new ServerSession(db, resolved), resolved);
	}

	static function finishDirectServerSchemaCheck(cursor:SchemaCursorRead, beadsDir:String):Null<SchemaSkewRefusal> {
		final refusal = checkForwardDriftCursor(cursor);
		if (refusal != null)
			return refusal;
		if (beadsDir != "" && !cursor.match(CursorDatabaseMissing))
			SchemaSkewChecks.markChecked(beadsDir);
		return null;
	}

	static function finishTeamServerSchemaCheck(cursor:SchemaCursorRead, beadsDir:String, database:String):Null<SchemaSkewRefusal> {
		final refusal = checkTeamServerCursor(cursor, database);
		if (refusal != null)
			return refusal;
		if (beadsDir != "" && !cursor.match(CursorDatabaseMissing))
			SchemaSkewChecks.markChecked(beadsDir);
		return null;
	}

	static function readSchemaCursor(ctx:Context, db:DB):SchemaCursorRead {
		final begun = db.beginTx(ctx, new TxOptions());
		if (begun.value2 != null)
			return CursorReadFailed(begun.value2.message);
		final tx = begun.value1;
		final cursor = try {
			readSchemaCursorInTx(ctx, tx);
		} catch (thrown:haxe.Exception) {
			tx.rollback();
			throw thrown;
		}
		tx.rollback();
		return cursor;
	}

	static function classifyCursorError(error:go.NativeError):SchemaCursorRead {
		if (isDatabaseNotFound(error))
			return CursorDatabaseMissing;
		return isTableNotExist(error) ? CursorTableMissing(error.text()) : CursorReadFailed(error.text());
	}

	/**
		Proves that the direct-server read-only store can be opened and closed
		cleanly without running a command query.
	**/
	public static function validateOpen(beadsDir:String, emitWarningsOnReachable = false):StoreResult<Bool> {
		return switch open(beadsDir, emitWarningsOnReachable) {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _):
				final cleanup = session.close();
				final closeMessage = joinReadErrors(null, cleanup);
				closeMessage != null ? Failure(closeMessage) : Success(true);
		};
	}

	/**
		Opens a live server session, runs one read-only transaction `body`, and
		closes the pool on every exit path (including thrown exceptions).
	**/
	public static function withRead<T>(beadsDir:String, body:(Context, Tx) -> T, emitWarningsOnReachable = true):ServerRead<T> {
		return switch open(beadsDir, emitWarningsOnReachable) {
			case ServerSessionUnavailable(message, cleanup): ServerReadNotStarted(message, cleanup);
			case ServerSessionOpened(session, _):
				var closeFailures:Array<ServerSessionCleanupFailure> = [];
				final outcome = try {
					session.read(ContextPkg.background(), body);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				closeFailures = session.close();
				switch outcome {
					case ServerReadNotStarted(message, cleanup):
						ServerReadNotStarted(message, cleanup.concat(closeFailures));
					case ServerReadFinished(value, cleanup):
						ServerReadFinished(value, cleanup.concat(closeFailures));
				}
		};
	}

	/**
		Unwraps a `ServerRead<StoreResult<T>>` into a `StoreResult<T>`, joining
		any body failure with rollback/close cleanup failures.
	**/
	public static function unwrapRead<T>(read:ServerRead<StoreResult<T>>):StoreResult<T> {
		return switch read {
			case ServerReadNotStarted(message, cleanup):
				final joined = joinReadErrors(message, cleanup);
				Failure(joined == null ? message : joined);
			case ServerReadFinished(result, cleanup):
				final bodyError = switch result {
					case Failure(message): message;
					case Success(_): null;
				};
				final joined = joinReadErrors(bodyError, cleanup);
				if (joined != null) Failure(joined); else result;
		};
	}

	/**
		Runs `body` inside one read-only transaction and always rolls it back.
		Neither `DB` nor `Tx` exposes exec or commit in this read-only build.
	**/
	public function read<T>(context:Context, body:(Context, Tx) -> T):ServerRead<T> {
		final begun = database.beginTx(context, new TxOptions());
		if (begun.value2 != null)
			return ServerReadNotStarted('failed to begin transaction: ${begun.value2.message}', []);
		final transaction = begun.value1;
		final value = try {
			body(context, transaction);
		} catch (thrown:haxe.Exception) {
			transaction.rollback();
			throw thrown;
		}
		final cleanup = new Array<ServerSessionCleanupFailure>();
		final rollbackError = transaction.rollback();
		if (rollbackError != null)
			cleanup.push(ServerRollbackFailed(rollbackError));
		return ServerReadFinished(value, cleanup);
	}

	/** Closes the underlying `database/sql` connection pool. */
	public function close():Array<ServerSessionCleanupFailure> {
		return closeDatabase(database);
	}

	/**
		Joins an optional body failure and any cleanup failures into one
		readable error string, matching `EmbeddedReadWording.joinReadErrors`.
	**/
	public static function joinReadErrors(bodyError:Null<String>, cleanup:Array<ServerSessionCleanupFailure>):Null<String> {
		final parts = new Array<String>();
		if (bodyError != null && bodyError != "")
			parts.push(bodyError);
		for (failure in cleanup) {
			switch failure {
				case ServerRollbackFailed(error):
					parts.push('rollback: ${error.message}');
				case ServerCloseDatabaseFailed(error):
					parts.push('close database: ${error.message}');
			}
		}
		var joined:Null<String> = null;
		if (parts.length > 0)
			joined = parts.join("; ");
		return joined;
	}

	/**
		Builds the typed `mysql.Config` matching upstream's `doltutil.ServerDSN`
		plus `buildServerDSN`'s pool read/write timeouts.
	**/
	public static function buildMysqlConfig(resolved:ResolvedServerConfig, database:String):Config {
		final cfg = MysqlPkg.newConfig();
		cfg.user = resolved.user;
		cfg.passwd = resolved.password;
		cfg.net = mysqlNetwork(resolved.socket);
		cfg.addr = resolved.socket != "" ? resolved.socket : NetPkg.joinHostPort(resolved.host, Std.string(resolved.port));
		cfg.dbName = database;
		cfg.parseTime = true;
		cfg.multiStatements = false;
		cfg.interpolateParams = true;
		cfg.allowNativePasswords = true;
		cfg.tlsConfig = mysqlTlsConfig(resolved.tls);
		cfg.timeout = TimePkg.parseDuration(DEFAULT_CONNECT_TIMEOUT).value1;
		cfg.readTimeout = TimePkg.parseDuration(DEFAULT_POOL_READ_TIMEOUT).value1;
		cfg.writeTimeout = TimePkg.parseDuration(DEFAULT_POOL_WRITE_TIMEOUT).value1;
		return cfg;
	}

	/**
		Applies upstream's connection pool limits (`applyPoolLimits` in
		`internal/storage/dolt/store.go:2233`).
	**/
	public static function applyPoolLimits(db:DB):Void {
		final maxOpen = DEFAULT_MAX_OPEN_CONNS;
		final maxIdle = clampedMaxIdle(maxOpen, DEFAULT_MAX_IDLE_CONNS);
		db.setMaxOpenConns(maxOpen);
		db.setMaxIdleConns(maxIdle);
		db.setConnMaxLifetime(TimePkg.parseDuration(DEFAULT_CONN_MAX_LIFETIME).value1);
		db.setConnMaxIdleTime(TimePkg.parseDuration(DEFAULT_CONN_MAX_IDLE_TIME).value1);
	}

	/**
		Upstream `databaseExistsOnServer`: connects without selecting a
		database and runs `SHOW DATABASES` inside a read transaction for exact
		name matching (avoiding `LIKE` underscore wildcard bugs).
	**/
	static function checkDatabaseExists(ctx:Context, resolved:ResolvedServerConfig):DatabaseExistenceCheck {
		final initConfig = buildMysqlConfig(resolved, "");
		final connectorResult = MysqlPkg.newConnector(initConfig);
		if (connectorResult.value2 != null)
			return DatabaseCheckFailed('failed to open init connection: ${connectorResult.value2.text()}');
		final initDB = SqlPkg.openDB(connectorResult.value1);
		initDB.setMaxOpenConns(1);
		final outcome = queryDatabaseExists(ctx, initDB, resolved);
		initDB.close();
		return outcome;
	}

	static function queryDatabaseExists(ctx:Context, initDB:DB, resolved:ResolvedServerConfig):DatabaseExistenceCheck {
		final begun = initDB.beginTx(ctx, new TxOptions());
		if (begun.value2 != null)
			return
				DatabaseCheckFailed('failed to check if database ${StrconvPkg.quote(resolved.database)} exists on server ${resolved.host}:${resolved.port}: ${begun.value2.message}');
		final tx = begun.value1;
		final query = tx.queryContext(ctx, "SHOW DATABASES");
		if (query.value2 != null) {
			tx.rollback();
			return
				DatabaseCheckFailed('failed to check if database ${StrconvPkg.quote(resolved.database)} exists on server ${resolved.host}:${resolved.port}: ${query.value2.message}');
		}
		final rows = query.value1;
		var found = false;
		while (rows.next()) {
			final name = new NullString();
			final scanError = rows.scan(name);
			if (scanError != null) {
				rows.close();
				tx.rollback();
				return
					DatabaseCheckFailed('failed to check if database ${StrconvPkg.quote(resolved.database)} exists on server ${resolved.host}:${resolved.port}: ${scanError.message}');
			}
			if (name.valid && name.string == resolved.database) {
				found = true;
				break;
			}
		}
		final rowsError = rows.err();
		rows.close();
		tx.rollback();
		if (rowsError != null)
			return
				DatabaseCheckFailed('failed to check if database ${StrconvPkg.quote(resolved.database)} exists on server ${resolved.host}:${resolved.port}: ${rowsError.message}');
		return found ? DatabaseExists : DatabaseMissing;
	}

	/**
		Upstream `openServerConnection` catalog-ready ping backoff
		(`InitialInterval = 100ms`, `MaxElapsedTime = 10s`), retrying only
		transient connection/catalog errors.
	**/
	static function pingWithBackoff(ctx:Context, db:DB):Null<go.NativeError> {
		final started = TimePkg.now();
		var delay = PING_RETRY_INITIAL_SECONDS;
		while (true) {
			final err = db.pingNativeContext(ctx);
			if (err == null)
				return null;
			if (!isRetryableServerError(err))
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

	static function isRetryableServerError(error:go.NativeError):Bool {
		if (error == null)
			return false;
		final matched:ErrorMatch<MySqlError> = Errors.asType(error);
		if (matched.matched && matched.value.number == 1105)
			return isRetryableServerErrorText(matched.value.message.toLowerCase(), true);
		return isRetryableServerErrorText(error.text().toLowerCase(), false);
	}

	/** Upstream `HasBackupFiles` (`internal/storage/dolt/errors.go:203`). */
	static function hasBackupFiles(beadsDir:String):Bool {
		if (beadsDir == "")
			return false;
		final backupDir = FilepathPkg.join(beadsDir, "backup");
		final matched = FilepathPkg.glob(FilepathPkg.join(backupDir, "*.jsonl"));
		if (matched.value2 != null)
			return false;
		final files = matched.value1;
		for (index in 0...files.length) {
			final stat = OsPkg.stat(files[index]);
			if (stat.value2 == null && stat.value1 != null && !stat.value1.isDir())
				return true;
		}
		return false;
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

	static function closeDatabase(db:DB):Array<ServerSessionCleanupFailure> {
		final cleanup = new Array<ServerSessionCleanupFailure>();
		final err = db.close();
		if (err != null)
			cleanup.push(ServerCloseDatabaseFailed(err));
		return cleanup;
	}
}
