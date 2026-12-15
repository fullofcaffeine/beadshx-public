package beadshx.nativeextern.crypto.tls;

/** Standard-library `crypto/tls` constants for external Dolt TLS config. */
@:go.import("crypto/tls")
@:go.package("tls")
@:goNative
extern class TlsPkg {
	@:go.name("VersionTLS12") public static var versionTLS12(default, never):go.NativeUint16;
}
