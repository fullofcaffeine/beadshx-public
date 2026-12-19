import SqlTestValues.DriverValue;
import beadshx.cli.Invocation.UpdateInvocation;
import beadshx.cli.UpdateView.formatUpdateFeedbackId;
import beadshx.cli.UpdateView.renderUpdateFailuresJson;
import beadshx.cli.UpdateView.resolveUpdateDescription;
import beadshx.cli.UpdateView.resolveUpdateDesign;
import beadshx.cli.UpdateView.resolveUpdateMetadata;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.JsonValue;
import beadshx.store.OptionalInt;
import beadshx.store.SqlIssueRow;
import beadshx.store.SqlUpdateWriter;
import beadshx.store.StoreResult;
import beadshx.store.UpdateRules;
import beadshx.store.UpdateRules.PersistenceMode;
import beadshx.store.UpdateRules.UpdateFieldValue;
import beadshx.store.UpdateRules.UpdateIssuePatch;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.UpdateRules.UpdateNullableText;
import beadshx.store.uow.SqlUnitOfWorkRunner;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.timeparsing.TimeParsing;

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock")
extern class UpdateSqlMocks {
	@:go.name("New") @:go.tupleReturn public static function create():UpdateMockConnection;
	@:go.name("NewRows") public static function rows(columns:go.NativeStringSlice):UpdateMockRows;
	@:go.name("NewResult") public static function result(lastInsertId:go.NativeInt64, rowsAffected:go.NativeInt64):beadshx.store.uow.SqlWriteBoundary.SqlResult;
}

class UpdateMockConnection {
	public final database:WriteDB;
	public final mock:UpdateMock;
	public final error:go.NativeError;

	public function new(database:WriteDB, mock:UpdateMock, error:go.NativeError) {
		this.database = database;
		this.mock = mock;
		this.error = error;
	}
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Sqlmock")
extern interface UpdateMock {
	@:go.name("ExpectBegin") public function expectBegin():UpdateExpectedBegin;
	@:go.name("ExpectQuery") public function expectQuery(query:String):UpdateExpectedQuery;
	@:go.name("ExpectExec") public function expectExec(query:String):UpdateExpectedExec;
	@:go.name("ExpectCommit") public function expectCommit():UpdateExpectedCommit;
	@:go.name("ExpectRollback") public function expectRollback():UpdateExpectedRollback;
	@:go.name("ExpectClose") public function expectClose():UpdateExpectedClose;
	@:go.name("ExpectationsWereMet") public function verify():go.NativeError;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedBegin")
extern class UpdateExpectedBegin {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UpdateExpectedBegin;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedQuery")
extern class UpdateExpectedQuery {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UpdateExpectedQuery;
	@:go.name("WillReturnRows") public function rows(rows:haxe.Rest<UpdateMockRows>):UpdateExpectedQuery;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedExec")
extern class UpdateExpectedExec {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UpdateExpectedExec;
	@:go.name("WillReturnResult") public function result(result:beadshx.store.uow.SqlWriteBoundary.SqlResult):UpdateExpectedExec;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("Rows")
extern class UpdateMockRows {
	@:go.name("AddRow") public function addRow(values:haxe.Rest<DriverValue>):UpdateMockRows;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedCommit")
extern class UpdateExpectedCommit {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UpdateExpectedCommit;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedRollback")
extern class UpdateExpectedRollback {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UpdateExpectedRollback;
}

@:go.import("github.com/DATA-DOG/go-sqlmock") @:go.package("sqlmock") @:go.name("ExpectedClose")
extern class UpdateExpectedClose {
	@:go.name("WillReturnError") public function fail(error:go.NativeError):UpdateExpectedClose;
}

@:go.import("errors") extern class UpdateErrors {
	@:go.name("New") public static function create(message:String):go.NativeError;
}

@:go.import("database/sql") @:go.package("sql") @:go.name("NullTime") @:go.struct
private extern class NullableTimeCell {
	public function new();
	@:go.name("Time") public var time:Time;
	@:go.name("Valid") public var valid:Bool;
	@:go.name("Value") @:go.tupleReturn @:go.tupleValueResults("0") public function value():TimeValueResult;
}

private class TimeValueResult {
	public final value:DriverValue;
	public final error:go.NativeError;

	public function new(value:DriverValue, error:go.NativeError) {
		this.value = value;
		this.error = error;
	}
}

private typedef MockIssueOpts = {
	final id:String;
	final title:String;
	final status:String;
	final priority:Int;
	final assignee:String;
	final notes:String;
	final metadata:String;
	final rowLock:String;
	final isWisp:Bool;
}

/**
	Contract suite for BHX-M09-05 (`UpdateRules`, `UpdateView`, `JsonValue.applyMetadataPatch`,
	`TimeParsing.parseCreateDateTimeAt`, and `SqlUpdateWriter` over `go-sqlmock`):
	verifies CAS guards (`--if-status`, `--if-assignee`, `expectedVersion`), no-op elision,
	scalar updates + `row_lock` + Dolt commit, `--append-notes`, metadata patch, close-policy
	refusal + `--force`, `--claim`, batch deferral, and rollback on mid-transaction errors.
**/
@:goNative
class Main {
	static final failures = new Array<String>();

	static function main():Void {
		record("pureUpdateRules", checkPureUpdateRules);
		record("updateViewHelpers", checkUpdateViewHelpers);
		record("metadataPatchPure", checkMetadataPatchPure);
		record("nonUtcDeferLocalDisplay", checkNonUtcDeferLocalDisplay);
		record("scalarUpdateAndDoltCommit", checkScalarUpdateAndDoltCommit);
		record("noopElisionWritesNothing", checkNoopElisionWritesNothing);
		record("ifStatusGuardMismatchRollsBack", checkIfStatusGuardMismatchRollsBack);
		record("ifAssigneeGuardMismatchAndCanonicalMatch", checkIfAssigneeGuardMismatchAndCanonicalMatch);
		record("expectedVersionMismatchRollsBack", checkExpectedVersionMismatchRollsBack);
		record("closePolicyOpenChildrenAndForce", checkClosePolicyOpenChildrenAndForce);
		record("appendNotesAndBatchDeferred", checkAppendNotesAndBatchDeferred);
		record("midTxErrorRollsBack", checkMidTxErrorRollsBack);

		if (failures.length > 0) {
			for (failure in failures)
				Sys.stderr().writeString('FAIL: $failure\n');
			Sys.exit(1);
		}
		Sys.println("update_write contracts: all 12 checks passed");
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

	static function strDriverValue(value:Null<String>):DriverValue {
		return SqlTestValues.fromStrings([value])[0];
	}

	static function issueColumns():go.NativeStringSlice {
		return go.NativeStringSlice.fromArray(SqlIssueRow.SQL_ISSUE_COLUMNS.split(", "));
	}

	static function mockIssueRows(opts:MockIssueOpts):UpdateMockRows {
		final rows = UpdateSqlMocks.rows(issueColumns());
		final values:Array<DriverValue> = [
			strDriverValue(opts.id), // 0 id
			strDriverValue("hash123"), // 1 content_hash
			strDriverValue(opts.title), // 2 title
			strDriverValue("orig desc"), // 3 description
			strDriverValue(""), // 4 design
			strDriverValue(""), // 5 acceptance_criteria
			strDriverValue(opts.notes), // 6 notes
			strDriverValue(opts.status), // 7 status
			strDriverValue(Std.string(opts.priority)), // 8 priority
			strDriverValue("task"), // 9 issue_type
			strDriverValue(opts.assignee), // 10 assignee
			strDriverValue(null), // 11 estimated_minutes
			strDriverValue("2026-06-01T12:00:00Z"), // 12 created_at
			strDriverValue("creator"), // 13 created_by
			strDriverValue(""), // 14 owner
			strDriverValue("2026-06-01T12:00:00Z"), // 15 updated_at
			strDriverValue(null), // 16 started_at
			strDriverValue(null), // 17 closed_at
			strDriverValue(null), // 18 external_ref
			strDriverValue(""), // 19 spec_id
			strDriverValue("0"), // 20 compaction_level
			strDriverValue(null), // 21 compacted_at
			strDriverValue(null), // 22 compacted_at_commit
			strDriverValue("0"), // 23 original_size
			strDriverValue(""), // 24 source_repo
			strDriverValue(""), // 25 close_reason
			strDriverValue(""), // 26 closed_by_session
			strDriverValue(""), // 27 sender
			strDriverValue(opts.isWisp ? "1" : "0"), // 28 ephemeral
			strDriverValue("0"), // 29 no_history
			strDriverValue(""), // 30 wisp_type
			strDriverValue("0"), // 31 pinned
			strDriverValue("0"), // 32 is_template
			strDriverValue(""), // 33 await_type
			strDriverValue(""), // 34 await_id
			strDriverValue("0"), // 35 timeout_ns
			strDriverValue(""), // 36 waiters
			strDriverValue(""), // 37 mol_type
			strDriverValue(""), // 38 event_kind
			strDriverValue(""), // 39 actor
			strDriverValue(""), // 40 target
			strDriverValue(""), // 41 payload
			strDriverValue(null), // 42 due_at
			strDriverValue(null), // 43 defer_until
			strDriverValue(""), // 44 work_type
			strDriverValue(""), // 45 source_system
			strDriverValue(opts.metadata), // 46 metadata
			strDriverValue(opts.rowLock), // 47 row_lock
			strDriverValue(""), // 48 storage_class
			strDriverValue(null), // 49 lease_expires_at
			strDriverValue(null), // 50 heartbeat_at
			strDriverValue(null) // 51 granted_node
		];
		rows.addRow(...values);
		return rows;
	}

	static function emptyIssueRows():UpdateMockRows {
		return UpdateSqlMocks.rows(issueColumns());
	}

	static function labelRows(labels:Array<String>):UpdateMockRows {
		final rows = UpdateSqlMocks.rows(go.NativeStringSlice.fromArray(["label"]));
		for (label in labels)
			rows.addRow(...SqlTestValues.fromStrings([label]));
		return rows;
	}

	static function hashRows(hash:String):UpdateMockRows {
		final rows = UpdateSqlMocks.rows(go.NativeStringSlice.fromArray(["hash"]));
		rows.addRow(...SqlTestValues.fromStrings([hash]));
		return rows;
	}

	static function emptyIdRows():UpdateMockRows {
		return UpdateSqlMocks.rows(go.NativeStringSlice.fromArray(["id"]));
	}

	static function runTx<T>(database:WriteDB,
			body:beadshx.store.uow.UnitOfWorkTx->beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome<T>):UnitOfWorkResult<T> {
		return SqlUnitOfWorkRunner.runOnce(database, {
			context: ContextPkg.background(),
			readOnly: false,
			closed: false
		}, body);
	}

	static function scalarCountRows(count:Int):UpdateMockRows {
		final rows = UpdateSqlMocks.rows(go.NativeStringSlice.fromArray(["c"]));
		rows.addRow(...SqlTestValues.fromStrings([Std.string(count)]));
		return rows;
	}

	static function execResult(rowsAffected:Int):beadshx.store.uow.SqlWriteBoundary.SqlResult {
		return UpdateSqlMocks.result(StrconvPkg.parseInt("0", 10, 64).value1, StrconvPkg.parseInt(Std.string(rowsAffected), 10, 64).value1);
	}

	static function openMock():UpdateMockConnection {
		final created = UpdateSqlMocks.create();
		assertTrue(created.error == null, "sqlmock.New failed");
		return created;
	}

	static function verifyMock(conn:UpdateMockConnection, label:String):Void {
		final err = conn.mock.verify();
		if (err != null)
			throw '$label: sqlmock expectations unmet: ${err.text()}';
	}

	static function baseRequest(issueId:String, patch:UpdateIssuePatch):UpdateIssueRequest {
		return {
			actor: "alice",
			issueId: issueId,
			nodeId: "node-1",
			patch: patch,
			claim: false,
			forceAssigneeTransfer: false,
			forceClosePolicy: false,
			expectedAssigneeSet: false,
			expectedAssignee: "",
			expectedStatus: null,
			expectedVersion: null,
			provenance: "",
			yamlCustomStatuses: [],
			yamlCustomTypes: []
		};
	}

	static function emptyInvocation():UpdateInvocation {
		return {
			issueIds: ["test-1"],
			status: "",
			statusSet: false,
			priority: "",
			prioritySet: false,
			title: "",
			titleSet: false,
			issueType: "",
			issueTypeSet: false,
			assignee: "",
			assigneeSet: false,
			description: "",
			descriptionSet: false,
			body: "",
			bodySet: false,
			message: "",
			messageSet: false,
			bodyFile: "",
			bodyFileSet: false,
			descriptionFile: "",
			descriptionFileSet: false,
			stdinFlag: false,
			allowEmptyDescription: false,
			design: "",
			designSet: false,
			designFile: "",
			designFileSet: false,
			notes: "",
			notesSet: false,
			appendNotes: "",
			appendNotesSet: false,
			acceptance: "",
			acceptanceSet: false,
			acceptanceCriteria: "",
			acceptanceCriteriaSet: false,
			externalRef: "",
			externalRefSet: false,
			specId: "",
			specIdSet: false,
			estimate: IntAbsent,
			addLabels: [],
			addLabelsSet: false,
			removeLabels: [],
			removeLabelsSet: false,
			setLabels: [],
			setLabelsSet: false,
			parent: "",
			parentSet: false,
			awaitId: "",
			awaitIdSet: false,
			due: "",
			dueSet: false,
			defer: "",
			deferSet: false,
			ephemeralSet: false,
			persistentSet: false,
			noHistorySet: false,
			historySet: false,
			metadataRaw: "",
			metadataSet: false,
			setMetadata: [],
			unsetMetadata: [],
			claim: false,
			force: false,
			ifAssignee: "",
			ifAssigneeSet: false,
			ifStatus: "",
			ifStatusSet: false,
			session: "",
			sessionSet: false
		};
	}

	static function checkPureUpdateRules():Void {
		assertEquals(UpdateRules.canonicalActor("rig.worker--1_a"), "rig_worker_1_a", "canonicalActor");
		assertTrue(UpdateRules.actorMatches("rig.worker-1", "rig_worker_1"), "actorMatches canonical");
		assertTrue(!UpdateRules.actorMatches("alice", "bob"), "actorMatches distinct");

		final pools = UpdateRules.parseClaimPools(" pool-a , pool-b , ");
		assertEquals(pools.length, 2, "parseClaimPools len");
		assertTrue(UpdateRules.isPoolAssignee("pool-a", pools), "isPoolAssignee hit");
		assertTrue(!UpdateRules.isPoolAssignee("alice", pools), "isPoolAssignee miss");

		assertTrue(UpdateRules.validateMetadataKey("team.owner/sub_1") == null, "valid metadata key");
		assertTrue(UpdateRules.validateMetadataKey("1bad") != null, "invalid metadata key digit start");

		switch UpdateRules.parseSetMetadataFlags(["team=platform", "k=a=b"]) {
			case Success(entries):
				assertEquals(entries.length, 2, "set-metadata count");
				assertEquals(entries[0].rawJsonValue, '"platform"', "set-metadata string value");
				assertEquals(entries[1].rawJsonValue, '"a=b"', "set-metadata value with =");
			case Failure(message):
				throw 'unexpected parseSetMetadataFlags failure: $message';
		}
		assertTrue(UpdateRules.parseSetMetadataFlags(["noequals"]).match(Failure(_)), "missing = rejected");
		assertTrue(UpdateRules.errStrayFlagValuePositional(["test-1", "a=1"]) != null, "stray positional detected");
		assertTrue(UpdateRules.errStrayFlagValuePositional(["test-1"]) == null, "clean positional ok");

		assertTrue(UpdateRules.validateIssueUpdatable("t-1", true) != null, "template refused");
		assertTrue(UpdateRules.validateIssueReassignable("t-1", "in_progress", "bob", "alice", "charlie", [], false) != null, "live claim fence");
		assertTrue(UpdateRules.validateIssueReassignable("t-1", "in_progress", "bob", "alice", "charlie", [], true) == null, "force overrides fence");
		assertTrue(UpdateRules.validateIssueReassignable("t-1", "in_progress", "pool-a", "alice", "alice", ["pool-a"], false) == null, "pool claimable");

		assertEquals(UpdateRules.determineEventType("open", true, "closed"), "closed", "event closed");
		assertEquals(UpdateRules.determineEventType("closed", true, "open"), "reopened", "event reopened");
		assertEquals(UpdateRules.determineEventType("open", true, "in_progress"), "status_changed", "event status_changed");
		assertEquals(UpdateRules.determineEventType("open", false, "open"), "updated", "event updated");

		assertTrue(UpdateRules.shouldClearLeaseOnUpdate("in_progress", "alice", true, "open", false, ""), "clear lease on status change");
		assertTrue(!UpdateRules.shouldClearLeaseOnUpdate("in_progress", "alice", false, "", false, ""), "keep lease when unchanged");
		assertTrue(UpdateRules.replacesExistingNotes("old", FieldSet("new")), "replacesExistingNotes true");
		assertTrue(!UpdateRules.replacesExistingNotes("", FieldSet("new")), "replacesExistingNotes empty existing");
		assertTrue(UpdateRules.isGuardMismatchMessage("assignee mismatch: test-1"), "guard mismatch assignee");
		assertTrue(UpdateRules.isGuardMismatchMessage("status mismatch: test-1"), "guard mismatch status");
		assertTrue(!UpdateRules.isGuardMismatchMessage("not found: test-1"), "non-guard error");

		// AllowLastTouchedFallback precedence (cmd/bd/last_touched.go:32-43).
		assertTrue(UpdateRules.allowLastTouchedFallback("1", "1", "true", false), "explicit =1 overrides non-interactive/CI/non-tty");
		assertTrue(UpdateRules.allowLastTouchedFallback("true", "1", "1", false), "explicit =true overrides non-interactive/CI/non-tty");
		assertTrue(!UpdateRules.allowLastTouchedFallback("0", "", "", true), "explicit =0 overrides tty");
		assertTrue(!UpdateRules.allowLastTouchedFallback("false", "", "", true), "explicit =false overrides tty");
		assertTrue(!UpdateRules.allowLastTouchedFallback("yes", "", "", true), "any other explicit value denies");
		assertTrue(!UpdateRules.allowLastTouchedFallback("", "1", "", true), "BD_NON_INTERACTIVE=1 denies");
		assertTrue(!UpdateRules.allowLastTouchedFallback("", "true", "", true), "BD_NON_INTERACTIVE=true denies");
		assertTrue(!UpdateRules.allowLastTouchedFallback("", "", "1", true), "CI=1 denies");
		assertTrue(!UpdateRules.allowLastTouchedFallback("", "", "true", true), "CI=true denies");
		assertTrue(UpdateRules.allowLastTouchedFallback("", "", "", true), "tty allows when env unset");
		assertTrue(!UpdateRules.allowLastTouchedFallback("", "", "", false), "non-tty denies when env unset");
	}

	static function checkUpdateViewHelpers():Void {
		assertEquals(formatUpdateFeedbackId("test-1", "Hello café world", 10), "test-1 — Hello caf…", "UTF-8 title truncation");
		final fakeRead = (path:String) -> switch path {
			case "empty.md": Success("");
			case "desc.md": Success("From file\n");
			case "meta.json": Success('{"env":"prod"}');
			case _: Failure('open $path: no such file');
		};
		final base = emptyInvocation();
		final emptyFileReq:UpdateInvocation = {
			issueIds: base.issueIds,
			status: base.status,
			statusSet: base.statusSet,
			priority: base.priority,
			prioritySet: base.prioritySet,
			title: base.title,
			titleSet: base.titleSet,
			issueType: base.issueType,
			issueTypeSet: base.issueTypeSet,
			assignee: base.assignee,
			assigneeSet: base.assigneeSet,
			description: base.description,
			descriptionSet: base.descriptionSet,
			body: base.body,
			bodySet: base.bodySet,
			message: base.message,
			messageSet: base.messageSet,
			bodyFile: "empty.md",
			bodyFileSet: true,
			descriptionFile: base.descriptionFile,
			descriptionFileSet: base.descriptionFileSet,
			stdinFlag: base.stdinFlag,
			allowEmptyDescription: false,
			design: base.design,
			designSet: base.designSet,
			designFile: "desc.md",
			designFileSet: true,
			notes: base.notes,
			notesSet: base.notesSet,
			appendNotes: base.appendNotes,
			appendNotesSet: base.appendNotesSet,
			acceptance: base.acceptance,
			acceptanceSet: base.acceptanceSet,
			acceptanceCriteria: base.acceptanceCriteria,
			acceptanceCriteriaSet: base.acceptanceCriteriaSet,
			externalRef: base.externalRef,
			externalRefSet: base.externalRefSet,
			specId: base.specId,
			specIdSet: base.specIdSet,
			estimate: base.estimate,
			addLabels: base.addLabels,
			addLabelsSet: base.addLabelsSet,
			removeLabels: base.removeLabels,
			removeLabelsSet: base.removeLabelsSet,
			setLabels: base.setLabels,
			setLabelsSet: base.setLabelsSet,
			parent: base.parent,
			parentSet: base.parentSet,
			awaitId: base.awaitId,
			awaitIdSet: base.awaitIdSet,
			due: base.due,
			dueSet: base.dueSet,
			defer: base.defer,
			deferSet: base.deferSet,
			ephemeralSet: base.ephemeralSet,
			persistentSet: base.persistentSet,
			noHistorySet: base.noHistorySet,
			historySet: base.historySet,
			metadataRaw: "@meta.json",
			metadataSet: true,
			setMetadata: base.setMetadata,
			unsetMetadata: base.unsetMetadata,
			claim: base.claim,
			force: base.force,
			ifAssignee: base.ifAssignee,
			ifAssigneeSet: base.ifAssigneeSet,
			ifStatus: base.ifStatus,
			ifStatusSet: base.ifStatusSet,
			session: base.session,
			sessionSet: base.sessionSet
		};
		assertTrue(resolveUpdateDescription(emptyFileReq, fakeRead, goQuote).match(Failure(_)), "empty body-file refused without --allow-empty-description");
		final stdinConflictReq:UpdateInvocation = {
			issueIds: base.issueIds,
			status: base.status,
			statusSet: base.statusSet,
			priority: base.priority,
			prioritySet: base.prioritySet,
			title: base.title,
			titleSet: base.titleSet,
			issueType: base.issueType,
			issueTypeSet: base.issueTypeSet,
			assignee: base.assignee,
			assigneeSet: base.assigneeSet,
			description: "inline",
			descriptionSet: true,
			body: base.body,
			bodySet: base.bodySet,
			message: base.message,
			messageSet: base.messageSet,
			bodyFile: base.bodyFile,
			bodyFileSet: base.bodyFileSet,
			descriptionFile: base.descriptionFile,
			descriptionFileSet: base.descriptionFileSet,
			stdinFlag: true,
			allowEmptyDescription: false,
			design: base.design,
			designSet: base.designSet,
			designFile: base.designFile,
			designFileSet: base.designFileSet,
			notes: base.notes,
			notesSet: base.notesSet,
			appendNotes: base.appendNotes,
			appendNotesSet: base.appendNotesSet,
			acceptance: base.acceptance,
			acceptanceSet: base.acceptanceSet,
			acceptanceCriteria: base.acceptanceCriteria,
			acceptanceCriteriaSet: base.acceptanceCriteriaSet,
			externalRef: base.externalRef,
			externalRefSet: base.externalRefSet,
			specId: base.specId,
			specIdSet: base.specIdSet,
			estimate: base.estimate,
			addLabels: base.addLabels,
			addLabelsSet: base.addLabelsSet,
			removeLabels: base.removeLabels,
			removeLabelsSet: base.removeLabelsSet,
			setLabels: base.setLabels,
			setLabelsSet: base.setLabelsSet,
			parent: base.parent,
			parentSet: base.parentSet,
			awaitId: base.awaitId,
			awaitIdSet: base.awaitIdSet,
			due: base.due,
			dueSet: base.dueSet,
			defer: base.defer,
			deferSet: base.deferSet,
			ephemeralSet: base.ephemeralSet,
			persistentSet: base.persistentSet,
			noHistorySet: base.noHistorySet,
			historySet: base.historySet,
			metadataRaw: base.metadataRaw,
			metadataSet: base.metadataSet,
			setMetadata: base.setMetadata,
			unsetMetadata: base.unsetMetadata,
			claim: base.claim,
			force: base.force,
			ifAssignee: base.ifAssignee,
			ifAssigneeSet: base.ifAssigneeSet,
			ifStatus: base.ifStatus,
			ifStatusSet: base.ifStatusSet,
			session: base.session,
			sessionSet: base.sessionSet
		};
		switch resolveUpdateDescription(stdinConflictReq, fakeRead, goQuote) {
			case Failure(msg):
				assertTrue(msg.indexOf("[stdin description]") >= 0, 'expected stdin/description conflict, got $msg');
			case Success(_):
				throw "expected --stdin + --description refusal";
		}
		switch resolveUpdateDesign(emptyFileReq, fakeRead) {
			case Success(r):
				assertEquals(r.value, "From file\n", "design-file verbatim");
			case Failure(m):
				throw 'design-file failed: $m';
		}
		switch resolveUpdateMetadata(emptyFileReq, fakeRead) {
			case Success(raw):
				assertEquals(raw, '{"env":"prod"}', "metadata @file");
			case Failure(m):
				throw 'metadata @file failed: $m';
		}
		final failJson = renderUpdateFailuresJson([{id: "test-1", error: "status mismatch: bad", guardMismatch: true}], 1, false);
		assertTrue(failJson.indexOf('"guard_mismatch":true') >= 0, "guard_mismatch rendered in failure JSON");
	}

	static function checkMetadataPatchPure():Void {
		// Merge + canonical no-op detection.
		switch JsonValue.applyMetadataPatch('{"a":1,"b":"two"}', null, [{key: "b", rawJsonValue: '"two"'}], []) {
			case Success(res):
				assertTrue(!res.changed, "identical set-metadata must be canonical no-op");
			case Failure(m):
				throw 'noop metadata failed: $m';
		}
		switch JsonValue.applyMetadataPatch('{"a":1}', null, [{key: "team", rawJsonValue: '"platform"'}], ["a"]) {
			case Success(res):
				assertTrue(res.changed, "set+unset changed");
				assertEquals(res.json, '{"team":"platform"}', "set+unset compact json");
			case Failure(m):
				throw 'set+unset metadata failed: $m';
		}
	}

	static function checkNonUtcDeferLocalDisplay():Void {
		// Runs under TZ=America/Chicago in test-sql-error-contracts.sh:
		// 2026-01-15T18:30:00Z is 2026-01-15 12:30 CST (UTC-6), not 18:30!
		final now = parseUtc("2026-06-01T12:00:00Z");
		switch TimeParsing.parseCreateDateTimeAt("2026-01-15T18:30:00Z", now) {
			case CreateDateTimeFailed(m):
				throw 'parseCreateDateTimeAt failed: $m';
			case CreateDateTimeParsed(parsed):
				assertTrue(parsed.inPast, "past timestamp detected");
				assertEquals(parsed.utcSql, "2026-01-15 18:30:00", "utcSql");
				assertEquals(parsed.localDisplay, "2026-01-15 12:30", "localDisplay honors TZ=America/Chicago");
		}
	}

	static function checkScalarUpdateAndDoltCommit():Void {
		final conn = openMock();
		final now = parseUtc("2026-06-01T12:05:00Z");
		final before:MockIssueOpts = {
			id: "test-1",
			title: "Old",
			status: "open",
			priority: 2,
			assignee: "",
			notes: "",
			metadata: "{}",
			rowLock: "100",
			isWisp: false
		};
		final after:MockIssueOpts = {
			id: "test-1",
			title: "New",
			status: "in_progress",
			priority: 1,
			assignee: "",
			notes: "",
			metadata: "{}",
			rowLock: "999",
			isWisp: false
		};

		conn.mock.expectBegin();
		// loadIssueAndLabelsInTx: wisps miss, issues hit + labels
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		// UPDATE issues
		conn.mock.expectExec("UPDATE issues SET .* WHERE id = \\?").result(execResult(1));
		// ManageLeaseOnUpdate -> DELETE FROM leases
		conn.mock.expectExec("DELETE FROM leases WHERE issue_id = \\?").result(execResult(0));
		// Record audit event (same-content ordinal scan + INSERT)
		conn.mock.expectQuery("SELECT id FROM events").rows(emptyIdRows());
		conn.mock.expectExec("INSERT INTO events").result(execResult(1));
		// hydrate after update
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(after));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		// SQL commit, then Dolt stage + commit ('bd: update test-1'), then close.
		conn.mock.expectCommit();
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status s").rows(scalarCountRows(1));
		conn.mock.expectExec("CALL DOLT_ADD").result(execResult(0));
		conn.mock.expectExec("CALL DOLT_ADD").result(execResult(0));
		conn.mock.expectQuery("SELECT COUNT\\(\\*\\) FROM dolt_status WHERE staged = 1").rows(scalarCountRows(1));
		conn.mock.expectQuery("CALL DOLT_COMMIT").rows(hashRows("0123456789abcdef0123456789abcdef"));
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: FieldSet("New"),
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: FieldSet("in_progress"),
			priority: FieldSet(1),
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};

		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, baseRequest("test-1", patch), true, now, "999"));
		switch outcome {
			case UoWCommitted(res, _, doltCommitted):
				assertTrue(res.changed, "scalar update changed=true");
				assertTrue(doltCommitted, "scalar update doltCommitted=true");
				assertEquals(res.issue.title, "New", "hydrated title");
				assertEquals(res.issue.status, "in_progress", "hydrated status");
			case UoWFailed(failure):
				throw 'expected UoWCommitted, got ${failure.kind}: ${failure.message}';
		}
		verifyMock(conn, "checkScalarUpdateAndDoltCommit");
	}

	static function checkNoopElisionWritesNothing():Void {
		final conn = openMock();
		final now = parseUtc("2026-06-01T12:05:00Z");
		final before:MockIssueOpts = {
			id: "test-1",
			title: "Same",
			status: "open",
			priority: 2,
			assignee: "",
			notes: "",
			metadata: "{}",
			rowLock: "100",
			isWisp: false
		};

		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows(["alpha"]));
		// Hydrate read (zero UPDATE, zero INSERT INTO events, zero DOLT_ADD/DOLT_COMMIT!)
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows(["alpha"]));
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: FieldSet("Same"),
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: base.status,
			priority: FieldSet(2),
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};

		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, baseRequest("test-1", patch), true, now, "999"));
		switch outcome {
			case UoWCommitted(res, _, doltCommitted):
				assertTrue(!res.changed, "no-op must return changed=false");
				assertTrue(!doltCommitted, "no-op must not Dolt-commit");
				assertEquals(res.issue.labels.length, 1, "preserved hydrated labels");
			case UoWFailed(failure):
				throw 'expected UoWCommitted, got ${failure.kind}: ${failure.message}';
		}
		verifyMock(conn, "checkNoopElisionWritesNothing");
	}

	static function checkIfStatusGuardMismatchRollsBack():Void {
		final conn = openMock();
		final before:MockIssueOpts = {
			id: "test-1",
			title: "Title",
			status: "in_progress",
			priority: 2,
			assignee: "bob",
			notes: "",
			metadata: "{}",
			rowLock: "100",
			isWisp: false
		};
		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: FieldSet("Next"),
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: base.status,
			priority: base.priority,
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};
		final req:UpdateIssueRequest = {
			actor: "alice",
			issueId: "test-1",
			nodeId: "node-1",
			patch: patch,
			claim: false,
			forceAssigneeTransfer: false,
			forceClosePolicy: false,
			expectedAssigneeSet: false,
			expectedAssignee: "",
			expectedStatus: "open",
			expectedVersion: null,
			provenance: "",
			yamlCustomStatuses: [],
			yamlCustomTypes: []
		};
		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, req, true));
		switch outcome {
			case UoWFailed(failure) if (failure.kind == CallbackFailed):
				assertTrue(UpdateRules.isGuardMismatchMessage(failure.message), 'expected guard mismatch, got ${failure.message}');
			case other:
				throw 'expected CallbackFailed, got $other';
		}
		verifyMock(conn, "checkIfStatusGuardMismatchRollsBack");
	}

	static function checkIfAssigneeGuardMismatchAndCanonicalMatch():Void {
		final conn = openMock();
		final before:MockIssueOpts = {
			id: "test-1",
			title: "Title",
			status: "in_progress",
			priority: 2,
			assignee: "bob",
			notes: "",
			metadata: "{}",
			rowLock: "100",
			isWisp: false
		};
		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: FieldSet("Next"),
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: base.status,
			priority: base.priority,
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};
		final req:UpdateIssueRequest = {
			actor: "alice",
			issueId: "test-1",
			nodeId: "node-1",
			patch: patch,
			claim: false,
			forceAssigneeTransfer: false,
			forceClosePolicy: false,
			expectedAssigneeSet: true,
			expectedAssignee: "",
			expectedStatus: null,
			expectedVersion: null,
			provenance: "",
			yamlCustomStatuses: [],
			yamlCustomTypes: []
		};
		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, req, true));
		switch outcome {
			case UoWFailed(failure) if (failure.kind == CallbackFailed):
				assertTrue(UpdateRules.isGuardMismatchMessage(failure.message), 'expected assignee guard mismatch, got ${failure.message}');
			case other:
				throw 'expected CallbackFailed, got $other';
		}
		verifyMock(conn, "checkIfAssigneeGuardMismatchAndCanonicalMatch");
	}

	static function checkExpectedVersionMismatchRollsBack():Void {
		final conn = openMock();
		final before:MockIssueOpts = {
			id: "test-1",
			title: "Title",
			status: "open",
			priority: 2,
			assignee: "",
			notes: "",
			metadata: "{}",
			rowLock: "777",
			isWisp: false
		};
		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: FieldSet("Next"),
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: base.status,
			priority: base.priority,
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};
		final req:UpdateIssueRequest = {
			actor: "alice",
			issueId: "test-1",
			nodeId: "node-1",
			patch: patch,
			claim: false,
			forceAssigneeTransfer: false,
			forceClosePolicy: false,
			expectedAssigneeSet: false,
			expectedAssignee: "",
			expectedStatus: null,
			expectedVersion: "123",
			provenance: "",
			yamlCustomStatuses: [],
			yamlCustomTypes: []
		};
		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, req, true));
		switch outcome {
			case UoWFailed(failure) if (failure.kind == CallbackFailed):
				assertTrue(StringTools.startsWith(failure.message, "version mismatch:"), 'expected version mismatch, got ${failure.message}');
			case other:
				throw 'expected CallbackFailed, got $other';
		}
		verifyMock(conn, "checkExpectedVersionMismatchRollsBack");
	}

	static function checkClosePolicyOpenChildrenAndForce():Void {
		final conn = openMock();
		final before:MockIssueOpts = {
			id: "test-epic",
			title: "Epic",
			status: "open",
			priority: 1,
			assignee: "",
			notes: "",
			metadata: "{}",
			rowLock: "100",
			isWisp: false
		};
		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		// touchCloseCoordinationInTx -> REPLACE INTO local_metadata (dependencies + wisp_dependencies)
		conn.mock.expectExec("REPLACE INTO local_metadata").result(execResult(1));
		conn.mock.expectExec("REPLACE INTO local_metadata").result(execResult(1));
		// count open durable children -> 1; count open wisp children -> 0
		conn.mock.expectQuery("SELECT COUNT\\(DISTINCT d.issue_id\\) FROM dependencies").rows(scalarCountRows(1));
		conn.mock.expectQuery("SELECT COUNT\\(DISTINCT d.issue_id\\) FROM wisp_dependencies").rows(scalarCountRows(0));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: base.title,
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: FieldSet("closed"),
			priority: base.priority,
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};
		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, baseRequest("test-epic", patch), true));
		switch outcome {
			case UoWFailed(failure) if (failure.kind == ValidationFailed):
				assertEquals(failure.message, "cannot close test-epic: 1 open child issue(s); close children first or use --force to override",
					"close policy error");
			case other:
				throw 'expected ValidationFailed, got $other';
		}
		verifyMock(conn, "checkClosePolicyOpenChildrenAndForce");
	}

	static function checkAppendNotesAndBatchDeferred():Void {
		final conn = openMock();
		final now = parseUtc("2026-06-01T12:05:00Z");
		final before:MockIssueOpts = {
			id: "test-1",
			title: "Title",
			status: "open",
			priority: 2,
			assignee: "",
			notes: "line 1",
			metadata: "{}",
			rowLock: "100",
			isWisp: false
		};
		final after:MockIssueOpts = {
			id: "test-1",
			title: "Title",
			status: "open",
			priority: 2,
			assignee: "",
			notes: "line 1\nline 2",
			metadata: "{}",
			rowLock: "999",
			isWisp: false
		};

		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		conn.mock.expectExec("UPDATE issues SET .*notes.* WHERE id = \\?").result(execResult(1));
		conn.mock.expectQuery("SELECT id FROM events").rows(emptyIdRows());
		conn.mock.expectExec("INSERT INTO events").result(execResult(1));
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(after));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		// commitNow=false skips DOLT_ADD / DOLT_COMMIT!
		conn.mock.expectCommit();
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: base.title,
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: FieldSet("line 2"),
			specId: base.specId,
			awaitId: base.awaitId,
			status: base.status,
			priority: base.priority,
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};

		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, baseRequest("test-1", patch), false, now, "999"));
		switch outcome {
			case UoWCommitted(res, _, doltCommitted):
				assertTrue(res.changed, "append-notes changed=true");
				assertTrue(!doltCommitted, "batch deferred must not Dolt-commit");
				assertEquals(res.issue.notes, "line 1\nline 2", "appended notes");
			case UoWFailed(failure):
				throw 'expected UoWCommitted, got ${failure.kind}: ${failure.message}';
		}
		verifyMock(conn, "checkAppendNotesAndBatchDeferred");
	}

	static function checkMidTxErrorRollsBack():Void {
		final conn = openMock();
		final before:MockIssueOpts = {
			id: "test-1",
			title: "Title",
			status: "open",
			priority: 2,
			assignee: "",
			notes: "",
			metadata: "{}",
			rowLock: "100",
			isWisp: false
		};
		conn.mock.expectBegin();
		conn.mock.expectQuery("SELECT .* FROM wisps").rows(emptyIssueRows());
		conn.mock.expectQuery("SELECT .* FROM issues").rows(mockIssueRows(before));
		conn.mock.expectQuery("SELECT label FROM labels").rows(labelRows([]));
		conn.mock.expectExec("UPDATE issues SET .* WHERE id = \\?").fail(UpdateErrors.create("injected disk full"));
		conn.mock.expectRollback();
		conn.mock.expectClose();

		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: FieldSet("Broken"),
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: base.status,
			priority: base.priority,
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: base.metadata,
			persistence: base.persistence
		};
		final outcome = runTx(conn.database, tx -> SqlUpdateWriter.updateIssueInTx(tx, baseRequest("test-1", patch), true));
		switch outcome {
			case UoWFailed(failure) if (failure.kind == StorageError):
				assertTrue(failure.message.indexOf("injected disk full") >= 0, 'expected injected error, got ${failure.message}');
			case other:
				throw 'expected StorageError, got $other';
		}
		verifyMock(conn, "checkMidTxErrorRollsBack");
	}
}
