package beadshx.nativeextern.os.signal;

import beadshx.nativeextern.os.Signal;
import go.NativeSendChan;
import haxe.extern.Rest;

/** Exact Go `os/signal` registration and teardown for process watch lifecycles. */
@:go.import("os/signal")
@:go.package("signal")
@:goNative
extern class SignalPkg {
	/** `signal.Notify`: relays the listed OS signals onto `channel`. */
	@:go.name("Notify") public static function notify(channel:NativeSendChan<Signal>, signals:Rest<Signal>):Void;

	/** `signal.Stop`: stops relaying OS signals onto `channel`. */
	@:go.name("Stop") public static function stop(channel:NativeSendChan<Signal>):Void;
}
