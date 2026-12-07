package beadshx.nativeextern.time;

/** Opaque native duration preserved across `time` calls. */
@:go.import("time")
@:go.package("time")
@:go.name("Duration")
@:go.valueType
extern class Duration {
	@:go.name("String")
	public function toString():String;

	/** The duration as a floating-point number of seconds, negative for a negative duration. */
	@:go.name("Seconds")
	public function seconds():Float;

	/** `Duration.Round`: rounds the duration to the nearest multiple of `unit`. */
	@:go.valueArgs("0")
	@:go.valueReturn
	@:go.name("Round")
	public function round(unit:Duration):Duration;
}
