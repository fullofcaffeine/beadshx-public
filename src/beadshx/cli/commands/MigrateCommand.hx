package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.InitRunner;
import beadshx.cli.Invocation;
import beadshx.cli.MigrateRules;
import beadshx.cli.MigrateRules.MigrateCommandKind;
import beadshx.cli.MigrateRules.MigrateCommandRequest;
import beadshx.cli.MigrateView;
import beadshx.cli.OutputMode;
import beadshx.cli.PartialIdPrefix.extractIssuePrefix;
import beadshx.config.LayeredConfig;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.SchemaMigrateAccess;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain command group handler for `bd migrate`, `bd migrate schema`, and
	`bd migrate sync <branch>` (`cmd/bd/migrate.go`, `beadshx-m12-02`).

	Why: executes metadata reconciliation, repository-ID updates (honoring `-C`
	and emitting the path-hash propagation warning), database inspection,
	explicit idempotent schema migration, and `sync.branch` configuration
	through `SchemaMigrateAccess` + `InitRunner` without touching
	`EmbeddedWritePort` or `Application.hx` command bodies.
**/
final class MigrateCommand implements CommandGroupSpec {
	public final name:String = "migrate";

	/** Creates the `migrate` command group handler. */
	public function new() {}

	/**
		Reports whether `command` belongs to the `migrate` command group.
		Integration pass wires `Migrate | MigrateSchema | MigrateSync => true`.
	**/
	public function handles(command:Command):Bool {
		// Integration wiring:
		// return switch command { case Migrate | MigrateSchema | MigrateSync: true; case _: false; };
		return false;
	}

	/**
		Dispatches `bd migrate`, `bd migrate schema`, or `bd migrate sync <branch>`.
		Integration pass routes `invocation.command` and `invocation.migrate` into `runDispatch`.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		// Integration wiring:
		// final kind = switch invocation.command {
		//     case MigrateSchema: MigrateSchema;
		//     case MigrateSync: MigrateSync;
		//     case _: MigrateRoot;
		// };
		// return runDispatch(ctx, invocation, kind, invocation.migrate);
		return runDispatch(ctx, invocation, MigrateRoot, MigrateRules.defaultRequest());
	}

	/**
		Executes `bd migrate`, `bd migrate schema`, or `bd migrate sync <branch>`
		with explicit typed `kind` and `req` parameters.

		@param ctx Confined runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@param kind Selected migrate subcommand variant.
		@param req Parsed migrate flags and branch argument.
		@return Process exit code (`0` on success, `1` on refusal or error).
	**/
	public function runDispatch(ctx:CommandContext, invocation:Invocation, kind:MigrateCommandKind, req:MigrateCommandRequest):Int {
		final previewConflict = MigrateRules.forcedMigratePreviewConflict(kind != MigrateSync, req.force, req.dryRun, req.inspect);
		if (previewConflict != null) {
			ctx.output.writeStderr('Error: ${MigrateRules.forcedMigratePreviewError(previewConflict)}\n');
			return 1;
		}

		final forceOverride = req.force && (kind == MigrateRoot || kind == MigrateSchema);
		if (forceOverride)
			SchemaMigrateAccess.setForceAllowRemoteMigrate(true);

		return try {
			final exitCode = ctx.withIssueQuery(invocation, (_, location) -> runWithWorkspace(ctx, invocation, location, kind, req));
			if (forceOverride)
				SchemaMigrateAccess.setForceAllowRemoteMigrate(false);
			exitCode;
		} catch (error:haxe.Exception) {
			if (forceOverride)
				SchemaMigrateAccess.setForceAllowRemoteMigrate(false);
			throw error;
		};
	}

	/** Dispatches one migrate subcommand once the workspace location is resolved. */
	function runWithWorkspace(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, kind:MigrateCommandKind, req:MigrateCommandRequest):Int {
		return switch kind {
			case MigrateRoot: runMigrateRoot(ctx, invocation, location, req);
			case MigrateSchema: runMigrateSchema(ctx, invocation, location);
			case MigrateSync: runMigrateSync(ctx, invocation, location, req);
		};
	}

	/** Executes bare `bd migrate` (`--yes`, `--dry-run`, `--update-repo-id`, `--inspect`, `--force`, `--json`). */
	function runMigrateRoot(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, req:MigrateCommandRequest):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("migrate is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);
		if (!req.dryRun && !req.inspect && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("migrate", true));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(MigrateRules.MIGRATE_SERVER_ROUTE_UNAVAILABLE));

		if (req.updateRepoId)
			return runUpdateRepoId(ctx, invocation, location, config, req);

		if (req.inspect)
			return runInspect(ctx, invocation, location);

		return runDoltMetadataUpdate(ctx, invocation, location, config, req.dryRun);
	}

	/** Executes `bd migrate --update-repo-id` (`cmd/bd/migrate.go:315-451`). */
	function runUpdateRepoId(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, config:LayeredConfig, req:MigrateCommandRequest):Int {
		if (!location.databaseMissing)
			ctx.checkStoreSchema();

		// Compute repo ID from the resolved .beads directory (honoring -C), never CWD (GH#4361).
		final computed = InitRunner.computeRepoIdWithSource(location.path);
		if (computed.id == "") {
			return failMigrateJsonOrText(ctx, invocation.output, "compute_failed", "not a git repository",
				"failed to compute repository ID: not a git repository");
		}
		final newRepoId = computed.id;
		final newRepoIdSource = computed.source;

		if (location.databaseMissing) {
			ctx.output.writeStderr("Error: no database — run 'bd init' first\n");
			return 1;
		}

		final dbName = selectedDatabaseName(invocation, location);
		final snap = switch SchemaMigrateAccess.readMetadataSnapshot(location.path, dbName) {
			case Failure(message):
				return failMigrateJsonOrText(ctx, invocation.output, "read_failed", message, 'failed to read repo_id: $message');
			case Success(s):
				s;
		};
		if (snap.repoIdReadError != null) {
			return failMigrateJsonOrText(ctx, invocation.output, "read_failed", snap.repoIdReadError, 'failed to read repo_id: ${snap.repoIdReadError}');
		}

		final oldRepoId = snap.repoId;
		final oldDisplay = MigrateRules.displayOldRepoId(oldRepoId);
		final newDisplay = MigrateRules.truncateId(newRepoId, 8);

		if (req.dryRun) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateUpdateRepoIdDryRunJson(oldDisplay, newDisplay)));
			ctx.output.writeStdout(MigrateView.renderMigrateUpdateRepoIdDryRunHuman(oldDisplay, newDisplay));
			return 0;
		}

		if (oldRepoId != "" && oldRepoId != newRepoId && !req.yes && invocation.output != Json) {
			ctx.output.writeStdout(MigrateView.renderMigrateUpdateRepoIdConfirmPrompt(oldDisplay, newDisplay, newRepoIdSource));
			final response = InitRunner.readInteractiveLine().toLowerCase();
			if (response != "y" && response != "yes") {
				ctx.output.writeStdout("Canceled\n");
				return 0;
			}
		}

		final pathHashNotice = MigrateRules.pathHashRepoIdStampNotice(oldRepoId, newRepoId, newRepoIdSource);
		if (pathHashNotice != "" && (req.yes || invocation.output == Json))
			ctx.output.writeStderr(pathHashNotice);

		switch SchemaMigrateAccess.setMetadata(location.path, dbName, "repo_id", newRepoId) {
			case Failure(message):
				return failMigrateJsonOrText(ctx, invocation.output, "update_failed", message, 'failed to update repo_id: $message');
			case Success(_):
		}

		if (ctx.shouldAutoCommitEmbedded(invocation, config))
			SchemaMigrateAccess.commitPending(location.path, dbName, "bd: migrate");

		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateUpdateRepoIdSuccessJson(oldDisplay, newDisplay, newRepoIdSource,
				pathHashNotice != "")));
		}
		ctx.output.writeStdout(MigrateView.renderMigrateUpdateRepoIdSuccessHuman(oldDisplay, newDisplay, ctx.terminalStyles()));
		return 0;
	}

	/** Executes `bd migrate --inspect` (`cmd/bd/migrate.go:453-580`). */
	function runInspect(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final diagHint = "run 'bd where' to inspect the resolved workspace, or 'bd init' to create a new database";
		if (location.databaseMissing) {
			final missingPlan = MigrateRules.buildInspectPlan({
				dbExists: false,
				schemaVersion: "missing",
				issueCount: 0,
				issuePrefix: "",
				detectedPrefix: "",
				diagHint: diagHint
			});
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateInspectJson(missingPlan)));
			ctx.output.writeStdout(MigrateView.renderMigrateInspectHuman(missingPlan));
			return 0;
		}

		ctx.checkStoreSchema();
		final dbName = selectedDatabaseName(invocation, location);
		final snap = switch SchemaMigrateAccess.readMetadataSnapshot(location.path, dbName) {
			case Failure(message):
				ctx.output.writeStderr('Error: $message\n');
				return 1;
			case Success(s):
				s;
		};
		final schemaVersion = snap.bdVersionReadable ? snap.bdVersion : "unknown";
		final detectedPrefix = (snap.issueCount > 0 && snap.issuePrefix == "" && snap.firstIssueId != "") ? extractIssuePrefix(snap.firstIssueId) : "";
		final plan = MigrateRules.buildInspectPlan({
			dbExists: true,
			schemaVersion: schemaVersion,
			issueCount: snap.issueCount,
			issuePrefix: snap.issuePrefix,
			detectedPrefix: detectedPrefix,
			diagHint: diagHint
		});

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateInspectJson(plan)));
		ctx.output.writeStdout(MigrateView.renderMigrateInspectHuman(plan));
		return 0;
	}

	/** Executes default `bd migrate` Dolt metadata reconciliation (`cmd/bd/migrate.go:110-278`). */
	function runDoltMetadataUpdate(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, config:LayeredConfig, dryRun:Bool):Int {
		if (location.databaseMissing) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateNoDatabasesJson()));
			ctx.output.writeStderr("No Dolt database found. Run 'bd init' to create a new database.\n");
			return 0;
		}

		ctx.checkStoreSchema();
		final dbName = selectedDatabaseName(invocation, location);
		final snap = switch SchemaMigrateAccess.readMetadataSnapshot(location.path, dbName) {
			case Failure(message):
				ctx.output.writeStderr('Error: $message\n');
				return 1;
			case Success(s):
				s;
		};

		final currentVersion = snap.bdVersion;
		final needsVersionUpdate = currentVersion != MigrateRules.CURRENT_BD_VERSION;
		final needsRepoId = snap.repoId == "";
		final needsCloneId = snap.cloneId == "";

		if (!needsVersionUpdate && !needsRepoId && !needsCloneId) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateCurrentJson(MigrateRules.CURRENT_BD_VERSION)));
			ctx.output.writeStdout(MigrateView.renderMigrateCurrentHuman(currentVersion, ctx.terminalStyles()));
			return 0;
		}

		if (dryRun) {
			if (invocation.output == Json) {
				return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateDryRunJson(needsVersionUpdate, currentVersion,
					MigrateRules.CURRENT_BD_VERSION, needsRepoId, needsCloneId)));
			}
			ctx.output.writeStdout(MigrateView.renderMigrateDryRunHuman(needsVersionUpdate, currentVersion, MigrateRules.CURRENT_BD_VERSION, needsRepoId,
				needsCloneId));
			return 0;
		}

		final styles = ctx.terminalStyles();
		final isJson = invocation.output == Json;
		var versionUpdated = false;
		var repoIdSet = false;
		var cloneIdSet = false;

		if (needsVersionUpdate) {
			if (!isJson)
				ctx.output.writeStdout('Updating Dolt schema version: $currentVersion → ${MigrateRules.CURRENT_BD_VERSION}\n');

			if (snap.issuePrefix == "" && snap.firstIssueId != "") {
				final detectedPrefix = extractIssuePrefix(snap.firstIssueId);
				if (detectedPrefix != "") {
					switch SchemaMigrateAccess.setConfig(location.path, dbName, "issue_prefix", detectedPrefix) {
						case Failure(message):
							if (!isJson)
								ctx.output.writeStderr('Warning: failed to set issue prefix: $message\n');
						case Success(_):
							if (!isJson)
								ctx.output.writeStdout(styles.pass.render('✓ Detected and set issue prefix: $detectedPrefix') + "\n");
					}
				}
			}

			switch SchemaMigrateAccess.setLocalMetadata(location.path, dbName, "bd_version", MigrateRules.CURRENT_BD_VERSION) {
				case Failure(message):
					return failMigrateJsonOrText(ctx, invocation.output, "version_update_failed", message, 'failed to update version: $message');
				case Success(_):
					versionUpdated = true;
					if (!isJson)
						ctx.output.writeStdout('${styles.pass.render("✓ Version updated")}\n');
			}
		}

		if (needsRepoId) {
			final computed = InitRunner.computeRepoIdWithSource(location.path);
			if (computed.id == "") {
				if (!isJson)
					ctx.output.writeStderr("Warning: could not compute repo_id: not a git repository\n");
			} else {
				switch SchemaMigrateAccess.setMetadata(location.path, dbName, "repo_id", computed.id) {
					case Failure(message):
						if (!isJson)
							ctx.output.writeStderr('Warning: failed to set repo_id: $message\n');
					case Success(_):
						repoIdSet = true;
						if (!isJson)
							ctx.output.writeStdout(styles.pass.render('✓ Set repo_id: ${MigrateRules.truncateId(computed.id, 8)}') + "\n");
				}
			}
		}

		if (needsCloneId) {
			final computed = InitRunner.computeCloneId(location.path);
			if (computed == "") {
				if (!isJson)
					ctx.output.writeStderr("Warning: could not compute clone_id: not a git repository\n");
			} else {
				switch SchemaMigrateAccess.setMetadata(location.path, dbName, "clone_id", computed) {
					case Failure(message):
						if (!isJson)
							ctx.output.writeStderr('Warning: failed to set clone_id: $message\n');
					case Success(_):
						cloneIdSet = true;
						if (!isJson)
							ctx.output.writeStdout(styles.pass.render('✓ Set clone_id: ${MigrateRules.truncateId(computed, 8)}') + "\n");
				}
			}
		}

		if ((versionUpdated || repoIdSet || cloneIdSet) && ctx.shouldAutoCommitEmbedded(invocation, config))
			SchemaMigrateAccess.commitPending(location.path, dbName, "bd: migrate");

		if (isJson) {
			return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateSuccessJson(dbName, MigrateRules.CURRENT_BD_VERSION, versionUpdated,
				repoIdSet, cloneIdSet)));
		}
		ctx.output.writeStdout('\nDolt database: $dbName (version ${MigrateRules.CURRENT_BD_VERSION})\n');
		return 0;
	}

	/** Executes `bd migrate schema` (`cmd/bd/migrate.go:582-660, 821-835`). */
	function runMigrateSchema(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("migrate schema is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("migrate schema", true));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(MigrateRules.MIGRATE_SCHEMA_SERVER_ROUTE_UNAVAILABLE));

		if (location.databaseMissing) {
			if (invocation.output == Json) {
				ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateErrorJson("no_database",
					"No database found. Run 'bd init' to create a new database.")));
				return 1;
			}
			ctx.output.writeStderr("Error: no database\nHint: Run 'bd init' to create a new database\n");
			return 1;
		}

		ctx.checkStoreSchema();
		final dbName = selectedDatabaseName(invocation, location);
		final applied = switch SchemaMigrateAccess.applySchemaMigrations(location.path, dbName, false) {
			case Failure(message):
				return failMigrateJsonOrText(ctx, invocation.output, "schema_migration_failed", message, 'schema migration failed: $message');
			case Success(count):
				count;
		};

		if (applied > 0 && ctx.shouldAutoCommitEmbedded(invocation, config))
			SchemaMigrateAccess.commitPending(location.path, dbName, "bd: migrate schema");

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateSchemaJson(applied, MigrateRules.LATEST_SCHEMA_VERSION)));

		ctx.output.writeStdout(MigrateView.renderMigrateSchemaHuman(applied, MigrateRules.LATEST_SCHEMA_VERSION, ctx.terminalStyles()));
		return 0;
	}

	/** Executes `bd migrate sync <branch>` (`cmd/bd/migrate.go:662-761, 787-803`). */
	function runMigrateSync(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, req:MigrateCommandRequest):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("migrate sync is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);
		if (!req.dryRun && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("migrate sync", true));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(MigrateRules.MIGRATE_SYNC_SERVER_ROUTE_UNAVAILABLE));

		final branch = switch MigrateRules.validateSyncBranch(req.syncBranch) {
			case Failure(message):
				if (invocation.output == Json) {
					ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateErrorJson("invalid_branch", message)));
					return 1;
				}
				ctx.output.writeStderr('Error: invalid branch name \'${req.syncBranch}\'\nHint: branch name cannot be empty or contain whitespace\n');
				return 1;
			case Success(valid):
				valid;
		};

		if (location.databaseMissing) {
			ctx.output.writeStderr("Error: no database — run 'bd init' first\n");
			return 1;
		}

		ctx.checkStoreSchema();
		final dbName = selectedDatabaseName(invocation, location);
		final current = switch SchemaMigrateAccess.readMetadataSnapshot(location.path, dbName) {
			case Failure(_): "";
			case Success(s): s.syncBranch;
		};

		if (req.dryRun) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateSyncDryRunJson(current, branch)));
			ctx.output.writeStdout(MigrateView.renderMigrateSyncDryRunHuman(current, branch));
			return 0;
		}

		if (current == branch) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateSyncNoopJson(branch)));
			ctx.output.writeStdout(MigrateView.renderMigrateSyncNoopHuman(branch, ctx.terminalStyles()));
			return 0;
		}

		switch SchemaMigrateAccess.setConfig(location.path, dbName, "sync.branch", branch) {
			case Failure(message):
				return failMigrateJsonOrText(ctx, invocation.output, "config_update_failed", message, 'failed to set sync.branch: $message');
			case Success(_):
		}

		if (ctx.shouldAutoCommitEmbedded(invocation, config))
			SchemaMigrateAccess.commitPending(location.path, dbName, "bd: migrate sync");

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateSyncSuccessJson(current, branch)));

		ctx.output.writeStdout(MigrateView.renderMigrateSyncSuccessHuman(branch, ctx.terminalStyles()));
		return 0;
	}

	/** Emits `outputJSON({"error": code, "message": jsonMessage})` + exit 1 under `--json`, or `Error: textMessage` on stderr. */
	static function failMigrateJsonOrText(ctx:CommandContext, mode:OutputMode, code:String, jsonMessage:String, textMessage:String):Int {
		if (mode == Json) {
			ctx.writeRenderedJsonStdout(Success(MigrateRules.renderMigrateErrorJson(code, jsonMessage)));
			return 1;
		}
		ctx.output.writeStderr('Error: $textMessage\n');
		return 1;
	}

	/** Resolves the effective embedded database name from `--database` override or `WorkspaceLocation`. */
	static function selectedDatabaseName(invocation:Invocation, location:WorkspaceLocation):String {
		final explicit = goTrimSpace(invocation.databaseName);
		return explicit != "" ? explicit : location.databaseName;
	}
}
