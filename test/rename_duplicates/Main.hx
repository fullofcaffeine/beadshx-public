import beadshx.cli.DuplicatesView.DUPLICATES_AUTO_MERGE_ROUTE_UNAVAILABLE;
import beadshx.cli.DuplicatesView.FIND_DUPLICATES_AI_KEY_REQUIRED;
import beadshx.cli.DuplicatesView.FIND_DUPLICATES_AI_UNAVAILABLE;
import beadshx.cli.DuplicatesView.MergeResultView;
import beadshx.cli.DuplicatesView.duplicatesHelp;
import beadshx.cli.DuplicatesView.findDuplicatesHelp;
import beadshx.cli.DuplicatesView.formatPercentRounded;
import beadshx.cli.DuplicatesView.renderDuplicatesHuman;
import beadshx.cli.DuplicatesView.renderDuplicatesJson;
import beadshx.cli.DuplicatesView.renderFindDuplicatesHuman;
import beadshx.cli.DuplicatesView.renderFindDuplicatesJson;
import beadshx.cli.DuplicatesView.renderFindDuplicatesNotEnoughHuman;
import beadshx.cli.DuplicatesView.renderFindDuplicatesNotEnoughJson;
import beadshx.cli.DuplicatesView.renderNoDuplicatesHuman;
import beadshx.cli.DuplicatesView.renderNoDuplicatesJson;
import beadshx.cli.RenameView.RENAME_PREFIX_ROUTE_UNAVAILABLE;
import beadshx.cli.RenameView.RENAME_ROUTE_UNAVAILABLE;
import beadshx.cli.RenameView.renameHelp;
import beadshx.cli.RenameView.renamePrefixHelp;
import beadshx.cli.RenameView.renderMultiplePrefixesHintError;
import beadshx.cli.RenameView.renderMultiplePrefixesStderr;
import beadshx.cli.RenameView.renderRenameHuman;
import beadshx.cli.RenameView.renderRenamePrefixConfigRepairDryRunHuman;
import beadshx.cli.RenameView.renderRenamePrefixConfigRepairHuman;
import beadshx.cli.RenameView.renderRenamePrefixConfigRepairRawJson;
import beadshx.cli.RenameView.renderRenamePrefixDryRunHuman;
import beadshx.cli.RenameView.renderRenamePrefixEmptyHuman;
import beadshx.cli.RenameView.renderRenamePrefixStartHuman;
import beadshx.cli.RenameView.renderRenamePrefixSuccessHuman;
import beadshx.cli.RenameView.renderRenamePrefixSuccessRawJson;
import beadshx.cli.RenameView.renderRepairDoneHuman;
import beadshx.cli.RenameView.renderRepairDoneRawJson;
import beadshx.cli.RenameView.renderRepairDryRunHuman;
import beadshx.cli.RenameView.renderRepairLineHuman;
import beadshx.cli.RenameView.renderRepairStartHuman;
import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.TextStyle;
import beadshx.store.DuplicatesRules;
import beadshx.store.DuplicatesRules.DuplicateCandidate;
import beadshx.store.DuplicatesRules.FloatFlagValue;
import beadshx.store.RenameRules;
import beadshx.store.RenameRules.RepairCandidate;
import haxe.Int64;
import haxe.Json;

/**
	Pure target-neutral `--interp` contract suite for `RenameRules`,
	`DuplicatesRules`, `RenameView`, and `DuplicatesView` (Slice 2 of
	`beadshx-m10-02`: `rename`, `rename-prefix`, `duplicates`,
	`find-duplicates` / `find-dups`).
**/
class Main {
	static var assertions = 0;

	static function main():Void {
		renameValidationContracts();
		prefixValidationAndShorteningContracts();
		textReferenceRewritingContracts();
		repairPlanningAndHashContracts();
		dependencyRekeyAndJournalContracts();
		exactDuplicatesAndWinnerContracts();
		mechanicalSimilarityAndFloatFlagContracts();
		helpAndViewSchemaContracts();
		Sys.println('rename_duplicates Haxe contracts: PASS ($assertions assertions)');
	}

	static function renameValidationContracts():Void {
		final quote = (s:String) -> Json.stringify(s);

		// Valid IDs matching ^[a-z]+-[a-zA-Z0-9._-]+$
		assertTrue(RenameRules.isValidRenameId("bd-dolt"), "simple lowercase suffix");
		assertTrue(RenameRules.isValidRenameId("gt-Auth_1.2-rc1"), "mixed case, dot, underscore, hyphen suffix");
		assertTrue(RenameRules.isValidRenameId("a-1"), "single-letter prefix + single digit");

		// Invalid IDs
		assertTrue(!RenameRules.isValidRenameId(""), "empty rejected");
		assertTrue(!RenameRules.isValidRenameId("bd"), "missing hyphen rejected");
		assertTrue(!RenameRules.isValidRenameId("bd-"), "trailing empty suffix rejected");
		assertTrue(!RenameRules.isValidRenameId("-abc"), "missing prefix rejected");
		assertTrue(!RenameRules.isValidRenameId("BD-abc"), "uppercase prefix rejected");
		assertTrue(!RenameRules.isValidRenameId("bd1-abc"), "digit in prefix rejected");
		assertTrue(!RenameRules.isValidRenameId("bd-abc def"), "space in suffix rejected");
		assertTrue(!RenameRules.isValidRenameId("bd-abc/def"), "slash in suffix rejected");

		// validateRenameArgs
		equal(RenameRules.validateRenameArgs("bd-1", "bd-1", quote), "old and new IDs are the same");
		equal(RenameRules.validateRenameArgs("bd-1", "INVALID", quote), 'invalid new ID format "INVALID": must be prefix-suffix (e.g., bd-dolt)');
		equal(RenameRules.validateRenameArgs("bd-1", "bd-new", quote), null);
	}

	static function prefixValidationAndShorteningContracts():Void {
		// Valid prefixes normalized by stripping trailing hyphens
		switch RenameRules.validateAndNormalizePrefix("kw-") {
			case Success(v):
				equal(v, "kw");
			case Failure(msg):
				fail('expected valid prefix kw-, got $msg');
		}
		switch RenameRules.validateAndNormalizePrefix("team") {
			case Success(v):
				equal(v, "team");
			case Failure(msg):
				fail('expected valid prefix team, got $msg');
		}
		switch RenameRules.validateAndNormalizePrefix("my-proj---") {
			case Success(v):
				equal(v, "my-proj");
			case Failure(msg):
				fail('expected valid prefix my-proj---, got $msg');
		}

		// Invalid prefixes (upstream cmd/bd/rename_prefix.go:223-239)
		for (bad in ["", "-", "---", "1abc", "Upper", "bad_char", "a/b", "-lead"]) {
			switch RenameRules.validateAndNormalizePrefix(bad) {
				case Success(v):
					fail('expected invalid prefix "$bad", got "$v"');
				case Failure(msg):
					assertTrue(msg != "", 'non-empty error for $bad');
			}
		}

		// extractIssuePrefix (internal/utils/issue_id.go)
		equal(RenameRules.extractIssuePrefix("bd-123"), "bd");
		equal(RenameRules.extractIssuePrefix("knowledge-work-a1b2"), "knowledge-work");
		equal(RenameRules.extractIssuePrefix("knowledge-work-a1b2.1"), "knowledge-work");
		equal(RenameRules.extractIssuePrefix("bd-dolt"), "bd");
		equal(RenameRules.extractIssuePrefix("beads-vscode-1"), "beads-vscode");
		equal(RenameRules.extractIssuePrefix("nohyphen"), "");

		// extractIssueNumber
		equal(RenameRules.extractIssueNumber("bd-42"), 42);
		equal(RenameRules.extractIssueNumber("bd-42.3"), 42);
		equal(RenameRules.extractIssueNumber("bd-abc"), 0);

		// detectPrefixes & sortedPrefixCounts
		final counts = RenameRules.detectPrefixes(["zeta-1", "alpha-2", "alpha-3", "zeta-4", "nohyphen"]);
		final sorted = RenameRules.sortedPrefixCounts(counts);
		equal(sorted.length, 2);
		equal(sorted[0].prefix, "alpha");
		equal(sorted[0].count, 2);
		equal(sorted[1].prefix, "zeta");
		equal(sorted[1].count, 2);

		// rewriteIssueId — including PR #5135 shortening ("beads-vscode-" -> "beads-")
		equal(RenameRules.rewriteIssueId("knowledge-work-", "kw-", "knowledge-work-42"), "kw-42");
		equal(RenameRules.rewriteIssueId("beads-vscode", "beads", "beads-vscode-1"), "beads-1");
		equal(RenameRules.rewriteIssueId("beads-vscode", "beads", "beads-vscode-a1b2.3"), "beads-a1b2.3");
		equal(RenameRules.rewriteIssueId("old", "new", "other-99"), "other-99");
	}

	static function textReferenceRewritingContracts():Void {
		// Exact word-boundary replacement for `bd rename`
		equal(RenameRules.replaceWordBoundary("See bd-1 and bd-10 and xbd-1 and bd-1_foo and (bd-1).", "bd-1", "bd-auth"),
			"See bd-auth and bd-10 and xbd-1 and bd-1_foo and (bd-auth).");
		equal(RenameRules.replaceWordBoundary("bd-a.1 follows bd-a.10 and bd-a.1!", "bd-a.1", "bd-root"), "bd-root follows bd-a.10 and bd-root!");

		// Five-field rewrite detection
		final unchanged = RenameRules.rewriteIssueTextReferences({
			title: "Unrelated title",
			description: "Mentions bd-100 only",
			design: "",
			notes: "",
			acceptanceCriteria: ""
		}, "bd-10", "bd-ten");
		equal(unchanged.changed, false);

		final rewritten = RenameRules.rewriteIssueTextReferences({
			title: "Follow up on bd-10",
			description: "Depends on bd-10, not bd-100",
			design: "Reuse bd-10 schema",
			notes: "Ref: [bd-10]",
			acceptanceCriteria: "Matches bd-10 behavior"
		}, "bd-10", "bd-ten");
		equal(rewritten.changed, true);
		equal(rewritten.title, "Follow up on bd-ten");
		equal(rewritten.description, "Depends on bd-ten, not bd-100");
		equal(rewritten.design, "Reuse bd-ten schema");
		equal(rewritten.notes, "Ref: [bd-ten]");
		equal(rewritten.acceptanceCriteria, "Matches bd-ten behavior");

		// Numeric prefix reference rewrite (`\b<oldP>-(\d+)\b`) for `bd rename-prefix`
		equal(RenameRules.rewritePrefixNumericReferences("See old-1, old-42, xold-1, old-1a, old-abc", "old-", "new-"),
			"See new-1, new-42, xold-1, old-1a, old-abc");
		equal(RenameRules.rewritePrefixNumericReferences("Shorten beads-vscode-7 and beads-vscode-99!", "beads-vscode", "beads"),
			"Shorten beads-7 and beads-99!");

		// Repair map reference rewrite (`\b[a-z][a-z0-9-]*-[a-z0-9]+\b`)
		final renameMap = ["old-1" => "mtg-aaaa1111", "legacy-a1b2" => "mtg-bbbb2222"];
		equal(RenameRules.rewriteRepairIdReferences("Blocks old-1 and legacy-a1b2; keeps mtg-1 and xold-1", renameMap),
			"Blocks mtg-aaaa1111 and mtg-bbbb2222; keeps mtg-1 and xold-1");
	}

	static function repairPlanningAndHashContracts():Void {
		// RFC3339 -> UnixNano matching Go's time.Time.UnixNano()
		equal(Int64.toStr(RenameRules.rfc3339ToUnixNano("1970-01-01T00:00:00Z")), "0");
		equal(Int64.toStr(RenameRules.rfc3339ToUnixNano("2025-01-02T03:04:05.123456789Z")), "1735787045123456789");
		equal(Int64.toStr(RenameRules.rfc3339ToUnixNano("2025-01-02T05:04:05+02:00")), "1735787045000000000");
		equal(Int64.toStr(RenameRules.rfc3339ToUnixNano("")), "-6795364578871345152");

		// Deterministic hash ID generation + collision avoidance
		final used = new Map<String, Bool>();
		final first = switch RenameRules.generateRepairHashId("mtg", "Task A", "Desc A", "alice", "2025-01-02T03:04:05Z", used) {
			case Success(id): id;
			case Failure(msg):
				fail(msg);
				"";
		};
		assertTrue(StringTools.startsWith(first, "mtg-") && first.length == 12, "8-hex-char hash suffix");
		// Same inputs + collision forces nonce increment to a distinct ID
		used.set(first, true);
		final second = switch RenameRules.generateRepairHashId("mtg", "Task A", "Desc A", "alice", "2025-01-02T03:04:05Z", used) {
			case Success(id): id;
			case Failure(msg):
				fail(msg);
				"";
		};
		assertTrue(second != first && StringTools.startsWith(second, "mtg-"), "collision produces distinct nonce hash");

		// planRepairRenames preserves correct prefix issues and deterministically orders incorrect ones by (prefix, number)
		final candidates:Array<RepairCandidate> = [
			{
				id: "mtg-10",
				title: "Already good",
				description: "",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				createdAt: "2025-01-01T00:00:00Z"
			},
			{
				id: "zzz-2",
				title: "Z2",
				description: "",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				createdAt: "2025-01-01T00:00:00Z"
			},
			{
				id: "aaa-10",
				title: "A10",
				description: "",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				createdAt: "2025-01-01T00:00:00Z"
			},
			{
				id: "aaa-2",
				title: "A2",
				description: "",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				createdAt: "2025-01-01T00:00:00Z"
			}
		];
		switch RenameRules.planRepairRenames("mtg-", candidates, "alice") {
			case Failure(msg):
				fail(msg);
			case Success(plan):
				equal(plan.targetPrefix, "mtg");
				equal(plan.correctIssues.length, 1);
				equal(plan.correctIssues[0].id, "mtg-10");
				equal(plan.renames.length, 3);
				equal(plan.renames[0].oldId, "aaa-2");
				equal(plan.renames[1].oldId, "aaa-10");
				equal(plan.renames[2].oldId, "zzz-2");
				assertTrue(plan.renameMap.get("aaa-2") == plan.renames[0].newId, "renameMap matches planned ID");
		}
	}

	static function dependencyRekeyAndJournalContracts():Void {
		// Deterministic UUIDv5 dependency primary key rekeying
		final oldPk = RenameRules.dependencyRowId("bd-1", "bd-2");
		final samePk = RenameRules.dependencyRowId("bd-1", "bd-2");
		final newPk = RenameRules.dependencyRowId("bd-renamed", "bd-2");
		final reversedPk = RenameRules.dependencyRowId("bd-2", "bd-1");
		equal(oldPk, samePk);
		assertTrue(oldPk != newPk, "renaming source changes deterministic dep PK");
		assertTrue(oldPk != reversedPk, "direction matters in deterministic dep PK");
		equal(oldPk.length, 36);

		// Events journal activation precedence: env > config > false
		equal(RenameRules.eventsJournalEnabled(null, null), false);
		equal(RenameRules.eventsJournalEnabled(null, "true"), true);
		equal(RenameRules.eventsJournalEnabled("0", "true"), false);
		equal(RenameRules.eventsJournalEnabled("1", "false"), true);
		equal(RenameRules.eventsJournalEnabled("invalid", "on"), true);
		equal(RenameRules.eventsJournalEnabled("off", "yes"), false);

		// Journal edge dedupe, sorting, and endpoint remapping
		final edges = RenameRules.sortAndDedupeJournalEdges([
			{
				source: "bd-2",
				target: "bd-1",
				kind: "blocks",
				metadata: "{}"
			},
			{
				source: "bd-1",
				target: "bd-3",
				kind: "related",
				metadata: "{}"
			},
			{
				source: "bd-2",
				target: "bd-1",
				kind: "blocks",
				metadata: "{}"
			}
		]);
		equal(edges.length, 2);
		equal(edges[0].source, "bd-1");
		equal(edges[1].source, "bd-2");

		final remapped0 = RenameRules.remapJournalEdge(edges[0], "bd-1", "bd-new");
		equal(remapped0.source, "bd-new");
		equal(remapped0.target, "bd-3");
		final remapped1 = RenameRules.remapJournalEdge(edges[1], "bd-1", "bd-new");
		equal(remapped1.source, "bd-2");
		equal(remapped1.target, "bd-new");
	}

	static function exactDuplicatesAndWinnerContracts():Void {
		function mk(id:String, title:String, desc:String, status:String, depOn:Int, depBy:Int, notes:String = ""):DuplicateCandidate {
			return {
				id: id,
				title: title,
				description: desc,
				design: "",
				acceptanceCriteria: "",
				notes: notes,
				status: status,
				priority: 2,
				dependencyCount: depOn,
				dependentCount: depBy
			};
		}

		final all = [
			mk("bd-3", "Dup Task", "Same body", "open", 0, 0),
			mk("bd-1", "Dup Task", "Same body", "open", 1, 0),
			mk("bd-2", "Dup Task", "Same body", "open", 0, 2), // weight = 2*3 + 0 = 6 (wins!)
			mk("bd-4", "Dup Task", "Same body", "closed", 5, 5), // excluded by openIssuesOf
			mk("bd-5", "Other", "Mentions bd-1 and bd-3 and bd-1", "open", 0, 0),
			mk("bd-6", "Unique", "No dup", "open", 0, 0)
		];

		final open = DuplicatesRules.openIssuesOf(all);
		equal(open.length, 5);

		final groups = DuplicatesRules.findDuplicateGroups(open);
		equal(groups.length, 1);
		equal(groups[0].length, 3);
		// Members preserve SearchIssues input order (cmd/bd/duplicates.go:214)
		equal(groups[0][0].id, "bd-3");
		equal(groups[0][1].id, "bd-1");
		equal(groups[0][2].id, "bd-2");

		// Text reference counts across ALL issues (including self/other)
		final refs = DuplicatesRules.countTextReferences(all);
		equal(refs.get("bd-1"), 2);
		equal(refs.get("bd-3"), 1);

		// Anti-orphan winner: structural weight (bd-2: weight 6) beats higher text refs (bd-1: weight 1, 2 refs)
		final winner = DuplicatesRules.chooseMergeTarget(groups[0], refs);
		assertTrue(winner != null, "winner found");
		equal(winner.id, "bd-2");
		equal(DuplicatesRules.mergeSourcesOf(groups[0], winner.id).join(","), "bd-3,bd-1");

		// Tie on structural weight -> higher text refs wins
		final equalWeightGroup = [
			mk("bd-10", "Tie", "Same", "open", 0, 0),
			mk("bd-20", "Tie", "Same", "open", 0, 0)
		];
		final tieRefs = ["bd-20" => 3, "bd-10" => 1];
		equal(DuplicatesRules.chooseMergeTarget(equalWeightGroup, tieRefs).id, "bd-20");

		// Tie on both weight and refs -> lexicographically smallest ID wins
		equal(DuplicatesRules.chooseMergeTarget(equalWeightGroup, new Map<String, Int>()).id, "bd-10");
	}

	static function mechanicalSimilarityAndFloatFlagContracts():Void {
		// Tokenization: lowercase, preserves hyphens, skips 1-char tokens
		final tokens = DuplicatesRules.tokenize("Fix a SQL-query bug! SQL-query x 9");
		equal(tokens.get("fix"), 1);
		equal(tokens.get("sql-query"), 2);
		equal(tokens.get("bug"), 1);
		equal(tokens.exists("a"), false);
		equal(tokens.exists("x"), false);
		equal(tokens.exists("9"), false);

		// Identical token maps -> Jaccard = 1.0, Cosine = 1.0
		assertNear(DuplicatesRules.jaccardSimilarity(tokens, tokens), 1.0);
		assertNear(DuplicatesRules.cosineSimilarity(tokens, tokens), 1.0);

		// Disjoint maps -> 0.0
		final other = DuplicatesRules.tokenize("render markdown table");
		assertNear(DuplicatesRules.jaccardSimilarity(tokens, other), 0.0);
		assertNear(DuplicatesRules.cosineSimilarity(tokens, other), 0.0);

		// Partial overlap + threshold + descending sort + limit
		final candidates:Array<DuplicateCandidate> = [
			{
				id: "bd-1",
				title: "Fix auth token refresh crash",
				description: "oauth refresh fails",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				status: "open",
				priority: 2,
				dependencyCount: 0,
				dependentCount: 0
			},
			{
				id: "bd-2",
				title: "Fix auth token refresh crash",
				description: "oauth refresh fails",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				status: "open",
				priority: 2,
				dependencyCount: 0,
				dependentCount: 0
			},
			{
				id: "bd-3",
				title: "Fix auth token refresh bug",
				description: "oauth refresh error",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				status: "open",
				priority: 2,
				dependencyCount: 0,
				dependentCount: 0
			},
			{
				id: "bd-4",
				title: "Update CSS footer padding",
				description: "layout tweak",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				status: "open",
				priority: 2,
				dependencyCount: 0,
				dependentCount: 0
			}
		];
		final allPairs = DuplicatesRules.findMechanicalDuplicates(candidates, 0.5, 0);
		equal(allPairs.length, 3);
		// Exact identical pair (bd-1, bd-2) ranks first at 1.0
		equal(allPairs[0].issueA.id, "bd-1");
		equal(allPairs[0].issueB.id, "bd-2");
		assertNear(allPairs[0].similarity, 1.0);
		// Limit caps output
		final capped = DuplicatesRules.findMechanicalDuplicates(candidates, 0.5, 1);
		equal(capped.length, 1);

		// filterClosedIfNoStatus
		final closedItem:DuplicateCandidate = {
			id: "bd-closed",
			title: "Closed",
			description: "",
			design: "",
			acceptanceCriteria: "",
			notes: "",
			status: "closed",
			priority: 2,
			dependencyCount: 0,
			dependentCount: 0
		};
		final mixed:Array<DuplicateCandidate> = [candidates[0], closedItem];
		equal(DuplicatesRules.filterClosedIfNoStatus(mixed, "").length, 1);
		equal(DuplicatesRules.filterClosedIfNoStatus(mixed, "all").length, 2);
		equal(DuplicatesRules.filterClosedIfNoStatus(mixed, "closed").length, 2);

		// parseFloat64Flag (strict Go strconv.ParseFloat + pflag error phrasing)
		switch DuplicatesRules.parseFloat64Flag("--threshold", "0.75") {
			case FloatAccepted(v):
				assertNear(v, 0.75);
			case FloatRejected(msg):
				fail(msg);
		}
		switch DuplicatesRules.parseFloat64Flag("--threshold", "1e-2") {
			case FloatAccepted(v):
				assertNear(v, 0.01);
			case FloatRejected(msg):
				fail(msg);
		}
		switch DuplicatesRules.parseFloat64Flag("--threshold", "not-a-float") {
			case FloatAccepted(v):
				fail('expected rejection, got $v');
			case FloatRejected(msg):
				equal(msg, 'invalid argument "not-a-float" for "--threshold" flag: strconv.ParseFloat: parsing "not-a-float": invalid syntax');
		}
		switch DuplicatesRules.parseFloat64Flag("--threshold", " 0.5 ") {
			case FloatAccepted(v):
				fail('expected whitespace rejection, got $v');
			case FloatRejected(_):
		}

		// Banker's rounding (Go %.0f)
		equal(formatPercentRounded(0.5), "50");
		equal(formatPercentRounded(0.625), "62");
		equal(formatPercentRounded(0.635), "64");
		equal(formatPercentRounded(0.0), "0");
	}

	static function helpAndViewSchemaContracts():Void {
		final globals = "Global Flags:\n      --json   Output in JSON format\n";
		final plainStyles = TerminalStyles.plain(_ -> new IdentityStyle());

		// Help pages
		final rh = renameHelp(globals);
		assertTrue(StringTools.startsWith(rh, "Rename an issue from one ID to another.\n"), "rename help start");
		assertTrue(rh.indexOf("  bd rename <old-id> <new-id> [flags]\n") >= 0, "rename help usage");

		final rph = renamePrefixHelp(globals);
		assertTrue(StringTools.startsWith(rph, "Rename the issue prefix for all issues in the database.\n"), "rename-prefix help start");
		assertTrue(rph.indexOf("      --dry-run   Preview changes without applying them\n") >= 0, "rename-prefix --dry-run flag");
		assertTrue(rph.indexOf("      --repair    Repair database with multiple prefixes by consolidating them\n") >= 0, "rename-prefix --repair flag");

		final dh = duplicatesHelp(globals);
		assertTrue(StringTools.startsWith(dh, "Find issues with identical content"), "duplicates help start");
		assertTrue(dh.indexOf("      --auto-merge   Automatically merge all duplicates\n") >= 0, "duplicates --auto-merge flag");
		assertTrue(dh.indexOf("      --dry-run      Show what would be merged without making changes\n") >= 0, "duplicates --dry-run flag");

		final fdh = findDuplicatesHelp(globals);
		assertTrue(StringTools.startsWith(fdh, "Find issues that are semantically similar"), "find-duplicates help start");
		assertTrue(fdh.indexOf("Aliases:\n  find-duplicates, find-dups\n") >= 0, "find-duplicates alias");
		assertTrue(fdh.indexOf("      --threshold float   Similarity threshold (0.0-1.0, lower = more results) (default 0.5)\n") >= 0,
			"find-duplicates threshold float help");

		// Constants
		assertTrue(RENAME_ROUTE_UNAVAILABLE.indexOf("rename") >= 0, "rename route message");
		assertTrue(RENAME_PREFIX_ROUTE_UNAVAILABLE.indexOf("rename-prefix") >= 0, "rename-prefix route message");
		assertTrue(DUPLICATES_AUTO_MERGE_ROUTE_UNAVAILABLE.indexOf("duplicates --auto-merge") >= 0, "duplicates route message");
		equal(FIND_DUPLICATES_AI_KEY_REQUIRED, "--method ai requires ANTHROPIC_API_KEY, MINIMAX_API_KEY, or ai.api_key in config");
		assertTrue(FIND_DUPLICATES_AI_UNAVAILABLE.indexOf("--method ai") >= 0, "ai unavailable message");

		// Rename views & raw JSON
		equal(renderRenameHuman("bd-1", "bd-auth", plainStyles), "Renamed bd-1 -> bd-auth\n");
		equal(renderRenamePrefixEmptyHuman("kw"), "No issues to rename. Updating prefix to kw\n");
		equal(renderRenamePrefixConfigRepairDryRunHuman("old", "kw", 3),
			"DRY RUN: config prefix disagrees with issue IDs — would repair config only: 'old' -> 'kw' (3 issue IDs already correct)\n");
		equal(renderRenamePrefixConfigRepairHuman("old", "kw", 3, plainStyles),
			"✓ Repaired config prefix: 'old' -> 'kw' (3 issue IDs already correct, none rewritten)\n");
		equal(renderRenamePrefixConfigRepairRawJson("old", "kw"),
			'{\n  "config_repaired": true,\n  "issues_count": 0,\n  "new_prefix": "kw",\n  "old_prefix": "old"\n}\n');
		equal(renderRenamePrefixStartHuman("old", "kw"), "Renaming issues from prefix 'old' to 'kw'...\n");
		equal(renderRenamePrefixSuccessHuman("old", "kw", plainStyles), "✓ Successfully renamed prefix from old to kw\n");
		equal(renderRenamePrefixSuccessRawJson("old", "kw", 4), '{\n  "issues_count": 4,\n  "new_prefix": "kw",\n  "old_prefix": "old"\n}\n');
		equal(renderRenamePrefixDryRunHuman("old", "kw", [{oldId: "old-1", newId: "kw-1"}], plainStyles),
			"DRY RUN: Would rename issues from prefix 'old' to 'kw'\n\nSample changes:\n  old-1 -> kw-1\n");

		final multiStderr = renderMultiplePrefixesStderr([{prefix: "a", count: 1}, {prefix: "b", count: 2}], plainStyles);
		assertTrue(multiStderr.indexOf("Multiple prefixes detected in database:\n") >= 0, "multi prefix header");
		final hintPlain = renderMultiplePrefixesHintError("mtg", false);
		equal(hintPlain.human, "Error: cannot rename with multiple prefixes. Use --repair to consolidate.\nHint: Example: bd rename-prefix mtg --repair\n");
		assertTrue(hintPlain.json.indexOf('"schema_version": 1') >= 0 && hintPlain.json.indexOf('"data"') < 0, "legacy hint JSON");
		final hintEnv = renderMultiplePrefixesHintError("mtg", true);
		assertTrue(hintEnv.json.indexOf('"data": {') >= 0, "enveloped hint JSON");

		assertTrue(renderRepairDryRunHuman("mtg", 1, [{oldId: "old-1", newId: "mtg-abcd1234"}], plainStyles).indexOf("old-1 -> mtg-abcd1234") >= 0,
			"repair dry-run");
		assertTrue(renderRepairStartHuman("mtg", 1, 2, plainStyles).indexOf("Issues to repair: 2") >= 0, "repair start");
		equal(renderRepairLineHuman("old-1", "mtg-abcd1234", plainStyles), "  Renamed old-1 -> mtg-abcd1234\n");
		assertTrue(renderRepairDoneHuman(2, "mtg", 2, 1, plainStyles).indexOf("Successfully consolidated 2 prefixes into mtg") >= 0, "repair done");
		equal(renderRepairDoneRawJson("mtg", 2, 2, 1),
			'{\n  "issues_repaired": 2,\n  "issues_unchanged": 1,\n  "prefixes_found": 2,\n  "target_prefix": "mtg"\n}\n');

		// Duplicates views & Go HTML-escaped JSON (`&&` -> `\u0026\u0026`)
		equal(renderNoDuplicatesHuman(), "No duplicates found!\n");
		equal(renderNoDuplicatesJson(), '{\n  "duplicate_groups": 0,\n  "groups": [],\n  "schema_version": 1\n}\n');

		final g1:Array<DuplicateCandidate> = [
			{
				id: "bd-1",
				title: "A & B",
				description: "same",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				status: "open",
				priority: 1,
				dependencyCount: 0,
				dependentCount: 1
			},
			{
				id: "bd-2",
				title: "A & B",
				description: "same",
				design: "",
				acceptanceCriteria: "",
				notes: "",
				status: "open",
				priority: 2,
				dependencyCount: 0,
				dependentCount: 0
			}
		];
		final mergeRes:Array<MergeResultView> = [
			{
				target: "bd-1",
				sources: ["bd-2"],
				closed: ["bd-2"],
				linked: ["bd-2"],
				reparented: [],
				errors: []
			}
		];
		final dupJson = renderDuplicatesJson([g1], new Map<String, Int>(), true, false, mergeRes);
		assertTrue(dupJson.indexOf('"duplicate_groups": 1') >= 0, "duplicate_groups count");
		assertTrue(dupJson.indexOf('"title": "A \\u0026 B"') >= 0, "Go HTML-escaped ampersand in title");
		assertTrue(dupJson.indexOf('bd close bd-2 \\u0026\\u0026 bd dep add bd-2 bd-1 --type related') >= 0, "Go HTML-escaped && in suggested_action");
		assertTrue(dupJson.indexOf('"merge_commands": [') >= 0, "merge_commands included");
		assertTrue(dupJson.indexOf('"merge_results": [') >= 0, "merge_results included");
		assertTrue(dupJson.indexOf('"schema_version": 1') >= 0, "schema_version included");

		final dupHuman = renderDuplicatesHuman([g1], new Map<String, Int>(), false, false, plainStyles);
		assertTrue(dupHuman.indexOf("Found 1 duplicate group(s):") >= 0, "duplicates human header");
		assertTrue(dupHuman.indexOf("→ bd-1 (open, P1, weight=3, 0 refs)") >= 0, "duplicates winner marker");
		assertTrue(dupHuman.indexOf("Run with --auto-merge to execute all suggested merges") >= 0, "duplicates hint");

		// Find-duplicates views & JSON
		equal(renderFindDuplicatesNotEnoughHuman(), "Not enough issues to compare (need at least 2)\n");
		equal(renderFindDuplicatesNotEnoughJson(), '{\n  "count": 0,\n  "pairs": [],\n  "schema_version": 1\n}\n');
		equal(renderFindDuplicatesHuman([], 0.5, plainStyles), "No similar issues found (threshold: 50%)\n");

		final simPairs = DuplicatesRules.findMechanicalDuplicates(g1, 0.5, 50);
		final fdHuman = renderFindDuplicatesHuman(simPairs, 0.5, plainStyles);
		assertTrue(fdHuman.indexOf("Pair 1 (100% similar):") >= 0, "find-duplicates human pair");
		assertTrue(fdHuman.indexOf("Compare: bd show bd-1 bd-2") >= 0, "find-duplicates compare line");

		final fdJson = renderFindDuplicatesJson(simPairs, "mechanical", 0.5);
		assertTrue(fdJson.indexOf('"count": 1') >= 0, "find-duplicates JSON count");
		assertTrue(fdJson.indexOf('"method": "mechanical"') >= 0, "find-duplicates JSON method");
		assertTrue(fdJson.indexOf('"issue_a_title": "A \\u0026 B"') >= 0, "find-duplicates JSON HTML-escaped title");
		assertTrue(fdJson.indexOf('"threshold": 0.5') >= 0, "find-duplicates JSON threshold");
		assertTrue(fdJson.indexOf('"schema_version": 1') >= 0, "find-duplicates JSON schema_version");
		assertTrue(fdJson.indexOf('"issue_a_title"') < fdJson.indexOf('"issue_b_id"'), "default find-duplicates JSON sorts inner keys");
		final fdEnvJson = renderFindDuplicatesJson(simPairs, "mechanical", 0.5, null, true);
		assertTrue(fdEnvJson.indexOf('"issue_b_id"') < fdEnvJson.indexOf('"issue_a_title"'), "envelope find-duplicates JSON keeps struct field order");
	}

	static function assertTrue(cond:Bool, label:String):Void {
		assertions++;
		if (!cond)
			fail('assertion failed: $label');
	}

	static function assertNear(actual:Float, expected:Float, eps:Float = 1e-9):Void {
		assertions++;
		if (Math.abs(actual - expected) > eps)
			fail('float mismatch:\n  expected: $expected\n  actual:   $actual');
	}

	static function equal<T>(actual:T, expected:T):Void {
		assertions++;
		if (actual != expected)
			fail('mismatch:\n  expected: $expected\n  actual:   $actual');
	}

	static function fail(message:String):Void {
		Sys.stderr().writeString('FAIL: $message\n');
		Sys.exit(1);
	}
}

private final class IdentityStyle implements TextStyle {
	public function new() {}

	public function render(text:String):String {
		return text;
	}
}
