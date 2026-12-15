package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.relation.RelatedIssue;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.SqlGraphDependencyQuery.GraphDependencyOrder;
import beadshx.store.SqlGraphReader.AllGraphLoad;
import beadshx.store.SqlGraphReader.GraphLoad;

/**
	Direct and proxied Dolt SQL server `bd graph`, `bd graph --all`, and
	`bd graph check` reads, owned by authored Haxe (`beadshx-93q9.6.10`,
	`beadshx-93q9.6.12`).

	Direct-server subgraph and `--all` reads request `NaturalTableOrder` so
	per-issue dependency rows match upstream `DoltStore.GetDependencyRecords`
	and `getWispDependencyRecords` (`WHERE issue_id = ?` with no `ORDER BY`)
	(`beadshx-tauv`). Proxied-server session reads keep `OrderedByTarget` to
	match upstream `issueops.GetDependencyRecordsForIssuesInTx`.
**/
@:goNative
final class ServerGraphReader {
	public static function readCycles(beadsDir:String):StoreResult<Array<Array<String>>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, SqlGraphReader.readGraphCycles, true));
	}

	public static function readCyclesFromSession(session:ServerSession, ctx:Context):StoreResult<Array<Array<String>>> {
		return ServerSession.unwrapRead(session.read(ctx, SqlGraphReader.readGraphCycles));
	}

	public static function readSubgraph(beadsDir:String, rootId:String):StoreResult<GraphLoad> {
		return afterCallerWords(ServerSession.withRead(beadsDir,
			(context, transaction) -> SqlGraphReader.readGraphSubgraphWithOrder(context, transaction, rootId, NaturalTableOrder), true),
			"failed to get issue");
	}

	/**
		Proxied-server subgraph load: upstream `cmd/bd/graph_proxied_server.go:28`
		loads the root via `uw.IssueUseCase().GetIssue` (which does not attach labels)
		while neighbor rows come from `ListWithIssueMetadata` (which does).
	**/
	public static function readSubgraphFromSession(session:ServerSession, ctx:Context, rootId:String):StoreResult<GraphLoad> {
		return afterCallerWords(session.read(ctx, (context, transaction) -> SqlGraphReader.readGraphSubgraph(context, transaction, rootId, false)),
			"failed to get issue");
	}

	public static function readIssues(beadsDir:String, ids:Array<String>):StoreResult<Array<RelatedIssue>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> SqlGraphReader.readGraphIssues(context, transaction, ids),
			true));
	}

	public static function readIssuesFromSession(session:ServerSession, ctx:Context, ids:Array<String>):StoreResult<Array<RelatedIssue>> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> SqlGraphReader.readGraphIssues(context, transaction, ids)));
	}

	public static function readAll(beadsDir:String, maxRows:Int):StoreResult<AllGraphLoad> {
		return finishAllGraphs(ServerSession.withRead(beadsDir,
			(context, transaction) -> SqlGraphReader.readAllGraphsWithOrder(context, transaction, maxRows, NaturalTableOrder), true));
	}

	public static function readAllFromSession(session:ServerSession, ctx:Context, maxRows:Int):StoreResult<AllGraphLoad> {
		return finishAllGraphs(session.read(ctx, (context, transaction) -> SqlGraphReader.readAllGraphs(context, transaction, maxRows)));
	}

	static function finishAllGraphs(read:ServerRead<StoreResult<AllGraphLoad>>):StoreResult<AllGraphLoad> {
		return switch read {
			case ServerReadFinished(Success(AllGraphRowLimitExceeded(found, cap)), _): Success(AllGraphRowLimitExceeded(found, cap));
			case _: afterCallerWords(read, "failed to search issues");
		};
	}

	static function afterCallerWords<T>(read:ServerRead<StoreResult<T>>, callerWords:String):StoreResult<T> {
		return switch read {
			case ServerReadFinished(Success(_), cleanup) if (cleanup.length > 0):
				Failure('$callerWords: ${ServerSession.joinReadErrors(null, cleanup)}');
			case _: ServerSession.unwrapRead(read);
		};
	}
}
