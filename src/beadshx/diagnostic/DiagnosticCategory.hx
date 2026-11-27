package beadshx.diagnostic;

/**
	The family of an expected failure (BHX-M07-06).

	Why: an upstream exit status alone does not say what failed, since Beads
	uses exit 1 for most failures. A category groups the codes that share one
	cause, and each category maps to one external class of
	compatibility/error-contracts/plan.json.
	What: the twelve failure families of BHX-M07-06, plus two that this build
	needs while the port is incomplete: `Unavailable` for its own refusals of
	work that upstream would do, and `Unclassified` for a failure whose source
	still returns a bare message.
**/
enum DiagnosticCategory {
	/** The invocation is invalid before the operation can run: flags, arguments, commands. */
	Usage;

	/** A value that the operation reads does not pass its rules, such as a query expression. */
	Validation;

	/** The workspace, database, issue or other object that the request names does not exist. */
	NotFound;

	/** A partial name matches more than one object. */
	Ambiguity;

	/** Concurrent ownership or divergent state prevents the result. */
	Conflict;

	/** A guard saw a revision other than the one that the caller expected. */
	StaleRevision;

	/** The store does not open, read or close. */
	Storage;

	/** A server or remote cannot be reached. */
	Network;

	/** An operator or a supervising process canceled the operation. */
	Cancellation;

	/** A policy does not permit the operation, such as read-only mode or the row cap. */
	Permission;

	/** The database or workspace format is not the one that this binary supports. */
	Schema;

	/** The implementation failed outside every expected condition. */
	Internal;

	/** This build refuses a request that upstream serves; engdocs/beadshx/compatibility/limits.md lists them. */
	Unavailable;

	/** A failure whose source still returns a bare message, so its class is not known yet. */
	Unclassified;
}

/** The stable id of `category`: the first part of each of its code ids and its plan.json record id. */
function categoryId(category:DiagnosticCategory):String {
	return switch category {
		case Usage: "usage";
		case Validation: "validation";
		case NotFound: "not-found";
		case Ambiguity: "ambiguity";
		case Conflict: "conflict";
		case StaleRevision: "stale-revision";
		case Storage: "storage";
		case Network: "network";
		case Cancellation: "cancellation";
		case Permission: "permission";
		case Schema: "schema";
		case Internal: "internal";
		case Unavailable: "unavailable";
		case Unclassified: "unclassified";
	};
}

/**
	The external class of compatibility/error-contracts/plan.json
	(`semanticClasses`) that a failure of `category` belongs to. Null for an
	unclassified failure, whose class is not known yet.
**/
function categoryClass(category:DiagnosticCategory):Null<String> {
	return switch category {
		case Usage: "usage";
		case Validation | NotFound | Ambiguity | Permission | Unavailable: "semantic";
		case Conflict | StaleRevision: "conflict";
		case Storage | Network | Schema: "storage";
		case Cancellation: "cancellation";
		case Internal: "internalDefect";
		case Unclassified: null;
	};
}
