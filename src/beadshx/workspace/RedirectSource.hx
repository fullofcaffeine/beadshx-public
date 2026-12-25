package beadshx.workspace;

import beadshx.config.ConfigProbes;
import beadshx.config.ConfigValidate.PathStat;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.strings.StringsPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.workspace.KernelPaths;
import sys.FileSystem;
import sys.io.File;

/** Upstream beads.GetRedirectInfo's answer, as its pre-run reads it before it follows a redirect. */
enum RedirectSourceLookup {
	/** `localDir` holds a redirect that upstream follows, so its dolt_database names the database that upstream opens. */
	RedirectedFrom(localDir:String);

	/** No local `.beads` directory, or one without a redirect that upstream follows. */
	NotRedirected;
}

/** What a `.beads/redirect` file names, as upstream FollowRedirect reads it. */
enum RedirectTarget {
	/** No readable redirect file, or one that names nothing. */
	NoTarget;

	/** The target as upstream canonicalizes it (see RedirectSource.canonicalBeadsDir). */
	Target(path:String);
}

/**
	Upstream beads.GetRedirectInfo().LocalDir, the redirecting workspace whose
	dolt_database upstream's pre-run keeps (preserveRedirectSourceDatabase).

	Why: upstream does not take the redirecting workspace that discovery and
	`bd where` find. It looks first at the `.beads` directory of the Git
	repository root, also when -C or BEADS_DIR selects another workspace. Then
	it looks at BEADS_DIR, which -C sets, and only without one at the worktree
	fallbacks and the first `.beads` directory above the current directory.
	What: that directory when it holds a redirect that upstream follows.
	How: a port of GetRedirectInfo, checkRedirectInDir, findLocalBeadsDir and
	FollowRedirect, without their warnings, which RedirectLookups prints. Paths
	are canonical as upstream's are: on macOS each name has the case that the
	file system stores (see canonicalizePath).
**/
@:goNative
final class RedirectSource {
	/**
		`beadsDirVariable` is BEADS_DIR as upstream's pre-run sees it: the
		workspace that -C selects, which upstream writes to BEADS_DIR, or else
		the variable itself.
	**/
	public static function lookup(beadsDirVariable:String):RedirectSourceLookup {
		final root = GitContext.repositoryRoot();
		if (root != "") {
			// findLocalBdsDirInRepo: the repository's own .beads first, whatever BEADS_DIR says.
			final repositoryBeads = FilepathPkg.join(root, ".beads");
			if (isDirectory(repositoryBeads))
				switch checkRedirect(repositoryBeads) {
					case NotRedirected:
					case found:
						return found;
				}
		}
		return localRedirect(beadsDirVariable);
	}

	/**
		Upstream preserveRedirectSourceDatabase: the redirecting workspace's
		dolt_database goes to BEADS_DOLT_SERVER_DATABASE, which every later
		store open of the process reads in every store mode, the native
		facade's too (configfile GetDoltDatabase).
	**/
	public static function preserveSourceDatabase(database:String):Void {
		Sys.putEnv("BEADS_DOLT_SERVER_DATABASE", database);
	}

	/**
		Upstream where's findOriginalBeadsDir (cmd/bd/where.go:146-190), with
		BEADS_DIR bound to `boundBeadsDir`, and where's comparison with
		`beadsDir`, the workspace that `where` reports (:69-72): the `.beads`
		directory that redirected to it, or "".

		Why: the setups of `where` bind BEADS_DIR to the directory that its
		last lookup starts from. When that directory has a redirect of its
		own, which the lookup follows, upstream names that directory as the
		origin of the workspace that it reports.
		What: BEADS_DIR's directory when it has a redirect file, else the first
		`.beads` directory above the current directory when that one has one;
		"" when that directory is `beadsDir` itself. How: it only reads.
	**/
	public static function whereOrigin(boundBeadsDir:String, beadsDir:String):String {
		final bound = canonicalizePath(boundBeadsDir);
		if (ConfigProbes.statSucceeds(FilepathPkg.join(bound, "redirect")))
			return bound == beadsDir ? "" : bound;
		final directory = FilepathPkg.clean(Sys.getCwd());
		final resolved = FilepathPkg.evalSymlinks(directory);
		var current = resolved.value2 == null ? resolved.value1 : directory;
		while (current != "/" && current != ".") {
			final candidate = FilepathPkg.join(current, ".beads");
			if (isDirectory(candidate))
				return candidate != beadsDir && ConfigProbes.statSucceeds(FilepathPkg.join(candidate, "redirect")) ? candidate : "";
			final parent = FilepathPkg.dir(current);
			if (parent == current)
				break;
			current = parent;
		}
		return "";
	}

	/**
		Returns the nearest `.beads` directory at or above `startDir` without
		following `.beads/redirect`, or `""` when none exists.
	**/
	public static function nearestBeadsDirFrom(startDir:String):String {
		final cleaned = goTrimSpace(startDir);
		if (cleaned == "")
			return "";
		final abs = FilepathPkg.abs(cleaned);
		var current = FilepathPkg.clean(abs.value2 == null ? abs.value1 : cleaned);
		while (current != "" && current != "/" && current != ".") {
			final candidate = FilepathPkg.join(current, ".beads");
			if (isDirectory(candidate))
				return candidate;
			final parent = FilepathPkg.dir(current);
			if (parent == current)
				break;
			current = parent;
		}
		return "";
	}

	/** Upstream findLocalBeadsDir, then checkRedirectInDir on the directory it finds. */
	static function localRedirect(beadsDirVariable:String):RedirectSourceLookup {
		if (beadsDirVariable != "")
			return checkRedirect(reusedCanonicalBeadsDir(beadsDirVariable));
		final local = localBeadsDir();
		return local == "" ? NotRedirected : checkRedirect(local);
	}

	/**
		Upstream findLocalBeadsDir without BEADS_DIR: in a linked worktree its
		own `.beads` when that redirects or holds project files, else the
		`.beads` beside the main repository's Git directory; then the first
		`.beads` directory above the current directory, as os.Getwd names it.
		"" for none.
	**/
	public static function localBeadsDir():String {
		if (GitContext.isWorktree()) {
			final worktreeBeads = FilepathPkg.join(GitContext.repositoryRoot(), ".beads");
			if (ConfigProbes.statSucceeds(FilepathPkg.join(worktreeBeads, "redirect"))
				|| (isDirectory(worktreeBeads) && hasBeadsProjectFiles(worktreeBeads)))
				return worktreeBeads;
			final fallback = BeadsDirSearch.worktreeFallbackBeadsDir();
			if (fallback != "" && isDirectory(fallback))
				return fallback;
		}
		var current = FilepathPkg.clean(Sys.getCwd());
		while (current != "/" && current != ".") {
			final candidate = FilepathPkg.join(current, ".beads");
			if (isDirectory(candidate))
				return candidate;
			final parent = FilepathPkg.dir(current);
			if (parent == current)
				break;
			current = parent;
		}
		return "";
	}

	/** Upstream checkRedirectInDir: a redirect file whose target FollowRedirect accepts. */
	static function checkRedirect(beadsDir:String):RedirectSourceLookup {
		if (!ConfigProbes.statSucceeds(FilepathPkg.join(beadsDir, "redirect")))
			return NotRedirected;
		return followRedirect(beadsDir) == beadsDir ? NotRedirected : RedirectedFrom(beadsDir);
	}

	/**
		Upstream FollowRedirect without its warnings: the first line of the
		redirect file that is not empty or a comment, relative to the directory
		above `beadsDir`. It is `beadsDir` itself when that target is no
		directory or has no Beads project files. RedirectLookups.follow prints
		the warnings where upstream's steps print them. This build's own
		lookups follow redirects here, so the target takes the branch-worktree
		choice that a lookup already made (see reusedCanonicalBeadsDir).
	**/
	public static function followRedirect(beadsDir:String):String {
		return switch redirectTargetThrough(beadsDir, reusedCanonicalBeadsDir) {
			case NoTarget: beadsDir;
			case Target(target): isDirectory(target) && hasBeadsProjectFiles(target) ? target : beadsDir;
		};
	}

	/**
		The directory that upstream FollowRedirect returns for `beadsDir` when
		that is another directory: the target of its redirect file, which has
		project files. Null when FollowRedirect returns `beadsDir` itself.
	**/
	public static function followedTarget(beadsDir:String):Null<String> {
		final target = followRedirect(beadsDir);
		return target == beadsDir ? null : target;
	}

	/**
		The target of `beadsDir`'s redirect file, as upstream FollowRedirect
		reads it at one of its lookups: the first line that is not empty or a
		comment, relative to the directory above `beadsDir`, made canonical
		(see canonicalBeadsDir).
	**/
	public static function redirectTarget(beadsDir:String):RedirectTarget {
		return redirectTargetThrough(beadsDir, canonicalBeadsDir);
	}

	/** redirectTarget with `canonical` in place of canonicalBeadsDir. */
	static function redirectTargetThrough(beadsDir:String, canonical:String->String):RedirectTarget {
		final content:Null<String> = try File.getContent(FilepathPkg.join(beadsDir, "redirect")) catch (_:haxe.Exception) null;
		if (content == null)
			return NoTarget;
		var target = "";
		for (line in goTrimSpace(content).split("\n")) {
			final trimmed = goTrimSpace(line);
			if (trimmed != "" && !StringTools.startsWith(trimmed, "#")) {
				target = trimmed;
				break;
			}
		}
		if (target == "")
			return NoTarget;
		if (!FilepathPkg.isAbs(target))
			target = FilepathPkg.join(FilepathPkg.dir(beadsDir), target);
		return Target(canonical(target));
	}

	/**
		The branch-worktree choice (see stableBranchWorktreeBeadsDir) that Git
		last gave in this process for each canonical path.

		Why: each of upstream's lookups that canonicalizes a redirect target or
		a BEADS_DIR path makes the choice again (canonicalizeBeadsDirPath), with
		up to three git commands that each wait up to 5 seconds. This build also
		looks up the workspace where upstream does not, for example in its
		discovery, and such a lookup must not start more git commands than
		upstream. What: the branch worktree's `.beads` directory, or "" for
		none, by canonical path. How: canonicalBeadsDir, which upstream's
		lookups use, asks Git each time and keeps the answer;
		reusedCanonicalBeadsDir, for this build's own lookups, takes it. When
		this build's lookup comes first and asks Git itself, the next of
		upstream's lookups for that path takes that answer instead of asking
		(see unclaimedChoices). Git answers the same during one command,
		which changes no worktree.
	**/
	static final branchWorktreeChoices = new Map<String, String>();

	/** The paths of branchWorktreeChoices whose answer reusedCanonicalBeadsDir asked for, until one of upstream's lookups takes it. */
	static final unclaimedChoices = new Map<String, Bool>();

	/**
		Upstream canonicalizeBeadsDirPath (internal/beads/beads.go:205-211),
		which canonicalizes a BEADS_DIR path and a redirect target at each of
		upstream's lookups: the canonical path, or the `.beads` directory of a
		branch worktree that upstream prefers to it (see
		stableBranchWorktreeBeadsDir). It asks Git each time, as upstream does,
		and keeps the answer, unless a lookup of this build asked for the path
		first (see branchWorktreeChoices).
	**/
	public static function canonicalBeadsDir(path:String):String {
		final canonical = canonicalizePath(path);
		final known = branchWorktreeChoices.get(canonical);
		final stable = known != null && unclaimedChoices.remove(canonical) ? known : stableBranchWorktreeBeadsDir(canonical);
		branchWorktreeChoices.set(canonical, stable);
		return stable != "" ? stable : canonical;
	}

	/**
		canonicalBeadsDir for a lookup of this build that upstream does not
		make: the branch-worktree choice that Git last gave for the path in
		this process, so that the lookup starts no git command of its own.
		Only a path that no lookup has asked about yet asks Git, and the next
		of upstream's lookups for it then takes that answer.
	**/
	public static function reusedCanonicalBeadsDir(path:String):String {
		final canonical = canonicalizePath(path);
		final known = branchWorktreeChoices.get(canonical);
		if (known != null)
			return known != "" ? known : canonical;
		final stable = stableBranchWorktreeBeadsDir(canonical);
		branchWorktreeChoices.set(canonical, stable);
		unclaimedChoices.set(canonical, true);
		return stable != "" ? stable : canonical;
	}

	/**
		Upstream preferStableBranchWorktreeBeadsDir (internal/beads/beads.go:
		221-275): for the `.beads` directory of a detached commit worktree, the
		canonical `.beads` directory of a branch worktree of the same
		repository that has the same commit checked out; "" for none.

		Why: upstream prefers a stable branch checkout to a detached snapshot
		checkout, which the megarepo convention places under
		`refs/commits/<sha>`, so its lookups, its warnings and the dolt_database
		that it keeps name the branch worktree's directory.
		What: `beadsDir` must be named `.beads`, and the directory above it
		must have `/refs/commits/` in its path and a detached HEAD
		(`git rev-parse --abbrev-ref HEAD` prints `HEAD`). The candidates are
		the worktrees that `git worktree list --porcelain` lists that are not
		bare, not detached and on a branch, with the same HEAD commit, other
		than that directory (by upstream's PathsEqual). Of them upstream takes
		only the first, those outside `/refs/commits/` first and then by path,
		and only when its `.beads` is a directory.
		How: up to three git commands, only for such a path, each stopped
		after 5 seconds as upstream's gitOutput stops it (see
		BeadsDirSearch.gitOutput).
	**/
	static function stableBranchWorktreeBeadsDir(beadsDir:String):String {
		if (FilepathPkg.base(beadsDir) != ".beads")
			return "";
		final root = FilepathPkg.dir(beadsDir);
		if (!inDetachedCommitWorktree(root))
			return "";
		if (BeadsDirSearch.gitOutput(root, ["rev-parse", "--abbrev-ref", "HEAD"]) != "HEAD")
			return "";
		final head = BeadsDirSearch.gitOutput(root, ["rev-parse", "HEAD"]);
		if (head == null || head == "")
			return "";
		final listing = BeadsDirSearch.gitOutput(root, ["worktree", "list", "--porcelain"]);
		if (listing == null)
			return "";
		final candidates = [
			for (worktree in listWorktrees(listing))
				if (!worktree.bare && !worktree.detached && worktree.branch != "" && worktree.head == head && !samePath(worktree.path, root)) worktree.path
		];
		if (candidates.length == 0)
			return "";
		candidates.sort((first, second) -> {
			final firstStable = !inDetachedCommitWorktree(first);
			if (firstStable != !inDetachedCommitWorktree(second))
				return firstStable ? -1 : 1;
			return first < second ? -1 : (first > second ? 1 : 0);
		});
		final stable = FilepathPkg.join(candidates[0], ".beads");
		return isDirectory(stable) ? canonicalizePath(stable) : "";
	}

	/** Upstream isDetachedCommitWorktreePath: the megarepo convention of detached worktrees under `refs/commits/<sha>`. */
	static function inDetachedCommitWorktree(path:String):Bool {
		return path.indexOf("/refs/commits/") >= 0;
	}

	/** Upstream listWorktrees: the entries of `git worktree list --porcelain`, as upstream reads them. */
	static function listWorktrees(listing:String):Array<GitWorktree> {
		final worktrees = new Array<GitWorktree>();
		for (line in listing.split("\n")) {
			final current = worktrees.length > 0 ? worktrees[worktrees.length - 1] : null;
			if (StringTools.startsWith(line, "worktree "))
				worktrees.push(new GitWorktree(line.substr("worktree ".length)));
			else if (current == null)
				continue;
			else if (StringTools.startsWith(line, "HEAD "))
				current.head = line.substr("HEAD ".length);
			else if (StringTools.startsWith(line, "branch refs/heads/"))
				current.branch = line.substr("branch refs/heads/".length);
			else if (line == "detached")
				current.detached = true;
			else if (line == "bare")
				current.bare = true;
		}
		return worktrees;
	}

	/**
		Upstream utils.CanonicalizePath: the absolute path with symbolic links
		resolved, or only the absolute path when that fails.

		Why: upstream compares and returns these paths, and on macOS it then
		takes each name's case from the file system, so a path typed in another
		case names the directory as stored, which upstream prints: a redirect
		target in FollowRedirect's routing line and warnings, a BEADS_DIR path,
		a database path. What: on macOS upstream resolveCanonicalCase
		(internal/utils/path.go:75-97). The kernel's path for a directory or
		regular file (see DarwinKernelPaths) comes first. Without a kernel
		answer, the names that the directories of the path list (see
		storedCasePath) when they are all found. Else, and when a name does
		not exist, the resolved path. Windows keeps the resolved path, as
		upstream does. How: it only reads.
	**/
	public static function canonicalizePath(path:String):String {
		final absolute = FilepathPkg.isAbs(path) ? FilepathPkg.clean(path) : FilepathPkg.join(Sys.getCwd(), path);
		final resolved = FilepathPkg.evalSymlinks(absolute);
		if (resolved.value2 != null)
			return absolute;
		if (Sys.systemName() == "Mac") {
			switch KernelPathAccess.storedPath(resolved.value1) {
				case KernelPathFound(stored):
					return stored;
				case KernelPathMissing:
				case KernelPathUnanswered:
					final stored = storedCasePath(resolved.value1);
					if (stored != "")
						return stored;
			}
		}
		return resolved.value1;
	}

	/**
		Upstream resolveCanonicalCaseWalk: the absolute `path` with each name
		replaced by the first entry of its directory, in os.ReadDir's sorted
		order, that equals it under strings.EqualFold; "" when a directory
		cannot be read or has no such entry.

		Upstream walks only when the kernel gives no path (fcntl F_GETPATH, see
		DarwinKernelPaths): for a path that is no directory or regular file,
		or one that does not open. The walk finds no name below a directory
		that cannot be listed, and no name stored in another Unicode
		normalization, where the kernel names both.

		Each step of the walk lists a whole directory, and a command
		canonicalizes the same paths many times. So the walk keeps the stored
		form of each path whose names it found (storedPrefixes): a name keeps
		its stored case while a command runs.
	**/
	static function storedCasePath(path:String):String {
		var typed = "/";
		var stored = "/";
		for (name in FilepathPkg.clean(path).split("/")) {
			if (name == "")
				continue;
			typed = FilepathPkg.join(typed, name);
			final known = storedPrefixes.get(typed);
			if (known != null) {
				stored = known;
				continue;
			}
			final entries = try FileSystem.readDirectory(stored) catch (_:haxe.Exception) null;
			if (entries == null)
				return "";
			var match = "";
			for (entry in entries)
				if (StringsPkg.equalFold(entry, name)) {
					match = entry;
					break;
				}
			if (match == "")
				return "";
			stored = FilepathPkg.join(stored, match);
			storedPrefixes.set(typed, stored);
		}
		return stored;
	}

	/** storedCasePath's answer for each path, as typed, whose names it found. */
	static final storedPrefixes = new Map<String, String>();

	/**
		Upstream utils.NormalizePathForComparison: the absolute path with its
		symbolic links resolved when they resolve, in lower case on macOS and
		Windows; "" for "". Unlike canonicalizePath, it takes no case from the
		file system.
	**/
	public static function comparablePath(path:String):String {
		if (path == "")
			return "";
		final absolute = FilepathPkg.isAbs(path) ? FilepathPkg.clean(path) : FilepathPkg.join(Sys.getCwd(), path);
		final resolved = FilepathPkg.evalSymlinks(absolute);
		final normalized = resolved.value2 == null ? resolved.value1 : absolute;
		final system = Sys.systemName();
		return system == "Mac" || system == "Windows" ? normalized.toLowerCase() : normalized;
	}

	/** Upstream utils.PathsEqual. */
	public static function samePath(first:String, second:String):Bool {
		return comparablePath(first) == comparablePath(second);
	}

	/** Upstream hasBeadsProjectFiles: metadata.json, config.yaml, a `dolt` or `embeddeddolt` directory, or a database file. */
	public static function hasBeadsProjectFiles(beadsDir:String):Bool {
		return ConfigProbes.statSucceeds(FilepathPkg.join(beadsDir, "metadata.json"))
			|| ConfigProbes.statSucceeds(FilepathPkg.join(beadsDir, "config.yaml"))
			|| isDirectory(FilepathPkg.join(beadsDir, "dolt"))
			|| isDirectory(FilepathPkg.join(beadsDir, "embeddeddolt"))
			|| hasDatabaseFile(beadsDir);
	}

	/**
		The `*.db` test of upstream hasBeadsProjectFiles and hasBeadsDatabase:
		filepath.Glob of `<beadsDir>/*.db` names an entry that is not a backup
		and not `vc.db`. Glob reads `beadsDir`'s own pattern characters as
		pattern syntax, as upstream's call does, and a malformed pattern
		matches nothing.
	**/
	public static function hasDatabaseFile(beadsDir:String):Bool {
		final matches = FilepathPkg.glob(FilepathPkg.join(beadsDir, "*.db")).value1;
		for (index in 0...matches.length) {
			final name = FilepathPkg.base(matches[index]);
			if (name.indexOf(".backup") < 0 && name != "vc.db")
				return true;
		}
		return false;
	}

	/** os.Stat names a directory, following a symbolic link. */
	public static function isDirectory(path:String):Bool {
		return ConfigProbes.statPath(path).match(StatDirectory);
	}
}

/** One entry of `git worktree list --porcelain`, as upstream's worktreeInfo holds it. */
private final class GitWorktree {
	public final path:String;
	public var head = "";
	public var branch = "";
	public var detached = false;
	public var bare = false;

	public function new(path:String) {
		this.path = path;
	}
}
