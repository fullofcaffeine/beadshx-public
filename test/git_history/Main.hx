import beadshx.git.GitRepositoryHistory;
import beadshx.git.GoGitHistory;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.StoreResult;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/**
	Pins the orphans Git history read (upstream doctor.FindOrphanedIssues,
	cmd/bd/doctor/git.go:865-903) through generated Go and real `git`.

	Each case builds its own directory below the working directory, which the
	contract runner makes disposable. A shortened deadline stands in for
	upstream's 30 seconds only in the timeout cases.
**/
@:goNative
class Main {
	static var checks = 0;

	static function main():Void {
		try {
			runChecks();
		} catch (error:haxe.Exception) {
			Sys.stderr().writeString('git history contracts: FAIL: ${error.message}\n');
			Sys.exit(1);
		}
	}

	static function runChecks():Void {
		final root = Sys.getCwd() + "/git-history-contract";
		if (FileSystem.exists(root))
			throw '$root exists; the contract needs a fresh directory';
		FileSystem.createDirectory(root);
		// No user, system or parent repository setting may reach the fixtures.
		Sys.putEnv("GIT_CONFIG_GLOBAL", "/dev/null");
		Sys.putEnv("GIT_CONFIG_NOSYSTEM", "1");
		Sys.putEnv("GIT_CEILING_DIRECTORIES", root);

		final history = new GoGitHistory();

		// rev-parse fails outside a repository: no history to open, so no log read.
		final plain = root + "/plain";
		FileSystem.createDirectory(plain);
		expectNoRepository("outside a repository", history.openRepository(plain));
		expectNoRepository("missing directory", history.openRepository(root + "/missing"));

		// A repository without commits has an empty log, and `git log` exits 0.
		final empty = repository(root + "/empty");
		expectSuccess("repository without commits", log(history.openRepository(empty)), "");

		// The log of every ref, newest first, exactly as git prints it.
		final busy = repository(root + "/busy");
		git(busy, ["commit", "-q", "--allow-empty", "-m", "baseline"]);
		git(busy, ["checkout", "-q", "-b", "side"]);
		git(busy, ["commit", "-q", "--allow-empty", "-m", "feat: side (bd-1)"]);
		git(busy, ["checkout", "-q", "-"]);
		git(busy, ["commit", "-q", "--allow-empty", "-m", "fix: main (bd-2)"]);
		final expected = gitOutput(busy, ["log", "--oneline", "--all"]);
		if (expected.split("\n").length != 4)
			throw 'busy repository log has an unexpected shape: $expected';
		expectSuccess("repository with commits on two branches", log(history.openRepository(busy)), expected);

		// rev-parse passes, but `git log --all` meets a ref to a missing object.
		final broken = repository(root + "/broken");
		git(broken, ["commit", "-q", "--allow-empty", "-m", "baseline"]);
		File.saveContent(broken + "/.git/refs/heads/broken", "1234567890123456789012345678901234567890\n");
		expectFailure("log of a ref to a missing object", log(history.openRepository(broken)), "reading git log: exit status 128");

		// A fake git passes the check and sleeps past the shortened deadline in place of the log.
		final fakeBin = root + "/fake-bin";
		FileSystem.createDirectory(fakeBin);
		File.saveContent(fakeBin + "/git", "#!/bin/sh\ncase \"$1\" in rev-parse) exit 0 ;; esac\nexec sleep 10\n");
		run("chmod", ["+x", fakeBin + "/git"]);
		final path = Sys.getEnv("PATH");
		Sys.putEnv("PATH", fakeBin + ":" + path);
		final shortened = new GoGitHistory(TimePkg.parseDuration("1s").value1);

		// The deadline kills a log that outlives it, and upstream wraps exec's error for the killed process
		// (measured: `Error: unable to find orphaned issues: reading git log: signal: killed` after 30 s).
		expectFailure("log that outlives the deadline", log(shortened.openRepository(plain)), "reading git log: signal: killed");

		// The deadline starts at the repository check and goes on through upstream's issue reads, which run
		// under its context. When it ends before the log, exec refuses to start git and gives the context error.
		final late = shortened.openRepository(plain);
		if (late == null)
			throw 'deadline before the log: the repository check failed';
		if (late.deadline().err() != null)
			throw 'deadline before the log: the deadline ended at the repository check';
		Sys.sleep(1.5);
		if (late.deadline().err() == null)
			throw 'deadline before the log: the deadline did not end after its timeout';
		expectFailure("log after the deadline ended", log(late), "reading git log: context deadline exceeded");
		Sys.putEnv("PATH", path);

		Sys.println('git history contracts: PASS ($checks checks)');
	}

	/** The log of a directory that passed the repository check, which then ends its deadline. */
	static function log(history:Null<GitRepositoryHistory>):StoreResult<String> {
		if (history == null)
			throw 'the repository check failed';
		final read = history.log();
		history.close();
		return read;
	}

	static function expectNoRepository(name:String, history:Null<GitRepositoryHistory>):Void {
		if (history != null) {
			history.close();
			throw '$name: the repository check passed';
		}
		checks++;
	}

	static function repository(directory:String):String {
		FileSystem.createDirectory(directory);
		git(directory, ["init", "-q"]);
		return directory;
	}

	static function git(directory:String, arguments:Array<String>):Void {
		run("git", [
			"-C",
			directory,
			"-c",
			"user.name=fixture",
			"-c",
			"user.email=fixture@example.invalid",
			"-c",
			"commit.gpgsign=false"
		].concat(arguments));
	}

	static function gitOutput(directory:String, arguments:Array<String>):String {
		final process = new Process("git", ["-C", directory].concat(arguments));
		final output = process.stdout.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0)
			throw 'git ${arguments.join(" ")} exited with $code';
		return output;
	}

	static function run(command:String, arguments:Array<String>):Void {
		final code = Sys.command(command, arguments);
		if (code != 0)
			throw '$command ${arguments.join(" ")} exited with $code';
	}

	static function expectSuccess(name:String, result:StoreResult<String>, expected:String):Void {
		switch result {
			case Success(actual):
				if (actual != expected)
					throw '$name: expected ${haxe.Json.stringify(expected)}, received ${haxe.Json.stringify(actual)}';
			case Failure(message):
				throw '$name: unexpected failure $message';
		}
		checks++;
	}

	static function expectFailure(name:String, result:StoreResult<String>, expected:String):Void {
		switch result {
			case Success(actual):
				throw '$name: unexpected success ${haxe.Json.stringify(actual)}';
			case Failure(message):
				if (message != expected)
					throw '$name: expected failure "$expected", received "$message"';
		}
		checks++;
	}
}
