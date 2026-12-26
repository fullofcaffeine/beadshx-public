package beadshx.store;

import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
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
}
