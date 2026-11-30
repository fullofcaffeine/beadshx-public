package beadshx.profile;

import beadshx.nativeextern.bytes.Buffer;
import beadshx.nativeextern.os.File;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.runtime.MemStats;
import beadshx.nativeextern.runtime.RuntimePkg;
import beadshx.nativeextern.runtime.pprof.PprofPkg;
import beadshx.nativeextern.runtime.trace.TracePkg;
import beadshx.nativeextern.template.TemplatePkg;
import beadshx.nativeextern.time.TimePkg;
import go.NativeAny;

/**
	Upstream's --cpu-profile and heap profiling over Go's process-wide
	profilers (cmd/bd/main.go:1184-1195, before the store opens, and
	:1901-1934, after a command that succeeded).

	Why: the CPU profile, the runtime trace and the heap profile belong to the
	Go runtime, so the port calls them in the order and with the files that
	upstream uses.
	What: startCpu creates `bd-profile-<command>-<time>.prof` and
	`bd-trace-<command>-<time>.out` in the working directory and starts the
	CPU profile and the trace in them. finish stops both, then writes the heap
	profile to --mem-profile or BEADS_MEM_PROFILE, after a garbage collection
	unless BEADS_MEM_PROFILE_NOGC is set, and the one-line memory summary to
	BEADS_MEM_STATS.
	How: every step is best effort, as upstream's: a file that cannot be
	created is skipped, and no error is printed or changes the exit code.
**/
@:goNative
final class GoProfiler implements ProfilePort {
	/** Upstream's line, `HeapAlloc=%d HeapSys=%d HeapInuse=%d HeapObjects=%d\n`, as a template over the Go struct. */
	static inline final memStatsTemplate = "HeapAlloc={{.HeapAlloc}} HeapSys={{.HeapSys}} HeapInuse={{.HeapInuse}} HeapObjects={{.HeapObjects}}\n";

	var cpuFile:Null<File> = null;
	var traceFile:Null<File> = null;

	public function new() {}

	public function startCpu(command:String):Void {
		final timestamp = TimePkg.now().format("20060102-150405");
		final cpu = OsPkg.create('bd-profile-$command-$timestamp.prof').value1;
		if (cpu != null) {
			cpuFile = cpu;
			PprofPkg.startCpuProfile(cpu);
		}
		final traced = OsPkg.create('bd-trace-$command-$timestamp.out').value1;
		if (traced != null) {
			traceFile = traced;
			TracePkg.start(traced);
		}
	}

	public function finish(memProfilePath:String):Void {
		final cpu = cpuFile;
		if (cpu != null) {
			PprofPkg.stopCpuProfile();
			cpu.close();
			cpuFile = null;
		}
		final traced = traceFile;
		if (traced != null) {
			TracePkg.stop();
			traced.close();
			traceFile = null;
		}

		var heapDestination = memProfilePath;
		if (heapDestination == "")
			heapDestination = OsPkg.getenv("BEADS_MEM_PROFILE");
		if (heapDestination != "") {
			if (OsPkg.getenv("BEADS_MEM_PROFILE_NOGC") == "")
				RuntimePkg.gc();
			final created = OsPkg.create(heapDestination);
			final heap = created.value1;
			if (created.value2 == null && heap != null) {
				PprofPkg.writeHeapProfile(heap);
				heap.close();
			}
		}

		final statsDestination = OsPkg.getenv("BEADS_MEM_STATS");
		if (statsDestination != "") {
			final stats = new MemStats();
			RuntimePkg.readMemStats(stats);
			final created = OsPkg.create(statsDestination);
			final file = created.value1;
			if (created.value2 == null && file != null) {
				file.writeString(memStatsLine(stats));
				file.close();
			}
		}
	}

	/** The summary of `stats`; text/template prints each uint64 count in decimal, as `%d` does. */
	static function memStatsLine(stats:MemStats):String {
		final parsed = TemplatePkg.create("stats").parse(memStatsTemplate);
		final line = new Buffer();
		if (parsed.value2 == null)
			parsed.value1.execute(line, NativeAny.ofValue(stats));
		return line.stringValue();
	}
}
