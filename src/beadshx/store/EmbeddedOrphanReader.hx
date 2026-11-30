package beadshx.store;

import beadshx.store.EmbeddedSession.EmbeddedRead;
import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.SqlIssueFilter.IssueSearchFilter;

/**
	Own the read transactions of `bd orphans`; the commit matching is authored Haxe.

	What: the store calls of doctor.FindOrphanedIssues through
	doltStoreProvider (cmd/bd/orphans.go:135-173, cmd/bd/doctor/git.go:
	876-883), which upstream makes after the pre-run's store open and its git
	repository check: GetIssuePrefix's GetConfig of `issue_prefix` when no
	`issue-prefix` setting names a prefix, then GetOpenIssues' two
	SearchIssues, the open issues and then the in-progress ones, each with the
	`--label` and `--label-any` labels. The searches run under `deadline`,
	the deadline of upstream's git commands, which FindOrphanedIssues passes
	to GetOpenIssues; GetIssuePrefix reads with the background context. A
	failed prefix read counts as no stored prefix, which the caller reads as
	`bd`. A failed search, also one that the deadline stops, ends the scan
	with `getting open issues: `, before the next search.
	How: one embedded session for each store call, as upstream opens the
	store again for each one. The caller made the pre-run's open, which
	checked the schema.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedOrphanReader {
	static final WORDING = EmbeddedReadWording.forNoun("orphans", false);

	public static function read(beadsDir:String, databaseName:String, request:IssueListRequest, readsStoredPrefix:Bool,
			deadline:beadshx.nativeextern.context.Context):StoreResult<OrphanCandidateScan> {
		final prefix = readsStoredPrefix ? storedPrefix(EmbeddedSession.withRead(beadsDir, databaseName,
			(context, transaction) -> SqlCustomConfigReader.readSetting(context, transaction, "issue_prefix"))) : "";
		final candidates = new Array<OrphanCandidate>();
		for (status in ["open", "in_progress"]) {
			final filter = new IssueSearchFilter();
			filter.status = status;
			filter.labels = request.labels;
			filter.labelsAny = request.labelsAny;
			switch WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName,
				(context, transaction) -> EmbeddedStatusReader.searchedIssues(SqlIssueSearch.searchIssues(context, transaction, filter)), deadline)) {
				case Failure(message):
					return Failure('getting open issues: $message');
				case Success(issues):
					for (issue in issues)
						candidates.push({id: issue.fields.id, title: issue.fields.title, status: issue.fields.status});
			}
		}
		return Success({prefix: prefix, candidates: candidates});
	}

	/** Upstream GetIssuePrefix's stored half: the value, or "" when the call failed, also in a release step. */
	static function storedPrefix(read:EmbeddedRead<StoreResult<String>>):String {
		return switch WORDING.joinedResult(read) {
			case Success(value): value;
			case Failure(_): "";
		};
	}
}
