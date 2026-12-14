package beadshx.nativeextern.unix;

/** Darwin `unix.ExternProc` subset exposing `P_starttime`. */
@:go.import("golang.org/x/sys/unix")
@:go.package("unix")
@:go.name("ExternProc")
@:go.struct
@:goNative
extern class ExternProc {
	@:go.name("P_starttime")
	@:go.valueField
	public var pStarttime(default, never):Timeval;
}
