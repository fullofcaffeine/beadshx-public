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
import beadshx.store.AtomicFileWriter;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;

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

	/**
		Reads all `.md` files in `displayPath` (resolved relative to `-C` /
		`directory` when relative), runs contradiction and merge analysis, and
		returns an `AuditResult` (`RunAudit`, `cmd/bd/rules.go:539-578`).

		A nonexistent directory returns `emptyMissingDirAuditResult()` with no error.

		@param displayPath Path passed via `--path` (default `".claude/rules/"`).
		@param directory Optional `-C` / `--directory` flag value.
		@param threshold Jaccard similarity threshold (default `0.6`).
		@param warnStderr Callback for per-file read skip warnings (`Warning: skipping ...`).
		@return `Success(AuditResult)` or `Failure(message)`.
	**/
	public static function runAudit(displayPath:String, directory:String, threshold:Float, warnStderr:String->Void):StoreResult<AuditResult> {
		final fsDir = resolveFsPath(displayPath, directory);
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
			final fsPath = FilepathPkg.join(fsDir, name);
			final shownPath = FilepathPkg.join(displayPath, name);
			final readRes = OsPkg.readFile(fsPath);
			if (readRes.value2 != null) {
				warnStderr('Warning: skipping ${name}: read rule file ${shownPath}: ${readRes.value2.text()}\n');
				continue;
			}
			final content = BytesPkg.newBuffer(readRes.value1).stringValue();
			rules.push(parseRuleContent(shownPath, name, content));
		}
		return Success(auditParsedRules(rules, threshold));
	}

	/**
		Reads and parses one rule file by filename inside `displayPath`
		(`ParseRuleFile`, `cmd/bd/rules.go:106-119`).

		@param displayPath Path passed via `--path`.
		@param directory Optional `-C` / `--directory` flag value.
		@param fileName Rule filename (with `.md` suffix).
		@return `Success(RuleFile)` or `Failure(message)`.
	**/
	public static function readRuleFile(displayPath:String, directory:String, fileName:String):StoreResult<RuleFile> {
		final fsDir = resolveFsPath(displayPath, directory);
		final fsPath = FilepathPkg.join(fsDir, fileName);
		final shownPath = FilepathPkg.join(displayPath, fileName);
		final readRes = OsPkg.readFile(fsPath);
		if (readRes.value2 != null)
			return Failure('read rule file ${shownPath}: ${readRes.value2.text()}');
		final content = BytesPkg.newBuffer(readRes.value1).stringValue();
		return Success(parseRuleContent(shownPath, fileName, content));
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
		final dirRefusal = InitRunner.refuseSymlink(fsDir);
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
		Removes one source rule file inside `displayPath`, ignoring errors
		(matching upstream `_ = os.Remove(srcPath)`).

		@param displayPath Path passed via `--path`.
		@param directory Optional `-C` / `--directory` flag value.
		@param fileName Source rule filename.
	**/
	public static function removeRuleFile(displayPath:String, directory:String, fileName:String):Void {
		if (!isSafeRuleFileName(fileName))
			return;
		final fsDir = resolveFsPath(displayPath, directory);
		if (InitRunner.refuseSymlink(fsDir) != null)
			return;
		final targetPath = FilepathPkg.join(fsDir, fileName);
		if (InitRunner.refuseSymlink(targetPath) != null)
			return;
		OsPkg.remove(targetPath);
	}

	/** Rejects empty filenames, path separators, and parent-directory segments. */
	static function isSafeRuleFileName(name:String):Bool {
		return name != "" && name != "." && name != ".." && name.indexOf("/") < 0 && name.indexOf("\\") < 0;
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
