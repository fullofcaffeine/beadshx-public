package beadshx.nativeextern.http;

/** Standard-library `net.Listener` stream listener interface. */
@:go.import("net")
@:go.package("net")
@:go.name("Listener")
@:goNative
extern interface Listener {
	/** `net.Listener.Addr`: returns the listener's bound network address. */
	@:go.name("Addr") public function addr():Addr;

	/** `net.Listener.Close`: closes the listener and stops accepting connections. */
	@:go.name("Close") public function close():Null<go.NativeError>;
}
