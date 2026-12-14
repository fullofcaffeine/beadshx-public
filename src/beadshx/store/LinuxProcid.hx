package beadshx.store;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.Procid.ProcidAccess;
import beadshx.store.Procid.ProcidPort;
import beadshx.store.Procid.ProcidVerifyResult;
import beadshx.store.ProxiedServerRules.parseLinuxProcStatStartTime;

/**
	Linux port of `internal/procid/procid_linux.go` (`Capture` + `Verify`).

	Reads `/proc/sys/kernel/random/boot_id` and `/proc/<pid>/stat` and compares
	`linux-v1:<boot_id>:<starttime>` against the recorded birth token. Missing
	`/proc/<pid>/stat` or zombie/dead state (`Z`, `X`, `x`) yields `ProcidNotMatched`.
**/
@:goBuildConstraint("linux")
@:keep
@:goNative
final class LinuxProcid implements ProcidPort {
	static inline final BOOT_ID_PATH = "/proc/sys/kernel/random/boot_id";

	static final installed:Bool = ProcidAccess.install(new LinuxProcid());

	public function new() {}

	public function verify(pid:Int, token:String):ProcidVerifyResult {
		final bootRead = OsPkg.readFile(BOOT_ID_PATH);
		if (bootRead.value2 != null)
			return ProcidUnverifiable('procid: read boot ID ${BOOT_ID_PATH}: ${bootRead.value2.text()}');
		final bootId = goTrimSpace(BytesPkg.newBuffer(bootRead.value1).stringValue());
		final statRead = OsPkg.readFile('/proc/${pid}/stat');
		if (statRead.value2 != null) {
			if (OsPkg.isNotExist(statRead.value2))
				return ProcidNotMatched;
			return ProcidUnverifiable('procid: read stat for ${pid}: ${statRead.value2.text()}');
		}
		return switch parseLinuxProcStatStartTime(BytesPkg.newBuffer(statRead.value1).stringValue()) {
			case LinuxProcGone: ProcidNotMatched;
			case LinuxProcMalformed(message): ProcidUnverifiable(message);
			case LinuxProcStartTime(startTime):
				final current = 'linux-v1:${bootId}:${startTime}';
				current == token ? ProcidMatched : ProcidNotMatched;
		};
	}
}
