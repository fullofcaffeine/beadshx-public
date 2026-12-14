package beadshx.nativeextern.crypto.tls;

/** Standard-library `crypto/tls` constants and key-pair loader. */
@:go.import("crypto/tls")
@:go.package("tls")
@:goNative
extern class TlsPkg {
	@:go.name("VersionTLS12") public static var versionTLS12(default, never):go.NativeUint16;

	@:go.tupleReturn
	@:go.tupleValueResults("0")
	@:go.name("LoadX509KeyPair")
	public static function loadX509KeyPair(certFile:String, keyFile:String):LoadKeyPairResult;
}
