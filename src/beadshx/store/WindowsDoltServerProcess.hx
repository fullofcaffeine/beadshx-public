package beadshx.store;

#if (go || go_output)
import beadshx.nativeextern.os.File;
import beadshx.store.DoltServerProcess.DoltServerProcessAccess;
import beadshx.store.DoltServerProcess.DoltServerProcessPort;
import beadshx.store.StoreResult;

/**
	Windows detached `dolt sql-server` launcher (`internal/doltserver/doltserver_windows.go:27-29`).

	Sets `syscall.SysProcAttr{CreationFlags: syscall.CREATE_NEW_PROCESS_GROUP}` so
	the managed `dolt sql-server` survives parent exit without referencing Unix
	`Setpgid`.
**/
@:goBuildConstraint("windows")
@:keep
@:goNative
final class WindowsDoltServerProcess implements DoltServerProcessPort {
	static final installed:Bool = DoltServerProcessAccess.install(new WindowsDoltServerProcess());

	public function new() {}

	/** Starts `executable` detached in a new Windows process group (`CREATE_NEW_PROCESS_GROUP`). */
	public function startDetached(executable:String, args:Array<String>, workingDir:String, logFile:File):StoreResult<Int> {
		final cmd = WindowsDoltExecPkg.command(executable, ...args);
		cmd.dir = workingDir;
		cmd.stdoutFile = logFile;
		cmd.stderrFile = logFile;
		final procAttr = new WindowsDoltSysProcAttr();
		procAttr.creationFlags = WindowsDoltSyscallPkg.createNewProcessGroup;
		cmd.sysProcAttr = procAttr;
		final startErr = cmd.startNative();
		if (startErr != null)
			return Failure(startErr.text());
		final pid = cmd.process.pid;
		cmd.process.release();
		return Success(pid);
	}
}

@:goBuildConstraint("windows")
@:go.import("os")
@:go.package("os")
@:go.name("Process")
@:goNative
private extern class WindowsDoltOsProcess {
	@:go.name("Pid") public var pid(default, never):Int;
	@:go.name("Release") public function release():Null<go.NativeError>;
}

@:goBuildConstraint("windows")
@:go.import("syscall")
@:go.package("syscall")
@:goNative
private extern class WindowsDoltSyscallPkg {
	@:go.name("CREATE_NEW_PROCESS_GROUP") public static var createNewProcessGroup(default, never):go.NativeUint32;
}

@:goBuildConstraint("windows")
@:go.import("syscall")
@:go.package("syscall")
@:go.name("SysProcAttr")
@:go.struct
@:goNative
private extern class WindowsDoltSysProcAttr {
	public function new();

	@:go.name("CreationFlags") public var creationFlags:go.NativeUint32;
}

@:goBuildConstraint("windows")
@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
private extern class WindowsDoltExecCmd {
	@:go.name("Dir") public var dir:String;
	@:go.name("Stdout") public var stdoutFile:File;
	@:go.name("Stderr") public var stderrFile:File;
	@:go.name("SysProcAttr") public var sysProcAttr:WindowsDoltSysProcAttr;
	@:go.name("Process") public var process(default, never):WindowsDoltOsProcess;

	@:go.name("Start") public function startNative():Null<go.NativeError>;
}

@:goBuildConstraint("windows")
@:go.import("os/exec")
@:go.package("exec")
@:goNative
private extern class WindowsDoltExecPkg {
	@:go.name("Command") public static function command(name:String, arguments:haxe.Rest<String>):WindowsDoltExecCmd;
}
#end
