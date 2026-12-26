package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.InfoChanges;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.UpgradeView.renderUpgradeAckHuman;
import beadshx.cli.UpgradeView.renderUpgradeAckJson;
import beadshx.cli.UpgradeView.renderUpgradeErrorWithHintJson;
import beadshx.cli.UpgradeView.renderUpgradeReviewHuman;
import beadshx.cli.UpgradeView.renderUpgradeReviewJson;
import beadshx.cli.UpgradeView.renderUpgradeStatusHuman;
import beadshx.cli.UpgradeView.renderUpgradeStatusJson;
import beadshx.cli.UpgradeView.upgradeGroupHelp;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.commandOwnedError;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.StoreResult;
import beadshx.workspace.VersionTracker;
import beadshx.workspace.VersionTrackingRules.UpgradeSessionState;
import beadshx.workspace.VersionTrackingRules.getVersionsSince;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd upgrade`, `bd upgrade status`, `bd upgrade review`,
	and `bd upgrade ack` (`cmd/bd/upgrade.go:13-236`, `beadshx-m12-03`).

	Why: owns all `upgrade` CLI command bodies cleanly in one disjoint file,
	delegating pure formatting to `UpgradeView` and filesystem/metadata I/O to
	`VersionTracker`, ready for single-line registration in `DomainCommandRouter`
	during the Wave 6 integration pass.
**/
final class UpgradeCommand implements CommandGroupSpec {
	/** Stable identifier for this command group. */
	public final name:String = "upgrade";

	/** Creates the `upgrade` command group handler. */
	public function new() {}

	/** Reports whether `command` belongs to the `upgrade` command group. */
	public function handles(command:Command):Bool {
		return switch command {
			case Upgrade | UpgradeStatus | UpgradeReview | UpgradeAck: true;
			case _: false;
		};
	}

	/** Dispatches `bd upgrade`, `bd upgrade status`, `bd upgrade review`, or `bd upgrade ack`. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case Upgrade: runGroupHelp(ctx);
			case UpgradeStatus: runStatus(ctx, invocation, ctx.upgradeState);
			case UpgradeReview: runReview(ctx, invocation, ctx.upgradeState);
			case UpgradeAck: runAck(ctx, invocation, ctx.upgradeState);
			case _: runGroupHelp(ctx);
		};
	}

	/**
		Executes bare `bd upgrade` by printing the group help page and exiting `0`
		without opening a store (`cmd/bd/upgrade.go:13-25`).

		@param ctx Confined command runtime services from `Application`.
		@return Process exit code (`0`).
	**/
	public function runGroupHelp(ctx:CommandContext):Int {
		ctx.output.writeStdout(upgradeGroupHelp(ctx.upstreamGlobalFlags()));
		return 0;
	}

	/**
		Executes `bd upgrade status` inside the standard store-opening lifecycle
		(`cmd/bd/upgrade.go:40-76`).

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@param state Per-invocation version tracking state populated by pre-run.
		@param currentVersion Optional version override (defaults to `InfoChanges.currentVersion`).
		@return Process exit code (`0` on success, `1` on store/open refusal).
	**/
	public function runStatus(ctx:CommandContext, invocation:Invocation, state:UpgradeSessionState, ?currentVersion:String):Int {
		return ctx.withIssueQuery(invocation, (_, _) -> {
			ctx.checkStoreSchema();
			return executeStatus(ctx, invocation, state, currentVersion);
		});
	}

	/**
		Executes `bd upgrade review` inside the standard store-opening lifecycle
		(`cmd/bd/upgrade.go:95-154`).

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@param state Per-invocation version tracking state populated by pre-run.
		@param currentVersion Optional version override (defaults to `InfoChanges.currentVersion`).
		@return Process exit code (`0` on success, `1` on store/open refusal).
	**/
	public function runReview(ctx:CommandContext, invocation:Invocation, state:UpgradeSessionState, ?currentVersion:String):Int {
		return ctx.withIssueQuery(invocation, (_, _) -> {
			ctx.checkStoreSchema();
			return executeReview(ctx, invocation, state, currentVersion);
		});
	}

	/**
		Executes `bd upgrade ack` inside the standard store-opening lifecycle
		(`cmd/bd/upgrade.go:174-221`).

		Matches upstream by updating `.beads/metadata.json` `last_bd_version`
		without a `CheckReadonly` gate while preserving all other metadata keys.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@param state Per-invocation version tracking state populated by pre-run.
		@param currentVersion Optional version override (defaults to `InfoChanges.currentVersion`).
		@return Process exit code (`0` on success, `1` on error).
	**/
	public function runAck(ctx:CommandContext, invocation:Invocation, state:UpgradeSessionState, ?currentVersion:String):Int {
		return ctx.withIssueQuery(invocation, (_, location) -> {
			ctx.checkStoreSchema();
			return executeAck(ctx, invocation, location, state, currentVersion);
		});
	}

	/**
		Renders `bd upgrade status` after workspace pre-run has populated `state`.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@param state Per-invocation version tracking state.
		@param currentVersion Optional version override (defaults to `InfoChanges.currentVersion`).
		@return Process exit code (`0`).
	**/
	public static function executeStatus(ctx:CommandContext, invocation:Invocation, state:UpgradeSessionState, ?currentVersion:String):Int {
		final version = currentVersion != null ? currentVersion : InfoChanges.currentVersion;
		final newVersions = state.upgraded ? getVersionsSince(InfoChanges.recent, state.previousVersion) : [];
		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(renderUpgradeStatusJson(state.upgraded, state.previousVersion, version, newVersions.length > 0)));
		}
		ctx.output.writeStdout(renderUpgradeStatusHuman(state.upgraded, state.previousVersion, version, newVersions.length));
		return 0;
	}

	/**
		Renders `bd upgrade review` after workspace pre-run has populated `state`.

		Preserves the upstream quirk (`cmd/bd/upgrade.go:105-125`): when
		`state.previousVersion == ""` or `!state.upgraded`, prints human text to
		stdout even when `--json` is passed.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@param state Per-invocation version tracking state.
		@param currentVersion Optional version override (defaults to `InfoChanges.currentVersion`).
		@return Process exit code (`0`).
	**/
	public static function executeReview(ctx:CommandContext, invocation:Invocation, state:UpgradeSessionState, ?currentVersion:String):Int {
		final version = currentVersion != null ? currentVersion : InfoChanges.currentVersion;
		if (state.previousVersion == "" || !state.upgraded) {
			ctx.output.writeStdout(renderUpgradeReviewHuman(state.upgraded, state.previousVersion, version, []));
			return 0;
		}
		final newVersions = getVersionsSince(InfoChanges.recent, state.previousVersion);
		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(renderUpgradeReviewJson(version, state.previousVersion, newVersions, ctx.output.usesJsonEnvelope())));
		}
		ctx.output.writeStdout(renderUpgradeReviewHuman(true, state.previousVersion, version, newVersions));
		return 0;
	}

	/**
		Updates `.beads/metadata.json` `last_bd_version` for `location` and
		renders the `bd upgrade ack` response (`cmd/bd/upgrade.go:182-220`).

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@param location Resolved active workspace location.
		@param state Per-invocation version tracking state (marked acknowledged on success).
		@param currentVersion Optional version override (defaults to `InfoChanges.currentVersion`).
		@return Process exit code (`0` on success, `1` on workspace/load/save error).
	**/
	public static function executeAck(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, state:UpgradeSessionState,
			?currentVersion:String):Int {
		final version = currentVersion != null ? currentVersion : InfoChanges.currentVersion;
		if (location.path == "")
			return failNoWorkspace(ctx, invocation.output, ctx.opensServerStore(location));

		return switch VersionTracker.acknowledgeMetadataVersion(location.path, version) {
			case MetadataLoadFailed(error):
				ctx.runFailure(Human, handleError(StorageConfigUnreadable, CauseMessage('loading metadata.json: ${error}')));
			case MetadataSaveFailed(error):
				ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('saving metadata.json: ${error}')));
			case MetadataAcked(lastSeenVersion, ackedVersion):
				state.markAcknowledged();
				if (invocation.output == Json) {
					ctx.writeRenderedJsonStdout(Success(renderUpgradeAckJson(ackedVersion, lastSeenVersion)));
				} else {
					ctx.output.writeStdout(renderUpgradeAckHuman(ackedVersion, lastSeenVersion));
					0;
				}
		};
	}

	/** Formats `HandleErrorWithHint(activeWorkspaceNotFoundMessage(), diagHint())` (`cmd/bd/upgrade.go:184`). */
	static function failNoWorkspace(ctx:CommandContext, mode:OutputMode, serverMode:Bool):Int {
		final message = "No active beads workspace found.";
		final hint = serverMode ? "run 'bd where' to inspect the resolved workspace, run 'bd doctor' to diagnose, or 'bd init' to create a new database" : "run 'bd where' to inspect the resolved workspace, or 'bd init' to create a new database";
		final human = 'Error: ${message}\nHint: ${hint}\n';
		final json = renderUpgradeErrorWithHintJson(message, hint, ctx.output.usesJsonEnvelope());
		return ctx.runFailure(mode, commandOwnedError(NotFoundWorkspace, CauseMessage(message), human, json));
	}
}
