package beadshx.cli.commands;

import beadshx.cli.BodyFileReader;
import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.LifecycleOpsView.ASSIGN_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.DEFER_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.PRIORITY_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.RECLAIM_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.UNDEFER_ROUTE_UNAVAILABLE;
import beadshx.cli.LifecycleOpsView.invalidDeferUntilMessage;
import beadshx.cli.LifecycleOpsView.invalidPriorityMessage;
import beadshx.cli.LifecycleOpsView.renderAssignHuman;
import beadshx.cli.LifecycleOpsView.renderDeferHuman;
import beadshx.cli.LifecycleOpsView.renderDeferPastWarning;
import beadshx.cli.LifecycleOpsView.renderPriorityHuman;
import beadshx.cli.LifecycleOpsView.renderReclaimHuman;
import beadshx.cli.LifecycleOpsView.renderReclaimJson;
import beadshx.cli.LifecycleOpsView.renderUndeferHuman;
import beadshx.cli.LifecycleOpsView.renderUndeferNotDeferredStderr;
import beadshx.cli.LifecycleOpsView.validateDeferReason;
import beadshx.cli.OutputMode;
import beadshx.cli.UpdateView.formatUpdateFeedbackId;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.domain.IssuePriority;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueListItem;
import beadshx.store.IssueQueryPort;
import beadshx.store.ReclaimRules;
import beadshx.store.SqlReclaimWriter;
import beadshx.store.SqlReclaimWriter.ReclaimRequest;
import beadshx.store.SqlUpdateWriter;
import beadshx.store.StoreResult;
import beadshx.store.UpdateRules;
import beadshx.store.UpdateRules.UpdateFieldValue;
import beadshx.store.UpdateRules.UpdateIssuePatch;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.UpdateRules.UpdateNullableText;
import beadshx.timeparsing.TimeParsing;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for the five issue-lifecycle commands (`beadshx-m10-01`):
	- `bd assign <id> <name>` (`cmd/bd/assign.go`)
	- `bd priority <id> <n>` (`cmd/bd/priority.go`)
	- `bd defer [id...]` (`cmd/bd/defer.go`)
	- `bd undefer [id...]` (`cmd/bd/undefer.go`)
	- `bd reclaim` (`cmd/bd/reclaim.go`)

	Why: delivers upstream-exact issue assignment, priority updates, defer/undefer
	scheduling, and stale-lease dead-worker recovery through `EmbeddedWriteAccess.runTx`
	+ `SqlUpdateWriter` + `SqlReclaimWriter` without expanding `EmbeddedWritePort`
	or bloating `Application.hx`.
**/
final class LifecycleOpsCommand implements CommandGroupSpec {
	public final name:String = "lifecycle-ops";

	/** Creates the lifecycle-ops command group handler. */
	public function new() {}

	/**
		Reports whether this command group handles `command`.

		@param command Parsed CLI command.
		@return `true` for `Assign`, `Priority`, `Defer`, `Undefer`, and `Reclaim`.
	**/
	public function handles(command:Command):Bool {
		return switch command {
			case Assign | Priority | Defer | Undefer | Reclaim: true;
			case _: false;
		};
	}

	/**
		Executes `assign`, `priority`, `defer`, `undefer`, or `reclaim` inside the
		standard workspace and query lifecycle.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Exact process exit code.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> switch invocation.command {
			case Assign: runAssign(ctx, invocation, location, query);
			case Priority: runPriority(ctx, invocation, location, query);
			case Defer: runDefer(ctx, invocation, location, query);
			case Undefer: runUndefer(ctx, invocation, location, query);
			case Reclaim: runReclaim(ctx, invocation, location);
			case _: 1;
		});
	}

	/**
		Implements `bd assign <id> <name>` (`cmd/bd/assign.go:31-115`):
		checks read-only mode, resolves the issue, validates template/live-claim
		fences (honoring `claim.pools` and `--force`), updates `assignee` via
		`SqlUpdateWriter.updateIssueInTx`, flushes auto-commit, updates
		`.beads/last-touched`, and renders `*Issue` JSON or human confirmation.
	**/
	function runAssign(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("assign", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(ASSIGN_ROUTE_UNAVAILABLE));

		final req = invocation.assign;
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

		final currentActor = ctx.actor.resolve(invocation.actor);
		final claimPools = switch query.configValue(location.path, location.databaseName, "claim.pools", invocation.global) {
			case Success(raw) if (raw != ""): UpdateRules.parseClaimPools(raw);
			case _: [];
		};
		final reassignErr = UpdateRules.validateIssueReassignable(rawId, current.status, current.assignee, currentActor, req.assignee, claimPools, req.force);
		if (reassignErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(reassignErr));

		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final autoCommitMsg = formatAutoCommitMessage("assign", currentActor, [resolvedId]);
		final patch = patchWithFields(FieldUnset, FieldUnset, FieldSet(req.assignee), FieldUnset, NullableUnset);
		final updateReq = buildUpdateRequest(ctx, location, config, currentActor, resolvedId, patch, req.force, autoCommitMsg);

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

		final feedbackId = formatUpdateFeedbackId(resolvedId, updated.title, config.getInt("output.title-length"));
		ctx.output.writeStdout(renderAssignHuman(feedbackId, req.assignee, ctx.terminalStyles()));
		return 0;
	}

	/**
		Implements `bd priority <id> <n>` (`cmd/bd/priority.go:33-106`):
		checks read-only mode, parses `0-4`/`P0-P4`, resolves the issue, checks
		template updatability, updates `priority` via `SqlUpdateWriter.updateIssueInTx`,
		flushes auto-commit, updates `.beads/last-touched`, and renders `*Issue`
		JSON or human confirmation.
	**/
	function runPriority(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("priority", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(PRIORITY_ROUTE_UNAVAILABLE));

		final req = invocation.priority;
		final priority = switch IssuePriority.parse(req.priorityRaw) {
			case Invalid(_):
				return ctx.runFailure(invocation.output,
					handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage(invalidPriorityMessage(req.priorityRaw, goQuote))));
			case Valid(parsed):
				parsed.toInt();
		};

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
		final autoCommitMsg = formatAutoCommitMessage("priority", currentActor, [resolvedId]);
		final patch = patchWithFields(FieldUnset, FieldSet(priority), FieldUnset, FieldUnset, NullableUnset);
		final updateReq = buildUpdateRequest(ctx, location, config, currentActor, resolvedId, patch, false, autoCommitMsg);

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

		final feedbackId = formatUpdateFeedbackId(resolvedId, updated.title, config.getInt("output.title-length"));
		ctx.output.writeStdout(renderPriorityHuman(feedbackId, priority, ctx.terminalStyles()));
		return 0;
	}

	/**
		Implements `bd defer [id...]` (`cmd/bd/defer.go:42-144`):
		parses `--until` (warning on past date in human mode), validates `--reason`,
		enforces `CheckReadonly("defer")`, resolves all IDs up front (hard error on
		any missing/ambiguous ID), updates each ID via `SqlUpdateWriter.updateIssueInTx`
		(printing per-ID errors to stderr and continuing with exit `0`), prints
		`[]*Issue` JSON only when non-empty, and flushes one post-run auto-commit.
	**/
	function runDefer(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final req = invocation.deferReq;
		var deferUntilSql:Null<String> = null;
		if (req.until != "") {
			switch TimeParsing.parseCreateDateTime(req.until) {
				case CreateDateTimeFailed(_):
					return ctx.runFailure(Human, handleError(UsageInvalidFlagValue, CauseMessage(invalidDeferUntilMessage(req.until, goQuote))));
				case CreateDateTimeParsed(parsed):
					if (parsed.inPast && invocation.output != Json)
						ctx.output.writeStderr(renderDeferPastWarning(parsed.localDisplay, ctx.terminalStyles(), goQuote));
					deferUntilSql = parsed.utcSql;
			}
		}

		final reason = switch validateDeferReason(req.reasonSet, req.reason) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(UsageInvalidFlagValue, CauseMessage(message)));
			case Success(value):
				value;
		};

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("defer", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DEFER_ROUTE_UNAVAILABLE));

		final resolvedIds = new Array<String>();
		for (rawId in req.issueIds) {
			switch ctx.lookupIssueWithRouting(location, rawId, invocation.global, query) {
				case LookupElsewhere:
					return ctx.runRoutedLookupRefusal(invocation);
				case LookupHere(Failure(message)):
					return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(message)));
				case LookupHere(Success(IssueMissing)):
					return ctx.runFailure(Human, handleError(NotFoundIssue, CauseMessage('no issue found matching ${goQuote(rawId)}')));
				case LookupHere(Success(IssueFound(summary))):
					resolvedIds.push(summary.id);
			}
		}

		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final currentActor = ctx.actor.resolve(invocation.actor);
		final deferredIssues = new Array<IssueListItem>();
		final deferField:UpdateNullableText = deferUntilSql != null ? NullableSet(deferUntilSql) : NullableUnset;
		final appendNotesField:UpdateFieldValue<String> = reason != "" ? FieldSet(reason) : FieldUnset;

		for (fullId in resolvedIds) {
			final patch = patchWithFields(FieldSet("deferred"), FieldUnset, FieldUnset, appendNotesField, deferField);
			final updateReq = buildUpdateRequest(ctx, location, config, currentActor, fullId, patch, false, "");
			switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlUpdateWriter.updateIssueInTx(tx, updateReq, false), "") {
				case Failure(message):
					ctx.output.writeStderr('Error deferring ${fullId}: ${message}\n');
					continue;
				case Success(txResult):
					if (invocation.output == Json)
						deferredIssues.push(txResult.issue);
					else
						ctx.output.writeStdout(renderDeferHuman(fullId, ctx.terminalStyles()));
			}
		}

		if (invocation.output == Json && deferredIssues.length > 0) {
			final writeExit = ctx.writeRenderedJsonStdout(ctx.renderBareIssuesJsonArray(deferredIssues));
			if (writeExit != 0)
				return writeExit;
		}

		if (req.issueIds.length > 0) {
			final autoCommitMsg = formatAutoCommitMessage("defer", currentActor, []);
			switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
				case Success(_):
				case Failure(message):
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('dolt auto-commit failed: ${message}')));
			}
		}
		return 0;
	}

	/**
		Implements `bd undefer [id...]` (`cmd/bd/undefer.go:28-101`):
		enforces `CheckReadonly("undefer")`, resolves all IDs up front, skips
		non-deferred issues with a stderr notice (exiting `0`), clears `defer_until`
		and restores `status='open'` via `SqlUpdateWriter.updateIssueInTx`, prints
		`[]*Issue` JSON only when non-empty, and flushes one post-run auto-commit.
	**/
	function runUndefer(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("undefer", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(UNDEFER_ROUTE_UNAVAILABLE));

		final req = invocation.undefer;
		final resolvedIds = new Array<String>();
		for (rawId in req.issueIds) {
			switch ctx.lookupIssueWithRouting(location, rawId, invocation.global, query) {
				case LookupElsewhere:
					return ctx.runRoutedLookupRefusal(invocation);
				case LookupHere(Failure(message)):
					return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage(message)));
				case LookupHere(Success(IssueMissing)):
					return ctx.runFailure(Human, handleError(NotFoundIssue, CauseMessage('no issue found matching ${goQuote(rawId)}')));
				case LookupHere(Success(IssueFound(summary))):
					resolvedIds.push(summary.id);
			}
		}

		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final currentActor = ctx.actor.resolve(invocation.actor);
		final undeferredIssues = new Array<IssueListItem>();

		for (fullId in resolvedIds) {
			final current = switch query.issueDetails(location.path, fullId, {includeDependents: false, includeComments: false, briefDependencies: false},
				invocation.global) {
				case Failure(message):
					ctx.output.writeStderr('Error getting ${fullId}: ${message}\n');
					continue;
				case Success(DetailsMissing):
					ctx.output.writeStderr('Error getting ${fullId}: not found: issue ${fullId}\n');
					continue;
				case Success(DetailsFound(details)):
					details;
			};

			if (current.status != "deferred") {
				ctx.output.writeStderr(renderUndeferNotDeferredStderr(fullId, current.status));
				continue;
			}

			final patch = patchWithFields(FieldSet("open"), FieldUnset, FieldUnset, FieldUnset, NullableClear);
			final updateReq = buildUpdateRequest(ctx, location, config, currentActor, fullId, patch, false, "");
			switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> SqlUpdateWriter.updateIssueInTx(tx, updateReq, false), "") {
				case Failure(message):
					ctx.output.writeStderr('Error undeferring ${fullId}: ${message}\n');
					continue;
				case Success(txResult):
					if (invocation.output == Json)
						undeferredIssues.push(txResult.issue);
					else
						ctx.output.writeStdout(renderUndeferHuman(fullId, ctx.terminalStyles()));
			}
		}

		if (invocation.output == Json && undeferredIssues.length > 0) {
			final writeExit = ctx.writeRenderedJsonStdout(ctx.renderBareIssuesJsonArray(undeferredIssues));
			if (writeExit != 0)
				return writeExit;
		}

		if (req.issueIds.length > 0) {
			final autoCommitMsg = formatAutoCommitMessage("undefer", currentActor, []);
			switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
				case Success(_):
				case Failure(message):
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('dolt auto-commit failed: ${message}')));
			}
		}
		return 0;
	}

	/**
		Implements `bd reclaim` (`cmd/bd/reclaim.go:78-120`):
		validates `--older-than >= 0` and non-empty scope flags, enforces
		`CheckReadonly("reclaim")`, executes `SqlReclaimWriter.reclaimExpiredLeasesInTx`,
		emits foreign-replica stderr warnings (suppressed by `--quiet`), flushes
		auto-commit, and renders JSON or human summary.
	**/
	function runReclaim(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final req = invocation.reclaim;
		if (req.olderThanNegative)
			return ctx.runFailure(invocation.output, handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage("--older-than must not be negative")));

		final filter = switch ReclaimRules.buildReclaimFilter(req.idsSet, req.ids, req.assigneesSet, req.assignees, req.labelsSet, req.labels,
			req.labelsAnySet, req.labelsAny, req.excludeLabelsSet, req.excludeLabels, req.anyReplica) {
			case Failure(message):
				return ctx.runFailure(invocation.output, handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage(message)));
			case Success(value):
				value;
		};

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("reclaim", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(RECLAIM_ROUTE_UNAVAILABLE));

		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final reclaimReq:ReclaimRequest = {
			olderThanCanonical: req.olderThanCanonical,
			filter: filter,
			actor: currentActor,
			localNode: ctx.localNodeId(location),
			journalEnabled: resolveEventsJournalEnabled(config)
		};

		final txResult = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlReclaimWriter.reclaimExpiredLeasesInTx(tx, reclaimReq, commitNow), "") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('reclaim: ${message}'));
			case Success(value):
				value;
		};

		if (!invocation.quiet) {
			for (warning in txResult.warnings)
				ctx.output.writeStderr(warning);
		}

		final ids = [for (r in txResult.reclaimed) r.id];
		final autoCommitMsg = formatAutoCommitMessage("reclaim", currentActor, ids);
		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
		}

		final scoped = !ReclaimRules.isFilterEmpty(filter);
		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderReclaimJson(txResult.reclaimed, scoped)));

		ctx.output.writeStdout(renderReclaimHuman(txResult.reclaimed, scoped, ctx.terminalStyles()));
		return 0;
	}

	static function resolveEventsJournalEnabled(config:LayeredConfig):Bool {
		final fromEnv = ReclaimRules.parseEventsJournalBool(Sys.getEnv("BD_EVENTS_JOURNAL"));
		if (fromEnv != null)
			return fromEnv;
		final fromConfig = ReclaimRules.parseEventsJournalBool(config.getString("events-journal"));
		return fromConfig != null ? fromConfig : false;
	}

	static function patchWithFields(status:UpdateFieldValue<String>, priority:UpdateFieldValue<Int>, assignee:UpdateFieldValue<String>,
			appendNotes:UpdateFieldValue<String>, deferUntil:UpdateNullableText):UpdateIssuePatch {
		return {
			title: FieldUnset,
			description: FieldUnset,
			design: FieldUnset,
			acceptanceCriteria: FieldUnset,
			notes: FieldUnset,
			appendNotes: appendNotes,
			specId: FieldUnset,
			awaitId: FieldUnset,
			status: status,
			priority: priority,
			issueType: FieldUnset,
			assignee: assignee,
			owner: FieldUnset,
			closedBySession: FieldUnset,
			estimatedMinutes: FieldUnset,
			externalRef: NullableUnset,
			dueAt: NullableUnset,
			deferUntil: deferUntil,
			labels: {
				add: [],
				remove: [],
				replace: FieldUnset
			},
			parentId: FieldUnset,
			metadata: {mergeJson: null, setEntries: [], unsetKeys: []},
			persistence: FieldUnset
		};
	}

	static function buildUpdateRequest(ctx:CommandContext, location:WorkspaceLocation, config:LayeredConfig, actor:String, issueId:String,
			patch:UpdateIssuePatch, forceAssigneeTransfer:Bool, provenance:String):UpdateIssueRequest {
		return {
			actor: actor,
			issueId: issueId,
			nodeId: ctx.localNodeId(location),
			patch: patch,
			claim: false,
			forceAssigneeTransfer: forceAssigneeTransfer,
			forceClosePolicy: false,
			expectedAssigneeSet: false,
			expectedAssignee: "",
			expectedStatus: null,
			expectedVersion: null,
			provenance: provenance,
			yamlCustomStatuses: ctx.yamlCustomStatuses(config),
			yamlCustomTypes: ctx.yamlCustomTypes(config)
		};
	}
}
