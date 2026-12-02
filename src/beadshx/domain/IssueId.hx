package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;

/**
	One rule of a workspace's routes.jsonl: an issue ID prefix with its hyphen
	and the directory of the workspace that owns it. PrefixRoutes.PrefixRoute
	has this shape, so its rules pass as they are.
**/
typedef IssuePrefixRule = {
	final prefix:String;
	final path:String;
}

/** Where upstream's prefix routing sends a lookup of an ID that missed in this database. */
enum IssueIdRoute {
	/** No rule names the ID's prefix, or the ID has no prefix: upstream goes on to auto-routing. */
	NoPrefixRoute;

	/** The rule's path is `.`: the ID belongs to this database, so upstream reports the miss. */
	CurrentDatabaseRoute;

	/** The ID belongs to the workspace at `path`, relative to the parent of the workspace that holds routes.jsonl. */
	ForeignRoute(path:String);
}

/**
	A full issue ID, such as `bd-a3f8e9` or its child `bd-a3f8e9.1`.

	Why: a plain string could hold a partial ID, a prefix or any other text, and
	nothing said which. What: the exact bytes of one full ID; `toString` gives
	them back unchanged. How: `parse` checks an ID that a user gives in full,
	as upstream's ValidateIDFormat does; `ofStored` takes an ID that the store
	returned, which upstream never checks again. A partial ID that a user types
	to find an issue is a PartialIssueId; HierarchicalIssueId reads a dotted ID.
**/
abstract IssueId(String) {
	private inline function new(value:String) {
		this = value;
	}

	/**
		Upstream ValidateIDFormat (internal/validation/bead.go:59-76): the ID must
		contain a hyphen. That is its only rule, so `bd-` and the truncated child
		`bd-abc.` are valid IDs upstream and here.

		Upstream skips the check for an empty explicit ID, which means "generate
		one" (cmd/bd/create.go:502), so an empty value never becomes an ID. A
		caller that keeps that meaning checks for the empty value first; here it
		is refused with the same words as any other ID without a hyphen.
	**/
	public static function parse(raw:String):IdentifierParse<IssueId> {
		return raw.indexOf("-") >= 0 ? Parsed(new IssueId(raw)) : Rejected(IssueIdWithoutHyphen(raw));
	}

	/** An ID that the store returned. The store is the authority for its own IDs, so any bytes are kept. */
	public static inline function ofStored(raw:String):IssueId {
		return new IssueId(raw);
	}

	/**
		Upstream extractBeadPrefix (cmd/bd/routed.go:249-260): the ID up to and
		with its first hyphen, such as `hr-` for `hr-8wn.1`, which is how
		routes.jsonl names a prefix. Empty when the ID starts with a hyphen.
	**/
	public function routePrefix():String {
		final hyphen = this.indexOf("-");
		return hyphen <= 0 ? "" : this.substr(0, hyphen + 1);
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream resolveViaPrefixRoutingWithAccess's choice of a rule
	(cmd/bd/routed.go:162-201): the first rule whose prefix is the ID's route
	prefix. A rule for `.` names this database.

	This is the typed form of a cross-workspace lookup. PrefixRoutes reads the
	rules from routes.jsonl and checks the routed workspace on disk.
**/
function issueIdRoute(id:IssueId, rules:Array<IssuePrefixRule>):IssueIdRoute {
	final prefix = id.routePrefix();
	if (prefix == "")
		return NoPrefixRoute;
	for (rule in rules)
		if (rule.prefix == prefix)
			return rule.path == "." ? CurrentDatabaseRoute : ForeignRoute(rule.path);
	return NoPrefixRoute;
}
