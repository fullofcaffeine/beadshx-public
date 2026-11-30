package beadshx.nativeextern.exec;

/** A standard-library `*exec.Cmd` that captures stdout and keeps stderr out of the terminal. */
@:go.import("os/exec")
@:go.package("exec")
@:go.name("Cmd")
@:goNative
extern class Cmd {
	/** The working directory of the process; empty runs it in the current directory. */
	@:go.name("Dir") public var dir:String;

	@:go.tupleReturn
	@:go.name("Output") public function output():CmdOutputResult;

	/** Starts the process and waits for it; stdout and stderr go to the null device. */
	@:go.name("Run") public function run():Null<go.Error>;
}
