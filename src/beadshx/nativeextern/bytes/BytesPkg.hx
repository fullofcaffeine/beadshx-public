package beadshx.nativeextern.bytes;

/** Exact standard-library construction keeps a native string-to-byte conversion inside bytes. */
@:go.import("bytes")
@:go.package("bytes")
@:goNative
extern class BytesPkg {
	@:go.name("NewBufferString") public static function newBufferString(raw:String):Buffer;

	/** Reads native process output as text without a Haxe byte loop. */
	@:go.name("NewBuffer") public static function newBuffer(raw:go.NativeSlice<go.NativeByte>):Buffer;

	/** `bytes.Repeat`: `count` copies of `raw` in a new slice, such as Go's `make([]byte, n)` for one zero byte. */
	@:go.name("Repeat") public static function repeat(raw:go.NativeSlice<go.NativeByte>, count:Int):go.NativeSlice<go.NativeByte>;

	/** `bytes.IndexByte`: the index of the first `value` in `raw`, or -1. */
	@:go.name("IndexByte") public static function indexByte(raw:go.NativeSlice<go.NativeByte>, value:go.NativeByte):Int;
}
