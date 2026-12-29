package beadshx.nativeextern.http;

/** Standard-library `net/http` constructors, status helpers, and sentinel errors. */
@:go.import("net/http")
@:go.package("http")
@:goNative
extern class HttpPkg {
	/** `http.NewServeMux`: allocates and returns a new Go 1.22+ `ServeMux`. */
	@:go.name("NewServeMux") public static function newServeMux():ServeMux;

	/** `http.HandlerFunc`: adapts a `(ResponseWriter, Request) -> Void` function to `http.Handler`. */
	@:go.name("HandlerFunc") public static function handlerFunc(handler:(ResponseWriter, Request) -> Void):Handler;

	/** `http.ErrServerClosed`: sentinel error returned by `Server.Serve` after `Shutdown` or `Close`. */
	@:go.name("ErrServerClosed") public static var errServerClosed(default, never):go.NativeError;

	/** `http.StatusText`: returns the standard HTTP reason phrase for `code`. */
	@:go.name("StatusText") public static function statusText(code:Int):String;
}
