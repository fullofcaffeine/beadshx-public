package beadshx.config;

#if (go || go_output)
import beadshx.nativeextern.os.OsPkg;
#else
import sys.FileSystem;
#end

/**
	Go's `os.IsNotExist` for the read of a file.

	Why: upstream's configfile.LoadForDiscovery falls back to a legacy
	config.json, or to no config, only when reading metadata.json fails with
	a not-exist error. For any other failure, such as `not a directory` for
	`/dev/null/metadata.json` or a loop of symbolic links, it reports the read
	error. What: whether os.Stat fails for `path` with a not-exist error.
	How: os.Stat resolves the path as the open of os.ReadFile does. The
	interpreter, which runs the contract tests, has no Go errors and asks
	FileSystem.exists instead.
**/
@:goNative
final class MissingFile {
	public static function isMissing(path:String):Bool {
		#if (go || go_output)
		final error = OsPkg.stat(path).value2;
		return error != null && OsPkg.isNotExist(error);
		#else
		return !FileSystem.exists(path);
		#end
	}
}
