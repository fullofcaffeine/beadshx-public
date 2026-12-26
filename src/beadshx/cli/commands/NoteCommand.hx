package beadshx.cli.commands;

import beadshx.cli.BodyFileReader;
import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.NoteView.NOTE_ROUTE_UNAVAILABLE;
import beadshx.cli.NoteView.renderNoteHuman;
import beadshx.cli.NoteView.resolveNoteText;
import beadshx.cli.OutputMode;
import beadshx.cli.UpdateView.formatUpdateFeedbackId;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueQueryPort;
import beadshx.store.SqlUpdateWriter;
import beadshx.store.UpdateRules;
import beadshx.store.UpdateRules.UpdateFieldValue;
import beadshx.store.UpdateRules.UpdateIssuePatch;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.UpdateRules.UpdateNullableText;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd note <id> [text...]` (`cmd/bd/note.go`, BHX-M10-03).

	Why: provides the shorthand note-append command required by daily workflows
	and external task-port integrations without touching `Application.hx` command
	bodies or adding new methods to `EmbeddedWritePort`.

	How:
	- Parse-time denylist (`list`/`add`/`show`/`edit`/`rm`/`remove`/`delete`/`update`)
	  and `--stdin`/`--file` mutual exclusion run in `Parser.hx` before store open.
	- Runtime appends notes transactionally via `EmbeddedWriteAccess.runTx` +
	  `SqlUpdateWriter.updateIssueInTx` (`OpAppendNotes` read-merge-write inside tx)
	  and flushes auto-commit via `EmbeddedWriteAccess.finishAutoCommitPending`.
**/
final class NoteCommand implements CommandGroupSpec {
	public final name:String = "note";

	public function new() {}

	public function handles(command:Command):Bool {
		return command == Note;
	}

	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> runWithQuery(ctx, invocation, location, query));
	}

	function runWithQuery(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("note", true));

		final req = invocation.note;
		final noteText = switch resolveNoteText(req.textArgs, req.stdinFlag, req.filePath, BodyFileReader.read, goQuote) {
			case Failure(message):
				return ctx.runFailure(invocation.output, handleErrorRespectJson(UsageInvalidArguments, CauseMessage(message)));
			case Success(text):
				text;
		};

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(NOTE_ROUTE_UNAVAILABLE));

		final rawId = req.issueId;
		final resolvedId = switch ctx.lookupIssueWithRouting(location, rawId, invocation.global, query) {
			case LookupElsewhere:
				return ctx.runRoutedLookupRefusal(invocation);
			case LookupHere(Failure(message)):
				return ctx.runFailure(invocation.output, ctx.resolutionFailure('resolving ${rawId}', message));
			case LookupHere(Success(IssueMissing)):
				return ctx.runFailure(invocation.output, ctx.issueNotFound('resolving ${rawId}', rawId));
			case LookupHere(Success(IssueFound(summary))):
				summary.id;
		};

		final current = switch query.issueDetails(location.path, resolvedId, {includeDependents: false, includeComments: false, briefDependencies: false},
			invocation.global) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('resolving ${rawId}: ${message}'));
			case Success(DetailsMissing):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('issue ${rawId} not found'));
			case Success(DetailsFound(details)):
				details;
		};

		final templateErr = UpdateRules.validateIssueUpdatable(rawId, current.longFields.template);
		if (templateErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(templateErr));

		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final currentActor = ctx.actor.resolve(invocation.actor);
		final autoCommitMsg = formatAutoCommitMessage("note", currentActor, [resolvedId]);

		final patch:UpdateIssuePatch = {
			title: FieldUnset,
			description: FieldUnset,
			design: FieldUnset,
			acceptanceCriteria: FieldUnset,
			notes: FieldUnset,
			appendNotes: FieldSet(noteText),
			specId: FieldUnset,
			awaitId: FieldUnset,
			status: FieldUnset,
			priority: FieldUnset,
			issueType: FieldUnset,
			assignee: FieldUnset,
			owner: FieldUnset,
			closedBySession: FieldUnset,
			estimatedMinutes: FieldUnset,
			externalRef: NullableUnset,
			dueAt: NullableUnset,
			deferUntil: NullableUnset,
			labels: {
				add: [],
				remove: [],
				replace: FieldUnset
			},
			parentId: FieldUnset,
			metadata: {mergeJson: null, setEntries: [], unsetKeys: []},
			persistence: FieldUnset
		};

		final updateReq:UpdateIssueRequest = {
			actor: currentActor,
			issueId: resolvedId,
			nodeId: ctx.localNodeId(location),
			patch: patch,
			claim: false,
			forceAssigneeTransfer: false,
			forceClosePolicy: false,
			expectedAssigneeSet: false,
			expectedAssignee: "",
			expectedStatus: null,
			expectedVersion: null,
			provenance: autoCommitMsg,
			yamlCustomStatuses: ctx.yamlCustomStatuses(config),
			yamlCustomTypes: ctx.yamlCustomTypes(config)
		};

		final updated = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlUpdateWriter.updateIssueInTx(tx, updateReq, commitNow), "") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('updating ${rawId}: ${message}'));
			case Success(txResult):
				txResult.issue;
		};

		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
		}

		BodyFileReader.writeLastTouched(location.path, resolvedId);

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(ctx.renderSingleIssueJson(updated));

		ctx.output.writeStdout(renderNoteHuman(formatUpdateFeedbackId(resolvedId, updated.title, config.getInt("output.title-length")), ctx.terminalStyles()));
		return 0;
	}
}
