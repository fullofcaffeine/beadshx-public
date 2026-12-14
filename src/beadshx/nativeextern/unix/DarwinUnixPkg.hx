package beadshx.nativeextern.unix;

/**
	The darwin-only `golang.org/x/sys/unix` names of upstream's
	canonicalCaseFast (internal/utils/path_case_darwin.go): the raw fcntl
	system call that asks for a descriptor's path, which has no typed wrapper.

	`SYS_FCNTL` and `F_GETPATH` exist only in darwin's files of the package, so
	only a `@:goBuildConstraint("darwin")` module may use this class.
**/
@:go.import("golang.org/x/sys/unix")
@:go.package("unix")
@:goNative
extern class DarwinUnixPkg {
	@:go.name("SYS_FCNTL") public static var sysFcntl(default, never):go.NativeUintptr;

	/** The fcntl command that writes the descriptor's path, NUL-terminated, into a buffer of `pathMax` bytes. */
	@:go.name("F_GETPATH") public static var fGetpath(default, never):go.NativeUintptr;

	/** `unix.PathMax`: darwin's MAXPATHLEN, 1024. */
	@:go.name("PathMax") public static var pathMax(default, never):Int;

	/**
		`unix.Syscall(trap, a1, a2, a3)`. Pass a buffer's address only as
		`go.NativeUintptr.syscallAddress(buffer)`, written as the argument
		itself, so that Go keeps the buffer alive during the call.
	**/
	@:go.tupleReturn
	@:go.tupleValueResults("2")
	@:go.name("Syscall")
	public static function syscall(trap:go.NativeUintptr, a1:go.NativeUintptr, a2:go.NativeUintptr, a3:go.NativeUintptr):SyscallResult;

	/** `unix.SysctlKinfoProc("kern.proc.pid", pid)`: darwin process metadata including start time. */
	@:go.tupleReturn
	@:go.name("SysctlKinfoProc")
	public static function sysctlKinfoProc(name:String, args:haxe.Rest<Int>):KinfoProcResult;
}
