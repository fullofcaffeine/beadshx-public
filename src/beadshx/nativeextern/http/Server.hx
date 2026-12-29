package beadshx.nativeextern.http;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.time.Duration;

/** Standard-library `net/http.Server` HTTP server struct. */
@:go.import("net/http")
@:go.package("http")
@:go.name("Server")
@:go.struct
@:goNative
extern class Server {
	/** Constructs an empty `&http.Server{}` instance. */
	public function new();

	@:go.name("Addr") public var addr:String;
	@:go.name("Handler") public var handler:Null<Handler>;
	@:go.name("ReadHeaderTimeout") @:go.valueField public var readHeaderTimeout:Duration;
	@:go.name("ReadTimeout") @:go.valueField public var readTimeout:Duration;
	@:go.name("IdleTimeout") @:go.valueField public var idleTimeout:Duration;
	@:go.name("MaxHeaderBytes") public var maxHeaderBytes:Int;

	/** `Server.Serve`: accepts incoming connections on `listener` until shutdown or fatal error. */
	@:go.name("Serve") public function serve(listener:Listener):Null<go.NativeError>;

	/** `Server.Shutdown`: gracefully drains active connections until `ctx` expires. */
	@:go.name("Shutdown") public function shutdown(ctx:Context):Null<go.NativeError>;

	/** `Server.Close`: immediately closes all active listeners and connections. */
	@:go.name("Close") public function close():Null<go.NativeError>;
}
