package beadshx.nativeextern.time;

/** Precise package functions used to capture one `now` and build day bounds. */
@:go.import("time")
@:go.package("time")
extern class TimePkg {
	@:go.valueArgs("1")
	@:go.valueReturn
	@:go.name("Date")
	public static function date(year:Int, month:Month, day:Int, hour:Int, minute:Int, second:Int, nanosecond:Int, location:Location):Time;

	@:go.valueReturn
	@:go.name("Now")
	public static function now():Time;

	@:go.tupleReturn
	@:go.tupleValueResults("0")
	@:go.name("Parse")
	public static function parse(layout:String, value:String):ParseTimeResult;

	/** Go's `time.ParseInLocation`: a text without a zone or offset is read in `location`. */
	@:go.tupleReturn
	@:go.tupleValueResults("0")
	@:go.name("ParseInLocation")
	public static function parseInLocation(layout:String, value:String, location:Location):ParseTimeResult;

	@:go.tupleReturn
	@:go.tupleValueResults("0")
	@:go.name("ParseDuration")
	public static function parseDuration(value:String):ParseDurationResult;

	/** The duration from now until `value`, negative once it passed. */
	@:go.valueArgs("0")
	@:go.valueReturn
	@:go.name("Until")
	public static function until(value:Time):Duration;

	/** `time.Since`: the time elapsed since `value`. */
	@:go.valueArgs("0")
	@:go.valueReturn
	@:go.name("Since")
	public static function since(value:Time):Duration;

	/** `time.Duration(nanoseconds)`: constructs a Go duration from a signed nanosecond count. */
	@:go.valueReturn
	@:go.name("Duration")
	public static function duration(nanoseconds:Int):Duration;

	/** `time.NewTicker`: starts a periodic Go ticker firing every `interval`. */
	@:go.valueArgs("0")
	@:go.name("NewTicker")
	public static function newTicker(interval:Duration):Ticker;

	/** `time.Sleep`: pauses the current goroutine for at least `duration`. */
	@:go.valueArgs("0")
	@:go.name("Sleep")
	public static function sleep(duration:Duration):Void;
}
