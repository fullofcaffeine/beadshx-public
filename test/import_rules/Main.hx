import beadshx.cli.ImportView.ImportResultView;
import beadshx.cli.ImportView.emptyFileImportResult;
import beadshx.cli.ImportView.importHelp;
import beadshx.cli.ImportView.renderChunkProgress;
import beadshx.cli.ImportView.renderDeferredDepProgress;
import beadshx.cli.ImportView.renderEmptyFileHuman;
import beadshx.cli.ImportView.renderImportDryRunHuman;
import beadshx.cli.ImportView.renderImportJson;
import beadshx.cli.ImportView.renderImportOutcomeHuman;
import beadshx.store.ImportRules;
import beadshx.store.ImportRules.ImportChangePlan;
import beadshx.store.ImportRules.ImportDependency;
import beadshx.store.ImportRules.ImportIssue;
import beadshx.store.ImportRules.ImportJsonlLineOutcome;
import beadshx.store.ImportRules.LocalIssueComparable;
import beadshx.store.OptionalInt;
import haxe.Int64;

/**
	Pure target-neutral `--interp` unit tests for `ImportRules` and `ImportView`
	(`beadshx-m10-06`: `bd import`).
**/
class Main {
	static var checks:Int = 0;

	/** Runs all pure `bd import` domain rule and rendering assertions. */
	static function main():Void {
		testJsonlLineParsing();
		testWispPlaneResolution();
		testCharDeviceDetection();
		testTimestampParsing();
		testTitleDedup();
		testThirteenFieldDiffSummary();
		testStalePreFilterAndTies();
		testDryRunClassification();
		testOutcomeAssembly();
		testMixedBucketDependencyFilter();
		testKahnChunkOrderingAndSplitting();
		testValidationHashAndCommitMessage();
		testImportViewRendering();
		Sys.println('import_rules: PASS ($checks checks)');
	}

	static function assertTrue(condition:Bool, label:String):Void {
		checks++;
		if (!condition)
			throw 'FAIL: $label';
	}

	static function assertEquals<T>(expected:T, actual:T, label:String):Void {
		checks++;
		if (expected != actual)
			throw 'FAIL: $label\n  expected: $expected\n  actual:   $actual';
	}

	static function assertArrayEquals(expected:Array<String>, actual:Array<String>, label:String):Void {
		assertEquals(expected.length, actual.length, '$label (length)');
		for (i in 0...expected.length)
			assertEquals(expected[i], actual[i], '$label[$i]');
	}

	static function makeIssue(id:String, title:String, ?opts:{
		?status:String,
		?priority:Int,
		?issueType:String,
		?assignee:String,
		?description:String,
		?design:String,
		?acceptanceCriteria:String,
		?notes:String,
		?closeReason:String,
		?externalRef:Null<String>,
		?estimatedMinutes:OptionalInt,
		?metadata:String,
		?updatedAt:String,
		?closedAt:Null<String>,
		?ephemeral:Bool,
		?noHistory:Bool,
		?wispPlaneOverride:Null<Bool>,
		?labels:Array<String>,
		?dependencies:Array<ImportDependency>
	}):ImportIssue {
		final o = opts != null ? opts : {};
		return {
			id: id,
			title: title,
			description: o.description != null ? o.description : "",
			design: o.design != null ? o.design : "",
			acceptanceCriteria: o.acceptanceCriteria != null ? o.acceptanceCriteria : "",
			notes: o.notes != null ? o.notes : "",
			specId: "",
			status: o.status != null ? o.status : "open",
			priority: o.priority != null ? o.priority : 2,
			issueType: o.issueType != null ? o.issueType : "task",
			assignee: o.assignee != null ? o.assignee : "",
			owner: "",
			estimatedMinutes: o.estimatedMinutes != null ? o.estimatedMinutes : IntAbsent,
			createdAt: "2026-04-01T10:00:00Z",
			createdBy: "alice",
			updatedAt: o.updatedAt != null ? o.updatedAt : "2026-04-01T10:00:00Z",
			startedAt: null,
			closedAt: o.closedAt,
			closeReason: o.closeReason != null ? o.closeReason : "",
			closedBySession: "",
			leaseExpiresAt: null,
			heartbeatAt: null,
			leaseGrantedNode: "",
			dueAt: null,
			deferUntil: null,
			externalRef: o.externalRef,
			sourceSystem: "",
			sourceRepo: "",
			metadata: o.metadata != null ? o.metadata : "",
			compactionLevel: 0,
			compactedAt: null,
			compactedAtCommit: null,
			originalSize: 0,
			labels: o.labels != null ? o.labels : [],
			dependencies: o.dependencies != null ? o.dependencies : [],
			comments: [],
			sender: "",
			ephemeral: o.ephemeral == true,
			noHistory: o.noHistory == true,
			wispType: "",
			storageClass: "",
			pinned: false,
			isTemplate: false,
			bondedFrom: [],
			awaitType: "",
			awaitId: "",
			timeoutNanos: Int64.ofInt(0),
			waiters: [],
			molType: "",
			workType: "",
			eventKind: "",
			actor: "",
			target: "",
			payload: "",
			wispPlaneOverride: o.wispPlaneOverride
		};
	}

	static function makeLocal(id:String, title:String, updatedAt:String, ?opts:{
		?status:String,
		?priority:Int,
		?issueType:String,
		?assignee:String,
		?description:String,
		?design:String,
		?acceptanceCriteria:String,
		?notes:String,
		?closeReason:String,
		?externalRef:Null<String>,
		?estimatedMinutes:OptionalInt,
		?metadata:String
	}):LocalIssueComparable {
		final o = opts != null ? opts : {};
		return {
			id: id,
			status: o.status != null ? o.status : "open",
			priority: o.priority != null ? o.priority : 2,
			issueType: o.issueType != null ? o.issueType : "task",
			assignee: o.assignee != null ? o.assignee : "",
			title: title,
			description: o.description != null ? o.description : "",
			design: o.design != null ? o.design : "",
			acceptanceCriteria: o.acceptanceCriteria != null ? o.acceptanceCriteria : "",
			notes: o.notes != null ? o.notes : "",
			closeReason: o.closeReason != null ? o.closeReason : "",
			externalRef: o.externalRef,
			estimatedMinutes: o.estimatedMinutes != null ? o.estimatedMinutes : IntAbsent,
			metadata: o.metadata != null ? o.metadata : "",
			updatedAt: updatedAt
		};
	}

	static function makeDep(src:String, dst:String, depType:String):ImportDependency {
		return {
			id: "",
			issueId: src,
			dependsOnId: dst,
			depType: depType,
			createdAt: "",
			createdBy: "",
			metadata: "",
			threadId: ""
		};
	}

	static function testJsonlLineParsing():Void {
		// Empty line -> skipped.
		assertEquals(true, ImportRules.parseJsonlLine("").match(LineSkipped), "empty line skipped");

		// Schema header -> skipped.
		assertEquals(true, ImportRules.parseJsonlLine('{"_schema":"beads-jsonl/1","_dolt_branch":"main","_sort":"stable-v1"}').match(LineSkipped),
			"_schema header skipped");

		// Tombstone -> skipped.
		assertEquals(true, ImportRules.parseJsonlLine('{"id":"bd-1","title":"Removed","status":"tombstone"}').match(LineSkipped), "tombstone skipped");

		// Memory record with non-empty key and value -> LineMemory.
		switch ImportRules.parseJsonlLine('{"_type":"memory","key":"arch","value":"use pure rules"}') {
			case LineMemory(mem):
				assertEquals("arch", mem.key, "memory key");
				assertEquals("use pure rules", mem.value, "memory value");
			case other:
				throw 'expected LineMemory, got $other';
		}

		// Memory record with empty key or value -> skipped.
		assertEquals(true, ImportRules.parseJsonlLine('{"_type":"memory","key":"arch","value":""}').match(LineSkipped), "empty memory value skipped");
		assertEquals(true, ImportRules.parseJsonlLine('{"_type":"memory","key":"","value":"abc"}').match(LineSkipped), "empty memory key skipped");

		// Minimal issue defaults + preserved priority 0 + unknown fields ignored.
		switch ImportRules.parseJsonlLine('{"title":"Zero prio","priority":0,"unknown_extra":{"nested":[1,2,3]}}') {
			case LineIssue(issue):
				assertEquals("Zero prio", issue.title, "minimal title");
				assertEquals("open", issue.status, "default status");
				assertEquals("task", issue.issueType, "default issue_type");
				assertEquals(0, issue.priority, "priority 0 preserved");
				assertEquals(null, issue.wispPlaneOverride, "default wispPlaneOverride null");
			case other:
				throw 'expected LineIssue, got $other';
		}

		// Full issue record including string AND legacy int64 comment IDs, BondRef proto_id, raw metadata, labels, deps.
		final fullLine = '{"id":"bd-10","title":"Full <row>","description":"Body","design":"D","acceptance_criteria":"AC","notes":"N",'
			+ '"status":"in_progress","priority":1,"issue_type":"bug","assignee":"alice","owner":"bob","estimated_minutes":45,'
			+ '"created_at":"2026-04-01T10:00:00Z","updated_at":"2026-04-01T12:00:00Z","external_ref":"gh-42","source_system":"github",'
			+ '"metadata":{"team":"core","flags":[true,null]},"labels":["p1","backend"],'
			+ '"dependencies":[{"issue_id":"bd-10","depends_on_id":"bd-9","type":"blocks","created_by":"alice"}],'
			+ '"comments":[{"id":"cmt-uuid","author":"alice","text":"str id","created_at":"2026-04-01T11:00:00Z"},'
			+ '{"id":9876543210,"author":"bob","text":"int64 id","created_at":"2026-04-01T11:01:00Z"}],'
			+ '"bonded_from":[{"proto_id":"proto-1","bond_type":"sequential","bond_point":"step1"}],'
			+ '"timeout":5000000000,"waiters":["w1","w2"],"pinned":true}';
		switch ImportRules.parseJsonlLine(fullLine) {
			case LineIssue(issue):
				assertEquals("bd-10", issue.id, "full id");
				assertEquals("Full <row>", issue.title, "full title");
				assertEquals(1, issue.priority, "full priority");
				assertEquals("bug", issue.issueType, "full issueType");
				assertEquals("in_progress", issue.status, "full status");
				assertEquals("alice", issue.assignee, "full assignee");
				assertEquals("gh-42", issue.externalRef, "full externalRef");
				assertTrue(issue.estimatedMinutes.match(IntPresent(45)), "full estimatedMinutes");
				assertEquals('{"team":"core","flags":[true,null]}', issue.metadata, "raw metadata preserved");
				assertArrayEquals(["p1", "backend"], issue.labels, "full labels");
				assertEquals(1, issue.dependencies.length, "full deps len");
				assertEquals("bd-9", issue.dependencies[0].dependsOnId, "full dep target");
				assertEquals("blocks", issue.dependencies[0].depType, "full dep type");
				assertEquals(2, issue.comments.length, "full comments len");
				assertEquals("cmt-uuid", issue.comments[0].id, "string comment id");
				assertEquals("9876543210", issue.comments[1].id, "legacy int64 comment id");
				assertEquals(1, issue.bondedFrom.length, "bondedFrom len");
				assertEquals("proto-1", issue.bondedFrom[0].sourceId, "proto_id fallback");
				assertEquals("5000000000", Int64.toStr(issue.timeoutNanos), "timeout_ns");
				assertArrayEquals(["w1", "w2"], issue.waiters, "waiters");
				assertEquals(true, issue.pinned, "pinned");
			case other:
				throw 'expected full LineIssue, got $other';
		}

		// Invalid JSON -> LineError.
		assertEquals(true, ImportRules.parseJsonlLine("{bad json").match(LineError(_)), "invalid JSON returns LineError");
		assertEquals(true, ImportRules.parseJsonlLine("[1,2,3]").match(LineError(_)), "array line returns LineError");
	}

	static function testWispPlaneResolution():Void {
		// Explicit wisp_plane: true -> wispPlaneOverride = true -> isWisp = true.
		switch ImportRules.parseJsonlLine('{"id":"bd-nh","title":"No history","no_history":true,"wisp_plane":true}') {
			case LineIssue(issue):
				assertEquals(true, issue.wispPlaneOverride, "wisp_plane=true override");
				assertEquals(true, ImportRules.isWisp(issue), "wisp_plane=true isWisp");
			case other:
				throw 'unexpected: $other';
		}

		// Legacy "wisp": true without "ephemeral" -> sets ephemeral=true, isWisp=true.
		switch ImportRules.parseJsonlLine('{"id":"bd-leg","title":"Legacy wisp","wisp":true}') {
			case LineIssue(issue):
				assertEquals(true, issue.ephemeral, "legacy wisp sets ephemeral");
				assertEquals(true, ImportRules.isWisp(issue), "legacy wisp isWisp");
			case other:
				throw 'unexpected: $other';
		}

		// Promoted no_history without wisp_plane and without ephemeral -> durable (wispPlaneOverride = false).
		switch ImportRules.parseJsonlLine('{"id":"bd-prom","title":"Promoted","no_history":true}') {
			case LineIssue(issue):
				assertEquals(false, issue.wispPlaneOverride, "promoted no_history override false");
				assertEquals(false, ImportRules.isWisp(issue), "promoted no_history isWisp false");
			case other:
				throw 'unexpected: $other';
		}

		// Explicit ephemeral: true -> isWisp = true.
		switch ImportRules.parseJsonlLine('{"id":"bd-eph","title":"Ephemeral","ephemeral":true}') {
			case LineIssue(issue):
				assertEquals(true, ImportRules.isWisp(issue), "ephemeral isWisp true");
			case other:
				throw 'unexpected: $other';
		}
	}

	static function testCharDeviceDetection():Void {
		assertEquals(true, ImportRules.modeTextIsCharDevice("Dcrw-rw-rw-"), "char device /dev/null");
		assertEquals(true, ImportRules.modeTextIsCharDevice("crw--w----"), "char device tty");
		assertEquals(false, ImportRules.modeTextIsCharDevice("prw-rw----"), "fifo pipe");
		assertEquals(false, ImportRules.modeTextIsCharDevice("-rw-r--r--"), "regular file");
		assertEquals(false, ImportRules.modeTextIsCharDevice("drwxr-xr-x"), "directory");
	}

	static function testTimestampParsing():Void {
		final utc = ImportRules.parseTimestampEpochSeconds("2026-04-01T12:30:45Z");
		final offset = ImportRules.parseTimestampEpochSeconds("2026-04-01T07:30:45-05:00");
		final frac = ImportRules.parseTimestampEpochSeconds("2026-04-01T12:30:45.987654Z");
		final mysql = ImportRules.parseTimestampEpochSeconds("2026-04-01 12:30:45");
		assertTrue(utc != null, "utc parsed");
		assertEquals(Int64.toStr(utc), Int64.toStr(offset), "timezone offset equals UTC");
		assertEquals(Int64.toStr(utc), Int64.toStr(frac), "sub-second truncated to 1s");
		assertEquals(Int64.toStr(utc), Int64.toStr(mysql), "MySQL datetime equals RFC3339");
		assertEquals("2026-04-01 12:30:45", ImportRules.formatEpochSecondsSqlUtc(utc), "formatted UTC SQL");
		assertEquals(true, ImportRules.isZeroTimestamp(""), "empty is zero");
		assertEquals(true, ImportRules.isZeroTimestamp("0001-01-01T00:00:00Z"), "Go zero time is zero");
		assertEquals(false, ImportRules.isZeroTimestamp("2026-04-01T12:30:45Z"), "real timestamp non-zero");
	}

	static function testTitleDedup():Void {
		final existing = [
			{title: "Open Bug", status: "open"},
			{title: "Closed Bug", status: "closed"},
			{title: "Active Wisp", status: "in_progress"}
		];
		final incoming = [
			makeIssue("bd-1", "open bug"),
			makeIssue("bd-2", "Closed Bug"),
			makeIssue("bd-3", "ACTIVE WISP"),
			makeIssue("bd-4", "Brand New")
		];
		final res = ImportRules.filterDuplicatesByTitle(incoming, existing);
		assertEquals(2, res.skipped, "dedup skipped open+in_progress");
		assertArrayEquals(["bd-2", "bd-4"], [for (i in res.kept) i.id], "dedup kept closed-title and brand-new");
	}

	static function testThirteenFieldDiffSummary():Void {
		final local = makeLocal("bd-1", "Old Title", "2026-04-01T10:00:00Z", {
			status: "open",
			priority: 2,
			issueType: "task",
			assignee: "alice",
			description: "d1",
			design: "g1",
			acceptanceCriteria: "ac1",
			notes: "n1",
			closeReason: "",
			externalRef: "gh-1",
			estimatedMinutes: IntPresent(30),
			metadata: '{"a":1}'
		});
		final incomingAllChanged = makeIssue("bd-1", "New Title", {
			status: "closed",
			priority: 0,
			issueType: "bug",
			assignee: "bob",
			description: "d2",
			design: "g2",
			acceptanceCriteria: "ac2",
			notes: "n2",
			closeReason: "fixed",
			externalRef: "gh-2",
			estimatedMinutes: IntPresent(60),
			metadata: '{"a":2}'
		});
		assertEquals("status open \u2192 closed, priority 2 \u2192 0, type task \u2192 bug, assignee, title, description, design, acceptance_criteria, notes, close_reason, external_ref, estimate, metadata",
			ImportRules.importRowChangeSummary(local, incomingAllChanged), "exact 13-field order");

		// Clearing notes -> "notes cleared".
		final clearedNotes = makeIssue("bd-1", "Old Title", {
			status: "open",
			priority: 2,
			issueType: "task",
			assignee: "alice",
			description: "d1",
			design: "g1",
			acceptanceCriteria: "ac1",
			notes: "",
			closeReason: "",
			externalRef: "gh-1",
			estimatedMinutes: IntPresent(30),
			metadata: '{"a":1}'
		});
		assertEquals("notes cleared", ImportRules.importRowChangeSummary(local, clearedNotes), "notes cleared");

		// Identical row -> "".
		final identical = makeIssue("bd-1", "Old Title", {
			status: "open",
			priority: 2,
			issueType: "task",
			assignee: "alice",
			description: "d1",
			design: "g1",
			acceptanceCriteria: "ac1",
			notes: "n1",
			closeReason: "",
			externalRef: "gh-1",
			estimatedMinutes: IntPresent(30),
			metadata: '{"a":1}'
		});
		assertEquals("", ImportRules.importRowChangeSummary(local, identical), "identical row produces empty diff");
	}

	static function testStalePreFilterAndTies():Void {
		final localById = new Map<String, LocalIssueComparable>();
		localById.set("bd-stale", makeLocal("bd-stale", "Local", "2026-04-01T12:00:00Z"));
		localById.set("bd-tie-diff", makeLocal("bd-tie-diff", "Local Tie", "2026-04-01T12:00:00Z"));
		localById.set("bd-tie-same", makeLocal("bd-tie-same", "Same", "2026-04-01T12:00:00Z"));
		localById.set("bd-newer", makeLocal("bd-newer", "Old", "2026-04-01T12:00:00Z"));
		localById.set("bd-zero", makeLocal("bd-zero", "Zero", "2026-04-01T12:00:00Z"));

		final incoming = [
			makeIssue("bd-stale", "Older", {updatedAt: "2026-04-01T11:59:59Z"}),
			makeIssue("bd-tie-diff", "Incoming Tie", {updatedAt: "2026-04-01T12:00:00.900Z"}),
			makeIssue("bd-tie-same", "Same", {updatedAt: "2026-04-01T12:00:00Z"}),
			makeIssue("bd-newer", "Updated", {updatedAt: "2026-04-01T12:00:01Z", priority: 0}),
			makeIssue("bd-zero", "Zero Update", {updatedAt: ""}),
			makeIssue("bd-new", "Brand New", {updatedAt: "2026-04-01T10:00:00Z"})
		];

		final res = ImportRules.filterStaleImportIssues(incoming, localById);
		assertArrayEquals(["bd-stale"], res.staleSkippedIds, "stale dropped");
		assertArrayEquals(["bd-tie-diff", "bd-tie-same", "bd-newer", "bd-zero", "bd-new"], [for (i in res.filtered) i.id], "non-stale kept");
		assertArrayEquals(["bd-tie-diff"], res.plan.tieKeptLocal, "same-second tie with diff recorded");
		assertEquals(2, res.plan.updates.length, "strictly newer and zero-timestamp updates recorded");
		assertEquals("bd-newer", res.plan.updates[0].id, "updated issue id");
		assertEquals("priority 2 \u2192 0, title", res.plan.updates[0].changes, "updated issue diff");
		assertEquals("bd-zero", res.plan.updates[1].id, "zero-timestamp existing issue recorded as update");
		assertEquals("title", res.plan.updates[1].changes, "zero-timestamp issue diff");
		assertEquals(1, res.plan.newCount, "newCount");
		assertArrayEquals(["bd-new"], res.plan.newIds, "newIds");
	}

	static function testDryRunClassification():Void {
		final localById = new Map<String, LocalIssueComparable>();
		localById.set("bd-stale", makeLocal("bd-stale", "Local", "2026-04-01T12:00:00Z"));
		localById.set("bd-tie", makeLocal("bd-tie", "Local Tie", "2026-04-01T12:00:00Z"));
		localById.set("bd-same", makeLocal("bd-same", "Identical", "2026-04-01T12:00:00Z"));
		localById.set("bd-newer", makeLocal("bd-newer", "Old", "2026-04-01T12:00:00Z"));

		final incoming = [
			makeIssue("bd-stale", "Older", {updatedAt: "2026-04-01T11:00:00Z"}),
			makeIssue("bd-tie", "Tie Changed", {updatedAt: "2026-04-01T12:00:00Z"}),
			makeIssue("bd-same", "Identical", {updatedAt: "2026-04-01T13:00:00Z"}),
			makeIssue("bd-newer", "Newer", {updatedAt: "2026-04-01T13:00:00Z"}),
			makeIssue("bd-new", "Created", {updatedAt: "2026-04-01T10:00:00Z"})
		];

		final defDry = ImportRules.classifyDryRunImport(incoming, localById, false);
		assertEquals(1, defDry.created, "dry-run created");
		assertEquals(1, defDry.updated, "dry-run updated");
		assertEquals(2, defDry.unchanged, "dry-run unchanged (same + tie)");
		assertEquals(1, defDry.skipped, "dry-run skipped");
		assertArrayEquals(["bd-stale"], defDry.staleSkippedIds, "dry-run staleSkippedIds");
		assertArrayEquals(["bd-tie"], defDry.tieKeptLocalIds, "dry-run tieKeptLocalIds");
		assertArrayEquals(["bd-new"], defDry.importedIds, "dry-run importedIds (new IDs only)");

		final allowDry = ImportRules.classifyDryRunImport(incoming, localById, true);
		assertEquals(1, allowDry.created, "allow-stale dry-run created");
		assertEquals(4, allowDry.updated, "allow-stale dry-run updated (all existing rows by existence)");
		assertEquals(0, allowDry.unchanged, "allow-stale dry-run unchanged");
		assertEquals(0, allowDry.skipped, "allow-stale dry-run skipped");
		assertArrayEquals(["bd-new"], allowDry.importedIds, "allow-stale dry-run importedIds");
		assertEquals(0, allowDry.staleSkippedIds.length, "allow-stale no staleSkippedIds");
		assertEquals(0, allowDry.tieKeptLocalIds.length, "allow-stale no tieKeptLocalIds");
	}

	static function testOutcomeAssembly():Void {
		final plan:ImportChangePlan = {
			updates: [{id: "bd-2", changes: "title"}, {id: "bd-3", changes: "priority (2 \u2192 1)"}],
			tieKeptLocal: ["bd-4"],
			newIds: ["bd-5"],
			newCount: 1
		};
		final staleRejected = new Map<String, Bool>();
		staleRejected.set("bd-3", true);
		final outcome = ImportRules.assembleImportOutcome(["bd-2", "bd-3", "bd-4", "bd-5"], ["bd-1"], plan, staleRejected, ["bd-2 -> bd-99: target not found"]);
		assertEquals(3, outcome.created, "assembled created count");
		assertEquals(1, outcome.updated, "assembled updated count (bd-3 dropped)");
		assertEquals(2, outcome.skipped, "assembled skipped count (pre-filter + in-tx)");
		assertArrayEquals(["bd-2", "bd-4", "bd-5"], outcome.importedIds, "assembled importedIds");
		assertArrayEquals(["bd-1", "bd-3"], outcome.staleSkippedIds, "assembled staleSkippedIds");
		assertArrayEquals(["bd-4"], outcome.tieKeptLocalIds, "assembled tieKeptLocalIds");
		assertArrayEquals(["bd-2 -> bd-99: target not found"], outcome.skippedDependencies, "assembled skippedDependencies");
	}

	static function testMixedBucketDependencyFilter():Void {
		final durable = makeIssue("bd-1", "Durable", {
			dependencies: [makeDep("bd-1", "bd-w1", "blocks"), makeDep("bd-1", "bd-2", "blocks")]
		});
		final durable2 = makeIssue("bd-2", "Durable 2");
		final wisp = makeIssue("bd-w1", "Wisp", {
			ephemeral: true,
			dependencies: [makeDep("bd-w1", "bd-2", "related"), makeDep("bd-w1", "external:x:1", "blocks")]
		});
		final res = ImportRules.filterMixedBucketDependencies([durable, durable2, wisp]);
		assertEquals(1, res.issues[0].dependencies.length, "durable kept same-bucket dep only");
		assertEquals("bd-2", res.issues[0].dependencies[0].dependsOnId, "durable kept bd-2");
		assertEquals(1, res.issues[2].dependencies.length, "wisp kept external dep only");
		assertEquals("external:x:1", res.issues[2].dependencies[0].dependsOnId, "wisp kept external");
		assertArrayEquals([
			"bd-1 -> bd-w1: cross-bucket dependency between regular issue and wisp in the same batch",
			"bd-w1 -> bd-2: cross-bucket dependency between regular issue and wisp in the same batch"
		], res.skipped, "mixed-bucket skipped diagnostics");
	}

	static function testKahnChunkOrderingAndSplitting():Void {
		// Dependent (bd-dep) appears before blocker (bd-blk), plus waits-for spawner child (bd-child) and non-readiness forward ref (related).
		final dep = makeIssue("bd-dep", "Dependent", {
			dependencies: [makeDep("bd-dep", "bd-blk", "blocks")]
		});
		final waiter = makeIssue("bd-wait", "Waiter", {
			dependencies: [makeDep("bd-wait", "bd-spawner", "waits-for")]
		});
		final child = makeIssue("bd-child", "Child", {
			dependencies: [makeDep("bd-child", "bd-spawner", "parent-child")]
		});
		final spawner = makeIssue("bd-spawner", "Spawner", {
			dependencies: [makeDep("bd-spawner", "bd-dep", "related")]
		});
		final blk = makeIssue("bd-blk", "Blocker");

		final ordered = ImportRules.orderImportIssuesForChunking([dep, waiter, child, spawner, blk]);
		final pos = new Map<String, Int>();
		for (i in 0...ordered.length)
			pos.set(ordered[i].id, i);
		assertTrue(pos.get("bd-blk") < pos.get("bd-dep"), "blocker precedes dependent");
		assertTrue(pos.get("bd-spawner") < pos.get("bd-child"), "spawner precedes child");
		assertTrue(pos.get("bd-spawner") < pos.get("bd-wait"), "spawner precedes waiter");
		assertTrue(pos.get("bd-child") < pos.get("bd-wait"), "spawner child precedes waiter");

		// Plan with chunkSize = 2: spawner is in chunk 0 and has non-readiness `related` edge to bd-dep in a later chunk -> deferred!
		final plan = ImportRules.planChunkedImport([dep, waiter, child, spawner, blk], 2);
		assertEquals(5, plan.orderedIndices.length, "orderedIndices length");
		assertTrue(plan.deferred.length >= 1, "forward non-readiness edge deferred");
		final stripped = ImportRules.stripForDeferredDeps(makeIssue("bd-spawner", "Spawner", {labels: ["l1"]}), plan.deferred[0].deps);
		assertEquals(0, stripped.labels.length, "deferred copy strips labels");
		assertEquals(0, stripped.comments.length, "deferred copy strips comments");
		assertEquals(plan.deferred[0].deps.length, stripped.dependencies.length, "deferred copy carries deferred deps");

		// ID-less issue in chunk 0 with forward `related` dep onto chunk 1 preserves origIndex and stamps Phase-1 assigned ID.
		final idlessSrc = makeIssue("", "ID-less forward source", {
			dependencies: [makeDep("", "bd-later", "related")]
		});
		final filler = makeIssue("bd-fill", "Chunk 0 filler");
		final laterTarget = makeIssue("bd-later", "Chunk 1 target");
		final idlessPlan = ImportRules.planChunkedImport([idlessSrc, filler, laterTarget], 2);
		assertEquals(1, idlessPlan.deferred.length, "ID-less issue forward edge deferred");
		assertEquals(0, idlessPlan.deferred[0].origIndex, "deferred entry tracks original index");
		final stamped = ImportRules.stripForDeferredDeps(idlessPlan.deferred[0].issue, idlessPlan.deferred[0].deps, "bd-gen1");
		assertEquals("bd-gen1", stamped.id, "stripForDeferredDeps stamps Phase-1 assigned ID");
		assertEquals(1, stamped.dependencies.length, "stamped deferred copy retains deferred edge");

		// Type mismatch validation on non-persisted serialized types.Issue tags (is_blocked, source_formula, source_location).
		switch ImportRules.parseJsonlLine('{"id":"bd-sf","title":"Bad","source_formula":123}') {
			case LineError(msg):
				assertTrue(msg.indexOf("source_formula") >= 0, "rejects non-string source_formula");
			case _:
				assertTrue(false, "expected error on non-string source_formula");
		}
		switch ImportRules.parseJsonlLine('{"id":"bd-sl","title":"Bad","source_location":[]}') {
			case LineError(msg):
				assertTrue(msg.indexOf("source_location") >= 0, "rejects non-string source_location");
			case _:
				assertTrue(false, "expected error on non-string source_location");
		}
		switch ImportRules.parseJsonlLine('{"id":"bd-ib","title":"Bad","is_blocked":"yes"}') {
			case LineError(msg):
				assertTrue(msg.indexOf("is_blocked") >= 0, "rejects non-bool is_blocked");
			case _:
				assertTrue(false, "expected error on non-bool is_blocked");
		}
		switch ImportRules.parseJsonlLine('{"id":"bd-ok","title":"Valid","is_blocked":true,"source_formula":"f1","source_location":"steps[0]"}') {
			case LineIssue(iss):
				assertEquals("bd-ok", iss.id, "accepts valid is_blocked/source_formula/source_location");
			case _:
				assertTrue(false, "expected valid issue line");
		}

		// Cycle breaking: bd-after depends on bd-c1 which cycles with bd-c2 -> cycle members emitted before bd-after!
		final after = makeIssue("bd-after", "After Cycle", {dependencies: [makeDep("bd-after", "bd-c1", "blocks")]});
		final c1 = makeIssue("bd-c1", "Cycle 1", {dependencies: [makeDep("bd-c1", "bd-c2", "blocks")]});
		final c2 = makeIssue("bd-c2", "Cycle 2", {dependencies: [makeDep("bd-c2", "bd-c1", "blocks")]});
		final cycOrder = ImportRules.orderImportIssuesForChunking([after, c1, c2]);
		final cPos = new Map<String, Int>();
		for (i in 0...cycOrder.length)
			cPos.set(cycOrder[i].id, i);
		assertTrue(cPos.get("bd-c1") < cPos.get("bd-after"), "cycle member precedes non-cycle dependent");
	}

	static function testValidationHashAndCommitMessage():Void {
		assertTrue(ImportRules.validateImportIssue(makeIssue("bd-1", ""), [], []) != null, "empty title rejected");
		assertTrue(ImportRules.validateImportIssue(makeIssue("bd-1", "Bad prio", {priority: 5}), [], []) != null, "priority > 4 rejected");
		assertTrue(ImportRules.validateImportIssue(makeIssue("bd-1", "Custom", {status: "qa"}), [], []) != null, "unknown status rejected");
		assertEquals(null, ImportRules.validateImportIssue(makeIssue("bd-1", "Custom", {status: "qa"}), ["qa"], []), "custom status accepted");
		assertTrue(ImportRules.validateImportIssue(makeIssue("bd-1", "Bad closedAt", {status: "open", closedAt: "2026-04-01T10:00:00Z"}), [], []) != null,
			"open issue with closed_at rejected");
		assertEquals(null, ImportRules.validateImportIssue(makeIssue("bd-1", "Valid closed", {status: "closed", closedAt: "2026-04-01T10:00:00Z"}), [], []),
			"closed issue with closed_at accepted");

		final h1 = ImportRules.computeContentHash(makeIssue("bd-1", "Same"));
		final h2 = ImportRules.computeContentHash(makeIssue("bd-2", "Same"));
		final h3 = ImportRules.computeContentHash(makeIssue("bd-1", "Different"));
		assertEquals(64, h1.length, "SHA-256 hex length");
		assertEquals(h1, h2, "content hash ignores ID");
		assertTrue(h1 != h3, "content hash changes with title");

		assertEquals("bd import: 3 issues from issues.jsonl", ImportRules.formatCommitMessage(3, 0, "issues.jsonl"), "commit message issues only");
		assertEquals("bd import: 3 issues, 2 memories from stdin", ImportRules.formatCommitMessage(3, 2, "stdin"), "commit message issues + memories");
	}

	static function testImportViewRendering():Void {
		final help = importHelp("Global Flags:\n      --json   Output in JSON format\n");
		assertTrue(help.indexOf("Usage:\n  bd import [file|-] [flags]\n") >= 0, "help usage line");
		assertTrue(help.indexOf("      --allow-stale    Import rows even when older") >= 0, "help --allow-stale aligned");
		assertTrue(help.indexOf("  -i, --input string   Read JSONL from a specific file") >= 0, "help -i/--input aligned");

		assertEquals("Empty file: issues.jsonl\n", renderEmptyFileHuman("issues.jsonl"), "empty file human stderr");
		assertEquals('{\n  "created": 0,\n  "schema_version": 1,\n  "skipped": 0,\n  "source": "issues.jsonl"\n}\n',
			renderImportJson(emptyFileImportResult("issues.jsonl"), false), "empty file default JSON sorted keys");

		final outcomeView:ImportResultView = {
			source: "backup.jsonl",
			created: 2,
			updated: 1,
			unchanged: 0,
			skipped: 3,
			dedupSkipped: 1,
			memories: 2,
			ids: ["bd-1", "bd-2"],
			updatedIssues: [{id: "bd-2", changes: "title"}],
			tieKeptLocalIds: ["bd-3"],
			staleSkippedIds: ["bd-4", "bd-5"],
			skippedDependencies: ["bd-1 -> bd-9: target not found"],
			dryRun: false
		};
		final flatJson = renderImportJson(outcomeView, false);
		assertTrue(flatJson.indexOf('"created": 2') < flatJson.indexOf('"schema_version": 1'), "flat JSON alphabetical order");
		assertTrue(flatJson.indexOf('"changes": "title"') < flatJson.indexOf('"id": "bd-2"'), "flat JSON updated_issues alphabetical keys");

		final envJson = renderImportJson(outcomeView, true);
		assertTrue(envJson.indexOf('"source": "backup.jsonl"') < envJson.indexOf('"created": 2'), "envelope JSON struct order");
		assertTrue(envJson.indexOf('"id": "bd-2"') < envJson.indexOf('"changes": "title"'), "envelope JSON updated_issues struct order");

		final humanOutcome = renderImportOutcomeHuman(outcomeView, "backup.jsonl", 1);
		assertTrue(humanOutcome.indexOf("Imported 2 issues and 2 memories from backup.jsonl (1 duplicates skipped) (2 stale skipped; use --allow-stale to restore older rows)\n") == 0,
			"human outcome header");
		assertTrue(humanOutcome.indexOf("Updated 1 existing issue(s):\n  bd-2: title\n") >= 0, "human outcome updated_issues");
		assertTrue(humanOutcome.indexOf("Kept local state for 1 issue(s) with the same updated_at but different content (use --allow-stale to overwrite): bd-3\n") >= 0,
			"human outcome tie_kept_local_ids");
		assertTrue(humanOutcome.indexOf("Skipped dependency: bd-1 -> bd-9: target not found\n") >= 0, "human outcome skipped_dependencies");

		final dryView:ImportResultView = {
			source: "stdin",
			created: 1,
			updated: 2,
			unchanged: 1,
			skipped: 2,
			dedupSkipped: 1,
			memories: 1,
			ids: ["bd-1"],
			updatedIssues: [],
			tieKeptLocalIds: [],
			staleSkippedIds: ["bd-old"],
			skippedDependencies: [],
			dryRun: true
		};
		assertEquals("Would import 4 issues (1 new, 2 updated, 1 unchanged) and 1 memories from stdin (1 duplicates skipped) (1 stale skipped)\n",
			renderImportDryRunHuman(dryView, 1, "stdin", 1), "dry-run human stderr");

		assertEquals("bd import: 250/400 issues committed\n", renderChunkProgress(250, 400), "chunk progress stderr");
		assertEquals("bd import: deferred dependencies wired for 12/12 issues\n", renderDeferredDepProgress(12, 12), "deferred dep progress stderr");
	}
}
