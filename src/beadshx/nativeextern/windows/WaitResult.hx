package beadshx.nativeextern.windows;

/** Typed carrier for `(event uint32, err error)` returned by `windows.WaitForSingleObject`. */
@:goBuildConstraint("windows")
@:goNative
final class WaitResult {
	public var value1(default, null):go.NativeUint32;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:go.NativeUint32, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
