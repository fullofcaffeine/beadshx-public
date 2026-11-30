import beadshx.nativeextern.time.TimePkg;
import beadshx.workspace.RedirectSource;
import sys.FileSystem;
import sys.io.File;

/**
	Pins the 5-second deadline of the git commands that upstream's
	preferStableBranchWorktreeBeadsDir (internal/beads/beads.go:221-275) runs
	for a `.beads` directory in a detached commit worktree, through generated Go.

	Upstream's gitOutput (:284-293) stops each command after 5 seconds and
	takes the failure as "no branch worktree", so the path stays canonical.
	Each timed case puts a fake git first on PATH that answers the commands
	before one of the three and sleeps far past the deadline in place of that
	one. The control case answers all three, so the timed cases differ from it
	only by the sleep. The fixtures live below the working directory, which
	the contract runner makes disposable.
**/
class Main {
	static inline final SLEEP_SECONDS = 30;

	static var checks = 0;

	static function main():Void {
		try {
			contract();
		} catch (error:haxe.Exception) {
			Sys.stderr().writeString('branch worktree deadline contracts: FAIL: ${error.message}\n');
			Sys.exit(1);
		}
	}

	static function contract():Void {
		final created = Sys.getCwd() + "/branch-worktree-deadline-contract";
		if (FileSystem.exists(created))
			throw '$created exists; the contract needs a fresh directory';
		FileSystem.createDirectory(created);
		final root = RedirectSource.canonicalizePath(created);
		final detached = '$root/refs/commits/snapshot/.beads';
		FileSystem.createDirectory(detached);
		final branch = '$root/feature-wt';
		FileSystem.createDirectory('$branch/.beads');

		final fakeBin = '$root/fake-bin';
		FileSystem.createDirectory(fakeBin);
		// git -C <directory> <command>: the case's variable names the command that sleeps instead of answering.
		File.saveContent('$fakeBin/git', [
			"#!/bin/sh",
			"shift 2",
			'case "$$*" in',
			'"rev-parse --abbrev-ref HEAD") [ "$$BEADSHX_FAKE_GIT_SLEEPS" = branch ] && exec sleep $SLEEP_SECONDS; echo HEAD ;;',
			'"rev-parse HEAD") [ "$$BEADSHX_FAKE_GIT_SLEEPS" = head ] && exec sleep $SLEEP_SECONDS; echo 0123456789abcdef0123456789abcdef01234567 ;;',
			'"worktree list --porcelain") [ "$$BEADSHX_FAKE_GIT_SLEEPS" = list ] && exec sleep $SLEEP_SECONDS',
			'  printf "worktree %s\\nHEAD 0123456789abcdef0123456789abcdef01234567\\nbranch refs/heads/feature\\n\\n" "$branch" ;;',
			"*) exit 1 ;;",
			"esac",
			""
		].join("\n"));
		if (Sys.command("chmod", ["+x", '$fakeBin/git']) != 0)
			throw "chmod of the fake git failed";
		final path = Sys.getEnv("PATH");
		Sys.putEnv("PATH", '$fakeBin:$path');

		// Every command answers: the branch worktree with the same commit replaces the detached one.
		expect("no command sleeps", "none", detached, '$branch/.beads', 0, 4);
		// Each command that outlives the deadline stops after 5 seconds, and the path stays as it is.
		expect("rev-parse --abbrev-ref HEAD sleeps", "branch", detached, detached, 4.5, 9);
		expect("rev-parse HEAD sleeps", "head", detached, detached, 4.5, 9);
		expect("worktree list sleeps", "list", detached, detached, 4.5, 9);

		Sys.putEnv("PATH", path);
		Sys.println('branch worktree deadline contracts: PASS ($checks checks)');
	}

	/** canonicalBeadsDir of `beadsDir` while the fake git sleeps on `sleeps` must give `expected` after `minimum` to `maximum` seconds. */
	static function expect(name:String, sleeps:String, beadsDir:String, expected:String, minimum:Float, maximum:Float):Void {
		Sys.putEnv("BEADSHX_FAKE_GIT_SLEEPS", sleeps);
		final start = TimePkg.now();
		final actual = RedirectSource.canonicalBeadsDir(beadsDir);
		final elapsed = -TimePkg.until(start).seconds();
		if (actual != expected)
			throw '$name: expected $expected, received $actual';
		if (elapsed < minimum || elapsed >= maximum)
			throw '$name: took $elapsed seconds, expected $minimum to $maximum';
		checks++;
	}
}
