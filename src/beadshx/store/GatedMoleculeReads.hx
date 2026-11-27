package beadshx.store;

/**
	The store calls of upstream findGateReadyMolecules after its ready read
	(cmd/bd/mol_ready_gated.go:128-243) and of findParentMolecules
	(cmd/bd/mol_current.go:390-490), one store call each, for
	`GatedReady.discoverFromReads`. Each failure keeps upstream's words; the
	caller decides, as upstream does, which failures stop the command and
	which it skips.
**/
interface GatedMoleculeReads {
	/** SearchIssues of the closed gates. */
	function closedGates():StoreResult<Array<IssueListItem>>;

	/** SearchIssues of the hooked issues. */
	function hookedIssues():StoreResult<Array<IssueListItem>>;

	/** GetDependents of one gate: the issues that depend on it. */
	function dependents(id:String):StoreResult<Array<IssueListItem>>;

	/** GetDependencyRecordsForIssues: each issue's dependency rows, as target and type. */
	function dependencyRecords(ids:Array<String>):StoreResult<Map<String, Array<{dependsOnId:String, type:String}>>>;

	/** GetIssuesByIDs. */
	function issuesByIds(ids:Array<String>):StoreResult<Array<IssueListItem>>;

	/** GetIssue. */
	function issue(id:String):StoreResult<IssueListItem>;
}
