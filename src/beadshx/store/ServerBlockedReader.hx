package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.store.SqlBlockedReader.BlockedIssue;
import beadshx.store.SqlBlockedReader.readSqlBlocked;

/** Direct and proxied Dolt SQL server `bd blocked` read, owned by authored Haxe (`beadshx-93q9.6.10`, `beadshx-93q9.6.12`). */
@:goNative
final class ServerBlockedReader {
	public static function read(beadsDir:String, parentId:String):StoreResult<Array<BlockedIssue>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlBlocked(context, transaction, parentId), true));
	}

	public static function readFromSession(session:ServerSession, ctx:Context, parentId:String):StoreResult<Array<BlockedIssue>> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readSqlBlocked(context, transaction, parentId)));
	}
}
