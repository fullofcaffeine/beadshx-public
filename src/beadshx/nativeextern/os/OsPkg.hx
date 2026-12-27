package beadshx.nativeextern.os;

import beadshx.nativeextern.fs.FileMode;
import beadshx.nativeextern.time.Time;

/** Exact standard-library streams, environment reads, file creation, the temporary directory, user directories, file information and contents, host name and process lookup, with their platform rules and errors. */
@:go.import("os")
@:go.package("os")
@:goNative
extern class OsPkg {
	/** `os.Stdin`: the process's standard input. */
	@:go.name("Stdin") public static var stdin(default, never):File;

	/** `os.Stdout`: the process's standard output. */
	@:go.name("Stdout") public static var stdout(default, never):File;

	/**
		`os.Stderr`: the process's standard error, which Go code reads each time
		it prints there. Null makes those prints fail without output, as Go's
		writes to a nil `*os.File` do.
	**/
	@:go.name("Stderr") public static var stderr:Null<File>;

	/** `os.Getenv`: the variable's value, or an empty string when it is not set. */
	@:go.name("Getenv") public static function getenv(key:String):String;

	/** `os.Setenv`: sets the value of the environment variable named by `key`. */
	@:go.name("Setenv") public static function setenv(key:String, value:String):Null<go.NativeError>;

	/** `os.Environ`: returns a copy of strings representing the environment, in the form `"key=value"`. */
	@:go.name("Environ") public static function environ():go.NativeStringSlice;

	/** `os.Executable`: returns the path name for the executable that started the current process. */
	@:go.tupleReturn
	@:go.name("Executable") public static function executable():PathResult;

	/** `os.Create`: creates or truncates `name` with mode 0666 before the umask, for reading and writing. */
	@:go.tupleReturn
	@:go.name("Create") public static function create(name:String):CreateResult;

	/** `os.CreateTemp`: creates a new temporary file in `dir` matching `pattern`, opened for reading and writing. */
	@:go.tupleReturn
	@:go.name("CreateTemp") public static function createTemp(dir:String, pattern:String):CreateResult;

	/** `os.Open`: opens `name` for reading. */
	@:go.tupleReturn
	@:go.name("Open") public static function open(name:String):CreateResult;

	/** `os.TempDir`: TMPDIR on Unix, or `/tmp` when it is empty. */
	@:go.name("TempDir") public static function tempDir():String;

	/** `os.Getwd`: returns a rooted path name corresponding to the current directory. */
	@:go.tupleReturn
	@:go.name("Getwd") public static function getwd():PathResult;

	/** `os.Getpid`: returns the process id of the caller. */
	@:go.name("Getpid") public static function getpid():Int;

	@:go.tupleReturn
	@:go.name("UserHomeDir") public static function userHomeDir():PathResult;

	@:go.tupleReturn
	@:go.name("UserConfigDir") public static function userConfigDir():PathResult;

	@:go.tupleReturn
	@:go.name("Stat") public static function stat(path:String):StatResult;

	/** Like `stat`, but describes a symbolic link itself instead of its target. */
	@:go.tupleReturn
	@:go.name("Lstat") public static function lstat(path:String):StatResult;

	/** `os.SameFile`: reports whether `fi1` and `fi2` describe the same underlying file (same device/inode on Unix). */
	@:go.name("SameFile") public static function sameFile(fi1:FileInfo, fi2:FileInfo):Bool;

	/** `os.ReadFile`: the whole file, or the open or read error. */
	@:go.tupleReturn
	@:go.name("ReadFile") public static function readFile(path:String):ReadFileResult;

	/** `os.ReadDir`: reads the named directory, returning all its directory entries sorted by filename. */
	@:go.tupleReturn
	@:go.name("ReadDir") public static function readDir(name:String):ReadDirResult;

	/** `os.Readlink`: returns the destination of the named symbolic link. */
	@:go.tupleReturn
	@:go.name("Readlink") public static function readlink(name:String):PathResult;

	/** `os.Symlink`: creates `newname` as a symbolic link to `oldname`. */
	@:go.name("Symlink") public static function symlink(oldname:String, newname:String):Null<go.NativeError>;

	/** `os.MkdirAll`: creates `path` and any missing parents with `perm`. */
	@:go.valueArgs("1")
	@:go.name("MkdirAll") public static function mkdirAll(path:String, perm:FileMode):Null<go.NativeError>;

	/** `os.WriteFile`: writes `data` to `name` with `perm`, creating or truncating it. */
	@:go.valueArgs("2")
	@:go.name("WriteFile") public static function writeFile(name:String, data:go.NativeSlice<go.NativeByte>, perm:FileMode):Null<go.NativeError>;

	/** `os.Chmod`: changes the mode of the named file to `mode`. */
	@:go.valueArgs("1")
	@:go.name("Chmod") public static function chmod(name:String, mode:FileMode):Null<go.NativeError>;

	/** `os.Chtimes`: changes access and modification times of the named file. */
	@:go.valueArgs("1,2")
	@:go.name("Chtimes") public static function chtimes(name:String, atime:Time, mtime:Time):Null<go.NativeError>;

	/** `os.Rename`: atomically renames `oldPath` to `newPath`. */
	@:go.name("Rename") public static function rename(oldPath:String, newPath:String):Null<go.NativeError>;

	/** `os.Remove`: removes the named file or empty directory. */
	@:go.name("Remove") public static function remove(name:String):Null<go.NativeError>;

	/** `os.RemoveAll`: removes `path` and any children it contains. */
	@:go.name("RemoveAll") public static function removeAll(path:String):Null<go.NativeError>;

	@:go.tupleReturn
	@:go.name("Hostname") public static function hostname():PathResult;

	/** `os.ErrProcessDone`: what signalling a process that has ended returns. */
	@:go.name("ErrProcessDone") public static var errProcessDone(default, never):go.NativeError;

	/** `os.Interrupt`: the standard process interrupt signal (`SIGINT`). */
	@:go.name("Interrupt") public static var interrupt(default, never):Signal;

	@:go.name("IsNotExist") public static function isNotExist(error:go.NativeError):Bool;

	/** `os.IsPermission`: reports whether `error` indicates that permission is denied. */
	@:go.name("IsPermission") public static function isPermission(error:go.NativeError):Bool;

	/** On Unix this always succeeds without touching the process; `Process.signal` then probes it. */
	@:go.tupleReturn
	@:go.name("FindProcess") public static function findProcess(pid:Int):FindProcessResult;
}
