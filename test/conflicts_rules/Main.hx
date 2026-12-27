import beadshx.cli.Command;
import beadshx.cli.CommandRegistry.OWNED_COMMANDS;
import beadshx.cli.CommandRegistry.acceptsCommandName;
import beadshx.cli.ConflictsView;
import beadshx.cli.DoltView;
import beadshx.remote.ConflictResolutionRules;
import beadshx.remote.ConflictResolutionRules.ConcludeAction;
import beadshx.remote.ConflictResolutionRules.ConflictFieldValue;
import beadshx.remote.ConflictResolutionRules.ConflictTableEntry;
import beadshx.remote.ConflictResolutionRules.MergeBlockersReadResult;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.ConflictResolutionRules.RowResolveOutcome;
import beadshx.remote.ConflictResolutionRules.RowResolveValidation;
import beadshx.remote.ConflictResolutionRules.StrategyResolution;
import beadshx.remote.DoltRemoteRules;
import beadshx.remote.DoltRemoteRules.ConflictRow;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.DoltRemoteRules.ResetDataClassifyResult;
import beadshx.remote.DoltRemoteRules.ResetDataDirProbe;
import beadshx.remote.DoltRemoteRules.ResetDataKind;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
import beadshx.remote.VcRules.DiffEntry;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.DoltRemoteStorePort;
import beadshx.store.DoltRemoteStorePort.DoltCommitOutcome;
import beadshx.store.DoltRemoteStorePort.DoltMergeConflictSummary;
import beadshx.store.DoltRemoteStorePort.DoltPullOutcome;
import beadshx.store.DoltRemoteStorePort.RecomputeAllBlockedOutcome;
import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import beadshx.store.StoreResult;

private final class StubConflictsRemoteStore implements DoltRemoteStorePort {
	public var tableKeys:Array<ConflictTableEntry> = [];
	public var conflictRows:Array<ParsedConflictRow> = [];
	public var pendingDirty:Bool = false;
	public var resolvedTables:Array<String> = [];
	public var committedMessages:Array<String> = [];

	public function new() {}

	public function isAvailable():Bool
		return true;

	public function listRemotes(beadsDir:String, databaseName:String):StoreResult<Array<RemoteEntry>>
		return Success([]);

	public function addRemote(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function removeRemote(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function currentCommit(beadsDir:String, databaseName:String, lenient:Bool):StoreResult<String>
		return Success("0123456789abcdefghijklmnopqrstuv");

	public function commitAll(beadsDir:String, databaseName:String, message:String, readOnly:Bool, lenient:Bool):StoreResult<DoltCommitOutcome>
		return Success({committed: false, beforeHash: "0123456789abcdefghijklmnopqrstuv", afterHash: "0123456789abcdefghijklmnopqrstuv"});

	public function push(beadsDir:String, databaseName:String, remote:String, force:Bool, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function pushWithTimeout(beadsDir:String, databaseName:String, remote:String, timeoutSeconds:Float):StoreResult<Bool>
		return Success(true);

	public function pull(beadsDir:String, databaseName:String, remote:String, strategy:String, readOnly:Bool, onNotice:String->Void):DoltPullOutcome
		return PullSucceeded;

	public function listConflicts(beadsDir:String, databaseName:String):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function getMergeBlockers(beadsDir:String, databaseName:String):StoreResult<SyncMergeBlockers>
		return Success({merging: false, schemaConflictTables: [], constraintViolations: []});

	public function recomputeAllBlocked(beadsDir:String, databaseName:String, readOnly:Bool):RecomputeAllBlockedOutcome
		return RecomputeAllBlockedOk(0);

	public function dirtyGraphFingerprint(beadsDir:String, databaseName:String):StoreResult<String>
		return Success("");

	public function listBranches(beadsDir:String, databaseName:String):StoreResult<Array<String>>
		return Success(["main"]);

	public function currentBranch(beadsDir:String, databaseName:String):StoreResult<String>
		return Success("main");

	public function createBranch(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function diffIssues(beadsDir:String, databaseName:String, fromRef:String, toRef:String):StoreResult<Array<DiffEntry>>
		return Success([]);

	public function mergeBranch(beadsDir:String, databaseName:String, branch:String, readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function mergeBranchWithStrategy(beadsDir:String, databaseName:String, branch:String, strategy:String,
			readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function listConflictTableKeys(beadsDir:String, databaseName:String):StoreResult<Array<ConflictTableEntry>>
		return Success(tableKeys);

	public function getConflictRows(beadsDir:String, databaseName:String, table:String):StoreResult<Array<ParsedConflictRow>>
		return Success(conflictRows);

	public function readMergeBlockers(beadsDir:String, databaseName:String):StoreResult<MergeBlockersReadResult>
		return Success({blockers: {merging: true, schemaConflictTables: [], constraintViolations: []}, error: null});

	public function resolveConflictsTable(beadsDir:String, databaseName:String, table:String, strategy:String, readOnly:Bool):StoreResult<Bool> {
		resolvedTables.push('${table}:${strategy}');
		return Success(true);
	}

	public function resolveConflictRows(beadsDir:String, databaseName:String, table:String, keys:Array<String>, strategy:String,
			readOnly:Bool):RowResolveOutcome
		return RowResolveSucceeded(keys.length);

	public function commitMergeResolution(beadsDir:String, databaseName:String, message:String, preHead:String, readOnly:Bool):StoreResult<Bool> {
		committedMessages.push(message);
		return Success(true);
	}

	public function hasCommittablePending(beadsDir:String, databaseName:String):StoreResult<Bool>
		return Success(pendingDirty);
}

/**
	Pure target-neutral `--interp` unit test suite for `beadshx-m13-06`:
	`bd conflicts`, `bd conflicts list`, `bd conflicts show`, `bd conflicts resolve`,
	and `bd dolt remote reset-data`.
**/
class Main {
	static var passed:Int = 0;

	static function assertTrue(cond:Bool, label:String):Void {
		if (!cond)
			throw 'FAIL: $label';
		passed++;
	}

	static function assertEq<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw 'FAIL ($label): expected <$expected>, got <$actual>';
		passed++;
	}

	static function schemaBlockers(tables:Array<String>):SyncMergeBlockers {
		return {
			merging: true,
			schemaConflictTables: tables,
			constraintViolations: []
		};
	}

	static function violationBlockers(table:String, count:Int, merging:Bool = true):SyncMergeBlockers {
		return {
			merging: merging,
			schemaConflictTables: [],
			constraintViolations: [{table: table, count: count}]
		};
	}

	static function main():Void {
		testResolveStrategy();
		testConcludeFlagValidation();
		testResolveTargetValidation();
		testShouldCommitResolution();
		testPlanConclude();
		testBuildConflictRowAndFilterShownFields();
		testModifyModifyOnlyRowResolveGuard();
		testClassifyResetDataRemote();
		testAllFiveHelpPages();
		testConflictsJsonAndHumanViews();
		testResetDataJsonAndHumanViews();
		testStoreAccessAndCommandRegistry();
		Sys.println('conflicts_rules: PASS ($passed assertions)');
	}

	static function testResolveStrategy():Void {
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(true, false, "")), "ok:ours", "ours flag");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(false, true, "")), "ok:theirs", "theirs flag");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(false, false, "theirs")), "ok:theirs", "strategy flag");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(true, false, "ours")), "ok:ours", "agreeing flags");

		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(true, true, "")), "err:pass --ours or --theirs, not both", "both sides refused");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(true, false, "theirs")), "err:--strategy theirs contradicts --ours",
			"contradiction refused");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(false, true, "ours")), "err:--strategy ours contradicts --theirs",
			"reverse contradiction refused");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(false, false, "")), "err:a resolution strategy is required: --ours or --theirs",
			"unset strategy refused");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(false, false, "mine")), 'err:invalid strategy "mine" (want "ours" or "theirs")',
			"garbage strategy refused");
		assertEq(formatStrat(ConflictResolutionRules.resolveStrategy(false, false, "OURS")), 'err:invalid strategy "OURS" (want "ours" or "theirs")',
			"uppercase strategy refused");
	}

	static function formatStrat(res:StrategyResolution):String {
		return switch res {
			case StrategyResolved(s): 'ok:${s}';
			case StrategyError(e): 'err:${e}';
		};
	}

	static function testConcludeFlagValidation():Void {
		assertEq(ConflictResolutionRules.concludeFlagConflict([], false, false, false, "", "", false), null, "bare --conclude valid");
		final withId = ConflictResolutionRules.concludeFlagConflict(["bd-1"], false, false, false, "", "", false);
		assertTrue(withId != null && withId.indexOf("takes no issue IDs") >= 0, "--conclude with id refused");
		final withAll = ConflictResolutionRules.concludeFlagConflict([], true, false, false, "", "", false);
		assertTrue(withAll != null && withAll.indexOf("takes no issue IDs") >= 0, "--conclude with --all refused");
		final withOurs = ConflictResolutionRules.concludeFlagConflict([], false, true, false, "", "", false);
		assertTrue(withOurs != null && withOurs.indexOf("takes no issue IDs") >= 0, "--conclude with --ours refused");
		final withTheirs = ConflictResolutionRules.concludeFlagConflict([], false, false, true, "", "", false);
		assertTrue(withTheirs != null && withTheirs.indexOf("takes no issue IDs") >= 0, "--conclude with --theirs refused");
		final withStrat = ConflictResolutionRules.concludeFlagConflict([], false, false, false, "ours", "", false);
		assertTrue(withStrat != null && withStrat.indexOf("takes no issue IDs") >= 0, "--conclude with --strategy refused");
		final withTable = ConflictResolutionRules.concludeFlagConflict([], false, false, false, "", "config", false);
		assertTrue(withTable != null && withTable.indexOf("takes no issue IDs") >= 0, "--conclude with --table refused");
		final withNoCommit = ConflictResolutionRules.concludeFlagConflict([], false, false, false, "", "", true);
		assertTrue(withNoCommit != null && withNoCommit.indexOf("opposites") >= 0, "--conclude with --no-commit refused");
	}

	static function testResolveTargetValidation():Void {
		assertEq(ConflictResolutionRules.validateResolveTarget(["bd-1"], false), null, "ids without --all valid");
		assertEq(ConflictResolutionRules.validateResolveTarget([], true), null, "--all without ids valid");
		assertEq(ConflictResolutionRules.validateResolveTarget([], false), "name the issue IDs to resolve, or pass --all (not both)", "neither refused");
		assertEq(ConflictResolutionRules.validateResolveTarget(["bd-1"], true), "name the issue IDs to resolve, or pass --all (not both)", "both refused");
	}

	static function testShouldCommitResolution():Void {
		final clean:SyncMergeBlockers = {merging: true, schemaConflictTables: [], constraintViolations: []};
		assertTrue(ConflictResolutionRules.shouldCommitResolution(1, 0, false, clean), "resolved and clean commits");
		assertTrue(!ConflictResolutionRules.shouldCommitResolution(0, 0, false, clean), "nothing resolved holds commit");
		assertTrue(!ConflictResolutionRules.shouldCommitResolution(1, 1, false, clean), "remaining conflicts hold commit");
		assertTrue(!ConflictResolutionRules.shouldCommitResolution(1, 0, true, clean), "--no-commit holds commit");
		assertTrue(!ConflictResolutionRules.shouldCommitResolution(1, 0, false, schemaBlockers(["issues"])), "schema conflict holds commit");
		assertTrue(!ConflictResolutionRules.shouldCommitResolution(1, 0, false, violationBlockers("comments", 2)), "constraint violation holds commit");

		assertTrue(!ConflictResolutionRules.isMergeBlocked(ConflictResolutionRules.emptyMergeBlockers()), "zero blockers not blocked");
		assertTrue(!ConflictResolutionRules.isMergeBlocked(clean), "merging alone not blocked");
		assertTrue(ConflictResolutionRules.isMergeBlocked(schemaBlockers(["issues"])), "schema conflict is blocked");
		assertTrue(ConflictResolutionRules.isMergeBlocked(violationBlockers("comments", 0)), "violation row even with 0 count is blocked");
	}

	static function testPlanConclude():Void {
		final openClean:SyncMergeBlockers = {merging: true, schemaConflictTables: [], constraintViolations: []};
		final closedClean = ConflictResolutionRules.emptyMergeBlockers();

		assertEq(ConflictResolutionRules.planConclude(0, openClean, null, true), ConcludeCommit, "open clean commits");
		assertEq(ConflictResolutionRules.planConclude(0, closedClean, null, true), ConcludeNothingToConclude, "closed clean nothing to conclude");
		assertEq(ConflictResolutionRules.planConclude(0, schemaBlockers(["issues"]), null, true), ConcludeBlocked, "schema conflict blocks");
		assertEq(ConflictResolutionRules.planConclude(0, violationBlockers("comments", 1), null, true), ConcludeBlocked, "violation blocks");
		assertEq(ConflictResolutionRules.planConclude(0, violationBlockers("labels", 3, false), null, true), ConcludeBlocked,
			"blocked wins over merging=false");
		assertEq(ConflictResolutionRules.planConclude(2, schemaBlockers(["issues"]), null, true), ConcludeConflictsLive, "live row conflicts outrank blockers");
		assertEq(ConflictResolutionRules.planConclude(0, closedClean, null, false), ConcludeCommit, "backend without status attempts commit");
		assertEq(ConflictResolutionRules.planConclude(0, closedClean, "dolt_merge_status missing", true), ConcludeCommit,
			"unreadable blockers still attempt commit");
	}

	static function testBuildConflictRowAndFilterShownFields():Void {
		final cols = [
			"base_id",
			"our_id",
			"their_id",
			"base_status",
			"our_status",
			"their_status",
			"base_title",
			"our_title",
			"their_title",
			"base_assignee",
			"our_assignee",
			"their_assignee",
			"our_diff_type",
			"their_diff_type",
			"our_cardinality"
		];
		final vals:Array<Null<String>> = [
			"bd-1",
			"bd-1",
			"bd-1",
			"open",
			"in_progress",
			"closed",
			"same title",
			"same title",
			"same title",
			null,
			"alice",
			null,
			"modified",
			"modified",
			"1"
		];
		final row = ConflictResolutionRules.buildConflictRow("issues", cols, vals);
		assertEq(row.key, "bd-1", "issues row key from id");
		assertTrue(row.baseExists && row.ourExists && row.theirExists, "modify/modify exists on all sides");
		assertEq(row.ourDiffType, "modified", "our diff_type captured");
		assertEq(row.theirDiffType, "modified", "their diff_type captured");
		assertEq(row.fields.length, 4, "meta columns excluded from fields");
		assertEq(ConflictResolutionRules.conflictKind(row), "both sides modified", "modify/modify kind");

		final diff = ConflictResolutionRules.differingFields(row.fields);
		assertEq(diff.length, 2, "only status and assignee differ");
		assertEq(diff[0].name, "status", "first differing field status");
		assertEq(diff[1].name, "assignee", "second differing field assignee (non-null vs null)");

		// filterShownFields must not mutate input rows.
		final rows = [row];
		final filtered = ConflictResolutionRules.filterShownFields(rows, false);
		assertEq(filtered[0].fields.length, 2, "filtered view keeps differing fields only");
		assertEq(rows[0].fields.length, 4, "input row not mutated by filterShownFields");
		final allKept = ConflictResolutionRules.filterShownFields(rows, true);
		assertEq(allKept[0].fields.length, 4, "--all-fields keeps every column");

		// Delete/modify row (they deleted).
		final delMod = ConflictResolutionRules.buildConflictRow("issues", [
			"base_id",
			"our_id",
			"their_id",
			"base_status",
			"our_status",
			"their_status",
			"our_diff_type",
			"their_diff_type"
		], ["bd-2", "bd-2", null, "open", "closed", null, "modified", "removed"]);
		assertEq(delMod.key, "bd-2", "delete/modify key from our_id");
		assertTrue(delMod.ourExists && !delMod.theirExists, "our exists, their absent");
		assertEq(ConflictResolutionRules.conflictKind(delMod), "we modified / they deleted", "we modified / they deleted kind");

		// All 5 conflictKind classifications.
		assertEq(ConflictResolutionRules.conflictKind({
			table: "issues",
			key: "k",
			ourDiffType: "",
			theirDiffType: "",
			baseExists: false,
			ourExists: true,
			theirExists: true,
			fields: []
		}), "both sides added", "both sides added");
		assertEq(ConflictResolutionRules.conflictKind({
			table: "issues",
			key: "k",
			ourDiffType: "",
			theirDiffType: "",
			baseExists: true,
			ourExists: false,
			theirExists: true,
			fields: []
		}), "we deleted / they modified", "we deleted / they modified");
		assertEq(ConflictResolutionRules.conflictKind({
			table: "issues",
			key: "k",
			ourDiffType: "",
			theirDiffType: "",
			baseExists: true,
			ourExists: false,
			theirExists: false,
			fields: []
		}), "both sides deleted", "both sides deleted");

		// Unkeyed table key fallback.
		final cfgRow = ConflictResolutionRules.buildConflictRow("config", ["base_key", "our_key", "their_key", "base_value", "our_value", "their_value"],
			[null, null, "kv.memory.x", null, null, "v"]);
		assertEq(cfgRow.key, "kv.memory.x", "unkeyed table uses first non-null field");
		assertTrue(!cfgRow.baseExists && !cfgRow.ourExists && cfgRow.theirExists, "their-only add detected");

		// Value display distinguishes NULL from empty and escapes newlines.
		assertEq(ConflictResolutionRules.conflictValueDisplay(null), "(null)", "null displays as (null)");
		assertEq(ConflictResolutionRules.conflictValueDisplay(""), '""', "empty string displays as quoted empty");
		assertEq(ConflictResolutionRules.conflictValueDisplay("a\nb"), "a\\nb", "newlines escaped");
		assertEq(ConflictResolutionRules.conflictValueDisplay("open"), "open", "plain string unchanged");
	}

	static function testModifyModifyOnlyRowResolveGuard():Void {
		assertTrue(ConflictResolutionRules.supportsRowResolve("issues"), "issues supports per-row resolve");
		assertTrue(!ConflictResolutionRules.supportsRowResolve("dependencies"), "dependencies is table-wide only");
		assertTrue(!ConflictResolutionRules.supportsRowResolve("config"), "config is table-wide only");

		for (bad in ["", "issues; DROP TABLE issues", "issues`", "iss ues", "../etc"])
			assertTrue(ConflictResolutionRules.validateConflictTable(bad) != null, 'reject table $bad');
		for (good in ["issues", "dependencies", "schema_migrations"])
			assertEq(ConflictResolutionRules.validateConflictTable(good), null, 'accept table $good');

		// Modify/modify with ours.
		final modMod:ConflictRow = {
			cols: [
				"base_id",
				"our_id",
				"their_id",
				"our_status",
				"their_status",
				"their_notes",
				"their_diff_type",
				"their_cardinality"
			],
			vals: ["bd-1", "bd-1", "bd-1", "open", "closed", null, "modified", "1"]
		};
		switch ConflictResolutionRules.validateRowResolveModifyModify("issues", "id", "bd-1", "ours", modMod) {
			case RowResolveValid(ourKey, cols, _):
				assertEq(ourKey, "bd-1", "ours extracts ourKey");
				assertEq(cols.length, 0, "ours needs no UPDATE columns");
			case RowResolveRefused(msg):
				throw 'unexpected refusal: $msg';
		}

		// Modify/modify with theirs excludes key and metadata columns.
		switch ConflictResolutionRules.validateRowResolveModifyModify("issues", "id", "bd-1", "theirs", modMod) {
			case RowResolveValid(ourKey, cols, vals):
				assertEq(ourKey, "bd-1", "theirs extracts ourKey");
				assertEq(cols.join(","), "status,notes", "theirs extracts only data columns");
				assertEq(vals[0], "closed", "their status value");
				assertEq(vals[1], null, "their NULL notes preserved");
			case RowResolveRefused(msg):
				throw 'unexpected refusal: $msg';
		}

		// Delete/modify (they deleted) MUST be refused to prevent silent history loss.
		final theyDeleted:ConflictRow = {
			cols: ["base_id", "our_id", "their_id", "our_status", "their_status"],
			vals: ["bd-2", "bd-2", null, "open", null]
		};
		switch ConflictResolutionRules.validateRowResolveModifyModify("issues", "id", "bd-2", "ours", theyDeleted) {
			case RowResolveValid(_, _, _):
				throw "expected delete/modify (their_id=null) to be refused";
			case RowResolveRefused(msg):
				assertTrue(msg.indexOf("not a modify/modify conflict") >= 0, "refuses their_id=null with clear message");
		}

		// Delete/modify (we deleted) MUST be refused.
		final weDeleted:ConflictRow = {
			cols: ["base_id", "our_id", "their_id", "our_status", "their_status"],
			vals: ["bd-3", null, "bd-3", null, "closed"]
		};
		switch ConflictResolutionRules.validateRowResolveModifyModify("issues", "id", "bd-3", "theirs", weDeleted) {
			case RowResolveValid(_, _, _):
				throw "expected delete/modify (our_id=null) to be refused";
			case RowResolveRefused(msg):
				assertTrue(msg.indexOf("not a modify/modify conflict") >= 0, "refuses our_id=null with clear message");
		}

		// Missing key columns refused.
		switch ConflictResolutionRules.validateRowResolveModifyModify("issues", "id", "bd-4", "ours", {
			cols: ["our_title"],
			vals: ["x"]
		}) {
			case RowResolveValid(_, _, _):
				throw "expected missing key columns to be refused";
			case RowResolveRefused(msg):
				assertTrue(msg.indexOf("has no our_id/their_id column") >= 0, "refuses missing key column");
		}

		// Malicious column identifier refused on theirs.
		switch ConflictResolutionRules.validateRowResolveModifyModify("issues", "id", "bd-5", "theirs", {
			cols: ["our_id", "their_id", "their_bad;col"],
			vals: ["bd-5", "bd-5", "x"]
		}) {
			case RowResolveValid(_, _, _):
				throw "expected invalid column name to be refused";
			case RowResolveRefused(msg):
				assertTrue(msg.indexOf("unexpected column") >= 0, "refuses invalid SQL column identifier");
		}

		// No their_* data columns refused on theirs.
		switch ConflictResolutionRules.validateRowResolveModifyModify("issues", "id", "bd-6", "theirs", {
			cols: ["our_id", "their_id", "their_diff_type"],
			vals: ["bd-6", "bd-6", "modified"]
		}) {
			case RowResolveValid(_, _, _):
				throw "expected zero their_* data columns to be refused";
			case RowResolveRefused(msg):
				assertTrue(msg.indexOf("no their_* data columns") >= 0, "refuses missing their_* data columns");
		}
	}

	static function testClassifyResetDataRemote():Void {
		assertEq(DoltRemoteRules.GIT_DOLT_DATA_REF, "refs/dolt/data", "pinned Dolt data ref");
		assertEq(DoltRemoteRules.GIT_DOLT_INFO_REF, "refs/heads/__dolt_remote_info__", "pinned Dolt info ref");

		final probe = (path:String) -> switch path {
			case "/bare": DirBareGitRepo;
			case "/store": DirDoltFileStore;
			case "/empty": DirEmpty;
			case "/missing": DirNotExist;
			case "/strange": DirUnrecognized;
			case "/unreadable": DirReadError("permission denied");
			case _: DirNotExist;
		};

		function kindOf(url:String):String {
			return switch DoltRemoteRules.classifyResetDataRemotePure(url, probe) {
				case ResetDataClassified(ResetDataGitBacked, _): "git";
				case ResetDataClassified(ResetDataFileStore, _): "file-store";
				case ResetDataClassified(ResetDataFileAbsent, _): "file-absent";
				case ResetDataClassified(ResetDataUnsupported, _): "unsupported";
				case ResetDataClassifyError(msg): 'err:${msg}';
			};
		}

		assertEq(kindOf("git+https://github.com/org/repo.git"), "git", "git+https");
		assertEq(kindOf("git+ssh://git@github.com/org/repo.git"), "git", "git+ssh");
		assertEq(kindOf("git@github.com:org/repo.git"), "git", "scp-style");
		assertEq(kindOf("git+file:///bare"), "git", "git+file");
		assertEq(kindOf("git://example.invalid/repo.git"), "git", "plain git://");
		assertEq(kindOf("file:///bare"), "git", "file:// to bare git repo");
		assertEq(kindOf("/bare"), "git", "bare path to bare git repo");
		assertEq(kindOf("file:///store"), "file-store", "file:// to dolt file store");
		assertEq(kindOf("/store"), "file-store", "bare path to dolt file store");
		assertEq(kindOf("file:///missing"), "file-absent", "file:// to missing dir");
		assertEq(kindOf("file:///empty"), "file-absent", "file:// to empty dir");
		assertTrue(StringTools.startsWith(kindOf("file:///strange"), "err:") && kindOf("file:///strange").indexOf("no manifest") >= 0,
			"unrecognized non-empty dir refused");
		assertTrue(StringTools.startsWith(kindOf("file:///unreadable"), "err:")
			&& kindOf("file:///unreadable").indexOf("inspecting remote target") >= 0,
			"unreadable dir error");
		assertEq(kindOf("aws://[table:bucket]/db"), "unsupported", "aws unsupported");
		assertEq(kindOf("gs://bucket/db"), "unsupported", "gs unsupported");
		assertEq(kindOf("dolthub://org/db"), "unsupported", "dolthub unsupported");
		assertEq(kindOf("https://doltremoteapi.dolthub.com/org/db"), "unsupported", "https hosted unsupported");

		// resetDataGitUrl conversions.
		assertEq(DoltRemoteRules.resetDataGitUrl("git+https://github.com/org/repo.git"), "https://github.com/org/repo.git", "strip git+https");
		assertEq(DoltRemoteRules.resetDataGitUrl("git+ssh://git@github.com/org/repo.git"), "ssh://git@github.com/org/repo.git", "strip git+ssh");
		assertEq(DoltRemoteRules.resetDataGitUrl("git+file:///tmp/remote.git"), "file:///tmp/remote.git", "strip git+file");
		assertEq(DoltRemoteRules.resetDataGitUrl("git@github.com:org/repo.git"), "git@github.com:org/repo.git", "preserve scp url");
		assertEq(DoltRemoteRules.resetDataGitUrl("file:///tmp/remote.git"), "file:///tmp/remote.git", "preserve file://");
		assertEq(DoltRemoteRules.resetDataGitUrl("/tmp/remote.git"), "file:///tmp/remote.git", "add file:// to bare path");

		// parseLsRemoteRefsOutput (strict exact match against GIT_DOLT_DATA_REF / GIT_DOLT_INFO_REF only).
		final parsedRefs = DoltRemoteRules.parseLsRemoteRefsOutput("aaaa1111\trefs/dolt/data\nbbbb2222\trefs/heads/__dolt_remote_info__\n");
		assertEq(parsedRefs.join(","), "refs/dolt/data,refs/heads/__dolt_remote_info__", "parse both git dolt refs");
		assertEq(DoltRemoteRules.parseLsRemoteRefsOutput("").length, 0, "parse empty ls-remote");

		final noisyOutput = "aaaa1111\trefs/heads/refs/dolt/data\n" + "bbbb2222\trefs/heads/main\n" + "cccc3333\t--delete\n" + "dddd4444\trefs/dolt/data\n"
			+ "eeee5555\trefs/dolt/data\n" + "ffff6666\trefs/tags/refs/heads/__dolt_remote_info__\n";
		final filteredRefs = DoltRemoteRules.parseLsRemoteRefsOutput(noisyOutput);
		assertEq(filteredRefs.join(","), "refs/dolt/data", "strictly filters suffix-matched, branch, flag, and duplicate refs");
	}

	static function testAllFiveHelpPages():Void {
		final gflags = "Global Flags:\n      --json   Output in JSON format\n";

		final groupH = ConflictsView.conflictsGroupHelp(gflags);
		assertTrue(groupH.indexOf("Inspect and resolve the merge conflicts sitting in the working set.") == 0, "conflicts group intro");
		assertTrue(groupH.indexOf("Usage:\n  bd conflicts [command]") >= 0, "conflicts group usage");
		assertTrue(groupH.indexOf("  list        List tables and issues with live merge conflicts") >= 0, "conflicts group list padding");
		assertTrue(groupH.indexOf("  resolve     Resolve merge conflicts with --ours or --theirs") >= 0, "conflicts group resolve padding");
		assertTrue(groupH.indexOf("  show        Show conflicted rows field by field (base/ours/theirs)") >= 0, "conflicts group show padding");
		assertTrue(groupH.indexOf('Use "bd conflicts [command] --help" for more information about a command.\n') >= 0, "conflicts group footer");

		final listH = ConflictsView.conflictsListHelp(gflags);
		assertTrue(listH.indexOf("List tables and issues with live merge conflicts") == 0, "conflicts list intro");
		assertTrue(listH.indexOf("Usage:\n  bd conflicts list [flags]") >= 0, "conflicts list usage");
		assertTrue(listH.indexOf("  -h, --help   help for list") >= 0, "conflicts list help flag");

		final showH = ConflictsView.conflictsShowHelp(gflags);
		assertTrue(showH.indexOf("Show each conflicted row with its fields side by side.") == 0, "conflicts show intro");
		assertTrue(showH.indexOf("Usage:\n  bd conflicts show [<issue-id>] [flags]") >= 0, "conflicts show usage");
		assertTrue(showH.indexOf("      --all-fields     Show every column, not just the fields that diverged") >= 0, "conflicts show --all-fields align");
		assertTrue(showH.indexOf("  -h, --help           help for show") >= 0, "conflicts show -h align");
		assertTrue(showH.indexOf("      --table string   Restrict to one conflicted table (default: all)") >= 0, "conflicts show --table align");

		final resolveH = ConflictsView.conflictsResolveHelp(gflags);
		assertTrue(resolveH.indexOf("Resolve live merge conflicts, then conclude the merge with a commit.") == 0, "conflicts resolve intro");
		assertTrue(resolveH.indexOf("Usage:\n  bd conflicts resolve [<issue-id>...] [flags]") >= 0, "conflicts resolve usage");
		assertTrue(resolveH.indexOf("      --all               Resolve whole tables instead of named issues") >= 0, "conflicts resolve --all align");
		assertTrue(resolveH.indexOf("      --conclude          Commit a merge whose conflicts are already resolved") >= 0,
			"conflicts resolve --conclude align");
		assertTrue(resolveH.indexOf("  -h, --help              help for resolve") >= 0, "conflicts resolve -h align");
		assertTrue(resolveH.indexOf("      --no-commit         Resolve without committing the merge") >= 0, "conflicts resolve --no-commit align");
		assertTrue(resolveH.indexOf("      --ours              Keep our side") >= 0, "conflicts resolve --ours align");
		assertTrue(resolveH.indexOf("      --strategy string   Resolution strategy: ours|theirs") >= 0, "conflicts resolve --strategy align");
		assertTrue(resolveH.indexOf("      --table string      Table to resolve (default: issues)") >= 0, "conflicts resolve --table align");
		assertTrue(resolveH.indexOf("      --theirs            Take their side") >= 0, "conflicts resolve --theirs align");

		final resetH = DoltView.doltRemoteResetDataHelp(gflags);
		assertTrue(resetH.indexOf("Replace a Dolt remote's stored data with a fresh copy of local HEAD.") == 0, "reset-data intro");
		assertTrue(resetH.indexOf("Usage:\n  bd dolt remote reset-data <name> [flags]") >= 0, "reset-data usage");
		assertTrue(resetH.indexOf("  -h, --help   help for reset-data") >= 0, "reset-data -h align");
		assertTrue(resetH.indexOf("  -y, --yes    Skip the confirmation prompt (required in non-interactive use)") >= 0, "reset-data -y align");
	}

	static function testConflictsJsonAndHumanViews():Void {
		final emptyBlockers = ConflictResolutionRules.emptyMergeBlockers();

		// conflicts list JSON (clean, legacy).
		final listCleanLegacy = ConflictsView.renderConflictsListJson(0, [], emptyBlockers, null, false);
		assertEq(listCleanLegacy, '{\n  "blockers": {\n    "merging": false\n  },\n  "conflicts": 0,\n  "schema_version": 1,\n  "tables": []\n}\n',
			"conflicts list clean legacy json");

		// conflicts list JSON (populated + blockers + error, legacy vs enveloped).
		final tables:Array<ConflictTableEntry> = [
			{table: "config", count: 1, keys: []},
			{table: "issues", count: 2, keys: ["bd-1", "bd-2"]}
		];
		final blockedBoth:SyncMergeBlockers = {
			merging: true,
			schemaConflictTables: ["issues"],
			constraintViolations: [{table: "comments", count: 3}]
		};
		final listPopLegacy = ConflictsView.renderConflictsListJson(3, tables, blockedBoth, "read failed", false);
		assertTrue(listPopLegacy.indexOf('"blockers_error": "read failed"') >= 0, "list json includes blockers_error when present");
		assertTrue(listPopLegacy.indexOf('"count": 2,\n      "keys": [\n        "bd-1",\n        "bd-2"\n      ],\n      "table": "issues"') >= 0,
			"list json legacy alphabetical tableOut fields");
		assertTrue(listPopLegacy.indexOf('"count": 1,\n      "table": "config"') >= 0, "list json omits empty keys");

		final listPopEnv = ConflictsView.renderConflictsListJson(3, tables, blockedBoth, null, true);
		assertTrue(listPopEnv.indexOf('"blockers_error"') < 0, "list json omits blockers_error when null");
		assertTrue(listPopEnv.indexOf('"schema_version"') < 0, "enveloped inner payload omits schema_version");
		assertTrue(listPopEnv.indexOf('"table": "issues",\n      "count": 2,\n      "keys": [') >= 0, "enveloped tableOut uses struct field order");

		// conflicts list human.
		assertEq(ConflictsView.renderConflictsListHuman(0, [], emptyBlockers, s -> s), "No merge conflicts.\n", "list human clean");
		assertEq(ConflictsView.renderConflictsListHuman(0, [], {merging: true, schemaConflictTables: [], constraintViolations: []}, s -> s),
			"No merge conflicts; a merge is open and resolved.\nConclude it with: bd conflicts resolve --conclude\n", "list human open resolved");
		final listHumanBlocked = ConflictsView.renderConflictsListHuman(0, [], schemaBlockers(["issues"]), s -> s);
		assertTrue(StringTools.startsWith(listHumanBlocked, "No conflicted rows.\n"), "list human blocked header");
		assertTrue(listHumanBlocked.indexOf("dolt merge --abort") >= 0 && listHumanBlocked.indexOf("dolt conflicts resolve") < 0,
			"schema conflict remedy never points to dolt conflicts resolve");

		// Merge blockers remedies.
		assertEq(ConflictsView.renderMergeBlockers({merging: true, schemaConflictTables: [], constraintViolations: []}, s -> s), "",
			"unblocked prints nothing");
		final violRemedy = ConflictsView.renderMergeBlockers(violationBlockers("comments", 3), s -> s);
		assertTrue(violRemedy.indexOf("constraint violations: comments (3)") >= 0
			&& violRemedy.indexOf("bd conflicts resolve --conclude") >= 0
			&& violRemedy.indexOf("Schema conflicts:") < 0,
			"violation-only remedy");
		final bothRemedy = ConflictsView.renderMergeBlockers(blockedBoth, s -> s);
		assertTrue(bothRemedy.indexOf("Schema conflicts:") >= 0
			&& bothRemedy.indexOf("Constraint violations:") >= 0
			&& bothRemedy.indexOf("bd conflicts resolve --conclude") < 0,
			"both-class remedy omits --conclude");

		// conflicts show JSON (empty allFields=false -> [] vs allFields=true -> null).
		assertEq(ConflictsView.renderConflictsShowJson([], false, false), '{\n  "conflicts": 0,\n  "rows": [],\n  "schema_version": 1\n}\n',
			"show empty default json has []");
		assertEq(ConflictsView.renderConflictsShowJson([], true, false), '{\n  "conflicts": 0,\n  "rows": null,\n  "schema_version": 1\n}\n',
			"show empty --all-fields json has null");

		final sampleRow:ParsedConflictRow = {
			table: "issues",
			key: "bd-1",
			ourDiffType: "modified",
			theirDiffType: "modified",
			baseExists: true,
			ourExists: true,
			theirExists: true,
			fields: [
				{
					name: "id",
					base: "bd-1",
					ours: "bd-1",
					theirs: "bd-1"
				},
				{
					name: "status",
					base: "open",
					ours: "in_progress",
					theirs: "closed"
				}
			]
		};
		final showPopLegacy = ConflictsView.renderConflictsShowJson([sampleRow], false, false);
		assertTrue(showPopLegacy.indexOf('"base_exists": true') >= 0
			&& showPopLegacy.indexOf('"name": "status"') >= 0
			&& showPopLegacy.indexOf('"name": "id"') < 0,
			"show default filters agreeing fields");
		final showPopEnv = ConflictsView.renderConflictsShowJson([sampleRow], true, true);
		assertTrue(showPopEnv.indexOf('"table": "issues",\n      "key": "bd-1"') >= 0 && showPopEnv.indexOf('"name": "id"') >= 0,
			"show --all-fields enveloped uses struct order and keeps agreeing fields");

		// conflicts show human.
		assertEq(ConflictsView.renderConflictsShowHuman([], "", false, s -> s), "No merge conflicts.\n", "show human empty");
		assertEq(ConflictsView.renderConflictsShowHuman([], "bd-9", false, s -> s), "No live merge conflict for bd-9.\n", "show human empty with key");
		final showHuman = ConflictsView.renderConflictsShowHuman([sampleRow], "", false, s -> s);
		assertTrue(showHuman.indexOf("\nissues bd-1  [both sides modified]\n") == 0
			&& showHuman.indexOf("  status\n    base:   open\n    ours:   in_progress\n    theirs: closed\n") >= 0,
			"show human layout");

		// conflicts resolve JSON (blockers_error always present even as "").
		final resJson = ConflictsView.renderConflictsResolveJson(1, "ours", 0, true, emptyBlockers, null, false);
		assertEq(resJson,
			'{\n  "blockers": {\n    "merging": false\n  },\n  "blockers_error": "",\n  "committed": true,\n  "remaining": 0,\n  "resolved": 1,\n  "schema_version": 1,\n  "strategy": "ours"\n}\n',
			"resolve legacy json");

		// conflicts resolve human all 5 branches.
		assertTrue(ConflictsView.renderConflictsResolveHuman(1, "ours", 2, false, emptyBlockers, s -> s)
			.indexOf("2 conflict(s) remain; the merge is not committed yet.") >= 0,
			"resolve human remaining");
		assertTrue(ConflictsView.renderConflictsResolveHuman(1, "ours", 0, true, emptyBlockers, s -> s)
			.indexOf("Merge committed. Push when ready: bd sync") >= 0,
			"resolve human committed");
		assertTrue(ConflictsView.renderConflictsResolveHuman(1, "ours", 0, false, schemaBlockers(["issues"]), s -> s)
			.indexOf("the merge cannot be committed yet:") >= 0,
			"resolve human blocked");
		assertTrue(ConflictsView.renderConflictsResolveHuman(0, "ours", 0, false, emptyBlockers, s -> s)
			.indexOf("Nothing was conflicted; no commit made.") >= 0,
			"resolve human zero resolved");
		assertTrue(ConflictsView.renderConflictsResolveHuman(1, "theirs", 0, false, emptyBlockers, s -> s)
			.indexOf("commit withheld. Conclude the merge with: bd conflicts resolve --conclude") >= 0,
			"resolve human --no-commit");

		// conclude JSON.
		final concJson = ConflictsView.renderConcludeJson(true, emptyBlockers, false);
		assertEq(concJson,
			'{\n  "blockers": {\n    "merging": false\n  },\n  "committed": true,\n  "merging": false,\n  "remaining": 0,\n  "schema_version": 1\n}\n',
			"conclude legacy json");
	}

	static function testResetDataJsonAndHumanViews():Void {
		final fileJson = DoltView.renderDoltRemoteResetDataJson("origin", "file:///tmp/r", [], true);
		assertEq(fileJson,
			'{\n  "cleared_store": true,\n  "deleted_refs": null,\n  "pushed": true,\n  "remote": "origin",\n  "schema_version": 1,\n  "url": "file:///tmp/r"\n}\n',
			"reset-data file store json");

		final gitJson = DoltView.renderDoltRemoteResetDataJson("origin", "git+file:///tmp/r.git", ["refs/dolt/data", "refs/heads/__dolt_remote_info__"], false);
		assertTrue(gitJson.indexOf('"cleared_store": false') >= 0
			&& gitJson.indexOf('"deleted_refs": [\n    "refs/dolt/data",\n    "refs/heads/__dolt_remote_info__"\n  ]') >= 0,
			"reset-data git refs json");

		final hintLegacy = DoltView.renderStderrErrorWithHintJson("cannot clear <x>", "use <fresh-url> & retry", false);
		assertEq(hintLegacy,
			'{\n  "error": "cannot clear \\u003cx\\u003e",\n  "hint": "use \\u003cfresh-url\\u003e \\u0026 retry",\n  "schema_version": 1\n}\n',
			"stderr error with hint legacy json escapes html");
		final hintEnv = DoltView.renderStderrErrorWithHintJson("bad", "fix", true);
		assertEq(hintEnv, '{\n  "data": {\n    "error": "bad",\n    "hint": "fix"\n  },\n  "schema_version": 1\n}\n', "stderr error with hint enveloped json");

		assertTrue(DoltView.renderRemoteResetDataLocalOnlyError().indexOf("dolt.local-only=true") >= 0, "local-only error text");
		assertTrue(DoltView.renderRemoteResetDataConfirmPrompt("origin", "file:///r").indexOf("Proceed? (y/N): ") >= 0, "confirm prompt text");
		assertEq(DoltView.renderRemoteResetDataCompleteHuman("origin"),
			'✓ Remote "origin" data plane reset; store rebuilt from HEAD.\n  Other clones of this database must re-clone from the remote.\n',
			"complete human text");
	}

	static function testStoreAccessAndCommandRegistry():Void {
		// Unavailable default returns NO_CGO_EMBEDDED_ERROR.
		switch DoltRemoteStoreAccess.listConflictTableKeys("/tmp", "beads") {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable listConflictTableKeys");
			case Success(_):
				throw "expected Failure";
		}
		switch DoltRemoteStoreAccess.hasCommittablePending("/tmp", "beads") {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable hasCommittablePending");
			case Success(_):
				throw "expected Failure";
		}
		switch DoltRemoteStoreAccess.resolveConflictRows("/tmp", "beads", "issues", ["bd-1"], "ours", false) {
			case RowResolveFailed(0, msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable resolveConflictRows");
			case _:
				throw "expected RowResolveFailed";
		}

		// Stub installation routes all new methods cleanly.
		final stub = new StubConflictsRemoteStore();
		stub.tableKeys = [{table: "issues", count: 1, keys: ["bd-1"]}];
		stub.pendingDirty = true;
		DoltRemoteStoreAccess.install(stub);

		switch DoltRemoteStoreAccess.listConflictTableKeys("/tmp", "beads") {
			case Success(list):
				assertEq(list.length, 1, "stub listConflictTableKeys");
			case Failure(e):
				throw e;
		}
		switch DoltRemoteStoreAccess.hasCommittablePending("/tmp", "beads") {
			case Success(v):
				assertTrue(v, "stub hasCommittablePending");
			case Failure(e):
				throw e;
		}
		switch DoltRemoteStoreAccess.resolveConflictsTable("/tmp", "beads", "issues", "theirs", false) {
			case Success(_):
				assertEq(stub.resolvedTables[0], "issues:theirs", "stub resolveConflictsTable");
			case Failure(e):
				throw e;
		}
		switch DoltRemoteStoreAccess.commitMergeResolution("/tmp", "beads", "Conclude", "", false) {
			case Success(_):
				assertEq(stub.committedMessages[0], "Conclude", "stub commitMergeResolution");
			case Failure(e):
				throw e;
		}

		// CommandRegistry ownership & byte-order invariants.
		for (path in [
			"conflicts",
			"conflicts list",
			"conflicts resolve",
			"conflicts show",
			"dolt remote reset-data"
		]) {
			assertTrue(OWNED_COMMANDS.indexOf(path) >= 0, 'OWNED_COMMANDS includes $path');
		}
		for (i in 1...OWNED_COMMANDS.length) {
			assertTrue(OWNED_COMMANDS[i - 1] < OWNED_COMMANDS[i], 'OWNED_COMMANDS byte order at index $i');
		}
		assertTrue(acceptsCommandName("conflicts"), "acceptsCommandName(conflicts)");

		// Verify enum constructors exist.
		final cmds:Array<Command> = [Conflicts, ConflictsList, ConflictsShow, ConflictsResolve, DoltRemoteResetData];
		assertEq(cmds.length, 5, "all 5 Command constructors present");
	}
}
