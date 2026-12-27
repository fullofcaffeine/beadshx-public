package beadshx.cli;

import beadshx.cli.ResetView.RESET_HOOK_NAMES;
import beadshx.cli.ResetView.ResetItem;
import beadshx.cli.ResetView.classifyResetHookContent;
import beadshx.cli.ResetView.refuseGlobalBeadsDir;
import beadshx.cli.ResetView.renderResetNotGitRepoJson;
import beadshx.cli.ResetView.renderResetNotInitializedHuman;
import beadshx.cli.ResetView.renderResetNotInitializedJson;
import beadshx.cli.ResetView.renderResetPreviewHuman;
import beadshx.cli.ResetView.renderResetPreviewJson;
import beadshx.cli.ResetView.renderResetResultHuman;
import beadshx.cli.ResetView.renderResetResultJson;
import beadshx.cli.ResetView.resetBeadsDirItem;
import beadshx.cli.ResetView.resetItemForHook;
import beadshx.cli.ResetView.resetWorktreesItem;
import beadshx.cli.commands.CommandContext;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
import beadshx.workspace.BeadsDirSearch;
import beadshx.workspace.GitContext;

/**
	Confined `@:goNative` runner for `bd admin reset [--force]`
	(`cmd/bd/reset.go:59-414`, `internal/utils/path.go:146-176`).

	Why: isolates all filesystem reads/deletions, git repository inspection,
	worktree common-dir resolution, and symlink/case-normalized path comparison
	behind one `@:goNative` boundary while `ResetView.hx` remains 100% pure
	target-neutral Haxe.
**/
@:goNative
final class ResetRunner {
	/**
		Executes the post-mode-guard body of `bd admin reset [--force]`
		(`cmd/bd/reset.go:59-103`).

		Verifies git repository context, resolves `.beads` (honoring `-C` and
		linked worktrees), enforces the user-global `~/.beads` guard, collects
		only bd-owned hooks / sync worktrees / `.beads`, and runs either zero-mutation
		dry-run preview or destructive `--force` cleanup.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit code (`0` on preview/completion/not-initialized, `1` on guard/repo error).
	**/
	public static function run(ctx:CommandContext, invocation:Invocation):Int {
		final workDir = goTrimSpace(invocation.directory);
		final gitRepo = resolveGitContext(workDir);
		if (gitRepo == null) {
			if (invocation.output == Json) {
				ctx.writeRenderedJsonStdout(Success(renderResetNotGitRepoJson()));
				return 1;
			}
			return ctx.runFailure(Human, handleError(UsageInvalidArguments, CauseMessage("not a git repository")));
		}

		final beadsDir = resolveBeadsDir(workDir);
		if (beadsDir == "") {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(renderResetNotInitializedJson()));
			ctx.output.writeStdout(renderResetNotInitializedHuman());
			return 0;
		}

		final homeRes = OsPkg.userHomeDir();
		final home = homeRes.value2 == null ? homeRes.value1 : "";
		final repoRoot = gitRepo.repoRoot != "" ? gitRepo.repoRoot : FilepathPkg.dir(gitRepo.commonDir);
		final globalRefusal = refuseGlobalBeadsDir(beadsDir, repoRoot, home, (left, right) -> FilepathPkg.join(left, right), pathsEqualNative);
		if (globalRefusal != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(globalRefusal));

		final collected = collectResetItems(gitRepo.commonDir, beadsDir);
		if (!invocation.resetForce)
			return showPreview(ctx, invocation, collected.items, collected.preserved);

		return performReset(ctx, invocation, collected.items, collected.preserved);
	}

	/**
		Inspects `<gitCommonDir>/hooks`, `<gitCommonDir>/beads-worktrees`, and
		`beadsDir` to build the removal and preservation lists (`collectResetItems`,
		`cmd/bd/reset.go:116-161`).

		@param gitCommonDir Absolute common git directory shared across worktrees.
		@param beadsDir Resolved `.beads` directory path.
		@return Items to remove and user-owned hooks with Beads sections to preserve.
	**/
	public static function collectResetItems(gitCommonDir:String, beadsDir:String):{items:Array<ResetItem>, preserved:Array<ResetItem>} {
		final items = new Array<ResetItem>();
		final preserved = new Array<ResetItem>();
		final hooksDir = FilepathPkg.join(gitCommonDir, "hooks");
		for (hookName in RESET_HOOK_NAMES) {
			final hookPath = FilepathPkg.join(hooksDir, hookName);
			if (OsPkg.stat(hookPath).value2 != null)
				continue;
			final read = OsPkg.readFile(hookPath);
			if (read.value2 != null)
				continue;
			final content = BytesPkg.newBuffer(read.value1).stringValue();
			final disposition = resetItemForHook(hookName, hookPath, classifyResetHookContent(content));
			if (disposition.remove != null)
				items.push(disposition.remove);
			if (disposition.preserve != null)
				preserved.push(disposition.preserve);
		}

		final worktreesDir = FilepathPkg.join(gitCommonDir, "beads-worktrees");
		final wtStat = OsPkg.stat(worktreesDir);
		if (wtStat.value2 == null && wtStat.value1 != null && wtStat.value1.isDir())
			items.push(resetWorktreesItem(worktreesDir));

		items.push(resetBeadsDirItem(beadsDir));
		return {items: items, preserved: preserved};
	}

	/**
		Compares two filesystem paths for equality after resolving to absolute
		paths, evaluating symlinks when possible, and folding case on macOS and
		Windows (`utils.PathsEqual`, `internal/utils/path.go:146-176`).

		@param left First filesystem path.
		@param right Second filesystem path.
		@return `true` when both paths identify the same location.
	**/
	public static function pathsEqualNative(left:String, right:String):Bool {
		return normalizePathNative(left) == normalizePathNative(right);
	}

	/** Prints the zero-mutation dry-run preview in human or JSON format. */
	static function showPreview(ctx:CommandContext, invocation:Invocation, items:Array<ResetItem>, preserved:Array<ResetItem>):Int {
		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderResetPreviewJson(items, preserved)));
		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(renderResetPreviewHuman(items, preserved, text -> styles.renderWarn(text), text -> styles.renderFail(text),
			text -> styles.renderPass(text)));
		return 0;
	}

	/** Executes destructive `--force` cleanup, restoring any `.backup` hooks displaced by bd. */
	static function performReset(ctx:CommandContext, invocation:Invocation, items:Array<ResetItem>, preserved:Array<ResetItem>):Int {
		final errors = new Array<String>();
		final removedLines = new Array<String>();
		final styles = ctx.terminalStyles();
		final isJson = invocation.output == Json;

		for (item in items) {
			switch item.type {
				case "hook":
					final rmErr = OsPkg.remove(item.path);
					if (rmErr != null) {
						errors.push('failed to remove hook ${item.path}: ${rmErr.text()}');
					} else if (!isJson) {
						removedLines.push('${styles.renderPass("✓")} Removed ${FilepathPkg.base(item.path)}\n');
					}
					final backupPath = item.path + ".backup";
					if (OsPkg.stat(backupPath).value2 == null) {
						if (OsPkg.rename(backupPath, item.path) == null && !isJson)
							removedLines.push("  Restored backup hook\n");
					}
				case "worktrees":
					final rmErr = OsPkg.removeAll(item.path);
					if (rmErr != null) {
						errors.push('failed to remove worktrees: ${rmErr.text()}');
					} else if (!isJson) {
						removedLines.push('${styles.renderPass("✓")} Removed sync worktrees\n');
					}
				case "directory":
					final rmErr = OsPkg.removeAll(item.path);
					if (rmErr != null) {
						errors.push('failed to remove .beads: ${rmErr.text()}');
					} else if (!isJson) {
						removedLines.push('${styles.renderPass("✓")} Removed .beads directory\n');
					}
				case _:
			}
		}

		if (isJson)
			return ctx.writeRenderedJsonStdout(Success(renderResetResultJson(preserved, errors)));

		ctx.output.writeStdout(renderResetResultHuman(removedLines, preserved, errors, text -> styles.renderPass(text)));
		return 0;
	}

	/** Resolves git common dir and canonical repo root, honoring `-C <workDir>` when non-empty. */
	static function resolveGitContext(workDir:String):Null<{commonDir:String, repoRoot:String}> {
		if (workDir == "") {
			final common = GitContext.commonDirectory();
			if (common == null || common == "")
				return null;
			return {commonDir: common, repoRoot: GitContext.repositoryRoot()};
		}
		final cmd = ExecPkg.command("git", "rev-parse", "--git-dir", "--git-common-dir", "--show-toplevel");
		cmd.dir = workDir;
		final res = cmd.output();
		if (res.value2 != null)
			return null;
		final lines = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()).split("\n");
		if (lines.length < 3)
			return null;
		final commonRaw = goTrimSpace(lines[1]);
		final commonCandidate = FilepathPkg.isAbs(commonRaw) ? commonRaw : FilepathPkg.join(workDir, commonRaw);
		final commonAbs = FilepathPkg.abs(commonCandidate);
		if (commonAbs.value2 != null)
			return null;
		var root = goTrimSpace(lines[2]);
		final resolved = FilepathPkg.evalSymlinks(root);
		if (resolved.value2 == null)
			root = resolved.value1;
		final canonical = GitContext.canonicalizeCase(root);
		if (canonical != "")
			root = canonical;
		return {commonDir: commonAbs.value1, repoRoot: root};
	}

	/** Resolves `.beads` honoring `BEADS_DIR`, `-C <workDir>`, and linked git worktree fallbacks. */
	static function resolveBeadsDir(workDir:String):String {
		if (OsPkg.getenv("BEADS_DIR") != "")
			return BeadsDirSearch.findBeadsDir();
		if (workDir != "") {
			final abs = FilepathPkg.abs(workDir);
			return BeadsDirSearch.findBeadsDirFrom(abs.value2 == null ? abs.value1 : workDir);
		}
		return BeadsDirSearch.findBeadsDir();
	}

	/** Port of `utils.NormalizePathForComparison` (`internal/utils/path.go:146-170`). */
	static function normalizePathNative(path:String):String {
		if (path == "")
			return "";
		final absRes = FilepathPkg.abs(path);
		final absPath = absRes.value2 == null ? absRes.value1 : path;
		final evalRes = FilepathPkg.evalSymlinks(absPath);
		var canonical = evalRes.value2 == null ? evalRes.value1 : absPath;
		final system = Sys.systemName();
		if (system == "Mac" || system == "Windows")
			canonical = canonical.toLowerCase();
		return canonical;
	}
}
