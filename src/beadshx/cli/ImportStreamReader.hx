package beadshx.cli;

import beadshx.nativeextern.bufio.BufioPkg;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.File;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.store.ImportRules;
import beadshx.store.ImportRules.ImportIssue;
import beadshx.store.ImportRules.ImportMemory;
import beadshx.store.StoreResult;

/** Outcome of stating an explicit or default JSONL input file before opening it. */
enum ImportFileStat {
	/** File could not be stated (`cannot read <path>: <err>`). */
	ImportFileStatError(error:String);

	/** File exists and has size 0 bytes. */
	ImportFileEmpty;

	/** File exists and is non-empty. */
	ImportFileReady;
}

/** Parsed issues and persistent memories extracted from one JSONL stream. */
typedef ImportParsedRecords = {
	final issues:Array<ImportIssue>;
	final memories:Array<ImportMemory>;
}

/**
	Confined `@:goNative` JSONL file and stdin stream reader for `bd import`
	(`cmd/bd/import.go:161-293`).

	Why: uses Go's `bufio.Scanner` with a 1 MiB initial buffer and 64 MiB max
	line ceiling so large JSONL snapshots stream line-by-line identically to
	upstream without exposing native `os`/`bufio`/`filepath` types to pure rules.
**/
@:goNative
final class ImportStreamReader {
	static inline final INITIAL_SCAN_BUFFER_BYTES = 1024 * 1024;
	static inline final MAX_SCAN_LINE_BYTES = 64 * 1024 * 1024;

	/**
		Reports whether `os.Stdin` is redirected (not a character device),
		matching `fi, err := os.Stdin.Stat(); err == nil && fi.Mode()&os.ModeCharDevice == 0`.
	**/
	public static function isStdinRedirected():Bool {
		if (OsPkg.stdin == null)
			return false;
		final stat = OsPkg.stdin.stat();
		if (stat.value2 != null || stat.value1 == null)
			return false;
		return !ImportRules.modeTextIsCharDevice(stat.value1.mode().toString());
	}

	/** Stats `path` and classifies missing/error, empty (0 bytes), or non-empty. */
	public static function statFile(path:String):ImportFileStat {
		final stat = OsPkg.stat(path);
		if (stat.value2 != null || stat.value1 == null)
			return ImportFileStatError(stat.value2 != null ? stat.value2.text() : path);
		if (StrconvPkg.formatInt(stat.value1.size(), 10) == "0")
			return ImportFileEmpty;
		return ImportFileReady;
	}

	/** Scans JSONL issue and memory records from `os.Stdin`. */
	public static function parseStdin():StoreResult<ImportParsedRecords> {
		return scanFile(OsPkg.stdin);
	}

	/** Opens `path` and scans JSONL issue and memory records, always closing the handle. */
	public static function parseFile(path:String):StoreResult<ImportParsedRecords> {
		final opened = OsPkg.open(path);
		if (opened.value2 != null || opened.value1 == null)
			return Failure('cannot open $path: ${opened.value2 != null ? opened.value2.text() : path}');
		final file = opened.value1;
		final result = try {
			scanFile(file);
		} catch (err:haxe.Exception) {
			file.close();
			throw err;
		};
		file.close();
		return result;
	}

	/** Joins `dir` and `rel` using native OS path separators (`filepath.Join`). */
	public static function joinPath(dir:String, rel:String):String {
		return FilepathPkg.join(dir, rel);
	}

	/** Returns the final path component (`filepath.Base`) for commit messages. */
	public static function baseName(path:String):String {
		return FilepathPkg.base(path);
	}

	/** Sleeps `ms` milliseconds between chunked import transactions. */
	public static function sleepMs(ms:Int):Void {
		if (ms > 0)
			Sys.sleep(ms / 1000.0);
	}

	static function scanFile(file:File):StoreResult<ImportParsedRecords> {
		final scanner = BufioPkg.newScanner(file);
		final initialBuf = BytesPkg.repeat(BytesPkg.newBufferString("\x00").bytes(), INITIAL_SCAN_BUFFER_BYTES);
		scanner.buffer(initialBuf, MAX_SCAN_LINE_BYTES);

		final issues = new Array<ImportIssue>();
		final memories = new Array<ImportMemory>();
		while (scanner.scan()) {
			switch ImportRules.parseJsonlLine(scanner.text()) {
				case LineSkipped:
				case LineMemory(mem):
					memories.push(mem);
				case LineIssue(issue):
					issues.push(issue);
				case LineError(message):
					return Failure(message);
			}
		}
		final scanErr = scanner.err();
		if (scanErr != null)
			return Failure('failed to scan JSONL: ${scanErr.text()}');
		return Success({issues: issues, memories: memories});
	}
}
