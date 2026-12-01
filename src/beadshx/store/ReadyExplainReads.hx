package beadshx.store;

import beadshx.relation.RelatedIssue;

/**
	The four reads of upstream `ready --explain` after GetBlockedIssues
	(cmd/bd/ready.go:471-503), each a store call whose failure upstream only
	logs: what each read found, or nothing after it failed. A read whose
	only failure is a release step keeps what it read, as upstream keeps it.
	Plain values, so that the explanation policy needs no native type.
**/
typedef ReadyExplainReads = {
	/** GetDependencyCounts of the ready IDs: the `blocks` edges from each (`dependencies`) and to it (`dependents`). */
	final counts:Map<String, {final dependencies:Int; final dependents:Int;}>;

	/** GetDependencyRecordsForIssues of the ready IDs: each issue's dependency rows, as target and type. */
	final dependencies:Map<String, Array<{final dependsOnId:String; final type:String;}>>;

	/** DetectCycles: the member IDs of each cycle. */
	final cycles:Array<Array<String>>;

	/** GetIssuesByIDs of the blockers of the blocked issues. */
	final blockers:Array<RelatedIssue>;

	/**
		The error of each of the four reads, in that order, as upstream's store
		call returns it, or null for a read that did not fail. Upstream logs
		each error under BD_DEBUG.
	**/
	final failures:Array<Null<String>>;
}
