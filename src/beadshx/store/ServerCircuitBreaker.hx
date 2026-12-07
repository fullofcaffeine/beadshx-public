package beadshx.store;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.log.LogPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.ServerOpenRules.CIRCUIT_CLOSED;
import beadshx.store.ServerOpenRules.CIRCUIT_FAILURE_THRESHOLD;
import beadshx.store.ServerOpenRules.CIRCUIT_HALF_OPEN;
import beadshx.store.ServerOpenRules.CIRCUIT_OPEN;
import beadshx.store.ServerOpenRules.CircuitStateRecord;
import beadshx.store.ServerOpenRules.circuitBreakerFilename;
import beadshx.store.ServerOpenRules.decodeCircuitState;
import beadshx.store.ServerOpenRules.encodeCircuitState;

/** Resolved circuit-breaker directory and legacy port-0 file path. */
typedef CircuitBreakerPaths = {
	final directory:String;
	final legacyFile:String;
}

/**
	Haxe port of upstream's file-based Dolt server circuit breaker
	(`internal/storage/dolt/circuit.go`).

	Why: multiple processes share fail-fast state under `$TMPDIR/beads-circuit`
	(or `BEADS_TEST_CIRCUIT_DIR`) per `host:port:database` so repeated attempts
	against a dead Dolt server trip open after 5 failures within 60 seconds and
	recover via an active TCP probe after a 5-second cooldown, while stale open
	files auto-expire after 5 minutes.
**/
@:goNative
final class ServerCircuitBreaker {
	static inline final FAILURE_WINDOW_SECONDS = 60.0;
	static inline final COOLDOWN_SECONDS = 5.0;
	static inline final STALE_TTL_SECONDS = 300.0;
	static inline final LEGACY_CLOSED_SWEEP_SECONDS = 86400.0;
	static inline final LEGACY_PORT0_FILE = "/tmp/beads-dolt-circuit-0.json";
	static inline final TEST_CIRCUIT_DIR_ENV = "BEADS_TEST_CIRCUIT_DIR";
	static inline final RFC3339_NANO = "2006-01-02T15:04:05.999999999Z07:00";

	public final host:String;
	public final port:Int;
	public final database:String;
	public final filePath:String;

	/** Optional probe override for deterministic unit tests; null uses `ServerProbe.probeSqlServer`. */
	final probeFn:Null<() -> Bool>;

	/**
		Upstream `maybeNewCircuitBreaker`: returns null for non-positive ports
		so port 0 never shares breaker state across fresh workspaces.
	**/
	public static function maybeNew(host:String, port:Int, database:String, ?probeFn:() -> Bool):Null<ServerCircuitBreaker> {
		if (port <= 0)
			return null;
		return new ServerCircuitBreaker(host, port, database, probeFn);
	}

	/**
		Upstream `circuitBreakerPaths`: honors an absolute `BEADS_TEST_CIRCUIT_DIR`
		override, otherwise uses `<os.TempDir()>/beads-circuit` and the legacy
		`/tmp/beads-dolt-circuit-0.json` path.
	**/
	public static function resolvePaths():CircuitBreakerPaths {
		final envDir = OsPkg.getenv(TEST_CIRCUIT_DIR_ENV);
		if (envDir != "") {
			final cleaned = FilepathPkg.clean(envDir);
			if (FilepathPkg.isAbs(cleaned))
				return {
					directory: cleaned,
					legacyFile: FilepathPkg.join(cleaned, "beads-dolt-circuit-0.json")
				};
		}
		return {
			directory: FilepathPkg.join(OsPkg.tempDir(), "beads-circuit"),
			legacyFile: LEGACY_PORT0_FILE
		};
	}

	/**
		Upstream `CleanStaleCircuitBreakerFiles`: removes legacy port-0 files,
		corrupt JSON files, stale open/half-open files past the 5-minute TTL,
		and old closed files in the legacy `/tmp/beads-circuit` directory.
	**/
	public static function cleanStaleFiles():Void {
		final paths = resolvePaths();
		OsPkg.remove(paths.legacyFile);
		if (OsPkg.getenv(TEST_CIRCUIT_DIR_ENV) == "")
			OsPkg.remove(FilepathPkg.join("/tmp", "beads-dolt-circuit-0.json"));
		OsPkg.mkdirAll(paths.directory, FsPkg.fileMode(493)); // 0755
		cleanStaleFilesIn(paths.directory, false);
		if (OsPkg.getenv(TEST_CIRCUIT_DIR_ENV) == "") {
			final legacyDir = FilepathPkg.join("/tmp", "beads-circuit");
			if (legacyDir != paths.directory)
				cleanStaleFilesIn(legacyDir, true);
		}
	}

	/** Testable core of `cleanStaleFiles` scoped to one directory. */
	public static function cleanStaleFilesIn(directory:String, removeClosed:Bool):Void {
		final matched = FilepathPkg.glob(FilepathPkg.join(directory, "beads-dolt-circuit-*.json"));
		if (matched.value2 != null)
			return;
		final files = matched.value1;
		final second = TimePkg.parseDuration("1s").value1;
		for (index in 0...files.length) {
			final path = files[index];
			if (FilepathPkg.base(path) == "beads-dolt-circuit-0.json") {
				OsPkg.remove(path);
				LogPkg.print('[circuit-breaker] removed legacy port-0 breaker file: ${path}');
				continue;
			}
			final read = OsPkg.readFile(path);
			if (read.value2 != null)
				continue;
			final decoded = decodeCircuitState(BytesPkg.newBuffer(read.value1).stringValue());
			if (decoded == null) {
				OsPkg.remove(path);
				continue;
			}
			if (decoded.state == CIRCUIT_CLOSED) {
				if (removeClosed) {
					final stat = OsPkg.stat(path);
					if (stat.value2 == null
						&& stat.value1 != null
						&& TimePkg.since(stat.value1.modTime()).seconds() > LEGACY_CLOSED_SWEEP_SECONDS)
						OsPkg.remove(path);
				}
				continue;
			}
			if (decoded.state != CIRCUIT_OPEN && decoded.state != CIRCUIT_HALF_OPEN)
				continue;
			final ref = referenceTime(decoded);
			if (ref != null && TimePkg.since(ref).seconds() > STALE_TTL_SECONDS) {
				OsPkg.remove(path);
				final age = TimePkg.since(ref).round(second).toString();
				LogPkg.print('[circuit-breaker] removed stale breaker file: ${path} (age ${age})');
			}
		}
	}

	function new(host:String, port:Int, database:String, ?probeFn:() -> Bool) {
		this.host = host;
		this.port = port;
		this.database = database;
		this.probeFn = probeFn;
		final paths = resolvePaths();
		OsPkg.mkdirAll(paths.directory, FsPkg.fileMode(493)); // 0755
		this.filePath = FilepathPkg.join(paths.directory, circuitBreakerFilename(host, port, database));
	}

	/**
		Upstream `circuitBreaker.Allow`: bypasses in `BEADS_TEST_MODE=1`; when
		open past cooldown (or legacy half-open), performs an active TCP probe
		and transitions to closed on success or resets cooldown on failure.
	**/
	public function allow():Bool {
		if (OsPkg.getenv("BEADS_TEST_MODE") == "1")
			return true;
		final current = readState();
		if (current.state == CIRCUIT_OPEN) {
			final tripped = parseTimestamp(current.trippedAt);
			final elapsed = tripped == null ? COOLDOWN_SECONDS : TimePkg.since(tripped).seconds();
			if (elapsed >= COOLDOWN_SECONDS) {
				if (probe()) {
					writeState({
						state: CIRCUIT_CLOSED,
						failures: 0,
						firstFailure: "",
						lastFailure: current.lastFailure,
						trippedAt: current.trippedAt
					});
					LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: open → closed (active probe succeeded)');
					return true;
				}
				writeState({
					state: CIRCUIT_OPEN,
					failures: current.failures,
					firstFailure: current.firstFailure,
					lastFailure: current.lastFailure,
					trippedAt: TimePkg.now().format(RFC3339_NANO)
				});
				LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: open → open (active probe failed, cooldown reset)');
				return false;
			}
			return false;
		}
		if (current.state == CIRCUIT_HALF_OPEN) {
			if (probe()) {
				writeState({
					state: CIRCUIT_CLOSED,
					failures: 0,
					firstFailure: "",
					lastFailure: current.lastFailure,
					trippedAt: current.trippedAt
				});
				LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: half-open → closed (active probe succeeded)');
				return true;
			}
			writeState({
				state: CIRCUIT_OPEN,
				failures: current.failures,
				firstFailure: current.firstFailure,
				lastFailure: current.lastFailure,
				trippedAt: TimePkg.now().format(RFC3339_NANO)
			});
			LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: half-open → open (active probe failed)');
			return false;
		}
		return true;
	}

	/** Upstream `circuitBreaker.RecordSuccess`: resets breaker state to closed. */
	public function recordSuccess():Void {
		final current = readState();
		if (current.state == CIRCUIT_HALF_OPEN)
			LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: half-open → closed (probe succeeded)');
		writeState(closedRecord());
	}

	/** Upstream `circuitBreaker.RecordFailure`: increments failure count and trips open at 5 failures in 60s. */
	public function recordFailure():Void {
		final current = readState();
		final now = TimePkg.now();
		final nowText = now.format(RFC3339_NANO);
		if (current.state == CIRCUIT_HALF_OPEN) {
			writeState({
				state: CIRCUIT_OPEN,
				failures: current.failures,
				firstFailure: current.firstFailure,
				lastFailure: nowText,
				trippedAt: nowText
			});
			LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: half-open → open (probe failed)');
			return;
		}
		if (current.state == CIRCUIT_OPEN) {
			writeState({
				state: CIRCUIT_OPEN,
				failures: current.failures,
				firstFailure: current.firstFailure,
				lastFailure: nowText,
				trippedAt: current.trippedAt
			});
			return;
		}
		var failures = current.failures;
		var firstFailure = current.firstFailure;
		if (failures > 0) {
			final first = parseTimestamp(firstFailure);
			if (first != null && now.sub(first).seconds() > FAILURE_WINDOW_SECONDS) {
				failures = 0;
				firstFailure = "";
			}
		}
		failures++;
		if (failures == 1)
			firstFailure = nowText;
		if (failures >= CIRCUIT_FAILURE_THRESHOLD) {
			writeState({
				state: CIRCUIT_OPEN,
				failures: failures,
				firstFailure: firstFailure,
				lastFailure: nowText,
				trippedAt: nowText
			});
			final first = parseTimestamp(firstFailure);
			final ms = TimePkg.parseDuration("1ms").value1;
			final span = first == null ? "0s" : now.sub(first).round(ms).toString();
			LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: closed → open (tripped after ${failures} failures in ${span})');
			return;
		}
		writeState({
			state: CIRCUIT_CLOSED,
			failures: failures,
			firstFailure: firstFailure,
			lastFailure: nowText,
			trippedAt: ""
		});
	}

	/** Upstream `circuitBreaker.State`: returns `"closed"`, `"open"` or `"half-open"`. */
	public function state():String {
		return readState().state;
	}

	/** Upstream `circuitBreaker.Reset`: forces the breaker back to closed state. */
	public function reset():Void {
		writeState(closedRecord());
	}

	function probe():Bool {
		if (probeFn != null)
			return probeFn();
		final addr = NetPkg.joinHostPort(host, Std.string(port));
		final timeout = TimePkg.parseDuration("1s").value1;
		return ServerProbe.probeSqlServer("tcp", addr, timeout).match(ProbeReachable(_));
	}

	function readState():CircuitStateRecord {
		final read = OsPkg.readFile(filePath);
		if (read.value2 != null)
			return closedRecord();
		final decoded = decodeCircuitState(BytesPkg.newBuffer(read.value1).stringValue());
		if (decoded == null)
			return closedRecord();
		if (decoded.state == CIRCUIT_OPEN || decoded.state == CIRCUIT_HALF_OPEN) {
			final ref = referenceTime(decoded);
			if (ref != null && TimePkg.since(ref).seconds() > STALE_TTL_SECONDS) {
				final second = TimePkg.parseDuration("1s").value1;
				final age = TimePkg.since(ref).round(second).toString();
				LogPkg.print('[circuit-breaker] ${host}:${port}/${database}: stale ${decoded.state} state (age ${age} > TTL 5m0s), auto-resetting to closed');
				final resetState = closedRecord();
				writeState(resetState);
				return resetState;
			}
		}
		return decoded;
	}

	function writeState(record:CircuitStateRecord):Void {
		final payload = BytesPkg.newBufferString(encodeCircuitState(record)).bytes();
		final tmp = '${filePath}.tmp';
		if (OsPkg.writeFile(tmp, payload, FsPkg.fileMode(384)) != null) // 0600
			return;
		OsPkg.rename(tmp, filePath);
	}

	static function closedRecord():CircuitStateRecord {
		return {
			state: CIRCUIT_CLOSED,
			failures: 0,
			firstFailure: "",
			lastFailure: "",
			trippedAt: ""
		};
	}

	static function referenceTime(record:CircuitStateRecord):Null<Time> {
		final tripped = parseTimestamp(record.trippedAt);
		return tripped != null ? tripped : parseTimestamp(record.lastFailure);
	}

	static function parseTimestamp(value:String):Null<Time> {
		if (value == "")
			return null;
		final parsed = TimePkg.parse(RFC3339_NANO, value);
		return parsed.value2 != null || parsed.value1.isZero() ? null : parsed.value1;
	}
}
