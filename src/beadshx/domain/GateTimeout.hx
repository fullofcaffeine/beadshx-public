package beadshx.domain;

import haxe.Int64;

/**
	The most a gate waits before it escalates (upstream Issue.Timeout, a Go
	time.Duration, internal/types/types.go:160-165; stored as timeout_ns).

	Why: a duration is a count of nanoseconds that does not fit Haxe's Int.
	What: the nanoseconds, as `haxe.Int64`; zero means no timeout. Upstream
	has no rule on the value, so any Int64 is valid, a negative one included.
	How: `ofNanoseconds` keeps the value. The renderers print it with Go's
	Duration.String (see SqlIssueRow.durationText).
**/
abstract GateTimeout(Int64) {
	private inline function new(value:Int64) {
		this = value;
	}

	public static inline function ofNanoseconds(nanoseconds:Int64):GateTimeout {
		return new GateTimeout(nanoseconds);
	}

	/** Whether the gate has no timeout. */
	public inline function isZero():Bool {
		return this == Int64.ofInt(0);
	}

	public inline function nanoseconds():Int64 {
		return this;
	}
}
