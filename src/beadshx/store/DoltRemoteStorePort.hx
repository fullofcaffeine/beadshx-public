package beadshx.store;

import beadshx.remote.ConflictResolutionRules.ConflictTableEntry;
import beadshx.remote.ConflictResolutionRules.MergeBlockersReadResult;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.ConflictResolutionRules.RowResolveOutcome;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
import beadshx.remote.VcRules.DiffEntry;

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
	Outcome of executing `RecomputeAllBlocked` (`versioncontrolops.RecomputeAllBlockedOnConn`,
	`issueops.ErrBlockedRecomputeDirtyGraph`).
**/
enum RecomputeAllBlockedOutcome {
	/** Full `is_blocked` recompute succeeded (and committed `issues` if any rows flipped). */
	RecomputeAllBlockedOk(rowsCorrected:Int);

	/** Typed refusal because `issues` or `dependencies` had uncommitted working-set edits. */
	RecomputeAllBlockedDirtyGraph(message:String);

	/** Storage or SQL failure during recomputation or staging. */
	RecomputeAllBlockedFailed(message:String);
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
		Pushes the active branch to `remote` (defaulting to `"origin"` when empty)
		under a context deadline of `timeoutSeconds` seconds for post-write
		`dolt.auto-push` (`cmd/bd/dolt_autopush.go:89-101,163-171`).
	**/
	function pushWithTimeout(beadsDir:String, databaseName:String, remote:String, timeoutSeconds:Float):StoreResult<Bool>;

	/**
		Commits pending changes, fetches and merges `remote/<active_branch>` on a
		pinned single `*sql.Conn` with `SettleMerge` auto-resolution, optional
		`--strategy ours|theirs`, FK cascade violation repair, and post-pull
		`is_blocked` recomputation.
	**/
	function pull(beadsDir:String, databaseName:String, remote:String, strategy:String, readOnly:Bool, onNotice:String->Void):DoltPullOutcome;

	/** Lists live conflicted tables from `SELECT \`table\`, num_conflicts FROM dolt_conflicts`. */
	function listConflicts(beadsDir:String, databaseName:String):StoreResult<Array<DoltMergeConflictSummary>>;

	/**
		Reads `dolt_merge_status`, `dolt_schema_conflicts`, and
		`dolt_constraint_violations` (`versioncontrolops.GetMergeBlockers`).
	**/
	function getMergeBlockers(beadsDir:String, databaseName:String):StoreResult<SyncMergeBlockers>;

	/**
		Runs the guarded full `is_blocked` recompute over all issues and wisps,
		refusing uncommitted `issues`/`dependencies` edits with
		`RecomputeAllBlockedDirtyGraph` and committing `issues` when rows flip.
	**/
	function recomputeAllBlocked(beadsDir:String, databaseName:String, readOnly:Bool):RecomputeAllBlockedOutcome;

	/**
		Computes the order-independent dirty-graph fingerprint over uncommitted
		`issues`/`dependencies` diffs (`issueops.DirtyGraphFingerprint`). Returns
		`""` when clean.
	**/
	function dirtyGraphFingerprint(beadsDir:String, databaseName:String):StoreResult<String>;

	/** Lists all Dolt branch names ordered alphabetically (`SELECT name FROM dolt_branches ORDER BY name`). */
	function listBranches(beadsDir:String, databaseName:String):StoreResult<Array<String>>;

	/** Returns the active Dolt branch name (`SELECT active_branch()`). */
	function currentBranch(beadsDir:String, databaseName:String):StoreResult<String>;

	/** Creates a new Dolt branch from HEAD (`CALL DOLT_BRANCH(?)`). */
	function createBranch(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>;

	/**
		Returns issue-level changes between `fromRef` and `toRef` using
		`ValidateRef` + `dolt_diff('<from>', '<to>', 'issues')` (`issueops.DiffInTx`).
	**/
	function diffIssues(beadsDir:String, databaseName:String, fromRef:String, toRef:String):StoreResult<Array<DiffEntry>>;

	/**
		Merges `branch` into the active branch without a conflict strategy via
		`CALL DOLT_MERGE('--author', ?, ?)` and recomputes `is_blocked` after a
		conflict-free merge (`EmbeddedDoltStore.Merge`).
	**/
	function mergeBranch(beadsDir:String, databaseName:String, branch:String, readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>;

	/**
		Merges `branch` into the active branch on a pinned single `*sql.Conn` with
		conflict-tolerant session flags, resolving every conflicted table via
		`strategy` (`"ours"` or `"theirs"`), repairing FK cascade violations,
		staging/committing, and recomputing `is_blocked`
		(`EmbeddedDoltStore.MergeWithStrategy`).
	**/
	function mergeBranchWithStrategy(beadsDir:String, databaseName:String, branch:String, strategy:String,
		readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>;

	/**
		Lists live conflicted tables from `dolt_conflicts` along with per-table
		identifying row keys from `dolt_conflicts_<table>` (`bd conflicts list`).
	**/
	function listConflictTableKeys(beadsDir:String, databaseName:String):StoreResult<Array<ConflictTableEntry>>;

	/**
		Reads structured field-by-field live conflicted rows for `table` from
		`dolt_conflicts_<table>` (`versioncontrolops.GetConflictRows`).
	**/
	function getConflictRows(beadsDir:String, databaseName:String, table:String):StoreResult<Array<ParsedConflictRow>>;

	/**
		Reads `dolt_merge_status`, `dolt_schema_conflicts`, and
		`dolt_constraint_violations`, preserving partial results alongside any
		diagnostic read error (`versioncontrolops.GetMergeBlockers`).
	**/
	function readMergeBlockers(beadsDir:String, databaseName:String):StoreResult<MergeBlockersReadResult>;

	/**
		Resolves all live conflicts in `table` wholesale via
		`CALL DOLT_CONFLICTS_RESOLVE('--ours|--theirs', '<table>')`
		(`versioncontrolops.ResolveConflicts`).
	**/
	function resolveConflictsTable(beadsDir:String, databaseName:String, table:String, strategy:String, readOnly:Bool):StoreResult<Bool>;

	/**
		Resolves individual modify/modify conflict rows in `table` by key on a
		pinned single `*sql.Conn` with conflict-tolerance session vars, refusing
		delete/modify or missing-side rows (`versioncontrolops.ResolveConflictRows`).
	**/
	function resolveConflictRows(beadsDir:String, databaseName:String, table:String, keys:Array<String>, strategy:String, readOnly:Bool):RowResolveOutcome;

	/**
		Concludes a resolved merge with `CALL DOLT_COMMIT('-Am', ?)` (`tolerateEmpty=false`),
		recomputes `is_blocked` from `preHead`, and verifies `dolt_merge_status.is_merging`
		is now false (`EmbeddedDoltStore.CommitMergeResolution` + `RecomputeBlockedAfterMerge`).
	**/
	function commitMergeResolution(beadsDir:String, databaseName:String, message:String, preHead:String, readOnly:Bool):StoreResult<Bool>;

	/**
		Reports whether the Dolt working set has uncommitted committable changes,
		excluding `dolt_ignore`'d tables (`PendingChangeDetector.HasCommittablePending`).
	**/
	function hasCommittablePending(beadsDir:String, databaseName:String):StoreResult<Bool>;
}
