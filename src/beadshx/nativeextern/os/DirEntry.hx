package beadshx.nativeextern.os;

import beadshx.nativeextern.fs.FileMode;

/**
	Typed extern for Go's `os.DirEntry` (`io/fs.DirEntry`) returned by `os.ReadDir`.

	Why: recursive directory sizing (`MeasureDirectorySize`) and hook directory scans
	need non-symlink-following directory traversal without untyped Go reflection.
**/
@:go.import("os")
@:go.package("os")
@:go.name("DirEntry")
@:goNative
extern interface DirEntry {
	/** Returns the base name of the file or subdirectory described by the entry. */
	@:go.name("Name") public function name():String;

	/** Reports whether the entry describes a directory without following symlinks. */
	@:go.name("IsDir") public function isDir():Bool;

	/** Returns the file mode type bits for the entry. */
	@:go.valueReturn
	@:go.name("Type") public function type():FileMode;

	/** Returns the `FileInfo` for the entry (via `lstat`), or a native error. */
	@:go.tupleReturn
	@:go.name("Info") public function info():StatResult;
}
