package beadshx.nativeextern.time;

/** Opaque native location returned by `time.Time.Location`. */
@:go.import("time")
@:go.package("time")
@:go.name("Location")
@:go.struct
extern class Location {
	/** The location's name: `UTC`, `Local`, an IANA zone or a fixed zone's name. */
	@:go.name("String") public function name():String;
}
