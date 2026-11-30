import beadshx.nativeextern.runtime.MemStats;
import beadshx.nativeextern.runtime.RuntimePkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.profile.GoProfiler;
import haxe.io.Bytes;
import sys.FileSystem;
import sys.io.File;

/**
	Pins the profiling files of upstream's --cpu-profile, --mem-profile,
	BEADS_MEM_PROFILE, BEADS_MEM_PROFILE_NOGC and BEADS_MEM_STATS
	(cmd/bd/main.go:1184-1195 and 1901-1934) through generated Go.

	Each case works in its own directory below the working directory, which
	the contract runner makes disposable. Automatic garbage collection is off,
	so the count of completed collections shows whether finish ran one.
**/
@:goNative
class Main {
	static var checks = 0;

	static function main():Void {
		try {
			runChecks();
		} catch (error:haxe.Exception) {
			Sys.stderr().writeString('profile contracts: FAIL: ${error.message}\n');
			Sys.exit(1);
		}
	}

	static function runChecks():Void {
		final root = Sys.getCwd() + "/profile-contract";
		if (FileSystem.exists(root))
			throw '$root exists; the contract needs a fresh directory';
		FileSystem.createDirectory(root);
		final start = Sys.getCwd();
		for (name in ["BEADS_MEM_PROFILE", "BEADS_MEM_PROFILE_NOGC", "BEADS_MEM_STATS"])
			Sys.putEnv(name, null);
		DebugPkg.setGcPercent(-1);

		// The whole lifecycle, as `bd info --cpu-profile --mem-profile heap.prof` with BEADS_MEM_STATS runs it.
		final lifecycle = directory(root + "/lifecycle");
		Sys.setCwd(lifecycle);
		Sys.putEnv("BEADS_MEM_STATS", lifecycle + "/mem.stats");
		final profiler = new GoProfiler();
		final before = TimePkg.now().format("20060102-150405");
		profiler.startCpu("info");
		final after = TimePkg.now().format("20060102-150405");
		final started = FileSystem.readDirectory(lifecycle);
		started.sort(Reflect.compare);
		if (started.length != 2)
			throw 'startCpu wrote $started, want a CPU profile and a trace';
		final stamp = started[0].substring("bd-profile-info-".length, started[0].length - ".prof".length);
		if (!~/^[0-9]{8}-[0-9]{6}$/.match(stamp) || stamp < before || stamp > after)
			throw 'CPU profile name ${started[0]} has no local time between $before and $after';
		expectNames("startCpu", started, ['bd-profile-info-$stamp.prof', 'bd-trace-info-$stamp.out']);
		final collections = completedCollections();
		profiler.finish(lifecycle + "/heap.prof");
		if (completedCollections() <= collections)
			throw 'a heap profile without BEADS_MEM_PROFILE_NOGC ran no garbage collection';
		checks++;
		expectNames("finish", FileSystem.readDirectory(lifecycle), [
			'bd-profile-info-$stamp.prof',
			'bd-trace-info-$stamp.out',
			"heap.prof",
			"mem.stats"
		]);
		expectGzip("CPU profile", lifecycle + '/bd-profile-info-$stamp.prof');
		expectPrefix("runtime trace", lifecycle + '/bd-trace-info-$stamp.out', "go 1.");
		expectGzip("heap profile", lifecycle + "/heap.prof");
		final stats = File.getContent(lifecycle + "/mem.stats");
		if (!~/^HeapAlloc=[0-9]+ HeapSys=[0-9]+ HeapInuse=[0-9]+ HeapObjects=[0-9]+\n$/.match(stats))
			throw 'memory statistics are not upstream\'s one line: "$stats"';
		checks++;
		Sys.putEnv("BEADS_MEM_STATS", null);

		// Without --mem-profile, BEADS_MEM_PROFILE names the heap profile; nothing else is written.
		final environment = directory(root + "/environment");
		Sys.setCwd(environment);
		Sys.putEnv("BEADS_MEM_PROFILE", environment + "/environment.prof");
		new GoProfiler().finish("");
		expectNames("BEADS_MEM_PROFILE", FileSystem.readDirectory(environment), ["environment.prof"]);
		expectGzip("BEADS_MEM_PROFILE heap profile", environment + "/environment.prof");

		// --mem-profile wins over BEADS_MEM_PROFILE.
		final flag = directory(root + "/flag");
		Sys.setCwd(flag);
		Sys.putEnv("BEADS_MEM_PROFILE", flag + "/environment.prof");
		new GoProfiler().finish(flag + "/flag.prof");
		expectNames("--mem-profile over BEADS_MEM_PROFILE", FileSystem.readDirectory(flag), ["flag.prof"]);
		expectGzip("--mem-profile heap profile", flag + "/flag.prof");

		// BEADS_MEM_PROFILE_NOGC skips the collection before the heap profile.
		final nogc = directory(root + "/nogc");
		Sys.setCwd(nogc);
		Sys.putEnv("BEADS_MEM_PROFILE_NOGC", "1");
		final uncollected = completedCollections();
		new GoProfiler().finish(nogc + "/peak.prof");
		if (completedCollections() != uncollected)
			throw 'BEADS_MEM_PROFILE_NOGC=1 still ran a garbage collection';
		checks++;
		expectNames("BEADS_MEM_PROFILE_NOGC", FileSystem.readDirectory(nogc), ["peak.prof"]);
		expectGzip("BEADS_MEM_PROFILE_NOGC heap profile", nogc + "/peak.prof");
		Sys.putEnv("BEADS_MEM_PROFILE_NOGC", null);
		Sys.putEnv("BEADS_MEM_PROFILE", null);

		// With no profile asked for, finish writes nothing.
		final quiet = directory(root + "/quiet");
		Sys.setCwd(quiet);
		new GoProfiler().finish("");
		expectNames("no profile asked for", FileSystem.readDirectory(quiet), []);

		// A destination that cannot be created is skipped without an error, as upstream ignores it.
		final missing = directory(root + "/missing");
		Sys.setCwd(missing);
		Sys.putEnv("BEADS_MEM_STATS", missing + "/absent/mem.stats");
		new GoProfiler().finish(missing + "/absent/heap.prof");
		expectNames("destinations in a missing directory", FileSystem.readDirectory(missing), []);
		Sys.putEnv("BEADS_MEM_STATS", null);

		// A working directory where no file can be created gets no CPU profile or trace, and the command goes on.
		final locked = directory(root + "/locked");
		chmod("555", locked);
		if (canCreate(locked + "/probe")) {
			// A superuser ignores the mode, so this run cannot show the skip.
			chmod("755", locked);
			FileSystem.deleteFile(locked + "/probe");
			Sys.println("profile contracts: note: the user ignores file modes; the unwritable directory case did not run");
		} else {
			Sys.setCwd(locked);
			final unwritable = new GoProfiler();
			unwritable.startCpu("info");
			unwritable.finish("");
			Sys.setCwd(start);
			chmod("755", locked);
			expectNames("unwritable working directory", FileSystem.readDirectory(locked), []);
		}
		Sys.setCwd(start);
		Sys.println('profile contracts: PASS ($checks checks)');
	}

	static function chmod(mode:String, path:String):Void {
		if (Sys.command("chmod", [mode, path]) != 0)
			throw 'chmod $mode $path failed';
	}

	static function canCreate(path:String):Bool {
		try {
			File.saveContent(path, "");
			return true;
		} catch (_:haxe.Exception) {
			return false;
		}
	}

	static function directory(path:String):String {
		FileSystem.createDirectory(path);
		return path;
	}

	/** The garbage collections that the runtime has completed so far. */
	static function completedCollections():Int {
		final stats = new MemStats();
		RuntimePkg.readMemStats(stats);
		return go.NativeUint32.toInt(stats.numGc);
	}

	static function expectNames(name:String, actual:Array<String>, expected:Array<String>):Void {
		actual.sort(Reflect.compare);
		expected.sort(Reflect.compare);
		if (actual.join("\n") != expected.join("\n"))
			throw '$name: the directory holds $actual, want $expected';
		checks++;
	}

	/** pprof writes a gzip-compressed protocol buffer. */
	static function expectGzip(name:String, path:String):Void {
		final bytes = File.getBytes(path);
		if (bytes.length < 2 || bytes.get(0) != 0x1f || bytes.get(1) != 0x8b)
			throw '$name: $path is not a gzip stream';
		checks++;
	}

	static function expectPrefix(name:String, path:String, prefix:String):Void {
		final bytes:Bytes = File.getBytes(path);
		if (bytes.length < prefix.length || bytes.getString(0, prefix.length) != prefix)
			throw '$name: $path does not start with "$prefix"';
		checks++;
	}
}

/** Go's automatic garbage collection switch, which the contract turns off. */
@:go.import("runtime/debug")
@:go.package("debug")
@:goNative
extern class DebugPkg {
	/** `debug.SetGCPercent`: a negative percent turns automatic collection off; returns the previous percent. */
	@:go.name("SetGCPercent") static function setGcPercent(percent:Int):Int;
}
