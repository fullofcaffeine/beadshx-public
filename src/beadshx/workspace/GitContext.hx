package beadshx.workspace;

import beadshx.config.ConfigProbes;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.store.CustomConfig.goTrimSpace;

/** What upstream initGitContext keeps for the current directory's repository. */
private typedef GitContextValues = {
	/** `--git-common-dir`, made absolute. */
	final commonDirectory:String;

	/** `--show-toplevel` with its symbolic links resolved and, on macOS, its stored letter case. */
	final repositoryRoot:String;

	/** Whether `--git-dir` and `--git-common-dir` differ: a linked worktree. */
	final worktree:Bool;
}

/**
	Upstream internal/git's repository context (internal/git/gitdir.go), which
	workspace discovery reads.

	Why: FindBeadsDir bounds its walk at the repository root and falls back to
	a linked worktree's main checkout or a jj secondary workspace's primary
	one. Upstream asks Git once per process and keeps the answer.
	What: the repository root, the common Git directory, whether the current
	directory is in a linked worktree, the main repository root, and the jj
	workspace roots of a directory. How: one `git rev-parse --git-dir
	--git-common-dir --show-toplevel` in the current directory, read once per
	process (upstream's sync.Once), and `realpath` for the letter case on macOS,
	as upstream canonicalizeCase runs it. Upstream's ResetCaches is `reset`.
**/
@:goNative
final class GitContext {
	static var loaded = false;
	static var values:Null<GitContextValues> = null;

	/** Upstream ResetCaches: the next call asks Git again, for a process that changed its directory. */
	public static function reset():Void {
		loaded = false;
		values = null;
	}

	/** Upstream IsWorktree: false outside a repository. */
	public static function isWorktree():Bool {
		final context = current();
		return context != null && context.worktree;
	}

	/** Upstream GetRepoRoot: "" outside a repository. */
	public static function repositoryRoot():String {
		final context = current();
		return context == null ? "" : context.repositoryRoot;
	}

	/** Upstream GetGitCommonDir: null outside a repository. */
	public static function commonDirectory():Null<String> {
		final context = current();
		return context == null ? null : context.commonDirectory;
	}

	/** Upstream GetMainRepoRoot: the directory above the common Git directory in a linked worktree, else the root; null outside a repository. */
	public static function mainRepositoryRoot():Null<String> {
		final context = current();
		if (context == null)
			return null;
		return context.worktree ? FilepathPkg.dir(context.commonDirectory) : context.repositoryRoot;
	}

	/** Upstream JJSecondaryWorkspaceRoot: JJSecondaryWorkspaceRootFrom for the current directory. */
	public static function jjSecondaryWorkspaceRoot():Null<String> {
		final directory = Sys.getCwd();
		return directory == "" ? null : jjSecondaryWorkspaceRootFrom(directory);
	}

	/**
		Upstream JJSecondaryWorkspaceRootFrom: the jj workspace root above
		`start` when its `.jj/repo` is a file, which points at the primary
		workspace's repository; null otherwise.
	**/
	public static function jjSecondaryWorkspaceRootFrom(start:String):Null<String> {
		final root = jujutsuRootFrom(start);
		if (root == null)
			return null;
		final information = OsPkg.stat(FilepathPkg.join(root, ".jj", "repo"));
		final found = information.value1;
		return information.value2 != null || found == null || found.isDir() ? null : root;
	}

	/** Upstream GetJJPrimaryWorkspaceRoot: GetJJPrimaryWorkspaceRootFrom for the current directory. */
	public static function jjPrimaryWorkspaceRoot():Null<String> {
		final directory = Sys.getCwd();
		return directory == "" ? null : jjPrimaryWorkspaceRootFrom(directory);
	}

	/**
		Upstream GetJJPrimaryWorkspaceRootFrom: the primary workspace root that
		the secondary workspace's `.jj/repo` file names, two levels above the
		repository directory it holds (relative to `.jj` or absolute), with
		symbolic links resolved and the letter case canonical. Null when the
		file cannot be read or is blank.
	**/
	public static function jjPrimaryWorkspaceRootFrom(start:String):Null<String> {
		final root = jujutsuRootFrom(start);
		if (root == null)
			return null;
		final content = OsPkg.readFile(FilepathPkg.join(root, ".jj", "repo"));
		if (content.value2 != null)
			return null;
		final target = goTrimSpace(BytesPkg.newBuffer(content.value1).stringValue());
		if (target == "")
			return null;
		final repositoryFile = FilepathPkg.abs(FilepathPkg.isAbs(target) ? target : FilepathPkg.join(root, ".jj", target));
		if (repositoryFile.value2 != null)
			return null;
		var primaryRoot = FilepathPkg.dir(FilepathPkg.dir(repositoryFile.value1));
		final resolved = FilepathPkg.evalSymlinks(primaryRoot);
		if (resolved.value2 == null)
			primaryRoot = resolved.value1;
		final canonical = canonicalizeCase(primaryRoot);
		return canonical != "" ? canonical : primaryRoot;
	}

	/**
		Upstream getJujutsuRootFrom: the first directory from `start` upward
		that holds a `.jj` directory. The walk stops at a directory that holds
		`.git` without `.jj`, so a Git repository inside a jj workspace has no
		jj root. Null for none.
	**/
	static function jujutsuRootFrom(start:String):Null<String> {
		final absolute = FilepathPkg.abs(start);
		if (absolute.value2 != null)
			return null;
		var directory = absolute.value1;
		while (true) {
			if (RedirectSource.isDirectory(FilepathPkg.join(directory, ".jj")))
				return directory;
			if (ConfigProbes.statSucceeds(FilepathPkg.join(directory, ".git")))
				return null;
			final parent = FilepathPkg.dir(directory);
			if (parent == directory)
				return null;
			directory = parent;
		}
	}

	/**
		Upstream canonicalizeCase: on macOS, the stored letter case that
		`realpath` prints for `path`; "" elsewhere or when `realpath` fails.
	**/
	public static function canonicalizeCase(path:String):String {
		if (Sys.systemName() != "Mac")
			return "";
		final result = ExecPkg.command("realpath", path).output();
		return result.value2 != null ? "" : goTrimSpace(BytesPkg.newBuffer(result.value1).stringValue());
	}

	static function current():Null<GitContextValues> {
		if (!loaded) {
			loaded = true;
			values = load();
		}
		return values;
	}

	/** Upstream initGitContext; null for its error, such as a directory outside a repository. */
	static function load():Null<GitContextValues> {
		final result = ExecPkg.command("git", "rev-parse", "--git-dir", "--git-common-dir", "--show-toplevel").output();
		if (result.value2 != null)
			return null;
		final lines = goTrimSpace(BytesPkg.newBuffer(result.value1).stringValue()).split("\n");
		if (lines.length < 3)
			return null;
		final common = FilepathPkg.abs(goTrimSpace(lines[1]));
		if (common.value2 != null)
			return null;
		final gitDirectory = FilepathPkg.abs(goTrimSpace(lines[0]));
		if (gitDirectory.value2 != null)
			return null;
		var root = normalizePath(goTrimSpace(lines[2]));
		final resolved = FilepathPkg.evalSymlinks(root);
		if (resolved.value2 == null)
			root = resolved.value1;
		final canonical = canonicalizeCase(root);
		if (canonical != "")
			root = canonical;
		return {
			commonDirectory: common.value1,
			repositoryRoot: root,
			worktree: gitDirectory.value1 != common.value1
		};
	}

	/** Upstream NormalizePath: Git's `/c/...` and `C:/...` forms in native form on Windows; unchanged elsewhere. */
	static function normalizePath(path:String):String {
		if (Sys.systemName() != "Windows")
			return path;
		if (path.length >= 3 && path.charAt(0) == "/" && path.charAt(2) == "/")
			return path.charAt(1).toUpperCase() + ":" + StringTools.replace(path.substr(2), "/", "\\");
		return StringTools.replace(path, "/", "\\");
	}
}
