package beadshx.store;

import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.windows.Filetime;
import beadshx.nativeextern.windows.Handle;
import beadshx.nativeextern.windows.WindowsPkg;
import beadshx.store.Procid.ProcidAccess;
import beadshx.store.Procid.ProcidPort;
import beadshx.store.Procid.ProcidVerifyResult;
import beadshx.store.ProxiedServerRules.formatWindowsBirthToken;

/**
	Windows port of `internal/procid/procid_windows.go` (`Verify`).

	Upstream opens with `PROCESS_QUERY_LIMITED_INFORMATION` (`0x1000`) and calls
	`GetExitCodeProcess(handle, &code)` against `STILL_ACTIVE` (`259`). Because
	the locked `haxe.go` compiler does not yet expose `*uint32` pointers
	(`go.NativePointer` covers `Int`, `String`, `Bool`, and `go.NativeAnyMap`),
	this port tries `SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION` first to
	verify liveness via `WaitForSingleObject(handle, 0) == WAIT_TIMEOUT`, and
	falls back to `PROCESS_QUERY_LIMITED_INFORMATION` alone on
	`ERROR_ACCESS_DENIED` (checking non-zero `GetProcessTimes` `exitTime` for
	terminated handles) so restricted DACLs that deny `SYNCHRONIZE` never turn
	a live proxy into `ProcidUnverifiable`. Creation timestamps are formatted as
	exact unsigned 64-bit `windows-v1:<uint64>` tokens via
	`formatWindowsBirthToken`.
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
			if (Errors.matches(opened.value2, WindowsPkg.errorAccessDenied))
				return verifyQueryLimitedOnly(pid, token);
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
		return verifyBirthToken(handle, token, false);
	}

	static function verifyQueryLimitedOnly(pid:Int, token:String):ProcidVerifyResult {
		final opened = WindowsPkg.openProcess(WindowsPkg.processQueryLimitedInformation, false, go.NativeUint32.fromInt(pid));
		if (opened.value2 != null) {
			if (Errors.matches(opened.value2, WindowsPkg.errorInvalidParameter))
				return ProcidNotMatched;
			return ProcidUnverifiable('procid: open process ${pid}: ${opened.value2.text()}');
		}
		return verifyBirthToken(opened.value1, token, true);
	}

	static function verifyBirthToken(handle:Handle, token:String, checkExitTime:Bool):ProcidVerifyResult {
		final created = new Filetime();
		final exited = new Filetime();
		final kernel = new Filetime();
		final user = new Filetime();
		final timesErr = WindowsPkg.getProcessTimes(handle, created, exited, kernel, user);
		WindowsPkg.closeHandle(handle);
		if (timesErr != null)
			return ProcidUnverifiable('procid: get process times: ${timesErr.text()}');
		if (checkExitTime && (go.NativeUint32.toInt(exited.highDateTime) != 0 || go.NativeUint32.toInt(exited.lowDateTime) != 0))
			return ProcidNotMatched;
		final current = formatWindowsBirthToken(go.NativeUint32.toInt(created.highDateTime), go.NativeUint32.toInt(created.lowDateTime));
		return current == token ? ProcidMatched : ProcidNotMatched;
	}
}
