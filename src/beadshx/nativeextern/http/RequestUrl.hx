package beadshx.nativeextern.http;

/** Standard-library `net/url.URL` fields needed by `net/http.Request`. */
@:go.import("net/url")
@:go.package("url")
@:go.name("URL")
@:go.struct
@:goNative
extern class RequestUrl {
	@:go.name("Path") public var path:String;
	@:go.name("RawQuery") public var rawQuery:String;
}
