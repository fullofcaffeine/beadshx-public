package beadshx.nativeextern.runtime.trace;

import beadshx.nativeextern.os.File;

/**
	The standard-library `runtime/trace` execution trace. Go takes an
	`io.Writer`; upstream passes the `*os.File` that it created, so the writer
	is typed as that file.
**/
@:go.import("runtime/trace")
@:go.package("trace")
@:goNative
extern class TracePkg {
	/** `trace.Start`: an error when tracing is already enabled. */
	@:go.name("Start") public static function start(writer:File):Null<go.NativeError>;

	/** `trace.Stop`: returns once the last of the trace is written. */
	@:go.name("Stop") public static function stop():Void;
}
