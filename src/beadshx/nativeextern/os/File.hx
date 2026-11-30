package beadshx.nativeextern.os;

/** A standard-library `*os.File`, such as `os.Stdin` or one that `os.Create` opened, passed to native APIs unchanged. */
@:go.import("os")
@:go.package("os")
@:go.name("File")
@:goNative
extern class File {
	/**
		The file's descriptor (`(*os.File).Fd`), a Go `uintptr`. Upstream passes
		`int(os.Stdout.Fd())` to `term.GetSize`; on Windows it is the console handle.
	**/
	@:go.name("Fd") public function fd():go.NativeUintptr;

	/** `(*os.File).WriteString`: writes `text` and returns the byte count and the first error. */
	@:go.tupleReturn
	@:go.name("WriteString") public function writeString(text:String):WriteStringResult;

	/** `(*os.File).Close`: an error when the file was already closed or its last write failed. */
	@:go.name("Close") public function close():Null<go.NativeError>;
}
