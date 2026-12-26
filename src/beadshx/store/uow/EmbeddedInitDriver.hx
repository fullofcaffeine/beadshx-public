package beadshx.store.uow;

import beadshx.nativeextern.backoff.BackoffPkg;
import beadshx.nativeextern.backoff.ExponentialBackOff;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.doltdriver.Config;
import beadshx.nativeextern.doltdriver.DoltDriverPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedSession;
import beadshx.store.InitStoreAccess;
import beadshx.store.InitStorePort;
import beadshx.store.InitStorePort.InitIdentityResult;
import beadshx.store.InitStorePort.InitTrackingWriteRequest;
import beadshx.store.InitStorePort.InitTrackingWriteResult;
import beadshx.store.SchemaSkew.BINARY_SCHEMA_VERSION;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.SchemaSkew.ignoresSchemaSkew;
import beadshx.store.SchemaSkew.schemaSkewUserMessage;
import beadshx.store.StoreResult;
import beadshx.store.uow.SchemaMigrationEmbed.EmbeddedSchemaMigration;
import beadshx.store.uow.SqlWriteBoundary.WriteConn;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;

/** Handle returned when opening an embedded Dolt engine for init operations. */
private typedef OpenedInitEngine = {
	final db:WriteDB;
	final conn:WriteConn;
	final closeAll:() -> Array<String>;
}

/** Result of opening an embedded Dolt engine and pinning one connection. */
private enum OpenInitEngineOutcome {
	InitEngineOpened(engine:OpenedInitEngine);
	InitEngineFailed(message:String);
}

/**
	CGO-backed embedded Dolt bootstrapper implementing `InitStorePort`
	(`internal/storage/embeddeddolt/store.go:107-137,309-456`,
	`internal/storage/schema/schema.go`, `internal/storage/issueops/bootstrap.go`).

	Why: `bd init` and `bd bootstrap` need to create a brand-new embedded Dolt
	database, seed `dolt_ignore` wisp/local-state rules, apply the pinned
	v1.2.1 migrations (main v1..v65 + ignored v1..v24) with exact SHA-256
	content hashes, verify/bootstrap workspace identity in a single SQL
	transaction, write tracking metadata, and commit cleanly — using only
	authored Haxe + `DoltDriverPkg` + `database/sql` with zero Go islands and
	zero upstream Go package imports.
**/
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedInitDriver implements InitStorePort {
	static final installed:Bool = InitStoreAccess.install(new EmbeddedInitDriver());

	static inline final COMMIT_NAME = "beads";
	static inline final COMMIT_EMAIL = "beads@local";
	static inline final MAX_CONNECTIONS = 2;
	static inline final BEADS_DIR_MODE = 0x1c0; // 0700

	/** Canonical clone-local table patterns seeded in `dolt_ignore` (`schema.go:275-288`). */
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

	/** Sentinel tables confirming ignored-lane migrations actually materialized (`schema.go:256`). */
	static final IGNORED_SENTINEL_TABLES:Array<String> = ["wisps", "wisp_dependencies"];

	/** Frozen main-lane `.up.sql` migrations (v1..v65) embedded at compile time. */
	static final MAIN_MIGRATIONS:Array<EmbeddedSchemaMigration> = SchemaMigrationEmbed.loadMainMigrations();

	/** Frozen ignored-lane `.up.sql` migrations (v1..v24) embedded at compile time. */
	static final IGNORED_MIGRATIONS:Array<EmbeddedSchemaMigration> = SchemaMigrationEmbed.loadIgnoredMigrations();

	/** Creates the CGO embedded Dolt init driver. */
	public function new() {}

	/**
		Creates `<absBeadsDir>/embeddeddolt` (`0700`), opens the connector with
		an empty database name, creates `<databaseName>` if absent, selects it,
		checks forward schema drift, seeds `dolt_ignore`, and applies all main
		(v1..v65) and ignored (v1..v24) schema migrations cleanly.
	**/
	public function bootstrapSchema(beadsDir:String, databaseName:String):StoreResult<Bool> {
		if (databaseName == "")
			return Failure('embeddeddolt: database name must not be empty (caller should default to "beads")');
		if (!isEmbeddedDatabaseIdentifier(databaseName))
			return Failure(invalidEmbeddedDbNameMessage(databaseName));

		final pinRefusal = checkToolchainPinBeforeOpen(beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);

		EmbeddedSession.closeCached();

		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final absBeadsDir = absRes.value1;
		final dataDir = FilepathPkg.join(absBeadsDir, "embeddeddolt");
		final mkErr = OsPkg.mkdirAll(dataDir, FsPkg.fileMode(BEADS_DIR_MODE));
		if (mkErr != null)
			return Failure('embeddeddolt: creating data directory: ${mkErr.text()}');

		final ctx = ContextPkg.background();
		final opened = openEngine(ctx, dataDir, "");
		final engine = switch opened {
			case InitEngineFailed(message):
				return Failure('embeddeddolt: init schema: $message');
			case InitEngineOpened(eng):
				eng;
		};

		final outcome = try {
			runInitSchemaOnConn(ctx, engine.conn, databaseName);
		} catch (error:haxe.Exception) {
			engine.closeAll();
			throw error;
		};

		final closeErrors = engine.closeAll();
		switch outcome {
			case Failure(message):
				return Failure('embeddeddolt: init schema: $message');
			case Success(_):
				if (closeErrors.length > 0)
					return Failure('embeddeddolt: init schema: ${closeErrors.join("\n")}');
				SchemaSkewChecks.markChecked(beadsDir);
				return Success(true);
		}
	}

	/**
		Reads `config.issue_prefix` and `metadata._project_id` inside one read
		transaction (`internal/storage/issueops/bootstrap.go:VerifyIdentityInTx`).
	**/
	public function verifyIdentity(beadsDir:String, databaseName:String):StoreResult<InitIdentityResult> {
		EmbeddedSession.closeCached();
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");
		final ctx = ContextPkg.background();
		final engine = switch openEngine(ctx, dataDir, databaseName) {
			case InitEngineFailed(message):
				return Failure(message);
			case InitEngineOpened(eng):
				eng;
		};

		final begun = engine.conn.beginWriteTx(ctx, new TxOptions());
		if (begun.error != null) {
			engine.closeAll();
			return Failure('embeddeddolt: begin tx: ${begun.error.text()}');
		}
		final tx = begun.tx;
		final result = readIdentityInTx(ctx, tx);
		tx.rollbackNative();
		engine.closeAll();
		return result;
	}

	/**
		Verifies that the substrate is unidentified and writes both
		`config.issue_prefix` and `metadata._project_id` in one atomic SQL
		transaction (`internal/storage/issueops/bootstrap.go:BootstrapInTx`).
	**/
	public function bootstrapIdentity(beadsDir:String, databaseName:String, prefix:String, projectId:String):StoreResult<InitIdentityResult> {
		final trimmedPrefix = goTrimSpace(prefix);
		final trimmedProjectId = goTrimSpace(projectId);
		if (trimmedPrefix == "")
			return Failure("bootstrap: issue_prefix must not be empty");
		if (trimmedProjectId == "")
			return Failure("bootstrap: _project_id must not be empty");

		EmbeddedSession.closeCached();
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");
		final ctx = ContextPkg.background();
		final engine = switch openEngine(ctx, dataDir, databaseName) {
			case InitEngineFailed(message):
				return Failure(message);
			case InitEngineOpened(eng):
				eng;
		};

		final begun = engine.conn.beginWriteTx(ctx, new TxOptions());
		if (begun.error != null) {
			engine.closeAll();
			return Failure('embeddeddolt: begin tx: ${begun.error.text()}');
		}
		final tx = begun.tx;
		switch readIdentityInTx(ctx, tx) {
			case Failure(message):
				tx.rollbackNative();
				engine.closeAll();
				return Failure(message);
			case Success(existing):
				if (existing.prefix != "" || existing.projectId != "") {
					tx.rollbackNative();
					engine.closeAll();
					return Failure('substrate is already identified (issue_prefix="${existing.prefix}", _project_id="${existing.projectId}")');
				}
		}

		final setPrefix = tx.execNativeContext(ctx, "REPLACE INTO config (`key`, value) VALUES (?, ?)", "issue_prefix", trimmedPrefix);
		if (setPrefix.error != null) {
			tx.rollbackNative();
			engine.closeAll();
			return Failure('setting issue_prefix: ${setPrefix.error.text()}');
		}
		final setProject = tx.execNativeContext(ctx, "REPLACE INTO metadata (`key`, value) VALUES (?, ?)", "_project_id", trimmedProjectId);
		if (setProject.error != null) {
			tx.rollbackNative();
			engine.closeAll();
			return Failure('setting _project_id: ${setProject.error.text()}');
		}
		final commitErr = tx.commitNative();
		final closeErrors = engine.closeAll();
		if (commitErr != null)
			return Failure('embeddeddolt: commit tx: ${commitErr.text()}');
		if (closeErrors.length > 0)
			return Failure(closeErrors.join("\n"));
		return Success({prefix: trimmedPrefix, projectId: trimmedProjectId});
	}

	/** Writes `config.issue_prefix` in one SQL transaction (used by `bd bootstrap`). */
	public function setIssuePrefix(beadsDir:String, databaseName:String, prefix:String):StoreResult<Bool> {
		EmbeddedSession.closeCached();
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");
		final ctx = ContextPkg.background();
		final engine = switch openEngine(ctx, dataDir, databaseName) {
			case InitEngineFailed(message):
				return Failure(message);
			case InitEngineOpened(eng):
				eng;
		};

		final begun = engine.conn.beginWriteTx(ctx, new TxOptions());
		if (begun.error != null) {
			engine.closeAll();
			return Failure('embeddeddolt: begin tx: ${begun.error.text()}');
		}
		final tx = begun.tx;
		final res = tx.execNativeContext(ctx, "REPLACE INTO config (`key`, value) VALUES (?, ?)", "issue_prefix", prefix);
		if (res.error != null) {
			tx.rollbackNative();
			engine.closeAll();
			return Failure(res.error.text());
		}
		final commitErr = tx.commitNative();
		final closeErrors = engine.closeAll();
		if (commitErr != null)
			return Failure('embeddeddolt: commit tx: ${commitErr.text()}');
		if (closeErrors.length > 0)
			return Failure(closeErrors.join("\n"));
		return Success(true);
	}

	/**
		Writes tracking metadata (`local_metadata.bd_version`, verified
		`metadata.repo_id` and `metadata.clone_id`, `metadata.last_import_time`)
		and optionally registers Dolt remote `origin`, degrading non-fatal write
		issues into warnings matching upstream Pattern B.
	**/
	public function writeTrackingMetadata(beadsDir:String, databaseName:String, request:InitTrackingWriteRequest):StoreResult<InitTrackingWriteResult> {
		EmbeddedSession.closeCached();
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");
		final ctx = ContextPkg.background();
		final engine = switch openEngine(ctx, dataDir, databaseName) {
			case InitEngineFailed(message):
				return Failure(message);
			case InitEngineOpened(eng):
				eng;
		};

		final warnings = new Array<String>();
		var repoIdVerified = false;
		var cloneIdVerified = false;
		var remoteAdded = false;

		if (request.configureRemote && request.remoteUrl != "") {
			final hasRes = querySingleInt(ctx, engine.conn, "SELECT COUNT(*) FROM dolt_remotes WHERE name = ?", "origin");
			final alreadyHas = switch hasRes {
				case Success(count): count > 0;
				case Failure(_): false;
			};
			if (!alreadyHas) {
				final addErr = drainCall(ctx, engine.conn, "CALL DOLT_REMOTE('add', ?, ?)", "origin", request.remoteUrl);
				if (addErr != null) {
					warnings.push('Warning: failed to add remote \'origin\': $addErr');
				} else {
					remoteAdded = true;
				}
			}
		}

		if (request.bdVersion != "") {
			final res = engine.conn.execNativeContext(ctx, "REPLACE INTO local_metadata (`key`, value) VALUES (?, ?)", "bd_version", request.bdVersion);
			if (res.error != null)
				warnings.push('Warning: failed to write bd_version local metadata: ${res.error.text()}');
		}

		if (request.repoId != "") {
			final verified = writeAndVerifyMetadata(ctx, engine.conn, "repo_id", request.repoId, warnings);
			repoIdVerified = verified;
		}

		if (request.cloneId != "") {
			final verified = writeAndVerifyMetadata(ctx, engine.conn, "clone_id", request.cloneId, warnings);
			cloneIdVerified = verified;
		}

		if (request.lastImportTime != "") {
			final res = engine.conn.execNativeContext(ctx, "REPLACE INTO metadata (`key`, value) VALUES (?, ?)", "last_import_time", request.lastImportTime);
			if (res.error != null)
				warnings.push('Warning: failed to initialize last_import_time: ${res.error.text()}');
		}

		engine.closeAll();
		return Success({
			repoIdVerified: repoIdVerified,
			cloneIdVerified: cloneIdVerified,
			remoteAdded: remoteAdded,
			warnings: warnings
		});
	}

	/**
		Stages and commits all working-set changes including `config` via
		`CALL DOLT_COMMIT('-Am', message)`, treating Dolt's "nothing to commit"
		response as a clean no-op.
	**/
	public function commitAll(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		EmbeddedSession.closeCached();
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");
		final ctx = ContextPkg.background();
		final engine = switch openEngine(ctx, dataDir, databaseName) {
			case InitEngineFailed(message):
				return Failure(message);
			case InitEngineOpened(eng):
				eng;
		};

		final commitErr = drainCall(ctx, engine.conn, "CALL DOLT_COMMIT('-Am', ?)", message);
		final closeErrors = engine.closeAll();
		if (commitErr != null) {
			if (UnitOfWorkRetry.isNothingToCommitError(commitErr))
				return closeErrors.length > 0 ? Failure(closeErrors.join("\n")) : Success(false);
			return Failure('dolt commit: $commitErr');
		}
		if (closeErrors.length > 0)
			return Failure(closeErrors.join("\n"));
		return Success(true);
	}

	/** Counts rows in `issues` with a 5-second timeout (`cmd/bd/init.go:countExistingIssues`). */
	public function countIssues(beadsDir:String, databaseName:String):StoreResult<Int> {
		EmbeddedSession.closeCached();
		final absRes = FilepathPkg.abs(beadsDir);
		if (absRes.value2 != null)
			return Failure('embeddeddolt: resolving beads dir: ${absRes.value2.message}');
		final dataDir = FilepathPkg.join(absRes.value1, "embeddeddolt");
		if (OsPkg.stat(dataDir).value2 != null)
			return Success(0);

		final timeout = ContextPkg.withTimeout(ContextPkg.background(), constantDuration("5s"));
		final ctx = timeout.context;
		final engine = switch openEngine(ctx, dataDir, databaseName) {
			case InitEngineFailed(message):
				timeout.cancel();
				return Failure(message);
			case InitEngineOpened(eng):
				eng;
		};

		final counted = querySingleInt(ctx, engine.conn, "SELECT COUNT(*) FROM issues");
		engine.closeAll();
		timeout.cancel();
		return counted;
	}

	/** Executes `CREATE DATABASE`, `USE`, forward-drift check, and `MigrateUp` on a pinned connection. */
	static function runInitSchemaOnConn(ctx:Context, conn:WriteConn, databaseName:String):StoreResult<Bool> {
		final createRes = conn.execNativeContext(ctx, 'CREATE DATABASE IF NOT EXISTS `$databaseName`');
		if (createRes.error != null)
			return Failure('embeddeddolt: creating database: ${createRes.error.text()}');

		final useRes = conn.execNativeContext(ctx, 'USE `$databaseName`');
		if (useRes.error != null)
			return Failure('embeddeddolt: switching to database: ${useRes.error.text()}');

		// Forward-drift guard (schema.CheckForwardDrift).
		final currentMain = switch readCursorVersion(ctx, conn, "schema_migrations", []) {
			case Failure(message):
				return Failure('schema skew check: $message');
			case Success(v):
				v;
		};
		if (currentMain > BINARY_SCHEMA_VERSION && !ignoresSchemaSkew())
			return Failure(schemaSkewUserMessage(currentMain, BINARY_SCHEMA_VERSION));

		// Seed canonical dolt_ignore patterns first (schema.seedDoltIgnorePatterns).
		final seedChanged = switch seedDoltIgnorePatterns(ctx, conn, currentMain) {
			case Failure(message):
				return Failure('embeddeddolt: migrate: $message');
			case Success(changed):
				changed;
		};

		final latestMain = MAIN_MIGRATIONS.length > 0 ? MAIN_MIGRATIONS[MAIN_MIGRATIONS.length - 1].version : 0;
		final latestIgnored = IGNORED_MIGRATIONS.length > 0 ? IGNORED_MIGRATIONS[IGNORED_MIGRATIONS.length - 1].version : 0;
		final currentIgnored = switch readCursorVersion(ctx, conn, "ignored_schema_migrations", IGNORED_SENTINEL_TABLES) {
			case Failure(_): 0;
			case Success(v): v;
		};
		final mainHasHash = hasContentHashColumn(ctx, conn, "schema_migrations");
		final ignoredHasHash = hasContentHashColumn(ctx, conn, "ignored_schema_migrations");

		final needsWork = currentMain < latestMain || currentIgnored < latestIgnored || !mainHasHash || !ignoredHasHash;
		if (!needsWork) {
			if (seedChanged) {
				final seedCommitErr = commitSeededDoltIgnore(ctx, conn);
				if (seedCommitErr != null)
					return Failure('embeddeddolt: migrate: $seedCommitErr');
			}
			return Success(true);
		}

		if (seedChanged) {
			final seedCommitErr = commitSeededDoltIgnore(ctx, conn);
			if (seedCommitErr != null)
				return Failure('embeddeddolt: migrate: $seedCommitErr');
		}

		// Apply main-lane migrations (v1..v65) with per-step atomic commits.
		final mainBootstrapErr = bootstrapCursorTable(ctx, conn, "schema_migrations");
		if (mainBootstrapErr != null)
			return Failure('embeddeddolt: migrate: $mainBootstrapErr');
		final mainApplied = switch applyMigrations(ctx, conn, "schema_migrations", MAIN_MIGRATIONS, currentMain, true) {
			case Failure(message):
				return Failure('embeddeddolt: migrate: $message');
			case Success(count):
				count;
		};

		// Apply ignored-lane migrations (v1..v24); clone-local tables are never committed.
		final ignoredBootstrapErr = bootstrapCursorTable(ctx, conn, "ignored_schema_migrations");
		if (ignoredBootstrapErr != null)
			return Failure('embeddeddolt: migrate: ignored migrations: $ignoredBootstrapErr');
		final ignoredStart = switch readCursorVersion(ctx, conn, "ignored_schema_migrations", IGNORED_SENTINEL_TABLES) {
			case Failure(message):
				return Failure('embeddeddolt: migrate: ignored migrations: $message');
			case Success(v):
				v;
		};
		switch applyMigrations(ctx, conn, "ignored_schema_migrations", IGNORED_MIGRATIONS, ignoredStart, false) {
			case Failure(message):
				return Failure('embeddeddolt: migrate: ignored migrations: $message');
			case Success(_):
		}

		// Unstage any staged dolt-ignored tables before final staging.
		final unstageErr = unstageIgnoredTables(ctx, conn);
		if (unstageErr != null)
			return Failure('embeddeddolt: migrate: unstaging ignored migration tables: $unstageErr');

		// Stage all committable tables and record the terminal schema commit.
		if (mainApplied > 0 || !mainHasHash) {
			final stageErr = stageAllCommittableTables(ctx, conn);
			if (stageErr != null)
				return Failure('embeddeddolt: migrate: staging migrations: $stageErr');
			final finalCommitErr = drainCall(ctx, conn, "CALL DOLT_COMMIT('-m', 'schema: apply migrations')");
			if (finalCommitErr != null && !UnitOfWorkRetry.isNothingToCommitError(finalCommitErr))
				return Failure('embeddeddolt: migrate: committing migrations: $finalCommitErr');
		}

		return Success(true);
	}

	/** Seeds canonical `dolt_ignore` patterns (`schema.seedDoltIgnorePatterns`). */
	static function seedDoltIgnorePatterns(ctx:Context, conn:WriteConn, mainVersion:Int):StoreResult<Bool> {
		var changed = false;
		final patterns = DOLT_IGNORE_PATTERNS.copy();
		if (mainVersion >= 62)
			patterns.push("events");
		for (pattern in patterns) {
			final res = conn.execNativeContext(ctx, "INSERT IGNORE INTO dolt_ignore VALUES (?, true)", pattern);
			if (res.error != null)
				return Failure('seeding dolt_ignore pattern "$pattern": ${res.error.text()}');
			final affected = res.result.rowsAffected();
			if (affected.error == null && StrconvPkg.formatInt(affected.value, 10) != "0")
				changed = true;
		}
		return Success(changed);
	}

	/** Stages and commits freshly seeded `dolt_ignore` rows (`schema.commitSeededDoltIgnore`). */
	static function commitSeededDoltIgnore(ctx:Context, conn:WriteConn):Null<String> {
		final addErr = drainCall(ctx, conn, "CALL DOLT_ADD('dolt_ignore')");
		if (addErr != null)
			return 'staging seeded dolt_ignore patterns: $addErr';
		final commitErr = drainCall(ctx, conn, "CALL DOLT_COMMIT('-m', 'schema: seed dolt_ignore patterns')");
		if (commitErr != null && !UnitOfWorkRetry.isNothingToCommitError(commitErr))
			return 'committing seeded dolt_ignore patterns: $commitErr';
		return null;
	}

	/** Creates the cursor table if absent and ensures it carries `content_hash CHAR(64)`. */
	static function bootstrapCursorTable(ctx:Context, conn:WriteConn, cursorTable:String):Null<String> {
		final ddl = 'CREATE TABLE IF NOT EXISTS $cursorTable ('
			+ 'version INT PRIMARY KEY, '
			+ 'applied_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, '
			+ 'content_hash CHAR(64))';
		final createRes = conn.execNativeContext(ctx, ddl);
		if (createRes.error != null)
			return 'creating $cursorTable: ${createRes.error.text()}';
		if (!hasContentHashColumn(ctx, conn, cursorTable)) {
			final alterRes = conn.execNativeContext(ctx, 'ALTER TABLE $cursorTable ADD COLUMN content_hash CHAR(64)');
			if (alterRes.error != null)
				return 'adding $cursorTable.content_hash: ${alterRes.error.text()}';
		}
		return null;
	}

	/** Applies every migration with `version > minVersion`, optionally committing each main step. */
	static function applyMigrations(ctx:Context, conn:WriteConn, cursorTable:String, migrations:Array<EmbeddedSchemaMigration>, minVersion:Int,
			commitEachStep:Bool):StoreResult<Int> {
		var applied = 0;
		for (m in migrations) {
			if (m.version <= minVersion)
				continue;
			final dirtyBefore = commitEachStep ? queryDirtyTableSet(ctx, conn, true) : new Map<String, Bool>();
			if (m.hasCall) {
				final callErr = drainCall(ctx, conn, m.sql);
				if (callErr != null)
					return Failure('migration ${m.name}: $callErr');
			} else {
				final execRes = conn.execNativeContext(ctx, m.sql);
				if (execRes.error != null)
					return Failure('migration ${m.name}: ${execRes.error.text()}');
			}
			final recRes = conn.execNativeContext(ctx, 'INSERT IGNORE INTO $cursorTable (version, content_hash) VALUES (?, ?)', m.version, m.contentHash);
			if (recRes.error != null)
				return Failure('recording ${m.name} in $cursorTable: ${recRes.error.text()}');
			applied++;
			if (commitEachStep) {
				final commitErr = commitMigrationStep(ctx, conn, cursorTable, m.name, dirtyBefore);
				if (commitErr != null)
					return Failure('committing migration ${m.name}: $commitErr');
			}
		}
		return Success(applied);
	}

	/** Atomically commits one numbered main-lane migration step (`schema.commitMigrationStep`). */
	static function commitMigrationStep(ctx:Context, conn:WriteConn, cursorTable:String, migrationName:String, dirtyBefore:Map<String, Bool>):Null<String> {
		final dirtyAfter = queryDirtyTableSet(ctx, conn, true);
		final tableSet = new Map<String, Bool>();
		tableSet.set(cursorTable, true);
		for (table in dirtyAfter.keys()) {
			if (!dirtyBefore.exists(table))
				tableSet.set(table, true);
		}
		final tables = [for (table in tableSet.keys()) table];
		tables.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		for (table in tables) {
			final addErr = drainCall(ctx, conn, "CALL DOLT_ADD('-f', ?)", table);
			if (addErr != null)
				return 'dolt add $table: $addErr';
		}
		final commitErr = drainCall(ctx, conn, "CALL DOLT_COMMIT('-m', ?)", 'schema: apply migration $migrationName');
		if (commitErr != null && !UnitOfWorkRetry.isNothingToCommitError(commitErr))
			return 'committing migration step: $commitErr';
		return null;
	}

	/** Unstages any `dolt_ignore`d tables currently staged in `dolt_status`. */
	static function unstageIgnoredTables(ctx:Context, conn:WriteConn):Null<String> {
		final query = "SELECT s.table_name FROM dolt_status s "
			+ "WHERE s.staged = 1 AND EXISTS ("
			+ "SELECT 1 FROM dolt_ignore di WHERE di.ignored = 1 AND s.table_name LIKE di.pattern)";
		final queried = conn.queryNativeContext(ctx, query);
		if (queried.error != null)
			return queried.error.text();
		final rows = queried.rows;
		final staged = new Array<String>();
		while (rows.next()) {
			final name = new NullString();
			final scanErr = rows.scanNative(name);
			if (scanErr != null) {
				rows.close();
				return scanErr.text();
			}
			if (name.valid && name.string != "")
				staged.push(name.string);
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return rowErr.text();
		staged.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		for (table in staged) {
			final resetErr = drainCall(ctx, conn, "CALL DOLT_RESET(?)", table);
			if (resetErr != null)
				return 'dolt reset $table: $resetErr';
		}
		return null;
	}

	/** Stages every non-ignored base table and non-ignored dirty table (`schema.stageSchemaTables`). */
	static function stageAllCommittableTables(ctx:Context, conn:WriteConn):Null<String> {
		final tableSet = queryDirtyTableSet(ctx, conn, true);
		final baseQuery = "SELECT t.TABLE_NAME FROM INFORMATION_SCHEMA.TABLES t "
			+ "WHERE t.TABLE_SCHEMA = DATABASE() AND t.TABLE_TYPE = 'BASE TABLE' "
			+ "AND NOT EXISTS (SELECT 1 FROM dolt_ignore di WHERE di.ignored = 1 AND t.TABLE_NAME LIKE di.pattern)";
		final queried = conn.queryNativeContext(ctx, baseQuery);
		if (queried.error != null)
			return queried.error.text();
		final rows = queried.rows;
		while (rows.next()) {
			final name = new NullString();
			final scanErr = rows.scanNative(name);
			if (scanErr != null) {
				rows.close();
				return scanErr.text();
			}
			if (name.valid && name.string != "")
				tableSet.set(name.string, true);
		}
		final rowErr = rows.errNative();
		rows.close();
		if (rowErr != null)
			return rowErr.text();

		final tables = [for (table in tableSet.keys()) table];
		tables.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		for (table in tables) {
			final addErr = drainCall(ctx, conn, "CALL DOLT_ADD('-f', ?)", table);
			if (addErr != null)
				return 'dolt add $table: $addErr';
		}
		return null;
	}

	/** Reads the table names currently reported by `dolt_status`, optionally excluding ignored patterns. */
	static function queryDirtyTableSet(ctx:Context, conn:WriteConn, excludeIgnored:Bool):Map<String, Bool> {
		final set = new Map<String, Bool>();
		final query = excludeIgnored ? "SELECT s.table_name FROM dolt_status s WHERE NOT EXISTS ("
			+ "SELECT 1 FROM dolt_ignore di WHERE di.ignored = 1 AND s.table_name LIKE di.pattern)" : "SELECT table_name FROM dolt_status";
		final queried = conn.queryNativeContext(ctx, query);
		if (queried.error != null)
			return set;
		final rows = queried.rows;
		while (rows.next()) {
			final name = new NullString();
			if (rows.scanNative(name) == null && name.valid && name.string != "")
				set.set(name.string, true);
		}
		rows.close();
		return set;
	}

	/** Reads `MAX(version)` from `cursorTable`, returning 0 when absent or contradicted by missing sentinels. */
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
			switch querySingleInt(ctx, conn, "SELECT COUNT(*) FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?", sentinel) {
				case Failure(message):
					return Failure('checking $cursorTable sentinel table $sentinel: $message');
				case Success(count) if (count == 0):
					return Success(0);
				case Success(_):
			}
		}
		return Success(current);
	}

	/** Reports whether `cursorTable` currently carries the `content_hash` column. */
	static function hasContentHashColumn(ctx:Context, conn:WriteConn, cursorTable:String):Bool {
		return switch querySingleInt(ctx, conn,
			"SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ? AND COLUMN_NAME = 'content_hash'",
			cursorTable) {
			case Success(count): count > 0;
			case Failure(_): false;
		};
	}

	/**
		Runs a stored-procedure or multi-statement body via `QueryContext` and
		drains every row and result set before closing, matching `schema.DrainCall`.
	**/
	static function drainCall(ctx:Context, conn:WriteConn, query:String, arguments:haxe.Rest<Dynamic>):Null<String> {
		final queried = conn.queryNativeContext(ctx, query, ...arguments);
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

	/** Writes one `metadata` key and verifies read-back, appending warnings on mismatch (`verifyMetadata`). */
	static function writeAndVerifyMetadata(ctx:Context, conn:WriteConn, key:String, value:String, warnings:Array<String>):Bool {
		final writeRes = conn.execNativeContext(ctx, "REPLACE INTO metadata (`key`, value) VALUES (?, ?)", key, value);
		if (writeRes.error != null) {
			warnings.push('Warning: failed to write $key metadata: ${writeRes.error.text()}');
			return false;
		}
		final queried = conn.queryNativeContext(ctx, "SELECT value FROM metadata WHERE `key` = ?", key);
		if (queried.error != null) {
			warnings.push('Warning: $key metadata write did not persist (wrote "$value", read "")');
			return false;
		}
		final rows = queried.rows;
		var readBack = "";
		if (rows.next()) {
			final v = new NullString();
			if (rows.scanNative(v) == null && v.valid)
				readBack = v.string;
		}
		rows.close();
		if (readBack != value) {
			warnings.push('Warning: $key metadata write did not persist (wrote "$value", read "$readBack")');
			return false;
		}
		return true;
	}

	/** Reads both `config.issue_prefix` and `metadata._project_id` inside one active transaction. */
	static function readIdentityInTx(ctx:Context, tx:beadshx.store.uow.SqlWriteBoundary.WriteTx):StoreResult<InitIdentityResult> {
		final prefix = switch queryOptionalStringInTx(ctx, tx, "SELECT value FROM config WHERE `key` = ?", "issue_prefix") {
			case Failure(message):
				return Failure(message);
			case Success(v):
				v;
		};
		final projectId = switch queryOptionalStringInTx(ctx, tx, "SELECT value FROM metadata WHERE `key` = ?", "_project_id") {
			case Failure(message):
				return Failure(message);
			case Success(v):
				v;
		};
		return Success({prefix: prefix, projectId: projectId});
	}

	/** Queries one optional string cell inside `tx`, returning `""` when no row exists. */
	static function queryOptionalStringInTx(ctx:Context, tx:beadshx.store.uow.SqlWriteBoundary.WriteTx, query:String, key:String):StoreResult<String> {
		final queried = tx.queryNativeContext(ctx, query, key);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		var out = "";
		if (rows.next()) {
			final value = new NullString();
			final scanErr = rows.scanNative(value);
			rows.close();
			if (scanErr != null)
				return Failure(scanErr.text());
			if (value.valid)
				out = value.string;
		} else {
			final rowErr = rows.errNative();
			rows.close();
			if (rowErr != null)
				return Failure(rowErr.text());
		}
		return Success(out);
	}

	/** Runs a `SELECT COUNT(*)` or integer scalar query on a pinned connection. */
	static function querySingleInt(ctx:Context, conn:WriteConn, query:String, arguments:haxe.Rest<Dynamic>):StoreResult<Int> {
		final queried = conn.queryNativeContext(ctx, query, ...arguments);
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

	/** Opens the embedded Dolt engine at `dataDir` and pins one connection, filtering spurious `context.Canceled` on close. */
	static function openEngine(ctx:Context, dataDir:String, databaseName:String):OpenInitEngineOutcome {
		final driverConfig = new Config();
		driverConfig.directory = dataDir;
		driverConfig.database = databaseName;
		driverConfig.commitName = COMMIT_NAME;
		driverConfig.commitEmail = COMMIT_EMAIL;
		driverConfig.multiStatements = true;
		driverConfig.backOff = openRetryPolicy();

		final created = DoltDriverPkg.newConnector(driverConfig);
		if (created.value2 != null)
			return InitEngineFailed('embeddeddolt: open db: ${created.value2.toString()}');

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
			return InitEngineFailed('embeddeddolt: open db: ${pingErr.text()}');
		}

		final pinned = database.connNativeContext(ctx);
		if (pinned.error != null) {
			closeDbAndConnector();
			return InitEngineFailed('embeddeddolt: pin connection: ${pinned.error.text()}');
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

		final trimmedDb = goTrimSpace(databaseName);
		if (trimmedDb != "") {
			if (!isEmbeddedDatabaseIdentifier(trimmedDb)) {
				closeAll();
				return InitEngineFailed(invalidEmbeddedDbNameMessage(trimmedDb));
			}
			final useRes = conn.execNativeContext(ctx, 'USE `$trimmedDb`');
			if (useRes.error != null) {
				closeAll();
				return InitEngineFailed('embeddeddolt: switching to database: ${useRes.error.text()}');
			}
		}

		return InitEngineOpened({db: database, conn: conn, closeAll: closeAll});
	}

	/** Formats upstream's embedded database identifier refusal, including the hyphen guidance. */
	static function invalidEmbeddedDbNameMessage(name:String):String {
		var msg = 'embeddeddolt: invalid database name: "$name"';
		if (name.indexOf("-") >= 0)
			msg += "; hyphens are not allowed in embedded mode — replace with underscores in .beads/metadata.json dolt_database field, or run 'bd doctor'";
		return msg;
	}

	/** Upstream exponential backoff for embedded Dolt open contention (max 5s interval, unbounded elapsed). */
	static function openRetryPolicy():ExponentialBackOff {
		final policy = BackoffPkg.newExponentialBackOff();
		policy.maxElapsedTime = constantDuration("0s");
		policy.maxInterval = constantDuration("5s");
		return policy;
	}

	/** Parses a valid Go constant duration literal. */
	static function constantDuration(text:String):Duration {
		return TimePkg.parseDuration(text).value1;
	}
}
