package beadshx.nativeextern.when;

import beadshx.nativeextern.time.Time;

/** The `when.Result` field that a caller reads: the time that the expression names. */
@:go.import("github.com/olebedev/when")
@:go.package("when")
@:go.name("Result")
@:go.struct
@:goNative
extern class Result {
	@:go.name("Time")
	@:go.valueField
	public var time:Time;
}
