package beadshx.store;

import beadshx.relation.DependencyCycle;
import beadshx.relation.RelatedIssue;
import beadshx.store.SqlCycleReader.readSqlCycles;

/** Direct Dolt SQL server `bd dep cycles` read, owned by authored Haxe (`beadshx-93q9.6.10`). */
@:goNative
final class ServerCycleReader {
	public static function read(beadsDir:String):StoreResult<Array<DependencyCycle<RelatedIssue>>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlCycles(context, transaction), true));
	}
}
