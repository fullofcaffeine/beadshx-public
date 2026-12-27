package beadshx.store;

import beadshx.cli.PrimeRenderer.extractMemoriesFromConfig;
import beadshx.config.ConfigKeys.ConfigSetting;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedSession.EmbeddedRead;
import beadshx.store.PrimeMemoryAccess.PrimeMemoryPort;
import beadshx.store.PrimeMemoryAccess.PrimeMemoryReadOutcome;
import beadshx.store.SchemaSkew.SchemaSkewAbort;

/**
	CGO-backed lazy read-only driver for `bd prime` memory injection
	(`cmd/bd/prime.go:45-63, 467-492`, `internal/storage/memoryops/memories.go`).

	Why: `bd prime` runs as a no-DB command and only opens storage lazily to read
	`kv.memory.*` config keys under `BEADS_PRIME_TIMEOUT` (default `10s`). Keeping
	this in a dedicated `@:goBuildConstraint("cgo")` driver avoids modifying
	`EmbeddedStorePort.hx` or `EmbeddedWritePort.hx` and lets `nocgo` builds omit
	the embedded Dolt driver cleanly.
**/
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedPrimeMemoryDriver implements PrimeMemoryPort {
	static final installed:Bool = PrimeMemoryAccess.install(new EmbeddedPrimeMemoryDriver());

	/** Creates the CGO prime memory reader registered at package initialization. */
	public function new() {}

	/**
		Opens the embedded Dolt store with a deadline context from `rawTimeoutEnv`,
		reads `SELECT \`key\`, value FROM config`, and extracts `kv.memory.*` entries.

		Always releases the deadline timer and never throws out of `bd prime`:
		timeouts return `PrimeMemoriesTimedOut`, while schema skew or missing/corrupt
		stores return `PrimeMemoriesUnavailable`.
	**/
	public function readMemories(beadsDir:String, databaseName:String, rawTimeoutEnv:String):PrimeMemoryReadOutcome {
		final timeout = parseTimeoutDuration(rawTimeoutEnv);
		final roundedDuration = timeout.round(TimePkg.parseDuration("1ms").value1).toString();
		final timed = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final timeoutCtx = timed.context;
		final readResult:Null<EmbeddedRead<StoreResult<Array<ConfigSetting>>>> = try {
			EmbeddedSession.withRead(beadsDir, databaseName, SqlCustomConfigReader.readSettings, timeoutCtx);
		} catch (_:SchemaSkewAbort) {
			timed.cancel();
			return PrimeMemoriesUnavailable;
		} catch (_:haxe.Exception) {
			final timedOut = isDeadlineExceeded(timeoutCtx);
			timed.cancel();
			return timedOut ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
		}
		final timedOut = isDeadlineExceeded(timeoutCtx);
		timed.cancel();
		if (readResult == null)
			return timedOut ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
		return switch readResult {
			case EmbeddedReadNotStarted(_, error, _):
				final msg = error != null ? error.toString() : "";
					(timedOut
						|| msg.indexOf("context deadline exceeded") >= 0) ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
			case EmbeddedReadFinished(Failure(message), _):
				(timedOut
					|| message.indexOf("context deadline exceeded") >= 0) ? PrimeMemoriesTimedOut(roundedDuration) : PrimeMemoriesUnavailable;
			case EmbeddedReadFinished(Success(settings), _):
				PrimeMemoriesLoaded(extractMemoriesFromConfig(settings));
		};
	}

	/** Parses `BEADS_PRIME_TIMEOUT` (`primeStoreTimeout`, `cmd/bd/prime.go:45-63`), defaulting to `10s`. */
	static function parseTimeoutDuration(raw:String):Duration {
		final trimmed = goTrimSpace(raw);
		if (trimmed != "") {
			final direct = TimePkg.parseDuration(trimmed);
			if (direct.value2 == null && direct.value1.seconds() > 0)
				return direct.value1;
			final asSeconds = TimePkg.parseDuration(trimmed + "s");
			if (asSeconds.value2 == null && asSeconds.value1.seconds() > 0)
				return asSeconds.value1;
		}
		return TimePkg.parseDuration("10s").value1;
	}

	/** Reports whether `ctx` ended with `context.DeadlineExceeded`. */
	static function isDeadlineExceeded(ctx:beadshx.nativeextern.context.Context):Bool {
		final err = ctx.errNative();
		return err != null && Errors.matches(err, ContextPkg.deadlineExceeded);
	}
}
