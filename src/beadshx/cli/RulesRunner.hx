package beadshx.cli;

import beadshx.cli.InitRunner;
import beadshx.cli.RulesAnalyzer.AuditResult;
import beadshx.cli.RulesAnalyzer.RuleFile;
import beadshx.cli.RulesAnalyzer.auditParsedRules;
import beadshx.cli.RulesAnalyzer.emptyMissingDirAuditResult;
import beadshx.cli.RulesAnalyzer.parseRuleContent;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.store.AtomicFileWriter;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
import haxe.Int64;

/**
	Confined `@:goNative` filesystem runner for `bd rules audit` and
	`bd rules compact` (`cmd/bd/rules.go`).

	Why: keeps all `os.ReadDir`, `os.ReadFile`, `os.WriteFile` (`0600`), and
	`os.Remove` calls inside one `@:goNative` boundary while `RulesAnalyzer.hx`
	and `RulesView.hx` remain 100% pure and testable under `--interp`.
**/
@:goNative
final class RulesRunner {
	/** Mode `0600` matching upstream `os.WriteFile(outPath, []byte(merged), 0o600)`. */
	static inline final RULE_FILE_MODE = 0x180;

	/** Upper bound on a single rule markdown file read (4 MiB) to avoid OOM/FIFO hangs. */
	static inline final MAX_RULE_FILE_BYTES = 4 * 1024 * 1024;

	/**
		Reads all `.md` files in `displayPath` (resolved relative to `-C` /
		`directory` when relative), runs contradiction and merge analysis, and
		returns an `AuditResult` (`RunAudit`, `cmd/bd/rules.go:539-578`).

		A nonexistent directory returns `emptyMissingDirAuditResult()` with no error.
		Refuses symlinked rules directories, symlinked or non-regular `.md` entries,
		and oversized rule files.

		@param displayPath Path passed via `--path` (default `".claude/rules/"`).
		@param directory Optional `-C` / `--directory` flag value.
		@param threshold Jaccard similarity threshold (default `0.6`).
		@param warnStderr Callback for per-file read skip warnings (`Warning: skipping ...`).
		@return `Success(AuditResult)` or `Failure(message)`.
	**/
	public static function runAudit(displayPath:String, directory:String, threshold:Float, warnStderr:String->Void):StoreResult<AuditResult> {
		final fsDir = resolveFsPath(displayPath, directory);
		final dirRefusal = refuseSymlinkDir(displayPath, directory, fsDir);
		if (dirRefusal != null)
			return Failure('read rules directory ${displayPath}: ${dirRefusal}');

		final readDirRes = OsPkg.readDir(fsDir);
		final dirErr = readDirRes.value2;
		if (dirErr != null) {
			if (OsPkg.isNotExist(dirErr))
				return Success(emptyMissingDirAuditResult());
			return Failure('read rules directory ${displayPath}: ${dirErr.text()}');
		}

		final entries = readDirRes.value1;
		final rules = new Array<RuleFile>();
		for (i in 0...entries.length) {
			final entry = entries[i];
			final name = entry.name();
			if (entry.isDir() || !StringTools.endsWith(name, ".md"))
				continue;
			if (!isSafeRuleFileName(name)) {
				warnStderr('Warning: skipping ${name}: invalid rule filename\n');
				continue;
			}
			final fsPath = FilepathPkg.join(fsDir, name);
			final shownPath = FilepathPkg.join(displayPath, name);
			switch readRegularRuleFileBounded(fsPath, shownPath) {
				case Failure(message):
					warnStderr('Warning: skipping ${name}: ${message}\n');
				case Success(content):
					rules.push(parseRuleContent(shownPath, name, content));
			}
		}
		return Success(auditParsedRules(rules, threshold));
	}

	/**
		Reads and parses one rule file by filename inside `displayPath`
		(`ParseRuleFile`, `cmd/bd/rules.go:106-119`), enforcing filename containment,
		`lstat` symlink refusal, regular-file verification, and bounded size.

		@param displayPath Path passed via `--path`.
		@param directory Optional `-C` / `--directory` flag value.
		@param fileName Rule filename (with `.md` suffix).
		@return `Success(RuleFile)` or `Failure(message)`.
	**/
	public static function readRuleFile(displayPath:String, directory:String, fileName:String):StoreResult<RuleFile> {
		if (!isSafeRuleFileName(fileName))
			return Failure('invalid rule filename: ${fileName}');
		final fsDir = resolveFsPath(displayPath, directory);
		final dirRefusal = refuseSymlinkDir(displayPath, directory, fsDir);
		if (dirRefusal != null)
			return Failure(dirRefusal);
		final fsPath = FilepathPkg.join(fsDir, fileName);
		final shownPath = FilepathPkg.join(displayPath, fileName);
		return switch readRegularRuleFileBounded(fsPath, shownPath) {
			case Failure(message): Failure(message);
			case Success(content): Success(parseRuleContent(shownPath, fileName, content));
		};
	}

	/**
		Writes a merged rule file to `<displayPath>/<outName>` with mode `0600`.

		@param displayPath Path passed via `--path`.
		@param directory Optional `-C` / `--directory` flag value.
		@param outName Merged filename (e.g. `"agent.md"`).
		@param content Merged markdown content.
		@return `null` on success, or error text on write failure.
	**/
	public static function writeMergedRule(displayPath:String, directory:String, outName:String, content:String):Null<String> {
		if (!isSafeRuleFileName(outName))
			return 'invalid rule filename: ${outName}';
		final fsDir = resolveFsPath(displayPath, directory);
		final dirRefusal = refuseSymlinkDir(displayPath, directory, fsDir);
		if (dirRefusal != null)
			return dirRefusal;
		final outFsPath = FilepathPkg.join(fsDir, outName);
		final targetRefusal = InitRunner.refuseSymlink(outFsPath);
		if (targetRefusal != null)
			return targetRefusal;
		return switch AtomicFileWriter.writeString(outFsPath, content, RULE_FILE_MODE) {
			case AtomicWritten: null;
			case AtomicCreateFailed(message) | AtomicWriteFailed(message) | AtomicFinalizeFailed(message): message;
		};
	}

	/**
		Removes one source rule file inside `displayPath`, skipping removal when
		the source matches `keepOutName` (by name or `os.SameFile` inode identity
		on case-insensitive filesystems) and refusing symlinks.

		@param displayPath Path passed via `--path`.
		@param directory Optional `-C` / `--directory` flag value.
		@param fileName Source rule filename.
		@param keepOutName Optional newly written merged filename that must not be unlinked.
		@return `true` when the source file was removed, `false` when skipped or failed.
	**/
	public static function removeRuleFile(displayPath:String, directory:String, fileName:String, ?keepOutName:String):Bool {
		if (!isSafeRuleFileName(fileName))
			return false;
		if (keepOutName != null && fileName == keepOutName)
			return false;
		final fsDir = resolveFsPath(displayPath, directory);
		if (refuseSymlinkDir(displayPath, directory, fsDir) != null)
			return false;
		final targetPath = FilepathPkg.join(fsDir, fileName);
		final targetStat = OsPkg.lstat(targetPath);
		if (targetStat.value2 != null || targetStat.value1 == null)
			return false;
		if (targetStat.value1.mode().isSymlink())
			return false;
		if (keepOutName != null && isSafeRuleFileName(keepOutName)) {
			final keepStat = OsPkg.lstat(FilepathPkg.join(fsDir, keepOutName));
			if (keepStat.value2 == null && keepStat.value1 != null && OsPkg.sameFile(targetStat.value1, keepStat.value1))
				return false;
		}
		return OsPkg.remove(targetPath) == null;
	}

	/**
		Rejects a symlink rules directory or any symlinked intermediate path
		segment under a relative `--path` without false-rejecting OS temp symlinks
		such as `/tmp` or `/var` above the workspace root.
	**/
	static function refuseSymlinkDir(displayPath:String, directory:String, fsDir:String):Null<String> {
		if (!FilepathPkg.isAbs(displayPath)) {
			final trimmedDir = goTrimSpace(directory);
			final cleanedRel = FilepathPkg.clean(StringTools.replace(displayPath, "\\", "/"));
			final parts = cleanedRel.split("/");
			var current = trimmedDir;
			for (part in parts) {
				if (part == "" || part == ".")
					continue;
				current = current == "" ? part : FilepathPkg.join(current, part);
				if (part == "..")
					continue;
				final refusal = InitRunner.refuseSymlink(current);
				if (refusal != null)
					return refusal;
			}
		}
		return InitRunner.refuseSymlink(fsDir);
	}

	/** Verifies via `os.Lstat` that `fsPath` is a regular non-symlink file within `MAX_RULE_FILE_BYTES`, then reads it. */
	static function readRegularRuleFileBounded(fsPath:String, shownPath:String):StoreResult<String> {
		final statRes = OsPkg.lstat(fsPath);
		if (statRes.value2 != null)
			return Failure('read rule file ${shownPath}: ${statRes.value2.text()}');
		final info = statRes.value1;
		if (info == null)
			return Failure('read rule file ${shownPath}: missing file info');
		final mode = info.mode();
		if (mode.isSymlink())
			return Failure('read rule file ${shownPath}: refusing to follow symbolic link');
		if (!mode.isRegular())
			return Failure('read rule file ${shownPath}: refusing non-regular file');
		final size = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
		if (Int64.compare(size, Int64.ofInt(0)) < 0 || Int64.compare(size, Int64.ofInt(MAX_RULE_FILE_BYTES)) > 0)
			return Failure('read rule file ${shownPath}: file size exceeds ${MAX_RULE_FILE_BYTES} bytes');
		final readRes = OsPkg.readFile(fsPath);
		if (readRes.value2 != null)
			return Failure('read rule file ${shownPath}: ${readRes.value2.text()}');
		return Success(BytesPkg.newBuffer(readRes.value1).stringValue());
	}

	/** Rejects empty filenames, path separators, NUL bytes, and parent-directory segments. */
	static function isSafeRuleFileName(name:String):Bool {
		return name != ""
			&& name != "."
			&& name != ".."
			&& name.indexOf("/") < 0
			&& name.indexOf("\\") < 0
			&& name.indexOf(String.fromCharCode(0)) < 0;
	}

	/** Joins `displayPath` and `fileName` using Go's `filepath.Join` for exact diagnostics. */
	public static function joinDisplayPath(displayPath:String, fileName:String):String {
		return FilepathPkg.join(displayPath, fileName);
	}

	/** Resolves `displayPath` against `-C` / `directory` when relative. */
	static function resolveFsPath(displayPath:String, directory:String):String {
		final trimmedDir = goTrimSpace(directory);
		if (trimmedDir == "" || FilepathPkg.isAbs(displayPath))
			return displayPath;
		return FilepathPkg.join(trimmedDir, displayPath);
	}
}
