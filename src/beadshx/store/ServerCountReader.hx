package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.relation.DependencyRead.compareUtf8;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlIssueFilter.IssueListConfigLayers;

/**
	Direct Dolt SQL server `bd count` reads, owned by authored Haxe without
	calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.9`).

	Loads infra types via `ServerListConfig` when `--include-infra` is set,
	computes grouped counts (sorted in UTF-8 byte order) when grouped, and
	returns the scalar total from `SqlIssueCountReader`, matching
	`EmbeddedCountReader`.
**/
@:goNative
final class ServerCountReader {
	public static function read(beadsDir:String, request:CountRequest, group:CountGroup, layers:IssueListConfigLayers):StoreResult<CountResult> {
		return switch ServerSession.open(beadsDir, true) {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _):
				final ctx = ContextPkg.background();
				final outcome = try {
					readFromSession(session, ctx, request, group, layers);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final closeError = ServerSession.joinReadErrors(null, closeFailures);
				if (closeError != null)
					return switch outcome {
						case Failure(_): outcome;
						case Success(_): Failure(closeError);
					};
				outcome;
		};
	}

	public static function readFromSession(session:ServerSession, ctx:Context, request:CountRequest, group:CountGroup,
			layers:IssueListConfigLayers):StoreResult<CountResult> {
		final infraTypes = request.includeInfra ? ServerListConfig.loadFromSession(session, ctx, layers).infraTypes : [];
		final filter = switch SqlIssueCountReader.buildCountFilter(request, infraTypes) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		final buckets = new Array<CountBucket>();
		if (!group.match(Ungrouped)) {
			final counts = switch ServerSession.unwrapRead(session.read(ctx,
				(context, transaction) -> SqlIssueCountReader.countIssuesByGroup(context, transaction, filter, group))) {
				case Failure(message): return Failure(message);
				case Success(value): value;
			};
			final keys = counts.keys.copy();
			keys.sort(compareUtf8);
			for (key in keys)
				buckets.push({group: key, count: NativeIntegers.fromInt(counts.count(key))});
		}
		return switch ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> SqlIssueCountReader.countIssues(context, transaction, filter))) {
			case Failure(message): Failure(message);
			case Success(total): Success({total: NativeIntegers.fromInt(total), groups: buckets});
		};
	}
}
