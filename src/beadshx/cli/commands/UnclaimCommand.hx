package beadshx.cli.commands;

import beadshx.cli.ClaimView.UNCLAIM_ROUTE_UNAVAILABLE;
import beadshx.cli.ClaimView.renderUnclaimHuman;
import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueListItem;
import beadshx.store.IssueQueryPort;
import beadshx.store.SqlClaimWriter;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd unclaim` (`cmd/bd/unclaim.go`), extracted from
	`Application.hx` as the live proof-of-seam for Wave 0 Cut 1 (`beadshx-m10.2`):
	- Dispatched via `DomainCommandRouter` -> `CommandGroupSpec`
	- Executes embedded writes through the generic `EmbeddedWriteAccess.runTx<T>`
	  seam so domain writers never append per-command methods to `EmbeddedWritePort`.
**/
final class UnclaimCommand implements CommandGroupSpec {
	static inline final DOLT_AUTO_COMMIT_SETTING = "dolt.auto-commit";

	public final name:String = "unclaim";

	public function new() {}

	public function handles(command:Command):Bool {
		return command == Unclaim;
	}

	public function run(ctx:CommandContext, invocation:Invocation):Int {
		final args = invocation.unclaim;
		if (args.ifAssigneeSet && args.ifAssignee == "")
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UsageInvalidFlagValue,
					CauseMessage("--if-assignee requires a non-empty assignee; it releases the issue only while that assignee still holds it")));
		return ctx.withIssueQuery(invocation, (query, location) -> runWithQuery(ctx, invocation, location, query));
	}

	function runWithQuery(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("unclaim", true));
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(UNCLAIM_ROUTE_UNAVAILABLE));

		final args = invocation.unclaim;
		final resolvedEntries = new Array<{rawId:String, resolvedId:Null<String>, lookupError:Null<String>}>();
		for (rawId in args.issueIds) {
			switch ctx.lookupIssueWithRouting(location, rawId, invocation.global, query) {
				case LookupElsewhere:
					return ctx.runRoutedLookupRefusal(invocation);
				case LookupHere(Failure(message)):
					resolvedEntries.push({rawId: rawId, resolvedId: null, lookupError: message});
				case LookupHere(Success(IssueMissing)):
					resolvedEntries.push({rawId: rawId, resolvedId: null, lookupError: 'no issue found matching ${goQuote(rawId)}'});
				case LookupHere(Success(IssueFound(found))):
					resolvedEntries.push({rawId: rawId, resolvedId: found.id, lookupError: null});
			}
		}

		final rawAutoCommit = invocation.doltAutoCommit != null ? invocation.doltAutoCommit : config.getString(DOLT_AUTO_COMMIT_SETTING);
		final autoCommitMode = goTrimSpace(rawAutoCommit).toLowerCase();
		final commitNow = autoCommitMode == "" || autoCommitMode == "on";
		final batchCommit = commitNow && resolvedEntries.length > 1;
		final currentActor = ctx.actor.resolve(invocation.actor);
		final expectedAssignee:Null<String> = args.ifAssigneeSet ? args.ifAssignee : null;
		final unclaimedIssues = new Array<IssueListItem>();
		var hasFailure = false;

		for (entry in resolvedEntries) {
			if (entry.resolvedId == null) {
				ctx.output.writeStderr('Error resolving ${entry.rawId}: ${entry.lookupError}\n');
				hasFailure = true;
				continue;
			}
			final resolvedId = entry.resolvedId;
			final outcome = EmbeddedWriteAccess.runTx(location.path, location.databaseName,
				tx -> switch SqlClaimWriter.unclaimIssueInTx(tx, resolvedId, currentActor, args.force, expectedAssignee,
					args.reason, commitNow && !batchCommit) {
					case TxCommit(res, commitMsg):
						TxCommit(res.issue, commitMsg);
					case TxAbort(kind, message):
						TxAbort(kind, message);
				}, "");
			switch outcome {
				case Failure(message):
					ctx.output.writeStderr('Error unclaiming ${resolvedId}: ${message}\n');
					hasFailure = true;
				case Success(unclaimed):
					unclaimedIssues.push(unclaimed);
					if (invocation.output == Human)
						ctx.output.writeStdout(renderUnclaimHuman(unclaimed.id, args.reason, ctx.terminalStyles()));
			}
		}

		if (batchCommit && unclaimedIssues.length > 0) {
			final dirtyTables = args.reason != "" ? ["issues", "events", "comments"] : ["issues", "events"];
			switch EmbeddedWriteAccess.commitPendingTables(location.path, location.databaseName, dirtyTables,
				formatAutoCommitMessage("unclaim", currentActor, []), "") {
				case Success(_):
				case Failure(message):
					ctx.output.writeStderr('Error committing unclaim changes: ${message}\n');
					hasFailure = true;
			}
		}

		if (invocation.output == Json && unclaimedIssues.length > 0) {
			final writeExit = ctx.writeRenderedJsonStdout(ctx.renderBareIssuesJsonArray(unclaimedIssues));
			if (writeExit != 0)
				return writeExit;
		}
		return hasFailure ? 1 : 0;
	}
}
