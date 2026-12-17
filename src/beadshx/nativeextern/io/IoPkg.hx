package beadshx.nativeextern.io;

import beadshx.nativeextern.net.Conn;
import beadshx.nativeextern.net.ReadResult;
import beadshx.nativeextern.os.File;
import beadshx.nativeextern.os.ReadFileResult;

/** Standard-library `io` sentinels, reader drain, and string writer. */
@:go.import("io")
@:go.package("io")
@:goNative
extern class IoPkg {
	@:go.name("EOF") public static var eof(default, never):go.NativeError;

	/** `io.ReadAll`: drains `reader` until EOF and returns its bytes or the first read error. */
	@:go.tupleReturn
	@:go.name("ReadAll") public static function readAll(reader:File):ReadFileResult;

	@:go.tupleReturn
	@:go.name("WriteString") public static function writeString(writer:Conn, text:String):ReadResult;
}
