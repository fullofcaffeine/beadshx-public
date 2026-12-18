package beadshx.store;

import beadshx.config.LayeredConfig.goQuote;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlIssueRow.SQL_READ_ISSUE;
import beadshx.store.SqlIssueRow.SQL_READ_WISP;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.SqlIssueRow.SqlIssueNativeScanResult;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;
import beadshx.store.UpdateRules.PersistenceMode;
import beadshx.store.UpdateRules.UpdateFieldValue;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.UpdateRules.UpdateNullableText;
import beadshx.store.UpdateRules.UpdateTxResult;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.Json;

/**
	Haxe-owned SQL implementation of `bd update` with stale-revision / CAS
	protection inside a single unit-of-work transaction (BHX-M09-05).

	Why: mirrors upstream `issueops.ExecuteUpdate` (`execution.go`, `update.go`,
	`update_cas.go`, `aggregate.go`, `close.go`, `persistence.go`, `version.go`)
	so conditional guards (`--if-assignee`, `--if-status`, `expectedVersion`),
	atomic `--claim`, read-merge-write `--append-notes` / metadata edits,
	no-op elision, close-policy enforcement, label/parent edits, persistence
	moves, `row_lock` refresh, lease invalidation, derived audit events,
	`is_blocked` recomputation, and selective Dolt commits execute atomically
	over `UnitOfWorkTx` with zero Go islands and zero upstream Beads imports.

	What: runs purely over `UnitOfWorkTx` with no `cgo` build tag so both
	`go-sqlmock` and embedded Dolt tests exercise the exact same SQL.
**/
@:goNative
final class SqlUpdateWriter {
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final LEASE_TTL_NANOS_SECONDS = 300;
	static inline final EVENT_CLAIMED = "claimed";
	static inline final EVENT_LABEL_ADDED = "label_added";
	static inline final EVENT_LABEL_REMOVED = "label_removed";

	/** Generates a non-zero CSPRNG `int64` for `row_lock` (`issueops.FreshRowLock`). */
	public static function freshRowLock():go.NativeInt64 {
		final hex = StringTools.replace(UuidPkg.newString(), "-", "").substr(0, 15);
		final parsed = StrconvPkg.parseInt(hex, 16, 64);
		if (parsed.value2 == null && parsed.value1 != StrconvPkg.parseInt("0", 10, 64).value1)
			return parsed.value1;
		return StrconvPkg.parseInt("1", 10, 64).value1;
	}

	/**
		Applies one guarded `bd update` mutation atomically inside `tx`
		(`issueops.ExecuteUpdate`).
	**/
	public static function updateIssueInTx(tx:UnitOfWorkTx, request:UpdateIssueRequest, commitNow:Bool, ?nowOverride:Time,
			?rowLockOverride:String):UnitOfWorkBodyOutcome<UpdateTxResult> {
		final reqErr = UpdateRules.validateUpdateRequest(request);
		if (reqErr != null)
			return TxAbort(ValidationFailed, reqErr);

		final loadedBefore = switch loadIssueAndLabelsInTx(tx, request.issueId) {
			case LoadNotFound:
				return TxAbort(NotFound, 'not found: issue ${request.issueId}');
			case LoadError(message):
				return TxAbort(StorageError, message);
			case LoadedIssue(isWisp, fields, labels):
				{isWisp: isWisp, fields: fields, labels: labels};
		};

		// 1. Optimistic version CAS (`CheckVersionInTx`).
		if (request.expectedVersion != null) {
			final actualVer = loadedBefore.fields.revision.wireValue();
			if (actualVer != request.expectedVersion) {
				return TxAbort(CallbackFailed, '${UpdateRules.GUARD_VERSION_MISMATCH_PREFIX} expected ${request.expectedVersion}, got $actualVer');
			}
		}

		// 2. Semantic field CAS (`CheckExpectedFieldsInTx` — `--if-assignee`, `--if-status`).
		if (request.expectedAssigneeSet && !UpdateRules.actorMatches(loadedBefore.fields.assignee, request.expectedAssignee)) {
			return TxAbort(CallbackFailed,
				'${UpdateRules.GUARD_ASSIGNEE_MISMATCH_PREFIX} ${request.issueId} is held by ${goQuote(loadedBefore.fields.assignee)}, expected ${goQuote(request.expectedAssignee)}');
		}
		if (request.expectedStatus != null && loadedBefore.fields.status != request.expectedStatus) {
			return TxAbort(CallbackFailed,
				'${UpdateRules.GUARD_STATUS_MISMATCH_PREFIX} ${request.issueId} has status ${goQuote(loadedBefore.fields.status)}, expected ${goQuote(request.expectedStatus)}');
		}

		// 3. Assignee transfer fence (`AuthorizeAssigneeTransfer`).
		final quickAuthErr = UpdateRules.authorizeAssigneeTransferWithPools(request.issueId, loadedBefore.fields.status, loadedBefore.fields.assignee,
			request.actor, request.patch.assignee, request.expectedAssigneeSet, request.forceAssigneeTransfer, []);
		if (quickAuthErr != null) {
			final pools = switch readConfigSettingInTx(tx, "claim.pools") {
				case Success(raw): UpdateRules.parseClaimPools(raw);
				case Failure(message):
					return TxAbort(StorageError, 'read claim.pools: $message');
			};
			final fullAuthErr = UpdateRules.authorizeAssigneeTransferWithPools(request.issueId, loadedBefore.fields.status, loadedBefore.fields.assignee,
				request.actor, request.patch.assignee, request.expectedAssigneeSet, request.forceAssigneeTransfer, pools);
			if (fullAuthErr != null)
				return TxAbort(CallbackFailed, fullAuthErr);
		}

		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowSql = now.format(AUX_TIME_LAYOUT);
		var changedAny = false;
		var current = loadedBefore;

		// 4. Optional atomic `--claim` (`ClaimIssueInTx`).
		if (request.claim) {
			switch applyClaimInTx(tx, current.isWisp, current.fields, current.labels, request.actor, request.nodeId, now, nowSql, rowLockOverride) {
				case ClaimDone(claimedChanged):
					if (claimedChanged) {
						changedAny = true;
						final issueTable = current.isWisp ? "wisps" : "issues";
						final eventTable = current.isWisp ? "wisp_events" : "events";
						tx.markDirty(issueTable);
						tx.markDirty(eventTable);
					}
					switch loadIssueAndLabelsInTx(tx, request.issueId) {
						case LoadNotFound:
							return TxAbort(NotFound, 'not found: issue ${request.issueId}');
						case LoadError(message):
							return TxAbort(StorageError, message);
						case LoadedIssue(isWisp, fields, labels):
							current = {isWisp: isWisp, fields: fields, labels: labels};
					}
				case ClaimFailed(kind, message):
					return TxAbort(kind, message);
			}
		}

		final issueTable = current.isWisp ? "wisps" : "issues";
		final labelTable = current.isWisp ? "wisp_labels" : "labels";
		final eventTable = current.isWisp ? "wisp_events" : "events";

		// 5. Resolve read-merge-write operations (`--append-notes`, metadata) + filter no-ops.
		final scalarResult = applyScalarUpdatesInTx(tx, current.isWisp, issueTable, eventTable, current.fields, current.labels, request, nowSql,
			rowLockOverride);
		switch scalarResult {
			case ScalarApplied(scalarChanged, durableBlockedChanged):
				if (scalarChanged) {
					changedAny = true;
					tx.markDirty(issueTable);
					tx.markDirty(eventTable);
				}
				if (durableBlockedChanged)
					tx.markDirty("issues");
			case ScalarFailed(kind, message):
				return TxAbort(kind, message);
		}

		// 6. Label patch (`ApplyLabelPatch`).
		switch applyLabelPatchInTx(tx, request.issueId, current.isWisp, labelTable, eventTable, current.labels, request.patch.labels, request.actor, nowSql) {
			case LabelPatchDone(labelsChanged):
				if (labelsChanged) {
					changedAny = true;
					tx.markDirty(labelTable);
					tx.markDirty(eventTable);
				}
			case LabelPatchFailed(kind, message):
				return TxAbort(kind, message);
		}

		// 7. Parent patch (`ApplyParentPatch`).
		switch request.patch.parentId {
			case FieldSet(newParentId):
				switch SqlDependencyWriter.applyParentPatchInTx(tx, request.issueId, current.isWisp, newParentId, request.actor, nowSql) {
					case ParentPatchApplied(parentChanged):
						if (parentChanged) changedAny = true;
					case ParentPatchFailed(kind, message):
						return TxAbort(kind, message);
				}
			case FieldUnset:
		}

		// 8. Persistence mode move (`MoveIssuePersistenceInTx`).
		var finalIsWisp = current.isWisp;
		switch request.patch.persistence {
			case FieldSet(mode):
				final latest = switch loadIssueAndLabelsInTx(tx, request.issueId) {
					case LoadNotFound:
						return TxAbort(NotFound, 'not found: issue ${request.issueId}');
					case LoadError(message):
						return TxAbort(StorageError, message);
					case LoadedIssue(w, f, l): {isWisp: w, fields: f, labels: l};
				};
				switch applyPersistenceMoveInTx(tx, latest.isWisp, latest.fields, mode, rowLockOverride) {
					case PersistenceDone(movedChanged, targetIsWisp):
						if (movedChanged)
							changedAny = true;
						finalIsWisp = targetIsWisp;
					case PersistenceFailed(kind, message):
						return TxAbort(kind, message);
				}
			case FieldUnset:
		}

		// 9. Post-write hydration (`HydrateIssueOperationResult`).
		final hydrated = switch loadIssueAndLabelsInTx(tx, request.issueId) {
			case LoadNotFound:
				return TxAbort(StorageError, 'hydrate updated issue ${request.issueId}: row disappeared');
			case LoadError(message):
				return TxAbort(StorageError, 'hydrate updated issue ${request.issueId}: $message');
			case LoadedIssue(w, f, l):
				finalIsWisp = w;
				buildIssueListItem(f, l);
		};

		final commitMessage = if (commitNow && tx.hasVersionedDirtyTables()) {
			request.provenance != "" ? request.provenance : 'bd: update ${request.issueId}';
		} else {
			"";
		};
		return TxCommit({issue: hydrated, changed: changedAny, isWisp: finalIsWisp}, commitMessage);
	}

	static function applyClaimInTx(tx:UnitOfWorkTx, isWisp:Bool, fields:SqlIssueFields, labels:Array<String>, actor:String, nodeId:String, now:Time,
			nowSql:String, rowLockOverride:Null<String>):ClaimStepOutcome {
		if (fields.status == "in_progress" && UpdateRules.actorMatches(fields.assignee, actor))
			return ClaimDone(false);

		final pools = switch readConfigSettingInTx(tx, "claim.pools") {
			case Success(raw): UpdateRules.parseClaimPools(raw);
			case Failure(message):
				return ClaimFailed(StorageError, 'read claim.pools: $message');
		};
		final activeStatuses = resolveActiveCustomStatusesInTx(tx);
		final statusClaimable = fields.status == "open" || activeStatuses.indexOf(fields.status) >= 0;
		final foreignHolder = fields.assignee != ""
			&& !UpdateRules.isPoolAssignee(fields.assignee, pools)
			&& !UpdateRules.actorMatches(fields.assignee, actor);
		if (foreignHolder) {
			if (fields.status == "open") {
				return ClaimFailed(CallbackFailed,
					'issue already claimed: already assigned to ${goQuote(fields.assignee)} — coordinate with the holder; if their claim is abandoned (crashed agent), lease expiry will surface it for bd reclaim');
			}
			return ClaimFailed(CallbackFailed, 'issue already claimed by ${fields.assignee}');
		}
		if (!statusClaimable) {
			return ClaimFailed(CallbackFailed, 'issue not claimable: status ${fields.status}');
		}

		final issueTable = isWisp ? "wisps" : "issues";
		final eventTable = isWisp ? "wisp_events" : "events";
		final nextLock = resolveRowLock(rowLockOverride);
		final expectedLock = parseInt64OrZero(fields.revision.wireValue());
		final upd = tx.execNative('UPDATE $issueTable SET assignee = ?, status = \'in_progress\', started_at = COALESCE(started_at, ?), updated_at = ?, row_lock = ? WHERE id = ? AND row_lock = ?',
			actor, nowSql, nowSql, nextLock, fields.id, expectedLock);
		if (upd.error != null)
			return ClaimFailed(StorageError, 'claim issue ${fields.id}: ${upd.error.text()}');
		if (upd.result != null) {
			final affected = upd.result.rowsAffected();
			if (affected.error == null && NativeIntegers.fromInt64(affected.value).wireValue() == "0")
				return ClaimFailed(CallbackFailed, 'issue already claimed: concurrent modification on ${fields.id}');
		}

		if (!isWisp) {
			final expiresSql = now.add(TimePkg.parseDuration('${LEASE_TTL_NANOS_SECONDS}s').value1).utc().format(AUX_TIME_LAYOUT);
			final leaseErr = upsertLeaseInTx(tx, fields.id, actor, nodeId, expiresSql, nowSql);
			if (leaseErr != null)
				return ClaimFailed(StorageError, leaseErr);
		}

		final oldJson = encodeCompactIssueJson(fields, labels);
		final newJson = '{"assignee":${Json.stringify(actor)},"status":"in_progress"}';
		final eventErr = insertFullDerivedEvent(tx, eventTable, isWisp, fields.id, EVENT_CLAIMED, actor, oldJson, newJson, nowSql);
		if (eventErr != null)
			return ClaimFailed(StorageError, 'failed to record claimed event: $eventErr');
		return ClaimDone(true);
	}

	static function applyScalarUpdatesInTx(tx:UnitOfWorkTx, isWisp:Bool, issueTable:String, eventTable:String, current:SqlIssueFields, labels:Array<String>,
			request:UpdateIssueRequest, nowSql:String, rowLockOverride:Null<String>):ScalarStepOutcome {
		final patch = request.patch;

		// Resolve append-notes against current row inside tx.
		final effectiveNotes:UpdateFieldValue<String> = switch patch.appendNotes {
			case FieldSet(appendText):
				final combined = current.notes != "" ? '${current.notes}\n$appendText' : appendText;
				FieldSet(combined);
			case FieldUnset:
				patch.notes;
		};

		// Resolve metadata merge/set/unset against current row inside tx.
		var candidateMetadata:Null<String> = null;
		final metaPatch = patch.metadata;
		if (metaPatch.mergeJson != null || metaPatch.setEntries.length > 0 || metaPatch.unsetKeys.length > 0) {
			switch JsonValue.applyMetadataPatch(current.metadata.wireValue(), metaPatch.mergeJson, metaPatch.setEntries, metaPatch.unsetKeys) {
				case Failure(message):
					return ScalarFailed(ValidationFailed, 'validation failed: $message');
				case Success(merged):
					if (merged.changed)
						candidateMetadata = merged.json;
			}
		}

		// Filter unchanged fields (`DiscardNoopIssueUpdates`).
		final changedKeys = new Array<String>();
		final setClauses = new Array<String>();
		final args = new Array<Dynamic>();
		final newEventFields = new Array<String>();

		var statusChanged = false;
		var newStatus = current.status;
		var assigneeChanged = false;
		var newAssignee = current.assignee;
		var explicitClosedBySession = false;
		var candidateIssueType:Null<String> = null;

		inline function addStringChange(col:String, field:UpdateFieldValue<String>, cur:String):Bool {
			return switch field {
				case FieldSet(val) if (val != cur):
					changedKeys.push(col);
					setClauses.push('`$col` = ?');
					args.push(val);
					newEventFields.push('${Json.stringify(col)}:${Json.stringify(val)}');
					true;
				case _:
					false;
			};
		}

		addStringChange("title", patch.title, current.title);
		addStringChange("description", patch.description, current.description);
		addStringChange("design", patch.design, current.design);
		addStringChange("acceptance_criteria", patch.acceptanceCriteria, current.acceptanceCriteria);
		addStringChange("notes", effectiveNotes, current.notes);
		addStringChange("spec_id", patch.specId, current.specId);
		addStringChange("await_id", patch.awaitId, current.awaitId);
		if (addStringChange("status", patch.status, current.status)) {
			statusChanged = true;
			switch patch.status {
				case FieldSet(val):
					newStatus = val;
				case FieldUnset:
			}
		}
		switch patch.priority {
			case FieldSet(val) if (JsonInteger.fromInt(val).wireValue() != current.priority.wireValue()):
				changedKeys.push("priority");
				setClauses.push("`priority` = ?");
				args.push(val);
				newEventFields.push('"priority":$val');
			case _:
		}
		if (addStringChange("issue_type", patch.issueType, current.issueType)) {
			switch patch.issueType {
				case FieldSet(val):
					candidateIssueType = val;
				case FieldUnset:
			}
		}
		if (addStringChange("assignee", patch.assignee, current.assignee)) {
			assigneeChanged = true;
			switch patch.assignee {
				case FieldSet(val):
					newAssignee = val;
				case FieldUnset:
			}
		}
		addStringChange("owner", patch.owner, current.owner);
		if (addStringChange("closed_by_session", patch.closedBySession, current.closedBySession)) {
			explicitClosedBySession = true;
		}
		switch patch.estimatedMinutes {
			case FieldSet(val):
				final matchesCurrent = switch current.estimatedMinutes {
					case IntegerPresent(cur) if (cur.wireValue() == Std.string(val)): true;
					case _: false;
				};
				if (!matchesCurrent) {
					changedKeys.push("estimated_minutes");
					setClauses.push("`estimated_minutes` = ?");
					args.push(val);
					newEventFields.push('"estimated_minutes":$val');
				}
			case FieldUnset:
		}
		switch patch.externalRef {
			case NullableUnset:
			case NullableClear:
				if (current.externalRef != null) {
					changedKeys.push("external_ref");
					setClauses.push("`external_ref` = ?");
					args.push(null);
					newEventFields.push('"external_ref":null');
				}
			case NullableSet(val):
				if (current.externalRef == null || current.externalRef != val) {
					changedKeys.push("external_ref");
					setClauses.push("`external_ref` = ?");
					args.push(val);
					newEventFields.push('"external_ref":${Json.stringify(val)}');
				}
		}
		switch patch.dueAt {
			case NullableUnset:
			case NullableClear:
				if (current.dueAt != "") {
					changedKeys.push("due_at");
					setClauses.push("`due_at` = ?");
					args.push(null);
					newEventFields.push('"due_at":null');
				}
			case NullableSet(sqlUtc):
				if (!timestampsMatch(current.dueAt, sqlUtc)) {
					changedKeys.push("due_at");
					setClauses.push("`due_at` = ?");
					args.push(sqlUtc);
					newEventFields.push('"due_at":${Json.stringify(sqlUtcToRfc3339(sqlUtc))}');
				}
		}
		switch patch.deferUntil {
			case NullableUnset:
			case NullableClear:
				if (current.deferUntil != "") {
					changedKeys.push("defer_until");
					setClauses.push("`defer_until` = ?");
					args.push(null);
					newEventFields.push('"defer_until":null');
				}
			case NullableSet(sqlUtc):
				if (!timestampsMatch(current.deferUntil, sqlUtc)) {
					changedKeys.push("defer_until");
					setClauses.push("`defer_until` = ?");
					args.push(sqlUtc);
					newEventFields.push('"defer_until":${Json.stringify(sqlUtcToRfc3339(sqlUtc))}');
				}
		}
		if (candidateMetadata != null) {
			changedKeys.push("metadata");
			setClauses.push("`metadata` = ?");
			args.push(candidateMetadata);
			newEventFields.push('"metadata":$candidateMetadata');
		}

		// True no-op: nothing changed.
		if (changedKeys.length == 0)
			return ScalarApplied(false, false);

		// Enforce close policy when crossing from non-done into done category.
		if (statusChanged) {
			final doneStatuses = resolveDoneCategoryStatusesInTx(tx);
			final oldDone = current.status == "closed" || doneStatuses.exists(current.status);
			final newDone = newStatus == "closed" || doneStatuses.exists(newStatus);
			if (!oldDone && newDone) {
				final policyErr = enforceClosePolicyInTx(tx, current.id, isWisp, request.forceClosePolicy);
				if (policyErr != null)
					return ScalarFailed(policyErr.kind, policyErr.message);
			}
		}

		// Validate issue_type against built-in + DB/YAML custom types inside tx.
		if (candidateIssueType != null) {
			final customTypes = loadCustomTypesInTx(tx, request.yamlCustomTypes);
			if (!UpdateRules.isValidIssueTypeWithCustom(candidateIssueType, customTypes))
				return ScalarFailed(ValidationFailed, 'validation failed: invalid issue type $candidateIssueType');
		}

		// Build full SQL UPDATE statement (`updated_at` first, then columns, lifecycle defaults, `row_lock`).
		final fullClauses = ["updated_at = ?"];
		final fullArgs:Array<Dynamic> = [nowSql];
		for (c in setClauses)
			fullClauses.push(c);
		for (a in args)
			fullArgs.push(a);

		// Auto-clear `pinned` when status leaves `"pinned"`.
		if (statusChanged && current.pinned && newStatus != "pinned") {
			fullClauses.push("`pinned` = ?");
			fullArgs.push(false);
		}

		// `ManageClosedAt`: bring closed_at / close_reason / closed_by_session along with status transitions.
		if (statusChanged) {
			if (newStatus == "closed") {
				fullClauses.push("closed_at = ?");
				fullArgs.push(nowSql);
				fullClauses.push("close_reason = ?");
				fullArgs.push("");
				if (!explicitClosedBySession) {
					fullClauses.push("closed_by_session = ?");
					fullArgs.push("");
				}
			} else if (current.status == "closed") {
				fullClauses.push("closed_at = ?");
				fullArgs.push(null);
				fullClauses.push("close_reason = ?");
				fullArgs.push("");
				if (!explicitClosedBySession) {
					fullClauses.push("closed_by_session = ?");
					fullArgs.push("");
				}
			}
		}

		// `ManageStartedAt`: auto-set started_at when transitioning into in_progress if unset.
		if (statusChanged && newStatus == "in_progress" && current.startedAt == "") {
			fullClauses.push("started_at = ?");
			fullArgs.push(nowSql);
		}

		// Always rewrite `row_lock` on every mutating update (`freshRowLock` invariant).
		fullClauses.push("row_lock = ?");
		fullArgs.push(resolveRowLock(rowLockOverride));
		fullArgs.push(current.id);

		final updateSql = 'UPDATE $issueTable SET ${fullClauses.join(", ")} WHERE id = ?';
		final upd = tx.execNative(updateSql, ...fullArgs);
		if (upd.error != null)
			return ScalarFailed(StorageError, 'failed to update issue: ${upd.error.text()}');

		if (UpdateRules.shouldClearLeaseOnUpdate(current.status, current.assignee, statusChanged, newStatus, assigneeChanged, newAssignee)) {
			final leaseDelErr = deleteLeaseInTx(tx, current.id);
			if (leaseDelErr != null)
				return ScalarFailed(StorageError, leaseDelErr);
		}

		// Record full derived audit event (`updated` / `status_changed` / `closed` / `reopened`).
		final eventType = UpdateRules.determineEventType(current.status, statusChanged, newStatus);
		final oldJson = encodeCompactIssueJson(current, labels);
		newEventFields.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		final newJson = '{${newEventFields.join(",")}}';
		final eventErr = insertFullDerivedEvent(tx, eventTable, isWisp, current.id, eventType, request.actor, oldJson, newJson, nowSql);
		if (eventErr != null)
			return ScalarFailed(StorageError, 'failed to record event: $eventErr');

		// Recompute `is_blocked` if status crossed active <-> closed/pinned.
		var durableBlockedChanged = false;
		if (statusChanged) {
			final oldActive = current.status != "closed" && current.status != "pinned";
			final newActive = newStatus != "closed" && newStatus != "pinned";
			if (oldActive != newActive) {
				switch SqlBlockedState.affectedByStatusChangeInTx(tx, current.id, isWisp) {
					case AffectedFound(affected):
						switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
							case BlockedUpdated(issuesChanged):
								durableBlockedChanged = issuesChanged;
							case BlockedUpdateError(message):
								return ScalarFailed(StorageError, 'recompute is_blocked after status change for ${current.id}: $message');
						}
					case AffectedError(message):
						return ScalarFailed(StorageError, 'affected by status change for ${current.id}: $message');
				}
			}
		}

		return ScalarApplied(true, durableBlockedChanged);
	}

	static function applyLabelPatchInTx(tx:UnitOfWorkTx, issueId:String, isWisp:Bool, labelTable:String, eventTable:String, existingLabels:Array<String>,
			patch:UpdateRules.UpdateLabelPatch, actor:String, createdAt:String):LabelPatchStepOutcome {
		final hasReplace = switch patch.replace {
			case FieldSet(_): true;
			case FieldUnset: false;
		};
		if (!hasReplace && patch.add.length == 0 && patch.remove.length == 0)
			return LabelPatchDone(false);

		final existing = new Map<String, Bool>();
		for (label in existingLabels)
			existing.set(label, true);

		final target = new Map<String, Bool>();
		switch patch.replace {
			case FieldSet(replaced):
				for (label in replaced)
					if (label != "")
						target.set(label, true);
			case FieldUnset:
				for (label in existing.keys())
					target.set(label, true);
		}
		for (label in patch.add)
			if (label != "")
				target.set(label, true);
		for (label in patch.remove)
			target.remove(label);

		final toRemove = new Array<String>();
		for (label in existing.keys())
			if (!target.exists(label))
				toRemove.push(label);
		final toAdd = new Array<String>();
		for (label in target.keys())
			if (!existing.exists(label))
				toAdd.push(label);

		if (toRemove.length == 0 && toAdd.length == 0)
			return LabelPatchDone(false);

		toRemove.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		toAdd.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);

		for (label in toAdd) {
			final lenErr = SqlLabelWriter.checkLabelLength(label);
			if (lenErr != null)
				return LabelPatchFailed(ValidationFailed, lenErr);
		}

		for (label in toRemove) {
			final del = tx.execNative('DELETE FROM $labelTable WHERE issue_id = ? AND label = ?', issueId, label);
			if (del.error != null)
				return LabelPatchFailed(StorageError, 'remove label: ${del.error.text()}');
			final evErr = SqlLabelWriter.insertDerivedAuditEvent(tx, eventTable, isWisp, issueId, EVENT_LABEL_REMOVED, actor, 'Removed label: $label',
				createdAt);
			if (evErr != null)
				return LabelPatchFailed(StorageError, 'record label_removed event: $evErr');
		}
		for (label in toAdd) {
			final ins = tx.execNative('INSERT IGNORE INTO $labelTable (issue_id, label) VALUES (?, ?)', issueId, label);
			if (ins.error != null)
				return LabelPatchFailed(StorageError, 'add label: ${ins.error.text()}');
			final evErr = SqlLabelWriter.insertDerivedAuditEvent(tx, eventTable, isWisp, issueId, EVENT_LABEL_ADDED, actor, 'Added label: $label', createdAt);
			if (evErr != null)
				return LabelPatchFailed(StorageError, 'record label_added event: $evErr');
		}
		return LabelPatchDone(true);
	}

	static function applyPersistenceMoveInTx(tx:UnitOfWorkTx, sourceWisp:Bool, current:SqlIssueFields, mode:PersistenceMode,
			rowLockOverride:Null<String>):PersistenceStepOutcome {
		var ephemeral = false;
		var noHistory = false;
		var storageClass = current.storageClass;
		switch mode {
			case PersistenceEphemeral:
				ephemeral = true;
				noHistory = false;
				if (storageClass == "versioned")
					storageClass = "";
			case PersistenceNoHistory:
				ephemeral = false;
				noHistory = true;
				if (storageClass == "versioned")
					storageClass = "";
			case PersistencePersistent:
				ephemeral = false;
				noHistory = false;
				if (storageClass == "ephemeral")
					storageClass = "";
		}
		final targetWisp = ephemeral || noHistory;
		final currentStorageNorm = current.storageClass == "versioned" ? "" : current.storageClass;
		final targetStorageNorm = storageClass == "versioned" ? "" : storageClass;
		if (sourceWisp == targetWisp && current.ephemeral == ephemeral && current.noHistory == noHistory && currentStorageNorm == targetStorageNorm)
			return PersistenceDone(false, sourceWisp);

		final nextLock = resolveRowLock(rowLockOverride);
		final storageClassParam:Null<String> = targetStorageNorm == "" ? null : targetStorageNorm;
		if (sourceWisp == targetWisp) {
			final table = sourceWisp ? "wisps" : "issues";
			final upd = tx.execNative('UPDATE $table SET ephemeral = ?, no_history = ?, storage_class = ?, row_lock = ? WHERE id = ?', ephemeral, noHistory,
				storageClassParam, nextLock, current.id);
			if (upd.error != null)
				return PersistenceFailed(StorageError, 'normalize local issue persistence: ${upd.error.text()}');
			if (!sourceWisp)
				tx.markDirty("issues");
			return PersistenceDone(true, targetWisp);
		}

		if (!sourceWisp && targetWisp) {
			for (snapTable in ["issue_snapshots", "compaction_snapshots"]) {
				final cnt = readScalarCountInTx(tx, 'SELECT COUNT(*) FROM $snapTable WHERE issue_id = ?', current.id);
				switch cnt {
					case Failure(message):
						return PersistenceFailed(StorageError, 'check retained snapshots in $snapTable: $message');
					case Success(count) if (count > 0):
						return PersistenceFailed(ValidationFailed, 'cannot demote issue ${current.id} with retained snapshots');
					case Success(_):
				}
			}
		}

		final srcTable = sourceWisp ? "wisps" : "issues";
		final dstTable = targetWisp ? "wisps" : "issues";
		// Copy complete row into target plane in a single INSERT ... SELECT with
		// target persistence flags and fresh row_lock so `updated_at` stays preserved
		// (avoiding a follow-up UPDATE that triggers ON UPDATE CURRENT_TIMESTAMP).
		final insertColumns = "id, content_hash, title, description, design, acceptance_criteria, notes, status, priority, issue_type, assignee, estimated_minutes, created_at, created_by, owner, updated_at, started_at, closed_at, external_ref, spec_id, compaction_level, compacted_at, compacted_at_commit, original_size, source_repo, close_reason, closed_by_session, sender, ephemeral, no_history, wisp_type, pinned, is_template, await_type, await_id, timeout_ns, waiters, mol_type, event_kind, actor, target, payload, due_at, defer_until, work_type, source_system, metadata, row_lock, storage_class, is_blocked";
		final selectColumns = "id, content_hash, title, description, design, acceptance_criteria, notes, status, priority, issue_type, assignee, estimated_minutes, created_at, created_by, owner, updated_at, started_at, closed_at, external_ref, spec_id, compaction_level, compacted_at, compacted_at_commit, original_size, source_repo, close_reason, closed_by_session, sender, ?, ?, wisp_type, pinned, is_template, await_type, await_id, timeout_ns, waiters, mol_type, event_kind, actor, target, payload, due_at, defer_until, work_type, source_system, metadata, ?, ?, is_blocked";
		final copyRes = tx.execNative('INSERT INTO $dstTable ($insertColumns) SELECT $selectColumns FROM $srcTable WHERE id = ?', ephemeral, noHistory,
			nextLock, storageClassParam, current.id);
		if (copyRes.error != null)
			return PersistenceFailed(StorageError, 'insert moved issue ${current.id}: ${copyRes.error.text()}');

		// Copy and clean auxiliary rows (labels, dependencies, events, comments, child_counters).
		final auxCopies = [
			{
				src: sourceWisp ? "wisp_labels" : "labels",
				dst: targetWisp ? "wisp_labels" : "labels",
				cols: "issue_id, label",
				key: "issue_id"
			},
			{
				src: sourceWisp ? "wisp_dependencies" : "dependencies",
				dst: targetWisp ? "wisp_dependencies" : "dependencies",
				cols: "id, issue_id, depends_on_issue_id, depends_on_wisp_id, depends_on_external, type, created_at, created_by, metadata, thread_id",
				key: "issue_id"
			},
			{
				src: sourceWisp ? "wisp_events" : "events",
				dst: targetWisp ? "wisp_events" : "events",
				cols: "id, issue_id, event_type, actor, old_value, new_value, comment, created_at",
				key: "issue_id"
			},
			{
				src: sourceWisp ? "wisp_comments" : "comments",
				dst: targetWisp ? "wisp_comments" : "comments",
				cols: "id, issue_id, author, text, created_at",
				key: "issue_id"
			},
			{
				src: sourceWisp ? "wisp_child_counters" : "child_counters",
				dst: targetWisp ? "wisp_child_counters" : "child_counters",
				cols: "parent_id, last_child",
				key: "parent_id"
			}
		];
		for (aux in auxCopies) {
			final auxCopy = tx.execNative('INSERT IGNORE INTO ${aux.dst} (${aux.cols}) SELECT ${aux.cols} FROM ${aux.src} WHERE ${aux.key} = ?', current.id);
			if (auxCopy.error != null) {
				if (!isTableNotExist(auxCopy.error))
					return PersistenceFailed(StorageError, 'copy ${aux.src} to ${aux.dst}: ${auxCopy.error.text()}');
			} else {
				if (auxCopy.result != null) {
					final n = auxCopy.result.rowsAffected();
					if (n.error == null && NativeIntegers.fromInt64(n.value).wireValue() != "0") {
						tx.markDirty(aux.src);
						tx.markDirty(aux.dst);
					}
				}
				final auxDel = tx.execNative('DELETE FROM ${aux.src} WHERE ${aux.key} = ?', current.id);
				if (auxDel.error != null && !isTableNotExist(auxDel.error))
					return PersistenceFailed(StorageError, 'delete ${aux.src}: ${auxDel.error.text()}');
			}
		}

		// Retarget inbound dependencies across both dependency tables.
		final fromCol = sourceWisp ? "depends_on_wisp_id" : "depends_on_issue_id";
		final toCol = targetWisp ? "depends_on_wisp_id" : "depends_on_issue_id";
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			final retarget = tx.execNative('UPDATE $depTable SET $toCol = ?, $fromCol = NULL WHERE $fromCol = ?', current.id, current.id);
			if (retarget.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(retarget.error))
					continue;
				return PersistenceFailed(StorageError, 'retarget inbound $depTable for ${current.id}: ${retarget.error.text()}');
			}
			if (depTable == "dependencies" && retarget.result != null) {
				final n = retarget.result.rowsAffected();
				if (n.error == null && NativeIntegers.fromInt64(n.value).wireValue() != "0")
					tx.markDirty("dependencies");
			}
		}

		if (targetWisp) {
			final leaseErr = deleteLeaseInTx(tx, current.id);
			if (leaseErr != null)
				return PersistenceFailed(StorageError, leaseErr);
		}

		final delSrc = tx.execNative('DELETE FROM $srcTable WHERE id = ?', current.id);
		if (delSrc.error != null)
			return PersistenceFailed(StorageError, 'delete moved issue ${current.id}: ${delSrc.error.text()}');

		tx.markDirty(srcTable);
		tx.markDirty(dstTable);

		switch SqlBlockedState.affectedByStatusChangeInTx(tx, current.id, targetWisp) {
			case AffectedFound(affected):
				switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
					case BlockedUpdated(issuesChanged):
						if (issuesChanged) tx.markDirty("issues");
					case BlockedUpdateError(message):
						return PersistenceFailed(StorageError, 'recompute blocked state after persistence move: $message');
				}
			case AffectedError(message):
				return PersistenceFailed(StorageError, 'affected by persistence move: $message');
		}
		return PersistenceDone(true, targetWisp);
	}

	static function enforceClosePolicyInTx(tx:UnitOfWorkTx, id:String, isWisp:Bool, force:Bool):Null<{kind:UnitOfWorkFailureKind, message:String}> {
		final coordErr = SqlDependencyWriter.touchCloseCoordinationInTx(tx, id);
		if (coordErr != null)
			return {kind: StorageError, message: coordErr};

		final targetCol = isWisp ? "depends_on_wisp_id" : "depends_on_issue_id";
		final durableChildren = readScalarCountInTx(tx,
			'SELECT COUNT(DISTINCT d.issue_id) FROM dependencies AS d JOIN issues AS child ON child.id = d.issue_id WHERE d.$targetCol = ? AND d.type = \'parent-child\' AND child.status != \'closed\'',
			id);
		final durableCount = switch durableChildren {
			case Success(n): n;
			case Failure(message):
				return {kind: StorageError, message: 'count open durable children for $id: $message'};
		};
		final wispChildren = readScalarCountInTx(tx,
			'SELECT COUNT(DISTINCT d.issue_id) FROM wisp_dependencies AS d JOIN wisps AS child ON child.id = d.issue_id WHERE d.$targetCol = ? AND d.type = \'parent-child\' AND child.status != \'closed\' AND NOT EXISTS (SELECT 1 FROM dependencies AS dur WHERE dur.id = d.id)',
			id, true);
		final wispCount = switch wispChildren {
			case Success(n): n;
			case Failure(message):
				return {kind: StorageError, message: 'count open wisp children for $id: $message'};
		};
		final openChildren = durableCount + wispCount;
		if (!force && openChildren > 0) {
			return {kind: ValidationFailed, message: 'cannot close $id: $openChildren open child issue(s); close children first or use --force to override'};
		}

		if (!force) {
			final table = isWisp ? "wisps" : "issues";
			final blockedRes = readScalarCountInTx(tx, 'SELECT is_blocked FROM $table WHERE id = ?', id);
			final isBlocked = switch blockedRes {
				case Success(n): n > 0;
				case Failure(message):
					return {kind: StorageError, message: 'read is_blocked for $id: $message'};
			};
			if (isBlocked) {
				switch SqlBlockedState.listLiveDirectBlockersInTx(tx, id, isWisp) {
					case Failure(message):
						return {kind: StorageError, message: message};
					case Success(blockers) if (blockers.length > 0):
						return {kind: ValidationFailed, message: 'cannot close blocked issue: $id is blocked by [${blockers.join(" ")}]'};
					case Success(_):
				}
			}
		}
		return null;
	}

	static function loadIssueAndLabelsInTx(tx:UnitOfWorkTx, issueId:String):IssueRowLoad {
		switch readIssueFieldsFromQuery(tx, SQL_READ_WISP, issueId, true) {
			case RowFound(fields):
				return switch readLabelsInTx(tx, "wisp_labels", issueId) {
					case Failure(message): LoadError(message);
					case Success(labels): LoadedIssue(true, fields, labels);
				};
			case RowError(message):
				return LoadError(message);
			case RowMissing:
		}
		return switch readIssueFieldsFromQuery(tx, SQL_READ_ISSUE, issueId, false) {
			case RowFound(fields):
				switch readLabelsInTx(tx, "labels", issueId) {
					case Failure(message): LoadError(message);
					case Success(labels): LoadedIssue(false, fields, labels);
				};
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

	static function readScalarCountInTx(tx:UnitOfWorkTx, sql:String, id:String, ignoreMissingTable:Bool = false):StoreResult<Int> {
		final queried = tx.queryNative(sql, id);
		if (queried.error != null) {
			if (ignoreMissingTable && isTableNotExist(queried.error))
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

	static function resolveActiveCustomStatusesInTx(tx:UnitOfWorkTx):Array<String> {
		final statuses = new Array<String>();
		final queried = tx.queryNative("SELECT name, category FROM custom_statuses ORDER BY name");
		if (queried.error == null) {
			final rows = queried.rows;
			while (rows.next()) {
				final name = new NullString();
				final cat = new NullString();
				if (rows.scanNative(name, cat) == null && name.valid && cat.valid && cat.string == "active")
					statuses.push(name.string);
			}
			rows.closeNative();
		}
		switch readConfigSettingInTx(tx, "status.custom") {
			case Success(raw) if (raw != ""):
				for (part in raw.split(",")) {
					final trimmed = goTrimSpace(part);
					final colon = trimmed.indexOf(":");
					if (colon > 0 && goTrimSpace(trimmed.substr(colon + 1)) == "active") {
						final name = goTrimSpace(trimmed.substr(0, colon));
						if (name != "" && statuses.indexOf(name) < 0)
							statuses.push(name);
					}
				}
			case _:
		}
		return statuses;
	}

	static function resolveDoneCategoryStatusesInTx(tx:UnitOfWorkTx):Map<String, Bool> {
		final done = new Map<String, Bool>();
		final queried = tx.queryNative("SELECT name, category FROM custom_statuses ORDER BY name");
		if (queried.error == null) {
			final rows = queried.rows;
			while (rows.next()) {
				final name = new NullString();
				final cat = new NullString();
				if (rows.scanNative(name, cat) == null && name.valid && cat.valid && cat.string == "done")
					done.set(name.string, true);
			}
			rows.closeNative();
		}
		switch readConfigSettingInTx(tx, "status.custom") {
			case Success(raw) if (raw != ""):
				for (part in raw.split(",")) {
					final trimmed = goTrimSpace(part);
					final colon = trimmed.indexOf(":");
					if (colon > 0 && goTrimSpace(trimmed.substr(colon + 1)) == "done") {
						final name = goTrimSpace(trimmed.substr(0, colon));
						if (name != "")
							done.set(name, true);
					}
				}
			case _:
		}
		return done;
	}

	static function loadCustomTypesInTx(tx:UnitOfWorkTx, yamlTypes:Array<String>):Array<String> {
		final types = new Array<String>();
		final seen = new Map<String, Bool>();
		inline function addType(raw:String):Void {
			final name = goTrimSpace(raw);
			if (name != "" && !seen.exists(name)) {
				seen.set(name, true);
				types.push(name);
			}
		}
		final queried = tx.queryNative("SELECT name FROM custom_types ORDER BY name");
		if (queried.error == null) {
			final rows = queried.rows;
			while (rows.next()) {
				final name = new NullString();
				if (rows.scanNative(name) == null && name.valid)
					addType(name.string);
			}
			rows.closeNative();
		}
		switch readConfigSettingInTx(tx, "types.custom") {
			case Success(raw) if (raw != ""):
				for (part in raw.split(","))
					addType(part);
			case _:
		}
		for (t in yamlTypes)
			addType(t);
		return types;
	}

	static function upsertLeaseInTx(tx:UnitOfWorkTx, issueId:String, holder:String, nodeId:String, expiresSql:String, nowSql:String):Null<String> {
		final res = tx.execNative("INSERT INTO leases (issue_id, holder, granted_at, lease_expires_at, heartbeat_at, granted_node) VALUES (?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE holder = VALUES(holder), granted_at = VALUES(granted_at), lease_expires_at = VALUES(lease_expires_at), heartbeat_at = VALUES(heartbeat_at), granted_node = VALUES(granted_node)",
			issueId, holder, nowSql, expiresSql, nowSql, nodeId);
		if (res.error != null) {
			if (isTableNotExist(res.error))
				return null;
			return 'upsert lease for $issueId: ${res.error.text()}';
		}
		return null;
	}

	static function deleteLeaseInTx(tx:UnitOfWorkTx, issueId:String):Null<String> {
		final res = tx.execNative("DELETE FROM leases WHERE issue_id = ?", issueId);
		if (res.error != null) {
			if (isTableNotExist(res.error))
				return null;
			return 'delete lease for $issueId: ${res.error.text()}';
		}
		return null;
	}

	static function insertFullDerivedEvent(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, eventType:String, actor:String, oldValue:String,
			newValue:String, createdAt:String):Null<String> {
		final commentVal:Null<String> = isWisp ? "" : null;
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

	static function buildIssueListItem(fields:SqlIssueFields, labels:Array<String>):IssueListItem {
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
			longFields: {
				contentHash: fields.contentHash,
				isBlocked: fields.isBlocked,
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
		};
	}

	static function resolveRowLock(overrideText:Null<String>):go.NativeInt64 {
		if (overrideText != null && overrideText != "")
			return parseInt64OrZero(overrideText);
		return freshRowLock();
	}

	static function parseInt64OrZero(text:String):go.NativeInt64 {
		final parsed = StrconvPkg.parseInt(text, 10, 64);
		return parsed.value2 == null ? parsed.value1 : StrconvPkg.parseInt("0", 10, 64).value1;
	}

	static function sqlUtcToRfc3339(sqlUtc:String):String {
		return StringTools.replace(sqlUtc, " ", "T") + "Z";
	}

	static function timestampsMatch(existingRfc3339:String, candidateSqlUtc:String):Bool {
		if (existingRfc3339 == "")
			return false;
		return existingRfc3339 == sqlUtcToRfc3339(candidateSqlUtc);
	}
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

private enum ClaimStepOutcome {
	ClaimDone(changed:Bool);
	ClaimFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum ScalarStepOutcome {
	ScalarApplied(changed:Bool, durableBlockedChanged:Bool);
	ScalarFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum LabelPatchStepOutcome {
	LabelPatchDone(changed:Bool);
	LabelPatchFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum PersistenceStepOutcome {
	PersistenceDone(changed:Bool, targetIsWisp:Bool);
	PersistenceFailed(kind:UnitOfWorkFailureKind, message:String);
}
