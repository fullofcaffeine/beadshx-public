package beadshx.store;

import beadshx.store.MaintenanceRules.DoltCommitLogEntry;
import beadshx.store.MaintenanceRules.SweepCandidate;
import beadshx.store.MaintenanceRules.SweepResultData;
import beadshx.store.MaintenanceRules.SweepTier;
import haxe.Int64;

/** Request payload for executing a unified single-tx sweep (`bd purge` / `bd prune`). */
typedef MaintenanceSweepRequest = {
	final actor:String;
	final tier:SweepTier;
	final idPattern:String;
	final protectReferenced:Bool;
	final dryRun:Bool;
	final hasCutoff:Bool;
	final cutoffRfc3339:String;
	final cutoffMs:Int64;
	final yamlCustomStatuses:Array<String>;
	final commitNow:Bool;
	final eventsJournalEnabled:Bool;
}

/** Result of deleting closed issues during `bd gc` Phase 1 (Decay). */
typedef GcDeleteResult = {
	final deleted:Int;
	final warnings:Array<String>;
}

/** Read-only snapshot of cached remote-tracking refs and user tags. */
typedef RemoteRefsAndTags = {
	final remoteRefs:Array<String>;
	final tags:Array<String>;
}

/** Result of pruning cached remote-tracking refs and listing anchoring tags before GC. */
typedef PruneRemoteRefsResult = {
	final pruned:Array<String>;
	final tags:Array<String>;
	final pruneError:Null<String>;
	final tagsError:Null<String>;
}

/**
	Dedicated storage port for deterministic maintenance and GC operations
	(`bd purge`, `bd prune`, `bd compact`, `bd gc`).

	Why: isolates maintenance and Dolt version-control/GC primitives behind a
	dedicated port so `EmbeddedWritePort` and `EmbeddedStorePort` remain
	untouched and `prof:portable-nocgo` builds cleanly via
	`UnavailableMaintenanceStore`.
**/
interface MaintenanceStorePort {
	/** Executes a single-transaction sweep (`SweepInTx` semantics) on the selected tier. */
	function sweep(beadsDir:String, databaseName:String, request:MaintenanceSweepRequest):StoreResult<SweepResultData>;

	/** Lists closed candidates across `issues` and `wisps` older than `cutoffRfc3339` for `bd gc` Phase 1. */
	function listClosedCandidates(beadsDir:String, databaseName:String, cutoffRfc3339:String):StoreResult<Array<SweepCandidate>>;

	/** Deletes closed issues one-by-one for `bd gc` Phase 1, collecting non-fatal per-ID warnings. */
	function deleteIssuesForGc(beadsDir:String, databaseName:String, ids:Array<String>, eventsJournalEnabled:Bool):StoreResult<GcDeleteResult>;

	/** Commits any pending working-set changes via `CALL DOLT_COMMIT('-Am', ?)`, tolerating nothing-to-commit. */
	function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool>;

	/** Reads `dolt_log` entries ordered newest-first (`limit <= 0` reads full history). */
	function doltLog(beadsDir:String, databaseName:String, limit:Int):StoreResult<Array<DoltCommitLogEntry>>;

	/** Squashes old Dolt commits and replays `recentHashes` on one pinned `*sql.Conn`. */
	function compactHistory(beadsDir:String, databaseName:String, initialHash:String, boundaryHash:String, oldCommits:Int,
		recentHashes:Array<String>):StoreResult<Bool>;

	/** Runs `CALL DOLT_GC('--archive-level', '0')` on a non-transactional connection. */
	function doltGc(beadsDir:String, databaseName:String):StoreResult<Bool>;

	/** Measures the approximate on-disk size in bytes of the active embedded Dolt database directory. */
	function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64>;

	/** Lists cached remote-tracking refs and tags without deleting any refs (`bd gc`). */
	function listRemoteRefsAndTags(beadsDir:String, databaseName:String):StoreResult<RemoteRefsAndTags>;

	/** Deletes cached remote-tracking refs and lists remaining anchoring tags (`bd compact`). */
	function pruneRemoteRefsAndListTags(beadsDir:String, databaseName:String):StoreResult<PruneRemoteRefsResult>;
}
