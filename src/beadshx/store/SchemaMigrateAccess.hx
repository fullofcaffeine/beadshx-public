package beadshx.store;

import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import beadshx.store.SchemaMigratePort.MigrateMetadataSnapshot;
import beadshx.store.SchemaMigratePort.SchemaEnsureOutcome;
import beadshx.store.SchemaSkew.EmbeddedOpenIntent;

/**
	Platform selection and in-process force-override state for embedded Dolt
	schema migration (`beadshx-m12-02`).

	Why: the common generated Go file contains no Dolt-driver import. In CGO
	builds, `beadshx.store.uow.EmbeddedSchemaMigrateDriver` (`@:goBuildConstraint("cgo")`)
	installs itself at package init time; in `nocgo` builds every operation fails
	closed with upstream's `NO_CGO_EMBEDDED_ERROR`.
**/
final class SchemaMigrateAccess {
	static var implementation:SchemaMigratePort = new UnavailableSchemaMigrator();

	/**
		Process-local programmatic override for `bd migrate --force` and
		`bd migrate schema --force` (`schema.SetForceAllowRemoteMigrate`).
		Never exported into environment variables so child processes cannot inherit it.
	**/
	static var forceAllowRemoteMigrate:Bool = false;

	/** Installs the platform-specific `SchemaMigratePort` implementation. */
	public static function install(value:SchemaMigratePort):Bool {
		implementation = value;
		return true;
	}

	/** Reports whether a native embedded Dolt schema migrator is installed in this build. */
	public static function isAvailable():Bool {
		return implementation.isAvailable();
	}

	/** Sets or clears the in-process `--force` remote-migrate gate override. */
	public static function setForceAllowRemoteMigrate(enabled:Bool):Void {
		forceAllowRemoteMigrate = enabled;
	}

	/** Reports whether the in-process `--force` remote-migrate gate override is active. */
	public static function isForceAllowRemoteMigrate():Bool {
		return forceAllowRemoteMigrate;
	}

	/** Reconciles the embedded Dolt database schema during store open (`embeddeddolt.initSchema`). */
	public static function ensureUpToDate(beadsDir:String, databaseName:String, intent:EmbeddedOpenIntent):StoreResult<SchemaEnsureOutcome> {
		return implementation.ensureUpToDate(beadsDir, databaseName, intent);
	}

	/** Applies all pending main (v1..v65) and ignored (v1..v24) migrations idempotently (`ApplySchemaMigrations`). */
	public static function applySchemaMigrations(beadsDir:String, databaseName:String, readOnly:Bool):StoreResult<Int> {
		return implementation.applySchemaMigrations(beadsDir, databaseName, readOnly);
	}

	/** Reads workspace metadata and config fields in one read-only embedded session. */
	public static function readMetadataSnapshot(beadsDir:String, databaseName:String):StoreResult<MigrateMetadataSnapshot> {
		return implementation.readMetadataSnapshot(beadsDir, databaseName);
	}

	/** Writes one row into clone-local `local_metadata`. */
	public static function setLocalMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return implementation.setLocalMetadata(beadsDir, databaseName, key, value);
	}

	/** Writes one row into versioned `metadata`. */
	public static function setMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return implementation.setMetadata(beadsDir, databaseName, key, value);
	}

	/** Writes one row into versioned `config`. */
	public static function setConfig(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return implementation.setConfig(beadsDir, databaseName, key, value);
	}

	/** Commits pending working-set tables, tolerating "nothing to commit". */
	public static function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return implementation.commitPending(beadsDir, databaseName, message);
	}
}

/** Fallback `SchemaMigratePort` used in `nocgo` builds where embedded Dolt is unavailable. */
private final class UnavailableSchemaMigrator implements SchemaMigratePort {
	/** Creates the fallback migrator used when embedded Dolt is not linked. */
	public function new() {}

	/** Reports `false` because no CGO Dolt driver is linked. */
	public function isAvailable():Bool {
		return false;
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function ensureUpToDate(beadsDir:String, databaseName:String, intent:EmbeddedOpenIntent):StoreResult<SchemaEnsureOutcome> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function applySchemaMigrations(beadsDir:String, databaseName:String, readOnly:Bool):StoreResult<Int> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function readMetadataSnapshot(beadsDir:String, databaseName:String):StoreResult<MigrateMetadataSnapshot> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function setLocalMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function setMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function setConfig(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}
}
