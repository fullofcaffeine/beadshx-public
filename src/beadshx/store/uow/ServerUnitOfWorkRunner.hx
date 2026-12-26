package beadshx.store.uow;

import beadshx.domain.NativeRevision;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.errors.Errors.ErrorMatch;
import beadshx.nativeextern.mysql.MySqlError;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.uow.SqlUnitOfWorkRunner.AttemptOpenResult;
import beadshx.store.uow.SqlWriteBoundary.WriteConn;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.SqlWriteBoundary.WriteTx;
import beadshx.store.uow.UnitOfWorkTypes.CommitIndeterminateStage;
import beadshx.store.uow.UnitOfWorkTypes.DirtyTableTracker;
import beadshx.store.uow.UnitOfWorkTypes.RetryPolicy;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;

/** Options controlling one Dolt SQL-server unit-of-work execution. */
typedef ServerUnitOfWorkOptions = {
	final context:Context;
	final readOnly:Bool;
	final closed:Bool;

	/** Optional pre-begin validation check; returning a non-null message aborts before touching SQL. */
	final ?validate:() -> Null<String>;

	/** When true, reads `SELECT DOLT_HASHOF('HEAD')` when no Dolt version commit ran. */
	final ?captureHeadRevisionOnNoOp:Bool;

	/** When true, leaves `database` open after the attempt (used by long-lived pools). */
	final ?keepDatabaseOpen:Bool;

	/**
		When true, forces the ephemeral commit form (`uow.RunTxEphemeral`): a
		plain SQL `COMMIT` persists `dolt_ignored` state (such as `leases`)
		without minting a Dolt commit.
	**/
	final ?ephemeral:Bool;
}

/**
	CGO-free Dolt SQL-server unit-of-work controller over a pinned `WriteConn`
	(`internal/storage/uow/doltserver_tx.go:29-188`, `tx.go:36-180`,
	`errors.go:20-34`).

	Why: Dolt SQL servers maintain one independent working set per MySQL
	session, and `go-sql-driver/mysql`'s `ResetSession` performs only a
	liveness check (never `COM_RESET_CONNECTION`). Returning a pinned session
	with an open transaction to the pool causes the next borrower's implicit
	`START TRANSACTION` to commit orphaned writes (`bd-6dnrw.44`).

	What: pins one `*sql.Conn` (`WriteConn`), begins a transaction on that
	pinned session (`START TRANSACTION`), runs `body`, checks
	`HasPendingChanges` (`dolt_status` excluding `dolt_ignore`), commits via
	`CALL DOLT_COMMIT('-Am', ?)` when `commitMessage != "" && pending` or plain
	`COMMIT` otherwise, rolls back on non-serialization failure (poisoning the
	connection with `driver.ErrBadConn` if rollback fails), and retries bounded
	serialization failures (MySQL 1213/1205, SQLSTATE 40001/40P01) with
	exponential backoff.

	Has NO `@:goBuildConstraint("cgo")` so both `portable-nocgo` and
	`release-cgo` builds execute the exact same server/proxied UoW controller.
**/
@:goNative
final class ServerUnitOfWorkRunner {
	/** Error wording when a write is attempted on a strict read-only server session. */
	public static inline final ERR_READ_ONLY = "uow: database is read-only";

	/** Error wording when a write is attempted after the pool was closed. */
	public static inline final ERR_CLOSED = "uow: store is closed";

	/** Indeterminate commit prefix shared with `SqlUnitOfWorkRunner`. */
	public static inline final ERR_COMMIT_INDETERMINATE = "commit outcome indeterminate";

	/** Detached close timeout matching upstream `txCloseTimeout` (`tx.go:27`). */
	public static inline final CLOSE_TIMEOUT = "5s";

	/** Default bounded retry policy for Dolt commit-time serialization conflicts. */
	public static final DEFAULT_RETRY_POLICY:RetryPolicy = {
		maxAttempts: 8,
		initialDelayMs: 25,
		maxDelayMs: 1000
	};

	static inline final PENDING_CHANGES_QUERY = "SELECT COUNT(*) FROM dolt_status s " + "WHERE NOT EXISTS (" + "SELECT 1 FROM dolt_ignore di "
		+ "WHERE di.ignored = 1 " + "AND s.table_name LIKE di.pattern" + ")";

	/**
		Reports whether `error` (or fallback error `message`) represents a MySQL
		or SQLSTATE serialization failure where the server guaranteed rollback
		and replaying the full unit of work is safe (`uow/errors.go:20-34`).

		@param error Optional native Go error returned by `database/sql`.
		@param message Optional pre-formatted error text.
		@return `true` for MySQL 1213/1205, SQLSTATE 40001/40P01, or retryable lock/deadlock wording.
	**/
	public static function isSerializationError(error:Null<go.NativeError>, ?message:String):Bool {
		if (error != null) {
			if (isContextError(error))
				return false;
			final matched:ErrorMatch<MySqlError> = Errors.asType(error);
			if (matched.matched && (matched.value.number == 1213 || matched.value.number == 1205))
				return true;
			final text = error.text();
			if (isSerializationErrorText(text))
				return true;
		}
		return message != null && isSerializationErrorText(message);
	}

	/**
		Runs `body` inside one pinned-connection Dolt SQL-server transaction with
		`HasPendingChanges` gating, `CALL DOLT_COMMIT('-Am', ?)` vs plain
		`COMMIT`, panic containment, and `bd-6dnrw.44` rollback/poison discipline.

		@param database Write-capable MySQL pool.
		@param options Execution guards and commit options.
		@param body Transaction body executed against a confined `UnitOfWorkTx`.
		@return Committed result (with optional captured Dolt revision) or structured failure.
	**/
	public static function runOnce<T>(database:WriteDB, options:ServerUnitOfWorkOptions, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>):UnitOfWorkResult<T> {
		final preflight = preflightCheck(options);
		if (preflight != null) {
			final cleanup = closeDatabaseIfOwned(database, options);
			return UoWFailed(new UnitOfWorkFailure(preflight.kind, preflight.message, false, cleanup));
		}

		final context = options.context;
		final pinned = database.connNativeContext(context);
		if (pinned.error != null) {
			final err = pinned.error;
			final cleanup = closeDatabaseIfOwned(database, options);
			return UoWFailed(classifyPreCommitError('uow: pin connection: ${err.text()}', err, context, cleanup));
		}

		final conn = pinned.conn;
		final begun = conn.beginWriteTx(context, new TxOptions());
		if (begun.error != null) {
			final err = begun.error;
			final cleanup = new Array<String>();
			final connCloseErr = conn.closeNative();
			if (connCloseErr != null)
				cleanup.push(connCloseErr.text());
			appendAll(cleanup, closeDatabaseIfOwned(database, options));
			return UoWFailed(classifyPreCommitError('uow: failed to start transaction: ${err.text()}', err, context, cleanup));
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
			final cleanup = closeOpenTxAfterFailure(tx, conn);
			appendAll(cleanup, closeDatabaseIfOwned(database, options));
			return UoWFailed(new UnitOfWorkFailure(PanicContained, 'unit of work panic contained: $caughtPanic', false, cleanup));
		}

		return switch bodyOutcome {
			case null:
				final cleanup = closeOpenTxAfterFailure(tx, conn);
				appendAll(cleanup, closeDatabaseIfOwned(database, options));
				UoWFailed(new UnitOfWorkFailure(CallbackFailed, "unit of work callback returned null outcome", false, cleanup));

			case TxAbort(kind, message):
				final cleanup = closeOpenTxAfterFailure(tx, conn);
				appendAll(cleanup, closeDatabaseIfOwned(database, options));
				final retryable = kind == StorageError && isSerializationError(null, message);
				UoWFailed(new UnitOfWorkFailure(kind, message, retryable, cleanup));

			case TxCommit(value, commitMessage):
				commitPinnedTransaction(database, conn, tx, context, options, value, commitMessage);
		};
	}

	/**
		Runs a server unit of work against a long-lived `database` pool with
		bounded exponential-backoff retries on definite serialization failures.

		@param database Long-lived write-capable MySQL pool (kept open across attempts).
		@param policy Bounded retry and backoff parameters.
		@param options Per-attempt execution options (`keepDatabaseOpen` is forced `true`).
		@param body Transaction callback replayed cleanly on serialization conflicts.
		@param sleepMs Optional sleep hook for retry delays.
		@return Final committed result or terminal failure.
	**/
	public static function runOnPool<T>(database:WriteDB, policy:RetryPolicy, options:ServerUnitOfWorkOptions, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>,
			?sleepMs:Int->Void):UnitOfWorkResult<T> {
		final pooledOptions:ServerUnitOfWorkOptions = {
			context: options.context,
			readOnly: options.readOnly,
			closed: options.closed,
			validate: options.validate,
			captureHeadRevisionOnNoOp: options.captureHeadRevisionOnNoOp,
			keepDatabaseOpen: true,
			ephemeral: options.ephemeral
		};
		return runWithRetry(policy, () -> AttemptOpened(database, null), pooledOptions, body, sleepMs);
	}

	/**
		Runs a server unit of work with bounded exponential-backoff retries ONLY
		on definite, retryable serialization failures (`UnitOfWorkRetry.isRetryableFailure`).

		Never retries `CommitIndeterminate`, `PanicContained`, `ValidationFailed`,
		`Cancelled`, `ReadOnly`, `StoreClosed`, `NotFound`, or `CallbackFailed`.

		@param policy Retry count and backoff bounds.
		@param openAttempt Callback supplying the `WriteDB` for each attempt.
		@param options Execution guards and commit options.
		@param body Transaction body.
		@param sleepMs Optional delay callback in milliseconds.
		@return Final committed result or terminal failure.
	**/
	public static function runWithRetry<T>(policy:RetryPolicy, openAttempt:() -> AttemptOpenResult, options:ServerUnitOfWorkOptions,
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
				case AttemptOpened(database, _):
					final attemptOptions:ServerUnitOfWorkOptions = {
						context: options.context,
						readOnly: options.readOnly,
						closed: options.closed,
						validate: null,
						captureHeadRevisionOnNoOp: options.captureHeadRevisionOnNoOp,
						keepDatabaseOpen: options.keepDatabaseOpen,
						ephemeral: options.ephemeral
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

	/** Executes the commit stage of `doltserver_tx.go:29-126` on one pinned session. */
	static function commitPinnedTransaction<T>(database:WriteDB, conn:WriteConn, tx:WriteTx, context:Context, options:ServerUnitOfWorkOptions, value:T,
			commitMessage:String):UnitOfWorkResult<T> {
		final ctxErr = context.errNative();
		if (ctxErr != null) {
			final cleanup = closeOpenTxAfterFailure(tx, conn);
			appendAll(cleanup, closeDatabaseIfOwned(database, options));
			return UoWFailed(new UnitOfWorkFailure(Cancelled, ctxErr.text(), false, cleanup));
		}

		final plainCommitOnly = options.ephemeral == true || commitMessage == "";
		if (plainCommitOnly)
			return finishPlainSqlCommit(database, conn, tx, context, options, value);

		// Gate CALL DOLT_COMMIT('-Am', ?) on HasPendingChanges (doltserver_tx.go:74-89).
		switch checkPendingChanges(context, tx) {
			case PendingError(nativeErr, text):
				if (isSerializationError(nativeErr, text)) {
					final cleanup = releaseAfterSerializationError(tx, conn);
					appendAll(cleanup, closeDatabaseIfOwned(database, options));
					return UoWFailed(new UnitOfWorkFailure(StorageError, text, true, cleanup));
				}
				final cleanup = closeOpenTxAfterFailure(tx, conn);
				appendAll(cleanup, closeDatabaseIfOwned(database, options));
				return UoWFailed(new UnitOfWorkFailure(StorageError, text, false, cleanup));

			case PendingNone:
				// Clean working set: demote to plain SQL COMMIT so dolt_ignored writes persist
				// and the open transaction closes cleanly before conn release.
				return finishPlainSqlCommit(database, conn, tx, context, options, value);

			case PendingPresent:
		}

		return switch executeDoltCommit(context, tx, commitMessage) {
			case DoltCommitOk(revision):
				final finishErr = tx.commitNative();
				if (finishErr != null && !Errors.matches(finishErr, WriteSqlPkg.errTxDone)) {
					final cleanup = poisonAndRecord(conn);
					appendAll(cleanup, closeDatabaseIfOwned(database, options));
					return UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(SqlCommit),
						'$ERR_COMMIT_INDETERMINATE: uow: finish sql tx after dolt commit: ${finishErr.text()}', false, cleanup));
				}
				final effectiveRevision = (revision == null
					&& options.captureHeadRevisionOnNoOp == true) ? readHeadRevisionOnConn(context, conn) : revision;
				final cleanup = releaseCleanConn(conn);
				appendAll(cleanup, closeDatabaseIfOwned(database, options));
				if (cleanup.length > 0) {
					return UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(PostCommitCleanup),
						'$ERR_COMMIT_INDETERMINATE: uow: cleanup after dolt commit', false, cleanup));
				}
				UoWCommitted(value, effectiveRevision, true);

			case DoltCommitNothingToCommit:
				// DOLT_COMMIT rejected an empty commit, leaving the SQL tx open; finish with plain COMMIT.
				finishPlainSqlCommit(database, conn, tx, context, options, value);

			case DoltCommitFailed(nativeErr, text):
				if (isSerializationError(nativeErr, text)) {
					final cleanup = releaseAfterSerializationError(tx, conn);
					appendAll(cleanup, closeDatabaseIfOwned(database, options));
					return UoWFailed(new UnitOfWorkFailure(StorageError, 'uow: dolt commit: $text', true, cleanup));
				}
				// Non-serialization DOLT_COMMIT failure leaves the tx open on the pinned session:
				// roll back before releasing, or poison the conn if rollback fails (bd-6dnrw.44).
				final cleanup = closeOpenTxAfterFailure(tx, conn);
				appendAll(cleanup, closeDatabaseIfOwned(database, options));
				UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(DoltVersionCommit), '$ERR_COMMIT_INDETERMINATE: uow: dolt commit: $text', false, cleanup));
		};
	}

	/** Commits with plain SQL `COMMIT` (no Dolt version commit), handling serialization vs poison. */
	static function finishPlainSqlCommit<T>(database:WriteDB, conn:WriteConn, tx:WriteTx, context:Context, options:ServerUnitOfWorkOptions,
			value:T):UnitOfWorkResult<T> {
		final commitErr = tx.commitNative();
		if (commitErr != null) {
			final text = commitErr.text();
			if (isSerializationError(commitErr, text)) {
				final cleanup = releaseAfterSerializationError(tx, conn);
				appendAll(cleanup, closeDatabaseIfOwned(database, options));
				return UoWFailed(new UnitOfWorkFailure(StorageError, 'uow: commit: $text', true, cleanup));
			}
			final cleanup = closeOpenTxAfterFailure(tx, conn);
			appendAll(cleanup, closeDatabaseIfOwned(database, options));
			return UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(SqlCommit), '$ERR_COMMIT_INDETERMINATE: uow: commit: $text', false, cleanup));
		}

		final revision = options.captureHeadRevisionOnNoOp == true ? readHeadRevisionOnConn(context, conn) : null;
		final cleanup = releaseCleanConn(conn);
		appendAll(cleanup, closeDatabaseIfOwned(database, options));
		if (cleanup.length > 0) {
			return UoWFailed(new UnitOfWorkFailure(CommitIndeterminate(PostCommitCleanup), '$ERR_COMMIT_INDETERMINATE: uow: cleanup after commit', false,
				cleanup));
		}
		return UoWCommitted(value, revision, false);
	}

	/**
		Ports `doltServerTx.closeOpenTxAfterFailure` (`doltserver_tx.go:118-126`):
		attempts `tx.Rollback()`; if rollback fails (other than `sql.ErrTxDone`),
		tries an explicit detached `ROLLBACK;` on `conn`; if that also fails,
		poisons the pinned connection via `conn.poisonBadConn()` so `database/sql`
		discards it from the pool.
	**/
	static function closeOpenTxAfterFailure(tx:WriteTx, conn:WriteConn):Array<String> {
		final failures = new Array<String>();
		final rbErr = tx.rollbackNative();
		if (rbErr != null && !Errors.matches(rbErr, WriteSqlPkg.errTxDone)) {
			failures.push(rbErr.text());
			// Detached rollback fallback (mirrors tx.go:53 closeAttempt).
			final closeTimeout = TimePkg.parseDuration(CLOSE_TIMEOUT).value1;
			final detached = ContextPkg.withTimeout(ContextPkg.background(), closeTimeout);
			final rawRb = conn.execNativeContext(detached.context, "ROLLBACK;");
			detached.cancel();
			if (rawRb.error != null) {
				failures.push(rawRb.error.text());
				final poisonErr = conn.poisonBadConn();
				if (poisonErr != null)
					failures.push(poisonErr.text());
				return failures;
			}
		}
		final closeErr = conn.closeNative();
		if (closeErr != null)
			failures.push(closeErr.text());
		return failures;
	}

	/**
		Releases a pinned connection after a server-confirmed serialization
		failure so the retry loop can open a fresh clean session.
	**/
	static function releaseAfterSerializationError(tx:WriteTx, conn:WriteConn):Array<String> {
		final failures = new Array<String>();
		final rbErr = tx.rollbackNative();
		if (rbErr != null && !Errors.matches(rbErr, WriteSqlPkg.errTxDone)) {
			final poisonErr = conn.poisonBadConn();
			if (poisonErr != null)
				failures.push(poisonErr.text());
			return failures;
		}
		final closeErr = conn.closeNative();
		if (closeErr != null)
			failures.push(closeErr.text());
		return failures;
	}

	static function releaseCleanConn(conn:WriteConn):Array<String> {
		final failures = new Array<String>();
		final closeErr = conn.closeNative();
		if (closeErr != null)
			failures.push(closeErr.text());
		return failures;
	}

	static function poisonAndRecord(conn:WriteConn):Array<String> {
		final failures = new Array<String>();
		final poisonErr = conn.poisonBadConn();
		if (poisonErr != null)
			failures.push(poisonErr.text());
		return failures;
	}

	static function checkPendingChanges(context:Context, tx:WriteTx):PendingChangesCheck {
		final queried = tx.queryNativeContext(context, PENDING_CHANGES_QUERY);
		if (queried.error != null)
			return PendingError(queried.error, 'uow: check pending changes: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return PendingError(rowErr, 'uow: check pending changes: ${rowErr.text()}');
			if (closeErr != null)
				return PendingError(closeErr, 'uow: check pending changes: ${closeErr.text()}');
			return PendingNone;
		}
		final count = go.NativePointer.of(0);
		final scanErr = rows.scanNative(count);
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return PendingError(scanErr, 'uow: check pending changes: ${scanErr.text()}');
		if (rowErr != null)
			return PendingError(rowErr, 'uow: check pending changes: ${rowErr.text()}');
		if (closeErr != null)
			return PendingError(closeErr, 'uow: check pending changes: ${closeErr.text()}');
		return count.get() > 0 ? PendingPresent : PendingNone;
	}

	static function executeDoltCommit(context:Context, tx:WriteTx, commitMessage:String):DoltCommitStep {
		final queried = tx.queryNativeContext(context, "CALL DOLT_COMMIT('-Am', ?)", commitMessage);
		if (queried.error != null) {
			final text = queried.error.text();
			if (UnitOfWorkRetry.isNothingToCommitError(text))
				return DoltCommitNothingToCommit;
			return DoltCommitFailed(queried.error, text);
		}
		final rows = queried.rows;
		var revision:Null<NativeRevision> = null;
		if (rows.next()) {
			final hash = new NullString();
			final scanErr = rows.scanNative(hash);
			if (scanErr != null) {
				rows.closeNative();
				return DoltCommitFailed(scanErr, 'scan hash: ${scanErr.text()}');
			}
			if (hash.valid) {
				revision = switch NativeRevision.parse(hash.string) {
					case Parsed(parsed): parsed;
					case Rejected(_): null;
				};
			}
			while (rows.next()) {}
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null) {
			final text = rowErr.text();
			if (UnitOfWorkRetry.isNothingToCommitError(text))
				return DoltCommitNothingToCommit;
			return DoltCommitFailed(rowErr, text);
		}
		if (closeErr != null) {
			final text = closeErr.text();
			if (UnitOfWorkRetry.isNothingToCommitError(text))
				return DoltCommitNothingToCommit;
			return DoltCommitFailed(closeErr, text);
		}
		return DoltCommitOk(revision);
	}

	static function readHeadRevisionOnConn(context:Context, conn:WriteConn):Null<NativeRevision> {
		final queried = conn.queryNativeContext(context, "SELECT DOLT_HASHOF('HEAD')");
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

	static function preflightCheck(options:ServerUnitOfWorkOptions):Null<UnitOfWorkFailure> {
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
		return new UnitOfWorkFailure(StorageError, message, isSerializationError(error, message), cleanup);
	}

	static function closeDatabaseIfOwned(database:WriteDB, options:ServerUnitOfWorkOptions):Array<String> {
		final failures = new Array<String>();
		if (options.keepDatabaseOpen != true && database != null) {
			final dbErr = database.closeNative();
			if (dbErr != null)
				failures.push(dbErr.text());
		}
		return failures;
	}

	static function isContextError(error:go.NativeError):Bool {
		return Errors.matches(error, ContextPkg.canceled) || Errors.matches(error, ContextPkg.deadlineExceeded);
	}

	static function isSerializationErrorText(text:String):Bool {
		if (UnitOfWorkRetry.isRetryableErrorText(text))
			return true;
		final lower = text.toLowerCase();
		return lower.indexOf("sqlstate 40001") >= 0
			|| lower.indexOf("(40001)") >= 0
			|| lower.indexOf("sqlstate 40p01") >= 0
			|| lower.indexOf("(40p01)") >= 0;
	}

	static function appendAll(target:Array<String>, extra:Array<String>):Void {
		for (item in extra)
			target.push(item);
	}

	static function describeThrown(thrown:Dynamic):String {
		if (Std.isOfType(thrown, haxe.Exception)) {
			final exception:haxe.Exception = cast thrown;
			return exception.message;
		}
		return Std.string(thrown);
	}
}

private enum PendingChangesCheck {
	PendingPresent;
	PendingNone;
	PendingError(nativeErr:Null<go.NativeError>, message:String);
}

private enum DoltCommitStep {
	DoltCommitOk(revision:Null<NativeRevision>);
	DoltCommitNothingToCommit;
	DoltCommitFailed(nativeErr:Null<go.NativeError>, message:String);
}
