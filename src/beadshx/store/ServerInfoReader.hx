package beadshx.store;

import beadshx.config.ConfigKeys.isKvPlaneKey;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.relation.DependencyRead.compareUtf8;
import beadshx.store.InfoSnapshot.ConfigEntry;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueListReader.IssueSearchFailure;
import beadshx.store.SqlIssueSearch.SearchedIssue;
import beadshx.store.SqlIssueSearch.SearchedIssues;

/**
	`bd info` on a direct Dolt SQL server workspace, owned by authored Haxe
	without calling `internal/beadshx/readonlyfacade` (`beadshx-93q9.6.8`).

	What: opens a live read-only `ServerSession`, then runs the exact same
	reads as `EmbeddedInfoReader` and upstream `cmd/bd/info.go` over the
	route-neutral SQL readers:
	- `SqlIssueSearch.searchIssues` with an empty filter for issue count and
	  `--schema` sample IDs;
	- `SqlCustomConfigReader.readSettings`, filtered by `!isKvPlaneKey` and
	  sorted in Go's UTF-8 byte order;
	- with `--schema`, `SqlCustomConfigReader.readLocalMetadata("bd_version")`
	  (`"unknown"` on error) and `SqlCustomConfigReader.readSetting("issue_prefix")`.
	Database path is `<abs(beadsDir)>/dolt` and mode is `"direct"`, matching
	upstream and the former native facade.
**/
@:goNative
final class ServerInfoReader {
	public static function read(beadsDir:String, includeSchema:Bool):StoreResult<InfoSnapshot> {
		return readOpened(ServerSession.open(beadsDir, true), beadsDir, "direct", includeSchema);
	}

	/** `bd info` on a proxied-server workspace (`cmd/bd/info_proxied_server.go`, `mode: "proxied-server"`). */
	public static function readProxied(beadsDir:String, databaseOverride:String, includeSchema:Bool):StoreResult<InfoSnapshot> {
		return readOpened(ProxiedSession.open(beadsDir, databaseOverride), beadsDir, "proxied-server", includeSchema);
	}

	static function readOpened(opened:ServerSessionOpen, beadsDir:String, mode:String, includeSchema:Bool):StoreResult<InfoSnapshot> {
		return switch opened {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _):
				final ctx = ContextPkg.background();
				final snapshot = try {
					readFromSession(session, ctx, beadsDir, mode, includeSchema);
				} catch (thrown:haxe.Exception) {
					session.close();
					throw thrown;
				}
				final closeFailures = session.close();
				final closeError = ServerSession.joinReadErrors(null, closeFailures);
				if (closeError != null)
					return switch snapshot {
						case Failure(message): Failure(message);
						case Success(_): Failure(closeError);
					};
				snapshot;
		};
	}

	static function readFromSession(session:ServerSession, ctx:beadshx.nativeextern.context.Context, beadsDir:String, mode:String,
			includeSchema:Bool):StoreResult<InfoSnapshot> {
		final searched = session.read(ctx,
			(context, transaction) -> searchedIssues(SqlIssueSearch.searchIssues(context, transaction, new IssueSearchFilter())));
		final issues = switch unwrapRead(searched) {
			case Failure(message): return Failure(message);
			case Success(found): found;
		};
		final settings = switch unwrapRead(session.read(ctx, SqlCustomConfigReader.readSettings)) {
			case Failure(message): return Failure(message);
			case Success(stored): settingsEnumeration(stored);
		};
		var schemaVersion = "";
		var issuePrefix = "";
		if (includeSchema) {
			schemaVersion = switch unwrapRead(session.read(ctx,
				(context, transaction) -> SqlCustomConfigReader.readLocalMetadata(context, transaction, "bd_version"))) {
				case Failure(_): "unknown";
				case Success(value): value;
			};
			issuePrefix = switch unwrapRead(session.read(ctx,
				(context, transaction) -> SqlCustomConfigReader.readSetting(context, transaction, "issue_prefix"))) {
				case Failure(_): "";
				case Success(value): value;
			};
		}
		// Upstream cmd/bd/main.go:1225-1232 sets dbPath = beadsDir for proxied-server
		// workspaces before FindDatabasePath runs, even if a local dolt/ directory exists.
		final rawDatabasePath = mode == "proxied-server" ? beadsDir : FilepathPkg.join(beadsDir, "dolt");
		final absolute = FilepathPkg.abs(rawDatabasePath);
		return Success({
			databasePath: absolute.value2 == null ? absolute.value1 : rawDatabasePath,
			mode: mode,
			issueCount: IntPresent(issues.length),
			config: settings,
			schemaVersion: schemaVersion,
			issuePrefix: issuePrefix,
			sampleIssueIds: [for (issue in issues.slice(0, 3)) issue.fields.id]
		});
	}

	static function unwrapRead<T>(read:ServerRead<StoreResult<T>>):StoreResult<T> {
		return switch read {
			case ServerReadNotStarted(message, cleanup):
				final joined = ServerSession.joinReadErrors(message, cleanup);
				Failure(joined == null ? message : joined);
			case ServerReadFinished(result, cleanup):
				final bodyError = switch result {
					case Failure(message): message;
					case Success(_): null;
				};
				final joined = ServerSession.joinReadErrors(bodyError, cleanup);
				if (joined != null) Failure(joined); else result;
		};
	}

	static function searchedIssues(searched:SearchedIssues):StoreResult<Array<SearchedIssue>> {
		return switch searched {
			case IssuesFound(found): Success(found);
			case IssuesNotSearched(SearchFailed(message, _)): Failure(message);
			case IssuesNotSearched(SearchRowCap(found, _, cap)): Failure('row cap: $found over $cap');
		};
	}

	static function settingsEnumeration(stored:Array<beadshx.config.ConfigKeys.ConfigSetting>):Array<ConfigEntry> {
		final settings = [
			for (setting in stored)
				if (!isKvPlaneKey(setting.key)) ({key: setting.key, value: setting.value} : ConfigEntry)
		];
		settings.sort((left, right) -> compareUtf8(left.key, right.key));
		return settings;
	}
}
