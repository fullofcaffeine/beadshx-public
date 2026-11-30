package beadshx.git;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.StoreResult;

/**
	Reads the raw `git log --oneline --all` text that orphans matches.

	Why: upstream doctor.FindOrphanedIssues (cmd/bd/doctor/git.go:865-903)
	first runs `git rev-parse --git-dir` in the directory and treats a failure
	as no history. It then reads the log. Both commands share one deadline of
	gitCmdTimeout, 30 seconds.
	What: a directory where the probe fails has an empty history. A failed log
	read reports `reading git log: <cause>`. Once the deadline has passed, the
	cause is the context error instead of the killed process.
	How: standard-library externs run both commands through
	`exec.CommandContext` with `Cmd.Dir`, under one `context.WithTimeout`
	whose cancel function runs before each return, as Go's `defer cancel()`.
	The processes inherit the environment. Haxe owns the issue-reference
	matching and the presentation.
**/
@:goNative
final class GoGitHistory implements GitHistoryPort {
	final timeout:Duration;

	/** `timeout` replaces upstream's 30 seconds; only a contract passes it. */
	public function new(?timeout:Duration) {
		this.timeout = timeout != null ? timeout : TimePkg.parseDuration("30s").value1;
	}

	public function log(directory:String):StoreResult<String> {
		final deadline = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final probe = ExecPkg.commandContext(deadline.context, "git", "rev-parse", "--git-dir");
		probe.dir = directory;
		if (probe.run() != null) {
			deadline.cancel();
			return Success("");
		}
		final command = ExecPkg.commandContext(deadline.context, "git", "log", "--oneline", "--all");
		command.dir = directory;
		final output = command.output();
		final expired = deadline.context.err();
		deadline.cancel();
		final failure = output.value2;
		if (failure != null)
			return Failure('reading git log: ${expired != null ? expired.message : failure.message}');
		return Success(BytesPkg.newBuffer(output.value1).stringValue());
	}
}
