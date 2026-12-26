package beadshx.cli.commands;

import beadshx.cli.CloseReopenView.collectCloseReasonValidationErrors;
import beadshx.cli.Command;
import beadshx.cli.HierarchyOpsView.EPIC_CLOSE_ELIGIBLE_ROUTE_UNAVAILABLE;
import beadshx.cli.HierarchyOpsView.EPIC_STATUS_ROUTE_UNAVAILABLE;
import beadshx.cli.HierarchyOpsView.PROMOTE_ROUTE_UNAVAILABLE;
import beadshx.cli.HierarchyOpsView.epicGroupHelp;
import beadshx.cli.HierarchyOpsView.filterEligibleEpics;
import beadshx.cli.HierarchyOpsView.promotionComment;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleDryRunHuman;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleNoneHuman;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleResultHuman;
import beadshx.cli.HierarchyOpsView.renderEpicCloseEligibleResultJson;
import beadshx.cli.HierarchyOpsView.renderEpicStatusHuman;
import beadshx.cli.HierarchyOpsView.renderEpicStatusJson;
import beadshx.cli.HierarchyOpsView.renderPromoteHuman;
import beadshx.cli.HierarchyOpsView.resolveCloseEligibleReason;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueQueryPort;
import beadshx.store.SqlCommentWriter;
import beadshx.store.SqlEpicReader;
import beadshx.store.SqlPromoteWriter;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd promote`, `bd epic`, `bd epic status`, and
	`bd epic close-eligible` (`cmd/bd/promote.go`, `cmd/bd/epic.go`,
	`beadshx-m10-02`).

	Why:
	- `bd promote` promotes an active ephemeral wisp aggregate to permanent
	  Dolt-versioned tables, appends the Level-0 promotion audit comment, and
	  flushes auto-commit cleanly through `EmbeddedWriteAccess.runTx`.
	- `bd epic` renders group help with zero store opens.
	- `bd epic status` and `bd epic close-eligible` compute parent-child child
	  completion across `issues` and `wisps` and close eligible epics using
	  actor `"system"`.
**/
final class HierarchyOpsCommand implements CommandGroupSpec {
	public final name:String = "hierarchy-ops";

	/** Creates the hierarchy operations handler (`promote`, `epic`). */
	public function new() {}

	/** Reports whether this handler owns `command` (`Promote`, `Epic`, `EpicStatus`, `EpicCloseEligible`). */
	public function handles(command:Command):Bool {
		return switch command {
			case Promote | Epic | EpicStatus | EpicCloseEligible: true;
			case _: false;
		};
	}

	/** Runs `promote` or `epic` commands. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		if (invocation.command == Epic) {
			ctx.output.writeStdout(epicGroupHelp(ctx.upstreamGlobalFlags()));
			return 0;
		}
		return ctx.withIssueQuery(invocation, (query, location) -> switch invocation.command {
			case Promote: runPromote(ctx, invocation, location, query);
			case EpicStatus: runEpicStatus(ctx, invocation, location);
			case EpicCloseEligible: runEpicCloseEligible(ctx, invocation, location);
			case _: 1;
		});
	}

	function runPromote(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("promote", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(PROMOTE_ROUTE_UNAVAILABLE));

		final req = invocation.promoteReq;
		final fullId = switch ctx.lookupIssueWithRouting(location, req.wispId, invocation.global, query) {
			case LookupElsewhere:
				return ctx.runRoutedLookupRefusal(invocation);
			case LookupHere(Failure(message)):
				return ctx.runFailure(invocation.output, ctx.resolutionFailure('resolving ${req.wispId}', message));
			case LookupHere(Success(IssueMissing)):
				return ctx.runFailure(invocation.output, ctx.issueNotFound('resolving ${req.wispId}', req.wispId));
			case LookupHere(Success(IssueFound(found))):
				found.id;
		};

		final details = switch query.issueDetails(location.path, fullId, {includeDependents: false, includeComments: false, briefDependencies: false},
			invocation.global) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('getting issue $fullId: $message'));
			case Success(DetailsMissing):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('issue $fullId not found'));
			case Success(DetailsFound(found)):
				found;
		};

		if (!details.longFields.ephemeral)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('$fullId is not a wisp (already persistent)'));

		final promoted = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlPromoteWriter.promoteFromEphemeralInTx(tx, location.path, fullId), "") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('promoting $fullId: $message'));
			case Success(item):
				item;
		};

		final currentActor = ctx.actor.resolve(invocation.actor);
		final commentText = promotionComment(req.reason);
		switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlCommentWriter.addCommentInTx(tx, fullId, currentActor, commentText, false), "") {
			case Success(_):
			case Failure(message):
				ctx.output.writeStderr('Warning: failed to add promotion comment to $fullId: $message\n');
		}

		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
			formatAutoCommitMessage("promote", currentActor, [])) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(ctx.renderSingleIssueJson(promoted));

		ctx.output.writeStdout(renderPromoteHuman(fullId, ctx.terminalStyles()));
		return 0;
	}

	function runEpicStatus(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(EPIC_STATUS_ROUTE_UNAVAILABLE));

		final epics = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlEpicReader.getEpicsEligibleForClosureInTx(tx), "") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('getting epic status: $message'));
			case Success(list):
				list;
		};

		final eligibleOnly = invocation.epicReq.eligibleOnly;
		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(renderEpicStatusJson(epics, eligibleOnly));

		ctx.output.writeStdout(renderEpicStatusHuman(epics, eligibleOnly, ctx.terminalStyles()));
		return 0;
	}

	function runEpicCloseEligible(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		final req = invocation.epicReq;
		final reason = resolveCloseEligibleReason(req.reason);

		final validationMode = config.getString("validation.on-close");
		final reasonErrors = collectCloseReasonValidationErrors(validationMode, [reason]);
		if (validationMode == "error" && reasonErrors.length > 0)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(reasonErrors[0]));
		if (validationMode == "warn") {
			for (err in reasonErrors)
				ctx.output.writeStderr('⚠ $err\n');
		}

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(EPIC_CLOSE_ELIGIBLE_ROUTE_UNAVAILABLE));

		if (!req.dryRun && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("epic close-eligible", true));

		final epics = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlEpicReader.getEpicsEligibleForClosureInTx(tx), "") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('getting eligible epics: $message'));
			case Success(list):
				list;
		};

		final eligible = filterEligibleEpics(epics);
		if (eligible.length == 0) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(renderEpicCloseEligibleResultJson([], reason)));
			ctx.output.writeStdout(renderEpicCloseEligibleNoneHuman());
			return 0;
		}

		if (req.dryRun) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(renderEpicStatusJson(eligible, false));
			ctx.output.writeStdout(renderEpicCloseEligibleDryRunHuman(eligible, reason, goQuote));
			return 0;
		}

		final closedIds = new Array<String>();
		for (item in eligible) {
			switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
				tx -> SqlEpicReader.closeIssueUncheckedInTx(tx, location.path, item.epic.id, reason, "system", ""), "") {
				case Failure(message):
					ctx.output.writeStderr('Error closing ${item.epic.id}: $message\n');
				case Success(_):
					closedIds.push(item.epic.id);
			}
		}

		if (closedIds.length > 0) {
			final currentActor = ctx.actor.resolve(invocation.actor);
			final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
			switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
				formatAutoCommitMessage("close-eligible", currentActor, [])) {
				case Success(_):
				case Failure(message):
					final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
			}
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderEpicCloseEligibleResultJson(closedIds, reason)));

		ctx.output.writeStdout(renderEpicCloseEligibleResultHuman(closedIds, reason, goQuote));
		return 0;
	}
}
