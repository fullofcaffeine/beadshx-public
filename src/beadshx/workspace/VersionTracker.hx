package beadshx.workspace;

import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.store.AtomicFileWriter;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.ProxiedSession;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.ServerSession;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlCustomConfigReader;
import beadshx.store.StoreResult;
import beadshx.store.WriteTransportAccess;
import beadshx.store.WriteTransportAccess.WriteTransportMode;
import beadshx.store.uow.ProxiedWriteSession;
import beadshx.store.uow.ServerUnitOfWorkRunner;
import beadshx.store.uow.ServerWriteSession;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.workspace.VersionTrackingRules.LOCAL_VERSION_FILE;
import beadshx.workspace.VersionTrackingRules.METADATA_KEY_VERSION;
import beadshx.workspace.VersionTrackingRules.METADATA_KEY_VERSION_MAX;
import beadshx.workspace.VersionTrackingRules.UpgradeSessionState;
import beadshx.workspace.VersionTrackingRules.VersionReconcilePlan;
import beadshx.workspace.VersionTrackingRules.VersionUpgradeSignal;
import beadshx.workspace.VersionTrackingRules.detectLocalVersionUpgrade;
import beadshx.workspace.VersionTrackingRules.planVersionReconcile;
import beadshx.workspace.VersionTrackingRules.updateMetadataJsonForAck;
import beadshx.workspace.VersionTrackingRules.validateReconcileVersion;
import haxe.Int64;

/** Current `local_metadata` CLI version markers read from a server or proxied database. */
private typedef VersionMarkers = {
	final recorded:String;
	final highWaterMark:String;
}

/** Outcome of reading and updating `.beads/metadata.json` for `bd upgrade ack`. */
enum MetadataAckOutcome {
	/** `metadata.json` was atomically updated with `last_bd_version = currentVersion`. */
	MetadataAcked(previousVersion:String, currentVersion:String);

	/** Reading or parsing `metadata.json` (or legacy `config.json`) failed. */
	MetadataLoadFailed(error:String);

	/** Writing the updated `metadata.json` failed. */
	MetadataSaveFailed(error:String);
}

/**
	Native filesystem and Dolt `local_metadata` adapter for CLI version tracking,
	cross-version downgrade guards, and `bd upgrade ack`
	(`cmd/bd/version_tracking.go`, `cmd/bd/version_proxied_server.go`,
	`internal/workapi/storeversionreconciler`, `cmd/bd/upgrade.go:187-200`,
	`beadshx-m12-03`).

	Why: isolates all OS file I/O (`.local_version` mode `0600`, atomic
	`metadata.json` updates) and CGO-free server/proxied `local_metadata` SQL
	reconciliation (`ServerSession`/`ServerWriteSession` and
	`ProxiedSession`/`ProxiedWriteSession`) behind one `@:goNative` boundary
	while keeping every decision rule pure and target-neutral in
	`VersionTrackingRules.hx`.
**/
@:goNative
final class VersionTracker {
	/** Mode `0o600` matching upstream `writeLocalVersion` and `configfile.Config.Save`. */
	static inline final MODE_0600 = 384;

	/** Upper bound for `.beads/.local_version` reads (256 bytes). */
	static inline final MAX_LOCAL_VERSION_BYTES = 256;

	/** Upper bound for `.beads/metadata.json` / `.beads/config.json` reads (64 KiB). */
	static inline final MAX_METADATA_FILE_BYTES = 64 * 1024;

	/**
		Reads the trimmed version string from `<beadsDir>/.local_version`,
		returning `""` if the directory is empty or the file cannot be read
		(`readLocalVersion`, `cmd/bd/version_tracking.go:81-88`).

		@param beadsDir Active `.beads` directory path.
		@return Trimmed version string, or `""` when absent/unreadable.
	**/
	public static function readLocalVersion(beadsDir:String):String {
		if (beadsDir == "")
			return "";
		final path = FilepathPkg.join(beadsDir, LOCAL_VERSION_FILE);
		return switch readRegularFileBounded(path, MAX_LOCAL_VERSION_BYTES) {
			case Success(content) if (content != null): goTrimSpace(content);
			case Success(_) | Failure(_): "";
		};
	}

	/**
		Writes `version + "\n"` to `<beadsDir>/.local_version` with mode `0600`
		(`writeLocalVersion`, `cmd/bd/version_tracking.go:91-93`).

		@param beadsDir Active `.beads` directory path.
		@param version Version string to persist.
		@return `Success(true)` on write, or a failure message.
	**/
	public static function writeLocalVersion(beadsDir:String, version:String):StoreResult<Bool> {
		if (beadsDir == "")
			return Failure("empty beads directory");
		final path = FilepathPkg.join(beadsDir, LOCAL_VERSION_FILE);
		return switch AtomicFileWriter.writeStringNoSymlink(path, '${version}\n', MODE_0600) {
			case AtomicWritten: Success(true);
			case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): Failure(msg);
		};
	}

	/**
		Tracks CLI version changes against `<beadsDir>/.local_version` during
		pre-run (`trackBdVersion` / `trackBdVersionPreview`,
		`cmd/bd/version_tracking.go:28-77`, `cmd/bd/main.go:1387-1393`).

		- Under `strictReadonly`: does nothing at all (neither reads nor writes
		  `.local_version`, leaves `state` untouched).
		- Under `previewMode`: detects any upgrade into `state` without writing
		  `.local_version` so the one-shot upgrade signal is preserved for the
		  next non-preview command.
		- Otherwise: detects any upgrade into `state` and best-effort writes
		  `currentVersion + "\n"` (mode `0600`) whenever the recorded version
		  differs.

		@param beadsDir Active `.beads` directory path.
		@param currentVersion Running CLI version (e.g. `"1.2.1"`).
		@param previewMode `true` when `--dry-run` or `--inspect` is active.
		@param strictReadonly `true` when strict read-only mode forbids mutations.
		@param state Per-invocation upgrade state updated on positive upgrades.
		@return Pure `VersionUpgradeSignal` computed for this run.
	**/
	public static function trackLocalVersion(beadsDir:String, currentVersion:String, previewMode:Bool, strictReadonly:Bool,
			state:UpgradeSessionState):VersionUpgradeSignal {
		if (strictReadonly || beadsDir == "") {
			return {
				upgraded: false,
				previousVersion: "",
				shouldWriteLocalVersion: false
			};
		}

		final lastVersion = readLocalVersion(beadsDir);
		final signal = detectLocalVersionUpgrade(currentVersion, lastVersion);
		state.applySignal(signal);

		if (!previewMode && signal.shouldWriteLocalVersion)
			writeLocalVersion(beadsDir, currentVersion);

		return signal;
	}

	/**
		Best-effort pre-run version-bump database reconciliation matching
		`autoMigrateOnVersionBump` (`cmd/bd/version_tracking.go:169-283`,
		`cmd/bd/main.go:1420-1422`) and `reconcileVersionProxiedServer`
		(`cmd/bd/version_proxied_server.go:34-56`, `cmd/bd/main.go:1572-1574`).

		Mirrors upstream across all three storage transports:
		- Skips when no upgrade was detected, under `strictReadonly` (`--readonly`),
		  or under `previewMode` (`--dry-run` / `--inspect`).
		- Proxied-server mode (`TransportProxiedServer`): reconciles
		  `local_metadata.bd_version` / `bd_version_max` through `ProxiedSession`
		  and `ProxiedWriteSession`, swallowing failures to `debugLog`.
		- Direct server mode (`TransportDirectServer`): checks the configured
		  Dolt data directory (`cfg.DatabasePath(beadsDir)`), probes read-only via
		  `ServerSession`, and updates `local_metadata` via `ServerWriteSession`
		  (respecting downgrade guards and swallowing failures to `debugLog`).
		- Embedded mode (`TransportEmbedded`): skips pre-run database mutation so
		  `embeddeddolt` is never touched outside explicit `bd migrate`.

		@param beadsDir Active `.beads` directory path.
		@param databaseName Selected database override (empty uses configured database).
		@param cliVersion Running CLI version (e.g. `"1.2.1"`).
		@param state Per-invocation upgrade state from `trackLocalVersion`.
		@param strictReadonly `true` when strict read-only mode forbids mutations.
		@param previewMode `true` when `--dry-run` or `--inspect` is active.
		@param serverMode `true` when the workspace opens a direct Dolt SQL server.
		@param proxiedServer `true` when the workspace runs in proxied-server mode.
		@param debugLog Optional debug sink (receives upstream `debug.Logf` strings).
	**/
	public static function autoMigrateOnVersionBump(beadsDir:String, databaseName:String, cliVersion:String, state:UpgradeSessionState, strictReadonly:Bool,
			previewMode:Bool, serverMode:Bool, proxiedServer:Bool, ?debugLog:String->Void):Void {
		if (!state.upgraded || strictReadonly || previewMode)
			return;
		if (beadsDir == "") {
			logDebug(debugLog, "auto-migrate: skipping migration, no beads directory");
			return;
		}

		final metadata = switch loadWorkspaceMetadataForAutoMigrate(beadsDir) {
			case Failure(message):
				logDebug(debugLog, 'auto-migrate: failed to load config: ${message}');
				return;
			case Success(fields):
				fields;
		};
		final backendRaw = metadata.get("backend");
		var backend = "";
		if (backendRaw != null)
			backend = backendRaw;
		if (backend != "" && backend != "dolt") {
			logDebug(debugLog, 'auto-migrate: skipping Dolt migration for backend "${backend}"');
			return;
		}

		switch WriteTransportAccess.classifyMode(serverMode, proxiedServer) {
			case TransportProxiedServer:
				logDebug(debugLog, "auto-migrate: skipping embedded migration, proxied-server handled after UOW provider init");
				reconcileVersionProxiedServer(beadsDir, databaseName, cliVersion, false, debugLog);

			case TransportDirectServer:
				final doltDir = ConfigProbes.doltDirectory(beadsDir, metadata);
				final stat = OsPkg.stat(doltDir);
				if (stat.value2 != null || stat.value1 == null || !stat.value1.isDir()) {
					logDebug(debugLog, 'auto-migrate: skipping migration, database does not exist: ${doltDir}');
					return;
				}
				reconcileServerVersion(beadsDir, databaseName, cliVersion, false, debugLog);

			case TransportEmbedded:
				final doltDir = ConfigProbes.doltDirectory(beadsDir, metadata);
				final stat = OsPkg.stat(doltDir);
				if (stat.value2 != null || stat.value1 == null || !stat.value1.isDir()) {
					logDebug(debugLog, 'auto-migrate: skipping migration, database does not exist: ${doltDir}');
					return;
				}
				// Upstream `dolt.NewFromConfig` never opens `<beadsDir>/embeddeddolt`.
		}
	}

	/**
		Reconciles `local_metadata.bd_version` and `local_metadata.bd_version_max`
		against a direct Dolt SQL server (`cmd/bd/version_tracking.go:228-283`).

		Probes markers read-only through `ServerSession.open` first so an
		up-to-date workspace or downgrade refusal never opens a writable pool.
		When a forward update is planned (and `strictReadonly` is `false`), runs
		an atomic read-plan-write transaction through `ServerWriteSession.run`
		with `ephemeral: true` (plain SQL `COMMIT`, zero Dolt version commits).

		@param beadsDir Active `.beads` directory path.
		@param databaseName Optional database override (empty uses configured database).
		@param cliVersion Running CLI version (e.g. `"1.2.1"`).
		@param strictReadonly When `true`, refuses writes without opening a write session.
		@param debugLog Optional debug sink (receives upstream `debug.Logf` strings).
		@return Executed `VersionReconcilePlan`, or a storage/validation error.
	**/
	public static function reconcileServerVersion(beadsDir:String, databaseName:String, cliVersion:String, strictReadonly:Bool = false,
			?debugLog:String->Void):StoreResult<VersionReconcilePlan> {
		final validationErr = validateReconcileVersion(cliVersion);
		if (validationErr != null) {
			logDebug(debugLog, 'auto-migrate: failed to reconcile database version: ${validationErr}');
			return Failure(validationErr);
		}
		if (strictReadonly)
			return Failure(ServerUnitOfWorkRunner.ERR_READ_ONLY);

		switch readServerVersionMarkers(beadsDir, databaseName) {
			case Failure(message):
				logDebug(debugLog, 'auto-migrate: failed to open database: ${message}');
				return Failure(message);
			case Success(markers):
				final previewPlan = planVersionReconcile(cliVersion, markers.recorded, markers.highWaterMark);
				if (previewPlan.validationError != null) {
					logDebug(debugLog, 'auto-migrate: failed to reconcile database version: ${previewPlan.validationError}');
					return Failure(previewPlan.validationError);
				}
				if (previewPlan.noOp) {
					logDebug(debugLog, 'auto-migrate: database already at version ${cliVersion} (ro probe)');
					return Success(previewPlan);
				}
				if (previewPlan.downgrade) {
					logDebug(debugLog, 'auto-migrate: refusing downgrade from ${previewPlan.previous} to ${cliVersion}');
					return Success(previewPlan);
				}
		}

		try {
			final outcome = ServerWriteSession.run({
				beadsDir: beadsDir,
				selectedDatabase: databaseName,
				readOnly: false,
				ephemeral: true,
				disableAutoStart: true,
				emitWarningsOnReachable: false
			}, tx -> reconcileVersionInTx(tx, cliVersion));
			return switch outcome {
				case UoWFailed(failure):
					final msg = failure.formattedMessage();
					logDebug(debugLog, 'auto-migrate: failed to reconcile database version: ${msg}');
					Failure(msg);
				case UoWCommitted(plan, _, _):
					if (plan.downgrade) {
						logDebug(debugLog, 'auto-migrate: refusing downgrade from ${plan.previous} to ${cliVersion}');
					} else if (plan.migrated) {
						logDebug(debugLog, 'auto-migrate: successfully migrated database from ${plan.previous} to version ${plan.current}');
					} else {
						logDebug(debugLog, 'auto-migrate: database already at version ${cliVersion}');
					}
					Success(plan);
			};
		} catch (abort:SchemaSkewAbort) {
			logDebug(debugLog, 'auto-migrate: failed to open database: ${abort.message}');
			return Failure(abort.message);
		}
	}

	/**
		Reconciles `local_metadata.bd_version` and `local_metadata.bd_version_max`
		on the proxied-server route (`cmd/bd/version_proxied_server.go:34-56`,
		`internal/storage/uow/version_reconciler.go:64-91`).

		Probes markers read-only via `ProxiedSession.open` first, skipping any
		write pool open on a no-op or downgrade refusal. When an update is needed
		(and `strictReadonly` is `false`), re-reads and writes atomically inside
		one ephemeral `ProxiedWriteSession.run` transaction so concurrent clients
		can never lower `bd_version_max`.

		@param beadsDir Active `.beads` directory path.
		@param databaseName Optional `--database` override (empty uses configured database).
		@param cliVersion Running CLI version (e.g. `"1.2.1"`).
		@param strictReadonly When `true`, refuses writes without opening a write session.
		@param debugLog Optional debug sink (receives upstream `debug.Logf` strings).
		@return Executed `VersionReconcilePlan`, or a storage/validation error.
	**/
	public static function reconcileVersionProxiedServer(beadsDir:String, databaseName:String, cliVersion:String, strictReadonly:Bool = false,
			?debugLog:String->Void):StoreResult<VersionReconcilePlan> {
		final validationErr = validateReconcileVersion(cliVersion);
		if (validationErr != null) {
			logDebug(debugLog, 'reconcile-version: ${validationErr}');
			return Failure(validationErr);
		}
		if (strictReadonly)
			return Failure(ServerUnitOfWorkRunner.ERR_READ_ONLY);

		switch readProxiedVersionMarkers(beadsDir, databaseName) {
			case Failure(message):
				logDebug(debugLog, 'reconcile-version: ${message}');
				return Failure(message);
			case Success(markers):
				final previewPlan = planVersionReconcile(cliVersion, markers.recorded, markers.highWaterMark);
				if (previewPlan.validationError != null) {
					logDebug(debugLog, 'reconcile-version: ${previewPlan.validationError}');
					return Failure(previewPlan.validationError);
				}
				if (previewPlan.noOp)
					return Success(previewPlan);
				if (previewPlan.downgrade) {
					logDebug(debugLog, 'reconcile-version: refused downgrade to ${cliVersion} (db at ${previewPlan.previous})');
					return Success(previewPlan);
				}
		}

		try {
			final outcome = ProxiedWriteSession.run({
				beadsDir: beadsDir,
				databaseOverride: databaseName,
				readOnly: false,
				ephemeral: true
			}, tx -> reconcileVersionInTx(tx, cliVersion));
			return switch outcome {
				case UoWFailed(failure):
					final msg = failure.formattedMessage();
					logDebug(debugLog, 'reconcile-version: ${msg}');
					Failure(msg);
				case UoWCommitted(plan, _, _):
					if (plan.downgrade) {
						logDebug(debugLog, 'reconcile-version: refused downgrade to ${cliVersion} (db at ${plan.previous})');
					} else if (plan.migrated) {
						logDebug(debugLog, 'reconcile-version: migrated ${plan.previous} -> ${plan.current}');
					}
					Success(plan);
			};
		} catch (abort:SchemaSkewAbort) {
			logDebug(debugLog, 'reconcile-version: ${abort.message}');
			return Failure(abort.message);
		}
	}

	/**
		Reads `.beads/metadata.json` (falling back to legacy `.beads/config.json`
		or `DefaultConfig()` when absent), records `last_bd_version = currentVersion`
		while preserving all other JSON keys, and atomically writes `metadata.json`
		with mode `0600` (`cmd/bd/upgrade.go:187-200`, `internal/configfile/configfile.go:82-176`).

		@param beadsDir Active `.beads` directory path.
		@param currentVersion Current CLI version to record under `last_bd_version`.
		@return Typed `MetadataAckOutcome` distinguishing load vs save failures.
	**/
	public static function acknowledgeMetadataVersion(beadsDir:String, currentVersion:String):MetadataAckOutcome {
		final configPath = FilepathPkg.join(beadsDir, "metadata.json");
		final legacyPath = FilepathPkg.join(beadsDir, "config.json");
		var raw:Null<String> = null;
		var fromLegacy = false;

		switch readRegularFileBounded(configPath, MAX_METADATA_FILE_BYTES) {
			case Failure(err):
				return MetadataLoadFailed('reading config: ${err}');
			case Success(content) if (content != null):
				raw = content;
			case Success(_):
				switch readRegularFileBounded(legacyPath, MAX_METADATA_FILE_BYTES) {
					case Failure(legacyErr):
						return MetadataLoadFailed('reading legacy config: ${legacyErr}');
					case Success(legacyContent) if (legacyContent != null):
						raw = legacyContent;
						fromLegacy = true;
					case Success(_):
				}
		}

		final updated = switch updateMetadataJsonForAck(raw, currentVersion, path -> FilepathPkg.isAbs(path)) {
			case Failure(message):
				final prefix = fromLegacy ? "parsing legacy config" : "parsing config";
				return MetadataLoadFailed('${prefix}: ${message}');
			case Success(value):
				value;
		};

		switch AtomicFileWriter.writeStringNoSymlink(configPath, updated.encoded, MODE_0600) {
			case AtomicWritten:
			case AtomicCreateFailed(message):
				return MetadataSaveFailed('writing config: ${message}');
			case AtomicWriteFailed(message):
				return MetadataSaveFailed('writing config: ${message}');
			case AtomicFinalizeFailed(message):
				return MetadataSaveFailed('writing config: ${message}');
		}

		if (fromLegacy)
			OsPkg.remove(legacyPath);

		return MetadataAcked(updated.previousVersion, currentVersion);
	}

	/**
		Reads `last_bd_version` from `<beadsDir>/metadata.json`, returning `""`
		when the file is absent, unreadable, or lacks the field.

		@param beadsDir Active `.beads` directory path.
		@return Recorded `last_bd_version` value, or `""`.
	**/
	public static function readMetadataLastBdVersion(beadsDir:String):String {
		if (beadsDir == "")
			return "";
		final raw = switch readRegularFileBounded(FilepathPkg.join(beadsDir, "metadata.json"), MAX_METADATA_FILE_BYTES) {
			case Success(content) if (content != null): content;
			case Success(_) | Failure(_): return "";
		};
		return switch updateMetadataJsonForAck(raw, "", path -> FilepathPkg.isAbs(path)) {
			case Success(value): value.previousVersion;
			case Failure(_): "";
		};
	}

	/** Loads decoded workspace metadata fields for `autoMigrateOnVersionBump` without rewriting legacy files. */
	static function loadWorkspaceMetadataForAutoMigrate(beadsDir:String):StoreResult<Map<String, String>> {
		return switch readMetadataFields(beadsDir) {
			case MetadataAbsent:
				Success(new Map<String, String>());
			case MetadataFields(fields):
				Success(fields);
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				if (legacy == null)
					return Failure("parsing legacy config");
				Success(legacy);
			case MetadataFieldsUndecodable(message):
				Failure(message);
			case MetadataFieldsUnsupported:
				Failure("unsupported config");
		};
	}

	/** Opens a read-only direct `ServerSession` and reads both `local_metadata` version markers. */
	static function readServerVersionMarkers(beadsDir:String, databaseName:String):StoreResult<VersionMarkers> {
		try {
			final opened = ServerSession.open(beadsDir, false, databaseName);
			return readMarkersFromOpenedSession(opened);
		} catch (abort:SchemaSkewAbort) {
			return Failure(abort.message);
		}
	}

	/** Opens a read-only `ProxiedSession` and reads both `local_metadata` version markers. */
	static function readProxiedVersionMarkers(beadsDir:String, databaseName:String):StoreResult<VersionMarkers> {
		try {
			final opened = ProxiedSession.open(beadsDir, databaseName);
			return readMarkersFromOpenedSession(opened);
		} catch (abort:SchemaSkewAbort) {
			return Failure(abort.message);
		}
	}

	/** Executes a read-only marker lookup on an opened `ServerSession` and closes its pool cleanly. */
	static function readMarkersFromOpenedSession(opened:ServerSessionOpen):StoreResult<VersionMarkers> {
		return switch opened {
			case ServerSessionUnavailable(message, _):
				Failure(message);
			case ServerSessionOpened(session, _):
				final readResult = try {
					session.read(ContextPkg.background(), (ctx, tx) -> readVersionMarkersInReadTx(ctx, tx));
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				};
				final closeFailures = session.close();
				final combined:ServerRead<StoreResult<VersionMarkers>> = switch readResult {
					case ServerReadNotStarted(message, cleanup):
						ServerReadNotStarted(message, cleanup.concat(closeFailures));
					case ServerReadFinished(value, cleanup):
						ServerReadFinished(value, cleanup.concat(closeFailures));
				};
				ServerSession.unwrapRead(combined);
		};
	}

	/** Reads `local_metadata.bd_version` and `local_metadata.bd_version_max` inside one read-only SQL tx. */
	static function readVersionMarkersInReadTx(ctx:Context, tx:Tx):StoreResult<VersionMarkers> {
		final recorded = switch SqlCustomConfigReader.readLocalMetadata(ctx, tx, METADATA_KEY_VERSION) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		final highWaterMark = switch SqlCustomConfigReader.readLocalMetadata(ctx, tx, METADATA_KEY_VERSION_MAX) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		return Success({
			recorded: recorded,
			highWaterMark: highWaterMark
		});
	}

	/** Runs the read-plan-write version reconciliation body inside one `UnitOfWorkTx`. */
	static function reconcileVersionInTx(tx:UnitOfWorkTx, cliVersion:String):UnitOfWorkBodyOutcome<VersionReconcilePlan> {
		final validationErr = validateReconcileVersion(cliVersion);
		if (validationErr != null)
			return TxAbort(ValidationFailed, validationErr);

		final recorded = switch readLocalMetadataInTx(tx, METADATA_KEY_VERSION) {
			case Failure(message): return TxAbort(StorageError, message);
			case Success(value): value;
		};
		final highWaterMark = switch readLocalMetadataInTx(tx, METADATA_KEY_VERSION_MAX) {
			case Failure(message): return TxAbort(StorageError, message);
			case Success(value): value;
		};

		final plan = planVersionReconcile(cliVersion, recorded, highWaterMark);
		if (plan.validationError != null)
			return TxAbort(ValidationFailed, plan.validationError);

		if (plan.recordVersion) {
			final setErr = setLocalMetadataInTx(tx, METADATA_KEY_VERSION, plan.current);
			if (setErr != null)
				return TxAbort(StorageError, setErr);
		}
		if (plan.recordHighWaterMark) {
			final setMaxErr = setLocalMetadataInTx(tx, METADATA_KEY_VERSION_MAX, plan.current);
			if (setMaxErr != null)
				return TxAbort(StorageError, setMaxErr);
		}

		// local_metadata is dolt-ignored, so no Dolt version commit is needed.
		return TxCommit(plan, "");
	}

	/** Reads one `local_metadata` key inside an active transaction (`""` when missing). */
	static function readLocalMetadataInTx(tx:UnitOfWorkTx, key:String):StoreResult<String> {
		final queried = tx.queryStrings("SELECT value FROM local_metadata WHERE `key` = ?", [key]);
		if (queried.error != null)
			return Failure('get local metadata ${key}: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.err();
			rows.close();
			if (rowErr != null)
				return Failure('get local metadata ${key}: ${rowErr.toString()}');
			return Success("");
		}
		final value = go.NativePointer.of("");
		final scanErr = rows.scan(value);
		if (scanErr != null) {
			rows.close();
			return Failure('get local metadata ${key}: ${scanErr.toString()}');
		}
		final closeErr = rows.close();
		if (closeErr != null)
			return Failure('get local metadata ${key}: ${closeErr.toString()}');
		return Success(value.get());
	}

	/** Upserts one `local_metadata` key inside an active transaction. */
	static function setLocalMetadataInTx(tx:UnitOfWorkTx, key:String, value:String):Null<String> {
		final res = tx.execStrings("REPLACE INTO local_metadata (`key`, value) VALUES (?, ?)", [key, value]);
		if (res.error == null)
			return null;
		return 'set local metadata ${key}: ${res.error.text()}';
	}

	/** Reads `path` only when `os.Lstat` confirms a non-symlink regular file within `maxBytes`. */
	static function readRegularFileBounded(path:String, maxBytes:Int):StoreResult<Null<String>> {
		final cleaned = FilepathPkg.clean(path);
		final lstat = OsPkg.lstat(cleaned);
		if (lstat.value2 != null) {
			if (OsPkg.isNotExist(lstat.value2))
				return Success(null);
			return Failure(lstat.value2.text());
		}
		final info = lstat.value1;
		if (info == null)
			return Failure('missing file metadata for ${cleaned}');
		final mode = info.mode();
		if (mode.isSymlink() || !mode.isRegular())
			return Failure('refusing non-regular or symlinked file: ${cleaned}');
		final size = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
		if (Int64.compare(size, Int64.ofInt(0)) < 0 || Int64.compare(size, Int64.ofInt(maxBytes)) > 0)
			return Failure('file exceeds ${maxBytes} bytes: ${cleaned}');
		final read = OsPkg.readFile(cleaned);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return Success(null);
			return Failure(read.value2.text());
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		if (raw.length > maxBytes)
			return Failure('file exceeds ${maxBytes} bytes: ${cleaned}');
		return Success(raw);
	}

	/** Writes one debug line when a debug sink was supplied by the caller. */
	static function logDebug(debugLog:Null<String->Void>, line:String):Void {
		if (debugLog != null)
			debugLog(line);
	}
}
