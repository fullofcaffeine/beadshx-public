package beadshx.store;

import beadshx.relation.RelatedIssue;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.SqlGraphReader.AllGraphLoad;
import beadshx.store.SqlGraphReader.GraphLoad;

/**
	Direct Dolt SQL server `bd graph`, `bd graph --all`, and `bd graph check`
	reads, owned by authored Haxe (`beadshx-93q9.6.10`).
**/
@:goNative
final class ServerGraphReader {
	public static function readCycles(beadsDir:String):StoreResult<Array<Array<String>>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, SqlGraphReader.readGraphCycles, true));
	}

	public static function readSubgraph(beadsDir:String, rootId:String):StoreResult<GraphLoad> {
		return afterCallerWords(ServerSession.withRead(beadsDir, (context, transaction) -> SqlGraphReader.readGraphSubgraph(context, transaction, rootId),
			true),
			"failed to get issue");
	}

	public static function readIssues(beadsDir:String, ids:Array<String>):StoreResult<Array<RelatedIssue>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> SqlGraphReader.readGraphIssues(context, transaction, ids),
			true));
	}

	public static function readAll(beadsDir:String, maxRows:Int):StoreResult<AllGraphLoad> {
		return finishAllGraphs(ServerSession.withRead(beadsDir, (context, transaction) -> SqlGraphReader.readAllGraphs(context, transaction, maxRows), true));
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
