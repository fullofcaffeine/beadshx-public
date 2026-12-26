package beadshx.store;

import beadshx.store.RemoteMigrateGate.RemoteGateStop;
import beadshx.store.SchemaSkew.EmbeddedOpenIntent;

/**
	Snapshot of workspace metadata and configuration read by `bd migrate`,
	`bd migrate --inspect`, `bd migrate --update-repo-id`, and
	`bd migrate sync <branch>`.
**/
typedef MigrateMetadataSnapshot = {
	/** Value of `local_metadata.bd_version` (empty when absent). */
	final bdVersion:String;

	/** Whether reading `local_metadata.bd_version` succeeded without SQL error. */
	final bdVersionReadable:Bool;

	/** Value of `metadata.repo_id` (empty when absent). */
	final repoId:String;

	/** Non-null when reading `metadata.repo_id` failed with a SQL error other than missing key. */
	final repoIdReadError:Null<String>;

	/** Value of `metadata.clone_id` (empty when absent). */
	final cloneId:String;

	/** Value of `config.issue_prefix` (empty when absent). */
	final issuePrefix:String;

	/** Value of `config.sync.branch` (empty when absent). */
	final syncBranch:String;

	/** Total rows in `issues` (`GetStatistics().TotalIssues`), or `0` if unavailable. */
	final issueCount:Int;

	/** First issue ID ordered like `SearchIssues(ctx, "", IssueFilter{})` when `issuePrefix == ""`, else `""`. */
	final firstIssueId:String;
}

/**
	Outcome of open-time embedded Dolt schema reconciliation
	(`internal/storage/embeddeddolt/store.go:initSchema`).
**/
enum SchemaEnsureOutcome {
	/** Database is now at the binary's canonical schema (v65 main + v24 ignored). */
	SchemaEnsuredCurrent(applied:Int, fastForwarded:Bool);

	/**
		A non-strict open (`ReadOnlyCommandOpen` or working-set reconcile) hit a
		remote-migrate gate stop or dirty-table refusal; caller emits `warning`
		and continues reading on the existing schema.
	**/
	SchemaEnsuredWarnAndContinue(warning:String);

	/** Plain open refused at the remote-migrate gate (`*schema.RemoteMigrateGateError`). */
	SchemaEnsuredRemoteGateStop(stop:RemoteGateStop);

	/** A read inside the remote-migrate gate failed (`remote-migrate gate: ...`). */
	SchemaEnsuredRemoteGateFailed(error:String);

	/** Forward drift detected (`*schema.SchemaSkewError`) during schema check. */
	SchemaEnsuredAhead(databaseVersion:Int, binaryVersion:Int);

	/** Plain open refused because pending migrations alter pre-existing dirty tables (`*schema.DirtyTablesError`). */
	SchemaEnsuredDirtyTables(tables:Array<String>, message:String);
}

/**
	Dedicated storage port for embedded Dolt schema migration, open-time
	auto-migration, and `bd migrate` metadata/config operations (`beadshx-m12-02`).

	Why: keeps `EmbeddedWritePort` and `EmbeddedStorePort` frozen while allowing
	CGO builds to install `beadshx.store.uow.EmbeddedSchemaMigrateDriver` and
	`nocgo` builds to compile cleanly with `UnavailableSchemaMigrator`.
**/
interface SchemaMigratePort {
	/** Reports whether a native embedded Dolt schema migration driver is installed in this build. */
	function isAvailable():Bool;

	/**
		Reconciles an embedded Dolt database to the pinned v1.2.1 schema
		(main v65 + ignored v24) during store open: enforces `.beads-toolchain`,
		runs forward-drift check, evaluates the remote-migrate gate (including
		TOCTOU-guarded auto-fast-forward), and runs the full `SchemaMigrationEngine`.
	**/
	function ensureUpToDate(beadsDir:String, databaseName:String, intent:EmbeddedOpenIntent):StoreResult<SchemaEnsureOutcome>;

	/**
		Runs the full idempotent v1..v65 main + v1..v24 ignored migration engine
		directly (`EmbeddedDoltStore.ApplySchemaMigrations`), returning the count
		of newly applied main-lane migrations.
	**/
	function applySchemaMigrations(beadsDir:String, databaseName:String, readOnly:Bool):StoreResult<Int>;

	/**
		Reads `bd_version`, `repo_id`, `clone_id`, `issue_prefix`, `sync.branch`,
		total issue count, and an optional sample issue ID in one read-only transaction.
	**/
	function readMetadataSnapshot(beadsDir:String, databaseName:String):StoreResult<MigrateMetadataSnapshot>;

	/** Writes one key/value row to the clone-local `local_metadata` table. */
	function setLocalMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool>;

	/** Writes one key/value row to the versioned `metadata` table and marks it dirty. */
	function setMetadata(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool>;

	/** Writes one key/value row to the versioned `config` table and marks it dirty. */
	function setConfig(beadsDir:String, databaseName:String, key:String, value:String):StoreResult<Bool>;

	/** Stages and commits pending working-set tables, tolerating "nothing to commit". */
	function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool>;
}
