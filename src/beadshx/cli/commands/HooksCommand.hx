package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.GitHooksRunner;
import beadshx.cli.HooksView.hooksGroupHelp;
import beadshx.cli.HooksView.isSupportedHookName;
import beadshx.cli.HooksView.renderHooksInstallHuman;
import beadshx.cli.HooksView.renderHooksInstallJson;
import beadshx.cli.HooksView.renderHooksListHuman;
import beadshx.cli.HooksView.renderHooksListJson;
import beadshx.cli.HooksView.renderHooksUninstallHuman;
import beadshx.cli.HooksView.renderHooksUninstallJson;
import beadshx.cli.InfoChanges;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;

/**
	Per-domain handler for `bd hooks` (`install`, `uninstall`, `list`, and `run`,
	`cmd/bd/hooks.go`), dispatched via `DomainCommandRouter` (`beadshx-m11-03`).

	Why: all git hook management and execution commands run directly against
	the filesystem and git without ever opening a Dolt database.
**/
final class HooksCommand implements CommandGroupSpec {
	public final name:String = "hooks";

	/** Creates the `hooks` command group handler. */
	public function new() {}

	/**
		Reports whether this group owns execution of `command`.

		@param command Parsed CLI command variant.
		@return `true` for `Hooks`, `HooksInstall`, `HooksUninstall`, `HooksList`, and `HooksRun`.
	**/
	public function handles(command:Command):Bool {
		return command == Hooks || command == HooksInstall || command == HooksUninstall || command == HooksList || command == HooksRun;
	}

	/**
		Executes `bd hooks` (group help) or one of its subcommands (`install`,
		`uninstall`, `list`, `run`).

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Exact process exit code (`0` on success, `1` on install/uninstall/unknown-hook error, or chained hook exit code).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case Hooks:
				ctx.output.writeStdout(hooksGroupHelp(ctx.upstreamGlobalFlags()));
				0;
			case HooksInstall:
				runInstall(ctx, invocation);
			case HooksUninstall:
				runUninstall(ctx, invocation);
			case HooksList:
				runList(ctx, invocation);
			case HooksRun:
				final hookName = invocation.hooksRun.hookName;
				if (!isSupportedHookName(hookName))
					return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage('unknown hook: ${hookName}')));
				GitHooksRunner.runHook(hookName, invocation.hooksRun.hookArgs, invocation.directory);
			case _:
				1;
		};
	}

	/** Executes `bd hooks install` (`cmd/bd/hooks.go:681-728`). */
	function runInstall(ctx:CommandContext, invocation:Invocation):Int {
		final opts = invocation.hooksInstall;
		final err = GitHooksRunner.installHooks(opts.force, opts.shared, opts.chain, opts.beads, invocation.directory, text -> ctx.output.writeStdout(text));
		if (err != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('installing hooks: ${err}'));
		if (invocation.output == Json)
			ctx.output.writeStdout(renderHooksInstallJson(opts.shared, opts.chain, opts.beads));
		else
			ctx.output.writeStdout(renderHooksInstallHuman(opts.shared, opts.beads));
		return 0;
	}

	/** Executes `bd hooks uninstall` (`cmd/bd/hooks.go:737-760`). */
	function runUninstall(ctx:CommandContext, invocation:Invocation):Int {
		final err = GitHooksRunner.uninstallHooks(invocation.directory);
		if (err != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('uninstalling hooks: ${err}'));
		if (invocation.output == Json)
			ctx.output.writeStdout(renderHooksUninstallJson());
		else
			ctx.output.writeStdout(renderHooksUninstallHuman());
		return 0;
	}

	/** Executes `bd hooks list` (`cmd/bd/hooks.go:769-801`); always exits `0`. */
	function runList(ctx:CommandContext, invocation:Invocation):Int {
		final statuses = GitHooksRunner.checkGitHooks(invocation.directory, InfoChanges.currentVersion);
		if (invocation.output == Json)
			ctx.output.writeStdout(renderHooksListJson(statuses));
		else
			ctx.output.writeStdout(renderHooksListHuman(statuses, InfoChanges.currentVersion));
		return 0;
	}
}
