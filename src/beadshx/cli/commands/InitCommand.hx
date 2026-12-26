package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.GitHooksRunner;
import beadshx.cli.InitRules;
import beadshx.cli.InitRules.CURRENT_BD_VERSION;
import beadshx.cli.InitRunner;
import beadshx.cli.InitView;
import beadshx.cli.Invocation;
import beadshx.cli.Invocation.InitInvocation;
import beadshx.config.LayeredConfig;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.InitStoreAccess;
import beadshx.workspace.WorkspaceGate;
import haxe.Json;

/**
	Per-domain handler for `bd init` (Slice 1: embedded Dolt mode,
	`cmd/bd/init.go`, `cmd/bd/init_safety.go`, `cmd/bd/init_stealth.go`,
	`cmd/bd/init_templates.go`, `cmd/bd/init_agent.go`).

	Why: runs strictly in `noDbCommands` mode (`usesStore => false`), validating
	flags and ADR-0002 safety invariants before touching the filesystem, holding
	the exclusive workspace gate for the entire mutating sequence, bootstrapping
	the pinned v1.2.1 embedded Dolt schema (main v65 + ignored v24 + `dolt_ignore`),
	reconciling identity atomically, writing config/metadata/gitignore/agents/hooks,
	optionally importing `--from-jsonl`, and committing cleanly.
**/
final class InitCommand implements CommandGroupSpec {
	public final name:String = "init";

	/** Creates the `init` command group handler. */
	public function new() {}

	/**
		Reports whether this handler owns `command`.

		@param command Parsed CLI command variant.
		@return `true` only for `Command.Init`.
	**/
	public function handles(command:Command):Bool {
		return command == Init;
	}

	/**
		Executes `bd init` in embedded Dolt mode with ADR-0002 safety guards,
		exclusive workspace gate locking, and clean error/exit-code reporting.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit code (`0` success, `1` error, `10`/`11`/`12` ADR-0002 refusals).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		final req = invocation.initReq;
		final quiet = invocation.quiet;
		final directory = invocation.directory;

		// 1. Deprecation warning for `--force` (treated identically to `--reinit-local`).
		final reinitLocal = req.reinitLocal || req.force;
		if (req.force && !quiet)
			ctx.output.writeStderr(InitView.forceDeprecationWarning());

		// 2. Determine non-interactive mode (flag > BD_NON_INTERACTIVE > CI > non-TTY stdin).
		final stdinTty = InitRunner.isStdinTerminal();
		final nonInteractive = InitRules.isNonInteractiveInit(req.nonInteractive, InitRunner.envValue("BD_NON_INTERACTIVE"), InitRunner.envValue("CI"),
			stdinTty);

		// 3. Load startup layered config for pre-FS flag/host validation.
		final startupConfig = LayeredConfig.atStartup();
		final validation = InitRules.validateInitFlags({
			backend: req.backend,
			database: invocation.databaseName,
			role: req.role,
			agentsProfile: req.agentsProfile,
			agentsFile: req.agentsFile,
			contributor: req.contributor,
			team: req.team,
			remote: req.remote,
			remoteChanged: req.remoteSet,
			server: req.server,
			serverHost: req.serverHost,
			serverPort: req.serverPort,
			serverPortChanged: req.serverPortSet,
			serverSocket: req.serverSocket,
			serverSocketChanged: req.serverSocketSet,
			serverUser: req.serverUser,
			serverTls: req.serverTls,
			sharedServer: req.sharedServer,
			external: req.external,
			debug: req.debug,
			proxiedServer: req.proxiedServer,
			teamServer: req.teamServer,
			proxiedServerFlagUsed: req.proxiedServerFlagUsed,
			removedFlagValues: req.removedBackendFlags,
			nonInteractive: nonInteractive,
			envServerMode: InitRunner.envValue("BEADS_DOLT_SERVER_MODE"),
			envSharedServer: InitRunner.envValue("BEADS_DOLT_SHARED_SERVER"),
			envProxiedServer: InitRunner.envValue("BEADS_DOLT_PROXIED_SERVER"),
			configDoltHost: startupConfig.getString("dolt.host"),
			envDoltHost: InitRunner.envValue("BEADS_DOLT_SERVER_HOST"),
			configDoltPort: startupConfig.getString("dolt.port"),
			envDoltPort: InitRunner.envValue("BEADS_DOLT_SERVER_PORT"),
			userConfigDisplayPath: InitRunner.userConfigDisplayPath()
		});
		switch validation {
			case InitFlagsValid:
			case InitFlagsInvalid(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
		}

		// 4. Reject CWD inside `.beads` before touching any files.
		final workDir = InitRunner.effectiveWorkDir(directory);
		if (workDir == "")
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("failed to get current directory"));
		if (InitRules.isInsideBeadsDir(workDir))
			return ctx.runFailure(invocation.output,
				ctx.untypedErrorRespectJson("cannot run 'bd init' from inside a .beads directory; run from the project root instead"));

		// 5. Resolve target `.beads` directory and issue prefix.
		final beadsDir = InitRunner.resolveInitBeadsDir(directory);
		if (beadsDir == "")
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("failed to determine target .beads directory"));

		final workspaceConfig = InitRunner.pathExists(beadsDir) ? LayeredConfig.forWorkspace(beadsDir) : startupConfig;
		var rawPrefix = goTrimSpace(req.prefix);
		if (rawPrefix == "")
			rawPrefix = goTrimSpace(workspaceConfig.getString("issue-prefix"));
		if (rawPrefix == "")
			rawPrefix = InitRunner.baseName(workDir);
		final prefix = InitRules.normalizeIssuePrefix(rawPrefix);
		if (prefix == "")
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("could not determine a valid issue prefix; pass --prefix"));

		// 6. Pre-validate `--from-jsonl` file exists BEFORE mutating filesystem.
		var fromJsonlPath = "";
		if (req.fromJsonl) {
			fromJsonlPath = InitRunner.configuredImportJsonlPath(beadsDir, workspaceConfig);
			if (!InitRunner.pathExists(fromJsonlPath)) {
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson('cannot initialize with --from-jsonl: JSONL file not found at $fromJsonlPath'));
			}
		}

		// 7. Pre-FS existing workspace safety check (`--init-if-missing` vs `--reinit-local` vs refuse).
		final existingCheck = InitRunner.checkExistingBeadsDataAt(beadsDir, prefix);
		switch existingCheck {
			case ExistingDataNone:
			case ExistingDataOperationalError(message):
				// Operational errors (malformed metadata, removed backend, unreadable dir)
				// are NEVER masked by --init-if-missing!
				if (!reinitLocal)
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
			case ExistingDataAlreadyInitialized(location, message):
				if (req.initIfMissing && !reinitLocal) {
					final existingDb = InitRunner.existingWorkspaceDbName(beadsDir);
					if (invocation.databaseName != "" && InitRules.initIfMissingDatabaseMismatch(existingDb, invocation.databaseName)) {
						return ctx.runFailure(invocation.output,
							ctx.untypedErrorRespectJson('--init-if-missing: workspace is already initialized with database "$existingDb", which does not match requested --database "${invocation.databaseName}"'));
					}
					if (req.prefixSet && InitRules.initIfMissingPrefixMismatch(existingDb, req.prefix)) {
						return ctx.runFailure(invocation.output,
							ctx.untypedErrorRespectJson('--init-if-missing: workspace is already initialized with database "$existingDb", which does not match requested --prefix "${req.prefix}"'));
					}
					if (!quiet)
						ctx.output.writeStdout('Workspace already initialized ($location); skipping init.\n');
					return 0;
				}
				if (!reinitLocal)
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
		}

		// 8. Derive database name (explicit `--database` > existing metadata on reinit > derived from prefix).
		var databaseName = goTrimSpace(invocation.databaseName);
		if (databaseName == "" && reinitLocal)
			databaseName = InitRunner.existingWorkspaceDbName(beadsDir);
		if (databaseName == "")
			databaseName = InitRules.dbNameFromPrefix(prefix);
		final embDbErr = InitRules.validateEmbeddedDatabaseName(databaseName);
		if (embDbErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(embDbErr));

		// 9. ADR-0002 cross-boundary remote safety check BEFORE any filesystem mutation.
		final remoteCheck = runRemoteSafetyCheck(ctx, directory, workspaceConfig, req, reinitLocal, prefix, nonInteractive, stdinTty);
		if (remoteCheck != 0)
			return remoteCheck;

		// 10. Local destructive reinit guard when `--reinit-local` / `--force` runs over existing issues.
		if (reinitLocal) {
			final reinitGuard = runLocalReinitGuard(ctx, beadsDir, databaseName, prefix, req.destroyToken, nonInteractive, stdinTty);
			if (reinitGuard != 0)
				return reinitGuard;
		}

		// 11. Acquire exclusive workspace gate lock before mutating files or opening embedded Dolt.
		final gate = switch WorkspaceGate.takeExclusiveForBootstrap(beadsDir, workspaceConfig, "bd init", quiet, text -> ctx.output.writeStderr(text), []) {
			case ExclusiveGatesBusy(message) | ExclusiveGatesFailed(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
			case ExclusiveGatesHeld(handle):
				handle;
		};

		final exitCode = try {
			runMutatingInit(ctx, invocation, workDir, beadsDir, prefix, databaseName, fromJsonlPath, nonInteractive, quiet);
		} catch (error:haxe.Exception) {
			if (gate != null)
				gate.release();
			throw error;
		};
		if (gate != null)
			gate.release();
		return exitCode;
	}

	/** Executes ADR-0002 remote safety probe on configured `sync.remote` or git `origin`. */
	function runRemoteSafetyCheck(ctx:CommandContext, directory:String, config:LayeredConfig, req:InitInvocation, reinitLocal:Bool, prefix:String,
			nonInteractive:Bool, stdinTty:Bool):Int {
		var syncUrl = goTrimSpace(config.getString("sync.remote"));
		if (syncUrl == "")
			syncUrl = goTrimSpace(config.getString("sync.git-remote"));
		if (syncUrl == "" && InitRunner.isGitRepo(directory) && !InitRunner.isBareGitRepo(directory))
			syncUrl = InitRunner.gitOriginGetUrl(directory);
		if (syncUrl == "")
			return 0;

		final probe = InitRunner.gitRemoteHasDoltDataRefStatus(directory, syncUrl);
		final resolved = InitRules.resolveRemoteHasDoltDataProbe(syncUrl, probe.hasData, probe.error);
		if (resolved.note != "" && !req.stealth)
			ctx.output.writeStderr('Note: ${resolved.note}\n');

		final decision = InitRules.checkRemoteSafety({
			force: req.force,
			reinitLocal: req.reinitLocal,
			fromJsonl: req.fromJsonl,
			discardRemote: req.discardRemote,
			destroyToken: req.destroyToken,
			expectedToken: InitRules.formatDestroyToken(prefix),
			remoteHasDoltData: resolved.remoteHasDoltData,
			isInteractive: !nonInteractive && stdinTty});
		return switch decision.action {
			case ActionNoRemoteData:
				0;
			case ActionBootstrap:
				ctx.output.writeStderr('Remote "$syncUrl" already contains Dolt history (refs/dolt/data).\n'
					+ 'Run "bd bootstrap" to adopt the remote database (remote clone is wired in Slice 2), '
					+ 'or see "bd help init-safety" for local override options.\n');
				1;
			case ActionRefuseDivergence | ActionRequireDestroyToken:
				ctx.output.writeStderr('\n${decision.userMessage}\n\n');
				decision.exitCode;
			case ActionProceedWithDivergence:
				if (!nonInteractive && stdinTty && req.destroyToken == "") {
					final expected = InitRules.formatDestroyToken(prefix);
					ctx.output.writeStderr('\nWARNING: You are about to discard the remote\'s Dolt history.\n\n');
					ctx.output.writeStderr('  Remote: $syncUrl\n');
					ctx.output.writeStderr('  Type "$expected" to confirm: ');
					final typed = InitRunner.readInteractiveLine();
					if (typed != expected) {
						ctx.output.writeStderr("\nAborted. See 'bd help init-safety' for details.\n");
						return InitRules.EXIT_DESTROY_TOKEN_MISSING;
					}
				}
				0;
		};
	}

	/** Enforces ADR-0002 destroy-token / interactive confirmation before re-initializing over existing issues. */
	function runLocalReinitGuard(ctx:CommandContext, beadsDir:String, databaseName:String, prefix:String, destroyToken:String, nonInteractive:Bool,
			stdinTty:Bool):Int {
		final count = switch InitStoreAccess.countIssues(beadsDir, databaseName) {
			case Success(n): n;
			case Failure(_): 0;
		};
		if (count <= 0)
			return 0;

		if (nonInteractive || !stdinTty) {
			if (!InitRules.isLocalReinitTokenAuthorized(count, prefix, destroyToken)) {
				ctx.output.writeStderr('\n${InitRules.refusalMessageLocalReinitTokenMissing(count)}\n\n');
				return InitRules.EXIT_DESTROY_TOKEN_MISSING;
			}
			ctx.output.writeStderr("Destroy token accepted. Proceeding with re-initialization.\n");
			return 0;
		}

		final expected = InitRules.formatDestroyToken(prefix);
		ctx.output.writeStderr('\nWARNING: Re-initializing local workspace with $count existing issues.\n');
		ctx.output.writeStderr('  Type "$expected" to confirm: ');
		final typed = InitRunner.readInteractiveLine();
		if (typed != expected) {
			ctx.output.writeStderr("\nAborted.\n");
			return InitRules.EXIT_LOCAL_EXISTS_REFUSED;
		}
		return 0;
	}

	/** Performs all filesystem, git, embedded Dolt, hooks, agents, and commit mutations under the exclusive gate. */
	function runMutatingInit(ctx:CommandContext, invocation:Invocation, workDir:String, beadsDir:String, prefix:String, databaseName:String,
			fromJsonlPath:String, nonInteractive:Bool, quiet:Bool):Int {
		final req = invocation.initReq;
		final directory = invocation.directory;
		final explicitBeadsDir = InitRunner.hasExplicitBeadsDir();

		// 1. Initialize git repo if outside git AND BEADS_DIR is not explicitly set.
		var inGitRepo = InitRunner.isGitRepo(directory);
		if (!inGitRepo && !explicitBeadsDir) {
			final initErr = InitRunner.gitInit(directory);
			if (initErr != null)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(initErr));
			inGitRepo = true;
			if (!quiet)
				ctx.output.writeStdout("Initialized empty Git repository.\n");
		}

		// 1b. Refuse live or dangling symlinks on any target init path before mutating files or Dolt.
		final repoRootPre = inGitRepo ? InitRunner.gitRepoRoot(directory) : workDir;
		final effectiveRootPre = repoRootPre != "" ? repoRootPre : workDir;
		final agentsFilename = req.agentsFile != "" ? req.agentsFile : "AGENTS.md";
		final targetAgentsPre = (!req.skipAgents && !req.stealth) ? agentsFilename : "";
		final symlinkRootPre = (!req.stealth || inGitRepo) ? effectiveRootPre : "";
		final symlinkErr = InitRunner.validateInitTargetPaths(beadsDir, symlinkRootPre, targetAgentsPre);
		if (symlinkErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(symlinkErr));

		// 2. Create `.beads/` (`0700`) and `.beads/.gitignore` (`0600`).
		final mkErr = InitRunner.ensureBeadsDir(beadsDir);
		if (mkErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(mkErr));
		final giErr = InitRunner.ensureBeadsGitignore(beadsDir);
		if (giErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(giErr));

		// 3. Configure project-root `.gitignore` OR stealth `.git/info/exclude` + strip leaked section.
		final effectiveRoot = effectiveRootPre;
		if (req.stealth) {
			if (inGitRepo) {
				final stealthErr = InitRunner.setupStealthExclude(directory);
				if (stealthErr != null)
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to setup stealth exclude: $stealthErr'));
				final cleanErr = InitRunner.removeBeadsProjectGitignoreSection(effectiveRoot);
				if (cleanErr != null)
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(cleanErr));
			}
		} else {
			final projGiErr = InitRunner.ensureProjectGitignore(effectiveRoot);
			if (projGiErr != null)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(projGiErr));
			final forkUpstream = inGitRepo ? InitRunner.detectForkUpstreamUrl(directory) : "";
			if (req.setupExclude || (forkUpstream != "" && nonInteractive)) {
				final forkErr = InitRunner.setupForkExclude(directory);
				if (forkErr != null && !quiet)
					ctx.output.writeStderr('Warning: failed to configure fork exclude: $forkErr\n');
			}
		}

		// 4. Read any preexisting metadata fields so optional keys and project_id are preserved cleanly.
		final existingMeta = switch InitRunner.loadExistingMetadata(beadsDir) {
			case MetadataFileLoaded(fields): fields;
			case _: new Map<String, String>();
		};
		final localProjectId = goTrimSpace(existingMeta.exists("project_id") ? existingMeta.get("project_id") : "");

		// 5. Bootstrap embedded Dolt schema (main v1..v65 + ignored v1..v24 + dolt_ignore).
		switch InitStoreAccess.bootstrapSchema(beadsDir, databaseName) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
			case Success(_):
		}

		// 6. Verify existing identity in one transaction; bootstrap atomically if unidentified.
		final dbIdentity = switch InitStoreAccess.verifyIdentity(beadsDir, databaseName) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('verifying database identity: $message'));
			case Success(id):
				id;
		};

		var resolvedProjectId = localProjectId;
		if (resolvedProjectId == "")
			resolvedProjectId = dbIdentity.projectId != "" ? dbIdentity.projectId : InitRunner.generateProjectId();
		var resolvedPrefix = dbIdentity.prefix != "" ? dbIdentity.prefix : prefix;

		if (dbIdentity.prefix == "" && dbIdentity.projectId == "") {
			switch InitStoreAccess.bootstrapIdentity(beadsDir, databaseName, resolvedPrefix, resolvedProjectId) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('bootstrapping database identity: $message'));
				case Success(bootstrapped):
					resolvedPrefix = bootstrapped.prefix;
					resolvedProjectId = bootstrapped.projectId;
			}
		} else if (dbIdentity.prefix == "" || dbIdentity.projectId == "") {
			if (!quiet)
				ctx.output.writeStderr('Warning: database has partial identity (issue_prefix="${dbIdentity.prefix}", _project_id="${dbIdentity.projectId}"); keeping existing substrate values\n');
		}

		// 7. Write `.beads/metadata.json` (`dolt_mode: "embedded"`, `dolt_database`, `project_id`).
		final metadataJson = InitRules.renderEmbeddedMetadataJson(databaseName, resolvedProjectId, existingMeta);
		final metaWriteErr = InitRunner.writeMetadataJsonAtomic(beadsDir, metadataJson);
		if (metaWriteErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(metaWriteErr));

		// 8. Create `.beads/config.yaml` (`0600`), applying `no-git-ops: true` in stealth and custom `agents.file`.
		final cfgErr = InitRunner.ensureConfigYaml(beadsDir, resolvedPrefix);
		if (cfgErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(cfgErr));
		if (req.stealth) {
			final noGitErr = InitRunner.setConfigYamlKey(beadsDir, "no-git-ops", "true");
			if (noGitErr != null)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(noGitErr));
		}
		if (req.agentsFile != "") {
			final afErr = InitRunner.setConfigYamlKey(beadsDir, "agents.file", Json.stringify(req.agentsFile));
			if (afErr != null)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(afErr));
		}

		// 9. Create `.beads/README.md` (`0644`) and `.beads/.local_version` (`0600`).
		final readmeErr = InitRunner.ensureReadme(beadsDir);
		if (readmeErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(readmeErr));
		final verErr = InitRunner.writeLocalVersion(beadsDir);
		if (verErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(verErr));

		// 10. Write tracking metadata (`bd_version`, verified `repo_id`, verified `clone_id`, `last_import_time`).
		final repoId = inGitRepo ? InitRunner.computeRepoId(directory) : "";
		final cloneId = InitRunner.computeCloneId(directory);
		switch InitStoreAccess.writeTrackingMetadata(beadsDir, databaseName, {
			bdVersion: CURRENT_BD_VERSION,
			repoId: repoId,
			cloneId: cloneId,
			lastImportTime: InitRunner.nowUtcRfc3339(),
			configureRemote: false,
			remoteUrl: ""
		}) {
			case Failure(message):
				if (!quiet)
					ctx.output.writeStderr('Warning: failed to write tracking metadata: $message\n');
			case Success(trackRes):
				if (!quiet) {
					for (warn in trackRes.warnings)
						ctx.output.writeStderr('$warn\n');
				}
		}

		// 11. Commit initial Dolt state (`DOLT_COMMIT('-Am', 'bd init')`, including `config`).
		switch InitStoreAccess.commitAll(beadsDir, databaseName, "bd init") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to commit initial Dolt state: $message'));
			case Success(_):
		}

		// 12. Optional `--from-jsonl` import using Wave 2 import pipeline.
		var importedCount = 0;
		if (fromJsonlPath != "") {
			final refreshedCfg = LayeredConfig.forWorkspace(beadsDir);
			final actor = ctx.actor.resolve(invocation.actor);
			switch InitRunner.importLocalJsonl(beadsDir, databaseName, fromJsonlPath, actor, ctx.yamlCustomStatuses(refreshedCfg),
				ctx.yamlCustomTypes(refreshedCfg)) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to import from $fromJsonlPath: $message'));
				case Success(importRes):
					importedCount = importRes.created;
					if (!quiet) {
						for (warn in importRes.warnings)
							ctx.output.writeStderr('Warning: skipped dependency $warn\n');
					}
			}
		}

		// 13. Install `.beads/hooks/` unless `--skip-hooks` or `--stealth` (or outside git).
		var hooksInstalled = false;
		if (!req.skipHooks && !req.stealth && inGitRepo) {
			final hookErr = GitHooksRunner.installHooks(false, false, false, true, directory, text -> {
				if (!quiet)
					ctx.output.writeStdout(text);
			});
			if (hookErr != null) {
				if (!quiet)
					ctx.output.writeStderr('Warning: failed to install git hooks: $hookErr\n');
			} else {
				hooksInstalled = true;
			}
		}

		// 14. Set `beads.role` in git config (defaults to `maintainer` in non-interactive or when unset).
		if (inGitRepo) {
			final targetRole = req.role != "" ? req.role : (InitRunner.getBeadsRole(directory) == "" ? "maintainer" : "");
			if (targetRole != "") {
				final roleErr = InitRunner.setBeadsRole(directory, targetRole);
				if (roleErr != null && !quiet)
					ctx.output.writeStderr('Warning: $roleErr\n');
			}
		}

		// 15. Create/update `AGENTS.md` (or `--agents-file`) unless `--skip-agents` or `--stealth`.
		var updatedAgentsFile = "";
		if (!req.skipAgents && !req.stealth) {
			final refreshedCfg = LayeredConfig.forWorkspace(beadsDir);
			final hasRemote = goTrimSpace(refreshedCfg.getString("sync.remote")) != "";
			final noPush = refreshedCfg.getBool("no-push");
			final agentRes = InitRunner.updateAgentsFile(effectiveRoot, agentsFilename, req.agentsTemplate, req.agentsProfile, {
				hasRemote: hasRemote,
				noPush: noPush
			});
			if (!agentRes.ok)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(agentRes.error));
			updatedAgentsFile = agentsFilename;
		}

		// 16. Auto-stage and create bootstrap git commit when not stealth, in a git repo, and local `.beads`.
		final useLocalBeads = !explicitBeadsDir;
		if (!req.stealth && inGitRepo && useLocalBeads) {
			final commitWarn = InitRunner.commitBeadsInitFiles(directory, req.skipAgents ? "" : agentsFilename);
			if (commitWarn != null && !quiet)
				ctx.output.writeStderr('$commitWarn\n');
		}

		if (!quiet)
			ctx.output.writeStdout(InitView.renderInitSummary(resolvedPrefix, databaseName, req.stealth, hooksInstalled, updatedAgentsFile, importedCount));
		return 0;
	}
}
