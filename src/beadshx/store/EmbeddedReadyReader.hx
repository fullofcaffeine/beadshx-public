package beadshx.store;

import beadshx.store.EmbeddedSession.EmbeddedRead;
import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueListReader.IssueSearchRows;
import beadshx.store.SqlReadyWorkReader.ReadyWorkFilter;

/** The ready page of the first read, or how the read ended. */
enum ReadyPageRead {
	ReadyPage(filter:ReadyWorkFilter, items:Array<IssueListItem>);
	ReadyStopped(result:ReadyLoadResult);
}

/**
	Own the store opens and read transactions of `bd ready`; the ready semantics are authored Haxe.

	What: the ready page, with the read that the view asks for: the counted
	read of `--json` (SqlReadyWorkReader.readReadyWork) or the bare
	GetReadyWork of the human view (readReadyIssues). Then, as upstream, the
	total of a full page (CountReadyWork) and, for an empty page of the human
	view, whether any issue is open or in progress (GetStatistics). Upstream
	reads each in its own connection and ignores a failure of the last two:
	an unknown total leaves the page untruncated, and an unknown count reads
	as no open issues. After the bare read of a page that is not empty, the
	human view's buildParentEpicMap reads the issues' dependency rows and then
	each parent, each in its own connection; a failed read leaves its titles
	out. Upstream's store runs its defer-wake sweep before the page and before
	the total, each in a connection of its own; this build opens the store as
	the sweep does (EmbeddedSession.openForDeferWake) and writes nothing.
	How: one embedded session for each read; the first one checks the schema.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedReadyReader {
	static final WORDING = EmbeddedReadWording.forNoun("ready", false);

	public static function read(beadsDir:String, databaseName:String, request:ReadyRequest, query:ReadyQuery):ReadyLoadResult {
		EmbeddedSession.openForDeferWake(beadsDir, databaseName);
		final page = finishPageRead(EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> switch SqlReadyWorkReader.buildReadyFilter(request) {
				case Failure(message):
					ReadyStopped(ReadyFailure(message));
				case Success(filter):
					final rows = switch query {
						case ReadyWorkWithCounts: SqlReadyWorkReader.readReadyWork(context, transaction, filter);
						case ReadyWork | ReadyWorkOnly: SqlReadyWorkReader.readReadyIssues(context, transaction, filter);
					};
					switch rows {
						case SearchRows(items): ReadyPage(filter, items);
						case SearchStopped(SearchFailed(message, _)): ReadyStopped(ReadyFailure(message));
						case SearchStopped(SearchRowCap(found, source, cap)): ReadyStopped(ReadyRowLimitExceeded(found, source, cap));
					}
			}));
		return switch page {
			case ReadyStopped(result): result;
			case ReadyPage(filter, items): finish(beadsDir, databaseName, filter, items, query);
		};
	}

	/**
		Upstream `ready --explain`'s reads after GetBlockedIssues
		(cmd/bd/ready.go:471-503), each a store call of its own:
		GetDependencyCounts and GetDependencyRecordsForIssues of the ready IDs,
		DetectCycles, and GetIssuesByIDs of the blockers. Upstream only logs a
		failure of each, so a failed read leaves its part empty. When only a
		release step fails, upstream's withConn has already set the result, and
		the command keeps it, so this keeps it too. Each read's error, as
		upstream's withConn returns it, goes with the reads for upstream's log.
	**/
	public static function explainReads(beadsDir:String, databaseName:String, readyIds:Array<String>, blockerIds:Array<String>):ReadyExplainReads {
		final counts = new Map<String, {final dependencies:Int; final dependents:Int;}>();
		final countsRead = EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> SqlExportReader.readDependencyCounts(context, transaction, readyIds));
		for (id => value in kept(countsRead, new Map()))
			counts.set(id, {dependencies: value.dependencies, dependents: value.dependents});
		final dependencies = new Map<String, Array<{final dependsOnId:String; final type:String;}>>();
		final dependenciesRead = EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> SqlExportReader.dependencyRecords(context, transaction, readyIds));
		for (id => rows in kept(dependenciesRead, new Map()))
			dependencies.set(id, [for (row in rows) {dependsOnId: row.dependsOnId, type: row.type}]);
		final cyclesRead = EmbeddedSession.withRead(beadsDir, databaseName, SqlGraphReader.readGraphCycles);
		final blockersRead = EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> SqlIssueBatchReader.readIssuesByIds(context, transaction, blockerIds));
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

	/** What a best-effort store call read, also when only a release step failed, or `empty` after a failed read. */
	static function kept<T>(read:EmbeddedRead<StoreResult<T>>, empty:T):T {
		return switch read {
			case EmbeddedReadFinished(Success(value), _): value;
			case EmbeddedReadFinished(Failure(_), _) | EmbeddedReadNotStarted(_, _, _): empty;
		};
	}

	/** The error that upstream's store call returns for a best-effort read (see EmbeddedReadWording.joinedResult), or null. */
	static function failureOf<T>(read:EmbeddedRead<StoreResult<T>>):Null<String> {
		return switch WORDING.joinedResult(read) {
			case Failure(message): message;
			case Success(_): null;
		};
	}

	/**
		Upstream `withConn`'s join for the page (`EmbeddedReadWording.joinReadErrors`).
		A row cap comes from inside upstream's store call, and
		`handleMaxRowsError` finds it through the join with `errors.As`, so the
		cap stays and the release errors go.
	**/
	static function finishPageRead(read:EmbeddedRead<ReadyPageRead>):ReadyPageRead {
		return switch read {
			case EmbeddedReadNotStarted(stage, error, _): ReadyStopped(ReadyFailure(WORDING.stageMessage(stage, error)));
			case EmbeddedReadFinished(ReadyStopped(ReadyRowLimitExceeded(found, source, cap)), _): ReadyStopped(ReadyRowLimitExceeded(found, source, cap));
			case EmbeddedReadFinished(ReadyStopped(ReadyFailure(message)), cleanup):
				ReadyStopped(ReadyFailure(EmbeddedReadWording.joinReadErrors(message, cleanup)));
			case EmbeddedReadFinished(value, cleanup):
				final released = EmbeddedReadWording.joinReadErrors(null, cleanup);
				released == null ? value : ReadyStopped(ReadyFailure(released));
		};
	}

	static function finish(beadsDir:String, databaseName:String, filter:ReadyWorkFilter, items:Array<IssueListItem>, query:ReadyQuery):ReadyLoadResult {
		var total = ReadyTotal.TotalUnknown;
		var truncated = false;
		if (filter.limit > 0 && items.length == filter.limit) {
			EmbeddedSession.openForDeferWake(beadsDir, databaseName);
			switch EmbeddedSession.withRead(beadsDir, databaseName, (context, transaction) -> SqlReadyWorkReader.countReadyWork(context, transaction, filter)) {
				case EmbeddedReadFinished(Success(count), cleanup) if (cleanup.length == 0):
					total = TotalKnown(NativeIntegers.fromInt(count));
					truncated = count > items.length;
				case EmbeddedReadFinished(_, _) | EmbeddedReadNotStarted(_, _, _):
			}
		}
		var hasOpenIssues = false;
		// Only the human view asks for the statistics of an empty page.
		if (items.length == 0 && query.match(ReadyWork))
			switch EmbeddedSession.withRead(beadsDir, databaseName, (context, transaction) -> SqlReadyWorkReader.readHasOpenIssues(context, transaction)) {
				case EmbeddedReadFinished(Success(value), cleanup) if (cleanup.length == 0):
					hasOpenIssues = value;
				case EmbeddedReadFinished(_, _) | EmbeddedReadNotStarted(_, _, _):
			}
		final epicTitles = switch query {
			case ReadyWork if (items.length > 0): parentEpicTitles(beadsDir, databaseName, items);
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

	/**
		Upstream buildParentEpicMap (cmd/bd/ready.go:362-413): the parent of each
		issue from its dependency rows (GetDependencyRecordsForIssues), then each
		parent once (GetIssue), keeping the epics' titles. Upstream visits the
		parents in Go map order; each visit is a read of its own, so only the
		number of reads shows, and this visits them in the order of the page.
	**/
	static function parentEpicTitles(beadsDir:String, databaseName:String, items:Array<IssueListItem>):Map<String, String> {
		final titles = new Map<String, String>();
		final parents = switch EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> SqlReadyWorkReader.readParentIds(context, transaction, [for (item in items) item.id])) {
			case EmbeddedReadFinished(Success(value), cleanup) if (cleanup.length == 0): value;
			case EmbeddedReadFinished(_, _) | EmbeddedReadNotStarted(_, _, _): return titles;
		};
		final epicTitles = new Map<String, String>();
		final visited = new Map<String, Bool>();
		for (item in items) {
			final parentId = parents.get(item.id);
			if (parentId == null || visited.exists(parentId))
				continue;
			visited.set(parentId, true);
			switch EmbeddedSession.withRead(beadsDir, databaseName, (context, transaction) -> SqlIssueReader.readIssueInTx(context, transaction, parentId)) {
				case EmbeddedReadFinished(Success(parent), cleanup) if (cleanup.length == 0 && parent.issueType == "epic"):
					epicTitles.set(parentId, parent.title);
				case EmbeddedReadFinished(_, _) | EmbeddedReadNotStarted(_, _, _):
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
}
