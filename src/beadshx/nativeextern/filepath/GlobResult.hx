package beadshx.nativeextern.filepath;

/** Typed carrier for the `(matches []string, err error)` result of `filepath.Glob`. */
@:goNative
final class GlobResult {
	public var value1(default, null):go.NativeStringSlice;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:go.NativeStringSlice, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
