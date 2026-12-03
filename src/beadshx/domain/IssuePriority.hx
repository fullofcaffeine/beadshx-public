package beadshx.domain;

import beadshx.domain.HierarchicalIssueId.scanDecimal;
import beadshx.domain.IssueFailure.IssueParse;
import beadshx.store.CustomConfig.goTrimSpace;
import haxe.Int64;

/**
	The priority of an issue: 0 (critical) to 4 (backlog).

	Why: a plain number said nothing about its range, and upstream reads a
	priority that a user types in its own way. What: the priority number.
	How: `parse` reads a user's text as validation.ValidatePriority does;
	`ofNumber` checks a number as types.ValidateIssuePriority does, for example
	from an imported record; `ofStored` takes the INT that the store returned,
	which can be outside the range when another writer stored it.
**/
abstract IssuePriority(Int) {
	private inline function new(value:Int) {
		this = value;
	}

	/**
		Upstream ValidatePriority over ParsePriority (internal/validation/bead.go:11-54):
		the text trimmed with Go's strings.TrimSpace, one leading `P` or `p`
		dropped, then fmt.Sscanf with `%d`. Sscanf skips spaces (a line feed
		fails), reads an optional sign and digits, and ignores the rest, so `1x`
		and `P 2` are valid. The number must be 0 to 4.
	**/
	public static function parse(text:String):IssueParse<IssuePriority> {
		var content = goTrimSpace(text);
		if (StringTools.startsWith(content, "P") || StringTools.startsWith(content, "p"))
			content = content.substr(1);
		final scanned = scanDecimal(content);
		if (scanned == null)
			return Invalid(PriorityMalformed(text));
		final number:Int64 = scanned;
		if (number < Int64.ofInt(0) || number > Int64.ofInt(4))
			return Invalid(PriorityMalformed(text));
		return Valid(new IssuePriority(Int64.toInt(number)));
	}

	/** Upstream ValidateIssuePriority (internal/types/types.go:347-353): Go's `int` from 0 to 4. */
	public static function ofNumber(value:Int64):IssueParse<IssuePriority> {
		if (value < Int64.ofInt(0) || value > Int64.ofInt(4))
			return Invalid(PriorityOutOfRange(value));
		return Valid(new IssuePriority(Int64.toInt(value)));
	}

	/** The priority INT that the store returned, kept as it is. */
	public static inline function ofStored(value:Int):IssuePriority {
		return new IssuePriority(value);
	}

	/** Whether the priority is 0 to 4, as the issue check requires. */
	public inline function isInRange():Bool {
		return this >= 0 && this <= 4;
	}

	public inline function toInt():Int {
		return this;
	}
}
