package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.ResetRunner;
import beadshx.cli.ResetView.adminGroupHelp;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd admin` and `bd admin reset [--force]`
	(`cmd/bd/admin.go`, `cmd/bd/reset.go`, `beadshx-m12-05`).

	Why: owns the `admin` command group and `admin reset` lifecycle, enforcing
	upstream's exact proxied-server refusal, embedded-mode `requireServerMode`
	refusal (`cmd/bd/dolt_embedded_test.go:315-350`), `--readonly` check, and
	server-mode reset delegation to `ResetRunner`.
**/
final class ResetCommand implements CommandGroupSpec {
	public final name:String = "admin";

	/** Creates the `admin` command group handler. */
	public function new() {}

	/** Reports whether `command` belongs to the `admin` command group. */
	public function handles(command:Command):Bool {
		return command == Admin || command == AdminReset;
	}

	/**
		Executes bare `bd admin` (prints group help and exits 0) or dispatches
		`bd admin reset [--force]` inside the standard workspace store lifecycle.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit code (`0` on success, `1` on refusal or error).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		if (invocation.command == Admin) {
			ctx.output.writeStdout(adminGroupHelp(ctx.upstreamGlobalFlags()));
			return 0;
		}
		return ctx.withIssueQuery(invocation, (_, location) -> runAdminReset(ctx, invocation, location));
	}

	/** Executes `bd admin reset` after store pre-run checks complete (`cmd/bd/reset.go:43-103`). */
	function runAdminReset(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("admin reset is not supported in proxied-server mode"));

		final config = LayeredConfig.forWorkspace(location.path);
		final usesSqlServer = ctx.opensServerStore(location) || config.sharedServerMode();
		if (!usesSqlServer) {
			ctx.checkStoreSchema();
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("'bd admin reset' is not yet supported in embedded mode")));
		}

		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("reset", true));

		return ResetRunner.run(ctx, invocation);
	}
}
