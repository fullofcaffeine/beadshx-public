package beadshx.cli;

import beadshx.cli.PrimeRenderer.evaluatePrimeDivergence;
import beadshx.cli.PrimeRenderer.extractMemoriesFromConfig;
import beadshx.cli.PrimeRenderer.formatPrimeMemoryTimeout;
import beadshx.cli.PrimeRenderer.isMcpActiveFromSettingsJson;
import beadshx.cli.PrimeRenderer.renderPrimeMemories;
import beadshx.config.ConfigProbes;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.config.WorkspaceEnvironment;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.PrimeMemoryAccess;
import beadshx.store.PrimeMemoryAccess.PrimeMemoryReadOutcome;
import beadshx.store.ProxiedSession;
import beadshx.store.ServerSession;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlCustomConfigReader;
import beadshx.store.StoreResult;
import beadshx.workspace.BeadsDirSearch;
import beadshx.workspace.GoWorkspace;
import beadshx.workspace.RedirectSource;
import beadshx.workspace.WorkspaceConfigFile.ConfigFileRead;
import beadshx.workspace.WorkspaceConfigFile.doltBackend;
import beadshx.workspace.WorkspaceConfigFile.doltProxiedServerMode;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;
import beadshx.workspace.WorkspaceConfigFile.readConfigFile;
import haxe.Int64;

/** Resolved redirect status for `bd prime` (`getRedirectNotice`, `cmd/bd/prime.go:383-396`). */
typedef PrimeRedirectStatus = {
	final isRedirected:Bool;
	final targetDir:String;
}

/**
	Confined `@:goNative` runner for `bd prime` (`cmd/bd/prime.go`,
	`cmd/bd/prime_divergence.go`).

	Why: isolates all filesystem, git subprocess, environment, and lazy read-only
	storage calls inside one `@:goNative` class while keeping all markdown/JSON
	rendering, memory capping, and divergence decision rules pure in `PrimeRenderer.hx`.
**/
@:goNative
final class PrimeRunner {
	/**
		Resolves the active `.beads` directory for `bd prime`, honoring `-C`,
		`--db`, `BEADS_DB`, `BD_DB`, `BEADS_DIR`, and CWD workspace discovery.

		Returns `""` when no valid `.beads` workspace is found so `prime` can
		exit `0` silently (or emit an empty `--hook-json` envelope).

		@param directory Optional `-C` / `--directory` flag value.
		@param databasePath Optional `--db` / `BEADS_DB` / `BD_DB` path.
		@return Resolved `.beads` directory path, or `""` when absent.
	**/
	public static function resolveBeadsDir(directory:String, databasePath:String):String {
		final trimmedDir = goTrimSpace(directory);
		if (databasePath != "" || environmentValue("BEADS_DB") != "" || environmentValue("BD_DB") != "") {
			final selected = WorkspaceEnvironment.noStoreBeadsDir(new GoWorkspace(), {directory: directory, databasePath: databasePath});
			if (selected != "") {
				final followed = RedirectSource.followRedirect(RedirectSource.reusedCanonicalBeadsDir(selected));
				if (RedirectSource.isDirectory(followed) && RedirectSource.hasBeadsProjectFiles(followed))
					return followed;
			}
		}
		if (trimmedDir != "") {
			final envBeadsDir = environmentValue("BEADS_DIR");
			if (envBeadsDir != "") {
				final followed = RedirectSource.followRedirect(RedirectSource.reusedCanonicalBeadsDir(envBeadsDir));
				if (RedirectSource.isDirectory(followed) && RedirectSource.hasBeadsProjectFiles(followed))
					return followed;
			}
			final abs = FilepathPkg.abs(trimmedDir);
			return BeadsDirSearch.findBeadsDirFrom(abs.value2 == null ? abs.value1 : trimmedDir);
		}
		return BeadsDirSearch.findBeadsDir();
	}

	/** Upper bound on a custom `PRIME.md` override read (1 MiB) to prevent OOM/FIFO hangs. */
	static inline final MAX_PRIME_FILE_BYTES = 1024 * 1024;

	/**
		Reads a custom `PRIME.md` override in upstream priority order
		(`readCustomPrimeContent`, `cmd/bd/prime.go:236-257`):
		1. Local clone `.beads/PRIME.md` (relative to `-C` / CWD)
		2. Resolved workspace `<beadsDir>/PRIME.md`
		3. Global `<os.UserConfigDir()>/beads/PRIME.md`

		Uses `os.Lstat` to refuse symbolic links, non-regular files (FIFOs,
		devices, directories), and files exceeding `MAX_PRIME_FILE_BYTES`,
		falling back cleanly to default workflow output.

		@param beadsDir Resolved `.beads` directory.
		@param directory Optional `-C` / `--directory` flag value.
		@return Custom file contents, or `null` when no safe override exists.
	**/
	public static function readCustomPrimeContent(beadsDir:String, directory:String):Null<String> {
		final workDir = effectiveWorkDir(directory);
		final localBeadsDir = workDir != "" ? FilepathPkg.join(workDir, ".beads") : ".beads";
		if (!isSymlinkPath(localBeadsDir)) {
			final localPrime = readRegularFileBounded(FilepathPkg.join(localBeadsDir, "PRIME.md"));
			if (localPrime != null)
				return localPrime;
		}

		if (beadsDir != "" && !isSymlinkPath(beadsDir)) {
			final redirectedPrime = readRegularFileBounded(FilepathPkg.join(beadsDir, "PRIME.md"));
			if (redirectedPrime != null)
				return redirectedPrime;
		}

		final configDirRes = OsPkg.userConfigDir();
		if (configDirRes.value2 == null && configDirRes.value1 != "") {
			final globalPrime = readRegularFileBounded(FilepathPkg.join(configDirRes.value1, "beads", "PRIME.md"));
			if (globalPrime != null)
				return globalPrime;
		}
		return null;
	}

	/** Reports whether `path` exists as a symbolic link (or cannot be safely `lstat`-ed). */
	static function isSymlinkPath(path:String):Bool {
		final st = OsPkg.lstat(FilepathPkg.clean(path));
		if (st.value2 != null)
			return !OsPkg.isNotExist(st.value2);
		return st.value1 != null && st.value1.mode().isSymlink();
	}

	/** Reads `path` only if `os.Lstat` confirms a non-symlink regular file within `MAX_PRIME_FILE_BYTES`. */
	static function readRegularFileBounded(path:String):Null<String> {
		final st = OsPkg.lstat(path);
		if (st.value2 != null || st.value1 == null)
			return null;
		final info = st.value1;
		final mode = info.mode();
		if (mode.isSymlink() || !mode.isRegular())
			return null;
		final size = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
		if (Int64.compare(size, Int64.ofInt(0)) < 0 || Int64.compare(size, Int64.ofInt(MAX_PRIME_FILE_BYTES)) > 0)
			return null;
		final read = OsPkg.readFile(path);
		if (read.value2 != null)
			return null;
		return BytesPkg.newBuffer(read.value1).stringValue();
	}

	/**
		Detects whether a Beads MCP server is configured in `~/.claude/settings.json`
		(`isMCPActive`, `cmd/bd/prime.go:280-318`).

		@return `true` when `mcpServers` contains a key matching `"beads"` (case-insensitive).
	**/
	public static function isMcpActive():Bool {
		final homeRes = OsPkg.userHomeDir();
		var home = homeRes.value2 == null ? homeRes.value1 : "";
		if (home == "")
			home = OsPkg.getenv("HOME");
		if (home == "")
			return false;
		final settingsPath = FilepathPkg.join(home, ".claude", "settings.json");
		final read = OsPkg.readFile(settingsPath);
		if (read.value2 != null)
			return false;
		return isMcpActiveFromSettingsJson(BytesPkg.newBuffer(read.value1).stringValue());
	}

	/**
		Reports whether any git remote is configured in the active working repository
		(`primeHasGitRemote`, `cmd/bd/prime.go:346-357`).

		@param directory Optional `-C` / `--directory` flag value.
		@return `true` when `git remote` prints non-empty output.
	**/
	public static function hasGitRemote(directory:String):Bool {
		final cmd = ExecPkg.command("git", "remote");
		final gitDir = cwdGitRootOrWorkDir(directory);
		if (gitDir != "")
			cmd.dir = gitDir;
		final res = cmd.output();
		if (res.value2 != null)
			return false;
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()) != "";
	}

	/**
		Reports whether the current branch has no upstream tracking branch
		(`isEphemeralBranch`, `cmd/bd/prime.go:321-330`).

		Defaults to `true` outside a git repository or when `@{u}` cannot be resolved.

		@param directory Optional `-C` / `--directory` flag value.
		@return `true` when no upstream branch is configured.
	**/
	public static function isEphemeralBranch(directory:String):Bool {
		final cmd = ExecPkg.command("git", "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}");
		final gitDir = cwdGitRootOrWorkDir(directory);
		if (gitDir != "")
			cmd.dir = gitDir;
		return cmd.run() != null;
	}

	/**
		Checks whether the local workspace redirects via `.beads/redirect`
		(`beads.GetRedirectInfo`, `cmd/bd/prime.go:383-396`).

		@param directory Optional `-C` / `--directory` flag value.
		@return `{isRedirected, targetDir}` describing any active local redirect.
	**/
	public static function redirectInfo(directory:String):PrimeRedirectStatus {
		final workDir = effectiveWorkDir(directory);
		final repoRoot = gitShowToplevel(workDir);
		if (repoRoot != "") {
			final repoBeads = FilepathPkg.join(repoRoot, ".beads");
			if (RedirectSource.isDirectory(repoBeads) && ConfigProbes.statSucceeds(FilepathPkg.join(repoBeads, "redirect"))) {
				final target = RedirectSource.followedTarget(repoBeads);
				if (target != null)
					return {isRedirected: true, targetDir: target};
			}
		}
		final envBeadsDir = environmentValue("BEADS_DIR");
		final localBeads = if (envBeadsDir != "") {
			RedirectSource.reusedCanonicalBeadsDir(envBeadsDir);
		} else if (goTrimSpace(directory) != "") {
			RedirectSource.nearestBeadsDirFrom(workDir);
		} else {
			RedirectSource.localBeadsDir();
		};
		if (localBeads != "" && ConfigProbes.statSucceeds(FilepathPkg.join(localBeads, "redirect"))) {
			final target = RedirectSource.followedTarget(localBeads);
			if (target != null)
				return {isRedirected: true, targetDir: target};
		}
		return {isRedirected: false, targetDir: ""};
	}

	/**
		Checks `AGENTS.md` and `CLAUDE.md` in the working directory for independent
		non-symlink regular files that both carry the Beads integration marker
		(`primeDivergenceReminder`, `cmd/bd/prime_divergence.go:21-71`).

		@param directory Optional `-C` / `--directory` flag value.
		@return Divergence note string or `""`.
	**/
	public static function primeDivergenceReminder(directory:String):String {
		final dir = effectiveWorkDir(directory);
		final baseDir = dir != "" ? dir : ".";
		final agentsPath = FilepathPkg.join(baseDir, "AGENTS.md");
		final claudePath = FilepathPkg.join(baseDir, "CLAUDE.md");

		final agentsStat = OsPkg.lstat(agentsPath);
		final agentsInfo = agentsStat.value1;
		if (agentsStat.value2 != null || agentsInfo == null)
			return "";
		final claudeStat = OsPkg.lstat(claudePath);
		final claudeInfo = claudeStat.value1;
		if (claudeStat.value2 != null || claudeInfo == null)
			return "";

		final agentsMode = agentsInfo.mode();
		final claudeMode = claudeInfo.mode();
		final agentsSymlink = agentsMode.isSymlink();
		final claudeSymlink = claudeMode.isSymlink();
		final agentsRegular = agentsMode.isRegular();
		final claudeRegular = claudeMode.isRegular();
		final sameFile = OsPkg.sameFile(agentsInfo, claudeInfo);

		// Fast path: avoid reading file contents if lstat/inode checks already exclude divergence.
		if (agentsSymlink || claudeSymlink || !agentsRegular || !claudeRegular || sameFile)
			return "";

		final agentsRead = OsPkg.readFile(agentsPath);
		if (agentsRead.value2 != null)
			return "";
		final claudeRead = OsPkg.readFile(claudePath);
		if (claudeRead.value2 != null)
			return "";

		return evaluatePrimeDivergence(true, true, agentsRegular, claudeRegular, agentsSymlink, claudeSymlink, sameFile,
			BytesPkg.newBuffer(agentsRead.value1).stringValue(), BytesPkg.newBuffer(claudeRead.value1).stringValue());
	}

	/**
		Lazily reads persistent memories (`kv.memory.*`) from the workspace's active
		Dolt backend bounded by `BEADS_PRIME_TIMEOUT` (default `10s`) and renders
		the formatted markdown section (`formatMemoriesForPrime`,
		`cmd/bd/prime.go:429-483`).

		Degrades silently to `""` on missing/corrupt stores or non-timeout errors;
		emits `formatPrimeMemoryTimeout` on deadline timeout.

		@param beadsDir Resolved `.beads` directory.
		@param databaseName Optional `--db` database name override.
		@param compact `true` for MCP compact list formatting, `false` for full CLI headings.
		@param maxCount Entry cap (`0` = unlimited).
		@param maxChars Byte cap (`0` = unlimited).
		@return Rendered markdown section or `""`.
	**/
	public static function loadMemories(beadsDir:String, databaseName:String, compact:Bool, maxCount:Int, maxChars:Int):String {
		final config = LayeredConfig.forWorkspace(beadsDir);
		final rawTimeout = environmentValue("BEADS_PRIME_TIMEOUT");
		final fields:Map<String, String> = switch readConfigFile(beadsDir) {
			case ConfigFileFields(decoded): decoded;
			case ConfigFileAbsent: new Map<String, String>();
			case ConfigFileUnreadable: return "";
		};
		if (!doltBackend(fields))
			return "";

		final outcome:PrimeMemoryReadOutcome = if (doltProxiedServerMode(fields)) {
			readServerMemories(() -> ProxiedSession.open(beadsDir, databaseName), rawTimeout);
		} else if (doltServerMode(fields, config)) {
			readServerMemories(() -> ServerSession.open(beadsDir, false), rawTimeout);
		} else {
			PrimeMemoryAccess.readMemories(beadsDir, databaseName, rawTimeout);
		};

		return switch outcome {
			case PrimeMemoriesLoaded(memories):
				renderPrimeMemories(memories, compact, maxCount, maxChars);
			case PrimeMemoriesTimedOut(roundedDuration):
				formatPrimeMemoryTimeout(compact, roundedDuration);
			case PrimeMemoriesUnavailable:
				"";
		};
	}

	/** Reads `kv.memory.*` through a live `ServerSession` (direct or proxied) with timeout bounding. */
	static function readServerMemories(openFn:() -> ServerSessionOpen, rawTimeout:String):PrimeMemoryReadOutcome {
		final timeout = parseTimeoutDuration(rawTimeout);
		final roundedDuration = timeout.round(TimePkg.parseDuration("1ms").value1).toString();
		final timed = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final timeoutCtx = timed.context;
		return switch openFn() {
			case ServerSessionUnavailable(message, _):
				final timedOut = isDeadlineExceeded(timeoutCtx) || message.indexOf("context deadline exceeded") >= 0;
				timed.cancel();
				timedOut ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
			case ServerSessionOpened(session, _):
				final readRes = try {
					session.read(timeoutCtx, SqlCustomConfigReader.readSettings);
				} catch (_:haxe.Exception) {
					session.close();
					final timedOut = isDeadlineExceeded(timeoutCtx);
					timed.cancel();
					return timedOut ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
				};
				session.close();
				final timedOut = isDeadlineExceeded(timeoutCtx);
				timed.cancel();
				switch readRes {
					case ServerReadNotStarted(message, _):
						(timedOut
							|| message.indexOf("context deadline exceeded") >= 0) ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
					case ServerReadFinished(Failure(message), _):
						(timedOut
							|| message.indexOf("context deadline exceeded") >= 0) ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
					case ServerReadFinished(Success(settings), _):
						PrimeMemoriesLoaded(extractMemoriesFromConfig(settings));
				};
		};
	}

	/** Parses `BEADS_PRIME_TIMEOUT` into a native Go `time.Duration` (default `10s`). */
	static function parseTimeoutDuration(raw:String):Duration {
		final trimmed = goTrimSpace(raw);
		if (trimmed != "") {
			final direct = TimePkg.parseDuration(trimmed);
			if (direct.value2 == null && direct.value1.seconds() > 0)
				return direct.value1;
			final asSeconds = TimePkg.parseDuration(trimmed + "s");
			if (asSeconds.value2 == null && asSeconds.value1.seconds() > 0)
				return asSeconds.value1;
		}
		return TimePkg.parseDuration("10s").value1;
	}

	/** Reports whether `ctx` exceeded its deadline. */
	static function isDeadlineExceeded(ctx:beadshx.nativeextern.context.Context):Bool {
		final err = ctx.errNative();
		return err != null && Errors.matches(err, ContextPkg.deadlineExceeded);
	}

	/** Returns the effective absolute working directory honoring `-C` / `--directory`. */
	public static function effectiveWorkDir(directory:String):String {
		final trimmed = goTrimSpace(directory);
		if (trimmed != "") {
			final abs = FilepathPkg.abs(trimmed);
			return abs.value2 == null ? abs.value1 : trimmed;
		}
		final wd = OsPkg.getwd();
		return wd.value2 == null ? wd.value1 : "";
	}

	/** Returns the CWD repo root when inside git, falling back to `effectiveWorkDir`. */
	static function cwdGitRootOrWorkDir(directory:String):String {
		final workDir = effectiveWorkDir(directory);
		final top = gitShowToplevel(workDir);
		return top != "" ? top : workDir;
	}

	/** Runs `git rev-parse --show-toplevel` in `dir`, returning `""` on failure. */
	static function gitShowToplevel(dir:String):String {
		final cmd = ExecPkg.command("git", "rev-parse", "--show-toplevel");
		if (dir != "")
			cmd.dir = dir;
		final res = cmd.output();
		if (res.value2 != null)
			return "";
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
	}
}
