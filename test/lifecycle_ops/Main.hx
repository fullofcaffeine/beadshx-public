import beadshx.cli.LifecycleOpsView.ASSIGN_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.DEFER_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.PRIORITY_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.RECLAIM_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.UNDEFER_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.assignHelp;
import beadshx.cli.LifecycleOpsView.deferHelp;
import beadshx.cli.LifecycleOpsView.invalidDeferUntilMessage;
import beadshx.cli.LifecycleOpsView.invalidPriorityMessage;
import beadshx.cli.LifecycleOpsView.priorityHelp;
import beadshx.cli.LifecycleOpsView.reclaimHelp;
import beadshx.cli.LifecycleOpsView.renderAssignHuman;
import beadshx.cli.LifecycleOpsView.renderDeferHuman;
import beadshx.cli.LifecycleOpsView.renderDeferPastWarning;
import beadshx.cli.LifecycleOpsView.renderPriorityHuman;
import beadshx.cli.LifecycleOpsView.renderReclaimHuman;
import beadshx.cli.LifecycleOpsView.renderReclaimJson;
import beadshx.cli.LifecycleOpsView.renderUndeferHuman;
import beadshx.cli.LifecycleOpsView.renderUndeferNotDeferredStderr;
import beadshx.cli.LifecycleOpsView.undeferHelp;
import beadshx.cli.LifecycleOpsView.validateDeferReason;
import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.StyleSpec;
import beadshx.cli.TerminalStyles.TextStyle;
import beadshx.domain.IssuePriority;
import beadshx.store.ClaimRules;
import beadshx.store.ReclaimRules;
import beadshx.store.ReclaimRules.ReclaimFilter;
import haxe.Int64;
import haxe.Json;

private final class PlainStyle implements TextStyle {
	public function new() {}

	public function render(text:String):String {
		return text;
	}
}

class Main {
	static var passed = 0;

	static function fail(message:String):Void {
		throw message;
	}

	static function assertTrue(condition:Bool, message:String):Void {
		if (!condition)
			fail(message);
		passed++;
	}

	static function assertEquals<T>(expected:T, actual:T, label:String):Void {
		if (expected != actual)
			fail('$label: expected ${Std.string(expected)}, got ${Std.string(actual)}');
		passed++;
	}

	static function quote(s:String):String {
		final escaped = StringTools.replace(StringTools.replace(s, "\\", "\\\\"), '"', '\\"');
		return '"$escaped"';
	}

	static function plainStyles():TerminalStyles {
		final style = new PlainStyle();
		return TerminalStyles.plain((_:StyleSpec) -> style);
	}

	static function testHelpPages():Void {
		final globals = "Global Flags:\n      --json   Output in JSON format\n";

		final ah = assignHelp(globals);
		assertTrue(ah.indexOf("Assign an issue to someone.") == 0, "assignHelp header");
		assertTrue(ah.indexOf("Usage:\n  bd assign <id> <name> [flags]") >= 0, "assignHelp usage");
		assertTrue(ah.indexOf("      --force   Allow overwriting another actor's live in_progress claim") >= 0, "assignHelp --force padding");
		assertTrue(ah.indexOf("  -h, --help    help for assign") >= 0, "assignHelp -h padding");
		assertTrue(StringTools.endsWith(ah, globals), "assignHelp global flags");

		final ph = priorityHelp(globals);
		assertTrue(ph.indexOf("Set the priority of an issue.") == 0, "priorityHelp header");
		assertTrue(ph.indexOf("Usage:\n  bd priority <id> <n> [flags]") >= 0, "priorityHelp usage");
		assertTrue(ph.indexOf("  -h, --help   help for priority") >= 0, "priorityHelp -h padding");
		assertTrue(ph.indexOf("  0 - Critical (security, data loss, broken builds)") >= 0, "priorityHelp levels");

		final dh = deferHelp(globals);
		assertTrue(dh.indexOf("Defer issues to put them on ice for later.") == 0, "deferHelp header");
		assertTrue(dh.indexOf("Usage:\n  bd defer [id...] [flags]") >= 0, "deferHelp usage");
		assertTrue(dh.indexOf("  -h, --help            help for defer") >= 0, "deferHelp -h padding");
		assertTrue(dh.indexOf("      --reason string   Record why this issue is being deferred (appended to notes)") >= 0, "deferHelp --reason");
		assertTrue(dh.indexOf("      --until string    Defer until specific time (e.g., +1h, tomorrow, next monday)") >= 0, "deferHelp --until");

		final uh = undeferHelp(globals);
		assertTrue(uh.indexOf("Undefer issues to restore them to open status.") == 0, "undeferHelp header");
		assertTrue(uh.indexOf("Usage:\n  bd undefer [id...] [flags]") >= 0, "undeferHelp usage");
		assertTrue(uh.indexOf("  -h, --help   help for undefer") >= 0, "undeferHelp -h padding");

		final rh = reclaimHelp(globals);
		assertTrue(rh.indexOf("Revert in_progress issues whose lease has gone stale back to ready.") == 0, "reclaimHelp header");
		assertTrue(rh.indexOf("Usage:\n  bd reclaim [flags]") >= 0, "reclaimHelp usage");
		assertTrue(rh.indexOf("      --any-replica             Also reclaim leases granted by ANOTHER replica") >= 0, "reclaimHelp --any-replica");
		assertTrue(rh.indexOf("  -a, --assignee strings        Only reclaim leases held by these assignees (repeatable)") >= 0, "reclaimHelp -a");
		assertTrue(rh.indexOf("      --exclude-label strings   Never reclaim issues carrying ANY of these labels") >= 0, "reclaimHelp --exclude-label");
		assertTrue(rh.indexOf("  -h, --help                    help for reclaim") >= 0, "reclaimHelp -h");
		assertTrue(rh.indexOf("      --id strings              Only reclaim these issue IDs (repeatable)") >= 0, "reclaimHelp --id");
		assertTrue(rh.indexOf("  -l, --label strings           Only reclaim issues with ALL these labels (AND). Can combine with --label-any") >= 0,
			"reclaimHelp -l");
		assertTrue(rh.indexOf("      --label-any strings       Only reclaim issues with AT LEAST ONE of these labels (OR). Can combine with --label") >= 0,
			"reclaimHelp --label-any");
		assertTrue(rh.indexOf("      --older-than duration     Only reclaim leases that expired at least this long ago (grace window) (default 10m0s)") >= 0,
			"reclaimHelp --older-than default 10m0s");
		assertTrue(rh.indexOf("2× the claim TTL") >= 0 && rh.indexOf("2× the lease TTL") >= 0, "reclaimHelp unicode multiplication sign");

		assertTrue(ASSIGN_ROUTE_UNAVAILABLE.indexOf("assign") == 0, "assign route msg");
		assertTrue(PRIORITY_ROUTE_UNAVAILABLE.indexOf("priority") == 0, "priority route msg");
		assertTrue(DEFER_ROUTE_UNAVAILABLE.indexOf("defer") == 0, "defer route msg");
		assertTrue(UNDEFER_ROUTE_UNAVAILABLE.indexOf("undefer") == 0, "undefer route msg");
		assertTrue(RECLAIM_ROUTE_UNAVAILABLE.indexOf("reclaim") == 0, "reclaim route msg");
	}

	static function testHumanAndJsonViews():Void {
		final styles = plainStyles();

		assertEquals("✓ Assigned bd-123 — Fix bug to alice\n", renderAssignHuman("bd-123 — Fix bug", "alice", styles), "assign human");
		assertEquals("✓ Unassigned bd-123 — Fix bug\n", renderAssignHuman("bd-123 — Fix bug", "", styles), "unassign human");
		assertEquals("✓ Set priority of bd-123 — Fix bug to P0\n", renderPriorityHuman("bd-123 — Fix bug", 0, styles), "priority P0 human");
		assertEquals("✓ Set priority of bd-123 to P4\n", renderPriorityHuman("bd-123", 4, styles), "priority P4 human");

		assertEquals("* Deferred bd-123\n", renderDeferHuman("bd-123", styles), "defer human");
		assertEquals("! Defer date \"2020-01-01 00:00\" is in the past. Issue will appear in bd ready immediately.\n  Did you mean a future date? Use --until=+1h or --until=tomorrow\n",
			renderDeferPastWarning("2020-01-01 00:00", styles, quote), "defer past warning");

		assertEquals("* Undeferred bd-123 (now open)\n", renderUndeferHuman("bd-123", styles), "undefer human");
		assertEquals("bd-123 is not deferred (status: open)\n", renderUndeferNotDeferredStderr("bd-123", "open"), "undefer non-deferred stderr");

		assertEquals("✓ No stale leases to reclaim\n", renderReclaimHuman([], false, styles), "reclaim empty global");
		assertEquals("✓ No stale leases to reclaim in the filtered scope\n", renderReclaimHuman([], true, styles), "reclaim empty scoped");
		final humanReclaimed = renderReclaimHuman([{id: "bd-1", previousOwner: "alice"}, {id: "bd-2", previousOwner: ""}], false, styles);
		assertEquals("✓ Reclaimed 2 stale-lease issue(s):\n  bd-1 (was held by alice)\n  bd-2 (was held by (unassigned))\n", humanReclaimed,
			"reclaim non-empty human");

		// Reclaim JSON empty matches Go nil slice (`"reclaimed": null`) and sorted keys.
		final emptyJson = renderReclaimJson([], false);
		assertEquals('{\n  "count": 0,\n  "reclaimed": null,\n  "schema_version": 1,\n  "scoped": false\n}\n', emptyJson, "reclaim empty global JSON");
		final emptyScopedJson = renderReclaimJson([], true);
		assertEquals('{\n  "count": 0,\n  "reclaimed": null,\n  "schema_version": 1,\n  "scoped": true\n}\n', emptyScopedJson, "reclaim empty scoped JSON");

		final populatedJson = renderReclaimJson([{id: "bd-1", previousOwner: "alice"}, {id: "bd-2", previousOwner: "bob"}], true);
		final parsed:Dynamic = Json.parse(populatedJson);
		assertEquals(2, parsed.count, "reclaim JSON count");
		assertEquals(true, parsed.scoped, "reclaim JSON scoped");
		assertEquals(1, parsed.schema_version, "reclaim JSON schema_version");
		final arr:Array<Dynamic> = parsed.reclaimed;
		assertEquals(2, arr.length, "reclaim JSON array length");
		assertEquals("bd-1", arr[0].id, "reclaim JSON entry 0 id");
		assertEquals("alice", arr[0].previous_owner, "reclaim JSON entry 0 owner");
		assertEquals("bd-2", arr[1].id, "reclaim JSON entry 1 id");
		assertEquals("bob", arr[1].previous_owner, "reclaim JSON entry 1 owner");
	}

	static function testValidationContracts():Void {
		// Priority parsing: 0-4 and P0-P4 / p0-p4.
		for (pair in [
			{raw: "0", expected: 0},
			{raw: "2", expected: 2},
			{raw: "4", expected: 4},
			{raw: "P0", expected: 0},
			{raw: "P3", expected: 3},
			{raw: "p1", expected: 1},
			{raw: "  P4  ", expected: 4}
		]) {
			switch IssuePriority.parse(pair.raw) {
				case Valid(p):
					assertEquals(pair.expected, p.toInt(), 'priority ${pair.raw}');
				case Invalid(_):
					fail('expected valid priority for ${pair.raw}');
			}
		}
		for (bad in ["", "-1", "5", "high", "medium", "P5", "P-1"]) {
			switch IssuePriority.parse(bad) {
				case Valid(p):
					fail('expected invalid priority for $bad, got ${p.toInt()}');
				case Invalid(_):
					passed++;
			}
		}
		assertEquals('invalid priority "high" (expected 0-4 or P0-P4, not words like high/medium/low)', invalidPriorityMessage("high", quote),
			"invalidPriorityMessage");

		// Defer --until error and --reason validation.
		assertEquals('invalid --until format "nonsense". Examples: +1h, tomorrow, next monday, 2025-01-15', invalidDeferUntilMessage("nonsense", quote),
			"invalidDeferUntilMessage");
		switch validateDeferReason(false, "") {
			case Success(""):
				passed++;
			case other:
				fail('unset defer reason: $other');
		}
		switch validateDeferReason(true, "  waiting on API  ") {
			case Success("waiting on API"):
				passed++;
			case other:
				fail('trimmed defer reason: $other');
		}
		switch validateDeferReason(true, "") {
			case Failure("reason cannot be empty"):
				passed++;
			case other:
				fail('empty defer reason: $other');
		}
		switch validateDeferReason(true, "   \t\n ") {
			case Failure("reason cannot be empty"):
				passed++;
			case other:
				fail('blank defer reason: $other');
		}

		// Auto-commit message formatting for all 5 lifecycle ops (`formatDoltAutoCommitMessage`).
		assertEquals("bd: assign (auto-commit) by alice [bd-1]", ClaimRules.formatAutoCommitMessage("assign", "alice", ["bd-1"]), "assign auto-commit msg");
		assertEquals("bd: priority (auto-commit) by alice [bd-1]", ClaimRules.formatAutoCommitMessage("priority", "alice", ["bd-1"]),
			"priority auto-commit msg");
		assertEquals("bd: defer (auto-commit) by alice", ClaimRules.formatAutoCommitMessage("defer", "alice", []), "defer auto-commit msg");
		assertEquals("bd: undefer (auto-commit) by alice", ClaimRules.formatAutoCommitMessage("undefer", "alice", []), "undefer auto-commit msg");
		assertEquals("bd: reclaim (auto-commit) by reaper [bd-1, bd-2]", ClaimRules.formatAutoCommitMessage("reclaim", "reaper", ["bd-2", "bd-1", "bd-1"]),
			"reclaim auto-commit msg");
		assertEquals("bd: reclaim (auto-commit) by reaper", ClaimRules.formatAutoCommitMessage("reclaim", "reaper", []), "reclaim empty auto-commit msg");
		assertTrue(ClaimRules.isPoolAssignee("fable-crew", ClaimRules.parseClaimPools("fable-crew, other-pool")), "claim.pools alias match");
		assertTrue(!ClaimRules.isPoolAssignee("alice", ClaimRules.parseClaimPools("fable-crew, other-pool")), "non-pool actor miss");
		assertTrue(ClaimRules.actorMatches("rig.worker-1", "rig_worker_1"), "canonical actor equality");
	}

	static function testReclaimRules():Void {
		// CSV string-slice parsing.
		switch ReclaimRules.parseStringSliceCsv("") {
			case Success(v):
				assertEquals(0, v.length, "empty CSV slice");
			case Failure(m):
				fail('empty CSV failed: $m');
		}
		switch ReclaimRules.parseStringSliceCsv("lane-a,lane-b") {
			case Success(v):
				assertEquals(2, v.length, "two CSV items");
				assertEquals("lane-a", v[0], "csv[0]");
				assertEquals("lane-b", v[1], "csv[1]");
			case Failure(m):
				fail('two CSV failed: $m');
		}
		switch ReclaimRules.parseStringSliceCsv('"a,b",c') {
			case Success(v):
				assertEquals(2, v.length, "quoted comma CSV");
				assertEquals("a,b", v[0], "quoted csv[0]");
				assertEquals("c", v[1], "quoted csv[1]");
			case Failure(m):
				fail('quoted CSV failed: $m');
		}
		switch ReclaimRules.parseStringSliceCsv(",") {
			case Success(v):
				assertEquals(2, v.length, "comma-only CSV yields two empties");
				assertEquals("", v[0], "comma csv[0]");
				assertEquals("", v[1], "comma csv[1]");
			case Failure(m):
				fail('comma CSV failed: $m');
		}
		switch ReclaimRules.parseStringSliceCsv('"unclosed') {
			case Failure(_):
				passed++;
			case Success(v):
				fail('expected failure for unclosed quote, got $v');
		}

		// Reclaim filter flag validation (supplied-but-empty hard errors + --any-replica not a scope).
		switch ReclaimRules.buildReclaimFilter(false, [], false, [], false, [], false, [], false, [], false) {
			case Success(f):
				assertTrue(ReclaimRules.isFilterEmpty(f), "unset filter is empty");
				assertEquals(false, f.anyReplica, "anyReplica defaults false");
			case Failure(m):
				fail('unset filter failed: $m');
		}
		switch ReclaimRules.buildReclaimFilter(false, [], false, [], false, [], false, [], false, [], true) {
			case Success(f):
				assertTrue(ReclaimRules.isFilterEmpty(f), "--any-replica alone is still global (isFilterEmpty == true)");
				assertEquals(true, f.anyReplica, "anyReplica true");
			case Failure(m):
				fail('anyReplica filter failed: $m');
		}
		for (caseIdx in 0...5) {
			final res = ReclaimRules.buildReclaimFilter(caseIdx == 0, caseIdx == 0 ? ["  "] : [], caseIdx == 1, caseIdx == 1 ? [] : [], caseIdx == 2,
				caseIdx == 2 ? ["", "\t"] : [], caseIdx == 3, caseIdx == 3 ? [""] : [], caseIdx == 4, caseIdx == 4 ? [" "] : [], false);
			switch res {
				case Failure(msg):
					assertTrue(msg.indexOf("was given no usable value") >= 0, 'empty scope flag $caseIdx error');
				case Success(_):
					fail('empty scope flag $caseIdx should fail');
			}
		}

		// Scope SQL builder: empty, full shape + arg order, no-alias, and fail-closed degenerate slices.
		final emptySql = ReclaimRules.buildReclaimScopeSql(ReclaimRules.emptyFilter(), "i");
		assertEquals("", emptySql.sql, "empty scope sql");
		assertEquals(0, emptySql.args.length, "empty scope args");

		final fullFilter:ReclaimFilter = {
			ids: ["wy-a", "wy-b"],
			assignees: ["zelda"],
			labels: ["lane-a", "tier:opus"],
			labelsAny: ["x", "y"],
			excludeLabels: ["pinned"],
			anyReplica: false
		};
		final fullSql = ReclaimRules.buildReclaimScopeSql(fullFilter, "i");
		assertTrue(StringTools.startsWith(fullSql.sql, " AND "), "scope sql leading AND");
		assertTrue(fullSql.sql.indexOf("i.id IN (?,?)") >= 0, "ids IN");
		assertTrue(fullSql.sql.indexOf("i.assignee IN (?)") >= 0, "assignee IN");
		assertTrue(fullSql.sql.indexOf("i.id IN (SELECT issue_id FROM labels WHERE label = ?)") >= 0, "label AND");
		assertTrue(fullSql.sql.indexOf("i.id IN (SELECT issue_id FROM labels WHERE label IN (?,?))") >= 0, "label-any OR");
		assertTrue(fullSql.sql.indexOf("i.id NOT IN (SELECT issue_id FROM labels WHERE label IN (?))") >= 0, "exclude-label NOT IN");
		final expectedArgs = ["wy-a", "wy-b", "zelda", "lane-a", "tier:opus", "x", "y", "pinned"];
		assertEquals(expectedArgs.length, fullSql.args.length, "scope args count");
		for (i in 0...expectedArgs.length)
			assertEquals(expectedArgs[i], fullSql.args[i], 'scope arg[$i]');

		final noAliasSql = ReclaimRules.buildReclaimScopeSql({
			ids: ["wy-a"],
			assignees: [],
			labels: [],
			labelsAny: [],
			excludeLabels: [],
			anyReplica: false
		}, "");
		assertEquals(" AND id IN (?)", noAliasSql.sql, "no-alias id clause");

		final degenerates:Array<ReclaimFilter> = [
			{
				ids: ["", ""],
				assignees: [],
				labels: [],
				labelsAny: [],
				excludeLabels: [],
				anyReplica: false
			},
			{
				ids: [],
				assignees: [""],
				labels: [],
				labelsAny: [],
				excludeLabels: [],
				anyReplica: false
			},
			{
				ids: [],
				assignees: [],
				labels: [""],
				labelsAny: [],
				excludeLabels: [],
				anyReplica: false
			},
			{
				ids: [],
				assignees: [],
				labels: [],
				labelsAny: [""],
				excludeLabels: [],
				anyReplica: false
			},
			{
				ids: [],
				assignees: [],
				labels: [],
				labelsAny: [],
				excludeLabels: [""],
				anyReplica: false
			}
		];
		for (deg in degenerates) {
			final dsql = ReclaimRules.buildReclaimScopeSql(deg, "i");
			assertEquals(0, dsql.args.length, "degenerate scope args empty");
			assertTrue(dsql.sql.indexOf("1=0") >= 0, "degenerate scope fails closed to 1=0");
		}

		// Replica guard SQL + warnings.
		final armed = ReclaimRules.buildReplicaSql(ReclaimRules.emptyFilter(false), "laptop");
		assertEquals(" AND (COALESCE(granted_node, '') = '' OR granted_node = ?)", armed.sql, "replica guard armed sql");
		assertEquals(1, armed.args.length, "replica guard armed arg count");
		assertEquals("laptop", armed.args[0], "replica guard armed arg");

		final disarmedOverride = ReclaimRules.buildReplicaSql(ReclaimRules.emptyFilter(true), "laptop");
		assertEquals("", disarmedOverride.sql, "replica guard disarmed by --any-replica");
		assertEquals(0, disarmedOverride.args.length, "replica guard disarmed args");

		final disarmedUnnamed = ReclaimRules.buildReplicaSql(ReclaimRules.emptyFilter(false), "");
		assertEquals("", disarmedUnnamed.sql, "replica guard disarmed when unnamed");

		final skipWarn = ReclaimRules.formatForeignSkipWarning("bd-9", "alice", "remote-a", "local-b", quote);
		assertEquals('reclaim: skipping bd-9 (held by alice) — lease granted by replica "remote-a", not this node ("local-b"). Reap it on that replica, or pass --any-replica if that replica is gone.\n',
			skipWarn, "foreign skip warning");
		final overrideWarn = ReclaimRules.formatForeignOverrideWarning("bd-9", "alice", "remote-a", "local-b", quote);
		assertEquals('reclaim: --any-replica reverted bd-9 (held by alice) — lease was granted by replica "remote-a", not this node ("local-b")\n',
			overrideWarn, "foreign override warning");

		// Go duration parser & formatter.
		for (tc in [
			{raw: "0", canonical: "0s", neg: false},
			{raw: "0s", canonical: "0s", neg: false},
			{raw: "10m", canonical: "10m0s", neg: false},
			{raw: "1h30m", canonical: "1h30m0s", neg: false},
			{raw: "500ms", canonical: "500ms", neg: false},
			{raw: "1.5s", canonical: "1.5s", neg: false},
			{raw: "100us", canonical: "100µs", neg: false},
			{raw: "100µs", canonical: "100µs", neg: false},
			{raw: "+2m", canonical: "2m0s", neg: false},
			{raw: "-5s", canonical: "-5s", neg: true}
		]) {
			switch ReclaimRules.parseGoDuration(tc.raw, quote) {
				case DurationParsed(nanos, canonical):
					assertEquals(tc.canonical, canonical, 'duration canonical ${tc.raw}');
					assertEquals(tc.neg, nanos < Int64.ofInt(0), 'duration negative ${tc.raw}');
				case DurationInvalid(cause):
					fail('expected valid duration for ${tc.raw}, got $cause');
			}
		}
		for (bad in ["", "+", "-", "abc", "10d", "10", "10m5"]) {
			switch ReclaimRules.parseGoDuration(bad, quote) {
				case DurationInvalid(_):
					passed++;
				case DurationParsed(_, c):
					fail('expected invalid duration for $bad, got $c');
			}
		}

		// Events-journal bool parser.
		assertEquals(true, ReclaimRules.parseEventsJournalBool("1"), "journal bool 1");
		assertEquals(true, ReclaimRules.parseEventsJournalBool("true"), "journal bool true");
		assertEquals(true, ReclaimRules.parseEventsJournalBool("YES"), "journal bool YES");
		assertEquals(true, ReclaimRules.parseEventsJournalBool("on"), "journal bool on");
		assertEquals(false, ReclaimRules.parseEventsJournalBool("0"), "journal bool 0");
		assertEquals(false, ReclaimRules.parseEventsJournalBool("false"), "journal bool false");
		assertEquals(false, ReclaimRules.parseEventsJournalBool("no"), "journal bool no");
		assertEquals(false, ReclaimRules.parseEventsJournalBool("off"), "journal bool off");
		assertEquals(null, ReclaimRules.parseEventsJournalBool("yes-please"), "journal bool unparseable");
		assertEquals(null, ReclaimRules.parseEventsJournalBool(null), "journal bool null");
	}

	static function main():Void {
		testHelpPages();
		testHumanAndJsonViews();
		testValidationContracts();
		testReclaimRules();
		Sys.println('lifecycle ops Haxe contracts: PASS ($passed assertions)');
	}
}
