package beadshx.store.uow;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.store.EmbeddedDatabaseName.resolveEmbeddedDatabaseName;
import beadshx.store.EmbeddedSession;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.SchemaMigrateAccess;
import beadshx.store.SchemaMigratePort;
import beadshx.store.SchemaMigratePort.MigrateMetadataSnapshot;
import beadshx.store.SchemaMigratePort.SchemaEnsureOutcome;
import beadshx.store.SchemaSkew.EmbeddedOpenIntent;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.StoreResult;
import beadshx.store.uow.SchemaMigrationEngine.MigrateUpOutcome;
import beadshx.store.uow.SchemaMigrationEngine.OpenMigrationEngineOutcome;
import beadshx.store.uow.SchemaMigrationEngine.SchemaInitOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;

/**
	CGO-backed embedded Dolt schema migration driver implementing
	`SchemaMigratePort` (`beadshx-m12-02`).

	Why: self-registers into `SchemaMigrateAccess` in CGO builds only
	(`@:goBuildConstraint("cgo") @:keep`), enforces `.beads-toolchain` pins and
	closes any cached read-only `EmbeddedSession` before opening `WriteDB`/
	`WriteConn`, delegates all DDL/DML/repairs/backfills/rekeys to
	`SchemaMigrationEngine`, and performs simple metadata/config writes through
	existing `EmbeddedWriteAccess.runTx` with zero new `EmbeddedWritePort` methods.
**/
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedSchemaMigrateDriver implements SchemaMigratePort {
	static inline final ERR_READ_ONLY = "embeddeddolt: store is read-only";

	static final installed:Bool = SchemaMigrateAccess.install(new EmbeddedSchemaMigrateDriver());

	/** Creates the CGO embedded Dolt schema migration driver registered at package init. */
	public function new() {}

	/** Reports `true` in CGO builds where embedded Dolt is linked. */
	public function isAvailable():Bool {
		return true;
	}

	/**
		Reconciles an embedded Dolt database to v65 main + v24 ignored on store
		open (`embeddeddolt/store.go:initSchema`).
	**/
	public function ensureUpToDate(beadsDir:String, databaseName:String, intent:EmbeddedOpenIntent):StoreResult<SchemaEnsureOutcome> {
		final pinRefusal = checkToolchainPinBeforeOpen(beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);

		EmbeddedSession.closeCached();

		final resolvedDb = resolveEmbeddedDatabaseName(beadsDir, databaseName);
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");

		final ctx = ContextPkg.background();
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, "") {
			case MigrationEngineFailed(message):
				return Failure(message);
			case MigrationEngineOpened(eng):
				eng;
		};

		final outcome = try {
			SchemaMigrationEngine.runInitSchemaOnConn(ctx, engine.conn, resolvedDb, intent, true);
		} catch (error:haxe.Exception) {
			engine.closeAll();
			throw error;
		};

		final closeErrors = engine.closeAll();
		return switch outcome {
			case InitCurrent(applied, fastForwarded):
				if (closeErrors.length > 0) Failure(closeErrors.join("\n")); else Success(SchemaEnsuredCurrent(applied, fastForwarded));
			case InitWarnAndContinue(warning):
				Success(SchemaEnsuredWarnAndContinue(warning));
			case InitRemoteGateStop(stop):
				Success(SchemaEnsuredRemoteGateStop(stop));
			case InitRemoteGateFailed(error):
				Success(SchemaEnsuredRemoteGateFailed(error));
			case InitAhead(dbVer, binVer):
				Success(SchemaEnsuredAhead(dbVer, binVer));
			case InitDirtyTables(tables, message):
				Success(SchemaEnsuredDirtyTables(tables, message));
			case InitFailed(message):
				Failure(message);
		};
	}

	/**
		Applies pending main and ignored schema migrations directly on one pinned
		connection (`EmbeddedDoltStore.ApplySchemaMigrations`).
	**/
	public function applySchemaMigrations(beadsDir:String, databaseName:String, readOnly:Bool):StoreResult<Int> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);

		final pinRefusal = checkToolchainPinBeforeOpen(beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);

		EmbeddedSession.closeCached();

		final resolvedDb = resolveEmbeddedDatabaseName(beadsDir, databaseName);
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");

		final ctx = ContextPkg.background();
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, resolvedDb) {
			case MigrationEngineFailed(message):
				return Failure(message);
			case MigrationEngineOpened(eng):
				eng;
		};

		final outcome = try {
			SchemaMigrationEngine.migrateUp(ctx, engine.conn);
		} catch (error:haxe.Exception) {
			engine.closeAll();
			throw error;
		};

		final closeErrors = engine.closeAll();
		return switch outcome {
			case MigrateUpOk(applied):
				if (closeErrors.length > 0) Failure(closeErrors.join("\n")); else Success(applied);
			case MigrateUpDirtyTables(_, message):
				Failure(message);
			case MigrateUpFailed(message):
				Failure(message);
		};
	}

	/**
		Reads `local_metadata.bd_version`, `metadata.repo_id`, `metadata.clone_id`,
		`config.issue_prefix`, `config.sync.branch`, total issue count, and an
		optional first issue ID inside one read-only `EmbeddedSession` transaction.
	**/
	public function readMetadataSnapshot(beadsDir:String, databaseName:String):StoreResult<MigrateMetadataSnapshot> {
		return switch EmbeddedSession.withRead(beadsDir, databaseName, (ctx, tx) -> {
			final bdVer = readOptionalValue(ctx, tx, "SELECT value FROM local_metadata WHERE `key` = ?", "bd_version");
			final bdVersionReadable = switch bdVer {
				case Success(_): true;
				case Failure(_): false;
			};
			final bdVersion = switch bdVer {
				case Success(v): v != null ? v : "";
				case Failure(_): "";
			};

			final repoRes = readOptionalValue(ctx, tx, "SELECT value FROM metadata WHERE `key` = ?", "repo_id");
			var repoId = "";
			var repoIdReadError:Null<String> = null;
			switch repoRes {
				case Success(v):
					repoId = v != null ? v : "";
				case Failure(err):
					repoIdReadError = err;
			}

			final cloneId = switch readOptionalValue(ctx, tx, "SELECT value FROM metadata WHERE `key` = ?", "clone_id") {
				case Success(v) if (v != null): v;
				case _: "";
			};

			final issuePrefix = switch readOptionalValue(ctx, tx, "SELECT value FROM config WHERE `key` = ?", "issue_prefix") {
				case Success(v) if (v != null): v;
				case _: "";
			};

			final syncBranch = switch readOptionalValue(ctx, tx, "SELECT value FROM config WHERE `key` = ?", "sync.branch") {
				case Success(v) if (v != null): v;
				case _: "";
			};

			final issueCount = readIssueCount(ctx, tx);
			final firstIssueId = (issuePrefix == "" && issueCount > 0) ? readFirstIssueId(ctx, tx) : "";

			Success({
				bdVersion: bdVersion,
				bdVersionReadable: bdVersionReadable,
				repoId: repoId,
				repoIdReadError: repoIdReadError,
				cloneId: cloneId,
				issuePrefix: issuePrefix,
				syncBranch: syncBranch,
				issueCount: issueCount,
				firstIssueId: firstIssueId
			});
		}) {
			case EmbeddedReadNotStarted(_, error, _):
				Failure(error.toString());
			case EmbeddedReadFinished(result, _):
				result;
		};
	}

	/** Writes one row into clone-local `local_metadata` via `EmbeddedWriteAccess.runTx`. */
	public function setLocalMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> {
			final res = tx.execNative("REPLACE INTO local_metadata (`key`, value) VALUES (?, ?)", key, value);
			if (res.error != null)
				return TxAbort(StorageError, res.error.text());
			return TxCommit(true, "");
		});
	}

	/** Writes one row into versioned `metadata` and marks it dirty via `EmbeddedWriteAccess.runTx`. */
	public function setMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> {
			final res = tx.execNative("REPLACE INTO metadata (`key`, value) VALUES (?, ?)", key, value);
			if (res.error != null)
				return TxAbort(StorageError, res.error.text());
			tx.markDirty("metadata");
			return TxCommit(true, "");
		});
	}

	/** Writes one row into versioned `config` and marks it dirty via `EmbeddedWriteAccess.runTx`. */
	public function setConfig(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> {
			final res = tx.execNative("REPLACE INTO config (`key`, value) VALUES (?, ?)", key, value);
			if (res.error != null)
				return TxAbort(StorageError, res.error.text());
			tx.markDirty("config");
			return TxCommit(true, "");
		});
	}

	/** Stages and commits pending working-set tables via `EmbeddedWriteAccess.commitPending`. */
	public function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return EmbeddedWriteAccess.commitPending(beadsDir, databaseName, message);
	}

	/** Reads an optional single string value for `key` from a metadata/config query. */
	static function readOptionalValue(ctx:Context, tx:Tx, query:String, key:String):StoreResult<Null<String>> {
		final queried = tx.queryNativeContext(ctx, query, key);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.close();
			return rowErr != null ? Failure(rowErr.text()) : Success(null);
		}
		final cell = new NullString();
		final scanErr = rows.scanNative(cell);
		rows.close();
		if (scanErr != null)
			return Failure(scanErr.text());
		return Success(cell.valid ? cell.string : "");
	}

	/** Counts rows in `issues`, defaulting to `0` if the table is absent or unreadable. */
	static function readIssueCount(ctx:Context, tx:Tx):Int {
		final queried = tx.queryNativeContext(ctx, "SELECT COUNT(*) FROM issues");
		if (queried.error != null)
			return 0;
		final rows = queried.rows;
		var count = 0;
		if (rows.next()) {
			final ptr = go.NativePointer.of(0);
			if (rows.scanNative(ptr) == null)
				count = ptr.get();
		}
		rows.close();
		return count;
	}

	/** Reads the first issue ID for prefix detection, or `""` when no issues exist. */
	static function readFirstIssueId(ctx:Context, tx:Tx):String {
		final queried = tx.queryNativeContext(ctx, "SELECT id FROM issues ORDER BY priority ASC, created_at DESC LIMIT 1");
		if (queried.error != null)
			return "";
		final rows = queried.rows;
		var id = "";
		if (rows.next()) {
			final cell = new NullString();
			if (rows.scanNative(cell) == null && cell.valid)
				id = cell.string;
		}
		rows.close();
		return id;
	}
}
