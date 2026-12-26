package beadshx.nativeextern.http;

/** Standard-library `net.Addr` network endpoint interface. */
@:go.import("net")
@:go.package("net")
@:go.name("Addr")
@:goNative
extern interface Addr {
	/** `net.Addr.Network`: returns the network name (e.g. `"tcp"`). */
	@:go.name("Network") public function network():String;

	/** `net.Addr.String`: returns the string form of the bound address (e.g. `"127.0.0.1:43210"`). */
	@:go.name("String") public function stringValue():String;
}
