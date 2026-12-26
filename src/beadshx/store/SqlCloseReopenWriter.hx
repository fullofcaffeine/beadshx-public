package beadshx.store;

import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.parseCustomStatusConfig;
import beadshx.store.CustomConfig.parseStatusFallback;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlBlockedState.AffectedBlockedLookup;
import beadshx.store.SqlBlockedState.BlockedUpdateOutcome;
import beadshx.store.SqlBlockedState.IsBlockedLookup;
import beadshx.store.SqlBlockedState.UnblockedIdsLookup;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.Int64;
import haxe.crypto.Sha256;
import haxe.io.Bytes;

/** One issue and its positional close reason in a batch close request (`issueops.BatchCloseItem`). */
typedef CloseBatchItem = {
	final issueId:String;
	final reason:String;
}

/** Typed per-item refusal classification mirroring `issueops` close sentinels. */
enum CloseItemRefusalKind {
	CloseNotFound;
	CloseOpenChildren(count:Int);
	CloseBlocked(blockers:Array<String>);
	CloseStorageError;
}

/** Per-item result in request order (`issueops.CloseOutcome`). */
typedef CloseBatchItemOutcome = {
	final issueId:String;
	final changed:Bool;
	final isWisp:Bool;
	final openChildren:Int;
	final refusalKind:Null<CloseItemRefusalKind>;
	final refusalMessage:String;
}

/** Aggregate result of closing a batch inside one transaction (`issueops.CloseBatchResult`). */
typedef CloseBatchTxResult = {
	final outcomes:Array<CloseBatchItemOutcome>;
	final landedCount:Int;
	final newlyUnblockedIds:Array<String>;
}

/** Aggregate result of reopening one issue inside a transaction (`issueops.ReopenResult`). */
typedef ReopenTxResult = {
	final issueId:String;
	final changed:Bool;
	final alreadyOpen:Bool;
	final currentStatus:String;
	final isWisp:Bool;
}

/**
	Haxe-owned SQL implementation of `close` (batch) and `reopen` inside a
	unit-of-work transaction (BHX-M09-06).

	Why: mirrors upstream `issueops.ExecuteCloseBatch`, `issueops.CloseIssueCheckedInTx`,
	`issueops.CloseIssueInTx`, `issueops.ExecuteReopen`, `issueops.ReopenIssueInTx`,
	and `issueops.CloseBatchCommitMessage` (`internal/storage/issueops/close.go`,
	`close_batch.go`, `reopen.go`, `execution.go`) so `bdhx close` and `bdhx reopen`
	maintain identical status/timestamp/session/`row_lock` fields, lease cleanup,
	`local_metadata` dependency-coordination shards, content-derived UUIDv5
	`closed`/`reopened`/`commented` audit events, `SqlBlockedState` fixpoint
	`is_blocked` updates, and Dolt commit messages as `bd-upstream`.

	What: runs purely over `UnitOfWorkTx` with no `cgo` build tag so both
	`go-sqlmock` and embedded Dolt tests exercise the exact same SQL body.
**/
@:goNative
final class SqlCloseReopenWriter {
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final SAVEPOINT_PREFIX = "issueops_close_checked_";
	static inline final EVENT_CLOSED = "closed";
	static inline final EVENT_REOPENED = "reopened";
	static inline final EVENT_COMMENTED = "commented";

	static var savepointSeq:Int = 0;
	static var rowLockSeq:Int = 0;

	/**
		Closes `items` in request order inside `tx`, skipping per-item policy
		refusals while committing survivors atomically (`issueops.ExecuteCloseBatch`).
	**/
	public static function closeBatchInTx(tx:UnitOfWorkTx, items:Array<CloseBatchItem>, actor:String, session:String, force:Bool, commitNow:Bool,
			suggestNext:Bool = false, ?nowOverride:Time, useSavepoints:Bool = true):UnitOfWorkBodyOutcome<CloseBatchTxResult> {
		if (actor == "")
			return TxAbort(ValidationFailed, "validation failed: close batch requires an actor");
		if (items.length == 0)
			return TxAbort(ValidationFailed, "validation failed: close batch requires at least one item");
		for (i in 0...items.length) {
			if (items[i].issueId == "")
				return TxAbort(ValidationFailed, 'validation failed: close batch item $i requires an issue ID');
		}

		final nowTime = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowText = nowTime.format(AUX_TIME_LAYOUT);

		final outcomes = new Array<CloseBatchItemOutcome>();
		var landedCount = 0;
		final durableLandedIds = new Array<String>();
		var ephemeralLandedCount = 0;

		for (item in items) {
			final outcome = executeCloseOneInTx(tx, item.issueId, item.reason, actor, session, force, nowText, useSavepoints);
			outcomes.push(outcome);
			if (outcome.refusalKind == null && outcome.changed) {
				landedCount++;
				if (outcome.isWisp)
					ephemeralLandedCount++;
				else
					durableLandedIds.push(item.issueId);
			}
		}

		var newlyUnblockedIds = new Array<String>();
		if (suggestNext && items.length == 1 && outcomes.length == 1 && outcomes[0].refusalKind == null) {
			switch SqlBlockedState.newlyUnblockedByCloseInTx(tx, items[0].issueId) {
				case UnblockedIds(ids):
					newlyUnblockedIds = ids;
				case UnblockedIdsError(_):
					// Upstream cmd/bd/close.go:270-271 treats suggest-next read errors as best-effort.
			}
		}

		final commitMessage = commitNow ? formatCloseBatchCommitMessage(durableLandedIds, ephemeralLandedCount) : "";
		return TxCommit({
			outcomes: outcomes,
			landedCount: landedCount,
			newlyUnblockedIds: newlyUnblockedIds
		}, commitMessage);
	}

	/**
		Closes one issue without checked-close policy guards, savepoints, or
		`local_metadata` dependency-coordination writes (`issueops.CloseIssueInTx`,
		used by `EmbeddedDoltStore.CloseIssue` for `bd todo done`).

		@param tx Active unit-of-work transaction.
		@param issueId Exact issue or wisp ID to close.
		@param reason Close reason stored on the row and `closed` audit event.
		@param actor Actor name recorded on the `closed` audit event.
		@param session Optional closing session identifier.
		@param commitNow When `true`, records a Dolt commit message if the row changed.
		@param nowOverride Optional fixed timestamp for deterministic tests.
		@return `TxCommit` with the per-item close outcome, or `TxAbort` on missing/error.
	**/
	public static function closeIssueUncheckedInTx(tx:UnitOfWorkTx, issueId:String, reason:String, actor:String, session:String, commitNow:Bool,
			?nowOverride:Time):UnitOfWorkBodyOutcome<CloseBatchItemOutcome> {
		if (actor == "" || issueId == "")
			return TxAbort(ValidationFailed, "validation failed: close requires actor and issue ID");

		final nowTime = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowText = nowTime.format(AUX_TIME_LAYOUT);
		final outcome = closeIssueCoreInTx(tx, issueId, reason, actor, session, 0, nowText);
		if (outcome.refusalKind != null) {
			return switch outcome.refusalKind {
				case CloseNotFound:
					TxAbort(NotFound, outcome.refusalMessage);
				case _:
					TxAbort(StorageError, outcome.refusalMessage);
			};
		}

		final commitMessage = if (commitNow && outcome.changed) {
			formatCloseBatchCommitMessage(outcome.isWisp ? [] : [issueId], outcome.isWisp ? 1 : 0);
		} else {
			"";
		};
		return TxCommit(outcome, commitMessage);
	}

	/**
		Reopens `issueId` inside `tx` if its status belongs to the `done` category
		(`closed` or a configured custom `done` status), leaving all other statuses
		unchanged (`issueops.ExecuteReopen` + `ReopenIssueInTx`).
	**/
	public static function reopenIssueInTx(tx:UnitOfWorkTx, issueId:String, reason:String, actor:String, commitNow:Bool, ?yamlCustomStatuses:Array<String>,
			?nowOverride:Time):UnitOfWorkBodyOutcome<ReopenTxResult> {
		if (actor == "" || issueId == "")
			return TxAbort(ValidationFailed, "validation failed: reopen requires actor and issue ID");

		final isWisp = switch lookupIsWisp(tx, issueId) {
			case WispFlag(value): value;
			case WispFlagError(message):
				return TxAbort(StorageError, message);
		};
		final issueTable = isWisp ? "wisps" : "issues";
		final eventTable = isWisp ? "wisp_events" : "events";

		final currentStatus = switch readStatusFromTable(tx, issueTable, issueId) {
			case TableStatusFound(status): status;
			case TableStatusMissing:
				return TxAbort(NotFound, 'not found: issue $issueId');
			case TableStatusError(message):
				return TxAbort(StorageError, 'read reopen status for $issueId: $message');
		};

		final category = switch resolveReopenCategoryInTx(tx, currentStatus, yamlCustomStatuses != null ? yamlCustomStatuses : []) {
			case CategoryResolved(cat): cat;
			case CategoryError(message):
				return TxAbort(StorageError, 'resolve reopen category for $issueId: $message');
		};
		if (category != "done") {
			return TxCommit({
				issueId: issueId,
				changed: false,
				alreadyOpen: currentStatus == "open",
				currentStatus: currentStatus,
				isWisp: isWisp
			}, "");
		}

		final affected = switch SqlBlockedState.affectedByStatusChangeInTx(tx, issueId, isWisp) {
			case AffectedFound(ids): ids;
			case AffectedError(message):
				return TxAbort(StorageError, 'affected by reopen for $issueId: $message');
		};

		final nowTime = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowText = nowTime.format(AUX_TIME_LAYOUT);

		final updateSql = 'UPDATE $issueTable '
			+ 'SET status = \'open\', closed_at = NULL, close_reason = \'\', closed_by_session = \'\', defer_until = NULL, '
			+ 'updated_at = ?, row_lock = ? '
			+ 'WHERE id = ? AND status = ?';
		var statusForUpdate = currentStatus;
		var retryOnConditionalMiss = true;
		while (true) {
			final lockVal = freshRowLockInt64();
			final updated = tx.execNative(updateSql, nowText, lockVal, issueId, statusForUpdate);
			if (updated.error != null)
				return TxAbort(StorageError, 'reopen issue: ${updated.error.text()}');

			var affectedRows = 0;
			if (updated.result != null) {
				final rowsRes = updated.result.rowsAffected();
				if (rowsRes.error != null)
					return TxAbort(StorageError, 'get reopen rows affected: ${rowsRes.error.text()}');
				final parsed = Std.parseInt(NativeIntegers.fromInt64(rowsRes.value).wireValue());
				affectedRows = parsed != null ? parsed : 0;
			}
			if (affectedRows > 0)
				break;

			switch readStatusFromTable(tx, issueTable, issueId) {
				case TableStatusMissing:
					return TxAbort(NotFound, 'not found: issue $issueId');
				case TableStatusError(message):
					return TxAbort(StorageError, 'check reopen status for $issueId: $message');
				case TableStatusFound(latestStatus):
					switch resolveReopenCategoryInTx(tx, latestStatus, yamlCustomStatuses != null ? yamlCustomStatuses : []) {
						case CategoryError(message):
							return TxAbort(StorageError, 'resolve latest reopen category for $issueId: $message');
						case CategoryResolved(latestCat) if (latestCat != "done"):
							return TxCommit({
								issueId: issueId,
								changed: false,
								alreadyOpen: latestStatus == "open",
								currentStatus: latestStatus,
								isWisp: isWisp
							}, "");
						case CategoryResolved(_):
							if (!retryOnConditionalMiss)
								return TxAbort(StorageError, 'reopen issue $issueId: status changed concurrently');
							retryOnConditionalMiss = false;
							statusForUpdate = latestStatus;
					}
			}
		}

		final leaseErr = deleteLeaseInTx(tx, issueId);
		if (leaseErr != null)
			return TxAbort(StorageError, leaseErr);

		final reopenEventErr = insertAuxEventInTx(tx, eventTable, isWisp, issueId, EVENT_REOPENED, actor, "", reason, null, nowText);
		if (reopenEventErr != null)
			return TxAbort(StorageError, 'record reopen event: $reopenEventErr');

		if (reason != "") {
			final commentEventErr = insertAuxEventInTx(tx, eventTable, isWisp, issueId, EVENT_COMMENTED, actor, null, null, reason, nowText);
			if (commentEventErr != null)
				return TxAbort(StorageError, 'add reopen comment: $commentEventErr');
		}

		final issuesBlockedChanged = switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
			case BlockedUpdated(didChange): didChange;
			case BlockedUpdateError(message):
				return TxAbort(StorageError, 'recompute is_blocked after reopen for $issueId: $message');
		};

		tx.markDirty(issueTable);
		tx.markDirty(eventTable);
		if (issuesBlockedChanged)
			tx.markDirty("issues");

		final commitMessage = commitNow ? 'bd: reopen $issueId' : "";
		return TxCommit({
			issueId: issueId,
			changed: true,
			alreadyOpen: false,
			currentStatus: "open",
			isWisp: isWisp
		}, commitMessage);
	}

	/** Composes upstream `CloseBatchCommitMessage` (`close_batch.go:59-89`). */
	public static function formatCloseBatchCommitMessage(durableIds:Array<String>, ephemeralCount:Int):String {
		if (durableIds.length > 0)
			return 'bd: close ${durableIds.join(", ")}';
		if (ephemeralCount == 1)
			return "bd: close 1 ephemeral item";
		if (ephemeralCount > 1)
			return 'bd: close $ephemeralCount ephemeral items';
		return "";
	}

	static function executeCloseOneInTx(tx:UnitOfWorkTx, id:String, reason:String, actor:String, session:String, force:Bool, nowText:String,
			useSavepoints:Bool):CloseBatchItemOutcome {
		final target = switch isClosedTargetInTx(tx, id) {
			case TargetFound(closed, targetCol): {closed: closed, targetCol: targetCol};
			case TargetMissing:
				return {
					issueId: id,
					changed: false,
					isWisp: false,
					openChildren: 0,
					refusalKind: CloseNotFound,
					refusalMessage: 'not found: issue $id'
				};
			case TargetError(message):
				return {
					issueId: id,
					changed: false,
					isWisp: false,
					openChildren: 0,
					refusalKind: CloseStorageError,
					refusalMessage: message
				};
		};

		var savepointName = "";
		if (useSavepoints) {
			savepointSeq++;
			savepointName = '$SAVEPOINT_PREFIX$savepointSeq';
			final spRes = tx.execNative('SAVEPOINT $savepointName');
			if (spRes.error != null) {
				return {
					issueId: id,
					changed: false,
					isWisp: false,
					openChildren: 0,
					refusalKind: CloseStorageError,
					refusalMessage: 'create checked close savepoint: ${spRes.error.text()}'
				};
			}
		}

		final outcome = closeCheckedAfterSavepointInTx(tx, id, reason, actor, session, force, target.closed, target.targetCol, nowText);
		if (useSavepoints) {
			if (outcome.refusalKind != null) {
				final rbRes = tx.execNative('ROLLBACK TO SAVEPOINT $savepointName');
				final relRes = tx.execNative('RELEASE SAVEPOINT $savepointName');
				if (rbRes.error != null || relRes.error != null) {
					final cleanupMsg = rbRes.error != null ? rbRes.error.text() : relRes.error.text();
					return {
						issueId: id,
						changed: false,
						isWisp: false,
						openChildren: 0,
						refusalKind: CloseStorageError,
						refusalMessage: 'discard checked close savepoint after ${outcome.refusalMessage}: $cleanupMsg'
					};
				}
			} else {
				final relRes = tx.execNative('RELEASE SAVEPOINT $savepointName');
				if (relRes.error != null) {
					tx.execNative('ROLLBACK TO SAVEPOINT $savepointName');
					return {
						issueId: id,
						changed: false,
						isWisp: false,
						openChildren: 0,
						refusalKind: CloseStorageError,
						refusalMessage: 'release checked close savepoint: ${relRes.error.text()}'
					};
				}
			}
		}
		return outcome;
	}

	static function closeCheckedAfterSavepointInTx(tx:UnitOfWorkTx, id:String, reason:String, actor:String, session:String, force:Bool, alreadyClosed:Bool,
			targetColumn:String, nowText:String):CloseBatchItemOutcome {
		final coordErr = touchDependencyCoordinationBothTiersInTx(tx, id);
		if (coordErr != null)
			return storageOutcome(id, coordErr);

		final openChildren = switch countOpenChildrenForTargetInTx(tx, id, targetColumn) {
			case OpenChildrenCount(count): count;
			case OpenChildrenError(message):
				return storageOutcome(id, message);
		};
		if (!force && openChildren > 0) {
			return {
				issueId: id,
				changed: false,
				isWisp: false,
				openChildren: openChildren,
				refusalKind: CloseOpenChildren(openChildren),
				refusalMessage: 'cannot close $id: $openChildren open child issue(s); close children first or use --force to override'
			};
		}

		if (!force && !alreadyClosed) {
			switch SqlBlockedState.isBlockedInTx(tx, id) {
				case NotBlocked:
				case Blocked(blockers) if (blockers.length > 0):
					return {
						issueId: id,
						changed: false,
						isWisp: false,
						openChildren: openChildren,
						refusalKind: CloseBlocked(blockers),
						refusalMessage: 'cannot close blocked issue: $id is blocked by [${blockers.join(" ")}]'
					};
				case Blocked(_):
					// Bare is_blocked=1 with no live direct blocker is transitive or stale; allow close.
				case IsBlockedError(message):
					return storageOutcome(id, message);
			}
		}

		return closeIssueCoreInTx(tx, id, reason, actor, session, openChildren, nowText);
	}

	static function closeIssueCoreInTx(tx:UnitOfWorkTx, id:String, reason:String, actor:String, session:String, openChildren:Int,
			nowText:String):CloseBatchItemOutcome {
		final isWisp = switch lookupIsWisp(tx, id) {
			case WispFlag(value): value;
			case WispFlagError(message):
				return storageOutcome(id, message);
		};
		final issueTable = isWisp ? "wisps" : "issues";
		final eventTable = isWisp ? "wisp_events" : "events";

		final affected = switch SqlBlockedState.affectedByStatusChangeInTx(tx, id, isWisp) {
			case AffectedFound(ids): ids;
			case AffectedError(message):
				return storageOutcome(id, 'affected by close for $id: $message');
		};

		final lockVal = freshRowLockInt64();
		final updateSql = 'UPDATE $issueTable SET status = \'closed\', closed_at = ?, updated_at = ?, close_reason = ?, closed_by_session = ?, '
			+ 'row_lock = ? WHERE id = ? AND status != \'closed\'';
		final updated = tx.execNative(updateSql, nowText, nowText, reason, session, lockVal, id);
		if (updated.error != null)
			return storageOutcome(id, 'failed to close issue: ${updated.error.text()}');

		var affectedRows = 0;
		if (updated.result != null) {
			final rowsRes = updated.result.rowsAffected();
			if (rowsRes.error != null)
				return storageOutcome(id, 'failed to get rows affected: ${rowsRes.error.text()}');
			final parsed = Std.parseInt(NativeIntegers.fromInt64(rowsRes.value).wireValue());
			affectedRows = parsed != null ? parsed : 0;
		}
		if (affectedRows == 0) {
			return switch readStatusFromTable(tx, issueTable, id) {
				case TableStatusMissing:
					{
						issueId: id,
						changed: false,
						isWisp: isWisp,
						openChildren: openChildren,
						refusalKind: CloseNotFound,
						refusalMessage: 'not found: issue $id'
					};
				case TableStatusError(message):
					storageOutcome(id, 'failed to check issue existence: $message');
				case TableStatusFound(status) if (status == "closed"):
					{
						issueId: id,
						changed: false,
						isWisp: isWisp,
						openChildren: openChildren,
						refusalKind: null,
						refusalMessage: ""
					};
				case TableStatusFound(_):
					storageOutcome(id, 'failed to close issue: $id');
			};
		}

		final leaseErr = deleteLeaseInTx(tx, id);
		if (leaseErr != null)
			return storageOutcome(id, leaseErr);

		final eventErr = insertAuxEventInTx(tx, eventTable, isWisp, id, EVENT_CLOSED, actor, "", reason, null, nowText);
		if (eventErr != null)
			return storageOutcome(id, 'failed to record event: $eventErr');

		final issuesBlockedChanged = switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
			case BlockedUpdated(didChange): didChange;
			case BlockedUpdateError(message):
				return storageOutcome(id, 'recompute is_blocked after close for $id: $message');
		};

		tx.markDirty(issueTable);
		tx.markDirty(eventTable);
		if (issuesBlockedChanged)
			tx.markDirty("issues");

		return {
			issueId: id,
			changed: true,
			isWisp: isWisp,
			openChildren: openChildren,
			refusalKind: null,
			refusalMessage: ""
		};
	}

	static function storageOutcome(id:String, message:String):CloseBatchItemOutcome {
		return {
			issueId: id,
			changed: false,
			isWisp: false,
			openChildren: 0,
			refusalKind: CloseStorageError,
			refusalMessage: message
		};
	}

	/** Probes `issues` then `wisps` (`issueops.isClosedInTx`, `close.go:293-315`). */
	static function isClosedTargetInTx(tx:UnitOfWorkTx, id:String):CloseTargetLookup {
		final targets = [
			{table: "issues", col: "depends_on_issue_id"},
			{table: "wisps", col: "depends_on_wisp_id"}
		];
		for (t in targets) {
			final queried = tx.queryNative('SELECT status FROM ${t.table} WHERE id = ?', id);
			if (queried.error != null) {
				if (t.table == "wisps" && isTableNotExist(queried.error))
					continue;
				return TargetError('read status from ${t.table}: ${queried.error.text()}');
			}
			final rows = queried.rows;
			if (rows.next()) {
				final statusVal = new NullString();
				final scanErr = rows.scanNative(statusVal);
				final closeErr = rows.closeNative();
				if (scanErr != null)
					return TargetError('read status from ${t.table}: ${scanErr.text()}');
				if (closeErr != null)
					return TargetError('read status from ${t.table}: ${closeErr.text()}');
				return TargetFound(statusVal.valid && statusVal.string == "closed", t.col);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return TargetError('read status from ${t.table}: ${rowErr.text()}');
			if (closeErr != null)
				return TargetError('read status from ${t.table}: ${closeErr.text()}');
		}
		return TargetMissing;
	}

	/** Touches both dependency coordination tiers (`issueops.touchDependencyCoordinationInTx`). */
	static function touchDependencyCoordinationBothTiersInTx(tx:UnitOfWorkTx, parentId:String):Null<String> {
		for (tier in ["dependencies", "wisp_dependencies"]) {
			final key = DerivedRowId.dependencyCoordinationKey(parentId, tier);
			final token = freshRowLockDecimal();
			final res = tx.execNative("REPLACE INTO local_metadata (`key`, value) VALUES (?, ?)", key, token);
			if (res.error != null)
				return 'touch dependency coordination for $tier: ${res.error.text()}';
		}
		return null;
	}

	/** Counts open `parent-child` children across durable and wisp tables (`countOpenChildrenForTargetInTx`). */
	static function countOpenChildrenForTargetInTx(tx:UnitOfWorkTx, id:String, targetColumn:String):OpenChildrenLookup {
		final durableSql = 'SELECT COUNT(DISTINCT dependency.issue_id) '
			+ 'FROM dependencies AS dependency '
			+ 'JOIN issues AS child ON child.id = dependency.issue_id '
			+ 'WHERE dependency.$targetColumn = ? AND dependency.type = \'parent-child\' AND child.status != \'closed\'';
		final durableCount = switch queryCountInt(tx, durableSql, id, false) {
			case CountValue(n): n;
			case CountError(message):
				return OpenChildrenError('count open durable children for $id: $message');
		};

		final wispSql = 'SELECT COUNT(DISTINCT dependency.issue_id) '
			+ 'FROM wisp_dependencies AS dependency '
			+ 'JOIN wisps AS child ON child.id = dependency.issue_id '
			+ 'WHERE dependency.$targetColumn = ? AND dependency.type = \'parent-child\' AND child.status != \'closed\' '
			+ 'AND NOT EXISTS (SELECT 1 FROM dependencies AS durable WHERE durable.id = dependency.id)';
		final wispCount = switch queryCountInt(tx, wispSql, id, true) {
			case CountValue(n): n;
			case CountError(message):
				return OpenChildrenError('count open wisp children for $id: $message');
		};
		return OpenChildrenCount(durableCount + wispCount);
	}

	static function queryCountInt(tx:UnitOfWorkTx, sql:String, id:String, ignoreMissingTable:Bool):CountLookup {
		final queried = tx.queryNative(sql, id);
		if (queried.error != null) {
			if (ignoreMissingTable && isTableNotExist(queried.error))
				return CountValue(0);
			return CountError(queried.error.text());
		}
		final rows = queried.rows;
		var count = 0;
		if (rows.next()) {
			final value = new NullInt64();
			final scanErr = rows.scanNative(value);
			final closeErr = rows.closeNative();
			if (scanErr != null)
				return CountError(scanErr.text());
			if (closeErr != null)
				return CountError(closeErr.text());
			if (value.valid) {
				final parsed = Std.parseInt(NativeIntegers.fromInt64(value.value).wireValue());
				if (parsed != null)
					count = parsed;
			}
			return CountValue(count);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return CountError(rowErr.text());
		if (closeErr != null)
			return CountError(closeErr.text());
		return CountValue(0);
	}

	/** Removes any lease row for `id` (`issueops.DeleteLeaseInTx`). */
	static function deleteLeaseInTx(tx:UnitOfWorkTx, id:String):Null<String> {
		final deleted = tx.execNative("DELETE FROM leases WHERE issue_id = ?", id);
		if (deleted.error != null && !isTableNotExist(deleted.error))
			return 'delete lease for $id: ${deleted.error.text()}';
		return null;
	}

	/**
		Inserts one content-derived event row matching `issueops.InsertDerivedEvent`
		(`internal/storage/issueops/derivedid.go:110-161`).

		Preserves NULL vs `""` for `events`, while converting NULL columns to `""`
		for `wisp_events` (migration 0021 DEFAULT '').
	**/
	static function insertAuxEventInTx(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, eventType:String, actor:String, oldValue:Null<String>,
			newValue:Null<String>, comment:Null<String>, createdAt:String):Null<String> {
		final effOld:Null<String> = (isWisp && oldValue == null) ? "" : oldValue;
		final effNew:Null<String> = (isWisp && newValue == null) ? "" : newValue;
		final effComment:Null<String> = (isWisp && comment == null) ? "" : comment;

		final digest = DerivedRowId.digest([issueId, eventType, actor, effOld, effNew, effComment, createdAt]);

		final scanArgs = new Array<Dynamic>();
		scanArgs.push(issueId);
		scanArgs.push(eventType);
		scanArgs.push(actor);
		final oldClause = effOld == null ? "old_value IS NULL" : {
			scanArgs.push(effOld);
			"old_value = ?";
		};
		final newClause = effNew == null ? "new_value IS NULL" : {
			scanArgs.push(effNew);
			"new_value = ?";
		};
		final commentClause = effComment == null ? "comment IS NULL" : {
			scanArgs.push(effComment);
			"comment = ?";
		};
		scanArgs.push(createdAt);

		final scanSql = 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? '
			+ 'AND $oldClause AND $newClause AND $commentClause AND created_at = ?';
		final queried = tx.queryNative(scanSql, ...scanArgs);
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

		final insertArgs = new Array<Dynamic>();
		insertArgs.push(id);
		insertArgs.push(issueId);
		insertArgs.push(eventType);
		insertArgs.push(actor);
		final oldExpr = effOld == null ? "NULL" : {
			insertArgs.push(effOld);
			"?";
		};
		final newExpr = effNew == null ? "NULL" : {
			insertArgs.push(effNew);
			"?";
		};
		final commentExpr = effComment == null ? "NULL" : {
			insertArgs.push(effComment);
			"?";
		};
		insertArgs.push(createdAt);

		final insertSql = 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) '
			+ 'VALUES (?, ?, ?, ?, $oldExpr, $newExpr, $commentExpr, ?)';
		final inserted = tx.execNative(insertSql, ...insertArgs);
		if (inserted.error != null)
			return 'record event in $eventTable: ${inserted.error.text()}';
		return null;
	}

	/** Mirrors `issueops.ReopenCategoryInTx` (`config_helpers.go:230-245`). */
	static function resolveReopenCategoryInTx(tx:UnitOfWorkTx, status:String, yamlCustomStatuses:Array<String>):ReopenCategoryLookup {
		switch status {
			case "open":
				return CategoryResolved("active");
			case "in_progress" | "blocked" | "hooked":
				return CategoryResolved("wip");
			case "closed":
				return CategoryResolved("done");
			case "deferred" | "pinned":
				return CategoryResolved("frozen");
			default:
		}

		// 1. Check custom_statuses table.
		final tableQuery = tx.queryNative("SELECT name, category FROM custom_statuses");
		if (tableQuery.error == null) {
			final rows = tableQuery.rows;
			var tableRows = 0;
			var matchedCategory:Null<String> = null;
			while (rows.next()) {
				final nameVal = new NullString();
				final catVal = new NullString();
				final scanErr = rows.scanNative(nameVal, catVal);
				if (scanErr != null) {
					rows.closeNative();
					return CategoryError('scan custom_statuses: ${scanErr.text()}');
				}
				tableRows++;
				if (nameVal.valid && nameVal.string == status)
					matchedCategory = catVal.valid ? catVal.string : "unspecified";
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return CategoryError('reading custom_statuses: ${rowErr.text()}');
			if (closeErr != null)
				return CategoryError('closing custom_statuses: ${closeErr.text()}');
			if (tableRows > 0)
				return CategoryResolved(matchedCategory != null ? matchedCategory : "unspecified");
		} else if (!isTableNotExist(tableQuery.error)) {
			// Fall through to config table, mirroring upstream ResolveCustomStatusesDetailedInTx.
		}

		// 2. Fallback to config table `status.custom`.
		final cfgQuery = tx.queryNative("SELECT value FROM config WHERE `key` = ?", "status.custom");
		if (cfgQuery.error != null) {
			if (yamlCustomStatuses.length > 0)
				return CategoryResolved(findCustomStatusCategory(parseStatusFallback(yamlCustomStatuses), status));
			return CategoryError('read status.custom: ${cfgQuery.error.text()}');
		}
		final cfgRows = cfgQuery.rows;
		var cfgValue = "";
		if (cfgRows.next()) {
			final val = new NullString();
			final scanErr = cfgRows.scanNative(val);
			final closeErr = cfgRows.closeNative();
			if (scanErr != null)
				return CategoryError('scan status.custom: ${scanErr.text()}');
			if (closeErr != null)
				return CategoryError('close status.custom: ${closeErr.text()}');
			if (val.valid)
				cfgValue = val.string;
		} else {
			final rowErr = cfgRows.errNative();
			final closeErr = cfgRows.closeNative();
			if (rowErr != null)
				return CategoryError('rows status.custom: ${rowErr.text()}');
			if (closeErr != null)
				return CategoryError('close status.custom: ${closeErr.text()}');
		}

		if (cfgValue != "") {
			final parsed = parseCustomStatusConfig(cfgValue);
			if (parsed == null)
				return CategoryResolved("unspecified");
			return CategoryResolved(findCustomStatusCategory(parsed, status));
		}

		if (yamlCustomStatuses.length > 0)
			return CategoryResolved(findCustomStatusCategory(parseStatusFallback(yamlCustomStatuses), status));
		return CategoryResolved("unspecified");
	}

	static function findCustomStatusCategory(statuses:Array<CustomConfig.CustomStatus>, name:String):String {
		for (entry in statuses)
			if (entry.name == name)
				return entry.category;
		return "unspecified";
	}

	static function lookupIsWisp(tx:UnitOfWorkTx, id:String):WispFlagLookup {
		final queried = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", id);
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return WispFlag(false);
			return WispFlagError('read wisp $id: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final exists = rows.next();
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return WispFlagError('read wisp $id: ${rowErr.text()}');
		if (closeErr != null)
			return WispFlagError('read wisp $id: ${closeErr.text()}');
		return WispFlag(exists);
	}

	static function readStatusFromTable(tx:UnitOfWorkTx, table:String, id:String):TableStatusLookup {
		final queried = tx.queryNative('SELECT status FROM $table WHERE id = ?', id);
		if (queried.error != null)
			return TableStatusError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return TableStatusError(rowErr.text());
			if (closeErr != null)
				return TableStatusError(closeErr.text());
			return TableStatusMissing;
		}
		final statusVal = new NullString();
		final scanErr = rows.scanNative(statusVal);
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return TableStatusError(scanErr.text());
		if (closeErr != null)
			return TableStatusError(closeErr.text());
		return TableStatusFound(statusVal.valid ? statusVal.string : "");
	}

	/** Generates a fresh non-zero positive 63-bit decimal token matching `issueops.FreshRowLock`. */
	static function freshRowLockDecimal():String {
		rowLockSeq++;
		final now = TimePkg.now().utc();
		final seed = 'row-lock|${NativeIntegers.fromInt64(now.unix()).wireValue()}|${now.nanosecond()}|$rowLockSeq';
		final digest = Sha256.make(Bytes.ofString(seed));
		final high = ((digest.get(0) & 0x7F) << 24) | (digest.get(1) << 16) | (digest.get(2) << 8) | digest.get(3);
		var low = (digest.get(4) << 24) | (digest.get(5) << 16) | (digest.get(6) << 8) | digest.get(7);
		if (high == 0 && low == 0)
			low = 1;
		return Int64.toStr(Int64.make(high, low));
	}

	static function freshRowLockInt64():go.NativeInt64 {
		return StrconvPkg.parseInt(freshRowLockDecimal(), 10, 64).value1;
	}
}

private enum CloseTargetLookup {
	TargetFound(closed:Bool, targetColumn:String);
	TargetMissing;
	TargetError(message:String);
}

private enum OpenChildrenLookup {
	OpenChildrenCount(count:Int);
	OpenChildrenError(message:String);
}

private enum CountLookup {
	CountValue(count:Int);
	CountError(message:String);
}

private enum WispFlagLookup {
	WispFlag(isWisp:Bool);
	WispFlagError(message:String);
}

private enum TableStatusLookup {
	TableStatusFound(status:String);
	TableStatusMissing;
	TableStatusError(message:String);
}

private enum ReopenCategoryLookup {
	CategoryResolved(category:String);
	CategoryError(message:String);
}
