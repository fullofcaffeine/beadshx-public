package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.Rows;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.SqlIssueRow.SQL_READ_ISSUE;
import beadshx.store.SqlIssueRow.SQL_READ_WISP;
import beadshx.store.SqlIssueRow.SqlIssueNativeScanResult;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;

/**
	Direct Dolt SQL server exact issue-summary lookup, owned by authored Haxe
	without calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.10`).

	Probes the durable `issues` table and then the ephemeral `wisps` table in
	one read-only transaction, plus the pinned label query check, matching
	`EmbeddedIssueSummaryReader`.
**/
@:goNative
final class ServerIssueSummaryReader {
	public static function read(beadsDir:String, id:String):StoreResult<IssueLookup> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSummaryInTx(context, transaction, id), true));
	}

	public static function readFromSession(session:ServerSession, ctx:Context, id:String):StoreResult<IssueLookup> {
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readSummaryInTx(context, transaction, id)));
	}

	/** Issues win over wisps; a hard issue error never falls through. */
	static function readSummaryInTx(context:Context, transaction:Tx, id:String):StoreResult<IssueLookup> {
		return switch readTable(context, transaction, id, false) {
			case Success(IssueMissing): readTable(context, transaction, id, true);
			case other: other;
		};
	}

	static function readTable(context:Context, transaction:Tx, id:String, isWisp:Bool):StoreResult<IssueLookup> {
		final query = isWisp ? SQL_READ_WISP : SQL_READ_ISSUE;
		final queried = transaction.queryNativeContext(context, query, id);
		if (queried.error != null)
			return isTableNotExist(queried.error) ? Success(IssueMissing) : Failure('get issue: ${queried.error.text()}');
		return switch scanSummaryRows(queried.rows, id) {
			case Success(IssueFound(summary)):
				switch readLabels(context, transaction, id, isWisp) {
					case Failure(message): Failure('get issue labels: $message');
					case Success(_): Success(IssueFound(summary));
				};
			case other: other;
		};
	}

	static function scanSummaryRows(rows:Rows, id:String):StoreResult<IssueLookup> {
		if (!rows.next()) {
			final rowError = rows.errNative();
			rows.closeNative();
			if (rowError == null || isTableNotExist(rowError))
				return Success(IssueMissing);
			return Failure('get issue: ${rowError.text()}');
		}
		return switch scanSqlIssueFieldsNative(rows, id) {
			case SqlIssueScanFailure(error):
				rows.closeNative();
				isTableNotExist(error) ? Success(IssueMissing) : Failure('get issue: ${error.text()}');
			case SqlIssueDecodeFailure(message):
				rows.closeNative();
				Failure('get issue: $message');
			case SqlIssueScanned(fields):
				final closeError = rows.closeNative();
				if (closeError != null) isTableNotExist(closeError) ? Success(IssueMissing) : Failure('get issue: ${closeError.text()}'); else
					Success(IssueFound({
					id: fields.id,
					title: fields.title,
					status: GoReadonlyStore.parseIssueStatus(fields.status),
					priority: fields.priority,
					issueType: GoReadonlyStore.parseIssueType(fields.issueType)
				}));
		};
	}

	/** Labels are read for their pinned failure behavior even though summary hides them. */
	static function readLabels(context:Context, transaction:Tx, id:String, isWisp:Bool):StoreResult<Bool> {
		final table = isWisp ? "wisp_labels" : "labels";
		final queried = transaction.queryNativeContext(context, 'SELECT label FROM $table WHERE issue_id = ? ORDER BY label', id);
		if (queried.error != null)
			return Failure('get labels: ${queried.error.text()}');
		final rows = queried.rows;
		while (rows.next()) {
			final label = go.NativePointer.of("");
			final scanError = rows.scanNative(label);
			if (scanError != null) {
				rows.closeNative();
				return Failure('get labels: scan: ${scanError.text()}');
			}
		}
		final rowError = rows.errNative();
		rows.closeNative();
		return rowError == null ? Success(true) : Failure(rowError.text());
	}
}
