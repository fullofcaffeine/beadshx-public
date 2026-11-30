package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.Tx;

/**
	Upstream's summary statistics of the embedded store, in the caller's read
	transaction.

	Why: `bd status` and the empty page of the human `bd ready` view read them,
	and Dolt words a failed query after its SQL, so each query here is
	upstream's query.
	What: ScanIssueCountsInTx (internal/storage/issueops/statistics.go): the
	total and the open, in-progress, closed, deferred and pinned counts, with
	its `scan issue counts: ` words. With `countBlocked`, the blocked count of
	the embedded store's GetStatistics (internal/storage/embeddeddolt/statistics.go),
	whose error has no words of its own, and the ready count, the open count
	less the blocked one, never below zero. Without it, GetStatisticsNoBlocked:
	the blocked and ready counts are not available. The embedded store never
	sets the closable epics or the lead time, so both stay zero.
	How: each read follows `(*sql.Row).Scan`: the query's error, the row's,
	`sql.ErrNoRows` without a row, the scan's, and then the error of closing
	the rows.
**/
@:goNative
final class SqlStatisticsReader {
	/** Go's `sql.ErrNoRows` text. */
	static inline final NO_ROWS = "sql: no rows in result set";

	static inline final ISSUE_COUNTS = "SELECT COUNT(*) AS total, COALESCE(SUM(CASE WHEN status = 'open' THEN 1 ELSE 0 END), 0),"
		+ " COALESCE(SUM(CASE WHEN status = 'in_progress' THEN 1 ELSE 0 END), 0),"
		+ " COALESCE(SUM(CASE WHEN status = 'closed' THEN 1 ELSE 0 END), 0),"
		+ " COALESCE(SUM(CASE WHEN status = 'deferred' THEN 1 ELSE 0 END), 0),"
		+ " COALESCE(SUM(CASE WHEN pinned = 1 THEN 1 ELSE 0 END), 0) FROM issues";

	static inline final BLOCKED_COUNT = "SELECT COUNT(*) FROM issues WHERE is_blocked = 1 AND status <> 'closed' AND status <> 'pinned'";

	/** Upstream GetStatistics, or GetStatisticsNoBlocked when `countBlocked` is false, without the store's own words. */
	public static function readStatistics(context:Context, transaction:Tx, countBlocked:Bool):StoreResult<StatusSnapshot> {
		final queried = transaction.queryNativeContext(context, ISSUE_COUNTS);
		if (queried.error != null)
			return Failure('scan issue counts: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowError = rows.errNative();
			rows.closeNative();
			return Failure('scan issue counts: ${rowError != null ? rowError.text() : NO_ROWS}');
		}
		final total = go.NativePointer.of(0);
		final open = go.NativePointer.of(0);
		final inProgress = go.NativePointer.of(0);
		final closed = go.NativePointer.of(0);
		final deferred = go.NativePointer.of(0);
		final pinned = go.NativePointer.of(0);
		final scanError = rows.scanNative(total, open, inProgress, closed, deferred, pinned);
		final closeError = rows.closeNative();
		if (scanError != null)
			return Failure('scan issue counts: ${scanError.text()}');
		if (closeError != null)
			return Failure('scan issue counts: ${closeError.text()}');
		var blocked = 0;
		if (countBlocked)
			switch readBlockedCount(context, transaction) {
				case Failure(message):
					return Failure(message);
				case Success(value):
					blocked = value;
			}
		return Success({
			totalIssues: total.get(),
			openIssues: open.get(),
			inProgressIssues: inProgress.get(),
			closedIssues: closed.get(),
			blockedIssues: blocked,
			blockedAvailable: countBlocked,
			deferredIssues: deferred.get(),
			readyIssues: countBlocked && open.get() > blocked ? open.get() - blocked : 0,
			readyAvailable: countBlocked,
			pinnedIssues: pinned.get(),
			epicsEligibleForClosure: 0,
			averageLeadTime: 0
		});
	}

	/** The blocked count of the embedded store's GetStatistics: the error as it is. */
	static function readBlockedCount(context:Context, transaction:Tx):StoreResult<Int> {
		final queried = transaction.queryNativeContext(context, BLOCKED_COUNT);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowError = rows.errNative();
			rows.closeNative();
			return Failure(rowError != null ? rowError.text() : NO_ROWS);
		}
		final count = go.NativePointer.of(0);
		final scanError = rows.scanNative(count);
		final closeError = rows.closeNative();
		if (scanError != null)
			return Failure(scanError.text());
		if (closeError != null)
			return Failure(closeError.text());
		return Success(count.get());
	}
}
