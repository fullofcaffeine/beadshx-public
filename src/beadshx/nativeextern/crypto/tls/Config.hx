package beadshx.nativeextern.crypto.tls;

import beadshx.nativeextern.crypto.x509.CertPool;

/** Standard-library `tls.Config` fields used by `ExternalDoltConfig.TLSClientConfig`. */
@:go.import("crypto/tls")
@:go.package("tls")
@:go.name("Config")
@:go.struct
@:goNative
extern class Config {
	public function new();

	@:go.name("MinVersion") public var minVersion:go.NativeUint16;
	@:go.name("InsecureSkipVerify") public var insecureSkipVerify:Bool;
	@:go.name("ServerName") public var serverName:String;
	@:go.name("RootCAs") public var rootCAs:Null<CertPool>;
}
