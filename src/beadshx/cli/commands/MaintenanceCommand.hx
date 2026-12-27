package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.MaintenanceView;
import beadshx.cli.MaintenanceView.ADMIN_CLEANUP_ROUTE_UNAVAILABLE;
import beadshx.cli.MaintenanceView.ADMIN_COMPACT_DOLT_PROXIED_UNAVAILABLE;
import beadshx.cli.MaintenanceView.ADMIN_COMPACT_SEMANTIC_UNAVAILABLE;
import beadshx.cli.MaintenanceView.COMPACT_ROUTE_UNAVAILABLE;
import beadshx.cli.MaintenanceView.GC_ROUTE_UNAVAILABLE;
import beadshx.cli.MaintenanceView.PRUNE_ROUTE_UNAVAILABLE;
import beadshx.cli.MaintenanceView.PURGE_ROUTE_UNAVAILABLE;
import beadshx.cli.MaintenanceView.SweepScope;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.MaintenanceRules;
import beadshx.store.MaintenanceRules.DurationParseOutcome;
import beadshx.store.MaintenanceRules.GcDoltInfo;
import beadshx.store.MaintenanceRules.GcPhaseSummary;
import beadshx.store.MaintenanceRuntime;
import beadshx.store.MaintenanceStoreAccess;
import beadshx.store.MaintenanceStorePort.MaintenanceSweepRequest;
import beadshx.store.SqlDeleteWriter;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;
import haxe.Int64;

/**
	Per-domain handler for deterministic maintenance and GC commands:
	`bd purge`, `bd prune`, `bd compact`, `bd gc`, `bd admin`,
	`bd admin cleanup`, and `bd admin compact --dolt` (`beadshx-m12-06` Slice 1).

	Why: isolates all maintenance CLI control flow, upstream error-stream
	separation (`HandleErrorWithHint` -> stderr JSON vs
	`HandleErrorWithHintRespectJSON` -> stdout JSON), read-only enforcement,
	and embedded-mode/proxied-server refusals in one cohesive command group.
**/
final class MaintenanceCommand implements CommandGroupSpec {
	static inline final PRUNE_MISSING_FILTER_HINT = "Protects against accidental bulk deletion. Use `--pattern '*'` to\n"
		+ "  include all closed beads in this scope, or `--older-than 1d`\n"
		+ "  / `--pattern '<glob>'` to narrow the deletion.";

	public final name:String = "maintenance";

	/** Creates the maintenance and GC command group handler. */
	public function new() {}

	/**
		Reports whether this group owns execution of `command`.

		@param command Parsed CLI command variant.
		@return `true` for `Purge`, `Prune`, `Compact`, `Gc`, `Admin`, `AdminCleanup`, and `AdminCompact`.
	**/
	public function handles(command:Command):Bool {
		return switch command {
			case Purge | Prune | Compact | Gc | Admin | AdminCleanup | AdminCompact: true;
			case _: false;
		};
	}

	/**
		Dispatches the selected maintenance command through its workspace lifecycle.

		Bare `bd admin` prints group help and exits `0` without opening a store;
		all other commands resolve the workspace through `ctx.withIssueQuery`.

		@param ctx Confined runtime services provided by `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit status (`0` on success, `1` on error or refusal).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case Admin:
				ctx.output.writeStdout(MaintenanceView.adminHelp(ctx.upstreamGlobalFlags()));
				0;
			case Purge:
				ctx.withIssueQuery(invocation, (_, location) -> runSweep(ctx, invocation, location, false));
			case Prune:
				ctx.withIssueQuery(invocation, (_, location) -> runSweep(ctx, invocation, location, true));
			case Compact:
				ctx.withIssueQuery(invocation, (_, location) -> runCompact(ctx, invocation, location));
			case Gc:
				ctx.withIssueQuery(invocation, (_, location) -> runGc(ctx, invocation, location));
			case AdminCleanup:
				ctx.withIssueQuery(invocation, (_, location) -> runAdminCleanup(ctx, invocation, location));
			case AdminCompact:
				ctx.withIssueQuery(invocation, (_, location) -> runAdminCompact(ctx, invocation, location));
			case _:
				1;
		};
	}

	/** Executes `bd purge` (`isPrune == false`) or `bd prune` (`isPrune == true`). */
	function runSweep(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, isPrune:Bool):Int {
		final scope:SweepScope = isPrune ? MaintenanceView.PRUNE_SCOPE : MaintenanceView.PURGE_SCOPE;
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(isPrune ? PRUNE_ROUTE_UNAVAILABLE : PURGE_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);

		// Upstream calls CheckReadonly(scope.cmdName) unconditionally before flags — even under --dry-run.
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal(scope.cmdName, true));

		final req = invocation.maintenance;
		if (isPrune && req.olderThanText == "" && req.pattern == "") {
			return ctx.runFailure(invocation.output,
				MaintenanceView.handleErrorWithHintDiagnostic(UsageInvalidArguments, 'bd ${scope.cmdName} requires --older-than or --pattern',
					PRUNE_MISSING_FILTER_HINT, ctx.output.usesJsonEnvelope()));
		}

		var hasCutoff = false;
		var cutoffRfc3339 = "";
		var cutoffMs = Int64.ofInt(0);
		if (req.olderThanText != "") {
			switch MaintenanceRules.parseHumanDuration(req.olderThanText) {
				case DurationError(message):
					return ctx.runFailure(invocation.output,
						ctx.untypedErrorRespectJson('invalid --older-than value ${MaintenanceRules.quoteGoString(req.olderThanText)}: ${message}'));
				case DurationDays(days):
					final cutoff = MaintenanceRuntime.utcCutoffMinusDays(days);
					hasCutoff = true;
					cutoffRfc3339 = cutoff.rfc3339;
					cutoffMs = cutoff.unixMs;
			}
		}

		final databaseName = invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
		final sweepRequest:MaintenanceSweepRequest = {
			actor: ctx.actor.resolve(invocation.actor),
			tier: scope.tier,
			idPattern: req.pattern,
			protectReferenced: isPrune && !req.ignoreReferences,
			dryRun: req.dryRun || !req.force,
			hasCutoff: hasCutoff,
			cutoffRfc3339: cutoffRfc3339,
			cutoffMs: cutoffMs,
			yamlCustomStatuses: ctx.yamlCustomStatuses(config),
			commitNow: ctx.shouldAutoCommitEmbedded(invocation, config),
			eventsJournalEnabled: SqlDeleteWriter.isEventsJournalEnabled(location.path)
		};

		final result = switch MaintenanceStoreAccess.sweep(location.path, databaseName, sweepRequest) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('${scope.cmdName} failed: ${message}'));
			case Success(value):
				value;
		};

		final defenseWarn = MaintenanceView.formatSweepDefenseWarning(result.skips);
		if (defenseWarn != "")
			ctx.output.writeStderr(defenseWarn);

		final styles = ctx.terminalStyles();
		if (result.swept == 0) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderSweepEmptyJson(scope, result)));
			ctx.output.writeStdout(MaintenanceView.renderSweepEmptyHuman(scope, req.olderThanText, req.pattern, result, styles));
			return 0;
		}
		if (req.dryRun) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderSweepDryRunJson(scope, result)));
			ctx.output.writeStdout(MaintenanceView.renderSweepDryRunHuman(scope, result, styles));
			return 0;
		}
		if (!req.force) {
			// Upstream emitSweepConfirm always prints the preview summary to stdout even under --json,
			// followed by HandleErrorWithHint (which emits JSON on stderr under --json).
			ctx.output.writeStdout(MaintenanceView.renderSweepConfirmStdout(scope, result, styles));
			final hint = MaintenanceView.sweepConfirmHint(scope, req.olderThanText, req.pattern);
			return ctx.runFailure(invocation.output,
				MaintenanceView.handleErrorWithHintDiagnostic(UsageInvalidArguments, 'would ${scope.cmdName} ${result.swept} bead(s)', hint,
					ctx.output.usesJsonEnvelope()));
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderSweepResultJson(scope, result)));
		ctx.output.writeStdout(MaintenanceView.renderSweepResultHuman(scope, result, styles));
		return 0;
	}

	/** Executes `bd compact` (Dolt commit-history compaction + remote-ref prune + `DOLT_GC`). */
	function runCompact(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(COMPACT_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);
		final req = invocation.maintenance;

		if (!req.dryRun && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("compact", true));

		final start = MaintenanceRuntime.startTimer();
		if (req.days < 0)
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("--days must be non-negative")));

		final databaseName = invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
		final entries = switch MaintenanceStoreAccess.doltLog(location.path, databaseName, 0) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to read commit log: ${message}')));
			case Success(rows):
				rows;
		};

		if (entries.length <= 1) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderCompactNothingTotalJson(entries.length)));
			ctx.output.writeStdout('Only ${entries.length} commit(s). Nothing to compact.\n');
			return 0;
		}

		final cutoff = MaintenanceRuntime.localCutoffMinusDays(req.days);
		final plan = MaintenanceRules.planCompact(entries, cutoff.unixMs);

		if (req.dryRun) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderCompactDryRunJson(plan, req.days, cutoff.dateText)));
			ctx.output.writeStdout(MaintenanceView.renderCompactDryRunHuman(plan, req.days, cutoff.dateText));
			return 0;
		}

		if (plan.oldCommits <= 1) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderCompactNothingOldJson(plan.totalCommits, plan.oldCommits)));
			ctx.output.writeStdout('Only ${plan.oldCommits} old commit(s). Nothing to compact.\n');
			return 0;
		}

		if (plan.boundaryHash == "")
			return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage("could not find boundary commit for compaction")));

		if (!req.force) {
			return ctx.runFailure(invocation.output,
				MaintenanceView.handleErrorWithHintDiagnostic(UsageInvalidArguments,
					'would squash ${plan.oldCommits} old commits into 1, preserving ${plan.recentCommits} recent commits',
					"Use --force to confirm or --dry-run to preview.", ctx.output.usesJsonEnvelope()));
		}

		if (invocation.output == Human)
			ctx.output.writeStdout('Compacting: ${plan.oldCommits} old commits → 1, preserving ${plan.recentHashes.length} recent\n');

		switch MaintenanceStoreAccess.compactHistory(location.path, databaseName, plan.initialHash, plan.boundaryHash, plan.oldCommits, plan.recentHashes) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('compact failed: ${message}')));
			case Success(_):
		}

		final sizeBefore = readActiveSizeOrNegOne(location.path, databaseName);
		var pruned = new Array<String>();
		var tags = new Array<String>();
		switch MaintenanceStoreAccess.pruneRemoteRefsAndListTags(location.path, databaseName) {
			case Failure(message):
				ctx.output.writeStderr('Warning: pruning remote-tracking refs before GC: ${message} (GC may reclaim little)\n');
			case Success(outcome):
				pruned = outcome.pruned;
				tags = outcome.tags;
				if (outcome.pruneError != null)
					ctx.output.writeStderr('Warning: pruning remote-tracking refs before GC: ${outcome.pruneError} (GC may reclaim little)\n');
				if (outcome.tagsError != null)
					ctx.output.writeStderr('Warning: listing tags before GC: ${outcome.tagsError}\n');
		}
		if (invocation.output == Human) {
			final report = MaintenanceView.renderPruneRemoteRefsHuman(pruned, tags);
			if (report != "")
				ctx.output.writeStdout(report);
		}

		switch MaintenanceStoreAccess.doltGc(location.path, databaseName) {
			case Failure(message):
				ctx.output.writeStderr('Warning: dolt gc after compact failed: ${message}\n');
			case Success(_):
		}
		final sizeAfter = readActiveSizeOrNegOne(location.path, databaseName);
		final resultCommits = plan.recentHashes.length + 1;

		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderCompactResultJson(plan.totalCommits, resultCommits, plan.oldCommits,
				plan.recentHashes.length, pruned, tags, MaintenanceRuntime.elapsedMs(start), sizeBefore, sizeAfter)));
		}
		ctx.output.writeStdout(MaintenanceView.renderCompactResultHuman(plan.totalCommits, resultCommits, plan.oldCommits, plan.recentHashes.length,
			sizeBefore, sizeAfter, MaintenanceRuntime.elapsedRoundedMsString(start)));
		return 0;
	}

	/** Executes `bd gc` (3-phase maintenance: Decay, Compact info, Dolt GC). */
	function runGc(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(GC_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final config = LayeredConfig.forWorkspace(location.path);
		final req = invocation.maintenance;

		if (!req.dryRun && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("gc", true));

		final start = MaintenanceRuntime.startTimer();
		if (req.olderThanDays < 0)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("--older-than must be non-negative"));

		final databaseName = invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
		final human = invocation.output == Human;
		final phases = new Array<GcPhaseSummary>();
		var didWrite = false;

		// Phase 1/3: Decay (delete old closed issues)
		if (req.skipDecay) {
			phases.push({name: "Decay", skipped: true, detail: ""});
		} else {
			if (human)
				ctx.output.writeStdout("Phase 1/3: Decay (delete old closed issues)\n");

			final cutoff = MaintenanceRuntime.utcCutoffMinusDays(req.olderThanDays);
			final rawCandidates = switch MaintenanceStoreAccess.listClosedCandidates(location.path, databaseName, cutoff.rfc3339) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('searching closed issues: ${message}'));
				case Success(rows):
					rows;
			};

			final filtered = MaintenanceRules.filterSweepCandidates(rawCandidates, "", cutoff.unixMs);
			final defenseWarn = MaintenanceView.formatSweepDefenseWarning(filtered.skips);
			if (defenseWarn != "")
				ctx.output.writeStderr(defenseWarn);

			final closedIssues = filtered.kept;
			if (closedIssues.length == 0) {
				if (human)
					ctx.output.writeStdout('  No closed issues older than ${req.olderThanDays} days\n');
				phases.push({name: "Decay", skipped: false, detail: "0 issues deleted"});
			} else if (req.dryRun) {
				if (human)
					ctx.output.writeStdout('  Would delete ${closedIssues.length} closed issue(s)\n');
				phases.push({name: "Decay", skipped: false, detail: '${closedIssues.length} issues (dry-run)'});
			} else if (!req.force) {
				// Upstream uses HandleErrorWithHintRespectJSON here (JSON on stdout under --json).
				return ctx.runFailure(invocation.output,
					MaintenanceView.handleErrorWithHintRespectJsonDiagnostic(UsageInvalidArguments,
						'would delete ${closedIssues.length} closed issue(s) older than ${req.olderThanDays} days',
						"Use --force to confirm or --dry-run to preview."));
			} else {
				final ids = [for (c in closedIssues) c.id];
				final deleteOutcome = switch MaintenanceStoreAccess.deleteIssuesForGc(location.path, databaseName, ids,
					SqlDeleteWriter.isEventsJournalEnabled(location.path)) {
					case Failure(message):
						return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
					case Success(res):
						res;
				};
				for (warning in deleteOutcome.warnings)
					ctx.output.writeStderr('Warning: ${warning}\n');
				if (deleteOutcome.deleted > 0)
					didWrite = true;
				if (human)
					ctx.output.writeStdout('  Deleted ${deleteOutcome.deleted} issue(s)\n');
				phases.push({name: "Decay", skipped: false, detail: '${deleteOutcome.deleted} issues deleted'});
			}
			if (human)
				ctx.output.writeStdout("\n");
		}

		// Phase 2/3: Compact (Dolt commit history info)
		if (human)
			ctx.output.writeStdout("Phase 2/3: Compact (Dolt commit history info)\n");

		var commitCount = 0;
		switch MaintenanceStoreAccess.doltLog(location.path, databaseName, 0) {
			case Failure(message):
				ctx.output.writeStderr('Warning: could not read Dolt commit log: ${message}\n');
			case Success(entries):
				commitCount = entries.length;
		}

		if (commitCount <= 1) {
			if (human)
				ctx.output.writeStdout('  Only ${commitCount} commit(s), nothing to compact\n\n');
			phases.push({name: "Compact", skipped: false, detail: "nothing to compact"});
		} else if (req.dryRun) {
			if (human)
				ctx.output.writeStdout('  ${commitCount} commits in history (use bd flatten to squash)\n\n');
			phases.push({name: "Compact", skipped: false, detail: '${commitCount} commits (dry-run)'});
		} else {
			if (human) {
				ctx.output.writeStdout('  ${commitCount} commits in history\n');
				ctx.output.writeStdout("  Tip: use 'bd flatten' to squash all history to one commit\n\n");
			}
			phases.push({name: "Compact", skipped: false, detail: '${commitCount} commits'});
		}

		// Phase 3/3: Dolt GC (reclaim disk space)
		var doltGcInfo:Null<GcDoltInfo> = null;
		if (req.skipDolt) {
			phases.push({name: "Dolt GC", skipped: true, detail: ""});
		} else {
			if (human)
				ctx.output.writeStdout("Phase 3/3: Dolt GC (reclaim disk space)\n");

			if (req.dryRun) {
				if (human)
					ctx.output.writeStdout("  Would run DOLT_GC()\n");
				phases.push({name: "Dolt GC", skipped: false, detail: "dry-run"});
			} else {
				final sizeBefore = readActiveSizeOrNegOne(location.path, databaseName);
				var remoteRefsCount = 0;
				var tagsCount = 0;
				switch MaintenanceStoreAccess.listRemoteRefsAndTags(location.path, databaseName) {
					case Success(info):
						remoteRefsCount = info.remoteRefs.length;
						tagsCount = info.tags.length;
					case Failure(_):
				}

				switch MaintenanceStoreAccess.doltGc(location.path, databaseName) {
					case Failure(message):
						ctx.output.writeStderr('Warning: dolt gc failed: ${message}\n');
						phases.push({name: "Dolt GC", skipped: false, detail: "failed"});
					case Success(_):
						final sizeAfter = readActiveSizeOrNegOne(location.path, databaseName);
						final sizeLine = MaintenanceRules.gcSizeLine(sizeBefore, sizeAfter);
						final detail = sizeLine != "" ? 'complete: ${sizeLine}' : "complete";
						if (human) {
							ctx.output.writeStdout('  Done (${detail})\n');
							if (remoteRefsCount + tagsCount > 0) {
								ctx.output.writeStdout('  Note: ${remoteRefsCount} remote-tracking ref(s) and ${tagsCount} tag(s) anchor history;\n');
								ctx.output.writeStdout("  after a history squash, use bd flatten / bd compact so they are pruned first.\n");
							}
						}
						phases.push({name: "Dolt GC", skipped: false, detail: detail});
						doltGcInfo = {
							remoteRefs: remoteRefsCount,
							tags: tagsCount,
							sizeBeforeBytes: sizeBefore,
							sizeAfterBytes: sizeAfter
						};
				}
			}
			if (human)
				ctx.output.writeStdout("\n");
		}

		final exitCode = if (invocation.output == Json) {
			ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderGcJson(req.dryRun, MaintenanceRuntime.elapsedMs(start), phases, doltGcInfo)));
		} else {
			ctx.output.writeStdout(MaintenanceView.renderGcSummaryHuman(req.dryRun, MaintenanceRuntime.elapsedRoundedMsString(start), phases));
			0;
		};

		// Mirrors PersistentPostRunE auto-commit after Decay writes.
		if (exitCode == 0 && didWrite && ctx.shouldAutoCommitEmbedded(invocation, config)) {
			final actor = ctx.actor.resolve(invocation.actor);
			switch MaintenanceStoreAccess.commitPending(location.path, databaseName, 'bd: gc (auto-commit) by ${actor}') {
				case Failure(message):
					ctx.output.writeStderr('Warning: auto-commit failed: ${message}\n');
				case Success(_):
			}
		}
		return exitCode;
	}

	/** Executes `bd admin cleanup` preserving upstream proxied and embedded refusals. */
	function runAdminCleanup(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("admin cleanup is not supported in proxied-server mode"));

		ctx.checkStoreSchema();
		if (!ctx.opensServerStore(location))
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("'bd admin cleanup' is not yet supported in embedded mode")));

		return ctx.runFailure(invocation.output, ctx.unavailableInBuild(ADMIN_CLEANUP_ROUTE_UNAVAILABLE));
	}

	/**
		Executes `bd admin compact` (`--dolt` locally, upstream refusals, and
		explicit Slice 2 fail-closed guards).

		Rejects combining `--dolt` with semantic/stats modes (`--stats`,
		`--analyze`, `--apply`, `--auto`) and enforces both embedded-mode and
		strict `--readonly` refusals before any non-dry-run Dolt GC runs.

		@param ctx Confined runtime services provided by `Application`.
		@param invocation Parsed CLI invocation.
		@param location Resolved workspace location.
		@return Process exit status (`0` on success, `1` on error or refusal).
	**/
	function runAdminCompact(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final req = invocation.maintenance;
		if (req.dolt && (req.stats || req.analyze || req.apply || req.auto)) {
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("cannot combine --dolt with --stats, --analyze, --apply, or --auto")));
		}
		if (location.proxiedServer) {
			if (req.dolt)
				return ctx.runFailure(invocation.output, ctx.unavailableInBuild(ADMIN_COMPACT_DOLT_PROXIED_UNAVAILABLE));
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("only 'compact --dolt' is supported in proxied-server mode"));
		}

		ctx.checkStoreSchema();
		final isMutating = req.dolt ? !req.dryRun : (!req.stats && !req.analyze && !req.dryRun);
		if (isMutating && !ctx.opensServerStore(location))
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("'bd admin compact' is not yet supported in embedded mode")));

		final config = LayeredConfig.forWorkspace(location.path);
		if (isMutating && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("compact", true));

		if (req.stats)
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(ADMIN_COMPACT_SEMANTIC_UNAVAILABLE));

		if (req.dolt) {
			if (!req.dryRun && ctx.strictReadonly(invocation, config))
				return ctx.runFailure(Human, ctx.readOnlyRefusal("compact", true));
			return runAdminCompactDolt(ctx, invocation, location.path, req.dryRun);
		}

		var activeModes = 0;
		if (req.analyze)
			activeModes++;
		if (req.apply)
			activeModes++;
		if (req.auto)
			activeModes++;

		if (activeModes == 0)
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("must specify one mode: --analyze, --apply, or --auto")));
		if (activeModes > 1)
			return ctx.runFailure(Human,
				handleError(UsageInvalidArguments, CauseMessage("cannot use multiple modes together (--analyze, --apply, --auto are mutually exclusive)")));
		if (req.tier != 1)
			return ctx.runFailure(Human,
				handleError(UsageInvalidArguments, CauseMessage('Tier ${req.tier} compaction is not yet implemented; only --tier 1 is available')));

		if (req.apply) {
			if (req.id == "")
				return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("--apply requires --id")));
			if (req.summary == "")
				return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("--apply requires --summary")));
		}
		if (req.auto) {
			if (req.id != "" && req.all)
				return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("cannot use --id and --all together")));
			if (req.force && req.id == "")
				return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("--force requires --id")));
			if (req.id == "" && !req.all && !req.dryRun)
				return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("must specify --all, --id, or --dry-run")));
		}

		return ctx.runFailure(invocation.output, ctx.unavailableInBuild(ADMIN_COMPACT_SEMANTIC_UNAVAILABLE));
	}

	/** Executes `bd admin compact --dolt` (`runCompactDolt`, `cmd/bd/compact.go:745-872`). */
	function runAdminCompactDolt(ctx:CommandContext, invocation:Invocation, beadsDir:String, dryRun:Bool):Int {
		final start = MaintenanceRuntime.startTimer();
		final doltPath = MaintenanceRuntime.joinPath(beadsDir, "dolt");
		if (!MaintenanceRuntime.pathExists(doltPath)) {
			if (dryRun) {
				if (invocation.output == Json)
					return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderAdminCompactDoltMissingDryRunJson(doltPath)));
				ctx.output.writeStdout(MaintenanceView.renderAdminCompactDoltMissingDryRunHuman(doltPath));
				return 0;
			}
			return ctx.runFailure(invocation.output,
				MaintenanceView.handleErrorWithHintDiagnostic(UsageInvalidArguments, 'Dolt directory not found at ${doltPath}',
					"--dolt flag is only for repositories using the Dolt backend", ctx.output.usesJsonEnvelope()));
		}

		var sizeBefore = Int64.ofInt(0);
		switch MaintenanceRuntime.measureDirectorySize(doltPath) {
			case Success(bytes):
				sizeBefore = bytes;
			case Failure(message):
				ctx.output.writeStderr('Warning: could not calculate directory size: ${message}\n');
		}

		if (dryRun) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderAdminCompactDoltDryRunJson(doltPath, sizeBefore)));
			ctx.output.writeStdout(MaintenanceView.renderAdminCompactDoltDryRunHuman(doltPath, sizeBefore));
			return 0;
		}

		if (!MaintenanceRuntime.hasDoltInPath()) {
			return ctx.runFailure(invocation.output,
				MaintenanceView.handleErrorWithHintDiagnostic(UsageInvalidArguments, "dolt command not found in PATH",
					"install Dolt from https://github.com/dolthub/dolt", ctx.output.usesJsonEnvelope()));
		}

		if (invocation.output == Human)
			ctx.output.writeStdout("Running Dolt garbage collection...\n");

		var outcome = MaintenanceRuntime.runExternalDoltGc(doltPath, true);
		if (!outcome.succeeded && MaintenanceRules.isUnknownArchiveLevelFlagError(outcome.output)) {
			if (invocation.output == Human) {
				ctx.output.writeStderr("Notice: external dolt does not support --archive-level; falling back to plain 'dolt gc' (new table files may still use zstd archives)\n");
			}
			outcome = MaintenanceRuntime.runExternalDoltGc(doltPath, false);
		}
		if (!outcome.succeeded) {
			ctx.output.writeStderr('Error: dolt gc failed: ${outcome.errorText}\n');
			if (outcome.output != "")
				ctx.output.writeStderr('Output: ${outcome.output}\n');
			return 1;
		}

		var sizeAfter = Int64.ofInt(0);
		switch MaintenanceRuntime.measureDirectorySize(doltPath) {
			case Success(bytes):
				sizeAfter = bytes;
			case Failure(message):
				ctx.output.writeStderr('Warning: could not calculate directory size after GC: ${message}\n');
		}

		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(MaintenanceView.renderAdminCompactDoltResultJson(doltPath, sizeBefore, sizeAfter,
				MaintenanceRuntime.elapsedMs(start))));
		}
		ctx.output.writeStdout(MaintenanceView.renderAdminCompactDoltResultHuman(sizeBefore, sizeAfter, MaintenanceRuntime.elapsedRawString(start)));
		return 0;
	}

	/** Measures the active embedded database size or returns `-1` when unavailable (`storeSizeBytes`). */
	static function readActiveSizeOrNegOne(beadsDir:String, databaseName:String):Int64 {
		return switch MaintenanceStoreAccess.activeDatabaseSize(beadsDir, databaseName) {
			case Success(bytes): bytes;
			case Failure(_): Int64.ofInt(-1);
		};
	}
}
