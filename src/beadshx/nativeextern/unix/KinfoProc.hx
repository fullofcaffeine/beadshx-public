package beadshx.nativeextern.unix;

/** Darwin `unix.KinfoProc` subset exposing `Proc`. */
@:go.import("golang.org/x/sys/unix")
@:go.package("unix")
@:go.name("KinfoProc")
@:go.struct
@:goNative
extern class KinfoProc {
	@:go.name("Proc")
	@:go.valueField
	public var proc(default, never):ExternProc;
}
