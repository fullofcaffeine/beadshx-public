package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.store.SqlIssueFilter.IssueFilterFlag;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueSearch.SearchedIssueIds;

/**
	Direct Dolt SQL server partial-ID candidate scan (including the wisp
	fallback), owned by authored Haxe without calling
	`internal/beadshx/readonlyfacade` (`beadshx-93q9.6.10`).
**/
@:goNative
final class ServerIssueIdSearch {
	public static function read(beadsDir:String, query:String):StoreResult<Array<String>> {
		return search(beadsDir, query, false);
	}

	public static function readFromSession(session:ServerSession, ctx:Context, query:String):StoreResult<Array<String>> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readIds(context, transaction, query, false)));
	}

	/** Upstream ResolvePartialID wisp fallback (`IssueFilter{Ephemeral: &true}`). */
	public static function readWisps(beadsDir:String, query:String):StoreResult<Array<String>> {
		return search(beadsDir, query, true);
	}

	public static function readWispsFromSession(session:ServerSession, ctx:Context, query:String):StoreResult<Array<String>> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readIds(context, transaction, query, true)));
	}

	static function search(beadsDir:String, query:String, wispsOnly:Bool):StoreResult<Array<String>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readIds(context, transaction, query, wispsOnly), true));
	}

	static function readIds(context:Context, transaction:Tx, query:String, wispsOnly:Bool):StoreResult<Array<String>> {
		final filter = new IssueSearchFilter();
		filter.queryText = query;
		if (wispsOnly)
			filter.ephemeral = IssueFilterFlag.FlagTrue;
		return switch SqlIssueSearch.searchIssueIds(context, transaction, filter) {
			case IssueIdsFound(ids): Success(ids);
			case IssueIdsNotSearched(SearchFailed(message, _)): Failure(message);
			case IssueIdsNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		};
	}
}
