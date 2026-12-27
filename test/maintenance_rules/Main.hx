import beadshx.cli.MaintenanceView;
import beadshx.cli.OutputMode;
import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.TextStyle;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.diagnostic.DiagnosticPresentation.DiagnosticWrite;
import beadshx.diagnostic.DiagnosticPresentation.presentDiagnostic;
import beadshx.store.JsonValue;
import beadshx.store.JsonValue.JsonField;
import beadshx.store.JsonValue.ParsedJsonValue;
import beadshx.store.MaintenanceRules;
import beadshx.store.MaintenanceRules.DoltCommitLogEntry;
import beadshx.store.MaintenanceRules.DurationParseOutcome;
import beadshx.store.MaintenanceRules.GcDoltInfo;
import beadshx.store.MaintenanceRules.GcPhaseSummary;
import beadshx.store.MaintenanceRules.GlobMatchOutcome;
import beadshx.store.MaintenanceRules.SweepCandidate;
import beadshx.store.MaintenanceRules.SweepResultData;
import beadshx.store.MaintenanceRules.SweepSkips;
import beadshx.store.MaintenanceRules.SweepTier;
import beadshx.store.uow.UnitOfWorkTypes.DirtyTableTracker;
import haxe.Int64;

/**
	Pure target-neutral `--interp` contract suite for deterministic maintenance
	and GC rules (`MaintenanceRules`) and views (`MaintenanceView`).
**/
final class Main {
	static var passed = 0;

	/** Runs all maintenance rules, JSON/human formatting, error-stream, and help-page assertions. */
	public static function main():Void {
		testDurationParsing();
		testGlobMatching();
		testSweepCandidateFiltering();
		testReferenceWordBoundaryScanning();
		testCompactCommitSplitting();
		testFormatBytesAndSizeLine();
		testSweepJsonKeyAsymmetry();
		testCompactAndGcJsonFormatting();
		testErrorStreamSeparation();
		testHelpPages();
		testDirtyTableTrackerIgnoresLocalTables();
		Sys.println('maintenance_rules: ${passed} assertions passed');
	}

	static function testDurationParsing():Void {
		assertDurationDays("7d", 7);
		assertDurationDays("7D", 7);
		assertDurationDays("2w", 14);
		assertDurationDays("2W", 14);
		assertDurationDays("30", 30);
		assertDurationDays(" 14 ", 14);
		assertDurationDays("1h", 1);
		assertDurationDays("23h", 1);
		assertDurationDays("24H", 1);
		assertDurationDays("48h", 2);
		assertDurationDays("71h", 2);

		assertDurationError("", "empty duration");
		assertDurationError("   ", "empty duration");
		assertDurationError("0", "duration must be positive");
		assertDurationError("-5", "duration must be positive");
		assertDurationError("0d", "duration must be positive");
		assertDurationError("-3d", "duration must be positive");
		assertDurationError("7m", "unknown unit \"m\" (use h, d, or w)");
		assertDurationError("ab", "invalid number \"a\"");
		assertDurationError("d", "invalid number \"\"");
	}

	static function testGlobMatching():Void {
		assertGlobMatch("*-wisp-*", "be-wisp-abc", true);
		assertGlobMatch("*-wisp-*", "be-task-1", false);
		assertGlobMatch("be-?", "be-1", true);
		assertGlobMatch("be-?", "be-12", false);
		assertGlobMatch("be-[a-c]*", "be-b9", true);
		assertGlobMatch("be-[^a-c]*", "be-d9", true);
		assertGlobMatch("be-[^a-c]*", "be-a9", false);
		assertGlobMatch("*", "anything/with/no/slash", false);
		assertGlobMatch("*", "be-123.4", true);
		assertGlobMatch("be-\\*", "be-*", true);
		assertGlobMatch("be-\\*", "be-x", false);

		assertEqual("syntax error in pattern", MaintenanceRules.validateGlobPattern("[unclosed"), "invalid glob syntax message");
		assertEqual("syntax error in pattern", MaintenanceRules.validateGlobPattern("be-[z-a]"), "reversed range syntax message");
		assertEqual("syntax error in pattern", MaintenanceRules.validateGlobPattern("trailing\\"), "trailing backslash syntax message");
		assertEqual(null, MaintenanceRules.validateGlobPattern("be-*"), "valid glob returns null");
	}

	static function testSweepCandidateFiltering():Void {
		final cutoff = Int64.ofInt(10000);
		final candidates:Array<SweepCandidate> = [
			makeCandidate("be-1", "closed", false, true, Int64.ofInt(5000)),
			makeCandidate("be-2", "closed", true, true, Int64.ofInt(5000)),
			makeCandidate("other-3", "closed", true, true, Int64.ofInt(5000)),
			makeCandidate("be-4", "open", false, true, Int64.ofInt(5000)),
			makeCandidate("be-5", "closed", false, false, Int64.ofInt(0)),
			makeCandidate("be-6", "closed", false, true, Int64.ofInt(10000)),
			makeCandidate("be-7", "closed", false, true, Int64.ofInt(12000)),
			makeCandidate("be-8", "closed", false, true, Int64.ofInt(9999))
		];

		final res = MaintenanceRules.filterSweepCandidates(candidates, "be-*", cutoff);
		assertEqual(2, res.kept.length, "only be-1 and be-8 survive");
		assertEqual("be-1", res.kept[0].id, "kept[0]");
		assertEqual("be-8", res.kept[1].id, "kept[1]");
		// Pattern filters before pinned check, so other-3 is not counted as pinned.
		assertEqual(1, res.skips.pinned, "pinned skip count");
		assertEqual(1, res.skips.notClosed, "notClosed skip count");
		assertEqual(1, res.skips.unknownClosedAt, "unknownClosedAt skip count");
		assertEqual(2, res.skips.closedAtOrAfterCutoff, "cutoff boundary and newer both skipped");
		assertEqual(4, MaintenanceRules.sweepDefenseSkips(res.skips), "defense skips total");

		// Even with a nil cutoff, presence checks still skip missing closed_at (workapi/sweep.go:106-126).
		final noCutoff = MaintenanceRules.filterSweepCandidates([
			makeCandidate("be-5", "closed", false, false, Int64.ofInt(0)),
			makeCandidate("be-9", "closed", false, true, Int64.ofInt(999999))
		], "", null);
		assertEqual(1, noCutoff.kept.length, "closed with closed_at survives without cutoff");
		assertEqual("be-9", noCutoff.kept[0].id, "be-9 survives without cutoff");
		assertEqual(1, noCutoff.skips.unknownClosedAt, "missing closed_at still skipped without cutoff");
	}

	static function testReferenceWordBoundaryScanning():Void {
		// Custom statuses: "done" category excluded; active/wip/unspecified included.
		final notDone = MaintenanceRules.notDoneStatusesForSweep([
			{name: "review", category: "wip"},
			{name: "archived", category: "done"},
			{name: "triage", category: "unspecified"},
			{name: "open", category: "active"}
		]);
		assertTrue(notDone.indexOf("open") >= 0, "built-in open included");
		assertTrue(notDone.indexOf("review") >= 0, "custom wip included");
		assertTrue(notDone.indexOf("triage") >= 0, "custom unspecified included");
		assertTrue(notDone.indexOf("archived") < 0, "custom done excluded");

		// Longest-first word-boundary matching: be-1.1 must NOT trigger be-1,
		// and be-10 / xbe-1 / be-1a / be-1_x must NOT trigger be-1.
		final refs = MaintenanceRules.findReferencedCandidateIds(["be-1", "be-1.1", "be-2", "be-3", "be-4"], [
			"Depends on be-1.1 (child bead) and be-10, not xbe-1 or be-1_foo or be-1a.",
			"See (be-2), `be-3`.",
			"Punctuation end: be-4!"
		]);
		assertTrue(!refs.exists("be-1"), "be-1 must not match inside be-1.1 / be-10 / xbe-1 / be-1_foo / be-1a");
		assertTrue(refs.exists("be-1.1"), "be-1.1 matched cleanly");
		assertTrue(refs.exists("be-2"), "be-2 matched inside parens");
		assertTrue(refs.exists("be-3"), "be-3 matched inside backticks");
		assertTrue(refs.exists("be-4"), "be-4 matched before exclamation");

		// Partition preserves order and caps sample at 100.
		final many = [
			for (i in 0...110)
				makeCandidate('be-${i}', "closed", false, true, Int64.ofInt(1))
		];
		final allRef = new Map<String, Bool>();
		for (i in 0...105)
			allRef.set('be-${i}', true);
		final part = MaintenanceRules.partitionSweepReferenced(many, allRef);
		assertEqual(5, part.kept.length, "5 unreferenced survive");
		assertEqual("be-105", part.kept[0].id, "first surviving unreferenced");
		assertEqual(105, part.referencedCount, "all 105 counted");
		assertEqual(100, part.sample.length, "sample capped at 100");
		assertEqual("be-0", part.sample[0], "sample preserves order start");
		assertEqual("be-99", part.sample[99], "sample preserves order end");
	}

	static function testCompactCommitSplitting():Void {
		final entries:Array<DoltCommitLogEntry> = [
			{
				hash: "h5-newest",
				author: "a",
				email: "a@x",
				dateMs: Int64.ofInt(5000),
				message: "c5"
			},
			{
				hash: "h4-recent",
				author: "a",
				email: "a@x",
				dateMs: Int64.ofInt(4000),
				message: "c4"
			},
			{
				hash: "h3-boundary",
				author: "a",
				email: "a@x",
				dateMs: Int64.ofInt(2000),
				message: "c3"
			},
			{
				hash: "h2-old",
				author: "a",
				email: "a@x",
				dateMs: Int64.ofInt(1500),
				message: "c2"
			},
			{
				hash: "h1-initial",
				author: "a",
				email: "a@x",
				dateMs: Int64.ofInt(1000),
				message: "c1"
			}
		];
		final plan = MaintenanceRules.planCompact(entries, Int64.ofInt(3000));
		assertEqual(5, plan.totalCommits, "totalCommits");
		assertEqual(3, plan.oldCommits, "oldCommits");
		assertEqual(2, plan.recentCommits, "recentCommits");
		assertEqual("h1-initial", plan.initialHash, "initialHash is oldest");
		assertEqual("h3-boundary", plan.boundaryHash, "boundaryHash is newest old commit");
		assertEqual(2, plan.recentHashes.length, "recentHashes count");
		assertEqual("h4-recent", plan.recentHashes[0], "recentHashes reversed oldest-first [0]");
		assertEqual("h5-newest", plan.recentHashes[1], "recentHashes reversed oldest-first [1]");
		assertEqual("compact: squash 3 commits into base snapshot", MaintenanceRules.formatCompactCommitMessage(3), "compact commit message");
		assertEqual("bd: sweep 2 durable bead(s)", MaintenanceRules.formatSweepCommitMessage(2, SweepDurable), "durable sweep commit message");
		assertEqual("bd: sweep 4 ephemeral bead(s)", MaintenanceRules.formatSweepCommitMessage(4, SweepEphemeral), "ephemeral sweep commit message");
	}

	static function testFormatBytesAndSizeLine():Void {
		assertEqual("0 B", MaintenanceRules.formatBytes(Int64.ofInt(0)), "0 B");
		assertEqual("512 B", MaintenanceRules.formatBytes(Int64.ofInt(512)), "512 B");
		assertEqual("1.0 KB", MaintenanceRules.formatBytes(Int64.ofInt(1024)), "1.0 KB");
		assertEqual("1.5 KB", MaintenanceRules.formatBytes(Int64.ofInt(1536)), "1.5 KB");
		assertEqual("1.0 MB", MaintenanceRules.formatBytes(Int64.ofInt(1048576)), "1.0 MB");
		assertEqual("2.0 KB → 1.0 KB (freed 1.0 KB)", MaintenanceRules.gcSizeLine(Int64.ofInt(2048), Int64.ofInt(1024)), "gcSizeLine");
		assertEqual("1.0 KB → 2.0 KB (freed 0 B)", MaintenanceRules.gcSizeLine(Int64.ofInt(1024), Int64.ofInt(2048)), "gcSizeLine clamps negative freed");
		assertEqual("", MaintenanceRules.gcSizeLine(Int64.ofInt(-1), Int64.ofInt(1024)), "gcSizeLine empty on missing before");
		assertTrue(MaintenanceRules.isUnknownArchiveLevelFlagError("error: unknown option `archive-level'"), "archive-level unknown option detected");
		assertTrue(!MaintenanceRules.isUnknownArchiveLevelFlagError("fatal: disk full"), "unrelated GC failure not misclassified");
	}

	static function testSweepJsonKeyAsymmetry():Void {
		final emptySkips:SweepSkips = {
			pinned: 0,
			referenced: 0,
			unreadable: 0,
			notClosed: 0,
			unknownClosedAt: 0,
			closedAtOrAfterCutoff: 0
		};
		final purgeDry:SweepResultData = {
			dryRun: true,
			swept: 3,
			dependencies: 1,
			labels: 2,
			events: 4,
			skips: {
				pinned: 1,
				referenced: 0,
				unreadable: 0,
				notClosed: 0,
				unknownClosedAt: 0,
				closedAtOrAfterCutoff: 0
			},
			referencedIds: []
		};
		final purgeDryObj = parseObjectFields(MaintenanceView.renderSweepDryRunJson(MaintenanceView.PURGE_SCOPE, purgeDry));
		assertEqual(3, jsonIntField(purgeDryObj, "purge_count"), "purge dry-run uses purge_count");
		assertTrue(!jsonHasField(purgeDryObj, "purged_count"), "purge dry-run omits purged_count");
		assertEqual(1, jsonIntField(purgeDryObj, "pinned_skipped"), "pinned_skipped included when > 0");
		assertTrue(!jsonHasField(purgeDryObj, "referenced_skipped"), "purge omits referenced_skipped");
		assertTrue(!jsonHasField(purgeDryObj, "referenced_count"), "purge omits referenced_count");

		final purgeExecObj = parseObjectFields(MaintenanceView.renderSweepResultJson(MaintenanceView.PURGE_SCOPE, {
			dryRun: false,
			swept: 3,
			dependencies: 1,
			labels: 2,
			events: 4,
			skips: emptySkips,
			referencedIds: []
		}));
		assertEqual(3, jsonIntField(purgeExecObj, "purged_count"), "purge exec uses purged_count");
		assertTrue(!jsonHasField(purgeExecObj, "purge_count"), "purge exec omits purge_count");
		assertTrue(!jsonHasField(purgeExecObj, "pinned_skipped"), "pinned_skipped omitted when 0");

		final pruneDryObj = parseObjectFields(MaintenanceView.renderSweepDryRunJson(MaintenanceView.PRUNE_SCOPE, {
			dryRun: true,
			swept: 2,
			dependencies: 0,
			labels: 0,
			events: 2,
			skips: {
				pinned: 0,
				referenced: 2,
				unreadable: 0,
				notClosed: 0,
				unknownClosedAt: 0,
				closedAtOrAfterCutoff: 0
			},
			referencedIds: ["be-ref1", "be-ref2"]
		}));
		assertEqual(2, jsonIntField(pruneDryObj, "prune_count"), "prune dry-run uses prune_count");
		assertEqual(2, jsonIntField(pruneDryObj, "referenced_skipped"), "prune includes referenced_skipped");
		assertEqual(2, jsonIntField(pruneDryObj, "referenced_count"), "prune includes referenced_count");
		assertEqual(2, jsonArrayField(pruneDryObj, "referenced_ids_sample").length, "prune includes referenced_ids_sample");

		final pruneEmptyObj = parseObjectFields(MaintenanceView.renderSweepEmptyJson(MaintenanceView.PRUNE_SCOPE, {
			dryRun: false,
			swept: 0,
			dependencies: 0,
			labels: 0,
			events: 0,
			skips: emptySkips,
			referencedIds: []
		}));
		assertEqual(0, jsonIntField(pruneEmptyObj, "pruned_count"), "prune empty uses pruned_count");
		assertEqual(0, jsonIntField(pruneEmptyObj, "referenced_skipped"), "prune empty still includes referenced_skipped");
		assertEqual(0, jsonIntField(pruneEmptyObj, "referenced_count"), "prune empty still includes referenced_count");
		assertTrue(!jsonHasField(pruneEmptyObj, "referenced_ids_sample"), "prune empty omits empty referenced_ids_sample");

		final styles = TerminalStyles.plain(_ -> new PlainTextStyle());
		final confirmStdout = MaintenanceView.renderSweepConfirmStdout(MaintenanceView.PRUNE_SCOPE, {
			dryRun: true,
			swept: 2,
			dependencies: 0,
			labels: 0,
			events: 0,
			skips: {
				pinned: 1,
				referenced: 3,
				unreadable: 0,
				notClosed: 0,
				unknownClosedAt: 0,
				closedAtOrAfterCutoff: 0
			},
			referencedIds: ["be-1"]
		}, styles);
		assertTrue(confirmStdout.indexOf("Found 2 closed bead(s) to prune\n") >= 0, "confirm stdout found line");
		assertTrue(confirmStdout.indexOf("Skipping 1 pinned bead(s)\n") >= 0, "confirm stdout pinned line");
		assertTrue(confirmStdout.indexOf("Skipping 3 referenced bead(s)\n") >= 0, "confirm stdout referenced line");
	}

	static function testCompactAndGcJsonFormatting():Void {
		final compactJson = MaintenanceView.renderCompactResultJson(5, 3, 3, 2, [], [], Int64.ofInt(42), Int64.ofInt(2048), Int64.ofInt(1024));
		assertTrue(compactJson.indexOf('"remote_refs_pruned": null') >= 0, "empty remote_refs_pruned encodes as null");
		assertTrue(compactJson.indexOf('"tags_anchoring": null') >= 0, "empty tags_anchoring encodes as null");
		final compactObj = parseObjectFields(compactJson);
		assertEqual(5, jsonIntField(compactObj, "commits_before"), "commits_before");
		assertEqual(3, jsonIntField(compactObj, "commits_after"), "commits_after");
		assertEqual(1024, jsonIntField(compactObj, "freed_bytes"), "freed_bytes");

		final noSizeJson = MaintenanceView.renderCompactResultJson(5, 3, 3, 2, ["remotes/origin/main"], ["v1.0"], Int64.ofInt(12), Int64.ofInt(-1),
			Int64.ofInt(-1));
		final noSizeObj = parseObjectFields(noSizeJson);
		assertTrue(!jsonHasField(noSizeObj, "size_before_bytes"), "omits size_before_bytes when < 0");
		assertTrue(!jsonHasField(noSizeObj, "freed_bytes"), "omits freed_bytes when < 0");
		assertEqual("remotes/origin/main", jsonNodeString(jsonArrayField(noSizeObj, "remote_refs_pruned")[0]), "non-empty pruned ref");
		assertEqual("v1.0", jsonNodeString(jsonArrayField(noSizeObj, "tags_anchoring")[0]), "non-empty tag");

		final phases:Array<GcPhaseSummary> = [
			{name: "Decay", skipped: true, detail: ""},
			{name: "Compact", skipped: false, detail: "4 commits"},
			{name: "Dolt GC", skipped: false, detail: "complete: 2.0 KB → 1.0 KB (freed 1.0 KB)"}
		];
		final doltInfo:GcDoltInfo = {
			remoteRefs: 1,
			tags: 2,
			sizeBeforeBytes: Int64.ofInt(2048),
			sizeAfterBytes: Int64.ofInt(1024)
		};
		final gcObj = parseObjectFields(MaintenanceView.renderGcJson(false, Int64.ofInt(15), phases, doltInfo));
		assertEqual(false, jsonBoolField(gcObj, "dry_run"), "gc dry_run");
		assertEqual(15, jsonIntField(gcObj, "elapsed_ms"), "gc elapsed_ms");
		final gcPhases = jsonArrayField(gcObj, "phases");
		assertEqual(3, gcPhases.length, "gc phases length");
		assertTrue(!jsonHasField(jsonNodeObject(gcPhases[0]), "detail"), "skipped phase omits empty detail");
		assertEqual("4 commits", jsonStringField(jsonNodeObject(gcPhases[1]), "detail"), "compact phase detail");
		final gcDolt = jsonObjectField(gcObj, "dolt_gc");
		assertEqual(1, jsonIntField(gcDolt, "remote_refs"), "dolt_gc.remote_refs");
		assertEqual(2, jsonIntField(gcDolt, "tags"), "dolt_gc.tags");
		assertEqual(1024, jsonIntField(gcDolt, "freed_bytes"), "dolt_gc.freed_bytes");
	}

	static function testErrorStreamSeparation():Void {
		// HandleErrorWithHint -> JSON on STDERR with Go HTML escaping for `<glob>`!
		final stderrDiag = MaintenanceView.handleErrorWithHintDiagnostic(UsageInvalidArguments, "bd prune requires --older-than or --pattern",
			"Use `--pattern '<glob>'` & `--older-than 1d`", false);
		final stderrWrites = presentDiagnostic(stderrDiag, OutputMode.Json);
		assertEqual(1, stderrWrites.length, "HandleErrorWithHint emits one write");
		switch stderrWrites[0] {
			case WriteStderr(text):
				assertTrue(text.indexOf("\\u003cglob\\u003e") >= 0, "escapes < and > like encoding/json");
				assertTrue(text.indexOf("\\u0026") >= 0, "escapes & like encoding/json");
				final parsed = parseObjectFields(text);
				assertEqual("bd prune requires --older-than or --pattern", jsonStringField(parsed, "error"), "stderr json error field");
				assertEqual(1, jsonIntField(parsed, "schema_version"), "stderr json schema_version");
			case WriteStdoutJson(_):
				fail("HandleErrorWithHint MUST write JSON to stderr, not stdout");
		}

		// Enveloped variant of HandleErrorWithHint on stderr.
		final envDiag = MaintenanceView.handleErrorWithHintDiagnostic(UsageInvalidArguments, "would compact", "Use --force", true);
		switch presentDiagnostic(envDiag, OutputMode.Json)[0] {
			case WriteStderr(text):
				final parsed = parseObjectFields(text);
				final dataObj = jsonObjectField(parsed, "data");
				assertEqual("would compact", jsonStringField(dataObj, "error"), "enveloped stderr data.error");
				assertEqual("Use --force", jsonStringField(dataObj, "hint"), "enveloped stderr data.hint");
				assertEqual(1, jsonIntField(parsed, "schema_version"), "enveloped stderr schema_version");
			case WriteStdoutJson(_):
				fail("Enveloped HandleErrorWithHint MUST write to stderr");
		}

		// HandleErrorWithHintRespectJSON -> JSON on STDOUT under --json!
		final stdoutDiag = MaintenanceView.handleErrorWithHintRespectJsonDiagnostic(UsageInvalidArguments,
			"would delete 2 closed issue(s) older than 90 days", "Use --force to confirm or --dry-run to preview.");
		final stdoutWrites = presentDiagnostic(stdoutDiag, OutputMode.Json);
		assertTrue(stdoutWrites.length >= 1, "HandleErrorWithHintRespectJSON emits stdout write");
		switch stdoutWrites[0] {
			case WriteStdoutJson(text):
				final parsed = parseObjectFields(text);
				assertEqual("would delete 2 closed issue(s) older than 90 days", jsonStringField(parsed, "error"), "stdout json error field");
				assertEqual("Use --force to confirm or --dry-run to preview.", jsonStringField(parsed, "hint"), "stdout json hint field");
			case WriteStderr(_):
				fail("HandleErrorWithHintRespectJSON MUST write JSON to stdout under --json");
		}
	}

	static function parseObjectFields(raw:String):Array<JsonField> {
		return switch JsonValue.parseTyped(raw) {
			case ObjectValue(fields): fields;
			case _:
				fail('expected JSON object: $raw');
				[];
		};
	}

	static function jsonHasField(fields:Array<JsonField>, key:String):Bool {
		return JsonValue.objectField(fields, key) != null;
	}

	static function jsonStringField(fields:Array<JsonField>, key:String):String {
		return jsonNodeString(JsonValue.objectField(fields, key));
	}

	static function jsonNodeString(node:Null<ParsedJsonValue>):String {
		return switch node {
			case StringValue(v): v;
			case _:
				fail("expected JSON string");
				"";
		};
	}

	static function jsonIntField(fields:Array<JsonField>, key:String):Int {
		return switch JsonValue.objectField(fields, key) {
			case NumberValue(tok):
				final parsed = Std.parseInt(tok);
				parsed != null ? parsed : {fail('expected JSON int: $tok'); 0;};
			case _:
				fail('expected JSON int for $key');
				0;
		};
	}

	static function jsonBoolField(fields:Array<JsonField>, key:String):Bool {
		return switch JsonValue.objectField(fields, key) {
			case BooleanValue(v): v;
			case _:
				fail('expected JSON bool for $key');
				false;
		};
	}

	static function jsonArrayField(fields:Array<JsonField>, key:String):Array<ParsedJsonValue> {
		return switch JsonValue.objectField(fields, key) {
			case ArrayValue(items): items;
			case _:
				fail('expected JSON array for $key');
				[];
		};
	}

	static function jsonObjectField(fields:Array<JsonField>, key:String):Array<JsonField> {
		return jsonNodeObject(JsonValue.objectField(fields, key));
	}

	static function jsonNodeObject(node:Null<ParsedJsonValue>):Array<JsonField> {
		return switch node {
			case ObjectValue(fields): fields;
			case _:
				fail("expected JSON object");
				[];
		};
	}

	static function testHelpPages():Void {
		final globals = [
			"Global Flags:",
			"      --actor string              Actor name for audit trail (default: $BD_ACTOR, git user.name, $USER)",
			"      --json                      Output in JSON format",
			"      --readonly                  Read-only mode: block write operations (for worker sandboxes)",
			""
		].join("\n");

		assertTrue(MaintenanceView.purgeHelp(globals).indexOf("Usage:\n  bd purge [flags]") >= 0, "purgeHelp usage");
		assertTrue(MaintenanceView.pruneHelp(globals).indexOf("--ignore-references") >= 0, "pruneHelp ignore-references");
		assertTrue(MaintenanceView.compactHelp(globals).indexOf("--days int") >= 0, "compactHelp days flag");
		assertTrue(MaintenanceView.gcHelp(globals).indexOf("--skip-decay") >= 0, "gcHelp skip-decay");
		assertTrue(MaintenanceView.adminHelp(globals).indexOf("Available Commands:\n  cleanup") >= 0, "adminHelp subcommands");
		assertTrue(MaintenanceView.adminCleanupHelp(globals).indexOf("bd admin cleanup [flags]") >= 0, "adminCleanupHelp usage");

		// admin compact shadows --actor and --json in local Flags, so Global Flags must omit them.
		final adminCompact = MaintenanceView.adminCompactHelp(globals);
		assertTrue(adminCompact.indexOf("bd admin compact [flags]") >= 0, "adminCompactHelp usage");
		final globalSection = adminCompact.substr(adminCompact.indexOf("Global Flags:"));
		assertTrue(globalSection.indexOf("--actor") < 0, "adminCompactHelp strips shadowed --actor from Global Flags");
		assertTrue(globalSection.indexOf("--json") < 0, "adminCompactHelp strips shadowed --json from Global Flags");
		assertTrue(globalSection.indexOf("--readonly") >= 0, "adminCompactHelp retains non-shadowed global flags");
	}

	/** Verifies `DirtyTableTracker` ignores `dolt_ignore`d tables so `CALL DOLT_ADD` never fails on them. */
	static function testDirtyTableTrackerIgnoresLocalTables():Void {
		final tracker = new DirtyTableTracker();
		for (ignored in [
			"",
			"wisps",
			"wisp_labels",
			"wisp_events",
			"leases",
			"bd_events_journal",
			"bd_events_seq",
			"local_metadata",
			"ignored_schema_migrations",
			"repo_mtimes"
		]) {
			tracker.markDirty(ignored);
			if (ignored != "")
				assertTrue(DirtyTableTracker.isDoltIgnoredTable(ignored), 'isDoltIgnoredTable("${ignored}")');
		}
		assertTrue(!tracker.hasVersionedTables(), "ignored tables must not mark versioned dirty state");
		assertEqual(0, tracker.tables().length, "ignored tables must not appear in tables()");

		assertTrue(!DirtyTableTracker.isDoltIgnoredTable("issues"), "issues is versioned");
		assertTrue(!DirtyTableTracker.isDoltIgnoredTable("dependencies"), "dependencies is versioned");
		assertTrue(!DirtyTableTracker.isDoltIgnoredTable("labels"), "labels is versioned");
		assertTrue(!DirtyTableTracker.isDoltIgnoredTable("events"), "events is versioned");

		tracker.markDirty("issues");
		tracker.markDirty("leases");
		tracker.markDirty("dependencies");
		tracker.markDirty("bd_events_journal");
		tracker.markDirty("local_metadata");
		tracker.markDirty("issues");
		assertTrue(tracker.hasVersionedTables(), "versioned tables mark dirty state");
		final tables = tracker.tables();
		assertEqual(2, tables.length, "only versioned tables retained");
		assertEqual("dependencies", tables[0], "sorted table[0]");
		assertEqual("issues", tables[1], "sorted table[1]");
	}

	static function makeCandidate(id:String, status:String, pinned:Bool, hasClosedAt:Bool, closedAtMs:Int64):SweepCandidate {
		return {
			id: id,
			status: status,
			pinned: pinned,
			hasClosedAt: hasClosedAt,
			closedAtMs: closedAtMs,
			priority: 2,
			createdAtMs: Int64.ofInt(100)
		};
	}

	static function assertDurationDays(raw:String, expected:Int):Void {
		switch MaintenanceRules.parseHumanDuration(raw) {
			case DurationDays(days):
				assertEqual(expected, days, 'parseHumanDuration("$raw")');
			case DurationError(message):
				fail('expected $expected days for "$raw", got error: $message');
		}
	}

	static function assertDurationError(raw:String, expectedMessage:String):Void {
		switch MaintenanceRules.parseHumanDuration(raw) {
			case DurationDays(days):
				fail('expected error for "$raw", got $days days');
			case DurationError(message):
				assertEqual(expectedMessage, message, 'parseHumanDuration("$raw") error');
		}
	}

	static function assertGlobMatch(pattern:String, subject:String, expected:Bool):Void {
		switch MaintenanceRules.matchGlob(pattern, subject) {
			case GlobResult(matched):
				assertEqual(expected, matched, 'matchGlob("$pattern", "$subject")');
			case GlobSyntaxError(message):
				fail('unexpected glob syntax error for "$pattern": $message');
		}
	}

	static function assertTrue(condition:Bool, label:String):Void {
		if (!condition)
			fail(label);
		passed++;
	}

	static function assertEqual<T>(expected:T, actual:T, label:String):Void {
		if (expected != actual)
			fail('${label}: expected ${Std.string(expected)}, got ${Std.string(actual)}');
		passed++;
	}

	static function fail(message:String):Void {
		Sys.stderr().writeString('FAIL: ${message}\n');
		Sys.exit(1);
	}
}

private final class PlainTextStyle implements TextStyle {
	public function new() {}

	public function render(text:String):String {
		return text;
	}
}
