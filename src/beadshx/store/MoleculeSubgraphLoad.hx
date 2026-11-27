package beadshx.store;

/** The result of upstream loadTemplateSubgraph (cmd/bd/template.go:83-124), as `ready --mol` reads it. */
enum MoleculeSubgraphLoad {
	/** The root and its descendants in upstream's order, and the dependency rows whose two ends are among them. */
	MoleculeSubgraphLoaded(issues:Array<IssueListItem>, dependencies:Array<IssueListDependency>);

	/**
		The error that upstream prints after `loading molecule: `, or
		MOLECULE_ROUTE_UNAVAILABLE on a route without this read.
	**/
	MoleculeSubgraphFailed(message:String);
}
