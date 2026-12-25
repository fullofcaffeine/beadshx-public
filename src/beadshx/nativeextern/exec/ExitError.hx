package beadshx.nativeextern.exec;

/** Standard-library `*exec.ExitError` returned by `(*exec.Cmd).Run` when a child exits with a non-zero status. */
@:go.import("os/exec")
@:go.package("exec")
@:go.name("ExitError")
@:go.struct
@:goNative
extern class ExitError {
	/** `(*exec.ExitError).ExitCode`: the child process exit code (promoted from `*os.ProcessState`). */
	@:go.name("ExitCode") public function exitCode():Int;
}
