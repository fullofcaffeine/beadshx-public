package beadshx.cli.commands;

import beadshx.cli.BackupView.extractUsageSection;
import beadshx.cli.BodyFileReader;
import beadshx.cli.Command;
import beadshx.cli.DepsView.isDisallowedHierarchicalDependency;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.RelationOpsView.DUPLICATE_ROUTE_UNAVAILABLE;
import beadshx.cli.RelationOpsView.LINK_ROUTE_UNAVAILABLE;
import beadshx.cli.RelationOpsView.SUPERSEDE_ROUTE_UNAVAILABLE;
import beadshx.cli.RelationOpsView.duplicateHelp;
import beadshx.cli.RelationOpsView.renderCycleWarningsStderr;
import beadshx.cli.RelationOpsView.renderDuplicateHuman;
import beadshx.cli.RelationOpsView.renderDuplicateJson;
import beadshx.cli.RelationOpsView.renderLinkHuman;
import beadshx.cli.RelationOpsView.renderLinkJson;
import beadshx.cli.RelationOpsView.renderSupersedeHuman;
import beadshx.cli.RelationOpsView.renderSupersedeJson;
import beadshx.cli.RelationOpsView.supersedeHelp;
import beadshx.cli.RelationOpsView.validateLinkDepType;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueQueryPort;
import beadshx.store.SqlDependencyWriter;
import beadshx.store.SqlEpicReader;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd duplicate`, `bd supersede`, and `bd link`
	(`cmd/bd/duplicate.go`, `cmd/bd/link.go`, `beadshx-m10-02`).

	Why:
	- `duplicate` and `supersede` are unsilenced Cobra commands (`SilenceUsage: false`)
	  that compose silent `AddDependency` (`duplicates`/`supersedes`, `EmitEvent: false`)
	  with unchecked `CloseIssueInTx` and embedded Dolt auto-commit.
	- `link` is a silenced shorthand for `dep add` with `EmitEvent: true`,
	  hierarchical deadlock guard, post-add cycle warnings, `link`-scoped
	  auto-commit message, and `last-touched` persistence.
**/
final class RelationOpsCommand implements CommandGroupSpec {
	public final name:String = "relation-ops";

	/** Creates the relation operations handler (`duplicate`, `supersede`, `link`). */
	public function new() {}

	/** Reports whether this handler owns `command` (`Duplicate`, `Supersede`, `Link`). */
	public function handles(command:Command):Bool {
		return switch command {
			case Duplicate | Supersede | Link: true;
			case _: false;
		};
	}

	/** Runs `duplicate`, `supersede`, or `link` inside the standard workspace lifecycle. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> switch invocation.command {
			case Duplicate: runDuplicateOrSupersede(ctx, invocation, location, query, true);
			case Supersede: runDuplicateOrSupersede(ctx, invocation, location, query, false);
			case Link: runLink(ctx, invocation, location, query);
			case _: 1;
		});
	}

	function runDuplicateOrSupersede(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort, isDuplicate:Bool):Int {
		final cmdName = isDuplicate ? "duplicate" : "supersede";
		final flagName = isDuplicate ? "of" : "with";
		final depType = isDuplicate ? "duplicates" : "supersedes";
		final usage = extractUsageSection(isDuplicate ? duplicateHelp(ctx.upstreamGlobalFlags()) : supersedeHelp(ctx.upstreamGlobalFlags()));
		final req = invocation.relationReq;

		// Cobra ValidateRequiredFlags runs after PersistentPreRunE and before RunE.
		if (!req.targetSet)
			return failUnsilenced(ctx, 'required flag(s) "$flagName" not set', usage);

		if (location.proxiedServer)
			return failUnsilencedProxied(ctx, invocation.output, '$cmdName is not supported in proxied-server mode', usage);

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal(cmdName, true));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(isDuplicate ? DUPLICATE_ROUTE_UNAVAILABLE : SUPERSEDE_ROUTE_UNAVAILABLE));

		final sourceId = switch ctx.lookupIssueWithRouting(location, req.sourceId, invocation.global, query) {
			case LookupElsewhere:
				return ctx.runRoutedLookupRefusal(invocation);
			case LookupHere(Failure(message)):
				return failUnsilenced(ctx, 'failed to resolve ${req.sourceId}: $message', usage);
			case LookupHere(Success(IssueMissing)):
				return failUnsilenced(ctx, 'failed to resolve ${req.sourceId}: no issue found matching ${goQuote(req.sourceId)}', usage);
			case LookupHere(Success(IssueFound(found))):
				found.id;
		};

		final targetId = switch ctx.lookupIssueWithRouting(location, req.targetId, invocation.global, query) {
			case LookupElsewhere:
				return ctx.runRoutedLookupRefusal(invocation);
			case LookupHere(Failure(message)):
				return failUnsilenced(ctx, 'failed to resolve ${req.targetId}: $message', usage);
			case LookupHere(Success(IssueMissing)):
				return failUnsilenced(ctx, 'failed to resolve ${req.targetId}: no issue found matching ${goQuote(req.targetId)}', usage);
			case LookupHere(Success(IssueFound(found))):
				found.id;
		};

		if (sourceId == targetId) {
			final selfErr = isDuplicate ? "cannot mark an issue as duplicate of itself" : "cannot mark an issue as superseded by itself";
			return failUnsilenced(ctx, selfErr, usage);
		}

		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);

		final linkErrPrefix = isDuplicate ? "failed to add duplicate link" : "failed to add supersede link";
		final closeErrPrefix = isDuplicate ? "failed to close duplicate" : "failed to close superseded issue";
		switch EmbeddedWriteAccess.runTx(location.path, location.databaseName, tx -> {
			switch SqlEpicReader.addSilentDependencyInTx(tx, location.path, {issueId: sourceId, dependsOnId: targetId, depType: depType}, currentActor) {
				case TxAbort(kind, message):
					return TxAbort(kind, '$linkErrPrefix: $message');
				case TxCommit(_, _):
			}
			switch SqlEpicReader.closeIssueUncheckedInTx(tx, location.path, sourceId, "", currentActor, "") {
				case TxAbort(kind, message):
					return TxAbort(kind, '$closeErrPrefix: $message');
				case TxCommit(_, _):
					return TxCommit(true, "");
			}
		}, "") {
			case Failure(message):
				return failUnsilenced(ctx, message, usage);
			case Success(_):
		}

		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow,
			formatAutoCommitMessage(cmdName, currentActor, [])) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
				return failUnsilenced(ctx, detail, usage);
		}

		if (invocation.output == Json) {
			final json = isDuplicate ? renderDuplicateJson(sourceId, targetId) : renderSupersedeJson(sourceId, targetId);
			return ctx.writeRenderedJsonStdout(Success(json));
		}

		final human = isDuplicate ? renderDuplicateHuman(sourceId, targetId,
			ctx.terminalStyles()) : renderSupersedeHuman(sourceId, targetId, ctx.terminalStyles());
		ctx.output.writeStdout(human);
		return 0;
	}

	function runLink(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("link", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(LINK_ROUTE_UNAVAILABLE));

		final req = invocation.relationReq;
		final fromResolved = switch ctx.lookupIssueWithRouting(location, req.sourceId, invocation.global, query) {
			case LookupElsewhere:
				return ctx.runRoutedLookupRefusal(invocation);
			case LookupHere(Failure(message)):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('resolving issue ID ${req.sourceId}: $message'));
			case LookupHere(Success(IssueMissing)):
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson('resolving issue ID ${req.sourceId}: no issue found matching ${goQuote(req.sourceId)}'));
			case LookupHere(Success(IssueFound(found))):
				{id: found.id, title: found.title};
		};

		final toResolved = if (StringTools.startsWith(req.targetId, "external:")) {
			{id: req.targetId, title: ""};
		} else {
			switch ctx.lookupIssueWithRouting(location, req.targetId, invocation.global, query) {
				case LookupElsewhere:
					return ctx.runRoutedLookupRefusal(invocation);
				case LookupHere(Failure(message)):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('resolving issue ID ${req.targetId}: $message'));
				case LookupHere(Success(IssueMissing)):
					return ctx.runFailure(invocation.output,
						ctx.untypedErrorRespectJson('resolving issue ID ${req.targetId}: no issue found matching ${goQuote(req.targetId)}'));
				case LookupHere(Success(IssueFound(found))):
					{id: found.id, title: found.title};
			};
		};

		final depType = req.depTypeSet ? req.depType : "blocks";
		if (isDisallowedHierarchicalDependency(fromResolved.id, toResolved.id, depType)) {
			return ctx.runFailure(invocation.output,
				ctx.untypedErrorRespectJson('cannot add dependency: ${fromResolved.id} is already a child of ${toResolved.id}. Children inherit dependency on parent completion via hierarchy. Adding an explicit dependency would create a deadlock'));
		}

		final typeErr = validateLinkDepType(depType, goQuote);
		if (typeErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(typeErr));

		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);

		switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlDependencyWriter.addDependenciesInTx(tx, [{issueId: fromResolved.id, dependsOnId: toResolved.id, depType: depType}], currentActor, false,
				false),
			"") {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
			case Success(_):
		}

		switch query.graphCycles(location.path, location.databaseName, invocation.global) {
			case Success(cycles) if (cycles.length > 0):
				ctx.output.writeStderr(renderCycleWarningsStderr(cycles, ctx.terminalStyles()));
			case Success(_):
			case Failure(err):
				ctx.output.writeStderr('Warning: Failed to check for cycles: $err\n');
		}

		final autoCommitMsg = SqlDependencyWriter.formatDoltAutoCommitMessage("link", currentActor, [fromResolved.id, toResolved.id]);
		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: $message';
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
		}

		BodyFileReader.writeLastTouched(location.path, fromResolved.id);

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderLinkJson(fromResolved.id, toResolved.id, depType)));

		ctx.output.writeStdout(renderLinkHuman(fromResolved.id, fromResolved.title, toResolved.id, toResolved.title, depType, ctx.terminalStyles()));
		return 0;
	}

	static function failUnsilenced(ctx:CommandContext, message:String, usage:String):Int {
		ctx.output.writeStderr('Error: $message\n$usage\n');
		return 1;
	}

	static function failUnsilencedProxied(ctx:CommandContext, mode:OutputMode, message:String, usage:String):Int {
		ctx.runFailure(mode, ctx.untypedErrorRespectJson(message));
		ctx.output.writeStderr('Error: exit code 1\n$usage\n');
		return 1;
	}
}
