package beadshx.store;

import beadshx.store.SqlBlockedReader.BlockedIssue;
import beadshx.store.SqlBlockedReader.readSqlBlocked;

/** Direct Dolt SQL server `bd blocked` read, owned by authored Haxe (`beadshx-93q9.6.10`). */
@:goNative
final class ServerBlockedReader {
	public static function read(beadsDir:String, parentId:String):StoreResult<Array<BlockedIssue>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlBlocked(context, transaction, parentId), true));
	}
}
