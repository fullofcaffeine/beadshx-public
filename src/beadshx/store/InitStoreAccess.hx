package beadshx.store;

import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import beadshx.store.InitStorePort.InitIdentityResult;
import beadshx.store.InitStorePort.InitTrackingWriteRequest;
import beadshx.store.InitStorePort.InitTrackingWriteResult;

/**
	Owns platform selection for embedded Dolt initialization (`bd init` and
	`bd bootstrap`).

	Why: the common generated Go file contains no Dolt-driver import. In CGO
	builds, `EmbeddedInitDriver` (`@:goBuildConstraint("cgo")`) registers itself
	at package init time; in `nocgo` builds every operation fails closed with
	upstream's `NO_CGO_EMBEDDED_ERROR`.
**/
final class InitStoreAccess {
	static var implementation:InitStorePort = new UnavailableInitStore();

	/** Installs the platform-specific `InitStorePort` implementation. */
	public static function install(value:InitStorePort):Bool {
		implementation = value;
		return true;
	}

	/** Creates and migrates the embedded Dolt database to the pinned v1.2.1 schema. */
	public static function bootstrapSchema(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return implementation.bootstrapSchema(beadsDir, databaseName);
	}

	/** Reads `config.issue_prefix` and `metadata._project_id` in one snapshot. */
	public static function verifyIdentity(beadsDir:String, databaseName:String):StoreResult<InitIdentityResult> {
		return implementation.verifyIdentity(beadsDir, databaseName);
	}

	/** Atomically records `issue_prefix` and `_project_id` if the database is unidentified. */
	public static function bootstrapIdentity(beadsDir:String, databaseName:String, prefix:String, projectId:String):StoreResult<InitIdentityResult> {
		return implementation.bootstrapIdentity(beadsDir, databaseName, prefix, projectId);
	}

	/** Writes `config.issue_prefix` inside a write transaction. */
	public static function setIssuePrefix(beadsDir:String, databaseName:String, prefix:String):StoreResult<Bool> {
		return implementation.setIssuePrefix(beadsDir, databaseName, prefix);
	}

	/** Writes `bd_version`, `repo_id`, `clone_id`, `last_import_time`, and optional Dolt remote. */
	public static function writeTrackingMetadata(beadsDir:String, databaseName:String, request:InitTrackingWriteRequest):StoreResult<InitTrackingWriteResult> {
		return implementation.writeTrackingMetadata(beadsDir, databaseName, request);
	}

	/** Commits all pending working-set tables including `config` via `DOLT_COMMIT('-Am', message)`. */
	public static function commitAll(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return implementation.commitAll(beadsDir, databaseName, message);
	}

	/** Counts rows in `issues` with a 5-second timeout for destructive reinit confirmation. */
	public static function countIssues(beadsDir:String, databaseName:String):StoreResult<Int> {
		return implementation.countIssues(beadsDir, databaseName);
	}
}

/** Fallback `InitStorePort` used in `nocgo` builds where embedded Dolt is unavailable. */
private final class UnavailableInitStore implements InitStorePort {
	/** Creates the fallback store used in builds without embedded Dolt support. */
	public function new() {}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function bootstrapSchema(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function verifyIdentity(beadsDir:String, databaseName:String):StoreResult<InitIdentityResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function bootstrapIdentity(beadsDir:String, databaseName:String, prefix:String, projectId:String):StoreResult<InitIdentityResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function setIssuePrefix(beadsDir:String, databaseName:String, prefix:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function writeTrackingMetadata(beadsDir:String, databaseName:String, request:InitTrackingWriteRequest):StoreResult<InitTrackingWriteResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function commitAll(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	/** Always fails with `NO_CGO_EMBEDDED_ERROR` because embedded Dolt requires CGO. */
	public function countIssues(beadsDir:String, databaseName:String):StoreResult<Int> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}
}
