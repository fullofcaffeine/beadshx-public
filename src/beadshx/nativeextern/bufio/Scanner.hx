package beadshx.nativeextern.bufio;

/**
	A standard-library `*bufio.Scanner` for streaming newline-delimited input
	(such as `bd import` reading JSONL from a file or stdin).
**/
@:go.import("bufio")
@:go.package("bufio")
@:go.name("Scanner")
@:goNative
extern class Scanner {
	/** `(*bufio.Scanner).Buffer`: sets the initial buffer and maximum token size in bytes. */
	@:go.name("Buffer") public function buffer(buf:go.NativeSlice<go.NativeByte>, max:Int):Void;

	/** `(*bufio.Scanner).Scan`: advances the scanner to the next line, returning false at EOF or error. */
	@:go.name("Scan") public function scan():Bool;

	/** `(*bufio.Scanner).Text`: returns the most recently scanned line as a string. */
	@:go.name("Text") public function text():String;

	/** `(*bufio.Scanner).Err`: returns the first non-EOF error encountered by the scanner, or null. */
	@:go.name("Err") public function err():Null<go.NativeError>;
}
