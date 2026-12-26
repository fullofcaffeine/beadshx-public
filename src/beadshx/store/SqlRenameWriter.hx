package beadshx.store;

import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.NullTime;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.errors.Errors.ErrorMatch;
import beadshx.nativeextern.mysql.MySqlError;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.RenameRules.RenameJournalEdge;
import beadshx.store.RenameRules.RenameTextFields;
import beadshx.store.SqlIssueRow.SQL_READ_ISSUE;
import beadshx.store.SqlIssueRow.SQL_READ_WISP;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.SqlIssueRow.SqlIssueNativeScanResult;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.SqlWriteBoundary.SqlResult;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.Json;

private typedef DependencyReplacementRow = {
	final issueId:String;
	final issueTarget:Null<String>;
	final wispTarget:Null<String>;
	final externalTarget:Null<String>;
	final depType:String;
	final createdAt:Null<String>;
	final createdBy:Null<String>;
	final metadata:Null<String>;
	final threadId:Null<String>;
}

private typedef DependencyRekeyEntry = {
	final oldRowId:String;
	final newRowId:String;
}

private enum WispPresenceLookup {
	WispPresent(flag:Bool);
	WispLookupError(message:String);
}

private enum JournalEdgesLookup {
	JournalEdgesFound(edges:Array<RenameJournalEdge>);
	JournalEdgesError(message:String);
}

private enum JournalSnapshotLookup {
	SnapshotFound(json:String);
	SnapshotMissing;
	SnapshotError(message:String);
}

private enum JournalSeqLookup {
	SeqAllocated(seq:go.NativeInt64);
	SeqError(message:String);
}

private enum TargetReplaceOutcome {
	TargetReplaced(touched:Bool);
	TargetReplaceError(message:String);
}

/**
	Haxe-owned SQL implementation of `UpdateIssueIDInTx` (`internal/storage/issueops/bulk_ops.go`,
	`dependencies.go`, `journal.go`, `journal_dependencies.go`) for `bd rename` and
	`bd rename-prefix`.

	Why: executes issue and wisp ID renames, dependency target retargeting and
	deterministic UUIDv5 PK rekeying, live lease rewrites, derived `renamed`
	audit events, and optional durable `bd_events_journal` replay atomically
	over `UnitOfWorkTx` without adding new methods to `EmbeddedWritePort`.
**/
@:goNative
final class SqlRenameWriter {
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final DEP_TARGET_EXPR = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";
	static inline final EVENT_RENAMED = "renamed";

	/**
		Renames `oldId` to `newId` inside `tx`, updating the issue (or wisp) row
		and text fields, dependency target/source rows with deterministic PKs,
		leases, `renamed` audit events, and optional `bd_events_journal` replay.
		Commits SQL with an empty Dolt commit message so the caller flushes one
		auto-commit via `EmbeddedWriteAccess.finishAutoCommitPending`.
	**/
	public static function updateIssueIdInTx(tx:UnitOfWorkTx, oldId:String, newId:String, fields:RenameTextFields, actor:String, journalEnabled:Bool,
			?nowOverride:Time):UnitOfWorkBodyOutcome<Bool> {
		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowSql = now.format(AUX_TIME_LAYOUT);

		var renameEdges = new Array<RenameJournalEdge>();
		if (journalEnabled) {
			switch captureDependencyEdgesForIssueInTx(tx, oldId) {
				case JournalEdgesFound(edges):
					renameEdges = edges;
				case JournalEdgesError(message):
					return TxAbort(StorageError, 'capture dependency edges for rename $oldId -> $newId: $message');
			}
		}

		final isWisp = switch isActiveWispInTx(tx, oldId) {
			case WispPresent(flag): flag;
			case WispLookupError(message):
				return TxAbort(StorageError, message);
		};

		if (isWisp) {
			final err = updateWispIdInTx(tx, oldId, newId, fields, actor, nowSql);
			if (err != null)
				return TxAbort(err.kind, err.message);
		} else {
			final err = updateDurableIssueIdInTx(tx, oldId, newId, fields, actor, nowSql);
			if (err != null)
				return TxAbort(err.kind, err.message);
		}

		if (journalEnabled) {
			final journalErr = recordRenameInJournalInTx(tx, oldId, newId, renameEdges, nowSql);
			if (journalErr != null)
				return TxAbort(StorageError, journalErr);
		}

		return TxCommit(true, "");
	}

	static function updateDurableIssueIdInTx(tx:UnitOfWorkTx, oldId:String, newId:String, fields:RenameTextFields, actor:String,
			nowSql:String):Null<{kind:UnitOfWorkFailureKind, message:String}> {
		final upd = tx.execNative("UPDATE issues SET id = ?, title = ?, description = ?, design = ?, acceptance_criteria = ?, notes = ?, updated_at = ? WHERE id = ?",
			newId,
			fields.title, fields.description, fields.design, fields.acceptanceCriteria, fields.notes, nowSql, oldId);
		if (upd.error != null)
			return {kind: StorageError, message: 'update issue ID: ${upd.error.text()}'};
		if (rowsAffectedInt(upd.result) == 0)
			return {kind: NotFound, message: 'issue not found: $oldId'};

		final depErr = updateIssueIdInDependenciesInTx(tx, oldId, newId);
		if (depErr != null)
			return {kind: StorageError, message: depErr};

		final leaseUpd = tx.execNative("UPDATE leases SET issue_id = ? WHERE issue_id = ?", newId, oldId);
		if (leaseUpd.error != null && !isTableNotExist(leaseUpd.error))
			return {kind: StorageError, message: 'rename lease row: ${leaseUpd.error.text()}'};

		final eventErr = insertDerivedRenameEventInTx(tx, "events", false, newId, actor, oldId, newId, nowSql);
		if (eventErr != null)
			return {kind: StorageError, message: eventErr};

		tx.markDirty("issues");
		tx.markDirty("dependencies");
		tx.markDirty("events");
		return null;
	}

	static function updateWispIdInTx(tx:UnitOfWorkTx, oldId:String, newId:String, fields:RenameTextFields, actor:String,
			nowSql:String):Null<{kind:UnitOfWorkFailureKind, message:String}> {
		final upd = tx.execNative("UPDATE wisps SET id = ?, title = ?, description = ?, design = ?, acceptance_criteria = ?, notes = ?, updated_at = ? WHERE id = ?",
			newId,
			fields.title, fields.description, fields.design, fields.acceptanceCriteria, fields.notes, nowSql, oldId);
		if (upd.error != null)
			return {kind: StorageError, message: 'update wisp ID: ${upd.error.text()}'};
		if (rowsAffectedInt(upd.result) == 0)
			return {kind: NotFound, message: 'wisp not found: $oldId'};

		final eventErr = insertDerivedRenameEventInTx(tx, "wisp_events", true, newId, actor, oldId, newId, nowSql);
		if (eventErr != null)
			return {kind: StorageError, message: eventErr};

		for (table in ["dependencies", "wisp_dependencies"]) {
			switch replaceDependencyTargetInTx(tx, table, "depends_on_wisp_id", oldId, newId) {
				case TargetReplaceError(message):
					return {kind: StorageError, message: 'update wisp $oldId -> $newId in $table: $message'};
				case TargetReplaced(touched):
					if (touched && table == "dependencies")
						tx.markDirty("dependencies");
			}
		}
		return null;
	}

	static function updateIssueIdInDependenciesInTx(tx:UnitOfWorkTx, oldId:String, newId:String):Null<String> {
		for (table in ["dependencies", "wisp_dependencies"]) {
			switch replaceDependencyTargetInTx(tx, table, "depends_on_issue_id", oldId, newId) {
				case TargetReplaceError(message):
					return 'update issue target $oldId -> $newId in $table: $message';
				case TargetReplaced(_):
			}
		}
		final rekeyErr = rekeyDependencySourceInTx(tx, oldId, newId);
		if (rekeyErr != null)
			return 'rekey dependency sources $oldId -> $newId: $rekeyErr';
		return null;
	}

	static function rekeyDependencySourceInTx(tx:UnitOfWorkTx, oldId:String, newId:String):Null<String> {
		final queried = tx.queryNative("SELECT id, depends_on_issue_id, depends_on_wisp_id, depends_on_external FROM dependencies WHERE issue_id = ? OR issue_id = ?",
			newId, oldId);
		if (queried.error != null)
			return 'query dependency sources: ${queried.error.text()}';
		final rows = queried.rows;
		final rekeys = new Array<DependencyRekeyEntry>();
		while (rows.next()) {
			final rowId = new NullString();
			final issueTarget = new NullString();
			final wispTarget = new NullString();
			final externalTarget = new NullString();
			final scanErr = rows.scanNative(rowId, issueTarget, wispTarget, externalTarget);
			if (scanErr != null) {
				rows.closeNative();
				return 'scan dependency source: ${scanErr.text()}';
			}
			final target = resolveDependencyTarget(issueTarget, wispTarget, externalTarget);
			if (target == null || !rowId.valid)
				continue;
			final want = RenameRules.dependencyRowId(newId, target);
			if (want != rowId.string)
				rekeys.push({oldRowId: rowId.string, newRowId: want});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'iterate dependency sources: ${rowErr.text()}';
		if (closeErr != null)
			return 'close dependency sources: ${closeErr.text()}';

		for (rk in rekeys) {
			final upd = tx.execNative("UPDATE dependencies SET id = ?, issue_id = ? WHERE id = ?", rk.newRowId, newId, rk.oldRowId);
			if (upd.error != null)
				return 'rekey dependency source id ${rk.oldRowId} -> ${rk.newRowId}: ${upd.error.text()}';
		}
		return null;
	}

	static function resolveDependencyTarget(issueTarget:NullString, wispTarget:NullString, externalTarget:NullString):Null<String> {
		if (issueTarget.valid)
			return issueTarget.string;
		if (wispTarget.valid)
			return wispTarget.string;
		if (externalTarget.valid)
			return externalTarget.string;
		return null;
	}

	static function checkRenameTargetCollisionInTx(tx:UnitOfWorkTx, table:String, typedCol:String, newId:String):Null<String> {
		final otherCols = switch typedCol {
			case "depends_on_issue_id": ["depends_on_wisp_id", "depends_on_external"];
			case "depends_on_wisp_id": ["depends_on_issue_id", "depends_on_external"];
			case _:
				return 'checkRenameTargetCollision: unsupported typed column "$typedCol"';
		};
		final sql = 'SELECT 1 FROM $table a JOIN $table b ON a.issue_id = b.issue_id '
			+ 'WHERE a.$typedCol = ? AND (b.${otherCols[0]} = ? OR b.${otherCols[1]} = ?) LIMIT 1';
		final queried = tx.queryNative(sql, newId, newId, newId);
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return null;
			return 'check rename collision in $table: ${queried.error.text()}';
		}
		final rows = queried.rows;
		final collided = rows.next();
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'check rename collision in $table: ${rowErr.text()}';
		if (closeErr != null)
			return 'check rename collision in $table: ${closeErr.text()}';
		if (collided)
			return 'rename to $newId collides with existing dependency target in $table';
		return null;
	}

	static function replaceDependencyTargetInTx(tx:UnitOfWorkTx, table:String, column:String, oldId:String, newId:String):TargetReplaceOutcome {
		final collisionErr = checkRenameTargetCollisionInTx(tx, table, column, newId);
		if (collisionErr != null)
			return TargetReplaceError(collisionErr);

		final selectSql = 'SELECT issue_id, depends_on_issue_id, depends_on_wisp_id, depends_on_external, type, created_at, created_by, metadata, thread_id '
			+ 'FROM $table WHERE $column = ? OR ($DEP_TARGET_EXPR = ? AND depends_on_external IS NULL)';
		final queried = tx.queryNative(selectSql, oldId, oldId);
		if (queried.error != null) {
			if (table == "wisp_dependencies" && isTableNotExist(queried.error))
				return TargetReplaced(false);
			return TargetReplaceError('query dependency targets: ${queried.error.text()}');
		}

		final collected = new Array<DependencyReplacementRow>();
		final rows = queried.rows;
		while (rows.next()) {
			final issueIdVal = new NullString();
			final issueTargetVal = new NullString();
			final wispTargetVal = new NullString();
			final externalVal = new NullString();
			final depTypeVal = new NullString();
			final createdAtVal = new NullTime();
			final createdByVal = new NullString();
			final metadataVal = new NullString();
			final threadIdVal = new NullString();
			final scanErr = rows.scanNative(issueIdVal, issueTargetVal, wispTargetVal, externalVal, depTypeVal, createdAtVal, createdByVal, metadataVal,
				threadIdVal);
			if (scanErr != null) {
				rows.closeNative();
				return TargetReplaceError('scan dependency target: ${scanErr.text()}');
			}
			final newIssueTarget:Null<String> = column == "depends_on_issue_id" ? newId : null;
			final newWispTarget:Null<String> = column == "depends_on_wisp_id" ? newId : null;
			collected.push({
				issueId: issueIdVal.valid ? issueIdVal.string : "",
				issueTarget: newIssueTarget,
				wispTarget: newWispTarget,
				externalTarget: null,
				depType: depTypeVal.valid ? depTypeVal.string : "",
				createdAt: createdAtVal.valid ? createdAtVal.time.utc().format(AUX_TIME_LAYOUT) : null,
				createdBy: createdByVal.valid ? createdByVal.string : null,
				metadata: metadataVal.valid ? metadataVal.string : null,
				threadId: threadIdVal.valid ? threadIdVal.string : null
			});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return TargetReplaceError('iterate dependency targets: ${rowErr.text()}');
		if (closeErr != null)
			return TargetReplaceError('close dependency targets: ${closeErr.text()}');

		final deleteSql = 'DELETE FROM $table WHERE $column = ? OR ($DEP_TARGET_EXPR = ? AND depends_on_external IS NULL)';
		final deleted = tx.execNative(deleteSql, oldId, oldId);
		if (deleted.error != null)
			return TargetReplaceError('delete old dependency target: ${deleted.error.text()}');

		final insertSql = 'INSERT INTO $table (id, issue_id, depends_on_issue_id, depends_on_wisp_id, depends_on_external, type, created_at, created_by, metadata, thread_id) '
			+ 'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';
		for (row in collected) {
			final newRowId = RenameRules.dependencyRowId(row.issueId, newId);
			final ins = tx.execNative(insertSql, newRowId, row.issueId, row.issueTarget, row.wispTarget, row.externalTarget, row.depType, row.createdAt,
				row.createdBy, row.metadata, row.threadId);
			if (ins.error != null)
				return TargetReplaceError('insert replacement dependency target: ${ins.error.text()}');
		}
		return TargetReplaced(collected.length > 0);
	}

	static function insertDerivedRenameEventInTx(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, actor:String, oldValue:String,
			newValue:String, createdAt:String):Null<String> {
		final commentVal:Null<String> = isWisp ? "" : null;
		final digest = DerivedRowId.digest([issueId, EVENT_RENAMED, actor, oldValue, newValue, commentVal, createdAt]);

		final scanSql = isWisp ? 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = ? AND new_value = ? AND comment = \'\' AND created_at = ?' : 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = ? AND new_value = ? AND comment IS NULL AND created_at = ?';
		final queried = tx.queryNative(scanSql, issueId, EVENT_RENAMED, actor, oldValue, newValue, createdAt);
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
		final insertSql = isWisp ? 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, \'\', ?)' : 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, NULL, ?)';
		final inserted = tx.execNative(insertSql, id, issueId, EVENT_RENAMED, actor, oldValue, newValue, createdAt);
		if (inserted.error != null)
			return 'record event in $eventTable: ${inserted.error.text()}';
		return null;
	}

	static function isActiveWispInTx(tx:UnitOfWorkTx, id:String):WispPresenceLookup {
		final queried = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", id);
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return WispPresent(false);
			return WispLookupError('read wisp $id: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final exists = rows.next();
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return WispLookupError('read wisp $id: ${rowErr.text()}');
		if (closeErr != null)
			return WispLookupError('read wisp $id: ${closeErr.text()}');
		return WispPresent(exists);
	}

	static function captureDependencyEdgesForIssueInTx(tx:UnitOfWorkTx, issueId:String):JournalEdgesLookup {
		final raw = new Array<RenameJournalEdge>();
		for (table in ["dependencies", "wisp_dependencies"]) {
			final sql = 'SELECT issue_id, $DEP_TARGET_EXPR AS target, type, metadata FROM $table WHERE issue_id = ? OR $DEP_TARGET_EXPR = ?';
			final queried = tx.queryNative(sql, issueId, issueId);
			if (queried.error != null) {
				if (table == "wisp_dependencies" && isTableNotExist(queried.error))
					continue;
				return JournalEdgesError('journal: query dependency removals from $table: ${queried.error.text()}');
			}
			final rows = queried.rows;
			while (rows.next()) {
				final src = new NullString();
				final dst = new NullString();
				final kind = new NullString();
				final meta = new NullString();
				final scanErr = rows.scanNative(src, dst, kind, meta);
				if (scanErr != null) {
					rows.closeNative();
					return JournalEdgesError('journal: scan dependency removal from $table: ${scanErr.text()}');
				}
				raw.push({
					source: src.valid ? src.string : "",
					target: dst.valid ? dst.string : "",
					kind: kind.valid ? kind.string : "",
					metadata: meta.valid ? meta.string : ""
				});
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return JournalEdgesError('journal: iterate dependency removals from $table: ${rowErr.text()}');
			if (closeErr != null)
				return JournalEdgesError('journal: close dependency removals from $table: ${closeErr.text()}');
		}
		return JournalEdgesFound(RenameRules.sortAndDedupeJournalEdges(raw));
	}

	static function recordRenameInJournalInTx(tx:UnitOfWorkTx, oldId:String, newId:String, edges:Array<RenameJournalEdge>, nowSql:String):Null<String> {
		for (edge in edges) {
			final err = recordDepJournalEventInTx(tx, "dep_remove", edge.source, edge.kind, edge.target, edge.metadata, nowSql);
			if (err != null)
				return err;
		}
		final delErr = insertJournalRowInTx(tx, "delete", oldId, null, null, nowSql);
		if (delErr != null)
			return delErr;

		final createSnap = switch loadJournalIssueSnapshotInTx(tx, newId) {
			case SnapshotFound(json): json;
			case SnapshotMissing:
				return 'journal: snapshot create for $newId: not found';
			case SnapshotError(message):
				return 'journal: snapshot create for $newId: $message';
		};
		final createErr = insertJournalRowInTx(tx, "create", newId, createSnap, null, nowSql);
		if (createErr != null)
			return createErr;

		for (edge in edges) {
			final remapped = RenameRules.remapJournalEdge(edge, oldId, newId);
			final err = recordDepJournalEventInTx(tx, "dep_add", remapped.source, remapped.kind, remapped.target, remapped.metadata, nowSql);
			if (err != null)
				return err;
		}
		return null;
	}

	static function recordDepJournalEventInTx(tx:UnitOfWorkTx, op:String, issueId:String, kind:String, target:String, metadata:String,
			nowSql:String):Null<String> {
		final issueJson:Null<String> = switch loadJournalIssueSnapshotInTx(tx, issueId) {
			case SnapshotFound(json): json;
			case SnapshotMissing: null;
			case SnapshotError(message):
				return 'journal: snapshot $op for $issueId: $message';
		};
		final depJson = '{"kind":${Json.stringify(kind)},"target":${Json.stringify(target)},"metadata":${Json.stringify(metadata)}}';
		return insertJournalRowInTx(tx, op, issueId, issueJson, depJson, nowSql);
	}

	static function insertJournalRowInTx(tx:UnitOfWorkTx, op:String, issueId:String, issueJson:Null<String>, depJson:Null<String>, nowSql:String):Null<String> {
		final seq = switch allocateEventSeqInTx(tx) {
			case SeqAllocated(v): v;
			case SeqError(message):
				return message;
		};
		final insertSql = "INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, ?, ?, ?, ?, ?)";
		final first = tx.execNative(insertSql, seq, nowSql, op, issueId, issueJson, depJson, null);
		if (first.error == null)
			return null;
		if (!isDuplicateKeyError(first.error))
			return 'journal: record $op for $issueId: ${first.error.text()}';

		final healErr = healEventSeqCounterInTx(tx);
		if (healErr != null)
			return healErr;
		final retrySeq = switch allocateEventSeqInTx(tx) {
			case SeqAllocated(v): v;
			case SeqError(message):
				return message;
		};
		final second = tx.execNative(insertSql, retrySeq, nowSql, op, issueId, issueJson, depJson, null);
		if (second.error != null)
			return 'journal: record $op for $issueId after seq counter heal: ${second.error.text()}';
		return null;
	}

	static function healEventSeqCounterInTx(tx:UnitOfWorkTx):Null<String> {
		final seed = tx.execNative("INSERT IGNORE INTO bd_events_seq (id, next_seq) VALUES (0, 0)");
		if (seed.error != null)
			return 'journal: seed seq counter: ${seed.error.text()}';
		final raise = tx.execNative("UPDATE bd_events_seq SET next_seq = GREATEST(next_seq, COALESCE((SELECT MAX(seq) FROM bd_events_journal), 0)) WHERE id = 0");
		if (raise.error != null)
			return 'journal: raise seq counter to high-water mark: ${raise.error.text()}';
		return null;
	}

	static function allocateEventSeqInTx(tx:UnitOfWorkTx):JournalSeqLookup {
		final adv1 = tx.execNative("UPDATE bd_events_seq SET next_seq = next_seq + 1 WHERE id = 0");
		if (adv1.error != null)
			return SeqError('journal: advance seq counter: ${adv1.error.text()}');
		if (rowsAffectedInt(adv1.result) == 0) {
			final healErr = healEventSeqCounterInTx(tx);
			if (healErr != null)
				return SeqError(healErr);
			final adv2 = tx.execNative("UPDATE bd_events_seq SET next_seq = next_seq + 1 WHERE id = 0");
			if (adv2.error != null)
				return SeqError('journal: advance seq counter: ${adv2.error.text()}');
		}
		final queried = tx.queryNative("SELECT next_seq FROM bd_events_seq WHERE id = 0");
		if (queried.error != null)
			return SeqError('journal: read seq counter: ${queried.error.text()}');
		final rows = queried.rows;
		final seqVal = new NullInt64();
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.closeNative();
			return SeqError(rowErr != null ? 'journal: read seq counter: ${rowErr.text()}' : "journal: read seq counter: no rows");
		}
		final scanErr = rows.scanNative(seqVal);
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return SeqError('journal: read seq counter: ${scanErr.text()}');
		if (rowErr != null)
			return SeqError('journal: read seq counter: ${rowErr.text()}');
		if (closeErr != null)
			return SeqError('journal: read seq counter: ${closeErr.text()}');
		return SeqAllocated(seqVal.value);
	}

	static function loadJournalIssueSnapshotInTx(tx:UnitOfWorkTx, issueId:String):JournalSnapshotLookup {
		final candidates = [
			{query: SQL_READ_ISSUE, labelTable: "labels", optional: false},
			{query: SQL_READ_WISP, labelTable: "wisp_labels", optional: true}
		];
		for (candidate in candidates) {
			final queried = tx.queryNative(candidate.query, issueId);
			if (queried.error != null) {
				if (candidate.optional && isTableNotExist(queried.error))
					continue;
				return SnapshotError(queried.error.text());
			}
			final rows = queried.rows;
			if (!rows.next()) {
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return (candidate.optional && isTableNotExist(rowErr)) ? SnapshotMissing : SnapshotError(rowErr.text());
				if (closeErr != null)
					return (candidate.optional && isTableNotExist(closeErr)) ? SnapshotMissing : SnapshotError(closeErr.text());
				continue;
			}
			final scanned = scanSqlIssueFieldsNative(rows, issueId);
			final closeErr = rows.closeNative();
			switch scanned {
				case SqlIssueScanFailure(error):
					return SnapshotError(error.text());
				case SqlIssueDecodeFailure(message):
					return SnapshotError(message);
				case SqlIssueScanned(fields):
					if (closeErr != null)
						return SnapshotError(closeErr.text());
					final labels = readLabelsInTx(tx, candidate.labelTable, issueId);
					return switch labels {
						case Failure(message): SnapshotError(message);
						case Success(lbls): SnapshotFound(encodeCompactIssueJson(fields, lbls));
					};
			}
		}
		return SnapshotMissing;
	}

	static function readLabelsInTx(tx:UnitOfWorkTx, labelTable:String, issueId:String):StoreResult<Array<String>> {
		final queried = tx.queryNative('SELECT label FROM $labelTable WHERE issue_id = ? ORDER BY label', issueId);
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return Success([]);
			return Failure('get labels: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final labels = new Array<String>();
		while (rows.next()) {
			final scanned = new NullString();
			final scanErr = rows.scanNative(scanned);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('get labels: scan: ${scanErr.text()}');
			}
			if (scanned.valid)
				labels.push(scanned.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('get labels: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('get labels: ${closeErr.text()}');
		return Success(labels);
	}

	static function encodeCompactIssueJson(fields:SqlIssueFields, labels:Array<String>):String {
		final parts = new Array<String>();
		parts.push('"id":${Json.stringify(fields.id)}');
		parts.push('"title":${Json.stringify(fields.title)}');
		if (fields.description != "")
			parts.push('"description":${Json.stringify(fields.description)}');
		if (fields.design != "")
			parts.push('"design":${Json.stringify(fields.design)}');
		if (fields.acceptanceCriteria != "")
			parts.push('"acceptance_criteria":${Json.stringify(fields.acceptanceCriteria)}');
		if (fields.notes != "")
			parts.push('"notes":${Json.stringify(fields.notes)}');
		if (fields.specId != "")
			parts.push('"spec_id":${Json.stringify(fields.specId)}');
		if (fields.status != "")
			parts.push('"status":${Json.stringify(fields.status)}');
		parts.push('"priority":${fields.priority.wireValue()}');
		if (fields.issueType != "")
			parts.push('"issue_type":${Json.stringify(fields.issueType)}');
		if (fields.isBlocked)
			parts.push('"is_blocked":true');
		if (fields.assignee != "")
			parts.push('"assignee":${Json.stringify(fields.assignee)}');
		if (fields.owner != "")
			parts.push('"owner":${Json.stringify(fields.owner)}');
		switch fields.estimatedMinutes {
			case IntegerAbsent:
			case IntegerPresent(value):
				parts.push('"estimated_minutes":${value.wireValue()}');
		}
		parts.push('"created_at":${Json.stringify(fields.createdAt)}');
		if (fields.createdBy != "")
			parts.push('"created_by":${Json.stringify(fields.createdBy)}');
		parts.push('"updated_at":${Json.stringify(fields.updatedAt)}');
		if (fields.startedAt != "")
			parts.push('"started_at":${Json.stringify(fields.startedAt)}');
		if (fields.closedAt != "")
			parts.push('"closed_at":${Json.stringify(fields.closedAt)}');
		if (fields.closeReason != "")
			parts.push('"close_reason":${Json.stringify(fields.closeReason)}');
		if (fields.closedBySession != "")
			parts.push('"closed_by_session":${Json.stringify(fields.closedBySession)}');
		if (fields.leaseExpiresAt != "")
			parts.push('"lease_expires_at":${Json.stringify(fields.leaseExpiresAt)}');
		if (fields.heartbeatAt != "")
			parts.push('"heartbeat_at":${Json.stringify(fields.heartbeatAt)}');
		if (fields.leaseGrantedNode != "")
			parts.push('"lease_granted_node":${Json.stringify(fields.leaseGrantedNode)}');
		if (fields.dueAt != "")
			parts.push('"due_at":${Json.stringify(fields.dueAt)}');
		if (fields.deferUntil != "")
			parts.push('"defer_until":${Json.stringify(fields.deferUntil)}');
		if (fields.externalRef != null)
			parts.push('"external_ref":${Json.stringify(fields.externalRef)}');
		if (fields.sourceSystem != "")
			parts.push('"source_system":${Json.stringify(fields.sourceSystem)}');
		if (!fields.metadata.isAbsent())
			parts.push('"metadata":${fields.metadata.renderCompact()}');
		if (fields.compactionLevel.compare(0) != 0)
			parts.push('"compaction_level":${fields.compactionLevel.wireValue()}');
		if (fields.compactedAt != "")
			parts.push('"compacted_at":${Json.stringify(fields.compactedAt)}');
		if (fields.compactedAtCommit != null)
			parts.push('"compacted_at_commit":${Json.stringify(fields.compactedAtCommit)}');
		if (fields.originalSize.compare(0) != 0)
			parts.push('"original_size":${fields.originalSize.wireValue()}');
		if (labels != null && labels.length > 0)
			parts.push('"labels":[${[for (l in labels) Json.stringify(l)].join(",")}]');
		if (fields.sender != "")
			parts.push('"sender":${Json.stringify(fields.sender)}');
		if (fields.ephemeral)
			parts.push('"ephemeral":true');
		if (fields.noHistory)
			parts.push('"no_history":true');
		if (fields.wispType != "")
			parts.push('"wisp_type":${Json.stringify(fields.wispType)}');
		if (fields.storageClass != "")
			parts.push('"storage_class":${Json.stringify(fields.storageClass)}');
		if (fields.pinned)
			parts.push('"pinned":true');
		if (fields.template)
			parts.push('"is_template":true');
		if (fields.awaitType != "")
			parts.push('"await_type":${Json.stringify(fields.awaitType)}');
		if (fields.awaitId != "")
			parts.push('"await_id":${Json.stringify(fields.awaitId)}');
		if (fields.timeoutNanos.wireValue() != "0")
			parts.push('"timeout":${fields.timeoutNanos.wireValue()}');
		if (fields.waiters.length > 0)
			parts.push('"waiters":[${[for (w in fields.waiters) Json.stringify(w)].join(",")}]');
		if (fields.moleculeType != "")
			parts.push('"mol_type":${Json.stringify(fields.moleculeType)}');
		if (fields.workType != "")
			parts.push('"work_type":${Json.stringify(fields.workType)}');
		if (fields.eventKind != "")
			parts.push('"event_kind":${Json.stringify(fields.eventKind)}');
		if (fields.actor != "")
			parts.push('"actor":${Json.stringify(fields.actor)}');
		if (fields.target != "")
			parts.push('"target":${Json.stringify(fields.target)}');
		if (fields.payload != "")
			parts.push('"payload":${Json.stringify(fields.payload)}');
		return '{${parts.join(",")}}';
	}

	static function rowsAffectedInt(result:Null<SqlResult>):Int {
		if (result == null)
			return 0;
		final rowsRes = result.rowsAffected();
		if (rowsRes.error != null)
			return 0;
		final parsed = Std.parseInt(NativeIntegers.fromInt64(rowsRes.value).wireValue());
		return parsed != null ? parsed : 0;
	}

	static function isDuplicateKeyError(error:go.NativeError):Bool {
		if (error == null)
			return false;
		final matched:ErrorMatch<MySqlError> = Errors.asType(error);
		if (matched.matched)
			return matched.value.number == 1062;
		final lower = error.text().toLowerCase();
		return lower.indexOf("error 1062") >= 0 || lower.indexOf("duplicate entry") >= 0 || lower.indexOf("duplicate primary key") >= 0;
	}
}
