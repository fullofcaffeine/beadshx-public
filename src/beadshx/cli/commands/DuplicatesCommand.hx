package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.DuplicatesView.DUPLICATES_AUTO_MERGE_ROUTE_UNAVAILABLE;
import beadshx.cli.DuplicatesView.FIND_DUPLICATES_AI_KEY_REQUIRED;
import beadshx.cli.DuplicatesView.FIND_DUPLICATES_AI_UNAVAILABLE;
import beadshx.cli.DuplicatesView.MergeResultView;
import beadshx.cli.DuplicatesView.renderDuplicatesHuman;
import beadshx.cli.DuplicatesView.renderDuplicatesJson;
import beadshx.cli.DuplicatesView.renderFindDuplicatesHuman;
import beadshx.cli.DuplicatesView.renderFindDuplicatesJson;
import beadshx.cli.DuplicatesView.renderFindDuplicatesNotEnoughHuman;
import beadshx.cli.DuplicatesView.renderFindDuplicatesNotEnoughJson;
import beadshx.cli.DuplicatesView.renderNoDuplicatesHuman;
import beadshx.cli.DuplicatesView.renderNoDuplicatesJson;
import beadshx.cli.EventsView.goJsonFloat64;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.diagnostic.UpstreamDiagnostics.rowCapExceeded;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.DuplicatesRules;
import beadshx.store.DuplicatesRules.DuplicateCandidate;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueListItem;
import beadshx.store.IssueListRequest;
import beadshx.store.IssueListRequests;
import beadshx.store.IssueQueryPort;
import beadshx.store.IssueSearchResult;
import beadshx.store.IssueSearchResult.SearchFollowUps;
import beadshx.store.OptionalInt;
import beadshx.store.SqlDependencyWriter;
import beadshx.store.SqlEpicReader;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd duplicates` and `bd find-duplicates` (alias
	`find-dups`) (`cmd/bd/duplicates.go`, `cmd/bd/find_duplicates.go`, BHX-M10-02).

	Why: executes exact duplicate grouping, structural-weight winner selection,
	`--auto-merge` composition (parent-child reparenting + close + related edge
	+ auto-commit), and mechanical Jaccard+cosine duplicate search cleanly over
	`IssueQueryPort` and `EmbeddedWriteAccess.runTx` without modifying
	`EmbeddedWritePort`.
**/
final class DuplicatesCommand implements CommandGroupSpec {
	public final name:String = "duplicates";

	public function new() {}

	public function handles(command:Command):Bool {
		return command == Duplicates || command == FindDuplicates;
	}

	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> switch invocation.command {
			case Duplicates: runDuplicates(ctx, invocation, location, query);
			case FindDuplicates: runFindDuplicates(ctx, invocation, location, query);
			case _: 1;
		});
	}

	function runDuplicates(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final req = invocation.duplicates;
		final config = LayeredConfig.forWorkspace(location.path);

		if (location.proxiedServer && req.autoMerge && !req.dryRun)
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UnavailableInBuild, CauseMessage("duplicates --auto-merge is not supported in proxied-server mode")));

		if (req.autoMerge && !req.dryRun && ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("duplicates --auto-merge", true));

		if (ctx.opensServerStore(location) && req.autoMerge && !req.dryRun)
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DUPLICATES_AUTO_MERGE_ROUTE_UNAVAILABLE));

		final allItems = switch query.issueSearch(location.path, location.databaseName, "", IssueListRequests.everyIssue(), SearchLabelsAndCounts,
			invocation.global) {
			case SearchError(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('fetching issues: $message')));
			case SearchRowLimit(found, source, cap):
				return ctx.runFailure(Human, rowCapExceeded(found, source, cap));
			case SearchPage(page, _):
				page.items;
		};

		final allCandidates = [for (item in allItems) toCandidate(item)];
		final openCandidates = DuplicatesRules.openIssuesOf(allCandidates);
		final duplicateGroups = DuplicatesRules.findDuplicateGroups(openCandidates);
		if (duplicateGroups.length == 0) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(renderNoDuplicatesJson()));
			ctx.output.writeStdout(renderNoDuplicatesHuman());
			return 0;
		}

		final refCounts = DuplicatesRules.countTextReferences(allCandidates);
		var mergeResults:Null<Array<MergeResultView>> = null;
		if (req.autoMerge && !req.dryRun) {
			final currentActor = ctx.actor.resolve(invocation.actor);
			final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
			mergeResults = executeDuplicateMerges(location, query, invocation.global, duplicateGroups, refCounts, currentActor);
			switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
				formatAutoCommitMessage("duplicates", currentActor, [])) {
				case Success(_):
				case Failure(message):
					final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
			}
		}

		if (invocation.output == Json) {
			final rendered = renderDuplicatesJson(duplicateGroups, refCounts, req.autoMerge, req.dryRun, mergeResults);
			return ctx.writeRenderedJsonStdout(Success(rendered));
		}

		ctx.output.writeStdout(renderDuplicatesHuman(duplicateGroups, refCounts, req.autoMerge, req.dryRun, ctx.terminalStyles()));
		return 0;
	}

	function executeDuplicateMerges(location:WorkspaceLocation, query:IssueQueryPort, global:Bool, groups:Array<Array<DuplicateCandidate>>,
			refCounts:Map<String, Int>, currentActor:String):Array<MergeResultView> {
		final results = new Array<MergeResultView>();
		for (group in groups) {
			final target = DuplicatesRules.chooseMergeTarget(group, refCounts);
			if (target == null)
				continue;
			final sources = DuplicatesRules.mergeSourcesOf(group, target.id);
			results.push(performMerge(location, query, global, target.id, sources, currentActor));
		}
		return results;
	}

	function performMerge(location:WorkspaceLocation, query:IssueQueryPort, global:Bool, targetId:String, sourceIds:Array<String>,
			currentActor:String):MergeResultView {
		final closedIds = new Array<String>();
		final linkedIds = new Array<String>();
		final reparentedIds = new Array<String>();
		final errors = new Array<String>();

		for (sourceId in sourceIds) {
			// 1. Re-parent parent-child children of sourceId to targetId before closing.
			switch query.issueDependents(location.path, sourceId, global) {
				case Failure(_):
				case Success(dependents):
					for (dep in dependents) {
						if (dep.dependencyType != "parent-child")
							continue;
						final childId = dep.id;
						switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
							tx -> SqlDependencyWriter.removeDependencyInTx(tx, childId, sourceId, currentActor, false, null, false), "") {
							case Failure(message):
								errors.push('failed to remove parent link $childId→$sourceId: $message');
								continue;
							case Success(_):
						}
						switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlDependencyWriter.addDependenciesInTx(tx, [
							{
								issueId: childId,
								dependsOnId: targetId,
								depType: "parent-child"
							}
						], currentActor, false, false, null, false), "") {
							case Failure(message):
								errors.push('failed to reparent $childId to $targetId: $message');
								continue;
							case Success(_):
						}
						reparentedIds.push(childId);
					}
			}

			// 2. Close sourceId with reason "Duplicate of <targetId>" (unchecked store.CloseIssue, no local_metadata coordination).
			final reason = 'Duplicate of $targetId';
			final closeFailed = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
				tx -> SqlEpicReader.closeIssueUncheckedInTx(tx, location.path, sourceId, reason, currentActor, ""), "") {
				case Failure(message):
					errors.push('failed to close $sourceId: $message');
					true;
				case Success(_):
					false;
			};
			if (closeFailed)
				continue;
			closedIds.push(sourceId);

			// 3. Link sourceId -> targetId with type "related".
			switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlDependencyWriter.addDependenciesInTx(tx, [
				{
					issueId: sourceId,
					dependsOnId: targetId,
					depType: "related"
				}
			], currentActor, false, false, null, false), "") {
				case Failure(message):
					errors.push('failed to link $sourceId to $targetId: $message');
					continue;
				case Success(_):
			}
			linkedIds.push(sourceId);
		}

		return {
			target: targetId,
			sources: sourceIds,
			closed: closedIds,
			linked: linkedIds,
			reparented: reparentedIds,
			errors: errors
		};
	}

	function runFindDuplicates(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final req = invocation.findDuplicates;
		if (req.method != "mechanical" && req.method != "ai")
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage('invalid method ${goQuote(req.method)} (use: mechanical, ai)')));

		final config = LayeredConfig.forWorkspace(location.path);
		if (req.method == "ai") {
			final hasKey = environmentValue("ANTHROPIC_API_KEY") != ""
				|| environmentValue("MINIMAX_API_KEY") != ""
				|| config.getString("ai.api_key") != "";
			if (!hasKey)
				return ctx.runFailure(invocation.output, handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage(FIND_DUPLICATES_AI_KEY_REQUIRED)));
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(FIND_DUPLICATES_AI_UNAVAILABLE));
		}

		final maxRowsInt = switch req.maxRows {
			case IntAbsent: 0;
			case IntPresent(value): value;
		};
		if (maxRowsInt < 0)
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage('--max-rows must be non-negative; got $maxRowsInt')));
		if (req.maxRowsWarning != "")
			ctx.output.writeStderr(req.maxRowsWarning);
		if (location.proxiedServer && maxRowsInt > 0)
			return ctx.runFailure(invocation.output,
				handleErrorRespectJson(UsageFlagConflict, CauseMessage("--max-rows / BEADS_MAX_ROWS is not supported in proxied-server mode")));

		final baseReq = IssueListRequests.everyIssue();
		final statusFilter = (req.status != "" && req.status != "all") ? req.status : "";
		final searchReq:IssueListRequest = {
			status: statusFilter,
			issueType: baseReq.issueType,
			assignee: baseReq.assignee,
			titleSearch: baseReq.titleSearch,
			specPrefix: baseReq.specPrefix,
			idFilter: baseReq.idFilter,
			labels: baseReq.labels,
			labelsAny: baseReq.labelsAny,
			excludeLabels: baseReq.excludeLabels,
			labelPattern: baseReq.labelPattern,
			labelRegex: baseReq.labelRegex,
			titleContains: baseReq.titleContains,
			descriptionContains: baseReq.descriptionContains,
			notesContains: baseReq.notesContains,
			externalContains: baseReq.externalContains,
			externalRef: baseReq.externalRef,
			timeFilters: baseReq.timeFilters,
			priority: baseReq.priority,
			priorityMin: baseReq.priorityMin,
			priorityMax: baseReq.priorityMax,
			all: baseReq.all,
			ready: baseReq.ready,
			noAssignee: baseReq.noAssignee,
			noLabels: baseReq.noLabels,
			emptyDescription: baseReq.emptyDescription,
			skipLabels: true,
			brief: baseReq.brief,
			pinned: baseReq.pinned,
			noPinned: baseReq.noPinned,
			includeTemplates: baseReq.includeTemplates,
			includeGates: baseReq.includeGates,
			includeInfra: baseReq.includeInfra,
			excludeTypes: baseReq.excludeTypes,
			parentId: baseReq.parentId,
			noParent: baseReq.noParent,
			moleculeType: baseReq.moleculeType,
			wispType: baseReq.wispType,
			deferred: baseReq.deferred,
			overdue: baseReq.overdue,
			metadataFields: baseReq.metadataFields,
			hasMetadataKey: baseReq.hasMetadataKey,
			format: baseReq.format,
			sortBy: baseReq.sortBy,
			reverse: baseReq.reverse,
			limit: baseReq.limit,
			offset: baseReq.offset,
			maxRows: req.maxRows,
			maxRowsSource: req.maxRowsSource,
			skipCounts: true,
			blockingAnnotations: false,
			readyQuery: baseReq.readyQuery
		};

		final items = switch query.issueSearch(location.path, location.databaseName, "", searchReq, NoFollowUps, invocation.global) {
			case SearchRowLimit(found, source, cap):
				return ctx.runFailure(Human, rowCapExceeded(found, source, cap));
			case SearchError(message):
				if (statusFilter != ""
					&& StringTools.startsWith(message,
						"invalid status ")) []; else return ctx.runFailure(invocation.output,
					handleErrorRespectJson(StorageReadFailed, CauseMessage('fetching issues: $message')));
			case SearchPage(page, _):
				page.items;
		};

		final candidates = DuplicatesRules.filterClosedIfNoStatus([for (item in items) toCandidate(item)], req.status);
		if (candidates.length < 2) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(renderFindDuplicatesNotEnoughJson()));
			ctx.output.writeStdout(renderFindDuplicatesNotEnoughHuman());
			return 0;
		}

		final pairs = DuplicatesRules.findMechanicalDuplicates(candidates, req.threshold, req.limit);
		if (invocation.output == Json) {
			final rendered = renderFindDuplicatesJson(pairs, req.method, req.threshold, goJsonFloat64, ctx.output.usesJsonEnvelope());
			return ctx.writeRenderedJsonStdout(Success(rendered));
		}

		ctx.output.writeStdout(renderFindDuplicatesHuman(pairs, req.threshold, ctx.terminalStyles()));
		return 0;
	}

	static function toCandidate(item:IssueListItem):DuplicateCandidate {
		final parsedPriority = Std.parseInt(item.priority.wireValue());
		return {
			id: item.id,
			title: item.title,
			description: item.description,
			design: item.design,
			acceptanceCriteria: item.acceptanceCriteria,
			notes: item.notes,
			status: item.status,
			priority: parsedPriority != null ? parsedPriority : 0,
			dependencyCount: item.dependencyCount,
			dependentCount: item.dependentCount
		};
	}
}
