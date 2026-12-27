package beadshx.store;

import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import beadshx.store.MaintenanceRules.DoltCommitLogEntry;
import beadshx.store.MaintenanceRules.SweepCandidate;
import beadshx.store.MaintenanceRules.SweepResultData;
import beadshx.store.MaintenanceStorePort.GcDeleteResult;
import beadshx.store.MaintenanceStorePort.MaintenanceSweepRequest;
import beadshx.store.MaintenanceStorePort.PruneRemoteRefsResult;
import beadshx.store.MaintenanceStorePort.RemoteRefsAndTags;
import haxe.Int64;

/**
	Owns platform selection for Haxe-authored maintenance and GC storage
	operations (`bd purge`, `bd prune`, `bd compact`, `bd gc`).

	In no-CGO builds (`prof:portable-nocgo`), no embedded Dolt driver is linked
	and every method returns `Failure(NO_CGO_EMBEDDED_ERROR)`. In CGO builds,
	`EmbeddedMaintenanceDriver` installs the real embedded Dolt implementation
	at package initialization time.
**/
final class MaintenanceStoreAccess {
	static var implementation:MaintenanceStorePort = new UnavailableMaintenanceStore();

	/** Installs the active platform implementation (`EmbeddedMaintenanceDriver` in CGO builds). */
	public static function install(value:MaintenanceStorePort):Bool {
		implementation = value;
		return true;
	}

	/** Executes a unified single-tx sweep for `bd purge` or `bd prune`. */
	public static function sweep(beadsDir:String, databaseName:String, request:MaintenanceSweepRequest):StoreResult<SweepResultData> {
		return implementation.sweep(beadsDir, databaseName, request);
	}

	/** Lists closed issue/wisp candidates older than `cutoffRfc3339` for `bd gc`. */
	public static function listClosedCandidates(beadsDir:String, databaseName:String, cutoffRfc3339:String):StoreResult<Array<SweepCandidate>> {
		return implementation.listClosedCandidates(beadsDir, databaseName, cutoffRfc3339);
	}

	/** Deletes closed issues one-by-one for `bd gc` Phase 1. */
	public static function deleteIssuesForGc(beadsDir:String, databaseName:String, ids:Array<String>, eventsJournalEnabled:Bool):StoreResult<GcDeleteResult> {
		return implementation.deleteIssuesForGc(beadsDir, databaseName, ids, eventsJournalEnabled);
	}

	/** Commits pending working-set changes via `CALL DOLT_COMMIT('-Am', ?)`. */
	public static function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return implementation.commitPending(beadsDir, databaseName, message);
	}

	/** Reads `dolt_log` commit history ordered newest-first. */
	public static function doltLog(beadsDir:String, databaseName:String, limit:Int):StoreResult<Array<DoltCommitLogEntry>> {
		return implementation.doltLog(beadsDir, databaseName, limit);
	}

	/** Squashes old commits and replays recent commits on a single pinned SQL connection. */
	public static function compactHistory(beadsDir:String, databaseName:String, initialHash:String, boundaryHash:String, oldCommits:Int,
			recentHashes:Array<String>):StoreResult<Bool> {
		return implementation.compactHistory(beadsDir, databaseName, initialHash, boundaryHash, oldCommits, recentHashes);
	}

	/** Runs `CALL DOLT_GC('--archive-level', '0')` outside any transaction. */
	public static function doltGc(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return implementation.doltGc(beadsDir, databaseName);
	}

	/** Measures the approximate on-disk size in bytes of the active embedded Dolt database. */
	public static function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64> {
		return implementation.activeDatabaseSize(beadsDir, databaseName);
	}

	/** Lists remote-tracking refs and user tags without modifying refs. */
	public static function listRemoteRefsAndTags(beadsDir:String, databaseName:String):StoreResult<RemoteRefsAndTags> {
		return implementation.listRemoteRefsAndTags(beadsDir, databaseName);
	}

	/** Prunes remote-tracking refs and lists remaining tags ahead of post-squash GC. */
	public static function pruneRemoteRefsAndListTags(beadsDir:String, databaseName:String):StoreResult<PruneRemoteRefsResult> {
		return implementation.pruneRemoteRefsAndListTags(beadsDir, databaseName);
	}
}

private final class UnavailableMaintenanceStore implements MaintenanceStorePort {
	public function new() {}

	public function sweep(beadsDir:String, databaseName:String, request:MaintenanceSweepRequest):StoreResult<SweepResultData> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function listClosedCandidates(beadsDir:String, databaseName:String, cutoffRfc3339:String):StoreResult<Array<SweepCandidate>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function deleteIssuesForGc(beadsDir:String, databaseName:String, ids:Array<String>, eventsJournalEnabled:Bool):StoreResult<GcDeleteResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function doltLog(beadsDir:String, databaseName:String, limit:Int):StoreResult<Array<DoltCommitLogEntry>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function compactHistory(beadsDir:String, databaseName:String, initialHash:String, boundaryHash:String, oldCommits:Int,
			recentHashes:Array<String>):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function doltGc(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function listRemoteRefsAndTags(beadsDir:String, databaseName:String):StoreResult<RemoteRefsAndTags> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function pruneRemoteRefsAndListTags(beadsDir:String, databaseName:String):StoreResult<PruneRemoteRefsResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}
}
