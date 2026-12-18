import SqlTestValues.DriverValue;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.ClaimRules;
import beadshx.store.SqlClaimWriter;
import beadshx.store.SqlReadyWorkReader.ReadyWorkFilter;
import beadshx.store.uow.SqlUnitOfWorkRunner;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock")
extern class ClaimSqlMocks {
	@:go.name("New") @:go.tupleReturn public static function create():ClaimMockConnection;
	@:go.name("NewRows") public static function rows(columns:go.NativeStringSlice):ClaimMockRows;
	@:go.name("NewResult") public static function result(lastInsertId:go.NativeInt64, rowsAffected:go.NativeInt64):beadshx.store.uow.SqlWriteBoundary.SqlResult;
}

class ClaimMockConnection {
	public final database:WriteDB;
	public final mock:ClaimMock;
	public final error:go.NativeError;

	public function new(database:WriteDB, mock:ClaimMock, error:go.NativeError) {
		this.database = database;
		this.mock = mock;
		this.error = error;
	}
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Sqlmock")
extern interface ClaimMock {
	@:go.name("ExpectBegin") public function expectBegin():ClaimExpectedBegin;
	@:go.name("ExpectQuery") public function expectQuery(query:String):ClaimExpectedQuery;
	@:go.name("ExpectExec") public function expectExec(query:String):ClaimExpectedExec;
	@:go.name("ExpectCommit") public function expectCommit():ClaimExpectedCommit;
	@:go.name("ExpectRollback") public function expectRollback():ClaimExpectedRollback;
	@:go.name("ExpectClose") public function expectClose():ClaimExpectedClose;
	@:go.name("ExpectationsWereMet") public function verify():go.NativeError;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedBegin")
extern class ClaimExpectedBegin {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):ClaimExpectedBegin;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedQuery")
extern class ClaimExpectedQuery {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):ClaimExpectedQuery;
	@:go.name("WillReturnRows") public function rows(rows:haxe.Rest<ClaimMockRows>):ClaimExpectedQuery;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedExec")
extern class ClaimExpectedExec {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):ClaimExpectedExec;
	@:go.name("WillReturnResult") public function result(result:beadshx.store.uow.SqlWriteBoundary.SqlResult):ClaimExpectedExec;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Rows")
extern class ClaimMockRows {
	@:go.name("AddRow") public function addRow(values:haxe.Rest<DriverValue>):ClaimMockRows;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedCommit")
extern class ClaimExpectedCommit {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):ClaimExpectedCommit;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedRollback")
extern class ClaimExpectedRollback {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):ClaimExpectedRollback;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedClose")
extern class ClaimExpectedClose {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):ClaimExpectedClose;
}

@:go.import("errors") extern class ClaimErrors {
	@:go.name("New") public static function create(message:String):go.NativeError;
}

/**
	Unit and sqlmock contract suite for BHX-M09-04 (`ClaimRules` + `SqlClaimWriter`).

	Proves actor identity equivalence, pool alias takeover, UTF-8 actor length
	validation, row_lock CAS contention, idempotent re-claim, 5-minute lease
	upsert/delete, derived-ID claimed/unclaimed events, wisp routing without
	leases or Dolt commits, mid-transaction rollback, and unclaim guards
	(--force, --if-assignee, --reason).
**/
@:goNative
class Main {
	static inline final SAMPLE_HASH = "0123456789abcdefghijklmnopqrstuv";
	static final failures = new Array<String>();

	static final ISSUE_COLUMNS = [
		"id",
		"content_hash",
		"title",
		"description",
		"design",
		"acceptance_criteria",
		"notes",
		"status",
		"priority",
		"issue_type",
		"assignee",
		"estimated_minutes",
		"created_at",
		"created_by",
		"owner",
		"updated_at",
		"started_at",
		"closed_at",
		"external_ref",
		"spec_id",
		"compaction_level",
		"compacted_at",
		"compacted_at_commit",
		"original_size",
		"source_repo",
		"close_reason",
		"closed_by_session",
		"sender",
		"ephemeral",
		"no_history",
		"wisp_type",
		"pinned",
		"is_template",
		"await_type",
		"await_id",
		"timeout_ns",
		"waiters",
		"mol_type",
		"event_kind",
		"actor",
		"target",
		"payload",
		"due_at",
		"defer_until",
		"work_type",
		"source_system",
		"metadata",
		"row_lock",
		"storage_class",
		"lease_expires_at",
		"heartbeat_at",
		"granted_node"
	];

	static function main():Void {
		record("claimRulesIdentityAndPools", checkClaimRulesIdentityAndPools);
		record("claimValidationRefusals", checkClaimValidationRefusals);
		record("durableClaimGrantsLeaseAndCommits", checkDurableClaimGrantsLeaseAndCommits);
		record("idempotentReclaimWithEquivalentActorSkipsWrite", checkIdempotentReclaimWithEquivalentActorSkipsWrite);
		record("claimPoolsTakeoverSucceeds", checkClaimPoolsTakeoverSucceeds);
		record("claimAlreadyHeldByAnotherActorRefuses", checkClaimAlreadyHeldByAnotherActorRefuses);
		record("claimCasRaceDetectsConcurrentWinner", checkClaimCasRaceDetectsConcurrentWinner);
		record("wispClaimSkipsLeaseAndDoltCommit", checkWispClaimSkipsLeaseAndDoltCommit);
		record("claimLeaseWriteFailureRollsBack", checkClaimLeaseWriteFailureRollsBack);
		record("durableUnclaimWithReasonAndIfAssignee", checkDurableUnclaimWithReasonAndIfAssignee);
		record("unclaimWrongActorAndIfAssigneeMismatchRefuse", checkUnclaimWrongActorAndIfAssigneeMismatchRefuse);
		record("unclaimClosedAndUnassignedRefuse", checkUnclaimClosedAndUnassignedRefuse);
		record("unclaimForceOverridesForeignHolder", checkUnclaimForceOverridesForeignHolder);
		record("unclaimNonReleasableStatusRefuses", checkUnclaimNonReleasableStatusRefuses);
		record("unclaimWispSkipsDoltCommit", checkUnclaimWispSkipsDoltCommit);

		if (failures.length > 0) {
			for (failure in failures)
				Sys.stderr().writeString('FAIL: $failure\n');
			Sys.exit(1);
		}
		Sys.stdout().writeString("claim_write contracts: PASS\n");
	}

	static function record(name:String, check:() -> Void):Void {
		try {
			check();
		} catch (error:haxe.Exception) {
			failures.push('$name: ${error.message}');
		}
	}

	static function assert(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function openMock():ClaimMockConnection {
		final opened = ClaimSqlMocks.create();
		if (opened.error != null)
			throw 'sqlmock.New failed: ${opened.error.text()}';
		return opened;
	}

	static function verifyMock(conn:ClaimMockConnection):Void {
		final err = conn.mock.verify();
		if (err != null)
			throw 'unmet sqlmock expectations: ${err.text()}';
	}

	static function int64Of(raw:String):go.NativeInt64 {
		return StrconvPkg.parseInt(raw, 10, 64).value1;
	}

	static function okResult(affected:Int):beadshx.store.uow.SqlWriteBoundary.SqlResult {
		return ClaimSqlMocks.result(int64Of("0"), int64Of('$affected'));
	}

	static function countRows(n:Int):ClaimMockRows {
		return ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["cnt"])).addRow(...SqlTestValues.fromStrings(['$n']));
	}

	static function hashRows(hash:String):ClaimMockRows {
		return ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["hash"])).addRow(...SqlTestValues.fromStrings([hash]));
	}

	static function emptyIssueRows():ClaimMockRows {
		return ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(ISSUE_COLUMNS));
	}

	static function singleIssueRow(id:String, title:String, status:String, assignee:String, rowLock:String, startedAt:Null<String>,
			leaseExpiresAt:Null<String>, heartbeatAt:Null<String>, ephemeral:Bool = false):ClaimMockRows {
		final values:Array<Null<String>> = [
			id, // id
			"hash123", // content_hash
			title, // title
			"", // description
			"", // design
			"", // acceptance_criteria
			"", // notes
			status, // status
			"2", // priority
			"task", // issue_type
			assignee, // assignee
			null, // estimated_minutes
			"2026-08-20 10:00:00", // created_at
			"creator", // created_by
			"", // owner
			"2026-08-20 10:00:00", // updated_at
			startedAt, // started_at
			null, // closed_at
			null, // external_ref
			"", // spec_id
			"0", // compaction_level
			null, // compacted_at
			null, // compacted_at_commit
			"0", // original_size
			"", // source_repo
			"", // close_reason
			"", // closed_by_session
			"", // sender
			ephemeral ? "1" : "0", // ephemeral
			"0", // no_history
			"", // wisp_type
			"0", // pinned
			"0", // is_template
			"", // await_type
			"", // await_id
			"0", // timeout_ns
			"", // waiters
			"", // mol_type
			"", // event_kind
			"", // actor
			"", // target
			"", // payload
			null, // due_at
			null, // defer_until
			"", // work_type
			"", // source_system
			null, // metadata
			rowLock, // row_lock
			"", // storage_class
			leaseExpiresAt, // lease_expires_at
			heartbeatAt, // heartbeat_at
			null // granted_node
		];
		return ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(ISSUE_COLUMNS)).addRow(...SqlTestValues.fromStrings(values));
	}

	static function expectLoadDurable(mock:ClaimMock, id:String, title:String, status:String, assignee:String, rowLock:String, startedAt:Null<String> = null,
			leaseExpiresAt:Null<String> = null, heartbeatAt:Null<String> = null):Void {
		mock.expectQuery("SELECT .* FROM wisps LEFT JOIN leases").rows(emptyIssueRows());
		mock.expectQuery("SELECT .* FROM issues LEFT JOIN leases")
			.rows(singleIssueRow(id, title, status, assignee, rowLock, startedAt, leaseExpiresAt, heartbeatAt, false));
		mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])));
	}

	static function expectLoadWisp(mock:ClaimMock, id:String, title:String, status:String, assignee:String, rowLock:String,
			startedAt:Null<String> = null):Void {
		mock.expectQuery("SELECT .* FROM wisps LEFT JOIN leases").rows(singleIssueRow(id, title, status, assignee, rowLock, startedAt, null, null, true));
		mock.expectQuery("SELECT label FROM wisp_labels WHERE issue_id = \\? ORDER BY label")
			.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["label"])));
	}

	static function expectClaimConfig(mock:ClaimMock, poolsRaw:String = ""):Void {
		mock.expectQuery("SELECT name, category FROM custom_statuses ORDER BY name")
			.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["name", "category"])));
		mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["value"])));
		if (poolsRaw == "")
			mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["value"])));
		else
			mock.expectQuery("SELECT value FROM config WHERE `key` = \\?")
				.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["value"])).addRow(...SqlTestValues.fromStrings([poolsRaw])));
	}

	static function fixedNow():beadshx.nativeextern.time.Time {
		return TimePkg.parse("2006-01-02T15:04:05Z", "2026-08-21T12:00:00Z").value1;
	}

	static function checkClaimRulesIdentityAndPools():Void {
		assert(ClaimRules.canonicalActor("gastown/crew/max.1-a__b") == "gastown/crew/max_1_a_b", "canonicalActor separator folding");
		assert(ClaimRules.actorMatches("gastown.crew-alice", "gastown_crew_alice"), "actorMatches Gas Town equivalence");
		assert(!ClaimRules.actorMatches("", "alice"), "actorMatches rejects empty");
		assert(!ClaimRules.actorMatches("alice", "bob"), "actorMatches rejects distinct actors");

		final pools = ClaimRules.parseClaimPools(" polecats , crew , , ");
		assert(pools.length == 2, 'expected 2 trimmed pools, got ${pools.length}');
		assert(ClaimRules.isPoolAssignee("polecats", pools), "exact-string pool match");
		assert(!ClaimRules.isPoolAssignee("POLECATS", pools), "case-sensitive pool mismatch");
		assert(!ClaimRules.isPoolAssignee("alice", pools), "non-pool rejected");

		final ok255 = StringTools.rpad("", "a", 255);
		assert(ClaimRules.checkActorLength(ok255) == null, "255 ASCII runes accepted");
		assert(ClaimRules.checkActorLength(ok255 + "b") != null, "256 ASCII runes rejected");
		// 255 multi-byte runes ("é" is 2 UTF-8 bytes) must be accepted; 256 rejected.
		final buf255 = new StringBuf();
		for (_ in 0...255)
			buf255.add("é");
		assert(ClaimRules.checkActorLength(buf255.toString()) == null, "255 UTF-8 runes accepted");
		assert(ClaimRules.checkActorLength(buf255.toString() + "é") != null, "256 UTF-8 runes rejected");

		assert(ClaimRules.formatAutoCommitMessage("unclaim", "alice", []) == "bd: unclaim (auto-commit) by alice", "unclaim auto-commit msg");
		assert(ClaimRules.formatAutoCommitMessage("update", "bob", ["bd-1", "bd-2"]) == "bd: update (auto-commit) by bob [bd-1, bd-2]",
			"update auto-commit msg");
	}

	static function checkClaimValidationRefusals():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		conn.mock.expectRollback();
		conn.mock.expectClose();
		final r1 = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-1", "", "", true));
		verifyMock(conn);
		switch r1 {
			case UoWFailed(f) if (f.kind == ValidationFailed):
			case other:
				throw 'empty actor unexpected: $other';
		}

		final conn2 = openMock();
		conn2.mock.expectBegin();
		conn2.mock.expectRollback();
		conn2.mock.expectClose();
		final r2 = SqlUnitOfWorkRunner.runOnce(conn2.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-1", "alice", false, "", "", true));
		verifyMock(conn2);
		switch r2 {
			case UoWFailed(f) if (f.kind == ValidationFailed && f.message.indexOf("must not be empty") >= 0):
			case other:
				throw 'empty expectedAssignee unexpected: $other';
		}
	}

	static function checkDurableClaimGrantsLeaseAndCommits():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-1", "First task", "open", "", "11");
		expectClaimConfig(conn.mock, "");
		conn.mock.expectExec("UPDATE issues SET assignee = \\?, status = 'in_progress'").result(okResult(1));
		conn.mock.expectExec("INSERT INTO leases").result(okResult(1));
		conn.mock.expectQuery("SELECT id FROM events WHERE").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		conn.mock.expectExec("INSERT INTO events").result(okResult(1));
		expectLoadDurable(conn.mock, "bd-1", "First task", "in_progress", "alice", "99");
		conn.mock.expectCommit();
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(2));
		conn.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		conn.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(2));
		conn.mock.expectQuery("CALL DOLT_COMMIT").rows(hashRows(SAMPLE_HASH));
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-1", "alice", "node-1", true, null, fixedNow(), "99"));
		verifyMock(conn);
		switch res {
			case UoWCommitted(out, rev, true)
				if (out.changed && !out.isWisp && out.issue.assignee == "alice" && out.issue.status == "in_progress" && rev != null
					&& rev.toString() == SAMPLE_HASH):
			case other:
				throw 'durable claim unexpected: $other';
		}
	}

	static function checkIdempotentReclaimWithEquivalentActorSkipsWrite():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-1", "Task", "in_progress", "gastown.crew-alice", "42");
		expectClaimConfig(conn.mock, "");
		conn.mock.expectExec("UPDATE issues SET assignee = \\?, status = 'in_progress'").result(okResult(0));
		conn.mock.expectQuery("SELECT assignee, status FROM issues WHERE id = \\?")
			.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["assignee", "status"]))
				.addRow(...SqlTestValues.fromStrings(["gastown.crew-alice", "in_progress"])));
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-1", "gastown_crew_alice", "", true, null, fixedNow(), "77"));
		verifyMock(conn);
		switch res {
			case UoWCommitted(out, null, false) if (!out.changed && out.issue.status == "in_progress"):
			case other:
				throw 'idempotent reclaim unexpected: $other';
		}
	}

	static function checkClaimPoolsTakeoverSucceeds():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-2", "Pooled task", "open", "polecats", "5");
		expectClaimConfig(conn.mock, "polecats,crew");
		conn.mock.expectExec("UPDATE issues SET assignee = \\?, status = 'in_progress'").result(okResult(1));
		conn.mock.expectExec("INSERT INTO leases").result(okResult(1));
		conn.mock.expectQuery("SELECT id FROM events WHERE").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		conn.mock.expectExec("INSERT INTO events").result(okResult(1));
		expectLoadDurable(conn.mock, "bd-2", "Pooled task", "in_progress", "alice", "88");
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-2", "alice", "", false, null, fixedNow(), "88"));
		verifyMock(conn);
		switch res {
			case UoWCommitted(out, null, false) if (out.changed && out.issue.assignee == "alice"):
			case other:
				throw 'pool takeover unexpected: $other';
		}
	}

	static function checkClaimAlreadyHeldByAnotherActorRefuses():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-3", "Held task", "in_progress", "bob", "7");
		expectClaimConfig(conn.mock, "");
		conn.mock.expectQuery("SELECT assignee, status FROM issues WHERE id = \\?")
			.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["assignee", "status"])).addRow(...SqlTestValues.fromStrings(["bob", "in_progress"])));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-3", "alice", "", true, null, fixedNow(), "99"));
		verifyMock(conn);
		switch res {
			case UoWFailed(f) if (f.kind == CallbackFailed && f.message == "issue already claimed by bob"):
			case other:
				throw 'already claimed refusal unexpected: $other';
		}
	}

	static function checkClaimCasRaceDetectsConcurrentWinner():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-4", "Race task", "open", "", "12");
		expectClaimConfig(conn.mock, "");
		// Concurrent writer beat our row_lock=12 CAS: 0 rows affected!
		conn.mock.expectExec("UPDATE issues SET assignee = \\?, status = 'in_progress'").result(okResult(0));
		conn.mock.expectQuery("SELECT assignee, status FROM issues WHERE id = \\?")
			.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["assignee", "status"]))
				.addRow(...SqlTestValues.fromStrings(["worker-b", "in_progress"])));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-4", "worker-a", "", true, null, fixedNow(), "55"));
		verifyMock(conn);
		switch res {
			case UoWFailed(f) if (f.kind == CallbackFailed && f.message == "issue already claimed by worker-b"):
			case other:
				throw 'CAS race unexpected: $other';
		}
	}

	static function checkWispClaimSkipsLeaseAndDoltCommit():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadWisp(conn.mock, "bd-wisp-1", "Wisp task", "open", "", "3");
		expectClaimConfig(conn.mock, "");
		conn.mock.expectExec("UPDATE wisps SET assignee = \\?, status = 'in_progress'").result(okResult(1));
		conn.mock.expectQuery("SELECT id FROM wisp_events WHERE").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		conn.mock.expectExec("INSERT INTO wisp_events").result(okResult(1));
		expectLoadWisp(conn.mock, "bd-wisp-1", "Wisp task", "in_progress", "alice", "66");
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-wisp-1", "alice", "", true, null, fixedNow(), "66"));
		verifyMock(conn);
		switch res {
			case UoWCommitted(out, null, false) if (out.changed && out.isWisp && out.issue.assignee == "alice"):
			case other:
				throw 'wisp claim unexpected: $other';
		}
	}

	static function checkClaimLeaseWriteFailureRollsBack():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-5", "Fault task", "open", "", "1");
		expectClaimConfig(conn.mock, "");
		conn.mock.expectExec("UPDATE issues SET assignee = \\?, status = 'in_progress'").result(okResult(1));
		conn.mock.expectExec("INSERT INTO leases").fail(ClaimErrors.create("injected lease failure"));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.claimIssueInTx(tx, "bd-5", "alice", "", true, null, fixedNow(), "2"));
		verifyMock(conn);
		switch res {
			case UoWFailed(f) if (f.kind == StorageError && f.message.indexOf("injected lease failure") >= 0):
			case other:
				throw 'lease failure rollback unexpected: $other';
		}
	}

	static function checkDurableUnclaimWithReasonAndIfAssignee():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-6", "Claimed task", "in_progress", "gastown.crew-alice", "20");
		conn.mock.expectExec("UPDATE issues SET assignee = '', status = 'open'").result(okResult(1));
		conn.mock.expectExec("DELETE FROM leases WHERE issue_id = \\?").result(okResult(1));
		conn.mock.expectQuery("SELECT id FROM events WHERE").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		conn.mock.expectExec("INSERT INTO events").result(okResult(1));
		conn.mock.expectQuery("SELECT MAX\\(created_at\\) FROM comments")
			.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["m"])).addRow(...SqlTestValues.fromStrings([null])));
		conn.mock.expectQuery("SELECT id FROM comments WHERE issue_id = \\?").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		conn.mock.expectExec("INSERT INTO comments").result(okResult(1));
		expectLoadDurable(conn.mock, "bd-6", "Claimed task", "open", "", "21");
		conn.mock.expectCommit();
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(countRows(3));
		conn.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		conn.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		conn.mock.expectExec("CALL DOLT_ADD").result(okResult(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(countRows(3));
		conn.mock.expectQuery("CALL DOLT_COMMIT").rows(hashRows(SAMPLE_HASH));
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-6", "supervisor", false, "gastown_crew_alice", "Agent crashed", true, fixedNow(), "21"));
		verifyMock(conn);
		switch res {
			case UoWCommitted(out, rev, true)
				if (!out.isWisp && out.issue.status == "open" && out.issue.assignee == "" && rev != null && rev.toString() == SAMPLE_HASH):
			case other:
				throw 'durable unclaim unexpected: $other';
		}
	}

	static function checkUnclaimWrongActorAndIfAssigneeMismatchRefuse():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-7", "Held", "in_progress", "bob", "9");
		conn.mock.expectRollback();
		conn.mock.expectClose();
		final r1 = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-7", "alice", false, null, "", true, fixedNow(), "10"));
		verifyMock(conn);
		switch r1 {
			case UoWFailed(f)
				if (f.kind == CallbackFailed
					&& f.message.indexOf("issue claimed by a different actor") >= 0
					&& f.message.indexOf("--force") >= 0):
			case other:
				throw 'wrong actor unclaim unexpected: $other';
		}

		final conn2 = openMock();
		conn2.mock.expectBegin();
		expectLoadDurable(conn2.mock, "bd-7", "Held", "in_progress", "bob", "9");
		conn2.mock.expectRollback();
		conn2.mock.expectClose();
		final r2 = SqlUnitOfWorkRunner.runOnce(conn2.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-7", "supervisor", false, "alice", "", true, fixedNow(), "10"));
		verifyMock(conn2);
		switch r2 {
			case UoWFailed(f) if (f.kind == CallbackFailed && f.message == 'assignee mismatch: bd-7 is held by "bob", expected "alice"'):
			case other:
				throw 'if-assignee mismatch unexpected: $other';
		}
	}

	static function checkUnclaimClosedAndUnassignedRefuse():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-8", "Done", "closed", "alice", "1");
		conn.mock.expectRollback();
		conn.mock.expectClose();
		final r1 = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-8", "alice", false, null, "", true, fixedNow(), "2"));
		verifyMock(conn);
		switch r1 {
			case UoWFailed(f) if (f.kind == ValidationFailed && f.message == "cannot unclaim closed issue bd-8"):
			case other:
				throw 'closed unclaim unexpected: $other';
		}

		final conn2 = openMock();
		conn2.mock.expectBegin();
		expectLoadDurable(conn2.mock, "bd-9", "Open", "open", "", "1");
		conn2.mock.expectRollback();
		conn2.mock.expectClose();
		final r2 = SqlUnitOfWorkRunner.runOnce(conn2.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-9", "alice", false, null, "", true, fixedNow(), "2"));
		verifyMock(conn2);
		switch r2 {
			case UoWFailed(f) if (f.kind == ValidationFailed && f.message == "issue bd-9 is not assigned"):
			case other:
				throw 'unassigned unclaim unexpected: $other';
		}
	}

	static function checkUnclaimForceOverridesForeignHolder():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-10", "Abandoned", "in_progress", "bob", "31");
		conn.mock.expectExec("UPDATE issues SET assignee = '', status = 'open'").result(okResult(1));
		conn.mock.expectExec("DELETE FROM leases WHERE issue_id = \\?").result(okResult(1));
		conn.mock.expectQuery("SELECT id FROM events WHERE").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		conn.mock.expectExec("INSERT INTO events").result(okResult(1));
		expectLoadDurable(conn.mock, "bd-10", "Abandoned", "open", "", "32");
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-10", "reaper", true, null, "", false, fixedNow(), "32"));
		verifyMock(conn);
		switch res {
			case UoWCommitted(out, null, false) if (out.issue.assignee == "" && out.issue.status == "open"):
			case other:
				throw 'force unclaim unexpected: $other';
		}
	}

	static function checkUnclaimNonReleasableStatusRefuses():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadDurable(conn.mock, "bd-11", "Blocked task", "blocked", "alice", "51");
		conn.mock.expectExec("UPDATE issues SET assignee = '', status = 'open'").result(okResult(0));
		conn.mock.expectQuery("SELECT assignee, status FROM issues WHERE id = \\?")
			.rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["assignee", "status"])).addRow(...SqlTestValues.fromStrings(["alice", "blocked"])));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-11", "alice", false, null, "", true, fixedNow(), "52"));
		verifyMock(conn);
		switch res {
			case UoWFailed(f) if (f.kind == CallbackFailed && f.message == "failed to unclaim issue bd-11: no matching row"):
			case other:
				throw 'non-releasable status unclaim unexpected: $other';
		}
	}

	static function checkUnclaimWispSkipsDoltCommit():Void {
		final conn = openMock();
		conn.mock.expectBegin();
		expectLoadWisp(conn.mock, "bd-wisp-2", "Wisp", "in_progress", "alice", "41");
		conn.mock.expectExec("UPDATE wisps SET assignee = '', status = 'open'").result(okResult(1));
		conn.mock.expectExec("DELETE FROM leases WHERE issue_id = \\?").result(okResult(0));
		conn.mock.expectQuery("SELECT id FROM wisp_events WHERE").rows(ClaimSqlMocks.rows(go.NativeStringSlice.fromArray(["id"])));
		conn.mock.expectExec("INSERT INTO wisp_events").result(okResult(1));
		expectLoadWisp(conn.mock, "bd-wisp-2", "Wisp", "open", "", "42");
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final res = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, "bd-wisp-2", "alice", false, null, "", true, fixedNow(), "42"));
		verifyMock(conn);
		switch res {
			case UoWCommitted(out, null, false) if (out.isWisp && out.issue.assignee == "" && out.issue.status == "open"):
			case other:
				throw 'wisp unclaim unexpected: $other';
		}
	}
}
