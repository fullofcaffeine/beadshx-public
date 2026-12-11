package beadshx.store;

import beadshx.store.SqlStaleReader.readSqlStale;

/**
	Direct Dolt SQL server `bd stale` reads, owned by authored Haxe without
	calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.9`).

	Reuses `SqlStaleReader.readSqlStale` over `ServerSession`, including each
	stale issue's labels (resolving `beadshx-m08.46` on the direct-server route).
**/
@:goNative
final class ServerStaleReader {
	public static function read(beadsDir:String, request:StaleRequest):StoreResult<Array<StaleIssue>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlStale(context, transaction, request), true));
	}
}
