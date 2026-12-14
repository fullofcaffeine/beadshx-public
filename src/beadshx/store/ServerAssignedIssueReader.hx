package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.Tx;

/**
	Direct Dolt SQL server assigned-issue lookup, owned by authored Haxe
	without calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.10`).

	Reads the first store-ordered issue assigned to one actor in one status,
	matching `EmbeddedAssignedIssueReader`.
**/
@:goNative
final class ServerAssignedIssueReader {
	static final READ_ASSIGNED = "SELECT id FROM ("
		+ "SELECT id, priority, created_at FROM issues WHERE assignee = ? AND status = ? "
		+ "UNION ALL SELECT id, priority, created_at FROM wisps WHERE assignee = ? AND status = ?"
		+ ") assigned ORDER BY priority ASC, created_at DESC, id ASC LIMIT 1";

	public static function read(beadsDir:String, actor:String, status:String):StoreResult<String> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readAssigned(context, transaction, actor, status), true));
	}

	public static function readFromSession(session:ServerSession, ctx:Context, actor:String, status:String):StoreResult<String> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readAssigned(context, transaction, actor, status)));
	}

	static function readAssigned(context:Context, transaction:Tx, actor:String, status:String):StoreResult<String> {
		final queried = transaction.queryContext(context, READ_ASSIGNED, actor, status, actor, status);
		if (queried.value2 != null)
			return Failure('read assigned issue: ${queried.value2.toString()}');

		final rows = queried.value1;
		var found = "";
		var scanFailure:Null<String> = null;
		if (rows.next()) {
			final id = new NullString();
			final scanError = rows.scan(id);
			if (scanError != null)
				scanFailure = 'scan assigned issue: ${scanError.toString()}';
			else if (!id.valid)
				scanFailure = "scan assigned issue: id is null";
			else
				found = id.string;
		}
		final rowError = rows.err();
		final closeRowsError = rows.close();
		if (rowError != null)
			return Failure('finish assigned issue: ${rowError.toString()}');
		if (closeRowsError != null)
			return Failure('close assigned issue: ${closeRowsError.toString()}');
		return scanFailure == null ? Success(found) : Failure(scanFailure);
	}
}
