package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.MergeSlotRules;
import beadshx.cli.MergeSlotRules.MergeSlotStatus;
import beadshx.cli.MergeSlotView;
import beadshx.cli.OutputMode;
import beadshx.cli.TodoView.parseYamlCustomStatusNames;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.DiagnosticRoute;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueQueryPort;
import beadshx.store.SqlMergeSlotOps;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd merge-slot` and its four subcommands (`create`,
	`check`, `acquire`, `release`; `cmd/bd/merge_slot.go`, `beadshx-m13-05`).

	Why: wires merge-slot exclusive gate coordination into `DomainCommandRouter`
	without touching `EmbeddedWritePort.hx`, `EmbeddedStorePort.hx`, or
	`CommandContext.hx`.

	How:
	- Bare `bd merge-slot` prints Cobra group help without opening a store.
	- `merge-slot check` reads `issue_prefix` and the slot bead through
	  `IssueQueryPort` so it works read-only in both embedded and direct server
	  modes (and under strict `--readonly`).
	- `create`, `acquire`, and `release` enforce proxied-server refusal and
	  `CheckReadonly(...)`, then execute atomic transactions through
	  `SqlMergeSlotOps` over `EmbeddedWriteAccess.runTx`.
**/
final class MergeSlotCommand implements CommandGroupSpec {
	public final name:String = "merge-slot";

	/** Creates the `merge-slot` command group handler. */
	public function new() {}

	/**
		Reports whether `command` belongs to the `merge-slot` command group.

		@param command Parsed CLI command.
		@return `true` for `MergeSlot` and all four subcommands.
	**/
	public function handles(command:Command):Bool {
		return switch command {
			case MergeSlot | MergeSlotCreate | MergeSlotCheck | MergeSlotAcquire | MergeSlotRelease: true;
			case _: false;
		};
	}

	/**
		Dispatches bare `bd merge-slot` help without opening a store, or opens
		the workspace store for `create`, `check`, `acquire`, and `release`.

		@param ctx Confined runtime services provided by `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit status.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case MergeSlot:
				ctx.output.writeStdout(MergeSlotView.mergeSlotGroupHelp(ctx.upstreamGlobalFlags()));
				0;
			case MergeSlotCreate | MergeSlotCheck | MergeSlotAcquire | MergeSlotRelease:
				ctx.withIssueQuery(invocation, (query, location) -> switch invocation.command {
					case MergeSlotCreate: runCreate(ctx, invocation, location);
					case MergeSlotCheck: runCheck(ctx, invocation, location, query);
					case MergeSlotAcquire: runAcquire(ctx, invocation, location);
					case MergeSlotRelease: runRelease(ctx, invocation, location);
					case _: 1;
				});
			case _:
				1;
		};
	}

	// =========================================================================
	// `bd merge-slot create` (`cmd/bd/merge_slot.go:116-148`)
	// =========================================================================

	function runCreate(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("merge-slot create is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("merge-slot create", true));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(MergeSlotView.MERGE_SLOT_SERVER_WRITE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);

		final result = switch SqlMergeSlotOps.createSlot(location.path, databaseName, currentActor,
			parseYamlCustomStatusNames(ctx.yamlCustomStatuses(config)), ctx.yamlCustomTypes(config), config.list("types.infra")) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(created):
				created;
		};

		final autoCommitMsg = formatAutoCommitMessage("create", currentActor, []);
		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, databaseName, commitNow, autoCommitMsg) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
		}

		if (invocation.output == Json) {
			ctx.output.writeStdout(MergeSlotView.renderCreateJson(result.id, result.status));
			return 0;
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(MergeSlotView.renderCreateHuman(result.id, s -> styles.renderPass(s)));
		return 0;
	}

	// =========================================================================
	// `bd merge-slot check` (`cmd/bd/merge_slot.go:150-208`)
	// =========================================================================

	function runCheck(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("merge-slot check is not supported in proxied-server mode"));

		final databaseName = selectedDatabaseName(invocation, location);
		final prefix = switch query.configValue(location.path, databaseName, "issue_prefix", invocation.global) {
			case Success(value): value;
			case Failure(_): "";
		};
		final slotId = MergeSlotRules.deriveSlotId(prefix);

		final details = switch query.issueDetails(location.path, slotId, {includeDependents: false, includeComments: false, briefDependencies: false},
			invocation.global) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(DetailsMissing):
				if (invocation.output == Json)
					ctx.output.writeStdout(MergeSlotView.renderCheckNotFoundJson(slotId));
				else
					ctx.output.writeStdout(MergeSlotView.renderCheckNotFoundHuman(slotId));
				return 0;
			case Success(DetailsFound(found)):
				found;
		};

		final meta = MergeSlotRules.parseSlotMeta(details.metadata.wireValue());
		final status:MergeSlotStatus = {
			slotId: slotId,
			available: details.status == "open",
			holder: meta.holder,
			waiters: meta.waiters
		};

		if (invocation.output == Json) {
			ctx.output.writeStdout(MergeSlotView.renderCheckJson(status));
			return 0;
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(MergeSlotView.renderCheckHuman(status, s -> styles.renderPass(s), s -> styles.renderAccent(s)));
		return 0;
	}

	// =========================================================================
	// `bd merge-slot acquire` (`cmd/bd/merge_slot.go:210-293`)
	// =========================================================================

	function runAcquire(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("merge-slot acquire is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("merge-slot acquire", true));

		final currentActor = ctx.actor.resolve(invocation.actor);
		final holder = MergeSlotRules.resolveAcquireHolder(invocation.mergeSlot.holder, currentActor);
		if (holder == null)
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage(MergeSlotView.NO_HOLDER_ERROR)));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(MergeSlotView.MERGE_SLOT_SERVER_WRITE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);

		final result = switch SqlMergeSlotOps.acquireSlot(location.path, databaseName, holder, currentActor, ctx.localNodeId(location),
			invocation.mergeSlot.wait, parseYamlCustomStatusNames(ctx.yamlCustomStatuses(config)), ctx.yamlCustomTypes(config)) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(res):
				res;
		};

		if (!result.acquired && !result.waiting) {
			if (invocation.output == Json) {
				ctx.output.writeStdout(MergeSlotView.renderAcquireHeldJson(result.slotId, result.holder));
				return 1;
			}
			return ctx.runFailure(Human,
				new Diagnostic(UnclassifiedUntypedMessage, CauseMessage(MergeSlotView.renderAcquireHeldMessage(result.holder)), StderrText,
					MergeSlotView.HELD_WAIT_HINT, ""));
		}

		if (result.waiting) {
			if (invocation.output == Json) {
				ctx.output.writeStdout(MergeSlotView.renderAcquireWaitingJson(result.slotId, result.holder, result.position));
				return 1;
			}
			final styles = ctx.terminalStyles();
			ctx.output.writeStdout(MergeSlotView.renderAcquireWaitingHuman(result.holder, result.position, s -> styles.renderAccent(s)));
			return 1;
		}

		// Successfully acquired: flush any residual pending auto-commit if enabled.
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final autoCommitMsg = formatAutoCommitMessage("acquire", currentActor, []);
		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, databaseName, commitNow, autoCommitMsg) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
		}

		if (invocation.output == Json) {
			ctx.output.writeStdout(MergeSlotView.renderAcquireGrantedJson(result.slotId, holder));
			return 0;
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(MergeSlotView.renderAcquireGrantedHuman(result.slotId, holder, s -> styles.renderPass(s)));
		return 0;
	}

	// =========================================================================
	// `bd merge-slot release` (`cmd/bd/merge_slot.go:295-328`)
	// =========================================================================

	function runRelease(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("merge-slot release is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("merge-slot release", true));

		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(MergeSlotView.MERGE_SLOT_SERVER_WRITE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final currentActor = ctx.actor.resolve(invocation.actor);

		final slotId = switch SqlMergeSlotOps.releaseSlot(location.path, databaseName, invocation.mergeSlot.holder, currentActor, ctx.localNodeId(location),
			parseYamlCustomStatusNames(ctx.yamlCustomStatuses(config)), ctx.yamlCustomTypes(config)) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(id):
				id;
		};

		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final autoCommitMsg = formatAutoCommitMessage("release", currentActor, []);
		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, databaseName, commitNow, autoCommitMsg) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(detail));
		}

		if (invocation.output == Json) {
			ctx.output.writeStdout(MergeSlotView.renderReleaseJson(slotId));
			return 0;
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(MergeSlotView.renderReleaseHuman(slotId, s -> styles.renderPass(s)));
		return 0;
	}

	static function selectedDatabaseName(invocation:Invocation, location:WorkspaceLocation):String {
		return invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
	}
}
