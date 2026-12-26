package beadshx.cli.commands;

import beadshx.cli.BackupView.extractUsageSection;
import beadshx.cli.BodyFileReader;
import beadshx.cli.Command;
import beadshx.cli.DeleteView.DELETE_ROUTE_UNAVAILABLE;
import beadshx.cli.DeleteView.deleteHelp;
import beadshx.cli.DeleteView.parseIssueIdsFromText;
import beadshx.cli.DeleteView.renderBatchDeleteHuman;
import beadshx.cli.DeleteView.renderBatchDeleteJson;
import beadshx.cli.DeleteView.renderBatchDeletePreviewHuman;
import beadshx.cli.DeleteView.renderDeleteJsonStderrError;
import beadshx.cli.DeleteView.renderDeletePreviewJson;
import beadshx.cli.DeleteView.renderSingleDeleteHuman;
import beadshx.cli.DeleteView.renderSingleDeleteJson;
import beadshx.cli.DeleteView.renderSingleDeletePreviewHuman;
import beadshx.cli.DeleteView.uniqueStrings;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueQueryPort;
import beadshx.store.SqlDeleteWriter;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd delete [issue-id...]` (`cmd/bd/delete.go`,
	`beadshx-m10-02`).

	Why: executes single-ID, multi-ID (`--from-file` or positional), `--cascade`,
	`--dry-run`, and unconfirmed preview paths cleanly over
	`EmbeddedWriteAccess.runTx` + `SqlDeleteWriter.deleteInTx` with exact
	upstream JSON/human outputs and error channels.
**/
final class DeleteCommand implements CommandGroupSpec {
	public final name:String = "delete";

	/** Creates the `delete` command handler. */
	public function new() {}

	/** Reports whether this handler owns `command` (`Delete`). */
	public function handles(command:Command):Bool {
		return command == Delete;
	}

	/** Runs `bd delete` inside the standard workspace and query lifecycle. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> runWithQuery(ctx, invocation, location, query));
	}

	function runWithQuery(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("delete", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DELETE_ROUTE_UNAVAILABLE));

		final req = invocation.deleteReq;
		final issueIds = req.issueIds.copy();
		if (req.fromFile != "") {
			switch BodyFileReader.read(req.fromFile) {
				case Failure(message):
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('reading file: ${stripFileErrorPrefix(message)}')));
				case Success(content):
					for (id in parseIssueIdsFromText(content))
						issueIds.push(id);
			}
		}

		if (issueIds.length == 0) {
			ctx.output.writeStderr(extractUsageSection(deleteHelp(ctx.upstreamGlobalFlags())));
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("no issue IDs provided")));
		}

		final deduped = uniqueStrings(issueIds);
		if (deduped.length > 1 || req.cascade)
			return runBatchDelete(ctx, invocation, location, config, query, deduped);
		return runSingleDelete(ctx, invocation, location, config, query, deduped[0]);
	}

	function runSingleDelete(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, config:LayeredConfig, query:IssueQueryPort,
			rawId:String):Int {
		final resolved = switch ctx.lookupIssueWithRouting(location, rawId, invocation.global, query) {
			case LookupElsewhere:
				return ctx.runRoutedLookupRefusal(invocation);
			case LookupHere(Success(IssueMissing)):
				return ctx.runFailure(Human, handleError(NotFoundIssue, CauseMessage('issue $rawId not found')));
			case LookupHere(Failure(message)):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(message)));
			case LookupHere(Success(IssueFound(found))):
				{id: found.id, title: found.title};
		};

		final req = invocation.deleteReq;
		final isDryRun = req.dryRun || !req.force;
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final currentActor = ctx.actor.resolve(invocation.actor);

		final txOutcome = EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlDeleteWriter.deleteInTx(tx, location.path, [resolved.id], currentActor, false, req.force, isDryRun, commitNow), "");

		if (isDryRun) {
			switch txOutcome {
				case Failure(errMsg):
					if (invocation.output == Json) {
						final writeExit = ctx.writeRenderedJsonStdout(Success(renderDeletePreviewJson([resolved.id], false, req.dryRun, null, errMsg)));
						if (writeExit != 0)
							return writeExit;
						ctx.output.writeStderr(renderDeleteJsonStderrError(errMsg, "", ctx.output.usesJsonEnvelope()));
						return 1;
					}
					if (!invocation.quiet) {
						final titles = [resolved.id => resolved.title];
						ctx.output.writeStdout(renderBatchDeletePreviewHuman([resolved.id], titles, false, req.dryRun, null, errMsg, false,
							ctx.terminalStyles()));
					}
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('previewing deletion: $errMsg')));
				case Success(result):
					if (invocation.output == Json)
						return ctx.writeRenderedJsonStdout(Success(renderDeletePreviewJson([resolved.id], false, req.dryRun, result, null)));
					if (invocation.quiet)
						return 0;
					return switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
						tx -> SqlDeleteWriter.loadSingleDeletePreviewInTx(tx, resolved.id), "") {
						case Failure(errMsg):
							ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(errMsg)));
						case Success(previewData):
							ctx.output.writeStdout(renderSingleDeletePreviewHuman(resolved.id, previewData, req.dryRun, result, ctx.terminalStyles()));
							0;
					};
			}
		}

		return switch txOutcome {
			case Failure(errMsg):
				ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('deleting issue: $errMsg')));
			case Success(result):
				if (invocation.output == Json)
					return ctx.writeRenderedJsonStdout(Success(renderSingleDeleteJson(resolved.id, result)));
				ctx.output.writeStdout(renderSingleDeleteHuman(resolved.id, result, ctx.terminalStyles()));
				0;
		};
	}

	function runBatchDelete(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, config:LayeredConfig, query:IssueQueryPort,
			rawIds:Array<String>):Int {
		final resolvedIds = new Array<String>();
		final titlesById = new Map<String, String>();
		final notFound = new Array<String>();

		for (rawId in rawIds) {
			switch ctx.lookupIssueWithRouting(location, rawId, invocation.global, query) {
				case LookupElsewhere:
					return ctx.runRoutedLookupRefusal(invocation);
				case LookupHere(Success(IssueMissing)):
					notFound.push(rawId);
				case LookupHere(Failure(message)):
					return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('getting issue $rawId: $message')));
				case LookupHere(Success(IssueFound(found))):
					resolvedIds.push(found.id);
					titlesById.set(found.id, found.title);
			}
		}

		if (notFound.length > 0)
			return ctx.runFailure(Human, handleError(NotFoundIssue, CauseMessage('issues not found: ${notFound.join(", ")}')));

		final req = invocation.deleteReq;
		final isDryRun = req.dryRun || !req.force;
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final currentActor = ctx.actor.resolve(invocation.actor);

		final txOutcome = EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlDeleteWriter.deleteInTx(tx, location.path, resolvedIds, currentActor, req.cascade, req.force, isDryRun, commitNow), "");

		if (isDryRun) {
			switch txOutcome {
				case Failure(errMsg):
					if (invocation.output == Json) {
						final writeExit = ctx.writeRenderedJsonStdout(Success(renderDeletePreviewJson(resolvedIds, req.cascade, req.dryRun, null, errMsg)));
						if (writeExit != 0)
							return writeExit;
						ctx.output.writeStderr(renderDeleteJsonStderrError(errMsg, "", ctx.output.usesJsonEnvelope()));
						return 1;
					}
					if (!invocation.quiet)
						ctx.output.writeStdout(renderBatchDeletePreviewHuman(resolvedIds, titlesById, req.cascade, req.dryRun, null, errMsg, false,
							ctx.terminalStyles()));
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage(errMsg)));
				case Success(result):
					if (invocation.output == Json)
						return ctx.writeRenderedJsonStdout(Success(renderDeletePreviewJson(resolvedIds, req.cascade, req.dryRun, result, null)));
					if (!invocation.quiet)
						ctx.output.writeStdout(renderBatchDeletePreviewHuman(resolvedIds, titlesById, req.cascade, req.dryRun, result, null, !req.dryRun,
							ctx.terminalStyles()));
					return 0;
			}
		}

		return switch txOutcome {
			case Failure(errMsg):
				ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage(errMsg)));
			case Success(result):
				if (invocation.output == Json)
					return ctx.writeRenderedJsonStdout(Success(renderBatchDeleteJson(resolvedIds, result)));
				ctx.output.writeStdout(renderBatchDeleteHuman(result, ctx.terminalStyles()));
				0;
		};
	}

	static function stripFileErrorPrefix(message:String):String {
		if (StringTools.startsWith(message, "failed to open file: "))
			return message.substr("failed to open file: ".length);
		if (StringTools.startsWith(message, "failed to read file: "))
			return message.substr("failed to read file: ".length);
		return message;
	}
}
