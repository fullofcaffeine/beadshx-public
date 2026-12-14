package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueListReader.IssueSearchRows;
import beadshx.store.SqlReadyWorkReader.ReadyWorkFilter;

private enum ServerReadyPageRead {
	ServerReadyPage(filter:ReadyWorkFilter, items:Array<IssueListItem>);
	ServerReadyStopped(result:ReadyLoadResult);
}

/**
	Direct Dolt SQL server `bd ready` and `bd list --watch --ready` reads,
	owned by authored Haxe without calling `internal/beadshx/readonlyfacade`
	(`beadshx-93q9.6.9`).

	Serves both the counted `--json` read (`SqlReadyWorkReader.readReadyWork`)
	and the bare human / watch read (`SqlReadyWorkReader.readReadyIssues`), plus
	the full-page total (`countReadyWork`), empty-page open-issues check
	(`readHasOpenIssues`), and human parent-epic titles (`readParentIds` +
	`SqlIssueReader.readIssueInTx`), matching `EmbeddedReadyReader`.
**/
@:goNative
final class ServerReadyReader {
	public static function read(beadsDir:String, request:ReadyRequest, query:ReadyQuery):ReadyLoadResult {
		return switch ServerSession.open(beadsDir, true) {
			case ServerSessionUnavailable(message, _): ReadyFailure(message);
			case ServerSessionOpened(session, _):
				final ctx = ContextPkg.background();
				final outcome = try {
					readFromSession(session, ctx, request, query);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final closeError = ServerSession.joinReadErrors(null, closeFailures);
				if (closeError != null)
					return switch outcome {
						case ReadyFailure(_) | ReadyRowLimitExceeded(_, _, _): outcome;
						case ReadySuccess(_): ReadyFailure(closeError);
					};
				outcome;
		};
	}

	public static function readFromSession(session:ServerSession, ctx:Context, request:ReadyRequest, query:ReadyQuery):ReadyLoadResult {
		final offset = switch request.offset {
			case IntPresent(value) if (value > 0): value;
			case IntPresent(_) | IntAbsent: 0;
		};
		final page = finishPageRead(session.read(ctx, (context, transaction) -> switch SqlReadyWorkReader.buildReadyFilter(request) {
			case Failure(message):
				ServerReadyStopped(ReadyFailure(message));
			case Success(filter):
				final requestedLimit = filter.limit;
				if (offset > 0 && requestedLimit > 0)
					filter.limit = requestedLimit + offset;
				final rows = switch query {
					case ReadyWorkWithCounts: SqlReadyWorkReader.readReadyWork(context, transaction, filter);
					case ReadyWork | ReadyWorkOnly: SqlReadyWorkReader.readReadyIssues(context, transaction, filter);
				};
				filter.limit = requestedLimit;
				switch rows {
					case SearchRows(items):
						final sliced = if (offset <= 0) {
							items;
						} else if (offset >= items.length) {
							[];
						} else if (requestedLimit > 0) {
							items.slice(offset, offset + requestedLimit);
						} else {
							items.slice(offset);
						};
						ServerReadyPage(filter, sliced);
					case SearchStopped(SearchFailed(message, _)): ServerReadyStopped(ReadyFailure(message));
					case SearchStopped(SearchRowCap(found, source, cap)): ServerReadyStopped(ReadyRowLimitExceeded(found, source, cap));
				}
		}));
		return switch page {
			case ServerReadyStopped(result): result;
			case ServerReadyPage(filter, items): finish(session, ctx, filter, items, offset, query);
		};
	}

	static function finishPageRead(read:ServerRead<ServerReadyPageRead>):ServerReadyPageRead {
		return switch read {
			case ServerReadNotStarted(message, cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				ServerReadyStopped(ReadyFailure(joined == null ? message : joined));
			case ServerReadFinished(ServerReadyStopped(ReadyRowLimitExceeded(found, source, cap)), _):
				ServerReadyStopped(ReadyRowLimitExceeded(found, source, cap));
			case ServerReadFinished(ServerReadyStopped(ReadyFailure(message)), cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				ServerReadyStopped(ReadyFailure(joined == null ? message : joined));
			case ServerReadFinished(value, cleanup):
				final released = ServerSession.joinReadErrors(null, cleanup);
				released == null ? value : ServerReadyStopped(ReadyFailure(released));
		};
	}

	static function finish(session:ServerSession, ctx:Context, filter:ReadyWorkFilter, items:Array<IssueListItem>, offset:Int,
			query:ReadyQuery):ReadyLoadResult {
		var total = ReadyTotal.TotalUnknown;
		var truncated = false;
		if (filter.limit > 0 && items.length == filter.limit) {
			switch session.read(ctx, (context, transaction) -> SqlReadyWorkReader.countReadyWork(context, transaction, filter)) {
				case ServerReadFinished(Success(count), cleanup) if (cleanup.length == 0):
					total = TotalKnown(NativeIntegers.fromInt(count));
					truncated = count > offset + items.length;
				case ServerReadFinished(_, _) | ServerReadNotStarted(_, _):
			}
		}
		var hasOpenIssues = false;
		if (items.length == 0 && query.match(ReadyWork))
			switch session.read(ctx, (context, transaction) -> SqlReadyWorkReader.readHasOpenIssues(context, transaction)) {
				case ServerReadFinished(Success(value), cleanup) if (cleanup.length == 0):
					hasOpenIssues = value;
				case ServerReadFinished(_, _) | ServerReadNotStarted(_, _):
			}
		final epicTitles = switch query {
			case ReadyWork if (items.length > 0): parentEpicTitles(session, ctx, items);
			case ReadyWork | ReadyWorkWithCounts | ReadyWorkOnly: null;
		};
		return ReadySuccess({
			page: {items: items, hasMore: truncated, formatted: ""},
			truncated: truncated,
			total: total,
			hasOpenIssues: hasOpenIssues,
			parentEpicTitles: epicTitles
		});
	}

	static function parentEpicTitles(session:ServerSession, ctx:Context, items:Array<IssueListItem>):Map<String, String> {
		final titles = new Map<String, String>();
		final parents = switch session.read(ctx,
			(context, transaction) -> SqlReadyWorkReader.readParentIds(context, transaction, [for (item in items) item.id])) {
			case ServerReadFinished(Success(value), cleanup) if (cleanup.length == 0): value;
			case ServerReadFinished(_, _) | ServerReadNotStarted(_, _): return titles;
		};
		final epicTitles = new Map<String, String>();
		final visited = new Map<String, Bool>();
		for (item in items) {
			final parentId = parents.get(item.id);
			if (parentId == null || visited.exists(parentId))
				continue;
			visited.set(parentId, true);
			switch session.read(ctx, (context, transaction) -> SqlIssueReader.readIssueInTx(context, transaction, parentId)) {
				case ServerReadFinished(Success(parent), cleanup) if (cleanup.length == 0 && parent.issueType == "epic"):
					epicTitles.set(parentId, parent.title);
				case ServerReadFinished(_, _) | ServerReadNotStarted(_, _):
			}
		}
		for (child in parents.keys()) {
			final parentId = parents.get(child);
			final title = parentId == null ? null : epicTitles.get(parentId);
			if (title != null)
				titles.set(child, title);
		}
		return titles;
	}

	/**
		Upstream `ready --explain`'s best-effort reads after `GetBlockedIssues`
		(`cmd/bd/ready.go:471-503`) over one direct server session.
	**/
	public static function explainReads(beadsDir:String, readyIds:Array<String>, blockerIds:Array<String>):ReadyExplainReads {
		return switch ServerSession.open(beadsDir, false) {
			case ServerSessionUnavailable(message, _):
				{
					counts: new Map(),
					dependencies: new Map(),
					cycles: [],
					blockers: [],
					failures: [message, message, message, message]
				};
			case ServerSessionOpened(session, _):
				final ctx = ContextPkg.background();
				final result = try {
					explainReadsFromSession(session, ctx, readyIds, blockerIds);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				session.close();
				result;
		};
	}

	public static function explainReadsFromSession(session:ServerSession, ctx:Context, readyIds:Array<String>, blockerIds:Array<String>):ReadyExplainReads {
		final counts = new Map<String, {final dependencies:Int; final dependents:Int;}>();
		final countsRead = session.read(ctx, (context, transaction) -> SqlExportReader.readDependencyCounts(context, transaction, readyIds));
		for (id => value in kept(countsRead, new Map()))
			counts.set(id, {dependencies: value.dependencies, dependents: value.dependents});
		final dependencies = new Map<String, Array<{final dependsOnId:String; final type:String;}>>();
		final dependenciesRead = session.read(ctx, (context, transaction) -> SqlExportReader.dependencyRecords(context, transaction, readyIds));
		for (id => rows in kept(dependenciesRead, new Map()))
			dependencies.set(id, [for (row in rows) {dependsOnId: row.dependsOnId, type: row.type}]);
		final cyclesRead = session.read(ctx, SqlGraphReader.readGraphCycles);
		final blockersRead = session.read(ctx, (context, transaction) -> SqlIssueBatchReader.readIssuesByIds(context, transaction, blockerIds));
		return {
			counts: counts,
			dependencies: dependencies,
			cycles: kept(cyclesRead, []),
			blockers: kept(blockersRead, []),
			failures: [
				failureOf(countsRead),
				failureOf(dependenciesRead),
				failureOf(cyclesRead),
				failureOf(blockersRead)
			]
		};
	}

	static function kept<T>(read:ServerRead<StoreResult<T>>, empty:T):T {
		return switch read {
			case ServerReadFinished(Success(value), _): value;
			case ServerReadFinished(Failure(_), _) | ServerReadNotStarted(_, _): empty;
		};
	}

	static function failureOf<T>(read:ServerRead<StoreResult<T>>):Null<String> {
		return switch ServerSession.unwrapRead(read) {
			case Failure(message): message;
			case Success(_): null;
		};
	}
}
