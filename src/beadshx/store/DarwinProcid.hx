package beadshx.store;

import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.unix.DarwinUnixPkg;
import beadshx.nativeextern.unix.UnixPkg;
import beadshx.store.Procid.ProcidAccess;
import beadshx.store.Procid.ProcidPort;
import beadshx.store.Procid.ProcidVerifyResult;

/**
	Darwin port of `internal/procid/procid_darwin.go` (`Capture` + `Verify`).

	Queries `kern.proc.pid` via `unix.SysctlKinfoProc` and compares
	`darwin-v1:<sec>.<usec>` against the recorded birth token. `ESRCH` and
	`EIO` mean the process no longer exists (`ProcidNotMatched`).
**/
@:goBuildConstraint("darwin")
@:keep
@:goNative
final class DarwinProcid implements ProcidPort {
	static final installed:Bool = ProcidAccess.install(new DarwinProcid());

	public function new() {}

	public function verify(pid:Int, token:String):ProcidVerifyResult {
		final queried = DarwinUnixPkg.sysctlKinfoProc("kern.proc.pid", pid);
		final err = queried.value2;
		if (err != null) {
			if (Errors.matches(err, UnixPkg.esrch) || Errors.matches(err, UnixPkg.eio))
				return ProcidNotMatched;
			return ProcidUnverifiable('procid: sysctl process ${pid}: ${err.text()}');
		}
		final proc = queried.value1;
		if (proc == null)
			return ProcidNotMatched;
		final started = proc.proc.pStarttime;
		final current = 'darwin-v1:${StrconvPkg.formatInt(started.sec, 10)}.${started.usec}';
		return current == token ? ProcidMatched : ProcidNotMatched;
	}
}
