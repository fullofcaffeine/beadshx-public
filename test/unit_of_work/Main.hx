import SqlTestValues.DriverValue;
import beadshx.cli.CloseReopenView.actorMatches;
import beadshx.cli.CloseReopenView.allowLastTouchedFallback;
import beadshx.cli.CloseReopenView.canonicalActor;
import beadshx.cli.CloseReopenView.collectCloseReasonValidationErrors;
import beadshx.cli.CloseReopenView.formatCloseDirectRefusal;
import beadshx.cli.CloseReopenView.formatReopenNoOpMessage;
import beadshx.cli.CloseReopenView.resolveCloseReasons;
import beadshx.cli.CloseReopenView.validateCloseReason;
import beadshx.cli.CloseReopenView.validateIssueClosable;
import beadshx.cli.Command;
import beadshx.cli.DepsView.BulkDepParseOutcome;
import beadshx.cli.DepsView.formatBulkDepValidationError;
import beadshx.cli.DepsView.parseBulkDepJsonl;
import beadshx.cli.EnvironmentPort;
import beadshx.cli.JsonSettingPort;
import beadshx.cli.JsonSettingPort.WorkspaceSelection;
import beadshx.cli.ParseResult;
import beadshx.cli.Parser;
import beadshx.config.DatabaseVariableSelection;
import beadshx.config.DatabaseVariableSelection.DatabaseVariableUse;
import beadshx.diagnostic.Diagnostic.diagnosticMessage;
import beadshx.domain.NativeRevision;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.store.SqlBlockedState;
import beadshx.store.SqlBlockedState.IsBlockedLookup;
import beadshx.store.SqlCloseReopenWriter;
import beadshx.store.SqlCloseReopenWriter.CloseItemRefusalKind;
import beadshx.store.SqlDependencyWriter;
import beadshx.store.SqlLabelWriter;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.SqlUnitOfWorkRunner;
import beadshx.store.uow.SqlUnitOfWorkRunner.AttemptOpenResult;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.UnitOfWorkTypes.CommitIndeterminateStage;
import beadshx.store.uow.UnitOfWorkTypes.DirtyTableTracker;
import beadshx.store.uow.UnitOfWorkTypes.RetryPolicy;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock")
extern class UowSqlMocks {
	@:go.name("New") @:go.tupleReturn public static function create():UowMockConnection;
	@:go.name("NewRows") public static function rows(columns:go.NativeStringSlice):UowMockRows;
	@:go.name("NewResult") public static function result(lastInsertId:go.NativeInt64, rowsAffected:go.NativeInt64):beadshx.store.uow.SqlWriteBoundary.SqlResult;
}

class UowMockConnection {
	public final database:WriteDB;
	public final mock:UowMock;
	public final error:go.NativeError;

	public function new(database:WriteDB, mock:UowMock, error:go.NativeError) {
		this.database = database;
		this.mock = mock;
		this.error = error;
	}
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Sqlmock")
extern interface UowMock {
	@:go.name("ExpectBegin") public function expectBegin():UowExpectedBegin;
	@:go.name("ExpectQuery") public function expectQuery(query:String):UowExpectedQuery;
	@:go.name("ExpectExec") public function expectExec(query:String):UowExpectedExec;
	@:go.name("ExpectCommit") public function expectCommit():UowExpectedCommit;
	@:go.name("ExpectRollback") public function expectRollback():UowExpectedRollback;
	@:go.name("ExpectClose") public function expectClose():UowExpectedClose;
	@:go.name("ExpectationsWereMet") public function verify():go.NativeError;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedBegin")
extern class UowExpectedBegin {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UowExpectedBegin;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedQuery")
extern class UowExpectedQuery {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UowExpectedQuery;
	@:go.name("WillReturnRows") public function rows(rows:haxe.Rest<UowMockRows>):UowExpectedQuery;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedExec")
extern class UowExpectedExec {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UowExpectedExec;
	@:go.name("WillReturnResult") public function result(result:beadshx.store.uow.SqlWriteBoundary.SqlResult):UowExpectedExec;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Rows")
extern class UowMockRows {
	@:go.name("AddRow") public function addRow(values:haxe.Rest<DriverValue>):UowMockRows;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedCommit")
extern class UowExpectedCommit {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UowExpectedCommit;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedRollback")
extern class UowExpectedRollback {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UowExpectedRollback;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedClose")
extern class UowExpectedClose {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UowExpectedClose;
}

@:go.import("errors") extern class UowErrors {
	@:go.name("New") public static function create(message:String):go.NativeError;
}

@:go.import("strings") @:go.package("strings") extern class UowGoStrings {
	@:go.name("Contains") public static function contains(s:String, substr:String):Bool;
}

/**
	Fault-injection and contract suite for `beadshx.store.uow` (BHX-M09-01).

	Proves zero partial state and exact classification across validation,
	read-only, closed, begin, storage, callback, cancellation, panic containment,
	SQL commit, selective Dolt version commit, cleanup, retry, derived row IDs,
	and write-extern confinement.
**/
@:goNative
class Main {
	static inline final SAMPLE_HASH = "0123456789abcdefghijklmnopqrstuv";
	static final failures = new Array<String>();

	static function main():Void {
		record("validationFailureBeforeBegin", checkValidationFailureBeforeBegin);
		record("readOnlyAndClosedRefusals", checkReadOnlyAndClosedRefusals);
		record("preCancelledContext", checkPreCancelledContext);
		record("beginFailures", checkBeginFailures);
		record("midTransactionStorageErrorRollsBack", checkMidTransactionStorageErrorRollsBack);
		record("callbackAbortRollsBack", checkCallbackAbortRollsBack);
		record("panicContainmentRollsBack", checkPanicContainmentRollsBack);
		record("cancelDuringCallbackRollsBackBeforeCommit", checkCancelDuringCallbackRollsBackBeforeCommit);
		record("sqlCommitFailureIsIndeterminateAndNeverRetried", checkSqlCommitFailureIsIndeterminateAndNeverRetried);
		record("doltStageAndCommitFailuresAreIndeterminate", checkDoltStageAndCommitFailuresAreIndeterminate);
		record("postCommitCleanupFailureIsIndeterminate", checkPostCommitCleanupFailureIsIndeterminate);
		record("spuriousCancelOnCloseFiltered", checkSpuriousCancelOnCloseFiltered);
		record("selectiveDirtyTablesAndNoOpCommits", checkSelectiveDirtyTablesAndNoOpCommits);
		record("retryReplaysTransientConflictThenCommits", checkRetryReplaysTransientConflictThenCommits);
		record("dirtyTableTracker", checkDirtyTableTracker);
		record("derivedRowIdContracts", checkDerivedRowIdContracts);
		record("sqlLabelWriterContracts", checkSqlLabelWriterContracts);
		record("sqlLabelRemoveContracts", checkSqlLabelRemoveContracts);
		record("sqlDependencyWriterContracts", checkSqlDependencyWriterContracts);
		record("depCliAndBulkJsonlContracts", checkDepCliAndBulkJsonlContracts);
		record("closeReopenContracts", checkCloseReopenContracts);
		record("writeBoundaryConfinement", checkWriteBoundaryConfinement);

		if (failures.length > 0) {
			for (failure in failures)
				Sys.stderr().writeString('FAIL: $failure\n');
			Sys.stderr().writeString('Unit-of-work fault-injection contracts: ${failures.length} failed\n');
			Sys.exit(1);
		}
		Sys.println("Unit-of-work fault-injection contracts: PASS");
	}

	static function record(name:String, fn:() -> Void):Void {
		try {
			fn();
		} catch (e:haxe.Exception) {
			failures.push('$name: ${e.message}');
		}
	}

	static function openMock():UowMockConnection {
		final conn = UowSqlMocks.create();
		if (conn.error != null)
			throw conn.error.text();
		return conn;
	}

	static function verifyMock(conn:UowMockConnection):Void {
		final err = conn.mock.verify();
		if (err != null)
			throw 'unmet sqlmock expectations: ${err.text()}';
	}

	static function okResult(rowsAffected:Int):beadshx.store.uow.SqlWriteBoundary.SqlResult {
		return UowSqlMocks.result(StrconvPkg.parseInt("0", 10, 64).value1, StrconvPkg.parseInt(Std.string(rowsAffected), 10, 64).value1);
	}

	static function countRows(count:Int):UowMockRows {
		return UowSqlMocks.rows(go.NativeStringSlice.fromArray(["count"])).addRow(...SqlTestValues.fromStrings([Std.string(count)]));
	}

	static function hashRows(hash:String):UowMockRows {
		return UowSqlMocks.rows(go.NativeStringSlice.fromArray(["hash"])).addRow(...SqlTestValues.fromStrings([hash]));
	}

	static function checkValidationFailureBeforeBegin():Void {
		var openedCount = 0;
		var bodyCalls = 0;
		final result = SqlUnitOfWorkRunner.runWithRetry(UnitOfWorkRetry.DEFAULT_POLICY, () -> {
			openedCount++;
			return AttemptOpenFailed(new beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure(StorageError, "should not open"));
		}, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false,
			validate: () -> "label cannot be empty"
		}, _ -> {
			bodyCalls++;
			return TxCommit(true, "bd: update test-1");
		});
		if (openedCount != 0 || bodyCalls != 0)
			throw 'expected 0 opens and 0 body calls, got opens=$openedCount body=$bodyCalls';
		switch result {
			case UoWFailed(f) if (f.kind == ValidationFailed && f.message == "label cannot be empty" && !f.retryable):
			case other:
				throw 'unexpected outcome: $other';
		}
	}

	static function checkReadOnlyAndClosedRefusals():Void {
		var opens = 0;
		final ro = SqlUnitOfWorkRunner.runWithRetry(UnitOfWorkRetry.DEFAULT_POLICY, () -> {
			opens++;
			return AttemptOpenFailed(new beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure(StorageError, "should not open"));
		}, {
			context: ContextPkg.background(),
			readOnly: true,
			closed: false
		}, _ -> TxCommit(true, "msg"));
		switch ro {
			case UoWFailed(f) if (f.kind == ReadOnly && f.message == SqlUnitOfWorkRunner.ERR_READ_ONLY && !f.retryable):
			case other:
				throw 'readOnly unexpected: $other';
		}

		final closed = SqlUnitOfWorkRunner.runWithRetry(UnitOfWorkRetry.DEFAULT_POLICY, () -> {
			opens++;
			return AttemptOpenFailed(new beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure(StorageError, "should not open"));
		}, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: true
		}, _ -> TxCommit(true, "msg"));
		switch closed {
			case UoWFailed(f) if (f.kind == StoreClosed && f.message == SqlUnitOfWorkRunner.ERR_CLOSED && !f.retryable):
			case other:
				throw 'closed unexpected: $other';
		}
		if (opens != 0)
			throw 'expected 0 opens for readOnly/closed, got $opens';
	}

	static function checkPreCancelledContext():Void {
		final cancellable = ContextPkg.withCancel(ContextPkg.background());
		cancellable.cancel();
		var opens = 0;
		final result = SqlUnitOfWorkRunner.runWithRetry(UnitOfWorkRetry.DEFAULT_POLICY, () -> {
			opens++;
			return AttemptOpenFailed(new beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure(StorageError, "should not open"));
		}, {
			context: cancellable.context,
			readOnly: false,
			closed: false
		}, _ -> TxCommit(true, "msg"));
		if (opens != 0)
			throw 'expected 0 opens on pre-cancelled context, got $opens';
		switch result {
			case UoWFailed(f) if (f.kind == Cancelled && !f.retryable):
			case other:
				throw 'unexpected outcome: $other';
		}
	}

	static function checkBeginFailures():Void {
		final transient = openMock();
		transient.mock.expectBegin().fail(UowErrors.create("Error 1213: Deadlock found when trying to get lock"));
		transient.mock.expectClose();
		final r1 = SqlUnitOfWorkRunner.runOnce(transient.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, _ -> TxCommit(true, "msg"));
		verifyMock(transient);
		switch r1 {
			case UoWFailed(f) if (f.kind == StorageError && f.retryable && UnitOfWorkRetry.isRetryableFailure(f)):
			case other:
				throw 'transient begin unexpected: $other';
		}

		final permanent = openMock();
		permanent.mock.expectBegin().fail(UowErrors.create("permission denied"));
		permanent.mock.expectClose();
		final r2 = SqlUnitOfWorkRunner.runOnce(permanent.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, _ -> TxCommit(true, "msg"));
		verifyMock(permanent);
		switch r2 {
			case UoWFailed(f) if (f.kind == StorageError && !f.retryable && !UnitOfWorkRetry.isRetryableFailure(f)):
			case other:
				throw 'permanent begin unexpected: $other';
		}
	}

	static function checkMidTransactionStorageErrorRollsBack():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectExec("INSERT IGNORE INTO labels").fail(UowErrors.create("disk full"));
		conn.mock.expectRollback().fail(UowErrors.create("rollback warning"));
		conn.mock.expectClose().fail(UowErrors.create("close warning"));

		final result = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			final res = tx.execNative("INSERT IGNORE INTO labels (issue_id, label) VALUES (?, ?)", "bd-1", "bug");
			if (res.error != null)
				return TxAbort(StorageError, 'add label: ${res.error.text()}');
			tx.markDirty("labels");
			return TxCommit(true, "bd: update bd-1");
		});
		verifyMock(conn);
		switch result {
			case UoWFailed(f):
				if (f.kind != StorageError || f.isCommitIndeterminate())
					throw 'expected definite StorageError, got ${f.kind}';
				final expected = "add label: disk full\nrollback warning\nclose warning";
				if (f.formattedMessage() != expected)
					throw 'formatted mismatch: got "${f.formattedMessage()}", want "$expected"';
			case UoWCommitted(_, _, _):
				throw "expected failure after mid-tx storage error";
		}
	}

	static function checkCallbackAbortRollsBack():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectExec("INSERT IGNORE INTO labels").result(okResult(1));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final result = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			tx.execNative("INSERT IGNORE INTO labels (issue_id, label) VALUES (?, ?)", "bd-1", "bug");
			tx.markDirty("labels");
			return TxAbort(CallbackFailed, "downstream invariant violated");
		});
		verifyMock(conn);
		switch result {
			case UoWFailed(f) if (f.kind == CallbackFailed && !f.isCommitIndeterminate() && f.message == "downstream invariant violated"):
			case other:
				throw 'unexpected outcome: $other';
		}
	}

	static function checkPanicContainmentRollsBack():Void {
		var attempts = 0;
		final policy:RetryPolicy = {maxAttempts: 3, initialDelayMs: 0, maxDelayMs: 0};
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectExec("INSERT IGNORE INTO labels").result(okResult(1));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final result = SqlUnitOfWorkRunner.runWithRetry(policy, () -> AttemptOpened(conn.database), {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			attempts++;
			tx.execNative("INSERT IGNORE INTO labels (issue_id, label) VALUES (?, ?)", "bd-1", "bug");
			tx.markDirty("labels");
			throw new haxe.Exception("simulated callback panic");
		});
		verifyMock(conn);
		if (attempts != 1)
			throw 'panic must not be retried: attempts=$attempts';
		switch result {
			case UoWFailed(f) if (f.kind == PanicContained && !f.retryable && f.message.indexOf("simulated callback panic") >= 0):
			case other:
				throw 'unexpected panic outcome: $other';
		}
	}

	static function checkCancelDuringCallbackRollsBackBeforeCommit():Void {
		final cancellable = ContextPkg.withCancel(ContextPkg.background());
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final result = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: cancellable.context,
			readOnly: false,
			closed: false
		}, tx -> {
			cancellable.cancel();
			if (!tx.isCancelled())
				throw "expected tx.isCancelled() == true after cancel()";
			return TxCommit(true, "bd: update bd-1");
		});
		verifyMock(conn);
		switch result {
			case UoWFailed(f) if (f.kind == Cancelled && !f.isCommitIndeterminate()):
			case other:
				throw 'unexpected cancel outcome: $other';
		}
	}

	static function checkSqlCommitFailureIsIndeterminateAndNeverRetried():Void {
		var bodyCalls = 0;
		final policy:RetryPolicy = {maxAttempts: 3, initialDelayMs: 0, maxDelayMs: 0};
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectCommit().fail(UowErrors.create("deadlock during commit"));
		conn.mock.expectClose();

		final result = SqlUnitOfWorkRunner.runWithRetry(policy, () -> AttemptOpened(conn.database), {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			bodyCalls++;
			tx.markDirty("labels");
			return TxCommit(true, "bd: update bd-1");
		});
		verifyMock(conn);
		if (bodyCalls != 1)
			throw 'indeterminate commit MUST NEVER replay callback: bodyCalls=$bodyCalls';
		switch result {
			case UoWFailed(f) if (f.kind.match(CommitIndeterminate(SqlCommit))
				&& f.isCommitIndeterminate()
				&& !UnitOfWorkRetry.isRetryableFailure(f)):
			case other:
				throw 'unexpected commit failure outcome: $other';
		}
	}

	static function checkDoltStageAndCommitFailuresAreIndeterminate():Void {
		// 1. DOLT_ADD fails after SQL commit -> CommitIndeterminate(DoltVersionCommit)
		final addFail = openMock();
		addFail.mock.expectBegin();
		addFail.mock.expectCommit();
		addFail.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(1));
		addFail.mock.expectExec("CALL DOLT_ADD").fail(UowErrors.create("dolt add failed"));
		addFail.mock.expectClose();

		var calls = 0;
		final r1 = SqlUnitOfWorkRunner.runWithRetry({maxAttempts: 3, initialDelayMs: 0, maxDelayMs: 0}, () -> AttemptOpened(addFail.database), {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			calls++;
			tx.markDirty("labels");
			return TxCommit(true, "bd: update bd-1");
		});
		verifyMock(addFail);
		if (calls != 1)
			throw 'DOLT_ADD failure must not retry: calls=$calls';
		switch r1 {
			case UoWFailed(f) if (f.kind.match(CommitIndeterminate(DoltVersionCommit))):
			case other:
				throw 'unexpected DOLT_ADD failure: $other';
		}

		// 2. DOLT_COMMIT fails after SQL commit -> CommitIndeterminate(DoltVersionCommit)
		final commitFail = openMock();
		commitFail.mock.expectBegin();
		commitFail.mock.expectCommit();
		commitFail.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(1));
		commitFail.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		commitFail.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(1));
		commitFail.mock.expectQuery("CALL DOLT_COMMIT").fail(UowErrors.create("dolt commit boom"));
		commitFail.mock.expectClose();

		final r2 = SqlUnitOfWorkRunner.runOnce(commitFail.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			tx.markDirty("labels");
			return TxCommit(true, "bd: update bd-1");
		});
		verifyMock(commitFail);
		switch r2 {
			case UoWFailed(f) if (f.kind.match(CommitIndeterminate(DoltVersionCommit))):
			case other:
				throw 'unexpected DOLT_COMMIT failure: $other';
		}
	}

	static function checkPostCommitCleanupFailureIsIndeterminate():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectCommit();
		conn.mock.expectClose().fail(UowErrors.create("close after commit failed"));

		final result = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, _ -> TxCommit(true, ""));
		verifyMock(conn);
		switch result {
			case UoWFailed(f)
				if (f.kind.match(CommitIndeterminate(PostCommitCleanup))
					&& f.cleanupErrors.length == 1
					&& f.cleanupErrors[0] == "close after commit failed"):
			case other:
				throw 'unexpected post-commit cleanup outcome: $other';
		}
	}

	static function checkSpuriousCancelOnCloseFiltered():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectCommit();
		conn.mock.expectClose().fail(ContextPkg.canceled);

		final result = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false,
			closeConnector: () -> ContextPkg.canceled
		}, _ -> TxCommit("ok", ""));
		verifyMock(conn);
		switch result {
			case UoWCommitted("ok", null, false):
			case other:
				throw 'expected clean commit after filtering spurious context.Canceled, got $other';
		}
	}

	static function checkSelectiveDirtyTablesAndNoOpCommits():Void {
		// 1. Only wisp tables dirtied -> skips DOLT_ADD/DOLT_COMMIT completely.
		final wispOnly = openMock();
		wispOnly.mock.expectBegin();
		wispOnly.mock.expectCommit();
		wispOnly.mock.expectClose();
		final rWisp = SqlUnitOfWorkRunner.runOnce(wispOnly.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			tx.markDirty("wisps");
			tx.markDirty("wisp_labels");
			tx.markDirty("wisp_events");
			return TxCommit(1, "bd: update wisp-1");
		});
		verifyMock(wispOnly);
		switch rWisp {
			case UoWCommitted(1, null, false):
			case other:
				throw 'wisp-only unexpected: $other';
		}

		// 2. HasPendingChanges == 0 -> skips DOLT_ADD/DOLT_COMMIT cleanly.
		final noPending = openMock();
		noPending.mock.expectBegin();
		noPending.mock.expectCommit();
		noPending.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(0));
		noPending.mock.expectClose();
		final rNoPending = SqlUnitOfWorkRunner.runOnce(noPending.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			tx.markDirty("labels");
			return TxCommit(2, "bd: update bd-2");
		});
		verifyMock(noPending);
		switch rNoPending {
			case UoWCommitted(2, null, false):
			case other:
				throw 'no-pending unexpected: $other';
		}

		// 3. HasStagedChanges == 0 -> skips DOLT_COMMIT cleanly.
		final noStaged = openMock();
		noStaged.mock.expectBegin();
		noStaged.mock.expectCommit();
		noStaged.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(1));
		noStaged.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		noStaged.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(0));
		noStaged.mock.expectClose();
		final rNoStaged = SqlUnitOfWorkRunner.runOnce(noStaged.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			tx.markDirty("labels");
			return TxCommit(3, "bd: update bd-3");
		});
		verifyMock(noStaged);
		switch rNoStaged {
			case UoWCommitted(3, null, false):
			case other:
				throw 'no-staged unexpected: $other';
		}

		// 4. DOLT_COMMIT returns "nothing to commit" -> clean no-op.
		final nothingToCommit = openMock();
		nothingToCommit.mock.expectBegin();
		nothingToCommit.mock.expectCommit();
		nothingToCommit.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(1));
		nothingToCommit.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		nothingToCommit.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(1));
		nothingToCommit.mock.expectQuery("CALL DOLT_COMMIT").fail(UowErrors.create("nothing to commit"));
		nothingToCommit.mock.expectClose();
		final rNothing = SqlUnitOfWorkRunner.runOnce(nothingToCommit.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			tx.markDirty("labels");
			return TxCommit(4, "bd: update bd-4");
		});
		verifyMock(nothingToCommit);
		switch rNothing {
			case UoWCommitted(4, null, false):
			case other:
				throw 'nothing-to-commit unexpected: $other';
		}
	}

	static function checkRetryReplaysTransientConflictThenCommits():Void {
		final attempt1 = openMock();
		attempt1.mock.expectBegin();
		attempt1.mock.expectExec("INSERT IGNORE INTO labels").fail(UowErrors.create("Error 1205: Lock wait timeout exceeded; try restarting transaction"));
		attempt1.mock.expectRollback();
		attempt1.mock.expectClose();

		final attempt2 = openMock();
		attempt2.mock.expectBegin();
		attempt2.mock.expectExec("INSERT IGNORE INTO labels").result(okResult(1));
		attempt2.mock.expectCommit();
		attempt2.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(2));
		attempt2.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		attempt2.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		attempt2.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(2));
		attempt2.mock.expectQuery("CALL DOLT_COMMIT").rows(hashRows(SAMPLE_HASH));
		attempt2.mock.expectClose();

		var openIndex = 0;
		final slept = new Array<Int>();
		final result = SqlUnitOfWorkRunner.runWithRetry({maxAttempts: 3, initialDelayMs: 10, maxDelayMs: 50}, () -> {
			openIndex++;
			return AttemptOpened(openIndex == 1 ? attempt1.database : attempt2.database);
		}, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> {
			final res = tx.execNative("INSERT IGNORE INTO labels (issue_id, label) VALUES (?, ?)", "bd-1", "bug");
			if (res.error != null)
				return TxAbort(StorageError, res.error.text());
			tx.markDirty("labels");
			tx.markDirty("events");
			return TxCommit("labeled", "bd: update bd-1");
		}, delayMs -> slept.push(delayMs));

		verifyMock(attempt1);
		verifyMock(attempt2);
		if (openIndex != 2 || slept.length != 1 || slept[0] != 10)
			throw 'expected 2 attempts with 1 backoff sleep of 10ms, got opens=$openIndex slept=$slept';
		switch result {
			case UoWCommitted("labeled", rev, true) if (rev != null && rev.toString() == SAMPLE_HASH):
			case other:
				throw 'retry success unexpected: $other';
		}
	}

	static function checkDirtyTableTracker():Void {
		final tracker = new DirtyTableTracker();
		tracker.markDirty("");
		tracker.markDirty("wisps");
		tracker.markDirty("wisp_labels");
		tracker.markDirty("wisp_events");
		if (tracker.hasVersionedTables())
			throw "expected no versioned tables after marking only wisp tables";
		tracker.markDirty("labels");
		tracker.markDirty("events");
		tracker.markDirty("labels");
		final tables = tracker.tables();
		if (tables.length != 2 || tables[0] != "events" || tables[1] != "labels")
			throw 'expected sorted deduplicated [events, labels], got $tables';
	}

	static function checkDerivedRowIdContracts():Void {
		// Exact upstream Go rowid.Digest & rowid.New golden vectors (pinned in rowid_parity_test.go).
		final withNull = DerivedRowId.digest([
			"bd-1",
			"label_added",
			"alice",
			null,
			null,
			"Added label: bug",
			"2026-01-02 03:04:05"
		]);
		final withEmpty = DerivedRowId.digest([
			"bd-1",
			"label_added",
			"alice",
			"",
			"",
			"Added label: bug",
			"2026-01-02 03:04:05"
		]);
		if (withNull == withEmpty)
			throw "NULL and empty string must produce distinct digests";
		if (withNull != "50e803ed9b45484bd95ef67d88bd990c5438f9b439a9351549f9d1feec1dd48e")
			throw 'durable digest mismatch vs upstream rowid.Digest: got $withNull';

		final id0 = DerivedRowId.newId("events", 0, withNull);
		final id1 = DerivedRowId.newId("events", 1, withNull);
		if (id0 != "2a955a41-1d91-513a-88db-5e794d8e4db0")
			throw 'durable id0 mismatch vs upstream rowid.New: got $id0';
		if (id1 != "5b3a9793-19c5-5865-ae6f-00e4c34833a3")
			throw 'durable id1 mismatch vs upstream rowid.New: got $id1';

		final wispDigest = DerivedRowId.digest([
			"bd-1",
			"label_added",
			"alice",
			"",
			"",
			"Added label: café",
			"2026-01-02 03:04:05"
		]);
		if (wispDigest != "8e185ac6c79a4fb9f2c98ca957851c67f6e6194cfbec4be1aba13a1ae68a58ee")
			throw 'wisp UTF-8 digest mismatch vs upstream rowid.Digest: got $wispDigest';
		final wispId0 = DerivedRowId.newId("wisp_events", 0, wispDigest);
		if (wispId0 != "ab2b8886-405b-5d68-bf01-033b771103b2")
			throw 'wisp UTF-8 id0 mismatch vs upstream rowid.New: got $wispId0';

		final taken:Map<String, Bool> = [id0 => true];
		final free = DerivedRowId.firstFree("events", withNull, taken);
		if (free != id1)
			throw 'expected firstFree to pick ordinal 1 ($id1), got $free';
	}

	static function checkSqlLabelWriterContracts():Void {
		// 1. UTF-8 rune count vs byte length: 255 2-byte runes ('é') passes; 256 fails.
		final okBuf = new StringBuf();
		for (_ in 0...255)
			okBuf.add("é");
		if (SqlLabelWriter.checkLabelLength(okBuf.toString()) != null)
			throw "expected 255 multibyte runes to pass checkLabelLength";
		final badLabel = okBuf.toString() + "é";
		final errMsg = SqlLabelWriter.checkLabelLength(badLabel);
		final expectedErr = "field exceeds maximum length: label is 256 characters (max 255)";
		if (errMsg != expectedErr)
			throw 'checkLabelLength mismatch: got "$errMsg", want "$expectedErr"';

		// 2. Over-length label aborts inside tx BEFORE any SQL write and rolls back cleanly.
		final overLen = openMock();
		overLen.mock.expectBegin();
		overLen.mock.expectRollback();
		overLen.mock.expectClose();
		final rOver = SqlUnitOfWorkRunner.runOnce(overLen.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, "bd-1", [badLabel], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(overLen);
		switch rOver {
			case UoWFailed(f) if (f.kind == ValidationFailed && f.message == expectedErr):
			case other:
				throw 'over-length label unexpected: $other';
		}

		// 3. Missing issue rolls back with NotFound.
		final missing = openMock();
		missing.mock.expectBegin();
		missing.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		missing.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		missing.mock.expectRollback();
		missing.mock.expectClose();
		final rMissing = SqlUnitOfWorkRunner.runOnce(missing.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, "bd-missing", ["bug"], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(missing);
		switch rMissing {
			case UoWFailed(f) if (f.kind == NotFound && f.message == "not found: issue bd-missing"):
			case other:
				throw 'missing issue unexpected: $other';
		}

		// 4. Idempotent no-op when all requested labels already exist (zero INSERTs, zero Dolt commit).
		final idempotent = openMock();
		idempotent.mock.expectBegin();
		idempotent.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		idempotent.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])).addRow(...SqlTestValues.fromStrings(["1"])));
		idempotent.mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])).addRow(...SqlTestValues.fromStrings(["bug"])));
		idempotent.mock.expectCommit();
		idempotent.mock.expectClose();
		final rIdemp = SqlUnitOfWorkRunner.runOnce(idempotent.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, "bd-1", ["bug"], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(idempotent);
		switch rIdemp {
			case UoWCommitted(res, null, false) if (!res.changed && res.addedLabels.length == 0):
			case other:
				throw 'idempotent label add unexpected: $other';
		}

		// 5. Durable issue label add writes labels + events and commits selectively with Dolt hash capture.
		final durable = openMock();
		durable.mock.expectBegin();
		durable.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		durable.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])).addRow(...SqlTestValues.fromStrings(["1"])));
		durable.mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])));
		durable.mock.expectExec("INSERT IGNORE INTO labels").result(okResult(1));
		durable.mock.expectQuery("SELECT id FROM events WHERE").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		durable.mock.expectExec("INSERT INTO events").result(okResult(1));
		durable.mock.expectCommit();
		durable.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(2));
		durable.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		durable.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		durable.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(2));
		durable.mock.expectQuery("CALL DOLT_COMMIT").rows(hashRows(SAMPLE_HASH));
		durable.mock.expectClose();
		final rDurable = SqlUnitOfWorkRunner.runOnce(durable.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, "bd-1", ["bug"], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(durable);
		switch rDurable {
			case UoWCommitted(res, rev, true) if (res.changed && !res.isWisp && res.addedLabels.length == 1 && rev != null && rev.toString() == SAMPLE_HASH):
			case other:
				throw 'durable label add unexpected: $other';
		}

		// 6. Wisp issue routes to wisp_labels / wisp_events and skips Dolt version commit.
		final wisp = openMock();
		wisp.mock.expectBegin();
		wisp.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])).addRow(...SqlTestValues.fromStrings(["1"])));
		wisp.mock.expectQuery("SELECT label FROM wisp_labels WHERE issue_id = \\? ORDER BY label")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])));
		wisp.mock.expectExec("INSERT IGNORE INTO wisp_labels").result(okResult(1));
		wisp.mock.expectQuery("SELECT id FROM wisp_events WHERE").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		wisp.mock.expectExec("INSERT INTO wisp_events").result(okResult(1));
		wisp.mock.expectCommit();
		wisp.mock.expectClose();
		final rWisp = SqlUnitOfWorkRunner.runOnce(wisp.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, "bd-wisp-1", ["ephemeral-tag"], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(wisp);
		switch rWisp {
			case UoWCommitted(res, null, false) if (res.changed && res.isWisp):
			case other:
				throw 'wisp label add unexpected: $other';
		}

		// 7. Mid-write failure on event insert rolls back the label insert (zero partial state).
		final partialFail = openMock();
		partialFail.mock.expectBegin();
		partialFail.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		partialFail.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])).addRow(...SqlTestValues.fromStrings(["1"])));
		partialFail.mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])));
		partialFail.mock.expectExec("INSERT IGNORE INTO labels").result(okResult(1));
		partialFail.mock.expectQuery("SELECT id FROM events WHERE").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		partialFail.mock.expectExec("INSERT INTO events").fail(UowErrors.create("injected event write failure"));
		partialFail.mock.expectRollback();
		partialFail.mock.expectClose();
		final rPartial = SqlUnitOfWorkRunner.runOnce(partialFail.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, "bd-1", ["bug"], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(partialFail);
		switch rPartial {
			case UoWFailed(f) if (f.kind == StorageError
				&& !f.isCommitIndeterminate()
				&& f.message.indexOf("injected event write failure") >= 0):
			case other:
				throw 'mid-write failure unexpected: $other';
		}
	}

	static function checkSqlLabelRemoveContracts():Void {
		// 1. Idempotent remove of absent label makes zero SQL writes and skips Dolt commit.
		final absent = openMock();
		absent.mock.expectBegin();
		absent.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		absent.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])).addRow(...SqlTestValues.fromStrings(["1"])));
		absent.mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])).addRow(...SqlTestValues.fromStrings(["smoke"])));
		absent.mock.expectCommit();
		absent.mock.expectClose();
		final rAbsent = SqlUnitOfWorkRunner.runOnce(absent.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.removeLabelsInTx(tx, "bd-1", ["missing"], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(absent);
		switch rAbsent {
			case UoWCommitted(res, null, false) if (!res.changed && res.removedLabels.length == 0):
			case other:
				throw 'absent label remove unexpected: $other';
		}

		// 2. Durable label remove deletes label, records label_removed event, and commits selectively.
		final durable = openMock();
		durable.mock.expectBegin();
		durable.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		durable.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])).addRow(...SqlTestValues.fromStrings(["1"])));
		durable.mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])).addRow(...SqlTestValues.fromStrings(["smoke"])));
		durable.mock.expectExec("DELETE FROM labels WHERE issue_id = \\? AND label = \\?").result(okResult(1));
		durable.mock.expectQuery("SELECT id FROM events WHERE").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		durable.mock.expectExec("INSERT INTO events").result(okResult(1));
		durable.mock.expectCommit();
		durable.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(2));
		durable.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		durable.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		durable.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(2));
		durable.mock.expectQuery("CALL DOLT_COMMIT").rows(hashRows(SAMPLE_HASH));
		durable.mock.expectClose();
		final rDurable = SqlUnitOfWorkRunner.runOnce(durable.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlLabelWriter.removeLabelsInTx(tx, "bd-1", ["smoke"], "alice", true, "2026-01-02 03:04:05"));
		verifyMock(durable);
		switch rDurable {
			case UoWCommitted(res, rev, true) if (res.changed && !res.isWisp && res.removedLabels.length == 1 && rev != null && rev.toString() == SAMPLE_HASH):
			case other:
				throw 'durable label remove unexpected: $other';
		}
	}

	static function checkSqlDependencyWriterContracts():Void {
		// 1. Pinned depid + parent-child coordination shard parity with Go upstream.
		final gotDepId = DerivedRowId.newDependencyId("test-bbb", "test-aaa");
		if (gotDepId != "8a99e46e-d1a3-5f36-9430-3894622c06c5")
			throw 'depid mismatch: got=$gotDepId';
		final gotCoordKey = DerivedRowId.dependencyCoordinationKey("test-aaa", "dependencies");
		if (gotCoordKey != "dependency-coordination/v1/dependencies/65e")
			throw 'coordKey mismatch: got=$gotCoordKey';

		// 2. Self-dependency aborts cleanly before any SQL query.
		final selfDep = openMock();
		selfDep.mock.expectBegin();
		selfDep.mock.expectRollback();
		selfDep.mock.expectClose();
		final rSelf = SqlUnitOfWorkRunner.runOnce(selfDep.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlDependencyWriter.addDependenciesInTx(tx, [{issueId: "test-aaa", dependsOnId: "test-aaa", depType: "blocks"}], "alice", false, true,
				"2026-01-02 03:04:05"));
		verifyMock(selfDep);
		switch rSelf {
			case UoWFailed(f) if (f.kind == ValidationFailed && f.message.indexOf("cannot depend on itself") >= 0):
			case other:
				throw 'self dependency unexpected: $other';
		}

		// 3. Missing edge removal succeeds as a no-op with zero SQL writes and no Dolt commit.
		final missingRm = openMock();
		missingRm.mock.expectBegin();
		missingRm.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		missingRm.mock.expectQuery("SELECT type FROM dependencies WHERE issue_id = \\?").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["type"])));
		missingRm.mock.expectCommit();
		missingRm.mock.expectClose();
		final rMissingRm = SqlUnitOfWorkRunner.runOnce(missingRm.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlDependencyWriter.removeDependencyInTx(tx, "test-bbb", "test-aaa", "alice", true, "2026-01-02 03:04:05"));
		verifyMock(missingRm);
		switch rMissingRm {
			case UoWCommitted(res, null, false) if (!res.removed && !res.isWisp):
			case other:
				throw 'missing dep remove unexpected: $other';
		}
	}

	static function checkDepCliAndBulkJsonlContracts():Void {
		// 1. Parser flag boundary for dep relate / dep unrelate vs dep root / dep add.
		final parser = new Parser(new UowNoopEnv(), new UowNoopJsonSetting());
		switch parser.parse(["dep", "relate", "bd-1", "bd-2", "--blocks", "bd-3"]) {
			case UsageFailure(diag) if (UowGoStrings.contains(diagnosticMessage(diag), "unknown flag: --blocks")):
			case other:
				throw 'dep relate --blocks should fail as unknown flag, got $other';
		}
		switch parser.parse(["dep", "relate", "-b", "bd-1", "bd-2"]) {
			case UsageFailure(diag) if (UowGoStrings.contains(diagnosticMessage(diag), "unknown shorthand flag: 'b' in -b")):
			case other:
				throw 'dep relate -b should fail as unknown shorthand flag, got $other';
		}
		switch parser.parse(["dep", "unrelate", "bd-1", "bd-2", "--no-cycle-check"]) {
			case UsageFailure(diag) if (UowGoStrings.contains(diagnosticMessage(diag), "unknown flag: --no-cycle-check")):
			case other:
				throw 'dep unrelate --no-cycle-check should fail as unknown flag, got $other';
		}
		switch parser.parse(["dep", "bd-1", "--blocks", "bd-2"]) {
			case Parsed(inv) if (inv.command == Command.DepBlocks && inv.depWrite.blocks == "bd-2"):
			case other:
				throw 'dep --blocks positive parse failed: $other';
		}
		switch parser.parse(["dep", "add", "bd-1", "bd-2", "--no-cycle-check"]) {
			case Parsed(inv) if (inv.command == Command.DepAdd && inv.depWrite.noCycleCheck):
			case other:
				throw 'dep add --no-cycle-check positive parse failed: $other';
		}

		// 2. Bulk --file JSONL: empty/whitespace from/to falls back to issue_id/depends_on_id, preserves 1-based line numbers.
		final fallbackDoc = "\n"
			+ '{"from":"","to":"  ","issue_id":"bd-42","depends_on_id":"bd-41"}'
			+ "\n\n"
			+ '{"from":"bd-10","to":"bd-11","type":"related"}';
		switch parseBulkDepJsonl(fallbackDoc, "blocks") {
			case BulkDepParsed(edges)
				if (edges.length == 2 && edges[0].line == 2 && edges[0].issueId == "bd-42" && edges[0].dependsOnId == "bd-41"
					&& edges[0].depType == "blocks" && edges[1].line == 4 && edges[1].depType == "related"):
			case other:
				throw 'bulk JSONL alias fallback failed: $other';
		}

		// 3. Bulk --file JSONL: non-object JSON lines and non-string fields rejected with upstream error header.
		final badDoc = '123\n[]\ntrue\n{"from":123,"to":true}\nnull';
		switch parseBulkDepJsonl(badDoc, "blocks") {
			case BulkDepParseErrors(errs):
				final formatted = formatBulkDepValidationError(errs);
				if (!UowGoStrings.contains(formatted, "bulk dependency validation failed:\n  "))
					throw 'missing upstream bulk validation header: $formatted';
				if (!UowGoStrings.contains(formatted, "line 1: invalid JSON:")
					|| !UowGoStrings.contains(formatted, "line 2: invalid JSON:")
					|| !UowGoStrings.contains(formatted, "line 3: invalid JSON:")
					|| !UowGoStrings.contains(formatted, "line 4: invalid JSON:")
					|| !UowGoStrings.contains(formatted, "line 5: missing from")
					|| !UowGoStrings.contains(formatted, "line 5: missing to"))
					throw 'unexpected bulk JSONL validation errors: $formatted';
			case other:
				throw 'expected bulk JSONL parse errors, got $other';
		}
	}

	static function checkCloseReopenContracts():Void {
		// 1. Parser flag handling for close / done / reopen.
		final parser = new Parser(new UowNoopEnv(), new UowNoopJsonSetting());
		switch parser.parse(["close", "bd-1", "bd-2", "-r", "first", "--reason=second", "-f", "--json"]) {
			case Parsed(inv)
				if (inv.command == Command.Close
					&& inv.showIds.length == 2
					&& inv.closeWrite.force
					&& !inv.closeWrite.calledAsDone
					&& inv.closeWrite.reasons.length == 2
					&& inv.closeWrite.reasons[0] == "first"
					&& inv.closeWrite.reasons[1] == "second"):
			case other:
				throw 'close multi-reason parse failed: $other';
		}
		switch parser.parse(["done", "bd-1", "shipped", "--session", "sess-7"]) {
			case Parsed(inv) if (inv.command == Command.Close && inv.closeWrite.calledAsDone && inv.closeWrite.session == "sess-7" && inv.showIds.length == 2):
			case other:
				throw 'done alias parse failed: $other';
		}
		switch parser.parse(["reopen", "bd-1", "-r", "needs follow-up", "--json"]) {
			case Parsed(inv) if (inv.command == Command.Reopen && inv.showIds.length == 1 && inv.reopenReason == "needs follow-up"):
			case other:
				throw 'reopen parse failed: $other';
		}
		switch parser.parse(["reopen"]) {
			case UsageFailure(diag) if (UowGoStrings.contains(diagnosticMessage(diag), "requires at least 1 arg(s)")):
			case other:
				throw 'reopen 0-arg should fail usage, got $other';
		}
		switch parser.parse(["reopen", "bd-1", "--force"]) {
			case UsageFailure(diag) if (UowGoStrings.contains(diagnosticMessage(diag), "unknown flag: --force")):
			case other:
				throw 'reopen --force should fail as unknown flag, got $other';
		}
		for (badForce in [
			["close", "bd-1", "-f=bad"],
			["close", "bd-1", "--force=bad"],
			["done", "bd-1", "-f=bad"],
			["done", "bd-1", "--force=bad"]
		]) {
			switch parser.parse(badForce) {
				case UsageFailure(diag) if (UowGoStrings.contains(diagnosticMessage(diag), 'for "-f, --force" flag')):
				case other:
					throw 'bad force bool on ${badForce.join(" ")} should cite "-f, --force", got $other';
			}
		}

		// 1b. Close reason validation (validation.on-close = error / warn / off).
		final emptyReasonErr = validateCloseReason("  Closed ");
		if (emptyReasonErr == null || !UowGoStrings.contains(emptyReasonErr, "empty or default"))
			throw 'default Closed reason should fail validation: $emptyReasonErr';
		final terseReasonErr = validateCloseReason("héllo");
		if (terseReasonErr != "close reason is terse (6 chars); aim for 20+ characters describing what was done")
			throw 'terse UTF-8 byte count mismatch: $terseReasonErr';
		if (validateCloseReason("Fixed the close-reason validation gate cleanly") != null)
			throw "valid 20+ byte close reason should pass validation";
		final warnErrs = collectCloseReasonValidationErrors("warn", ["Closed", "short", "A sufficiently descriptive close reason"]);
		if (warnErrs.length != 2)
			throw 'warn mode should collect all 2 reason errors, got ${warnErrs.length}';
		final errModeErrs = collectCloseReasonValidationErrors("error", ["Closed", "short"]);
		if (errModeErrs.length != 1)
			throw 'error mode should stop at first error, got ${errModeErrs.length}';
		if (collectCloseReasonValidationErrors("", ["Closed"]).length != 0)
			throw "empty validation.on-close mode must skip validation";

		// 2. Reason resolution (repeatable, done desire-path, reason-file conflict, count mismatch).
		switch resolveCloseReasons(true, [], "", "", "", false, "", ["bd-1", "all done"], _ -> Failure("unused"), s -> '"$s"') {
			case Success(res) if (res.args.length == 1 && res.args[0] == "bd-1" && res.reasons.length == 1 && res.reasons[0] == "all done"):
			case other:
				throw 'done desire-path failed: $other';
		}
		switch resolveCloseReasons(false, ["r1"], "", "", "", true, "reason.txt", ["bd-1"], _ -> Success("file"), s -> '"$s"') {
			case Failure(msg) if (UowGoStrings.contains(msg, "cannot specify both --reason-file")):
			case other:
				throw 'reason-file conflict failed: $other';
		}
		switch resolveCloseReasons(false, ["r1", "r2"], "", "", "", false, "", ["bd-1", "bd-2", "bd-3"], _ -> Failure("unused"), s -> '"$s"') {
			case Failure(msg) if (UowGoStrings.contains(msg, "got 2 close reasons for 3 issue IDs")):
			case other:
				throw 'reason count mismatch failed: $other';
		}

		// 3. Preflight close validators (template, pinned, assignee canonicalization, already-closed bypass).
		if (canonicalActor("gastown.mayor") != "gastown_mayor" || !actorMatches("gastown.mayor", "gastown__mayor"))
			throw "canonicalActor / actorMatches failed";
		final tplErr = validateIssueClosable("bd-1", true, false, "open", "", "alice", true);
		if (tplErr == null || !UowGoStrings.contains(tplErr, "cannot modify template bd-1"))
			throw 'template guard failed: $tplErr';
		final pinErr = validateIssueClosable("bd-1", false, true, "open", "", "alice", false);
		if (pinErr == null || !UowGoStrings.contains(pinErr, "cannot modify pinned issue bd-1"))
			throw 'pinned guard failed: $pinErr';
		if (validateIssueClosable("bd-1", false, true, "closed", "bob", "alice", false) != null)
			throw "already-closed idempotent re-close must bypass preflight validators";
		final ownerErr = validateIssueClosable("bd-1", false, false, "in_progress", "bob", "alice", false);
		if (ownerErr == null || !UowGoStrings.contains(ownerErr, 'assignee is "bob", actor is "alice"'))
			throw 'assignee guard failed: $ownerErr';
		if (validateIssueClosable("bd-1", false, false, "in_progress", "bob", "alice", true) != null)
			throw "force must override assignee guard";

		// 4. Last-touched fallback precedence & message formatting.
		if (allowLastTouchedFallback(_ -> "", false))
			throw "non-TTY fallback must be denied";
		if (!allowLastTouchedFallback(k -> k == "BD_LAST_TOUCHED_FALLBACK" ? "1" : "", false))
			throw "BD_LAST_TOUCHED_FALLBACK=1 must enable fallback";
		if (allowLastTouchedFallback(k -> k == "CI" ? "true" : "", true))
			throw "CI=true must deny fallback even on TTY";
		if (formatReopenNoOpMessage("bd-1", "open") != "bd-1 is already open")
			throw "reopen already-open message mismatch";
		if (formatReopenNoOpMessage("bd-1", "in_progress") != "bd-1 is not closed (status: in_progress); nothing to do")
			throw "reopen non-done message mismatch";
		if (formatCloseDirectRefusal("bd-1", CloseBlocked(["bd-0"]),
			"cannot close blocked issue: bd-1 is blocked by [bd-0]") != "cannot close blocked issue: bd-1 is blocked by [bd-0] (use --force to override)")
			throw "blocked refusal formatting mismatch";
		if (SqlCloseReopenWriter.formatCloseBatchCommitMessage(["bd-1", "bd-2"], 1) != "bd: close bd-1, bd-2")
			throw "durable commit message must omit ephemeral items";
		if (SqlCloseReopenWriter.formatCloseBatchCommitMessage([], 1) != "bd: close 1 ephemeral item")
			throw "single ephemeral commit message mismatch";
		if (SqlCloseReopenWriter.formatCloseBatchCommitMessage([], 2) != "bd: close 2 ephemeral items")
			throw "multi ephemeral commit message mismatch";

		// 5. SqlCloseReopenWriter.closeBatchInTx savepoint rollback on open-children refusal (0 commits).
		final openChild = openMock();
		openChild.mock.expectBegin();
		openChild.mock.expectQuery("SELECT status FROM issues WHERE id = \\?")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["status"])).addRow(...SqlTestValues.fromStrings(["open"])));
		openChild.mock.expectExec("SAVEPOINT issueops_close_checked_").result(okResult(0));
		openChild.mock.expectExec("REPLACE INTO local_metadata").result(okResult(1));
		openChild.mock.expectExec("REPLACE INTO local_metadata").result(okResult(1));
		openChild.mock.expectQuery("SELECT COUNT\\(DISTINCT dependency\\.issue_id\\) FROM dependencies").rows(countRows(2));
		openChild.mock.expectQuery("SELECT COUNT\\(DISTINCT dependency\\.issue_id\\) FROM wisp_dependencies").rows(countRows(0));
		openChild.mock.expectExec("ROLLBACK TO SAVEPOINT issueops_close_checked_").result(okResult(0));
		openChild.mock.expectExec("RELEASE SAVEPOINT issueops_close_checked_").result(okResult(0));
		openChild.mock.expectCommit();
		openChild.mock.expectClose();
		final rOpenChild = SqlUnitOfWorkRunner.runOnce(openChild.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCloseReopenWriter.closeBatchInTx(tx, [{issueId: "bd-parent", reason: "done"}], "alice", "", false, true));
		verifyMock(openChild);
		switch rOpenChild {
			case UoWCommitted(res, null, false)
				if (res.landedCount == 0
					&& res.outcomes.length == 1
					&& res.outcomes[0].openChildren == 2
					&& res.outcomes[0].refusalKind != null
					&& UowGoStrings.contains(res.outcomes[0].refusalMessage, "2 open child issue(s)")):
			case other:
				throw 'open children refusal unexpected: $other';
		}

		// 6. SqlCloseReopenWriter.reopenIssueInTx on non-done status is a clean no-op with 0 writes and 0 Dolt commits.
		final nonDone = openMock();
		nonDone.mock.expectBegin();
		nonDone.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		nonDone.mock.expectQuery("SELECT status FROM issues WHERE id = \\?")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["status"])).addRow(...SqlTestValues.fromStrings(["in_progress"])));
		nonDone.mock.expectCommit();
		nonDone.mock.expectClose();
		final rNonDone = SqlUnitOfWorkRunner.runOnce(nonDone.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCloseReopenWriter.reopenIssueInTx(tx, "bd-1", "retry", "alice", true, []));
		verifyMock(nonDone);
		switch rNonDone {
			case UoWCommitted(res, null, false) if (!res.changed && !res.alreadyOpen && res.currentStatus == "in_progress"):
			case other:
				throw 'non-done reopen no-op unexpected: $other';
		}

		// 7. SqlBlockedState.isBlockedInTx gives wisps-table status precedence on cross-table duplicate IDs.
		final wispWins = openMock();
		wispWins.mock.expectBegin();
		wispWins.mock.expectQuery("SELECT is_blocked FROM issues WHERE id = \\?").rows(countRows(1));
		wispWins.mock.expectQuery("SELECT COALESCE\\(depends_on_issue_id, depends_on_wisp_id, depends_on_external\\) AS depends_on_id, type FROM dependencies")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["depends_on_id", "type"])).addRow(...SqlTestValues.fromStrings(["bd-dup", "blocks"])));
		wispWins.mock.expectQuery("SELECT COALESCE\\(depends_on_issue_id, depends_on_wisp_id, depends_on_external\\) AS depends_on_id, type FROM wisp_dependencies")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["depends_on_id", "type"])));
		wispWins.mock.expectQuery("SELECT id, status FROM issues WHERE id IN")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["id", "status"])).addRow(...SqlTestValues.fromStrings(["bd-dup", "open"])));
		wispWins.mock.expectQuery("SELECT id, status FROM wisps WHERE id IN")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["id", "status"])).addRow(...SqlTestValues.fromStrings(["bd-dup", "closed"])));
		wispWins.mock.expectCommit();
		wispWins.mock.expectClose();
		final rWispWins = SqlUnitOfWorkRunner.runOnce(wispWins.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> switch SqlBlockedState.isBlockedInTx(tx, "bd-target") {
			case Blocked(blockers):
				TxCommit(blockers, "");
			case NotBlocked:
				TxAbort(StorageError, "expected Blocked([])");
			case IsBlockedError(message):
				TxAbort(StorageError, message);
		});
		verifyMock(wispWins);
		switch rWispWins {
			case UoWCommitted(blockers, null, false) if (blockers.length == 0):
			case other:
				throw 'wisps-wins blocked check should see 0 live blockers, got $other';
		}

		final expectEmptyAffected = (mock:UowMock) -> {
			mock.expectQuery("SELECT issue_id FROM dependencies WHERE depends_on_issue_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
			mock.expectQuery("SELECT issue_id FROM wisp_dependencies WHERE depends_on_issue_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
			mock.expectQuery("SELECT depends_on_issue_id, depends_on_wisp_id FROM dependencies WHERE issue_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["depends_on_issue_id", "depends_on_wisp_id"])));
			mock.expectQuery("SELECT issue_id FROM dependencies WHERE type = 'waits-for' AND depends_on_issue_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
			mock.expectQuery("SELECT issue_id FROM wisp_dependencies WHERE type = 'waits-for' AND depends_on_issue_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
			mock.expectQuery("SELECT issue_id FROM dependencies WHERE type = 'waits-for' AND depends_on_wisp_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
			mock.expectQuery("SELECT issue_id FROM wisp_dependencies WHERE type = 'waits-for' AND depends_on_wisp_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
			mock.expectQuery("SELECT issue_id FROM dependencies WHERE type = 'parent-child' AND depends_on_issue_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
			mock.expectQuery("SELECT issue_id FROM wisp_dependencies WHERE type = 'parent-child' AND depends_on_issue_id = \\?")
				.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["issue_id"])));
		};

		// 8. SqlCloseReopenWriter.reopenIssueInTx retries once on conditional miss when latest status is still done-category.
		final reopenRetry = openMock();
		reopenRetry.mock.expectBegin();
		reopenRetry.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		reopenRetry.mock.expectQuery("SELECT status FROM issues WHERE id = \\?")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["status"])).addRow(...SqlTestValues.fromStrings(["closed"])));
		expectEmptyAffected(reopenRetry.mock);
		// First UPDATE misses (0 rows affected); status concurrently changed to custom done-category "archived".
		reopenRetry.mock.expectExec("UPDATE issues SET status = 'open'").result(okResult(0));
		reopenRetry.mock.expectQuery("SELECT status FROM issues WHERE id = \\?")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["status"])).addRow(...SqlTestValues.fromStrings(["archived"])));
		reopenRetry.mock.expectQuery("SELECT name, category FROM custom_statuses")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["name", "category"])));
		reopenRetry.mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["value"])));
		// Single retry succeeds (1 row affected) and completes reopen without Dolt commit (commitNow=false).
		reopenRetry.mock.expectExec("UPDATE issues SET status = 'open'").result(okResult(1));
		reopenRetry.mock.expectExec("DELETE FROM leases WHERE issue_id = \\?").result(okResult(0));
		reopenRetry.mock.expectQuery("SELECT id FROM events WHERE issue_id = \\?").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		reopenRetry.mock.expectExec("INSERT INTO events").result(okResult(1));
		reopenRetry.mock.expectExec("UPDATE issues i SET i\\.is_blocked = 1").result(okResult(0));
		reopenRetry.mock.expectExec("UPDATE issues i SET i\\.is_blocked = 0").result(okResult(0));
		reopenRetry.mock.expectCommit();
		reopenRetry.mock.expectClose();
		final rReopenRetry = SqlUnitOfWorkRunner.runOnce(reopenRetry.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCloseReopenWriter.reopenIssueInTx(tx, "bd-1", "", "alice", false, ["archived:done"]));
		verifyMock(reopenRetry);
		switch rReopenRetry {
			case UoWCommitted(res, null, false) if (res.changed && res.currentStatus == "open"):
			case other:
				throw 'reopen conditional-miss retry should succeed on second UPDATE, got $other';
		}

		// 9. SqlCloseReopenWriter.reopenIssueInTx aborts after second conditional miss when still done-category.
		final reopenExhausted = openMock();
		reopenExhausted.mock.expectBegin();
		reopenExhausted.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["one"])));
		reopenExhausted.mock.expectQuery("SELECT status FROM issues WHERE id = \\?")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["status"])).addRow(...SqlTestValues.fromStrings(["closed"])));
		expectEmptyAffected(reopenExhausted.mock);
		reopenExhausted.mock.expectExec("UPDATE issues SET status = 'open'").result(okResult(0));
		reopenExhausted.mock.expectQuery("SELECT status FROM issues WHERE id = \\?")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["status"])).addRow(...SqlTestValues.fromStrings(["closed"])));
		reopenExhausted.mock.expectExec("UPDATE issues SET status = 'open'").result(okResult(0));
		reopenExhausted.mock.expectQuery("SELECT status FROM issues WHERE id = \\?")
			.rows(UowSqlMocks.rows(go.NativeStringSlice.fromArray(["status"])).addRow(...SqlTestValues.fromStrings(["closed"])));
		reopenExhausted.mock.expectRollback();
		reopenExhausted.mock.expectClose();
		final rReopenExhausted = SqlUnitOfWorkRunner.runOnce(reopenExhausted.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, tx -> SqlCloseReopenWriter.reopenIssueInTx(tx, "bd-1", "", "alice", false, []));
		verifyMock(reopenExhausted);
		switch rReopenExhausted {
			case UoWFailed(failure) if (UowGoStrings.contains(failure.message, "status changed concurrently")):
			case other:
				throw 'reopen second conditional miss should abort concurrently, got $other';
		}
	}

	/**
		Enforces ADR 0009 clause 5: `Commit` and `ExecContext` extern bindings exist
		ONLY in `src/beadshx/store/uow/SqlWriteBoundary.hx`, and ONLY files inside
		`src/beadshx/store/uow/` may reference `SqlWriteBoundary`.
	**/
	static function checkWriteBoundaryConfinement():Void {
		final srcRoot = FileSystem.exists("src/beadshx") ? "src" : "../../src";
		if (!FileSystem.exists(srcRoot))
			throw 'could not locate src root from ${Sys.getCwd()}';
		final violations = new Array<String>();
		walkHaxeFiles(srcRoot, path -> {
			final normalized = StringTools.replace(path, "\\", "/");
			final content = File.getContent(path);
			final isBoundary = StringTools.endsWith(normalized, "/store/uow/SqlWriteBoundary.hx");
			final isUowPkg = UowGoStrings.contains(normalized, "/store/uow/");
			if (!isBoundary) {
				if (UowGoStrings.contains(content, '@:go.name("Commit")'))
					violations.push('disallowed @:go.name("Commit") outside SqlWriteBoundary.hx: $normalized');
				if (UowGoStrings.contains(content, '@:go.name("ExecContext")'))
					violations.push('disallowed @:go.name("ExecContext") outside SqlWriteBoundary.hx: $normalized');
			}
			if (!isUowPkg && UowGoStrings.contains(content, "SqlWriteBoundary"))
				violations.push('disallowed SqlWriteBoundary reference outside beadshx.store.uow: $normalized');
		});
		if (violations.length > 0)
			throw violations.join("; ");
	}

	static function walkHaxeFiles(dir:String, visit:String->Void):Void {
		for (entry in FileSystem.readDirectory(dir)) {
			final full = Path.join([dir, entry]);
			if (FileSystem.isDirectory(full))
				walkHaxeFiles(full, visit);
			else if (StringTools.endsWith(entry, ".hx"))
				visit(full);
		}
	}
}

private final class UowNoopEnv implements EnvironmentPort {
	public function new() {}

	public function value(name:String):String {
		return "";
	}

	public function selectWorkspace(selection:WorkspaceSelection, use:DatabaseVariableUse):DatabaseVariableSelection {
		return DatabaseVariableSelection.NoVariable;
	}
}

private final class UowNoopJsonSetting implements JsonSettingPort {
	public function new() {}

	public function enabled(selection:WorkspaceSelection, use:DatabaseVariableUse):Bool {
		return false;
	}
}
