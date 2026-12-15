package beadshx.nativeextern.time;

import go.NativeRecvChan;
import go.NativeValue;

/** Exact Go `*time.Ticker` whose `C` channel delivers periodic tick timestamps. */
@:go.import("time")
@:go.package("time")
@:go.name("Ticker")
@:go.struct
@:goNative
extern class Ticker {
	/** `Ticker.C`: receive-only native Go channel (`<-chan time.Time`). */
	@:go.name("C") public final c:NativeRecvChan<NativeValue<Time>>;

	/** `Ticker.Stop`: turns off the ticker without closing `C`. */
	@:go.name("Stop") public function stop():Void;
}
