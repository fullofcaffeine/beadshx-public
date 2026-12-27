package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.DoltView;
import beadshx.cli.InitRunner;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.SyncView;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.remote.DoltRemoteRules;
import beadshx.remote.DoltRemoteRules.AdoptDecision;
import beadshx.remote.DoltRemoteRules.AdoptPolicy;
import beadshx.remote.SyncLoopRules;
import beadshx.remote.SyncLoopRules.SyncConflictsStepResult;
import beadshx.remote.SyncLoopRules.SyncFingerprintStepResult;
import beadshx.remote.SyncLoopRules.SyncLoopDeps;
import beadshx.remote.SyncLoopRules.SyncMergeBlockersStepResult;
import beadshx.remote.SyncLoopRules.SyncPullStepResult;
import beadshx.remote.SyncLoopRules.SyncPushStepResult;
import beadshx.remote.SyncLoopRules.SyncRecomputeStepResult;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DoltRemoteRuntime;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.DoltRemoteStorePort.DoltPullOutcome;
import beadshx.store.DoltRemoteStorePort.RecomputeAllBlockedOutcome;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd sync` (`cmd:bd/sync`, Tier D1; `cmd/bd/sync.go`,
	`beadshx-m13-04` Slice 2).

	Why: executes the full pull -> positive conflict union -> guarded
	`RecomputeAllBlocked` -> bounded push-race retry loop with `.beads/sync-state.json`
	3-tick dirty-stuck escalation, immediate graph-table constraint-violation
	escalation, fail-closed git-origin adoption, `dolt.local-only` / `no-push` /
	`--readonly` / proxied-server guards, and exact 0/1/2/3/4 exit codes.
**/
final class SyncCommand implements CommandGroupSpec {
	public final name:String = "sync";

	/** Creates the `sync` command handler. */
	public function new() {}

	/** Reports whether `command` is `Command.Sync`. */
	public function handles(command:Command):Bool {
		return command == Sync;
	}

	/** Opens the workspace store and runs the `bd sync` federation loop. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (_, location) -> runSync(ctx, invocation, location));
	}

	function runSync(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		// 1. Refuse proxied-server mode (`cmd/bd/sync.go:701-703`).
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("sync is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);

		// 2. Enforce `--readonly` / `readonly` config (`CheckReadonly("sync")`, `cmd/bd/sync.go:704`).
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("sync", true));

		// 3. Honor `dolt.local-only=true` (`cmd/bd/sync.go:713-720`).
		if (config.getBool("dolt.local-only")) {
			if (invocation.output == Json) {
				final disabled = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_DISABLED);
				return ctx.writeRenderedJsonStdout(Success(SyncView.renderSyncOutcomeJson(disabled, ctx.output.usesJsonEnvelope())));
			}
			ctx.output.writeStdout(SyncView.renderLocalOnlyHuman());
			return 0;
		}

		// 4. Validate `--attempts >= 1` (`cmd/bd/sync.go:722-725`).
		final attempts = invocation.syncReq.attempts;
		if (attempts < 1) {
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage('--attempts must be at least 1 (got ${attempts})')));
		}

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final remote = invocation.syncReq.remote;

		// 5. Default-remote fail-closed git-origin adoption (`cmd/bd/sync.go:757-769`).
		if (remote == "") {
			final policy = DoltRemoteRules.buildAdoptPolicy(invocation.syncReq.yes, invocation.syncReq.noAdopt,
				DoltRemoteRuntime.envValue("BD_NO_REMOTE_ADOPT"), InitRunner.isStdinTerminal(), invocation.output == Json);
			switch tryAdoptGitOriginRemoteForSync(ctx, invocation, location.path, databaseName, policy) {
				case SyncAdoptFailed(err):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('sync failed: adopting git origin as Dolt remote: ${err}'));
				case SyncAdoptConfigured:
					if (invocation.output != Json && !invocation.quiet)
						ctx.output.writeStdout(SyncView.renderAdoptedNoticeHuman());
				case SyncAdoptSkipped:
			}
		}

		final noPush = config.getBool("no-push");
		final emitProgress = invocation.output != Json && !invocation.quiet;

		// 6. Execute the pure federation loop (`cmd/bd/sync.go:776-819`).
		final deps:SyncLoopDeps = {
			pull: () -> switch DoltRemoteStoreAccess.pull(location.path, databaseName, remote, "", false, notice -> ctx.output.writeStderr(notice)) {
				case PullSucceeded:
					SyncPullOk;
				case PullMergeConflicts(conflicts, _):
					SyncPullConflicts([for (c in conflicts) c.table]);
				case PullFailed(err):
					SyncPullError(err);
			},
			conflicts: () -> switch DoltRemoteStoreAccess.listConflicts(location.path, databaseName) {
				case Success(list):
					SyncConflictsOk([for (c in list) c.table]);
				case Failure(err):
					SyncConflictsError(err);
			},
			recompute: () -> switch DoltRemoteStoreAccess.recomputeAllBlocked(location.path, databaseName, false) {
				case RecomputeAllBlockedOk(rowsCorrected):
					SyncRecomputeOk(rowsCorrected);
				case RecomputeAllBlockedDirtyGraph(message):
					SyncRecomputeDirtyGraph(message);
				case RecomputeAllBlockedFailed(message):
					SyncRecomputeError(message);
			},
			push: () -> {
				if (noPush)
					return SyncPushOk;
				return switch DoltRemoteStoreAccess.push(location.path, databaseName, remote, false, false) {
					case Success(_): SyncPushOk;
					case Failure(err): SyncPushError(err);
				};
			},
			dirtyFingerprint: () -> switch DoltRemoteStoreAccess.dirtyGraphFingerprint(location.path, databaseName) {
				case Success(fp): SyncFingerprintOk(fp);
				case Failure(err): SyncFingerprintError(err);
			},
			mergeBlockers: () -> switch DoltRemoteStoreAccess.getMergeBlockers(location.path, databaseName) {
				case Success(blockers): SyncMergeBlockersOk(blockers);
				case Failure(err): SyncMergeBlockersError(err);
			},
			progress: emitProgress ? (step->ctx.output.writeStdout(SyncView.renderProgressLine(step))) : null
		};

		final runResult = SyncLoopRules.runSyncLoop(deps, attempts);
		final out = runResult.outcome;
		if (noPush && out.status == SyncLoopRules.STATUS_OK) {
			out.pushed = false;
			out.pushSkipped = true;
		}

		// 7. Handle hard loop errors, including confirmed solo no-remote exit 0 (`cmd/bd/sync.go:824-846`).
		if (runResult.error != null) {
			final err = runResult.error;
			if (remote == "" && SyncLoopRules.isNoRemoteConfiguredErr(err) && hasNoRemoteConfigured(location.path, databaseName)) {
				if (invocation.output == Json) {
					final noRemote = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_NO_REMOTE);
					return ctx.writeRenderedJsonStdout(Success(SyncView.renderSyncOutcomeJson(noRemote, ctx.output.usesJsonEnvelope())));
				}
				if (!invocation.quiet)
					ctx.output.writeStdout(DoltView.renderNoRemoteGuidance());
				return 0;
			}
			final rc = ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('sync failed: ${err}'));
			if (invocation.output != Json) {
				final guidance = SyncView.renderSyncErrorGuidance(remote, err);
				if (guidance != "")
					ctx.output.writeStderr(guidance);
			}
			return rc;
		}

		// 8. Cross-tick dirty-stuck detector persistence before reporting (`cmd/bd/sync.go:850`).
		final prev = DoltRemoteRuntime.loadSyncState(location.path);
		final nextState = SyncLoopRules.applyDirtyProgressInPlace(out, prev, DoltRemoteRuntime.nowRfc3339Utc());
		DoltRemoteRuntime.saveSyncState(location.path, nextState);

		// 9. Emit JSON or human outcome and map status to exact exit code 0/2/3/4 (`cmd/bd/sync.go:852-869`).
		if (invocation.output == Json) {
			final writeRc = ctx.writeRenderedJsonStdout(Success(SyncView.renderSyncOutcomeJson(out, ctx.output.usesJsonEnvelope())));
			if (writeRc != 0)
				return writeRc;
		} else {
			final rendered = SyncView.renderSyncOutcomeHuman(out, noPush, invocation.quiet);
			if (rendered.stdout != "")
				ctx.output.writeStdout(rendered.stdout);
			if (rendered.stderr != "")
				ctx.output.writeStderr(rendered.stderr);
		}

		return SyncLoopRules.exitCodeForStatus(out.status);
	}

	function tryAdoptGitOriginRemoteForSync(ctx:CommandContext, invocation:Invocation, beadsDir:String, databaseName:String,
			policy:AdoptPolicy):SyncAdoptOutcome {
		final configured = switch hasConfiguredRemote(beadsDir, databaseName) {
			case Failure(err): return SyncAdoptFailed(err);
			case Success(v): v;
		};
		if (configured)
			return SyncAdoptSkipped;

		final workDir = goTrimSpace(invocation.directory);
		final originUrl = DoltRemoteRuntime.gitOriginGetUrl(workDir);
		if (originUrl == null || originUrl == "")
			return SyncAdoptSkipped;

		final remoteUrl = DoltRemoteRules.normalizeRemoteUrl(originUrl);
		switch DoltRemoteRules.decideRemoteAdoption(policy) {
			case AdoptRefuseDisabled:
				return SyncAdoptSkipped;
			case AdoptRefuseNonInteractive:
				return SyncAdoptFailed(DoltView.renderAdoptionRefusedError(remoteUrl, DoltRemoteRules.SYNC_ADOPT_OPT_IN));
			case AdoptAsk:
				ctx.output.writeStderr(DoltView.renderAdoptionPrompt(remoteUrl, DoltRemoteRules.SYNC_ADOPT_OPT_IN));
				if (!DoltRemoteRules.isAffirmativePromptResponse(InitRunner.readInteractiveLine()))
					return SyncAdoptFailed("remote adoption declined; nothing was written and nothing was pushed");
			case AdoptProceed:
				ctx.output.writeStderr('Adopting Dolt remote origin from git origin: ${remoteUrl}\n');
		}

		switch DoltRemoteStoreAccess.addRemote(beadsDir, databaseName, "origin", remoteUrl, false) {
			case Failure(err):
				return SyncAdoptFailed(err);
			case Success(_):
		}
		final yamlErr = DoltRemoteRuntime.setYamlConfigInDir(beadsDir, "sync.remote", remoteUrl);
		if (yamlErr != null)
			return SyncAdoptFailed('failed to persist sync.remote to config.yaml: ${yamlErr}');
		ctx.output.writeStderr("Committing .beads/config.yaml (sync.remote) under your git identity.\n");
		DoltRemoteRuntime.commitBeadsConfig(beadsDir, workDir, "bd: update sync.remote");
		return SyncAdoptConfigured;
	}

	function hasNoRemoteConfigured(beadsDir:String, databaseName:String):Bool {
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

	static function selectedDatabaseName(invocation:Invocation, location:WorkspaceLocation):String {
		return invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
	}
}

private enum SyncAdoptOutcome {
	SyncAdoptConfigured;
	SyncAdoptSkipped;
	SyncAdoptFailed(message:String);
}
