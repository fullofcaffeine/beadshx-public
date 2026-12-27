package beadshx.store;

import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlIssueRow.SQL_READ_ISSUE;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.SqlWriteBoundary.SqlResult;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;

/**
	Haxe-owned SQL implementation of `bd promote <wisp-id>` inside a unit-of-work
	transaction (`internal/storage/issueops/promote.go`, `dependencies.go:800-901`).

	Why: moves an ephemeral wisp aggregate (`wisps` + `wisp_labels` +
	`wisp_dependencies` + `wisp_events` + `wisp_comments`) to the permanent
	Dolt-versioned tables in one SQL snapshot while preserving original IDs and
	`dependencies.id`, retargeting inbound `depends_on_wisp_id` edges to
	`depends_on_issue_id`, recomputing `is_blocked`, and journaling `EventUpdate`
	when `bd_events_journal` is enabled.

	What: runs purely over `UnitOfWorkTx` with zero `cgo` build tag and zero
	edits to `EmbeddedWritePort`.
**/
@:goNative
final class SqlPromoteWriter {
	static inline final INSERT_ISSUE_COLUMNS = "id, content_hash, title, description, design, acceptance_criteria, notes, status, priority, issue_type, assignee, estimated_minutes, created_at, created_by, owner, updated_at, started_at, closed_at, external_ref, spec_id, compaction_level, compacted_at, compacted_at_commit, original_size, source_repo, close_reason, closed_by_session, sender, ephemeral, no_history, wisp_type, pinned, is_template, await_type, await_id, timeout_ns, waiters, mol_type, event_kind, actor, target, payload, due_at, defer_until, work_type, source_system, metadata, row_lock, storage_class, is_blocked";

	static inline final SELECT_PROMOTED_WISP_COLUMNS = "id, content_hash, title, description, design, acceptance_criteria, notes, status, priority, issue_type, assignee, estimated_minutes, created_at, created_by, owner, updated_at, started_at, closed_at, external_ref, spec_id, compaction_level, compacted_at, compacted_at_commit, original_size, source_repo, close_reason, closed_by_session, sender, 0, 0, wisp_type, pinned, is_template, await_type, await_id, timeout_ns, waiters, mol_type, event_kind, actor, target, payload, due_at, defer_until, work_type, source_system, metadata, row_lock, CASE WHEN storage_class = 'ephemeral' OR storage_class = '' THEN NULL ELSE storage_class END, is_blocked";

	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final SELECT_COMMENT_EVENT_SQL = "SELECT id FROM events WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value IS NULL AND new_value IS NULL AND comment = ? AND created_at = ?";
	static inline final INSERT_COMMENT_EVENT_SQL = "INSERT INTO events (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, NULL, NULL, ?, ?)";

	/**
		Promotes active wisp `id` to the durable `issues` plane inside `tx`,
		matching `issueops.PromoteFromEphemeralInTx`.

		Does NOT mint a Dolt commit directly (returns empty commit message) so
		`HierarchyOpsCommand` can append the audit comment and flush one
		auto-commit matching upstream `cmd/bd/promote.go`.
	**/
	public static function promoteFromEphemeralInTx(tx:UnitOfWorkTx, beadsDir:String, id:String):UnitOfWorkBodyOutcome<IssueListItem> {
		// 1. Verify active wisp row exists.
		final probe = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", id);
		if (probe.error != null) {
			if (isTableNotExist(probe.error))
				return TxAbort(NotFound, 'wisp $id not found');
			return TxAbort(StorageError, 'check wisp $id: ${probe.error.text()}');
		}
		final exists = probe.rows.next();
		final probeRowErr = probe.rows.errNative();
		final probeCloseErr = probe.rows.closeNative();
		if (probeRowErr != null)
			return TxAbort(StorageError, 'check wisp $id: ${probeRowErr.text()}');
		if (probeCloseErr != null)
			return TxAbort(StorageError, 'check wisp $id: ${probeCloseErr.text()}');
		if (!exists)
			return TxAbort(NotFound, 'wisp $id not found');

		// 2. Copy complete row from `wisps` into `issues` clearing `ephemeral`, `no_history`, and explicit `'ephemeral'` `storage_class`.
		final copyIssue = tx.execNative('INSERT INTO issues ($INSERT_ISSUE_COLUMNS) SELECT $SELECT_PROMOTED_WISP_COLUMNS FROM wisps WHERE id = ?', id);
		if (copyIssue.error != null)
			return TxAbort(StorageError, 'promote wisp to issues: ${copyIssue.error.text()}');
		tx.markDirty("issues");

		// 3. Copy auxiliary tables (`wisp_labels`, `wisp_dependencies`, `wisp_events`, `wisp_comments`) and delete wisp copies.
		final auxSteps = [
			{
				src: "wisp_labels",
				dst: "labels",
				cols: "issue_id, label",
				name: "labels"
			},
			{
				src: "wisp_dependencies",
				dst: "dependencies",
				cols: "id, issue_id, depends_on_issue_id, depends_on_wisp_id, depends_on_external, type, created_at, created_by, metadata, thread_id",
				name: "dependencies"
			},
			{
				src: "wisp_events",
				dst: "events",
				cols: "id, issue_id, event_type, actor, old_value, new_value, comment, created_at",
				name: "events"
			},
			{
				src: "wisp_comments",
				dst: "comments",
				cols: "id, issue_id, author, text, created_at",
				name: "comments"
			}
		];
		for (step in auxSteps) {
			final ins = tx.execNative('INSERT IGNORE INTO ${step.dst} (${step.cols}) SELECT ${step.cols} FROM ${step.src} WHERE issue_id = ?', id);
			if (ins.error != null) {
				if (isTableNotExist(ins.error))
					continue;
				return TxAbort(StorageError, 'copy ${step.name} for promoted wisp $id: ${ins.error.text()}');
			}
			if (rowsAffectedInt(ins.result) > 0)
				tx.markDirty(step.dst);
			final del = tx.execNative('DELETE FROM ${step.src} WHERE issue_id = ?', id);
			if (del.error != null && !isTableNotExist(del.error))
				return TxAbort(StorageError, 'delete copied wisp ${step.name} for promoted wisp $id: ${del.error.text()}');
		}

		// 4. Retarget inbound dependencies (`depends_on_wisp_id` -> `depends_on_issue_id`) with collision checks.
		final retargetErr = retargetInboundDependenciesToIssueInTx(tx, id);
		if (retargetErr != null)
			return TxAbort(StorageError, retargetErr);

		// 5. Remove original wisp row.
		final delWisp = tx.execNative("DELETE FROM wisps WHERE id = ?", id);
		if (delWisp.error != null)
			return TxAbort(StorageError, 'delete promoted wisp row $id: ${delWisp.error.text()}');
		if (rowsAffectedInt(delWisp.result) == 0)
			return TxAbort(NotFound, 'wisp $id not found');

		// 6. Recompute derived `is_blocked` across affected durable and wisp rows.
		final journalOn = SqlDeleteWriter.isEventsJournalEnabled(beadsDir);
		switch SqlBlockedState.affectedByStatusChangeInTx(tx, id, false) {
			case AffectedFound(affected):
				final beforeBlocked = journalOn ? SqlDeleteWriter.captureBlockedSnapshotInTx(tx, affected) : null;
				switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
					case BlockedUpdated(_):
						if (journalOn && beforeBlocked != null) {
							final bErr = SqlDeleteWriter.recordBlockedJournalChangesInTx(tx, beforeBlocked, affected);
							if (bErr != null)
								return TxAbort(StorageError, bErr);
						}
					case BlockedUpdateError(message):
						return TxAbort(StorageError, 'recompute is_blocked after promote for $id: $message');
				}
			case AffectedError(message):
				return TxAbort(StorageError, 'affected by promote for $id: $message');
		}

		// 7. Journal `EventUpdate` carrying the now-durable snapshot when enabled.
		if (journalOn) {
			final jErr = SqlDeleteWriter.recordIssueEventJournalInTx(tx, "update", id);
			if (jErr != null)
				return TxAbort(StorageError, jErr);
		}

		// 8. Re-read promoted issue + sorted labels for `--json` output.
		final promoted = switch loadPromotedIssueListItemInTx(tx, id) {
			case Failure(message):
				return TxAbort(StorageError, message);
			case Success(item): item;
		};

		return TxCommit(promoted, "");
	}

	/**
		Appends an audit-trail `commented` event row to `events` inside `tx`,
		matching upstream `issueops.AddCommentEventInTx` (`internal/storage/issueops/comments.go:297-322`)
		called by `store.AddComment` in `cmd/bd/promote.go:106`.
	**/
	public static function addCommentEventInTx(tx:UnitOfWorkTx, beadsDir:String, issueId:String, actor:String, comment:String):UnitOfWorkBodyOutcome<Bool> {
		final now = TimePkg.now().utc();
		final createdAt = now.format(AUX_TIME_LAYOUT);
		final digest = DerivedRowId.digest([issueId, "commented", actor, null, null, comment, createdAt]);
		final queried = tx.queryNative(SELECT_COMMENT_EVENT_SQL, issueId, "commented", actor, comment, createdAt);
		if (queried.error != null)
			return TxAbort(StorageError, 'add comment event to events: ${queried.error.text()}');
		final rows = queried.rows;
		final taken = new Map<String, Bool>();
		while (rows.next()) {
			final scanned = new NullString();
			final scanErr = rows.scanNative(scanned);
			if (scanErr != null) {
				rows.closeNative();
				return TxAbort(StorageError, 'add comment event to events: ${scanErr.text()}');
			}
			if (scanned.valid)
				taken.set(scanned.string, true);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return TxAbort(StorageError, 'add comment event to events: ${rowErr.text()}');
		if (closeErr != null)
			return TxAbort(StorageError, 'add comment event to events: ${closeErr.text()}');

		final id = DerivedRowId.firstFree("events", digest, taken);
		final inserted = tx.execNative(INSERT_COMMENT_EVENT_SQL, id, issueId, "commented", actor, comment, createdAt);
		if (inserted.error != null)
			return TxAbort(StorageError, 'add comment event to events: ${inserted.error.text()}');
		tx.markDirty("events");
		if (SqlDeleteWriter.isEventsJournalEnabled(beadsDir)) {
			final jErr = SqlDeleteWriter.recordCommentEventJournalInTx(tx, issueId, id, actor, comment, now.format("2006-01-02T15:04:05Z"), "audit");
			if (jErr != null)
				return TxAbort(StorageError, jErr);
		}
		return TxCommit(true, "");
	}

	static function loadPromotedIssueListItemInTx(tx:UnitOfWorkTx, id:String):StoreResult<IssueListItem> {
		final q = tx.queryNative(SQL_READ_ISSUE, id);
		if (q.error != null)
			return Failure('get promoted issue $id: ${q.error.text()}');
		final rows = q.rows;
		if (!rows.next()) {
			final rErr = rows.errNative();
			rows.closeNative();
			return Failure(rErr != null ? 'get promoted issue $id: ${rErr.text()}' : 'not found: issue $id');
		}
		final fields:SqlIssueFields = switch scanSqlIssueFieldsNative(rows, id) {
			case SqlIssueScanned(f): f;
			case SqlIssueScanFailure(e):
				rows.closeNative();
				return Failure('scan promoted issue $id: ${e.text()}');
			case SqlIssueDecodeFailure(m):
				rows.closeNative();
				return Failure('decode promoted issue $id: $m');
		};
		final cErr = rows.closeNative();
		if (cErr != null)
			return Failure('close promoted issue $id: ${cErr.text()}');

		final labels = new Array<String>();
		final lq = tx.queryNative("SELECT label FROM labels WHERE issue_id = ? ORDER BY label", id);
		if (lq.error != null)
			return Failure('get labels for promoted issue $id: ${lq.error.text()}');
		final lrows = lq.rows;
		while (lrows.next()) {
			final lv = new NullString();
			final scanErr = lrows.scanNative(lv);
			if (scanErr != null) {
				lrows.closeNative();
				return Failure('scan label for promoted issue $id: ${scanErr.text()}');
			}
			if (lv.valid)
				labels.push(lv.string);
		}
		final lrErr = lrows.errNative();
		final lcErr = lrows.closeNative();
		if (lrErr != null)
			return Failure('iterate labels for promoted issue $id: ${lrErr.text()}');
		if (lcErr != null)
			return Failure('close labels for promoted issue $id: ${lcErr.text()}');

		return Success({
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
			},
			labels: labels,
			dependencies: [],
			dependencyCount: 0,
			dependentCount: 0,
			commentCount: 0,
			parent: "",
			blockedBy: [],
			blocks: [],
			blockingParent: ""
		});
	}

	static function retargetInboundDependenciesToIssueInTx(tx:UnitOfWorkTx, id:String):Null<String> {
		for (table in ["dependencies", "wisp_dependencies"]) {
			final colErr1 = checkRetargetCollisionInTx(tx, table, id);
			if (colErr1 != null)
				return colErr1;
			final colErr2 = checkRenameCollisionInTx(tx, table, id);
			if (colErr2 != null)
				return colErr2;
			final upd = tx.execNative('UPDATE $table SET depends_on_issue_id = ?, depends_on_wisp_id = NULL WHERE depends_on_wisp_id = ?', id, id);
			if (upd.error != null) {
				if (table == "wisp_dependencies" && isTableNotExist(upd.error))
					continue;
				return 'retarget inbound dependencies to issue in $table for $id: ${upd.error.text()}';
			}
			if (table == "dependencies" && rowsAffectedInt(upd.result) > 0)
				tx.markDirty("dependencies");
		}
		return null;
	}

	static function checkRetargetCollisionInTx(tx:UnitOfWorkTx, table:String, id:String):Null<String> {
		final q = tx.queryNative('SELECT 1 FROM $table moving JOIN $table existing ON moving.issue_id = existing.issue_id '
			+ 'WHERE moving.depends_on_wisp_id = ? AND (existing.depends_on_issue_id = ? OR existing.depends_on_external = ?) LIMIT 1',
			id, id, id);
		if (q.error != null) {
			if (isTableNotExist(q.error))
				return null;
			return 'check retarget collision in $table: ${q.error.text()}';
		}
		final found = q.rows.next();
		final rowErr = q.rows.errNative();
		final closeErr = q.rows.closeNative();
		if (rowErr != null)
			return 'check retarget collision in $table: ${rowErr.text()}';
		if (closeErr != null)
			return 'check retarget collision in $table: ${closeErr.text()}';
		return found ? 'retarget to $id collides with existing dependency target in $table' : null;
	}

	static function checkRenameCollisionInTx(tx:UnitOfWorkTx, table:String, id:String):Null<String> {
		final q = tx.queryNative('SELECT 1 FROM $table a JOIN $table b ON a.issue_id = b.issue_id '
			+ 'WHERE a.depends_on_issue_id = ? AND (b.depends_on_wisp_id = ? OR b.depends_on_external = ?) LIMIT 1',
			id, id, id);
		if (q.error != null) {
			if (isTableNotExist(q.error))
				return null;
			return 'check rename collision in $table: ${q.error.text()}';
		}
		final found = q.rows.next();
		final rowErr = q.rows.errNative();
		final closeErr = q.rows.closeNative();
		if (rowErr != null)
			return 'check rename collision in $table: ${rowErr.text()}';
		if (closeErr != null)
			return 'check rename collision in $table: ${closeErr.text()}';
		return found ? 'rename to $id collides with existing dependency target in $table' : null;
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
}
