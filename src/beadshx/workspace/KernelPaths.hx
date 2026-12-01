package beadshx.workspace;

/** What the kernel answers for the stored path of a path whose symbolic links are resolved. */
enum KernelPathAnswer {
	/** The path that the kernel names, with each name as the file system stores it. */
	KernelPathFound(path:String);

	/** A name of the path does not exist, or is not a directory. Upstream then keeps the path and lists no directory. */
	KernelPathMissing;

	/** The kernel gave no path, or the platform has no such query. The directory listings decide. */
	KernelPathUnanswered;
}

/** Asks the kernel for the stored path of one existing directory or regular file. */
interface KernelPathPort {
	function storedPath(path:String):KernelPathAnswer;
}

/**
	Owns platform selection for kernel path queries.

	The common generated file names no platform package: `SYS_FCNTL` and
	`F_GETPATH` exist only in darwin's `golang.org/x/sys/unix`. The darwin
	module installs its implementation (see DarwinKernelPaths). Other
	platforms answer KernelPathUnanswered, and upstream asks nothing there.
**/
final class KernelPathAccess {
	static var implementation:KernelPathPort = new UnansweredKernelPaths();

	public static function install(value:KernelPathPort):Bool {
		implementation = value;
		return true;
	}

	public static function storedPath(path:String):KernelPathAnswer {
		return implementation.storedPath(path);
	}
}

/** Platforms without an installed implementation, which leave the answer to the directory listings. */
private final class UnansweredKernelPaths implements KernelPathPort {
	public function new() {}

	public function storedPath(path:String):KernelPathAnswer {
		return KernelPathUnanswered;
	}
}
