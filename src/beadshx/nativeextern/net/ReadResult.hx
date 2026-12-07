package beadshx.nativeextern.net;

/** Typed carrier for Go's `(int, error)` result of `net.Conn.Read`. */
@:goNative
final class ReadResult {
	public var value1(default, null):Int;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:Int, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
