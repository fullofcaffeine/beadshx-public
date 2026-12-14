package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.relation.DependencyCycle;
import beadshx.relation.RelatedIssue;
import beadshx.store.SqlCycleReader.readSqlCycles;

/** Direct and proxied Dolt SQL server `bd dep cycles` read, owned by authored Haxe (`beadshx-93q9.6.10`, `beadshx-93q9.6.12`). */
@:goNative
final class ServerCycleReader {
	public static function read(beadsDir:String):StoreResult<Array<DependencyCycle<RelatedIssue>>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlCycles(context, transaction), true));
	}

	public static function readFromSession(session:ServerSession, ctx:Context):StoreResult<Array<DependencyCycle<RelatedIssue>>> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readSqlCycles(context, transaction)));
	}
}
