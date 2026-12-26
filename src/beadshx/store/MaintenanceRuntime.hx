package beadshx.store;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.StoreResult;
import haxe.Int64;

/** UTC date/time cutoff used by `bd purge`, `bd prune`, and `bd gc`. */
typedef UtcCutoff = {
	final rfc3339:String;
	final unixMs:Int64;
}

/** Local date/time cutoff used by `bd compact` (`time.Now().AddDate(0, 0, -days)`). */
typedef LocalCutoff = {
	final dateText:String;
	final unixMs:Int64;
}

/** Outcome of executing the external `dolt gc` CLI for `bd admin compact --dolt`. */
typedef ExternalDoltGcOutcome = {
	final succeeded:Bool;
	final output:String;
	final errorText:String;
}

/**
	Target-specific runtime helpers (clock, filesystem walk, external `dolt`
	exec) for maintenance commands (`bd purge`, `bd prune`, `bd compact`,
	`bd gc`, `bd admin compact --dolt`).

	Why: isolates all `go.*` / `nativeextern.*` calls in one non-CGO
	`@:goNative` class inside `beadshx.store` so `MaintenanceRules.hx` and
	`MaintenanceView.hx` remain 100% pure target-neutral Haxe (`--interp`
	testable), `store` never imports `cli`, and `prof:portable-nocgo` builds cleanly.
**/
@:goNative
final class MaintenanceRuntime {
	static inline final GO_RFC3339 = "2006-01-02T15:04:05Z07:00";
	static inline final GO_DATE_ONLY = "2006-01-02";

	/**
		Captures the current monotonic/wall timestamp for measuring command elapsed duration.

		@return Current Go `time.Time` value.
	**/
	public static function startTimer():Time {
		return TimePkg.now();
	}

	/**
		Returns whole milliseconds elapsed since `start`.

		@param start Timestamp previously captured by `startTimer`.
		@return Elapsed duration in milliseconds (`int64`).
	**/
	public static function elapsedMs(start:Time):Int64 {
		return Int64.parseString(StrconvPkg.formatInt(TimePkg.since(start).milliseconds(), 10));
	}

	/**
		Formats elapsed time rounded to the nearest millisecond (`elapsed.Round(time.Millisecond).String()`).

		@param start Timestamp previously captured by `startTimer`.
		@return Rounded duration text matching Go's `time.Duration.String()`.
	**/
	public static function elapsedRoundedMsString(start:Time):String {
		final oneMs = TimePkg.parseDuration("1ms").value1;
		return TimePkg.since(start).round(oneMs).toString();
	}

	/**
		Formats unrounded elapsed time (`elapsed.String()`) for `bd admin compact --dolt`.

		@param start Timestamp previously captured by `startTimer`.
		@return Raw duration text matching Go's `fmt.Printf("%v", elapsed)`.
	**/
	public static function elapsedRawString(start:Time):String {
		return TimePkg.since(start).toString();
	}

	/**
		Computes `time.Now().UTC().AddDate(0, 0, -days)` as both RFC 3339 SQL text
		and UTC epoch milliseconds for pure filtering.

		@param days Non-negative day count to subtract.
		@return UTC cutoff record (`rfc3339` and `unixMs`).
	**/
	public static function utcCutoffMinusDays(days:Int):UtcCutoff {
		final cutoff = TimePkg.now().utc().addDate(0, 0, -days);
		return {
			rfc3339: cutoff.format(GO_RFC3339),
			unixMs: timeToUnixMs(cutoff)
		};
	}

	/**
		Computes `time.Now().AddDate(0, 0, -days)` in local time for `bd compact`.

		@param days Non-negative day count to subtract.
		@return Local cutoff record (`dateText` as `YYYY-MM-DD` and UTC `unixMs`).
	**/
	public static function localCutoffMinusDays(days:Int):LocalCutoff {
		final cutoff = TimePkg.now().addDate(0, 0, -days);
		return {
			dateText: cutoff.format(GO_DATE_ONLY),
			unixMs: timeToUnixMs(cutoff)
		};
	}

	/**
		Converts a Go `time.Time` value into UTC Unix epoch milliseconds (`t.UnixMilli()`).

		@param value Timestamp to convert.
		@return Signed 64-bit milliseconds since `1970-01-01T00:00:00Z`.
	**/
	public static function timeToUnixMs(value:Time):Int64 {
		final secs = Int64.parseString(StrconvPkg.formatInt(value.unix(), 10));
		final millis = Int64.ofInt(Std.int(value.nanosecond() / 1000000));
		return Int64.add(Int64.mul(secs, Int64.ofInt(1000)), millis);
	}

	/**
		Joins two path segments using Go's `filepath.Join`.

		@param parent Parent directory path.
		@param child Child entry name.
		@return Cleaned joined path.
	**/
	public static function joinPath(parent:String, child:String):String {
		return FilepathPkg.join(parent, child);
	}

	/**
		Reports whether `path` exists according to `os.Stat` (`!os.IsNotExist(err)`).

		@param path Filesystem path to probe.
		@return `true` when the path exists or cannot be confirmed missing.
	**/
	public static function pathExists(path:String):Bool {
		final st = OsPkg.stat(path);
		return st.value2 == null || !OsPkg.isNotExist(st.value2);
	}

	/**
		Measures the approximate on-disk size in bytes of the directory tree at
		`root` (`internal/storage/directory_size.go:MeasureDirectorySize`).

		Tolerates descendants disappearing mid-walk while failing on a missing
		root, non-directory root, or permission/read error.

		@param root Directory path to walk.
		@return `Success(totalBytes)` or `Failure(reason)`.
	**/
	public static function measureDirectorySize(root:String):StoreResult<Int64> {
		if (root == "")
			return Failure("directory path is empty");
		final evalRes = FilepathPkg.evalSymlinks(root);
		if (evalRes.value2 != null)
			return Failure(evalRes.value2.toString());
		final resolvedRoot = evalRes.value1;
		final rootStat = OsPkg.stat(resolvedRoot);
		if (rootStat.value2 != null)
			return Failure(rootStat.value2.text());
		final rootInfo = rootStat.value1;
		if (rootInfo == null || !rootInfo.isDir())
			return Failure('${root} is not a directory');

		var total = Int64.ofInt(0);
		final stack = [resolvedRoot];
		while (stack.length > 0) {
			final current = stack.pop();
			if (current == null)
				continue;
			final readRes = OsPkg.readDir(current);
			if (readRes.value2 != null) {
				if (current != resolvedRoot && OsPkg.isNotExist(readRes.value2))
					continue;
				return Failure(readRes.value2.text());
			}
			final entries = readRes.value1;
			for (index in 0...entries.length) {
				final entry = entries[index];
				final childPath = FilepathPkg.join(current, entry.name());
				final lstatRes = OsPkg.lstat(childPath);
				if (lstatRes.value2 != null) {
					if (OsPkg.isNotExist(lstatRes.value2))
						continue;
					return Failure(lstatRes.value2.text());
				}
				final info = lstatRes.value1;
				if (info == null)
					return Failure('walk returned no file information for ${childPath}');
				if (info.isDir()) {
					stack.push(childPath);
				} else {
					final fileSize = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
					if (Int64.compare(fileSize, Int64.ofInt(0)) < 0)
						return Failure('directory size overflows int64 at ${childPath}');
					total = Int64.add(total, fileSize);
				}
			}
		}
		return Success(total);
	}

	/**
		Reports whether the external `dolt` CLI is resolvable on `PATH`.

		@return `true` if `exec.LookPath("dolt")` succeeds.
	**/
	public static function hasDoltInPath():Bool {
		return ExecPkg.lookPath("dolt").value2 == null;
	}

	/**
		Runs `dolt gc --archive-level 0` (or plain `dolt gc` when `archiveLevelZero`
		is false) inside `doltPath` and returns combined output and status.

		@param doltPath Working directory containing the Dolt repository.
		@param archiveLevelZero Whether to pass `--archive-level 0`.
		@return Execution outcome with combined stdout/stderr and optional error text.
	**/
	public static function runExternalDoltGc(doltPath:String, archiveLevelZero:Bool):ExternalDoltGcOutcome {
		final cmd = archiveLevelZero ? ExecPkg.command("dolt", "gc", "--archive-level", "0") : ExecPkg.command("dolt", "gc");
		cmd.dir = doltPath;
		final res = cmd.combinedOutput();
		final outText = BytesPkg.newBuffer(res.value1).stringValue();
		if (res.value2 != null)
			return {succeeded: false, output: outText, errorText: res.value2.toString()};
		return {succeeded: true, output: outText, errorText: ""};
	}
}
