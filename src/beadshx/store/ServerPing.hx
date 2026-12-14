package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueSearch.SearchedIssues;

/**
	`bd ping` on a direct Dolt SQL server workspace, owned by authored Haxe
	without touching `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.7`).

	What: opens a live read-only `ServerSession`, records `storeMs`, runs the
	same trivial query as upstream (`SearchIssues(ctx, "", IssueFilter{Limit: 1})`
	through the route-neutral `SqlIssueSearch`), closes the session cleanly, and
	returns `PingAnswered` or `PingFailed` with whole-millisecond timings.
**/
@:goNative
final class ServerPing {
	public static function check(beadsDir:String):StoreResult<PingOutcome> {
		final start = TimePkg.now();
		return checkOpened(start, ServerSession.open(beadsDir, true), searchOneIssue);
	}

	/** `bd ping` on a proxied-server workspace (`cmd/bd/ping_proxied_server.go`: `SELECT 1`). */
	public static function checkProxied(beadsDir:String, databaseOverride:String):StoreResult<PingOutcome> {
		final start = TimePkg.now();
		return checkOpened(start, ProxiedSession.open(beadsDir, databaseOverride), selectOne);
	}

	static function checkOpened(start:Time, opened:ServerSessionOpen, probe:(Context, Tx) -> StoreResult<Bool>):StoreResult<PingOutcome> {
		return switch opened {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _):
				final storeMs = elapsedMilliseconds(start);
				final read = try {
					session.read(ContextPkg.background(), probe);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final totalMs = elapsedMilliseconds(start);
				switch read {
					case ServerReadNotStarted(message, cleanup):
						final detail = ServerSession.joinReadErrors(message, cleanup.concat(closeFailures));
						Success(PingFailed('query failed: ${detail}', totalMs));
					case ServerReadFinished(searched, cleanup):
						final bodyFailure = switch searched {
							case Failure(message): message;
							case Success(_): null;
						};
						final failure = ServerSession.joinReadErrors(bodyFailure, cleanup.concat(closeFailures));
						Success(failure != null ? PingFailed('query failed: ${failure}', totalMs) : PingAnswered({
							resolveMs: 0,
							storeMs: storeMs,
							queryMs: totalMs - storeMs,
							totalMs: totalMs
						}));
				}
		};
	}

	/** Upstream `runPingProxiedServer`: `SELECT 1`. */
	static function selectOne(context:Context, transaction:Tx):StoreResult<Bool> {
		final queried = transaction.queryNativeContext(context, "SELECT 1");
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		while (rows.next()) {}
		final rowErr = rows.errNative();
		rows.closeNative();
		return rowErr != null ? Failure(rowErr.text()) : Success(true);
	}

	/** Upstream `SearchIssues(ctx, "", IssueFilter{Limit: 1})`. */
	static function searchOneIssue(context:Context, transaction:Tx):StoreResult<Bool> {
		final filter = new IssueSearchFilter();
		filter.limit = 1;
		return switch SqlIssueSearch.searchIssues(context, transaction, filter) {
			case IssuesFound(_): Success(true);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		};
	}

	static function elapsedMilliseconds(start:Time):Int {
		return Std.int(-TimePkg.until(start).seconds() * 1000);
	}
}
