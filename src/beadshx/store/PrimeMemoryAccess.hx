package beadshx.store;

/**
	Outcome of lazily reading persistent memories (`kv.memory.*`) for `bd prime`
	(`cmd/bd/prime.go:467-492`).
**/
enum PrimeMemoryReadOutcome {
	/** Successfully loaded all `kv.memory.*` entries (may be an empty map). */
	PrimeMemoriesLoaded(memories:Map<String, String>);

	/** Store open or query exceeded `BEADS_PRIME_TIMEOUT`; `roundedDuration` is Go `timeout.Round(time.Millisecond).String()`. */
	PrimeMemoriesTimedOut(roundedDuration:String);

	/** Store is unavailable, uninitialized, or failed with a non-timeout error; `prime` silently omits memories. */
	PrimeMemoriesUnavailable;
}

/**
	Platform-selected read-only port for `bd prime` persistent memory lookup.

	Why: keeps `EmbeddedStorePort` and `EmbeddedWritePort` completely untouched
	while allowing CGO builds to install `EmbeddedPrimeMemoryDriver` and `nocgo`
	builds (`prof:portable-nocgo`) to degrade gracefully with `PrimeMemoriesUnavailable`.
**/
interface PrimeMemoryPort {
	/**
		Lazily opens the embedded store under `beadsDir` with a deadline parsed
		from `rawTimeoutEnv` (`BEADS_PRIME_TIMEOUT`, defaulting to `10s`) and reads
		all `kv.memory.*` entries from the `config` table.
	**/
	function readMemories(beadsDir:String, databaseName:String, rawTimeoutEnv:String):PrimeMemoryReadOutcome;
}

/**
	Owns platform selection for Haxe-authored `bd prime` lazy embedded memory reads.

	The common file references no CGO Dolt driver. In CGO builds,
	`EmbeddedPrimeMemoryDriver` installs itself at init time; in `nocgo` builds,
	`UnavailablePrimeMemoryPort` returns `PrimeMemoriesUnavailable`.
**/
final class PrimeMemoryAccess {
	static var implementation:PrimeMemoryPort = new UnavailablePrimeMemoryPort();

	/** Installs the build-constrained embedded prime memory driver. */
	public static function install(value:PrimeMemoryPort):Bool {
		implementation = value;
		return true;
	}

	/**
		Reads `kv.memory.*` entries from the embedded Dolt store for `beadsDir`
		bounded by `rawTimeoutEnv` (`BEADS_PRIME_TIMEOUT`).
	**/
	public static function readMemories(beadsDir:String, databaseName:String, rawTimeoutEnv:String):PrimeMemoryReadOutcome {
		return implementation.readMemories(beadsDir, databaseName, rawTimeoutEnv);
	}
}

private final class UnavailablePrimeMemoryPort implements PrimeMemoryPort {
	public function new() {}

	public function readMemories(beadsDir:String, databaseName:String, rawTimeoutEnv:String):PrimeMemoryReadOutcome {
		return PrimeMemoriesUnavailable;
	}
}
