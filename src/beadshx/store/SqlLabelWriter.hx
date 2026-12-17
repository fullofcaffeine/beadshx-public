package beadshx.store;

import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.io.Bytes;

/** Result of applying a label-add patch inside one unit-of-work transaction. */
typedef LabelAddTxResult = {
	final changed:Bool;
	final isWisp:Bool;
	final addedLabels:Array<String>;
}

/** Result of applying a label-remove patch inside one unit-of-work transaction. */
typedef LabelRemoveTxResult = {
	final changed:Bool;
	final isWisp:Bool;
	final removedLabels:Array<String>;
}

/**
	Haxe-owned SQL implementation of `label add` inside a unit-of-work transaction.

	Why: mirrors upstream `issueops.ExecuteUpdate` -> `ApplyLabelPatch` ->
	`AddLabelInTx` + `InsertDerivedEvent` (`internal/storage/issueops/labels.go`,
	`aggregate.go`, `derivedid.go`) so `bdhx label add` produces the exact same
	`labels`/`wisp_labels`, `events`/`wisp_events`, deterministic UUIDv5 event
	IDs, and selective Dolt commit message (`bd: update <id>`) as `bd-upstream`.

	What: runs purely over `UnitOfWorkTx` (no direct access to `Commit` or
	`Rollback`) and has no `cgo` build tag so both `go-sqlmock` and real
	embedded Dolt tests exercise the exact same SQL write body.
**/
@:goNative
final class SqlLabelWriter {
	public static inline final MAX_LABEL_RUNES = 255;
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final EVENT_LABEL_ADDED = "label_added";
	static inline final EVENT_LABEL_REMOVED = "label_removed";

	/**
		Matches upstream `types.CheckFieldLen("label", value)`:
		counts UTF-8 runes (matching Go `utf8.RuneCountInString`), returning
		`field exceeds maximum length: label is <n> characters (max 255)` on overflow.
	**/
	public static function checkLabelLength(value:String):Null<String> {
		final count = utf8RuneCount(value);
		if (count > MAX_LABEL_RUNES)
			return 'field exceeds maximum length: label is $count characters (max $MAX_LABEL_RUNES)';
		return null;
	}

	/** Counts UTF-8 runes as Go's `unicode/utf8.RuneCountInString` does. */
	public static function utf8RuneCount(value:String):Int {
		final bytes = Bytes.ofString(value);
		final len = bytes.length;
		var index = 0;
		var count = 0;
		while (index < len) {
			final b0 = bytes.get(index);
			if (b0 < 0x80) {
				index += 1;
			} else if ((b0 & 0xe0) == 0xc0 && index + 1 < len && isUtf8Continuation(bytes.get(index + 1))) {
				final cp = ((b0 & 0x1f) << 6) | (bytes.get(index + 1) & 0x3f);
				index += cp >= 0x80 ? 2 : 1;
			} else if ((b0 & 0xf0) == 0xe0
				&& index + 2 < len
				&& isUtf8Continuation(bytes.get(index + 1))
				&& isUtf8Continuation(bytes.get(index + 2))) {
				final cp = ((b0 & 0x0f) << 12) | ((bytes.get(index + 1) & 0x3f) << 6) | (bytes.get(index + 2) & 0x3f);
				index += (cp >= 0x800 && !(cp >= 0xd800 && cp <= 0xdfff)) ? 3 : 1;
			} else if ((b0 & 0xf8) == 0xf0
				&& index + 3 < len
				&& isUtf8Continuation(bytes.get(index + 1))
				&& isUtf8Continuation(bytes.get(index + 2))
				&& isUtf8Continuation(bytes.get(index + 3))) {
				final cp = ((b0 & 0x07) << 18) | ((bytes.get(index + 1) & 0x3f) << 12) | ((bytes.get(index + 2) & 0x3f) << 6) | (bytes.get(index + 3) & 0x3f);
				index += (cp >= 0x10000 && cp <= 0x10ffff) ? 4 : 1;
			} else {
				// Invalid UTF-8 byte counts as one replacement rune, matching Go utf8.RuneCountInString.
				index += 1;
			}
			count += 1;
		}
		return count;
	}

	static inline function isUtf8Continuation(byte:Int):Bool {
		return (byte & 0xc0) == 0x80;
	}

	/**
		Applies an additive label patch to `issueId` inside `tx`:
		1. Rejects over-length labels before any write.
		2. Resolves plane (`wisps` vs `issues`) inside the transaction.
		3. Computes the sorted set difference against existing labels (idempotent no-op if unchanged).
		4. Inserts each new label with `INSERT IGNORE` and records its deterministic
		   UUIDv5 `label_added` audit event in `events` or `wisp_events`.
		5. Marks the touched label and event tables dirty for selective Dolt staging.
	**/
	public static function addLabelsInTx(tx:UnitOfWorkTx, issueId:String, labels:Array<String>, actor:String, commitNow:Bool,
			?createdAtOverride:String):UnitOfWorkBodyOutcome<LabelAddTxResult> {
		if (issueId == "" || actor == "")
			return TxAbort(ValidationFailed, "update requires actor and issue ID");

		final candidateLabels = new Map<String, Bool>();
		for (label in labels) {
			if (label == "")
				continue;
			final lengthError = checkLabelLength(label);
			if (lengthError != null)
				return TxAbort(ValidationFailed, lengthError);
			candidateLabels.set(label, true);
		}

		final plane = resolveIssuePlane(tx, issueId);
		final isWisp = switch plane {
			case PlaneFound(wisp): wisp;
			case PlaneNotFound:
				return TxAbort(NotFound, 'not found: issue $issueId');
			case PlaneError(message):
				return TxAbort(StorageError, message);
		};

		final labelTable = isWisp ? "wisp_labels" : "labels";
		final eventTable = isWisp ? "wisp_events" : "events";

		final existing = switch readExistingLabels(tx, labelTable, issueId) {
			case ExistingLabels(set): set;
			case ExistingLabelsError(message):
				return TxAbort(StorageError, message);
		};

		final toAdd = new Array<String>();
		for (label in candidateLabels.keys())
			if (!existing.exists(label))
				toAdd.push(label);
		toAdd.sort((left, right) -> left < right ? -1 : left == right ? 0 : 1);

		if (toAdd.length == 0)
			return TxCommit({changed: false, isWisp: isWisp, addedLabels: []}, "");

		final createdAt = (createdAtOverride != null && createdAtOverride != "") ? createdAtOverride : TimePkg.now().utc().format(AUX_TIME_LAYOUT);

		for (label in toAdd) {
			final inserted = tx.execNative('INSERT IGNORE INTO $labelTable (issue_id, label) VALUES (?, ?)', issueId, label);
			if (inserted.error != null)
				return TxAbort(StorageError, 'add label: ${inserted.error.text()}');

			final eventErr = insertLabelEvent(tx, eventTable, isWisp, issueId, EVENT_LABEL_ADDED, actor, 'Added label: $label', createdAt);
			if (eventErr != null)
				return TxAbort(StorageError, 'add label: record event: $eventErr');
		}

		tx.markDirty(labelTable);
		tx.markDirty(eventTable);
		final commitMessage = commitNow ? 'bd: update $issueId' : "";
		return TxCommit({changed: true, isWisp: isWisp, addedLabels: toAdd}, commitMessage);
	}

	/**
		Applies a subtractive label patch to `issueId` inside `tx`:
		1. Resolves plane (`wisps` vs `issues`) inside the transaction.
		2. Computes the sorted intersection with existing labels (idempotent no-op if absent).
		3. Deletes each present label and records its deterministic UUIDv5
		   `label_removed` audit event in `events` or `wisp_events`.
		4. Marks the touched label and event tables dirty for selective Dolt staging.
	**/
	public static function removeLabelsInTx(tx:UnitOfWorkTx, issueId:String, labels:Array<String>, actor:String, commitNow:Bool,
			?createdAtOverride:String):UnitOfWorkBodyOutcome<LabelRemoveTxResult> {
		if (issueId == "" || actor == "")
			return TxAbort(ValidationFailed, "update requires actor and issue ID");

		final candidateLabels = new Map<String, Bool>();
		for (label in labels) {
			if (label == "")
				continue;
			candidateLabels.set(label, true);
		}

		final plane = resolveIssuePlane(tx, issueId);
		final isWisp = switch plane {
			case PlaneFound(wisp): wisp;
			case PlaneNotFound:
				return TxAbort(NotFound, 'not found: issue $issueId');
			case PlaneError(message):
				return TxAbort(StorageError, message);
		};

		final labelTable = isWisp ? "wisp_labels" : "labels";
		final eventTable = isWisp ? "wisp_events" : "events";

		final existing = switch readExistingLabels(tx, labelTable, issueId) {
			case ExistingLabels(set): set;
			case ExistingLabelsError(message):
				return TxAbort(StorageError, message);
		};

		final toRemove = new Array<String>();
		for (label in candidateLabels.keys())
			if (existing.exists(label))
				toRemove.push(label);
		toRemove.sort((left, right) -> left < right ? -1 : left == right ? 0 : 1);

		if (toRemove.length == 0)
			return TxCommit({changed: false, isWisp: isWisp, removedLabels: []}, "");

		final createdAt = (createdAtOverride != null && createdAtOverride != "") ? createdAtOverride : TimePkg.now().utc().format(AUX_TIME_LAYOUT);

		for (label in toRemove) {
			final deleted = tx.execNative('DELETE FROM $labelTable WHERE issue_id = ? AND label = ?', issueId, label);
			if (deleted.error != null)
				return TxAbort(StorageError, 'remove label: ${deleted.error.text()}');

			final eventErr = insertLabelEvent(tx, eventTable, isWisp, issueId, EVENT_LABEL_REMOVED, actor, 'Removed label: $label', createdAt);
			if (eventErr != null)
				return TxAbort(StorageError, 'remove label: record event: $eventErr');
		}

		tx.markDirty(labelTable);
		tx.markDirty(eventTable);
		final commitMessage = commitNow ? 'bd: update $issueId' : "";
		return TxCommit({changed: true, isWisp: isWisp, removedLabels: toRemove}, commitMessage);
	}

	static function resolveIssuePlane(tx:UnitOfWorkTx, issueId:String):PlaneLookup {
		// Check wisps first, matching upstream operationIssue / IsActiveWispInTx.
		final wispQuery = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", issueId);
		if (wispQuery.error != null) {
			if (!isTableNotExist(wispQuery.error))
				return PlaneError('read wisp $issueId: ${wispQuery.error.text()}');
		} else {
			final rows = wispQuery.rows;
			final exists = rows.next();
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return PlaneError('read wisp $issueId: ${rowErr.text()}');
			if (closeErr != null)
				return PlaneError('read wisp $issueId: ${closeErr.text()}');
			if (exists)
				return PlaneFound(true);
		}

		final issueQuery = tx.queryNative("SELECT 1 FROM issues WHERE id = ? LIMIT 1", issueId);
		if (issueQuery.error != null)
			return PlaneError('read issue $issueId: ${issueQuery.error.text()}');
		final rows = issueQuery.rows;
		final exists = rows.next();
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return PlaneError('read issue $issueId: ${rowErr.text()}');
		if (closeErr != null)
			return PlaneError('read issue $issueId: ${closeErr.text()}');
		return exists ? PlaneFound(false) : PlaneNotFound;
	}

	static function readExistingLabels(tx:UnitOfWorkTx, labelTable:String, issueId:String):ExistingLabelsLookup {
		final queried = tx.queryNative('SELECT label FROM $labelTable WHERE issue_id = ? ORDER BY label', issueId);
		if (queried.error != null)
			return ExistingLabelsError('get labels: ${queried.error.text()}');
		final rows = queried.rows;
		final set = new Map<String, Bool>();
		while (rows.next()) {
			final label = new NullString();
			final scanErr = rows.scanNative(label);
			if (scanErr != null) {
				rows.closeNative();
				return ExistingLabelsError('get labels: scan: ${scanErr.text()}');
			}
			if (label.valid)
				set.set(label.string, true);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return ExistingLabelsError('get labels: ${rowErr.text()}');
		if (closeErr != null)
			return ExistingLabelsError('get labels: ${closeErr.text()}');
		return ExistingLabels(set);
	}

	/**
		Records a deterministic UUIDv5 audit event in `events` or `wisp_events`
		inside `tx`, matching `issueops.InsertDerivedEvent`. Shared by label and
		dependency writers so every auxiliary history row uses the exact same
		ordinal collision scan and null/empty `old_value`/`new_value` encoding.
	**/
	public static function insertDerivedAuditEvent(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, eventType:String, actor:String,
			comment:String, createdAt:String):Null<String> {
		return insertLabelEvent(tx, eventTable, isWisp, issueId, eventType, actor, comment, createdAt);
	}

	static function insertLabelEvent(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, eventType:String, actor:String, comment:String,
			createdAt:String):Null<String> {
		final oldVal:Null<String> = isWisp ? "" : null;
		final newVal:Null<String> = isWisp ? "" : null;
		final digest = DerivedRowId.digest([issueId, eventType, actor, oldVal, newVal, comment, createdAt]);

		final scanSql = isWisp ? 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = \'\' AND new_value = \'\' AND comment = ? AND created_at = ?' : 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value IS NULL AND new_value IS NULL AND comment = ? AND created_at = ?';
		final queried = tx.queryNative(scanSql, issueId, eventType, actor, comment, createdAt);
		if (queried.error != null)
			return 'scan same-content events in $eventTable: ${queried.error.text()}';

		final rows = queried.rows;
		final taken = new Map<String, Bool>();
		while (rows.next()) {
			final existingId = new NullString();
			final scanErr = rows.scanNative(existingId);
			if (scanErr != null) {
				rows.closeNative();
				return 'scan same-content events in $eventTable: ${scanErr.text()}';
			}
			if (existingId.valid)
				taken.set(existingId.string, true);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'scan same-content events in $eventTable: ${rowErr.text()}';
		if (closeErr != null)
			return 'scan same-content events in $eventTable: ${closeErr.text()}';

		final id = DerivedRowId.firstFree(eventTable, digest, taken);
		final insertSql = isWisp ? 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, \'\', \'\', ?, ?)' : 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, NULL, NULL, ?, ?)';
		final inserted = tx.execNative(insertSql, id, issueId, eventType, actor, comment, createdAt);
		if (inserted.error != null)
			return 'record event in $eventTable: ${inserted.error.text()}';
		return null;
	}
}

private enum PlaneLookup {
	PlaneFound(isWisp:Bool);
	PlaneNotFound;
	PlaneError(message:String);
}

private enum ExistingLabelsLookup {
	ExistingLabels(set:Map<String, Bool>);
	ExistingLabelsError(message:String);
}
