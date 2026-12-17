package beadshx.store.uow;

import beadshx.domain.NativeRevision;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.errors.Errors;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteTx;
import beadshx.store.uow.UnitOfWorkTypes.CommitIndeterminateStage;
import beadshx.store.uow.UnitOfWorkTypes.DirtyTableTracker;
import beadshx.store.uow.UnitOfWorkTypes.RetryPolicy;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;

/** Options controlling one unit-of-work execution. */
typedef UnitOfWorkRunOptions = {
	final context:Context;
	final readOnly:Bool;
	final closed:Bool;

	/** Optional pre-begin validation check; returning a non-null message aborts before opening SQL. */
	final ?validate:() -> Null<String>;

	/** When true, reads `SELECT DOLT_HASHOF('HEAD')` when no Dolt version commit ran. */
	final ?captureHeadRevisionOnNoOp:Bool;

	/** Optional connector close paired with `db.Close()`, matching `embeddeddolt.OpenSQL`'s cleanup. */
	final ?closeConnector:() -> go.NativeError;

	/** When true, skips closing `db` after the attempt (used only when the caller manages db lifetime). */
	final ?keepDatabaseOpen:Bool;

	/**
		Optional Dolt commit `--author` override. Omitted (`null`) uses
		`COMMIT_AUTHOR` (`beads <beads@local>`); empty string `""` omits
		`--author` (matching upstream `CommitPending` where Dolt uses its
		default session user `root <root@%>`).
	**/
	final ?commitAuthor:String;
}

/**
	Haxe-owned SQL transaction and Dolt version-commit controller.

	Why: upstream `embeddeddolt` (`store.go`, `transaction.go`,
	`versioncontrolops/commit.go`) enforces strict invariants:
	  1. Refuse writes when closed, read-only, or pre-cancelled before touching SQL.
	  2. Run the transaction callback at most once per attempt; on callback error,
		 cancellation, or uncaught exception (panic containment), roll back cleanly
		 and never leave partial state.
	  3. Any error during `tx.Commit()`, post-commit `DOLT_ADD`/`DOLT_COMMIT`, or
		 post-commit cleanup wraps `CommitIndeterminate`, which MUST NEVER be
		 blindly retried.
	  4. Selective Dolt staging (`DirtyTableTracker`) skips `wisps`/`wisp_*`,
		 checks `HasPendingChanges` and `HasStagedChanges`, and treats
		 `IsNothingToCommitError` as a clean no-op.
	  5. Cleanup filters Dolt's spurious `context.Canceled` error from `db.Close()`
		 and `connector.Close()` individually while preserving real close errors.

	What: pure `database/sql` + Dolt SQL procedure orchestration without any `cgo`
	build tag, so both `go-sqlmock` fault-injection contracts (CGO=0/1) and
	`EmbeddedWriteSession` (CGO=1) execute the exact same controller.
**/
@:goNative
final class SqlUnitOfWorkRunner {
	public static inline final COMMIT_AUTHOR = "beads <beads@local>";
	public static inline final ERR_READ_ONLY = "embeddeddolt: database is read-only";
	public static inline final ERR_CLOSED = "embeddeddolt: store is closed";
	public static inline final ERR_COMMIT_INDETERMINATE = "commit outcome indeterminate";

	static inline final PENDING_CHANGES_QUERY = "SELECT COUNT(*) FROM dolt_status s " + "WHERE NOT EXISTS (" + "SELECT 1 FROM dolt_ignore di "
		+ "WHERE di.ignored = 1 " + "AND s.table_name LIKE di.pattern" + ")";

	static inline final STAGED_CHANGES_QUERY = "SELECT COUNT(*) FROM dolt_status WHERE staged = 1";

	/**
		Runs `body` in one SQL transaction on `database` with full rollback,
		panic containment, selective Dolt version commit, revision capture, and
		cleanup classification.
	**/
	public static function runOnce<T>(database:WriteDB, options:UnitOfWorkRunOptions, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>):UnitOfWorkResult<T> {
		final preflight = preflightCheck(options);
		if (preflight != null) {
			final cleanup = closeResources(database, options);
			return UoWFailed(new UnitOfWorkFailure(preflight.kind, preflight.message, false, cleanup));
		}

		final context = options.context;
		final begun = database.beginWriteTx(context, new TxOptions());
		if (begun.error != null) {
			final text = begun.error.text();
			final cleanup = closeResources(database, options);
			return UoWFailed(classifyPreCommitError('embeddeddolt: begin tx: $text', begun.error, context, cleanup));
		}

		final tx = begun.tx;
		final dirty = new DirtyTableTracker();
		final handle = new UnitOfWorkTx(context, tx, dirty);

		var bodyOutcome:Null<UnitOfWorkBodyOutcome<T>> = null;
		var caughtPanic:Null<String> = null;
		try {
			bodyOutcome = body(handle);
		} catch (thrown:Dynamic) {
			caughtPanic = describeThrown(thrown);
		}

		if (caughtPanic != null) {
			final cleanup = rollbackAndClose(tx, database, options);
			return UoWFailed(new UnitOfWorkFailure(PanicContained, 'unit of work panic contained: $caughtPanic', false, cleanup));
		}

		return switch bodyOutcome {
			case null:
				final cleanup = rollbackAndClose(tx, database, options);
				UoWFailed(new UnitOfWorkFailure(CallbackFailed, "unit of work callback returned null outcome", false, cleanup));

			case TxAbort(kind, message):
				final cleanup = rollbackAndClose(tx, database, options);
				final retryable = kind == StorageError && UnitOfWorkRetry.isRetryableErrorText(message);
				UoWFailed(new UnitOfWorkFailure(kind, message, retryable, cleanup));

			case TxCommit(value, commitMessage):
				// Guard against cancellation observed before invoking tx.Commit().
				final ctxErr = context.errNative();
				if (ctxErr != null) {
					final cleanup = rollbackAndClose(tx, database, options);
					return UoWFailed(new UnitOfWorkFailure(Cancelled, ctxErr.text(), false, cleanup));
				}

				final commitErr = tx.commitNative();
				if (commitErr != null) {
					final cleanup = closeResources(database, options);
					return UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(SqlCommit),
						'$ERR_COMMIT_INDETERMINATE: embeddeddolt: commit tx: ${commitErr.text()}', false, cleanup));
				}

				// SQL transaction is now committed; any subsequent failure is CommitIndeterminate.
				var doltCommitted = false;
				var revision:Null<NativeRevision> = null;
				if (commitMessage != "" && dirty.hasVersionedTables()) {
					switch stageAndCommit(context, database, dirty.tables(), commitMessage, options.commitAuthor) {
						case StageCommitted(captured):
							doltCommitted = true;
							revision = captured;
						case StageNoOp:
						case StageFailed(stageErr):
							final cleanup = closeResources(database, options);
							return UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(DoltVersionCommit),
								'$ERR_COMMIT_INDETERMINATE: embeddeddolt: stage and commit after SQL commit: $stageErr', false, cleanup));
					}
				}

				if (revision == null && options.captureHeadRevisionOnNoOp == true) {
					revision = readHeadRevision(context, database);
				}

				final cleanup = closeResources(database, options);
				if (cleanup.length > 0) {
					return UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(PostCommitCleanup),
						'$ERR_COMMIT_INDETERMINATE: embeddeddolt: cleanup after SQL commit', false, cleanup));
				}

				UoWCommitted(value, revision, doltCommitted);
		};
	}

	/**
		Runs a unit of work with bounded retries ONLY on definite, transient
		pre-commit conflicts (`UnitOfWorkRetry.isRetryableFailure`).

		Each attempt opens a fresh database handle via `openAttempt`, guaranteeing
		a clean connection after rollback. Never retries `CommitIndeterminate`,
		`PanicContained`, `ValidationFailed`, `Cancelled`, `ReadOnly`, or `NotFound`.
	**/
	public static function runWithRetry<T>(policy:RetryPolicy, openAttempt:() -> AttemptOpenResult, options:UnitOfWorkRunOptions,
			body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>, ?sleepMs:Int->Void):UnitOfWorkResult<T> {
		final preflight = preflightCheck(options);
		if (preflight != null)
			return UoWFailed(preflight);

		final maxAttempts = policy.maxAttempts > 0 ? policy.maxAttempts : 1;
		var attempt = 1;
		while (true) {
			final ctxErr = options.context.errNative();
			if (ctxErr != null)
				return UoWFailed(new UnitOfWorkFailure(Cancelled, ctxErr.text(), false));

			final outcome:UnitOfWorkResult<T> = switch openAttempt() {
				case AttemptOpenFailed(failure):
					UoWFailed(failure);
				case AttemptOpened(database, closeConnector):
					final attemptOptions:UnitOfWorkRunOptions = {
						context: options.context,
						readOnly: options.readOnly,
						closed: options.closed,
						validate: null,
						captureHeadRevisionOnNoOp: options.captureHeadRevisionOnNoOp,
						closeConnector: closeConnector != null ? closeConnector : options.closeConnector,
						keepDatabaseOpen: options.keepDatabaseOpen,
						commitAuthor: options.commitAuthor
					};
					runOnce(database, attemptOptions, body);
			};

			switch outcome {
				case UoWCommitted(_, _, _):
					return outcome;
				case UoWFailed(failure):
					if (attempt >= maxAttempts || !UnitOfWorkRetry.isRetryableFailure(failure))
						return outcome;
					final delay = UnitOfWorkRetry.nextBackoffMs(policy, attempt);
					if (delay > 0 && sleepMs != null)
						sleepMs(delay);
					attempt++;
			}
		}
	}

	/** Pre-open validation and lifecycle checks (closed, read-only, cancelled, validate). */
	static function preflightCheck(options:UnitOfWorkRunOptions):Null<UnitOfWorkFailure> {
		if (options.closed)
			return new UnitOfWorkFailure(StoreClosed, ERR_CLOSED, false);
		if (options.readOnly)
			return new UnitOfWorkFailure(ReadOnly, ERR_READ_ONLY, false);
		final ctxErr = options.context.errNative();
		if (ctxErr != null)
			return new UnitOfWorkFailure(Cancelled, ctxErr.text(), false);
		if (options.validate != null) {
			final validationError = options.validate();
			if (validationError != null)
				return new UnitOfWorkFailure(ValidationFailed, validationError, false);
		}
		return null;
	}

	static function classifyPreCommitError(message:String, error:go.NativeError, context:Context, cleanup:Array<String>):UnitOfWorkFailure {
		if (isContextError(error) || context.errNative() != null || UnitOfWorkRetry.isCancelledErrorText(message))
			return new UnitOfWorkFailure(Cancelled, message, false, cleanup);
		return new UnitOfWorkFailure(StorageError, message, UnitOfWorkRetry.isRetryableErrorText(message), cleanup);
	}

	static function rollbackAndClose(tx:WriteTx, database:WriteDB, options:UnitOfWorkRunOptions):Array<String> {
		final failures = new Array<String>();
		final rollbackErr = tx.rollbackNative();
		if (rollbackErr != null)
			failures.push(rollbackErr.text());
		for (closeFailure in closeResources(database, options))
			failures.push(closeFailure);
		return failures;
	}

	/**
		Closes `database` then `closeConnector` in upstream `OpenSQL` order,
		filtering Dolt's spurious `context.Canceled` shutdown error from each result
		individually (`internal/storage/embeddeddolt/open.go:59-70`).
	**/
	static function closeResources(database:WriteDB, options:UnitOfWorkRunOptions):Array<String> {
		final failures = new Array<String>();
		if (options.keepDatabaseOpen != true && database != null) {
			final dbErr = database.closeNative();
			if (dbErr != null && !isSpuriousCancelOnClose(dbErr))
				failures.push(dbErr.text());
		}
		if (options.closeConnector != null) {
			final connErr = options.closeConnector();
			if (connErr != null && !isSpuriousCancelOnClose(connErr))
				failures.push(connErr.text());
		}
		return failures;
	}

	static function isSpuriousCancelOnClose(error:go.NativeError):Bool {
		return Errors.matches(error, ContextPkg.canceled);
	}

	static function isContextError(error:go.NativeError):Bool {
		return Errors.matches(error, ContextPkg.canceled) || Errors.matches(error, ContextPkg.deadlineExceeded);
	}

	/**
		Port of `versioncontrolops.StageAndCommit` (`internal/storage/versioncontrolops/commit.go`):
		1. Check `HasPendingChanges` (`dolt_status` excluding `dolt_ignore`).
		2. Stage each dirty table via `CALL DOLT_ADD(?)`.
		3. Check `HasStagedChanges` (`dolt_status WHERE staged = 1`).
		4. Commit via `CALL DOLT_COMMIT('-m', ?, '--author', ?)` and capture the hash.
		   `IsNothingToCommitError` is treated as a clean no-op.
	**/
	static function stageAndCommit(context:Context, database:WriteDB, tables:Array<String>, commitMessage:String, ?commitAuthor:String):StageCommitOutcome {
		switch queryCount(context, database, PENDING_CHANGES_QUERY, "failed to check status") {
			case CountError(message):
				return StageFailed(message);
			case CountValue(0):
				return StageNoOp;
			case CountValue(_):
		}

		for (table in tables) {
			final added = database.execNativeContext(context, "CALL DOLT_ADD(?)", table);
			if (added.error != null)
				return StageFailed('dolt add $table: ${added.error.text()}');
		}

		switch queryCount(context, database, STAGED_CHANGES_QUERY, "failed to check staged status") {
			case CountError(message):
				return StageFailed(message);
			case CountValue(0):
				return StageNoOp;
			case CountValue(_):
		}

		final committed = if (commitAuthor != null && commitAuthor == "") database.queryNativeContext(context, "CALL DOLT_COMMIT('-m', ?)",
			commitMessage); else database.queryNativeContext(context, "CALL DOLT_COMMIT('-m', ?, '--author', ?)", commitMessage,
			commitAuthor != null ? commitAuthor : COMMIT_AUTHOR);
		if (committed.error != null) {
			final text = committed.error.text();
			if (UnitOfWorkRetry.isNothingToCommitError(text))
				return StageNoOp;
			return StageFailed('dolt commit: $text');
		}

		final rows = committed.rows;
		var revision:Null<NativeRevision> = null;
		if (rows.next()) {
			final hash = new NullString();
			final scanErr = rows.scanNative(hash);
			if (scanErr != null) {
				rows.closeNative();
				return StageFailed('dolt commit scan hash: ${scanErr.text()}');
			}
			if (hash.valid) {
				revision = switch NativeRevision.parse(hash.string) {
					case Parsed(parsed): parsed;
					case Rejected(_): null;
				};
			}
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null) {
			final text = rowErr.text();
			if (UnitOfWorkRetry.isNothingToCommitError(text))
				return StageNoOp;
			return StageFailed('dolt commit rows: $text');
		}
		if (closeErr != null) {
			final text = closeErr.text();
			if (UnitOfWorkRetry.isNothingToCommitError(text))
				return StageNoOp;
			return StageFailed('dolt commit close: $text');
		}
		return StageCommitted(revision);
	}

	static function readHeadRevision(context:Context, database:WriteDB):Null<NativeRevision> {
		final queried = database.queryNativeContext(context, "SELECT DOLT_HASHOF('HEAD')");
		if (queried.error != null)
			return null;
		final rows = queried.rows;
		var revision:Null<NativeRevision> = null;
		if (rows.next()) {
			final hash = new NullString();
			if (rows.scanNative(hash) == null && hash.valid) {
				revision = switch NativeRevision.parse(hash.string) {
					case Parsed(parsed): parsed;
					case Rejected(_): null;
				};
			}
		}
		rows.closeNative();
		return revision;
	}

	static function queryCount(context:Context, database:WriteDB, query:String, label:String):CountQueryOutcome {
		final queried = database.queryNativeContext(context, query);
		if (queried.error != null)
			return CountError('$label: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return CountError('$label: ${rowErr.text()}');
			if (closeErr != null)
				return CountError('$label: ${closeErr.text()}');
			return CountValue(0);
		}
		final count = go.NativePointer.of(0);
		final scanErr = rows.scanNative(count);
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return CountError('$label: ${scanErr.text()}');
		if (rowErr != null)
			return CountError('$label: ${rowErr.text()}');
		if (closeErr != null)
			return CountError('$label: ${closeErr.text()}');
		return CountValue(count.get());
	}

	static function describeThrown(thrown:Dynamic):String {
		if (Std.isOfType(thrown, haxe.Exception)) {
			final exception:haxe.Exception = cast thrown;
			return exception.message;
		}
		return Std.string(thrown);
	}
}

/** Result of opening one fresh database handle for a retryable attempt. */
@:goNative
enum AttemptOpenResult {
	AttemptOpened(database:WriteDB, ?closeConnector:() -> go.NativeError);
	AttemptOpenFailed(failure:UnitOfWorkFailure);
}

private enum StageCommitOutcome {
	StageCommitted(revision:Null<NativeRevision>);
	StageNoOp;
	StageFailed(message:String);
}

private enum CountQueryOutcome {
	CountValue(count:Int);
	CountError(message:String);
}
