package beadshx.cli.commands;

import beadshx.cli.BackupView.BACKUP_EXPORT_NAME;
import beadshx.cli.BackupView.BACKUP_SERVER_ROUTE_UNAVAILABLE;
import beadshx.cli.BackupView.DEFAULT_DOLT_BACKUP_NAME;
import beadshx.cli.BackupView.DoltBackupConfigRecord;
import beadshx.cli.BackupView.DoltBackupStateRecord;
import beadshx.cli.BackupView.backupGroupHelp;
import beadshx.cli.BackupView.backupInitHelp;
import beadshx.cli.BackupView.backupRemoveHelp;
import beadshx.cli.BackupView.backupRestoreHelp;
import beadshx.cli.BackupView.backupSyncHelp;
import beadshx.cli.BackupView.extractAddressConflictName;
import beadshx.cli.BackupView.extractUsageSection;
import beadshx.cli.BackupView.isBackupAlreadyExistsError;
import beadshx.cli.BackupView.isBackupAutoEnabled;
import beadshx.cli.BackupView.isBackupNotConfiguredError;
import beadshx.cli.BackupView.isNothingToCommitError;
import beadshx.cli.BackupView.renderBackupInitHuman;
import beadshx.cli.BackupView.renderBackupInitJson;
import beadshx.cli.BackupView.renderBackupRemoveHuman;
import beadshx.cli.BackupView.renderBackupRemoveJson;
import beadshx.cli.BackupView.renderBackupRestoreHuman;
import beadshx.cli.BackupView.renderBackupStatusHuman;
import beadshx.cli.BackupView.renderBackupStatusRawJson;
import beadshx.cli.BackupView.renderBackupSyncHuman;
import beadshx.cli.BackupView.renderBackupSyncJson;
import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.ConfigKeys.ConfigSource;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.gitHasRemote;
import beadshx.config.LayeredConfig.gitOutput;
import beadshx.diagnostic.Diagnostic.untypedError;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.BackupFiles;
import beadshx.store.BackupStoreAccess;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;
import haxe.Int64;

/**
	Per-domain handler for `bd backup`, `bd backup init`/`add`, `bd backup sync`,
	`bd backup remove`/`rm`, `bd backup restore`, and `bd backup status`
	(`cmd/bd/backup.go`, `cmd/bd/backup_dolt.go`, `cmd/bd/backup_export.go`,
	`cmd/bd/backup_restore.go`, `beadshx-m12-04`, `beadshx-m12-05`).

	Why: provides full Dolt-native backup destination management, restore, and
	status inspection through `BackupStoreAccess` + `BackupFiles` without
	modifying `EmbeddedWritePort`, `EmbeddedStorePort`, or `SqlWriteBoundary`.
**/
final class BackupCommand implements CommandGroupSpec {
	public final name:String = "backup";

	/** Creates the `backup` command group handler. */
	public function new() {}

	/** Reports whether `command` belongs to the `backup` command group. */
	public function handles(command:Command):Bool {
		return switch command {
			case Backup | BackupInit | BackupSync | BackupRemove | BackupRestore | BackupStatus: true;
			case _: false;
		};
	}

	/**
		Executes bare `bd backup` (prints group help and exits 0) or dispatches
		`init`/`sync`/`remove`/`restore`/`status` inside the standard workspace store lifecycle.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit code (`0` on success, `1` on error).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		if (invocation.command == Backup) {
			ctx.output.writeStdout(backupGroupHelp(ctx.upstreamGlobalFlags()));
			return 0;
		}
		return ctx.withIssueQuery(invocation, (_, location) -> runWithWorkspace(ctx, invocation, location));
	}

	/** Dispatches one runnable `bd backup <subcmd>` against the resolved workspace. */
	function runWithWorkspace(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		return switch invocation.command {
			case BackupInit: runInit(ctx, invocation, location);
			case BackupSync: runSync(ctx, invocation, location);
			case BackupRemove: runRemove(ctx, invocation, location);
			case BackupRestore: runRestore(ctx, invocation, location);
			case BackupStatus: runStatus(ctx, invocation, location);
			case _: 1;
		};
	}

	/** Executes `bd backup init <path>` (alias `add`). */
	function runInit(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final usage = extractUsageSection(backupInitHelp(ctx.upstreamGlobalFlags()));
		if (location.proxiedServer)
			return failUnsilencedProxied(ctx, invocation.output, "backup init is not supported in proxied-server mode", usage);
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(BACKUP_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);
		final readOnly = ctx.strictReadonly(invocation, config);
		final databaseName = selectedDatabaseName(invocation, location);
		final backupUrl = BackupFiles.resolveDoltBackupUrlNative(invocation.backupPath, goTrimSpace(invocation.directory));

		switch BackupStoreAccess.backupAdd(location.path, databaseName, DEFAULT_DOLT_BACKUP_NAME, backupUrl, readOnly) {
			case Success(_):
			case Failure(addErr):
				if (isBackupAlreadyExistsError(addErr)) {
					BackupStoreAccess.backupRemove(location.path, databaseName, DEFAULT_DOLT_BACKUP_NAME, readOnly);
					switch BackupStoreAccess.backupAdd(location.path, databaseName, DEFAULT_DOLT_BACKUP_NAME, backupUrl, readOnly) {
						case Failure(updateErr):
							return failUnsilenced(ctx, 'failed to update backup destination: ${updateErr}', usage);
						case Success(_):
					}
				} else {
					final conflict = extractAddressConflictName(addErr);
					if (conflict != "") {
						BackupStoreAccess.backupRemove(location.path, databaseName, conflict, readOnly);
						switch BackupStoreAccess.backupAdd(location.path, databaseName, DEFAULT_DOLT_BACKUP_NAME, backupUrl, readOnly) {
							case Failure(reAddErr):
								return failUnsilenced(ctx, 'failed to add backup destination: ${reAddErr}', usage);
							case Success(_):
						}
					} else {
						return failUnsilenced(ctx, 'failed to add backup destination: ${addErr}', usage);
					}
				}
		}

		switch BackupFiles.saveDoltBackupConfig(location.path, backupUrl) {
			case Failure(message):
				ctx.output.writeStderr('Warning: backup registered but failed to save config: ${message}\n');
			case Success(_):
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderBackupInitJson(backupUrl, DEFAULT_DOLT_BACKUP_NAME)));

		ctx.output.writeStdout(renderBackupInitHuman(backupUrl));
		return 0;
	}

	/** Executes `bd backup sync`. */
	function runSync(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final usage = extractUsageSection(backupSyncHelp(ctx.upstreamGlobalFlags()));
		if (location.proxiedServer)
			return failUnsilencedProxied(ctx, invocation.output, "backup sync is not supported in proxied-server mode", usage);
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(BACKUP_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);
		final readOnly = ctx.strictReadonly(invocation, config);
		final databaseName = selectedDatabaseName(invocation, location);

		switch BackupStoreAccess.commitPending(location.path, databaseName, "bd: pre-backup commit", readOnly) {
			case Success(_):
			case Failure(message):
				if (!isNothingToCommitError(message))
					ctx.output.writeStderr('Warning: failed to commit pending changes: ${message}\n');
		}

		final started = TimePkg.now();
		switch BackupStoreAccess.backupSync(location.path, databaseName, DEFAULT_DOLT_BACKUP_NAME, readOnly) {
			case Success(_):
			case Failure(syncErr):
				if (isBackupNotConfiguredError(syncErr))
					return failUnsilenced(ctx, "no backup destination configured. Run 'bd backup init <path>' first", usage);
				return failUnsilenced(ctx, 'backup sync failed: ${syncErr}', usage);
		}
		final elapsed = TimePkg.since(started);
		final elapsedText = elapsed.toString();

		switch BackupFiles.saveDoltBackupState(location.path, elapsedText) {
			case Failure(message):
				ctx.output.writeStderr('Warning: backup synced but failed to update state: ${message}\n');
			case Success(_):
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderBackupSyncJson(elapsedText)));

		ctx.output.writeStdout(renderBackupSyncHuman(BackupFiles.durationRoundMillisString(elapsed)));
		return 0;
	}

	/** Executes `bd backup remove` (alias `rm`). */
	function runRemove(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final usage = extractUsageSection(backupRemoveHelp(ctx.upstreamGlobalFlags()));
		if (location.proxiedServer)
			return failUnsilencedProxied(ctx, invocation.output, "backup remove is not supported in proxied-server mode", usage);
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(BACKUP_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);
		final readOnly = ctx.strictReadonly(invocation, config);
		final databaseName = selectedDatabaseName(invocation, location);

		switch BackupStoreAccess.backupRemove(location.path, databaseName, DEFAULT_DOLT_BACKUP_NAME, readOnly) {
			case Success(_):
			case Failure(removeErr):
				if (isBackupNotConfiguredError(removeErr))
					return failUnsilenced(ctx, "no backup destination configured", usage);
				return failUnsilenced(ctx, 'failed to remove backup: ${removeErr}', usage);
		}

		// Best-effort cleanup of auto-export remote if present.
		BackupStoreAccess.backupRemove(location.path, databaseName, BACKUP_EXPORT_NAME, readOnly);
		BackupFiles.removeDoltBackupFiles(location.path);

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderBackupRemoveJson()));

		ctx.output.writeStdout(renderBackupRemoveHuman());
		return 0;
	}

	/**
		Executes `bd backup restore [path] [--force]` (`cmd/bd/backup_restore.go:34-166`).

		Resolves the backup source directory (explicit `[path]` or default
		`backupDir()`), validates it before mutating storage, runs
		`CALL DOLT_BACKUP('restore', ['--force',] url, db)`, syncs `_project_id`
		into `metadata.json` when `--force` is set, registers `"default"` backup
		remote and `.beads/dolt-backup.json`, commits `"bd backup restore"`, and
		prints `✓ Restore complete` in human mode (nothing in `--json` mode).
	**/
	function runRestore(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final usage = extractUsageSection(backupRestoreHelp(ctx.upstreamGlobalFlags()));
		if (location.proxiedServer)
			return failUnsilencedProxied(ctx, invocation.output, "backup restore is not supported in proxied-server mode", usage);
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(BACKUP_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);
		final readOnly = ctx.strictReadonly(invocation, config);
		final databaseName = selectedDatabaseName(invocation, location);
		final workDir = goTrimSpace(invocation.directory);

		final resolvedDir = if (invocation.backupPath != "") {
			switch BackupFiles.validateBackupRestoreDir(invocation.backupPath, workDir) {
				case Failure(message): return failUnsilenced(ctx, message, usage);
				case Success(path): path;
			}
		} else {
			final dir = switch BackupFiles.resolveBackupDir(location.path, config.getString("backup.git-repo"), msg -> ctx.output.writeStderr(msg), workDir) {
				case Failure(message): return failUnsilenced(ctx, 'failed to find backup directory: ${message}', usage);
				case Success(path): path;
			};
			switch BackupFiles.validateBackupRestoreDir(dir, "") {
				case Failure(message): return failUnsilenced(ctx, message, usage);
				case Success(path): path;
			}
		};

		final force = invocation.backupRestoreForce;
		switch BackupStoreAccess.backupRestore(location.path, databaseName, resolvedDir, force, readOnly) {
			case Failure(restoreErr):
				return failUnsilenced(ctx, restoreErr, usage);
			case Success(_):
		}

		// After a --force restore, sync _project_id into metadata.json so subsequent opens pass identity checks.
		if (force) {
			switch BackupStoreAccess.getMetadata(location.path, databaseName, "_project_id") {
				case Failure(metaErr):
					ctx.output.writeStderr('Warning: failed to sync project ID after restore: ${metaErr}\n');
				case Success(dbId):
					if (dbId != "") {
						switch BackupFiles.syncMetadataProjectId(location.path, dbId) {
							case Failure(syncErr):
								ctx.output.writeStderr('Warning: failed to sync project ID after restore: ${syncErr}\n');
							case Success(_):
						}
					}
			}
		}

		// Register the restore source as the default backup remote and persist .beads/dolt-backup.json.
		registerRestoredBackupRemote(ctx, location.path, databaseName, resolvedDir, readOnly);

		switch BackupStoreAccess.commitPending(location.path, databaseName, "bd backup restore", readOnly) {
			case Success(_):
			case Failure(commitErr):
				if (!isNothingToCommitError(commitErr))
					return failUnsilenced(ctx, 'failed to commit restore: ${commitErr}', usage);
		}

		if (invocation.output != Json)
			ctx.output.writeStdout(renderBackupRestoreHuman(ctx.terminalStyles().renderPass("✓")));

		return 0;
	}

	/**
		Best-effort registration of `dir` as the `"default"` backup remote plus
		`.beads/dolt-backup.json` persistence (`registerBackupRemote`,
		`cmd/bd/backup_restore.go:121-133`). Errors print warnings only.
	**/
	static function registerRestoredBackupRemote(ctx:CommandContext, beadsDir:String, databaseName:String, dir:String, readOnly:Bool):Void {
		final backupUrl = BackupFiles.resolveDoltBackupUrlNative(dir, "");
		BackupStoreAccess.backupRemove(beadsDir, databaseName, DEFAULT_DOLT_BACKUP_NAME, readOnly);
		switch BackupStoreAccess.backupAdd(beadsDir, databaseName, DEFAULT_DOLT_BACKUP_NAME, backupUrl, readOnly) {
			case Failure(addErr):
				ctx.output.writeStderr('Warning: failed to register backup remote: ${addErr}\n');
				return;
			case Success(_):
		}
		switch BackupFiles.saveDoltBackupConfig(beadsDir, backupUrl) {
			case Failure(saveErr):
				ctx.output.writeStderr('Warning: backup registered but failed to save config: ${saveErr}\n');
			case Success(_):
		}
	}

	/** Executes `bd backup status` (silenced usage/errors, raw JSON without envelope/schema_version). */
	function runStatus(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("backup status is not supported in proxied-server mode"));
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(BACKUP_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);
		final databaseName = selectedDatabaseName(invocation, location);

		final dir = switch BackupFiles.resolveBackupDir(location.path, config.getString("backup.git-repo"), msg -> ctx.output.writeStderr(msg),
			goTrimSpace(invocation.directory)) {
			case Failure(message): return ctx.runFailure(Human, untypedError(message));
			case Success(path): path;
		};

		final state = switch BackupFiles.loadBackupState(dir) {
			case Failure(message): return ctx.runFailure(Human, untypedError(message));
			case Success(loaded): loaded;
		};

		final databaseSize:Null<Int64> = switch BackupStoreAccess.activeDatabaseSize(location.path, databaseName) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('measure database size: ${message}'));
			case Success(bytes):
				bytes;
		};

		final doltConfig:Null<DoltBackupConfigRecord> = switch BackupFiles.loadDoltBackupConfig(location.path) {
			case Success(cfg): cfg;
			case Failure(_): null;
		};
		final doltState:Null<DoltBackupStateRecord> = doltConfig == null ? null : switch BackupFiles.loadDoltBackupState(location.path) {
			case Success(st): st;
			case Failure(_): null;
		};

		if (invocation.output == Json) {
			final rawJson = renderBackupStatusRawJson({
				lastDoltCommit: state.lastDoltCommit,
				backupTimestampJson: BackupFiles.formatTimestampRfc3339Nano(state.timestamp),
				doltConfigured: doltConfig != null,
				doltBackupUrl: doltConfig != null ? doltConfig.backupUrl : "",
				doltBackupName: doltConfig != null ? doltConfig.backupName : "",
				doltCreatedAtRfc3339: doltConfig != null ? BackupFiles.formatTimestampRfc3339(doltConfig.createdAt) : "",
				hasDoltSync: doltState != null,
				doltLastSyncRfc3339: doltState != null ? BackupFiles.formatTimestampRfc3339(doltState.lastSync) : "",
				doltSyncDuration: doltState != null ? doltState.duration : "",
				databaseSizeBytes: databaseSize
			});
			// Upstream writes raw 2-space json.MarshalIndent + '\n' with NO schema_version and NO BD_JSON_ENVELOPE.
			ctx.output.writeStdout(rawJson);
			return 0;
		}

		final hasBackup = state.lastDoltCommit != "";
		final hasDolt = doltConfig != null;
		var autoEnabled = false;
		var autoFromDefault = false;
		var intervalText = "";
		if (hasBackup || hasDolt) {
			final source = config.source("backup.enabled");
			autoFromDefault = source == DefaultSource;
			final usesSqlServer = config.sharedServerMode() || ctx.opensServerStore(location);
			final hasRemote = autoFromDefault && !usesSqlServer ? hasGitRemote(invocation.directory) : false;
			autoEnabled = isBackupAutoEnabled(autoFromDefault, config.getBool("backup.enabled"), usesSqlServer, hasRemote);
			intervalText = BackupFiles.formatConfigInterval(config.getString("backup.interval"));
		}

		ctx.output.writeStdout(renderBackupStatusHuman({
			hasBackup: hasBackup,
			lastBackupRfc3339: hasBackup ? BackupFiles.formatTimestampRfc3339(state.timestamp) : "",
			lastBackupAgo: hasBackup ? BackupFiles.sinceRoundedSeconds(state.timestamp) : "",
			lastDoltCommit: state.lastDoltCommit,
			autoEnabled: autoEnabled,
			autoEnabledFromDefault: autoFromDefault,
			intervalText: intervalText,
			hasDolt: hasDolt,
			doltDestination: doltConfig != null ? doltConfig.backupUrl : "",
			doltConfiguredRfc3339: doltConfig != null ? BackupFiles.formatTimestampRfc3339(doltConfig.createdAt) : "",
			hasDoltSync: doltState != null,
			doltLastSyncRfc3339: doltState != null ? BackupFiles.formatTimestampRfc3339(doltState.lastSync) : "",
			doltLastSyncAgo: doltState != null ? BackupFiles.sinceRoundedSeconds(doltState.lastSync) : "",
			doltSyncDuration: doltState != null ? doltState.duration : "",
			databaseSizeBytes: databaseSize
		}));
		return 0;
	}

	/** Selects the explicit `--database` override or the workspace's configured database name. */
	static function selectedDatabaseName(invocation:Invocation, location:WorkspaceLocation):String {
		return invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
	}

	/** Checks `git remote` in `workDir` (when `-C` is set) or the process working directory. */
	static function hasGitRemote(workDir:String):Bool {
		final trimmed = goTrimSpace(workDir);
		if (trimmed == "")
			return gitHasRemote();
		final out = gitOutput(trimmed, ["remote"]);
		return out != null && goTrimSpace(out) != "";
	}

	/**
		Reports a `RunE` `fmt.Errorf(...)` error on an unsilenced Cobra command
		(`backup init`, `backup sync`, `backup remove`), printing `Error: <msg>`
		followed by the command's `Usage:` block on stderr in every output mode.
	**/
	static function failUnsilenced(ctx:CommandContext, message:String, usage:String):Int {
		ctx.output.writeStderr('Error: ${message}\n${usage}\n');
		return 1;
	}

	/**
		Reports `HandleErrorRespectJSON(...)` on an unsilenced Cobra command
		(`backup init`, `backup sync`, `backup remove`), matching upstream's
		JSON/stderr error write followed by Cobra's unsilenced `Error: exit code 1`
		and `Usage:` block on stderr.
	**/
	static function failUnsilencedProxied(ctx:CommandContext, mode:OutputMode, message:String, usage:String):Int {
		ctx.runFailure(mode, ctx.untypedErrorRespectJson(message));
		ctx.output.writeStderr('Error: exit code 1\n${usage}\n');
		return 1;
	}
}
