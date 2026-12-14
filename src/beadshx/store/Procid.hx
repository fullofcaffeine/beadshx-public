package beadshx.store;

/** Outcome of verifying a recorded PID against its OS process-birth token (`internal/procid`). */
enum ProcidVerifyResult {
	/** Process is currently alive and its OS birth token matches the recorded token. */
	ProcidMatched;

	/** Process is dead, exited, or its PID was recycled (birth token does not match). */
	ProcidNotMatched;

	/** Platform or OS error prevented verifying process identity. */
	ProcidUnverifiable(message:String);
}

/** Platform-specific process-birth verifier (`internal/procid.Verify`). */
interface ProcidPort {
	function verify(pid:Int, token:String):ProcidVerifyResult;
}

/**
	Owns platform selection for OS process-birth token verification.

	Why: `internal/procid` uses darwin `unix.SysctlKinfoProc`, linux `/proc`,
	and windows `OpenProcess`/`GetProcessTimes`. Each platform module installs
	itself under its own `@:goBuildConstraint` so the common generated package
	never names platform-only Go packages.
**/
final class ProcidAccess {
	static var implementation:ProcidPort = new UnsupportedProcid();

	public static function install(value:ProcidPort):Bool {
		implementation = value;
		return true;
	}

	public static function verify(pid:Int, token:String):ProcidVerifyResult {
		return implementation.verify(pid, token);
	}
}

private final class UnsupportedProcid implements ProcidPort {
	public function new() {}

	public function verify(pid:Int, token:String):ProcidVerifyResult {
		return ProcidUnverifiable("procid: process identity verification is unsupported on this platform");
	}
}
