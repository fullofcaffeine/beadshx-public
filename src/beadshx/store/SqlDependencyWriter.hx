package beadshx.store;

import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlBlockedState.DepTargetKind;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;

/** One requested dependency edge mutation. */
typedef DependencyEdgeInput = {
	final issueId:String;
	final dependsOnId:String;
	final depType:String;
	final ?metadata:String;
	final ?threadId:String;
}

/** One dependency edge target pair to remove. */
typedef DependencyRemoveInput = {
	final issueId:String;
	final dependsOnId:String;
}

/** Result of applying one or more dependency additions in a unit of work. */
typedef DepAddTxResult = {
	final addedCount:Int;
	final anyEventWritten:Bool;
}

/** Result of removing a dependency edge in a unit of work. */
typedef DepRemoveTxResult = {
	final removed:Bool;
	final isWisp:Bool;
}

/** Outcome of applying a `--parent` reparenting patch inside `SqlUpdateWriter`. */
enum ParentPatchOutcome {
	ParentPatchApplied(changed:Bool);
	ParentPatchFailed(kind:UnitOfWorkFailureKind, message:String);
}

/**
	Haxe-owned SQL implementation of `dep add` and `dep remove` inside a
	unit-of-work transaction.

	Why: mirrors upstream `issueops.ExecuteAddDependencies` / `AddDependencyInTx`
	and `issueops.ExecuteRemoveDependency` / `RemoveDependencyInTx`
	(`internal/storage/issueops/dependencies.go`, `dependency_editor.go`,
	`dependency_coordination.go`) so `bdhx` produces identical `dependencies` /
	`wisp_dependencies` rows (including deterministic UUIDv5 `depid` primary keys
	and typed target columns), `dependency_added` / `dependency_removed` audit
	events, `local_metadata` parent-child conflict shards, `is_blocked` updates,
	selective Dolt staging, and Dolt commit messages as `bd-upstream`.

	What: runs purely over `UnitOfWorkTx` with no `cgo` build tag so both
	`go-sqlmock` and embedded Dolt tests exercise the exact same SQL write body.
**/
@:goNative
final class SqlDependencyWriter {
	public static inline final MAX_DEP_TYPE_LEN = 32;
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final DEP_TARGET_EXPR = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";
	static inline final EVENT_DEP_ADDED = "dependency_added";
	static inline final EVENT_DEP_REMOVED = "dependency_removed";

	static var coordinationSeq:Int = 0;

	/**
		Formats upstream's embedded Dolt auto-commit message
		(`cmd/bd/dolt_autocommit.go:formatDoltAutoCommitMessage`):
		`"bd: <cmd> (auto-commit) by <actor> [<up to 5 sorted unique IDs>]"`
		or `"bd: <cmd> (auto-commit) by <actor>"` when `issueIds` is empty.
	**/
	public static function formatDoltAutoCommitMessage(cmd:String, actor:String, issueIds:Array<String>):String {
		final trimmedCmd = StringTools.trim(cmd) != "" ? StringTools.trim(cmd) : "write";
		final trimmedActor = StringTools.trim(actor) != "" ? StringTools.trim(actor) : "unknown";
		final seen = new Map<String, Bool>();
		final ids = new Array<String>();
		for (raw in issueIds) {
			final id = StringTools.trim(raw);
			if (id == "" || seen.exists(id))
				continue;
			seen.set(id, true);
			ids.push(id);
		}
		ids.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		final limited = ids.length > 5 ? ids.slice(0, 5) : ids;
		if (limited.length == 0)
			return 'bd: $trimmedCmd (auto-commit) by $trimmedActor';
		return 'bd: $trimmedCmd (auto-commit) by $trimmedActor [${limited.join(", ")}]';
	}

	/** Extracts the prefix through the first hyphen (`types.ExtractPrefix`). */
	public static function extractPrefix(id:String):String {
		final idx = id.indexOf("-");
		if (idx < 0)
			return "";
		return id.substr(0, idx + 1);
	}

	/** Whether `targetId` belongs in `depends_on_external` (`issueops.IsExternalDepTarget`). */
	public static function isExternalDepTarget(sourceId:String, targetId:String):Bool {
		return StringTools.startsWith(targetId, "external:") || extractPrefix(sourceId) != extractPrefix(targetId);
	}

	/** Whether `depType` participates in scheduling cycle checks (`types.IsSchedulingEdge`). */
	public static function isSchedulingEdge(depType:String):Bool {
		return depType == "blocks" || depType == "conditional-blocks" || depType == "parent-child";
	}

	/**
		Applies all requested dependency edges atomically inside `tx`
		(`issueops.ValidateAddDependenciesRequest` + `ExecuteAddDependencies`):
		1. Validates actor, non-empty edges, type length, and self-dependencies.
		2. Applies `parent-child` edges first, then all remaining edges.
		3. Validates source/target existence, blocking hierarchy deadlocks, cycles,
		   idempotent re-adds, and type conflicts.
		4. Inserts deterministic `depid` rows, touches parent-child coordination
		   shards, records `dependency_added` events, and updates `is_blocked`.
		5. Runs a final whole-graph cycle check across all added scheduling edges.
		6. Stages only the touched dependency table (and event table if written),
		   matching upstream `dependency_editor.go:198-203`.
	**/
	public static function addDependenciesInTx(tx:UnitOfWorkTx, edges:Array<DependencyEdgeInput>, actor:String, skipPerEdgeCycleCheck:Bool, commitNow:Bool,
			?createdAtOverride:String, emitAuditEvent:Bool = true):UnitOfWorkBodyOutcome<DepAddTxResult> {
		if (actor == "")
			return TxAbort(ValidationFailed, "validation failed: add dependencies requires an actor");
		if (edges.length == 0)
			return TxAbort(ValidationFailed, "validation failed: add dependencies requires at least one edge");

		for (index in 0...edges.length) {
			final edge = edges[index];
			if (edge.issueId == "" || edge.dependsOnId == "")
				return TxAbort(ValidationFailed, 'validation failed: add dependencies edge $index requires both endpoints');
			if (edge.depType == "" || edge.depType.length > MAX_DEP_TYPE_LEN)
				return TxAbort(ValidationFailed, 'validation failed: add dependencies edge $index requires a dependency type (max $MAX_DEP_TYPE_LEN chars)');
			if (edge.issueId == edge.dependsOnId)
				return TxAbort(ValidationFailed, 'cannot add self-dependency: ${edge.issueId} cannot depend on itself');
		}

		final createdAt = (createdAtOverride != null && createdAtOverride != "") ? createdAtOverride : TimePkg.now().utc().format(AUX_TIME_LAYOUT);
		var anyEventWritten = false;
		var anyDurableDirty = false;

		for (phase in 0...2) {
			final parentPhase = phase == 0;
			for (edge in edges) {
				if ((edge.depType == "parent-child") != parentPhase)
					continue;
				final outcome = addSingleEdgeInTx(tx, edge, actor, skipPerEdgeCycleCheck, createdAt, emitAuditEvent);
				switch outcome {
					case EdgeAdded(depTable, eventTable, eventWritten, isWisp, _):
						if (!isWisp) {
							tx.markDirty(depTable);
							if (eventWritten)
								tx.markDirty(eventTable);
							anyDurableDirty = true;
						}
						if (eventWritten)
							anyEventWritten = true;
					case EdgeFailed(kind, message):
						return TxAbort(kind, message);
				}
			}
		}

		final finalCycleErr = checkAddedEdgesForCyclesInTx(tx, edges);
		if (finalCycleErr != null)
			return TxAbort(ValidationFailed, finalCycleErr);

		final commitMessage = if (!commitNow || !anyDurableDirty) {
			"";
		} else if (edges.length == 1) {
			'bd: dep add ${edges[0].issueId} ${edges[0].dependsOnId}';
		} else {
			'dependency: add ${edges.length} edges';
		};
		return TxCommit({addedCount: edges.length, anyEventWritten: anyEventWritten}, commitMessage);
	}

	/**
		Removes one dependency edge inside `tx` (`issueops.ExecuteRemoveDependency`
		+ `RemoveDependencyInTx`). A missing edge succeeds as a no-op with zero
		dirty tables and no Dolt commit.
	**/
	public static function removeDependencyInTx(tx:UnitOfWorkTx, issueId:String, dependsOnId:String, actor:String, commitNow:Bool, ?createdAtOverride:String,
			emitAuditEvent:Bool = true):UnitOfWorkBodyOutcome<DepRemoveTxResult> {
		return removeDependenciesInTx(tx, [{issueId: issueId, dependsOnId: dependsOnId}], actor, commitNow, createdAtOverride, emitAuditEvent);
	}

	/**
		Replaces `parent-child` dependency edges for `issueId` inside `tx`
		(`issueops.ApplyParentPatch`): no-op if unchanged; removes obsolete
		`parent-child` edges and adds the new `parent-child` edge with cycle
		checking, coordination touch, audit events, and `is_blocked` recomputation.
	**/
	public static function applyParentPatchInTx(tx:UnitOfWorkTx, issueId:String, isWisp:Bool, newParentId:String, actor:String,
			createdAt:String):ParentPatchOutcome {
		final depTable = isWisp ? "wisp_dependencies" : "dependencies";
		final eventTable = isWisp ? "wisp_events" : "events";
		final queried = tx.queryNative('SELECT $DEP_TARGET_EXPR FROM $depTable WHERE issue_id = ? AND type = \'parent-child\'', issueId);
		if (queried.error != null) {
			if (!isWisp || !isTableNotExist(queried.error))
				return ParentPatchFailed(StorageError, 'read existing parent for $issueId: ${queried.error.text()}');
		}
		final existing = new Map<String, Bool>();
		if (queried.error == null) {
			final rows = queried.rows;
			while (rows.next()) {
				final target = new NullString();
				final scanErr = rows.scanNative(target);
				if (scanErr != null) {
					rows.closeNative();
					return ParentPatchFailed(StorageError, 'scan existing parent for $issueId: ${scanErr.text()}');
				}
				if (target.valid && target.string != "")
					existing.set(target.string, true);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return ParentPatchFailed(StorageError, 'read existing parent rows: ${rowErr.text()}');
			if (closeErr != null)
				return ParentPatchFailed(StorageError, 'close existing parent rows: ${closeErr.text()}');
		}

		final targetSet = new Map<String, Bool>();
		if (newParentId != "")
			targetSet.set(newParentId, true);

		final toRemove = new Array<String>();
		for (oldParent in existing.keys())
			if (!targetSet.exists(oldParent))
				toRemove.push(oldParent);
		final toAdd = new Array<String>();
		for (wantedParent in targetSet.keys())
			if (!existing.exists(wantedParent))
				toAdd.push(wantedParent);

		if (toRemove.length == 0 && toAdd.length == 0)
			return ParentPatchApplied(false);

		toRemove.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		toAdd.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);

		for (oldParent in toRemove) {
			final deleted = tx.execNative('DELETE FROM $depTable WHERE issue_id = ? AND $DEP_TARGET_EXPR = ?', issueId, oldParent);
			if (deleted.error != null)
				return ParentPatchFailed(StorageError, 'remove parent dependency: ${deleted.error.text()}');
			switch SqlBlockedState.affectedByDepChangeInTx(tx, issueId, isWisp, oldParent, "parent-child") {
				case AffectedFound(affected):
					switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
						case BlockedUpdated(issuesChanged):
							if (issuesChanged) tx.markDirty("issues");
						case BlockedUpdateError(message):
							return ParentPatchFailed(StorageError, 'recompute is_blocked after parent remove: $message');
					}
				case AffectedError(message):
					return ParentPatchFailed(StorageError, 'affected by parent remove: $message');
			}
			if (!isWisp)
				tx.markDirty(depTable);
		}

		for (wantedParent in toAdd) {
			if (wantedParent == issueId)
				return ParentPatchFailed(ValidationFailed, 'validation failed: issue $issueId cannot depend on itself');
			switch addSingleEdgeInTx(tx, {
				issueId: issueId,
				dependsOnId: wantedParent,
				depType: "parent-child"
			}, actor, false, createdAt, false) {
				case EdgeFailed(kind, message):
					return ParentPatchFailed(kind, message);
				case EdgeAdded(addedDepTable, addedEventTable, eventWritten, edgeIsWisp, issuesBlockedChanged):
					if (!edgeIsWisp) {
						tx.markDirty(addedDepTable);
						if (eventWritten)
							tx.markDirty(addedEventTable);
					}
					if (issuesBlockedChanged)
						tx.markDirty("issues");
			}
		}

		return ParentPatchApplied(true);
	}

	/**
		Touches both durable and wisp dependency coordination cells for `issueId`
		before close-policy open-child checks (`close.go:143`).
	**/
	public static function touchCloseCoordinationInTx(tx:UnitOfWorkTx, issueId:String):Null<String> {
		final err1 = touchDependencyCoordinationInTx(tx, issueId, "dependencies");
		if (err1 != null)
			return err1;
		return touchDependencyCoordinationInTx(tx, issueId, "wisp_dependencies");
	}

	/**
		Checks whether adding a blocking edge `issueId -> dependsOnId` conflicts
		with local parent-child ancestry (`CheckBlockingHierarchyInTx`), for
		lenient dependency persistence in `SqlImportWriter`.
	**/
	public static function checkBlockingHierarchyForImportInTx(tx:UnitOfWorkTx, issueId:String, dependsOnId:String, depType:String):Null<String> {
		return checkBlockingHierarchyInTx(tx, {
			issueId: issueId,
			dependsOnId: dependsOnId,
			depType: depType
		});
	}

	/**
		Checks whether adding `issueId -> dependsOnId` would introduce a self-dep
		or scheduling cycle (`CheckDependencyCycleInTx`), for lenient dependency
		persistence in `SqlImportWriter`.
	**/
	public static function checkDependencyCycleForImportInTx(tx:UnitOfWorkTx, issueId:String, dependsOnId:String, depType:String):Null<String> {
		return checkDependencyCycleInTx(tx, {
			issueId: issueId,
			dependsOnId: dependsOnId,
			depType: depType
		});
	}

	/**
		Touches the `local_metadata` parent-child coordination shard for
		`parentId` and `table`, reusing `touchDependencyCoordinationInTx`.
	**/
	public static function touchCoordinationInTx(tx:UnitOfWorkTx, parentId:String, table:String):Null<String> {
		return touchDependencyCoordinationInTx(tx, parentId, table);
	}

	/**
		Removes one or more dependency edges atomically inside `tx` (used by
		`dep remove` and bidirectional `dep unrelate`). Missing edges are no-ops;
		when no durable table changes, skips Dolt commit.
	**/
	public static function removeDependenciesInTx(tx:UnitOfWorkTx, edges:Array<DependencyRemoveInput>, actor:String, commitNow:Bool,
			?createdAtOverride:String, emitAuditEvent:Bool = true):UnitOfWorkBodyOutcome<DepRemoveTxResult> {
		if (actor == "")
			return TxAbort(ValidationFailed, "validation failed: remove dependency requires an actor");
		if (edges.length == 0)
			return TxAbort(ValidationFailed, "validation failed: remove dependency requires at least one edge");
		for (edge in edges)
			if (edge.issueId == "" || edge.dependsOnId == "")
				return TxAbort(ValidationFailed, "validation failed: remove dependency requires both endpoints");

		final createdAt = (createdAtOverride != null && createdAtOverride != "") ? createdAtOverride : TimePkg.now().utc().format(AUX_TIME_LAYOUT);
		var anyRemoved = false;
		var anyDurableDirty = false;
		var lastIsWisp = false;

		for (edge in edges) {
			final issueId = edge.issueId;
			final dependsOnId = edge.dependsOnId;
			final isWisp = switch lookupIsWisp(tx, issueId) {
				case WispCheck(flag): flag;
				case WispCheckError(message):
					return TxAbort(StorageError, message);
			};
			lastIsWisp = isWisp;
			final depTable = isWisp ? "wisp_dependencies" : "dependencies";
			final eventTable = isWisp ? "wisp_events" : "events";

			final existingType = switch lookupExistingEdgeType(tx, depTable, issueId, dependsOnId) {
				case EdgeMissing:
					continue;
				case EdgeExists(depType):
					depType;
				case EdgeLookupError(message):
					return TxAbort(StorageError, 'lookup dependency type for $issueId -> $dependsOnId: $message');
			};

			final deleted = tx.execNative('DELETE FROM $depTable WHERE issue_id = ? AND $DEP_TARGET_EXPR = ?', issueId, dependsOnId);
			if (deleted.error != null)
				return TxAbort(StorageError, 'remove dependency: ${deleted.error.text()}');

			if (emitAuditEvent) {
				final eventErr = insertDependencyEvent(tx, eventTable, isWisp, issueId, EVENT_DEP_REMOVED, actor, 'Removed dependency on $dependsOnId',
					createdAt);
				if (eventErr != null)
					return TxAbort(StorageError, 'record dependency_removed event: $eventErr');
			}

			switch SqlBlockedState.affectedByDepChangeInTx(tx, issueId, isWisp, dependsOnId, existingType) {
				case AffectedFound(affected):
					switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
						case BlockedUpdated(_):
						case BlockedUpdateError(message):
							return TxAbort(StorageError, 'recompute is_blocked after remove dependency $issueId -> $dependsOnId: $message');
					}
				case AffectedError(message):
					return TxAbort(StorageError, 'affected by remove dependency $issueId -> $dependsOnId: $message');
			}

			anyRemoved = true;
			if (!isWisp) {
				tx.markDirty(depTable);
				if (emitAuditEvent)
					tx.markDirty(eventTable);
				anyDurableDirty = true;
			}
		}

		final commitMessage = if (!commitNow || !anyDurableDirty) {
			"";
		} else if (edges.length == 1) {
			'bd: dep remove ${edges[0].issueId} ${edges[0].dependsOnId}';
		} else {
			'bd: dep unrelate ${edges[0].issueId} ${edges[0].dependsOnId}';
		};
		return TxCommit({removed: anyRemoved, isWisp: lastIsWisp}, commitMessage);
	}

	public static function addCreateDependenciesInTx(tx:UnitOfWorkTx, edges:Array<DependencyEdgeInput>, actor:String,
			createdAt:String):Null<{kind:UnitOfWorkFailureKind, message:String}> {
		if (edges.length == 0)
			return null;
		for (phase in 0...2) {
			final parentPhase = phase == 0;
			for (edge in edges) {
				if ((edge.depType == "parent-child") != parentPhase)
					continue;
				switch addSingleEdgeInTx(tx, edge, actor, false, createdAt, false) {
					case EdgeAdded(depTable, _, _, isWisp, issuesChanged):
						if (!isWisp)
							tx.markDirty(depTable);
						if (issuesChanged)
							tx.markDirty("issues");
					case EdgeFailed(kind, message):
						return {kind: kind, message: message};
				}
			}
		}
		final finalCycleErr = checkAddedEdgesForCyclesInTx(tx, edges);
		if (finalCycleErr != null)
			return {kind: ValidationFailed, message: finalCycleErr};
		return null;
	}

	static function addSingleEdgeInTx(tx:UnitOfWorkTx, edge:DependencyEdgeInput, actor:String, skipPerEdgeCycleCheck:Bool, createdAt:String,
			emitAuditEvent:Bool = true):SingleEdgeOutcome {
		final sourceIsWisp = switch lookupIsWisp(tx, edge.issueId) {
			case WispCheck(flag): flag;
			case WispCheckError(message):
				return EdgeFailed(StorageError, message);
		};
		final sourceTable = sourceIsWisp ? "wisps" : "issues";
		final depTable = sourceIsWisp ? "wisp_dependencies" : "dependencies";
		final eventTable = sourceIsWisp ? "wisp_events" : "events";

		final isExternal = isExternalDepTarget(edge.issueId, edge.dependsOnId);
		var targetIsWisp = false;
		if (!isExternal) {
			switch lookupIsWisp(tx, edge.dependsOnId) {
				case WispCheck(flag):
					targetIsWisp = flag;
				case WispCheckError(message):
					return EdgeFailed(StorageError, message);
			}
		}
		final targetTable = targetIsWisp ? "wisps" : "issues";
		final targetKind = isExternal ? DepTargetExternal : (targetIsWisp ? DepTargetWisp : DepTargetIssue);
		final targetCol = switch targetKind {
			case DepTargetIssue: "depends_on_issue_id";
			case DepTargetWisp: "depends_on_wisp_id";
			case DepTargetExternal: "depends_on_external";
		};

		// Validate source exists.
		switch lookupIssueType(tx, sourceTable, edge.issueId) {
			case IssueTypeFound(_):
			case IssueTypeMissing:
				return EdgeFailed(NotFound, 'issue ${edge.issueId} not found');
			case IssueTypeError(message):
				return EdgeFailed(StorageError, 'failed to check issue existence: $message');
		}

		// Validate local target exists (skip for external/cross-prefix refs).
		var hasLocalTarget = false;
		if (!isExternal) {
			switch lookupIssueType(tx, targetTable, edge.dependsOnId) {
				case IssueTypeFound(_):
					hasLocalTarget = true;
				case IssueTypeMissing:
					return EdgeFailed(NotFound, 'issue ${edge.dependsOnId} not found');
				case IssueTypeError(message):
					return EdgeFailed(StorageError, 'failed to check target issue existence: $message');
			}
		}

		if (hasLocalTarget) {
			final hierErr = checkBlockingHierarchyInTx(tx, edge);
			if (hierErr != null)
				return EdgeFailed(ValidationFailed, hierErr);
		}

		if (!skipPerEdgeCycleCheck) {
			final cycleErr = checkDependencyCycleInTx(tx, edge);
			if (cycleErr != null)
				return EdgeFailed(ValidationFailed, cycleErr);
		}

		final metadata = (edge.metadata != null && edge.metadata != "") ? edge.metadata : "{}";
		final threadId = edge.threadId != null ? edge.threadId : "";

		// Check existing edge between (issue_id, depends_on_id).
		switch lookupExistingEdgeType(tx, depTable, edge.issueId, edge.dependsOnId) {
			case EdgeExists(existingType):
				if (existingType == edge.depType) {
					final updated = tx.execNative('UPDATE $depTable SET metadata = ? WHERE issue_id = ? AND $DEP_TARGET_EXPR = ?', metadata, edge.issueId,
						edge.dependsOnId);
					if (updated.error != null)
						return EdgeFailed(StorageError, 'failed to update dependency metadata: ${updated.error.text()}');
					return EdgeAdded(depTable, eventTable, false, sourceIsWisp, false);
				}
				return EdgeFailed(ValidationFailed,
					'dependency ${edge.issueId} -> ${edge.dependsOnId} already exists with type "${existingType}" (requested "${edge.depType}"); remove it first with \'bd dep remove\' then re-add');
			case EdgeMissing:
			case EdgeLookupError(message):
				return EdgeFailed(StorageError, 'failed to check existing dependency: $message');
		}

		final rowId = DerivedRowId.newDependencyId(edge.issueId, edge.dependsOnId);
		final inserted = tx.execNative('INSERT INTO $depTable (id, issue_id, $targetCol, type, created_at, created_by, metadata, thread_id) '
			+ 'VALUES (?, ?, ?, ?, UTC_TIMESTAMP(), ?, ?, ?)',
			rowId, edge.issueId, edge.dependsOnId, edge.depType, actor, metadata, threadId);
		if (inserted.error != null)
			return EdgeFailed(StorageError, 'failed to add dependency: ${inserted.error.text()}');

		if (edge.depType == "parent-child") {
			final coordErr = touchDependencyCoordinationInTx(tx, edge.dependsOnId, depTable);
			if (coordErr != null)
				return EdgeFailed(StorageError, coordErr);
		}

		if (emitAuditEvent) {
			final eventErr = insertDependencyEvent(tx, eventTable, sourceIsWisp, edge.issueId, EVENT_DEP_ADDED, actor,
				'Added dependency: ${edge.issueId} ${edge.depType} ${edge.dependsOnId}', createdAt);
			if (eventErr != null)
				return EdgeFailed(StorageError, 'record dependency_added event: $eventErr');
		}

		var issuesChanged = false;
		switch SqlBlockedState.affectedByDepChangeInTx(tx, edge.issueId, sourceIsWisp, edge.dependsOnId, edge.depType) {
			case AffectedFound(affected):
				var remaining = affected;
				if (edge.depType == "blocks" || edge.depType == "conditional-blocks") {
					switch SqlBlockedState.markDirectBlockingDependencySourceInTx(tx, edge.issueId, sourceIsWisp, edge.dependsOnId, targetKind) {
						case BlockedUpdated(changed):
							if (changed) issuesChanged = true;
						case BlockedUpdateError(message):
							return EdgeFailed(StorageError, 'mark direct is_blocked after add dependency ${edge.issueId} -> ${edge.dependsOnId}: $message');
					}
					remaining = SqlBlockedState.removeSourceFromAffected(edge.issueId, sourceIsWisp, remaining);
				}
				if (edge.depType == "parent-child") {
					switch SqlBlockedState.recomputeIsBlockedInTx(tx, remaining) {
						case BlockedUpdated(changed):
							if (changed) issuesChanged = true;
						case BlockedUpdateError(message):
							return EdgeFailed(StorageError, 'recompute is_blocked after add dependency ${edge.issueId} -> ${edge.dependsOnId}: $message');
					}
				} else {
					switch SqlBlockedState.markIsBlockedInTx(tx, remaining) {
						case BlockedUpdated(changed):
							if (changed) issuesChanged = true;
						case BlockedUpdateError(message):
							return EdgeFailed(StorageError, 'mark is_blocked after add dependency ${edge.issueId} -> ${edge.dependsOnId}: $message');
					}
				}
			case AffectedError(message):
				return EdgeFailed(StorageError, 'affected by add dependency ${edge.issueId} -> ${edge.dependsOnId}: $message');
		}

		return EdgeAdded(depTable, eventTable, emitAuditEvent, sourceIsWisp, issuesChanged);
	}

	static function checkBlockingHierarchyInTx(tx:UnitOfWorkTx, edge:DependencyEdgeInput):Null<String> {
		if (edge.depType != "blocks" && edge.depType != "conditional-blocks")
			return null;
		if (edge.issueId == edge.dependsOnId)
			return null;
		switch isAncestorInTx(tx, edge.issueId, edge.dependsOnId) {
			case ReachableResult(true):
				return
					'${edge.issueId} cannot be blocked by its ancestor ${edge.dependsOnId}: ${edge.dependsOnId} cannot close until its descendants finish, so the gate would never clear';
			case ReachableResult(false):
			case ReachableError(message):
				return 'failed to check blocker ancestry: $message';
		}
		switch isAncestorInTx(tx, edge.dependsOnId, edge.issueId) {
			case ReachableResult(true):
				return
					'${edge.issueId} cannot be blocked by its descendant ${edge.dependsOnId}: blocked status cascades to descendants, so ${edge.dependsOnId} would inherit the block and never close';
			case ReachableResult(false):
			case ReachableError(message):
				return 'failed to check blocker ancestry: $message';
		}
		return null;
	}

	static function isAncestorInTx(tx:UnitOfWorkTx, node:String, candidate:String):ReachableLookup {
		final query = 'WITH RECURSIVE ancestors(node) AS ('
			+ 'SELECT ? '
			+ 'UNION '
			+ 'SELECT d.parent_id FROM ancestors a JOIN ('
			+ 'SELECT issue_id, $DEP_TARGET_EXPR AS parent_id FROM dependencies WHERE type = \'parent-child\' '
			+ 'UNION '
			+ 'SELECT issue_id, $DEP_TARGET_EXPR AS parent_id FROM wisp_dependencies WHERE type = \'parent-child\''
			+ ') d ON d.issue_id = a.node'
			+ ') SELECT COUNT(*) FROM ancestors WHERE node = ?';
		return queryPositiveCount(tx, query, node, candidate);
	}

	static function checkDependencyCycleInTx(tx:UnitOfWorkTx, edge:DependencyEdgeInput):Null<String> {
		if (edge.issueId == edge.dependsOnId)
			return 'cannot add self-dependency: ${edge.issueId} cannot depend on itself';
		if (!isSchedulingEdge(edge.depType))
			return null;
		final query = 'WITH RECURSIVE reachable(node) AS ('
			+ 'SELECT ? '
			+ 'UNION '
			+ 'SELECT d.depends_on_id FROM reachable r JOIN ('
			+ 'SELECT issue_id, $DEP_TARGET_EXPR AS depends_on_id FROM dependencies WHERE type IN (\'blocks\', \'conditional-blocks\', \'parent-child\') '
			+ 'UNION '
			+ 'SELECT issue_id, $DEP_TARGET_EXPR AS depends_on_id FROM wisp_dependencies WHERE type IN (\'blocks\', \'conditional-blocks\', \'parent-child\')'
			+ ') d ON d.issue_id = r.node'
			+ ') SELECT COUNT(*) FROM reachable WHERE node = ?';
		return switch queryPositiveCount(tx, query, edge.dependsOnId, edge.issueId) {
			case ReachableResult(true):
				"adding dependency would create a cycle";
			case ReachableResult(false):
				null;
			case ReachableError(message):
				'failed to check for dependency cycle: $message';
		};
	}

	static function checkAddedEdgesForCyclesInTx(tx:UnitOfWorkTx, edges:Array<DependencyEdgeInput>):Null<String> {
		final scheduling = new Array<DependencyEdgeInput>();
		for (edge in edges)
			if (isSchedulingEdge(edge.depType))
				scheduling.push(edge);
		if (scheduling.length == 0)
			return null;

		final graph = new Map<String, Array<String>>();
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			final queried = tx.queryNative('SELECT issue_id, $DEP_TARGET_EXPR AS depends_on_id FROM $depTable WHERE type IN (\'blocks\', \'conditional-blocks\', \'parent-child\')');
			if (queried.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(queried.error))
					continue;
				return 'final cycle check failed (no edges added): ${queried.error.text()}';
			}
			final rows = queried.rows;
			while (rows.next()) {
				final src = new NullString();
				final dst = new NullString();
				final scanErr = rows.scanNative(src, dst);
				if (scanErr != null) {
					rows.closeNative();
					return 'final cycle check failed (no edges added): ${scanErr.text()}';
				}
				if (src.valid && dst.valid) {
					var neighbors = graph.get(src.string);
					if (neighbors == null) {
						neighbors = [];
						graph.set(src.string, neighbors);
					}
					neighbors.push(dst.string);
				}
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return 'final cycle check failed (no edges added): ${rowErr.text()}';
			if (closeErr != null)
				return 'final cycle check failed (no edges added): ${closeErr.text()}';
		}

		for (edge in scheduling) {
			final path = findPath(graph, edge.dependsOnId, edge.issueId);
			if (path != null) {
				final fullPath = [edge.issueId].concat(path);
				return 'dependency cycle would be created: ${fullPath.join(" -> ")} (no edges added; run \'bd dep cycles\' for analysis)';
			}
		}
		return null;
	}

	static function findPath(graph:Map<String, Array<String>>, start:String, goal:String):Null<Array<String>> {
		final visited = new Map<String, Bool>();
		final parent = new Map<String, String>();
		final queue = [start];
		visited.set(start, true);
		var head = 0;
		while (head < queue.length) {
			final current = queue[head++];
			if (current == goal) {
				final path = [goal];
				var cursor = goal;
				while (cursor != start) {
					final prev = parent.get(cursor);
					if (prev == null)
						break;
					path.unshift(prev);
					cursor = prev;
				}
				return path;
			}
			final neighbors = graph.get(current);
			if (neighbors == null)
				continue;
			for (next in neighbors) {
				if (!visited.exists(next)) {
					visited.set(next, true);
					parent.set(next, current);
					queue.push(next);
				}
			}
		}
		return null;
	}

	static function touchDependencyCoordinationInTx(tx:UnitOfWorkTx, parentId:String, table:String):Null<String> {
		final key = DerivedRowId.dependencyCoordinationKey(parentId, table);
		coordinationSeq++;
		final now = TimePkg.now().utc();
		final token = '${now.unix()}${now.nanosecond()}${coordinationSeq}';
		final res = tx.execNative("REPLACE INTO local_metadata (`key`, value) VALUES (?, ?)", key, token);
		if (res.error != null)
			return 'touch dependency coordination for $table: ${res.error.text()}';
		return null;
	}

	/**
		Records `dependency_added` / `dependency_removed` matching upstream
		`RecordEventInTable` (`helpers.go:163` -> `InsertDerivedEvent`):
		`old_value = ""`, `new_value = newValue`, `comment = NULL` on `events`
		or `""` on `wisp_events`.
	**/
	static function insertDependencyEvent(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, eventType:String, actor:String, newValue:String,
			createdAt:String):Null<String> {
		final commentVal:Null<String> = isWisp ? "" : null;
		final digest = DerivedRowId.digest([issueId, eventType, actor, "", newValue, commentVal, createdAt]);

		final scanSql = isWisp ? 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = \'\' AND new_value = ? AND comment = \'\' AND created_at = ?' : 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = \'\' AND new_value = ? AND comment IS NULL AND created_at = ?';
		final queried = tx.queryNative(scanSql, issueId, eventType, actor, newValue, createdAt);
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
		final insertSql = isWisp ? 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, \'\', ?, \'\', ?)' : 'INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, \'\', ?, NULL, ?)';
		final inserted = tx.execNative(insertSql, id, issueId, eventType, actor, newValue, createdAt);
		if (inserted.error != null)
			return 'record event in $eventTable: ${inserted.error.text()}';
		return null;
	}

	static function lookupIsWisp(tx:UnitOfWorkTx, id:String):WispCheckLookup {
		final queried = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", id);
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return WispCheck(false);
			return WispCheckError('read wisp $id: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final exists = rows.next();
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return WispCheckError('read wisp $id: ${rowErr.text()}');
		if (closeErr != null)
			return WispCheckError('read wisp $id: ${closeErr.text()}');
		return WispCheck(exists);
	}

	static function lookupIssueType(tx:UnitOfWorkTx, table:String, id:String):IssueTypeLookup {
		final queried = tx.queryNative('SELECT issue_type FROM $table WHERE id = ?', id);
		if (queried.error != null)
			return IssueTypeError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return IssueTypeError(rowErr.text());
			if (closeErr != null)
				return IssueTypeError(closeErr.text());
			return IssueTypeMissing;
		}
		final issueType = new NullString();
		final scanErr = rows.scanNative(issueType);
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return IssueTypeError(scanErr.text());
		if (closeErr != null)
			return IssueTypeError(closeErr.text());
		return IssueTypeFound(issueType.valid ? issueType.string : "");
	}

	static function lookupExistingEdgeType(tx:UnitOfWorkTx, depTable:String, issueId:String, dependsOnId:String):EdgeLookup {
		final queried = tx.queryNative('SELECT type FROM $depTable WHERE issue_id = ? AND $DEP_TARGET_EXPR = ?', issueId, dependsOnId);
		if (queried.error != null)
			return EdgeLookupError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return EdgeLookupError(rowErr.text());
			if (closeErr != null)
				return EdgeLookupError(closeErr.text());
			return EdgeMissing;
		}
		final depType = new NullString();
		final scanErr = rows.scanNative(depType);
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return EdgeLookupError(scanErr.text());
		if (closeErr != null)
			return EdgeLookupError(closeErr.text());
		return EdgeExists(depType.valid ? depType.string : "");
	}

	static function queryPositiveCount(tx:UnitOfWorkTx, query:String, arg1:String, arg2:String):ReachableLookup {
		final queried = tx.queryNative(query, arg1, arg2);
		if (queried.error != null)
			return ReachableError(queried.error.text());
		final rows = queried.rows;
		var positive = false;
		if (rows.next()) {
			final cell = new NullInt64();
			final scanErr = rows.scanNative(cell);
			if (scanErr != null) {
				rows.closeNative();
				return ReachableError(scanErr.text());
			}
			if (cell.valid)
				positive = NativeIntegers.fromInt64(cell.value).compare(JsonInteger.fromInt(0)) > 0;
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return ReachableError(rowErr.text());
		if (closeErr != null)
			return ReachableError(closeErr.text());
		return ReachableResult(positive);
	}
}

private enum SingleEdgeOutcome {
	EdgeAdded(depTable:String, eventTable:String, eventWritten:Bool, isWisp:Bool, issuesChanged:Bool);
	EdgeFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum WispCheckLookup {
	WispCheck(isWisp:Bool);
	WispCheckError(message:String);
}

private enum IssueTypeLookup {
	IssueTypeFound(issueType:String);
	IssueTypeMissing;
	IssueTypeError(message:String);
}

private enum EdgeLookup {
	EdgeExists(depType:String);
	EdgeMissing;
	EdgeLookupError(message:String);
}

private enum ReachableLookup {
	ReachableResult(found:Bool);
	ReachableError(message:String);
}
