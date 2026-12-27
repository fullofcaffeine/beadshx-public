package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.RenameView.RENAME_PREFIX_ROUTE_UNAVAILABLE;
import beadshx.cli.RenameView.RENAME_ROUTE_UNAVAILABLE;
import beadshx.cli.RenameView.RenameIdPair;
import beadshx.cli.RenameView.renderMultiplePrefixesHintError;
import beadshx.cli.RenameView.renderMultiplePrefixesStderr;
import beadshx.cli.RenameView.renderRenameHuman;
import beadshx.cli.RenameView.renderRenamePrefixConfigRepairDryRunHuman;
import beadshx.cli.RenameView.renderRenamePrefixConfigRepairHuman;
import beadshx.cli.RenameView.renderRenamePrefixConfigRepairRawJson;
import beadshx.cli.RenameView.renderRenamePrefixDryRunHuman;
import beadshx.cli.RenameView.renderRenamePrefixEmptyHuman;
import beadshx.cli.RenameView.renderRenamePrefixStartHuman;
import beadshx.cli.RenameView.renderRenamePrefixSuccessHuman;
import beadshx.cli.RenameView.renderRenamePrefixSuccessRawJson;
import beadshx.cli.RenameView.renderRepairDoneHuman;
import beadshx.cli.RenameView.renderRepairDoneRawJson;
import beadshx.cli.RenameView.renderRepairDryRunHuman;
import beadshx.cli.RenameView.renderRepairLineHuman;
import beadshx.cli.RenameView.renderRepairStartHuman;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.commandOwnedError;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueDetailsRequest;
import beadshx.store.IssueListItem;
import beadshx.store.IssueListRequests;
import beadshx.store.IssueQueryPort;
import beadshx.store.IssueSearchResult;
import beadshx.store.IssueSearchResult.SearchFollowUps;
import beadshx.store.RenameRules;
import beadshx.store.RenameRules.RenameTextFields;
import beadshx.store.RenameRules.RepairCandidate;
import beadshx.store.SqlImportWriter;
import beadshx.store.SqlRenameWriter;
import beadshx.store.SqlUpdateWriter;
import beadshx.store.StoreResult;
import beadshx.store.UpdateRules.UpdateFieldValue;
import beadshx.store.UpdateRules.UpdateIssuePatch;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.UpdateRules.UpdateNullableText;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd rename <old-id> <new-id>` and
	`bd rename-prefix <new-prefix>` (`cmd/bd/rename.go`, `cmd/bd/rename_prefix.go`,
	BHX-M10-02).

	Why: executes single-issue renames, prefix renames, stale config-only prefix
	repairs (GH#4827 / PR #5135), and multi-prefix consolidation (`--repair`)
	via `EmbeddedWriteAccess.runTx` + `SqlRenameWriter` / `SqlUpdateWriter` /
	`SqlImportWriter` without adding methods to `EmbeddedWritePort`.
**/
final class RenameCommand implements CommandGroupSpec {
	public final name:String = "rename";

	public function new() {}

	public function handles(command:Command):Bool {
		return command == Rename || command == RenamePrefix;
	}

	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> switch invocation.command {
			case Rename: runRename(ctx, invocation, location, query);
			case RenamePrefix: runRenamePrefix(ctx, invocation, location, query);
			case _: 1;
		});
	}

	function runRename(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UnavailableInBuild, CauseMessage("rename is not supported in proxied-server mode")));

		final oldId = invocation.rename.oldId;
		final newId = invocation.rename.newId;
		final validationErr = RenameRules.validateRenameArgs(oldId, newId, goQuote);
		if (validationErr != null)
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage(validationErr)));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(RENAME_ROUTE_UNAVAILABLE));

		final detailsReq:IssueDetailsRequest = {includeDependents: false, includeComments: false, briefDependencies: false};
		final oldIssue = switch query.issueDetails(location.path, oldId, detailsReq, invocation.global) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to get issue $oldId: $message')));
			case Success(DetailsMissing):
				return ctx.runFailure(Human, handleError(NotFoundIssue, CauseMessage('issue $oldId not found')));
			case Success(DetailsFound(details)):
				details;
		};

		switch query.issueDetails(location.path, newId, detailsReq, invocation.global) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to check for existing issue: $message')));
			case Success(DetailsFound(_)):
				return ctx.runFailure(Human, handleError(ConflictIssueState, CauseMessage('issue $newId already exists')));
			case Success(DetailsMissing):
		}

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, handleError(PermissionReadOnly, CauseMessage("failed to rename issue: embeddeddolt: store is read-only")));

		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final journalOn = isEventsJournalEnabled(config);
		final oldFields:RenameTextFields = {
			title: oldIssue.title,
			description: oldIssue.description,
			design: oldIssue.design,
			notes: oldIssue.notes,
			acceptanceCriteria: oldIssue.acceptanceCriteria
		};

		switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlRenameWriter.updateIssueIdInTx(tx, oldId, newId, oldFields, currentActor, journalOn), "") {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to rename issue: $message')));
			case Success(_):
		}

		final refWarning = updateReferencesInAllIssues(ctx, invocation, location, query, config, oldId, newId, currentActor);
		if (refWarning != null)
			ctx.output.writeStdout('Warning: failed to update some references: $refWarning\n');

		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
			formatAutoCommitMessage("rename", currentActor, [])) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(detail)));
		}

		ctx.output.writeStdout(renderRenameHuman(oldId, newId, ctx.terminalStyles()));
		return 0;
	}

	function updateReferencesInAllIssues(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort, config:LayeredConfig,
			oldId:String, newId:String, currentActor:String):Null<String> {
		final allIssues = switch query.issueSearch(location.path, location.databaseName, "", IssueListRequests.everyIssue(), NoFollowUps, invocation.global) {
			case SearchError(message):
				return 'failed to list issues: $message';
			case SearchRowLimit(found, source, cap):
				return 'failed to list issues: too many rows ($found > $cap from $source)';
			case SearchPage(page, _):
				page.items;
		};

		final nodeId = ctx.localNodeId(location);
		final yamlStatuses = ctx.yamlCustomStatuses(config);
		final yamlTypes = ctx.yamlCustomTypes(config);

		for (issue in allIssues) {
			if (issue.id == newId)
				continue;
			final rewritten = RenameRules.rewriteIssueTextReferences({
				title: issue.title,
				description: issue.description,
				design: issue.design,
				notes: issue.notes,
				acceptanceCriteria: issue.acceptanceCriteria
			}, oldId, newId);
			if (!rewritten.changed)
				continue;

			final patch:UpdateIssuePatch = {
				title: rewritten.title != issue.title ? FieldSet(rewritten.title) : FieldUnset,
				description: rewritten.description != issue.description ? FieldSet(rewritten.description) : FieldUnset,
				design: rewritten.design != issue.design ? FieldSet(rewritten.design) : FieldUnset,
				acceptanceCriteria: rewritten.acceptanceCriteria != issue.acceptanceCriteria ? FieldSet(rewritten.acceptanceCriteria) : FieldUnset,
				notes: rewritten.notes != issue.notes ? FieldSet(rewritten.notes) : FieldUnset,
				appendNotes: FieldUnset,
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
				issueId: issue.id,
				nodeId: nodeId,
				patch: patch,
				claim: false,
				forceAssigneeTransfer: false,
				forceClosePolicy: false,
				expectedAssigneeSet: false,
				expectedAssignee: "",
				expectedStatus: null,
				expectedVersion: null,
				provenance: "",
				yamlCustomStatuses: yamlStatuses,
				yamlCustomTypes: yamlTypes
			};

			switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlUpdateWriter.updateIssueInTx(tx, updateReq, false), "") {
				case Failure(message):
					return 'failed to update references in ${issue.id}: $message';
				case Success(_):
			}
		}
		return null;
	}

	function runRenamePrefix(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UnavailableInBuild, CauseMessage("rename-prefix is not supported in proxied-server mode")));

		final req = invocation.renamePrefix;
		final config = LayeredConfig.forWorkspace(location.path);
		if (!req.dryRun && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("rename-prefix", true));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(RENAME_PREFIX_ROUTE_UNAVAILABLE));

		final newPrefix = switch RenameRules.validateAndNormalizePrefix(req.newPrefix) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage(message)));
			case Success(normalized):
				normalized;
		};

		final oldPrefix = switch query.configValue(location.path, location.databaseName, "issue_prefix", invocation.global) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to get current prefix: $message')));
			case Success(""):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage("failed to get current prefix: <nil>")));
			case Success(value):
				value;
		};

		final issues = switch query.issueSearch(location.path, location.databaseName, "", IssueListRequests.everyIssue(), NoFollowUps, invocation.global) {
			case SearchError(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to list issues: $message')));
			case SearchRowLimit(found, source, cap):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to list issues: too many rows ($found > $cap from $source)')));
			case SearchPage(page, _):
				page.items;
		};

		final prefixes = RenameRules.detectPrefixes([for (issue in issues) issue.id]);
		final sortedCounts = RenameRules.sortedPrefixCounts(prefixes);
		final styles = ctx.terminalStyles();
		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final journalOn = isEventsJournalEnabled(config);

		if (sortedCounts.length > 1) {
			ctx.output.writeStderr(renderMultiplePrefixesStderr(sortedCounts, styles));
			if (!req.repair) {
				final useEnvelope = environmentValue("BD_JSON_ENVELOPE") == "1";
				final hintPayloads = renderMultiplePrefixesHintError(newPrefix, useEnvelope);
				return ctx.runFailure(invocation.output,
					commandOwnedError(ConflictIssueState, CauseMessage("cannot rename with multiple prefixes. Use --repair to consolidate."),
						hintPayloads.human, hintPayloads.json));
			}
			return runRepairPrefixes(ctx, invocation, location, newPrefix, issues, sortedCounts.length, currentActor, commitNow, journalOn, req.dryRun);
		}

		if (sortedCounts.length == 1 && oldPrefix == newPrefix)
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage('new prefix is the same as current prefix: $oldPrefix')));

		if (issues.length == 0) {
			ctx.output.writeStdout(renderRenamePrefixEmptyHuman(newPrefix));
			if (!req.dryRun) {
				switch setIssuePrefixConfig(location, newPrefix, commitNow, currentActor) {
					case Failure(message):
						return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to update prefix: $message')));
					case Success(_):
				}
			}
			return 0;
		}

		final detected = sortedCounts.length == 1 ? sortedCounts[0].prefix : oldPrefix;

		if (detected == newPrefix) {
			if (req.dryRun) {
				ctx.output.writeStdout(renderRenamePrefixConfigRepairDryRunHuman(oldPrefix, newPrefix, issues.length));
				return 0;
			}
			switch setIssuePrefixConfig(location, newPrefix, commitNow, currentActor) {
				case Failure(message):
					return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to update prefix: $message')));
				case Success(_):
			}
			ctx.output.writeStdout(renderRenamePrefixConfigRepairHuman(oldPrefix, newPrefix, issues.length, styles));
			if (invocation.output == Json)
				ctx.output.writeStdout(renderRenamePrefixConfigRepairRawJson(oldPrefix, newPrefix));
			return 0;
		}

		if (req.dryRun) {
			final pairs:Array<RenameIdPair> = [
				for (issue in issues)
					{
						oldId: issue.id,
						newId: RenameRules.rewriteIssueId(detected, newPrefix, issue.id)
					}
			];
			ctx.output.writeStdout(renderRenamePrefixDryRunHuman(detected, newPrefix, pairs, styles));
			return 0;
		}

		ctx.output.writeStdout(renderRenamePrefixStartHuman(detected, newPrefix));

		final renameErr = renamePrefixInDb(location, detected, newPrefix, issues, currentActor, journalOn);
		if (renameErr != null)
			return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to rename prefix: $renameErr')));

		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
			formatAutoCommitMessage("rename-prefix", currentActor, [])) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(detail)));
		}

		ctx.output.writeStdout(renderRenamePrefixSuccessHuman(detected, newPrefix, styles));
		if (invocation.output == Json)
			ctx.output.writeStdout(renderRenamePrefixSuccessRawJson(detected, newPrefix, issues.length));
		return 0;
	}

	function runRepairPrefixes(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, targetPrefix:String, issues:Array<IssueListItem>,
			prefixesFound:Int, currentActor:String, commitNow:Bool, journalOn:Bool, dryRun:Bool):Int {
		final candidates:Array<RepairCandidate> = [
			for (issue in issues)
				{
					id: issue.id,
					title: issue.title,
					description: issue.description,
					design: issue.design,
					acceptanceCriteria: issue.acceptanceCriteria,
					notes: issue.notes,
					createdAt: issue.createdAt
				}
		];
		final plan = switch RenameRules.planRepairRenames(targetPrefix, candidates, currentActor) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to repair prefixes: $message')));
			case Success(built):
				built;
		};

		final styles = ctx.terminalStyles();
		if (dryRun) {
			final plannedPairs:Array<RenameIdPair> = [for (r in plan.renames) {oldId: r.oldId, newId: r.newId}];
			ctx.output.writeStdout(renderRepairDryRunHuman(plan.targetPrefix, plan.correctIssues.length, plannedPairs, styles));
			return 0;
		}

		ctx.output.writeStdout(renderRepairStartHuman(plan.targetPrefix, plan.correctIssues.length, plan.renames.length, styles));

		final repairedLines = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> {
			final lines = new Array<String>();
			for (entry in plan.renames) {
				final src = entry.candidate;
				final updatedFields:RenameTextFields = {
					title: RenameRules.rewriteRepairIdReferences(src.title, plan.renameMap),
					description: RenameRules.rewriteRepairIdReferences(src.description, plan.renameMap),
					design: src.design != "" ? RenameRules.rewriteRepairIdReferences(src.design, plan.renameMap) : "",
					acceptanceCriteria: src.acceptanceCriteria != "" ? RenameRules.rewriteRepairIdReferences(src.acceptanceCriteria, plan.renameMap) : "",
					notes: src.notes != "" ? RenameRules.rewriteRepairIdReferences(src.notes, plan.renameMap) : ""
				};
				switch SqlRenameWriter.updateIssueIdInTx(tx, entry.oldId, entry.newId, updatedFields, currentActor, journalOn) {
					case TxAbort(kind, message):
						return TxAbort(kind, 'failed to repair prefixes: failed to update issue ${entry.oldId} -> ${entry.newId}: $message');
					case TxCommit(_, _):
						lines.push(renderRepairLineHuman(entry.oldId, entry.newId, styles));
				}
			}
			switch SqlImportWriter.setConfigInTx(tx, "issue_prefix", plan.targetPrefix) {
				case TxAbort(kind, message):
					return TxAbort(kind, 'failed to repair prefixes: failed to update config: $message');
				case TxCommit(_, _):
					return TxCommit(lines, "");
			}
		}, "") {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(message)));
			case Success(lines):
				lines;
		};
		for (line in repairedLines)
			ctx.output.writeStdout(line);

		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
			formatAutoCommitMessage("rename-prefix", currentActor, [])) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(detail)));
		}

		ctx.output.writeStdout(renderRepairDoneHuman(prefixesFound, plan.targetPrefix, plan.renames.length, plan.correctIssues.length, styles));
		if (invocation.output == Json)
			ctx.output.writeStdout(renderRepairDoneRawJson(plan.targetPrefix, prefixesFound, plan.renames.length, plan.correctIssues.length));
		return 0;
	}

	function renamePrefixInDb(location:WorkspaceLocation, oldPrefix:String, newPrefix:String, issues:Array<IssueListItem>, currentActor:String,
			journalOn:Bool):Null<String> {
		final oldP = RenameRules.trimFinalHyphens(oldPrefix);
		final newP = RenameRules.trimFinalHyphens(newPrefix);

		return switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> {
			for (issue in issues) {
				final oldId = issue.id;
				final newId = RenameRules.rewriteIssueId(oldP, newP, oldId);
				if (newId == oldId)
					continue;

				final fields:RenameTextFields = {
					title: RenameRules.rewritePrefixNumericReferences(issue.title, oldP, newP),
					description: RenameRules.rewritePrefixNumericReferences(issue.description, oldP, newP),
					design: issue.design != "" ? RenameRules.rewritePrefixNumericReferences(issue.design, oldP, newP) : "",
					acceptanceCriteria: issue.acceptanceCriteria != "" ? RenameRules.rewritePrefixNumericReferences(issue.acceptanceCriteria, oldP, newP) : "",
					notes: issue.notes != "" ? RenameRules.rewritePrefixNumericReferences(issue.notes, oldP, newP) : ""
				};

				switch SqlRenameWriter.updateIssueIdInTx(tx, oldId, newId, fields, currentActor, journalOn) {
					case TxAbort(kind, message):
						return TxAbort(kind, 'failed to update issue $oldId: $message');
					case TxCommit(_, _):
				}
			}

			switch SqlImportWriter.setConfigInTx(tx, "issue_prefix", newP) {
				case TxAbort(kind, message):
					return TxAbort(kind, 'failed to update config: $message');
				case TxCommit(_, _):
					return TxCommit(true, "");
			}
		}, "") {
			case Failure(message):
				message;
			case Success(_):
				null;
		};
	}

	function setIssuePrefixConfig(location:WorkspaceLocation, newPrefix:String, commitNow:Bool, currentActor:String):StoreResult<Bool> {
		switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlImportWriter.setConfigInTx(tx, "issue_prefix", newPrefix), "") {
			case Failure(message):
				return Failure(message);
			case Success(_):
		}
		return EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
			formatAutoCommitMessage("rename-prefix", currentActor, []));
	}

	static function isEventsJournalEnabled(config:LayeredConfig):Bool {
		final envVal = Sys.getEnv("BD_EVENTS_JOURNAL");
		final cfgVal = config.inConfig("events-journal") ? config.getString("events-journal") : null;
		return RenameRules.eventsJournalEnabled(envVal, cfgVal);
	}
}
