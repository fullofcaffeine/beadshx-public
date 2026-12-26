package beadshx.store;

import beadshx.remote.DoltRemoteRules.RemoteEntry;

/**
	Result of executing `bd dolt commit` (`cmd/bd/dolt.go:735-755`).
**/
typedef DoltCommitOutcome = {
	final committed:Bool;
	final beforeHash:String;
	final afterHash:String;
}

/**
	Summary of one unresolved conflicted table captured before aborting a failed
	pull merge (`versioncontrolops.MergeConflictsError`).
**/
typedef DoltMergeConflictSummary = {
	final table:String;
	final count:Int;
}

/**
	Outcome of executing an embedded Dolt pull (`versioncontrolops.PullWithStrategy`
	+ post-pull `is_blocked` recomputation).
**/
enum DoltPullOutcome {
	/** Fetch, merge/settlement, commit, and post-pull `is_blocked` recomputation succeeded. */
	PullSucceeded;

	/**
		Unresolved merge conflicts remained after auto-resolution and no `--strategy`
		was set; the merge was aborted and the working set restored.
	**/
	PullMergeConflicts(conflicts:Array<DoltMergeConflictSummary>, message:String);

	/** Fetch, merge, settlement, or post-pull recomputation failed with an error. */
	PullFailed(message:String);
}

/**
	Platform-selected storage port for embedded Dolt version-control and remote
	operations (`dolt_remotes`, `DOLT_REMOTE`, `DOLT_COMMIT`, `DOLT_PUSH`,
	`DOLT_FETCH`, `DOLT_MERGE`, `SettleMerge`, and post-pull `is_blocked`
	recomputation; `beadshx-m13-04`).

	Why: keeps `EmbeddedWritePort` and `EmbeddedStorePort` frozen while allowing
	CGO builds to install `beadshx.store.uow.EmbeddedDoltRemoteDriver` and
	`nocgo` builds (`prof:portable-nocgo`) to compile cleanly with
	`UnavailableDoltRemoteStore`.
**/
interface DoltRemoteStorePort {
	/** Reports whether a native embedded Dolt remote driver is installed in this build. */
	function isAvailable():Bool;

	/** Lists configured Dolt remotes via `SELECT name, url FROM dolt_remotes`. */
	function listRemotes(beadsDir:String, databaseName:String):StoreResult<Array<RemoteEntry>>;

	/** Registers a Dolt remote via `CALL DOLT_REMOTE('add', ?, ?)`. */
	function addRemote(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool>;

	/** Unregisters a Dolt remote via `CALL DOLT_REMOTE('remove', ?)`. */
	function removeRemote(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>;

	/**
		Reads `SELECT HASHOF('HEAD')`, optionally with lenient open (`skipSchemaCheck`)
		for `bd dolt commit`.
	**/
	function currentCommit(beadsDir:String, databaseName:String, lenient:Bool):StoreResult<String>;

	/**
		Stages and commits working-set changes via `CALL DOLT_COMMIT('-Am', ?)`,
		comparing pre- and post-commit HEAD hashes so clean working sets reliably
		report `committed = false`.
	**/
	function commitAll(beadsDir:String, databaseName:String, message:String, readOnly:Bool, lenient:Bool):StoreResult<DoltCommitOutcome>;

	/**
		Pushes the active branch to `remote` (defaulting to `"origin"` when empty)
		via `CALL DOLT_PUSH(...)` wrapped in git hooks and trace env guards.
	**/
	function push(beadsDir:String, databaseName:String, remote:String, force:Bool, readOnly:Bool):StoreResult<Bool>;

	/**
		Commits pending changes, fetches and merges `remote/<active_branch>` on a
		pinned single `*sql.Conn` with `SettleMerge` auto-resolution, optional
		`--strategy ours|theirs`, FK cascade violation repair, and post-pull
		`is_blocked` recomputation.
	**/
	function pull(beadsDir:String, databaseName:String, remote:String, strategy:String, readOnly:Bool, onNotice:String->Void):DoltPullOutcome;
}
