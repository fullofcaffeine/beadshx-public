package beadshx.store;

import beadshx.remote.ConflictResolutionRules.ConflictTableEntry;
import beadshx.remote.ConflictResolutionRules.MergeBlockersReadResult;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.ConflictResolutionRules.RowResolveOutcome;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
import beadshx.remote.VcRules.DiffEntry;
import beadshx.store.DoltRemoteStorePort.DoltCommitOutcome;
import beadshx.store.DoltRemoteStorePort.DoltMergeConflictSummary;
import beadshx.store.DoltRemoteStorePort.DoltPullOutcome;
import beadshx.store.DoltRemoteStorePort.RecomputeAllBlockedOutcome;
import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;

/**
	Owns platform selection for Haxe-authored embedded Dolt remote and version
	control operations (`beadshx-m13-04`).

	Why: the common generated Go file references no CGO Dolt driver. In CGO
	builds, `beadshx.store.uow.EmbeddedDoltRemoteDriver` installs itself at
	package init; in `nocgo` builds (`prof:portable-nocgo`),
	`UnavailableDoltRemoteStore` remains active and fails cleanly with
	`NO_CGO_EMBEDDED_ERROR`.
**/
final class DoltRemoteStoreAccess {
	static var implementation:DoltRemoteStorePort = new UnavailableDoltRemoteStore();

	/** Installs the build-constrained embedded Dolt remote driver. */
	public static function install(value:DoltRemoteStorePort):Bool {
		implementation = value;
		return true;
	}

	/** Reports whether a native embedded Dolt remote driver is installed in this build. */
	public static function isAvailable():Bool {
		return implementation.isAvailable();
	}

	/** Lists configured Dolt remotes from `dolt_remotes`. */
	public static function listRemotes(beadsDir:String, databaseName:String):StoreResult<Array<RemoteEntry>> {
		return implementation.listRemotes(beadsDir, databaseName);
	}

	/** Adds a Dolt remote named `name` pointing at `url`. */
	public static function addRemote(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.addRemote(beadsDir, databaseName, name, url, readOnly);
	}

	/** Removes the Dolt remote named `name`. */
	public static function removeRemote(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.removeRemote(beadsDir, databaseName, name, readOnly);
	}

	/** Reads the current HEAD commit hash (`SELECT HASHOF('HEAD')`). */
	public static function currentCommit(beadsDir:String, databaseName:String, lenient:Bool = false):StoreResult<String> {
		return implementation.currentCommit(beadsDir, databaseName, lenient);
	}

	/** Commits all pending working-set changes and reports whether HEAD advanced. */
	public static function commitAll(beadsDir:String, databaseName:String, message:String, readOnly:Bool, lenient:Bool = true):StoreResult<DoltCommitOutcome> {
		return implementation.commitAll(beadsDir, databaseName, message, readOnly, lenient);
	}

	/** Pushes the active branch to `remote` (or `"origin"` when empty). */
	public static function push(beadsDir:String, databaseName:String, remote:String, force:Bool, readOnly:Bool):StoreResult<Bool> {
		return implementation.push(beadsDir, databaseName, remote, force, readOnly);
	}

	/** Pushes the active branch to `remote` under a bounded timeout for `dolt.auto-push`. */
	public static function pushWithTimeout(beadsDir:String, databaseName:String, remote:String, timeoutSeconds:Float):StoreResult<Bool> {
		return implementation.pushWithTimeout(beadsDir, databaseName, remote, timeoutSeconds);
	}

	/** Pulls from `remote` (or `"origin"` when empty) with settlement and `is_blocked` recomputation. */
	public static function pull(beadsDir:String, databaseName:String, remote:String, strategy:String, readOnly:Bool, onNotice:String->Void):DoltPullOutcome {
		return implementation.pull(beadsDir, databaseName, remote, strategy, readOnly, onNotice);
	}

	/** Lists live conflicted tables from `dolt_conflicts`. */
	public static function listConflicts(beadsDir:String, databaseName:String):StoreResult<Array<DoltMergeConflictSummary>> {
		return implementation.listConflicts(beadsDir, databaseName);
	}

	/** Reads merge status, schema conflicts, and constraint violations (`GetMergeBlockers`). */
	public static function getMergeBlockers(beadsDir:String, databaseName:String):StoreResult<SyncMergeBlockers> {
		return implementation.getMergeBlockers(beadsDir, databaseName);
	}

	/** Runs the guarded full `is_blocked` repair and returns the number of rows corrected. */
	public static function recomputeAllBlocked(beadsDir:String, databaseName:String, readOnly:Bool):RecomputeAllBlockedOutcome {
		return implementation.recomputeAllBlocked(beadsDir, databaseName, readOnly);
	}

	/** Computes `issueops.DirtyGraphFingerprint` over uncommitted `issues`/`dependencies` diffs. */
	public static function dirtyGraphFingerprint(beadsDir:String, databaseName:String):StoreResult<String> {
		return implementation.dirtyGraphFingerprint(beadsDir, databaseName);
	}

	/** Lists all Dolt branch names ordered alphabetically (`dolt_branches`). */
	public static function listBranches(beadsDir:String, databaseName:String):StoreResult<Array<String>> {
		return implementation.listBranches(beadsDir, databaseName);
	}

	/** Returns the active Dolt branch name (`SELECT active_branch()`). */
	public static function currentBranch(beadsDir:String, databaseName:String):StoreResult<String> {
		return implementation.currentBranch(beadsDir, databaseName);
	}

	/** Creates a new Dolt branch from HEAD (`CALL DOLT_BRANCH(?)`). */
	public static function createBranch(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.createBranch(beadsDir, databaseName, name, readOnly);
	}

	/** Returns issue-level changes between `fromRef` and `toRef` via `dolt_diff`. */
	public static function diffIssues(beadsDir:String, databaseName:String, fromRef:String, toRef:String):StoreResult<Array<DiffEntry>> {
		return implementation.diffIssues(beadsDir, databaseName, fromRef, toRef);
	}

	/** Merges `branch` into the active branch without a conflict strategy. */
	public static function mergeBranch(beadsDir:String, databaseName:String, branch:String, readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>> {
		return implementation.mergeBranch(beadsDir, databaseName, branch, readOnly);
	}

	/** Merges `branch` into the active branch using explicit conflict resolution `strategy` (`ours|theirs`). */
	public static function mergeBranchWithStrategy(beadsDir:String, databaseName:String, branch:String, strategy:String,
			readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>> {
		return implementation.mergeBranchWithStrategy(beadsDir, databaseName, branch, strategy, readOnly);
	}

	/** Lists live conflicted tables and their best-effort row keys (`bd conflicts list`). */
	public static function listConflictTableKeys(beadsDir:String, databaseName:String):StoreResult<Array<ConflictTableEntry>> {
		return implementation.listConflictTableKeys(beadsDir, databaseName);
	}

	/** Reads structured field-by-field live conflicted rows for `table` (`bd conflicts show`). */
	public static function getConflictRows(beadsDir:String, databaseName:String, table:String):StoreResult<Array<ParsedConflictRow>> {
		return implementation.getConflictRows(beadsDir, databaseName, table);
	}

	/** Reads merge blockers preserving partial results alongside any diagnostic read error. */
	public static function readMergeBlockers(beadsDir:String, databaseName:String):StoreResult<MergeBlockersReadResult> {
		return implementation.readMergeBlockers(beadsDir, databaseName);
	}

	/** Resolves all live conflicts in `table` wholesale with `strategy` (`ours|theirs`). */
	public static function resolveConflictsTable(beadsDir:String, databaseName:String, table:String, strategy:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.resolveConflictsTable(beadsDir, databaseName, table, strategy, readOnly);
	}

	/** Resolves named modify/modify conflict rows in `table` on a pinned session. */
	public static function resolveConflictRows(beadsDir:String, databaseName:String, table:String, keys:Array<String>, strategy:String,
			readOnly:Bool):RowResolveOutcome {
		return implementation.resolveConflictRows(beadsDir, databaseName, table, keys, strategy, readOnly);
	}

	/** Concludes a resolved merge, recomputes `is_blocked`, and verifies the merge closed. */
	public static function commitMergeResolution(beadsDir:String, databaseName:String, message:String, preHead:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.commitMergeResolution(beadsDir, databaseName, message, preHead, readOnly);
	}

	/** Reports whether the working set has committable pending changes outside `dolt_ignore`. */
	public static function hasCommittablePending(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return implementation.hasCommittablePending(beadsDir, databaseName);
	}
}

private final class UnavailableDoltRemoteStore implements DoltRemoteStorePort {
	public function new() {}

	public function isAvailable():Bool {
		return false;
	}

	public function listRemotes(beadsDir:String, databaseName:String):StoreResult<Array<RemoteEntry>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function addRemote(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function removeRemote(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function currentCommit(beadsDir:String, databaseName:String, lenient:Bool):StoreResult<String> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function commitAll(beadsDir:String, databaseName:String, message:String, readOnly:Bool, lenient:Bool):StoreResult<DoltCommitOutcome> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function push(beadsDir:String, databaseName:String, remote:String, force:Bool, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function pushWithTimeout(beadsDir:String, databaseName:String, remote:String, timeoutSeconds:Float):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function pull(beadsDir:String, databaseName:String, remote:String, strategy:String, readOnly:Bool, onNotice:String->Void):DoltPullOutcome {
		return PullFailed(NO_CGO_EMBEDDED_ERROR);
	}

	public function listConflicts(beadsDir:String, databaseName:String):StoreResult<Array<DoltMergeConflictSummary>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function getMergeBlockers(beadsDir:String, databaseName:String):StoreResult<SyncMergeBlockers> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function recomputeAllBlocked(beadsDir:String, databaseName:String, readOnly:Bool):RecomputeAllBlockedOutcome {
		return RecomputeAllBlockedFailed(NO_CGO_EMBEDDED_ERROR);
	}

	public function dirtyGraphFingerprint(beadsDir:String, databaseName:String):StoreResult<String> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function listBranches(beadsDir:String, databaseName:String):StoreResult<Array<String>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function currentBranch(beadsDir:String, databaseName:String):StoreResult<String> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function createBranch(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function diffIssues(beadsDir:String, databaseName:String, fromRef:String, toRef:String):StoreResult<Array<DiffEntry>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function mergeBranch(beadsDir:String, databaseName:String, branch:String, readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function mergeBranchWithStrategy(beadsDir:String, databaseName:String, branch:String, strategy:String,
			readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function listConflictTableKeys(beadsDir:String, databaseName:String):StoreResult<Array<ConflictTableEntry>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function getConflictRows(beadsDir:String, databaseName:String, table:String):StoreResult<Array<ParsedConflictRow>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function readMergeBlockers(beadsDir:String, databaseName:String):StoreResult<MergeBlockersReadResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function resolveConflictsTable(beadsDir:String, databaseName:String, table:String, strategy:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function resolveConflictRows(beadsDir:String, databaseName:String, table:String, keys:Array<String>, strategy:String,
			readOnly:Bool):RowResolveOutcome {
		return RowResolveFailed(0, NO_CGO_EMBEDDED_ERROR);
	}

	public function commitMergeResolution(beadsDir:String, databaseName:String, message:String, preHead:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function hasCommittablePending(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}
}
