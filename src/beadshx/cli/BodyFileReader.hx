package beadshx.cli;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.io.IoPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.store.StoreResult;

/**
	Confined `@:goNative` file and stdin reader matching upstream `readBodyFile`
	(`cmd/bd/flags.go:189-210`).

	Why: keeps `Application.hx` free of direct `os`/`io`/`bytes` native calls so
	`NativeAuthorityGate` stays clean while preserving Go's verbatim byte reads
	and exact `failed to open file` / `failed to read file` error prefixes.
**/
@:goNative
final class BodyFileReader {
	/** Reads `filePath` verbatim, or drains `os.Stdin` when `filePath == "-"`. */
	public static function read(filePath:String):StoreResult<String> {
		if (filePath == "-") {
			final drained = IoPkg.readAll(OsPkg.stdin);
			if (drained.value2 != null)
				return Failure('failed to read file: ${drained.value2.text()}');
			return Success(BytesPkg.newBuffer(drained.value1).stringValue());
		}
		final opened = OsPkg.open(filePath);
		if (opened.value2 != null || opened.value1 == null)
			return Failure('failed to open file: ${opened.value2 != null ? opened.value2.text() : filePath}');
		final file = opened.value1;
		final drained = IoPkg.readAll(file);
		file.close();
		if (drained.value2 != null)
			return Failure('failed to read file: ${drained.value2.text()}');
		return Success(BytesPkg.newBuffer(drained.value1).stringValue());
	}
}
