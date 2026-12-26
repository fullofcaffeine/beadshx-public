package beadshx.nativeextern.http;

/** Standard-library `net/http.Header` key-value HTTP header map. */
@:go.import("net/http")
@:go.package("http")
@:go.name("Header")
@:go.valueType
@:goNative
extern class Header {
	/** `Header.Get`: gets the first value associated with `key`, or `""` when absent. */
	@:go.name("Get") public function get(key:String):String;

	/** `Header.Set`: sets the header entry associated with `key` to single value `value`. */
	@:go.name("Set") public function set(key:String, value:String):Void;

	/** `Header.Del`: deletes all header values associated with `key`. */
	@:go.name("Del") public function del(key:String):Void;
}
