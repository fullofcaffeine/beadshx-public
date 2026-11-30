package beadshx.store;

import beadshx.config.ConfigKeys.isKvPlaneKey;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.relation.DependencyRead.compareUtf8;
import beadshx.store.EmbeddedSession.EmbeddedRead;
import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.InfoSnapshot.ConfigEntry;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;
import beadshx.store.SqlIssueSearch.SearchedIssue;

/**
	Own the store opens and read transactions of `bd info`; the information is authored Haxe.

	What: upstream's pre-run store open, then the store calls of infoCmd
	(cmd/bd/info.go:66-96), each of whose failures upstream ignores:
	- SearchIssues with an empty filter. Its issue count needs the whole
	  call to succeed; --schema's sample IDs and detected prefix take the
	  issues that its body read, also when only a release step failed;
	- GetAllConfig, filtered as workapi.FilterSettingsEnumeration filters it
	  (no `kv.` key), in Go's byte order of the keys;
	- with --schema, GetLocalMetadata of `bd_version`, `unknown` when the
	  call fails, and GetConfig of `issue_prefix`, whose value counts when
	  its body read it, also after a failed release step.
	The database path is the absolute `<beadsDir>/embeddeddolt` and the mode
	`direct`, as the native facade gave them.
	How: one embedded session for each store call, as upstream opens the
	store again for each one; the first open checks the schema.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedInfoReader {
	static final WORDING = EmbeddedReadWording.forNoun("info", false);

	public static function read(beadsDir:String, databaseName:String, includeSchema:Bool):InfoSnapshot {
		EmbeddedSession.openForCommand(beadsDir, databaseName);
		final searched = EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> EmbeddedStatusReader.searchedIssues(SqlIssueSearch.searchIssues(context, transaction, new IssueSearchFilter())));
		final issues = bodyValue(searched, []);
		final settings = switch WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName, SqlCustomConfigReader.readSettings)) {
			case Failure(_): [];
			case Success(stored): settingsEnumeration(stored);
		};
		var schemaVersion = "";
		var issuePrefix = "";
		if (includeSchema) {
			schemaVersion = switch WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName,
				(context, transaction) -> SqlCustomConfigReader.readLocalMetadata(context, transaction, "bd_version"))) {
				case Failure(_): "unknown";
				case Success(value): value;
			};
			issuePrefix = bodyValue(EmbeddedSession.withRead(beadsDir, databaseName,
				(context, transaction) -> SqlCustomConfigReader.readSetting(context, transaction, "issue_prefix")),
				"");
		}
		final embeddedPath = FilepathPkg.join(beadsDir, "embeddeddolt");
		final absolute = FilepathPkg.abs(embeddedPath);
		return {
			databasePath: absolute.value2 == null ? absolute.value1 : embeddedPath,
			mode: "direct",
			issueCount: switch WORDING.joinedResult(searched) {
				case Failure(_): IntAbsent;
				case Success(found): IntPresent(found.length);
			},
			config: settings,
			schemaVersion: schemaVersion,
			issuePrefix: issuePrefix,
			sampleIssueIds: [for (issue in issues.slice(0, 3)) issue.fields.id]
		};
	}

	/** What the body of a store call read, also when only a release step failed after it, as upstream's closures keep it; or `empty`. */
	static function bodyValue<T>(read:EmbeddedRead<StoreResult<T>>, empty:T):T {
		return switch read {
			case EmbeddedReadFinished(Success(value), _): value;
			case EmbeddedReadFinished(Failure(_), _) | EmbeddedReadNotStarted(_, _, _): empty;
		};
	}

	/** Upstream workapi.FilterSettingsEnumeration, with the keys in the byte order that Go's JSON encoder writes. */
	static function settingsEnumeration(stored:Array<beadshx.config.ConfigKeys.ConfigSetting>):Array<ConfigEntry> {
		final settings = [
			for (setting in stored)
				if (!isKvPlaneKey(setting.key)) ({key: setting.key, value: setting.value} : ConfigEntry)
		];
		settings.sort((left, right) -> compareUtf8(left.key, right.key));
		return settings;
	}
}
