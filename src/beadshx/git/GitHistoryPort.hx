package beadshx.git;

/**
	The Git history that `bd orphans` matches, as upstream
	doctor.FindOrphanedIssues (cmd/bd/doctor/git.go:865-903) reads it: the
	repository check first, the issue reads next, and the log last.
**/
interface GitHistoryPort {
	/**
		Starts upstream's deadline and runs `git rev-parse --git-dir` in
		`directory`. Null when that fails: upstream then reports no orphans
		without a store call or a log read.
	**/
	function openRepository(directory:String):Null<GitRepositoryHistory>;
}
