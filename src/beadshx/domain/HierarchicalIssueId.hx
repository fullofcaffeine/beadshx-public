package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.store.CustomConfig.isGoSpace;
import haxe.Int64;

/**
	A dotted issue ID, such as the child `bd-a3f8e9.1` or the grandchild
	`bd-a3f8e9.1.2`.

	Why: upstream reads a dotted ID with two different parsers, and they
	disagree about a truncated child such as `bd-abc.`: one counts it as a
	child of `bd-abc`, the other does not. A plain string hid that difference.
	What: the exact bytes of an ID that has at least one dot. `root`, `parent`
	and `depth` are upstream types.ParseHierarchicalID, which the dependency
	rules and the hierarchy walks use. `childNumber` is upstream
	issueops.ParseHierarchicalID, which the child counters use: it is null for
	a truncated or non-numeric last part, which those counters skip.
	How: `parse` takes any IssueId, because upstream accepts every dotted form
	as an ID; `child` makes the ID of a new child.
**/
abstract HierarchicalIssueId(String) {
	/** Upstream MaxHierarchyDepth (internal/types/id_generator.go:103-105). */
	public static inline final MAX_DEPTH = 3;

	private inline function new(value:String) {
		this = value;
	}

	/** The ID as a dotted ID, or null when it has no dot: upstream's depth 0, a root (internal/types/id_generator.go:60-74). */
	public static function parse(id:IssueId):Null<HierarchicalIssueId> {
		final raw = id.toString();
		return raw.indexOf(".") < 0 ? null : new HierarchicalIssueId(raw);
	}

	/** Upstream GenerateChildID (internal/types/id_generator.go:43-50): `<parent>.<number>`. */
	public static function child(parent:IssueId, number:Int):HierarchicalIssueId {
		return new HierarchicalIssueId(parent.toString() + "." + Std.string(number));
	}

	/** The ID before its first dot (internal/types/id_generator.go:76-84). */
	public function root():IssueId {
		return IssueId.ofStored(this.substr(0, this.indexOf(".")));
	}

	/** The ID before its last dot: the direct parent (internal/types/id_generator.go:86-87). */
	public function parent():IssueId {
		return IssueId.ofStored(this.substr(0, this.lastIndexOf(".")));
	}

	/** The number of dots in the whole ID, the prefix included (internal/types/id_generator.go:61-69). */
	public function depth():Int {
		return dotCount(this);
	}

	/**
		Upstream issueops.ParseHierarchicalID (internal/storage/issueops/create.go:583-596):
		the part after the last dot as fmt.Sscanf("%d") reads it into a Go
		`int`, or null when Sscanf fails. Sscanf skips leading spaces (a line
		feed fails), takes one optional sign and at least one decimal digit,
		and ignores the rest, so `1x` is 1 and `0x1f` is 0. A number outside the
		64-bit range fails, as strconv.ParseInt does.
	**/
	public function childNumber():Null<Int64> {
		return scanDecimal(this.substr(this.lastIndexOf(".") + 1));
	}

	public inline function toIssueId():IssueId {
		return IssueId.ofStored(this);
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream CheckHierarchyDepth (internal/types/id_generator.go:107-127): a
	new child of `parent` is refused when the parent already has `maxDepth`
	dots or more. A `maxDepth` below 1 is the default of 3.
**/
function checkHierarchyDepth(parent:IssueId, maxDepth:Int):Null<IdentifierFailure> {
	final limit = maxDepth < 1 ? HierarchicalIssueId.MAX_DEPTH : maxDepth;
	return dotCount(parent.toString()) >= limit ? HierarchyTooDeep(parent.toString(), limit) : null;
}

private function dotCount(value:String):Int {
	var count = 0;
	for (index in 0...value.length)
		if (value.charAt(index) == ".")
			count++;
	return count;
}

/**
	fmt.Sscanf(text, "%d", &n) for a Go `int` of 64 bits; null where Sscanf
	returns an error. IssuePriority reads a priority with it too.
**/
function scanDecimal(text:String):Null<Int64> {
	var index = 0;
	while (index < text.length) {
		final code = text.charCodeAt(index);
		// fmt's SkipSpace: "\r\n" is a line feed, and a line feed does not match the format.
		if (code == "\r".code && text.charAt(index + 1) == "\n" || code == "\n".code)
			return null;
		if (!isGoSpace(code))
			break;
		index++;
	}
	var negative = false;
	if (index < text.length && (text.charAt(index) == "+" || text.charAt(index) == "-")) {
		negative = text.charAt(index) == "-";
		index++;
	}
	final start = index;
	while (index < text.length && text.charCodeAt(index) >= "0".code && text.charCodeAt(index) <= "9".code)
		index++;
	if (index == start)
		return null;
	var digits = text.substring(start, index);
	while (digits.length > 1 && digits.charAt(0) == "0")
		digits = digits.substr(1);
	// The digits of Go's smallest and largest int64.
	final limit = negative ? "9223372036854775808" : "9223372036854775807";
	if (digits.length > limit.length || digits.length == limit.length && digits > limit)
		return null;
	// Accumulate on the side of the sign, so that the smallest int64 does not overflow.
	var value = Int64.ofInt(0);
	for (position in 0...digits.length) {
		final digit = Int64.ofInt(digits.charCodeAt(position) - "0".code);
		value = negative ? value * 10 - digit : value * 10 + digit;
	}
	return value;
}
