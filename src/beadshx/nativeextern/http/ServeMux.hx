package beadshx.nativeextern.http;

/** Standard-library `net/http.ServeMux` HTTP request multiplexer (Go 1.22+ patterns). */
@:go.import("net/http")
@:go.package("http")
@:go.name("ServeMux")
@:go.struct
@:goNative
extern class ServeMux implements Handler {
	/** `ServeMux.Handle`: registers `handler` for `pattern`. */
	@:go.name("Handle") public function handle(pattern:String, handler:Handler):Void;

	/** `ServeMux.HandleFunc`: registers `handler` function for `pattern`. */
	@:go.name("HandleFunc") public function handleFunc(pattern:String, handler:(ResponseWriter, Request) -> Void):Void;

	/** `ServeMux.ServeHTTP`: dispatches one HTTP request to the matching registered pattern. */
	@:go.name("ServeHTTP") public function serveHTTP(w:ResponseWriter, r:Request):Void;
}
