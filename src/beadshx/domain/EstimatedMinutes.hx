package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;
import haxe.Int64;

/**
	The estimate of an issue, in minutes. An issue without an estimate has
	none (`Null<EstimatedMinutes>`), as upstream's `*int` is nil.

	Why: upstream's estimate is a Go `int` of 64 bits that must not be
	negative, and the store's INT column can hold any 32-bit value that another
	writer stored. What: the minutes, as `haxe.Int64`. How: `ofNumber` checks
	a new estimate as types.ValidateIssueEstimatedMinutes does; `ofStored`
	takes the value that the store returned.
**/
abstract EstimatedMinutes(Int64) {
	private inline function new(value:Int64) {
		this = value;
	}

	/** Upstream ValidateIssueEstimatedMinutes (internal/types/types.go:355-362): zero or more. */
	public static function ofNumber(minutes:Int64):IssueParse<EstimatedMinutes> {
		return minutes < Int64.ofInt(0) ? Invalid(EstimateNegative) : Valid(new EstimatedMinutes(minutes));
	}

	/** An estimate that the store returned, kept as it is. */
	public static inline function ofStored(minutes:Int64):EstimatedMinutes {
		return new EstimatedMinutes(minutes);
	}

	/** Whether the estimate is zero or more, as the issue check requires. */
	public inline function isValid():Bool {
		return this >= Int64.ofInt(0);
	}

	public inline function minutes():Int64 {
		return this;
	}
}
