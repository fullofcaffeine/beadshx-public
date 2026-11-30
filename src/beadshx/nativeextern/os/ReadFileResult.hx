package beadshx.nativeextern.os;

/** Typed carrier for `os.ReadFile` bytes and native error results. */
@:goNative
final class ReadFileResult {
	public var value1(default, null):go.NativeSlice<go.NativeByte>;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:go.NativeSlice<go.NativeByte>, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
