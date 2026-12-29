package beadshx.store.uow;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedSession;
import beadshx.store.InitStoreAccess;
import beadshx.store.InitStorePort;
import beadshx.store.InitStorePort.InitIdentityResult;
import beadshx.store.InitStorePort.InitTrackingWriteRequest;
import beadshx.store.InitStorePort.InitTrackingWriteResult;
import beadshx.store.RemoteMigrateGate.remoteGateError;
import beadshx.store.SchemaSkew.EmbeddedOpenIntent;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.SchemaSkew.schemaSkewUserMessage;
import beadshx.store.StoreResult;
import beadshx.store.uow.SchemaMigrationEngine.OpenMigrationEngineOutcome;
import beadshx.store.uow.SchemaMigrationEngine.SchemaInitOutcome;
import beadshx.store.uow.SqlWriteBoundary.WriteConn;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;
import go.NativeAny;

/**
	CGO-backed embedded Dolt bootstrapper implementing `InitStorePort`
	(`internal/storage/embeddeddolt/store.go:107-137,309-456`,
	`internal/storage/schema/schema.go`, `internal/storage/issueops/bootstrap.go`).

	Why: `bd init` and `bd bootstrap` delegate schema creation and migration to
	the single canonical `SchemaMigrationEngine` (main v1..v65 + ignored v1..v24
	+ pre-migration repairs + backfills/rekeys) while owning workspace identity
	bootstrap, tracking metadata writes, and initial commit.
**/
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedInitDriver implements InitStorePort {
	static final installed:Bool = InitStoreAccess.install(new EmbeddedInitDriver());
	static inline final BEADS_DIR_MODE = 0x1c0; // 0700

	/** Creates the CGO embedded Dolt init driver. */
	public function new() {}

	/**
		Creates `<absBeadsDir>/embeddeddolt` (`0700`), opens the connector with
		an empty database name, and delegates database creation, forward-drift
		checking, `dolt_ignore` seeding, and full v1..v65 / v1..v24 migration to
		`SchemaMigrationEngine`.
	**/
	public function bootstrapSchema(beadsDir:String, databaseName:String):StoreResult<Bool> {
		if (databaseName == "")
			return Failure('embeddeddolt: database name must not be empty (caller should default to "beads")');
		if (!isEmbeddedDatabaseIdentifier(databaseName))
			return Failure(SchemaMigrationEngine.invalidEmbeddedDbNameMessage(databaseName));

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
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, "") {
			case MigrationEngineFailed(message):
				return Failure('embeddeddolt: init schema: $message');
			case MigrationEngineOpened(eng):
				eng;
		};

		final outcome = try {
			SchemaMigrationEngine.runInitSchemaOnConn(ctx, engine.conn, databaseName, PlainOpen, false);
		} catch (error:haxe.Exception) {
			engine.closeAll();
			throw error;
		};

		final closeErrors = engine.closeAll();
		return switch outcome {
			case InitCurrent(_, _):
				if (closeErrors.length > 0)
					return Failure('embeddeddolt: init schema: ${closeErrors.join("\n")}');
				SchemaSkewChecks.markChecked(beadsDir);
				Success(true);
			case InitAhead(dbVer, binVer):
				Failure('embeddeddolt: init schema: ${schemaSkewUserMessage(dbVer, binVer)}');
			case InitDirtyTables(_, message):
				Failure('embeddeddolt: init schema: embeddeddolt: migrate: $message');
			case InitFailed(message):
				Failure('embeddeddolt: init schema: $message');
			case InitRemoteGateFailed(error):
				Failure('embeddeddolt: init schema: $error');
			case InitRemoteGateStop(stop):
				Failure('embeddeddolt: init schema: ${remoteGateError(stop)}');
			case InitWarnAndContinue(_):
				SchemaSkewChecks.markChecked(beadsDir);
				Success(true);
		};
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
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, databaseName) {
			case MigrationEngineFailed(message):
				return Failure(message);
			case MigrationEngineOpened(eng):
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
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, databaseName) {
			case MigrationEngineFailed(message):
				return Failure(message);
			case MigrationEngineOpened(eng):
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
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, databaseName) {
			case MigrationEngineFailed(message):
				return Failure(message);
			case MigrationEngineOpened(eng):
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
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, databaseName) {
			case MigrationEngineFailed(message):
				return Failure(message);
			case MigrationEngineOpened(eng):
				eng;
		};

		final warnings = new Array<String>();
		var repoIdVerified = false;
		var cloneIdVerified = false;
		var remoteAdded = false;

		if (request.configureRemote && request.remoteUrl != "") {
			final hasRes = SchemaMigrationEngine.querySingleInt(ctx, engine.conn, "SELECT COUNT(*) FROM dolt_remotes WHERE name = ?",
				NativeAny.ofString("origin"));
			final alreadyHas = switch hasRes {
				case Success(count): count > 0;
				case Failure(_): false;
			};
			if (!alreadyHas) {
				final addErr = SchemaMigrationEngine.drainCall(ctx, engine.conn, "CALL DOLT_REMOTE('add', ?, ?)", NativeAny.ofString("origin"),
					NativeAny.ofString(request.remoteUrl));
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
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, databaseName) {
			case MigrationEngineFailed(message):
				return Failure(message);
			case MigrationEngineOpened(eng):
				eng;
		};

		final commitErr = SchemaMigrationEngine.drainCall(ctx, engine.conn, "CALL DOLT_COMMIT('-Am', ?)", NativeAny.ofString(message));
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
		final engine = switch SchemaMigrationEngine.openEngine(ctx, dataDir, databaseName) {
			case MigrationEngineFailed(message):
				timeout.cancel();
				return Failure(message);
			case MigrationEngineOpened(eng):
				eng;
		};

		final counted = SchemaMigrationEngine.querySingleInt(ctx, engine.conn, "SELECT COUNT(*) FROM issues");
		engine.closeAll();
		timeout.cancel();
		return counted;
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

	/** Parses a valid Go constant duration literal. */
	static function constantDuration(text:String):Duration {
		return TimePkg.parseDuration(text).value1;
	}
}
