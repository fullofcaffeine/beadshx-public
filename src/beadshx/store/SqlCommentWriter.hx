package beadshx.store;

import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.NullTime;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;

/** Result of appending one comment inside a unit-of-work transaction. */
typedef CommentAddTxResult = {
	final comment:IssueComment;
	final existed:Bool;
	final isWisp:Bool;
}

/**
	Haxe-owned SQL implementation of `comments add` inside a unit-of-work transaction.

	Why: mirrors upstream `issueops.ValidateAddCommentRequest`,
	`issueops.ExecuteAddComment`, `issueops.AddIssueCommentInTx`,
	`issueops.NextLiveCommentTime`, and `issueops.InsertDerivedComment`
	(`internal/storage/issueops/commenter.go`, `comments.go`, `derivedid.go`) so
	`bdhx comments add` writes identical `comments`/`wisp_comments` rows,
	monotonically ordered whole-second UTC timestamps, content-derived UUIDv5
	IDs, idempotent same-content collapse, and selective Dolt commits
	(`bd: comment <id>`) as `bd-upstream`.

	What: runs purely over `UnitOfWorkTx` (no direct access to `Commit` or
	`Rollback`) and has no `cgo` build tag so both `go-sqlmock` and real
	embedded Dolt tests exercise the exact same SQL write body.
**/
@:goNative
final class SqlCommentWriter {
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final RFC3339_UTC_LAYOUT = "2006-01-02T15:04:05Z";
	static inline final ONE_SECOND_NANOS = 1000000000;

	/**
		Validates a comment write request matching upstream
		`issueops.ValidateAddCommentRequest`.

		Blankness is checked on a trimmed copy while leaving `text` verbatim so
		leading/trailing newlines on real content survive unchanged.
	**/
	public static function validateRequest(issueId:String, author:String, text:String):Null<String> {
		if (author == "")
			return "validation failed: add comment requires an author";
		if (issueId == "")
			return "validation failed: add comment requires an issue ID";
		if (goTrimSpace(text) == "")
			return "validation failed: comment text cannot be empty";
		return null;
	}

	/**
		Appends one structured comment to `issueId` inside `tx`:
		1. Validates non-empty author, issue ID, and non-blank text.
		2. Resolves plane (`wisps` vs `issues`) inside the transaction and fails
		   with `NotFound` if the anchor does not exist.
		3. Truncates the timestamp to whole UTC seconds (`DATETIME(0)`); when
		   `live` is true, advances past `MAX(created_at)` by 1 second if needed
		   to preserve insertion order under `(created_at ASC, id ASC)`.
		4. Existence-checks `(issue_id, author, text, created_at)` for idempotent
		   collapse, otherwise derives UUIDv5 ID via `DerivedRowId` and inserts.
		5. Marks `comments` (or `wisp_comments`, skipped by `DirtyTableTracker`)
		   dirty and returns `bd: comment <issueId>` when `commitNow` is true.
	**/
	public static function addCommentInTx(tx:UnitOfWorkTx, issueId:String, author:String, text:String, commitNow:Bool, ?nowOverride:Time,
			live:Bool = true):UnitOfWorkBodyOutcome<CommentAddTxResult> {
		final validationError = validateRequest(issueId, author, text);
		if (validationError != null)
			return TxAbort(ValidationFailed, validationError);

		final isWisp = switch resolveIssuePlane(tx, issueId) {
			case PlaneFound(wisp): wisp;
			case PlaneNotFound:
				return TxAbort(NotFound, 'not found: issue $issueId');
			case PlaneError(message):
				return TxAbort(StorageError, message);
		};

		final commentTable = isWisp ? "wisp_comments" : "comments";
		final oneSecond = TimePkg.duration(ONE_SECOND_NANOS);
		final baseTime = (nowOverride != null ? nowOverride : TimePkg.now()).utc().truncate(oneSecond);
		final createdAt = if (live) {
			switch nextLiveCommentTime(tx, commentTable, issueId, baseTime) {
				case NextTimeValue(value): value;
				case NextTimeError(message):
					return TxAbort(StorageError, message);
			}
		} else {
			baseTime;
		};

		final createdAtText = createdAt.utc().format(AUX_TIME_LAYOUT);
		final createdAtJson = createdAt.utc().format(RFC3339_UTC_LAYOUT);

		return switch insertDerivedComment(tx, commentTable, issueId, author, text, createdAtText) {
			case CommentInsertError(message):
				TxAbort(StorageError, message);
			case CommentInserted(commentId, existed):
				if (!existed)
					tx.markDirty(commentTable);
				final commitMessage = (commitNow && !existed) ? 'bd: comment $issueId' : "";
				TxCommit({
					comment: {
						id: commentId,
						issueId: issueId,
						author: author,
						text: text,
						createdAt: createdAtJson
					},
					existed: existed,
					isWisp: isWisp
				}, commitMessage);
		};
	}

	/**
		Persists one imported comment inside `tx`, mirroring upstream
		`issueops.PersistComments` (`internal/storage/issueops/create.go:781-848`):
		- Missing `createdAtText` stamps via `nextLiveCommentTime`.
		- Empty `commentId` uses `insertDerivedComment` (content-derived UUIDv5
		  collapsing onto an identical existing row).
		- Non-empty `commentId` preserves the incoming ID and deduplicates by
		  `(issue_id, author, created_at, text)`.
		Returns `Success(true)` when a new comment row was inserted.
	**/
	public static function persistImportCommentInTx(tx:UnitOfWorkTx, commentTable:String, issueId:String, commentId:String, author:String, text:String,
			createdAtText:Null<String>, now:Time):StoreResult<Bool> {
		final effectiveCreatedAt = if (createdAtText != null && createdAtText != "") {
			createdAtText;
		} else {
			final oneSecond = TimePkg.duration(ONE_SECOND_NANOS);
			final base = now.utc().truncate(oneSecond);
			switch nextLiveCommentTime(tx, commentTable, issueId, base) {
				case NextTimeValue(stamped): stamped.utc().format(AUX_TIME_LAYOUT);
				case NextTimeError(message): return Failure('failed to insert comment for $issueId: $message');
			}
		};

		if (commentId == "") {
			return switch insertDerivedComment(tx, commentTable, issueId, author, text, effectiveCreatedAt) {
				case CommentInsertError(message):
					Failure('failed to insert comment for $issueId: $message');
				case CommentInserted(_, existed):
					Success(!existed);
			};
		}

		final checkQuery = tx.queryNative('SELECT COUNT(*) FROM $commentTable WHERE issue_id = ? AND author = ? AND created_at = ? AND text = ?', issueId,
			author, effectiveCreatedAt, text);
		if (checkQuery.error != null)
			return Failure('failed to check comment existence for $issueId: ${checkQuery.error.text()}');
		final rows = checkQuery.rows;
		var existsCount = 0;
		if (rows.next()) {
			final cell = new beadshx.nativeextern.database.sql.NullInt64();
			final scanErr = rows.scanNative(cell);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('failed to check comment existence for $issueId: ${scanErr.text()}');
			}
			if (cell.valid) {
				final parsed = Std.parseInt(NativeIntegers.fromInt64(cell.value).wireValue());
				existsCount = parsed != null ? parsed : 0;
			}
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('failed to check comment existence for $issueId: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('failed to check comment existence for $issueId: ${closeErr.text()}');
		if (existsCount > 0)
			return Success(false);

		final inserted = tx.execNative('INSERT INTO $commentTable (id, issue_id, author, text, created_at) VALUES (?, ?, ?, ?, ?)', commentId, issueId,
			author, text, effectiveCreatedAt);
		if (inserted.error != null)
			return Failure('failed to insert comment for $issueId: ${inserted.error.text()}');
		return Success(true);
	}

	/** Resolves whether `issueId` lives in `wisps` or `issues` inside `tx`. */
	static function resolveIssuePlane(tx:UnitOfWorkTx, issueId:String):CommentPlaneLookup {
		// Check wisps first, matching upstream IsActiveWispInTx + resolveCommentPlaneInTx.
		final wispQuery = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", issueId);
		if (wispQuery.error != null) {
			if (!isTableNotExist(wispQuery.error))
				return PlaneError('check issue existence: ${wispQuery.error.text()}');
		} else {
			final rows = wispQuery.rows;
			final exists = rows.next();
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return PlaneError('check issue existence: ${rowErr.text()}');
			if (closeErr != null)
				return PlaneError('check issue existence: ${closeErr.text()}');
			if (exists)
				return PlaneFound(true);
		}

		final issueQuery = tx.queryNative("SELECT 1 FROM issues WHERE id = ? LIMIT 1", issueId);
		if (issueQuery.error != null)
			return PlaneError('check issue existence: ${issueQuery.error.text()}');
		final rows = issueQuery.rows;
		final exists = rows.next();
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return PlaneError('check issue existence: ${rowErr.text()}');
		if (closeErr != null)
			return PlaneError('check issue existence: ${closeErr.text()}');
		return exists ? PlaneFound(false) : PlaneNotFound;
	}

	/**
		Mirrors upstream `issueops.NextLiveCommentTime`: ensures every live
		comment on `issueId` receives a strictly increasing whole-second UTC
		`created_at` so `(created_at ASC, id ASC)` preserves insertion order.
	**/
	static function nextLiveCommentTime(tx:UnitOfWorkTx, commentTable:String, issueId:String, now:Time):NextTimeLookup {
		final queried = tx.queryNative('SELECT MAX(created_at) FROM $commentTable WHERE issue_id = ?', issueId);
		if (queried.error != null)
			return NextTimeError('read newest comment time from $commentTable: ${queried.error.text()}');
		final rows = queried.rows;
		final latest = new NullTime();
		if (rows.next()) {
			final scanErr = rows.scanNative(latest);
			if (scanErr != null) {
				rows.closeNative();
				return NextTimeError('read newest comment time from $commentTable: ${scanErr.text()}');
			}
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return NextTimeError('read newest comment time from $commentTable: ${rowErr.text()}');
		if (closeErr != null)
			return NextTimeError('read newest comment time from $commentTable: ${closeErr.text()}');
		if (!latest.valid)
			return NextTimeValue(now);
		final oneSecond = TimePkg.duration(ONE_SECOND_NANOS);
		final newest = latest.time.utc().truncate(oneSecond);
		if (newest.before(now))
			return NextTimeValue(now);
		return NextTimeValue(newest.add(oneSecond));
	}

	/**
		Mirrors upstream `issueops.InsertDerivedComment`: collapses onto an
		existing row with identical `(issue_id, author, text, created_at)`, or
		inserts under `DerivedRowId.newId(table, 0, digest)`.
	**/
	static function insertDerivedComment(tx:UnitOfWorkTx, commentTable:String, issueId:String, author:String, text:String,
			createdAtText:String):CommentInsertLookup {
		final scanSql = 'SELECT id FROM $commentTable WHERE issue_id = ? AND author = ? AND text = ? AND created_at = ? ORDER BY id LIMIT 1';
		final queried = tx.queryNative(scanSql, issueId, author, text, createdAtText);
		if (queried.error != null)
			return CommentInsertError('check comment existence in $commentTable: ${queried.error.text()}');
		final rows = queried.rows;
		var existingId:Null<String> = null;
		if (rows.next()) {
			final scanned = new NullString();
			final scanErr = rows.scanNative(scanned);
			if (scanErr != null) {
				rows.closeNative();
				return CommentInsertError('check comment existence in $commentTable: ${scanErr.text()}');
			}
			if (scanned.valid)
				existingId = scanned.string;
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return CommentInsertError('check comment existence in $commentTable: ${rowErr.text()}');
		if (closeErr != null)
			return CommentInsertError('check comment existence in $commentTable: ${closeErr.text()}');
		if (existingId != null)
			return CommentInserted(existingId, true);

		final digest = DerivedRowId.digest([issueId, author, text, createdAtText]);
		final id = DerivedRowId.newId(commentTable, 0, digest);
		final inserted = tx.execNative('INSERT INTO $commentTable (id, issue_id, author, text, created_at) VALUES (?, ?, ?, ?, ?)', id, issueId, author, text,
			createdAtText);
		if (inserted.error != null)
			return CommentInsertError('add comment to $commentTable: ${inserted.error.text()}');
		return CommentInserted(id, false);
	}
}

private enum CommentPlaneLookup {
	PlaneFound(isWisp:Bool);
	PlaneNotFound;
	PlaneError(message:String);
}

private enum NextTimeLookup {
	NextTimeValue(value:Time);
	NextTimeError(message:String);
}

private enum CommentInsertLookup {
	CommentInserted(id:String, existed:Bool);
	CommentInsertError(message:String);
}
