package beadshx.nativeextern.bufio;

import beadshx.nativeextern.os.File;

/**
	Standard-library `bufio.NewScanner` constructor over an `*os.File` (an opened
	JSONL file or `os.Stdin`).
**/
@:go.import("bufio")
@:go.package("bufio")
@:goNative
extern class BufioPkg {
	/** `bufio.NewScanner`: returns a new scanner reading line-by-line from `reader`. */
	@:go.name("NewScanner") public static function newScanner(reader:File):Scanner;
}
