import SqlTestValues.DriverValue;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CreateRules;
import beadshx.store.CreateRules.CreateBatchRequest;
import beadshx.store.CreateRules.CreateIssueInput;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.OptionalInt;
import beadshx.store.SqlCreateWriter;
import beadshx.store.uow.SqlUnitOfWorkRunner;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.timeparsing.TimeParsing;
import haxe.Int64;

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock")
extern class CreateSqlMocks {
	@:go.name("New") @:go.tupleReturn public static function create():CreateMockConnection;
	@:go.name("NewRows") public static function rows(columns:go.NativeStringSlice):CreateMockRows;
	@:go.name("NewResult") public static function result(lastInsertId:go.NativeInt64, rowsAffected:go.NativeInt64):beadshx.store.uow.SqlWriteBoundary.SqlResult;
}

class CreateMockConnection {
	public final database:WriteDB;
	public final mock:CreateMock;
	public final error:go.NativeError;

	public function new(database:WriteDB, mock:CreateMock, error:go.NativeError) {
		this.database = database;
		this.mock = mock;
		this.error = error;
	}
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Sqlmock")
extern interface CreateMock {
	@:go.name("ExpectBegin") public function expectBegin():CreateExpectedBegin;
	@:go.name("ExpectQuery") public function expectQuery(query:String):CreateExpectedQuery;
	@:go.name("ExpectExec") public function expectExec(query:String):CreateExpectedExec;
	@:go.name("ExpectCommit") public function expectCommit():CreateExpectedCommit;
	@:go.name("ExpectRollback") public function expectRollback():CreateExpectedRollback;
	@:go.name("ExpectClose") public function expectClose():CreateExpectedClose;
	@:go.name("ExpectationsWereMet") public function verify():go.NativeError;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedBegin")
extern class CreateExpectedBegin {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CreateExpectedBegin;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedQuery")
extern class CreateExpectedQuery {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CreateExpectedQuery;
	@:go.name("WillReturnRows") public function rows(rows:haxe.Rest<CreateMockRows>):CreateExpectedQuery;
	@:go.name("WithArgs") public function withArgs(args:haxe.Rest<DriverValue>):CreateExpectedQuery;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedExec")
extern class CreateExpectedExec {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CreateExpectedExec;
	@:go.name("WillReturnResult") public function result(result:beadshx.store.uow.SqlWriteBoundary.SqlResult):CreateExpectedExec;
	@:go.name("WithArgs") public function withArgs(args:haxe.Rest<DriverValue>):CreateExpectedExec;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Rows")
extern class CreateMockRows {
	@:go.name("AddRow") public function addRow(values:haxe.Rest<DriverValue>):CreateMockRows;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedCommit")
extern class CreateExpectedCommit {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CreateExpectedCommit;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedRollback")
extern class CreateExpectedRollback {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CreateExpectedRollback;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedClose")
extern class CreateExpectedClose {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CreateExpectedClose;
}

@:go.import("errors") extern class CreateErrors {
	@:go.name("New") public static function create(message:String):go.NativeError;
}

/**
	Contract suite for BHX-M09-02 (`CreateRules` + `SqlCreateWriter`):
	verifies upstream byte-for-byte hash/content-hash/adaptive-length parity,
	pure create & markdown parsing rules, validation & rollback contracts,
	explicit durable create + selective Dolt commit, duplicate/cross-table
	collision rejection, wisp routing, deferred batch mode, mid-tx failure
	rollback, and atomic batch rollback.
**/
@:goNative
class Main {
	static inline final SAMPLE_HASH = "0123456789abcdefghijklmnopqrstuv";
	static final failures = new Array<String>();

	static function main():Void {
		record("hashIdMatchesUpstreamVectors", checkHashIdMatchesUpstreamVectors);
		record("adaptiveLengthMatchesUpstreamVectors", checkAdaptiveLengthMatchesUpstreamVectors);
		record("contentHashMatchesUpstreamVectors", checkContentHashMatchesUpstreamVectors);
		record("pureCreateRulesAndMarkdownParsing", checkPureCreateRulesAndMarkdownParsing);
		record("validationFailuresRollBack", checkValidationFailuresRollBack);
		record("durableExplicitCreateWithLabelsAndCommit", checkDurableExplicitCreateWithLabelsAndCommit);
		record("duplicateAndCrossTableCollisionRollBack", checkDuplicateAndCrossTableCollisionRollBack);
		record("wispCreateSkipsDoltCommit", checkWispCreateSkipsDoltCommit);
		record("batchDeferredSkipsDoltCommit", checkBatchDeferredSkipsDoltCommit);
		record("midTxErrorRollsBackAtomically", checkMidTxErrorRollsBackAtomically);
		record("batchCreateRollsBackOnSecondItemFailure", checkBatchCreateRollsBackOnSecondItemFailure);
		record("parseCreateDateTimeUsesLocalDisplay", checkParseCreateDateTimeUsesLocalDisplay);

		if (failures.length > 0) {
			for (failure in failures)
				Sys.stderr().writeString('FAIL: $failure\n');
			Sys.exit(1);
		}
		Sys.println("create_write contracts: all 12 checks passed");
	}

	static function record(name:String, test:() -> Void):Void {
		try {
			test();
		} catch (error:Dynamic) {
			failures.push('$name: $error');
		}
	}

	static function assertTrue(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}

	static function assertEquals<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw '$label: got "$actual", want "$expected"';
	}

	static function parseUtc(value:String):Time {
		final parsed = TimePkg.parse("2006-01-02T15:04:05.999999999Z", value);
		assertTrue(parsed.value2 == null, 'parseUtc($value) failed');
		return parsed.value1.utc();
	}

	static function baseIssue(id:String, title:String, ?labels:Array<String>, ephemeral:Bool = false):CreateIssueInput {
		return {
			id: id,
			title: title,
			description: "",
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "open",
			priority: 2,
			issueType: "task",
			assignee: "",
			owner: "owner@example.com",
			estimatedMinutes: IntAbsent,
			createdBy: "alice",
			externalRef: null,
			sourceRepo: "",
			sourceSystem: "",
			metadata: null,
			labels: labels != null ? labels : [],
			ephemeral: ephemeral,
			noHistory: false,
			storageClass: "",
			wispType: "",
			molType: "",
			eventKind: "",
			actor: "",
			target: "",
			payload: "",
			dueAt: null,
			deferUntil: null,
			idPrefix: "",
			prefixOverride: ""
		};
	}

	static function baseRequest(issue:CreateIssueInput, ?actor:String):CreateIssueRequest {
		return {
			actor: actor != null ? actor : "alice",
			issue: issue,
			parentId: "",
			inheritLabelsFromParent: false,
			dependencies: [],
			waitsFor: null,
			forceIdPrefix: false,
			idPrefixOverride: "",
			yamlCustomStatuses: [],
			yamlCustomTypes: [],
			yamlInfraTypes: []
		};
	}

	static function singleStringRows(col:String, ?value:String):CreateMockRows {
		final rows = CreateSqlMocks.rows(go.NativeStringSlice.fromArray([col]));
		if (value != null)
			rows.addRow(...SqlTestValues.fromStrings([value]));
		return rows;
	}

	static function singleCountRows(count:Int):CreateMockRows {
		final rows = CreateSqlMocks.rows(go.NativeStringSlice.fromArray(["COUNT(*)"]));
		rows.addRow(...SqlTestValues.fromStrings([Std.string(count)]));
		return rows;
	}

	static function hydratedIssueRows(id:String, title:String, contentHash:String, createdAt:String, ephemeral:Bool):CreateMockRows {
		final cols = [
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
		final rows = CreateSqlMocks.rows(go.NativeStringSlice.fromArray(cols));
		rows.addRow(...SqlTestValues.fromStrings([
			id,
			contentHash,
			title,
			"",
			"",
			"",
			"",
			"open",
			"2",
			"task",
			null,
			null,
			createdAt,
			"alice",
			"owner@example.com",
			createdAt,
			null,
			null,
			null,
			"",
			"0",
			null,
			null,
			null,
			"",
			"",
			"",
			"",
			ephemeral ? "1" : "0",
			"0",
			"",
			"0",
			"0",
			"",
			"",
			"0",
			"",
			"",
			"",
			"",
			"",
			"",
			null,
			null,
			"",
			"",
			"{}",
			"1775044800",
			null,
			null,
			null,
			null
		]));
		return rows;
	}

	static function expectConfigLoads(mock:CreateMock, prefix:String):Void {
		mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(singleStringRows("value", prefix));
		mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(singleStringRows("value"));
		mock.expectQuery("SELECT name FROM custom_statuses ORDER BY name").rows(singleStringRows("name"));
		mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(singleStringRows("value"));
		mock.expectQuery("SELECT name FROM custom_types ORDER BY name").rows(singleStringRows("name"));
		mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(singleStringRows("value"));
		mock.expectQuery("SELECT value FROM config WHERE `key` = \\?").rows(singleStringRows("value"));
	}

	static function execResult(rowsAffected:Int):beadshx.store.uow.SqlWriteBoundary.SqlResult {
		return CreateSqlMocks.result(StrconvPkg.parseInt("0", 10, 64).value1, StrconvPkg.parseInt(Std.string(rowsAffected), 10, 64).value1);
	}

	static function expectDoltCommit(mock:CreateMock, tables:Array<String>, message:String):Void {
		mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(singleCountRows(1));
		for (table in tables)
			mock.expectExec("CALL DOLT_ADD\\(\\?\\)").withArgs(...SqlTestValues.fromStrings([table])).result(execResult(0));
		mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(singleCountRows(1));
		final commitRows = CreateSqlMocks.rows(go.NativeStringSlice.fromArray(["hash"]));
		commitRows.addRow(...SqlTestValues.fromStrings([SAMPLE_HASH]));
		mock.expectQuery("CALL DOLT_COMMIT\\('-m', \\?, '--author', \\?\\)")
			.withArgs(...SqlTestValues.fromStrings([message, SqlUnitOfWorkRunner.COMMIT_AUTHOR]))
			.rows(commitRows);
	}

	static function checkHashIdMatchesUpstreamVectors():Void {
		// 2026-04-01T12:00:00.123456789Z in Unix nanoseconds.
		final ts = parseUtc("2026-04-01T12:00:00.123456789Z");
		final secs = Int64.parseString(beadshx.store.NativeIntegers.fromInt64(ts.unix()).wireValue());
		final nanos = Int64.add(Int64.mul(secs, Int64.ofInt(1000000000)), Int64.ofInt(ts.nanosecond()));

		assertEquals(CreateRules.generateHashId("bd", "Fix café parser", "Details here", "alice", nanos, 3, 0), "bd-3id", "hash len=3");
		assertEquals(CreateRules.generateHashId("bd", "Fix café parser", "Details here", "alice", nanos, 4, 0), "bd-syo7", "hash len=4");
		assertEquals(CreateRules.generateHashId("bd", "Fix café parser", "Details here", "alice", nanos, 5, 0), "bd-hyk7f", "hash len=5");
		assertEquals(CreateRules.generateHashId("bd", "Fix café parser", "Details here", "alice", nanos, 6, 0), "bd-jhyk7f", "hash len=6");
		assertEquals(CreateRules.generateHashId("bd", "Fix café parser", "Details here", "alice", nanos, 7, 0), "bd-ynprowd", "hash len=7");
		assertEquals(CreateRules.generateHashId("bd", "Fix café parser", "Details here", "alice", nanos, 8, 0), "bd-aynprowd", "hash len=8");
		assertEquals(CreateRules.generateHashId("bd", "Fix café parser", "Details here", "alice", nanos, 4, 3), "bd-jfqt", "hash len=4 nonce=3");
	}

	static function checkAdaptiveLengthMatchesUpstreamVectors():Void {
		assertEquals(CreateRules.computeAdaptiveLength(0, 3, 8, 0.25), 3, "n=0");
		assertEquals(CreateRules.computeAdaptiveLength(10, 3, 8, 0.25), 3, "n=10");
		assertEquals(CreateRules.computeAdaptiveLength(100, 3, 8, 0.25), 3, "n=100");
		assertEquals(CreateRules.computeAdaptiveLength(500, 3, 8, 0.25), 4, "n=500");
		assertEquals(CreateRules.computeAdaptiveLength(2000, 3, 8, 0.25), 5, "n=2000");
		assertEquals(CreateRules.computeAdaptiveLength(15000, 3, 8, 0.25), 6, "n=15000");
		assertEquals(CreateRules.computeAdaptiveLength(100000, 3, 8, 0.25), 7, "n=100000");
	}

	static function checkContentHashMatchesUpstreamVectors():Void {
		final minimal:CreateIssueInput = {
			id: "",
			title: "Hello world",
			description: "",
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "open",
			priority: 2,
			issueType: "task",
			assignee: "",
			owner: "",
			estimatedMinutes: IntAbsent,
			createdBy: "alice",
			externalRef: null,
			sourceRepo: "",
			sourceSystem: "",
			metadata: null,
			labels: [],
			ephemeral: false,
			noHistory: false,
			storageClass: "",
			wispType: "",
			molType: "",
			eventKind: "",
			actor: "",
			target: "",
			payload: "",
			dueAt: null,
			deferUntil: null,
			idPrefix: "",
			prefixOverride: ""
		};
		assertEquals(CreateRules.computeContentHash(minimal, "open"), "518255b64be0571e5d4783ab6e5d73fc26463a0dcb74c3a98651d6c210b3681c",
			"minimal content hash");

		final rich:CreateIssueInput = {
			id: "",
			title: "Rich issue — café",
			description: "Line 1\nLine 2",
			design: "Design note",
			acceptanceCriteria: "- passes",
			notes: "Extra note",
			specId: "spec-9",
			status: "deferred",
			priority: 1,
			issueType: "feature",
			assignee: "bob",
			owner: "owner@example.com",
			estimatedMinutes: IntAbsent,
			createdBy: "alice",
			externalRef: "gh-42",
			sourceRepo: "",
			sourceSystem: "",
			metadata: '{"k":"v"}',
			labels: [],
			ephemeral: false,
			noHistory: false,
			storageClass: "",
			wispType: "",
			molType: "work",
			eventKind: "patrol.muted",
			actor: "agent:1",
			target: "bd-1",
			payload: '{"ok":true}',
			dueAt: null,
			deferUntil: null,
			idPrefix: "",
			prefixOverride: ""
		};
		assertEquals(CreateRules.computeContentHash(rich, "deferred"), "c8cc4654914a305242bdfc8f80e8321fb23b6e9d6de8fd71b834a520365e7a69", "rich content hash");
	}

	static function checkPureCreateRulesAndMarkdownParsing():Void {
		assertEquals(CreateRules.validateIssueIdPrefix("test-1", "test", ""), null, "matching prefix");
		assertEquals(CreateRules.validateIssueIdPrefix("alt-1", "test", "alt,other"), null, "allowed prefix");
		assertTrue(CreateRules.validateIssueIdPrefix("bad-1", "test", "alt") != null, "mismatched prefix");

		switch CreateRules.parseDepSpecs(["blocked-by:bd-1", "depends-on:bd-1", "blocks:bd-2"]) {
			case Failure(msg):
				throw 'unexpected dep parse error: $msg';
			case Success(specs):
				assertEquals(specs.length, 2, "deduped blocked-by+depends-on");
				assertEquals(specs[0].depType, "blocks", "canonical blocked-by");
				assertEquals(specs[0].reverse, false, "forward direction");
				assertEquals(specs[1].depType, "blocks", "blocks type");
				assertEquals(specs[1].reverse, true, "reversed blocks:");
		}
		switch CreateRules.parseDepSpecs(["discovered-from:bd-1", "blocked-by:bd-1"]) {
			case Success(_):
				throw "expected GH#4626 conflict";
			case Failure(msg):
				assertTrue(msg.indexOf("GH#4626") >= 0, "conflict message");
		}
		switch CreateRules.buildWaitsFor("", "any-children", true) {
			case Success(_):
				throw "expected gate-without-spawner error";
			case Failure(msg):
				assertTrue(msg.indexOf("--waits-for") >= 0, "waits-for message");
		}

		final merged = CreateRules.mergeCreateLabels(["a", "b"], ["b", "c"]);
		assertEquals(merged.join(","), "a,b,c", "merged labels");
		assertTrue(CreateRules.isTestIssue("Test issue"), "isTestIssue true");
		assertTrue(!CreateRules.isTestIssue("Testing framework"), "isTestIssue false");
		assertTrue(CreateRules.validateMarkdownPathSyntax("../evil.md") != null, "rejects traversal");
		assertTrue(CreateRules.validateMarkdownPathSyntax("tasks.txt") != null, "rejects non-md");
		assertEquals(CreateRules.validateMarkdownPathSyntax("tasks.md"), null, "accepts .md");

		final md = "## First Task\nBody line\n### Priority\nP1\n### Type\nfeat\n### Labels\na, b\n## Second Task\n### Dependencies\nbd-1\n";
		switch CreateRules.parseMarkdownBatch(md) {
			case Failure(msg):
				throw 'markdown parse failed: $msg';
			case Success(res):
				assertEquals(res.templates.length, 2, "markdown count");
				assertEquals(res.templates[0].title, "First Task", "md title 0");
				assertEquals(res.templates[0].priority, 1, "md priority 0");
				assertEquals(res.templates[0].issueType, "feature", "md type 0");
				assertEquals(res.templates[0].labels.join(","), "a,b", "md labels 0");
				assertEquals(res.templates[1].dependencies.join(","), "bd-1", "md deps 1");
		}
	}

	static function checkValidationFailuresRollBack():Void {
		final conn = CreateSqlMocks.create();
		assertTrue(conn.error == null, "sqlmock.New failed");
		conn.mock.expectBegin();
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final req = baseRequest(baseIssue("test-1", "Valid"), "");
		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlCreateWriter.createIssueInTx(tx, req, true));
		switch outcome {
			case UoWCommitted(_, _, _):
				throw "expected empty actor validation abort";
			case UoWFailed(failure):
				assertEquals(failure.kind, UnitOfWorkFailureKind.ValidationFailed, "empty actor kind");
		}
		assertTrue(conn.mock.verify() == null, "empty actor expectations met");
	}

	static function checkDurableExplicitCreateWithLabelsAndCommit():Void {
		final conn = CreateSqlMocks.create();
		assertTrue(conn.error == null, "sqlmock.New failed");
		final fixedNow = parseUtc("2026-04-01T12:00:00Z");
		final issue = baseIssue("test-abc1", "Explicit durable", ["alpha"]);
		final contentHash = CreateRules.computeContentHash(issue, "open");

		conn.mock.expectBegin();
		expectConfigLoads(conn.mock, "test");
		conn.mock.expectExec("REPLACE INTO local_metadata").result(execResult(1));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM issues WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM wisps WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectExec("INSERT INTO issues").result(execResult(1));
		conn.mock.expectQuery("SELECT id FROM events WHERE issue_id = \\?").rows(singleStringRows("id"));
		conn.mock.expectExec("INSERT INTO events").result(execResult(1));
		conn.mock.expectExec("INSERT IGNORE INTO labels").result(execResult(1));
		conn.mock.expectQuery("SELECT id FROM events WHERE issue_id = \\?").rows(singleStringRows("id"));
		conn.mock.expectExec("INSERT INTO events").result(execResult(1));
		conn.mock.expectQuery("SELECT id, content_hash").rows(hydratedIssueRows("test-abc1", "Explicit durable", contentHash, "2026-04-01 12:00:00", false));
		conn.mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label").rows(singleStringRows("label", "alpha"));
		conn.mock.expectCommit();
		expectDoltCommit(conn.mock, ["events", "issues", "labels"], "bd: create issue");
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlCreateWriter.createIssueInTx(tx, baseRequest(issue), true, fixedNow));
		switch outcome {
			case UoWFailed(failure):
				throw 'expected durable create commit, got ${failure.formattedMessage()}';
			case UoWCommitted(value, rev, doltCommitted):
				assertEquals(value.issue.id, "test-abc1", "created id");
				assertEquals(value.issue.labels.join(","), "alpha", "created labels");
				assertEquals(doltCommitted, true, "doltCommitted");
				assertTrue(rev != null && rev.toString() == SAMPLE_HASH, "dolt revision captured");
		}
		final verifyErr = conn.mock.verify();
		assertTrue(verifyErr == null, verifyErr != null ? verifyErr.text() : "");
	}

	static function checkDuplicateAndCrossTableCollisionRollBack():Void {
		// Cross-table collision: absent from issues, present in wisps.
		final conn = CreateSqlMocks.create();
		assertTrue(conn.error == null, "sqlmock.New failed");
		final fixedNow = parseUtc("2026-04-01T12:00:00Z");
		final issue = baseIssue("test-dup1", "Collides with wisp");

		conn.mock.expectBegin();
		expectConfigLoads(conn.mock, "test");
		conn.mock.expectExec("REPLACE INTO local_metadata").result(execResult(1));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM issues WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM wisps WHERE id = \\?").rows(singleCountRows(1));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlCreateWriter.createIssueInTx(tx, baseRequest(issue), true, fixedNow));
		switch outcome {
			case UoWCommitted(_, _, _):
				throw "expected collision abort";
			case UoWFailed(failure):
				assertEquals(failure.kind, UnitOfWorkFailureKind.ValidationFailed, "collision kind");
				assertTrue(failure.message.indexOf(SqlCreateWriter.ALREADY_EXISTS_PREFIX + "test-dup1") >= 0, "already exists marker");
		}
		final verifyErr = conn.mock.verify();
		assertTrue(verifyErr == null, verifyErr != null ? verifyErr.text() : "");
	}

	static function checkWispCreateSkipsDoltCommit():Void {
		final conn = CreateSqlMocks.create();
		assertTrue(conn.error == null, "sqlmock.New failed");
		final fixedNow = parseUtc("2026-04-01T12:00:00Z");
		final issue = baseIssue("test-wisp-1", "Ephemeral create", [], true);
		final contentHash = CreateRules.computeContentHash(issue, "open");

		conn.mock.expectBegin();
		expectConfigLoads(conn.mock, "test");
		conn.mock.expectExec("REPLACE INTO local_metadata").result(execResult(1));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM issues WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM wisps WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectExec("INSERT INTO wisps").result(execResult(1));
		conn.mock.expectQuery("SELECT id FROM wisp_events WHERE issue_id = \\?").rows(singleStringRows("id"));
		conn.mock.expectExec("INSERT INTO wisp_events").result(execResult(1));
		conn.mock.expectQuery("SELECT id, content_hash").rows(hydratedIssueRows("test-wisp-1", "Ephemeral create", contentHash, "2026-04-01 12:00:00", true));
		conn.mock.expectQuery("SELECT label FROM wisp_labels WHERE issue_id = \\? ORDER BY label").rows(singleStringRows("label"));
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlCreateWriter.createIssueInTx(tx, baseRequest(issue), true, fixedNow));
		switch outcome {
			case UoWFailed(failure):
				throw 'expected wisp commit, got ${failure.formattedMessage()}';
			case UoWCommitted(value, _, doltCommitted):
				assertEquals(value.isWisp, true, "isWisp");
				assertEquals(doltCommitted, false, "wisp skips Dolt commit");
		}
		final verifyErr = conn.mock.verify();
		assertTrue(verifyErr == null, verifyErr != null ? verifyErr.text() : "");
	}

	static function checkBatchDeferredSkipsDoltCommit():Void {
		final conn = CreateSqlMocks.create();
		assertTrue(conn.error == null, "sqlmock.New failed");
		final fixedNow = parseUtc("2026-04-01T12:00:00Z");
		final issue = baseIssue("test-def1", "Deferred commit");
		final contentHash = CreateRules.computeContentHash(issue, "open");

		conn.mock.expectBegin();
		expectConfigLoads(conn.mock, "test");
		conn.mock.expectExec("REPLACE INTO local_metadata").result(execResult(1));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM issues WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM wisps WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectExec("INSERT INTO issues").result(execResult(1));
		conn.mock.expectQuery("SELECT id FROM events WHERE issue_id = \\?").rows(singleStringRows("id"));
		conn.mock.expectExec("INSERT INTO events").result(execResult(1));
		conn.mock.expectQuery("SELECT id, content_hash").rows(hydratedIssueRows("test-def1", "Deferred commit", contentHash, "2026-04-01 12:00:00", false));
		conn.mock.expectQuery("SELECT label FROM labels WHERE issue_id = \\? ORDER BY label").rows(singleStringRows("label"));
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlCreateWriter.createIssueInTx(tx, baseRequest(issue), false, fixedNow));
		switch outcome {
			case UoWFailed(failure):
				throw 'expected deferred commit, got ${failure.formattedMessage()}';
			case UoWCommitted(_, _, doltCommitted):
				assertEquals(doltCommitted, false, "batch mode skips Dolt commit");
		}
		final verifyErr = conn.mock.verify();
		assertTrue(verifyErr == null, verifyErr != null ? verifyErr.text() : "");
	}

	static function checkMidTxErrorRollsBackAtomically():Void {
		final conn = CreateSqlMocks.create();
		assertTrue(conn.error == null, "sqlmock.New failed");
		final fixedNow = parseUtc("2026-04-01T12:00:00Z");
		final issue = baseIssue("test-err1", "Fails mid tx");

		conn.mock.expectBegin();
		expectConfigLoads(conn.mock, "test");
		conn.mock.expectExec("REPLACE INTO local_metadata").result(execResult(1));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM issues WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM wisps WHERE id = \\?").rows(singleCountRows(0));
		conn.mock.expectExec("INSERT INTO issues").fail(CreateErrors.create("disk full"));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlCreateWriter.createIssueInTx(tx, baseRequest(issue), true, fixedNow));
		switch outcome {
			case UoWCommitted(_, _, _):
				throw "expected mid-tx rollback";
			case UoWFailed(failure):
				assertEquals(failure.kind, UnitOfWorkFailureKind.StorageError, "storage error kind");
		}
		final verifyErr = conn.mock.verify();
		assertTrue(verifyErr == null, verifyErr != null ? verifyErr.text() : "");
	}

	static function checkBatchCreateRollsBackOnSecondItemFailure():Void {
		final conn = CreateSqlMocks.create();
		assertTrue(conn.error == null, "sqlmock.New failed");
		final fixedNow = parseUtc("2026-04-01T12:00:00Z");
		final batchReq:CreateBatchRequest = {
			actor: "alice",
			items: [
				{issue: baseIssue("test-b1", "First batch item"), dependencies: []},
				{issue: baseIssue("foreign-b2", "Bad prefix second item"), dependencies: []}
			],
			forceIdPrefix: false,
			provenance: "bd: create 2 issue(s) from tasks.md",
			yamlCustomStatuses: [],
			yamlCustomTypes: [],
			yamlInfraTypes: []
		};

		conn.mock.expectBegin();
		expectConfigLoads(conn.mock, "test");
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {context: ContextPkg.background(), readOnly: false, closed: false},
			tx -> SqlCreateWriter.createBatchInTx(tx, batchReq, true, fixedNow));
		switch outcome {
			case UoWCommitted(_, _, _):
				throw "expected batch rollback on item 1 prefix mismatch";
			case UoWFailed(failure):
				assertEquals(failure.kind, UnitOfWorkFailureKind.ValidationFailed, "batch validation kind");
				assertTrue(failure.message.indexOf("create batch item 1") >= 0, "names failing item index");
		}
		final verifyErr = conn.mock.verify();
		assertTrue(verifyErr == null, verifyErr != null ? verifyErr.text() : "");
	}

	static function checkParseCreateDateTimeUsesLocalDisplay():Void {
		final anchor = parseUtc("2026-04-01T12:00:00Z");
		final expectedInstant = parseUtc("2020-01-15T12:00:00Z");
		switch TimeParsing.parseCreateDateTimeAt("2020-01-15T12:00:00Z", anchor) {
			case CreateDateTimeFailed(message):
				throw 'unexpected parseCreateDateTimeAt failure: $message';
			case CreateDateTimeParsed(value):
				assertEquals(value.utcSql, "2020-01-15 12:00:00", "utcSql");
				assertEquals(value.rfc3339, "2020-01-15T12:00:00Z", "rfc3339");
				assertEquals(value.inPast, true, "inPast");
				assertEquals(value.inFuture, false, "inFuture");
				assertEquals(value.localDisplay, expectedInstant.local().format("2006-01-02 15:04"), "localDisplay matches time.Local()");
				if (Sys.getEnv("TZ") == "America/Chicago")
					assertEquals(value.localDisplay, "2020-01-15 06:00", "non-UTC America/Chicago localDisplay");
		}
	}
}
