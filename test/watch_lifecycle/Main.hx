import beadshx.cli.SystemWatch;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.os.Signal;
import beadshx.nativeextern.syscall.SyscallPkg;
import beadshx.nativeextern.time.TimePkg;
import go.NativeChan;
import go.Select;

/**
	Exercises the Haxe-authored `SystemWatch` lifecycle and blocking Go `select`
	over native `chan os.Signal` and `time.Ticker.C` (replacing `watchfacade`).
**/
@:goNative
final class Main {
	/** Runs the native watch lifecycle contract checks. */
	public static function main():Void {
		// 1. An unstarted watch reports stop immediately and closes idempotently.
		final inert = SystemWatch.withIntervalNanos(1000000);
		if (!inert.waitForStop()) {
			throw "unstarted watch did not report stop";
		}
		inert.close();
		inert.close();

		// 2. Active watch starts idempotently, reports a 1ms tick as non-stop,
		// and closes idempotently so subsequent waits report stop.
		final watch = SystemWatch.withIntervalNanos(1000000);
		watch.start();
		watch.start();
		if (watch.waitForStop()) {
			throw "timer tick reported a stop signal";
		}
		watch.close();
		watch.close();
		if (!watch.waitForStop()) {
			throw "closed watch did not report stop";
		}

		// 3. Buffered signal channel takes the stop branch against a slow ticker.
		final signals:NativeChan<Signal> = NativeChan.make(1);
		final slowTicker = TimePkg.newTicker(TimePkg.duration(1000000000));
		signals.send(OsPkg.interrupt);
		var stopped:Bool;
		Select.run(recvDiscard(signals, () -> {
			stopped = true;
		}), recvDiscard(slowTicker.c, () -> {
			stopped = false;
		}));
		if (!stopped) {
			slowTicker.stop();
			throw "interrupt signal did not report stop";
		}
		signals.send(SyscallPkg.sigterm);
		Select.run(recvDiscard(signals, () -> {
			stopped = true;
		}), recvDiscard(slowTicker.c, () -> {
			stopped = false;
		}));
		slowTicker.stop();
		if (!stopped) {
			throw "SIGTERM signal did not report stop";
		}

		Sys.println("watch lifecycle contracts: PASS");
	}
}
