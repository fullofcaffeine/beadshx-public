package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;

/**
	Contract for one file-disjoint domain command group registered in
	`DomainCommandRouter` (Wave 0 Cut 1 / `beadshx-m10.2`).

	Why: keeps domain command bodies out of `Application.hx` so independent
	M10/M11/M12 lanes own separate files and register with a single line.
**/
interface CommandGroupSpec {
	/** Short stable identifier for this command group (e.g. `"unclaim"`, `"workflow"`). */
	final name:String;

	/** Whether this group owns execution of `command`. */
	function handles(command:Command):Bool;

	/** Executes `invocation` using `ctx` and returns the process exit code. */
	function run(ctx:CommandContext, invocation:Invocation):Int;
}
