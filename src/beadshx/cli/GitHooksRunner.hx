package beadshx.cli;

import beadshx.cli.HooksView.GIT_HOOK_SCRUB_VARS;
import beadshx.cli.HooksView.HOOK_SECTION_BEGIN_PREFIX;
import beadshx.cli.HooksView.HOOK_SECTION_VERSION;
import beadshx.cli.HooksView.SUPPORTED_HOOK_NAMES;
import beadshx.cli.HooksView.appendExecutedByTrailer;
import beadshx.cli.HooksView.expandLeadingTilde;
import beadshx.cli.HooksView.filterHookSubprocessEnv;
import beadshx.cli.HooksView.generateHookSection;
import beadshx.cli.HooksView.hasAnyExecuteBit;
import beadshx.cli.HooksView.injectHookSection;
import beadshx.cli.HooksView.isBdManagedHookContent;
import beadshx.cli.HooksView.isBeadsManagedHooksPath;
import beadshx.cli.HooksView.isHuskyDirNames;
import beadshx.cli.HooksView.normalizeRemoteUrl;
import beadshx.cli.HooksView.removeHookSection;
import beadshx.cli.HooksView.shouldPreserveHookContent;
import beadshx.config.ConfigDrift.HookStatus;
import beadshx.config.ConfigDrift.hookStatus;
import beadshx.config.ConfigKeys.ConfigSource;
import beadshx.config.LayeredConfig;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.errors.Errors.ErrorMatch;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.exec.ExitError;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.workspace.BeadsDirSearch;
import beadshx.workspace.GitContext;

/** Resolved git repository context for hook commands (`internal/git/gitdir.go`). */
private typedef GitRepoContext = {
	final commonDir:String;
	final repoRoot:String;
	final mainRepoRoot:String;
	final isWorktree:Bool;
}

/** Result of querying `git rev-parse --git-dir --git-common-dir --show-toplevel`. */
private enum GitRepoResult {
	GitRepoFound(repo:GitRepoContext);
	GitRepoFailed(message:String);
}

/** Result of resolving the active git hooks directory (`git.GetGitHooksDir`). */
private enum HooksDirResult {
	HooksDirFound(path:String);
	HooksDirFailed(message:String);
}

/**
	Confined `@:goNative` runner for `bd hooks` subcommands (`install`, `uninstall`,
	`list`, and `run`, `cmd/bd/hooks.go` and `internal/git/gitdir.go`).

	Why: keeps all direct `os`, `os/exec`, and `path/filepath` interactions
	inside one `@:goNative` boundary while `HooksView.hx` holds the pure,
	target-neutral section generation, injection, removal, Husky sanitization,
	trailer formatting, tilde expansion, and environment filtering rules.
**/
@:goNative
final class GitHooksRunner {
	/** Unix mode `0755` for executable git hook files and git-managed hook directories. */
	static inline final HOOK_EXEC_MODE = 0x1ed;

	/** Unix mode `0700` for `.beads/hooks/` (`config.BeadsDirPerm`). */
	static inline final BEADS_DIR_MODE = 0x1c0;

	/** Unix mode `0600` for rewriting commit message files (`prepare-commit-msg`). */
	static inline final COMMIT_MSG_MODE = 0x180;

	/**
		Resolves the active git hooks directory (`internal/git/gitdir.go:125-169`).

		Checks `git config --get core.hooksPath` first, expanding a leading `~`
		against the user's home directory and resolving relative paths against the
		repository root (`git rev-parse --show-toplevel`). Otherwise falls back to
		`<git-common-dir>/hooks` so hooks remain shared across linked worktrees.

		@param directory Optional `-C`/`--directory` target forwarded from CLI invocation.
		@return Resolved hooks directory path, or `null` when outside a git repository.
	**/
	public static function resolveHooksDir(directory:String = ""):Null<String> {
		return switch resolveHooksDirResult(directory) {
			case HooksDirFound(path): path;
			case HooksDirFailed(_): null;
		};
	}

	/**
		Installs Beads git hooks into `.git/hooks/`, `.beads/hooks/` (`--beads`),
		or `.beads-hooks/` (`--shared`) (`installHooksWithOptions`, `cmd/bd/hooks.go:869-991`).

		Precedence when multiple mode flags are set is `--beads` > `--shared` > default.
		For `--beads` and `--shared`, preserves preexisting non-Beads hooks from the
		previous effective hooks directory before running upfront symlink and
		git-tracked write guards across all five hooks. Never opens any Dolt store.

		@param force Kept for CLI flag compatibility (no-op with section markers).
		@param shared Install into `<mainRepoRoot>/.beads-hooks/` and configure `core.hooksPath`.
		@param chain Kept for CLI flag compatibility (no-op with section markers).
		@param beadsHooks Install into `<beadsDir>/hooks/` (`0700`) and configure `core.hooksPath`.
		@param directory Optional `-C`/`--directory` target forwarded from CLI invocation.
		@param writeStdout Optional callback receiving preservation status lines printed to stdout.
		@return `null` on success, or an upstream-formatted error message on failure.
	**/
	public static function installHooks(force:Bool, shared:Bool, chain:Bool, beadsHooks:Bool, directory:String = "", ?writeStdout:String->Void):Null<String> {
		final workDir = effectiveWorkDir(directory);
		var hooksDir:String;
		if (beadsHooks) {
			final beadsDir = resolveHookBeadsDir(directory);
			if (beadsDir == "")
				return "no active beads workspace found";
			hooksDir = FilepathPkg.join(beadsDir, "hooks");
		} else if (shared) {
			final repo = readGitRepository(directory);
			if (repo != null && repo.mainRepoRoot != "")
				hooksDir = FilepathPkg.join(repo.mainRepoRoot, ".beads-hooks");
			else
				hooksDir = workDir != "" ? FilepathPkg.join(workDir, ".beads-hooks") : ".beads-hooks";
		} else {
			switch resolveHooksDirResult(directory) {
				case HooksDirFailed(message):
					return message;
				case HooksDirFound(path):
					hooksDir = path;
			}
		}

		final hooksDirPerm = beadsHooks ? BEADS_DIR_MODE : HOOK_EXEC_MODE;
		final mkdirErr = OsPkg.mkdirAll(hooksDir, FsPkg.fileMode(hooksDirPerm));
		if (mkdirErr != null)
			return 'failed to create hooks directory: ${mkdirErr.text()}';

		if (beadsHooks || shared)
			preservePreexistingHooks(hooksDir, directory, writeStdout);

		// Upfront pre-flight guard across all 5 hooks before any write so a refused
		// target never leaves hooks half-installed (`cmd/bd/hooks.go:913-919`).
		for (hookName in SUPPORTED_HOOK_NAMES) {
			final guardErr = guardHookWritePath(FilepathPkg.join(hooksDir, hookName), shared);
			if (guardErr != null)
				return 'refusing to install ${hookName} hook: ${guardErr}';
		}

		for (hookName in SUPPORTED_HOOK_NAMES) {
			final hookPath = FilepathPkg.join(hooksDir, hookName);
			final section = generateHookSection(hookName);
			final readRes = OsPkg.readFile(hookPath);
			final readErr = readRes.value2;

			if (readErr != null && !OsPkg.isNotExist(readErr))
				return 'failed to read ${hookName}: ${readErr.text()}';

			var newContent:String;
			if (readErr != null) {
				newContent = "#!/usr/bin/env sh\n" + section;
			} else {
				final existingStr = BytesPkg.newBuffer(readRes.value1).stringValue();
				if (existingStr.indexOf(HOOK_SECTION_BEGIN_PREFIX) >= 0) {
					newContent = injectHookSection(existingStr, section);
				} else if (isBdManagedHookContent(existingStr)) {
					newContent = "#!/usr/bin/env sh\n" + section;
				} else {
					final backupPath = hookPath + ".backup";
					final backupStat = OsPkg.lstat(backupPath);
					final backupStatErr = backupStat.value2;
					if (backupStatErr != null && OsPkg.isNotExist(backupStatErr)) {
						final backupErr = OsPkg.writeFile(backupPath, readRes.value1, FsPkg.fileMode(HOOK_EXEC_MODE));
						if (backupErr != null)
							return 'failed to back up ${hookName} before injecting bd section: ${backupErr.text()}';
					}
					newContent = injectHookSection(existingStr, section);
				}
			}

			newContent = StringTools.replace(newContent, "\r\n", "\n");
			final writeErr = OsPkg.writeFile(hookPath, BytesPkg.newBufferString(newContent).bytes(), FsPkg.fileMode(HOOK_EXEC_MODE));
			if (writeErr != null)
				return 'failed to write ${hookName}: ${writeErr.text()}';
		}

		if (beadsHooks) {
			final cfgErr = configureHooksPath(directory, true);
			if (cfgErr != null)
				return 'failed to configure git hooks path: ${cfgErr}';
		} else if (shared) {
			final cfgErr = configureHooksPath(directory, false);
			if (cfgErr != null)
				return 'failed to configure git hooks path: ${cfgErr}';
		}

		return null;
	}

	/**
		Removes Beads git hooks from the effective hooks directory and resets any
		Beads-managed `core.hooksPath` and `beads.role` git config entries
		(`uninstallHooks`, `cmd/bd/hooks.go:1321-1444`).

		- Marker-managed hooks have only the Beads section stripped; if only an
		  empty file or bare `#!/usr/bin/env sh` / `#!/bin/sh` shebang remains,
		  the file is removed, otherwise the user content is rewritten (`0755`).
		- Legacy Beads hooks (shim/inline/versioned) are removed and any
		  `<hook>.backup` sidecar is restored via `os.Rename`.
		- Non-Beads hooks are left untouched.

		@param directory Optional `-C`/`--directory` target forwarded from CLI invocation.
		@return `null` on success, or an upstream-formatted error message on failure.
	**/
	public static function uninstallHooks(directory:String = ""):Null<String> {
		final hooksDir = switch resolveHooksDirResult(directory) {
			case HooksDirFailed(message):
				return message;
			case HooksDirFound(path):
				path;
		};

		for (hookName in SUPPORTED_HOOK_NAMES) {
			final hookPath = FilepathPkg.join(hooksDir, hookName);
			final readRes = OsPkg.readFile(hookPath);
			final readErr = readRes.value2;
			if (readErr != null) {
				if (OsPkg.isNotExist(readErr))
					continue;
				return 'failed to read ${hookName}: ${readErr.text()}';
			}

			final content = BytesPkg.newBuffer(readRes.value1).stringValue();
			final removed = removeHookSection(content);
			if (removed.found) {
				final remaining = goTrimSpace(removed.content);
				if (remaining == "" || remaining == "#!/usr/bin/env sh" || remaining == "#!/bin/sh") {
					final remErr = OsPkg.remove(hookPath);
					if (remErr != null)
						return 'failed to remove ${hookName}: ${remErr.text()}';
				} else {
					final hookLstat = OsPkg.lstat(hookPath);
					if (hookLstat.value2 != null)
						return 'failed to stat ${hookName}: ${hookLstat.value2.text()}';
					final hookInfo = hookLstat.value1;
					if (hookInfo != null && hookInfo.mode().isSymlink()) {
						final symErr = guardHookWritePath(hookPath, true);
						return 'refusing to uninstall ${hookName} hook: ${symErr}';
					}
					final writeErr = OsPkg.writeFile(hookPath, BytesPkg.newBufferString(removed.content).bytes(), FsPkg.fileMode(HOOK_EXEC_MODE));
					if (writeErr != null)
						return 'failed to write ${hookName}: ${writeErr.text()}';
				}
				continue;
			}

			if (isBdManagedHookContent(content)) {
				final remErr = OsPkg.remove(hookPath);
				if (remErr != null)
					return 'failed to remove ${hookName}: ${remErr.text()}';
				final backupPath = hookPath + ".backup";
				if (OsPkg.stat(backupPath).value2 == null) {
					final renErr = OsPkg.rename(backupPath, hookPath);
					if (renErr != null)
						writeStderr('Warning: failed to restore backup for ${hookName}: ${renErr.text()}\n');
				}
			}
		}

		final resetErr = resetHooksPathIfBeadsManaged(directory);
		if (resetErr != null)
			return 'hook files removed, but failed to reset beads-managed git config: ${resetErr}';

		return null;
	}

	/**
		Inspects the five managed git hooks in the effective hooks directory
		(`CheckGitHooks`, `cmd/bd/hooks.go:510-551`).

		Never fails: outside a git repository (or when hook files are missing or
		unreadable), returns all five hooks with `installed = false`.

		@param directory Optional `-C`/`--directory` target forwarded from CLI invocation.
		@param currentVersion Current Beads version used to flag outdated legacy hooks.
		@return Ordered 5-element status list matching `SUPPORTED_HOOK_NAMES`.
	**/
	public static function checkGitHooks(directory:String = "", currentVersion:String = HOOK_SECTION_VERSION):Array<HookStatus> {
		final hooksDir = resolveHooksDir(directory);
		return [
			for (hookName in SUPPORTED_HOOK_NAMES) {
				final content = hooksDir == null ? null : readHookFileText(FilepathPkg.join(hooksDir, hookName));
				hookStatus(hookName, content, currentVersion);
			}
		];
	}

	/**
		Runs a chained `<hooksDir>/<hookName>.old` hook when present and eligible
		(`cmd/bd/hooks.go:1452-1496`).

		Returns `0` without running anything when `<hookName>.old` is missing, is a
		directory, has no execute bit (`mode & 0111 == 0`), or contains a Beads
		managed hook marker (preventing infinite recursion). Otherwise runs the
		chained script inheriting stdin, stdout, and stderr, returning its exact
		exit code or `1` with a stderr warning on spawn failure.

		@param hooksDir Resolved git hooks directory.
		@param hookName One of the five supported git hook names.
		@param hookArgs Positional arguments forwarded from git.
		@return Exit status (`0` on success or skip, non-zero on failure).
	**/
	public static function runChainedHook(hooksDir:String, hookName:String, hookArgs:Array<String>):Int {
		if (hooksDir == "")
			return 0;
		final oldHookPath = FilepathPkg.join(hooksDir, hookName + ".old");
		final stat = OsPkg.stat(oldHookPath);
		final info = stat.value1;
		if (stat.value2 != null || info == null)
			return 0;
		if (info.isDir())
			return 0;
		if (!hasAnyExecuteBit(info.mode().perm().toString()))
			return 0;
		final read = OsPkg.readFile(oldHookPath);
		if (read.value2 == null) {
			final content = BytesPkg.newBuffer(read.value1).stringValue();
			if (isBdManagedHookContent(content))
				return 0;
		}
		final cmd = hookArgs.length == 0 ? ExecPkg.command(oldHookPath) : ExecPkg.command(oldHookPath, ...hookArgs);
		cmd.stdinFile = OsPkg.stdin;
		cmd.stdoutFile = OsPkg.stdout;
		final errStream = OsPkg.stderr;
		if (errStream != null)
			cmd.stderrFile = errStream;
		final runErr = cmd.runNative();
		if (runErr != null) {
			final matched:ErrorMatch<ExitError> = Errors.asType(runErr);
			if (matched.matched && matched.value != null)
				return matched.value.exitCode();
			writeStderr('Warning: chained hook ${hookName} failed: ${runErr.text()}\n');
			return 1;
		}
		return 0;
	}

	/**
		Sets `BD_GIT_HOOK=1` and dispatches one supported git hook (`cmd/bd/hooks.go:1867-1892`).

		@param hookName Supported hook name (`pre-commit`, `post-merge`, `pre-push`, `post-checkout`, `prepare-commit-msg`).
		@param hookArgs Positional arguments after `<hook-name>`.
		@param directory Optional `-C`/`--directory` target forwarded from CLI invocation.
		@return Process exit code to return from `bd hooks run`.
	**/
	public static function runHook(hookName:String, hookArgs:Array<String>, directory:String = ""):Int {
		OsPkg.setenv("BD_GIT_HOOK", "1");
		return switch hookName {
			case "pre-commit": runPreCommit(directory);
			case "post-merge": runPostMerge(directory);
			case "pre-push": runPrePush(hookArgs, directory);
			case "post-checkout": runPostCheckout(hookArgs, directory);
			case "prepare-commit-msg": runPrepareCommitMsg(hookArgs, directory);
			case _: 1;
		};
	}

	/**
		Executes the `pre-commit` hook: runs `pre-commit.old` (propagating non-zero
		exit codes) and then optional non-blocking `export.auto` JSONL export.

		@param directory Optional `-C`/`--directory` target.
		@return Exit code (`0` unless `pre-commit.old` fails).
	**/
	public static function runPreCommit(directory:String = ""):Int {
		final hooksDir = resolveHooksDir(directory);
		if (hooksDir != null) {
			final exitCode = runChainedHook(hooksDir, "pre-commit", []);
			if (exitCode != 0)
				return exitCode;
		}
		exportJsonlForCommit(directory);
		return 0;
	}

	/**
		Executes the `post-merge` hook: runs `post-merge.old` (propagating non-zero
		exit codes) and then optional non-blocking legacy JSONL sync import.

		@param directory Optional `-C`/`--directory` target.
		@return Exit code (`0` unless `post-merge.old` fails).
	**/
	public static function runPostMerge(directory:String = ""):Int {
		final hooksDir = resolveHooksDir(directory);
		if (hooksDir != null) {
			final exitCode = runChainedHook(hooksDir, "post-merge", []);
			if (exitCode != 0)
				return exitCode;
		}
		importJsonlForSync("post-merge", directory);
		return 0;
	}

	/**
		Executes the `pre-push` hook: runs `pre-push.old` with forwarded git args.

		@param hookArgs Arguments passed by git (`[remote-name, remote-url]`).
		@param directory Optional `-C`/`--directory` target.
		@return Exit code from `pre-push.old`, or `0` when absent.
	**/
	public static function runPrePush(hookArgs:Array<String>, directory:String = ""):Int {
		final hooksDir = resolveHooksDir(directory);
		if (hooksDir != null) {
			final exitCode = runChainedHook(hooksDir, "pre-push", hookArgs);
			if (exitCode != 0)
				return exitCode;
		}
		return 0;
	}

	/**
		Executes the `post-checkout` hook: runs `post-checkout.old` with forwarded
		git args, then runs optional non-blocking legacy JSONL import only on branch
		checkouts (`hookArgs[2] == "1"`).

		@param hookArgs Arguments passed by git (`[prev-head, new-head, branch-flag]`).
		@param directory Optional `-C`/`--directory` target.
		@return Exit code (`0` unless `post-checkout.old` fails).
	**/
	public static function runPostCheckout(hookArgs:Array<String>, directory:String = ""):Int {
		final hooksDir = resolveHooksDir(directory);
		if (hooksDir != null) {
			final exitCode = runChainedHook(hooksDir, "post-checkout", hookArgs);
			if (exitCode != 0)
				return exitCode;
		}
		if (hookArgs.length >= 3 && hookArgs[2] == "1")
			importJsonlForSync("post-checkout", directory);
		return 0;
	}

	/**
		Executes the `prepare-commit-msg` hook: runs `prepare-commit-msg.old` first,
		then appends `Executed-By: <BD_ACTOR>` to `hookArgs[0]` unless the commit
		source is `"merge"`, `BD_ACTOR` is unset, or the trailer already exists.

		@param hookArgs Arguments passed by git (`[commit-msg-file, source, sha1]`).
		@param directory Optional `-C`/`--directory` target.
		@return Exit code (`0` unless `prepare-commit-msg.old` fails).
	**/
	public static function runPrepareCommitMsg(hookArgs:Array<String>, directory:String = ""):Int {
		final hooksDir = resolveHooksDir(directory);
		if (hooksDir != null) {
			final exitCode = runChainedHook(hooksDir, "prepare-commit-msg", hookArgs);
			if (exitCode != 0)
				return exitCode;
		}
		if (hookArgs.length < 1)
			return 0;
		final msgFile = hookArgs[0];
		final source = hookArgs.length >= 2 ? hookArgs[1] : "";
		if (source == "merge")
			return 0;
		final actor = OsPkg.getenv("BD_ACTOR");
		if (actor == "")
			return 0;
		final read = OsPkg.readFile(msgFile);
		if (read.value2 != null) {
			writeStderr('Warning: could not read commit message: ${read.value2.text()}\n');
			return 0;
		}
		final content = BytesPkg.newBuffer(read.value1).stringValue();
		final updated = appendExecutedByTrailer(content, actor);
		if (updated == null)
			return 0;
		final payload = BytesPkg.newBufferString(updated).bytes();
		final writeErr = OsPkg.writeFile(msgFile, payload, FsPkg.fileMode(COMMIT_MSG_MODE));
		if (writeErr != null)
			writeStderr('Warning: could not write commit message: ${writeErr.text()}\n');
		return 0;
	}

	/** Refuses writes to symlinks or foreign git-tracked hooks (`guardHookWritePath`, `cmd/bd/hooks.go:812-866`). */
	static function guardHookWritePath(hookPath:String, allowTracked:Bool):Null<String> {
		final lstat = OsPkg.lstat(hookPath);
		final lstatErr = lstat.value2;
		if (lstatErr != null) {
			if (OsPkg.isNotExist(lstatErr))
				return null;
			return 'failed to stat ${hookPath}: ${lstatErr.text()}';
		}
		final info = lstat.value1;
		if (info != null && info.mode().isSymlink()) {
			var target = "unresolvable target";
			final resolved = FilepathPkg.evalSymlinks(hookPath);
			if (resolved.value2 == null) {
				target = resolved.value1;
			} else {
				final link = OsPkg.readlink(hookPath);
				if (link.value2 == null)
					target = link.value1;
			}
			return
				'${hookPath} is a symlink to ${target}; writing would rewrite the link target, not the hook\nRemove the symlink (or leave that hook to its owner) and re-run';
		}
		if (allowTracked)
			return null;
		if (isGitTrackedFile(hookPath) && !isBdOwnedHookFile(hookPath))
			return
				'${hookPath} is tracked by git and not a bd-managed hook; bd will not modify committed files it does not own\nUntrack it (git rm --cached) or move hooks to an untracked directory and re-run';
		return null;
	}

	/** Reports whether `path` is managed by Beads (`isBdOwnedHookFile`, `cmd/bd/hooks.go:844-854`). */
	static function isBdOwnedHookFile(path:String):Bool {
		final content = readHookFileText(path);
		if (content == null)
			return false;
		if (content.indexOf(HOOK_SECTION_BEGIN_PREFIX) >= 0)
			return true;
		return isBdManagedHookContent(content);
	}

	/** Reports whether `path` is tracked in git (`isGitTrackedFile`, `cmd/bd/hooks.go:859-866`). */
	static function isGitTrackedFile(path:String):Bool {
		final dir = FilepathPkg.dir(path);
		final base = FilepathPkg.base(path);
		final cmd = ExecPkg.command("git", "-C", dir, "ls-files", "--error-unmatch", "--", base);
		return cmd.run() == null;
	}

	/**
		Copies non-Beads hooks from the currently effective hooks directory into
		`targetDir` before switching `core.hooksPath` (`preservePreexistingHooks`,
		`cmd/bd/hooks.go:997-1093`).
	**/
	static function preservePreexistingHooks(targetDir:String, directory:String, writeStdout:Null<String->Void>):Void {
		final currentDir = resolveHooksDir(directory);
		if (currentDir == null)
			return;
		final absTargetRes = FilepathPkg.abs(targetDir);
		if (absTargetRes.value2 != null)
			return;
		final absCurrentRes = FilepathPkg.abs(currentDir);
		if (absCurrentRes.value2 != null)
			return;
		final absTarget = absTargetRes.value1;
		final absCurrent = absCurrentRes.value1;
		if (absTarget == absCurrent)
			return;

		final repo = readGitRepository(directory);
		final repoRoot = repo == null ? "" : (repo.mainRepoRoot != "" ? repo.mainRepoRoot : repo.repoRoot);
		if (repoRoot != "") {
			final beadsAbs = absPathOrEmpty(FilepathPkg.join(repoRoot, ".beads", "hooks"));
			final sharedAbs = absPathOrEmpty(FilepathPkg.join(repoRoot, ".beads-hooks"));
			if (absCurrent == beadsAbs || absCurrent == sharedAbs)
				return;
		}

		final fromHusky = isHuskyDirNames(FilepathPkg.base(currentDir), FilepathPkg.base(FilepathPkg.dir(currentDir)));
		final readDirRes = OsPkg.readDir(currentDir);
		if (readDirRes.value2 != null)
			return;
		final entries = readDirRes.value1;
		for (index in 0...entries.length) {
			final entry = entries[index];
			final entryName = entry.name();
			if (entry.isDir() || StringTools.startsWith(entryName, ".") || StringTools.endsWith(entryName, ".sample"))
				continue;
			if (fromHusky && (entryName == "h" || entryName == "husky.sh"))
				continue;

			final srcPath = FilepathPkg.join(currentDir, entryName);
			final readRes = OsPkg.readFile(srcPath);
			if (readRes.value2 != null)
				continue;

			final preserved = shouldPreserveHookContent(BytesPkg.newBuffer(readRes.value1).stringValue(), fromHusky);
			if (preserved == null)
				continue;

			final dstPath = FilepathPkg.join(targetDir, entryName);
			final dstLstat = OsPkg.lstat(dstPath);
			if (dstLstat.value2 == null || !OsPkg.isNotExist(dstLstat.value2))
				continue;

			final writeErr = OsPkg.writeFile(dstPath, BytesPkg.newBufferString(preserved).bytes(), FsPkg.fileMode(HOOK_EXEC_MODE));
			if (writeErr != null) {
				writeStderr('Warning: failed to preserve ${entryName} hook from ${currentDir}: ${writeErr.text()}\n');
				continue;
			}
			final line = '  Preserving existing ${entryName} hook from ${currentDir}\n';
			if (writeStdout != null)
				writeStdout(line);
			else
				OsPkg.stdout.writeString(line);
		}

		fixHuskyHookLayout(currentDir, targetDir);
	}

	/** Repairs Husky v8 (`_/` symlink) and v9 (`h` dispatcher) layouts after preservation (`cmd/bd/hooks.go:1106-1177`). */
	static function fixHuskyHookLayout(sourceDir:String, targetDir:String):Void {
		final srcHelper = FilepathPkg.join(sourceDir, "_");
		final helperStat = OsPkg.stat(srcHelper);
		final helperInfo = helperStat.value1;
		if (helperStat.value2 == null && helperInfo != null && helperInfo.isDir()) {
			final tgtHelper = FilepathPkg.join(targetDir, "_");
			final tgtLstat = OsPkg.lstat(tgtHelper);
			final tgtErr = tgtLstat.value2;
			if (tgtErr != null && OsPkg.isNotExist(tgtErr)) {
				final relRes = FilepathPkg.rel(targetDir, srcHelper);
				if (relRes.value2 == null) {
					final symErr = OsPkg.symlink(relRes.value1, tgtHelper);
					if (symErr != null)
						writeStderr('Warning: failed to symlink husky helper directory: ${symErr.text()}\n');
				}
			}
		}

		final srcH = FilepathPkg.join(sourceDir, "h");
		final hRead = OsPkg.readFile(srcH);
		if (hRead.value2 != null)
			return;
		final hContent = BytesPkg.newBuffer(hRead.value1).stringValue();
		if (hContent.indexOf("dirname \"$(dirname") < 0)
			return;

		final userHooksDir = FilepathPkg.dir(sourceDir);
		final readDirRes = OsPkg.readDir(sourceDir);
		if (readDirRes.value2 != null)
			return;
		final entries = readDirRes.value1;
		for (index in 0...entries.length) {
			final entry = entries[index];
			final entryName = entry.name();
			if (entry.isDir() || entryName == "h")
				continue;
			final hookPath = FilepathPkg.join(targetDir, entryName);
			final hookLstat = OsPkg.lstat(hookPath);
			if (hookLstat.value2 != null || hookLstat.value1 == null || hookLstat.value1.mode().isSymlink())
				continue;
			final userHookPath = FilepathPkg.join(userHooksDir, entryName);
			final userRead = OsPkg.readFile(userHookPath);
			if (userRead.value2 != null)
				continue;
			var replacement = BytesPkg.newBuffer(userRead.value1).stringValue();
			if (!StringTools.startsWith(replacement, "#!"))
				replacement = "#!/usr/bin/env sh\n" + replacement;
			final writeErr = OsPkg.writeFile(hookPath, BytesPkg.newBufferString(replacement).bytes(), FsPkg.fileMode(HOOK_EXEC_MODE));
			if (writeErr != null)
				writeStderr('Warning: failed to replace husky v9 shim ${entryName}: ${writeErr.text()}\n');
		}
	}

	/** Configures `core.hooksPath` to the absolute `.beads/hooks` or `.beads-hooks` path (`cmd/bd/hooks.go:1279-1319`). */
	static function configureHooksPath(directory:String, isBeads:Bool):Null<String> {
		final repo = readGitRepository(directory);
		final repoRoot = repo == null ? "" : (repo.mainRepoRoot != "" ? repo.mainRepoRoot : repo.repoRoot);
		if (repoRoot == "")
			return "not in a git repository";
		final absHooksPath = isBeads ? FilepathPkg.join(repoRoot, ".beads", "hooks") : FilepathPkg.join(repoRoot, ".beads-hooks");
		final cmd = ExecPkg.command("git", "config", "core.hooksPath", absHooksPath);
		cmd.dir = repoRoot;
		final res = cmd.combinedOutput();
		if (res.value2 != null) {
			final outText = BytesPkg.newBuffer(res.value1).stringValue();
			return 'git config failed: ${res.value2.message} (output: ${outText})';
		}
		return null;
	}

	/**
		Unsets `core.hooksPath` when it points to a Beads-managed directory and
		unsets `beads.role` when set (`resetHooksPathIfBeadsManaged`, `cmd/bd/hooks.go:1394-1444`).
	**/
	static function resetHooksPathIfBeadsManaged(directory:String):Null<String> {
		final repo = readGitRepository(directory);
		final repoRoot = repo == null ? "" : (repo.mainRepoRoot != "" ? repo.mainRepoRoot : repo.repoRoot);
		if (repoRoot == "")
			return null;

		final failures = new Array<String>();

		final getPathCmd = ExecPkg.command("git", "config", "--get", "core.hooksPath");
		getPathCmd.dir = repoRoot;
		final pathRes = getPathCmd.output();
		if (pathRes.value2 == null) {
			final hooksPath = goTrimSpace(BytesPkg.newBuffer(pathRes.value1).stringValue());
			if (isBeadsManagedHooksPath(resolveExistingPrefix(repoRoot), hooksPath, resolveExistingPrefix(hooksPath))) {
				final unsetCmd = ExecPkg.command("git", "config", "--unset", "core.hooksPath");
				unsetCmd.dir = repoRoot;
				final unsetRes = unsetCmd.combinedOutput();
				if (unsetRes.value2 != null) {
					final outText = goTrimSpace(BytesPkg.newBuffer(unsetRes.value1).stringValue());
					failures.push('core.hooksPath: ${unsetRes.value2.message} (output: ${outText})');
				}
			}
		}

		final getRoleCmd = ExecPkg.command("git", "config", "--get", "beads.role");
		getRoleCmd.dir = repoRoot;
		final roleGetRes = getRoleCmd.output();
		if (roleGetRes.value2 == null) {
			final unsetRoleCmd = ExecPkg.command("git", "config", "--unset", "beads.role");
			unsetRoleCmd.dir = repoRoot;
			final unsetRoleRes = unsetRoleCmd.combinedOutput();
			if (unsetRoleRes.value2 != null) {
				final outText = goTrimSpace(BytesPkg.newBuffer(unsetRoleRes.value1).stringValue());
				failures.push('beads.role: ${unsetRoleRes.value2.message} (output: ${outText})');
			}
		}

		return failures.length > 0 ? failures.join("; ") : null;
	}

	/**
		Replaces the longest existing ancestor of an absolute `path` with its
		symlink-resolved form (`resolveExistingPrefix`, `cmd/bd/doctor/git.go:746-765`).
	**/
	static function resolveExistingPrefix(path:String):String {
		if (path == "" || !FilepathPkg.isAbs(path))
			return path;
		var current = FilepathPkg.clean(path);
		var trailing = "";
		while (true) {
			final resolved = FilepathPkg.evalSymlinks(current);
			if (resolved.value2 == null)
				return trailing == "" ? resolved.value1 : FilepathPkg.join(resolved.value1, trailing);
			final parent = FilepathPkg.dir(current);
			if (parent == current)
				return FilepathPkg.clean(path);
			final base = FilepathPkg.base(current);
			trailing = trailing == "" ? base : FilepathPkg.join(base, trailing);
			current = parent;
		}
	}

	/** Resolves `.beads` honoring `-C`/`--directory` (`applyChangeDirSelection`, `cmd/bd/main.go:815-830`). */
	static function resolveHookBeadsDir(directory:String):String {
		final trimmed = goTrimSpace(directory);
		if (trimmed != "") {
			final abs = FilepathPkg.abs(trimmed);
			return BeadsDirSearch.findBeadsDirFrom(abs.value2 == null ? abs.value1 : trimmed);
		}
		return BeadsDirSearch.findBeadsDir();
	}

	/** Builds child `bd export`/`bd import` env with `BD_GIT_HOOK` stripped and `BEADS_DIR` pinned when `-C` resolved a workspace. */
	static function hookSubprocessEnv(beadsDir:String):go.NativeStringSlice {
		final strip = beadsDir != "" ? ["BD_GIT_HOOK", "BEADS_DIR"] : ["BD_GIT_HOOK"];
		final filtered = filterHookSubprocessEnv(processEnv(), strip);
		if (beadsDir != "")
			filtered.push('BEADS_DIR=${beadsDir}');
		return go.NativeStringSlice.fromArray(filtered);
	}

	/** Optional non-blocking `pre-commit` JSONL export (`cmd/bd/hooks.go:1519-1585`). */
	static function exportJsonlForCommit(directory:String):Void {
		final beadsDir = resolveHookBeadsDir(directory);
		final config = beadsDir != "" ? LayeredConfig.forWorkspace(beadsDir) : LayeredConfig.atStartup();
		if (!config.getBool("export.auto") || beadsDir == "")
			return;
		var exportPath = config.getString("export.path");
		if (exportPath == "")
			exportPath = "issues.jsonl";
		final fullPath = FilepathPkg.join(beadsDir, exportPath);
		if (isExportFileStagedForDeletion(fullPath))
			return;
		if (!preCommitHasStagedBeadsFiles(beadsDir))
			return;
		final repoDir = FilepathPkg.dir(beadsDir);
		warnJsonlWithoutDoltRemote("pre-commit auto-export", config, repoDir);
		final cmd = ExecPkg.command(currentExecutable(), "export", "-o", fullPath);
		cmd.dir = repoDir;
		cmd.env = hookSubprocessEnv(goTrimSpace(directory) != "" ? beadsDir : "");
		final errStream = OsPkg.stderr;
		if (errStream != null)
			cmd.stderrFile = errStream;
		final runErr = cmd.run();
		if (runErr != null) {
			writeStderr('beads: pre-commit export warning: ${runErr.message}\n');
			return;
		}
		if (config.getBool("export.git-add") && !config.getBool("no-git-ops"))
			gitAddFile(fullPath);
	}

	/** Optional non-blocking legacy JSONL sync import (`cmd/bd/hooks.go:1651-1692`). */
	static function importJsonlForSync(reason:String, directory:String):Void {
		final beadsDir = resolveHookBeadsDir(directory);
		if (beadsDir == "")
			return;
		final config = LayeredConfig.forWorkspace(beadsDir);
		if (!config.getBool("import.auto"))
			return;
		if (resolveSyncRemote(config) != "")
			return;
		final fullPath = syncImportJsonlPath(beadsDir, config);
		final stat = OsPkg.stat(fullPath);
		final info = stat.value1;
		if (stat.value2 != null || info == null || StrconvPkg.formatInt(info.size(), 10) == "0")
			return;
		final repoDir = FilepathPkg.dir(beadsDir);
		warnJsonlWithoutDoltRemote('${reason} JSONL import', config, repoDir);
		final cmd = ExecPkg.command(currentExecutable(), "import", "--quiet", fullPath);
		cmd.dir = repoDir;
		cmd.env = hookSubprocessEnv(goTrimSpace(directory) != "" ? beadsDir : "");
		final res = cmd.combinedOutput();
		if (res.value2 == null)
			return;
		final outText = BytesPkg.newBuffer(res.value1).stringValue();
		if (outText.indexOf("nothing to commit") >= 0)
			return;
		writeStderr('beads: ${reason} import warning: ${res.value2.message}\n${outText}');
	}

	static function syncImportJsonlPath(beadsDir:String, config:LayeredConfig):String {
		if (config.source("import.path") == DefaultSource) {
			final exportPath = config.getString("export.path");
			if (exportPath != "")
				return FilepathPkg.join(beadsDir, exportPath);
		}
		var importPath = config.getString("import.path");
		if (importPath == "")
			importPath = "issues.jsonl";
		return FilepathPkg.join(beadsDir, importPath);
	}

	static function resolveSyncRemote(config:LayeredConfig):String {
		final primary = config.getString("sync.remote");
		if (primary != "")
			return primary;
		return config.getString("sync.git-remote");
	}

	static function warnJsonlWithoutDoltRemote(reason:String, config:LayeredConfig, repoDir:String):Void {
		if (config.getBool("no-git-ops") || resolveSyncRemote(config) != "" || !isGitRepoIn(repoDir))
			return;
		writeStderr('beads: ${reason} warning: no Dolt remote configured.\n');
		writeStderr("beads: .beads/issues.jsonl is an export, not cross-machine sync or source of truth.\n");
		final origin = commandOutputIn(repoDir, "git", ["remote", "get-url", "origin"]);
		if (origin != null) {
			final trimmed = goTrimSpace(origin);
			if (trimmed != "") {
				writeStderr('beads: repair: bd dolt remote add origin ${normalizeRemoteUrl(trimmed)} && bd dolt push\n');
				return;
			}
		}
		writeStderr("beads: repair: add a git origin, then run 'bd dolt remote add origin <git-remote-url>' and 'bd dolt push'.\n");
	}

	/** Preserves inherited `GIT_INDEX_FILE` so staged deletions in the pending index are seen (`cmd/bd/hooks.go:1600-1605`). */
	static function isExportFileStagedForDeletion(fullPath:String):Bool {
		final cmd = ExecPkg.command("git", "diff", "--cached", "--diff-filter=D", "--name-only", "--", FilepathPkg.base(fullPath));
		cmd.dir = FilepathPkg.dir(fullPath);
		final res = cmd.output();
		return res.value2 == null && BytesPkg.newBuffer(res.value1).stringValue().length > 0;
	}

	static function preCommitHasStagedBeadsFiles(beadsDir:String):Bool {
		var cmdDir = FilepathPkg.dir(beadsDir);
		final hookRoot = hookWorkTreeRoot();
		if (hookRoot != "")
			cmdDir = hookRoot;
		final cmd = ExecPkg.command("git", "diff", "--cached", "--name-only", "--", ".beads");
		cmd.dir = cmdDir;
		cmd.env = go.NativeStringSlice.fromArray(filterHookSubprocessEnv(processEnv(), GIT_HOOK_SCRUB_VARS));
		final res = cmd.output();
		if (res.value2 != null)
			return false;
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()) != "";
	}

	/** Best-effort `git add` matching `cmd/bd/export_auto.go:674-719` (cross-worktree and index.lock safe). */
	static function gitAddFile(path:String):Void {
		final wt = hookWorkTreeRoot();
		if (wt != "" && !pathInsideDir(path, wt))
			return;
		final scrubbed = go.NativeStringSlice.fromArray(filterHookSubprocessEnv(processEnv(), GIT_HOOK_SCRUB_VARS));
		final lockPath = gitIndexLockPath(path, scrubbed);
		if (lockPath != "" && OsPkg.stat(lockPath).value2 == null)
			return;
		final deadline = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final cmd = ExecPkg.commandContext(deadline.context, "git", "add", "--", FilepathPkg.base(path));
		cmd.dir = FilepathPkg.dir(path);
		cmd.env = scrubbed;
		cmd.combinedOutput();
		deadline.cancel();
	}

	static function gitIndexLockPath(path:String, env:go.NativeStringSlice):String {
		final deadline = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final cmd = ExecPkg.commandContext(deadline.context, "git", "rev-parse", "--git-dir");
		cmd.dir = FilepathPkg.dir(path);
		cmd.env = env;
		final res = cmd.combinedOutput();
		deadline.cancel();
		if (res.value2 != null)
			return "";
		var gitDir = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
		if (gitDir == "")
			return "";
		if (!FilepathPkg.isAbs(gitDir))
			gitDir = FilepathPkg.join(FilepathPkg.dir(path), gitDir);
		return FilepathPkg.join(gitDir, "index.lock");
	}

	static function hookWorkTreeRoot():String {
		final gitDir = OsPkg.getenv("GIT_DIR");
		if (gitDir == "")
			return "";
		var root = "";
		final read = OsPkg.readFile(FilepathPkg.join(gitDir, "gitdir"));
		if (read.value2 == null) {
			final dotGit = goTrimSpace(BytesPkg.newBuffer(read.value1).stringValue());
			if (dotGit != "")
				root = FilepathPkg.dir(dotGit);
		}
		if (root == "" && FilepathPkg.base(gitDir) == ".git")
			root = FilepathPkg.dir(gitDir);
		if (root == "")
			return "";
		final abs = FilepathPkg.abs(root);
		return abs.value2 == null ? abs.value1 : "";
	}

	static function pathInsideDir(path:String, dir:String):Bool {
		final absPathRes = FilepathPkg.abs(path);
		final absDirRes = FilepathPkg.abs(dir);
		if (absPathRes.value2 != null || absDirRes.value2 != null)
			return false;
		var absPath = absPathRes.value1;
		var absDir = absDirRes.value1;
		final resolvedParent = FilepathPkg.evalSymlinks(FilepathPkg.dir(absPath));
		if (resolvedParent.value2 == null)
			absPath = FilepathPkg.join(resolvedParent.value1, FilepathPkg.base(absPath));
		final resolvedDir = FilepathPkg.evalSymlinks(absDir);
		if (resolvedDir.value2 == null)
			absDir = resolvedDir.value1;
		final sep = Sys.systemName() == "Windows" ? "\\" : "/";
		return absPath == absDir || StringTools.startsWith(absPath, absDir + sep);
	}

	static function isGitRepoIn(dir:String):Bool {
		final cmd = ExecPkg.command("git", "rev-parse", "--git-dir");
		if (dir != "")
			cmd.dir = dir;
		return cmd.run() == null;
	}

	static function resolveHooksDirResult(directory:String):HooksDirResult {
		final workDir = effectiveWorkDir(directory);
		final configured = commandOutputIn(workDir, "git", ["config", "--get", "core.hooksPath"]);
		if (configured != null) {
			final raw = goTrimSpace(configured);
			if (raw != "") {
				final homeResult = OsPkg.userHomeDir();
				final homeDir = homeResult.value2 == null ? homeResult.value1 : "";
				final hooksPath = expandLeadingTilde(raw, homeDir);
				if (FilepathPkg.isAbs(hooksPath))
					return HooksDirFound(hooksPath);
				return switch readGitRepositoryResult(directory) {
					case GitRepoFailed(message):
						HooksDirFailed(message);
					case GitRepoFound(repo):
						final joined = FilepathPkg.join(repo.repoRoot, hooksPath);
						final abs = FilepathPkg.abs(joined);
						HooksDirFound(abs.value2 == null ? abs.value1 : joined);
				};
			}
		}
		return switch readGitRepositoryResult(directory) {
			case GitRepoFailed(message):
				HooksDirFailed(message);
			case GitRepoFound(repo):
				HooksDirFound(FilepathPkg.join(repo.commonDir, "hooks"));
		};
	}

	static function readGitRepository(directory:String = ""):Null<GitRepoContext> {
		return switch readGitRepositoryResult(directory) {
			case GitRepoFound(repo): repo;
			case GitRepoFailed(_): null;
		};
	}

	static function readGitRepositoryResult(directory:String = ""):GitRepoResult {
		final workDir = effectiveWorkDir(directory);
		final cmd = ExecPkg.command("git", "rev-parse", "--git-dir", "--git-common-dir", "--show-toplevel");
		if (workDir != "")
			cmd.dir = workDir;
		final res = cmd.output();
		if (res.value2 != null)
			return GitRepoFailed('not a git repository: ${res.value2.message}');
		final out = BytesPkg.newBuffer(res.value1).stringValue();
		final lines = goTrimSpace(out).split("\n");
		if (lines.length < 3)
			return GitRepoFailed('unexpected git rev-parse output: got ${lines.length} lines, expected 3');

		final gitDirRaw = goTrimSpace(lines[0]);
		final commonRaw = goTrimSpace(lines[1]);
		final repoRootRaw = goTrimSpace(lines[2]);

		final commonCandidate = workDir != "" && !FilepathPkg.isAbs(commonRaw) ? FilepathPkg.join(workDir, commonRaw) : commonRaw;
		final commonAbsRes = FilepathPkg.abs(commonCandidate);
		if (commonAbsRes.value2 != null)
			return GitRepoFailed('failed to resolve common dir path: ${commonAbsRes.value2.message}');
		final commonDir = commonAbsRes.value1;

		final gitDirCandidate = workDir != "" && !FilepathPkg.isAbs(gitDirRaw) ? FilepathPkg.join(workDir, gitDirRaw) : gitDirRaw;
		final gitDirAbsRes = FilepathPkg.abs(gitDirCandidate);
		if (gitDirAbsRes.value2 != null)
			return GitRepoFailed('failed to resolve git dir path: ${gitDirAbsRes.value2.message}');
		final gitDirAbs = gitDirAbsRes.value1;

		final isWorktree = gitDirAbs != commonDir;
		var repoRoot = normalizeGitPath(repoRootRaw);
		final evalRes = FilepathPkg.evalSymlinks(repoRoot);
		if (evalRes.value2 == null)
			repoRoot = evalRes.value1;
		final canonical = GitContext.canonicalizeCase(repoRoot);
		if (canonical != "")
			repoRoot = canonical;

		final mainRepoRoot = isWorktree ? FilepathPkg.dir(commonDir) : repoRoot;
		return GitRepoFound({
			commonDir: commonDir,
			repoRoot: repoRoot,
			mainRepoRoot: mainRepoRoot,
			isWorktree: isWorktree
		});
	}

	static function effectiveWorkDir(directory:String):String {
		final trimmed = goTrimSpace(directory);
		if (trimmed == "")
			return "";
		final abs = FilepathPkg.abs(trimmed);
		return abs.value2 == null ? abs.value1 : trimmed;
	}

	static function normalizeGitPath(path:String):String {
		if (Sys.systemName() != "Windows")
			return path;
		if (path.length >= 3 && path.charAt(0) == "/" && path.charAt(2) == "/")
			return path.charAt(1).toUpperCase() + ":" + StringTools.replace(path.substr(2), "/", "\\");
		return StringTools.replace(path, "/", "\\");
	}

	static function absPathOrEmpty(path:String):String {
		final abs = FilepathPkg.abs(path);
		return abs.value2 == null ? abs.value1 : "";
	}

	static function readHookFileText(path:String):Null<String> {
		final read = OsPkg.readFile(path);
		return read.value2 != null ? null : BytesPkg.newBuffer(read.value1).stringValue();
	}

	static function currentExecutable():String {
		final exe = OsPkg.executable();
		return exe.value2 == null && exe.value1 != "" ? exe.value1 : "bd";
	}

	static function processEnv():Array<String> {
		final nativeEnv = OsPkg.environ();
		return [for (index in 0...nativeEnv.length) nativeEnv[index]];
	}

	static function commandOutputIn(dir:String, name:String, arguments:Array<String>):Null<String> {
		final cmd = arguments.length == 0 ? ExecPkg.command(name) : ExecPkg.command(name, ...arguments);
		if (dir != "")
			cmd.dir = dir;
		final res = cmd.output();
		return res.value2 != null ? null : BytesPkg.newBuffer(res.value1).stringValue();
	}

	static function writeStderr(text:String):Void {
		final stream = OsPkg.stderr;
		if (stream != null)
			stream.writeString(text);
	}
}
