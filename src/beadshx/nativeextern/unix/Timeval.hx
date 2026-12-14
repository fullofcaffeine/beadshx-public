package beadshx.nativeextern.unix;

/** Darwin `unix.Timeval` (`Sec int64`, `Usec int32`) used by `procid` birth-token capture. */
@:go.import("golang.org/x/sys/unix")
@:go.package("unix")
@:go.name("Timeval")
@:go.struct
@:goNative
extern class Timeval {
	@:go.name("Sec") public var sec(default, never):go.NativeInt64;
	@:go.name("Usec") public var usec(default, never):Int;
}
