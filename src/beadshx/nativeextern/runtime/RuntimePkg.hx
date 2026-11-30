package beadshx.nativeextern.runtime;

/** The standard-library garbage collector and memory statistics that upstream's profiling reads. */
@:go.import("runtime")
@:go.package("runtime")
@:goNative
extern class RuntimePkg {
	/** `runtime.GC`: runs a garbage collection and blocks until it completes. */
	@:go.name("GC") public static function gc():Void;

	/** `runtime.ReadMemStats`: fills `stats` with the allocator's statistics now. */
	@:go.name("ReadMemStats") public static function readMemStats(stats:MemStats):Void;
}
