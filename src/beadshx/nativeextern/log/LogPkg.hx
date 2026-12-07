package beadshx.nativeextern.log;

/** Exact standard-library `log.Print`, matching Go's timestamped stderr log lines for circuit-breaker transitions. */
@:go.import("log")
@:go.package("log")
@:goNative
extern class LogPkg {
	@:go.name("Print") public static function print(message:String):Void;
}
