package beadshx.nativeextern.time;

/** Precise subset of Go `time.Time` used by query normalization. */
@:go.import("time")
@:go.package("time")
@:go.name("Time")
@:go.struct
@:goNative
extern class Time {
	/** Allocate an addressable zero time for standard-library scan destinations. */
	public function new();

	@:go.valueArgs("0")
	@:go.valueReturn
	@:go.name("Add")
	public function add(duration:Duration):Time;

	/** The time `years`, `months` and `days` later, normalized as Go's `Time.AddDate` does. */
	@:go.valueReturn
	@:go.name("AddDate")
	public function addDate(years:Int, months:Int, days:Int):Time;

	/** `Time.Before`: whether this instant is before `other`. */
	@:go.valueArgs("0")
	@:go.name("Before") public function before(other:Time):Bool;

	@:go.name("Day") public function day():Int;
	@:go.name("Format") public function format(layout:String):String;

	/** Whether this is Go's zero time, January 1, year 1, 00:00:00 UTC. */
	@:go.name("IsZero") public function isZero():Bool;

	@:go.valueReturn
	@:go.name("Local") public function local():Time;
	@:go.name("Location") public function location():Location;
	@:go.valueReturn
	@:go.name("Month") public function month():Month;
	@:go.name("Nanosecond") public function nanosecond():Int;

	/** Go's default text for a time, which `fmt` prints: `2006-01-02 15:04:05.999999999 -0700 MST`. */
	@:go.name("String") public function stringValue():String;

	/** `Time.Sub`: the duration from `other` to this instant. */
	@:go.valueArgs("0")
	@:go.valueReturn
	@:go.name("Sub") public function sub(other:Time):Duration;

	/** `Time.Truncate`: rounds this instant down to a multiple of `duration`. */
	@:go.valueArgs("0")
	@:go.valueReturn
	@:go.name("Truncate") public function truncate(duration:Duration):Time;

	/** Seconds since the Unix epoch; Go returns int64, so the value stays a native int64. */
	@:go.name("Unix") public function unix():go.NativeInt64;

	@:go.valueReturn
	@:go.name("UTC") public function utc():Time;
	@:go.name("Year") public function year():Int;
}
