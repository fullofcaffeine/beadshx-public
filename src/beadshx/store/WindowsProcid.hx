package beadshx.store;

import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.windows.Filetime;
import beadshx.nativeextern.windows.WindowsPkg;
import beadshx.store.Procid.ProcidAccess;
import beadshx.store.Procid.ProcidPort;
import beadshx.store.Procid.ProcidVerifyResult;

/**
	Windows port of `internal/procid/procid_windows.go` (`Verify`).

	Opens the process with `SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION`,
	verifies liveness via `WaitForSingleObject(handle, 0) == WAIT_TIMEOUT`, and
	compares `windows-v1:<creation_filetime_uint64>` against the recorded birth
	token.
**/
@:goBuildConstraint("windows")
@:keep
@:goNative
final class WindowsProcid implements ProcidPort {
	/** `windows.SYNCHRONIZE (0x00100000) | windows.PROCESS_QUERY_LIMITED_INFORMATION (0x1000)`. */
	static inline final ACCESS_QUERY_AND_SYNC = 0x00101000;

	/** `windows.WAIT_OBJECT_0`: process handle is signaled (exited). */
	static inline final WAIT_OBJECT_0 = 0;

	/** `windows.WAIT_TIMEOUT`: process handle is unsignaled (still running). */
	static inline final WAIT_TIMEOUT = 0x00000102;

	static final installed:Bool = ProcidAccess.install(new WindowsProcid());

	public function new() {}

	public function verify(pid:Int, token:String):ProcidVerifyResult {
		if (pid <= 0)
			return ProcidNotMatched;
		final opened = WindowsPkg.openProcess(go.NativeUint32.fromInt(ACCESS_QUERY_AND_SYNC), false, go.NativeUint32.fromInt(pid));
		if (opened.value2 != null) {
			if (Errors.matches(opened.value2, WindowsPkg.errorInvalidParameter))
				return ProcidNotMatched;
			return ProcidUnverifiable('procid: open process ${pid}: ${opened.value2.text()}');
		}
		final handle = opened.value1;
		final waited = WindowsPkg.waitForSingleObject(handle, go.NativeUint32.fromInt(0));
		if (waited.value2 != null) {
			WindowsPkg.closeHandle(handle);
			return ProcidUnverifiable('procid: wait process ${pid}: ${waited.value2.text()}');
		}
		final waitCode = go.NativeUint32.toInt(waited.value1);
		if (waitCode == WAIT_OBJECT_0) {
			WindowsPkg.closeHandle(handle);
			return ProcidNotMatched;
		}
		if (waitCode != WAIT_TIMEOUT) {
			WindowsPkg.closeHandle(handle);
			return ProcidUnverifiable('procid: unexpected wait status ${waitCode}');
		}
		final created = new Filetime();
		final exited = new Filetime();
		final kernel = new Filetime();
		final user = new Filetime();
		final timesErr = WindowsPkg.getProcessTimes(handle, created, exited, kernel, user);
		WindowsPkg.closeHandle(handle);
		if (timesErr != null)
			return ProcidUnverifiable('procid: get process times: ${timesErr.text()}');
		final value = haxe.Int64.make(go.NativeUint32.toInt(created.highDateTime), go.NativeUint32.toInt(created.lowDateTime));
		final current = 'windows-v1:${haxe.Int64.toStr(value)}';
		return current == token ? ProcidMatched : ProcidNotMatched;
	}
}
