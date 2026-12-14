package beadshx.nativeextern.crypto.x509;

/** Standard-library `crypto/x509` constructors. */
@:go.import("crypto/x509")
@:go.package("x509")
@:goNative
extern class X509Pkg {
	@:go.name("NewCertPool") public static function newCertPool():CertPool;
}
