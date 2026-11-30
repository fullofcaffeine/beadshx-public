package beadshx.cli;

import beadshx.diagnostic.Diagnostic;

/**
	An argument check that upstream runs in the command body, after its root
	pre-run loaded metadata.json, printed its warnings and opened the store,
	or in the pre-run itself after its workspace lookups (--dolt-auto-commit).
	Cobra's own checks (unknown flags, flag values that do not parse, argument
	counts) fail before the pre-run, so the parser still reports those at once.
	The parser keeps the first failed body check in upstream's order, and the
	command reports it where upstream gathers its input.
**/
enum DeferredCheck {
	ChecksPassed;

	/**
		The first check that failed. Its route is upstream's: HandleError (text
		on stderr, also under --json), HandleErrorRespectJSON, or the command's
		own text, such as the --skip-labels conflict with its exit status 2.
	**/
	CheckFailed(diagnostic:Diagnostic);
}
