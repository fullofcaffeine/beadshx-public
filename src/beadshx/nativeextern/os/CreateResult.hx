package beadshx.nativeextern.os;

/** Typed carrier for `os.Create` file and native error results; the file is nil when the error is not. */
@:goNative
final class CreateResult {
	public var value1(default, null):Null<File>;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:Null<File>, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
