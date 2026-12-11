package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.store.CustomConfig.DatabaseCustomStatuses;
import beadshx.store.CustomConfig.DatabaseCustomTypes;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlIssueFilter.IssueListConfig;
import beadshx.store.SqlIssueFilter.IssueListConfigLayers;

/**
	Upstream `workapi.LoadStoreListConfig` over a direct Dolt SQL server
	session (`beadshx-93q9.6.9`).

	Loads custom statuses, custom types, and infra types using the same
	route-neutral SQL readers as `EmbeddedListConfig`, falling back to the
	layered config lists and defaults when any read fails.
**/
@:goNative
final class ServerListConfig {
	/** Loads the list configuration using a short-lived server session. */
	public static function load(beadsDir:String, layers:IssueListConfigLayers, emitWarningsOnReachable = false):IssueListConfig {
		return switch ServerSession.open(beadsDir, emitWarningsOnReachable) {
			case ServerSessionUnavailable(_, _):
				SqlIssueFilter.listConfig(NoStoredStatuses, UnreadableTypes, SqlIssueFilter.fallbackInfraTypes([], layers), layers);
			case ServerSessionOpened(session, _):
				final config = try {
					loadFromSession(session, ContextPkg.background(), layers);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				session.close();
				config;
		};
	}

	/** Loads the list configuration over an already-open server session. */
	public static function loadFromSession(session:ServerSession, ctx:Context, layers:IssueListConfigLayers):IssueListConfig {
		final statuses:DatabaseCustomStatuses = switch session.read(ctx, SqlCustomConfigReader.readCustomStatuses) {
			case ServerReadFinished(value, cleanup) if (cleanup.length == 0): value;
			case ServerReadFinished(_, _) | ServerReadNotStarted(_, _): NoStoredStatuses;
		};
		final types:DatabaseCustomTypes = switch session.read(ctx, SqlCustomConfigReader.readCustomTypes) {
			case ServerReadFinished(value, cleanup) if (cleanup.length == 0): value;
			case ServerReadFinished(_, _) | ServerReadNotStarted(_, _): UnreadableTypes;
		};
		final infraTypes = switch session.read(ctx, (context, transaction) -> SqlIssueFilter.loadInfraTypes(context, transaction, layers)) {
			case ServerReadFinished(value, cleanup) if (cleanup.length == 0): value;
			case ServerReadFinished(_, _) | ServerReadNotStarted(_, _): SqlIssueFilter.fallbackInfraTypes([], layers);
		};
		return SqlIssueFilter.listConfig(statuses, types, infraTypes, layers);
	}
}
