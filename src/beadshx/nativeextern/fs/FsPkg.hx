package beadshx.nativeextern.fs;

/** The `io/fs` error that `errors.Is` matches for a missing file, as upstream's path checks test it. */
@:go.import("io/fs")
@:go.package("fs")
@:goNative
extern class FsPkg {
	/** `fs.ErrNotExist`: what `errors.Is` matches for `ENOENT`, also inside an `*fs.PathError`. */
	@:go.name("ErrNotExist") public static var errNotExist(default, never):go.NativeError;

	/** `fs.FileMode(bits)`: converts permission bits to a Go `fs.FileMode`. */
	@:go.valueReturn
	@:go.name("FileMode") public static function fileMode(bits:Int):FileMode;
}
