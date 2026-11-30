package beadshx.store;

/**
	Which of upstream's two ready reads a `bd ready` view or a `bd list --ready` page makes.

	`bd ready --json` and `bd list --ready` ask GetReadyWorkWithCounts; the
	human ready view (cmd/bd/ready.go:181 and :220) and each screen of
	`bd list --watch --ready` (cmd/bd/list_show_filter_modes.go:126-134) ask
	the bare GetReadyWork, which reads wisps with another query. The human
	ready view then reads each issue's parent epic. Only an embedded workspace
	tells them apart; the native facade reads the counted query for all.
**/
enum ReadyQuery {
	/** GetReadyWorkWithCounts: each row with its counts, its parent and its dependencies. */
	ReadyWorkWithCounts;

	/** GetReadyWork: the issue records alone, then the parent epic titles (buildParentEpicMap). */
	ReadyWork;

	/**
		GetReadyWork alone, without the human view's later reads, as `ready
		--explain` and `--gated` read it, and as the watch of `list --ready`
		reads each screen.
	**/
	ReadyWorkOnly;
}
