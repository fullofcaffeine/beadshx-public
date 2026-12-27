package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.InitRules;
import beadshx.cli.InitRules.BootstrapPlan;
import beadshx.cli.InitRules.CURRENT_BD_VERSION;
import beadshx.cli.InitRunner;
import beadshx.cli.InitView;
import beadshx.cli.Invocation;
import beadshx.config.LayeredConfig;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.InitStoreAccess;
import beadshx.workspace.LegacyUpgradeGuard;
import beadshx.workspace.WorkspaceGate;

/**
	Per-domain handler for `bd bootstrap` (Slice 1: local actions `none`,
	`init`, `jsonl-import`, plus `--dry-run`, `-y`/`--yes`, `--non-interactive`,
	and `--json`, `cmd/bd/bootstrap.go`).

	Why: runs strictly in `noDbCommands` mode (`usesStore => false`), detects
	the safe non-destructive recovery action without overwriting existing
	databases, prints `BootstrapPlan` in human or JSON form, executes local
	embedded initialization or JSONL import under the exclusive workspace gate,
	and fails closed with clear guidance if remote `sync` or backup `restore`
	execution is needed (wired in Slice 2 / M12).
**/
final class BootstrapCommand implements CommandGroupSpec {
	public final name:String = "bootstrap";

	/** Creates the `bootstrap` command group handler. */
	public function new() {}

	/**
		Reports whether this handler owns `command`.

		@param command Parsed CLI command variant.
		@return `true` only for `Command.Bootstrap`.
	**/
	public function handles(command:Command):Bool {
		return command == Bootstrap;
	}

	/**
		Executes `bd bootstrap` detection, optional `--dry-run` / `--json`
		output, interactive confirmation, and local embedded execution.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit code (`0` on success, `1` on error or unsupported remote action).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		final req = invocation.bootstrapReq;
		final directory = invocation.directory;
		final nonInteractive = InitRules.isNonInteractiveBootstrap(req.yes || req.nonInteractive, InitRunner.envValue("BD_NON_INTERACTIVE"),
			InitRunner.envValue("CI"), InitRunner.isStdinTerminal());

		// 1. Discover active `.beads` directory (or synthesize when git origin has `refs/dolt/data`).
		var beadsDir = InitRunner.findBootstrapBeadsDir(directory);
		if (beadsDir == "") {
			if (InitRunner.isGitRepo(directory) && !InitRunner.isBareGitRepo(directory)) {
				final originUrl = InitRunner.gitOriginGetUrl(directory);
				if (originUrl != "") {
					final probe = InitRunner.gitRemoteHasDoltDataRefStatus(directory, originUrl);
					if (probe.error == null && probe.hasData)
						beadsDir = InitRunner.resolveInitBeadsDir(directory);
				}
			}
		}

		if (beadsDir == "") {
			final reason = "no active beads workspace found";
			final suggestion = "run 'bd init' to initialize beads in this directory";
			if (invocation.output == Json) {
				ctx.output.writeStdout(InitView.renderNoWorkspaceBootstrapJson(reason, suggestion, ctx.output.usesJsonEnvelope()));
				return 0;
			}
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('$reason; $suggestion'));
		}

		// 2. Enforce legacy upgrade & removed-backend guard before touching anything.
		if (InitRunner.pathExists(beadsDir)) {
			switch LegacyUpgradeGuard.check(beadsDir, () -> false) {
				case GuardRefused(error):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(error));
				case GuardLoadFailed(error):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('loading config: $error'));
				case GuardUnknown:
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('unable to inspect workspace metadata in $beadsDir'));
				case GuardPasses:
			}
		}

		// 3. Load `.beads/metadata.json` (falling back to ancestor metadata if synthesized).
		final metadata = switch InitRunner.loadExistingMetadata(beadsDir) {
			case MetadataFileFailed(message):
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson('$message; no storage database was opened or modified; fix or restore metadata.json and retry'));
			case MetadataFileLoaded(fields):
				fields;
			case MetadataFileAbsent:
				switch InitRunner.findParentMetadata(beadsDir) {
					case MetadataFileFailed(message):
						return ctx.runFailure(invocation.output,
							ctx.untypedErrorRespectJson('failed to load ancestor storage metadata: $message; no storage database was opened or modified; fix or restore metadata.json and retry'));
					case MetadataFileLoaded(ancestorFields):
						ancestorFields;
					case MetadataFileAbsent:
						new Map<String, String>();
				};
		};

		// 4. Reject non-Dolt configured backends cleanly.
		final configuredBackend = goTrimSpace(metadata.exists("backend") ? metadata.get("backend") : "").toLowerCase();
		if (configuredBackend != "" && configuredBackend != "dolt") {
			return ctx.runFailure(invocation.output,
				ctx.untypedErrorRespectJson('backend "$configuredBackend" cannot be bootstrapped by bd bootstrap; bd bootstrap provisions "dolt", the default'));
		}

		// 5. Reject server/proxied modes in Slice 1 cleanly when attempting execution.
		final doltMode = goTrimSpace(metadata.exists("dolt_mode") ? metadata.get("dolt_mode") : "").toLowerCase();
		final config = InitRunner.pathExists(beadsDir) ? LayeredConfig.forWorkspace(beadsDir) : LayeredConfig.atStartup();
		final detected = InitRunner.detectBootstrapAction(directory, beadsDir, metadata, config);
		if (detected.warning != "")
			ctx.output.writeStderr(detected.warning);
		final plan = detected.plan;

		// 6. Emit plan (human or JSON) and return immediately for `none` or `--dry-run`.
		if (invocation.output == Json) {
			ctx.output.writeStdout(InitView.renderBootstrapPlanJson(plan, ctx.output.usesJsonEnvelope()));
			if (plan.action == "none" || req.dryRun)
				return 0;
		} else {
			ctx.output.writeStdout(InitView.renderBootstrapPlanHuman(plan));
			if (plan.action == "none" || req.dryRun)
				return 0;
		}

		// 7. Fail closed for server/proxied workspaces or Slice 2 / M12 remote/backup actions.
		if (doltMode == "server" || doltMode == "proxied-server" || config.sharedServerMode()) {
			return ctx.runFailure(invocation.output,
				ctx.untypedErrorRespectJson("bd bootstrap execution in server/proxied mode is not available yet in this build (Slice 2); embedded mode is supported"));
		}
		if (plan.action == "sync") {
			return ctx.runFailure(invocation.output,
				ctx.untypedErrorRespectJson('bd bootstrap remote sync from "${plan.syncRemote}" is not available yet in this build (Slice 2 / M12); run upstream bd bootstrap or initialize locally'));
		}
		if (plan.action == "restore") {
			return ctx.runFailure(invocation.output,
				ctx.untypedErrorRespectJson('bd bootstrap backup restore from "${plan.backupDir}" is not available yet in this build (M12); run upstream bd bootstrap or bd import'));
		}

		// 8. Interactive confirmation when running in a TTY without `--yes` / `--non-interactive`.
		if (!nonInteractive && InitRunner.isStdinTerminal()) {
			ctx.output.writeStderr("Proceed with bootstrap? [Y/n] ");
			final line = InitRunner.readInteractiveLine().toLowerCase();
			if (line != "" && line != "y" && line != "yes") {
				ctx.output.writeStderr("Aborted.\n");
				return 0;
			}
		}

		// 9. Acquire exclusive workspace gate and execute local `init` or `jsonl-import`.
		final gate = switch WorkspaceGate.takeExclusiveForBootstrap(beadsDir, config, "bd bootstrap", invocation.quiet, text -> ctx.output.writeStderr(text),
			[]) {
			case ExclusiveGatesBusy(message) | ExclusiveGatesFailed(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $message'));
			case ExclusiveGatesHeld(handle):
				handle;
		};

		final exitCode = try {
			executeLocalBootstrap(ctx, invocation, plan, metadata, config);
		} catch (error:haxe.Exception) {
			if (gate != null)
				gate.release();
			throw error;
		};
		if (gate != null)
			gate.release();
		return exitCode;
	}

	/** Executes local embedded `init` or `jsonl-import` under the exclusive workspace gate. */
	function executeLocalBootstrap(ctx:CommandContext, invocation:Invocation, plan:BootstrapPlan, metadata:Map<String, String>, config:LayeredConfig):Int {
		final beadsDir = plan.beadsDir;
		final dbName = plan.database;
		final embErr = InitRules.validateEmbeddedDatabaseName(dbName);
		if (embErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $embErr'));

		final symlinkErr = InitRunner.validateInitTargetPaths(beadsDir, "", "");
		if (symlinkErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $symlinkErr'));

		final mkErr = InitRunner.ensureBeadsDir(beadsDir);
		if (mkErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $mkErr'));
		final giErr = InitRunner.ensureBeadsGitignore(beadsDir);
		if (giErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $giErr'));

		// 1. Bootstrap embedded Dolt v65 schema.
		switch InitStoreAccess.bootstrapSchema(beadsDir, dbName) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $message'));
			case Success(_):
		}

		// 2. Reconcile or mint workspace identity atomically.
		final repoRoot = InitRunner.dirName(beadsDir);
		final inferredPrefix = InitRules.inferBootstrapPrefix(config.getString("issue-prefix"), InitRunner.baseName(repoRoot));
		final localProjectId = goTrimSpace(metadata.exists("project_id") ? metadata.get("project_id") : "");
		final dbIdentity = switch InitStoreAccess.verifyIdentity(beadsDir, dbName) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: verifying identity: $message'));
			case Success(id):
				id;
		};
		var resolvedProjectId = localProjectId != "" ? localProjectId : (dbIdentity.projectId != "" ? dbIdentity.projectId : InitRunner.generateProjectId());
		var resolvedPrefix = dbIdentity.prefix != "" ? dbIdentity.prefix : inferredPrefix;
		if (dbIdentity.prefix == "" && dbIdentity.projectId == "") {
			switch InitStoreAccess.bootstrapIdentity(beadsDir, dbName, resolvedPrefix, resolvedProjectId) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $message'));
				case Success(bootstrapped):
					resolvedPrefix = bootstrapped.prefix;
					resolvedProjectId = bootstrapped.projectId;
			}
		} else if (dbIdentity.prefix == "") {
			switch InitStoreAccess.setIssuePrefix(beadsDir, dbName, resolvedPrefix) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $message'));
				case Success(_):
			}
		}

		// 3. Write/update `.beads/metadata.json`, `config.yaml`, `README.md`, `.local_version`.
		final metadataJson = InitRules.renderEmbeddedMetadataJson(dbName, resolvedProjectId, metadata);
		final metaErr = InitRunner.writeMetadataJsonAtomic(beadsDir, metadataJson);
		if (metaErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $metaErr'));
		final cfgErr = InitRunner.ensureConfigYaml(beadsDir, resolvedPrefix);
		if (cfgErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $cfgErr'));
		final readmeErr = InitRunner.ensureReadme(beadsDir);
		if (readmeErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $readmeErr'));
		final verErr = InitRunner.writeLocalVersion(beadsDir);
		if (verErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $verErr'));

		// 4. Write tracking metadata & commit initial schema/config state.
		final inGit = InitRunner.isGitRepo(invocation.directory);
		InitStoreAccess.writeTrackingMetadata(beadsDir, dbName, {
			bdVersion: CURRENT_BD_VERSION,
			repoId: inGit ? InitRunner.computeRepoId(invocation.directory) : "",
			cloneId: InitRunner.computeCloneId(invocation.directory),
			lastImportTime: InitRunner.nowUtcRfc3339(),
			configureRemote: false,
			remoteUrl: ""
		});
		switch InitStoreAccess.commitAll(beadsDir, dbName, "bd bootstrap") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $message'));
			case Success(_):
		}

		// 5. Execute JSONL import when action is `"jsonl-import"`.
		if (plan.action == "jsonl-import" && plan.jsonlFile != "") {
			final actor = ctx.actor.resolve(invocation.actor);
			switch InitRunner.importLocalJsonl(beadsDir, dbName, plan.jsonlFile, actor, ctx.yamlCustomStatuses(config), ctx.yamlCustomTypes(config)) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('Bootstrap failed: $message'));
				case Success(importRes):
					if (invocation.output != Json)
						ctx.output.writeStdout('✓ Bootstrapped database and imported ${importRes.created} issues from ${plan.jsonlFile}\n');
					return 0;
			}
		}

		if (invocation.output != Json)
			ctx.output.writeStdout('✓ Bootstrapped fresh database ($dbName) in $beadsDir\n');
		return 0;
	}
}
