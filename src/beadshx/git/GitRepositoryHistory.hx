package beadshx.git;

import beadshx.nativeextern.context.Context;
import beadshx.store.StoreResult;

/** A directory that passed upstream's repository check, under the deadline that the check started. */
interface GitRepositoryHistory {
	/** The deadline's context, which upstream's issue reads also run under (GetOpenIssues, cmd/bd/doctor/git.go:880). */
	function deadline():Context;

	/** `git log --oneline --all` under the deadline: the raw text, or `reading git log: <cause>`. */
	function log():StoreResult<String>;

	/** Ends the deadline, as upstream's `defer cancel()` does; later calls do nothing. */
	function close():Void;
}
