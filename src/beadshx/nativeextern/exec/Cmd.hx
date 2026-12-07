package beadshx.nativeextern.exec;

import beadshx.nativeextern.bytes.Buffer;

/** A standard-library `*exec.Cmd` that captures stdout and stderr into buffers or discards stderr. */
@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
extern class Cmd {
	/** The working directory of the process; empty runs it in the current directory. */
	@:go.name("Dir") public var dir:String;

	/** Destination buffer for standard output when running with `run()`. */
	@:go.name("Stdout") public var stdout:Buffer;

	/** Destination buffer for standard error when running with `run()`. */
	@:go.name("Stderr") public var stderr:Buffer;

	@:go.tupleReturn
	@:go.name("Output") public function output():CmdOutputResult;

	/** Starts the process and waits for it; stdout and stderr go to configured buffers or the null device. */
	@:go.name("Run") public function run():Null<go.Error>;
}
