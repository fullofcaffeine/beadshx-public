package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.GitHooksRunner;
import beadshx.cli.HooksView.HOOKS_GLOBAL_FLAGS;
import beadshx.cli.HooksView.hooksGroupHelp;
import beadshx.cli.HooksView.isSupportedHookName;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;

/**
	Per-domain handler for `bd hooks` and `bd hooks run` (`cmd/bd/hooks.go`),
	dispatched via `DomainCommandRouter` (`beadshx-m11-03` Slice 1).

	Why: git hooks installed by Beads delegate every hook invocation to
	`bd hooks run <hook-name> [args...]`, which must execute without opening
	any Dolt database.
**/
final class HooksCommand implements CommandGroupSpec {
	public final name:String = "hooks";

	public function new() {}

	/** Reports whether this group owns execution of `command`. */
	public function handles(command:Command):Bool {
		return command == Hooks || command == HooksRun;
	}

	/**
		Executes `bd hooks` (group help on stdout) or `bd hooks run <hook-name> [args...]`.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Exact process exit code (`0`, `1` on unknown hook, or the chained hook's exit code).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		if (invocation.command == Hooks) {
			ctx.output.writeStdout(hooksGroupHelp(HOOKS_GLOBAL_FLAGS));
			return 0;
		}
		final hookName = invocation.hooksRun.hookName;
		if (!isSupportedHookName(hookName))
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage('unknown hook: ${hookName}')));
		return GitHooksRunner.runHook(hookName, invocation.hooksRun.hookArgs);
	}
}
