package beadshx.workspace;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.store.AtomicFileWriter;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.StoreResult;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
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
	(`cmd/bd/version_tracking.go`, `internal/workapi/storeversionreconciler`,
	`cmd/bd/upgrade.go:187-200`, `beadshx-m12-03`).

	Why: isolates all OS file I/O (`.local_version` mode `0600`, atomic
	`metadata.json` updates) and transactional `local_metadata` SQL reconciliation
	(`EmbeddedWriteAccess.runTx`) behind one `@:goNative` boundary while keeping
	every decision rule pure and target-neutral in `VersionTrackingRules.hx`.
**/
@:goNative
final class VersionTracker {
	/** Mode `0o600` matching upstream `writeLocalVersion` and `configfile.Config.Save`. */
	static inline final MODE_0600 = 384;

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
		final read = OsPkg.readFile(path);
		if (read.value2 != null)
			return "";
		return goTrimSpace(BytesPkg.newBuffer(read.value1).stringValue());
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
		Reconciles `local_metadata.bd_version` and `local_metadata.bd_version_max`
		inside one `EmbeddedWriteAccess.runTx` transaction without adding any
		method to `EmbeddedWritePort` (`storeversionreconciler.ReconcileVersion`,
		`internal/workapi/storeversionreconciler/versionreconciler.go:50-76`).

		Because `local_metadata` is Dolt-ignored, commits with an empty Dolt
		commit message (`TxCommit(plan, "")`) so zero Dolt version commits are
		created. Refuses to overwrite either marker when `cliVersion` is below
		`bd_version` or `bd_version_max`.

		@param beadsDir Active `.beads` directory path.
		@param databaseName Selected embedded Dolt database name.
		@param cliVersion Running CLI version (e.g. `"1.2.1"`).
		@return Executed `VersionReconcilePlan`, or a storage/validation error.
	**/
	public static function reconcileEmbeddedVersion(beadsDir:String, databaseName:String, cliVersion:String):StoreResult<VersionReconcilePlan> {
		final validationErr = validateReconcileVersion(cliVersion);
		if (validationErr != null)
			return Failure(validationErr);

		return EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> reconcileVersionInTx(tx, cliVersion), "");
	}

	/**
		Best-effort pre-run version-bump database reconciliation matching
		`autoMigrateOnVersionBump` (`cmd/bd/version_tracking.go:169-283`,
		`cmd/bd/main.go:1420-1422`).

		Runs only when an upgrade was detected (`state.upgraded`), not in
		`strictReadonly` or `previewMode`, on embedded Dolt (not server or proxied
		mode), and when `<beadsDir>/embeddeddolt` exists on disk. Never aborts
		the command on error; outcomes are logged via `debugLog` when provided.

		@param beadsDir Active `.beads` directory path.
		@param databaseName Selected embedded Dolt database name.
		@param cliVersion Running CLI version (e.g. `"1.2.1"`).
		@param state Per-invocation upgrade state from `trackLocalVersion`.
		@param strictReadonly `true` when strict read-only mode forbids mutations.
		@param previewMode `true` when `--dry-run` or `--inspect` is active.
		@param serverMode `true` when the workspace opens a Dolt SQL server.
		@param proxiedServer `true` when the workspace runs in proxied-server mode.
		@param debugLog Optional debug sink (receives newline-terminated log lines).
	**/
	public static function autoMigrateOnVersionBump(beadsDir:String, databaseName:String, cliVersion:String, state:UpgradeSessionState, strictReadonly:Bool,
			previewMode:Bool, serverMode:Bool, proxiedServer:Bool, ?debugLog:String->Void):Void {
		if (!state.upgraded || strictReadonly || previewMode)
			return;
		if (beadsDir == "") {
			logDebug(debugLog, "auto-migrate: skipping migration, no beads directory\n");
			return;
		}
		if (proxiedServer) {
			logDebug(debugLog, "auto-migrate: skipping embedded migration, proxied-server handled after UOW provider init\n");
			return;
		}
		if (serverMode)
			return;

		final embeddedDir = FilepathPkg.join(beadsDir, "embeddeddolt");
		final stat = OsPkg.stat(embeddedDir);
		if (stat.value2 != null || stat.value1 == null || !stat.value1.isDir()) {
			logDebug(debugLog, 'auto-migrate: skipping migration, database does not exist: ${embeddedDir}\n');
			return;
		}

		final outcome = try reconcileEmbeddedVersion(beadsDir, databaseName, cliVersion) catch (err:haxe.Exception) Failure(err.message);
		switch outcome {
			case Failure(message):
				logDebug(debugLog, 'auto-migrate: failed to reconcile database version: ${message}\n');
			case Success(plan):
				if (plan.downgrade)
					logDebug(debugLog, 'auto-migrate: refusing downgrade from ${plan.previous} to ${cliVersion}\n');
				else if (plan.migrated)
					logDebug(debugLog, 'auto-migrate: successfully migrated database from ${plan.previous} to version ${plan.current}\n');
				else
					logDebug(debugLog, 'auto-migrate: database already at version ${cliVersion}\n');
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

		final read = OsPkg.readFile(configPath);
		final readErr = read.value2;
		if (readErr != null) {
			if (!OsPkg.isNotExist(readErr))
				return MetadataLoadFailed('reading config: ${readErr.text()}');

			final legacyRead = OsPkg.readFile(legacyPath);
			final legacyErr = legacyRead.value2;
			if (legacyErr != null) {
				if (!OsPkg.isNotExist(legacyErr))
					return MetadataLoadFailed('reading legacy config: ${legacyErr.text()}');
			} else {
				raw = BytesPkg.newBuffer(legacyRead.value1).stringValue();
				fromLegacy = true;
			}
		} else {
			raw = BytesPkg.newBuffer(read.value1).stringValue();
		}

		final updated = switch updateMetadataJsonForAck(raw, currentVersion, path -> FilepathPkg.isAbs(path)) {
			case Failure(message):
				final prefix = fromLegacy ? "parsing legacy config" : "parsing config";
				return MetadataLoadFailed('${prefix}: ${message}');
			case Success(value):
				value;
		};

		switch AtomicFileWriter.writeString(configPath, updated.encoded, MODE_0600) {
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
		final read = OsPkg.readFile(FilepathPkg.join(beadsDir, "metadata.json"));
		if (read.value2 != null)
			return "";
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		return switch updateMetadataJsonForAck(raw, "", path -> FilepathPkg.isAbs(path)) {
			case Success(value): value.previousVersion;
			case Failure(_): "";
		};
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
		final queried = tx.queryNative("SELECT value FROM local_metadata WHERE `key` = ?", key);
		if (queried.error != null)
			return Failure('get local metadata ${key}: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.err();
			rows.close();
			return rowErr == null ? Success("") : Failure('get local metadata ${key}: ${rowErr.toString()}');
		}
		final value = go.NativePointer.of("");
		final scanErr = rows.scan(value);
		if (scanErr != null) {
			rows.close();
			return Failure('get local metadata ${key}: ${scanErr.toString()}');
		}
		final closeErr = rows.close();
		return closeErr == null ? Success(value.get()) : Failure('get local metadata ${key}: ${closeErr.toString()}');
	}

	/** Upserts one `local_metadata` key inside an active transaction. */
	static function setLocalMetadataInTx(tx:UnitOfWorkTx, key:String, value:String):Null<String> {
		final res = tx.execNative("REPLACE INTO local_metadata (`key`, value) VALUES (?, ?)", key, value);
		return res.error == null ? null : 'set local metadata ${key}: ${res.error.text()}';
	}

	/** Writes one debug line when a debug sink was supplied by the caller. */
	static function logDebug(debugLog:Null<String->Void>, line:String):Void {
		if (debugLog != null)
			debugLog(line);
	}
}
