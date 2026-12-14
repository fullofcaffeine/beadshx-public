package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueSearch.SearchedIssue;
import beadshx.store.SqlIssueSearch.SearchedIssues;

/**
	Direct Dolt SQL server `bd orphans` candidate reads, owned by authored Haxe
	without calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.9`).

	Reads stored `issue_prefix` with the background context when requested, then
	searches `open` and `in_progress` issues under `deadline` (upstream's
	30-second git deadline, resolving `beadshx-m08.80` on the direct-server
	route).
**/
@:goNative
final class ServerOrphanReader {
	public static function read(beadsDir:String, request:IssueListRequest, readsStoredPrefix:Bool, deadline:Context):StoreResult<OrphanCandidateScan> {
		return switch ServerSession.open(beadsDir, true) {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _):
				final outcome = try {
					readFromSession(session, request, readsStoredPrefix, deadline);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final closeError = ServerSession.joinReadErrors(null, closeFailures);
				if (closeError != null)
					return switch outcome {
						case Failure(_): outcome;
						case Success(_): Failure(closeError);
					};
				outcome;
		};
	}

	public static function readFromSession(session:ServerSession, request:IssueListRequest, readsStoredPrefix:Bool,
			deadline:Context):StoreResult<OrphanCandidateScan> {
		final prefix = if (readsStoredPrefix) {
			switch ServerSession.unwrapRead(session.read(ContextPkg.background(),
				(context, transaction) -> SqlCustomConfigReader.readSetting(context, transaction, "issue_prefix"))) {
				case Success(value): value;
				case Failure(_): "";
			}
		} else "";
		final candidates = new Array<OrphanCandidate>();
		for (status in ["open", "in_progress"]) {
			final filter = new IssueSearchFilter();
			filter.status = status;
			filter.labels = request.labels;
			filter.labelsAny = request.labelsAny;
			switch ServerSession.unwrapRead(session.read(deadline,
				(context, transaction) -> searchedIssues(SqlIssueSearch.searchIssues(context, transaction, filter)))) {
				case Failure(message):
					return Failure('getting open issues: $message');
				case Success(issues):
					for (issue in issues)
						candidates.push({id: issue.fields.id, title: issue.fields.title, status: issue.fields.status});
			}
		}
		return Success({prefix: prefix, candidates: candidates});
	}

	static function searchedIssues(searched:SearchedIssues):StoreResult<Array<SearchedIssue>> {
		return switch searched {
			case IssuesFound(found): Success(found);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		};
	}
}
