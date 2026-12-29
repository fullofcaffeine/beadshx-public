package beadshx.nativeextern.http;

import beadshx.nativeextern.net.ReadResult;

/** Standard-library `net/http.ResponseWriter` interface. */
@:go.import("net/http")
@:go.package("http")
@:go.name("ResponseWriter")
@:goNative
extern interface ResponseWriter {
	/** `ResponseWriter.Header`: returns the response header map sent by `WriteHeader`. */
	@:go.valueReturn
	@:go.name("Header") public function header():Header;

	/** `ResponseWriter.WriteHeader`: sends an HTTP response header with `statusCode`. */
	@:go.name("WriteHeader") public function writeHeader(statusCode:Int):Void;

	/** `ResponseWriter.Write`: writes `data` to the HTTP response body. */
	@:go.tupleReturn
	@:go.name("Write") public function write(data:go.NativeSlice<go.NativeByte>):ReadResult;
}
