package beadshx.nativeextern.os;

/** Typed carrier for `(*os.File).WriteString` byte count and native error results. */
@:goNative
final class WriteStringResult {
	public var value1(default, null):Int;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:Int, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
