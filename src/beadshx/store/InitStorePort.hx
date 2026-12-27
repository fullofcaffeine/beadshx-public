package beadshx.store;

/** Workspace identity read in one SQL snapshot (`config.issue_prefix` + `metadata._project_id`). */
typedef InitIdentityResult = {
	final prefix:String;
	final projectId:String;
}

/** Tracking metadata written by `bd init` after schema creation (`cmd/bd/init.go:1556-1816`). */
typedef InitTrackingWriteRequest = {
	final bdVersion:String;
	final repoId:String;
	final cloneId:String;
	final lastImportTime:String;
	final remoteUrl:String;
	final configureRemote:Bool;
}

/** Outcome of writing tracking metadata and optional Dolt `origin` remote during `bd init`. */
typedef InitTrackingWriteResult = {
	final repoIdVerified:Bool;
	final cloneIdVerified:Bool;
	final remoteAdded:Bool;
	final warnings:Array<String>;
}

/**
	Dedicated storage port for embedded Dolt initialization and local bootstrap
	(`bd init`, `bd bootstrap`).

	Why: keeps `EmbeddedStorePort` and `EmbeddedWritePort` unchanged and lets
	`nocgo` builds omit the Dolt driver cleanly via `InitStoreAccess` while CGO
	builds install `EmbeddedInitDriver`.
**/
interface InitStorePort {
	/**
		Creates `<beadsDir>/embeddeddolt` (`0700`), creates `<databaseName>` if
		missing, checks forward schema drift, seeds canonical `dolt_ignore`
		patterns, and applies all embedded schema migrations (main v1..v65 and
		ignored v1..v24) to converge the database to upstream Beads v1.2.1.
	**/
	function bootstrapSchema(beadsDir:String, databaseName:String):StoreResult<Bool>;

	/**
		Reads `config.issue_prefix` and `metadata._project_id` inside one read
		transaction so both values reflect the same snapshot.
	**/
	function verifyIdentity(beadsDir:String, databaseName:String):StoreResult<InitIdentityResult>;

	/**
		Atomically verifies that the substrate is unidentified (`issue_prefix`
		and `_project_id` both empty) and records both in one SQL transaction,
		matching `internal/storage/issueops/bootstrap.go:BootstrapInTx`.
	**/
	function bootstrapIdentity(beadsDir:String, databaseName:String, prefix:String, projectId:String):StoreResult<InitIdentityResult>;

	/**
		Sets `config.issue_prefix` directly inside a write transaction (used by
		`bd bootstrap` init/jsonl-import flows).
	**/
	function setIssuePrefix(beadsDir:String, databaseName:String, prefix:String):StoreResult<Bool>;

	/**
		Writes clone-local `bd_version`, verified `repo_id` / `clone_id`,
		`last_import_time`, and optional Dolt `origin` remote (Pattern B:
		degrades gracefully with warnings rather than aborting init).
	**/
	function writeTrackingMetadata(beadsDir:String, databaseName:String, request:InitTrackingWriteRequest):StoreResult<InitTrackingWriteResult>;

	/**
		Stages and commits all working-set changes including `config` via
		`CALL DOLT_COMMIT('-Am', message)`, tolerating Dolt's "nothing to commit"
		response as a clean no-op.
	**/
	function commitAll(beadsDir:String, databaseName:String, message:String):StoreResult<Bool>;

	/**
		Counts total rows in `issues` with a bounded 5-second timeout for the
		`--reinit-local` / `--force` local data-safety prompt.
	**/
	function countIssues(beadsDir:String, databaseName:String):StoreResult<Int>;
}
