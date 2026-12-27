package beadshx.store;

import beadshx.cli.HierarchyOpsView.EpicStatusItem;
import beadshx.cli.HierarchyOpsView.computeEpicStatuses;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlDependencyWriter.DependencyEdgeInput;
import beadshx.store.SqlIssueRow.SQL_ISSUE_COLUMNS;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.SqlWriteBoundary.SqlResult;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;

/**
	Haxe-owned SQL reader for `bd epic status` / `bd epic close-eligible`
	(`internal/storage/issueops/epic_closure.go`) plus the unchecked
	`CloseIssueInTx` lifecycle helper (`internal/storage/issueops/close.go:318-392`)
	shared by `bd duplicate`, `bd supersede`, and `bd epic close-eligible`.

	Why:
	- `getEpicsEligibleForClosureInTx` scans open epics in `issues`, gathers
	  `parent-child` children from BOTH `dependencies` and `wisp_dependencies`,
	  batch-fetches child statuses from `issues` and `wisps`, and hydrates epic
	  rows with their sorted labels — identical to upstream `epic_closure.go`.
	- `closeIssueUncheckedInTx` mirrors upstream `store.CloseIssue`
	  (`issueops.CloseIssueInTx`), which closes without writing `local_metadata`
	  dependency-coordination shards (unlike checked `CloseIssueCheckedInTx`),
	  keeping logical DB state byte-equal to `bd-upstream`.
**/
@:goNative
final class SqlEpicReader {
	static inline final QUERY_BATCH_SIZE = 200;
	static inline final DEP_TARGET_EXPR = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final EVENT_CLOSED = "closed";

	/**
		Reads all open epics that have at least one `parent-child` child along
		with their completion counts and closure eligibility
		(`issueops.GetEpicsEligibleForClosureInTx`).
	**/
	public static function getEpicsEligibleForClosureInTx(tx:UnitOfWorkTx):UnitOfWorkBodyOutcome<Array<EpicStatusItem>> {
		// Step 1: Get open epic IDs.
		final epicQuery = tx.queryNative("SELECT id FROM issues WHERE issue_type = 'epic' AND status != 'closed'");
		if (epicQuery.error != null)
			return TxAbort(StorageError, 'failed to get epics: ${epicQuery.error.text()}');
		final epicIds = new Array<String>();
		final epicSet = new Map<String, Bool>();
		final epicRows = epicQuery.rows;
		while (epicRows.next()) {
			final idVal = new NullString();
			final scanErr = epicRows.scanNative(idVal);
			if (scanErr != null) {
				epicRows.closeNative();
				return TxAbort(StorageError, 'scan epic id: ${scanErr.text()}');
			}
			if (idVal.valid) {
				epicIds.push(idVal.string);
				epicSet.set(idVal.string, true);
			}
		}
		final epicRowErr = epicRows.errNative();
		final epicCloseErr = epicRows.closeNative();
		if (epicRowErr != null)
			return TxAbort(StorageError, 'failed to get epics: ${epicRowErr.text()}');
		if (epicCloseErr != null)
			return TxAbort(StorageError, 'failed to get epics: ${epicCloseErr.text()}');
		if (epicIds.length == 0)
			return TxCommit([], "");

		// Step 2: Gather parent-child dependencies across `dependencies` and `wisp_dependencies`.
		final childrenByEpic = new Map<String, Array<String>>();
		final allChildIds = new Array<String>();
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			final depQuery = tx.queryNative('SELECT $DEP_TARGET_EXPR AS parent_id, issue_id FROM $depTable WHERE type = \'parent-child\' AND $DEP_TARGET_EXPR IS NOT NULL');
			if (depQuery.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(depQuery.error))
					continue;
				return TxAbort(StorageError, 'failed to get parent-child deps from $depTable: ${depQuery.error.text()}');
			}
			final depRows = depQuery.rows;
			while (depRows.next()) {
				final parentVal = new NullString();
				final childVal = new NullString();
				final scanErr = depRows.scanNative(parentVal, childVal);
				if (scanErr != null) {
					depRows.closeNative();
					return TxAbort(StorageError, 'scan parent-child dep from $depTable: ${scanErr.text()}');
				}
				if (parentVal.valid && childVal.valid && epicSet.exists(parentVal.string)) {
					var list = childrenByEpic.get(parentVal.string);
					if (list == null) {
						list = new Array<String>();
						childrenByEpic.set(parentVal.string, list);
					}
					list.push(childVal.string);
					allChildIds.push(childVal.string);
				}
			}
			final depRowErr = depRows.errNative();
			final depCloseErr = depRows.closeNative();
			if (depRowErr != null)
				return TxAbort(StorageError, 'failed to get parent-child deps from $depTable: ${depRowErr.text()}');
			if (depCloseErr != null)
				return TxAbort(StorageError, 'failed to get parent-child deps from $depTable: ${depCloseErr.text()}');
		}

		// Step 3: Batch-fetch statuses for all children across `issues` and `wisps`.
		final childStatusById = new Map<String, String>();
		if (allChildIds.length > 0) {
			for (table in ["issues", "wisps"]) {
				var start = 0;
				while (start < allChildIds.length) {
					final end = start + QUERY_BATCH_SIZE < allChildIds.length ? start + QUERY_BATCH_SIZE : allChildIds.length;
					final batch = allChildIds.slice(start, end);
					final ph = placeholders(batch.length);
					final sq = tx.queryStrings('SELECT id, status FROM $table WHERE id IN ($ph)', batch);
					if (sq.error != null) {
						if (table == "wisps" && isTableNotExist(sq.error))
							break;
						return TxAbort(StorageError, 'failed to batch-fetch child statuses from $table: ${sq.error.text()}');
					}
					final srows = sq.rows;
					while (srows.next()) {
						final idVal = new NullString();
						final stVal = new NullString();
						final scanErr = srows.scanNative(idVal, stVal);
						if (scanErr != null) {
							srows.closeNative();
							return TxAbort(StorageError, 'scan child status: ${scanErr.text()}');
						}
						if (idVal.valid && stVal.valid)
							childStatusById.set(idVal.string, stVal.string);
					}
					final sRowErr = srows.errNative();
					final sCloseErr = srows.closeNative();
					if (sRowErr != null)
						return TxAbort(StorageError, 'failed to batch-fetch child statuses from $table: ${sRowErr.text()}');
					if (sCloseErr != null)
						return TxAbort(StorageError, 'failed to batch-fetch child statuses from $table: ${sCloseErr.text()}');
					start = end;
				}
			}
		}

		// Step 4: Batch-fetch full epic rows and labels for epics with children.
		final epicsWithChildren = new Array<String>();
		for (epicId in epicIds) {
			final list = childrenByEpic.get(epicId);
			if (list != null && list.length > 0)
				epicsWithChildren.push(epicId);
		}
		final epicsById = switch loadStaleIssuesByIdsInTx(tx, epicsWithChildren) {
			case Failure(message):
				return TxAbort(StorageError, 'failed to batch-fetch epic issues: $message');
			case Success(m): m;
		};

		// Step 5: Compute eligibility in Step 1 order.
		return TxCommit(computeEpicStatuses(epicIds, epicsById, childrenByEpic, childStatusById), "");
	}

	/**
		Adds one dependency edge without emitting a `dependency_added` audit
		event, matching upstream `store.AddDependency` (`EmitEvent: false`) used
		by `bd duplicate` and `bd supersede`.
	**/
	public static function addSilentDependencyInTx(tx:UnitOfWorkTx, beadsDir:String, edge:DependencyEdgeInput, actor:String):UnitOfWorkBodyOutcome<Bool> {
		final createdAt = TimePkg.now().utc().format(AUX_TIME_LAYOUT);
		final err = SqlDependencyWriter.addCreateDependenciesInTx(tx, [edge], actor, createdAt);
		if (err != null)
			return TxAbort(err.kind, err.message);
		if (SqlDeleteWriter.isEventsJournalEnabled(beadsDir)) {
			final jErr = SqlDeleteWriter.recordDepEventJournalInTx(tx, "dep_add", edge.issueId, edge.depType, edge.dependsOnId, "{}");
			if (jErr != null)
				return TxAbort(StorageError, jErr);
		}
		return TxCommit(true, "");
	}

	/**
		Unchecked `CloseIssueInTx` (`internal/storage/issueops/close.go:318-392`)
		used by `bd duplicate`, `bd supersede`, and `bd epic close-eligible`:
		updates status/timestamps/`row_lock`, clears `leases`, records `closed`
		audit event, recomputes `is_blocked`, and emits `EventClose` to
		`bd_events_journal` when active — without writing `local_metadata`
		dependency-coordination shards.
	**/
	public static function closeIssueUncheckedInTx(tx:UnitOfWorkTx, beadsDir:String, id:String, reason:String, actor:String,
			session:String):UnitOfWorkBodyOutcome<Bool> {
		final isWisp = switch isActiveWispInTx(tx, id) {
			case Failure(message):
				return TxAbort(StorageError, message);
			case Success(v): v;
		};
		final issueTable = isWisp ? "wisps" : "issues";
		final eventTable = isWisp ? "wisp_events" : "events";

		final affected = switch SqlBlockedState.affectedByStatusChangeInTx(tx, id, isWisp) {
			case AffectedFound(ids): ids;
			case AffectedError(message):
				return TxAbort(StorageError, 'affected by close for $id: $message');
		};

		final nowText = TimePkg.now().utc().format(AUX_TIME_LAYOUT);
		final lockVal = SqlUpdateWriter.freshRowLock();
		final updateSql = 'UPDATE $issueTable SET status = \'closed\', closed_at = ?, updated_at = ?, close_reason = ?, closed_by_session = ?, row_lock = ? '
			+ 'WHERE id = ? AND status != \'closed\'';
		final upd = tx.execNative(updateSql, nowText, nowText, reason, session, lockVal, id);
		if (upd.error != null)
			return TxAbort(StorageError, 'failed to close issue: ${upd.error.text()}');

		final changedRows = rowsAffectedInt(upd.result);
		if (changedRows == 0) {
			final check = tx.queryNative('SELECT status FROM $issueTable WHERE id = ?', id);
			if (check.error != null)
				return TxAbort(StorageError, 'failed to check issue existence: ${check.error.text()}');
			final rows = check.rows;
			if (!rows.next()) {
				final rErr = rows.errNative();
				rows.closeNative();
				if (rErr != null)
					return TxAbort(StorageError, 'failed to check issue existence: ${rErr.text()}');
				return TxAbort(NotFound, 'not found: issue $id');
			}
			final st = new NullString();
			final scanErr = rows.scanNative(st);
			final closeErr = rows.closeNative();
			if (scanErr != null)
				return TxAbort(StorageError, 'failed to check issue existence: ${scanErr.text()}');
			if (closeErr != null)
				return TxAbort(StorageError, 'failed to check issue existence: ${closeErr.text()}');
			if (st.valid && st.string == "closed")
				return TxCommit(false, "");
			return TxAbort(StorageError, 'failed to close issue: $id');
		}

		final delLease = tx.execNative("DELETE FROM leases WHERE issue_id = ?", id);
		if (delLease.error != null && !isTableNotExist(delLease.error))
			return TxAbort(StorageError, 'delete lease for $id: ${delLease.error.text()}');

		final evErr = insertClosedEventInTx(tx, eventTable, isWisp, id, actor, reason, nowText);
		if (evErr != null)
			return TxAbort(StorageError, 'failed to record event: $evErr');

		final journalOn = SqlDeleteWriter.isEventsJournalEnabled(beadsDir);
		final beforeBlocked = journalOn ? SqlDeleteWriter.captureBlockedSnapshotInTx(tx, affected) : null;
		final issuesBlockedChanged = switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
			case BlockedUpdated(didChange): didChange;
			case BlockedUpdateError(message):
				return TxAbort(StorageError, 'recompute is_blocked after close for $id: $message');
		};

		if (journalOn) {
			if (beforeBlocked != null) {
				final bErr = SqlDeleteWriter.recordBlockedJournalChangesInTx(tx, beforeBlocked, affected);
				if (bErr != null)
					return TxAbort(StorageError, bErr);
			}
			final jErr = SqlDeleteWriter.recordIssueEventJournalInTx(tx, "close", id);
			if (jErr != null)
				return TxAbort(StorageError, jErr);
		}

		tx.markDirty(issueTable);
		tx.markDirty(eventTable);
		if (issuesBlockedChanged)
			tx.markDirty("issues");
		return TxCommit(true, "");
	}

	static function loadStaleIssuesByIdsInTx(tx:UnitOfWorkTx, ids:Array<String>):StoreResult<Map<String, StaleIssue>> {
		final result = new Map<String, StaleIssue>();
		if (ids.length == 0)
			return Success(result);

		var start = 0;
		while (start < ids.length) {
			final end = start + QUERY_BATCH_SIZE < ids.length ? start + QUERY_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);

			final q = tx.queryStrings('SELECT $SQL_ISSUE_COLUMNS FROM issues LEFT JOIN leases ON leases.issue_id = issues.id WHERE issues.id IN ($ph)', batch);
			if (q.error != null)
				return Failure('get issues by IDs from issues: ${q.error.text()}');

			final rows = q.rows;
			final fieldsById = new Map<String, SqlIssueFields>();
			final labelsById = new Map<String, Array<String>>();
			while (rows.next()) {
				final fields = switch scanSqlIssueFieldsNative(rows, "") {
					case SqlIssueScanned(f): f;
					case SqlIssueScanFailure(e):
						rows.closeNative();
						return Failure('get issues by IDs: scan: ${e.text()}');
					case SqlIssueDecodeFailure(m):
						rows.closeNative();
						return Failure('get issues by IDs: scan: $m');
				};
				fieldsById.set(fields.id, fields);
				labelsById.set(fields.id, []);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('get issues by IDs: rows: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('get issues by IDs: close: ${closeErr.text()}');

			if (batch.length > 0) {
				final lq = tx.queryStrings('SELECT issue_id, label FROM labels WHERE issue_id IN ($ph) ORDER BY issue_id, label', batch);
				if (lq.error != null)
					return Failure('get issues by IDs: labels: ${lq.error.text()}');
				final lrows = lq.rows;
				while (lrows.next()) {
					final idVal = new NullString();
					final lblVal = new NullString();
					final scanErr = lrows.scanNative(idVal, lblVal);
					if (scanErr != null) {
						lrows.closeNative();
						return Failure('get issues by IDs: scan label: ${scanErr.text()}');
					}
					if (idVal.valid && lblVal.valid) {
						final list = labelsById.get(idVal.string);
						if (list != null)
							list.push(lblVal.string);
					}
				}
				final lRowErr = lrows.errNative();
				final lCloseErr = lrows.closeNative();
				if (lRowErr != null)
					return Failure('get issues by IDs: label rows: ${lRowErr.text()}');
				if (lCloseErr != null)
					return Failure('get issues by IDs: label close: ${lCloseErr.text()}');
			}

			for (id in fieldsById.keys()) {
				final f = fieldsById.get(id);
				if (f != null) {
					final labels = labelsById.get(id);
					result.set(id, buildStaleIssue(f, labels != null ? labels : []));
				}
			}
			start = end;
		}
		return Success(result);
	}

	static function buildStaleIssue(fields:SqlIssueFields, labels:Array<String>):StaleIssue {
		return {
			id: fields.id,
			title: fields.title,
			description: fields.description,
			design: fields.design,
			acceptanceCriteria: fields.acceptanceCriteria,
			notes: fields.notes,
			specId: fields.specId,
			status: fields.status,
			priority: fields.priority,
			issueType: fields.issueType,
			assignee: fields.assignee,
			owner: fields.owner,
			estimatedMinutes: fields.estimatedMinutes,
			createdAt: fields.createdAt,
			createdBy: fields.createdBy,
			updatedAt: fields.updatedAt,
			startedAt: fields.startedAt,
			closedAt: fields.closedAt,
			closeReason: fields.closeReason,
			closedBySession: fields.closedBySession,
			dueAt: fields.dueAt,
			deferUntil: fields.deferUntil,
			externalRef: fields.externalRef,
			sourceSystem: fields.sourceSystem,
			metadata: fields.metadata,
			wispType: fields.wispType,
			moleculeType: fields.moleculeType,
			labels: labels,
			longFields: {
				contentHash: fields.contentHash,
				isBlocked: false,
				leaseExpiresAt: fields.leaseExpiresAt,
				heartbeatAt: fields.heartbeatAt,
				leaseGrantedNode: fields.leaseGrantedNode,
				rowVersion: fields.revision,
				compactionLevel: fields.compactionLevel,
				compactedAt: fields.compactedAt,
				compactedAtCommit: fields.compactedAtCommit,
				originalSize: fields.originalSize,
				sourceRepo: fields.sourceRepo,
				sender: fields.sender,
				ephemeral: fields.ephemeral,
				noHistory: fields.noHistory,
				storageClass: fields.storageClass,
				pinned: fields.pinned,
				template: fields.template,
				bondedFrom: [],
				awaitType: fields.awaitType,
				awaitId: fields.awaitId,
				timeout: fields.timeout,
				timeoutNanos: fields.timeoutNanos,
				waiters: fields.waiters,
				sourceFormula: "",
				sourceLocation: "",
				workType: fields.workType,
				eventKind: fields.eventKind,
				actor: fields.actor,
				target: fields.target,
				payload: fields.payload,
				isLitePartial: false
			}
		};
	}

	static function isActiveWispInTx(tx:UnitOfWorkTx, id:String):StoreResult<Bool> {
		final q = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", id);
		if (q.error != null) {
			if (isTableNotExist(q.error))
				return Success(false);
			return Failure('check wisp $id: ${q.error.text()}');
		}
		final exists = q.rows.next();
		final rErr = q.rows.errNative();
		final cErr = q.rows.closeNative();
		if (rErr != null)
			return Failure('check wisp $id: ${rErr.text()}');
		if (cErr != null)
			return Failure('check wisp $id: ${cErr.text()}');
		return Success(exists);
	}

	static function insertClosedEventInTx(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, actor:String, reason:String,
			createdAt:String):Null<String> {
		final effOld:Null<String> = "";
		final effNew:Null<String> = reason;
		final effComment:Null<String> = isWisp ? "" : null;
		final digest = DerivedRowId.digest([issueId, EVENT_CLOSED, actor, effOld, effNew, effComment, createdAt]);

		final q = if (effComment == null) {
			tx.queryNative('SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = ? AND new_value = ? AND comment IS NULL AND created_at = ?',
				issueId, EVENT_CLOSED, actor, effOld, effNew, createdAt);
		} else {
			tx.queryNative('SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = ? AND new_value = ? AND comment = ? AND created_at = ?',
				issueId, EVENT_CLOSED, actor, effOld, effNew, effComment, createdAt);
		};
		if (q.error != null)
			return 'scan same-content events in $eventTable: ${q.error.text()}';
		final rows = q.rows;
		final taken = new Map<String, Bool>();
		while (rows.next()) {
			final idVal = new NullString();
			final scanErr = rows.scanNative(idVal);
			if (scanErr != null) {
				rows.closeNative();
				return 'scan same-content events in $eventTable: ${scanErr.text()}';
			}
			if (idVal.valid)
				taken.set(idVal.string, true);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'scan same-content events in $eventTable: ${rowErr.text()}';
		if (closeErr != null)
			return 'scan same-content events in $eventTable: ${closeErr.text()}';

		final id = DerivedRowId.firstFree(eventTable, digest, taken);
		final ins = if (effComment == null) {
			tx.execNative('INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, NULL, ?)',
				id,
				issueId, EVENT_CLOSED, actor, effOld, effNew, createdAt);
		} else {
			tx.execNative('INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
				id,
				issueId, EVENT_CLOSED, actor, effOld, effNew, effComment, createdAt);
		};
		if (ins.error != null)
			return 'record event in $eventTable: ${ins.error.text()}';
		return null;
	}

	static function rowsAffectedInt(res:Null<SqlResult>):Int {
		if (res == null)
			return 0;
		final r = res.rowsAffected();
		if (r.error != null)
			return 0;
		final parsed = Std.parseInt(NativeIntegers.fromInt64(r.value).wireValue());
		return parsed != null ? parsed : 0;
	}

	static function placeholders(count:Int):String {
		return [for (_ in 0...count) "?"].join(",");
	}
}
