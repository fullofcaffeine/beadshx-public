package beadshx.store;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedSession.EmbeddedRead;
import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueListReader.IssueSearchRows;
import beadshx.store.SqlIssueSearch.SearchedIssue;
import beadshx.store.SqlIssueSearch.SearchedIssues;
import beadshx.store.SqlReadyWorkReader.ReadyWorkFilter;

/**
	Own the store opens and read transactions of `bd status`; the statistics are authored Haxe.

	What: upstream's pre-run store open, then the store calls of its
	StatsReporter (internal/workapi/storestats/reporter.go). The workspace
	summary is one call: GetStatistics, or GetStatisticsNoBlocked for
	--no-blocked, whose error the embedded store words as
	`embeddeddolt: get statistics: <error>`. The summary of one actor
	(--assigned) refuses a blank actor before any call
	(workapi.ValidateStatsAssignee), then searches the actor's issues
	(SearchIssues with only the assignee) and reads its ready work
	(GetReadyWork with only the assignee). A failed search ends the command;
	a failed ready read counts no ready work. The issues fold as
	workapi.FoldStatsAssigneeSummary folds them: each status in its count, a
	`blocked` status in the blocked count, and the pinned, closable-epic and
	lead-time numbers zero.
	How: one embedded session for each store call, as upstream opens the
	store again for each one; the first open checks the schema. The ready
	read first opens the store as upstream's defer-wake sweep does
	(EmbeddedSession.openForDeferWake).
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedStatusReader {
	static final WORDING = EmbeddedReadWording.forNoun("status", false);

	/** Upstream statsReporter's words around a failed GetStatistics (internal/storage/embeddeddolt/statistics.go). */
	static inline final STATISTICS_CONTEXT = "embeddeddolt: get statistics: ";

	/** `assignee` is the actor of --assigned, or null for the workspace summary. */
	public static function read(beadsDir:String, databaseName:String, skipBlocked:Bool, assignee:Null<String>):StatusOutcome {
		EmbeddedSession.openForCommand(beadsDir, databaseName);
		return assignee == null ? workspaceSummary(beadsDir, databaseName, skipBlocked) : actorSummary(beadsDir, databaseName, assignee);
	}

	static function workspaceSummary(beadsDir:String, databaseName:String, skipBlocked:Bool):StatusOutcome {
		return switch WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> SqlStatisticsReader.readStatistics(context, transaction, !skipBlocked))) {
			case Failure(message): StatusReadFailed(STATISTICS_CONTEXT + message);
			case Success(snapshot): StatusAnswered(snapshot);
		};
	}

	static function actorSummary(beadsDir:String, databaseName:String, assignee:String):StatusOutcome {
		if (goTrimSpace(assignee) == "")
			return StatusAssigneeRefused("assignee must not be empty for an assignee-scoped summary");
		final searchFilter = new IssueSearchFilter();
		searchFilter.assignee = assignee;
		final issues = switch WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> searchedIssues(SqlIssueSearch.searchIssues(context, transaction, searchFilter)))) {
			case Failure(message): return StatusReadFailed(message);
			case Success(found): found;
		};
		// Upstream BuildStatsAssigneeWorkFilter sets only the assignee, so the ready read selects open and in-progress issues.
		final readyFilter = new ReadyWorkFilter();
		readyFilter.status = null;
		readyFilter.assignee = assignee;
		EmbeddedSession.openForDeferWake(beadsDir, databaseName);
		final readyCount = switch EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> SqlReadyWorkReader.readReadyIssues(context, transaction, readyFilter)) {
			// Upstream's GetReadyWork returns the release errors too, and AssigneeStats then counts none.
			case EmbeddedReadFinished(SearchRows(items), cleanup) if (cleanup.length == 0): items.length;
			case EmbeddedReadFinished(_, _) | EmbeddedReadNotStarted(_, _, _): 0;
		};
		return StatusAnswered(foldActorIssues(issues, readyCount));
	}

	/** The issues of a search; the filter sets no row cap, so a row cap only completes the switch. */
	public static function searchedIssues(searched:SearchedIssues):StoreResult<Array<SearchedIssue>> {
		return switch searched {
			case IssuesFound(found): Success(found);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		};
	}

	/** Upstream workapi.FoldStatsAssigneeSummary. */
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
