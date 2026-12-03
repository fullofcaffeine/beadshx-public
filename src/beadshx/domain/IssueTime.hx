package beadshx.domain;

/**
	One timestamp of an issue: created_at, updated_at, started_at, closed_at,
	due_at, defer_until, compacted_at, or a lease's expiry or heartbeat.

	Why: upstream keeps these as Go time.Time values, and a plain string hid
	whether a value was a timestamp at all. What: the timestamp as Go's JSON
	encoding prints it, RFC 3339 with up to nine fraction digits, such as
	`2026-01-02T03:04:05.5Z` (the native store formats it; see
	SqlIssueRow.timeValue). An optional timestamp that is NULL is no value
	(`Null<IssueTime>`), as upstream's `*time.Time` is nil.
	How: `ofStored` keeps the text. Upstream's only rule on a timestamp is the
	closed_at rule of the issue check (Issue.checkIssue); reading a timestamp
	from JSON or flag text belongs to the codecs (BHX-M07-05).
**/
abstract IssueTime(String) {
	/** Go's zero time.Time, as its JSON encoding prints it: what a missing created_at or updated_at reads as. */
	static inline final ZERO = "0001-01-01T00:00:00Z";

	private inline function new(value:String) {
		this = value;
	}

	/** A timestamp as the native store formats it, with its exact text. */
	public static inline function ofStored(text:String):IssueTime {
		return new IssueTime(text);
	}

	/** Go's zero time. */
	public static inline function zero():IssueTime {
		return new IssueTime(ZERO);
	}

	/** Whether this is Go's zero time, which upstream's create replaces with the current time (internal/storage/issueops/create.go:534-545). */
	public inline function isZero():Bool {
		return this == ZERO;
	}

	public inline function toString():String {
		return this;
	}
}
