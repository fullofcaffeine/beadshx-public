package beadshx.domain;

/**
	What a dependency points to: an issue or a wisp of the store, or an
	external reference to another project. Upstream keeps the three in
	`depends_on_issue_id`, `depends_on_wisp_id` and `depends_on_external`, and
	reports the one that is set as `depends_on_id`.
**/
enum RelationTarget {
	/** An issue or a wisp, by its full ID. */
	IssueTarget(id:IssueId);

	/** A capability of another project. */
	ExternalTarget(reference:ExternalReference);
}

/** A stored `depends_on_id`: external when it starts with `external:` (upstream IsExternalRef, cmd/bd/dep.go:1382-1385), else an issue ID. */
function relationTargetOfStored(raw:String):RelationTarget {
	return StringTools.startsWith(raw, ExternalReference.SCHEME) ? ExternalTarget(ExternalReference.ofStored(raw)) : IssueTarget(IssueId.ofStored(raw));
}

/** The target's exact bytes, as `depends_on_id` holds them. */
function relationTargetText(target:RelationTarget):String {
	return switch target {
		case IssueTarget(id): id.toString();
		case ExternalTarget(reference): reference.toString();
	};
}
