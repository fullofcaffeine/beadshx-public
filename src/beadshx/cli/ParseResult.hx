package beadshx.cli;

import beadshx.diagnostic.Diagnostic;

/** A typed parse outcome keeps usage failures out of command handlers. */
enum ParseResult {
	Parsed(invocation:Invocation);

	/** A refusal before upstream's pre-run, which prints its text on stderr in every output mode. */
	UsageFailure(diagnostic:Diagnostic);

	/** A flag error on a command group that prints its usage after the error, as cobra does without SilenceUsage. */
	GroupUsageFailure(diagnostic:Diagnostic, group:Command);

	/** A refusal before upstream's pre-run that respects the output mode read so far. */
	OutputFailure(mode:OutputMode, diagnostic:Diagnostic);

	UnknownCommand(name:String);
}
