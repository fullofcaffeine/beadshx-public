package beadshx.store;

#if (go || go_output)
import beadshx.nativeextern.os.File;
import beadshx.store.DoltServerProcess.DoltServerProcessAccess;
import beadshx.store.DoltServerProcess.DoltServerProcessPort;
import beadshx.store.StoreResult;

/**
	Unix detached `dolt sql-server` launcher (`internal/doltserver/procattr_other_unix.go:16-17`).

	Sets `syscall.SysProcAttr{Setpgid: true}` so the managed `dolt sql-server`
	survives parent shell signals and exit.
**/
@:goBuildConstraint("unix")
@:keep
@:goNative
final class UnixDoltServerProcess implements DoltServerProcessPort {
	static final installed:Bool = DoltServerProcessAccess.install(new UnixDoltServerProcess());

	public function new() {}

	/** Starts `executable` detached in its own Unix process group (`Setpgid: true`). */
	public function startDetached(executable:String, args:Array<String>, workingDir:String, logFile:File):StoreResult<Int> {
		final cmd = UnixDoltExecPkg.command(executable, ...args);
		cmd.dir = workingDir;
		cmd.stdoutFile = logFile;
		cmd.stderrFile = logFile;
		final procAttr = new UnixDoltSysProcAttr();
		procAttr.setpgid = true;
		cmd.sysProcAttr = procAttr;
		final startErr = cmd.startNative();
		if (startErr != null)
			return Failure(startErr.text());
		final pid = cmd.process.pid;
		cmd.process.release();
		return Success(pid);
	}
}

@:goBuildConstraint("unix")
@:go.import("os")
@:go.package("os")
@:go.name("Process")
@:goNative
private extern class UnixDoltOsProcess {
	@:go.name("Pid") public var pid(default, never):Int;
	@:go.name("Release") public function release():Null<go.NativeError>;
}

@:goBuildConstraint("unix")
@:go.import("syscall")
@:go.package("syscall")
@:go.name("SysProcAttr")
@:go.struct
@:goNative
private extern class UnixDoltSysProcAttr {
	public function new();

	@:go.name("Setpgid") public var setpgid:Bool;
}

@:goBuildConstraint("unix")
@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
private extern class UnixDoltExecCmd {
	@:go.name("Dir") public var dir:String;
	@:go.name("Stdout") public var stdoutFile:File;
	@:go.name("Stderr") public var stderrFile:File;
	@:go.name("SysProcAttr") public var sysProcAttr:UnixDoltSysProcAttr;
	@:go.name("Process") public var process(default, never):UnixDoltOsProcess;

	@:go.name("Start") public function startNative():Null<go.NativeError>;
}

@:goBuildConstraint("unix")
@:go.import("os/exec")
@:go.package("exec")
@:goNative
private extern class UnixDoltExecPkg {
	@:go.name("Command") public static function command(name:String, arguments:haxe.Rest<String>):UnixDoltExecCmd;
}
#end
