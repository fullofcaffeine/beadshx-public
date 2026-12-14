package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueListReader.IssueSearchRows;
import beadshx.store.SqlIssueSearch.SearchedIssue;
import beadshx.store.SqlIssueSearch.SearchedIssues;
import beadshx.store.SqlReadyWorkReader.ReadyWorkFilter;

/**
	`bd status` on a direct Dolt SQL server workspace, owned by authored Haxe
	without calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.8`).

	What: opens a live read-only `ServerSession`, then computes either the
	workspace summary (`SqlStatisticsReader.readStatistics`) or an
	assignee-scoped summary (`SqlIssueSearch` + `SqlReadyWorkReader`, folded
	identically to `workapi.FoldStatsAssigneeSummary` / `EmbeddedStatusReader`).
**/
@:goNative
final class ServerStatusReader {
	public static function read(beadsDir:String, skipBlocked:Bool, assignee:Null<String>):StoreResult<StatusOutcome> {
		return readOpened(ServerSession.open(beadsDir, true), skipBlocked, assignee);
	}

	/**
		`bd status` on a proxied-server workspace (`cmd/bd/status_proxied_server.go`).
		Upstream's proxied StatsReporter always runs the full blocked-count query
		(even with `--no-blocked`), so `skipBlocked` is false here and the CLI
		emits upstream's warning when `--no-blocked` was requested.
	**/
	public static function readProxied(beadsDir:String, databaseOverride:String, assignee:Null<String>):StoreResult<StatusOutcome> {
		return readOpened(ProxiedSession.open(beadsDir, databaseOverride), false, assignee);
	}

	static function readOpened(opened:ServerSessionOpen, skipBlocked:Bool, assignee:Null<String>):StoreResult<StatusOutcome> {
		return switch opened {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _):
				final ctx = ContextPkg.background();
				final outcome = try {
					assignee == null ? workspaceSummary(session, ctx, skipBlocked) : actorSummary(session, ctx, assignee);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final closeError = ServerSession.joinReadErrors(null, closeFailures);
				if (closeError != null)
					return switch outcome {
						case StatusAnswered(_): Success(StatusReadFailed(closeError));
						case StatusReadFailed(_) | StatusAssigneeRefused(_): Success(outcome);
					};
				Success(outcome);
		};
	}

	static function workspaceSummary(session:ServerSession, ctx:Context, skipBlocked:Bool):StatusOutcome {
		return switch unwrapRead(session.read(ctx, (context, transaction) -> SqlStatisticsReader.readStatistics(context, transaction, !skipBlocked))) {
			case Failure(message): StatusReadFailed(message);
			case Success(snapshot): StatusAnswered(snapshot);
		};
	}

	static function actorSummary(session:ServerSession, ctx:Context, assignee:String):StatusOutcome {
		if (goTrimSpace(assignee) == "")
			return StatusAssigneeRefused("assignee must not be empty for an assignee-scoped summary");
		final searchFilter = new IssueSearchFilter();
		searchFilter.assignee = assignee;
		final issues = switch unwrapRead(session.read(ctx,
			(context, transaction) -> searchedIssues(SqlIssueSearch.searchIssues(context, transaction, searchFilter)))) {
			case Failure(message): return StatusReadFailed(message);
			case Success(found): found;
		};
		final readyFilter = new ReadyWorkFilter();
		readyFilter.status = null;
		readyFilter.assignee = assignee;
		final readyCount = switch session.read(ctx, (context, transaction) -> SqlReadyWorkReader.readReadyIssues(context, transaction, readyFilter)) {
			case ServerReadFinished(SearchRows(items), cleanup) if (cleanup.length == 0): items.length;
			case ServerReadFinished(_, _) | ServerReadNotStarted(_, _): 0;
		};
		return StatusAnswered(foldActorIssues(issues, readyCount));
	}

	static function unwrapRead<T>(read:ServerRead<StoreResult<T>>):StoreResult<T> {
		return switch read {
			case ServerReadNotStarted(message, cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				Failure(joined == null ? message : joined);
			case ServerReadFinished(result, cleanup):
				final bodyError = switch result {
					case Failure(message): message;
					case Success(_): null;
				};
				final joined = ServerSession.joinReadErrors(bodyError, cleanup);
				if (joined != null) Failure(joined); else result;
		};
	}

	static function searchedIssues(searched:SearchedIssues):StoreResult<Array<SearchedIssue>> {
		return switch searched {
			case IssuesFound(found): Success(found);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		};
	}

	/** Upstream `workapi.FoldStatsAssigneeSummary`. */
	static function foldActorIssues(issues:Array<SearchedIssue>, readyCount:Int):StatusSnapshot {
		var open = 0;
		var inProgress = 0;
		var blocked = 0;
		var deferred = 0;
		var closed = 0;
		for (issue in issues)
			switch issue.fields.status {
				case "open":
					open++;
				case "in_progress":
					inProgress++;
				case "blocked":
					blocked++;
				case "deferred":
					deferred++;
				case "closed":
					closed++;
				case _:
			}
		return {
			totalIssues: issues.length,
			openIssues: open,
			inProgressIssues: inProgress,
			closedIssues: closed,
			blockedIssues: blocked,
			blockedAvailable: true,
			deferredIssues: deferred,
			readyIssues: readyCount,
			readyAvailable: true,
			pinnedIssues: 0,
			epicsEligibleForClosure: 0,
			averageLeadTime: 0
		};
	}
}
