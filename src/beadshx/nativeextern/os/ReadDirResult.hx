package beadshx.nativeextern.os;

/** Typed carrier for `os.ReadDir` directory entries and native error results. */
@:goNative
final class ReadDirResult {
	public var value1(default, null):go.NativeSlice<DirEntry>;
	public var value2(default, null):Null<go.NativeError>;

	/** Creates a carrier holding native `[]os.DirEntry` entries and any read error. */
	public function new(value1:go.NativeSlice<DirEntry>, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
