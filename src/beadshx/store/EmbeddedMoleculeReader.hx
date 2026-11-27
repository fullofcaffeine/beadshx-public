package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.SqlGraphReader.GraphDependency;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueSearch.SearchedIssue;
import beadshx.store.SqlIssueSearch.SearchedIssues;

/**
	Upstream loadTemplateSubgraph (cmd/bd/template.go:83-244), as `ready --mol`
	reads a molecule from the workspace's embedded database.

	Why: each of upstream's reads is a store call of its own. A failed one
	stops the load with its own words, or is skipped. One list read of the
	whole molecule would stop at another read, with other words.
	What: GetIssue of the root ("failed to get template: "). Then
	loadDescendants from the root. For each parent, GetDependentsWithMetadata
	("failed to get dependents of <id>: "), whose parent-child dependents join
	the subgraph depth first. Then findHierarchicalChildren: a SearchIssues of
	the IDs that start with the parent and a dot, whose failure only ends that
	parent's hierarchical step. For each such child that is not in the
	subgraph yet, GetDependencyRecords leaves out a child that has a parent
	elsewhere, and a failure of that read is ignored. Last, GetDependencyRecords
	of each issue of the subgraph ("failed to get dependencies for <id>: ")
	keeps the rows whose target is in the subgraph.
	How: one embedded session for each store call, as each upstream store call
	opens its own connection.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedMoleculeReader {
	static final WORDING = EmbeddedReadWording.forNoun("molecule", false);

	final beadsDir:String;
	final databaseName:String;
	final issues = new Array<IssueListItem>();
	final members = new Map<String, Bool>();
	final visited = new Map<String, Bool>();

	function new(beadsDir:String, databaseName:String) {
		this.beadsDir = beadsDir;
		this.databaseName = databaseName;
	}

	public static function load(beadsDir:String, databaseName:String, rootId:String):MoleculeSubgraphLoad {
		return new EmbeddedMoleculeReader(beadsDir, databaseName).loadFrom(rootId);
	}

	function loadFrom(rootId:String):MoleculeSubgraphLoad {
		final root = switch call((context, transaction) -> SqlIssueReader.readIssueInTx(context, transaction, rootId)) {
			case Failure(message): return MoleculeSubgraphFailed('failed to get template: $message');
			case Success(issue): issue;
		};
		add(SqlIssueListReader.relatedItem(root, false, [], 0, 0, 0, ""));
		visited.set(root.id, true);
		final failure = loadDescendants(root.id);
		if (failure != null)
			return MoleculeSubgraphFailed(failure);
		final dependencies = new Array<IssueListDependency>();
		for (issue in issues)
			switch call((context, transaction) -> SqlGraphReader.readDependencyRows(context, transaction, issue.id)) {
				case Failure(message):
					return MoleculeSubgraphFailed('failed to get dependencies for ${issue.id}: $message');
				case Success(rows):
					for (row in rows)
						if (members.exists(row.dependsOnId))
							dependencies.push(dependency(row));
			}
		return MoleculeSubgraphLoaded(issues, dependencies);
	}

	/** Upstream loadDescendants of one parent: the error that stops the load, or null. */
	function loadDescendants(parentId:String):Null<String> {
		final added = new Map<String, Bool>();
		final dependents = switch call((context, transaction) -> SqlIssueDetailsReader.readSqlDependencyRows(context, transaction, parentId, Incoming)) {
			case Failure(message): return 'failed to get dependents of $parentId: $message';
			case Success(value): value;
		};
		for (dependent in dependents) {
			if (dependent.dependencyType != "parent-child" || members.exists(dependent.id) || visited.exists(dependent.id))
				continue;
			add(SqlIssueListReader.relatedItem(dependent, false, [], 0, 0, 0, ""));
			added.set(dependent.id, true);
			visited.set(dependent.id, true);
			final failure = loadDescendants(dependent.id);
			if (failure != null)
				return failure;
		}
		// Upstream ignores a failed search of the hierarchical children: "continue with what we have".
		final candidates = switch call((context, transaction) -> hierarchicalCandidates(context, transaction, parentId)) {
			case Failure(_): return null;
			case Success(value): value;
		};
		for (candidate in candidates) {
			final id = candidate.fields.id;
			// Upstream ParseHierarchicalID: the part before the last dot is the direct parent.
			final dot = id.lastIndexOf(".");
			if (dot < 0 || id.substr(0, dot) != parentId || added.exists(id) || members.exists(id) || visited.exists(id))
				continue;
			switch call((context, transaction) -> SqlGraphReader.readDependencyRows(context, transaction, id)) {
				case Success(rows) if (reparented(rows, parentId)):
					continue;
				case Success(_) | Failure(_):
			}
			add(SqlIssueListReader.countedItem(candidate.fields, candidate.labels, false, [], 0, 0, 0, ""));
			added.set(id, true);
			visited.set(id, true);
			final failure = loadDescendants(id);
			if (failure != null)
				return failure;
		}
		return null;
	}

	/** Upstream findHierarchicalChildren's SearchIssues with IDPrefix `<parent>.` (cmd/bd/template.go:228-231). */
	static function hierarchicalCandidates(context:Context, transaction:Tx, parentId:String):StoreResult<Array<SearchedIssue>> {
		final filter = new IssueSearchFilter();
		filter.idPrefix = parentId + ".";
		return switch SqlIssueSearch.searchIssues(context, transaction, filter) {
			case IssuesFound(found): Success(found);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			// The filter sets no row cap, so this branch only completes the switch.
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		};
	}

	/** Whether an explicit parent-child row names another parent (GH#2476). */
	static function reparented(rows:Array<GraphDependency>, parentId:String):Bool {
		for (row in rows)
			if (row.type == "parent-child" && row.dependsOnId != parentId)
				return true;
		return false;
	}

	function add(item:IssueListItem):Void {
		issues.push(item);
		members.set(item.id, true);
	}

	function call<T>(body:(Context, Tx) -> StoreResult<T>):StoreResult<T> {
		return WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName, body));
	}

	static function dependency(row:GraphDependency):IssueListDependency {
		return {
			id: "",
			issueId: row.issueId,
			dependsOnId: row.dependsOnId,
			dependencyType: row.type,
			createdAt: row.createdAt,
			createdBy: row.createdBy,
			metadata: row.metadata,
			threadId: row.threadId
		};
	}
}
