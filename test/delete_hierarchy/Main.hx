import beadshx.cli.CommandRegistry.OWNED_COMMANDS;
import beadshx.cli.CommandRegistry.acceptsCommandName;
import beadshx.cli.DeleteView.DeleteTxResult;
import beadshx.cli.DeleteView.MAX_CASCADE_RESULTS;
import beadshx.cli.DeleteView.SingleDeletePreviewData;
import beadshx.cli.DeleteView.deleteHelp;
import beadshx.cli.DeleteView.expandCascadeClosure;
import beadshx.cli.DeleteView.matchesDeletedReference;
import beadshx.cli.DeleteView.parseIssueIdsFromText;
import beadshx.cli.DeleteView.renderBatchDeleteHuman;
import beadshx.cli.DeleteView.renderBatchDeleteJson;
import beadshx.cli.DeleteView.renderBatchDeletePreviewHuman;
import beadshx.cli.DeleteView.renderDeleteJsonStderrError;
import beadshx.cli.DeleteView.renderDeletePreviewJson;
import beadshx.cli.DeleteView.renderSingleDeleteHuman;
import beadshx.cli.DeleteView.renderSingleDeleteJson;
import beadshx.cli.DeleteView.renderSingleDeletePreviewHuman;
import beadshx.cli.DeleteView.rewriteDeletedReference;
import beadshx.cli.DeleteView.uniqueStrings;
import beadshx.cli.HierarchyOpsView.DEFAULT_CLOSE_ELIGIBLE_REASON;
import beadshx.cli.HierarchyOpsView.EpicStatusItem;
import beadshx.cli.HierarchyOpsView.computeEpicStatuses;
import beadshx.cli.HierarchyOpsView.epicCloseEligibleHelp;
import beadshx.cli.HierarchyOpsView.epicGroupHelp;
import beadshx.cli.HierarchyOpsView.epicStatusHelp;
import beadshx.cli.HierarchyOpsView.filterEligibleEpics;
import beadshx.cli.HierarchyOpsView.promoteHelp;
import beadshx.cli.HierarchyOpsView.promotionComment;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleDryRunHuman;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleNoneHuman;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleResultHuman;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleResultJson;
import beadshx.cli.HierarchyOpsView.renderEpicStatusHuman;
import beadshx.cli.HierarchyOpsView.renderEpicStatusJson;
import beadshx.cli.HierarchyOpsView.renderPromoteHuman;
import beadshx.cli.HierarchyOpsView.resolveCloseEligibleReason;
import beadshx.cli.RelationOpsView.duplicateHelp;
import beadshx.cli.RelationOpsView.linkHelp;
import beadshx.cli.RelationOpsView.renderCycleWarningsStderr;
import beadshx.cli.RelationOpsView.renderDuplicateHuman;
import beadshx.cli.RelationOpsView.renderDuplicateJson;
import beadshx.cli.RelationOpsView.renderLinkHuman;
import beadshx.cli.RelationOpsView.renderLinkJson;
import beadshx.cli.RelationOpsView.renderSupersedeHuman;
import beadshx.cli.RelationOpsView.renderSupersedeJson;
import beadshx.cli.RelationOpsView.supersedeHelp;
import beadshx.cli.RelationOpsView.validateLinkDepType;
import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.StyleSpec;
import beadshx.cli.TerminalStyles.TextStyle;
import beadshx.store.JsonInteger;
import beadshx.store.OptionalIssueInteger;
import beadshx.store.StaleIssue;
import beadshx.store.StoreResult;
import beadshx.store.StoredMetadata;
import haxe.Json;

private final class PlainTextStyle implements TextStyle {
	public function new() {}

	public function render(text:String):String {
		return text;
	}
}

/**
	Pure target-neutral `--interp` contract suite for Wave 4 Slice 1
	(`DeleteView`, `RelationOpsView`, `HierarchyOpsView`, and `CommandRegistry`
	ownership for `delete`, `duplicate`, `supersede`, `link`, `promote`, and
	`epic`, `beadshx-m10-02`).
**/
class Main {
	static var checks = 0;

	static function main():Void {
		checkHelpPages();
		checkDeleteParsingAndDedup();
		checkDeletedReferenceRewrite();
		checkCascadeClosureAndCap();
		checkDeleteRenderers();
		checkRelationOpsView();
		checkHierarchyOpsView();
		checkCommandRegistryOwnership();
		Sys.println('delete_hierarchy Haxe contracts ($checks assertions): PASS');
	}

	static function assertEq<T>(actual:T, expected:T, label:String):Void {
		checks++;
		if (actual != expected)
			throw 'FAIL [$label]:\n  expected: $expected\n  actual:   $actual';
	}

	static function assertTrue(cond:Bool, label:String):Void {
		checks++;
		if (!cond)
			throw 'FAIL [$label]: expected true';
	}

	static function plainStyles():TerminalStyles {
		final passthrough = new PlainTextStyle();
		return TerminalStyles.plain((_:StyleSpec) -> passthrough);
	}

	static function sampleEpic(id:String, title:String, labels:Array<String> = null):StaleIssue {
		return {
			id: id,
			title: title,
			description: "",
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "open",
			priority: JsonInteger.fromInt(1),
			issueType: "epic",
			assignee: "",
			owner: "",
			estimatedMinutes: IntegerAbsent,
			createdAt: "2026-01-01T00:00:00Z",
			createdBy: "",
			updatedAt: "2026-01-01T00:00:00Z",
			startedAt: "",
			closedAt: "",
			closeReason: "",
			closedBySession: "",
			dueAt: "",
			deferUntil: "",
			externalRef: null,
			sourceSystem: "",
			metadata: StoredMetadata.fromSql(""),
			wispType: "",
			moleculeType: "",
			labels: labels != null ? labels : [],
			longFields: {
				contentHash: "",
				isBlocked: false,
				leaseExpiresAt: "",
				heartbeatAt: "",
				leaseGrantedNode: "",
				rowVersion: JsonInteger.fromInt(0),
				compactionLevel: JsonInteger.fromInt(0),
				compactedAt: "",
				compactedAtCommit: null,
				originalSize: JsonInteger.fromInt(0),
				sourceRepo: "",
				sender: "",
				ephemeral: false,
				noHistory: false,
				storageClass: "",
				pinned: false,
				template: false,
				bondedFrom: [],
				awaitType: "",
				awaitId: "",
				timeout: "",
				timeoutNanos: JsonInteger.fromInt(0),
				waiters: [],
				sourceFormula: "",
				sourceLocation: "",
				workType: "",
				eventKind: "",
				actor: "",
				target: "",
				payload: "",
				isLitePartial: false
			}
		};
	}

	static function checkHelpPages():Void {
		final gf = "Global Flags:\n      --json   Output in JSON format\n";

		final dh = deleteHelp(gf);
		assertTrue(dh.indexOf("Usage:\n  bd delete <issue-id> [issue-id...] [flags]") >= 0, "deleteHelp usage");
		assertTrue(dh.indexOf("      --cascade            Recursively delete all dependent issues\n") >= 0, "deleteHelp cascade flag");
		assertTrue(dh.indexOf("  -f, --force              Actually delete (without this flag, shows preview)\n") >= 0, "deleteHelp force flag");
		assertTrue(dh.indexOf("      --from-file string   Read issue IDs from file (one per line)\n") >= 0, "deleteHelp from-file flag");

		final dupH = duplicateHelp(gf);
		assertTrue(dupH.indexOf("Usage:\n  bd duplicate <id> --of <canonical> [flags]") >= 0, "duplicateHelp usage");
		assertTrue(dupH.indexOf("  -h, --help        help for duplicate\n      --of string   Canonical issue ID (required)\n") >= 0, "duplicateHelp flags");

		final supH = supersedeHelp(gf);
		assertTrue(supH.indexOf("Usage:\n  bd supersede <id> --with <new> [flags]") >= 0, "supersedeHelp usage");
		assertTrue(supH.indexOf("  -h, --help          help for supersede\n      --with string   Replacement issue ID (required)\n") >= 0,
			"supersedeHelp flags");

		final lnkH = linkHelp(gf);
		assertTrue(lnkH.indexOf("Usage:\n  bd link <id1> <id2> [flags]") >= 0, "linkHelp usage");
		assertTrue(lnkH.indexOf('  -t, --type string   Dependency type (blocks|tracks|related|parent-child|discovered-from) (default "blocks")\n') >= 0,
			"linkHelp type flag");

		final prmH = promoteHelp(gf);
		assertTrue(prmH.indexOf("Usage:\n  bd promote <wisp-id> [flags]") >= 0, "promoteHelp usage");
		assertTrue(prmH.indexOf("  -h, --help            help for promote\n  -r, --reason string   Reason for promotion\n") >= 0, "promoteHelp flags");

		final epH = epicGroupHelp(gf);
		assertTrue(epH.indexOf("Usage:\n  bd epic [command]\n\nAvailable Commands:\n  close-eligible Close epics where all children are complete\n  status         Show epic completion status\n") >= 0,
			"epicGroupHelp layout");
		assertTrue(StringTools.endsWith(epH, 'Use "bd epic [command] --help" for more information about a command.\n'), "epicGroupHelp footer");

		final esH = epicStatusHelp(gf);
		assertTrue(esH.indexOf("Usage:\n  bd epic status [flags]\n\nFlags:\n      --eligible-only   Show only epics eligible for closure\n  -h, --help            help for status\n") >= 0,
			"epicStatusHelp layout");

		final ecH = epicCloseEligibleHelp(gf);
		assertTrue(ecH.indexOf('      --dry-run         Preview what would be closed without making changes\n  -h, --help            help for close-eligible\n  -r, --reason string   Close reason applied to every epic closed (default "All children completed")\n') >= 0,
			"epicCloseEligibleHelp layout");
	}

	static function checkDeleteParsingAndDedup():Void {
		final parsed = parseIssueIdsFromText("\n  # header comment\nbd-1\r\n  bd-2  \n# inline\n\tbd-1\n");
		assertEq(parsed.join(","), "bd-1,bd-2,bd-1", "parseIssueIdsFromText skips blanks/comments and trims");
		assertEq(uniqueStrings(parsed).join(","), "bd-1,bd-2", "uniqueStrings preserves first-seen order");
	}

	static function checkDeletedReferenceRewrite():Void {
		assertTrue(matchesDeletedReference("see (be-1).", "be-1"), "matches inside parens");
		assertTrue(matchesDeletedReference("be-1", "be-1"), "matches exact whole string");
		assertTrue(!matchesDeletedReference("xbe-1", "be-1"), "does not match prefix word char");
		assertTrue(!matchesDeletedReference("be-12", "be-1"), "does not match suffix word char");
		assertTrue(!matchesDeletedReference("be-1_extra", "be-1"), "does not match underscore suffix");
		assertTrue(!matchesDeletedReference("be-1-sub", "be-1"), "does not match hyphen suffix");

		final r1 = rewriteDeletedReference("See (be-1) and be-12 and xbe-1.", "be-1");
		assertTrue(r1.changed, "rewrite changed");
		assertEq(r1.text, "See ([deleted:be-1]) and be-12 and xbe-1.", "rewrite preserves surrounding chars and non-matches");

		final r2 = rewriteDeletedReference("be-1, be-1", "be-1");
		assertEq(r2.text, "[deleted:be-1], [deleted:be-1]", "two separators allow both replacements");

		// Go regexp.ReplaceAllString consumes the single space in group 3 of match 1.
		final r3 = rewriteDeletedReference("be-1 be-1", "be-1");
		assertEq(r3.text, "[deleted:be-1] be-1", "single separator matches Go regexp non-overlapping semantics");

		// Dotted IDs must be matched literally (not as regex wildcard `.`).
		final r4 = rewriteDeletedReference("ref bd-1x2 vs bd-1.2!", "bd-1.2");
		assertEq(r4.text, "ref bd-1x2 vs [deleted:bd-1.2]!", "dotted ID literal boundary match");

		// Multi-ID sequential rewrite stacks cleanly.
		final step1 = rewriteDeletedReference("depends on be-1 and be-2.", "be-1");
		final step2 = rewriteDeletedReference(step1.text, "be-2");
		assertEq(step2.text, "depends on [deleted:be-1] and [deleted:be-2].", "sequential multi-ID rewrite");
	}

	static function checkCascadeClosureAndCap():Void {
		final graph = [
			"a" => ["b", "c"],
			"b" => ["d"],
			"c" => ["d", "a"] // diamond + cycle
		];
		switch expandCascadeClosure(["a"], batch -> {
			final out = new Array<String>();
			for (id in batch) {
				final deps = graph.get(id);
				if (deps != null)
					for (d in deps)
						out.push(d);
			}
			Success(out);
		}) {
			case Failure(msg):
				throw 'unexpected cascade failure: $msg';
			case Success(closure):
				assertEq(closure.join(","), "a,b,c,d", "BFS closure handles diamond + cycle and sorts ascending");
		}

		// Cap enforcement test (small cap=3 to stay fast in --interp).
		final capOutcome = expandCascadeClosure(["n0"], batch -> {
			final out = new Array<String>();
			for (id in batch) {
				final idx = Std.parseInt(id.substr(1));
				if (idx != null && idx < 10)
					out.push('n${idx + 1}');
			}
			Success(out);
		}, 3);
		switch capOutcome {
			case Success(_):
				throw "expected cap exceeded failure";
			case Failure(msg):
				assertEq(msg, "cascade traversal discovered over 3 issues; aborting to prevent runaway deletion", "exact cap error message");
		}
		assertEq(MAX_CASCADE_RESULTS, 10000, "default cascade cap is 10000");
	}

	static function checkDeleteRenderers():Void {
		final styles = plainStyles();
		final singleRes:DeleteTxResult = {
			deleted: 1,
			dependencies: 2,
			labels: 1,
			events: 3,
			referencesUpdated: 1,
			orphaned: [],
			dryRun: false
		};
		assertEq(renderSingleDeleteJson("bd-1", singleRes),
			'{\n  "deleted": "bd-1",\n  "dependencies_removed": 2,\n  "references_updated": 1,\n  "schema_version": 1\n}\n', "single delete JSON");
		assertEq(renderSingleDeleteHuman("bd-1", singleRes, styles),
			"✓ Deleted bd-1\n  Removed 2 dependency link(s)\n  Updated text references in 1 issue(s)\n", "single delete human");

		final batchRes:DeleteTxResult = {
			deleted: 2,
			dependencies: 3,
			labels: 2,
			events: 4,
			referencesUpdated: 1,
			orphaned: [],
			dryRun: false
		};
		assertEq(renderBatchDeleteJson(["bd-1", "bd-2"], batchRes),
			'{\n  "deleted": [\n    "bd-1",\n    "bd-2"\n  ],\n  "deleted_count": 2,\n  "dependencies_removed": 3,\n  "events_removed": 4,\n  "labels_removed": 2,\n  "orphaned_issues": null,\n  "references_updated": 1,\n  "schema_version": 1\n}\n',
			"batch delete JSON empty orphaned_issues is null");

		final batchOrphanRes:DeleteTxResult = {
			deleted: 2,
			dependencies: 3,
			labels: 0,
			events: 2,
			referencesUpdated: 0,
			orphaned: ["bd-3"],
			dryRun: false
		};
		assertTrue(renderBatchDeleteJson(["bd-1", "bd-2"], batchOrphanRes).indexOf('"orphaned_issues": [\n    "bd-3"\n  ],') >= 0,
			"batch delete JSON non-empty orphaned_issues");
		assertTrue(renderBatchDeleteHuman(batchOrphanRes, styles).indexOf("  ⚠ Orphaned 1 issue(s): bd-3\n") >= 0, "batch delete human orphan line");

		final previewOk = renderDeletePreviewJson(["bd-1"], false, true, {
			deleted: 1,
			dependencies: 1,
			labels: 2,
			events: 3,
			referencesUpdated: 0,
			orphaned: [],
			dryRun: true
		}, null);
		assertEq(previewOk,
			'{\n  "cascade": false,\n  "dry_run": true,\n  "issue_ids": [\n    "bd-1"\n  ],\n  "preview": true,\n  "schema_version": 1,\n  "would_delete": 1,\n  "would_orphan": 0,\n  "would_remove_dependencies": 1,\n  "would_remove_events": 3,\n  "would_remove_labels": 2\n}\n',
			"preview JSON with counts");

		final previewErr = renderDeletePreviewJson(["bd-1"], false, false, null,
			"issue bd-1 has dependents not in deletion set; use --cascade to delete them or --force to orphan them");
		assertTrue(previewErr.indexOf('"error": "issue bd-1 has dependents not in deletion set') >= 0, "preview JSON includes error");
		assertTrue(previewErr.indexOf("would_delete") < 0, "preview refusal JSON omits counts");

		assertEq(renderDeleteJsonStderrError("a < b & c", "", false), '{\n  "error": "a \\u003c b \\u0026 c",\n  "schema_version": 1\n}\n',
			"stderr JSON error non-envelope HTML escaped");
		assertEq(renderDeleteJsonStderrError("boom", "", true), '{\n  "data": {\n    "error": "boom"\n  },\n  "schema_version": 1\n}\n',
			"stderr JSON error enveloped");

		final singlePreview:SingleDeletePreviewData = {
			issue: {
				id: "bd-1",
				title: "Target",
				description: "",
				notes: "",
				design: "",
				acceptanceCriteria: ""
			},
			depRecords: [{issueId: "bd-1", dependsOnId: "bd-2", depType: "blocks"}],
			dependents: [],
			connectedIssues: [
				{
					id: "bd-2",
					title: "Neighbor",
					description: "Mentions bd-1 here",
					notes: "",
					design: "",
					acceptanceCriteria: ""
				}
			]
		};
		final spHuman = renderSingleDeletePreviewHuman("bd-1", singlePreview, false, singleRes, styles);
		assertTrue(spHuman.indexOf("  bd-1 → bd-2 (blocks)\n") >= 0, "single preview dep edge");
		assertTrue(spHuman.indexOf("  bd-2: Neighbor\n") >= 0, "single preview ref match");
		assertTrue(spHuman.indexOf("To proceed, run: bd delete bd-1 --force\n\n") >= 0, "single preview confirm hint");

		final batchPreview = renderBatchDeletePreviewHuman(["bd-1", "bd-2"], ["bd-1" => "One", "bd-2" => "Two"], true, false, batchRes, null, true, styles);
		assertTrue(batchPreview.indexOf("To proceed with cascade deletion, run: bd delete bd-1 bd-2 --cascade --force\n") >= 0,
			"batch cascade preview confirm hint");
	}

	static function checkRelationOpsView():Void {
		final styles = plainStyles();
		assertEq(renderDuplicateJson("bd-a", "bd-b"), '{\n  "canonical": "bd-b",\n  "duplicate": "bd-a",\n  "schema_version": 1,\n  "status": "closed"\n}\n',
			"duplicate JSON");
		assertEq(renderDuplicateHuman("bd-a", "bd-b", styles), "✓ Marked bd-a as duplicate of bd-b (closed)\n", "duplicate human");

		assertEq(renderSupersedeJson("bd-old", "bd-new"),
			'{\n  "replacement": "bd-new",\n  "schema_version": 1,\n  "status": "closed",\n  "superseded": "bd-old"\n}\n', "supersede JSON");
		assertEq(renderSupersedeHuman("bd-old", "bd-new", styles), "✓ Marked bd-old as superseded by bd-new (closed)\n", "supersede human");

		assertEq(renderLinkJson("bd-1", "bd-2", "related"),
			'{\n  "depends_on_id": "bd-2",\n  "issue_id": "bd-1",\n  "schema_version": 1,\n  "status": "added",\n  "type": "related"\n}\n', "link JSON");
		assertEq(renderLinkHuman("bd-1", "Alpha", "bd-2", "Beta", "blocks", styles), "✓ Linked: bd-1 (Alpha) depends on bd-2 (Beta) (blocks)\n", "link human");

		final quote = (s:String) -> Json.stringify(s);
		assertEq(validateLinkDepType("blocks", quote), null, "valid link dep type");
		assertEq(validateLinkDepType("custom-rel", quote), null, "custom link dep type up to 32 chars allowed");
		assertEq(validateLinkDepType("", quote), 'invalid dependency type "": must be non-empty and at most 32 characters', "empty link dep type rejected");
		assertTrue(validateLinkDepType("012345678901234567890123456789012", quote) != null, "33-char link dep type rejected");

		assertEq(renderCycleWarningsStderr([], styles), "", "no cycle warning when empty");
		final warn = renderCycleWarningsStderr([["bd-1", "bd-2"]], styles);
		assertTrue(warn.indexOf("⚠ Warning: Dependency cycle detected!\n") >= 0, "cycle warning header");
		assertTrue(warn.indexOf("  bd-1 → bd-2 → bd-1\n") >= 0, "cycle path closes on first member");
	}

	static function checkHierarchyOpsView():Void {
		final styles = plainStyles();
		assertEq(promotionComment(""), "Promoted from Level 0", "promotion comment without reason");
		assertEq(promotionComment("keep forever"), "Promoted from Level 0: keep forever", "promotion comment with reason");
		assertEq(renderPromoteHuman("bd-wisp-1", styles), "✓ Promoted bd-wisp-1 to permanent bead\n", "promote human");

		assertEq(resolveCloseEligibleReason(""), DEFAULT_CLOSE_ELIGIBLE_REASON, "blank epic close reason defaults");
		assertEq(resolveCloseEligibleReason("   \t"), DEFAULT_CLOSE_ELIGIBLE_REASON, "whitespace epic close reason defaults");
		assertEq(resolveCloseEligibleReason("Sprint done"), "Sprint done", "explicit epic close reason preserved");

		final epicsById = [
			"ep-1" => sampleEpic("ep-1", "Done Epic", ["core"]),
			"ep-2" => sampleEpic("ep-2", "Half Epic"),
			"ep-3" => sampleEpic("ep-3", "Empty Epic")
		];
		final childrenByEpic = ["ep-1" => ["c-1", "c-2"], "ep-2" => ["c-3", "c-4"]];
		final statuses = ["c-1" => "closed", "c-2" => "closed", "c-3" => "closed", "c-4" => "open"];
		final computed = computeEpicStatuses(["ep-1", "ep-2", "ep-3"], epicsById, childrenByEpic, statuses);
		assertEq(computed.length, 2, "epic with 0 children omitted");
		assertEq(computed[0].epic.id, "ep-1", "order preserved");
		assertTrue(computed[0].eligibleForClose, "ep-1 eligible");
		assertEq(computed[0].closedChildren, 2, "ep-1 closed count");
		assertTrue(!computed[1].eligibleForClose, "ep-2 ineligible");
		assertEq(computed[1].closedChildren, 1, "ep-2 closed count");

		final eligible = filterEligibleEpics(computed);
		assertEq(eligible.length, 1, "filterEligibleEpics keeps only eligible");
		assertEq(eligible[0].epic.id, "ep-1", "eligible epic id");

		assertEq(renderEpicStatusHuman([], false, styles), "No open epics found\n", "empty epic status human");
		final statusHuman = renderEpicStatusHuman(computed, false, styles);
		assertTrue(statusHuman.indexOf("✓ ep-1 Done Epic\n   Progress: 2/2 children closed (100%)\n   Eligible for closure\n\n") >= 0,
			"eligible epic status formatting");
		assertTrue(statusHuman.indexOf("○ ep-2 Half Epic\n   Progress: 1/2 children closed (50%)\n\n") >= 0, "partial epic status formatting");

		switch renderEpicStatusJson([], false) {
			case Success(json):
				assertEq(json, "[]\n", "empty epic status JSON is []");
			case Failure(msg):
				throw msg;
		}
		switch renderEpicStatusJson(computed, true) {
			case Success(json):
				assertTrue(json.indexOf('"total_children": 2,\n    "closed_children": 2,\n    "eligible_for_close": true') >= 0,
					"epic status JSON struct field order");
				assertTrue(json.indexOf('"labels": [\n        "core"\n      ]') >= 0, "epic status JSON includes labels");
				assertTrue(json.indexOf("ep-2") < 0, "eligibleOnly filters JSON");
			case Failure(msg):
				throw msg;
		}

		final quote = (s:String) -> Json.stringify(s);
		assertEq(renderEpicCloseEligibleNoneHuman(), "No epics eligible for closure\n", "no eligible epics human");
		assertEq(renderEpicCloseEligibleDryRunHuman(eligible, "All children completed", quote),
			'Would close 1 epic(s) with reason "All children completed":\n  - ep-1: Done Epic\n', "dry-run human");
		assertEq(renderEpicCloseEligibleResultHuman(["ep-1"], "Done", quote), '  - ep-1\n✓ Closed 1 epic(s) with reason "Done"\n', "close-eligible live human");
		assertEq(renderEpicCloseEligibleResultJson([], "All children completed"),
			'{\n  "closed": [],\n  "count": 0,\n  "reason": "All children completed",\n  "schema_version": 1\n}\n', "close-eligible empty JSON");
		assertEq(renderEpicCloseEligibleResultJson(["ep-1"], "Done"),
			'{\n  "closed": [\n    "ep-1"\n  ],\n  "count": 1,\n  "reason": "Done",\n  "schema_version": 1\n}\n', "close-eligible live JSON");
	}

	static function checkCommandRegistryOwnership():Void {
		final required = [
			"delete",
			"duplicate",
			"epic",
			"epic close-eligible",
			"epic status",
			"link",
			"promote",
			"supersede"
		];
		for (path in required)
			assertTrue(OWNED_COMMANDS.indexOf(path) >= 0, 'OWNED_COMMANDS contains $path');
		for (name in ["delete", "duplicate", "epic", "link", "promote", "supersede"])
			assertTrue(acceptsCommandName(name), 'acceptsCommandName($name)');
		// Verify strict UTF-8 byte order across OWNED_COMMANDS.
		for (i in 1...OWNED_COMMANDS.length)
			assertTrue(OWNED_COMMANDS[i - 1] < OWNED_COMMANDS[i], 'OWNED_COMMANDS byte order at $i');
	}
}
