package beadshx.store;

/**
	Which of upstream search's store calls after `SearchIssues` a command makes
	(cmd/bd/search.go:256-300). Each is a store call of its own, so each can
	fail on its own.
**/
enum SearchFollowUps {
	/** `label list-all`: none. The labels that `SearchIssues` reads count (cmd/bd/label.go:309-319). */
	NoFollowUps;

	/** The text view of `bd search`: GetLabelsForIssues, whose failure leaves the issues without labels. */
	SearchLabels;

	/** `bd search --json`: GetLabelsForIssues, GetDependencyCounts and GetCommentCounts, in this order. */
	SearchLabelsAndCounts;
}

/** A follow-up store call of `bd search` that failed, with upstream's error. */
enum SearchFollowUpFailure {
	SearchLabelsUnread(message:String);
	SearchDependencyCountsUnread(message:String);
	SearchCommentCountsUnread(message:String);
}

/** The issues of `bd search` or `label list-all` in display order, or why the search stopped. */
enum IssueSearchResult {
	/** The issues, with the labels and counts that the follow-up calls read, and the calls that failed, in call order. */
	SearchPage(page:IssueListPage, failures:Array<SearchFollowUpFailure>);

	SearchError(message:String);
	SearchRowLimit(found:Int, source:String, cap:Int);
}
