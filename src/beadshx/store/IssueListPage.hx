package beadshx.store;

/** One read-only page of issues returned by `list` and `search`. */
typedef IssueListPage = {
	final items:Array<IssueListItem>;
	final hasMore:Bool;
}
