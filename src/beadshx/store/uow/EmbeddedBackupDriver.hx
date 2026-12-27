package beadshx.store.uow;

import beadshx.cli.BackupView.BACKUP_EXPORT_NAME;
import beadshx.cli.BackupView.extractAddressConflictName;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.nativeextern.backoff.BackoffPkg;
import beadshx.nativeextern.backoff.ExponentialBackOff;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.doltdriver.Config;
import beadshx.nativeextern.doltdriver.Connector;
import beadshx.nativeextern.doltdriver.DoltDriverPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.BackupFiles;
import beadshx.store.BackupStoreAccess;
import beadshx.store.BackupStoreAccess.BackupStorePort;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedDatabaseName.resolveEmbeddedDatabaseName;
import beadshx.store.EmbeddedSession;
import beadshx.store.InvalidDatabaseName;
import beadshx.store.InvalidDatabaseName.InvalidDatabaseNameStep;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.StoreResult;
import beadshx.store.uow.EmbeddedWriteSession;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import haxe.Int64;
import haxe.io.Path;

/**
	CGO-backed embedded Dolt driver for `bd backup` and post-run auto-backup
	(`internal/storage/embeddeddolt/version_control.go:698-754`,
	`internal/storage/embeddeddolt/store.go:838-881`,
	`internal/storage/versioncontrolops/backup.go:10-57`).

	Why: `CALL DOLT_BACKUP(...)` stored procedures cannot run inside an explicit
	SQL transaction. Living in package `beadshx.store.uow` grants compile-time
	access to `WriteDB` and `WriteSqlPkg` without modifying `SqlWriteBoundary.hx`,
	`EmbeddedWritePort.hx`, or `EmbeddedStorePort.hx`.

	How: installs itself into `BackupStoreAccess` in CGO builds only
	(`@:goBuildConstraint("cgo")`), closes any cached read-only `EmbeddedSession`
	before opening a non-transactional `WriteDB`, honors `.beads-toolchain` pins,
	schema skew checks, and strict `--readonly` refusal (`ErrReadOnly`), and
	guarantees `db.Close()` + `connector.Close()` on every path.
**/
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedBackupDriver implements BackupStorePort {
	static inline final COMMIT_NAME = "beads";
	static inline final COMMIT_EMAIL = "beads@local";
	static inline final MAX_CONNECTIONS = 2;

	/** Exact upstream `embeddeddolt.ErrReadOnly` message (`internal/storage/embeddeddolt/readonly.go:17`). */
	static inline final ERR_READ_ONLY = "embeddeddolt: store is read-only";

	static final installed:Bool = BackupStoreAccess.install(new EmbeddedBackupDriver());

	/** Creates the embedded Dolt backup driver instance registered at package init. */
	public function new() {}

	/** Reports `true` in CGO builds where the embedded Dolt driver is linked. */
	public function isAvailable():Bool {
		return true;
	}

	/**
		Registers a Dolt backup destination via `CALL DOLT_BACKUP('add', ?, ?)`
		(`versioncontrolops.BackupAdd`).
	**/
	public function backupAdd(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool> {
		return withMutatingDBConn(beadsDir, databaseName, readOnly, (database, context) -> {
			execBackupAdd(database, context, name, url);
		});
	}

	/**
		Pushes the active database to the named Dolt backup via
		`CALL DOLT_BACKUP('sync', ?)` (`versioncontrolops.BackupSync`).
	**/
	public function backupSync(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return withMutatingDBConn(beadsDir, databaseName, readOnly, (database, context) -> {
			execBackupSync(database, context, name);
		});
	}

	/**
		Removes a configured Dolt backup destination via
		`CALL DOLT_BACKUP('rm', ?)` (`versioncontrolops.BackupRemove`).
	**/
	public function backupRemove(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return withMutatingDBConn(beadsDir, databaseName, readOnly, (database, context) -> {
			execBackupRemove(database, context, name);
		});
	}

	/**
		Stages and commits pending working-set changes via `EmbeddedWriteSession.commitPending`,
		tolerating Dolt's "nothing to commit" response (`EmbeddedDoltStore.Commit`).
	**/
	public function commitPending(beadsDir:String, databaseName:String, message:String, readOnly:Bool):StoreResult<Bool> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);
		return switch EmbeddedWriteSession.commitPending({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			readOnly: false
		}, message) {
			case UoWCommitted(committed, _, _): Success(committed);
			case UoWFailed(failure): Failure(failure.formattedMessage());
		};
	}

	/**
		Reads the current HEAD commit hash via `SELECT HASHOF('HEAD')`
		(`EmbeddedDoltStore.GetCurrentCommit`, `internal/storage/embeddeddolt/store.go:875-881`).
	**/
	public function currentCommit(beadsDir:String, databaseName:String):StoreResult<String> {
		return switch EmbeddedSession.withRead(beadsDir, databaseName, (context, tx) -> {
			final queried = tx.queryNativeContext(context, "SELECT HASHOF('HEAD')");
			final queryErr = queried.error;
			if (queryErr != null)
				return Failure(queryErr.text());
			final rows = queried.rows;
			var hashValue = "";
			var scanErr:Null<String> = null;
			var hasRow = false;
			if (rows.next()) {
				hasRow = true;
				final dest = new NullString();
				final err = rows.scanNative(dest);
				if (err != null)
					scanErr = err.text();
				else if (dest.valid)
					hashValue = dest.string;
			}
			final rowsErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (scanErr != null)
				return Failure(scanErr);
			if (rowsErr != null)
				return Failure(rowsErr.text());
			if (closeErr != null)
				return Failure(closeErr.text());
			if (!hasRow)
				return Failure("sql: no rows in result set");
			Success(hashValue);
		}) {
			case EmbeddedReadNotStarted(_, error, _): Failure(error.toString());
			case EmbeddedReadFinished(result, _): result;
		};
	}

	/**
		Registers `dir` as `file://<abs>` under `backup_export` (reusing any
		conflicting remote name such as `"default"`) and syncs the embedded
		database (`EmbeddedDoltStore.BackupDatabase`,
		`internal/storage/embeddeddolt/version_control.go:719-754`).
	**/
	public function backupDatabase(beadsDir:String, databaseName:String, dir:String, readOnly:Bool):StoreResult<Bool> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);

		final stat = OsPkg.stat(dir);
		final statErr = stat.value2;
		if (statErr != null)
			return Failure('backup destination does not exist: ${statErr.text()}');
		final statInfo = stat.value1;
		if (statInfo == null || !statInfo.isDir())
			return Failure('backup destination is not a directory: ${dir}');

		final absRes = FilepathPkg.abs(dir);
		final absErr = absRes.value2;
		if (absErr != null)
			return Failure('resolve absolute path: ${absErr.toString()}');
		final backupUrl = "file://" + absRes.value1;

		return withMutatingDBConn(beadsDir, databaseName, false, (database, context) -> {
			// Idempotent re-register: remove any prior backup_export entry first.
			execBackupRemove(database, context, BACKUP_EXPORT_NAME);
			switch execBackupAdd(database, context, BACKUP_EXPORT_NAME, backupUrl) {
				case Failure(addErr):
					final conflict = extractAddressConflictName(addErr);
					if (conflict != "") {
						switch execBackupSync(database, context, conflict) {
							case Failure(syncErr):
								return Failure('sync to backup: ${syncErr}');
							case Success(_):
								return Success(true);
						}
					}
					return Failure('register backup remote: ${addErr}');
				case Success(_):
			}
			switch execBackupSync(database, context, BACKUP_EXPORT_NAME) {
				case Failure(syncErr):
					return Failure('sync to backup: ${syncErr}');
				case Success(_):
					return Success(true);
			}
		});
	}

	/**
		Restores the embedded database from a local Dolt backup directory
		(`EmbeddedDoltStore.RestoreDatabase`,
		`internal/storage/embeddeddolt/version_control.go:759-776`,
		`versioncontrolops.BackupRestore`,
		`internal/storage/versioncontrolops/backup.go:37-48`).

		Checks that `dir` exists and is a directory, converts it to `file://<abs>`,
		and invokes `CALL DOLT_BACKUP('restore', ['--force',] ?, ?)` on a
		non-transactional writable connection.
	**/
	public function backupRestore(beadsDir:String, databaseName:String, dir:String, force:Bool, readOnly:Bool):StoreResult<Bool> {
		final stat = OsPkg.stat(dir);
		final statErr = stat.value2;
		if (statErr != null)
			return Failure('backup source does not exist: ${statErr.text()}');
		final statInfo = stat.value1;
		if (statInfo == null || !statInfo.isDir())
			return Failure('backup source is not a directory: ${dir}');

		final absRes = FilepathPkg.abs(dir);
		final absErr = absRes.value2;
		if (absErr != null)
			return Failure('resolve absolute path: ${absErr.toString()}');
		final backupUrl = "file://" + absRes.value1;
		final targetDb = resolveEmbeddedDatabaseName(beadsDir, databaseName);

		return withMutatingDBConn(beadsDir, databaseName, readOnly, (database, context) -> {
			execBackupRestore(database, context, backupUrl, targetDb, force);
		});
	}

	/**
		Reads a single metadata key via `SELECT value FROM metadata WHERE \`key\` = ?`,
		returning `Success("")` when no row matches (`issueops.GetMetadataInTx`,
		`internal/storage/issueops/config_metadata.go:67-77`).
	**/
	public function getMetadata(beadsDir:String, databaseName:String, key:String):StoreResult<String> {
		return switch EmbeddedSession.withRead(beadsDir, databaseName, (context, tx) -> {
			final queried = tx.queryNativeContext(context, "SELECT value FROM metadata WHERE `key` = ?", key);
			final queryErr = queried.error;
			if (queryErr != null)
				return Failure('get metadata ${key}: ${queryErr.text()}');
			final rows = queried.rows;
			var value = "";
			var scanErr:Null<String> = null;
			if (rows.next()) {
				final dest = new NullString();
				final err = rows.scanNative(dest);
				if (err != null)
					scanErr = err.text();
				else if (dest.valid)
					value = dest.string;
			}
			final rowsErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (scanErr != null)
				return Failure('get metadata ${key}: ${scanErr}');
			if (rowsErr != null)
				return Failure('get metadata ${key}: ${rowsErr.text()}');
			if (closeErr != null)
				return Failure('get metadata ${key}: ${closeErr.text()}');
			Success(value);
		}) {
			case EmbeddedReadNotStarted(_, error, _): Failure(error.toString());
			case EmbeddedReadFinished(result, _): result;
		};
	}

	/**
		Measures the approximate on-disk size of the active embedded database
		directory (`EmbeddedDoltStore.ActiveDatabaseSize`,
		`internal/storage/embeddeddolt/store.go:838-851`).
	**/
	public function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64> {
		final resolvedDb = resolveEmbeddedDatabaseName(beadsDir, databaseName);
		if (beadsDir == "" || resolvedDb == "")
			return Failure("embeddeddolt: active database directory is empty");
		final activeDir = FilepathPkg.join(beadsDir, "embeddeddolt", resolvedDb);
		return switch BackupFiles.measureDirectorySize(activeDir) {
			case Failure(message): Failure('measure active database directory ${goQuote(activeDir)}: ${message}');
			case Success(size): Success(size);
		};
	}

	/**
		Opens a short-lived non-transactional embedded Dolt `*sql.DB` (matching
		`EmbeddedDoltStore.withMutatingDBConn`) and always releases DB and
		connector handles before returning.
	**/
	static function withMutatingDBConn<T>(beadsDir:String, databaseName:String, readOnly:Bool, fn:(WriteDB, Context) -> StoreResult<T>):StoreResult<T> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);

		final pinRefusal = checkToolchainPinBeforeOpen(beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);

		if (!SchemaSkewChecks.isChecked(beadsDir))
			EmbeddedSession.openForCommand(beadsDir, databaseName);

		// Release any command-scoped cached read-only session before opening a writable handle.
		EmbeddedSession.closeCached();

		final context = ContextPkg.background();
		final driverConfig = new Config();
		driverConfig.directory = Path.join([beadsDir, "embeddeddolt"]);
		driverConfig.database = resolveEmbeddedDatabaseName(beadsDir, databaseName);
		driverConfig.commitName = COMMIT_NAME;
		driverConfig.commitEmail = COMMIT_EMAIL;
		driverConfig.multiStatements = true;
		driverConfig.backOff = openRetryPolicy();

		final created = DoltDriverPkg.newConnector(driverConfig);
		final createErr = created.value2;
		if (createErr != null)
			return Failure('embeddeddolt: open db: ${createErr.toString()}');

		final connector:Connector = created.value1;
		final database:WriteDB = WriteSqlPkg.openWriteDoltDB(connector);
		final noLimit = constantDuration("0s");
		database.setMaxOpenConns(MAX_CONNECTIONS);
		database.setMaxIdleConns(MAX_CONNECTIONS);
		database.setConnMaxIdleTime(noLimit);
		database.setConnMaxLifetime(noLimit);

		function closeAll():Array<String> {
			final failures = new Array<String>();
			final dbErr = database.closeNative();
			if (dbErr != null && !Errors.matches(dbErr, ContextPkg.canceled))
				failures.push(dbErr.text());
			final connErr = connector.closeNative();
			if (connErr != null && !Errors.matches(connErr, ContextPkg.canceled))
				failures.push(connErr.text());
			return failures;
		}

		final pingErr = database.pingNativeContext(context);
		if (pingErr != null) {
			closeAll();
			return Failure('embeddeddolt: open db: ${pingErr.text()}');
		}

		final trimmedDatabase = goTrimSpace(driverConfig.database);
		if (trimmedDatabase != "") {
			if (!isEmbeddedDatabaseIdentifier(trimmedDatabase)) {
				closeAll();
				return Failure(InvalidDatabaseName.error(driverConfig.database, OpenSqlName));
			}
			final used = database.execNativeContext(context, 'USE `$trimmedDatabase`');
			final useErr = used.error;
			if (useErr != null) {
				closeAll();
				return Failure('embeddeddolt: open db: ${useErr.text()}');
			}
		}

		final outcome = try {
			fn(database, context);
		} catch (error:haxe.Exception) {
			closeAll();
			throw error;
		};
		final cleanupErrors = closeAll();
		if (cleanupErrors.length > 0) {
			return switch outcome {
				case Failure(primary): Failure(primary + "\n" + cleanupErrors.join("\n"));
				case Success(_): Failure(cleanupErrors.join("\n"));
			};
		}
		return outcome;
	}

	/** Runs `CALL DOLT_BACKUP('add', ?, ?)` on a non-transactional connection. */
	static function execBackupAdd(database:WriteDB, context:Context, name:String, url:String):StoreResult<Bool> {
		final res = database.execNativeContext(context, "CALL DOLT_BACKUP('add', ?, ?)", name, url);
		final err = res.error;
		if (err != null)
			return Failure('add backup ${name}: ${err.text()}');
		return Success(true);
	}

	/** Runs `CALL DOLT_BACKUP('sync', ?)` on a non-transactional connection. */
	static function execBackupSync(database:WriteDB, context:Context, name:String):StoreResult<Bool> {
		final res = database.execNativeContext(context, "CALL DOLT_BACKUP('sync', ?)", name);
		final err = res.error;
		if (err != null)
			return Failure('sync backup ${name}: ${err.text()}');
		return Success(true);
	}

	/** Runs `CALL DOLT_BACKUP('rm', ?)` on a non-transactional connection. */
	static function execBackupRemove(database:WriteDB, context:Context, name:String):StoreResult<Bool> {
		final res = database.execNativeContext(context, "CALL DOLT_BACKUP('rm', ?)", name);
		final err = res.error;
		if (err != null)
			return Failure('remove backup ${name}: ${err.text()}');
		return Success(true);
	}

	/** Runs `CALL DOLT_BACKUP('restore', ['--force',] ?, ?)` on a non-transactional connection. */
	static function execBackupRestore(database:WriteDB, context:Context, url:String, dbName:String, force:Bool):StoreResult<Bool> {
		final res = if (force) {
			database.execNativeContext(context, "CALL DOLT_BACKUP('restore', '--force', ?, ?)", url, dbName);
		} else {
			database.execNativeContext(context, "CALL DOLT_BACKUP('restore', ?, ?)", url, dbName);
		};
		final err = res.error;
		if (err != null)
			return Failure('restore from backup ${url}: ${err.text()}');
		return Success(true);
	}

	/** Constructs upstream's exponential backoff policy for embedded Dolt lock retries. */
	static function openRetryPolicy():ExponentialBackOff {
		final policy = BackoffPkg.newExponentialBackOff();
		policy.maxElapsedTime = constantDuration("0s");
		policy.maxInterval = constantDuration("5s");
		return policy;
	}

	/** Parses a compile-time constant Go duration string. */
	static function constantDuration(text:String):Duration {
		return TimePkg.parseDuration(text).value1;
	}
}
