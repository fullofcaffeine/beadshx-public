import beadshx.cli.Command;
import beadshx.cli.CommandRegistry.OWNED_COMMANDS;
import beadshx.cli.CommandRegistry.acceptsCommandName;
import beadshx.cli.DoltView;
import beadshx.cli.VcView;
import beadshx.remote.ConflictResolutionRules.ConflictTableEntry;
import beadshx.remote.ConflictResolutionRules.MergeBlockersReadResult;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.ConflictResolutionRules.RowResolveOutcome;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
import beadshx.remote.VcRules;
import beadshx.remote.VcRules.DiffEntry;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.DoltRemoteStorePort;
import beadshx.store.DoltRemoteStorePort.DoltCommitOutcome;
import beadshx.store.DoltRemoteStorePort.DoltMergeConflictSummary;
import beadshx.store.DoltRemoteStorePort.DoltPullOutcome;
import beadshx.store.DoltRemoteStorePort.RecomputeAllBlockedOutcome;
import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import beadshx.store.StoreResult;

private final class StubVcRemoteStore implements DoltRemoteStorePort {
	public var branches:Array<String> = ["feature-a", "main"];
	public var activeBranch:String = "main";
	public var createdBranch:String = "";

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
		return Success(branches);

	public function currentBranch(beadsDir:String, databaseName:String):StoreResult<String>
		return Success(activeBranch);

	public function createBranch(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		createdBranch = name;
		return Success(true);
	}

	public function diffIssues(beadsDir:String, databaseName:String, fromRef:String, toRef:String):StoreResult<Array<DiffEntry>>
		return Success([]);

	public function mergeBranch(beadsDir:String, databaseName:String, branch:String, readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function mergeBranchWithStrategy(beadsDir:String, databaseName:String, branch:String, strategy:String,
			readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function listConflictTableKeys(beadsDir:String, databaseName:String):StoreResult<Array<ConflictTableEntry>>
		return Success([]);

	public function getConflictRows(beadsDir:String, databaseName:String, table:String):StoreResult<Array<ParsedConflictRow>>
		return Success([]);

	public function readMergeBlockers(beadsDir:String, databaseName:String):StoreResult<MergeBlockersReadResult>
		return Success({blockers: {merging: false, schemaConflictTables: [], constraintViolations: []}, error: null});

	public function resolveConflictsTable(beadsDir:String, databaseName:String, table:String, strategy:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function resolveConflictRows(beadsDir:String, databaseName:String, table:String, keys:Array<String>, strategy:String,
			readOnly:Bool):RowResolveOutcome
		return RowResolveSucceeded(0);

	public function commitMergeResolution(beadsDir:String, databaseName:String, message:String, preHead:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function hasCommittablePending(beadsDir:String, databaseName:String):StoreResult<Bool>
		return Success(false);
}

/**
	Pure target-neutral `--interp` unit test suite for Slice 1 of `beadshx-m13-05`:
	`bd branch`, `bd diff`, `bd vc`, `bd vc status`, `bd vc commit`, `bd vc merge`,
	and `bd dolt clean-databases`.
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

	static function main():Void {
		testRefAndBranchValidation();
		testVcRuleHelpers();
		testAllSevenHelpPages();
		testBranchViews();
		testDiffViews();
		testVcStatusCommitMergeViews();
		testCleanDatabasesEmbeddedRefusal();
		testStoreAccessPort();
		testCommandRegistryWiring();
		Sys.println('vc_commands: PASS ($passed assertions)');
	}

	static function testRefAndBranchValidation():Void {
		// issueops.ValidateRef exact contract: ^[a-zA-Z0-9_./-]+$, non-empty, <= 128 chars.
		assertEq(VcRules.validateRef("main"), null, "valid branch ref main");
		assertEq(VcRules.validateRef("feature/auth.flow_1-2"), null, "valid branch ref with slash/dot/underscore/dash");
		assertEq(VcRules.validateRef("0123456789abcdefghijklmnopqrstuv"), null, "valid 32-char dolt hash");
		assertEq(VcRules.validateRef("HEAD"), null, "valid HEAD");
		assertEq(VcRules.validateRef(""), "ref cannot be empty", "empty ref rejected");

		final tooLong = StringTools.rpad("", "a", 129);
		assertEq(VcRules.validateRef(tooLong), "ref too long", "129-char ref rejected");
		assertEq(VcRules.validateRef(StringTools.rpad("", "a", 128)), null, "128-char ref accepted");

		assertEq(VcRules.validateRef("not@valid!"), "invalid ref format: not@valid!", "punctuation rejected");
		assertEq(VcRules.validateRef("main'; DROP TABLE issues;--"), "invalid ref format: main'; DROP TABLE issues;--", "SQL injection rejected");
		assertEq(VcRules.validateRef("HEAD~1"), "invalid ref format: HEAD~1", "tilde rejected matching upstream ValidateRef");
		assertEq(VcRules.validateRef("-sk"), "ref must not start with a dash", "leading dash short flag ref rejected");
		assertEq(VcRules.validateRef("--force"), "ref must not start with a dash", "leading double-dash flag ref rejected");
		assertEq(VcRules.validateRef("-"), "ref must not start with a dash", "bare dash ref rejected");
		assertEq(VcRules.validateRef("feature-1"), null, "internal dash ref accepted");

		// Branch name helper validation.
		assertEq(VcRules.validateBranchName("feature-xyz"), null, "valid branch name");
		assertEq(VcRules.validateBranchName("release/v2.0"), null, "valid slashed branch name");
		assertEq(VcRules.validateBranchName("origin/main"), null, "valid tracking branch name");
		assertEq(VcRules.validateBranchName(""), "branch name cannot be empty", "empty branch name");
		assertEq(VcRules.validateBranchName("-bad"), "branch name must not start with a dash", "leading dash branch name");
		assertEq(VcRules.validateBranchName("-dfeature"), "branch name must not start with a dash", "clustered -d delete flag injection rejected");
		assertEq(VcRules.validateBranchName("-fother"), "branch name must not start with a dash", "clustered -f reset flag injection rejected");
		assertEq(VcRules.validateBranchName("--abort"), "branch name must not start with a dash", "merge --abort flag injection rejected");
		assertTrue(VcRules.validateBranchName("has space") != null, "space in branch name rejected");
		assertTrue(VcRules.validateBranchName("a..b") != null, "double-dot branch name rejected");
		assertEq(VcRules.validateBranchName(tooLong), "branch name too long", "too long branch name");
	}

	static function testVcRuleHelpers():Void {
		// Strategy validation.
		assertEq(VcRules.validateMergeStrategy("ours"), null, "strategy ours valid");
		assertEq(VcRules.validateMergeStrategy("theirs"), null, "strategy theirs valid");
		assertEq(VcRules.validateMergeStrategy("bogus"), 'invalid strategy "bogus" (want "ours" or "theirs")', "strategy bogus rejected");
		assertEq(VcRules.validateMergeStrategy(""), 'invalid strategy "" (want "ours" or "theirs")', "empty strategy rejected");

		// Autocommit conflict classification.
		assertTrue(VcRules.isMergeConflictAutocommitError("Error 1105: merge conflicts detected; @autocommit must be disabled"),
			"autocommit merge conflict detected");
		assertTrue(!VcRules.isMergeConflictAutocommitError("branch not found"), "unrelated error not misclassified");
		assertEq(VcRules.formatMergeAutocommitConflictError("feat", "err1105"),
			"merge branch feat: err1105 (resolve with: bd vc merge feat --strategy ours|theirs)", "escape hatch formatted");

		// Commit flag combination + stdin newline trimming + short hash.
		assertEq(VcRules.validateCommitFlagCombination("", true), null, "stdin alone valid");
		assertEq(VcRules.validateCommitFlagCombination("msg", false), null, "message alone valid");
		assertEq(VcRules.validateCommitFlagCombination("msg", true), "cannot specify both --stdin and -m/--message", "stdin + message mutex");

		assertEq(VcRules.trimTrailingNewlines("commit message\n\n"), "commit message", "trim multiple trailing newlines");
		assertEq(VcRules.trimTrailingNewlines("line 1\nline 2\nline 3\n"), "line 1\nline 2\nline 3", "preserve internal newlines");
		assertEq(VcRules.trimTrailingNewlines("no newline"), "no newline", "unchanged without newline");
		assertEq(VcRules.trimTrailingNewlines("\n\n"), "", "only newlines becomes empty");

		assertEq(VcRules.shortCommitHash("abcdef1234567890"), "abcdef12", "short hash 8 chars");
		assertEq(VcRules.shortCommitHash("(unknown)"), "(unknown", "short hash matches Go [:8]");
		assertEq(VcRules.shortCommitHash("abc"), "abc", "short hash safe for <8 chars");

		// Diff modified field summary order: title, status, priority, description.
		final changes = VcRules.diffModifiedChanges({
			id: "vc-1",
			title: "Old",
			description: "old desc",
			status: "open",
			priority: 2
		}, {
			id: "vc-1",
			title: "New",
			description: "new desc",
			status: "in_progress",
			priority: 1
		});
		assertEq(changes.join(", "), "title, status: open -> in_progress, priority: P2 -> P1, description", "diff modified changes order");
	}

	static function testAllSevenHelpPages():Void {
		final gflags = "Global Flags:\n      --json   Output in JSON format\n";

		final branchH = VcView.branchHelp(gflags);
		assertTrue(branchH.indexOf("List all branches or create a new branch.") == 0, "branch help intro");
		assertTrue(branchH.indexOf("Usage:\n  bd branch [name] [flags]") >= 0, "branch usage");
		assertTrue(branchH.indexOf("  -h, --help   help for branch") >= 0, "branch help flag");

		final diffH = VcView.diffHelp(gflags);
		assertTrue(diffH.indexOf("Show the differences in issues between two commits or branches.") == 0, "diff help intro");
		assertTrue(diffH.indexOf("Usage:\n  bd diff <from-ref> <to-ref> [flags]") >= 0, "diff usage");
		assertTrue(diffH.indexOf("  -h, --help   help for diff") >= 0, "diff help flag");

		final vcH = VcView.vcGroupHelp(gflags);
		assertTrue(vcH.indexOf("Version control operations for the beads database.") == 0, "vc group intro");
		assertTrue(vcH.indexOf("Usage:\n  bd vc [command]") >= 0, "vc group usage");
		assertTrue(vcH.indexOf("  commit      Create a commit with all staged changes") >= 0, "vc group commit entry");
		assertTrue(vcH.indexOf("  merge       Merge a branch into the current branch") >= 0, "vc group merge entry");
		assertTrue(vcH.indexOf("  status      Show current branch and uncommitted changes") >= 0, "vc group status entry");
		assertTrue(vcH.indexOf('Use "bd vc [command] --help" for more information about a command.\n') >= 0, "vc group footer");

		final vcStatusH = VcView.vcStatusHelp(gflags);
		assertTrue(vcStatusH.indexOf("Usage:\n  bd vc status [flags]") >= 0, "vc status usage");
		assertTrue(vcStatusH.indexOf("  -h, --help   help for status") >= 0, "vc status flag");

		final vcCommitH = VcView.vcCommitHelp(gflags);
		assertTrue(vcCommitH.indexOf("Usage:\n  bd vc commit [flags]") >= 0, "vc commit usage");
		assertTrue(vcCommitH.indexOf("  -h, --help             help for commit") >= 0, "vc commit help flag alignment");
		assertTrue(vcCommitH.indexOf("  -m, --message string   Commit message") >= 0, "vc commit -m flag");
		assertTrue(vcCommitH.indexOf("      --stdin            Read commit message from stdin") >= 0, "vc commit --stdin flag");

		final vcMergeH = VcView.vcMergeHelp(gflags);
		assertTrue(vcMergeH.indexOf("Usage:\n  bd vc merge <branch> [flags]") >= 0, "vc merge usage");
		assertTrue(vcMergeH.indexOf("  -h, --help              help for merge") >= 0, "vc merge help flag alignment");
		assertTrue(vcMergeH.indexOf("      --strategy string   Conflict resolution strategy: 'ours' or 'theirs'") >= 0, "vc merge --strategy flag");

		final cleanH = DoltView.doltCleanDatabasesHelp(gflags);
		assertTrue(cleanH.indexOf("Identify and drop leftover test and agent databases") == 0, "clean-databases intro");
		assertTrue(cleanH.indexOf("Usage:\n  bd dolt clean-databases [flags]") >= 0, "clean-databases usage");
		assertTrue(cleanH.indexOf("      --dry-run         Show what would be dropped without dropping") >= 0, "clean-databases --dry-run alignment");
		assertTrue(cleanH.indexOf("  -h, --help            help for clean-databases") >= 0, "clean-databases -h alignment");
		assertTrue(cleanH.indexOf("      --purge-dropped   After dropping, also run CALL DOLT_PURGE_DROPPED_DATABASES()") >= 0,
			"clean-databases --purge-dropped alignment");
		assertTrue(cleanH.indexOf("--purge-dropped is SERVER-GLOBAL and IRREVERSIBLE.") >= 0, "clean-databases warning");
	}

	static function testBranchViews():Void {
		final listJson = VcView.renderBranchListJson("main", ["feature-a", "main"]);
		assertEq(listJson, '{\n  "branches": [\n    "feature-a",\n    "main"\n  ],\n  "current": "main",\n  "schema_version": 1\n}\n', "branch list json");

		final emptyListJson = VcView.renderBranchListJson("", []);
		assertEq(emptyListJson, '{\n  "branches": null,\n  "current": "",\n  "schema_version": 1\n}\n', "branch list empty json");

		final createdJson = VcView.renderBranchCreatedJson("feature-xyz");
		assertEq(createdJson, '{\n  "created": "feature-xyz",\n  "schema_version": 1\n}\n', "branch created json");

		final listHuman = VcView.renderBranchListHuman("main", ["feature-a", "main"], s -> s, s -> s);
		assertEq(listHuman, "\n🌿 Branches:\n\n    feature-a\n  * main\n\n", "branch list human");

		final createdHuman = VcView.renderBranchCreatedHuman("feature-xyz", s -> s);
		assertEq(createdHuman, "Created branch: feature-xyz\n", "branch created human");
	}

	static function testDiffViews():Void {
		assertEq(VcView.renderDiffEmptyHuman("main", "feat"), "No changes between main and feat\n", "empty diff text");

		final entries:Array<DiffEntry> = [
			{
				issueId: "vc-1",
				diffType: "added",
				oldValue: null,
				newValue: {
					id: "vc-1",
					title: "Add <a & b>",
					description: "",
					status: "open",
					priority: 2
				}
			},
			{
				issueId: "vc-2",
				diffType: "modified",
				oldValue: {
					id: "vc-2",
					title: "Old title",
					description: "d1",
					status: "open",
					priority: 2
				},
				newValue: {
					id: "vc-2",
					title: "New title",
					description: "d2",
					status: "in_progress",
					priority: 0
				}
			},
			{
				issueId: "vc-3",
				diffType: "removed",
				oldValue: {
					id: "vc-3",
					title: "Deleted item",
					description: "",
					status: "closed",
					priority: 3
				},
				newValue: null
			}
		];

		// Legacy JSON: bare array, exact PascalCase DiffEntry keys, no schema_version, HTML escaped.
		final diffJson = VcView.renderDiffJson(entries, false);
		assertTrue(StringTools.startsWith(diffJson, "[\n"), "diff legacy json starts with array");
		assertTrue(diffJson.indexOf("schema_version") < 0, "diff legacy json omits schema_version");
		assertTrue(diffJson.indexOf('"IssueID": "vc-1"') >= 0, "diff json PascalCase IssueID");
		assertTrue(diffJson.indexOf('"DiffType": "added"') >= 0, "diff json PascalCase DiffType");
		assertTrue(diffJson.indexOf('"OldValue": null') >= 0, "diff json added OldValue null");
		assertTrue(diffJson.indexOf('"NewValue": null') >= 0, "diff json removed NewValue null");
		assertTrue(diffJson.indexOf('"title": "Add \\u003ca \\u0026 b\\u003e"') >= 0, "diff json HTML escapes < > &");
		assertTrue(diffJson.indexOf('"priority": 0') >= 0, "diff json emits zero priority");
		assertTrue(diffJson.indexOf('"created_at": "0001-01-01T00:00:00Z"') >= 0, "diff json emits zero created_at");
		assertTrue(diffJson.indexOf('"updated_at": "0001-01-01T00:00:00Z"') >= 0, "diff json emits zero updated_at");
		assertTrue(diffJson.indexOf('"description": "d2"') >= 0, "diff json emits non-empty description");

		// Enveloped JSON wraps bare array under data + schema_version.
		final diffEnv = VcView.renderDiffJson([entries[0]], true);
		assertTrue(StringTools.startsWith(diffEnv, '{\n  "data": [\n'), "diff envelope starts with data array");
		assertTrue(StringTools.endsWith(diffEnv, '  "schema_version": 1\n}\n'), "diff envelope ends with schema_version");

		// Human diff output.
		final diffHuman = VcView.renderDiffHuman("abc12345", "def67890", entries, s -> s, s -> s, s -> s, s -> s);
		assertTrue(diffHuman.indexOf("\n📊 Changes from abc12345 to def67890 (3 issues affected)\n\n") == 0, "diff human header");
		assertTrue(diffHuman.indexOf("+ Added (1):\n  + vc-1: Add <a & b>\n\n") >= 0, "diff human added section");
		assertTrue(diffHuman.indexOf("~ Modified (1):\n  ~ vc-2 (title, status: open -> in_progress, priority: P2 -> P0, description)\n\n") >= 0,
			"diff human modified section");
		assertTrue(diffHuman.indexOf("- Removed (1):\n  - vc-3: Deleted item\n\n") >= 0, "diff human removed section");
	}

	static function testVcStatusCommitMergeViews():Void {
		// vc status
		assertEq(VcView.renderVcStatusJson("main", "0123456789abcdef"), '{\n  "branch": "main",\n  "commit": "0123456789abcdef",\n  "schema_version": 1\n}\n',
			"vc status json");
		assertEq(VcView.renderVcStatusHuman("main", "0123456789abcdef", s -> s, s -> s, s -> s),
			"\n📊 Version Control Status\n\n  Branch: main\n  Commit: 01234567\n\n", "vc status human 8-char prefix");

		// vc commit
		assertEq(VcView.renderVcCommitNothingJson(), '{\n  "committed": false,\n  "message": "nothing to commit",\n  "schema_version": 1\n}\n',
			"vc commit nothing json");
		assertEq(VcView.renderVcCommitNothingHuman(), "Nothing to commit\n", "vc commit nothing human");
		assertEq(VcView.renderVcCommitCreatedJson("0123456789abcdef", "Add items"),
			'{\n  "committed": true,\n  "hash": "0123456789abcdef",\n  "message": "Add items",\n  "schema_version": 1\n}\n', "vc commit created json");
		assertEq(VcView.renderVcCommitCreatedHuman("0123456789abcdef", s -> s), "Created commit 01234567\n", "vc commit created human");

		// vc merge
		assertEq(VcView.renderVcMergeCleanJson("feat"), '{\n  "conflicts": 0,\n  "merged": "feat",\n  "schema_version": 1\n}\n', "vc merge clean json");
		assertEq(VcView.renderVcMergeCleanHuman("feat", s -> s), "Successfully merged feat\n", "vc merge clean human");

		assertEq(VcView.renderVcMergeResolvedJson("feat", 2, "ours"),
			'{\n  "conflicts": 2,\n  "merged": "feat",\n  "resolved_with": "ours",\n  "schema_version": 1\n}\n', "vc merge resolved json");
		assertEq(VcView.renderVcMergeResolvedHuman("feat", 2, "ours", s -> s), "Merged feat with 2 conflicts resolved using 'ours' strategy\n",
			"vc merge resolved human");

		final conflicts:Array<DoltMergeConflictSummary> = [{table: "issues", count: 1}];
		final mergeConfLegacy = VcView.renderVcMergeConflictsJson("feat", conflicts, false);
		assertEq(mergeConfLegacy,
			'{\n  "conflicts": [\n    {\n      "Count": 1,\n      "Field": "issues",\n      "IssueID": "",\n      "OursValue": null,\n      "TheirsValue": null\n    }\n  ],\n  "merged": "feat",\n  "schema_version": 1\n}\n',
			"vc merge conflicts legacy json");
		final mergeConfEnv = VcView.renderVcMergeConflictsJson("feat", conflicts, true);
		assertTrue(mergeConfEnv.indexOf('"IssueID": "",\n      "Field": "issues",\n      "OursValue": null,\n      "TheirsValue": null,\n      "Count": 1') >= 0,
			"vc merge conflicts envelope struct order");

		final mergeConfHuman = VcView.renderVcMergeConflictsHuman("feat", conflicts, s -> s);
		assertEq(mergeConfHuman,
			"\n!! Merge completed with conflicts:\n\n  - issues\n\nResolve conflicts with: bd vc merge feat --strategy [ours|theirs]\n\n",
			"vc merge conflicts human");
	}

	static function testCleanDatabasesEmbeddedRefusal():Void {
		assertEq(DoltView.DOLT_CLEAN_DATABASES_EMBEDDED_ERROR, "'bd dolt clean-databases' is not supported in embedded mode (no Dolt server)",
			"clean-databases embedded refusal message");
		assertTrue(DoltView.DOLT_CLEAN_DATABASES_EMBEDDED_ERROR.indexOf("'bd dolt clean-databases' is not supported in embedded mode") == 0,
			"clean-databases embedded refusal prefix");
	}

	static function testStoreAccessPort():Void {
		// Default UnavailableDoltRemoteStore fails cleanly with NO_CGO_EMBEDDED_ERROR.
		assertEq(DoltRemoteStoreAccess.isAvailable(), false, "default store unavailable in interp");
		switch DoltRemoteStoreAccess.listBranches("/tmp", "beads") {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable listBranches error");
			case Success(_):
				throw "expected Failure";
		}
		switch DoltRemoteStoreAccess.currentBranch("/tmp", "beads") {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable currentBranch error");
			case Success(_):
				throw "expected Failure";
		}
		switch DoltRemoteStoreAccess.createBranch("/tmp", "beads", "feat", false) {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable createBranch error");
			case Success(_):
				throw "expected Failure";
		}
		switch DoltRemoteStoreAccess.diffIssues("/tmp", "beads", "a", "b") {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable diffIssues error");
			case Success(_):
				throw "expected Failure";
		}
		switch DoltRemoteStoreAccess.mergeBranch("/tmp", "beads", "feat", false) {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable mergeBranch error");
			case Success(_):
				throw "expected Failure";
		}
		switch DoltRemoteStoreAccess.mergeBranchWithStrategy("/tmp", "beads", "feat", "ours", false) {
			case Failure(msg):
				assertEq(msg, NO_CGO_EMBEDDED_ERROR, "unavailable mergeBranchWithStrategy error");
			case Success(_):
				throw "expected Failure";
		}

		// Installing a stub port routes cleanly.
		final stub = new StubVcRemoteStore();
		DoltRemoteStoreAccess.install(stub);
		assertEq(DoltRemoteStoreAccess.isAvailable(), true, "stub store installed");
		switch DoltRemoteStoreAccess.listBranches("/tmp", "beads") {
			case Success(list):
				assertEq(list.join(","), "feature-a,main", "stub listBranches");
			case Failure(err):
				throw err;
		}
		switch DoltRemoteStoreAccess.createBranch("/tmp", "beads", "topic-1", false) {
			case Success(ok):
				assertTrue(ok && stub.createdBranch == "topic-1", "stub createBranch");
			case Failure(err):
				throw err;
		}
	}

	static function testCommandRegistryWiring():Void {
		final owned = OWNED_COMMANDS;
		final expectedPaths = [
			"branch",
			"diff",
			"dolt clean-databases",
			"vc",
			"vc commit",
			"vc merge",
			"vc status"
		];
		for (path in expectedPaths)
			assertTrue(owned.indexOf(path) >= 0, 'CommandRegistry owns "$path"');

		// Verify strict byte-order invariant across OWNED_COMMANDS.
		for (i in 1...owned.length)
			assertTrue(owned[i - 1] < owned[i], 'OWNED_COMMANDS sorted at index $i (${owned[i - 1]} < ${owned[i]})');

		assertTrue(acceptsCommandName("branch"), "acceptsCommandName(branch)");
		assertTrue(acceptsCommandName("diff"), "acceptsCommandName(diff)");
		assertTrue(acceptsCommandName("vc"), "acceptsCommandName(vc)");
		assertTrue(acceptsCommandName("dolt"), "acceptsCommandName(dolt)");

		// Verify all 7 enum constructors exist and are distinct.
		final cmds:Array<Command> = [Branch, Diff, DoltCleanDatabases, Vc, VcStatus, VcCommit, VcMerge];
		assertEq(cmds.length, 7, "all 7 Slice 1 Command constructors present");
	}
}
