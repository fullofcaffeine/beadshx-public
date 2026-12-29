package beadshx.bootstrap;

import beadshx.store.DarwinProcid;
import beadshx.store.EmbeddedCgoStore;
import beadshx.store.EmbeddedPrimeMemoryDriver;
import beadshx.store.EmbeddedStoreAccess;
import beadshx.store.WriteTransportAccess;
import beadshx.store.uow.EmbeddedInitDriver;
import beadshx.store.LinuxProcid;
import beadshx.store.UnixDoltServerProcess;
import beadshx.store.WindowsDoltServerProcess;
import beadshx.store.WindowsProcid;
import beadshx.store.uow.EmbeddedBackupDriver;
import beadshx.store.uow.EmbeddedDoltRemoteDriver;
import beadshx.store.uow.EmbeddedMaintenanceDriver;
import beadshx.store.uow.EmbeddedSchemaMigrateDriver;
import beadshx.workspace.DarwinKernelPaths;
import beadshx.workspace.UnixGateLocks;
import beadshx.workspace.WindowsGateLocks;
import beadshx.bootstrap.CommandProcess.commandApplication;
import beadshx.cli.SystemOutput;
import beadshx.workspace.GoWorkspace;

/**
 * Starts the Haxe-authored BeadsHX development binary.
 *
 * Why: command behavior needs one honest product-owned process boundary before
 * any task operation is ported. What: it reports the BeadsHX build identity and
 * exact upstream compatibility target. How: haxe.go lowers this entry point
 * into the existing caller-owned Go module without touching task state.
 */
@:goNative
class Main {
	static function main():Void {
		EmbeddedStoreAccess.beginCommandScope();
		final exitCode = try {
			commandApplication(new GoWorkspace(), new SystemOutput()).run(Sys.args());
		} catch (error:haxe.Exception) {
			EmbeddedStoreAccess.endCommandScope();
			throw error;
		}
		EmbeddedStoreAccess.endCommandScope();
		Sys.exit(exitCode);
	}
}
