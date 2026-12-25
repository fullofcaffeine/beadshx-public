package beadshx.store;

import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;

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

	Why: `bd export -o <path>` must never leave a truncated or interleaved JSONL
	file on disk if a write fails or two exports run concurrently.
	How: creates `.~<base>.*` in `filepath.Dir(targetPath)` so the rename stays
	on the same filesystem, writes the full payload, sets permissions (default
	`0644`), fsyncs, closes, and atomically renames into place. Any failure
	closes and removes the temporary file while leaving `targetPath` untouched.
**/
@:goNative
final class AtomicFileWriter {
	/** Default file mode (`0o644` = 420), matching upstream `atomicfile.Create(exportOutput, 0o644)`. */
	public static inline final DEFAULT_FILE_MODE = 420;

	/**
		Atomically writes `content` to `targetPath` with Unix permission bits
		`modeBits` (default `0644`).
	**/
	public static function writeString(targetPath:String, content:String, modeBits:Int = DEFAULT_FILE_MODE):AtomicWriteOutcome {
		final dir = FilepathPkg.dir(targetPath);
		final base = FilepathPkg.base(targetPath);
		final created = OsPkg.createTemp(dir, '.~${base}.');
		if (created.value2 != null || created.value1 == null) {
			final detail = created.value2 != null ? created.value2.text() : "nil temp file";
			return AtomicCreateFailed('atomicfile: create temp: $detail');
		}
		final file = created.value1;
		final tempPath = file.name();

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
}
