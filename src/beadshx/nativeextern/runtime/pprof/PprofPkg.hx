package beadshx.nativeextern.runtime.pprof;

import beadshx.nativeextern.os.File;

/**
	The standard-library `runtime/pprof` CPU and heap profiles. Go takes an
	`io.Writer`; upstream passes the `*os.File` that it created, so the writer
	is typed as that file.
**/
@:go.import("runtime/pprof")
@:go.package("pprof")
@:goNative
extern class PprofPkg {
	/** `pprof.StartCPUProfile`: an error when a CPU profile is already running. */
	@:go.name("StartCPUProfile") public static function startCpuProfile(writer:File):Null<go.NativeError>;

	/** `pprof.StopCPUProfile`: writes the running CPU profile, if any, and stops it. */
	@:go.name("StopCPUProfile") public static function stopCpuProfile():Void;

	/** `pprof.WriteHeapProfile`: the heap profile as of the most recently completed garbage collection. */
	@:go.name("WriteHeapProfile") public static function writeHeapProfile(writer:File):Null<go.NativeError>;
}
