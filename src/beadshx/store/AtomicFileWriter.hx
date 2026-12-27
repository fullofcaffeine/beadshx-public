package beadshx.store;

import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.File;
import beadshx.nativeextern.os.OsPkg;

/** Outcome of preflighting/opening a same-directory temporary file for atomic replacement. */
enum AtomicFileOpenOutcome {
	/** Temporary file was created in `targetPath`'s directory and is ready for `writeAndCommit` or `abort`. */
	AtomicOpened(writer:AtomicFileWriter);

	/** Creating the same-directory temporary file failed; target is untouched. */
	AtomicOpenFailed(message:String);
}

/** Outcome of an atomic temp-file + chmod + fsync + close + rename write. */
enum AtomicWriteOutcome {
	/** Target file was atomically replaced with the complete contents. */
	AtomicWritten;

	/** Creating the same-directory temporary file failed; target is untouched. */
	AtomicCreateFailed(message:String);

	/** Writing bytes to the temporary file failed; temporary file was removed and target is untouched. */
	AtomicWriteFailed(message:String);

	/** Chmod, fsync, close, or rename failed; temporary file was removed and target is untouched. */
	AtomicFinalizeFailed(message:String);
}

/**
	Atomically writes a complete file via temp-file + chmod + fsync + close +
	rename, mirroring upstream `internal/atomicfile/atomicfile.go:45-110`.

	Why: `bd export -o <path>` must validate the output directory before reading
	or early-exiting on empty results (matching upstream `atomicfile.Create`),
	abort cleanly when skipping file creation (`--no-memories` with 0 issues),
	and never leave a truncated or interleaved JSONL file on disk.
	How: `open` creates `.~<base>.*` in `filepath.Dir(targetPath)` so the rename
	stays on the same filesystem; `writeAndCommit` writes the full payload, sets
	permissions (default `0644`), fsyncs, closes, and atomically renames into
	place; `abort` closes and removes the temporary file leaving `targetPath`
	untouched.
**/
@:goNative
final class AtomicFileWriter {
	/** Default file mode (`0o644` = 420), matching upstream `atomicfile.Create(exportOutput, 0o644)`. */
	public static inline final DEFAULT_FILE_MODE = 420;

	final file:File;
	final tempPath:String;
	final targetPath:String;
	final modeBits:Int;
	var done:Bool;

	function new(file:File, tempPath:String, targetPath:String, modeBits:Int) {
		this.file = file;
		this.tempPath = tempPath;
		this.targetPath = targetPath;
		this.modeBits = modeBits;
		this.done = false;
	}

	/**
		Creates a same-directory temporary file for `targetPath` immediately,
		failing fast on missing or unwritable parent directories before work runs.
	**/
	public static function open(targetPath:String, modeBits:Int = DEFAULT_FILE_MODE):AtomicFileOpenOutcome {
		final dir = FilepathPkg.dir(targetPath);
		final base = FilepathPkg.base(targetPath);
		final created = OsPkg.createTemp(dir, '.~${base}.');
		if (created.value2 != null || created.value1 == null) {
			final detail = created.value2 != null ? created.value2.text() : "nil temp file";
			return AtomicOpenFailed('atomicfile: create temp: $detail');
		}
		final file = created.value1;
		return AtomicOpened(new AtomicFileWriter(file, file.name(), targetPath, modeBits));
	}

	/**
		Writes `content` to the opened temporary file, applies `modeBits`,
		fsyncs, closes, and atomically renames into `targetPath`.
	**/
	public function writeAndCommit(content:String):AtomicWriteOutcome {
		if (done)
			return AtomicFinalizeFailed("atomicfile: writer already closed");
		done = true;
		if (content.length > 0) {
			final written = file.writeString(content);
			if (written.value2 != null) {
				file.close();
				OsPkg.remove(tempPath);
				return AtomicWriteFailed(written.value2.text());
			}
		}

		// CreateTemp uses 0600 by default; apply requested mode before rename.
		final chmodErr = file.chmod(FsPkg.fileMode(modeBits));
		if (chmodErr != null) {
			file.close();
			OsPkg.remove(tempPath);
			return AtomicFinalizeFailed('atomicfile: chmod: ${chmodErr.text()}');
		}

		final syncErr = file.sync();
		if (syncErr != null) {
			file.close();
			OsPkg.remove(tempPath);
			return AtomicFinalizeFailed('atomicfile: sync: ${syncErr.text()}');
		}

		final closeErr = file.close();
		if (closeErr != null) {
			OsPkg.remove(tempPath);
			return AtomicFinalizeFailed('atomicfile: close: ${closeErr.text()}');
		}

		final renameErr = OsPkg.rename(tempPath, targetPath);
		if (renameErr != null) {
			OsPkg.remove(tempPath);
			return AtomicFinalizeFailed('atomicfile: rename: ${renameErr.text()}');
		}

		return AtomicWritten;
	}

	/** Closes and removes the temporary file if not already committed, leaving `targetPath` untouched. */
	public function abort():Void {
		if (done)
			return;
		done = true;
		file.close();
		OsPkg.remove(tempPath);
	}

	/**
		Refuses a live or dangling symbolic link at `path` via `os.Lstat`, and
		fails closed on any non-`ENOENT` stat error.

		@param path Target file or directory path to inspect without following a final symlink.
		@return `null` when `path` is absent or not a symbolic link, or an error string.
	**/
	public static function refuseSymlink(path:String):Null<String> {
		final cleaned = FilepathPkg.clean(path);
		final lstat = OsPkg.lstat(cleaned);
		final lstatErr = lstat.value2;
		if (lstatErr != null) {
			if (OsPkg.isNotExist(lstatErr))
				return null;
			return 'failed to stat $cleaned: ${lstatErr.text()}';
		}
		final info = lstat.value1;
		if (info != null && info.mode().isSymlink())
			return '$cleaned is a symlink; refusing to follow symbolic link';
		return null;
	}

	/** Convenience one-shot atomic write of `content` to `targetPath`. */
	public static function writeString(targetPath:String, content:String, modeBits:Int = DEFAULT_FILE_MODE):AtomicWriteOutcome {
		return switch open(targetPath, modeBits) {
			case AtomicOpenFailed(message): AtomicCreateFailed(message);
			case AtomicOpened(writer): writer.writeAndCommit(content);
		};
	}

	/** Atomically writes `content` to `targetPath` after refusing any symbolic link at `targetPath`. */
	public static function writeStringNoSymlink(targetPath:String, content:String, modeBits:Int = DEFAULT_FILE_MODE):AtomicWriteOutcome {
		final symErr = refuseSymlink(targetPath);
		if (symErr != null)
			return AtomicCreateFailed(symErr);
		return writeString(targetPath, content, modeBits);
	}
}
