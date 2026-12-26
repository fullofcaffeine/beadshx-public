package beadshx.cli;

import beadshx.cli.HooksView.GIT_HOOK_SCRUB_VARS;
import beadshx.cli.HooksView.appendExecutedByTrailer;
import beadshx.cli.HooksView.expandLeadingTilde;
import beadshx.cli.HooksView.filterHookSubprocessEnv;
import beadshx.cli.HooksView.hasAnyExecuteBit;
import beadshx.cli.HooksView.isBdManagedHookContent;
import beadshx.cli.HooksView.normalizeRemoteUrl;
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

/**
	Confined `@:goNative` runner for `bd hooks run <hook-name> [args...]`
	(`cmd/bd/hooks.go:1450-1894` and `internal/git/gitdir.go:125-169`).

	Why: keeps all direct `os`, `os/exec`, and `path/filepath` interactions
	inside one `@:goNative` boundary while `HooksView.hx` holds the pure,
	target-neutral hook parsing, trailer formatting, tilde expansion, and
	environment filtering rules.
**/
@:goNative
final class GitHooksRunner {
	/**
		Resolves the active git hooks directory (`internal/git/gitdir.go:125-169`).

		Checks `git config --get core.hooksPath` first, expanding a leading `~`
		against the user's home directory and resolving relative paths against the
		repository root (`git rev-parse --show-toplevel`). Otherwise falls back to
		`<git-common-dir>/hooks` so hooks remain shared across linked worktrees.

		@return Resolved hooks directory path, or `null` when outside a git repository.
	**/
	public static function resolveHooksDir():Null<String> {
		final configured = commandOutput("git", ["config", "--get", "core.hooksPath"]);
		if (configured != null) {
			final raw = goTrimSpace(configured);
			if (raw != "") {
				final homeResult = OsPkg.userHomeDir();
				final homeDir = homeResult.value2 == null ? homeResult.value1 : "";
				final hooksPath = expandLeadingTilde(raw, homeDir);
				if (FilepathPkg.isAbs(hooksPath))
					return hooksPath;
				final repo = readGitRepository();
				if (repo == null)
					return null;
				final joined = FilepathPkg.join(repo.repoRoot, hooksPath);
				final abs = FilepathPkg.abs(joined);
				return abs.value2 == null ? abs.value1 : joined;
			}
		}
		final repo = readGitRepository();
		if (repo == null)
			return null;
		return FilepathPkg.join(repo.commonDir, "hooks");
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
			case "pre-push": runPrePush(hookArgs);
			case "post-checkout": runPostCheckout(hookArgs, directory);
			case "prepare-commit-msg": runPrepareCommitMsg(hookArgs);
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
		final hooksDir = resolveHooksDir();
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
		final hooksDir = resolveHooksDir();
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
		@return Exit code from `pre-push.old`, or `0` when absent.
	**/
	public static function runPrePush(hookArgs:Array<String>):Int {
		final hooksDir = resolveHooksDir();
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
		final hooksDir = resolveHooksDir();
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
		@return Exit code (`0` unless `prepare-commit-msg.old` fails).
	**/
	public static function runPrepareCommitMsg(hookArgs:Array<String>):Int {
		final hooksDir = resolveHooksDir();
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
		final writeErr = OsPkg.writeFile(msgFile, payload, FsPkg.fileMode(384));
		if (writeErr != null)
			writeStderr('Warning: could not write commit message: ${writeErr.text()}\n');
		return 0;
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

	static function readGitRepository():Null<{commonDir:String, repoRoot:String}> {
		final out = commandOutput("git", ["rev-parse", "--git-dir", "--git-common-dir", "--show-toplevel"]);
		if (out == null)
			return null;
		final lines = goTrimSpace(out).split("\n");
		if (lines.length < 3)
			return null;
		final commonRaw = goTrimSpace(lines[1]);
		final commonAbs = FilepathPkg.abs(commonRaw);
		if (commonAbs.value2 != null)
			return null;
		return {commonDir: commonAbs.value1, repoRoot: goTrimSpace(lines[2])};
	}

	static function currentExecutable():String {
		final exe = OsPkg.executable();
		return exe.value2 == null && exe.value1 != "" ? exe.value1 : "bd";
	}

	static function processEnv():Array<String> {
		final nativeEnv = OsPkg.environ();
		return [for (index in 0...nativeEnv.length) nativeEnv[index]];
	}

	static function commandOutput(name:String, arguments:Array<String>):Null<String> {
		return commandOutputIn("", name, arguments);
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
