package beadshx.nativeextern.crypto.tls;

/** Typed carrier for `(tls.Certificate, error)` returned by `tls.LoadX509KeyPair`. */
@:goNative
final class LoadKeyPairResult {
	public var value1(default, null):Certificate;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:Certificate, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
