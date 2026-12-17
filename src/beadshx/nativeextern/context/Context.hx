package beadshx.nativeextern.context;

/** Exact Go context interface used by exported Beads query roles and bounded processes. */
@:go.import("context")
@:go.package("context")
@:go.name("Context")
@:goNative
extern interface Context {
	/** Null while the context is live; then `context deadline exceeded` or `context canceled`. */
	@:go.name("Err") function err():Null<go.Error>;

	/** Lossless context error for `errors.Is` classification against `context.Canceled` / `DeadlineExceeded`. */
	@:go.name("Err") function errNative():go.NativeError;
}
