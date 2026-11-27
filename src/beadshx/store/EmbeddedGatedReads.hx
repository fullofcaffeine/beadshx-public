package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueSearch.SearchedIssues;

/**
	The store calls of `ready --gated` after its ready read, each in an
	embedded session of its own, with upstream's queries (see
	GatedMoleculeReads).
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedGatedReads implements GatedMoleculeReads {
	static final WORDING = EmbeddedReadWording.forNoun("gated", false);

	/** Upstream issueops.DepTargetExpr. */
	static inline final DEPENDENCY_TARGET = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";

	final beadsDir:String;
	final databaseName:String;

	public function new(beadsDir:String, databaseName:String) {
		this.beadsDir = beadsDir;
		this.databaseName = databaseName;
	}

	public function closedGates():StoreResult<Array<IssueListItem>> {
		final filter = new IssueSearchFilter();
		filter.issueType = "gate";
		filter.status = "closed";
		return search(filter);
	}

	public function hookedIssues():StoreResult<Array<IssueListItem>> {
		final filter = new IssueSearchFilter();
		filter.status = "hooked";
		return search(filter);
	}

	public function dependents(id:String):StoreResult<Array<IssueListItem>> {
		return call((context, transaction) -> readDependents(context, transaction, id));
	}

	public function dependencyRecords(ids:Array<String>):StoreResult<Map<String, Array<{dependsOnId:String, type:String}>>> {
		return switch call((context, transaction) -> SqlExportReader.dependencyRecords(context, transaction, ids)) {
			case Failure(message): Failure(message);
			case Success(records):
				final result = new Map<String, Array<{dependsOnId:String, type:String}>>();
				for (id => rows in records)
					result.set(id, [for (row in rows) {dependsOnId: row.dependsOnId, type: row.type}]);
				Success(result);
		};
	}

	public function issuesByIds(ids:Array<String>):StoreResult<Array<IssueListItem>> {
		return switch call((context, transaction) -> SqlIssueBatchReader.readIssuesByIds(context, transaction, ids)) {
			case Failure(message): Failure(message);
			case Success(issues): Success([
					for (issue in issues)
						SqlIssueListReader.relatedItem(issue, false, [], 0, 0, 0, "")
				]);
		};
	}

	public function issue(id:String):StoreResult<IssueListItem> {
		return switch call((context, transaction) -> SqlIssueReader.readIssueInTx(context, transaction, id)) {
			case Failure(message): Failure(message);
			case Success(found): Success(SqlIssueListReader.relatedItem(found, false, [], 0, 0, 0, ""));
		};
	}

	/** Upstream SearchIssues with the filter: the issues, each with its labels. */
	function search(filter:IssueSearchFilter):StoreResult<Array<IssueListItem>> {
		return call((context, transaction) -> switch SqlIssueSearch.searchIssues(context, transaction, filter) {
			case IssuesFound(issues): Success([
					for (issue in issues)
						SqlIssueListReader.countedItem(issue.fields, issue.labels, false, [], 0, 0, 0, "")
				]);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			// The filter sets no row cap, so this branch only completes the switch.
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		});
	}

	/**
		Upstream GetDependentsInTx (internal/storage/issueops/dependencies.go:1258-1285):
		the sources of the edges to `id` in both dependency tables, then those
		issues (GetIssuesByIDsInTx).
	**/
	static function readDependents(context:Context, transaction:Tx, id:String):StoreResult<Array<IssueListItem>> {
		final ids = new Array<String>();
		for (table in ["dependencies", "wisp_dependencies"]) {
			final queried = transaction.queryContext(context, 'SELECT issue_id FROM $table WHERE $DEPENDENCY_TARGET = ?', id);
			if (queried.value2 != null)
				return Failure('get dependents from $table: ${queried.value2.toString()}');
			final rows = queried.value1;
			while (rows.next()) {
				final source = go.NativePointer.of("");
				final scanError = rows.scan(source);
				if (scanError != null) {
					rows.close();
					return Failure('get dependents: scan: ${scanError.toString()}');
				}
				ids.push(source.get());
			}
			rows.close();
			final rowError = rows.err();
			if (rowError != null)
				return Failure('get dependents: rows from $table: ${rowError.toString()}');
		}
		if (ids.length == 0)
			return Success([]);
		return switch SqlIssueBatchReader.readIssuesByIds(context, transaction, ids) {
			case Failure(message): Failure(message);
			case Success(issues): Success([
					for (issue in issues)
						SqlIssueListReader.relatedItem(issue, false, [], 0, 0, 0, "")
				]);
		};
	}

	function call<T>(body:(Context, Tx) -> StoreResult<T>):StoreResult<T> {
		return WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName, body));
	}
}
