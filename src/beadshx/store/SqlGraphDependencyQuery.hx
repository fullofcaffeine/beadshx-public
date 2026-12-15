package beadshx.store;

/**
	How a graph read orders each issue's outgoing dependency rows.

	Why: upstream `bd graph` and `bd graph --all` load each issue's dependency
	rows through `GetDependencyRecords`. Embedded and proxied stores delegate
	that call to `issueops.GetDependencyRecordsForIssuesInTx` (`ORDER BY
	issue_id, depends_on_id, type, id`), whereas direct-server
	`DoltStore.GetDependencyRecords` and `getWispDependencyRecords` query
	`WHERE issue_id = ?` with no `ORDER BY`, returning rows in Dolt's natural
	primary-key order.

	What: selects between upstream's ordered batch query (`OrderedByTarget`) and
	direct-server `DoltStore.GetDependencyRecords`'s unordered single-issue query
	(`NaturalTableOrder`).
**/
enum GraphDependencyOrder {
	/** Upstream `issueops.GetDependencyRecordsForIssuesInTx` (embedded and proxied). */
	OrderedByTarget;

	/** Upstream `DoltStore.GetDependencyRecords` / `getWispDependencyRecords` (direct server). */
	NaturalTableOrder;
}

/**
	Builds the SQL queries that read outgoing dependency rows for graph and
	batched dependency reads.

	Pure helper with no Go SQL extern imports so `--interp` unit tests can pin
	the exact query text for embedded/proxied vs direct-server paths.
**/
final class SqlGraphDependencyQuery {
	public static inline final DEP_TARGET = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";

	/**
		Query for `issueops.GetDependencyRecordsForIssuesInTx`
		(`getDependencyRecordsIntoFromTable`), reading `count` issue IDs from
		`table` in `ORDER BY issue_id, depends_on_id, type, id` order.
	**/
	public static function orderedBatch(table:String, count:Int):String {
		final placeholders = [for (_ in 0...count) "?"].join(",");
		return
			'SELECT issue_id, $DEP_TARGET AS depends_on_id, type, created_at, created_by, metadata, thread_id FROM $table WHERE issue_id IN ($placeholders) ORDER BY issue_id, depends_on_id, type, id';
	}

	/**
		Query for direct-server `DoltStore.GetDependencyRecords` and
		`getWispDependencyRecords`: `WHERE issue_id = ?` with no `ORDER BY`,
		preserving Dolt's natural row order.
	**/
	public static function naturalSingle(table:String):String {
		return 'SELECT issue_id, $DEP_TARGET AS depends_on_id, type, created_at, created_by, metadata, thread_id FROM $table WHERE issue_id = ?';
	}
}
