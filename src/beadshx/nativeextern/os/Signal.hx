package beadshx.nativeextern.os;

/** Opaque native `os.Signal` interface value delivered by `os/signal.Notify`. */
@:go.import("os")
@:go.package("os")
@:go.name("Signal")
extern interface Signal {
	/** `os.Signal.String`: printable name of the OS signal. */
	@:go.name("String") public function toString():String;
}
