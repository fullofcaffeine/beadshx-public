package beadshx.nativeextern.os;

/** One `os.DirEntry` (`io/fs.DirEntry`) entry returned by `os.ReadDir`. */
@:go.import("os")
@:go.package("os")
@:go.name("DirEntry")
@:goNative
extern interface DirEntry {
	/** `DirEntry.Name`: returns the base name of the file or subdirectory described by the entry. */
	@:go.name("Name") public function name():String;

	/** `DirEntry.IsDir`: reports whether the entry describes a directory. */
	@:go.name("IsDir") public function isDir():Bool;
}
