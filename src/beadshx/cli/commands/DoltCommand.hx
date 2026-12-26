package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.DoltView;
import beadshx.cli.commands.DoltServerCommand.DoltServerSubcommand;
import beadshx.cli.InitRunner;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.ConfigDrift.isFalsyBool;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.commandOwnedError;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.remote.DoltRemoteRules;
import beadshx.remote.DoltRemoteRules.AdoptDecision;
import beadshx.remote.DoltRemoteRules.AdoptPolicy;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.DoltRemoteRules.ResetDataClassifyResult;
import beadshx.remote.DoltRemoteRules.ResetDataKind;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DoltRemoteRuntime;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.DoltRemoteStorePort.DoltPullOutcome;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;
import haxe.Json;

/**
	Per-domain handler for `bd dolt` and its 9 Slice 1 subcommands:
	`dolt`, `dolt remote`, `dolt remote add`, `dolt remote list`,
	`dolt remote remove`, `dolt commit`, `dolt push`, `dolt pull`, `dolt show`,
	and `dolt status` (`cmd/bd/dolt.go`, `cmd/bd/dolt_local_only.go`,
	`cmd/bd/dolt_remote_guard.go`, `cmd/bd/dolt_remote_adopt.go`, `beadshx-m13-04`).

	Why: wires all Dolt remote management, version-control transfer, and
	configuration/status diagnostics through `DoltRemoteStoreAccess`,
	`DoltRemoteRuntime`, `DoltRemoteRules`, and `DoltView` without modifying
	`EmbeddedWritePort.hx` or `EmbeddedStorePort.hx`.
**/
final class DoltCommand implements CommandGroupSpec {
	public final name:String = "dolt";

	/** Creates the `dolt` command group handler. */
	public function new() {}

	/** Reports whether `command` belongs to the `dolt` command group. */
	public function handles(command:Command):Bool {
		return switch command {
			case Dolt | DoltCleanDatabases | DoltRemote | DoltRemoteAdd | DoltRemoteList | DoltRemoteRemove | DoltRemoteResetData | DoltCommit | DoltKillall |
				DoltPush | DoltPull | DoltSet | DoltShow | DoltStart | DoltStatus | DoltStop | DoltTest: true;
			case _: false;
		};
	}

	/**
		Dispatches `bd dolt` group help, no-DB diagnostics (`show`, `status`,
		`clean-databases`), server lifecycle commands (`start`, `stop`, `test`,
		`set`, `killall`), or store-opening version-control/remote subcommands
		(`commit`, `push`, `pull`, `remote add/list/remove/reset-data`).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case Dolt:
				ctx.output.writeStdout(DoltView.doltGroupHelp(ctx.upstreamGlobalFlags()));
				0;
			case DoltRemote:
				ctx.output.writeStdout(DoltView.doltRemoteGroupHelp(ctx.upstreamGlobalFlags()));
				0;
			case DoltCleanDatabases:
				runCleanDatabases(ctx, invocation);
			case DoltShow:
				runShow(ctx, invocation);
			case DoltStatus:
				runStatus(ctx, invocation);
			case DoltStart | DoltStop | DoltTest | DoltSet | DoltKillall:
				final subcommand:DoltServerSubcommand = switch invocation.command {
					case DoltStart: DoltStart;
					case DoltStop: DoltStop;
					case DoltTest: DoltTest;
					case DoltSet: DoltSet;
					case _: DoltKillall;
				};
				DoltServerCommand.runDoltServer(ctx, invocation, {
					subcommand: subcommand,
					force: invocation.doltReq.force,
					setKey: invocation.doltReq.setKey,
					setValue: invocation.doltReq.setValue,
					updateConfig: invocation.doltReq.updateConfig
				});
			case DoltCommit | DoltPush | DoltPull | DoltRemoteAdd | DoltRemoteList | DoltRemoteRemove | DoltRemoteResetData:
				runWithStore(ctx, invocation);
			case _:
				1;
		};
	}

	// =========================================================================
	// No-DB Diagnostics (`bd dolt show`, `bd dolt status`)
	// =========================================================================

	/** Executes `bd dolt show` without opening a Dolt store (`cmd/bd/dolt.go:1904-2003`). */
	function runShow(ctx:CommandContext, invocation:Invocation):Int {
		final beadsDir = DoltRemoteRuntime.resolveDoltBeadsDir(invocation.directory);
		if (beadsDir == "")
			return ctx.runFailure(invocation.output, handleError(NotFoundWorkspace, CauseMessage("no beads database found")));

		final meta = switch DoltRemoteRuntime.loadWorkspaceMetadata(beadsDir) {
			case Failure(err):
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(err)));
			case Success(m):
				m;
		};

		final config = LayeredConfig.forWorkspace(beadsDir);
		final sharedServer = config.sharedServerMode();
		final embedded = meta.doltMode != "server" && !meta.proxiedServer && !sharedServer;
		final embeddedDataDir = DoltRemoteRuntime.joinPath(beadsDir, "embeddeddolt");
		final showPort = DoltRemoteRuntime.resolveServerPort(beadsDir, meta.port, config.getString("dolt.port"));
		final connectionOk = !embedded && meta.backend == "dolt" ? DoltRemoteRuntime.probeServerTcp(meta.host, showPort) : false;

		final styles = ctx.terminalStyles();
		final remotes = embedded
			|| meta.backend == "dolt" ? DoltRemoteRuntime.persistedRemotesForMode(beadsDir, meta.database, embedded,
				msg -> ctx.output.writeStderr(styles.renderWarn(msg) + "\n")) : [];

		final viewInput:DoltView.DoltShowViewInput = {
			backend: meta.backend,
			database: meta.database,
			embedded: embedded,
			dataDir: embeddedDataDir,
			host: meta.host,
			port: showPort,
			user: meta.user,
			tls: meta.tls,
			sharedServer: sharedServer,
			sharedServerDir: "",
			connectionTested: !embedded,
			connectionOk: connectionOk,
			remotes: remotes
		};

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(DoltView.renderDoltShowJson(viewInput)));

		ctx.output.writeStdout(DoltView.renderDoltShowHuman(viewInput, s -> styles.renderPass(s), s -> styles.renderWarn(s)));
		return 0;
	}

	/** Executes `bd dolt status` without opening a Dolt store (`cmd/bd/dolt.go:1065-1118`). */
	function runStatus(ctx:CommandContext, invocation:Invocation):Int {
		final beadsDir = DoltRemoteRuntime.resolveDoltBeadsDir(invocation.directory);
		if (beadsDir == "")
			return ctx.runFailure(invocation.output, handleError(NotFoundWorkspace, CauseMessage("no beads database found")));

		final meta = switch DoltRemoteRuntime.loadWorkspaceMetadata(beadsDir) {
			case Failure(err):
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(err)));
			case Success(m):
				m;
		};

		if (meta.backend != "dolt") {
			ctx.output.writeStdout(DoltView.renderDoltStatusNonDoltHuman(meta.backend));
			return 0;
		}

		final config = LayeredConfig.forWorkspace(beadsDir);
		final sharedServer = config.sharedServerMode();
		final isServerMode = meta.doltMode == "server" || config.doltServerMode(meta.doltMode, meta.host);
		final embedded = !isServerMode && !meta.proxiedServer && !sharedServer;
		final localOnly = config.getBool("dolt.local-only");

		if (embedded) {
			final dataDir = DoltRemoteRuntime.joinPath(beadsDir, "embeddeddolt");
			final input:DoltView.DoltEmbeddedStatusInput = {
				dataDir: dataDir,
				dataDirExists: DoltRemoteRuntime.isDirectory(dataDir),
				localOnly: localOnly
			};
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(DoltView.renderDoltStatusEmbeddedJson(input)));
			final styles = ctx.terminalStyles();
			ctx.output.writeStdout(DoltView.renderDoltStatusEmbeddedHuman(input, s -> styles.renderWarn(s)));
			return 0;
		}

		// Distinguish externally-managed servers from local bd-managed servers (`cmd/bd/dolt.go:1104-1204`).
		final envHost = DoltRemoteRuntime.envValue("BEADS_DOLT_SERVER_HOST");
		final effectiveHost = envHost != null && goTrimSpace(envHost) != "" ? goTrimSpace(envHost) : meta.host;
		final showPort = DoltRemoteRuntime.resolveServerPort(beadsDir, meta.port, config.getString("dolt.port"));
		final envAutoStart = DoltRemoteRuntime.envValue("BEADS_DOLT_AUTO_START");
		final autoStartDisabled = (envAutoStart != null && isFalsyBool(envAutoStart)) || isFalsyBool(config.getString("dolt.auto-start"));
		final useExternal = DoltRemoteRules.shouldUseExternalDoltStatus(isServerMode, effectiveHost, meta.proxiedServer, autoStartDisabled, sharedServer);

		if (useExternal) {
			final probe = DoltRemoteRuntime.probeServerMysqlStatus(effectiveHost, showPort, meta.user, meta.tls);
			final extInput:DoltView.DoltExternalStatusInput = {
				host: effectiveHost,
				port: showPort,
				user: meta.user,
				database: meta.database,
				tls: meta.tls,
				running: probe.running,
				version: probe.version,
				errorMessage: probe.errorMessage
			};
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(DoltView.renderDoltStatusExternalJson(extInput)));
			ctx.output.writeStdout(DoltView.renderDoltStatusExternalHuman(extInput));
			return 0;
		}

		// Local bd-managed server mode: inspect PID file and confirm a real MySQL handshake.
		final managedPid = DoltRemoteRuntime.probeLocalManagedServerPid(beadsDir);
		final sqlRunning = managedPid > 0
			&& showPort > 0
			&& DoltRemoteRuntime.probeServerMysqlStatus(effectiveHost, showPort, meta.user, meta.tls).running;
		final dataDir = DoltRemoteRuntime.joinPath(beadsDir, "dolt");
		final localInput:DoltView.DoltLocalStatusInput = {
			running: sqlRunning,
			pid: sqlRunning ? managedPid : 0,
			port: sqlRunning ? showPort : 0,
			expectedPort: showPort,
			dataDir: sqlRunning ? dataDir : "",
			logPath: DoltRemoteRuntime.joinPath(beadsDir, "dolt-server.log"),
			sharedServer: sharedServer,
			debugMode: false,
			debugProfileDir: "",
			localOnly: localOnly
		};
		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderLocalStatusJson(localInput)));
		ctx.output.writeStdout(DoltView.renderDoltStatusLocalHuman(localInput));
		return 0;
	}

	/**
		Executes `bd dolt clean-databases` without opening a Dolt store
		(`cmd/bd/dolt.go:1439-1467`). Embedded workspaces refuse with upstream's
		exact message; server-mode workspaces return the build's server-route refusal.
	**/
	function runCleanDatabases(ctx:CommandContext, invocation:Invocation):Int {
		final beadsDir = DoltRemoteRuntime.resolveDoltBeadsDir(invocation.directory);
		if (beadsDir == "")
			return ctx.runFailure(invocation.output,
				handleError(NotFoundWorkspace, CauseMessage("no active beads workspace found"),
					"Hint: run 'bd where' to inspect the resolved workspace, or 'bd init' to create a new database\n"));

		final meta = switch DoltRemoteRuntime.loadWorkspaceMetadata(beadsDir) {
			case Failure(err):
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(err)));
			case Success(m):
				m;
		};

		final config = LayeredConfig.forWorkspace(beadsDir);
		final sharedServer = config.sharedServerMode();
		final embedded = meta.doltMode != "server" && !meta.proxiedServer && !sharedServer;
		if (embedded)
			return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(DoltView.DOLT_CLEAN_DATABASES_EMBEDDED_ERROR)));

		return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));
	}

	// =========================================================================
	// Store-Opening Subcommands (`commit`, `push`, `pull`, `remote add/list/remove`)
	// =========================================================================

	function runWithStore(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (_, location) -> {
			switch invocation.command {
				case DoltCommit: runCommit(ctx, invocation, location);
				case DoltPush: runPush(ctx, invocation, location);
				case DoltPull: runPull(ctx, invocation, location);
				case DoltRemoteAdd: runRemoteAdd(ctx, invocation, location);
				case DoltRemoteList: runRemoteList(ctx, invocation, location);
				case DoltRemoteRemove: runRemoteRemove(ctx, invocation, location);
				case DoltRemoteResetData: runRemoteResetData(ctx, invocation, location);
				case _: 1;
			}
		});
	}

	/** Executes `bd dolt commit [-m <msg>]` (`cmd/bd/dolt.go:725-756`). */
	function runCommit(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("dolt commit", false));

		final databaseName = selectedDatabaseName(invocation, location);
		var msg = invocation.doltReq.message;
		if (msg == "") {
			final actorName = resolveActorName(ctx, invocation, config);
			msg = 'bd: dolt commit (auto-commit) by ${actorName}';
		}

		// Lenient open matches upstream `isWorkingSetReconcileCommand` (`cmd/bd/main.go:296-305`).
		return switch DoltRemoteStoreAccess.commitAll(location.path, databaseName, msg, false, true) {
			case Failure(err):
				if (DoltRemoteRules.isNothingToCommitError(err)) {
					ctx.output.writeStdout("Nothing to commit.\n");
					0;
				} else {
					ctx.runFailure(invocation.output, handleError(StorageOpenFailed, CauseMessage(err)));
				}
			case Success(outcome):
				ctx.output.writeStdout(outcome.committed ? "Committed.\n" : "Nothing to commit.\n");
				0;
		};
	}

	/** Executes `bd dolt push [--force] [--remote NAME] [-y|--yes] [--no-adopt]` (`cmd/bd/dolt.go:529-606`). */
	function runPush(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final config = LayeredConfig.forWorkspace(location.path);

		// 1. Check `no-push` BEFORE `dolt.local-only` (`cmd/bd/dolt.go:530-533`).
		if (config.getBool("no-push")) {
			ctx.output.writeStdout(DoltView.renderNoPushSkipHuman());
			return 0;
		}

		// 2. Check `dolt.local-only` (`cmd/bd/dolt.go:534-545`).
		if (config.getBool("dolt.local-only")) {
			if (invocation.output == Json) {
				// Upstream uses outputJSONRaw: no schema_version, no BD_JSON_ENVELOPE wrapper.
				ctx.output.writeStdout(DoltView.renderDoltLocalOnlyRawJson());
				return 0;
			}
			ctx.output.writeStdout(DoltView.renderDoltPushLocalOnlyHuman());
			return 0;
		}

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("dolt push", false));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final force = invocation.doltReq.force;
		final remote = invocation.doltReq.remote;

		if (remote != "") {
			ctx.output.writeStdout('Pushing to Dolt remote ${goQuote(remote)}...\n');
			return switch DoltRemoteStoreAccess.push(location.path, databaseName, remote, force, false) {
				case Success(_):
					ctx.output.writeStdout("Push complete.\n");
					0;
				case Failure(err):
					ctx.output.writeStderr('Error: ${err}\n');
					if (DoltRemoteRules.isRemoteNotFoundError(err)) {
						ctx.output.writeStderr(DoltView.renderNamedRemoteNotFoundGuidance(remote));
					} else if (DoltRemoteRules.isAncestorPkMismatchError(err)) {
						ctx.output.writeStderr(DoltView.renderAncestorPkMismatchGuidance(DoltRemoteRules.ancestorPkMismatchTable(err)));
					} else if (DoltRemoteRules.isDivergedHistoryError(err)) {
						ctx.output.writeStderr(DoltView.renderDivergedHistoryGuidance());
					}
					1;
			};
		}

		// Default remote path: attempt fail-closed git-origin adoption if no Dolt remote exists.
		final policy = DoltRemoteRules.buildAdoptPolicy(invocation.doltReq.yes, invocation.doltReq.noAdopt, DoltRemoteRuntime.envValue("BD_NO_REMOTE_ADOPT"),
			InitRunner.isStdinTerminal(), invocation.output == Json);
		switch tryAdoptGitOriginRemoteForPush(ctx, invocation, location.path, databaseName, policy) {
			case AdoptFailed(err):
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(err)));
			case AdoptConfigured:
				ctx.output.writeStdout("Configured Dolt remote origin from git origin.\n");
			case AdoptSkipped:
		}

		ctx.output.writeStdout("Pushing to Dolt remote...\n");
		return switch DoltRemoteStoreAccess.push(location.path, databaseName, "", force, false) {
			case Success(_):
				ctx.output.writeStdout("Push complete.\n");
				0;
			case Failure(err):
				if (isConfirmedNoRemote(location.path, databaseName, err)) {
					ctx.output.writeStdout(DoltView.renderNoRemoteGuidance());
					return 0;
				}
				ctx.output.writeStderr('Error: ${err}\n');
				if (DoltRemoteRules.isAncestorPkMismatchError(err)) {
					ctx.output.writeStderr(DoltView.renderAncestorPkMismatchGuidance(DoltRemoteRules.ancestorPkMismatchTable(err)));
				} else if (DoltRemoteRules.isDivergedHistoryError(err)) {
					ctx.output.writeStderr(DoltView.renderDivergedHistoryGuidance());
				}
				1;
		};
	}

	/** Executes `bd dolt pull [--remote NAME] [--strategy ours|theirs]` (`cmd/bd/dolt.go:628-707`). */
	function runPull(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final config = LayeredConfig.forWorkspace(location.path);

		if (config.getBool("dolt.local-only")) {
			if (invocation.output == Json) {
				ctx.output.writeStdout(DoltView.renderDoltLocalOnlyRawJson());
				return 0;
			}
			ctx.output.writeStdout(DoltView.renderDoltPullLocalOnlyHuman());
			return 0;
		}

		final strategy = invocation.doltReq.strategy;
		if (strategy != "") {
			final stratErr = DoltRemoteRules.validateConflictStrategy(strategy);
			if (stratErr != null)
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(stratErr)));
		}

		if (location.proxiedServer || ctx.opensServerStore(location)) {
			if (strategy != "") {
				return ctx.runFailure(invocation.output,
					handleError(UsageInvalidArguments,
						CauseMessage("storage backend does not support --strategy pulls (#4992): only embedded storage does; on server-mode/sql-server storage, resolve conflicts with 'bd conflicts resolve' or the raw dolt CLI")));
			}
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));
		}

		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("dolt pull", false));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final remote = invocation.doltReq.remote;

		if (remote != "")
			ctx.output.writeStdout('Pulling from Dolt remote ${goQuote(remote)}...\n');
		else
			ctx.output.writeStdout("Pulling from Dolt remote...\n");

		return switch DoltRemoteStoreAccess.pull(location.path, databaseName, remote, strategy, false, notice -> ctx.output.writeStderr(notice)) {
			case PullSucceeded:
				ctx.output.writeStdout("Pull complete.\n");
				0;
			case PullMergeConflicts(_, message):
				ctx.output.writeStderr('Error: ${message}\n');
				1;
			case PullFailed(err):
				if (remote == "" && isConfirmedNoRemote(location.path, databaseName, err)) {
					ctx.output.writeStdout(DoltView.renderNoRemoteGuidance());
					return 0;
				}
				ctx.output.writeStderr('Error: ${err}\n');
				if (remote != "" && DoltRemoteRules.isRemoteNotFoundError(err)) {
					ctx.output.writeStderr(DoltView.renderNamedRemoteNotFoundGuidance(remote));
				} else if (DoltRemoteRules.isAncestorPkMismatchError(err)) {
					ctx.output.writeStderr(DoltView.renderAncestorPkMismatchGuidance(DoltRemoteRules.ancestorPkMismatchTable(err)));
				} else if (DoltRemoteRules.isDivergedHistoryError(err)) {
					ctx.output.writeStderr(DoltView.renderDivergedHistoryGuidance());
				}
				1;
		};
	}

	/** Executes `bd dolt remote add <name> <url> [--allow-git-origin]` (`cmd/bd/dolt.go:1603-1660`). */
	function runRemoteAdd(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final config = LayeredConfig.forWorkspace(location.path);

		// 1. Check `dolt.local-only` first (`cmd/bd/dolt.go:1604-1608`).
		if (config.getBool("dolt.local-only")) {
			ctx.output.writeStderr(DoltView.renderRemoteAddLocalOnlyError());
			return 1;
		}

		final name = invocation.doltReq.remoteName;
		final url = invocation.doltReq.remoteUrl;
		final allowGitOrigin = invocation.doltReq.allowGitOrigin;
		final workDir = goTrimSpace(invocation.directory);

		// 2. Check git-origin guard (`cmd/bd/dolt.go:1609-1618`).
		final gitOrigin = DoltRemoteRuntime.gitOriginGetUrl(workDir);
		if (DoltRemoteRules.doltRemoteMatchesGitOriginUrl(url, gitOrigin)) {
			if (!allowGitOrigin) {
				ctx.output.writeStderr(DoltView.renderRemoteAddGitOriginRefusal(url));
				return 1;
			}
			ctx.output.writeStderr(DoltView.renderRemoteAddGitOriginWarning(url));
		}

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		if (ctx.strictReadonly(invocation, config)) {
			if (invocation.output == Json) {
				ctx.output.writeStderr(DoltView.renderDoltJsonError("operation 'dolt remote add' is not allowed in read-only mode", "remote_add_failed",
					ctx.output.usesJsonEnvelope()));
				return 1;
			}
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("dolt remote add", true));
		}

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);

		switch ensureDoltRemote(ctx, location.path, databaseName, name, url) {
			case EnsureCanceled:
				ctx.output.writeStdout("Canceled.\n");
				return 0;
			case EnsureFailed(err):
				if (invocation.output == Json)
					ctx.output.writeStderr(DoltView.renderDoltJsonError(err, "remote_add_failed", ctx.output.usesJsonEnvelope()));
				else
					ctx.output.writeStderr('Error adding remote: ${err}\n');
				return 1;
			case EnsureDone:
		}

		// 3. Persist `sync.remote` to `.beads/config.yaml` when adding `"origin"` (`cmd/bd/dolt.go:1640-1647`).
		if (name == "origin") {
			final yamlErr = DoltRemoteRuntime.setYamlConfigInDir(location.path, "sync.remote", url);
			if (yamlErr != null)
				return ctx.runFailure(invocation.output,
					handleError(StorageOpenFailed, CauseMessage('failed to persist sync.remote to config.yaml: ${yamlErr}')));
			if (DoltRemoteRuntime.isGitRepo(workDir))
				DoltRemoteRuntime.commitBeadsConfig(location.path, workDir, "bd: update sync.remote");
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(DoltView.renderDoltRemoteAddJson(name, url)));

		ctx.output.writeStdout(DoltView.renderDoltRemoteAddHuman(name, url));
		return 0;
	}

	/** Executes `bd dolt remote list` (`cmd/bd/dolt.go:1668-1701`). */
	function runRemoteList(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);

		return switch DoltRemoteStoreAccess.listRemotes(location.path, databaseName) {
			case Failure(err):
				if (invocation.output == Json)
					ctx.output.writeStderr(DoltView.renderDoltJsonError(err, "remote_list_failed", ctx.output.usesJsonEnvelope()));
				else
					ctx.output.writeStderr('Error listing remotes: ${err}\n');
				1;
			case Success(remotes):
				if (invocation.output == Json) {
					// Upstream passes []doltRemoteListJSON to outputJSON: bare array unless BD_JSON_ENVELOPE=1.
					ctx.output.writeStdout(DoltView.renderDoltRemoteListJson(remotes, ctx.output.usesJsonEnvelope()));
					return 0;
				}
				ctx.output.writeStdout(DoltView.renderDoltRemoteListHuman(remotes));
				0;
		};
	}

	/** Executes `bd dolt remote remove <name>` (`cmd/bd/dolt.go:1731-1775`). */
	function runRemoteRemove(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config)) {
			if (invocation.output == Json) {
				ctx.output.writeStderr(DoltView.renderDoltJsonError("operation 'dolt remote remove' is not allowed in read-only mode", "remote_remove_failed",
					ctx.output.usesJsonEnvelope()));
				return 1;
			}
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("dolt remote remove", true));
		}

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final name = invocation.doltReq.remoteName;
		final workDir = goTrimSpace(invocation.directory);

		switch DoltRemoteStoreAccess.removeRemote(location.path, databaseName, name, false) {
			case Failure(err):
				if (invocation.output == Json)
					ctx.output.writeStderr(DoltView.renderDoltJsonError(err, "remote_remove_failed", ctx.output.usesJsonEnvelope()));
				else
					ctx.output.writeStderr('Error removing remote: ${err}\n');
				return 1;
			case Success(_):
		}

		if (name == "origin") {
			final currentSyncRemote = config.getString("sync.remote");
			if (currentSyncRemote != "") {
				final unsetErr = DoltRemoteRuntime.unsetYamlConfigInDir(location.path, "sync.remote");
				if (unsetErr != null)
					ctx.output.writeStderr('Warning: failed to clear sync.remote from config.yaml: ${unsetErr}\n');
				if (DoltRemoteRuntime.isGitRepo(workDir))
					DoltRemoteRuntime.commitBeadsConfig(location.path, workDir, "bd: clear sync.remote");
			}
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(DoltView.renderDoltRemoteRemoveJson(name)));

		ctx.output.writeStdout(DoltView.renderDoltRemoteRemoveHuman(name));
		return 0;
	}

	/**
		Executes `bd dolt remote reset-data <name> [-y|--yes]`
		(`cmd/bd/dolt_remote_reset_data.go:223-354`).
	**/
	function runRemoteResetData(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final config = LayeredConfig.forWorkspace(location.path);

		// 1. Check strict readonly first (`CheckReadonly("dolt remote reset-data")`).
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("dolt remote reset-data", true));

		final name = invocation.doltReq.remoteName;

		// 2. Refuse proxied-server mode.
		if (location.proxiedServer) {
			return ctx.runFailure(invocation.output,
				ctx.untypedErrorRespectJson("bd dolt remote reset-data is not supported over a proxied bd server; run it from the workspace that hosts the Dolt database"));
		}

		// 3. Refuse when `dolt.local-only=true` (stderr text even in JSON mode, exit 1).
		if (config.getBool("dolt.local-only")) {
			ctx.output.writeStderr(DoltView.renderRemoteResetDataLocalOnlyError());
			return 1;
		}

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);

		// 4. Verify the named remote is configured in `dolt_remotes`.
		final remotes = switch DoltRemoteStoreAccess.listRemotes(location.path, databaseName) {
			case Failure(err):
				return ctx.runFailure(invocation.output, handleError(StorageOpenFailed, CauseMessage('listing remotes: ${err}')));
			case Success(list):
				list;
		};
		final url = findRemoteUrl(remotes, name);
		if (url == "") {
			return runStderrErrorWithHint(ctx, invocation, UsageInvalidArguments, 'remote ${goQuote(name)} is not configured',
				"Use 'bd dolt remote list' to see configured remotes.");
		}
		final urlErr = DoltRemoteRules.validateRemoteUrl(url);
		if (urlErr != null)
			return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage('invalid remote URL for ${goQuote(name)}: ${urlErr}')));

		// 5. Refuse dirty working sets (`HasCommittablePending`) so uncommitted edits are never dropped.
		switch DoltRemoteStoreAccess.hasCommittablePending(location.path, databaseName) {
			case Failure(err):
				return ctx.runFailure(invocation.output, handleError(StorageOpenFailed, CauseMessage('checking working set: ${err}')));
			case Success(true):
				return runStderrErrorWithHint(ctx, invocation, UsageInvalidArguments, "working set has uncommitted changes; refusing to reset remote data",
					"Run 'bd dolt commit' first — the rebuilt remote holds exactly HEAD.");
			case Success(false):
		}

		// 6. Classify the remote URL (git-backed, native file store, absent file dir, or unsupported cloud).
		final classified = switch DoltRemoteRuntime.classifyResetDataRemote(url) {
			case ResetDataClassifyError(err):
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(err)));
			case ResetDataClassified(ResetDataUnsupported, _):
				return runStderrErrorWithHint(ctx, invocation, UsageInvalidArguments, 'cannot clear stored data on remote ${goQuote(name)} (${url})',
					'Replace the remote with a fresh URL or prefix instead:\n'
					+ '  bd dolt remote remove ${name}\n'
					+ '  bd dolt remote add ${name} <fresh-url>\n'
					+ '  bd dolt push --force');
			case ResetDataClassified(kind, filePath):
				{kind: kind, filePath: filePath};
		};
		if (classified.kind == ResetDataFileStore && classified.filePath != null) {
			final selfWipeErr = DoltRemoteRuntime.refuseResetTargetInsideBeadsDir(classified.filePath, location.path);
			if (selfWipeErr != null)
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(selfWipeErr)));
		}

		// 7. Fail-closed confirmation unless `--yes`/`-y` is set.
		if (!invocation.doltReq.yes) {
			if (!InitRunner.isStdinTerminal() || invocation.output == Json) {
				return runStderrErrorWithHint(ctx, invocation, UsageInvalidArguments,
					'reset-data replaces all Dolt data stored on remote ${goQuote(name)} (${url})', "Re-run with --yes to confirm.");
			}
			ctx.output.writeStdout(DoltView.renderRemoteResetDataConfirmPrompt(name, url));
			final response = InitRunner.readInteractiveLine();
			if (!DoltRemoteRules.isAffirmativePromptResponse(response)) {
				ctx.output.writeStdout("Canceled.\n");
				return 0;
			}
		}

		// 8. Clear the remote's data plane according to its kind.
		var deletedRefs = new Array<String>();
		var clearedStore = false;
		switch classified.kind {
			case ResetDataGitBacked:
				final gitUrl = DoltRemoteRules.resetDataGitUrl(url);
				final refs = switch DoltRemoteRuntime.lsRemoteDoltDataRefs(gitUrl) {
					case Failure(err):
						return ctx.runFailure(invocation.output, handleError(StorageOpenFailed, CauseMessage(err)));
					case Success(list):
						list;
				};
				if (refs.length == 0) {
					ctx.output.writeStdout("No Dolt data refs found on the remote (already reset?); pushing fresh store.\n");
				} else {
					switch DoltRemoteRuntime.deleteGitDoltDataRefs(gitUrl, refs) {
						case Failure(err):
							return ctx.runFailure(invocation.output, handleError(StorageOpenFailed, CauseMessage(err)));
						case Success(_):
					}
					deletedRefs = refs;
					ctx.output.writeStdout('Deleted ${refs.join(", ")} on ${gitUrl}\n');
				}
			case ResetDataFileStore:
				final path = classified.filePath != null ? classified.filePath : "";
				switch DoltRemoteRuntime.clearDoltFileStore(path, location.path) {
					case Failure(err):
						return ctx.runFailure(invocation.output, handleError(StorageOpenFailed, CauseMessage(err)));
					case Success(_):
				}
				clearedStore = true;
				ctx.output.writeStdout('Cleared remote store ${path}\n');
			case ResetDataFileAbsent:
				ctx.output.writeStdout("Remote store is empty or absent; pushing fresh store.\n");
			case ResetDataUnsupported:
		}

		// 9. Rebuild the remote store by force-pushing local HEAD.
		ctx.output.writeStdout('Force-pushing to remote ${goQuote(name)}...\n');
		switch DoltRemoteStoreAccess.push(location.path, databaseName, name, true, false) {
			case Failure(perr):
				return ctx.runFailure(invocation.output,
					handleError(StorageOpenFailed,
						CauseMessage('push after reset failed (the remote\'s data refs were already removed — re-run \'bd dolt push --force --remote ${name}\' once the cause is fixed): ${perr}')));
			case Success(_):
		}

		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(DoltView.renderDoltRemoteResetDataJson(name, url, deletedRefs, clearedStore)));
		}
		ctx.output.writeStdout(DoltView.renderRemoteResetDataCompleteHuman(name));
		return 0;
	}

	function runStderrErrorWithHint(ctx:CommandContext, invocation:Invocation, code:DiagnosticCode, message:String, hint:String):Int {
		final human = DoltView.renderStderrErrorWithHintHuman(message, hint);
		final json = DoltView.renderStderrErrorWithHintJson(message, hint, ctx.output.usesJsonEnvelope());
		return ctx.runFailure(invocation.output, commandOwnedError(code, CauseMessage(message), human, json));
	}

	// =========================================================================
	// Helpers (`ensureDoltRemote`, `adoptGitOriginRemoteForPush`, `isConfirmedNoRemote`)
	// =========================================================================

	function ensureDoltRemote(ctx:CommandContext, beadsDir:String, databaseName:String, name:String, url:String):EnsureRemoteOutcome {
		final remotes = switch DoltRemoteStoreAccess.listRemotes(beadsDir, databaseName) {
			case Failure(err): return EnsureFailed('list existing remotes: ${err}');
			case Success(list): list;
		};
		var existingUrl = findRemoteUrl(remotes, name);
		var existingFromDiskOnly = false;
		if (existingUrl == "") {
			final persisted = DoltRemoteRuntime.persistedRemotesForMode(beadsDir, databaseName, true, null);
			existingUrl = findRemoteUrl(persisted, name);
			existingFromDiskOnly = existingUrl != "";
		}
		if (existingUrl == "") {
			return switch DoltRemoteStoreAccess.addRemote(beadsDir, databaseName, name, url, false) {
				case Failure(err): EnsureFailed(err);
				case Success(_): EnsureDone;
			};
		}
		if (DoltRemoteRules.remoteUrlsMatch(existingUrl, url))
			return EnsureDone;

		if (!confirmRemoteOverwrite(ctx, "SQL server", name, existingUrl, url))
			return EnsureCanceled;

		switch DoltRemoteStoreAccess.removeRemote(beadsDir, databaseName, name, false) {
			case Failure(err) if (!existingFromDiskOnly):
				return EnsureFailed('remove existing remote ${name}: ${err}');
			case Failure(_) | Success(_):
		}
		return switch DoltRemoteStoreAccess.addRemote(beadsDir, databaseName, name, url, false) {
			case Failure(err): EnsureFailed(err);
			case Success(_): EnsureDone;
		};
	}

	function confirmRemoteOverwrite(ctx:CommandContext, surface:String, name:String, existingUrl:String, newUrl:String):Bool {
		if (!InitRunner.isStdinTerminal())
			return true;
		ctx.output.writeStdout(DoltView.renderRemoteOverwritePrompt(surface, name, existingUrl, newUrl));
		return DoltRemoteRules.isAffirmativePromptResponse(InitRunner.readInteractiveLine());
	}

	function tryAdoptGitOriginRemoteForPush(ctx:CommandContext, invocation:Invocation, beadsDir:String, databaseName:String, policy:AdoptPolicy):AdoptOutcome {
		final configured = switch hasConfiguredRemote(beadsDir, databaseName) {
			case Failure(err): return AdoptFailed(err);
			case Success(v): v;
		};
		if (configured)
			return AdoptSkipped;

		final workDir = goTrimSpace(invocation.directory);
		final originUrl = DoltRemoteRuntime.gitOriginGetUrl(workDir);
		if (originUrl == null || originUrl == "")
			return AdoptSkipped;

		final remoteUrl = DoltRemoteRules.normalizeRemoteUrl(originUrl);
		switch DoltRemoteRules.decideRemoteAdoption(policy) {
			case AdoptRefuseDisabled:
				return AdoptSkipped;
			case AdoptRefuseNonInteractive:
				return AdoptFailed(DoltView.renderAdoptionRefusedError(remoteUrl, DoltRemoteRules.PUSH_ADOPT_OPT_IN));
			case AdoptAsk:
				ctx.output.writeStderr(DoltView.renderAdoptionPrompt(remoteUrl, DoltRemoteRules.PUSH_ADOPT_OPT_IN));
				if (!DoltRemoteRules.isAffirmativePromptResponse(InitRunner.readInteractiveLine()))
					return AdoptFailed("remote adoption declined; nothing was written and nothing was pushed");
			case AdoptProceed:
				ctx.output.writeStderr('Adopting Dolt remote origin from git origin: ${remoteUrl}\n');
		}

		switch DoltRemoteStoreAccess.addRemote(beadsDir, databaseName, "origin", remoteUrl, false) {
			case Failure(err):
				return AdoptFailed(err);
			case Success(_):
		}
		final yamlErr = DoltRemoteRuntime.setYamlConfigInDir(beadsDir, "sync.remote", remoteUrl);
		if (yamlErr != null)
			return AdoptFailed('failed to persist sync.remote to config.yaml: ${yamlErr}');
		ctx.output.writeStderr("Committing .beads/config.yaml (sync.remote) under your git identity.\n");
		DoltRemoteRuntime.commitBeadsConfig(beadsDir, workDir, "bd: update sync.remote");
		return AdoptConfigured;
	}

	function isConfirmedNoRemote(beadsDir:String, databaseName:String, errMsg:String):Bool {
		if (!DoltRemoteRules.isRemoteNotFoundError(errMsg))
			return false;
		return switch hasConfiguredRemote(beadsDir, databaseName) {
			case Success(configured): !configured;
			case Failure(_): false;
		};
	}

	function hasConfiguredRemote(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return switch DoltRemoteStoreAccess.listRemotes(beadsDir, databaseName) {
			case Failure(err): Failure(err);
			case Success(remotes):
				if (remotes.length > 0)
					return Success(true);
				Success(DoltRemoteRuntime.hasPersistedRemote(beadsDir, databaseName, true));
		};
	}

	static function findRemoteUrl(remotes:Array<RemoteEntry>, name:String):String {
		for (r in remotes) {
			if (r.name == name)
				return r.url;
		}
		return "";
	}

	/**
		Renders local bd-managed `doltserver.State` JSON matching `cmd/bd/dolt.go:1127`
		with keys sorted alphabetically for `writeRenderedJsonStdout`.

		@param input Local server status values.
		@return Indented JSON string with `schema_version: 1`.
	**/
	static function renderLocalStatusJson(input:DoltView.DoltLocalStatusInput):String {
		return '{\n' + '  "data_dir": ${haxe.Json.stringify(input.dataDir)},\n' + '  "pid": ${input.pid},\n' + '  "port": ${input.port},\n'
			+ '  "running": ${input.running ? "true" : "false"},\n' + '  "schema_version": 1\n' + '}\n';
	}

	static function selectedDatabaseName(invocation:Invocation, location:WorkspaceLocation):String {
		return invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
	}

	static function resolveActorName(ctx:CommandContext, invocation:Invocation, config:LayeredConfig):String {
		if (goTrimSpace(invocation.actor) != "")
			return goTrimSpace(invocation.actor);
		final fromEnv = DoltRemoteRuntime.envValue("BEADS_ACTOR");
		if (fromEnv != null && goTrimSpace(fromEnv) != "")
			return goTrimSpace(fromEnv);
		final fromLegacyEnv = DoltRemoteRuntime.envValue("BD_ACTOR");
		if (fromLegacyEnv != null && goTrimSpace(fromLegacyEnv) != "")
			return goTrimSpace(fromLegacyEnv);
		final fromCfg = goTrimSpace(config.getString("actor"));
		if (fromCfg != "")
			return fromCfg;
		final resolved = goTrimSpace(ctx.actor.resolve(invocation.actor));
		return resolved != "" ? resolved : "unknown";
	}
}

private enum EnsureRemoteOutcome {
	EnsureDone;
	EnsureCanceled;
	EnsureFailed(message:String);
}

private enum AdoptOutcome {
	AdoptConfigured;
	AdoptSkipped;
	AdoptFailed(message:String);
}
