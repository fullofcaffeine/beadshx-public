package beadshx.store;

import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import haxe.Int64;

/**
	Platform-selected storage port for Dolt-native backup operations
	(`CALL DOLT_BACKUP(...)`, pre-backup commit, `HASHOF('HEAD')`, and active
	database size measurement).

	Why: keeps `EmbeddedWritePort` and `EmbeddedStorePort` frozen while allowing
	CGO builds to install `beadshx.store.uow.EmbeddedBackupDriver` and `nocgo`
	builds to compile cleanly with `UnavailableBackupStore`.
**/
interface BackupStorePort {
	/** Reports whether a native embedded Dolt backup driver is installed in this build. */
	function isAvailable():Bool;

	/** Registers a Dolt backup destination via `CALL DOLT_BACKUP('add', name, url)`. */
	function backupAdd(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool>;

	/** Pushes the active database to a configured Dolt backup via `CALL DOLT_BACKUP('sync', name)`. */
	function backupSync(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>;

	/** Unregisters a Dolt backup remote via `CALL DOLT_BACKUP('rm', name)`. */
	function backupRemove(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>;

	/** Stages and commits pending working-set changes, tolerating "nothing to commit". */
	function commitPending(beadsDir:String, databaseName:String, message:String, readOnly:Bool):StoreResult<Bool>;

	/** Reads the current HEAD commit hash via `SELECT HASHOF('HEAD')`. */
	function currentCommit(beadsDir:String, databaseName:String):StoreResult<String>;

	/** Registers `dir` as `file://` under `backup_export` (reusing any conflicting remote) and syncs. */
	function backupDatabase(beadsDir:String, databaseName:String, dir:String, readOnly:Bool):StoreResult<Bool>;

	/** Restores the active database from a local Dolt backup directory (`CALL DOLT_BACKUP('restore', ...)`). */
	function backupRestore(beadsDir:String, databaseName:String, dir:String, force:Bool, readOnly:Bool):StoreResult<Bool>;

	/** Reads a value from the `metadata` table (empty string when absent). */
	function getMetadata(beadsDir:String, databaseName:String, key:String):StoreResult<String>;

	/** Measures the on-disk size in bytes of the active embedded Dolt database directory. */
	function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64>;
}

/**
	Owns platform selection for Haxe-authored Dolt backup operations (`beadshx-m12-04`).

	The common generated file references no CGO Dolt driver. In CGO builds,
	`beadshx.store.uow.EmbeddedBackupDriver` installs itself at init time; in
	`nocgo` builds (`prof:portable-nocgo`), `UnavailableBackupStore` remains
	active and fails cleanly with `NO_CGO_EMBEDDED_ERROR`.
**/
final class BackupStoreAccess {
	static var implementation:BackupStorePort = new UnavailableBackupStore();

	/** Installs the build-constrained backup store implementation. */
	public static function install(value:BackupStorePort):Bool {
		implementation = value;
		return true;
	}

	/** Reports whether a native backup implementation is available in this build. */
	public static function isAvailable():Bool {
		return implementation.isAvailable();
	}

	/** Registers a Dolt backup destination named `name` pointing at `url`. */
	public static function backupAdd(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.backupAdd(beadsDir, databaseName, name, url, readOnly);
	}

	/** Pushes the active Dolt database to the configured backup named `name`. */
	public static function backupSync(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.backupSync(beadsDir, databaseName, name, readOnly);
	}

	/** Unregisters the Dolt backup named `name`. */
	public static function backupRemove(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.backupRemove(beadsDir, databaseName, name, readOnly);
	}

	/** Commits any pending working-set changes before backup, tolerating a clean working set. */
	public static function commitPending(beadsDir:String, databaseName:String, message:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.commitPending(beadsDir, databaseName, message, readOnly);
	}

	/** Returns the current HEAD commit hash from `SELECT HASHOF('HEAD')`. */
	public static function currentCommit(beadsDir:String, databaseName:String):StoreResult<String> {
		return implementation.currentCommit(beadsDir, databaseName);
	}

	/** Performs a full Dolt-native auto-backup export into the local directory `dir`. */
	public static function backupDatabase(beadsDir:String, databaseName:String, dir:String, readOnly:Bool):StoreResult<Bool> {
		return implementation.backupDatabase(beadsDir, databaseName, dir, readOnly);
	}

	/** Restores the active database from a local Dolt backup directory (`CALL DOLT_BACKUP('restore', ...)`). */
	public static function backupRestore(beadsDir:String, databaseName:String, dir:String, force:Bool, readOnly:Bool):StoreResult<Bool> {
		return implementation.backupRestore(beadsDir, databaseName, dir, force, readOnly);
	}

	/** Reads a single key from the embedded `metadata` table (`""` when no row exists). */
	public static function getMetadata(beadsDir:String, databaseName:String, key:String):StoreResult<String> {
		return implementation.getMetadata(beadsDir, databaseName, key);
	}

	/** Returns the approximate size in bytes of the active embedded Dolt database directory. */
	public static function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64> {
		return implementation.activeDatabaseSize(beadsDir, databaseName);
	}
}

private final class UnavailableBackupStore implements BackupStorePort {
	public function new() {}

	public function isAvailable():Bool {
		return false;
	}

	public function backupAdd(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function backupSync(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function backupRemove(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function commitPending(beadsDir:String, databaseName:String, message:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function currentCommit(beadsDir:String, databaseName:String):StoreResult<String> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function backupDatabase(beadsDir:String, databaseName:String, dir:String, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function backupRestore(beadsDir:String, databaseName:String, dir:String, force:Bool, readOnly:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function getMetadata(beadsDir:String, databaseName:String, key:String):StoreResult<String> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}
}
