package beadshx.nativeextern.unix;

/** Typed carrier for `(*unix.KinfoProc, error)` returned by `unix.SysctlKinfoProc` on darwin. */
@:goBuildConstraint("darwin")
@:goNative
final class KinfoProcResult {
	public var value1(default, null):Null<KinfoProc>;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:Null<KinfoProc>, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
