package beadshx.nativeextern.http;

/** Standard-library `io.ReadCloser` interface used by `http.Request.Body`. */
@:go.import("io")
@:go.package("io")
@:go.name("ReadCloser")
@:goNative
extern interface BodyReader extends IoReader {
	/** `io.Closer.Close`: closes the underlying request body stream. */
	@:go.name("Close") public function close():Null<go.NativeError>;
}
