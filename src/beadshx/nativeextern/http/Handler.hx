package beadshx.nativeextern.http;

/** Standard-library `net/http.Handler` interface. */
@:go.import("net/http")
@:go.package("http")
@:go.name("Handler")
@:goNative
extern interface Handler {
	/** `Handler.ServeHTTP`: handles one HTTP request. */
	@:go.name("ServeHTTP") public function serveHTTP(w:ResponseWriter, r:Request):Void;
}
