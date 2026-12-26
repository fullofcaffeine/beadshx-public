package beadshx.nativeextern.http;

import beadshx.nativeextern.os.ReadFileResult;

/** Standard-library `io` bounded reading helpers for HTTP request bodies. */
@:go.import("io")
@:go.package("io")
@:goNative
extern class HttpIoPkg {
	/** `io.LimitReader`: returns an `io.Reader` that reads at most `n` bytes from `reader`. */
	@:go.name("LimitReader") public static function limitReader(reader:IoReader, n:go.NativeInt64):IoReader;

	/** `io.ReadAll`: reads all remaining bytes from `reader` until EOF or error. */
	@:go.tupleReturn
	@:go.name("ReadAll") public static function readAll(reader:IoReader):ReadFileResult;
}
