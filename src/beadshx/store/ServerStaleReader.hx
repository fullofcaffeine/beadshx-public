package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.store.SqlStaleReader.readSqlStale;

/**
	Direct and proxied Dolt SQL server `bd stale` reads, owned by authored Haxe
	without calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.9`, `beadshx-93q9.6.12`).

	Reuses `SqlStaleReader.readSqlStale` over `ServerSession`, including each
	stale issue's labels (resolving `beadshx-m08.46` on server and proxied routes).
**/
@:goNative
final class ServerStaleReader {
	public static function read(beadsDir:String, request:StaleRequest):StoreResult<Array<StaleIssue>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlStale(context, transaction, request), true));
	}

	public static function readFromSession(session:ServerSession, ctx:Context, request:StaleRequest):StoreResult<Array<StaleIssue>> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readSqlStale(context, transaction, request)));
	}
}
