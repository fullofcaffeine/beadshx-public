package beadshx.store;

import beadshx.nativeextern.backoff.BackoffPkg;
import beadshx.nativeextern.backoff.ExponentialBackOff;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.DB;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.SqlPkg;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.doltdriver.Config;
import beadshx.nativeextern.doltdriver.Connector;
import beadshx.nativeextern.doltdriver.DoltDriverPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isDatabaseNotFound;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.EmbeddedDatabaseLookup.hasIncompleteDatabaseDirectory;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedDatabaseName.resolveEmbeddedDatabaseName;
import beadshx.store.InvalidDatabaseName.InvalidDatabaseNameStep;
import beadshx.store.RemoteMigrateGate.MigrationContentHash;
import beadshx.store.RemoteMigrateGate.RemoteGateOutcome;
import beadshx.store.RemoteMigrateGate.RemoteGateRead;
import beadshx.store.RemoteMigrateGate.RemoteGateReads;
import beadshx.store.RemoteMigrateGate.evaluateRemoteGate;
import beadshx.store.RemoteMigrateGate.remoteGateReadOnlyWarning;
import beadshx.store.RemoteMigrateGate.remoteGateWorkingSetReconcileWarning;
import beadshx.store.SchemaMigrateAccess;
import beadshx.store.SchemaMigratePort.SchemaEnsureOutcome;
import beadshx.store.SchemaSkew.BINARY_SCHEMA_VERSION;
import beadshx.store.SchemaSkew.SchemaCursorRead;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewBoundary;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.SchemaSkewWarning;
import beadshx.store.SchemaSkew.checkSchemaCursorForIntent;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.SchemaSkew.openIntentPolicy;
import haxe.io.Path;

/** The step that failed before a read could run its body. */
enum EmbeddedSessionStage {
	/** `embedded.NewConnector` refused the configuration, for example because the store directory does not exist. */
	SessionConnector;

	/** `(*sql.DB).PingContext` could not open a connection to the engine. */
	SessionPing;

	/** The selected database name is not an identifier: upstream `OpenSQL` refuses it after the ping. */
	SessionDatabaseName;

	/** `(*sql.DB).BeginTx` could not start the read transaction. */
	SessionBegin;
}

/** One release step that failed. Lists of these keep upstream's order: rollback, the database, then the connector. */
enum EmbeddedSessionCleanupFailure {
	SessionRollbackFailed(error:go.Error);
	SessionCloseDatabaseFailed(error:go.Error);
	SessionCloseConnectorFailed(error:go.Error);
}

/** The result of `EmbeddedSession.open`. */
enum EmbeddedSessionOpen {
	EmbeddedSessionOpened(session:EmbeddedSession);

	/** Nothing is left open. `cleanup` lists the release steps that also failed. */
	EmbeddedSessionUnavailable(stage:EmbeddedSessionStage, error:go.Error, cleanup:Array<EmbeddedSessionCleanupFailure>);
}

/** The result of one read transaction. */
enum EmbeddedRead<T> {
	/** The body did not run. `cleanup` lists the release steps that also failed. */
	EmbeddedReadNotStarted(stage:EmbeddedSessionStage, error:go.Error, cleanup:Array<EmbeddedSessionCleanupFailure>);

	/** The body ran and returned `value`. `cleanup` is empty when every release step succeeded. */
	EmbeddedReadFinished(value:T, cleanup:Array<EmbeddedSessionCleanupFailure>);
}

/**
	One open embedded Dolt database, owned by authored Haxe and read-only.

	Why: every embedded read used to open the Dolt connector itself, each with
	its own commit identity, only some with a ping, and none with upstream's
	retry policy for a locked database. This module is the one place that opens
	the store, so later work (the schema skew check, snapshots and Haxe-owned
	writes) has one session to build on.

	What: a port of upstream `internal/storage/embeddeddolt`:
	- `open` is `OpenSQL` (open.go): commit identity `beads` / `beads@local`,
	  multi-statement mode, the selected database, an exponential backoff that
	  waits up to 5 seconds between attempts until the context ends, a pool of
	  at most two connections, a ping, and the refusal of a database name that
	  is not an identifier. The first open of a workspace in the process then
	  runs the schema skew check of `openReadOnly` (store.go);
	- `read` is the read half of `withConn` (store.go): begin a transaction,
	  run the body, and roll the transaction back;
	- `close` is `OpenSQL`'s cleanup function: close the `*sql.DB`, then the
	  connector;
	- `withRead` is `withConn(ctx, false, fn)`: open, read, and close, with
	  every resource released on every path, also when the body throws.

	How: each step returns its native error instead of a message, so each
	caller keeps the words it showed before. The session has no way to commit
	or run a statement outside a transaction: `Tx` and `DB` have no exec or
	commit extern. A later unit of work adds a write transaction next to `read`
	and is the only code that may reach a commit.

	Upstream steps that are not here yet:
	- `OpenSQL` runs ``USE `db` `` and sets the branch head with `SET`. Those
	  need an exec outside a transaction, which this read-only build does not
	  have. The connector already starts every connection in the selected
	  database. A missing database therefore fails at the first query of the
	  body, as the readers did before; the schema check leaves that error to
	  the body. A command refuses an invalid name before it opens a session,
	  with the words of upstream's store open (`validateEmbeddedDatabase`).
	- Upstream's cleanup ignores `context.Canceled` from each close; this one
	  does not. The pinned engine never returns it (`BackgroundThreads.Shutdown`
	  returns nil), and haxe.go cannot yet read a Go package error variable
	  such as `context.Canceled`.
	- `withConn` also refuses a closed store, refuses a commit on a read-only
	  store and scopes the events journal. A closed session fails at `BeginTx`
	  instead, and the other two steps concern writes.

	Each reader opens its own session, as each upstream store call opens its
	own connection. One session kept open across readers would hold the
	database lock while the native facade opens the same database, and the
	facade's backoff would then wait for it forever.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedSession {
	/** Upstream `embeddeddolt.commitName`; Dolt uses it only for commits. */
	public static inline final COMMIT_NAME = "beads";

	/** Upstream `embeddeddolt.commitEmail`. */
	public static inline final COMMIT_EMAIL = "beads@local";

	/** Upstream `db.SetMaxOpenConns(2)` and `db.SetMaxIdleConns(2)`. */
	static inline final MAX_CONNECTIONS = 2;

	static var commandScopeActive:Bool = false;
	static var cachedBeadsDir:String = "";
	static var cachedDatabase:String = "";
	static var cachedSession:Null<EmbeddedSession> = null;

	final connector:Connector;
	final database:DB;
	final context:Context;
	var closed = false;

	function new(connector:Connector, database:DB, context:Context) {
		this.connector = connector;
		this.database = database;
		this.context = context;
	}

	/**
		Opens the embedded database of the workspace at `beadsDir`, like
		upstream `OpenSQL(ctx, <beadsDir>/embeddeddolt, database, branch)`.
		`selectedDatabase` is a `--db` database name, or empty for the name
		that the workspace configures (`resolveEmbeddedDatabaseName`).
		`context` is upstream's `ctx`, which bounds the ping, the wait for a
		locked database and the session's reads; without one, the background
		context.

		The first open of `beadsDir` in the process checks the schema version
		as upstream's read-only store open does. A database ahead of the binary,
		or behind it, is not a session failure: upstream stops the whole command
		at that open, so this throws `SchemaSkewAbort` after it closed the
		session, and the command boundary reports it. With
		BD_IGNORE_SCHEMA_SKEW=1 the check gives upstream's warning instead.
		Every open checks as upstream's strict read-only open (`OpenReadOnly`)
		does, also behind the binary: upstream's ordinary read commands would
		migrate such a database first, and this build never migrates. Without
		strict read-only mode, upstream first runs its remote-migrate gate on a
		database behind the binary (`openWithGate`).
	**/
	public static function open(beadsDir:String, selectedDatabase:String, ?context:Context):EmbeddedSessionOpen {
		closeCached();
		return openSession(beadsDir, selectedDatabase, true, context);
	}

	/** Opens the session like `open`, without the schema check. */
	public static function openWithoutCheck(beadsDir:String, selectedDatabase:String):EmbeddedSessionOpen {
		closeCached();
		return openSession(beadsDir, selectedDatabase, false);
	}

	/** Enables command-scoped read-only session reuse for a single CLI invocation. */
	public static function beginCommandScope():Void {
		commandScopeActive = true;
	}

	/** Disables command-scoped read-only session reuse and closes any cached session. */
	public static function endCommandScope():Array<EmbeddedSessionCleanupFailure> {
		commandScopeActive = false;
		return closeCached();
	}

	/**
		Closes and clears any command-scoped cached read-only session.

		Must be called before opening a writable `EmbeddedWriteSession`, before
		parking inside a `--watch` loop, and before process exit so no Dolt
		connector lock is ever held across writes, waits, or `os.Exit`.
	**/
	public static function closeCached():Array<EmbeddedSessionCleanupFailure> {
		final session = cachedSession;
		cachedBeadsDir = "";
		cachedDatabase = "";
		cachedSession = null;
		if (session == null)
			return [];
		return session.close();
	}

	static function canReuseCached(beadsDir:String, context:Null<Context>):Bool {
		return commandScopeActive && context == null && !hasIncompleteDatabaseDirectory(beadsDir);
	}

	static function cachedMatches(beadsDir:String, resolvedDatabase:String):Bool {
		return cachedSession != null && !cachedSession.closed && cachedBeadsDir == beadsDir && cachedDatabase == resolvedDatabase;
	}

	static function acquireCached(beadsDir:String, selectedDatabase:String):EmbeddedSessionOpen {
		final resolvedDb = resolveEmbeddedDatabaseName(beadsDir, selectedDatabase);
		if (cachedMatches(beadsDir, resolvedDb))
			return EmbeddedSessionOpened(cachedSession);
		closeCached();
		return switch open(beadsDir, selectedDatabase, null) {
			case EmbeddedSessionUnavailable(stage, error, cleanup):
				EmbeddedSessionUnavailable(stage, error, cleanup);
			case EmbeddedSessionOpened(session):
				cachedBeadsDir = beadsDir;
				cachedDatabase = resolvedDb;
				cachedSession = session;
				EmbeddedSessionOpened(session);
		};
	}

	static function openSession(beadsDir:String, selectedDatabase:String, checks:Bool, ?context:Context):EmbeddedSessionOpen {
		final pinRefusal = checkToolchainPinBeforeOpen(beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);
		final config = new Config();
		config.directory = Path.join([beadsDir, "embeddeddolt"]);
		config.database = resolveEmbeddedDatabaseName(beadsDir, selectedDatabase);
		config.commitName = COMMIT_NAME;
		config.commitEmail = COMMIT_EMAIL;
		config.multiStatements = true;
		config.backOff = openRetryPolicy();
		final created = DoltDriverPkg.newConnector(config);
		if (created.value2 != null)
			return EmbeddedSessionUnavailable(SessionConnector, created.value2, []);
		final database = SqlPkg.openDoltDB(created.value1);
		// Zero means no limit, as upstream's SetConnMaxIdleTime(0) and SetConnMaxLifetime(0).
		final noLimit = constantDuration("0s");
		database.setMaxOpenConns(MAX_CONNECTIONS);
		database.setMaxIdleConns(MAX_CONNECTIONS);
		database.setConnMaxIdleTime(noLimit);
		database.setConnMaxLifetime(noLimit);
		final session = new EmbeddedSession(created.value1, database, context != null ? context : ContextPkg.background());
		final pingError = database.pingContext(session.context);
		if (pingError != null)
			return EmbeddedSessionUnavailable(SessionPing, pingError, session.close());
		// Upstream's `USE` after this check needs no port: the connector already starts in the database.
		if (goTrimSpace(config.database) != "" && !isEmbeddedDatabaseIdentifier(config.database))
			return EmbeddedSessionUnavailable(SessionDatabaseName, new go.Error(InvalidDatabaseName.error(config.database, OpenSqlName)), session.close());
		if (checks && !SchemaSkewChecks.isChecked(beadsDir)) {
			final cursor = session.readSchemaCursor();
			final intent = SchemaSkewBoundary.openIntent();
			final shouldAutoMigrate = switch intent {
				case PlainOpen | ReadOnlyCommandOpen | WorkingSetReconcileOpen: SchemaMigrateAccess.isAvailable() && (switch cursor {
						case CursorVersion(v) if (v < BINARY_SCHEMA_VERSION): true;
						case CursorVersion(v) if (v == BINARY_SCHEMA_VERSION): session.needsIgnoredLaneHeal();
						case CursorTableMissing(_) | CursorNoRow: true;
						case _: false;
					});
				case NoEmbeddedOpen | StrictReadOnlyOpen | PreviewOpen:
					false;
			};
			if (shouldAutoMigrate) {
				session.close();
				switch SchemaMigrateAccess.ensureUpToDate(beadsDir, config.database, intent) {
					case Success(SchemaEnsuredCurrent(_, _)):
						SchemaSkewChecks.markChecked(beadsDir);
						return openSession(beadsDir, selectedDatabase, false, context);
					case Success(SchemaEnsuredWarnAndContinue(warning)):
						SchemaSkewWarning.holdGateWarning(warning);
						SchemaSkewChecks.markChecked(beadsDir);
						return openSession(beadsDir, selectedDatabase, false, context);
					case Success(SchemaEnsuredRemoteGateStop(stop)):
						SchemaSkewChecks.recordGate(beadsDir, GateStops(stop));
						throw new SchemaSkewAbort(RemoteGateStopped(stop));
					case Success(SchemaEnsuredRemoteGateFailed(error)):
						throw new SchemaSkewAbort(RemoteGateFailed(error));
					case Success(SchemaEnsuredAhead(dbVer, binVer)):
						throw new SchemaSkewAbort(DatabaseAhead(dbVer, binVer));
					case Success(SchemaEnsuredDirtyTables(tables, _)):
						throw new SchemaSkewAbort(DirtyTablesRefusal(tables));
					case Failure(message):
						throw new SchemaSkewAbort(RemoteGateFailed(message));
				}
			}
			if (session.openWithGate(beadsDir, cursor))
				return EmbeddedSessionOpened(session);
			final refusal = checkSchemaCursorForIntent(cursor, intent);
			if (refusal != null) {
				// Upstream openReadOnly ignores the errors of its cleanup here.
				session.close();
				throw new SchemaSkewAbort(refusal);
			}
			// A missing database is no check: the body's first query reports it, and a later open checks.
			if (!cursor.match(CursorDatabaseMissing))
				SchemaSkewChecks.markChecked(beadsDir);
		}
		return EmbeddedSessionOpened(session);
	}

	/**
		Upstream's plain store open (embeddeddolt initSchema) for a database
		behind the binary: its remote-migrate gate before the migration.

		Why: without strict read-only mode upstream does not check that the
		database is behind. It runs the gate, then migrates. A command in
		upstream's `readOnlyCommands` warns at a gate stop and reads the
		database as it is; every other command stops there.
		What: true when the session may go on after the gate's warning. False
		when the gate does not apply, so the caller runs the strict check, which
		refuses where upstream would migrate. Otherwise this closes the session
		and throws the gate's refusal, also where upstream would write.
	**/
	function openWithGate(beadsDir:String, cursor:SchemaCursorRead):Bool {
		final version = switch cursor {
			case CursorVersion(version) if (version < BINARY_SCHEMA_VERSION): version;
			case _: return false;
		};
		// The command decides its intent from its workspace's configuration, so only a database behind the binary asks.
		final intent = SchemaSkewBoundary.openIntent();
		switch intent {
			case ReadOnlyCommandOpen | WorkingSetReconcileOpen | PlainOpen:
			case NoEmbeddedOpen | StrictReadOnlyOpen | PreviewOpen:
				return false;
		}
		final gate = remoteGate(version);
		SchemaSkewChecks.recordGate(beadsDir, gate);
		switch gate {
			case MigratesWithoutGate:
				return false;
			case GateStops(stop) if (intent == ReadOnlyCommandOpen):
				SchemaSkewWarning.holdGateWarning(remoteGateReadOnlyWarning(stop));
				SchemaSkewChecks.markChecked(beadsDir);
				return true;
			case GateStops(stop) if (intent == WorkingSetReconcileOpen):
				SchemaSkewWarning.holdGateWarning(remoteGateWorkingSetReconcileWarning(stop));
				SchemaSkewChecks.markChecked(beadsDir);
				return true;
			case GateStops(stop):
				close();
				throw new SchemaSkewAbort(RemoteGateStopped(stop));
			case GateWrites(write):
				close();
				throw new SchemaSkewAbort(RemoteGateWouldWrite(write));
			case GateReadFailed(error):
				close();
				throw new SchemaSkewAbort(RemoteGateFailed(error));
		}
	}

	/**
		Lightweight read-only probe run on a `main == BINARY_SCHEMA_VERSION`
		database to detect whether the ignored lane (`ignored_schema_migrations < 24`
		or missing `wisps`/`wisp_dependencies` sentinel tables) still needs
		healing via `SchemaMigrateAccess.ensureUpToDate`.
	**/
	function needsIgnoredLaneHeal():Bool {
		return switch read((context, transaction) -> {
			final queried = transaction.queryNativeContext(context, "SELECT COALESCE(MAX(version), 0) FROM ignored_schema_migrations");
			if (queried.error != null)
				return true;
			final rows = queried.rows;
			var ignoredVer = 0;
			if (rows.next()) {
				final v = go.NativePointer.of(0);
				if (rows.scanNative(v) == null)
					ignoredVer = v.get();
			}
			rows.close();
			if (ignoredVer < 24)
				return true;
			final sentQuery = transaction.queryNativeContext(context,
				"SELECT COUNT(*) FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('wisps', 'wisp_dependencies')");
			if (sentQuery.error != null)
				return false;
			final sentRows = sentQuery.rows;
			var sentCount = 0;
			if (sentRows.next()) {
				final c = go.NativePointer.of(0);
				if (sentRows.scanNative(c) == null)
					sentCount = c.get();
			}
			sentRows.close();
			if (sentCount < 2)
				return true;
			final hashQuery = transaction.queryNativeContext(context, "SHOW COLUMNS FROM schema_migrations LIKE 'content_hash'");
			if (hashQuery.error != null)
				return false;
			final hashRows = hashQuery.rows;
			final hasHash = hashRows.next();
			hashRows.close();
			return !hasHash;
		}) {
			case EmbeddedReadFinished(needsHeal, _): needsHeal;
			case EmbeddedReadNotStarted(_, _, _): false;
		};
	}

	/**
		Upstream's remote-migrate gate (`schema.CheckRemoteMigrateGateWithAdopt`)
		for a database at `currentVersion`. Upstream reads on its open
		connection; this reads in one read transaction, which sees the same data.
	**/
	public function remoteGate(currentVersion:Int):RemoteGateOutcome {
		return switch read((context, transaction) -> evaluateRemoteGate(currentVersion, new EmbeddedRemoteGateReads(context, transaction))) {
			case EmbeddedReadNotStarted(_, error, _): GateReadFailed('remote-migrate gate: read current version: ${error.toString()}');
			case EmbeddedReadFinished(outcome, _): outcome;
		};
	}

	/**
		Upstream `schema.CheckForwardDrift` and `schema.CheckBehindDrift`, which
		upstream `openReadOnly` runs right after `OpenSQL`. Both read
		`SELECT COALESCE(MAX(version), 0) FROM schema_migrations` with
		`QueryRowContext` outside a transaction; this build has no statement
		outside a transaction, so the read runs in its own read transaction,
		which sees the same rows. A failed rollback after the read leaves its
		answer as it is, as upstream's plain read has no rollback.
	**/
	function readSchemaCursor():SchemaCursorRead {
		return switch read(readSchemaCursorRow) {
			case EmbeddedReadNotStarted(_, error, _): CursorReadFailed(error.toString());
			case EmbeddedReadFinished(cursor, _): cursor;
		};
	}

	/** The cursor row, read as `(*sql.Row).Scan` reads it, with the same errors. */
	static function readSchemaCursorRow(context:Context, transaction:Tx):SchemaCursorRead {
		final queried = transaction.queryNativeContext(context, "SELECT COALESCE(MAX(version), 0) FROM schema_migrations");
		if (queried.error != null)
			return schemaCursorError(queried.error);
		final rows = queried.rows;
		if (!rows.next()) {
			final rowError = rows.errNative();
			rows.close();
			return rowError != null ? schemaCursorError(rowError) : CursorNoRow;
		}
		final version = go.NativePointer.of(0);
		final scanError = rows.scanNative(version);
		final closeError = rows.closeNative();
		if (scanError != null)
			return schemaCursorError(scanError);
		if (closeError != null)
			return schemaCursorError(closeError);
		return CursorVersion(version.get());
	}

	/** Upstream `currentVersion` takes a missing table as version 0 (`dberrors.IsTableNotExist`). */
	static function schemaCursorError(error:go.NativeError):SchemaCursorRead {
		if (isDatabaseNotFound(error))
			return CursorDatabaseMissing;
		return isTableNotExist(error) ? CursorTableMissing(error.text()) : CursorReadFailed(error.text());
	}

	/**
		Runs `body` in one read transaction and rolls it back, like upstream
		`withConn` with `commit` false, without the open and the close. A
		session can run more than one read.
	**/
	public function read<T>(body:(Context, Tx) -> T):EmbeddedRead<T> {
		final begun = database.beginTx(context, new TxOptions());
		if (begun.value2 != null)
			return EmbeddedReadNotStarted(SessionBegin, begun.value2, []);
		final transaction = begun.value1;
		final value = try body(context, transaction) catch (error:haxe.Exception) {
			transaction.rollback();
			throw error;
		}
		final rollbackError = transaction.rollback();
		return EmbeddedReadFinished(value, rollbackError == null ? [] : [SessionRollbackFailed(rollbackError)]);
	}

	/**
		Closes the database, then the connector, like upstream `OpenSQL`'s
		cleanup function. Both are closed even when the first fails. A second
		call does nothing.
	**/
	public function close():Array<EmbeddedSessionCleanupFailure> {
		if (closed)
			return [];
		closed = true;
		final failures = new Array<EmbeddedSessionCleanupFailure>();
		final databaseError = database.close();
		if (databaseError != null)
			failures.push(SessionCloseDatabaseFailed(databaseError));
		final connectorError = connector.close();
		if (connectorError != null)
			failures.push(SessionCloseConnectorFailed(connectorError));
		return failures;
	}

	/**
		Upstream's pre-run store open, before the command body makes its own
		store calls, each of which opens the store again (`withConn`).

		Why: Dolt opens its engine at each store open, and warns at each open
		about every unfinished database directory beside the database. So the
		number of these warnings follows the number of opens.
		What: the first open of `beadsDir` in the process checks the schema,
		as `open` does. A store that does not open is left to the command's
		first read, which opens it again and reports the error in its words.
	**/
	public static function openForCommand(beadsDir:String, selectedDatabase:String):Void {
		if (canReuseCached(beadsDir, null)) {
			acquireCached(beadsDir, selectedDatabase);
			return;
		}
		openAndClose(beadsDir, selectedDatabase);
	}

	/**
		Upstream's pre-run store open for a command whose body makes no store
		call, such as `bd types --sections`.

		Why: upstream stops such a command when its pre-run cannot open the
		store, so the open must report its failure, which `openForCommand`
		leaves to a later read.
		What: one open and close, which checks the schema as `open` does. A
		store that does not open fails with the words of upstream's pre-run
		(cmd/bd/main.go:1640): `failed to open database: `, then, for the plain
		open without strict read-only mode, `embeddeddolt: init schema: `
		(newStore), then OpenSQL's `embeddeddolt: open db: ` and the error,
		with each failed release step after it on its own line (errors.Join).
		A command refuses a database name that is not an identifier before it
		opens anything, so that refusal never reaches here.
	**/
	public static function openForPreRun(beadsDir:String, selectedDatabase:String):StoreResult<Bool> {
		if (canReuseCached(beadsDir, null)) {
			return switch acquireCached(beadsDir, selectedDatabase) {
				case EmbeddedSessionOpened(_):
					Success(true);
				case EmbeddedSessionUnavailable(_, error, cleanup):
					final schemaStep = openIntentPolicy(SchemaSkewBoundary.openIntent()).wrapsInitSchemaPrefix ? "embeddeddolt: init schema: " : "";
					Failure('failed to open database: ${schemaStep}embeddeddolt: open db: ${EmbeddedReadWording.joinReadErrors(error.toString(), cleanup)}');
			};
		}
		return switch open(beadsDir, selectedDatabase) {
			case EmbeddedSessionOpened(session):
				session.close();
				Success(true);
			case EmbeddedSessionUnavailable(_, error, cleanup):
				final schemaStep = openIntentPolicy(SchemaSkewBoundary.openIntent()).wrapsInitSchemaPrefix ? "embeddeddolt: init schema: " : "";
				Failure('failed to open database: ${schemaStep}embeddeddolt: open db: ${EmbeddedReadWording.joinReadErrors(error.toString(), cleanup)}');
		};
	}

	/**
		The store open of an upstream store call whose data this build takes
		from another read, or does not need.

		Why: Dolt warns at each store open about every unfinished database
		directory beside the database, so a command prints those lines once for
		each of upstream's store calls (`withConn`). Where a read of this build
		carries the data of several upstream calls, or a call reads what this
		build does not print, the command still opens the store for that call.
		What: one open and close, as `openForCommand`; a store that does not
		open is left to the command's own reads.
	**/
	public static function openForStoreCall(beadsDir:String, selectedDatabase:String):Void {
		if (canReuseCached(beadsDir, null)) {
			if (!SchemaSkewChecks.isChecked(beadsDir))
				acquireCached(beadsDir, selectedDatabase);
			return;
		}
		openAndClose(beadsDir, selectedDatabase);
	}

	/**
		The store open of upstream's defer-wake sweep (embeddeddolt
		wakeExpiredDefers), which runs in a write transaction of its own before
		each ready read: GetReadyWork, GetReadyWorkWithCounts and CountReadyWork.

		Why: the sweep opens the store, so Dolt warns once more. A strict
		read-only store refuses the write before it opens (`withConn` returns
		ErrReadOnly), so the sweep opens nothing there.
		What: one open and close outside strict read-only mode. This build never
		writes, so it does not wake an expired defer; it only opens the store as
		the sweep does.
	**/
	public static function openForDeferWake(beadsDir:String, selectedDatabase:String):Void {
		switch SchemaSkewBoundary.openIntent() {
			case StrictReadOnlyOpen | PreviewOpen | NoEmbeddedOpen:
			case ReadOnlyCommandOpen | WorkingSetReconcileOpen | PlainOpen:
				if (canReuseCached(beadsDir, null)) {
					if (!SchemaSkewChecks.isChecked(beadsDir))
						acquireCached(beadsDir, selectedDatabase);
					return;
				}
				openAndClose(beadsDir, selectedDatabase);
		}
	}

	static function openAndClose(beadsDir:String, selectedDatabase:String):Void {
		closeCached();
		switch open(beadsDir, selectedDatabase) {
			case EmbeddedSessionOpened(session):
				session.close();
			case EmbeddedSessionUnavailable(_, _, _):
		}
	}

	/**
		Runs `body` in one read transaction. On clean workspaces with no custom
		`context`, reuses the command-scoped read-only `EmbeddedSession` (rolling
		back the read transaction without tearing down the embedded Dolt engine);
		otherwise opens, reads, and closes a dedicated session.
	**/
	public static function withRead<T>(beadsDir:String, selectedDatabase:String, body:(Context, Tx) -> T, ?context:Context):EmbeddedRead<T> {
		if (canReuseCached(beadsDir, context)) {
			return switch acquireCached(beadsDir, selectedDatabase) {
				case EmbeddedSessionUnavailable(stage, error, cleanup):
					EmbeddedReadNotStarted(stage, error, cleanup);
				case EmbeddedSessionOpened(session):
					final outcome = try session.read(body) catch (error:haxe.Exception) {
						closeCached();
						throw error;
					}
					switch outcome {
						case EmbeddedReadNotStarted(stage, error, cleanup):
							EmbeddedReadNotStarted(stage, error, cleanup.concat(closeCached()));
						case EmbeddedReadFinished(value, cleanup):
							EmbeddedReadFinished(value, cleanup);
					}
			};
		}
		closeCached();
		return switch open(beadsDir, selectedDatabase, context) {
			case EmbeddedSessionUnavailable(stage, error, cleanup):
				EmbeddedReadNotStarted(stage, error, cleanup);
			case EmbeddedSessionOpened(session):
				final outcome = try session.read(body) catch (error:haxe.Exception) {
					session.close();
					throw error;
				}
				final released = session.close();
				switch outcome {
					case EmbeddedReadNotStarted(stage, error, cleanup): EmbeddedReadNotStarted(stage, error, cleanup.concat(released));
					case EmbeddedReadFinished(value, cleanup): EmbeddedReadFinished(value, cleanup.concat(released));
				}
		};
	}

	/**
		Upstream's `backoff.NewExponentialBackOff()` with `MaxElapsedTime` 0 and
		`MaxInterval` 5 seconds. With a policy, the driver fails an open of a
		locked database at once and tries again until the context ends; without
		one, it would open the database read-only after a short wait.
	**/
	static function openRetryPolicy():ExponentialBackOff {
		final policy = BackoffPkg.newExponentialBackOff();
		policy.maxElapsedTime = constantDuration("0s");
		policy.maxInterval = constantDuration("5s");
		return policy;
	}

	/** A duration written as a valid constant; Go's ParseDuration cannot fail for it. */
	static function constantDuration(text:String):beadshx.nativeextern.time.Duration {
		return TimePkg.parseDuration(text).value1;
	}
}

/**
	The words that one reader puts before a session step that failed before
	its body ran, and upstream's error after the body ran.

	Why: before the shared session, each reader opened the store itself and
	named each failed step in its own words. Commands print those words, so the
	readers keep them for the steps before the body. After the body, upstream
	`withConn` (internal/storage/embeddeddolt/store.go) names no step: it joins
	the body's error, the rollback's and the closes' with `errors.Join`.
	What: one phrase per step before the body, and that join after it.
	How: a reader builds its wording once and passes the session's result
	through `joinedResult`, or through `joinReadErrors` for its own result type.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedReadWording {
	final connector:String;
	final ping:String;
	final begin:String;

	public function new(connector:String, ping:String, begin:String) {
		this.connector = connector;
		this.ping = ping;
		this.begin = begin;
	}

	/**
		`open embedded <noun> connector` and `begin embedded <noun>
		transaction`. A reader that pinged before says `ping embedded <noun>
		database`. A reader that did not ping before uses its begin words for a
		failed ping: the ping meets the same connection error that `BeginTx`
		met before.
	**/
	public static function forNoun(noun:String, pinged:Bool):EmbeddedReadWording {
		final begin = 'begin embedded $noun transaction';
		return new EmbeddedReadWording('open embedded $noun connector', pinged ? 'ping embedded $noun database' : begin, begin);
	}

	/**
		Upstream `withConn`'s error after the body of a read ran: a failed body
		gives `errors.Join(fnErr, tx.Rollback())` and a successful one the bare
		`tx.Rollback()` error; the deferred cleanup then joins the errors of the
		database close and of the connector close. `errors.Join` prints each
		error that is not nil on its own line and adds no words. `cleanup` is in
		upstream's order: rollback, database, connector. Null when the body and
		every release step succeeded.
	**/
	public static function joinReadErrors(bodyError:Null<String>, cleanup:Array<EmbeddedSessionCleanupFailure>):Null<String> {
		final lines = new Array<String>();
		if (bodyError != null)
			lines.push(bodyError);
		for (failure in cleanup)
			lines.push(switch failure {
				case SessionRollbackFailed(error) | SessionCloseDatabaseFailed(error) | SessionCloseConnectorFailed(error): error.toString();
			});
		return lines.length == 0 ? null : lines.join("\n");
	}

	public function stageMessage(stage:EmbeddedSessionStage, error:go.Error):String {
		final words = switch stage {
			case SessionConnector: connector;
			case SessionPing: ping;
			case SessionBegin: begin;
			// Upstream `withConn` returns OpenSQL's refusal as it is.
			case SessionDatabaseName: return error.toString();
		};
		return '$words: ${error.toString()}';
	}

	/**
		The store result of one read as upstream `withConn` returns it: this
		reader's words for a step before the body; after the body, the body's
		value, or `joinReadErrors` when the body or a release step failed.
	**/
	public function joinedResult<T>(read:EmbeddedRead<StoreResult<T>>):StoreResult<T> {
		return switch read {
			case EmbeddedReadNotStarted(stage, error, _): Failure(stageMessage(stage, error));
			case EmbeddedReadFinished(Failure(message), cleanup): Failure(joinReadErrors(message, cleanup));
			case EmbeddedReadFinished(value, cleanup):
				final released = joinReadErrors(null, cleanup);
				released == null ? value : Failure(released);
		};
	}
}

/** The reads of upstream's remote-migrate gate, with upstream's queries, in one read transaction. */
@:goBuildConstraint("cgo")
@:goNative
private final class EmbeddedRemoteGateReads implements RemoteGateReads {
	final context:Context;
	final transaction:Tx;

	public function new(context:Context, transaction:Tx) {
		this.context = context;
		this.transaction = transaction;
	}

	public function remoteCount():RemoteGateRead<Int> {
		final queried = transaction.queryNativeContext(context, "SELECT COUNT(*) FROM dolt_remotes");
		if (queried.error != null)
			return isTableNotExist(queried.error) ? GateValue(0) : GateError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowError = rows.errNative();
			rows.close();
			if (rowError != null)
				return isTableNotExist(rowError) ? GateValue(0) : GateError(rowError.text());
			return GateError("sql: no rows in result set");
		}
		final count = go.NativePointer.of(0);
		final scanError = rows.scanNative(count);
		rows.close();
		if (scanError != null)
			return isTableNotExist(scanError) ? GateValue(0) : GateError(scanError.text());
		return GateValue(count.get());
	}

	public function contentHashes():RemoteGateRead<Array<MigrationContentHash>> {
		return readHashes("SELECT version, content_hash FROM schema_migrations");
	}

	public function activeBranch():Null<String> {
		final queried = transaction.queryNativeContext(context, "SELECT active_branch()");
		if (queried.error != null)
			return null;
		final rows = queried.rows;
		final branch = new NullString();
		final found = rows.next() && rows.scanNative(branch) == null;
		rows.close();
		return found && branch.valid ? branch.string : null;
	}

	public function hasMigrationTableAt(ref:String):RemoteGateRead<Bool> {
		return hasRows('SHOW TABLES AS OF \'${ref}\' LIKE \'schema_migrations\'');
	}

	public function hasContentHashColumnAt(ref:String):RemoteGateRead<Bool> {
		return hasRows('SHOW COLUMNS FROM schema_migrations AS OF \'${ref}\' LIKE \'content_hash\'');
	}

	public function contentHashesAt(ref:String):RemoteGateRead<Array<MigrationContentHash>> {
		return readHashes('SELECT version, content_hash FROM schema_migrations AS OF \'${ref}\'');
	}

	public function aheadBehind(ref:String):RemoteGateRead<{ahead:Int, behind:Int}> {
		final queried = transaction.queryNativeContext(context,
			'SELECT (SELECT COUNT(*) FROM dolt_log WHERE commit_hash NOT IN (SELECT commit_hash FROM dolt_log AS OF \'${ref}\')) AS ahead, ' +
			'(SELECT COUNT(*) FROM dolt_log AS OF \'${ref}\' WHERE commit_hash NOT IN (SELECT commit_hash FROM dolt_log)) AS behind');
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowError = rows.errNative();
			rows.close();
			return GateError(rowError != null ? rowError.text() : "sql: no rows in result set");
		}
		final ahead = go.NativePointer.of(0);
		final behind = go.NativePointer.of(0);
		final scanError = rows.scanNative(ahead, behind);
		rows.close();
		return scanError != null ? GateError(scanError.text()) : GateValue({ahead: ahead.get(), behind: behind.get()});
	}

	public function changedTables():RemoteGateRead<Array<String>> {
		final queried = transaction.queryNativeContext(context, "SELECT table_name FROM dolt_status");
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		final tables = new Array<String>();
		while (rows.next()) {
			final table = new NullString();
			final scanError = rows.scanNative(table);
			if (scanError != null) {
				rows.close();
				return GateError(scanError.text());
			}
			tables.push(table.string);
		}
		final rowError = rows.errNative();
		rows.close();
		return rowError != null ? GateError(rowError.text()) : GateValue(tables);
	}

	/** Upstream `queryHasRows`. */
	function hasRows(query:String):RemoteGateRead<Bool> {
		final queried = transaction.queryNativeContext(context, query);
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		if (rows.next()) {
			rows.close();
			return GateValue(true);
		}
		final rowError = rows.errNative();
		rows.close();
		return rowError != null ? GateError(rowError.text()) : GateValue(false);
	}

	/** Upstream `ReadMigrationContentHashes`' rows: each version whose hash is not NULL or empty. */
	function readHashes(query:String):RemoteGateRead<Array<MigrationContentHash>> {
		final queried = transaction.queryNativeContext(context, query);
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		final hashes = new Array<MigrationContentHash>();
		while (rows.next()) {
			final version = go.NativePointer.of(0);
			final hash = new NullString();
			final scanError = rows.scanNative(version, hash);
			if (scanError != null) {
				rows.close();
				return GateError(scanError.text());
			}
			if (hash.valid && hash.string != "")
				hashes.push({version: version.get(), hash: hash.string});
		}
		final rowError = rows.errNative();
		rows.close();
		return rowError != null ? GateError(rowError.text()) : GateValue(hashes);
	}
}
