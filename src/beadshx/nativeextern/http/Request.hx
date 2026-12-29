package beadshx.nativeextern.http;

import beadshx.nativeextern.context.Context;

/** Standard-library `net/http.Request` server request struct. */
@:go.import("net/http")
@:go.package("http")
@:go.name("Request")
@:go.struct
@:goNative
extern class Request {
	@:go.name("Method") public var method:String;
	@:go.name("URL") public var url:Null<RequestUrl>;
	@:go.name("Host") public var host:String;
	@:go.name("RemoteAddr") public var remoteAddr:String;
	@:go.name("Header") @:go.valueField public var header:Header;
	@:go.name("Body") public var body:Null<BodyReader>;

	/** `Request.Context`: returns the request's cancellation context. */
	@:go.name("Context") public function context():Context;

	/** `Request.PathValue`: returns the named Go 1.22+ `ServeMux` path wildcard value. */
	@:go.name("PathValue") public function pathValue(name:String):String;
}
