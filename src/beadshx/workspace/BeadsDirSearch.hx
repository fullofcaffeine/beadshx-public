package beadshx.workspace;

import beadshx.config.ConfigProbes;
import beadshx.config.LayeredConfig;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.workspace.WorkspaceConfigFile.databasePath;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;
import beadshx.workspace.WorkspaceConfigFile.readConfigFile;
import beadshx.workspace.WorkspaceConfigFile.supportedBackend;

/**
	Upstream internal/beads's search for the `.beads` directory and its
	database (internal/beads/beads.go), without the warnings that its
	FollowRedirect prints.

	Why: every command starts from the workspace that FindBeadsDir finds from
	the current directory, or FindBeadsDirFrom from a -C directory, and from
	the database that FindDatabasePath finds in it. Both follow redirects and
	know Git worktrees and jj workspaces.
	What: findBeadsDir, findBeadsDirFrom and findDatabasePath, with upstream's
	order of candidates and fallbacks. RedirectLookups prints the redirect
	warnings where upstream's own lookups run, so these lookups print nothing.
	How: file-system reads through RedirectSource, the Git context through
	GitContext, and `git -C` for a -C directory under upstream's 5-second
	deadline. Nothing here writes.
**/
@:goNative
final class BeadsDirSearch {
	/**
		Upstream FindBeadsDir (beads.go:757-994): BEADS_DIR's directory after
		its redirect when that has project files; else the walk from the
		current directory up to, but not into, the repository root (the
		worktree root of a linked worktree, the secondary workspace root of a
		jj secondary workspace); then a linked worktree's redirect, its own
		database, and the main checkout's `.beads`, or a jj secondary
		workspace's own database and the primary's `.beads`; then the walk from
		that root up to the repository root, or the main one. "" for none.
	**/
	public static function findBeadsDir():String {
		final variable = environmentValue("BEADS_DIR");
		if (variable != "") {
			final followed = RedirectSource.followRedirect(RedirectSource.canonicalBeadsDir(variable));
			if (RedirectSource.isDirectory(followed) && RedirectSource.hasBeadsProjectFiles(followed))
				return followed;
		}
		final currentDirectory = Sys.getCwd();
		if (currentDirectory == "")
			return "";
		final gitRoot = GitContext.repositoryRoot();
		final worktree = GitContext.isWorktree();
		// Git reports the primary workspace's root inside a jj secondary workspace, which is no worktree.
		final secondaryRoot = worktree ? null : GitContext.jjSecondaryWorkspaceRoot();
		final jjSecondary = secondaryRoot != null;
		final jjSecondaryRoot = secondaryRoot == null ? "" : secondaryRoot;
		final walkBoundary = worktree ? GitContext.repositoryRoot() : (jjSecondary ? jjSecondaryRoot : gitRoot);
		final boundary = walkBoundary == "" ? "" : RedirectSource.canonicalizePath(walkBoundary);
		var directory = RedirectSource.canonicalizePath(currentDirectory);
		while (directory != "/" && directory != ".") {
			if (boundary != "" && directory == boundary)
				break;
			final found = projectBeadsDir(directory);
			if (found != "")
				return found;
			final parent = FilepathPkg.dir(directory);
			if (parent == directory)
				break;
			directory = parent;
		}

		var mainRoot = "";
		if (worktree) {
			final redirected = worktreeRedirectTarget();
			if (redirected != "" && RedirectSource.isDirectory(redirected) && RedirectSource.hasBeadsProjectFiles(redirected))
				return redirected;
			final worktreeRoot = GitContext.repositoryRoot();
			if (worktreeRoot != "") {
				final own = ownDatabaseBeadsDir(FilepathPkg.join(worktreeRoot, ".beads"), worktreeFallbackBeadsDir());
				if (own != "")
					return own;
			}
			final fallback = worktreeFallbackBeadsDir();
			if (fallback != "" && RedirectSource.isDirectory(fallback)) {
				final followed = RedirectSource.followRedirect(fallback);
				if (RedirectSource.hasBeadsProjectFiles(followed))
					return followed;
			}
			final main = GitContext.mainRepositoryRoot();
			mainRoot = main == null ? "" : main;
		} else if (jjSecondary) {
			final found = GitContext.jjPrimaryWorkspaceRoot();
			final primary = found == null ? "" : found;
			final primaryBeadsDir = primary == "" ? "" : FilepathPkg.join(primary, ".beads");
			if (jjSecondaryRoot != "") {
				final own = ownDatabaseBeadsDir(FilepathPkg.join(jjSecondaryRoot, ".beads"), primaryBeadsDir);
				if (own != "")
					return own;
			}
			if (primaryBeadsDir != "") {
				if (RedirectSource.isDirectory(primaryBeadsDir)) {
					final followed = RedirectSource.followRedirect(primaryBeadsDir);
					if (RedirectSource.hasBeadsProjectFiles(followed))
						return followed;
				}
				mainRoot = primary;
			}
		}

		if (walkBoundary != "") {
			final extendedRoot = (worktree || jjSecondary) && mainRoot != "" ? mainRoot : gitRoot;
			final extended = extendedRoot == "" ? "" : RedirectSource.canonicalizePath(extendedRoot);
			var directory = boundary;
			while (directory != "/" && directory != ".") {
				final found = projectBeadsDir(directory);
				if (found != "")
					return found;
				if (extended != "" && directory == extended)
					break;
				final parent = FilepathPkg.dir(directory);
				if (parent == directory)
					break;
				directory = parent;
			}
		}
		return "";
	}

	/**
		Upstream FindBeadsDirFrom (beads.go:589-673): the walk from `start` up
		to the file-system root, which skips a worktree root's or jj secondary
		workspace root's `.beads` without a database of its own when the main
		checkout or the primary workspace has one; then the main checkout's
		`.beads`; then the primary workspace's. "" for none or when `start` is
		no directory.
	**/
	public static function findBeadsDirFrom(start:String):String {
		if (start == "" || !RedirectSource.isDirectory(start))
			return "";
		final startDirectory = RedirectSource.canonicalizePath(start);
		final topLevel = gitOutput(startDirectory, ["rev-parse", "--show-toplevel"]);
		final repositoryRoot = topLevel == null ? "" : RedirectSource.canonicalizePath(topLevel);

		var jjSecondaryRoot = "";
		var jjPrimaryBeadsDir = "";
		var jjPrimaryHasDatabase = false;
		final secondary = GitContext.jjSecondaryWorkspaceRootFrom(startDirectory);
		if (secondary != null) {
			jjSecondaryRoot = RedirectSource.canonicalizePath(secondary);
			final primary = GitContext.jjPrimaryWorkspaceRootFrom(startDirectory);
			if (primary != null && primary != "") {
				final primaryBeadsDir = FilepathPkg.join(primary, ".beads");
				if (RedirectSource.isDirectory(primaryBeadsDir)) {
					final followed = RedirectSource.followRedirect(primaryBeadsDir);
					if (RedirectSource.hasBeadsProjectFiles(followed)) {
						jjPrimaryBeadsDir = followed;
						jjPrimaryHasDatabase = hasBeadsDatabase(followed);
					}
				}
			}
		}

		final fallback = repositoryRoot == "" ? "" : worktreeFallbackBeadsDirForRepository(repositoryRoot);
		final fallbackHasDatabase = fallback != ""
			&& RedirectSource.isDirectory(fallback)
			&& hasBeadsDatabase(RedirectSource.followRedirect(fallback));

		var directory = startDirectory;
		while (directory != "/" && directory != ".") {
			final candidate = FilepathPkg.join(directory, ".beads");
			if (RedirectSource.isDirectory(candidate)) {
				final followed = RedirectSource.followRedirect(candidate);
				final worktreeRoot = repositoryRoot != "" && RedirectSource.samePath(directory, repositoryRoot);
				final jjSecondaryWorkspace = jjSecondaryRoot != "" && RedirectSource.samePath(directory, jjSecondaryRoot);
				// A checkout root's tracked .beads without the ignored database gives way to the shared one.
				final inherited = (worktreeRoot && fallbackHasDatabase || jjSecondaryWorkspace && jjPrimaryHasDatabase)
					&& !hasBeadsDatabase(followed);
				if (!inherited && RedirectSource.hasBeadsProjectFiles(followed))
					return followed;
			}
			final parent = FilepathPkg.dir(directory);
			if (parent == directory)
				break;
			directory = parent;
		}

		if (fallback != "" && RedirectSource.isDirectory(fallback)) {
			final followed = RedirectSource.followRedirect(fallback);
			if (RedirectSource.hasBeadsProjectFiles(followed))
				return followed;
		}
		return jjPrimaryBeadsDir;
	}

	/**
		Upstream FindDatabasePath (beads.go:545-585) while BEADS_DIR names
		`beadsDir`, as upstream's pre-run sets it for the selected workspace:
		the database that findDatabaseInBeadsDir finds in `beadsDir` after its
		redirect, or "". `config` is the layered configuration that upstream's
		IsDoltServerMode reads for the same BEADS_DIR.
	**/
	public static function findDatabasePath(beadsDir:String, config:LayeredConfig):String {
		return findDatabaseInBeadsDir(RedirectSource.followRedirect(RedirectSource.canonicalBeadsDir(beadsDir)), config);
	}

	/**
		Upstream findDatabaseInBeadsDir (beads.go:474-527): with metadata.json,
		or a legacy config.json, nothing for a configuration that does not load
		or a backend other than Dolt; the configured database path in server
		mode, whether or not it exists; else `embeddeddolt` or the configured
		path when it is a directory. Without either file, `embeddeddolt` or
		`dolt` when it is a directory. "" for none.

		Upstream reads the file with configfile.Load, which rewrites a legacy
		config.json as metadata.json. This read leaves it in place: discovery
		never writes, and it reaches this only for a directory whose legacy
		file the command refuses later (see GoWorkspace.hasOnlyLegacyConfig).
	**/
	static function findDatabaseInBeadsDir(beadsDir:String, config:LayeredConfig):String {
		switch readConfigFile(beadsDir) {
			case ConfigFileUnreadable:
				return "";
			case ConfigFileFields(fields):
				if (!supportedBackend(fields))
					return "";
				if (doltServerMode(fields, config))
					return databasePath(fields, beadsDir);
				final embedded = FilepathPkg.join(beadsDir, "embeddeddolt");
				if (RedirectSource.isDirectory(embedded))
					return embedded;
				final configured = databasePath(fields, beadsDir);
				if (RedirectSource.isDirectory(configured))
					return configured;
			case ConfigFileAbsent:
		}
		for (name in ["embeddeddolt", "dolt"]) {
			final path = FilepathPkg.join(beadsDir, name);
			if (RedirectSource.isDirectory(path))
				return path;
		}
		return "";
	}

	/**
		Upstream hasBeadsDatabase: a `dolt` or `embeddeddolt` directory, or a
		database file. Unlike hasBeadsProjectFiles, metadata.json and
		config.yaml alone, which a checkout can carry, do not count.
	**/
	public static function hasBeadsDatabase(beadsDir:String):Bool {
		return RedirectSource.isDirectory(FilepathPkg.join(beadsDir, "dolt"))
			|| RedirectSource.isDirectory(FilepathPkg.join(beadsDir, "embeddeddolt"))
			|| RedirectSource.hasDatabaseFile(beadsDir);
	}

	/** The `.beads` of `directory` after its redirect when that has project files, else "". */
	static function projectBeadsDir(directory:String):String {
		final candidate = FilepathPkg.join(directory, ".beads");
		if (!RedirectSource.isDirectory(candidate))
			return "";
		final followed = RedirectSource.followRedirect(candidate);
		return RedirectSource.hasBeadsProjectFiles(followed) ? followed : "";
	}

	/**
		FindBeadsDir's step for a checkout root's own `.beads` (worktree step
		3b, jj step 3'b): `beadsDir` when it holds a database, or when it has
		project files and the shared `.beads` (`sharedBeadsDir`, "" for none)
		has no database after its redirect. "" otherwise.
	**/
	static function ownDatabaseBeadsDir(beadsDir:String, sharedBeadsDir:String):String {
		if (!RedirectSource.isDirectory(beadsDir))
			return "";
		if (hasBeadsDatabase(beadsDir))
			return beadsDir;
		final sharedHasDatabase = sharedBeadsDir != ""
			&& RedirectSource.isDirectory(sharedBeadsDir)
			&& hasBeadsDatabase(RedirectSource.followRedirect(sharedBeadsDir));
		return !sharedHasDatabase && RedirectSource.hasBeadsProjectFiles(beadsDir) ? beadsDir : "";
	}

	/**
		Upstream worktreeRedirectTarget: in a linked worktree whose root's
		`.beads` has a redirect file, what FollowRedirect returns for it, which
		is that `.beads` itself when the target is not accepted; else "".
	**/
	static function worktreeRedirectTarget():String {
		if (!GitContext.isWorktree())
			return "";
		final root = GitContext.repositoryRoot();
		if (root == "")
			return "";
		final beadsDir = FilepathPkg.join(root, ".beads");
		return ConfigProbes.statSucceeds(FilepathPkg.join(beadsDir, "redirect")) ? RedirectSource.followRedirect(beadsDir) : "";
	}

	/** Upstream GetWorktreeFallbackBeadsDir: the `.beads` beside the main checkout's Git directory, in a linked worktree; else "". */
	static function worktreeFallbackBeadsDir():String {
		if (!GitContext.isWorktree())
			return "";
		final common = GitContext.commonDirectory();
		return common == null || common == "" ? "" : sharedBeadsDir(RedirectSource.canonicalizePath(common));
	}

	/**
		Upstream worktreeFallbackBeadsDirForRepo: the `.beads` beside the main
		checkout's Git directory when `git -C <repository> rev-parse` names a
		Git directory other than the common one; else "".
	**/
	static function worktreeFallbackBeadsDirForRepository(repository:String):String {
		final result = ExecPkg.command("git", "-C", repository, "rev-parse", "--git-dir", "--git-common-dir").output();
		if (result.value2 != null)
			return "";
		final lines = goTrimSpace(BytesPkg.newBuffer(result.value1).stringValue()).split("\n");
		if (lines.length < 2)
			return "";
		final gitDirectory = repositoryPath(repository, goTrimSpace(lines[0]));
		final common = repositoryPath(repository, goTrimSpace(lines[1]));
		if (gitDirectory == "" || common == "" || RedirectSource.samePath(gitDirectory, common))
			return "";
		return sharedBeadsDir(common);
	}

	/** The `.beads` that a common Git directory shares: beside a `.git` directory, else inside a bare one. */
	static function sharedBeadsDir(common:String):String {
		return FilepathPkg.base(common) == ".git" ? FilepathPkg.join(FilepathPkg.dir(common), ".beads") : FilepathPkg.join(common, ".beads");
	}

	/** Upstream gitPathForRepo: `path` relative to `repository`, made canonical; "" for "". */
	static function repositoryPath(repository:String, path:String):String {
		if (path == "")
			return "";
		return RedirectSource.canonicalizePath(FilepathPkg.isAbs(path) ? path : FilepathPkg.join(repository, path));
	}

	/**
		Upstream gitOutput: `git -C <directory> <arguments>` under a 5-second
		deadline, its standard output without surrounding white space, or null
		when it fails.
	**/
	static function gitOutput(directory:String, arguments:Array<String>):Null<String> {
		final deadline = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final result = ExecPkg.commandContext(deadline.context, "git", ...["-C", directory].concat(arguments)).output();
		deadline.cancel();
		return result.value2 != null ? null : goTrimSpace(BytesPkg.newBuffer(result.value1).stringValue());
	}

	static function environmentValue(name:String):String {
		final value = Sys.getEnv(name);
		return value == null ? "" : value;
	}
}
