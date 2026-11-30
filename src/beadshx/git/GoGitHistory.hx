package beadshx.git;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.context.WithTimeoutResult;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.StoreResult;

/**
	Reads the raw `git log --oneline --all` text that orphans matches.

	Why: upstream doctor.FindOrphanedIssues (cmd/bd/doctor/git.go:865-903)
	first runs `git rev-parse --git-dir` in the directory and treats a failure
	as no history, before it reads any issue. It reads the log only after the
	issue reads. Both commands share one deadline of gitCmdTimeout, 30 seconds.
	What: a directory where the probe fails has no history to open. A failed
	log read reports `reading git log: <cause>`. Once the deadline has passed,
	the cause is the context error instead of the killed process.
	How: standard-library externs run both commands through
	`exec.CommandContext` with `Cmd.Dir`, under one `context.WithTimeout`
	whose cancel function the caller runs through `close`, as Go's
	`defer cancel()`. The processes inherit the environment. Haxe owns the
	issue-reference matching and the presentation.
**/
@:goNative
final class GoGitHistory implements GitHistoryPort {
	final timeout:Duration;

	/** `timeout` replaces upstream's 30 seconds; only a contract passes it. */
	public function new(?timeout:Duration) {
		this.timeout = timeout != null ? timeout : TimePkg.parseDuration("30s").value1;
	}

	public function openRepository(directory:String):Null<GitRepositoryHistory> {
		final deadline = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final probe = ExecPkg.commandContext(deadline.context, "git", "rev-parse", "--git-dir");
		probe.dir = directory;
		if (probe.run() != null) {
			deadline.cancel();
			return null;
		}
		return new GoRepositoryHistory(directory, deadline);
	}
}

/** The log read of one repository under the deadline of its probe. */
@:goNative
private final class GoRepositoryHistory implements GitRepositoryHistory {
	final directory:String;
	final deadline:WithTimeoutResult;

	public function new(directory:String, deadline:WithTimeoutResult) {
		this.directory = directory;
		this.deadline = deadline;
	}

	public function log():StoreResult<String> {
		final command = ExecPkg.commandContext(deadline.context, "git", "log", "--oneline", "--all");
		command.dir = directory;
		final output = command.output();
		final failure = output.value2;
		if (failure != null) {
			final expired = deadline.context.err();
			return Failure('reading git log: ${expired != null ? expired.message : failure.message}');
		}
		return Success(BytesPkg.newBuffer(output.value1).stringValue());
	}

	public function close():Void {
		deadline.cancel();
	}
}
