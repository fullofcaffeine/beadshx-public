package beadshx.git;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.context.WithTimeoutResult;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.StoreResult;

/**
	Reads the raw `git log --oneline --all` text that orphans matches.

	Why: upstream doctor.FindOrphanedIssues (cmd/bd/doctor/git.go:865-903)
	starts one deadline of gitCmdTimeout, 30 seconds. Under it, it first runs
	`git rev-parse --git-dir` in the directory and treats a failure as no
	history, before it reads any issue. Then it reads the open and
	in-progress issues under the same deadline (GetOpenIssues), and then the
	log.
	What: a directory where the probe fails has no history to open. A failed
	log read reports `reading git log: ` and exec's error, as upstream wraps
	it: `signal: killed` when the deadline kills git (measured with upstream
	and a git log that sleeps past 30 seconds), and `context deadline
	exceeded` when the deadline ended before git could start, for example
	during the issue reads.
	How: standard-library externs run both commands through
	`exec.CommandContext` with `Cmd.Dir`, under one `context.WithTimeout`.
	`deadline` gives its context to the issue reads, and `close` runs its
	cancel function, as Go's `defer cancel()`. The processes inherit the
	environment. Haxe owns the issue-reference matching and the
	presentation.
**/
@:goNative
final class GoGitHistory implements GitHistoryPort {
	final timeout:Duration;

	/** `timeout` replaces upstream's 30 seconds; only a contract passes it. */
	public function new(?timeout:Duration) {
		this.timeout = timeout != null ? timeout : TimePkg.parseDuration("30s").value1;
	}

	public function openRepository(directory:String):Null<GitRepositoryHistory> {
		final timeLimit = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final probe = ExecPkg.commandContext(timeLimit.context, "git", "rev-parse", "--git-dir");
		probe.dir = directory;
		if (probe.run() != null) {
			timeLimit.cancel();
			return null;
		}
		return new GoRepositoryHistory(directory, timeLimit);
	}
}

/** The log read of one repository under the deadline of its probe. */
@:goNative
private final class GoRepositoryHistory implements GitRepositoryHistory {
	final directory:String;
	final timeLimit:WithTimeoutResult;

	public function new(directory:String, timeLimit:WithTimeoutResult) {
		this.directory = directory;
		this.timeLimit = timeLimit;
	}

	public function deadline():Context {
		return timeLimit.context;
	}

	public function log():StoreResult<String> {
		final command = ExecPkg.commandContext(timeLimit.context, "git", "log", "--oneline", "--all");
		command.dir = directory;
		final output = command.output();
		final failure = output.value2;
		if (failure != null)
			return Failure('reading git log: ${failure.message}');
		return Success(BytesPkg.newBuffer(output.value1).stringValue());
	}

	public function close():Void {
		timeLimit.cancel();
	}
}
