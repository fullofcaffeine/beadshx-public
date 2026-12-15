package beadshx.cli;

import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.os.Signal;
import beadshx.nativeextern.os.signal.SignalPkg;
import beadshx.nativeextern.syscall.SyscallPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.Ticker;
import beadshx.nativeextern.time.TimePkg;
import go.NativeChan;
import go.Select;

/** Owns the native timer and interrupt channel while Haxe owns watch policy. */
@:goNative
final class SystemWatch implements WatchPort {
	static inline final DEFAULT_INTERVAL_NANOS = 2000000000;

	var interval:Duration;
	var signals:Null<NativeChan<Signal>>;
	var ticker:Null<Ticker>;

	/** Creates an inert watch lifecycle using the default 2-second poll interval. */
	public function new() {
		interval = TimePkg.duration(DEFAULT_INTERVAL_NANOS);
		signals = null;
		ticker = null;
	}

	/** Creates an inert watch lifecycle with a custom poll interval in nanoseconds. */
	public static function withIntervalNanos(nanoseconds:Int):SystemWatch {
		final watch = new SystemWatch();
		watch.interval = TimePkg.duration(nanoseconds);
		return watch;
	}

	/** Begins interrupt delivery and polling. Repeated calls are harmless. */
	public function start():Void {
		if (ticker != null) {
			return;
		}
		final activeSignals:NativeChan<Signal> = NativeChan.make(1);
		SignalPkg.notify(activeSignals, OsPkg.interrupt, SyscallPkg.sigterm);
		signals = activeSignals;
		ticker = TimePkg.newTicker(interval);
	}

	/** Blocks until the next poll tick or process stop signal. */
	public function waitForStop():Bool {
		final activeTicker = ticker;
		final activeSignals = signals;
		if (activeTicker == null || activeSignals == null) {
			return true;
		}
		var stopped:Bool;
		Select.run(recvDiscard(activeSignals, () -> {
			stopped = true;
		}), recvDiscard(activeTicker.c, () -> {
			stopped = false;
		}));
		return stopped;
	}

	/** Releases signal and timer resources. Repeated calls are harmless. */
	public function close():Void {
		final activeTicker = ticker;
		final activeSignals = signals;
		if (activeTicker == null) {
			return;
		}
		if (activeSignals != null) {
			SignalPkg.stop(activeSignals);
		}
		activeTicker.stop();
		ticker = null;
		signals = null;
	}
}
