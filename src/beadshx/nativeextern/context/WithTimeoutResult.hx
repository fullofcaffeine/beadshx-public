package beadshx.nativeextern.context;

/** Typed carrier for Go's `(context.Context, context.CancelFunc)` result of `WithTimeout`. */
@:goNative
final class WithTimeoutResult {
	public final context:Context;

	/** Releases the deadline's timer, as Go's `defer cancel()` does; later calls do nothing. */
	public final cancel:Void->Void;

	public function new(context:Context, cancel:Void->Void) {
		this.context = context;
		this.cancel = cancel;
	}
}
