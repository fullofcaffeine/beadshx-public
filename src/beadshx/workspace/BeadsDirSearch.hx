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

/** What findBeadsDirFrom reads from Git for a -C directory (see BeadsDirSearch.startRepository). */
private typedef StartRepository = {
	/** The repository root, canonical; "" outside a repository. */
	final root:String;

	/** The `.beads` beside the main checkout's Git directory when the root is a linked worktree; else "". */
	final fallback:String;
}

/**
	Upstream internal/beads's search for the `.beads` directory and its
	database (internal/beads/beads.go).

	Why: every command starts from the workspace that FindBeadsDir finds from
	the current directory, or FindBeadsDirFrom from a -C directory, and from
	the database that FindDatabasePath finds in it. Both follow redirects and
	know Git worktrees and jj workspaces.
	What: findBeadsDir, findBeadsDirFrom, findDatabasePath and
	findDatabaseInTree, with upstream's order of candidates and fallbacks.
	Each search takes the FollowRedirect that it runs at each of upstream's
	calls: discovery passes RedirectSource.followRedirect, which prints
	nothing, and RedirectLookups passes its `follow`, which prints upstream's
	warnings where upstream's own lookups run.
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
		return findBeadsDirFollowing(environmentValue("BEADS_DIR"), RedirectSource.reusedCanonicalBeadsDir, RedirectSource.followRedirect);
	}

	/**
		findBeadsDir with BEADS_DIR as `beadsDirVariable`, canonicalizeBeadsDirPath
		as `canonical` and FollowRedirect as `follow`.
	**/
	public static function findBeadsDirFollowing(beadsDirVariable:String, canonical:String->String, follow:String->String):String {
		final variable = beadsDirVariable;
		if (variable != "") {
			final followed = follow(canonical(variable));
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
			final found = projectBeadsDir(directory, follow);
			if (found != "")
				return found;
			final parent = FilepathPkg.dir(directory);
			if (parent == directory)
				break;
			directory = parent;
		}

		var mainRoot = "";
		if (worktree) {
			final redirected = worktreeRedirectTarget(follow);
			if (redirected != "" && RedirectSource.isDirectory(redirected) && RedirectSource.hasBeadsProjectFiles(redirected))
				return redirected;
			final worktreeRoot = GitContext.repositoryRoot();
			if (worktreeRoot != "") {
				final own = ownDatabaseBeadsDir(FilepathPkg.join(worktreeRoot, ".beads"), worktreeFallbackBeadsDir(), follow);
				if (own != "")
					return own;
			}
			final fallback = worktreeFallbackBeadsDir();
			if (fallback != "" && RedirectSource.isDirectory(fallback)) {
				final followed = follow(fallback);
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
				final own = ownDatabaseBeadsDir(FilepathPkg.join(jjSecondaryRoot, ".beads"), primaryBeadsDir, follow);
				if (own != "")
					return own;
			}
			if (primaryBeadsDir != "") {
				if (RedirectSource.isDirectory(primaryBeadsDir)) {
					final followed = follow(primaryBeadsDir);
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
				final found = projectBeadsDir(directory, follow);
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
		return findBeadsDirFromFollowing(start, RedirectSource.followRedirect);
	}

	/** findBeadsDirFrom with FollowRedirect as `follow`. */
	public static function findBeadsDirFromFollowing(start:String, follow:String->String):String {
		if (start == "" || !RedirectSource.isDirectory(start))
			return "";
		final startDirectory = RedirectSource.canonicalizePath(start);
		final repository = startRepository(startDirectory);
		final repositoryRoot = repository.root;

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
					final followed = follow(primaryBeadsDir);
					if (RedirectSource.hasBeadsProjectFiles(followed)) {
						jjPrimaryBeadsDir = followed;
						jjPrimaryHasDatabase = hasBeadsDatabase(followed);
					}
				}
			}
		}

		final fallback = repository.fallback;
		final fallbackHasDatabase = fallback != "" && RedirectSource.isDirectory(fallback) && hasBeadsDatabase(follow(fallback));

		var directory = startDirectory;
		while (directory != "/" && directory != ".") {
			final candidate = FilepathPkg.join(directory, ".beads");
			if (RedirectSource.isDirectory(candidate)) {
				final followed = follow(candidate);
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
			final followed = follow(fallback);
			if (RedirectSource.hasBeadsProjectFiles(followed))
				return followed;
		}
		return jjPrimaryBeadsDir;
	}

	/**
		Upstream findDatabaseInTree (beads.go:1122-1270), which FindDatabasePath
		runs without BEADS_DIR and BEADS_DB: the current directory's `.beads`,
		unless that is a worktree root or a jj secondary workspace root; in a
		linked worktree its redirect, its own database and the main checkout's
		`.beads`; in a jj secondary workspace its own database and the
		primary's `.beads`; then each `.beads` from the current directory up
		to the repository root, or the main or primary workspace root. Each
		candidate after its redirect goes to `findDatabase`, upstream's
		findDatabaseInBeadsDir, and the first database path that it returns
		ends the search. "" for none.
	**/
	public static function findDatabaseInTree(follow:String->String, findDatabase:String->String):String {
		final currentDirectory = Sys.getCwd();
		if (currentDirectory == "")
			return "";
		var directory = RedirectSource.canonicalizePath(currentDirectory);
		final worktree = GitContext.isWorktree();
		final secondaryRoot = worktree ? null : GitContext.jjSecondaryWorkspaceRoot();
		final jjSecondary = secondaryRoot != null;
		final jjSecondaryRoot = secondaryRoot == null ? "" : secondaryRoot;
		final checkoutRoot = (worktree && directory == RedirectSource.canonicalizePath(GitContext.repositoryRoot()))
			|| (jjSecondary && directory == RedirectSource.canonicalizePath(jjSecondaryRoot));
		if (!checkoutRoot) {
			final own = FilepathPkg.join(directory, ".beads");
			if (RedirectSource.isDirectory(own)) {
				final found = findDatabase(follow(own));
				if (found != "")
					return found;
			}
		}

		var mainRoot = "";
		if (worktree) {
			final redirected = worktreeRedirectTarget(follow);
			if (redirected != "") {
				final found = findDatabase(redirected);
				if (found != "")
					return found;
			}
			final worktreeRoot = GitContext.repositoryRoot();
			if (worktreeRoot != "") {
				final own = FilepathPkg.join(worktreeRoot, ".beads");
				if (RedirectSource.isDirectory(own) && hasBeadsDatabase(own)) {
					final found = findDatabase(own);
					if (found != "")
						return found;
				}
			}
			final fallback = worktreeFallbackBeadsDir();
			if (fallback != "" && RedirectSource.isDirectory(fallback)) {
				final found = findDatabase(follow(fallback));
				if (found != "")
					return found;
			}
			final main = GitContext.mainRepositoryRoot();
			mainRoot = main == null ? "" : main;
		} else if (jjSecondary) {
			final found = GitContext.jjPrimaryWorkspaceRoot();
			final primary = found == null ? "" : found;
			if (jjSecondaryRoot != "") {
				final own = FilepathPkg.join(jjSecondaryRoot, ".beads");
				if (RedirectSource.isDirectory(own) && hasBeadsDatabase(own)) {
					final found = findDatabase(own);
					if (found != "")
						return found;
				}
			}
			if (primary != "") {
				final primaryBeadsDir = FilepathPkg.join(primary, ".beads");
				if (RedirectSource.isDirectory(primaryBeadsDir)) {
					final found = findDatabase(follow(primaryBeadsDir));
					if (found != "")
						return found;
				}
				mainRoot = primary;
			}
		}

		final root = (worktree || jjSecondary) && mainRoot != "" ? mainRoot : GitContext.repositoryRoot();
		final boundary = root == "" ? "" : RedirectSource.canonicalizePath(root);
		while (true) {
			final candidate = FilepathPkg.join(directory, ".beads");
			if (RedirectSource.isDirectory(candidate)) {
				final found = findDatabase(follow(candidate));
				if (found != "")
					return found;
			}
			final parent = FilepathPkg.dir(directory);
			if (parent == directory || (boundary != "" && directory == boundary))
				return "";
			directory = parent;
		}
	}

	/**
		Upstream FindDatabasePath (beads.go:545-585) while BEADS_DIR names
		`beadsDir`, as upstream's pre-run sets it for the selected workspace:
		the database that findDatabaseInBeadsDir finds in `beadsDir` after its
		redirect, or "". `config` is the layered configuration that upstream's
		IsDoltServerMode reads for the same BEADS_DIR.
	**/
	public static function findDatabasePath(beadsDir:String, config:LayeredConfig):String {
		return findDatabaseInBeadsDir(RedirectSource.followRedirect(RedirectSource.reusedCanonicalBeadsDir(beadsDir)), config);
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

	/**
		What findBeadsDirFrom asks Git about `startDirectory`: the repository
		root that `git rev-parse --show-toplevel` names there, canonical, and
		that repository's worktree fallback (see
		worktreeFallbackBeadsDirForRepository); "" for none. Discovery and
		RedirectLookups both search from a -C directory, so the answers are
		kept for each directory.
	**/
	static function startRepository(startDirectory:String):StartRepository {
		final known = startRepositories.get(startDirectory);
		if (known != null)
			return known;
		final topLevel = gitOutput(startDirectory, ["rev-parse", "--show-toplevel"]);
		final root = topLevel == null ? "" : RedirectSource.canonicalizePath(topLevel);
		final repository:StartRepository = {root: root, fallback: root == "" ? "" : worktreeFallbackBeadsDirForRepository(root)};
		startRepositories.set(startDirectory, repository);
		return repository;
	}

	static final startRepositories = new Map<String, StartRepository>();

	/** The `.beads` of `directory` after its redirect when that has project files, else "". */
	static function projectBeadsDir(directory:String, follow:String->String):String {
		final candidate = FilepathPkg.join(directory, ".beads");
		if (!RedirectSource.isDirectory(candidate))
			return "";
		final followed = follow(candidate);
		return RedirectSource.hasBeadsProjectFiles(followed) ? followed : "";
	}

	/**
		FindBeadsDir's step for a checkout root's own `.beads` (worktree step
		3b, jj step 3'b): `beadsDir` when it holds a database, or when it has
		project files and the shared `.beads` (`sharedBeadsDir`, "" for none)
		has no database after its redirect. "" otherwise.
	**/
	static function ownDatabaseBeadsDir(beadsDir:String, sharedBeadsDir:String, follow:String->String):String {
		if (!RedirectSource.isDirectory(beadsDir))
			return "";
		if (hasBeadsDatabase(beadsDir))
			return beadsDir;
		final sharedHasDatabase = sharedBeadsDir != ""
			&& RedirectSource.isDirectory(sharedBeadsDir)
			&& hasBeadsDatabase(follow(sharedBeadsDir));
		return !sharedHasDatabase && RedirectSource.hasBeadsProjectFiles(beadsDir) ? beadsDir : "";
	}

	/**
		Upstream worktreeRedirectTarget: in a linked worktree whose root's
		`.beads` has a redirect file, what FollowRedirect returns for it, which
		is that `.beads` itself when the target is not accepted; else "".
	**/
	static function worktreeRedirectTarget(follow:String->String):String {
		if (!GitContext.isWorktree())
			return "";
		final root = GitContext.repositoryRoot();
		if (root == "")
			return "";
		final beadsDir = FilepathPkg.join(root, ".beads");
		return ConfigProbes.statSucceeds(FilepathPkg.join(beadsDir, "redirect")) ? follow(beadsDir) : "";
	}

	/** Upstream GetWorktreeFallbackBeadsDir: the `.beads` beside the main checkout's Git directory, in a linked worktree; else "". */
	public static function worktreeFallbackBeadsDir():String {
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
	public static function worktreeFallbackBeadsDirForRepository(repository:String):String {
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
		Upstream gitOutput (beads.go:284-293): `git -C <directory> <arguments>`
		under a 5-second deadline, its standard output without surrounding
		white space, or null when it fails or outlives the deadline.
	**/
	public static function gitOutput(directory:String, arguments:Array<String>):Null<String> {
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
