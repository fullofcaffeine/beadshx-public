package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.ContextRunner;
import beadshx.cli.ContextRunner.ContextResolveOutcome;
import beadshx.cli.ContextView.renderContextErrorJson;
import beadshx.cli.ContextView.renderContextHuman;
import beadshx.cli.ContextView.renderContextJson;
import beadshx.cli.InfoChanges;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.StoreResult;

/**
	Per-domain handler for `bd context` (`cmd/bd/context_cmd.go`), dispatched via
	`DomainCommandRouter`.

	Why: `bd context` is a `noDbCommands` + `readOnlyCommands` diagnostic command
	that reads directly from git, filesystem metadata, and config files without
	opening any database.
**/
final class ContextCommand implements CommandGroupSpec {
	public final name:String = "context";

	/** Creates the `context` command handler. */
	public function new() {}

	/**
		Reports whether this group owns execution of `command`.

		@param command Parsed CLI command variant.
		@return `true` only for `Command.Context`.
	**/
	public function handles(command:Command):Bool {
		return command == Context;
	}

	/**
		Executes `bd context`, writing human text or JSON on stdout (exit `0`) or
		reporting workspace/backend resolution errors (exit `1`, JSON error object
		on stdout under `--json`).

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return `0` on success, `1` on resolution failure.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch ContextRunner.resolveContext(invocation.directory, invocation.databasePath, InfoChanges.currentVersion) {
			case ContextRepoError(message):
				if (invocation.output == Json) {
					ctx.writeRenderedJsonStdout(Success(renderContextErrorJson(message)));
					return 1;
				}
				ctx.runFailure(Human, handleError(NotFoundWorkspace, CauseMessage(message)));
			case ContextBackendError(message):
				ctx.runFailure(Human, handleError(StorageOpenFailed, CauseMessage(message)));
			case ContextResolved(info):
				if (invocation.output == Json)
					return ctx.writeRenderedJsonStdout(Success(renderContextJson(info, ctx.output.usesJsonEnvelope())));
				ctx.output.writeStdout(renderContextHuman(info));
				0;
		};
	}
}
