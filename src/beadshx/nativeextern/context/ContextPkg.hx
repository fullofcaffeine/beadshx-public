package beadshx.nativeextern.context;

import beadshx.nativeextern.time.Duration;

/** Package functions that create a non-cancelled query context or one with a deadline. */
@:go.import("context")
@:go.package("context")
@:goNative
extern class ContextPkg {
	@:go.name("Background")
	public static function background():Context;

	/** A child of `parent` that ends after `timeout`; call the result's `cancel` when the work is done. */
	@:go.tupleReturn
	@:go.valueArgs("1")
	@:go.name("WithTimeout")
	public static function withTimeout(parent:Context, timeout:Duration):WithTimeoutResult;
}
