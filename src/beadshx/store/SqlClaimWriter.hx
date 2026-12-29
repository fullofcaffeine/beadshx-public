package beadshx.store;

import beadshx.config.LayeredConfig.goQuote;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.NullTime;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.store.ClaimRules.actorMatches;
import beadshx.store.ClaimRules.checkActorLength;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.ClaimRules.isPoolAssignee;
import beadshx.store.ClaimRules.isReleasableStatus;
import beadshx.store.ClaimRules.parseClaimPools;
import beadshx.store.CustomConfig.DatabaseCustomStatuses;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlIssueFilter;
import beadshx.store.SqlIssueListReader.IssueSearchRows;
import beadshx.store.SqlIssueRow.SQL_READ_ISSUE;
import beadshx.store.SqlIssueRow.SQL_READ_WISP;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.SqlIssueRow.SqlIssueNativeScanResult;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;
import beadshx.store.SqlReadyWorkReader.ReadyWorkFilter;
import beadshx.store.SqlRelationReader.relatedIssueFromSql;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.Json;

/** Result of an atomic claim inside one unit-of-work transaction. */
typedef ClaimTxResult = {
	final issue:IssueListItem;
	final changed:Bool;
	final isWisp:Bool;
}

/** Structured conflict state observed inside the failed claim CAS transaction (`issueops.ClaimConflictError`). */
typedef ClaimConflictInfo = {
	final alreadyClaimed:Bool;
	final message:String;
	final assignee:String;
	final status:String;
}

/** Result of an atomic `ready --claim` inside one unit-of-work transaction. */
typedef ClaimReadyTxResult = {
	final claimed:Null<IssueListItem>;
	final isWisp:Bool;
}

/** Result of an atomic unclaim inside one unit-of-work transaction. */
typedef UnclaimTxResult = {
	final issue:IssueListItem;
	final isWisp:Bool;
}

/**
	Haxe-owned SQL implementation of atomic claim, ready-claim, and unclaim
	inside a unit-of-work transaction (BHX-M09-04).

	Why: mirrors upstream `issueops.ClaimIssueInTx`, `issueops.ClaimReadyIssueInTx`,
	`issueops.UnclaimIssueInTx`, `issueops.UnclaimIssueIfAssigneeInTx`,
	`issueops.UpsertLeaseInTx`, `issueops.DeleteLeaseInTx`, and
	`issueops.InsertDerivedEvent` (`internal/storage/issueops/claim.go`,
	`unclaim.go`, `lease.go`, `identity.go`, `derivedid.go`) so two concurrent
	claimants can never both win, `row_lock` CAS detects every concurrent
	mutation, durable claims maintain ephemeral `leases` rows (5m TTL),
	`claimed`/`unclaimed` audit events carry exact derived UUIDv5 IDs and
	`old_value`/`new_value` snapshots, and Dolt history matches `bd-upstream`.

	What: runs purely over `UnitOfWorkTx` (no direct access to `Commit` or
	`Rollback`) and has no `cgo` build tag so both `go-sqlmock` and real
	embedded Dolt tests exercise the exact same SQL write body.
**/
@:goNative
final class SqlClaimWriter {
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final ONE_SECOND_NANOS = 1000000000;
	static inline final EVENT_CLAIMED = "claimed";
	static inline final EVENT_UNCLAIMED = "unclaimed";

	/**
		Generates a non-zero CSPRNG `int64` for `row_lock` using `crypto/rand`-backed
		`uuid.NewString()`, matching upstream `freshRowLock()` (`lease.go:87-99`).
	**/
	public static function freshRowLock():go.NativeInt64 {
		final hex = StringTools.replace(UuidPkg.newString(), "-", "").substr(0, 15);
		final parsed = StrconvPkg.parseInt(hex, 16, 64);
		if (parsed.value2 == null && parsed.value1 != StrconvPkg.parseInt("0", 10, 64).value1)
			return parsed.value1;
		return StrconvPkg.parseInt("1", 10, 64).value1;
	}

	/**
		Atomically claims `issueId` for `actor` inside `tx` using `row_lock` CAS.

		- Supports built-in `open` plus configured `active`-category custom statuses.
		- Supports `claim.pools` pseudo-assignee aliases and `actorMatches`
		  separator-insensitive identity equivalence.
		- Idempotent when already `in_progress` and assigned to `actor` (returns
		  `changed = false`, writes no event/lease, creates no Dolt commit).
		- Grants a 5-minute lease in `leases` for durable issues (skipped for wisps).
		- Records a derived-ID `claimed` event in `events` / `wisp_events`.
	**/
	public static function claimIssueInTx(tx:UnitOfWorkTx, issueId:String, actor:String, nodeId:String, commitNow:Bool, ?commitMessageOverride:String,
			?nowOverride:Time, ?rowLockOverride:String, ?beadsDir:String, ?onConflict:ClaimConflictInfo->Void):UnitOfWorkBodyOutcome<ClaimTxResult> {
		if (actor == "" || issueId == "")
			return TxAbort(ValidationFailed, "claim requires actor and issue ID");
		final actorLenErr = checkActorLength(actor);
		if (actorLenErr != null)
			return TxAbort(ValidationFailed, actorLenErr);

		return switch claimOneInTx(tx, issueId, actor, nodeId, nowOverride, rowLockOverride, false, beadsDir) {
			case ClaimAttemptConflict(info):
				if (onConflict != null)
					onConflict(info);
				TxAbort(CallbackFailed, info.message);
			case ClaimAttemptFailed(kind, message):
				TxAbort(kind, message);
			case ClaimAttemptWon(item, changed, isWisp):
				final commitMessage = if (commitNow && changed) {
					(commitMessageOverride != null && commitMessageOverride != "") ? commitMessageOverride : 'bd: update $issueId';
				} else {
					"";
				};
				TxCommit({issue: item, changed: changed, isWisp: isWisp}, commitMessage);
		};
	}

	/**
		Atomically claims the first ready issue matching `filter` inside ONE
		unit-of-work transaction (`bd ready --claim`), walking past transiently
		unclaimable rows and hydrating counts (`dependency_count`,
		`dependent_count`, `comment_count`) + `parent` + `dependencies`.
	**/
	public static function claimReadyIssueInTx(tx:UnitOfWorkTx, filter:ReadyWorkFilter, actor:String, nodeId:String, commitNow:Bool, ?nowOverride:Time,
			?rowLockOverride:String):UnitOfWorkBodyOutcome<ClaimReadyTxResult> {
		if (actor == "")
			return TxAbort(ValidationFailed, "claim next requires an actor");
		final actorLenErr = checkActorLength(actor);
		if (actorLenErr != null)
			return TxAbort(ValidationFailed, actorLenErr);

		filter.status = "open";
		filter.unassigned = true;
		filter.assignee = null;
		filter.limit = 0;
		filter.maxRows = 0;
		filter.maxRowsSource = "";

		final readyIssues = switch SqlReadyWorkReader.readReadyIssues(tx.context, tx.readTxForQuery(), filter) {
			case SearchRows(items): items;
			case SearchStopped(SearchFailed(message, _)):
				return TxAbort(StorageError, message);
			case SearchStopped(SearchRowCap(_, _, _)):
				return TxAbort(StorageError, "unexpected row cap during ready claim");
		};

		for (candidate in readyIssues) {
			switch claimOneInTx(tx, candidate.id, actor, nodeId, nowOverride, rowLockOverride, true, null) {
				case ClaimAttemptConflict(_) | ClaimAttemptFailed(CallbackFailed, _):
					// AlreadyClaimed / NotClaimable — skip transiently unclaimable candidate.
					continue;
				case ClaimAttemptFailed(kind, message):
					return TxAbort(kind, message);
				case ClaimAttemptWon(item, changed, isWisp):
					final commitMessage = (commitNow && changed) ? 'bd: claim ready ${candidate.id}' : "";
					return TxCommit({claimed: item, isWisp: isWisp}, commitMessage);
			}
		}

		return TxCommit({claimed: null, isWisp: false}, "");
	}

	/**
		Atomically releases a claimed issue inside `tx` (`bd unclaim`), supporting:
		- Unconditional release by current owner (or any actor with `force = true`),
		- Conditional CAS release when `expectedAssignee != null` (`--if-assignee`),
		- Optional `--reason` comment append in the same transaction,
		- `row_lock` rewrite, `leases` row deletion, and derived-ID `unclaimed` event.
	**/
	public static function unclaimIssueInTx(tx:UnitOfWorkTx, issueId:String, actor:String, force:Bool, expectedAssignee:Null<String>, reason:String,
			commitNow:Bool, ?nowOverride:Time, ?rowLockOverride:String):UnitOfWorkBodyOutcome<UnclaimTxResult> {
		if (issueId == "")
			return TxAbort(ValidationFailed, "unclaim requires an issue ID");
		if (expectedAssignee != null && expectedAssignee == "")
			return TxAbort(ValidationFailed,
				'conditional unclaim of $issueId: expected assignee must not be empty (use UnclaimIssueInTx for an unconditional release)');

		final loaded = switch loadIssueAndLabels(tx, issueId) {
			case LoadedIssue(wisp, fields, labels):
				{isWisp: wisp, oldIssue: fields, oldLabels: labels};
			case LoadNotFound:
				return TxAbort(NotFound, 'failed to get issue for unclaim: not found: issue $issueId');
			case LoadError(message):
				return TxAbort(StorageError, 'failed to get issue for unclaim: $message');
		};
		final isWisp = loaded.isWisp;
		final oldIssue = loaded.oldIssue;
		final oldLabels = loaded.oldLabels;

		if (oldIssue.status == "closed")
			return TxAbort(ValidationFailed, 'cannot unclaim closed issue $issueId');

		if (expectedAssignee != null) {
			if (!actorMatches(oldIssue.assignee, expectedAssignee))
				return TxAbort(CallbackFailed, 'assignee mismatch: $issueId is held by ${goQuote(oldIssue.assignee)}, expected ${goQuote(expectedAssignee)}');
		} else {
			if (oldIssue.assignee == "")
				return TxAbort(ValidationFailed, 'issue $issueId is not assigned');
			if (!force && !actorMatches(oldIssue.assignee, actor))
				return TxAbort(CallbackFailed,
					'issue claimed by a different actor: $issueId is held by ${oldIssue.assignee}; coordinate with the holder — pass --force only if their claim is abandoned (crashed agent, expired lease)');
		}

		final issueTable = isWisp ? "wisps" : "issues";
		final eventTable = isWisp ? "wisp_events" : "events";
		final commentTable = isWisp ? "wisp_comments" : "comments";

		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowAux = now.format(AUX_TIME_LAYOUT);
		final newRowLock = rowLockOverride != null ? parseNativeInt64(rowLockOverride) : freshRowLock();
		final oldRowLock = parseNativeInt64(oldIssue.revision.wireValue());

		final updated = tx.execNative('UPDATE $issueTable SET assignee = \'\', status = \'open\', updated_at = ?, started_at = NULL, row_lock = ? WHERE id = ? AND status IN (\'open\', \'in_progress\') AND row_lock = ?',
			nowAux, newRowLock, issueId, oldRowLock);
		if (updated.error != null)
			return TxAbort(StorageError, 'failed to unclaim issue: ${updated.error.text()}');

		final affected = updated.result.rowsAffected();
		if (affected.error != null)
			return TxAbort(StorageError, 'failed to get rows affected: ${affected.error.text()}');

		if (affected.value == parseNativeInt64("0")) {
			// Row changed underneath us or sits in a non-releasable status: re-read to disambiguate holder vs status.
			return switch readClaimState(tx, issueTable, issueId) {
				case ClaimStateError(_):
					TxAbort(CallbackFailed, 'failed to unclaim issue $issueId: no matching row');
				case ClaimStateValue(currentAssignee, currentStatus):
					if (!isReleasableStatus(currentStatus)) TxAbort(CallbackFailed,
						'failed to unclaim issue $issueId: no matching row'); else if (expectedAssignee != null
						&& !actorMatches(currentAssignee,
							expectedAssignee)) TxAbort(CallbackFailed,
							'assignee mismatch: $issueId is held by ${goQuote(currentAssignee)}, expected ${goQuote(expectedAssignee)}'); else
						if (expectedAssignee == null
						&& !force && !actorMatches(currentAssignee,
							actor)) TxAbort(CallbackFailed,
							'issue claimed by a different actor: $issueId is held by $currentAssignee; coordinate with the holder — pass --force only if their claim is abandoned (crashed agent, expired lease)'); else
							TxAbort(CallbackFailed, 'failed to unclaim issue $issueId: no matching row');
			};
		}

		// Drop lease row (no-op when none exists, including wisps).
		final deletedLease = tx.execNative("DELETE FROM leases WHERE issue_id = ?", issueId);
		if (deletedLease.error != null && !isTableNotExist(deletedLease.error))
			return TxAbort(StorageError, 'delete lease for $issueId: ${deletedLease.error.text()}');

		final oldJson = switch ExportIssueLine.renderIssueSnapshot(oldIssue, oldLabels) {
			case Failure(message): return TxAbort(StorageError, message);
			case Success(value): value;
		};
		final newJson = '{"assignee":"","status":"open"}';
		final eventErr = insertFullDerivedEvent(tx, eventTable, isWisp, issueId, EVENT_UNCLAIMED, actor, oldJson, newJson, nowAux);
		if (eventErr != null)
			return TxAbort(StorageError, 'failed to record unclaim event: $eventErr');

		if (reason != "") {
			final commentErr = appendReasonCommentInTx(tx, commentTable, issueId, actor, reason, now);
			if (commentErr != null)
				return TxAbort(StorageError, commentErr);
			tx.markDirty(commentTable);
		}

		final afterLoaded = loadIssueAndLabels(tx, issueId);
		final afterItem = switch afterLoaded {
			case LoadedIssue(_, fields, labels):
				issueListItemFromFields(fields, labels, [], 0, 0, 0, "");
			case LoadNotFound:
				return TxAbort(StorageError, 'release $issueId: read back the released row: not found');
			case LoadError(message):
				return TxAbort(StorageError, 'release $issueId: read back the released row: $message');
		};

		tx.markDirty(issueTable);
		tx.markDirty(eventTable);
		final commitMessage = commitNow ? formatAutoCommitMessage("unclaim", actor, []) : "";
		return TxCommit({issue: afterItem, isWisp: isWisp}, commitMessage);
	}

	/** Core atomic claim body shared by `claimIssueInTx` and `claimReadyIssueInTx`. */
	static function claimOneInTx(tx:UnitOfWorkTx, issueId:String, actor:String, nodeId:String, nowOverride:Null<Time>, rowLockOverride:Null<String>,
			hydrateReadyCounts:Bool, beadsDir:Null<String>):ClaimAttempt {
		final loaded = switch loadIssueAndLabels(tx, issueId) {
			case LoadedIssue(wisp, fields, labels):
				{isWisp: wisp, oldIssue: fields, oldLabels: labels};
			case LoadNotFound:
				return ClaimAttemptFailed(NotFound, 'failed to get issue for claim: not found: issue $issueId');
			case LoadError(message):
				return ClaimAttemptFailed(StorageError, 'failed to get issue for claim: $message');
		};
		final isWisp = loaded.isWisp;
		final oldIssue = loaded.oldIssue;
		final oldLabels = loaded.oldLabels;

		final issueTable = isWisp ? "wisps" : "issues";
		final eventTable = isWisp ? "wisp_events" : "events";

		final claimableStatuses = resolveClaimableSourceStatuses(tx);
		final pools = switch readConfigSettingInTx(tx, "claim.pools") {
			case Failure(message): return ClaimAttemptFailed(StorageError, 'failed to resolve claim pools: $message');
			case Success(raw): parseClaimPools(raw);
		};

		final assigneeOk = oldIssue.assignee == "" || actorMatches(oldIssue.assignee, actor) || isPoolAssignee(oldIssue.assignee, pools);

		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowAux = now.format(AUX_TIME_LAYOUT);
		final newRowLock = rowLockOverride != null ? parseNativeInt64(rowLockOverride) : freshRowLock();
		final oldRowLock = parseNativeInt64(oldIssue.revision.wireValue());

		var rowsAffected = parseNativeInt64("0");
		if (assigneeOk) {
			final placeholders = [for (_ in 0...claimableStatuses.length) "?"].join(", ");
			final args = new Array<go.NativeAny>();
			args.push(go.NativeAny.ofString(actor));
			args.push(go.NativeAny.ofString(nowAux));
			if (oldIssue.startedAt == "")
				args.push(go.NativeAny.ofString(nowAux));
			args.push(ofNativeInt64(newRowLock));
			args.push(go.NativeAny.ofString(issueId));
			args.push(ofNativeInt64(oldRowLock));
			for (status in claimableStatuses)
				args.push(go.NativeAny.ofString(status));

			final sql = oldIssue.startedAt == "" ? 'UPDATE $issueTable SET assignee = ?, status = \'in_progress\', updated_at = ?, started_at = ?, row_lock = ? WHERE id = ? AND row_lock = ? AND status IN ($placeholders)' : 'UPDATE $issueTable SET assignee = ?, status = \'in_progress\', updated_at = ?, row_lock = ? WHERE id = ? AND row_lock = ? AND status IN ($placeholders)';

			final execResult = tx.execAny(sql, args);
			if (execResult.error != null)
				return ClaimAttemptFailed(StorageError, 'failed to claim issue: ${execResult.error.text()}');
			final affected = execResult.result.rowsAffected();
			if (affected.error != null)
				return ClaimAttemptFailed(StorageError, 'failed to get rows affected: ${affected.error.text()}');
			rowsAffected = affected.value;
		}

		if (rowsAffected == parseNativeInt64("0")) {
			return switch readClaimState(tx, issueTable, issueId) {
				case ClaimStateError(message):
					ClaimAttemptFailed(StorageError, 'failed to get current claim state: $message');
				case ClaimStateValue(currentAssignee, currentStatus):
					// Idempotent re-claim by the same actor (including canonicalized Gas Town spellings).
					if (actorMatches(currentAssignee, actor) && currentStatus == "in_progress") {
						final item = buildReturnedItem(tx, oldIssue, oldLabels, isWisp, hydrateReadyCounts);
						switch item {
							case Failure(message): ClaimAttemptFailed(StorageError, message);
							case Success(value): ClaimAttemptWon(value, false, isWisp);
						}
					} else {
						var isAlreadyClaimed = false;
						final refusal = if (currentAssignee != "" && !actorMatches(currentAssignee, actor)) {
							if (isPoolAssignee(currentAssignee, pools)) {
								'issue is not claimable: status is $currentStatus';
							} else if (currentStatus == "open") {
								isAlreadyClaimed = true;
								'issue already claimed: already assigned to ${goQuote(currentAssignee)} — coordinate with the holder; if their claim is abandoned (crashed agent), lease expiry will surface it for bd reclaim';
							} else {
								isAlreadyClaimed = true;
								'issue already claimed by $currentAssignee';
							}
						} else {
							'issue is not claimable: status is $currentStatus';
						};
						ClaimAttemptConflict({
							alreadyClaimed: isAlreadyClaimed,
							message: refusal,
							assignee: currentAssignee,
							status: currentStatus
						});
					}
			};
		}

		// Grant 5-minute lease on durable claims (wisps are never leased).
		if (!isWisp) {
			final fiveMin = TimePkg.parseDuration("5m").value1;
			final expiresAux = now.add(fiveMin).utc().format(AUX_TIME_LAYOUT);
			final leaseExec = tx.execNative("INSERT INTO leases (issue_id, holder, granted_at, lease_expires_at, heartbeat_at, granted_node) VALUES (?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE holder = VALUES(holder), granted_at = VALUES(granted_at), lease_expires_at = VALUES(lease_expires_at), heartbeat_at = VALUES(heartbeat_at), granted_node = VALUES(granted_node)",
				issueId, actor, nowAux, expiresAux, nowAux, nodeId);
			if (leaseExec.error != null)
				return ClaimAttemptFailed(StorageError, 'upsert lease for $issueId: ${leaseExec.error.text()}');
		}

		// Record `claimed` audit event with full oldIssue JSON snapshot and compact new updates JSON.
		final oldJson = switch ExportIssueLine.renderIssueSnapshot(oldIssue, oldLabels) {
			case Failure(message): return ClaimAttemptFailed(StorageError, message);
			case Success(value): value;
		};
		final newJson = '{"assignee":${Json.stringify(actor)},"status":"in_progress"}';
		final eventErr = insertFullDerivedEvent(tx, eventTable, isWisp, issueId, EVENT_CLAIMED, actor, oldJson, newJson, nowAux);
		if (eventErr != null)
			return ClaimAttemptFailed(StorageError, 'failed to record claim event: $eventErr');

		if (beadsDir != null && beadsDir != "" && SqlDeleteWriter.isEventsJournalEnabled(beadsDir)) {
			final journalErr = SqlDeleteWriter.recordIssueEventJournalInTx(tx, "update", issueId);
			if (journalErr != null)
				return ClaimAttemptFailed(StorageError, journalErr);
		}

		// Re-read post-claim row inside the same transaction so returned timestamps, lease, and row_lock are exact.
		final afterLoaded = loadIssueAndLabels(tx, issueId);
		final afterFields = switch afterLoaded {
			case LoadedIssue(_, fields, _): fields;
			case LoadNotFound: return ClaimAttemptFailed(StorageError, 'get claimed issue: not found: issue $issueId');
			case LoadError(message): return ClaimAttemptFailed(StorageError, 'get claimed issue: $message');
		};

		tx.markDirty(issueTable);
		tx.markDirty(eventTable);

		return switch buildReturnedItem(tx, afterFields, oldLabels, isWisp, hydrateReadyCounts) {
			case Failure(message): ClaimAttemptFailed(StorageError, message);
			case Success(value): ClaimAttemptWon(value, true, isWisp);
		};
	}

	static function buildReturnedItem(tx:UnitOfWorkTx, fields:SqlIssueFields, labels:Array<String>, isWisp:Bool,
			hydrateReadyCounts:Bool):StoreResult<IssueListItem> {
		if (!hydrateReadyCounts)
			return Success(issueListItemFromFields(fields, labels, [], 0, 0, 0, ""));

		final depTable = isWisp ? "wisp_dependencies" : "dependencies";
		final commentTable = isWisp ? "wisp_comments" : "comments";

		final depRecords = switch SqlReadyWorkReader.readDependencyRecords(tx.context, tx.readTxForQuery(), [fields.id]) {
			case Failure(message): return Failure('hydrate ready row ${fields.id}: dependency records: $message');
			case Success(value): value;
		};
		final rawDeps = depRecords.get(fields.id);
		final dependencies = new Array<IssueListDependency>();
		var depCount = 0;
		var parentId = "";
		if (rawDeps != null) {
			for (row in rawDeps) {
				dependencies.push({
					id: "",
					issueId: row.issueId,
					dependsOnId: row.dependsOnId,
					dependencyType: row.type,
					createdAt: row.createdAt,
					createdBy: row.createdBy,
					metadata: row.metadata,
					threadId: row.threadId
				});
				if (row.type == "blocks")
					depCount++;
				if (row.type == "parent-child" && parentId == "")
					parentId = row.dependsOnId;
			}
		}

		final primaryDependents = switch readScalarCount(tx,
			'SELECT COUNT(*) FROM $depTable WHERE ${SqlIssueFilter.DEPENDENCY_TARGET} = ? AND type = \'blocks\'', fields.id) {
			case Failure(message): return Failure('hydrate ready row ${fields.id}: dependent counts: $message');
			case Success(value): value;
		};
		final crossPlaneDependents = if (isWisp) {
			0;
		} else switch readScalarCount(tx, 'SELECT COUNT(*) FROM wisp_dependencies WHERE ${SqlIssueFilter.DEPENDENCY_TARGET} = ? AND type = \'blocks\'',
			fields.id) {
			case Failure(message): return Failure('hydrate ready row ${fields.id}: wisp dependent counts: $message');
			case Success(value): value;
		};
		final dependentCount = primaryDependents + crossPlaneDependents;

		final commentCount = switch readScalarCount(tx, 'SELECT COUNT(*) FROM $commentTable WHERE issue_id = ?', fields.id) {
			case Failure(message): return Failure('hydrate ready row ${fields.id}: comment counts: $message');
			case Success(value): value;
		};
		return Success(issueListItemFromFields(fields, labels, dependencies, depCount, dependentCount, commentCount, parentId));
	}

	static function issueListItemFromFields(fields:SqlIssueFields, labels:Array<String>, dependencies:Array<IssueListDependency>, dependencyCount:Int,
			dependentCount:Int, commentCount:Int, parent:String):IssueListItem {
		final related = relatedIssueFromSql(fields, labels, "");
		return {
			id: related.id,
			title: related.title,
			description: related.description,
			design: related.design,
			acceptanceCriteria: related.acceptanceCriteria,
			notes: related.notes,
			specId: related.specId,
			status: related.status,
			priority: related.priority,
			issueType: related.issueType,
			assignee: related.assignee,
			owner: related.owner,
			estimatedMinutes: related.estimatedMinutes,
			createdAt: related.createdAt,
			createdBy: related.createdBy,
			updatedAt: related.updatedAt,
			startedAt: related.startedAt,
			closedAt: related.closedAt,
			closeReason: related.closeReason,
			closedBySession: related.closedBySession,
			dueAt: related.dueAt,
			deferUntil: related.deferUntil,
			externalRef: related.externalRef,
			sourceSystem: related.sourceSystem,
			metadata: related.metadata,
			wispType: related.wispType,
			moleculeType: related.moleculeType,
			longFields: related.longFields,
			labels: related.labels,
			dependencies: dependencies,
			dependencyCount: dependencyCount,
			dependentCount: dependentCount,
			commentCount: commentCount,
			parent: parent,
			blockedBy: [],
			blocks: [],
			blockingParent: ""
		};
	}

	static function loadIssueAndLabels(tx:UnitOfWorkTx, issueId:String):IssueRowLoad {
		final wispRow = readIssueFieldsFromQuery(tx, SQL_READ_WISP, issueId, true);
		switch wispRow {
			case RowFound(fields):
				final labels = switch readLabelsInTx(tx, "wisp_labels", issueId) {
					case Failure(message): return LoadError(message);
					case Success(value): value;
				};
				return LoadedIssue(true, fields, labels);
			case RowError(message):
				return LoadError(message);
			case RowMissing:
		}

		return switch readIssueFieldsFromQuery(tx, SQL_READ_ISSUE, issueId, false) {
			case RowFound(fields):
				final labels = switch readLabelsInTx(tx, "labels", issueId) {
					case Failure(message): return LoadError(message);
					case Success(value): value;
				};
				LoadedIssue(false, fields, labels);
			case RowMissing:
				LoadNotFound;
			case RowError(message):
				LoadError(message);
		};
	}

	static function readIssueFieldsFromQuery(tx:UnitOfWorkTx, query:String, issueId:String, ignoreMissingTable:Bool):IssueRowSingle {
		final queried = tx.queryNative(query, issueId);
		if (queried.error != null) {
			if (ignoreMissingTable && isTableNotExist(queried.error))
				return RowMissing;
			return RowError(queried.error.text());
		}
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return (ignoreMissingTable && isTableNotExist(rowErr)) ? RowMissing : RowError(rowErr.text());
			if (closeErr != null)
				return (ignoreMissingTable && isTableNotExist(closeErr)) ? RowMissing : RowError(closeErr.text());
			return RowMissing;
		}
		return switch scanSqlIssueFieldsNative(rows, issueId) {
			case SqlIssueScanFailure(error):
				rows.closeNative();
				(ignoreMissingTable && isTableNotExist(error)) ? RowMissing : RowError(error.text());
			case SqlIssueDecodeFailure(message):
				rows.closeNative();
				RowError(message);
			case SqlIssueScanned(fields):
				final closeErr = rows.closeNative();
				if (closeErr != null)
					(ignoreMissingTable && isTableNotExist(closeErr)) ?RowMissing:RowError(closeErr.text());
				else
					RowFound(fields);
		};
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

	static function readClaimState(tx:UnitOfWorkTx, issueTable:String, issueId:String):ClaimStateLookup {
		final queried = tx.queryNative('SELECT assignee, status FROM $issueTable WHERE id = ?', issueId);
		if (queried.error != null)
			return ClaimStateError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.closeNative();
			return ClaimStateError(rowErr != null ? rowErr.text() : 'issue $issueId not found');
		}
		final assignee = new NullString();
		final status = new NullString();
		final scanErr = rows.scanNative(assignee, status);
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return ClaimStateError(scanErr.text());
		if (rowErr != null)
			return ClaimStateError(rowErr.text());
		if (closeErr != null)
			return ClaimStateError(closeErr.text());
		return ClaimStateValue(assignee.valid ? assignee.string : "", status.valid ? status.string : "");
	}

	/** Mirrors upstream `ClaimableSourceStatusesInTx`: `"open"` + `category == "active"` custom statuses. */
	static function resolveClaimableSourceStatuses(tx:UnitOfWorkTx):Array<String> {
		final statuses = ["open"];
		switch SqlCustomConfigReader.readCustomStatuses(tx.context, tx.readTxForQuery()) {
			case NoStoredStatuses:
			case StoredStatuses(customs):
				for (custom in customs)
					if (custom.category == "active" && statuses.indexOf(custom.name) < 0)
						statuses.push(custom.name);
		}
		return statuses;
	}

	static function readConfigSettingInTx(tx:UnitOfWorkTx, key:String):StoreResult<String> {
		final queried = tx.queryNative("SELECT value FROM config WHERE `key` = ?", key);
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return Success("");
			return Failure(queried.error.text());
		}
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure(rowErr.text());
			if (closeErr != null)
				return Failure(closeErr.text());
			return Success("");
		}
		final value = new NullString();
		final scanErr = rows.scanNative(value);
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return Failure(scanErr.text());
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		return Success(value.valid ? value.string : "");
	}

	static function readScalarCount(tx:UnitOfWorkTx, sql:String, id:String):StoreResult<Int> {
		final queried = tx.queryNative(sql, id);
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return Success(0);
			return Failure(queried.error.text());
		}
		final rows = queried.rows;
		final count = new NullInt64();
		if (rows.next()) {
			final scanErr = rows.scanNative(count);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		if (!count.valid)
			return Success(0);
		final parsed = Std.parseInt(NativeIntegers.fromInt64(count.value).wireValue());
		return Success(parsed == null ? 0 : parsed);
	}

	/**
		Mirrors upstream `RecordFullEventInTable` -> `InsertDerivedEvent`
		(`internal/storage/issueops/update.go:1028`, `derivedid.go:110-161`).
	**/
	static function insertFullDerivedEvent(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, eventType:String, actor:String, oldValue:String,
			newValue:String, createdAt:String):Null<String> {
		var commentVal:Null<String> = null;
		if (isWisp)
			commentVal = "";
		final digest = DerivedRowId.digest([issueId, eventType, actor, oldValue, newValue, commentVal, createdAt]);

		final scanSql = isWisp ? 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = ? AND new_value = ? AND comment = \'\' AND created_at = ?' : 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = ? AND new_value = ? AND comment IS NULL AND created_at = ?';
		final queried = tx.queryNative(scanSql, issueId, eventType, actor, oldValue, newValue, createdAt);
		if (queried.error != null)
			return 'scan same-content events in $eventTable: ${queried.error.text()}';
		final rows = queried.rows;
		final taken = new Map<String, Bool>();
		while (rows.next()) {
			final scanned = new NullString();
			final scanErr = rows.scanNative(scanned);
			if (scanErr != null) {
				rows.closeNative();
				return 'scan same-content events in $eventTable: ${scanErr.text()}';
			}
			if (scanned.valid)
				taken.set(scanned.string, true);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'scan same-content events in $eventTable: ${rowErr.text()}';
		if (closeErr != null)
			return 'scan same-content events in $eventTable: ${closeErr.text()}';

		final id = DerivedRowId.firstFree(eventTable, digest, taken);
		final insertSql = isWisp ? 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, \'\', ?)' : 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, NULL, ?)';
		final inserted = tx.execNative(insertSql, id, issueId, eventType, actor, oldValue, newValue, createdAt);
		if (inserted.error != null)
			return 'record event in $eventTable: ${inserted.error.text()}';
		return null;
	}

	/**
		Appends a structured reason comment for `bd unclaim --reason` matching
		upstream `AddIssueCommentInTx` (`NextLiveCommentTime` + `InsertDerivedComment`).
	**/
	static function appendReasonCommentInTx(tx:UnitOfWorkTx, commentTable:String, issueId:String, author:String, text:String, now:Time):Null<String> {
		final oneSecond = TimePkg.duration(ONE_SECOND_NANOS);
		final baseTime = now.utc().truncate(oneSecond);
		final maxQuery = tx.queryNative('SELECT MAX(created_at) FROM $commentTable WHERE issue_id = ?', issueId);
		if (maxQuery.error != null)
			return 'read newest comment time from $commentTable: ${maxQuery.error.text()}';
		final maxRows = maxQuery.rows;
		final latest = new NullTime();
		if (maxRows.next()) {
			final scanErr = maxRows.scanNative(latest);
			if (scanErr != null) {
				maxRows.closeNative();
				return 'read newest comment time from $commentTable: ${scanErr.text()}';
			}
		}
		final maxRowErr = maxRows.errNative();
		final maxCloseErr = maxRows.closeNative();
		if (maxRowErr != null)
			return 'read newest comment time from $commentTable: ${maxRowErr.text()}';
		if (maxCloseErr != null)
			return 'read newest comment time from $commentTable: ${maxCloseErr.text()}';

		final effectiveTime = if (!latest.valid) {
			baseTime;
		} else {
			final newest = latest.time.utc().truncate(oneSecond);
			newest.before(baseTime) ? baseTime : newest.add(oneSecond);
		};
		final createdAtText = effectiveTime.utc().format(AUX_TIME_LAYOUT);

		final existsQuery = tx.queryNative('SELECT id FROM $commentTable WHERE issue_id = ? AND author = ? AND text = ? AND created_at = ? ORDER BY id LIMIT 1',
			issueId, author, text,
			createdAtText);
		if (existsQuery.error != null)
			return 'check comment existence in $commentTable: ${existsQuery.error.text()}';
		final existsRows = existsQuery.rows;
		final alreadyExists = existsRows.next();
		final existsRowErr = existsRows.errNative();
		final existsCloseErr = existsRows.closeNative();
		if (existsRowErr != null)
			return 'check comment existence in $commentTable: ${existsRowErr.text()}';
		if (existsCloseErr != null)
			return 'check comment existence in $commentTable: ${existsCloseErr.text()}';
		if (alreadyExists)
			return null;

		final id = DerivedRowId.newId(commentTable, 0, DerivedRowId.digest([issueId, author, text, createdAtText]));
		final inserted = tx.execNative('INSERT INTO $commentTable (id, issue_id, author, text, created_at) VALUES (?, ?, ?, ?, ?)', id, issueId, author, text,
			createdAtText);
		if (inserted.error != null)
			return 'add comment to $commentTable: ${inserted.error.text()}';
		return null;
	}

	static inline function ofNativeInt64(value:go.NativeInt64):go.NativeAny {
		return cast value;
	}

	static function parseNativeInt64(raw:String):go.NativeInt64 {
		final parsed = StrconvPkg.parseInt(raw, 10, 64);
		if (parsed.value2 == null)
			return parsed.value1;
		return StrconvPkg.parseInt("0", 10, 64).value1;
	}
}

private enum ClaimAttempt {
	ClaimAttemptWon(item:IssueListItem, changed:Bool, isWisp:Bool);
	ClaimAttemptConflict(info:ClaimConflictInfo);
	ClaimAttemptFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum IssueRowLoad {
	LoadedIssue(isWisp:Bool, fields:SqlIssueFields, labels:Array<String>);
	LoadNotFound;
	LoadError(message:String);
}

private enum IssueRowSingle {
	RowFound(fields:SqlIssueFields);
	RowMissing;
	RowError(message:String);
}

private enum ClaimStateLookup {
	ClaimStateValue(assignee:String, status:String);
	ClaimStateError(message:String);
}
