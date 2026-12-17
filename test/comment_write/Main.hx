import SqlTestValues.DriverValue;
import beadshx.cli.CommentsView.renderCommentJson;
import beadshx.cli.CommentsView.resolveCommentAddText;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.domain.NativeRevision;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.IssueComment;
import beadshx.store.SqlCommentWriter;
import beadshx.store.StoreResult;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.SqlUnitOfWorkRunner;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock")
extern class CommentSqlMocks {
	@:go.name("New") @:go.tupleReturn public static function create():CommentMockConnection;
	@:go.name("NewRows") public static function rows(columns:go.NativeStringSlice):CommentMockRows;
	@:go.name("NewResult") public static function result(lastInsertId:go.NativeInt64, rowsAffected:go.NativeInt64):beadshx.store.uow.SqlWriteBoundary.SqlResult;
}

class CommentMockConnection {
	public final database:WriteDB;
	public final mock:CommentMock;
	public final error:go.NativeError;

	public function new(database:WriteDB, mock:CommentMock, error:go.NativeError) {
		this.database = database;
		this.mock = mock;
		this.error = error;
	}
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Sqlmock")
extern interface CommentMock {
	@:go.name("ExpectBegin") public function expectBegin():CommentExpectedBegin;
	@:go.name("ExpectQuery") public function expectQuery(query:String):CommentExpectedQuery;
	@:go.name("ExpectExec") public function expectExec(query:String):CommentExpectedExec;
	@:go.name("ExpectCommit") public function expectCommit():CommentExpectedCommit;
	@:go.name("ExpectRollback") public function expectRollback():CommentExpectedRollback;
	@:go.name("ExpectClose") public function expectClose():CommentExpectedClose;
	@:go.name("ExpectationsWereMet") public function verify():go.NativeError;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedBegin")
extern class CommentExpectedBegin {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CommentExpectedBegin;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedQuery")
extern class CommentExpectedQuery {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CommentExpectedQuery;
	@:go.name("WillReturnRows") public function rows(rows:haxe.Rest<CommentMockRows>):CommentExpectedQuery;
	@:go.name("WithArgs") public function withArgs(args:haxe.Rest<DriverValue>):CommentExpectedQuery;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedExec")
extern class CommentExpectedExec {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CommentExpectedExec;
	@:go.name("WillReturnResult") public function result(result:beadshx.store.uow.SqlWriteBoundary.SqlResult):CommentExpectedExec;
	@:go.name("WithArgs") public function withArgs(args:haxe.Rest<DriverValue>):CommentExpectedExec;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Rows")
extern class CommentMockRows {
	@:go.name("AddRow") public function addRow(values:haxe.Rest<DriverValue>):CommentMockRows;
	@:go.name("AddRow") @:go.valueArgs("0") public function addTimeRow(value:Time):CommentMockRows;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedCommit")
extern class CommentExpectedCommit {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CommentExpectedCommit;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedRollback")
extern class CommentExpectedRollback {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CommentExpectedRollback;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedClose")
extern class CommentExpectedClose {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):CommentExpectedClose;
}

@:go.import("errors") extern class CommentErrors {
	@:go.name("New") public static function create(message:String):go.NativeError;
}

/**
	Contract suite for BHX-M09-07 (`SqlCommentWriter` + `CommentsView`):
	verifies validation, text-source resolution, monotonic `NextLiveCommentTime`,
	idempotent collapse, durable vs wisp routing, rollback on miss/error,
	deferred batch commits, JSON output, and upstream-pinned derived row IDs.
**/
@:goNative
class Main {
	static inline final SAMPLE_HASH = "0123456789abcdefghijklmnopqrstuv";
	static final failures = new Array<String>();

	static function main():Void {
		record("textSourceResolution", checkTextSourceResolution);
		record("validationFailuresRollBack", checkValidationFailuresRollBack);
		record("durableCommentInsertAndDoltCommit", checkDurableCommentInsertAndDoltCommit);
		record("monotonicTimestampAdvance", checkMonotonicTimestampAdvance);
		record("idempotentCollapseSkipsInsertAndCommit", checkIdempotentCollapseSkipsInsertAndCommit);
		record("wispRoutingSkipsDoltCommit", checkWispRoutingSkipsDoltCommit);
		record("missingWispsTableFallsBackToIssues", checkMissingWispsTableFallsBackToIssues);
		record("missingIssueAndMidTxErrorRollBack", checkMissingIssueAndMidTxErrorRollBack);
		record("batchDeferredSkipsDoltCommit", checkBatchDeferredSkipsDoltCommit);
		record("renderCommentJsonExactShape", checkRenderCommentJsonExactShape);
		record("derivedRowIdMatchesUpstreamVectors", checkDerivedRowIdMatchesUpstreamVectors);

		if (failures.length > 0) {
			for (failure in failures)
				Sys.stderr().writeString('FAIL: $failure\n');
			Sys.exit(1);
		}
		Sys.println("comment_write contracts: all 11 checks passed");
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

	static function maxTimeNullRows():CommentMockRows {
		final rows = CommentSqlMocks.rows(go.NativeStringSlice.fromArray(["MAX(created_at)"]));
		rows.addRow(...stringValues([null]));
		return rows;
	}

	static function maxTimeRows(value:Time):CommentMockRows {
		final rows = CommentSqlMocks.rows(go.NativeStringSlice.fromArray(["MAX(created_at)"]));
		rows.addTimeRow(value);
		return rows;
	}

	static function stringValues(values:Array<Null<String>>):Array<DriverValue> {
		return SqlTestValues.fromStrings(values);
	}

	static function mockRows(columns:Array<String>, data:Array<Array<DriverValue>>):CommentMockRows {
		final rows = CommentSqlMocks.rows(go.NativeStringSlice.fromArray(columns));
		for (entry in data)
			rows.addRow(...entry);
		return rows;
	}

	static function execResult(rowsAffected:Int):beadshx.store.uow.SqlWriteBoundary.SqlResult {
		return CommentSqlMocks.result(StrconvPkg.parseInt("0", 10, 64).value1, StrconvPkg.parseInt(Std.string(rowsAffected), 10, 64).value1);
	}

	static function openMock():CommentMockConnection {
		final created = CommentSqlMocks.create();
		assertTrue(created.error == null, 'sqlmock.New failed');
		return created;
	}

	static function verifyMock(conn:CommentMockConnection, label:String):Void {
		final err = conn.mock.verify();
		if (err != null)
			throw '$label: sqlmock expectations unmet: ${err.text()}';
	}

	static function checkTextSourceResolution():Void {
		final fakeRead = (path:String) -> switch path {
			case "notes.txt": Success("\nEvidence line 1\nEvidence line 2\n\n");
			case "blank.txt": Success("   \n\t  ");
			case _: Failure('failed to open file: open $path: no such file or directory');
		};

		// Multi-word positional joined with single spaces.
		switch resolveCommentAddText(["first", "evidence", "line"], "", fakeRead, goQuote) {
			case Success(text):
				assertEquals(text, "first evidence line", "positional text");
			case Failure(message):
				throw 'expected positional success, got $message';
		}

		// File input preserves leading and trailing newlines verbatim.
		switch resolveCommentAddText([], "notes.txt", fakeRead, goQuote) {
			case Success(text):
				assertEquals(text, "\nEvidence line 1\nEvidence line 2\n\n", "verbatim file text");
			case Failure(message):
				throw 'expected file success, got $message';
		}

		// Combining non-blank positional args with --file is rejected with exact upstream phrasing.
		switch resolveCommentAddText(["hello", "world"], "notes.txt", fakeRead, goQuote) {
			case Success(text):
				throw 'expected conflict failure, got $text';
			case Failure(message):
				assertEquals(message, 'cannot combine positional text "hello world" with --file', "conflict message");
		}

		// Blank explicit positional input reports "comment text cannot be empty".
		switch resolveCommentAddText(["   ", "\t"], "", fakeRead, goQuote) {
			case Success(text):
				throw 'expected blank positional failure, got $text';
			case Failure(message):
				assertEquals(message, "comment text cannot be empty", "blank positional");
		}

		// Blank explicit file input reports "comment text cannot be empty".
		switch resolveCommentAddText([], "blank.txt", fakeRead, goQuote) {
			case Success(text):
				throw 'expected blank file failure, got $text';
			case Failure(message):
				assertEquals(message, "comment text cannot be empty", "blank file");
		}

		// No source at all reports the upstream hint.
		switch resolveCommentAddText([], "", fakeRead, goQuote) {
			case Success(text):
				throw 'expected missing source failure, got $text';
			case Failure(message):
				assertEquals(message, "no comment text provided (use positional args or -f to read from file)", "no source");
		}

		// File open failure propagates directly.
		switch resolveCommentAddText([], "missing.txt", fakeRead, goQuote) {
			case Success(text):
				throw 'expected open failure, got $text';
			case Failure(message):
				assertEquals(message, "failed to open file: open missing.txt: no such file or directory", "open failure");
		}
	}

	static function checkValidationFailuresRollBack():Void {
		final cases:Array<{
			id:String,
			author:String,
			text:String,
			want:String
		}> = [
			{
				id: "bd-1",
				author: "",
				text: "hello",
				want: "validation failed: add comment requires an author"
			},
			{
				id: "",
				author: "alice",
				text: "hello",
				want: "validation failed: add comment requires an issue ID"
			},
			{
				id: "bd-1",
				author: "alice",
				text: "  \n\t ",
				want: "validation failed: comment text cannot be empty"
			}
		];
		for (item in cases) {
			final conn = openMock();
			conn.mock.expectBegin();
			conn.mock.expectRollback();
			conn.mock.expectClose();

			final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {
				context: ContextPkg.background(),
				readOnly: false,
				closed: false
			},
				tx -> SqlCommentWriter.addCommentInTx(tx, item.id, item.author, item.text, true));

			switch outcome {
				case UoWCommitted(_, _, _):
					throw 'expected ValidationFailed for ${item.want}';
				case UoWFailed(failure):
					assertEquals(failure.kind, ValidationFailed, "validation kind");
					assertEquals(failure.message, item.want, "validation message");
			}
			verifyMock(conn, item.want);
		}
	}

	static function checkDurableCommentInsertAndDoltCommit():Void {
		final conn = openMock();
		final now = parseUtc("2026-04-01T12:00:00.789123456Z");
		final expectedAtText = "2026-04-01 12:00:00";
		final expectedText = "\nEvidence:\n- check passed\n";
		final expectedId = DerivedRowId.newId("comments", 0, DerivedRowId.digest(["bd-1", "alice", expectedText, expectedAtText]));

		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").withArgs(...stringValues(["bd-1"])).rows(mockRows(["1"], []));
		conn.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").withArgs(...stringValues(["bd-1"])).rows(mockRows(["1"], [stringValues(["1"])]));
		conn.mock.expectQuery("SELECT MAX\\(created_at\\) FROM comments WHERE issue_id = \\?").withArgs(...stringValues(["bd-1"])).rows(maxTimeNullRows());
		conn.mock.expectQuery("SELECT id FROM comments WHERE issue_id = \\? AND author = \\? AND text = \\? AND created_at = \\? ORDER BY id LIMIT 1")
			.withArgs(...stringValues(["bd-1", "alice", expectedText, expectedAtText]))
			.rows(mockRows(["id"], []));
		conn.mock.expectExec("INSERT INTO comments \\(id, issue_id, author, text, created_at\\) VALUES \\(\\?, \\?, \\?, \\?, \\?\\)")
			.withArgs(...stringValues([expectedId, "bd-1", "alice", expectedText, expectedAtText]))
			.result(execResult(1));
		conn.mock.expectCommit();
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(mockRows(["count"], [stringValues(["1"])]));
		conn.mock.expectExec("CALL DOLT_ADD\\(\\?\\)").withArgs(...stringValues(["comments"])).result(execResult(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(mockRows(["count"], [stringValues(["1"])]));
		conn.mock.expectQuery("CALL DOLT_COMMIT\\('-m', \\?, '--author', \\?\\)")
			.withArgs(...stringValues(["bd: comment bd-1", SqlUnitOfWorkRunner.COMMIT_AUTHOR]))
			.rows(mockRows(["hash"], [stringValues([SAMPLE_HASH])]));
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCommentWriter.addCommentInTx(tx, "bd-1", "alice", expectedText, true, now));

		switch outcome {
			case UoWFailed(failure):
				throw 'durable insert failed: ${failure.formattedMessage()}';
			case UoWCommitted(result, revision, doltCommitted):
				assertTrue(doltCommitted, "durable comment must Dolt-commit");
				assertTrue(!result.existed, "new comment existed must be false");
				assertTrue(!result.isWisp, "durable comment isWisp must be false");
				assertEquals(result.comment.id, expectedId, "comment id");
				assertEquals(result.comment.issueId, "bd-1", "issue id");
				assertEquals(result.comment.author, "alice", "author");
				assertEquals(result.comment.text, expectedText, "verbatim text");
				assertEquals(result.comment.createdAt, "2026-04-01T12:00:00Z", "whole-second RFC3339 UTC timestamp");
				assertTrue(revision != null && Std.string(revision) == SAMPLE_HASH, "captured head hash");
		}
		verifyMock(conn, "durableCommentInsertAndDoltCommit");
	}

	static function checkMonotonicTimestampAdvance():Void {
		// Case A: newest == now (same second) -> advances to newest + 1s.
		// Case B: newest > now (future skew from rapid burst) -> advances to newest + 1s.
		// Case C: newest < now -> keeps now truncated to whole seconds.
		final cases = [
			{
				label: "sameSecond",
				now: "2026-04-01T12:00:10.900000000Z",
				newest: "2026-04-01T12:00:10.000000000Z",
				wantText: "2026-04-01 12:00:11",
				wantJson: "2026-04-01T12:00:11Z"
			},
			{
				label: "futureSkew",
				now: "2026-04-01T12:00:10.100000000Z",
				newest: "2026-04-01T12:00:15.000000000Z",
				wantText: "2026-04-01 12:00:16",
				wantJson: "2026-04-01T12:00:16Z"
			},
			{
				label: "olderExisting",
				now: "2026-04-01T12:00:20.456000000Z",
				newest: "2026-04-01T12:00:10.000000000Z",
				wantText: "2026-04-01 12:00:20",
				wantJson: "2026-04-01T12:00:20Z"
			}
		];
		for (item in cases) {
			final conn = openMock();
			final expectedId = DerivedRowId.newId("comments", 0, DerivedRowId.digest(["bd-1", "alice", item.label, item.wantText]));
			conn.mock.expectBegin();
			conn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(mockRows(["1"], []));
			conn.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").rows(mockRows(["1"], [stringValues(["1"])]));
			conn.mock.expectQuery("SELECT MAX\\(created_at\\) FROM comments WHERE issue_id = \\?").rows(maxTimeRows(parseUtc(item.newest)));
			conn.mock.expectQuery("SELECT id FROM comments WHERE issue_id = \\? AND author = \\? AND text = \\? AND created_at = \\? ORDER BY id LIMIT 1")
				.withArgs(...stringValues(["bd-1", "alice", item.label, item.wantText]))
				.rows(mockRows(["id"], []));
			conn.mock.expectExec("INSERT INTO comments")
				.withArgs(...stringValues([expectedId, "bd-1", "alice", item.label, item.wantText]))
				.result(execResult(1));
			conn.mock.expectCommit();
			conn.mock.expectClose();

			final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {
				context: ContextPkg.background(),
				readOnly: false,
				closed: false
			},
				tx -> SqlCommentWriter.addCommentInTx(tx, "bd-1", "alice", item.label, false, parseUtc(item.now), true));

			switch outcome {
				case UoWFailed(failure):
					throw '${item.label} failed: ${failure.formattedMessage()}';
				case UoWCommitted(result, _, _):
					assertEquals(result.comment.createdAt, item.wantJson, '${item.label} createdAt');
					assertEquals(result.comment.id, expectedId, '${item.label} id');
			}
			verifyMock(conn, item.label);
		}
	}

	static function checkIdempotentCollapseSkipsInsertAndCommit():Void {
		final conn = openMock();
		final existingId = "legacy-or-derived-comment-id-1";
		final at = parseUtc("2026-04-01T12:00:00.000000000Z");

		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(mockRows(["1"], []));
		conn.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").rows(mockRows(["1"], [stringValues(["1"])]));
		// live=false skips NextLiveCommentTime and checks exact (issue_id, author, text, created_at).
		conn.mock.expectQuery("SELECT id FROM comments WHERE issue_id = \\? AND author = \\? AND text = \\? AND created_at = \\? ORDER BY id LIMIT 1")
			.withArgs(...stringValues(["bd-1", "alice", "same body", "2026-04-01 12:00:00"]))
			.rows(mockRows(["id"], [stringValues([existingId])]));
		// No INSERT and no DOLT_ADD/DOLT_COMMIT!
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCommentWriter.addCommentInTx(tx, "bd-1", "alice", "same body", true, at, false));

		switch outcome {
			case UoWFailed(failure):
				throw 'idempotent collapse failed: ${failure.formattedMessage()}';
			case UoWCommitted(result, _, doltCommitted):
				assertTrue(result.existed, "expected existed=true");
				assertTrue(!doltCommitted, "collapsed comment must not Dolt-commit");
				assertEquals(result.comment.id, existingId, "surviving id");
		}
		verifyMock(conn, "idempotentCollapseSkipsInsertAndCommit");
	}

	static function checkWispRoutingSkipsDoltCommit():Void {
		final conn = openMock();
		final now = parseUtc("2026-04-01T13:00:00.000000000Z");
		final atText = "2026-04-01 13:00:00";
		final expectedId = DerivedRowId.newId("wisp_comments", 0, DerivedRowId.digest(["bd-wisp-1", "bob", "wisp note", atText]));

		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1")
			.withArgs(...stringValues(["bd-wisp-1"]))
			.rows(mockRows(["1"], [stringValues(["1"])]));
		conn.mock.expectQuery("SELECT MAX\\(created_at\\) FROM wisp_comments WHERE issue_id = \\?")
			.withArgs(...stringValues(["bd-wisp-1"]))
			.rows(maxTimeNullRows());
		conn.mock.expectQuery("SELECT id FROM wisp_comments WHERE issue_id = \\? AND author = \\? AND text = \\? AND created_at = \\? ORDER BY id LIMIT 1")
			.withArgs(...stringValues(["bd-wisp-1", "bob", "wisp note", atText]))
			.rows(mockRows(["id"], []));
		conn.mock.expectExec("INSERT INTO wisp_comments \\(id, issue_id, author, text, created_at\\) VALUES \\(\\?, \\?, \\?, \\?, \\?\\)")
			.withArgs(...stringValues([expectedId, "bd-wisp-1", "bob", "wisp note", atText]))
			.result(execResult(1));
		// Wisp plane drops wisp_comments from DirtyTableTracker -> zero Dolt staging/commit!
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCommentWriter.addCommentInTx(tx, "bd-wisp-1", "bob", "wisp note", true, now));

		switch outcome {
			case UoWFailed(failure):
				throw 'wisp insert failed: ${failure.formattedMessage()}';
			case UoWCommitted(result, _, doltCommitted):
				assertTrue(result.isWisp, "expected isWisp=true");
				assertTrue(!doltCommitted, "wisp comment must NOT create a Dolt commit");
				assertEquals(result.comment.id, expectedId, "wisp comment id");
		}
		verifyMock(conn, "wispRoutingSkipsDoltCommit");
	}

	static function checkMissingWispsTableFallsBackToIssues():Void {
		final conn = openMock();
		final now = parseUtc("2026-04-01T14:00:00.000000000Z");
		final atText = "2026-04-01 14:00:00";
		final expectedId = DerivedRowId.newId("comments", 0, DerivedRowId.digest(["bd-2", "alice", "legacy schema", atText]));

		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").fail(CommentErrors.create("Error 1146: table not found: wisps"));
		conn.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").rows(mockRows(["1"], [stringValues(["1"])]));
		conn.mock.expectQuery("SELECT MAX\\(created_at\\) FROM comments WHERE issue_id = \\?").rows(maxTimeNullRows());
		conn.mock.expectQuery("SELECT id FROM comments").rows(mockRows(["id"], []));
		conn.mock.expectExec("INSERT INTO comments").withArgs(...stringValues([expectedId, "bd-2", "alice", "legacy schema", atText])).result(execResult(1));
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final outcome = SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCommentWriter.addCommentInTx(tx, "bd-2", "alice", "legacy schema", false, now));

		switch outcome {
			case UoWFailed(failure):
				throw 'fallback failed: ${failure.formattedMessage()}';
			case UoWCommitted(result, _, _):
				assertTrue(!result.isWisp, "fallback should route to durable comments");
				assertEquals(result.comment.id, expectedId, "fallback id");
		}
		verifyMock(conn, "missingWispsTableFallsBackToIssues");
	}

	static function checkMissingIssueAndMidTxErrorRollBack():Void {
		// Missing issue -> NotFound + rollback.
		final missingConn = openMock();
		missingConn.mock.expectBegin();
		missingConn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(mockRows(["1"], []));
		missingConn.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").rows(mockRows(["1"], []));
		missingConn.mock.expectRollback();
		missingConn.mock.expectClose();

		switch SqlUnitOfWorkRunner.runOnce(missingConn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCommentWriter.addCommentInTx(tx, "bd-missing", "alice", "note", true)) {
			case UoWCommitted(_, _, _):
				throw "missing issue must fail";
			case UoWFailed(failure):
				assertEquals(failure.kind, NotFound, "missing kind");
				assertEquals(failure.message, "not found: issue bd-missing", "missing message");
		}
		verifyMock(missingConn, "missingIssue");

		// Mid-transaction INSERT failure -> StorageError + rollback.
		final insertErrConn = openMock();
		insertErrConn.mock.expectBegin();
		insertErrConn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(mockRows(["1"], []));
		insertErrConn.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").rows(mockRows(["1"], [stringValues(["1"])]));
		insertErrConn.mock.expectQuery("SELECT MAX\\(created_at\\) FROM comments WHERE issue_id = \\?").rows(maxTimeNullRows());
		insertErrConn.mock.expectQuery("SELECT id FROM comments").rows(mockRows(["id"], []));
		insertErrConn.mock.expectExec("INSERT INTO comments").fail(CommentErrors.create("disk full"));
		insertErrConn.mock.expectRollback();
		insertErrConn.mock.expectClose();

		switch SqlUnitOfWorkRunner.runOnce(insertErrConn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCommentWriter.addCommentInTx(tx, "bd-1", "alice", "note", true, parseUtc("2026-04-01T15:00:00Z"))) {
			case UoWCommitted(_, _, _):
				throw "insert error must fail";
			case UoWFailed(failure):
				assertEquals(failure.kind, StorageError, "insert error kind");
				assertTrue(failure.message.indexOf("disk full") >= 0, "insert error preserves cause");
		}
		verifyMock(insertErrConn, "midTxInsertError");
	}

	static function checkBatchDeferredSkipsDoltCommit():Void {
		final conn = openMock();
		final now = parseUtc("2026-04-01T16:00:00Z");
		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT 1 FROM wisps WHERE id = \\? LIMIT 1").rows(mockRows(["1"], []));
		conn.mock.expectQuery("SELECT 1 FROM issues WHERE id = \\? LIMIT 1").rows(mockRows(["1"], [stringValues(["1"])]));
		conn.mock.expectQuery("SELECT MAX\\(created_at\\) FROM comments WHERE issue_id = \\?").rows(maxTimeNullRows());
		conn.mock.expectQuery("SELECT id FROM comments").rows(mockRows(["id"], []));
		conn.mock.expectExec("INSERT INTO comments").result(execResult(1));
		// commitNow=false skips DOLT_ADD/DOLT_COMMIT even though comments was marked dirty.
		conn.mock.expectCommit();
		conn.mock.expectClose();

		switch SqlUnitOfWorkRunner.runOnce(conn.database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		},
			tx -> SqlCommentWriter.addCommentInTx(tx, "bd-1", "alice", "deferred", false, now)) {
			case UoWFailed(failure):
				throw 'batch deferred failed: ${failure.formattedMessage()}';
			case UoWCommitted(_, _, doltCommitted):
				assertTrue(!doltCommitted, "commitNow=false must defer Dolt commit");
		}
		verifyMock(conn, "batchDeferredSkipsDoltCommit");
	}

	static function checkRenderCommentJsonExactShape():Void {
		final sample:IssueComment = {
			id: "abc-123",
			issueId: "bd-1",
			author: "alice",
			text: "line 1\nline 2",
			createdAt: "2026-04-01T12:00:00Z"
		};
		final expectedPlain = '{\n' + '  "author": "alice",\n' + '  "created_at": "2026-04-01T12:00:00Z",\n' + '  "id": "abc-123",\n'
			+ '  "issue_id": "bd-1",\n' + '  "schema_version": 1,\n' + '  "text": "line 1\\nline 2"\n' + '}\n';
		assertEquals(renderCommentJson(sample, false), expectedPlain, "renderCommentJson plain");
		final expectedEnvelope = '{\n' + '  "id": "abc-123",\n' + '  "issue_id": "bd-1",\n' + '  "author": "alice",\n' + '  "text": "line 1\\nline 2",\n'
			+ '  "created_at": "2026-04-01T12:00:00Z",\n' + '  "schema_version": 1\n' + '}\n';
		assertEquals(renderCommentJson(sample, true), expectedEnvelope, "renderCommentJson envelope");
	}

	static function checkDerivedRowIdMatchesUpstreamVectors():Void {
		// Vectors pinned in comment_rowid_parity_test.go against internal/storage/rowid.
		final durableDigest = DerivedRowId.digest(["bd-4vzs.71.1", "alice", "Evidence line 1\nLine 2 — café", "2026-04-01 12:00:00"]);
		final durableId = DerivedRowId.newId("comments", 0, durableDigest);
		final wispDigest = DerivedRowId.digest(["bd-wisp-q7za", "bob", "ephemeral note", "2026-04-01 12:00:01"]);
		final wispId = DerivedRowId.newId("wisp_comments", 0, wispDigest);

		assertEquals(durableDigest, "ca82ce2908e9fdec054916d218802eee7ba7aed118d8e2c0bb19e9f15f35d010", "durable comment digest");
		assertEquals(durableId, "0fddc991-7483-5b1f-a517-69489fccd40a", "durable comment id");
		assertEquals(wispDigest, "bb0ce71897b6b455b5439f4a48cb9b0716ae55d87e3d981261b7afa9c05919a2", "wisp comment digest");
		assertEquals(wispId, "78bce3b0-ff24-574e-b243-6c02e18d365c", "wisp comment id");
	}
}
