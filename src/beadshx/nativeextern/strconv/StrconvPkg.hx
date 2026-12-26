package beadshx.nativeextern.strconv;

/** Exact standard-library integer formatting and parsing; no Float or Haxe arithmetic intermediary. */
@:go.import("strconv") @:go.package("strconv") @:goNative
extern class StrconvPkg {
	@:go.name("Itoa") public static function itoa(value:Int):String;
	@:go.name("FormatInt") public static function formatInt(value:go.NativeInt64, base:Int):String;

	/** pflag parses int and int64 flags with `ParseInt(value, 0, 64)`; its error text is the flag message tail. */
	@:go.tupleReturn
	@:go.name("ParseInt") public static function parseInt(value:String, base:Int, bitSize:Int):ParseIntResult;

	/** pflag parses float64 flags with `ParseFloat(value, 64)`; its error text is the flag message tail. */
	@:go.tupleReturn
	@:go.name("ParseFloat") public static function parseFloat(value:String, bitSize:Int):ParseFloatResult;

	/** Go's `Atoi`, which reads a decimal int with an optional sign. */
	@:go.tupleReturn
	@:go.name("Atoi") public static function atoi(value:String):AtoiResult;

	/** Go's `%q` for a string. */
	@:go.name("Quote") public static function quote(value:String):String;

	/** Whether `%#q` prints a string between backquotes: one line without a backquote or another control character than tab. */
	@:go.name("CanBackquote") public static function canBackquote(value:String):Bool;
}
