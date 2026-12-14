package beadshx.nativeextern.io;

import beadshx.nativeextern.net.Conn;
import beadshx.nativeextern.net.ReadResult;

/** Standard-library `io` sentinels and string writer. */
@:go.import("io")
@:go.package("io")
@:goNative
extern class IoPkg {
	@:go.name("EOF") public static var eof(default, never):go.NativeError;

	@:go.tupleReturn
	@:go.name("WriteString") public static function writeString(writer:Conn, text:String):ReadResult;
}
