package beadshx.nativeextern.unix;

import beadshx.nativeextern.syscall.Errno;

/** Typed carrier for the `(r1, r2 uintptr, err syscall.Errno)` result of `unix.Syscall`. */
@:goNative
final class SyscallResult {
	public var r1(default, null):go.NativeUintptr;
	public var r2(default, null):go.NativeUintptr;
	public var err(default, null):Errno;

	public function new(r1:go.NativeUintptr, r2:go.NativeUintptr, err:Errno) {
		this.r1 = r1;
		this.r2 = r2;
		this.err = err;
	}
}
