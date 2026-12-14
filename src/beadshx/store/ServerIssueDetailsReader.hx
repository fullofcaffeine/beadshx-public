package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.relation.RelatedIssue;
import beadshx.store.SqlIssueDetailsReader.readSqlDependencyRows;
import beadshx.store.SqlIssueDetailsReader.readSqlIssueDetails;

/**
	Direct and proxied Dolt SQL server `bd show` details and
	`show --refs`/`--children` dependents reads, owned by authored Haxe without
	calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.10`, `beadshx-93q9.6.12`).
**/
@:goNative
final class ServerIssueDetailsReader {
	public static function read(beadsDir:String, id:String, request:IssueDetailsRequest):StoreResult<IssueDetailsLookup> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlIssueDetails(context, transaction, id, request),
			true));
	}

	public static function readFromSession(session:ServerSession, ctx:Context, id:String, request:IssueDetailsRequest):StoreResult<IssueDetailsLookup> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readSqlIssueDetails(context, transaction, id, request)));
	}

	/** Upstream `GetDependentsWithMetadata`: every issue that depends on `id`, with its whole record. */
	public static function readDependents(beadsDir:String, id:String):StoreResult<Array<RelatedIssue>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlDependencyRows(context, transaction, id, Incoming),
			true));
	}

	public static function readDependentsFromSession(session:ServerSession, ctx:Context, id:String):StoreResult<Array<RelatedIssue>> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readSqlDependencyRows(context, transaction, id, Incoming)));
	}
}
