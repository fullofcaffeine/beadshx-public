package beadshx.cli;

import beadshx.cli.BackupView.clientServerShareFilesystem;
import beadshx.cli.BackupView.isBackupAutoEnabled;
import beadshx.cli.BackupView.shouldSkipAutoBackupThrottle;
import beadshx.cli.BackupView.shouldSkipAutoBackupUnchanged;
import beadshx.config.ConfigKeys.ConfigSource;
import beadshx.config.ConfigShow.WorkspaceMetadataFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.config.LayeredConfig.gitHasRemote;
import beadshx.config.LayeredConfig.gitOutput;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.BackupFiles;
import beadshx.store.BackupStoreAccess;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;

/**
	Post-run automatic Dolt-native backup pipeline (`maybeAutoBackup`,
	`cmd/bd/backup_auto.go:93-176` and `runBackupExport`,
	`cmd/bd/backup_export.go:127-185`).

	Why: after any successful non-readonly store command in an embedded
	workspace, upstream automatically syncs a Dolt-native backup to
	`.beads/backup/` (or `backup.git-repo`) when `backup.enabled` is true or
	auto-enabled by a git remote, throttled by `backup.interval` (default 15m)
	and skipped when `HASHOF('HEAD')` is unchanged.

	How: executes the exact 8-step upstream pipeline after command success,
	persists the attempt timestamp on export failure so failing backups still
	throttle (preventing retry storms), and never changes the command exit code.
**/
@:goNative
final class AutoBackupRunner {
	static var remoteFsSkipNoticeEmitted = false;

	/**
		Runs the post-run auto-backup pipeline for an already-authorized
		embedded workspace command (`BD_GIT_HOOK=1`, strict `--readonly`,
		proxied-server mode, and non-store commands are filtered by caller or
		checked here defensively).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name (empty uses workspace default).
		@param workDir Optional `-C` directory override (empty uses process CWD).
		@param config Workspace-bound `LayeredConfig`.
		@param quiet Whether `--quiet` is active.
		@param jsonOutput Whether `--json` output mode is active.
		@param writeStderr Writer for non-fatal warnings and one-time notices.
		@param debugLog Writer for `BD_DEBUG` diagnostic lines.
	**/
	public static function maybeRun(beadsDir:String, databaseName:String, workDir:String, config:LayeredConfig, quiet:Bool, jsonOutput:Bool,
			writeStderr:String->Void, debugLog:String->Void):Void {
		// Step 1: Skip when invoked inside a git hook.
		if (environmentValue("BD_GIT_HOOK") == "1") {
			debugLog("backup: skipping — running as git hook\n");
			return;
		}

		// Step 2: Check effective backup.enabled (explicit value > embedded + git remote).
		final sourceIsDefault = config.source("backup.enabled") == DefaultSource;
		final sharedServer = config.sharedServerMode();
		final hasRemote = sourceIsDefault && !sharedServer ? hasGitRemote(workDir) : false;
		if (!isBackupAutoEnabled(sourceIsDefault, config.getBool("backup.enabled"), sharedServer, hasRemote))
			return;

		// Step 3: Verify an embedded backup store driver is linked in this build.
		if (!BackupStoreAccess.isAvailable())
			return;

		try {
			// Step 4: Verify client and server share a filesystem for file:// backups.
			if (!workspaceSharesFilesystem(beadsDir, config)) {
				if (!remoteFsSkipNoticeEmitted) {
					remoteFsSkipNoticeEmitted = true;
					if (!quiet && !jsonOutput) {
						writeStderr("Info: auto-backup skipped — server filesystem differs "
							+ "from client (BEADS_DOLT_SERVER_HOST is non-localhost).\n"
							+ "      Configure backup.url=s3://... or run `bd backup` "
							+ "manually for cross-filesystem backups.\n");
					}
				}
				debugLog("backup: skipping — server on remote filesystem\n");
				return;
			}

			// Step 5: Resolve/create backupDir and load backup_state.json.
			final dir = switch BackupFiles.resolveBackupDir(beadsDir, config.getString("backup.git-repo"), writeStderr, goTrimSpace(workDir)) {
				case Failure(message):
					writeStderr('Warning: auto-backup skipped: ${message}\n');
					return;
				case Success(path):
					path;
			};

			final state = switch BackupFiles.loadBackupState(dir) {
				case Failure(message):
					writeStderr('Warning: auto-backup skipped: ${message}\n');
					return;
				case Success(loaded):
					loaded;
			};

			// Step 6: Enforce backup.interval throttle (default 15m).
			final parsedInterval = BackupFiles.parseViperDuration(config.getString("backup.interval"));
			final interval = parsedInterval.seconds() == 0 ? TimePkg.parseDuration("15m").value1 : parsedInterval;
			final tsZero = BackupFiles.isTimestampZero(state.timestamp);
			final elapsedSeconds = tsZero ? 0.0 : BackupFiles.elapsedSecondsSince(state.timestamp);
			if (shouldSkipAutoBackupThrottle(tsZero, elapsedSeconds, interval.seconds())) {
				debugLog('backup: throttled (last backup ${BackupFiles.sinceRoundedSeconds(state.timestamp)} ago, interval ${interval.toString()})\n');
				return;
			}

			// Step 7: Change detection via SELECT HASHOF('HEAD').
			final currentCommit = switch BackupStoreAccess.currentCommit(beadsDir, databaseName) {
				case Failure(message):
					writeStderr('Warning: auto-backup skipped: failed to get current commit: ${message}\n');
					return;
				case Success(hash):
					hash;
			};
			if (shouldSkipAutoBackupUnchanged(currentCommit, state.lastDoltCommit)) {
				debugLog("backup: no changes since last backup\n");
				return;
			}

			// Step 8: Sync Dolt-native backup to dir and persist backup_state.json.
			switch BackupStoreAccess.backupDatabase(beadsDir, databaseName, dir, false) {
				case Failure(err):
					// Persist attempt timestamp on failure while keeping last_dolt_commit unchanged
					// so subsequent commands honor the throttle window instead of retry-storming.
					switch BackupFiles.saveBackupState(dir, {
						lastDoltCommit: state.lastDoltCommit,
						timestamp: BackupFiles.nowUtcRfc3339Nano()
					}) {
						case Failure(saveErr):
							debugLog('backup: failed to persist throttle state after error: ${saveErr}\n');
						case Success(_):
					}
					if (!quiet && !jsonOutput)
						writeStderr('Warning: auto-backup failed: ${err}\n');
					debugLog('backup: error: ${err}\n');
					return;
				case Success(_):
			}

			final postCommit = switch BackupStoreAccess.currentCommit(beadsDir, databaseName) {
				case Failure(message):
					if (!quiet && !jsonOutput)
						writeStderr('Warning: auto-backup failed: failed to get current commit for state: ${message}\n');
					debugLog('backup: error: failed to get current commit for state: ${message}\n');
					return;
				case Success(hash):
					hash;
			};

			switch BackupFiles.saveBackupState(dir, {
				lastDoltCommit: postCommit,
				timestamp: BackupFiles.nowUtcRfc3339Nano()
			}) {
				case Failure(message):
					if (!quiet && !jsonOutput)
						writeStderr('Warning: auto-backup failed: ${message}\n');
					debugLog('backup: error: ${message}\n');
					return;
				case Success(_):
			}

			debugLog("backup: completed successfully\n");
		} catch (error:haxe.Exception) {
			// Auto-backup must never change a successful command's exit code.
			if (!quiet && !jsonOutput)
				writeStderr('Warning: auto-backup failed: ${error.message}\n');
			debugLog('backup: error: ${error.message}\n');
		}
	}

	/**
		Evaluates `clientServerShareFilesystem` using `BEADS_DOLT_SERVER_HOST`,
		`<beadsDir>/metadata.json`, and `config.getString("dolt.host")`.
	**/
	static function workspaceSharesFilesystem(beadsDir:String, config:LayeredConfig):Bool {
		final envHost = environmentValue("BEADS_DOLT_SERVER_HOST");
		var doltMode = "";
		var metaHost = "";
		if (envHost == "" && beadsDir != "") {
			switch readMetadataFields(beadsDir) {
				case MetadataFields(fields):
					final mode = fields.get("dolt_mode");
					final host = fields.get("dolt_server_host");
					if (mode != null)
						doltMode = mode;
					if (host != null)
						metaHost = host;
				case MetadataAbsent | MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported | MetadataFieldsLegacyOnly:
			}
		}
		return clientServerShareFilesystem(envHost, doltMode, metaHost, config.getString("dolt.host"));
	}

	/** Checks `git remote` in `workDir` (when `-C` is set) or the process working directory. */
	static function hasGitRemote(workDir:String):Bool {
		final trimmed = goTrimSpace(workDir);
		if (trimmed == "")
			return gitHasRemote();
		final out = gitOutput(trimmed, ["remote"]);
		return out != null && goTrimSpace(out) != "";
	}
}
