package beadshx.store.uow;

import beadshx.cli.MigrateRules;
import beadshx.cli.MigrateRules.MigrationSqlEntry;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.backoff.BackoffPkg;
import beadshx.nativeextern.backoff.ExponentialBackOff;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.Rows.ScanDestination;
import beadshx.nativeextern.doltdriver.Config;
import beadshx.nativeextern.doltdriver.DoltDriverPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.log.LogPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.term.TermPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.CustomConfig.parseCustomStatusConfig;
import beadshx.store.CustomConfig.parseTypesConfigValue;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.RemoteMigrateGate.MigrationContentHash;
import beadshx.store.RemoteMigrateGate.RemoteGateDecision;
import beadshx.store.RemoteMigrateGate.RemoteGateOutcome;
import beadshx.store.RemoteMigrateGate.RemoteGateRead;
import beadshx.store.RemoteMigrateGate.RemoteGateReads;
import beadshx.store.RemoteMigrateGate.RemoteGateStop;
import beadshx.store.RemoteMigrateGate.RemoteGateWrite;
import beadshx.store.RemoteMigrateGate.evaluateRemoteGate;
import beadshx.store.RemoteMigrateGate.remoteGateReadOnlyWarning;
import beadshx.store.RemoteMigrateGate.remoteGateWorkingSetReconcileWarning;
import beadshx.store.SchemaMigrateAccess;
import beadshx.store.SchemaSkew.BINARY_SCHEMA_VERSION;
import beadshx.store.SchemaSkew.EmbeddedOpenIntent;
import beadshx.store.SchemaSkew.SchemaSkewWarning;
import beadshx.store.SchemaSkew.ignoresSchemaSkew;
import beadshx.store.StoreResult;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.SchemaMigrationEmbed.EmbeddedSchemaMigration;
import beadshx.store.uow.SqlWriteBoundary.WriteConn;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;
import go.NativeAny;
import haxe.crypto.Sha256;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/** Opened embedded Dolt write handle with one pinned SQL connection. */
@:goBuildConstraint("cgo")
@:goNative
typedef OpenedMigrationEngine = {
	final db:WriteDB;
	final conn:WriteConn;
	final closeAll:() -> Array<String>;
}

/** Result of opening an embedded Dolt engine and pinning one connection. */
@:goBuildConstraint("cgo")
@:goNative
enum OpenMigrationEngineOutcome {
	MigrationEngineOpened(engine:OpenedMigrationEngine);
	MigrationEngineFailed(message:String);
}

/** Result of `SchemaMigrationEngine.migrateUp`. */
@:goBuildConstraint("cgo")
@:goNative
enum MigrateUpOutcome {
	MigrateUpOk(applied:Int);
	MigrateUpDirtyTables(tables:Array<String>, message:String);
	MigrateUpFailed(message:String);
}

/** Result of `SchemaMigrationEngine.runInitSchemaOnConn`. */
@:goBuildConstraint("cgo")
@:goNative
enum SchemaInitOutcome {
	InitCurrent(applied:Int, fastForwarded:Bool);
	InitWarnAndContinue(warning:String);
	InitRemoteGateStop(stop:RemoteGateStop);
	InitRemoteGateFailed(error:String);
	InitAhead(databaseVersion:Int, binaryVersion:Int);
	InitDirtyTables(tables:Array<String>, message:String);
	InitFailed(message:String);
}

/** Outcome of running one migration lane (`schema_migrations` or `ignored_schema_migrations`). */
private typedef MigrateLaneResult = {
	final applied:Int;
	final columnAdded:Bool;
}

/** One aux-table row-id convergence pass (`aux_row_id_backfill.go:26-57`). */
private typedef AuxRekeyPass = {
	final markerVersion:Int;
	final shippedMainVersion:Int;
	final sentinelKey:String;
}

/** One synced auxiliary table covered by `rekeyAuxRowIDs` (`aux_row_id_backfill.go:146-174`). */
private typedef AuxRekeyTable = {
	final name:String;
	final columns:String;
	final fieldCount:Int;
}

/**
	Full canonical Beads v1.2.1 schema migration engine (main v1..v65 +
	ignored v1..v24) ported directly from:
	- `internal/storage/schema/schema.go`
	- `internal/storage/schema/migration_repairs.go`
	- `internal/storage/schema/wisp_dep_forward_repair.go`
	- `internal/storage/schema/backfill.go`
	- `internal/storage/schema/dep_id_backfill.go`
	- `internal/storage/schema/aux_row_id_backfill.go`
	- `internal/storage/versioncontrolops/fastforward.go`

	Shared by `EmbeddedInitDriver` (`bd init` / `bd bootstrap`) and
	`EmbeddedSchemaMigrateDriver` (open-time auto-migrate & `bd migrate schema`)
	so all embedded Dolt schema transitions execute one canonical engine.
**/
@:goBuildConstraint("cgo")
@:goNative
final class SchemaMigrationEngine {
	static inline final COMMIT_NAME = "beads";
	static inline final COMMIT_EMAIL = "beads@local";
	static inline final MAX_CONNECTIONS = 2;
	static inline final LARGE_RIG_THRESHOLD = 10000;
	static inline final NONLOCAL_TABLES_NAME = "dolt_nonlocal_tables";
	static inline final NONLOCAL_FROZEN_IN_LIST = "('wisps', 'wisp_*', 'repo_mtimes', 'local_metadata')";
	static inline final NONLOCAL_FROZEN_VALUES = "('wisps', 'main', 'immediate'), ('wisp_*', 'main', 'immediate'), "
		+ "('repo_mtimes', 'main', 'immediate'), ('local_metadata', 'main', 'immediate')";
	static inline final WISP_DEP_TABLE = "wisp_dependencies";

	/** Canonical base clone-local table patterns seeded in `dolt_ignore` (`schema.go:275-288`). */
	static final DOLT_IGNORE_PATTERNS:Array<String> = [
		"bd_events_journal",
		"bd_events_seq",
		"ignored_schema_migrations",
		"leases",
		"local_metadata",
		"repo_mtimes",
		"wisp_%",
		"wisps"
	];

	/** Version-gated `dolt_ignore` patterns (`schema.go:299-304`). */
	static final VERSION_GATED_DOLT_IGNORE_PATTERNS:Array<{pattern:String, minMainVersion:Int}> = [{pattern: "events", minMainVersion: 62}];

	/** Sentinel tables confirming ignored-lane migrations materialized (`schema.go:256`). */
	static final IGNORED_SENTINEL_TABLES:Array<String> = ["wisps", "wisp_dependencies"];

	/** Aux-table rekey passes (`aux_row_id_backfill.go:34-57`). */
	static final AUX_REKEY_PASSES:Array<AuxRekeyPass> = [
		{markerVersion: 9, shippedMainVersion: 51, sentinelKey: "aux_row_rekey_in_progress"},
		{markerVersion: 18, shippedMainVersion: 61, sentinelKey: "aux_row_rekey2_in_progress"}
	];

	/** Synced auxiliary tables rekeyed by `rekeyAuxRowIDsAllPasses` (`aux_row_id_backfill.go:157-174`). */
	static final AUX_REKEY_TABLES:Array<AuxRekeyTable> = [
		{
			name: "events",
			columns: "issue_id, event_type, actor, old_value, new_value, comment, CAST(created_at AS CHAR)",
			fieldCount: 7
		},
		{
			name: "comments",
			columns: "issue_id, author, text, CAST(created_at AS CHAR)",
			fieldCount: 4
		},
		{
			name: "issue_snapshots",
			columns: "issue_id, CAST(snapshot_time AS CHAR), compaction_level, original_size, compressed_size, original_content, archived_events",
			fieldCount: 7
		},
		{
			name: "compaction_snapshots",
			columns: "issue_id, compaction_level, snapshot_json, CAST(created_at AS CHAR)",
			fieldCount: 4
		}
	];

	/** Final constraints for pre-0058 `wisp_dependencies` forward repair (`wisp_dep_forward_repair.go:100-105`). */
	static final WISP_DEP_FINAL_CONSTRAINTS:Array<{name:String, definition:String}> = [
		{name: "fk_wisp_dep_issue", definition: "FOREIGN KEY (issue_id) REFERENCES wisps(id) ON DELETE CASCADE ON UPDATE CASCADE"},
		{name: "fk_wisp_dep_wisp_target", definition: "FOREIGN KEY (depends_on_wisp_id) REFERENCES wisps(id) ON DELETE CASCADE ON UPDATE CASCADE"},
		{name: "fk_wisp_dep_issue_target", definition: "FOREIGN KEY (depends_on_issue_id) REFERENCES issues(id) ON DELETE CASCADE ON UPDATE CASCADE"},
		{
			name: "ck_wisp_dep_one_target",
			definition: "CHECK ((depends_on_issue_id IS NOT NULL) + (depends_on_wisp_id IS NOT NULL) + (depends_on_external IS NOT NULL) = 1)"
		}
	];

	/** Final unique keys and secondary indexes for pre-0058 repair (`wisp_dep_forward_repair.go:109-116`). */
	static final WISP_DEP_FINAL_KEYS:Array<{name:String, definition:String}> = [
		{name: "uk_wisp_dep_issue_target", definition: "ADD UNIQUE KEY uk_wisp_dep_issue_target (issue_id, depends_on_issue_id)"},
		{name: "uk_wisp_dep_wisp_target", definition: "ADD UNIQUE KEY uk_wisp_dep_wisp_target (issue_id, depends_on_wisp_id)"},
		{name: "uk_wisp_dep_external_target", definition: "ADD UNIQUE KEY uk_wisp_dep_external_target (issue_id, depends_on_external)"},
		{name: "idx_wisp_dep_type_issue", definition: "ADD INDEX idx_wisp_dep_type_issue (type, depends_on_issue_id)"},
		{name: "idx_wisp_dep_type_wisp", definition: "ADD INDEX idx_wisp_dep_type_wisp (type, depends_on_wisp_id)"},
		{name: "idx_wisp_dep_type_external", definition: "ADD INDEX idx_wisp_dep_type_external (type, depends_on_external)"}
	];

	/** v52-canonical `wisps` DDL used by pre-0047 repair (`migration_repairs.go:230-291`). */
	static final WISPS_DDL_FOR_0047:String = "CREATE TABLE IF NOT EXISTS wisps (\n"
		+ "    id VARCHAR(255) PRIMARY KEY,\n"
		+ "    content_hash VARCHAR(64),\n"
		+ "    title VARCHAR(500) NOT NULL,\n"
		+ "    description TEXT NOT NULL DEFAULT '',\n"
		+ "    design TEXT NOT NULL DEFAULT '',\n"
		+ "    acceptance_criteria TEXT NOT NULL DEFAULT '',\n"
		+ "    notes TEXT NOT NULL DEFAULT '',\n"
		+ "    status VARCHAR(32) NOT NULL DEFAULT 'open',\n"
		+ "    priority INT NOT NULL DEFAULT 2,\n"
		+ "    issue_type VARCHAR(32) NOT NULL DEFAULT 'task',\n"
		+ "    assignee VARCHAR(255),\n"
		+ "    estimated_minutes INT,\n"
		+ "    created_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,\n"
		+ "    created_by VARCHAR(255) DEFAULT '',\n"
		+ "    owner VARCHAR(255) DEFAULT '',\n"
		+ "    updated_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,\n"
		+ "    closed_at DATETIME,\n"
		+ "    closed_by_session VARCHAR(255) DEFAULT '',\n"
		+ "    external_ref VARCHAR(255),\n"
		+ "    spec_id VARCHAR(1024),\n"
		+ "    compaction_level INT DEFAULT 0,\n"
		+ "    compacted_at DATETIME,\n"
		+ "    compacted_at_commit VARCHAR(64),\n"
		+ "    original_size INT,\n"
		+ "    sender VARCHAR(255) DEFAULT '',\n"
		+ "    ephemeral TINYINT(1) DEFAULT 0,\n"
		+ "    wisp_type VARCHAR(32) DEFAULT '',\n"
		+ "    pinned TINYINT(1) DEFAULT 0,\n"
		+ "    is_template TINYINT(1) DEFAULT 0,\n"
		+ "    mol_type VARCHAR(32) DEFAULT '',\n"
		+ "    work_type VARCHAR(32) DEFAULT 'mutex',\n"
		+ "    source_system VARCHAR(255) DEFAULT '',\n"
		+ "    metadata JSON DEFAULT (JSON_OBJECT()),\n"
		+ "    source_repo VARCHAR(512) DEFAULT '',\n"
		+ "    close_reason TEXT DEFAULT '',\n"
		+ "    event_kind VARCHAR(32) DEFAULT '',\n"
		+ "    actor VARCHAR(255) DEFAULT '',\n"
		+ "    target VARCHAR(255) DEFAULT '',\n"
		+ "    payload TEXT DEFAULT '',\n"
		+ "    await_type VARCHAR(32) DEFAULT '',\n"
		+ "    await_id VARCHAR(255) DEFAULT '',\n"
		+ "    timeout_ns BIGINT DEFAULT 0,\n"
		+ "    waiters TEXT DEFAULT '',\n"
		+ "    hook_bead VARCHAR(255) DEFAULT '',\n"
		+ "    role_bead VARCHAR(255) DEFAULT '',\n"
		+ "    agent_state VARCHAR(32) DEFAULT '',\n"
		+ "    last_activity DATETIME,\n"
		+ "    role_type VARCHAR(32) DEFAULT '',\n"
		+ "    rig VARCHAR(255) DEFAULT '',\n"
		+ "    due_at DATETIME,\n"
		+ "    defer_until DATETIME,\n"
		+ "    no_history TINYINT(1) DEFAULT 0,\n"
		+ "    started_at DATETIME,\n"
		+ "    INDEX idx_wisps_status (status),\n"
		+ "    INDEX idx_wisps_priority (priority),\n"
		+ "    INDEX idx_wisps_issue_type (issue_type),\n"
		+ "    INDEX idx_wisps_assignee (assignee),\n"
		+ "    INDEX idx_wisps_created_at (created_at),\n"
		+ "    INDEX idx_wisps_spec_id (spec_id),\n"
		+ "    INDEX idx_wisps_external_ref (external_ref)\n"
		+ ");";

	/** v52-canonical `wisp_dependencies` DDL used by pre-0047 repair (`migration_repairs.go:299-321`). */
	static final WISP_DEPENDENCIES_DDL_FOR_0047:String = "CREATE TABLE IF NOT EXISTS wisp_dependencies (\n"
		+ "    id CHAR(36) NOT NULL DEFAULT (UUID()) PRIMARY KEY,\n"
		+ "    issue_id VARCHAR(255) NOT NULL,\n"
		+ "    depends_on_issue_id VARCHAR(255) NULL,\n"
		+ "    depends_on_wisp_id VARCHAR(255) NULL,\n"
		+ "    depends_on_external VARCHAR(255) NULL,\n"
		+ "    type VARCHAR(32) NOT NULL DEFAULT 'blocks',\n"
		+ "    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,\n"
		+ "    created_by VARCHAR(255) DEFAULT '',\n"
		+ "    metadata JSON DEFAULT (JSON_OBJECT()),\n"
		+ "    thread_id VARCHAR(255) DEFAULT '',\n"
		+ "    UNIQUE KEY uk_wisp_dep_issue_target (issue_id, depends_on_issue_id),\n"
		+ "    UNIQUE KEY uk_wisp_dep_wisp_target (issue_id, depends_on_wisp_id),\n"
		+ "    UNIQUE KEY uk_wisp_dep_external_target (issue_id, depends_on_external),\n"
		+ "    INDEX idx_wisp_dep_type (type),\n"
		+ "    INDEX idx_wisp_dep_type_issue (type, depends_on_issue_id),\n"
		+ "    INDEX idx_wisp_dep_type_wisp (type, depends_on_wisp_id),\n"
		+ "    INDEX idx_wisp_dep_type_external (type, depends_on_external),\n"
		+ "    CONSTRAINT fk_wisp_dep_issue FOREIGN KEY (issue_id) REFERENCES wisps(id) ON DELETE CASCADE ON UPDATE CASCADE,\n"
		+ "    CONSTRAINT fk_wisp_dep_wisp_target FOREIGN KEY (depends_on_wisp_id) REFERENCES wisps(id) ON DELETE CASCADE ON UPDATE CASCADE,\n"
		+ "    CONSTRAINT fk_wisp_dep_issue_target FOREIGN KEY (depends_on_issue_id) REFERENCES issues(id) ON DELETE CASCADE ON UPDATE CASCADE,\n"
		+
		"    CONSTRAINT ck_wisp_dep_one_target CHECK ((depends_on_issue_id IS NOT NULL) + (depends_on_wisp_id IS NOT NULL) + (depends_on_external IS NOT NULL) = 1)\n"
		+ ");";

	/** Frozen main-lane `.up.sql` migrations (v1..v65) embedded at compile time. */
	public static final MAIN_MIGRATIONS:Array<EmbeddedSchemaMigration> = SchemaMigrationEmbed.loadMainMigrations();

	/** Frozen ignored-lane `.up.sql` migrations (v1..v24) embedded at compile time. */
	public static final IGNORED_MIGRATIONS:Array<EmbeddedSchemaMigration> = SchemaMigrationEmbed.loadIgnoredMigrations();

	/**
		Opens the embedded Dolt engine at `dataDir` and pins one physical SQL
		connection (`embeddeddolt.OpenSQL` + `db.Conn`), filtering spurious
		`context.Canceled` errors during close.
	**/
	public static function openEngine(ctx:Context, dataDir:String, databaseName:String):OpenMigrationEngineOutcome {
		final trimmedDb = goTrimSpace(databaseName);
		if (trimmedDb != "" && !isEmbeddedDatabaseIdentifier(trimmedDb))
			return MigrationEngineFailed(invalidEmbeddedDbNameMessage(trimmedDb));

		final driverConfig = new Config();
		driverConfig.directory = dataDir;
		driverConfig.database = trimmedDb;
		driverConfig.commitName = COMMIT_NAME;
		driverConfig.commitEmail = COMMIT_EMAIL;
		driverConfig.multiStatements = true;
		driverConfig.backOff = openRetryPolicy();

		final created = DoltDriverPkg.newConnector(driverConfig);
		if (created.value2 != null)
			return MigrationEngineFailed('embeddeddolt: open db: ${created.value2.toString()}');

		final connector = created.value1;
		final database = WriteSqlPkg.openWriteDoltDB(connector);
		final noLimit = constantDuration("0s");
		database.setMaxOpenConns(MAX_CONNECTIONS);
		database.setMaxIdleConns(MAX_CONNECTIONS);
		database.setConnMaxIdleTime(noLimit);
		database.setConnMaxLifetime(noLimit);

		final closeDbAndConnector = () -> {
			final failures = new Array<String>();
			final dbErr = database.closeNative();
			if (dbErr != null && !Errors.matches(dbErr, ContextPkg.canceled))
				failures.push(dbErr.text());
			final connErr = connector.closeNative();
			if (connErr != null && !Errors.matches(connErr, ContextPkg.canceled))
				failures.push(connErr.text());
			return failures;
		};

		final pingErr = database.pingNativeContext(ctx);
		if (pingErr != null) {
			closeDbAndConnector();
			return MigrationEngineFailed('embeddeddolt: open db: ${pingErr.text()}');
		}

		final pinned = database.connNativeContext(ctx);
		if (pinned.error != null) {
			closeDbAndConnector();
			return MigrationEngineFailed('embeddeddolt: pin connection: ${pinned.error.text()}');
		}
		final conn = pinned.conn;

		final closeAll = () -> {
			final failures = new Array<String>();
			final cErr = conn.closeNative();
			if (cErr != null && !Errors.matches(cErr, ContextPkg.canceled))
				failures.push(cErr.text());
			for (err in closeDbAndConnector())
				failures.push(err);
			return failures;
		};

		if (trimmedDb != "") {
			final useRes = conn.execNativeContext(ctx, 'USE `$trimmedDb`');
			if (useRes.error != null) {
				closeAll();
				return MigrationEngineFailed('embeddeddolt: switching to database: ${useRes.error.text()}');
			}
		}

		return MigrationEngineOpened({db: database, conn: conn, closeAll: closeAll});
	}

	/** Formats upstream's embedded database identifier refusal, including hyphen guidance. */
	public static function invalidEmbeddedDbNameMessage(name:String):String {
		var msg = 'embeddeddolt: invalid database name: "$name"';
		if (name.indexOf("-") >= 0)
			msg += "; hyphens are not allowed in embedded mode — replace with underscores in .beads/metadata.json dolt_database field, or run 'bd doctor'";
		return msg;
	}

	/**
		Runs `CREATE DATABASE IF NOT EXISTS`, `USE`, `CheckForwardDrift`, optional
		remote-migrate gate (with TOCTOU-guarded auto-fast-forward), and full
		`migrateUp` on one pinned connection (`embeddeddolt/store.go:309-456`).
	**/
	public static function runInitSchemaOnConn(ctx:Context, conn:WriteConn, databaseName:String, intent:EmbeddedOpenIntent,
			runRemoteGate:Bool):SchemaInitOutcome {
		if (databaseName != "") {
			if (!isEmbeddedDatabaseIdentifier(databaseName))
				return InitFailed(invalidEmbeddedDbNameMessage(databaseName));
			final createRes = conn.execNativeContext(ctx, 'CREATE DATABASE IF NOT EXISTS `$databaseName`');
			if (createRes.error != null)
				return InitFailed('embeddeddolt: creating database: ${createRes.error.text()}');
			final useRes = conn.execNativeContext(ctx, 'USE `$databaseName`');
			if (useRes.error != null)
				return InitFailed('embeddeddolt: switching to database: ${useRes.error.text()}');
		}

		final currentMain = switch readCursorVersion(ctx, conn, "schema_migrations", []) {
			case Failure(message):
				return InitFailed('schema skew check: $message');
			case Success(v):
				v;
		};
		if (currentMain > BINARY_SCHEMA_VERSION) {
			if (ignoresSchemaSkew()) {
				SchemaSkewWarning.hold('Warning: schema skew ignored — database (v$currentMain) is ahead of binary (v$BINARY_SCHEMA_VERSION); some queries may fail\n');
			} else {
				return InitAhead(currentMain, BINARY_SCHEMA_VERSION);
			}
		}

		var fastForwarded = false;
		if (runRemoteGate && currentMain > 0 && currentMain < BINARY_SCHEMA_VERSION) {
			final pending = countPendingMain(currentMain);
			final reads = new ConnRemoteGateReads(ctx, conn);
			final remoteRes = reads.remoteCount();
			var hasRemote = false;
			switch remoteRes {
				case GateError(err):
					return InitRemoteGateFailed('remote-migrate gate: read remotes: $err');
				case GateValue(count):
					hasRemote = count > 0;
			}
			if (hasRemote) {
				if (SchemaMigrateAccess.isForceAllowRemoteMigrate()) {
					writeStderrRaw('Warning: applying $pending pending schema migration(s) to a remote-backed database (bd migrate --force); only one clone should migrate, then `bd dolt push`\n');
				} else {
					final gate = evaluateRemoteGate(currentMain, reads);
					switch gate {
						case MigratesWithoutGate:
						case GateReadFailed(err):
							return InitRemoteGateFailed(err);
						case GateStops(stop):
							if (intent == ReadOnlyCommandOpen)
								return InitWarnAndContinue(remoteGateReadOnlyWarning(stop));
							if (intent == WorkingSetReconcileOpen)
								return InitWarnAndContinue(remoteGateWorkingSetReconcileWarning(stop));
							return InitRemoteGateStop(stop);
						case GateWrites(EscapeHatchMigration):
							final envVal = environmentValue("BD_ALLOW_REMOTE_MIGRATE");
							writeStderrRaw('Warning: applying $pending pending schema migration(s) to a remote-backed database (BD_ALLOW_REMOTE_MIGRATE=$envVal); only one clone should migrate, then `bd dolt push`\n');
						case GateWrites(FirstMoverMigration):
							final unit = pending == 1 ? "migration" : "migrations";
							writeStderrRaw('Smart gate (BD_SMART_GATE): auto-applying $pending pending deterministic schema $unit to a remote-backed database (v$currentMain, remote at same version — safe first-mover, concurrent migrators converge; #4516). Run `bd dolt push` after.\n');
						case GateWrites(FastForward):
							final branch = reads.activeBranch();
							final ref = 'remotes/origin/${branch == null || branch == "" ? "main" : branch}';
							if (attemptFastForward(ctx, conn, ref, BINARY_SCHEMA_VERSION)) {
								fastForwarded = true;
								writeStderrRaw('Smart gate (BD_SMART_GATE): fast-forwarded to remote\'s migrated schema (v$currentMain->v$BINARY_SCHEMA_VERSION), nothing discarded (#4259).\n');
							} else {
								final adoptStop:RemoteGateStop = {
									currentVersion: currentMain,
									latestVersion: BINARY_SCHEMA_VERSION,
									pending: pending,
									unrecognizedEnv: "",
									decision: AdoptStop
								};
								if (intent == ReadOnlyCommandOpen)
									return InitWarnAndContinue(remoteGateReadOnlyWarning(adoptStop));
								if (intent == WorkingSetReconcileOpen)
									return InitWarnAndContinue(remoteGateWorkingSetReconcileWarning(adoptStop));
								return InitRemoteGateStop(adoptStop);
							}
					}
				}
			}
		}

		return switch migrateUp(ctx, conn) {
			case MigrateUpOk(applied):
				InitCurrent(applied, fastForwarded);
			case MigrateUpDirtyTables(tables, message):
				if (intent == ReadOnlyCommandOpen) InitWarnAndContinue(MigrateRules.formatDirtyTablesReadOnlyWarning(message,
					false)); else if (intent == WorkingSetReconcileOpen) InitWarnAndContinue(MigrateRules.formatDirtyTablesReadOnlyWarning(message,
					true)); else InitDirtyTables(tables, message);
			case MigrateUpFailed(message):
				InitFailed('embeddeddolt: migrate: $message');
		};
	}

	/**
		Executes the complete canonical v1..v65 main + v1..v24 ignored migration
		graph on one pinned `WriteConn` (`internal/storage/schema/schema.go:470-650`).
	**/
	public static function migrateUp(ctx:Context, conn:WriteConn):MigrateUpOutcome {
		final needed = switch migrationWorkNeeded(ctx, conn) {
			case Failure(message):
				return MigrateUpFailed('checking schema migration work: $message');
			case Success(v):
				v;
		};
		if (!needed) {
			final seedChanged = switch seedDoltIgnorePatterns(ctx, conn) {
				case Failure(message):
					return MigrateUpFailed(message);
				case Success(changed):
					changed;
			};
			if (seedChanged) {
				final seedCommitErr = commitSeededDoltIgnore(ctx, conn);
				if (seedCommitErr != null)
					return MigrateUpFailed(seedCommitErr);
			}
			return MigrateUpOk(0);
		}

		// Pre-check conflicting dirty tables BEFORE seeding `dolt_ignore`, unstaging
		// pre-existing tables, or committing `dolt_ignore` so read-only / reconcile
		// opens that warn and continue leave the working set and staging area untouched.
		final preDirty = switch committableDirtyTables(ctx, conn) {
			case Failure(message):
				return MigrateUpFailed('reading pre-migration status: $message');
			case Success(map):
				map;
		};
		preDirty.remove("dolt_ignore");
		final preDirtyKeys = sortedKeys(preDirty);
		if (preDirtyKeys.length > 0) {
			final mainVersionForIgnore = switch readCursorVersion(ctx, conn, "schema_migrations", []) {
				case Success(v): v;
				case Failure(_): 0;
			};
			for (table in preDirtyKeys) {
				if (matchesSeededDoltIgnorePattern(table, mainVersionForIgnore))
					preDirty.remove(table);
			}
			switch anyAuxRekeyResumePending(ctx, conn) {
				case Failure(message):
					return MigrateUpFailed('reading aux rekey sentinel: $message');
				case Success(true):
					for (t in AUX_REKEY_TABLES)
						preDirty.remove(t.name);
				case Success(false):
			}
			final touchedDirty = switch pendingMigrationDirtyTables(ctx, conn, "schema_migrations", [], MAIN_MIGRATIONS, preDirty) {
				case Failure(message):
					return MigrateUpFailed('checking dirty tables against pending migrations: $message');
				case Success(list):
					list;
			};
			if (touchedDirty.length > 0)
				return MigrateUpDirtyTables(touchedDirty, MigrateRules.formatDirtyTablesError(touchedDirty));
		}

		final seedChanged = switch seedDoltIgnorePatterns(ctx, conn) {
			case Failure(message):
				return MigrateUpFailed(message);
			case Success(changed):
				changed;
		};

		final dirtyBeforeAll = switch dirtyTables(ctx, conn, false) {
			case Failure(message):
				return MigrateUpFailed('reading pre-migration status: $message');
			case Success(map):
				map;
		};
		dirtyBeforeAll.remove("dolt_ignore");
		final unstagePreErr = unstagePreExistingTables(ctx, conn, dirtyBeforeAll);
		if (unstagePreErr != null)
			return MigrateUpFailed('unstaging pre-migration tables: $unstagePreErr');

		if (seedChanged) {
			final seedCommitErr = commitSeededDoltIgnore(ctx, conn);
			if (seedCommitErr != null)
				return MigrateUpFailed(seedCommitErr);
		}

		final dirtyBefore = switch committableDirtyTables(ctx, conn) {
			case Failure(message):
				return MigrateUpFailed('reading pre-migration status: $message');
			case Success(map):
				map;
		};
		dirtyBefore.remove("dolt_ignore");

		switch anyAuxRekeyResumePending(ctx, conn) {
			case Failure(message):
				return MigrateUpFailed('reading aux rekey sentinel: $message');
			case Success(true):
				for (t in AUX_REKEY_TABLES)
					dirtyBefore.remove(t.name);
			case Success(false):
		}

		final dirtyBeforeSignatures = switch dirtyTableSignatures(ctx, conn, dirtyBefore) {
			case Failure(message):
				return MigrateUpFailed('reading pre-migration dirty table diffs: $message');
			case Success(sigs):
				sigs;
		};

		final mainVersionBefore = switch readCursorVersion(ctx, conn, "schema_migrations", []) {
			case Failure(message):
				return MigrateUpFailed('reading pre-migration schema version: $message');
			case Success(v):
				v;
		};

		final mainOutcome = migrateLane(ctx, conn, "schema_migrations", [], MAIN_MIGRATIONS, true);
		final applied = switch mainOutcome {
			case Failure(message):
				return MigrateUpFailed(message);
			case Success(res):
				res.applied;
		};
		final mainColumnAdded = switch mainOutcome {
			case Success(res): res.columnAdded;
			case Failure(_): false;
		};

		var backfilled = switch ensureBackfilledCustomStatusesCustomTypes(ctx, conn) {
			case Failure(message):
				return MigrateUpFailed('backfill custom tables: $message');
			case Success(wrote):
				wrote;
		};

		final rekeyed = switch rekeyDependencyIDs(ctx, conn) {
			case Failure(message):
				return MigrateUpFailed('rekey dependency ids: $message');
			case Success(wrote):
				wrote;
		};
		backfilled = backfilled || rekeyed;

		final auxRekeyed = switch rekeyAuxRowIDsAllPasses(ctx, conn, mainVersionBefore) {
			case Failure(message):
				return MigrateUpFailed('rekey aux row ids: $message');
			case Success(wrote):
				wrote;
		};
		backfilled = backfilled || auxRekeyed;

		final touchedIgnoredDirty = switch pendingMigrationDirtyTables(ctx, conn, "ignored_schema_migrations", IGNORED_SENTINEL_TABLES, IGNORED_MIGRATIONS,
			dirtyBeforeAll) {
			case Failure(message):
				return MigrateUpFailed('checking dirty tables against pending ignored migrations: $message');
			case Success(list):
				list;
		};
		if (touchedIgnoredDirty.length > 0)
			return MigrateUpFailed('pending ignored schema migrations alter pre-existing dirty tables: ${touchedIgnoredDirty.join(", ")}');

		final ignoredOutcome = migrateLane(ctx, conn, "ignored_schema_migrations", IGNORED_SENTINEL_TABLES, IGNORED_MIGRATIONS, false);
		final appliedIgnored = switch ignoredOutcome {
			case Failure(message):
				return MigrateUpFailed('ignored migrations: $message');
			case Success(res):
				res.applied;
		};
		final ignoredColumnAdded = switch ignoredOutcome {
			case Success(res): res.columnAdded;
			case Failure(_): false;
		};

		final unstageIgnErr = unstageIgnoredTables(ctx, conn);
		if (unstageIgnErr != null)
			return MigrateUpFailed('unstaging ignored migration tables: $unstageIgnErr');

		if (applied == 0 && !backfilled && appliedIgnored == 0 && !mainColumnAdded && !ignoredColumnAdded)
			return MigrateUpOk(applied);

		final changedDirty = switch changedDirtyTableSignatures(ctx, conn, dirtyBeforeSignatures) {
			case Failure(message):
				return MigrateUpFailed('checking pre-existing dirty table diffs: $message');
			case Success(list):
				list;
		};
		if (changedDirty.length > 0)
			return MigrateUpFailed('pre-existing dirty tables changed during schema migration: ${changedDirty.join(", ")}');

		final staged = switch stageSchemaTables(ctx, conn, dirtyBefore) {
			case Failure(message):
				return MigrateUpFailed('staging migrations: $message');
			case Success(didStage):
				didStage;
		};
		if (!staged)
			return MigrateUpOk(applied);

		final commitErr = drainCall(ctx, conn, "CALL DOLT_COMMIT('-m', 'schema: apply migrations')");
		if (commitErr != null && !UnitOfWorkRetry.isNothingToCommitError(commitErr))
			return MigrateUpFailed('committing migrations: $commitErr');

		return MigrateUpOk(applied);
	}

	/**
		Runs a stored-procedure or multi-statement body via `QueryContext` and
		drains every row and result set before closing (`schema.DrainCall`).
	**/
	public static function drainCall(ctx:Context, conn:WriteConn, query:String, arguments:haxe.Rest<NativeAny>):Null<String> {
		final queried = conn.queryAnyContext(ctx, query, ...arguments);
		if (queried.error != null)
			return queried.error.text();
		final rows = queried.rows;
		while (true) {
			while (rows.next()) {}
			if (!rows.nextResultSet())
				break;
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return rowErr.text();
		if (closeErr != null)
			return closeErr.text();
		return null;
	}

	/** Runs a `SELECT COUNT(*)` or integer scalar query on a pinned connection. */
	public static function querySingleInt(ctx:Context, conn:WriteConn, query:String, arguments:haxe.Rest<NativeAny>):StoreResult<Int> {
		final queried = conn.queryAnyContext(ctx, query, ...arguments);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		var value = 0;
		if (rows.next()) {
			final ptr = go.NativePointer.of(0);
			final scanErr = rows.scanNative(ptr);
			rows.close();
			if (scanErr != null)
				return Failure(scanErr.text());
			value = ptr.get();
		} else {
			final rowErr = rows.errNative();
			rows.close();
			if (rowErr != null)
				return Failure(rowErr.text());
		}
		return Success(value);
	}

	/**
		TOCTOU-guarded automatic fast-forward adopt (`smart_remote_migrate_gate.go:241-253`
		+ `versioncontrolops/fastforward.go:26-98`).
	**/
	static function attemptFastForward(ctx:Context, conn:WriteConn, ref:String, latest:Int):Bool {
		if (!isValidRef(ref))
			return false;
		switch localIsStrictAncestorOf(ctx, conn, ref) {
			case Success(true):
			case _:
				return false;
		}
		switch workingSetClean(ctx, conn) {
			case Success(true):
			case _:
				return false;
		}
		final remoteMax = remoteMaxAtRef(ctx, conn, ref);
		if (remoteMax != latest)
			return false;
		return drainCall(ctx, conn, "CALL DOLT_MERGE('--ff-only', '--', ?)", NativeAny.ofString(ref)) == null;
	}

	/** Upstream `versioncontrolops.LocalIsStrictAncestorOf` (`fastforward.go:26-50`). */
	static function localIsStrictAncestorOf(ctx:Context, conn:WriteConn, ref:String):StoreResult<Bool> {
		if (!isValidRef(ref))
			return Failure('invalid ref: $ref');
		final query = 'SELECT (SELECT COUNT(*) FROM dolt_log WHERE commit_hash NOT IN (SELECT commit_hash FROM dolt_log AS OF \'$ref\')) AS ahead, '
			+ '(SELECT COUNT(*) FROM dolt_log AS OF \'$ref\' WHERE commit_hash NOT IN (SELECT commit_hash FROM dolt_log)) AS behind';
		final queried = conn.queryNativeContext(ctx, query);
		if (queried.error != null)
			return Failure('compare local HEAD to $ref: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.close();
			return Failure(rowErr != null ? rowErr.text() : "sql: no rows in result set");
		}
		final ahead = go.NativePointer.of(0);
		final behind = go.NativePointer.of(0);
		final scanErr = rows.scanNative(ahead, behind);
		rows.close();
		if (scanErr != null)
			return Failure('compare local HEAD to $ref: ${scanErr.text()}');
		return Success(ahead.get() == 0 && behind.get() >= 1);
	}

	/** Upstream `versioncontrolops.WorkingSetClean` (`fastforward.go:60-83`). */
	static function workingSetClean(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		final queried = conn.queryNativeContext(ctx, "SELECT table_name FROM dolt_status");
		if (queried.error != null)
			return Failure('query dolt_status: ${queried.error.text()}');
		final rows = queried.rows;
		var clean = true;
		while (rows.next()) {
			final table = new NullString();
			final scanErr = rows.scanNative(table);
			if (scanErr != null) {
				rows.close();
				return Failure('scan dolt_status: ${scanErr.text()}');
			}
			if (table.valid && table.string != "wisps" && !StringTools.startsWith(table.string, "wisp_"))
				clean = false;
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return Failure('iterate dolt_status: ${rowErr.text()}');
		return Success(clean);
	}

	/** Re-reads the remote's highest version with a non-empty `content_hash` at `ref`. */
	static function remoteMaxAtRef(ctx:Context, conn:WriteConn, ref:String):Int {
		if (!isValidRef(ref))
			return 0;
		final reads = new ConnRemoteGateReads(ctx, conn);
		switch reads.hasMigrationTableAt(ref) {
			case GateValue(true):
			case _:
				return 0;
		}
		switch reads.hasContentHashColumnAt(ref) {
			case GateValue(true):
			case _:
				return 0;
		}
		return switch reads.contentHashesAt(ref) {
			case GateValue(hashes) if (hashes.length > 0):
				var maxV = 0;
				for (h in hashes)
					if (h.version > maxV)
						maxV = h.version;
				maxV;
			case _: 0;
		};
	}

	/** Seeds canonical and version-gated `dolt_ignore` patterns (`schema.go:318-355`). */
	static function seedDoltIgnorePatterns(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		var changed = false;
		for (pattern in DOLT_IGNORE_PATTERNS) {
			final res = conn.execNativeContext(ctx, "INSERT IGNORE INTO dolt_ignore VALUES (?, true)", pattern);
			if (res.error != null)
				return Failure('seeding dolt_ignore pattern "$pattern": ${res.error.text()}');
			final affected = res.result.rowsAffected();
			if (affected.error == null && StrconvPkg.formatInt(affected.value, 10) != "0")
				changed = true;
		}
		final mainVersion = switch readCursorVersion(ctx, conn, "schema_migrations", []) {
			case Success(v): v;
			case Failure(_): 0;
		};
		for (gated in VERSION_GATED_DOLT_IGNORE_PATTERNS) {
			if (mainVersion < gated.minMainVersion)
				continue;
			final res = conn.execNativeContext(ctx, "INSERT IGNORE INTO dolt_ignore VALUES (?, true)", gated.pattern);
			if (res.error != null)
				return Failure('seeding dolt_ignore pattern "${gated.pattern}": ${res.error.text()}');
			final affected = res.result.rowsAffected();
			if (affected.error == null && StrconvPkg.formatInt(affected.value, 10) != "0")
				changed = true;
		}
		return Success(changed);
	}

	/** Stages and commits freshly seeded `dolt_ignore` rows (`schema.go:362-370`). */
	static function commitSeededDoltIgnore(ctx:Context, conn:WriteConn):Null<String> {
		final addErr = drainCall(ctx, conn, "CALL DOLT_ADD('dolt_ignore')");
		if (addErr != null)
			return 'staging seeded dolt_ignore patterns: $addErr';
		final commitErr = drainCall(ctx, conn, "CALL DOLT_COMMIT('-m', 'schema: seed dolt_ignore patterns')");
		if (commitErr != null && !UnitOfWorkRetry.isNothingToCommitError(commitErr))
			return 'committing seeded dolt_ignore patterns: $commitErr';
		return null;
	}

	/** Checks whether any main/ignored migration, `content_hash` column, or custom backfill is needed (`schema.go:652-676`). */
	static function migrationWorkNeeded(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		final latestMain = latestVersionOf(MAIN_MIGRATIONS);
		final latestIgnored = latestVersionOf(IGNORED_MIGRATIONS);
		final mainAtLatest = switch readCursorVersion(ctx, conn, "schema_migrations", []) {
			case Success(v): v >= latestMain;
			case Failure(_): false;
		};
		final ignoredAtLatest = switch readCursorVersion(ctx, conn, "ignored_schema_migrations", IGNORED_SENTINEL_TABLES) {
			case Success(v): v >= latestIgnored;
			case Failure(_): false;
		};
		if (!mainAtLatest || !ignoredAtLatest)
			return Success(true);

		switch hasContentHashColumn(ctx, conn, "schema_migrations") {
			case Failure(message):
				return Failure(message);
			case Success(false):
				return Success(true);
			case Success(true):
		}
		switch hasContentHashColumn(ctx, conn, "ignored_schema_migrations") {
			case Failure(message):
				return Failure(message);
			case Success(false):
				return Success(true);
			case Success(true):
		}
		return needsBackfilledCustomStatusesCustomTypes(ctx, conn);
	}

	/** Bootstraps cursor table, ensures `content_hash`, and runs pending migrations (`schema.go:1330-1471`). */
	static function migrateLane(ctx:Context, conn:WriteConn, cursorTable:String, sentinels:Array<String>, migrations:Array<EmbeddedSchemaMigration>,
			commitEachStep:Bool):StoreResult<MigrateLaneResult> {
		final ddl = 'CREATE TABLE IF NOT EXISTS $cursorTable ('
			+ 'version INT PRIMARY KEY, '
			+ 'applied_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, '
			+ 'content_hash CHAR(64))';
		final createRes = conn.execNativeContext(ctx, ddl);
		if (createRes.error != null)
			return Failure('creating $cursorTable: ${createRes.error.text()}');

		final columnAdded = switch ensureContentHashColumn(ctx, conn, cursorTable) {
			case Failure(message):
				return Failure(message);
			case Success(added):
				added;
		};

		final target = latestVersionOf(migrations);
		final current = switch readCursorVersion(ctx, conn, cursorTable, sentinels) {
			case Failure(message):
				return Failure(message);
			case Success(v):
				v;
		};
		if (current >= target)
			return Success({applied: 0, columnAdded: columnAdded});

		final ttyProgress = isStderrTerminal();
		if (cursorTable == "schema_migrations" && ttyProgress) {
			switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM issues") {
				case Success(count) if (count > LARGE_RIG_THRESHOLD):
					writeStderrRaw('Large rig detected ($count issues). This migration may take up to 90 seconds; do not interrupt.\n');
				case _:
			}
		}

		var applied = 0;
		for (mf in migrations) {
			if (mf.version <= current || mf.version > target)
				continue;

			final dirtyBeforeStep = if (commitEachStep) {
				switch dirtyTables(ctx, conn, true) {
					case Failure(message):
						return Failure('snapshotting dirty tables before ${mf.name}: $message');
					case Success(map):
						map;
				}
			} else {
				new Map<String, Bool>();
			};

			if (cursorTable == "schema_migrations") {
				final repairErr = preMigrationRepair(ctx, conn, mf.version);
				if (repairErr != null)
					return Failure('pre-repair for migration ${mf.name}: $repairErr');
			}

			if (ttyProgress)
				writeStderrRaw('Applying migration ${padVersion4(mf.version)}: ${MigrateRules.humanMigrationName(mf.name)}…\n');
			final started = TimePkg.now();

			if (mf.hasCall) {
				final callErr = drainCall(ctx, conn, mf.sql);
				if (callErr != null)
					return Failure('migration ${mf.name}: $callErr');
			} else {
				final execRes = conn.execNativeContext(ctx, mf.sql);
				if (execRes.error != null)
					return Failure('migration ${mf.name}: ${execRes.error.text()}');
			}

			final recRes = conn.execNativeContext(ctx, 'INSERT IGNORE INTO $cursorTable (version, content_hash) VALUES (?, ?)', mf.version, mf.contentHash);
			if (recRes.error != null)
				return Failure('recording ${mf.name} in $cursorTable: ${recRes.error.text()}');
			applied++;

			if (commitEachStep) {
				final commitErr = commitMigrationStep(ctx, conn, cursorTable, mf.name, dirtyBeforeStep);
				if (commitErr != null)
					return Failure('committing migration ${mf.name}: $commitErr');
			}

			if (ttyProgress) {
				final secs = TimePkg.since(started).seconds();
				writeStderrRaw('  done (${formatTenths(secs)}s)\n');
			}
		}

		return Success({applied: applied, columnAdded: columnAdded});
	}

	/** Atomically commits one numbered main-lane migration step (`schema.go:1498-1526`). */
	static function commitMigrationStep(ctx:Context, conn:WriteConn, cursorTable:String, migrationName:String, dirtyBeforeStep:Map<String, Bool>):Null<String> {
		final dirtyAfter = switch dirtyTables(ctx, conn, true) {
			case Failure(message):
				return message;
			case Success(map):
				map;
		};
		final tableSet = new Map<String, Bool>();
		tableSet.set(cursorTable, true);
		for (table in dirtyAfter.keys()) {
			if (!dirtyBeforeStep.exists(table))
				tableSet.set(table, true);
		}
		final tables = sortedKeys(tableSet);
		for (table in tables) {
			if (!MigrateRules.isValidDoltStatusTableName(table))
				return 'dolt add: unsafe dolt status table name "$table"';
			final addErr = drainCall(ctx, conn, "CALL DOLT_ADD('-f', ?)", NativeAny.ofString(table));
			if (addErr != null)
				return 'dolt add $table: $addErr';
		}
		final commitErr = drainCall(ctx, conn, "CALL DOLT_COMMIT('-m', ?)", NativeAny.ofString('schema: apply migration $migrationName'));
		if (commitErr != null && !UnitOfWorkRetry.isNothingToCommitError(commitErr))
			return 'committing migration step: $commitErr';
		return null;
	}

	// =========================================================================
	// Pre-migration repairs (v40, v41, v47, v53, v58)
	// =========================================================================

	/** Dispatches the version-keyed pre-migration repair (`migration_repairs.go:33-47`). */
	static function preMigrationRepair(ctx:Context, conn:WriteConn, version:Int):Null<String> {
		return switch version {
			case 40: repairPartial0040NonlocalInsert(ctx, conn);
			case 41: repairPartial0041NonlocalDelete(ctx, conn);
			case 47: ensureWispTablesForMixedBlockedRecompute(ctx, conn);
			case 53: repairV53RigAndSplitTargets(ctx, conn);
			case 58: repairWispDependenciesForwardShape(ctx, conn);
			case _: null;
		};
	}

	/** Commits a scoped version-40/41 repair to `dolt_nonlocal_tables` (`migration_repairs.go:80-85`). */
	static function commitNonlocalRepair(ctx:Context, conn:WriteConn, message:String):Null<String> {
		final addErr = drainCall(ctx, conn, "CALL DOLT_ADD(?)", NativeAny.ofString(NONLOCAL_TABLES_NAME));
		if (addErr != null)
			return 'staging $NONLOCAL_TABLES_NAME: $addErr';
		return drainCall(ctx, conn, "CALL DOLT_COMMIT('-m', ?, '--skip-empty')", NativeAny.ofString(message));
	}

	/** Reports whether any of 0040's four `dolt_nonlocal_tables` rows exist (`migration_repairs.go:93-100`). */
	static function anyNonlocalFrozenRowPresent(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		return switch querySingleInt(ctx, conn, 'SELECT COUNT(*) FROM dolt_nonlocal_tables WHERE table_name IN $NONLOCAL_FROZEN_IN_LIST') {
			case Failure(message): Failure('counting nonlocal frozen rows: $message');
			case Success(count): Success(count > 0);
		};
	}

	/** Heals a partially applied migration 0040 (`migration_repairs.go:112-129`). */
	static function repairPartial0040NonlocalInsert(ctx:Context, conn:WriteConn):Null<String> {
		switch anyNonlocalFrozenRowPresent(ctx, conn) {
			case Failure(message):
				return message;
			case Success(false):
				return null;
			case Success(true):
		}
		final delRes = conn.execNativeContext(ctx, 'DELETE FROM dolt_nonlocal_tables WHERE table_name IN $NONLOCAL_FROZEN_IN_LIST');
		if (delRes.error != null)
			return 'clearing partial 0040 nonlocal rows: ${delRes.error.text()}';
		final commitErr = commitNonlocalRepair(ctx, conn, "repair: clear partial 0040 nonlocal rows before replay");
		if (commitErr != null)
			return 'committing 0040 nonlocal repair: $commitErr';
		return null;
	}

	/** Heals a partially applied migration 0041 (`migration_repairs.go:140-157`). */
	static function repairPartial0041NonlocalDelete(ctx:Context, conn:WriteConn):Null<String> {
		switch anyNonlocalFrozenRowPresent(ctx, conn) {
			case Failure(message):
				return message;
			case Success(true):
				return null;
			case Success(false):
		}
		final insRes = conn.execNativeContext(ctx, 'INSERT IGNORE INTO dolt_nonlocal_tables (table_name, target_ref, options) VALUES $NONLOCAL_FROZEN_VALUES');
		if (insRes.error != null)
			return 'restoring pre-0041 nonlocal rows: ${insRes.error.text()}';
		final commitErr = commitNonlocalRepair(ctx, conn, "repair: restore pre-0041 nonlocal rows before replay");
		if (commitErr != null)
			return 'committing 0041 nonlocal repair: $commitErr';
		return null;
	}

	/** Ensures `wisps` and `wisp_dependencies` exist before migration 0047 (`migration_repairs.go:197-220`). */
	static function ensureWispTablesForMixedBlockedRecompute(ctx:Context, conn:WriteConn):Null<String> {
		switch schemaTableExists(ctx, conn, "wisps") {
			case Failure(message):
				return 'checking wisps table: $message';
			case Success(false):
				final res = conn.execNativeContext(ctx, WISPS_DDL_FOR_0047);
				if (res.error != null)
					return 'creating wisps for migration 0047: ${res.error.text()}';
			case Success(true):
		}
		switch schemaTableExists(ctx, conn, WISP_DEP_TABLE) {
			case Failure(message):
				return 'checking wisp_dependencies table: $message';
			case Success(false):
				final res = conn.execNativeContext(ctx, WISP_DEPENDENCIES_DDL_FOR_0047);
				if (res.error != null)
					return 'creating wisp_dependencies for migration 0047: ${res.error.text()}';
				return null;
			case Success(true):
		}
		return ensureWispDependenciesSplitTargets(ctx, conn);
	}

	/** Pre-0053 repair: rig columns, wisp split targets, and `dependencies.id` PK (`migration_repairs.go:52-60`). */
	static function repairV53RigAndSplitTargets(ctx:Context, conn:WriteConn):Null<String> {
		final rigErr = ensureIssuesRigColumns(ctx, conn);
		if (rigErr != null)
			return rigErr;
		final splitErr = ensureWispDependenciesSplitTargets(ctx, conn);
		if (splitErr != null)
			return splitErr;
		return ensureDependenciesIDColumn(ctx, conn);
	}

	/** Ensures the 6 rig/agent columns exist on `issues` (`migration_repairs.go:496-518`). */
	static function ensureIssuesRigColumns(ctx:Context, conn:WriteConn):Null<String> {
		final columns = [
			{name: "hook_bead", definition: "VARCHAR(255) DEFAULT ''"},
			{name: "role_bead", definition: "VARCHAR(255) DEFAULT ''"},
			{name: "agent_state", definition: "VARCHAR(32) DEFAULT ''"},
			{name: "last_activity", definition: "DATETIME"},
			{name: "role_type", definition: "VARCHAR(32) DEFAULT ''"},
			{name: "rig", definition: "VARCHAR(255) DEFAULT ''"}
		];
		for (col in columns) {
			switch schemaColumnExists(ctx, conn, "issues", col.name) {
				case Failure(message):
					return 'checking issues.${col.name}: $message';
				case Success(true):
					continue;
				case Success(false):
					final res = conn.execNativeContext(ctx, 'ALTER TABLE issues ADD COLUMN ${col.name} ${col.definition}');
					if (res.error != null)
						return 'adding issues.${col.name} for migration 0053: ${res.error.text()}';
			}
		}
		return null;
	}

	/** Ensures split target columns exist and are backfilled on `wisp_dependencies` (`migration_repairs.go:536-591`). */
	static function ensureWispDependenciesSplitTargets(ctx:Context, conn:WriteConn):Null<String> {
		switch schemaTableExists(ctx, conn, WISP_DEP_TABLE) {
			case Failure(message):
				return 'checking wisp_dependencies table: $message';
			case Success(false):
				return null;
			case Success(true):
		}
		final cols = [
			{name: "depends_on_issue_id", definition: "VARCHAR(255) NULL"},
			{name: "depends_on_wisp_id", definition: "VARCHAR(255) NULL"},
			{name: "depends_on_external", definition: "VARCHAR(255) NULL"}
		];
		for (col in cols) {
			switch schemaColumnExists(ctx, conn, WISP_DEP_TABLE, col.name) {
				case Failure(message):
					return 'checking wisp_dependencies.${col.name}: $message';
				case Success(true):
				case Success(false):
					final res = conn.execNativeContext(ctx, 'ALTER TABLE wisp_dependencies ADD COLUMN ${col.name} ${col.definition}');
					if (res.error != null)
						return 'adding wisp_dependencies.${col.name} for migration 0053: ${res.error.text()}';
			}
		}
		switch schemaColumnExists(ctx, conn, WISP_DEP_TABLE, "depends_on_id") {
			case Failure(message):
				return 'checking wisp_dependencies.depends_on_id: $message';
			case Success(false):
				return null;
			case Success(true):
		}
		final backfills = [
			"UPDATE wisp_dependencies SET depends_on_external = depends_on_id WHERE depends_on_external IS NULL AND depends_on_id LIKE 'external:%'",
			"UPDATE wisp_dependencies wd JOIN wisps w ON w.id = wd.depends_on_id SET wd.depends_on_wisp_id = wd.depends_on_id WHERE wd.depends_on_wisp_id IS NULL AND wd.depends_on_external IS NULL",
			"UPDATE wisp_dependencies wd JOIN issues i ON i.id = wd.depends_on_id SET wd.depends_on_issue_id = wd.depends_on_id WHERE wd.depends_on_issue_id IS NULL AND wd.depends_on_external IS NULL AND wd.depends_on_wisp_id IS NULL",
			"UPDATE wisp_dependencies SET depends_on_external = depends_on_id WHERE depends_on_external IS NULL AND depends_on_wisp_id IS NULL AND depends_on_issue_id IS NULL"
		];
		for (stmt in backfills) {
			final res = conn.execNativeContext(ctx, stmt);
			if (res.error != null)
				return 'backfilling wisp_dependencies split targets for migration 0053: ${res.error.text()}';
		}
		return null;
	}

	/** Restores `dependencies.id CHAR(36) NOT NULL PRIMARY KEY` (`migration_repairs.go:348-476`). */
	static function ensureDependenciesIDColumn(ctx:Context, conn:WriteConn):Null<String> {
		switch schemaColumnExists(ctx, conn, "dependencies", "id") {
			case Failure(message):
				return 'checking dependencies.id: $message';
			case Success(true):
			case Success(false):
				final res = conn.execNativeContext(ctx, "ALTER TABLE dependencies ADD COLUMN id CHAR(36) NULL");
				if (res.error != null)
					return 'adding dependencies.id for migration 0053: ${res.error.text()}';
		}
		final bfErr = backfillDependenciesID(ctx, conn);
		if (bfErr != null)
			return bfErr;
		return ensureDependenciesIDPrimaryKey(ctx, conn);
	}

	/** Backfills `dependencies.id` for NULL rows using `DerivedRowId.newDependencyId` (`migration_repairs.go:373-423`). */
	static function backfillDependenciesID(ctx:Context, conn:WriteConn):Null<String> {
		final queried = conn.queryNativeContext(ctx,
			"SELECT issue_id, depends_on_issue_id, depends_on_wisp_id, depends_on_external FROM dependencies WHERE id IS NULL");
		if (queried.error != null)
			return 'reading dependencies rows for migration 0053 id backfill: ${queried.error.text()}';
		final rows = queried.rows;
		final edges = new Array<{
			issueId:String,
			dependsOnIssueId:Null<String>,
			dependsOnWispId:Null<String>,
			dependsOnExternal:Null<String>
		}>();
		while (rows.next()) {
			final issueId = new NullString();
			final depIssue = new NullString();
			final depWisp = new NullString();
			final depExt = new NullString();
			final scanErr = rows.scanNative(issueId, depIssue, depWisp, depExt);
			if (scanErr != null) {
				rows.close();
				return 'scanning dependencies row for migration 0053 id backfill: ${scanErr.text()}';
			}
			var dependsOnIssueId:Null<String> = null;
			if (depIssue.valid)
				dependsOnIssueId = depIssue.string;
			var dependsOnWispId:Null<String> = null;
			if (depWisp.valid)
				dependsOnWispId = depWisp.string;
			var dependsOnExternal:Null<String> = null;
			if (depExt.valid)
				dependsOnExternal = depExt.string;
			edges.push({
				issueId: issueId.valid ? issueId.string : "",
				dependsOnIssueId: dependsOnIssueId,
				dependsOnWispId: dependsOnWispId,
				dependsOnExternal: dependsOnExternal
			});
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return 'iterating dependencies rows for migration 0053 id backfill: ${rowErr.text()}';

		for (edge in edges) {
			var target:Null<String> = edge.dependsOnIssueId;
			if (target == null)
				target = edge.dependsOnWispId;
			if (target == null)
				target = edge.dependsOnExternal;
			if (target == null || target == "")
				continue;
			final id = DerivedRowId.newDependencyId(edge.issueId, target);
			final clauses = new Array<String>();
			final args:Array<NativeAny> = [NativeAny.ofString(id), NativeAny.ofString(edge.issueId)];
			final depIssueId = edge.dependsOnIssueId;
			if (depIssueId != null) {
				clauses.push("depends_on_issue_id = ?");
				args.push(NativeAny.ofString(depIssueId));
			} else {
				clauses.push("depends_on_issue_id IS NULL");
			}
			final depWispId = edge.dependsOnWispId;
			if (depWispId != null) {
				clauses.push("depends_on_wisp_id = ?");
				args.push(NativeAny.ofString(depWispId));
			} else {
				clauses.push("depends_on_wisp_id IS NULL");
			}
			final depExtId = edge.dependsOnExternal;
			if (depExtId != null) {
				clauses.push("depends_on_external = ?");
				args.push(NativeAny.ofString(depExtId));
			} else {
				clauses.push("depends_on_external IS NULL");
			}
			final sql = 'UPDATE dependencies SET id = ? WHERE issue_id = ? AND ${clauses.join(" AND ")}';
			final upd = conn.execAnyContext(ctx, sql, ...args);
			if (upd.error != null)
				return 'backfilling dependencies.id for migration 0053: ${upd.error.text()}';
		}
		return null;
	}

	/** Finalizes `dependencies.id` as NOT NULL PRIMARY KEY (`migration_repairs.go:433-476`). */
	static function ensureDependenciesIDPrimaryKey(ctx:Context, conn:WriteConn):Null<String> {
		final remainingNull = switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM dependencies WHERE id IS NULL") {
			case Failure(message):
				return 'counting unbackfilled dependencies.id rows for migration 0053: $message';
			case Success(count):
				count;
		};
		if (remainingNull > 0)
			return
				'migration 0053: $remainingNull dependencies row(s) have no depends_on_issue_id/depends_on_wisp_id/depends_on_external target and cannot be assigned an id (ck_dep_one_target should prevent this); repair manually before retrying';

		switch schemaColumnInPrimaryKey(ctx, conn, "dependencies", "id") {
			case Failure(message):
				return 'checking dependencies.id primary key: $message';
			case Success(true):
				return null;
			case Success(false):
		}

		final modRes = conn.execNativeContext(ctx, "ALTER TABLE dependencies MODIFY COLUMN id CHAR(36) NOT NULL");
		if (modRes.error != null)
			return 'finalizing dependencies.id for migration 0053: ${modRes.error.text()}';

		switch schemaHasPrimaryKey(ctx, conn, "dependencies") {
			case Failure(message):
				return 'checking dependencies for an existing primary key: $message';
			case Success(true):
				final dropRes = conn.execNativeContext(ctx, "ALTER TABLE dependencies DROP PRIMARY KEY");
				if (dropRes.error != null)
					return 'dropping dependencies\' existing primary key for migration 0053: ${dropRes.error.text()}';
			case Success(false):
		}
		final addPk = conn.execNativeContext(ctx, "ALTER TABLE dependencies ADD PRIMARY KEY (id)");
		if (addPk.error != null)
			return 'keying dependencies.id for migration 0053: ${addPk.error.text()}';
		return null;
	}

	/** Pre-0058 7-step resumable forward march for `wisp_dependencies` (`wisp_dep_forward_repair.go:123-482`). */
	static function repairWispDependenciesForwardShape(ctx:Context, conn:WriteConn):Null<String> {
		for (t in [WISP_DEP_TABLE, "wisps", "issues"]) {
			switch schemaTableExists(ctx, conn, t) {
				case Failure(message):
					return 'checking $t for the pre-0058 repair: $message';
				case Success(false):
					return null;
				case Success(true):
			}
		}
		switch wispDepNeedsForwardRepair(ctx, conn) {
			case Failure(message):
				return message;
			case Success(false):
				return null;
			case Success(true):
		}

		final delErr = deleteWispDepRowsRejectedByFinalShape(ctx, conn);
		if (delErr != null)
			return delErr;
		final dropErr = dropWispDepLegacyShape(ctx, conn);
		if (dropErr != null)
			return dropErr;
		final keyErr = ensureWispDepSurrogateKey(ctx, conn);
		if (keyErr != null)
			return keyErr;
		final normErr = normalizeWispDepMultiTargetRows(ctx, conn);
		if (normErr != null)
			return normErr;
		final dedupeErr = dedupeWispDepNaturalIdentity(ctx, conn);
		if (dedupeErr != null)
			return dedupeErr;
		return ensureWispDepFinalKeysAndConstraints(ctx, conn);
	}

	/** Reports whether `wisp_dependencies` needs the pre-0058 forward repair (`wisp_dep_forward_repair.go:178-201`). */
	static function wispDepNeedsForwardRepair(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		switch wispDepHasStoredGeneratedDependsOnID(ctx, conn) {
			case Failure(message):
				return Failure(message);
			case Success(true):
				return Success(true);
			case Success(false):
		}
		switch schemaColumnExists(ctx, conn, WISP_DEP_TABLE, "id") {
			case Failure(message):
				return Failure('checking $WISP_DEP_TABLE.id for the pre-0058 repair: $message');
			case Success(true):
				return wispDepMissingAnyFinalConstraint(ctx, conn);
			case Success(false):
				return Success(true);
		}
	}

	/** Reports whether any of the 4 final constraints is missing on `wisp_dependencies`. */
	static function wispDepMissingAnyFinalConstraint(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		for (c in WISP_DEP_FINAL_CONSTRAINTS) {
			switch schemaConstraintExists(ctx, conn, WISP_DEP_TABLE, c.name) {
				case Failure(message):
					return Failure(message);
				case Success(false):
					return Success(true);
				case Success(true):
			}
		}
		return Success(false);
	}

	/** Inspects `SHOW CREATE TABLE wisp_dependencies` for a STORED generated `depends_on_id` column. */
	static function wispDepHasStoredGeneratedDependsOnID(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		final ddl = switch schemaShowCreateTable(ctx, conn, WISP_DEP_TABLE) {
			case Failure(message):
				return Failure(message);
			case Success(text):
				text;
		};
		for (line in ddl.split("\n")) {
			final trimmed = goTrimSpace(line);
			if (!StringTools.startsWith(trimmed, "`depends_on_id`"))
				continue;
			final upper = trimmed.toUpperCase();
			return Success(upper.indexOf("GENERATED ALWAYS AS") >= 0 && upper.indexOf("STORED") >= 0);
		}
		return Success(false);
	}

	/** Step 1 of pre-0058 repair: deletes FK orphans and zero-target rows. */
	static function deleteWispDepRowsRejectedByFinalShape(ctx:Context, conn:WriteConn):Null<String> {
		final statements = [
			"DELETE wd FROM wisp_dependencies wd LEFT JOIN wisps w ON w.id = wd.issue_id WHERE w.id IS NULL",
			"DELETE wd FROM wisp_dependencies wd LEFT JOIN wisps w ON w.id = wd.depends_on_wisp_id WHERE wd.depends_on_wisp_id IS NOT NULL AND w.id IS NULL",
			"DELETE wd FROM wisp_dependencies wd LEFT JOIN issues i ON i.id = wd.depends_on_issue_id WHERE wd.depends_on_issue_id IS NOT NULL AND i.id IS NULL",
			"DELETE FROM wisp_dependencies WHERE depends_on_issue_id IS NULL AND depends_on_wisp_id IS NULL AND depends_on_external IS NULL"
		];
		for (stmt in statements) {
			final res = conn.execNativeContext(ctx, stmt);
			if (res.error != null)
				return 'deleting wisp_dependencies rows rejected by the final shape: ${res.error.text()}';
		}
		return null;
	}

	/** Step 2 of pre-0058 repair: drops legacy index, foreign keys, PK, and `depends_on_id`. */
	static function dropWispDepLegacyShape(ctx:Context, conn:WriteConn):Null<String> {
		switch schemaIndexExists(ctx, conn, WISP_DEP_TABLE, "idx_wisp_dep_type_target") {
			case Failure(message):
				return message;
			case Success(true):
				final res = conn.execNativeContext(ctx, "ALTER TABLE wisp_dependencies DROP INDEX idx_wisp_dep_type_target");
				if (res.error != null)
					return 'dropping idx_wisp_dep_type_target for the 0058 repair: ${res.error.text()}';
			case Success(false):
		}

		for (c in WISP_DEP_FINAL_CONSTRAINTS) {
			if (!StringTools.startsWith(c.name, "fk_"))
				continue;
			switch schemaConstraintExists(ctx, conn, WISP_DEP_TABLE, c.name) {
				case Failure(message):
					return message;
				case Success(false):
					continue;
				case Success(true):
					final res = conn.execNativeContext(ctx, 'ALTER TABLE wisp_dependencies DROP FOREIGN KEY ${c.name}');
					if (res.error != null)
						return 'dropping ${c.name} for the 0058 repair: ${res.error.text()}';
			}
		}

		switch schemaHasPrimaryKey(ctx, conn, WISP_DEP_TABLE) {
			case Failure(message):
				return message;
			case Success(true):
				final res = conn.execNativeContext(ctx, "ALTER TABLE wisp_dependencies DROP PRIMARY KEY");
				if (res.error != null)
					return 'dropping the wisp_dependencies primary key for the 0058 repair: ${res.error.text()}';
			case Success(false):
		}

		switch schemaColumnExists(ctx, conn, WISP_DEP_TABLE, "depends_on_id") {
			case Failure(message):
				return message;
			case Success(true):
				final res = conn.execNativeContext(ctx, "ALTER TABLE wisp_dependencies DROP COLUMN depends_on_id");
				if (res.error != null)
					return 'dropping wisp_dependencies.depends_on_id for the 0058 repair: ${res.error.text()}';
			case Success(false):
		}
		return null;
	}

	/** Step 3 of pre-0058 repair: adds surrogate `id CHAR(36) NOT NULL DEFAULT (UUID()) PRIMARY KEY FIRST`. */
	static function ensureWispDepSurrogateKey(ctx:Context, conn:WriteConn):Null<String> {
		switch schemaColumnExists(ctx, conn, WISP_DEP_TABLE, "id") {
			case Failure(message):
				return message;
			case Success(false):
				final res = conn.execNativeContext(ctx, "ALTER TABLE wisp_dependencies ADD COLUMN id CHAR(36) NOT NULL DEFAULT (UUID()) PRIMARY KEY FIRST");
				if (res.error != null)
					return 'adding wisp_dependencies.id for the 0058 repair: ${res.error.text()}';
				return null;
			case Success(true):
		}
		switch schemaHasPrimaryKey(ctx, conn, WISP_DEP_TABLE) {
			case Failure(message):
				return message;
			case Success(false):
				final res = conn.execNativeContext(ctx, "ALTER TABLE wisp_dependencies ADD PRIMARY KEY (id)");
				if (res.error != null)
					return 'adding the wisp_dependencies id primary key for the 0058 repair: ${res.error.text()}';
			case Success(true):
		}
		return null;
	}

	/** Step 4 of pre-0058 repair: normalizes multi-target rows with external > wisp > issue precedence. */
	static function normalizeWispDepMultiTargetRows(ctx:Context, conn:WriteConn):Null<String> {
		final statements = [
			"UPDATE wisp_dependencies SET depends_on_wisp_id = NULL, depends_on_issue_id = NULL WHERE depends_on_external IS NOT NULL AND (depends_on_wisp_id IS NOT NULL OR depends_on_issue_id IS NOT NULL)",
			"UPDATE wisp_dependencies SET depends_on_issue_id = NULL WHERE depends_on_external IS NULL AND depends_on_wisp_id IS NOT NULL AND depends_on_issue_id IS NOT NULL"
		];
		for (stmt in statements) {
			final res = conn.execNativeContext(ctx, stmt);
			if (res.error != null)
				return 'normalizing multi-target wisp_dependencies rows for the 0058 repair: ${res.error.text()}';
		}
		return null;
	}

	/** Step 5 of pre-0058 repair: deduplicates rows by natural identity keeping `MIN(id)`. */
	static function dedupeWispDepNaturalIdentity(ctx:Context, conn:WriteConn):Null<String> {
		final sql = "DELETE wd FROM wisp_dependencies wd "
			+ "JOIN ("
			+ "  SELECT MIN(id) AS keep_id, issue_id, depends_on_issue_id, depends_on_wisp_id, depends_on_external "
			+ "  FROM wisp_dependencies "
			+ "  GROUP BY issue_id, depends_on_issue_id, depends_on_wisp_id, depends_on_external "
			+ "  HAVING COUNT(*) > 1"
			+ ") dup "
			+ "  ON wd.issue_id = dup.issue_id "
			+ " AND wd.depends_on_issue_id <=> dup.depends_on_issue_id "
			+ " AND wd.depends_on_wisp_id <=> dup.depends_on_wisp_id "
			+ " AND wd.depends_on_external <=> dup.depends_on_external "
			+ "WHERE wd.id <> dup.keep_id";
		final res = conn.execNativeContext(ctx, sql);
		if (res.error != null)
			return 'deduplicating wisp_dependencies before the 0058 repair: ${res.error.text()}';
		return null;
	}

	/** Steps 6 & 7 of pre-0058 repair: adds final unique keys, secondary indexes, and 4 constraints. */
	static function ensureWispDepFinalKeysAndConstraints(ctx:Context, conn:WriteConn):Null<String> {
		for (k in WISP_DEP_FINAL_KEYS) {
			switch schemaIndexExists(ctx, conn, WISP_DEP_TABLE, k.name) {
				case Failure(message):
					return message;
				case Success(true):
					continue;
				case Success(false):
					final res = conn.execNativeContext(ctx, 'ALTER TABLE wisp_dependencies ${k.definition}');
					if (res.error != null)
						return 'adding ${k.name} for the 0058 repair: ${res.error.text()}';
			}
		}
		for (c in WISP_DEP_FINAL_CONSTRAINTS) {
			switch schemaConstraintExists(ctx, conn, WISP_DEP_TABLE, c.name) {
				case Failure(message):
					return message;
				case Success(true):
					continue;
				case Success(false):
					final res = conn.execNativeContext(ctx, 'ALTER TABLE wisp_dependencies ADD CONSTRAINT ${c.name} ${c.definition}');
					if (res.error != null)
						return 'adding ${c.name} for the 0058 repair: ${res.error.text()}';
			}
		}
		return null;
	}

	// =========================================================================
	// Post-main data backfills & rekeys (custom_types/statuses, depid, rowid)
	// =========================================================================

	/** Checks whether empty `custom_types` or `custom_statuses` need backfill from `config` (`backfill.go:26-84`). */
	static function needsBackfilledCustomStatusesCustomTypes(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		switch needsCustomTypesBackfill(ctx, conn) {
			case Failure(message):
				return Failure('custom_types: $message');
			case Success(true):
				return Success(true);
			case Success(false):
		}
		return switch needsCustomStatusesBackfill(ctx, conn) {
			case Failure(message): Failure('custom_statuses: $message');
			case Success(v): Success(v);
		};
	}

	/** Reports whether `custom_types` is empty while `config['types.custom']` holds entries. */
	static function needsCustomTypesBackfill(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM custom_types") {
			case Failure(message):
				return Failure(message);
			case Success(count) if (count > 0):
				return Success(false);
			case Success(_):
		}
		return switch queryOptionalString(ctx, conn, "SELECT `value` FROM config WHERE `key` = 'types.custom'") {
			case Failure(message): Failure(message);
			case Success(null): Success(false);
			case Success(value): Success(parseTypesConfigValue(value).length > 0);
		};
	}

	/** Reports whether `custom_statuses` is empty while `config['status.custom']` holds entries. */
	static function needsCustomStatusesBackfill(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM custom_statuses") {
			case Failure(message):
				return Failure(message);
			case Success(count) if (count > 0):
				return Success(false);
			case Success(_):
		}
		return switch queryOptionalString(ctx, conn, "SELECT `value` FROM config WHERE `key` = 'status.custom'") {
			case Failure(message): Failure(message);
			case Success(null): Success(false);
			case Success(value):
				if (goTrimSpace(value) == "")
					return Success(false);
				final parsed = parseCustomStatusConfig(value);
				Success(parsed != null && parsed.length > 0);
		};
	}

	/** Populates empty `custom_types` and `custom_statuses` from `config` (`backfill.go:14-24, 86-158`). */
	static function ensureBackfilledCustomStatusesCustomTypes(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		final typesWrote = switch backfillCustomTypes(ctx, conn) {
			case Failure(message):
				return Failure('backfill custom_types: $message');
			case Success(w):
				w;
		};
		final statusesWrote = switch backfillCustomStatuses(ctx, conn) {
			case Failure(message):
				return Failure('backfill custom_statuses: $message');
			case Success(w):
				w;
		};
		return Success(typesWrote || statusesWrote);
	}

	/** Copies `config['types.custom']` entries into an empty `custom_types` table. */
	static function backfillCustomTypes(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM custom_types") {
			case Failure(message):
				return Failure(message);
			case Success(count) if (count > 0):
				return Success(false);
			case Success(_):
		}
		final value = switch queryOptionalString(ctx, conn, "SELECT `value` FROM config WHERE `key` = 'types.custom'") {
			case Failure(message):
				return Failure(message);
			case Success(null) | Success(""):
				return Success(false);
			case Success(v):
				v;
		};
		var wrote = false;
		for (name in parseTypesConfigValue(value)) {
			final res = conn.execNativeContext(ctx, "INSERT IGNORE INTO custom_types (name) VALUES (?)", name);
			if (res.error != null)
				return Failure('inserting type "$name": ${res.error.text()}');
			final aff = res.result.rowsAffected();
			if (aff.error == null && StrconvPkg.formatInt(aff.value, 10) != "0")
				wrote = true;
		}
		return Success(wrote);
	}

	/** Copies valid `config['status.custom']` entries into an empty `custom_statuses` table. */
	static function backfillCustomStatuses(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM custom_statuses") {
			case Failure(message):
				return Failure(message);
			case Success(count) if (count > 0):
				return Success(false);
			case Success(_):
		}
		final value = switch queryOptionalString(ctx, conn, "SELECT `value` FROM config WHERE `key` = 'status.custom'") {
			case Failure(message):
				return Failure(message);
			case Success(null) | Success(""):
				return Success(false);
			case Success(v):
				v;
		};
		final parsed = parseCustomStatusConfig(value);
		if (parsed == null) {
			LogPkg.print('schema: skipping invalid status.custom entries: $value');
			return Success(false);
		}
		var wrote = false;
		for (s in parsed) {
			final res = conn.execNativeContext(ctx, "INSERT IGNORE INTO custom_statuses (name, category) VALUES (?, ?)", s.name, s.category);
			if (res.error != null)
				return Failure('inserting status "${s.name}": ${res.error.text()}');
			final aff = res.result.rowsAffected();
			if (aff.error == null && StrconvPkg.formatInt(aff.value, 10) != "0")
				wrote = true;
		}
		return Success(wrote);
	}

	/** Rewrites non-deterministic dependency IDs to `DerivedRowId.newDependencyId` (`dep_id_backfill.go:29-94`). */
	static function rekeyDependencyIDs(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		final wroteDeps = switch rekeyDependencyTable(ctx, conn, "dependencies") {
			case Failure(message):
				return Failure('dependencies: $message');
			case Success(w):
				w;
		};
		final wroteWisp = switch rekeyDependencyTable(ctx, conn, WISP_DEP_TABLE) {
			case Failure(message):
				return Failure('wisp_dependencies: $message');
			case Success(w):
				w;
		};
		return Success(wroteDeps || wroteWisp);
	}

	/** Rewrites non-deterministic `id` rows in one dependency table to `DerivedRowId.newDependencyId`. */
	static function rekeyDependencyTable(ctx:Context, conn:WriteConn, table:String):StoreResult<Bool> {
		switch schemaColumnExists(ctx, conn, table, "id") {
			case Failure(message):
				return Failure(message);
			case Success(false):
				return Success(false);
			case Success(true):
		}
		final queried = conn.queryNativeContext(ctx, 'SELECT id, issue_id, COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external) FROM $table');
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final todo = new Array<{oldId:String, newId:String}>();
		while (rows.next()) {
			final id = new NullString();
			final issueId = new NullString();
			final target = new NullString();
			final scanErr = rows.scanNative(id, issueId, target);
			if (scanErr != null) {
				rows.close();
				return Failure(scanErr.text());
			}
			if (!target.valid)
				continue;
			final curId = id.valid ? id.string : "";
			final curIssue = issueId.valid ? issueId.string : "";
			final want = DerivedRowId.newDependencyId(curIssue, target.string);
			if (want != curId)
				todo.push({oldId: curId, newId: want});
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return Failure(rowErr.text());
		for (r in todo) {
			final upd = conn.execNativeContext(ctx, 'UPDATE $table SET id = ? WHERE id = ?', r.newId, r.oldId);
			if (upd.error != null)
				return Failure('re-key id ${r.oldId} -> ${r.newId}: ${upd.error.text()}');
		}
		return Success(todo.length > 0);
	}

	/** Reports whether any aux-rekey crash sentinel exists in `local_metadata` (`aux_row_id_backfill.go:88-112`). */
	static function anyAuxRekeyResumePending(ctx:Context, conn:WriteConn):StoreResult<Bool> {
		switch schemaTableExists(ctx, conn, "local_metadata") {
			case Failure(message):
				return Failure(message);
			case Success(false):
				return Success(false);
			case Success(true):
		}
		return switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM local_metadata WHERE `key` IN (?, ?)",
			NativeAny.ofString(AUX_REKEY_PASSES[0].sentinelKey), NativeAny.ofString(AUX_REKEY_PASSES[1].sentinelKey)) {
			case Failure(message): Failure(message);
			case Success(count): Success(count > 0);
		};
	}

	/** Reports whether `local_metadata` contains an unfinished aux-rekey sentinel `sentinelKey`. */
	static function auxRekeyResumePending(ctx:Context, conn:WriteConn, sentinelKey:String):StoreResult<Bool> {
		switch schemaTableExists(ctx, conn, "local_metadata") {
			case Failure(message):
				return Failure(message);
			case Success(false):
				return Success(false);
			case Success(true):
		}
		return switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM local_metadata WHERE `key` = ?", NativeAny.ofString(sentinelKey)) {
			case Failure(message): Failure(message);
			case Success(count): Success(count > 0);
		};
	}

	/** Runs both aux-table row-id convergence passes (9/51 and 18/61) (`aux_row_id_backfill.go:204-262`). */
	static function rekeyAuxRowIDsAllPasses(ctx:Context, conn:WriteConn, mainVersionBefore:Int):StoreResult<Bool> {
		final pending = switch pendingVersionsOf(ctx, conn, "ignored_schema_migrations", IGNORED_SENTINEL_TABLES, IGNORED_MIGRATIONS) {
			case Failure(message):
				return Failure('reading pending ignored migrations: $message');
			case Success(list):
				list;
		};
		var wrote = false;
		for (pass in AUX_REKEY_PASSES) {
			final passWrote = switch rekeyAuxRowIDsPending(ctx, conn, mainVersionBefore, pass, pending) {
				case Failure(message):
					return Failure(message);
				case Success(w):
					w;
			};
			wrote = wrote || passWrote;
		}
		return Success(wrote);
	}

	/** Executes one aux-table row-id convergence pass when its marker migration is still pending. */
	static function rekeyAuxRowIDsPending(ctx:Context, conn:WriteConn, mainVersionBefore:Int, pass:AuxRekeyPass, pending:Array<Int>):StoreResult<Bool> {
		var markerPending = false;
		for (v in pending) {
			if (v == pass.markerVersion) {
				markerPending = true;
				break;
			}
		}
		if (!markerPending)
			return Success(false);

		final resume = switch auxRekeyResumePending(ctx, conn, pass.sentinelKey) {
			case Failure(message):
				return Failure('reading aux rekey sentinel: $message');
			case Success(v):
				v;
		};
		if (mainVersionBefore >= pass.shippedMainVersion && !resume)
			return Success(false);

		final ensureLocal = conn.execNativeContext(ctx,
			"CREATE TABLE IF NOT EXISTS local_metadata (`key` VARCHAR(255) PRIMARY KEY, value TEXT NOT NULL DEFAULT '')");
		if (ensureLocal.error != null)
			return Failure('recording aux rekey sentinel: ensuring local_metadata: ${ensureLocal.error.text()}');
		final setSent = conn.execNativeContext(ctx, "REPLACE INTO local_metadata (`key`, value) VALUES (?, '1')", pass.sentinelKey);
		if (setSent.error != null)
			return Failure('recording aux rekey sentinel: ${setSent.error.text()}');

		var wrote = false;
		for (t in AUX_REKEY_TABLES) {
			final tableWrote = switch rekeyAuxRowTable(ctx, conn, t) {
				case Failure(message):
					return Failure('${t.name}: $message');
				case Success(w):
					w;
			};
			wrote = wrote || tableWrote;
		}
		final clearSent = conn.execNativeContext(ctx, "DELETE FROM local_metadata WHERE `key` = ?", pass.sentinelKey);
		if (clearSent.error != null)
			return Failure('clearing aux rekey sentinel: ${clearSent.error.text()}');
		return Success(wrote);
	}

	/** Re-derives primary keys for one auxiliary table deterministically (`aux_row_id_backfill.go:272-353`). */
	static function rekeyAuxRowTable(ctx:Context, conn:WriteConn, table:AuxRekeyTable):StoreResult<Bool> {
		switch schemaColumnExists(ctx, conn, table.name, "id") {
			case Failure(message):
				return Failure(message);
			case Success(false):
				return Success(false);
			case Success(true):
		}
		final queried = conn.queryNativeContext(ctx, 'SELECT id, ${table.columns} FROM ${table.name}');
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final groups = new Map<String, Array<String>>();
		while (rows.next()) {
			final idCell = new NullString();
			final fieldCells = [for (_ in 0...table.fieldCount) new NullString()];
			final dests:Array<ScanDestination> = [idCell];
			for (cell in fieldCells)
				dests.push(cell);
			final scanErr = rows.scanTyped(...dests);
			if (scanErr != null) {
				rows.close();
				return Failure(scanErr.text());
			}
			final fields = new Array<Null<String>>();
			for (cell in fieldCells) {
				var value:Null<String> = null;
				if (cell.valid)
					value = cell.string;
				fields.push(value);
			}
			final digest = DerivedRowId.digest(fields);
			var list = groups.get(digest);
			if (list == null) {
				list = [];
				groups.set(digest, list);
			}
			list.push(idCell.valid ? idCell.string : "");
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return Failure(rowErr.text());

		final todo = new Array<{oldId:String, newId:String}>();
		for (digest in groups.keys()) {
			final ids = groups.get(digest);
			if (ids == null)
				continue;
			final targets = new Array<String>();
			final targetSet = new Map<String, Bool>();
			for (i in 0...ids.length) {
				final target = DerivedRowId.newId(table.name, i, digest);
				targets.push(target);
				targetSet.set(target, true);
			}
			final held = new Map<String, Bool>();
			final free = new Array<String>();
			for (id in ids) {
				if (targetSet.exists(id))
					held.set(id, true);
				else
					free.push(id);
			}
			if (free.length == 0)
				continue;
			free.sort(compareUtf8);
			var freeIdx = 0;
			for (target in targets) {
				if (held.exists(target))
					continue;
				todo.push({oldId: free[freeIdx], newId: target});
				freeIdx++;
			}
		}
		todo.sort((a, b) -> compareUtf8(a.oldId, b.oldId));

		for (r in todo) {
			final upd = conn.execNativeContext(ctx, 'UPDATE ${table.name} SET id = ? WHERE id = ?', r.newId, r.oldId);
			if (upd.error != null)
				return Failure('re-key id ${r.oldId} -> ${r.newId}: ${upd.error.text()}');
		}
		return Success(todo.length > 0);
	}

	// =========================================================================
	// Dirty-table guards, diff signatures, staging, and cursor helpers
	// =========================================================================

	/** Reads dirty tables from `dolt_status`, mapping table name -> whether any row is staged (`schema.go:943-978`). */
	static function dirtyTables(ctx:Context, conn:WriteConn, excludeIgnored:Bool):StoreResult<Map<String, Bool>> {
		final query = excludeIgnored ? "SELECT s.table_name, s.staged FROM dolt_status s WHERE NOT EXISTS ("
			+ "SELECT 1 FROM dolt_ignore di WHERE di.ignored = 1 AND s.table_name LIKE di.pattern)" : "SELECT s.table_name, s.staged FROM dolt_status s";
		final queried = conn.queryNativeContext(ctx, query);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final tables = new Map<String, Bool>();
		while (rows.next()) {
			final name = new NullString();
			final staged = go.NativePointer.of(false);
			final scanErr = rows.scanNative(name, staged);
			if (scanErr != null) {
				rows.close();
				return Failure(scanErr.text());
			}
			if (name.valid && name.string != "") {
				final prev = tables.get(name.string) == true;
				tables.set(name.string, prev || staged.get());
			}
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return Failure(rowErr.text());
		return Success(tables);
	}

	/** Non-ignored dirty tables minus the two schema cursor tables (`schema.go:678-686`). */
	static function committableDirtyTables(ctx:Context, conn:WriteConn):StoreResult<Map<String, Bool>> {
		return switch dirtyTables(ctx, conn, true) {
			case Failure(message):
				Failure(message);
			case Success(tables):
				tables.remove("schema_migrations");
				tables.remove("ignored_schema_migrations");
				Success(tables);
		};
	}

	/** Unstages pre-existing staged tables via `CALL DOLT_RESET(?)` (`schema.go:699-710`). */
	static function unstagePreExistingTables(ctx:Context, conn:WriteConn, tables:Map<String, Bool>):Null<String> {
		final staged = new Array<String>();
		for (table in tables.keys()) {
			if (tables.get(table) == true)
				staged.push(table);
		}
		staged.sort(compareUtf8);
		if (staged.length > 0)
			LogPkg.print('schema migration unstaging pre-existing staged tables: ${staged.join(", ")}');
		for (table in staged) {
			if (!MigrateRules.isValidDoltStatusTableName(table))
				return 'dolt reset: unsafe dolt status table name "$table"';
			final resetErr = drainCall(ctx, conn, "CALL DOLT_RESET(?)", NativeAny.ofString(table));
			if (resetErr != null)
				return 'dolt reset $table: $resetErr';
		}
		return null;
	}

	/** Unstages any staged `dolt_ignore`d tables (`schema.go:712-718, 913-941`). */
	static function unstageIgnoredTables(ctx:Context, conn:WriteConn):Null<String> {
		final query = "SELECT s.table_name, s.staged FROM dolt_status s WHERE EXISTS ("
			+ "SELECT 1 FROM dolt_ignore di WHERE di.ignored = 1 AND s.table_name LIKE di.pattern)";
		final queried = conn.queryNativeContext(ctx, query);
		if (queried.error != null)
			return queried.error.text();
		final rows = queried.rows;
		final tables = new Map<String, Bool>();
		while (rows.next()) {
			final name = new NullString();
			final staged = go.NativePointer.of(false);
			final scanErr = rows.scanNative(name, staged);
			if (scanErr != null) {
				rows.close();
				return scanErr.text();
			}
			if (name.valid && name.string != "") {
				final prev = tables.get(name.string) == true;
				tables.set(name.string, prev || staged.get());
			}
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return rowErr.text();
		return unstagePreExistingTables(ctx, conn, tables);
	}

	/** Computes dirty tables touched by pending migrations in one lane (`schema.go:1198-1231`). */
	static function pendingMigrationDirtyTables(ctx:Context, conn:WriteConn, cursorTable:String, sentinels:Array<String>,
			migrations:Array<EmbeddedSchemaMigration>, dirtyBefore:Map<String, Bool>):StoreResult<Array<String>> {
		final dirtyNames = sortedKeys(dirtyBefore);
		if (dirtyNames.length == 0)
			return Success([]);
		final current = switch readCursorVersion(ctx, conn, cursorTable, sentinels) {
			case Failure(message):
				return Failure(message);
			case Success(v):
				v;
		};
		final entries:Array<MigrationSqlEntry> = [for (m in migrations) {version: m.version, sql: m.sql}];
		return Success(MigrateRules.pendingDirtyTablesForMigrations(entries, current, dirtyNames));
	}

	/** Captures SHA-256 diff signatures for all pre-existing dirty tables (`schema.go:720-731`). */
	static function dirtyTableSignatures(ctx:Context, conn:WriteConn, tables:Map<String, Bool>):StoreResult<Map<String, String>> {
		final signatures = new Map<String, String>();
		for (table in sortedKeys(tables)) {
			switch dirtyTableSignature(ctx, conn, table) {
				case Failure(message):
					return Failure('$table: $message');
				case Success(sig):
					signatures.set(table, sig);
			}
		}
		return Success(signatures);
	}

	/** Compares current dirty-table diff signatures against pre-migration snapshots (`schema.go:733-746`). */
	static function changedDirtyTableSignatures(ctx:Context, conn:WriteConn, before:Map<String, String>):StoreResult<Array<String>> {
		final changed = new Array<String>();
		final names = [for (k in before.keys()) k];
		names.sort(compareUtf8);
		for (table in names) {
			switch dirtyTableSignature(ctx, conn, table) {
				case Failure(message):
					return Failure('$table: $message');
				case Success(sig):
					if (sig != before.get(table))
						changed.push(table);
			}
		}
		return Success(changed);
	}

	/** Hashes `SELECT * FROM dolt_diff('HEAD', 'WORKING', '<table>')` ignoring commit metadata columns (`schema.go:766-842`). */
	static function dirtyTableSignature(ctx:Context, conn:WriteConn, table:String):StoreResult<String> {
		if (!MigrateRules.isValidDoltStatusTableName(table))
			return Failure('unsafe dolt status table name "$table"');
		final queried = conn.queryNativeContext(ctx, "SELECT * FROM dolt_diff('HEAD', 'WORKING', " + MigrateRules.sqlStringLiteral(table) + ")");
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final colRes = rows.columnsNative();
		if (colRes.error != null) {
			rows.close();
			return Failure(colRes.error.text());
		}
		final cols = [for (i in 0...colRes.columns.length) colRes.columns[i]];
		final rowSignatures = new Array<String>();
		while (rows.next()) {
			final cells = [for (_ in 0...cols.length) new NullString()];
			final dests:Array<ScanDestination> = [for (c in cells) c];
			final scanErr = rows.scanTyped(...dests);
			if (scanErr != null) {
				rows.close();
				return Failure(scanErr.text());
			}
			final rowBuf = new StringBuf();
			for (i in 0...cols.length) {
				final colName = cols[i];
				if (MigrateRules.isDiffMetadataColumn(colName))
					continue;
				rowBuf.add(colName);
				rowBuf.add("=");
				final cell = cells[i];
				rowBuf.add(cell.valid ? cell.string : "<nil>");
				rowBuf.addChar(0);
			}
			rowSignatures.push(rowBuf.toString());
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return Failure(rowErr.text());

		rowSignatures.sort(compareUtf8);
		final hashBuf = new BytesBuffer();
		for (row in rowSignatures) {
			hashBuf.add(Bytes.ofString(row));
			hashBuf.addByte(0xff);
		}
		return Success(Sha256.make(hashBuf.getBytes()).toHex());
	}

	/** Stages non-ignored newly-dirtied and committable tables excluding `dirtyBefore` (`schema.go:844-911`). */
	static function stageSchemaTables(ctx:Context, conn:WriteConn, dirtyBefore:Map<String, Bool>):StoreResult<Bool> {
		final dirtyAfter = switch dirtyTables(ctx, conn, true) {
			case Failure(message):
				return Failure(message);
			case Success(map):
				map;
		};
		final tableSet = new Map<String, Bool>();
		for (table in dirtyAfter.keys()) {
			if (!dirtyBefore.exists(table))
				tableSet.set(table, true);
		}
		final baseQuery = "SELECT t.TABLE_NAME FROM INFORMATION_SCHEMA.TABLES t "
			+ "WHERE t.TABLE_SCHEMA = DATABASE() AND t.TABLE_TYPE = 'BASE TABLE' "
			+ "AND NOT EXISTS (SELECT 1 FROM dolt_ignore di WHERE di.ignored = 1 AND t.TABLE_NAME LIKE di.pattern)";
		final queried = conn.queryNativeContext(ctx, baseQuery);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		while (rows.next()) {
			final name = new NullString();
			final scanErr = rows.scanNative(name);
			if (scanErr != null) {
				rows.close();
				return Failure(scanErr.text());
			}
			if (name.valid && name.string != "" && !dirtyBefore.exists(name.string))
				tableSet.set(name.string, true);
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return Failure(rowErr.text());

		final tables = sortedKeys(tableSet);
		for (table in tables) {
			if (!MigrateRules.isValidDoltStatusTableName(table))
				return Failure('dolt add: unsafe dolt status table name "$table"');
			final addErr = drainCall(ctx, conn, "CALL DOLT_ADD('-f', ?)", NativeAny.ofString(table));
			if (addErr != null)
				return Failure('dolt add $table: $addErr');
		}
		return Success(tables.length > 0);
	}

	/** Checks `SHOW COLUMNS FROM <table> LIKE 'content_hash'` (`schema.go:1000-1038`). */
	static function hasContentHashColumn(ctx:Context, conn:WriteConn, cursorTable:String):StoreResult<Bool> {
		final queried = conn.queryNativeContext(ctx, 'SHOW COLUMNS FROM $cursorTable LIKE \'content_hash\'');
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return Success(false);
			return Failure('checking $cursorTable.content_hash: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final colRes = rows.columnsNative();
		if (colRes.error != null) {
			rows.close();
			return Failure('checking $cursorTable.content_hash: ${colRes.error.text()}');
		}
		final colCount = colRes.columns.length;
		while (rows.next()) {
			final cells = [for (_ in 0...colCount) new NullString()];
			final dests:Array<ScanDestination> = [for (c in cells) c];
			final scanErr = rows.scanTyped(...dests);
			if (scanErr != null) {
				rows.close();
				return Failure('checking $cursorTable.content_hash: ${scanErr.text()}');
			}
			if (cells.length > 0 && cells[0].valid && cells[0].string == "content_hash") {
				rows.close();
				return Success(true);
			}
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return Failure('checking $cursorTable.content_hash: ${rowErr.text()}');
		return Success(false);
	}

	/** Adds `content_hash CHAR(64)` to `cursorTable` if missing (`schema.go:1049-1062`). */
	static function ensureContentHashColumn(ctx:Context, conn:WriteConn, cursorTable:String):StoreResult<Bool> {
		switch hasContentHashColumn(ctx, conn, cursorTable) {
			case Failure(message):
				return Failure(message);
			case Success(true):
				return Success(false);
			case Success(false):
		}
		final alterRes = conn.execNativeContext(ctx, 'ALTER TABLE $cursorTable ADD COLUMN content_hash CHAR(64)');
		if (alterRes.error != null)
			return Failure('adding $cursorTable.content_hash: ${alterRes.error.text()}');
		return Success(true);
	}

	/** Reads `MAX(version)` from `cursorTable`, returning 0 when absent or contradicted by missing sentinels (`schema.go:1114-1167`). */
	static function readCursorVersion(ctx:Context, conn:WriteConn, cursorTable:String, sentinels:Array<String>):StoreResult<Int> {
		final queried = conn.queryNativeContext(ctx, 'SELECT COALESCE(MAX(version), 0) FROM $cursorTable');
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return Success(0);
			return Failure('reading $cursorTable version: ${queried.error.text()}');
		}
		final rows = queried.rows;
		var current = 0;
		if (rows.next()) {
			final val = go.NativePointer.of(0);
			final scanErr = rows.scanNative(val);
			rows.close();
			if (scanErr != null)
				return Failure('reading $cursorTable version: ${scanErr.text()}');
			current = val.get();
		} else {
			final rowErr = rows.errNative();
			rows.close();
			if (rowErr != null)
				return Failure('reading $cursorTable version: ${rowErr.text()}');
		}
		if (current == 0)
			return Success(0);
		for (sentinel in sentinels) {
			switch schemaTableExists(ctx, conn, sentinel) {
				case Failure(message):
					return Failure('checking $cursorTable sentinel table $sentinel: $message');
				case Success(false):
					return Success(0);
				case Success(true):
			}
		}
		return Success(current);
	}

	/** Lists all versions in `migrations` greater than `cursorTable`'s current version. */
	static function pendingVersionsOf(ctx:Context, conn:WriteConn, cursorTable:String, sentinels:Array<String>,
			migrations:Array<EmbeddedSchemaMigration>):StoreResult<Array<Int>> {
		final current = switch readCursorVersion(ctx, conn, cursorTable, sentinels) {
			case Failure(message):
				return Failure(message);
			case Success(v):
				v;
		};
		final pending = new Array<Int>();
		for (m in migrations) {
			if (m.version > current)
				pending.push(m.version);
		}
		return Success(pending);
	}

	// =========================================================================
	// INFORMATION_SCHEMA and scalar helpers
	// =========================================================================

	/** Reports whether `table` exists in the active SQL database. */
	static function schemaTableExists(ctx:Context, conn:WriteConn, table:String):StoreResult<Bool> {
		return switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?",
			NativeAny.ofString(table)) {
			case Failure(message): Failure(message);
			case Success(count): Success(count > 0);
		};
	}

	/** Reports whether `column` exists on `table` in the active SQL database. */
	static function schemaColumnExists(ctx:Context, conn:WriteConn, table:String, column:String):StoreResult<Bool> {
		return switch querySingleInt(ctx, conn,
			"SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ?",
			NativeAny.ofString(table), NativeAny.ofString(column)) {
			case Failure(message): Failure(message);
			case Success(count): Success(count > 0);
		};
	}

	/** Reports whether `table` defines a `PRIMARY KEY` constraint. */
	static function schemaHasPrimaryKey(ctx:Context, conn:WriteConn, table:String):StoreResult<Bool> {
		return switch querySingleInt(ctx, conn,
			"SELECT COUNT(*) FROM INFORMATION_SCHEMA.TABLE_CONSTRAINTS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND CONSTRAINT_TYPE = 'PRIMARY KEY'",
			NativeAny.ofString(table)) {
			case Failure(message): Failure(message);
			case Success(count): Success(count > 0);
		};
	}

	/** Reports whether index `index` exists on `table`. */
	static function schemaIndexExists(ctx:Context, conn:WriteConn, table:String, index:String):StoreResult<Bool> {
		return switch querySingleInt(ctx, conn,
			"SELECT COUNT(*) FROM INFORMATION_SCHEMA.STATISTICS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND INDEX_NAME = ?",
			NativeAny.ofString(table), NativeAny.ofString(index)) {
			case Failure(message): Failure('checking index $index on $table: $message');
			case Success(count): Success(count > 0);
		};
	}

	/** Reports whether table constraint `constraint` exists on `table`. */
	static function schemaConstraintExists(ctx:Context, conn:WriteConn, table:String, constraint:String):StoreResult<Bool> {
		return switch querySingleInt(ctx, conn,
			"SELECT COUNT(*) FROM INFORMATION_SCHEMA.TABLE_CONSTRAINTS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND CONSTRAINT_NAME = ?",
			NativeAny.ofString(table), NativeAny.ofString(constraint)) {
			case Failure(message): Failure('checking constraint $constraint on $table: $message');
			case Success(count): Success(count > 0);
		};
	}

	/** Reports whether `column` participates in the `PRIMARY` key of `table`. */
	static function schemaColumnInPrimaryKey(ctx:Context, conn:WriteConn, table:String, column:String):StoreResult<Bool> {
		return switch querySingleInt(ctx, conn,
			"SELECT COUNT(*) FROM INFORMATION_SCHEMA.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = ? AND CONSTRAINT_NAME = 'PRIMARY'",
			NativeAny.ofString(table), NativeAny.ofString(column)) {
			case Failure(message): Failure(message);
			case Success(count): Success(count > 0);
		};
	}

	/** Returns the `SHOW CREATE TABLE` DDL statement for `table`. */
	static function schemaShowCreateTable(ctx:Context, conn:WriteConn, table:String):StoreResult<String> {
		final queried = conn.queryNativeContext(ctx, 'SHOW CREATE TABLE `$table`');
		if (queried.error != null)
			return Failure('reading SHOW CREATE TABLE $table: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.close();
			return Failure('reading SHOW CREATE TABLE $table: ${rowErr != null ? rowErr.text() : "sql: no rows in result set"}');
		}
		final nameCell = new NullString();
		final ddlCell = new NullString();
		final scanErr = rows.scanNative(nameCell, ddlCell);
		rows.close();
		if (scanErr != null)
			return Failure('reading SHOW CREATE TABLE $table: ${scanErr.text()}');
		return Success(ddlCell.valid ? ddlCell.string : "");
	}

	/** Reads an optional single string cell, returning `Success(null)` when no row matches. */
	static function queryOptionalString(ctx:Context, conn:WriteConn, query:String):StoreResult<Null<String>> {
		final queried = conn.queryAnyContext(ctx, query);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.close();
			return rowErr != null ? Failure(rowErr.text()) : Success(null);
		}
		final cell = new NullString();
		final scanErr = rows.scanTyped(cell);
		rows.close();
		if (scanErr != null)
			return Failure(scanErr.text());
		return Success(cell.valid ? cell.string : "");
	}

	/** Counts main-lane migrations with version strictly greater than `current`. */
	static function countPendingMain(current:Int):Int {
		var pending = 0;
		for (m in MAIN_MIGRATIONS)
			if (m.version > current)
				pending++;
		return pending;
	}

	/** Returns the highest version number in an ordered migration list, or `0` if empty. */
	static function latestVersionOf(migrations:Array<EmbeddedSchemaMigration>):Int {
		return migrations.length > 0 ? migrations[migrations.length - 1].version : 0;
	}

	/** Returns keys from `map` sorted in lexicographic UTF-8 code-unit order. */
	static function sortedKeys<T>(map:Map<String, T>):Array<String> {
		final keys = [for (k in map.keys()) k];
		keys.sort(compareUtf8);
		return keys;
	}

	/** Lexicographic UTF-8 string comparator (`-1`, `0`, `1`). */
	static function compareUtf8(left:String, right:String):Int {
		return left < right ? -1 : left > right ? 1 : 0;
	}

	/** Reports whether `table` matches a canonical `dolt_ignore` pattern seeded for `mainVersion`. */
	static function matchesSeededDoltIgnorePattern(table:String, mainVersion:Int):Bool {
		for (pattern in DOLT_IGNORE_PATTERNS) {
			if (matchesSqlLikePrefixPattern(table, pattern))
				return true;
		}
		for (gated in VERSION_GATED_DOLT_IGNORE_PATTERNS) {
			if (mainVersion >= gated.minMainVersion && matchesSqlLikePrefixPattern(table, gated.pattern))
				return true;
		}
		return false;
	}

	/** Matches an exact table name or trailing-`%` prefix pattern from `DOLT_IGNORE_PATTERNS`. */
	static function matchesSqlLikePrefixPattern(table:String, pattern:String):Bool {
		if (StringTools.endsWith(pattern, "%"))
			return StringTools.startsWith(table, pattern.substr(0, pattern.length - 1));
		return table == pattern;
	}

	/** Validates that a Dolt ref contains only safe ASCII ref characters, rejects leading `-` and `..`, and fits within 128 bytes. */
	public static function isValidRef(ref:String):Bool {
		if (ref == "" || Bytes.ofString(ref).length > 128)
			return false;
		if (StringTools.startsWith(ref, "-") || ref.indexOf("..") >= 0)
			return false;
		for (i in 0...ref.length) {
			final c = ref.charCodeAt(i);
			final ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code
				|| c == ".".code || c == "/".code || c == "-".code;
			if (!ok)
				return false;
		}
		return true;
	}

	/** Zero-pads an integer migration version to 4 digits (`%04d`). */
	static function padVersion4(version:Int):String {
		return StringTools.lpad(Std.string(version), "0", 4);
	}

	/** Formats a non-negative duration in seconds with one decimal place (`%.1f`). */
	static function formatTenths(seconds:Float):String {
		final clamped = seconds < 0.0 ? 0.0 : seconds;
		final tenths = Math.round(clamped * 10.0);
		final whole = Std.int(tenths / 10);
		final frac = tenths % 10;
		return '$whole.$frac';
	}

	/** Reports whether standard error is connected to an interactive terminal. */
	static function isStderrTerminal():Bool {
		return OsPkg.stderr != null && TermPkg.isTerminal(go.NativeUintptr.toInt(OsPkg.stderr.fd()));
	}

	/** Writes raw progress text directly to standard error. */
	static function writeStderrRaw(text:String):Void {
		if (OsPkg.stderr != null)
			OsPkg.stderr.writeString(text);
	}

	/** Builds the unbounded exponential backoff policy used when opening embedded Dolt. */
	static function openRetryPolicy():ExponentialBackOff {
		final policy = BackoffPkg.newExponentialBackOff();
		policy.maxElapsedTime = constantDuration("0s");
		policy.maxInterval = constantDuration("5s");
		return policy;
	}

	/** Parses a fixed Go duration literal such as `"0s"` or `"5s"`. */
	static function constantDuration(text:String):Duration {
		return TimePkg.parseDuration(text).value1;
	}
}

/** `RemoteGateReads` backed directly by a pinned `WriteConn` inside `SchemaMigrationEngine`. */
@:goBuildConstraint("cgo")
@:goNative
private final class ConnRemoteGateReads implements RemoteGateReads {
	final ctx:Context;
	final conn:WriteConn;

	/** Creates a `RemoteGateReads` adapter over pinned connection `conn`. */
	public function new(ctx:Context, conn:WriteConn) {
		this.ctx = ctx;
		this.conn = conn;
	}

	/** Returns the number of configured rows in `dolt_remotes`. */
	public function remoteCount():RemoteGateRead<Int> {
		final queried = conn.queryNativeContext(ctx, "SELECT COUNT(*) FROM dolt_remotes");
		if (queried.error != null)
			return isTableNotExist(queried.error) ? GateValue(0) : GateError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.close();
			if (rowErr != null)
				return isTableNotExist(rowErr) ? GateValue(0) : GateError(rowErr.text());
			return GateError("sql: no rows in result set");
		}
		final count = go.NativePointer.of(0);
		final scanErr = rows.scanNative(count);
		rows.close();
		if (scanErr != null)
			return isTableNotExist(scanErr) ? GateValue(0) : GateError(scanErr.text());
		return GateValue(count.get());
	}

	/** Reads `(version, content_hash)` rows from the working `schema_migrations` table. */
	public function contentHashes():RemoteGateRead<Array<MigrationContentHash>> {
		return readHashes("SELECT version, content_hash FROM schema_migrations");
	}

	/** Returns the active Dolt branch name, or `null` on query failure. */
	public function activeBranch():Null<String> {
		final queried = conn.queryNativeContext(ctx, "SELECT active_branch()");
		if (queried.error != null)
			return null;
		final rows = queried.rows;
		final branch = new NullString();
		final found = rows.next() && rows.scanNative(branch) == null;
		rows.close();
		if (found && branch.valid)
			return branch.string;
		return null;
	}

	/** Reports whether `schema_migrations` exists at Dolt ref `ref`. */
	public function hasMigrationTableAt(ref:String):RemoteGateRead<Bool> {
		if (!SchemaMigrationEngine.isValidRef(ref))
			return GateError('invalid ref: $ref');
		return hasRows('SHOW TABLES AS OF \'$ref\' LIKE \'schema_migrations\'');
	}

	/** Reports whether `schema_migrations.content_hash` exists at Dolt ref `ref`. */
	public function hasContentHashColumnAt(ref:String):RemoteGateRead<Bool> {
		if (!SchemaMigrationEngine.isValidRef(ref))
			return GateError('invalid ref: $ref');
		return hasRows('SHOW COLUMNS FROM schema_migrations AS OF \'$ref\' LIKE \'content_hash\'');
	}

	/** Reads `(version, content_hash)` rows from `schema_migrations AS OF ref`. */
	public function contentHashesAt(ref:String):RemoteGateRead<Array<MigrationContentHash>> {
		if (!SchemaMigrationEngine.isValidRef(ref))
			return GateError('invalid ref: $ref');
		return readHashes('SELECT version, content_hash FROM schema_migrations AS OF \'$ref\'');
	}

	/** Counts commits ahead and behind Dolt ref `ref`. */
	public function aheadBehind(ref:String):RemoteGateRead<{ahead:Int, behind:Int}> {
		if (!SchemaMigrationEngine.isValidRef(ref))
			return GateError('invalid ref: $ref');
		final queried = conn.queryNativeContext(ctx,
			'SELECT (SELECT COUNT(*) FROM dolt_log WHERE commit_hash NOT IN (SELECT commit_hash FROM dolt_log AS OF \'$ref\')) AS ahead, ' +
			'(SELECT COUNT(*) FROM dolt_log AS OF \'$ref\' WHERE commit_hash NOT IN (SELECT commit_hash FROM dolt_log)) AS behind');
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.close();
			return GateError(rowErr != null ? rowErr.text() : "sql: no rows in result set");
		}
		final ahead = go.NativePointer.of(0);
		final behind = go.NativePointer.of(0);
		final scanErr = rows.scanNative(ahead, behind);
		rows.close();
		return scanErr != null ? GateError(scanErr.text()) : GateValue({ahead: ahead.get(), behind: behind.get()});
	}

	/** Lists table names currently modified in `dolt_status`. */
	public function changedTables():RemoteGateRead<Array<String>> {
		final queried = conn.queryNativeContext(ctx, "SELECT table_name FROM dolt_status");
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		final tables = new Array<String>();
		while (rows.next()) {
			final table = new NullString();
			final scanErr = rows.scanNative(table);
			if (scanErr != null) {
				rows.close();
				return GateError(scanErr.text());
			}
			if (table.valid)
				tables.push(table.string);
		}
		final rowErr = rows.errNative();
		rows.close();
		return rowErr != null ? GateError(rowErr.text()) : GateValue(tables);
	}

	/** Reports whether `query` yields at least one row. */
	function hasRows(query:String):RemoteGateRead<Bool> {
		final queried = conn.queryNativeContext(ctx, query);
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		if (rows.next()) {
			rows.close();
			return GateValue(true);
		}
		final rowErr = rows.errNative();
		rows.close();
		return rowErr != null ? GateError(rowErr.text()) : GateValue(false);
	}

	/** Reads `(version, content_hash)` tuples from a `schema_migrations` query. */
	function readHashes(query:String):RemoteGateRead<Array<MigrationContentHash>> {
		final queried = conn.queryNativeContext(ctx, query);
		if (queried.error != null)
			return GateError(queried.error.text());
		final rows = queried.rows;
		final hashes = new Array<MigrationContentHash>();
		while (rows.next()) {
			final version = go.NativePointer.of(0);
			final hash = new NullString();
			final scanErr = rows.scanNative(version, hash);
			if (scanErr != null) {
				rows.close();
				return GateError(scanErr.text());
			}
			if (hash.valid && hash.string != "")
				hashes.push({version: version.get(), hash: hash.string});
		}
		final rowErr = rows.errNative();
		rows.close();
		return rowErr != null ? GateError(rowErr.text()) : GateValue(hashes);
	}
}
