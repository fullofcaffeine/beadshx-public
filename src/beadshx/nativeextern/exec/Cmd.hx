package beadshx.nativeextern.exec;

import beadshx.nativeextern.bytes.Buffer;
import beadshx.nativeextern.os.File;

/** A standard-library `*exec.Cmd` that captures stdout and stderr into buffers, inherits `*os.File` streams, or discards stderr. */
@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
extern class Cmd {
	/** The working directory of the process; empty runs it in the current directory. */
	@:go.name("Dir") public var dir:String;

	/** Process environment (`[]string` of `KEY=VALUE` entries); nil inherits the current environment. */
	@:go.name("Env") public var env:go.NativeStringSlice;

	/** Inherited `*os.File` for standard input when running with `run()` or `runNative()`. */
	@:go.name("Stdin") public var stdinFile:File;

	/** Inherited `*os.File` for standard output when running with `run()` or `runNative()`. */
	@:go.name("Stdout") public var stdoutFile:File;

	/** Inherited `*os.File` for standard error when running with `run()` or `runNative()`. */
	@:go.name("Stderr") public var stderrFile:File;

	/** Destination buffer for standard output when running with `run()`. */
	@:go.name("Stdout") public var stdout:Buffer;

	/** Destination buffer for standard error when running with `run()`. */
	@:go.name("Stderr") public var stderr:Buffer;

	@:go.tupleReturn
	@:go.name("Output") public function output():CmdOutputResult;

	/** `(*exec.Cmd).CombinedOutput`: runs the process and returns combined standard output and standard error. */
	@:go.tupleReturn
	@:go.name("CombinedOutput") public function combinedOutput():CmdOutputResult;

	/** Starts the process and waits for it; stdout and stderr go to configured buffers or the null device. */
	@:go.name("Run") public function run():Null<go.Error>;

	/** Starts the process and waits for it, preserving the lossless Go `error` interface for `errors.AsType`. */
	@:go.name("Run") public function runNative():Null<go.NativeError>;
}
