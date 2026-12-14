package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.store.IssueSearchResult.SearchFollowUpFailure;
import beadshx.store.IssueSearchResult.SearchFollowUps;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlBlockingAnnotation.IssueBlocking;
import beadshx.store.SqlExportReader.DependencyCounts;
import beadshx.store.SqlIssueFilter.IssueListConfigLayers;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueListReader.readSqlIssueList;
import beadshx.store.SqlIssueSearch.SearchedIssues;
import beadshx.store.StoreResult;

/**
	Direct Dolt SQL server `list` and `search` reads, owned by authored Haxe
	without calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.9`).

	Reuses the exact route-neutral SQL readers (`SqlIssueListReader`,
	`SqlBlockingAnnotation`, `SqlIssueSearch`, `SqlExportReader`) as
	`EmbeddedIssueListReader` over `ServerSession`.
**/
@:goNative
final class ServerIssueListReader {
	/** Reads one list page (and optional blocking annotations) over a live server session. */
	public static function read(beadsDir:String, request:IssueListRequest, limit:Int, layers:IssueListConfigLayers):IssueListResult {
		return switch ServerSession.open(beadsDir, true) {
			case ServerSessionUnavailable(message, _): ListFailure(message);
			case ServerSessionOpened(session, _):
				final ctx = ContextPkg.background();
				final outcome = try {
					readListFromSession(session, ctx, request, limit, layers);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final closeError = ServerSession.joinReadErrors(null, closeFailures);
				if (closeError != null)
					return switch outcome {
						case ListFailure(_) | ListRowLimitExceeded(_, _, _): outcome;
						case ListSuccess(_): ListFailure(closeError);
					};
				outcome;
		};
	}

	public static function readListFromSession(session:ServerSession, ctx:Context, request:IssueListRequest, limit:Int,
			layers:IssueListConfigLayers):IssueListResult {
		final result = finishListRead(session.read(ctx, (context, transaction) -> readSqlIssueList(context, transaction, request, limit, layers)));
		if (!request.blockingAnnotations)
			return result;
		return switch result {
			case ListSuccess(page): ListSuccess(annotated(session, ctx, page));
			case ListFailure(_) | ListRowLimitExceeded(_, _, _): result;
		};
	}

	/**
		Runs `bd search` and `bd label list-all` on a direct server workspace
		with upstream's exact SearchIssues call and follow-up calls (labels,
		dependency counts, comment counts).
	**/
	public static function search(beadsDir:String, query:String, request:IssueListRequest, layers:IssueListConfigLayers,
			followUps:SearchFollowUps):IssueSearchResult {
		return switch ServerSession.open(beadsDir, true) {
			case ServerSessionUnavailable(message, _): SearchError(message);
			case ServerSessionOpened(session, _):
				final ctx = ContextPkg.background();
				final outcome = try {
					searchFromSession(session, ctx, query, request, layers, followUps);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final closeError = ServerSession.joinReadErrors(null, closeFailures);
				if (closeError != null)
					return switch outcome {
						case SearchError(_) | SearchRowLimit(_, _, _): outcome;
						case SearchPage(_, _): SearchError(closeError);
					};
				outcome;
		};
	}

	public static function searchFromSession(session:ServerSession, ctx:Context, query:String, request:IssueListRequest, layers:IssueListConfigLayers,
			followUps:SearchFollowUps):IssueSearchResult {
		var customStatusNames = new Array<String>();
		if (request.status != "" && request.status != "all")
			customStatusNames = [
				for (status in ServerListConfig.loadFromSession(session, ctx, layers).customStatuses)
					status.name
			];
		final filter = switch SqlIssueListReader.searchFilter(query, request, customStatusNames) {
			case Failure(message): return SearchError(message);
			case Success(value): value;
		};
		final issues = switch session.read(ctx, (context, transaction) -> SqlIssueSearch.searchIssues(context, transaction, filter)) {
			case ServerReadNotStarted(message, cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				return SearchError(joined == null ? message : joined);
			case ServerReadFinished(IssuesNotSearched(SearchRowCap(found, source, cap)), _):
				return SearchRowLimit(found, source, cap);
			case ServerReadFinished(IssuesNotSearched(SearchFailed(message, _)), cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				return SearchError(joined == null ? message : joined);
			case ServerReadFinished(IssuesFound(value), cleanup):
				final released = ServerSession.joinReadErrors(null, cleanup);
				if (released != null)
					return SearchError(released);
				value;
		};
		final ids = [for (issue in issues) issue.fields.id];
		final failures = new Array<SearchFollowUpFailure>();
		var labels = new Map<String, Array<String>>();
		var dependencyCounts = new Map<String, DependencyCounts>();
		var commentCounts = new Map<String, Int>();
		switch followUps {
			case NoFollowUps:
				for (issue in issues)
					labels.set(issue.fields.id, issue.labels);
			case SearchLabels | SearchLabelsAndCounts:
				switch followUp(session, ctx, (context, transaction) -> SqlExportReader.labelsForIssues(context, transaction, ids)) {
					case Failure(message): failures.push(SearchLabelsUnread(message));
					case Success(value): labels = value;
				}
		}
		if (followUps.match(SearchLabelsAndCounts)) {
			switch followUp(session, ctx, (context, transaction) -> SqlExportReader.readDependencyCounts(context, transaction, ids)) {
				case Failure(message):
					failures.push(SearchDependencyCountsUnread(message));
				case Success(value):
					dependencyCounts = value;
			}
			switch followUp(session, ctx, (context, transaction) -> SqlExportReader.commentCounts(context, transaction, ids)) {
				case Failure(message):
					failures.push(SearchCommentCountsUnread(message));
				case Success(value):
					commentCounts = value;
			}
		}
		final items = [
			for (issue in issues) {
				final id = issue.fields.id;
				final issueLabels = labels.get(id);
				final counts = dependencyCounts.get(id);
				final comments = commentCounts.get(id);
				SqlIssueListReader.countedItem(issue.fields, issueLabels == null ? [] : issueLabels, false, [], counts == null ? 0 : counts.dependencies,
					counts == null ? 0 : counts.dependents, comments == null ? 0 : comments, "");
			}
		];
		SqlIssueListReader.sortSearchItems(items, request);
		return SearchPage({items: items, hasMore: false, formatted: ""}, failures);
	}

	/**
		Upstream `search`'s `--status` validation before other flag checks
		(`cmd/bd/search.go:114-122`), using stored custom statuses from the
		direct server.
	**/
	public static function searchStatusRefusal(beadsDir:String, status:String, layers:IssueListConfigLayers):Null<String> {
		if (status == "" || status == "all")
			return null;
		final customStatusNames = [
			for (entry in ServerListConfig.load(beadsDir, layers, false).customStatuses)
				entry.name
		];
		return SqlIssueFilter.applyStatusSelector(new IssueSearchFilter(), status, customStatusNames);
	}

	public static function searchStatusRefusalFromSession(session:ServerSession, ctx:Context, status:String, layers:IssueListConfigLayers):Null<String> {
		if (status == "" || status == "all")
			return null;
		final customStatusNames = [
			for (entry in ServerListConfig.loadFromSession(session, ctx, layers).customStatuses)
				entry.name
		];
		return SqlIssueFilter.applyStatusSelector(new IssueSearchFilter(), status, customStatusNames);
	}

	/** Upstream `SearchIssues` with an issue type and status on an open server session. */
	public static function typedIssueIdsFromSession(session:ServerSession, ctx:Context, issueType:String, status:String):StoreResult<Array<String>> {
		final filter = new IssueSearchFilter();
		filter.issueType = issueType;
		filter.status = status;
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> switch SqlIssueSearch.searchIssues(context, transaction, filter) {
			case IssuesFound(issues): Success([for (issue in issues) issue.fields.id]);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		}));
	}

	/** Every issue and wisp as `bd query` candidates on an open server session. */
	public static function queryCandidatesFromSession(session:ServerSession, ctx:Context):StoreResult<Array<IssueListItem>> {
		return ServerSession.unwrapRead(session.read(ctx, SqlIssueListReader.readQueryCandidates));
	}

	/** Upstream `SearchIssues` with an issue type and status on a direct server workspace. */
	public static function typedIssueIds(beadsDir:String, issueType:String, status:String):StoreResult<Array<String>> {
		final filter = new IssueSearchFilter();
		filter.issueType = issueType;
		filter.status = status;
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir,
			(context, transaction) -> switch SqlIssueSearch.searchIssues(context, transaction, filter) {
				case IssuesFound(issues): Success([for (issue in issues) issue.fields.id]);
				case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
				case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
			}, false));
	}

	/** Every issue and wisp as `bd query` candidates (`SqlIssueListReader.readQueryCandidates`) on a direct server workspace. */
	public static function queryCandidates(beadsDir:String):StoreResult<Array<IssueListItem>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, SqlIssueListReader.readQueryCandidates, true));
	}

	static function followUp<T>(session:ServerSession, ctx:Context, body:(Context, Tx) -> StoreResult<T>):StoreResult<T> {
		return ServerSession.unwrapRead(session.read(ctx, body));
	}

	static function finishListRead(read:ServerRead<IssueListResult>):IssueListResult {
		return switch read {
			case ServerReadNotStarted(message, cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				ListFailure(joined == null ? message : joined);
			case ServerReadFinished(ListRowLimitExceeded(found, source, cap), _):
				ListRowLimitExceeded(found, source, cap);
			case ServerReadFinished(ListFailure(message), cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				ListFailure(joined == null ? message : joined);
			case ServerReadFinished(ListSuccess(page), cleanup):
				final released = ServerSession.joinReadErrors(null, cleanup);
				released == null ? ListSuccess(page) : ListFailure(released);
		};
	}

	static function annotated(session:ServerSession, ctx:Context, page:IssueListPage):IssueListPage {
		final ids = [for (item in page.items) item.id];
		final blocking = switch session.read(ctx, (context, transaction) -> SqlBlockingAnnotation.annotate(context, transaction, ids)) {
			case ServerReadFinished(Success(value), cleanup) if (cleanup.length == 0): value;
			case ServerReadFinished(_, _) | ServerReadNotStarted(_, _): return page;
		};
		return {items: [for (item in page.items) withBlocking(item, blocking.get(item.id))], hasMore: page.hasMore, formatted: page.formatted};
	}

	static function withBlocking(item:IssueListItem, blocking:Null<IssueBlocking>):IssueListItem {
		if (blocking == null)
			return item;
		return {
			id: item.id,
			title: item.title,
			description: item.description,
			design: item.design,
			acceptanceCriteria: item.acceptanceCriteria,
			notes: item.notes,
			specId: item.specId,
			status: item.status,
			priority: item.priority,
			issueType: item.issueType,
			assignee: item.assignee,
			owner: item.owner,
			estimatedMinutes: item.estimatedMinutes,
			createdAt: item.createdAt,
			createdBy: item.createdBy,
			updatedAt: item.updatedAt,
			startedAt: item.startedAt,
			closedAt: item.closedAt,
			closeReason: item.closeReason,
			closedBySession: item.closedBySession,
			dueAt: item.dueAt,
			deferUntil: item.deferUntil,
			externalRef: item.externalRef,
			sourceSystem: item.sourceSystem,
			metadata: item.metadata,
			wispType: item.wispType,
			moleculeType: item.moleculeType,
			longFields: item.longFields,
			labels: item.labels,
			dependencies: item.dependencies,
			dependencyCount: item.dependencyCount,
			dependentCount: item.dependentCount,
			commentCount: item.commentCount,
			parent: item.parent,
			blockedBy: blocking.blockedBy,
			blocks: blocking.blocks,
			blockingParent: blocking.parent
		};
	}
}
