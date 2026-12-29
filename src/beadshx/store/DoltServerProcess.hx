package beadshx.store;

#if (go || go_output)
import beadshx.nativeextern.os.File;
import beadshx.store.StoreResult;

/**
	Platform port for starting a detached `dolt sql-server` child process.

	Why: Unix detaches child processes via `syscall.SysProcAttr{Setpgid: true}`
	(`internal/doltserver/procattr_other_unix.go:16-17`), while Windows uses
	`syscall.SysProcAttr{CreationFlags: syscall.CREATE_NEW_PROCESS_GROUP}`
	(`internal/doltserver/doltserver_windows.go:27-29`). Go's `syscall.SysProcAttr`
	fields differ by target OS, so platform-constrained adapters register through
	this port while keeping common generated Go free of OS-specific fields.
**/
@:goNative
interface DoltServerProcessPort {
	/**
		Starts `executable` with `args` in working directory `workingDir`,
		redirecting stdout/stderr to `logFile` and detaching from the caller's
		process group, then releases the parent process handle and returns the
		child PID.
	**/
	function startDetached(executable:String, args:Array<String>, workingDir:String, logFile:File):StoreResult<Int>;
}

/**
	Owns platform selection for detached `dolt sql-server` process launch.

	Common generated files reference only this access point; OS-constrained
	modules (`UnixDoltServerProcess`, `WindowsDoltServerProcess`) register their
	implementation at init time.
**/
@:goNative
final class DoltServerProcessAccess {
	static var implementation:DoltServerProcessPort = new FallbackDoltServerProcess();

	/** Installs the platform-specific detached process launcher. */
	public static function install(value:DoltServerProcessPort):Bool {
		implementation = value;
		return true;
	}

	/** Starts a detached `dolt sql-server` child process and returns its PID. */
	public static function startDetached(executable:String, args:Array<String>, workingDir:String, logFile:File):StoreResult<Int> {
		return implementation.startDetached(executable, args, workingDir, logFile);
	}
}

/** Fallback launcher for platforms without an OS-specific process-group adapter. */
@:goNative
private final class FallbackDoltServerProcess implements DoltServerProcessPort {
	public function new() {}

	public function startDetached(executable:String, args:Array<String>, workingDir:String, logFile:File):StoreResult<Int> {
		final cmd = FallbackExecPkg.command(executable, ...args);
		cmd.dir = workingDir;
		cmd.stdoutFile = logFile;
		cmd.stderrFile = logFile;
		final startErr = cmd.startNative();
		if (startErr != null)
			return Failure(startErr.text());
		final pid = cmd.process.pid;
		cmd.process.release();
		return Success(pid);
	}
}

@:go.import("os")
@:go.package("os")
@:go.name("Process")
@:goNative
private extern class FallbackOsProcess {
	@:go.name("Pid") public var pid(default, never):Int;
	@:go.name("Release") public function release():Null<go.NativeError>;
}

@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
private extern class FallbackExecCmd {
	@:go.name("Dir") public var dir:String;
	@:go.name("Stdout") public var stdoutFile:File;
	@:go.name("Stderr") public var stderrFile:File;
	@:go.name("Process") public var process(default, never):FallbackOsProcess;

	@:go.name("Start") public function startNative():Null<go.NativeError>;
}

@:go.import("os/exec")
@:go.package("exec")
@:goNative
private extern class FallbackExecPkg {
	@:go.name("Command") public static function command(name:String, arguments:haxe.Rest<String>):FallbackExecCmd;
}
#end
