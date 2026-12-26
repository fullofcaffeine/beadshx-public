package beadshx.nativeextern.http;

/** Standard-library `net.Listen` entrypoint for binding TCP listeners. */
@:go.import("net")
@:go.package("net")
@:goNative
extern class NetListenPkg {
	/** `net.Listen`: announces on the local network address (e.g. `"tcp"`, `"127.0.0.1:0"`). */
	@:go.tupleReturn
	@:go.name("Listen") public static function listen(network:String, address:String):NetListenResult;
}
