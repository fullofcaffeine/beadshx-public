package beadshx.nativeextern.http;

/** Typed carrier for Go's `(net.Listener, error)` tuple returned by `net.Listen`. */
@:goNative
final class NetListenResult {
	public var value1(default, null):Null<Listener>;
	public var value2(default, null):Null<go.NativeError>;

	/** Creates a typed `net.Listen` tuple result. */
	public function new(value1:Null<Listener>, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
