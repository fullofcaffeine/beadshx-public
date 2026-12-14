package beadshx.nativeextern.crypto.x509;

/** Standard-library `x509.CertPool` for external Dolt server TLS CA roots. */
@:go.import("crypto/x509")
@:go.package("x509")
@:go.name("CertPool")
@:go.struct
@:goNative
extern class CertPool {
	@:go.name("AppendCertsFromPEM") public function appendCertsFromPEM(pemCerts:go.NativeSlice<go.NativeByte>):Bool;
}
