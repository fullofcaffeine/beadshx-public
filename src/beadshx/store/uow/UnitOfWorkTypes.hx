package beadshx.store.uow;

import beadshx.domain.NativeRevision;

/**
	Which post-body step failed after `tx.Commit()` was invoked, leaving the
	caller unable to know whether the SQL transaction landed cleanly.

	Matches upstream `storage.ErrCommitIndeterminate` wrapping in
	`internal/storage/embeddeddolt/store.go` and `transaction.go`:
	a failure at any of these stages MUST NEVER be blindly retried.
**/
enum CommitIndeterminateStage {
	/** `(*sql.Tx).Commit` itself returned an error. */
	SqlCommit;

	/** SQL committed, then `DOLT_ADD` / `DOLT_COMMIT` or `dolt_status` failed. */
	DoltVersionCommit;

	/** SQL committed, then `db.Close()` or `connector.Close()` failed. */
	PostCommitCleanup;
}

/**
	Structured classification of a failed unit-of-work attempt.

	Why: callers and retry loops must distinguish pre-commit definite failures
	(safe to report or, when transient, retry) from `CommitIndeterminate`
	(never retry) and `PanicContained` (rolled back after an uncaught exception).
**/
enum UnitOfWorkFailureKind {
	/** Store opened in strict read-only mode (`ErrReadOnly`). */
	ReadOnly;

	/** Store was already closed before the transaction began (`errClosed`). */
	StoreClosed;

	/** Server-mode or proxied write attempted while M09 keeps them refused. */
	UnsupportedRoute;

	/** Pre-write or in-transaction domain validation failed; zero partial state. */
	ValidationFailed;

	/** Target entity was not found inside the transaction. */
	NotFound;

	/** Caller context was cancelled or exceeded its deadline before commit. */
	Cancelled;

	/** Driver, connection, begin, query, or statement failure before commit. */
	StorageError;

	/** Transaction callback returned a definite domain/application failure. */
	CallbackFailed;

	/** Transaction callback threw an uncaught exception; rolled back cleanly. */
	PanicContained;

	/** Failure occurred during or after `tx.Commit()`; outcome is indeterminate. */
	CommitIndeterminate(stage:CommitIndeterminateStage);
}

/** Structured error returned when a unit-of-work execution does not commit cleanly. */
final class UnitOfWorkFailure {
	public final kind:UnitOfWorkFailureKind;
	public final message:String;
	public final retryable:Bool;
	public final cleanupErrors:Array<String>;

	public function new(kind:UnitOfWorkFailureKind, message:String, retryable:Bool = false, ?cleanupErrors:Array<String>) {
		this.kind = kind;
		this.message = message;
		this.retryable = retryable;
		this.cleanupErrors = cleanupErrors != null ? cleanupErrors : [];
	}

	/** Whether the commit outcome is indeterminate and MUST NOT be blindly replayed. */
	public function isCommitIndeterminate():Bool {
		return switch kind {
			case CommitIndeterminate(_): true;
			case _: false;
		};
	}

	/**
		Upstream `errors.Join` formatting: primary error followed by any failed
		rollback/close errors on separate lines.
	**/
	public function formattedMessage():String {
		final lines = new Array<String>();
		if (message != "")
			lines.push(message);
		for (cleanupError in cleanupErrors)
			if (cleanupError != "")
				lines.push(cleanupError);
		return lines.join("\n");
	}
}

/** Outcome returned by a transaction callback running inside `SqlUnitOfWorkRunner`. */
enum UnitOfWorkBodyOutcome<T> {
	/**
		Commit the SQL transaction and, when `commitMessage` is non-empty and at
		least one versioned table was marked dirty, create a selective Dolt
		version commit (`DOLT_ADD` + `DOLT_COMMIT`).
	**/
	TxCommit(value:T, commitMessage:String);

	/** Roll back the SQL transaction and return a definite failure. */
	TxAbort(kind:UnitOfWorkFailureKind, message:String);
}

/** Final outcome of running a unit of work. */
enum UnitOfWorkResult<T> {
	/**
		SQL transaction committed cleanly. `revision` holds the validated
		32-character Dolt commit hash when captured; `doltCommitted` is true when
		`DOLT_COMMIT` created a new version commit.
	**/
	UoWCommitted(value:T, revision:Null<NativeRevision>, doltCommitted:Bool);

	/** Unit of work did not complete cleanly; inspect `failure.kind`. */
	UoWFailed(failure:UnitOfWorkFailure);
}

/**
	Bounded retry policy for definite, transient pre-commit conflicts
	(mirroring upstream `uow.RunTxResultWithin`).

	`maxAttempts` must be at least 1. `CommitIndeterminate`, `PanicContained`,
	`ValidationFailed`, `Cancelled`, `ReadOnly`, `StoreClosed`, and `NotFound`
	are NEVER retried regardless of `maxAttempts`.
**/
typedef RetryPolicy = {
	final maxAttempts:Int;
	final initialDelayMs:Int;
	final maxDelayMs:Int;
}

/**
	Tracks SQL tables dirtied during one transaction so post-commit Dolt staging
	touches only those tables (`versioncontrolops.DirtyTableTracker`).

	Why: Dolt-ignored tables (`wisps`, `wisp_*`, `leases`, `bd_events_journal`,
	`bd_events_seq`, `local_metadata`, `ignored_schema_migrations`,
	`repo_mtimes`) are never staged by `DOLT_ADD`; selective staging avoids
	sweeping unrelated working-set edits or failing on ignored tables.
**/
final class DirtyTableTracker {
	final dirty:Map<String, Bool> = new Map<String, Bool>();

	public function new() {}

	/**
		Records `table` as dirty unless it is empty or a Dolt-ignored table
		(`wisps`, `wisp_*`, `leases`, `bd_events_journal`, `bd_events_seq`,
		`local_metadata`, `ignored_schema_migrations`, `repo_mtimes`).

		@param table SQL table name modified inside the active transaction.
	**/
	public function markDirty(table:String):Void {
		if (table == "" || isDoltIgnoredTable(table))
			return;
		dirty.set(table, true);
	}

	/** Whether at least one Dolt-versioned table was dirtied. */
	public function hasVersionedTables():Bool {
		for (_ in dirty.keys())
			return true;
		return false;
	}

	/** Sorted, deduplicated list of versioned tables to stage with `DOLT_ADD`. */
	public function tables():Array<String> {
		final result = [for (table in dirty.keys()) table];
		result.sort((left, right) -> left < right ? -1 : left == right ? 0 : 1);
		return result;
	}

	/**
		Reports whether `table` belongs to the canonical clone-local `dolt_ignore`
		table set that must never be passed to `CALL DOLT_ADD`.

		@param table SQL table name to classify.
		@return `true` for wisp tables and clone-local ignored tables.
	**/
	public static function isDoltIgnoredTable(table:String):Bool {
		if (isIgnoredWispTable(table))
			return true;
		return switch table {
			case "leases" | "bd_events_journal" | "bd_events_seq" | "local_metadata" | "ignored_schema_migrations" | "repo_mtimes": true;
			case _: false;
		};
	}

	/** Matches upstream `DirtyTableTracker.MarkDirty`: `wisps` and `wisp_*` are Dolt-ignored. */
	public static function isIgnoredWispTable(table:String):Bool {
		return table == "wisps" || StringTools.startsWith(table, "wisp_");
	}
}

/** Pure error and retry classification for the unit of work. */
final class UnitOfWorkRetry {
	public static final DEFAULT_POLICY:RetryPolicy = {
		maxAttempts: 5,
		initialDelayMs: 25,
		maxDelayMs: 500
	};

	public static final NO_RETRY_POLICY:RetryPolicy = {
		maxAttempts: 1,
		initialDelayMs: 0,
		maxDelayMs: 0
	};

	/**
		Matches upstream `issueops.IsNothingToCommitError`
		(`internal/storage/issueops/commit_pending.go:132-144`).
	**/
	public static function isNothingToCommitError(text:String):Bool {
		final lower = text.toLowerCase();
		if (lower.indexOf("nothing to commit") >= 0)
			return true;
		return lower.indexOf("no changes") >= 0 && lower.indexOf("commit") >= 0;
	}

	/** Whether `text` indicates Go context cancellation or deadline expiry. */
	public static function isCancelledErrorText(text:String):Bool {
		final lower = text.toLowerCase();
		return lower.indexOf("context canceled") >= 0 || lower.indexOf("context deadline exceeded") >= 0;
	}

	/**
		Matches upstream `uow.isSerializationError` / transient Dolt lock &
		serialization conflicts that are safe to replay when caught BEFORE
		`tx.Commit()` becomes indeterminate.
	**/
	public static function isRetryableErrorText(text:String):Bool {
		final lower = text.toLowerCase();
		if (isCancelledErrorText(lower))
			return false;
		return lower.indexOf("serialization failure") >= 0
			|| lower.indexOf("deadlock") >= 0
			|| lower.indexOf("lock wait timeout") >= 0
			|| lower.indexOf("try restarting transaction") >= 0
			|| lower.indexOf("database is locked") >= 0
			|| lower.indexOf("read-only") >= 0
			&& lower.indexOf("locked") >= 0
			|| lower.indexOf("merge conflict") >= 0
			|| lower.indexOf("error 1213") >= 0
			|| lower.indexOf("error 1205") >= 0;
	}

	/**
		Whether `failure` may be replayed by the retry loop.
		Hard invariant: `CommitIndeterminate`, `PanicContained`, `ValidationFailed`,
		`ReadOnly`, `StoreClosed`, `UnsupportedRoute`, `NotFound`, and `Cancelled`
		are NEVER retried.
	**/
	public static function isRetryableFailure(failure:UnitOfWorkFailure):Bool {
		return switch failure.kind {
			case StorageError: failure.retryable;
			case ReadOnly | StoreClosed | UnsupportedRoute | ValidationFailed | NotFound | Cancelled | CallbackFailed | PanicContained | CommitIndeterminate(_):
				false;
		};
	}

	/** Computes bounded exponential backoff delay (ms) for 1-based failed `attempt`. */
	public static function nextBackoffMs(policy:RetryPolicy, attempt:Int):Int {
		if (policy.initialDelayMs <= 0)
			return 0;
		var delay = policy.initialDelayMs;
		for (_ in 1...attempt) {
			delay = delay * 2;
			if (policy.maxDelayMs > 0 && delay >= policy.maxDelayMs)
				return policy.maxDelayMs;
		}
		return policy.maxDelayMs > 0 && delay > policy.maxDelayMs ? policy.maxDelayMs : delay;
	}
}
