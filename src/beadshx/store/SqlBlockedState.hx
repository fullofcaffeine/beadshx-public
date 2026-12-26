package beadshx.store;

import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.uow.UnitOfWorkTx;

/** Classification of a dependency edge's target storage column. */
enum DepTargetKind {
	DepTargetIssue;
	DepTargetWisp;
	DepTargetExternal;
}

/** Pair of durable-issue and ephemeral-wisp ID sets affected by a graph change. */
typedef AffectedBlockedIds = {
	final issueIds:Array<String>;
	final wispIds:Array<String>;
}

/** Outcome of loading affected issue/wisp IDs for blocked-state maintenance. */
enum AffectedBlockedLookup {
	AffectedFound(ids:AffectedBlockedIds);
	AffectedError(message:String);
}

/** Outcome of updating `is_blocked` inside a transaction, reporting whether durable `issues` changed. */
enum BlockedUpdateOutcome {
	BlockedUpdated(issuesChanged:Bool);
	BlockedUpdateError(message:String);
}

/** Outcome of counting `is_blocked` row flips across a full fixpoint recompute (`issueops.RecomputeAllIsBlockedInTx`). */
enum BlockedCountOutcome {
	BlockedCountUpdated(rowsCorrected:Int, issuesChanged:Bool);
	BlockedCountError(message:String);
}

/** Outcome of checking live direct blockers inside a transaction (`issueops.IsBlockedInTx`). */
enum IsBlockedLookup {
	NotBlocked;
	Blocked(blockers:Array<String>);
	IsBlockedError(message:String);
}

/** Outcome of listing issues newly unblocked by closing one issue (`issueops.GetNewlyUnblockedByCloseInTx`). */
enum UnblockedIdsLookup {
	UnblockedIds(ids:Array<String>);
	UnblockedIdsError(message:String);
}

/**
	Haxe-owned SQL maintenance of the persisted `issues.is_blocked` / `wisps.is_blocked`
	readiness projection inside a unit-of-work transaction.

	Why: mirrors `internal/storage/issueops/blocked_state.go` and
	`markDirectBlockingDependencySourceInTx` (`dependencies.go`) so dependency
	mutations and close/reopen writes maintain the exact same `is_blocked` flags
	across both `issues` and `wisps` (including `parent-child` cascades and
	`waits-for` fanout gates) without bumping `updated_at` (`ON UPDATE CURRENT_TIMESTAMP`).

	What: runs purely over `UnitOfWorkTx` with no `cgo` build tag so both
	`go-sqlmock` and embedded Dolt tests exercise the exact same SQL.
**/
@:goNative
final class SqlBlockedState {
	static inline final QUERY_BATCH_SIZE = 200;

	static inline final WAITS_FOR_GATE_BLOCKED_SQL = "("
		+ "("
		+ "EXISTS ("
		+ "SELECT 1 FROM dependencies cd JOIN issues child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status <> 'closed' AND child.status <> 'pinned'"
		+ ") "
		+ "OR EXISTS ("
		+ "SELECT 1 FROM wisp_dependencies cd JOIN wisps child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status <> 'closed' AND child.status <> 'pinned'"
		+ ")"
		+ ") "
		+ "AND NOT ("
		+ "COALESCE(JSON_UNQUOTE(JSON_EXTRACT(d.metadata, '$.gate')), 'all-children') = 'any-children' "
		+ "AND ("
		+ "EXISTS ("
		+ "SELECT 1 FROM dependencies cd JOIN issues child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status = 'closed'"
		+ ") "
		+ "OR EXISTS ("
		+ "SELECT 1 FROM wisp_dependencies cd JOIN wisps child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status = 'closed'"
		+ ")"
		+ ")"
		+ ")"
		+ ") "
		+ "OR ("
		+ "COALESCE(JSON_UNQUOTE(JSON_EXTRACT(d.metadata, '$.also_blocks')), 'false') = 'true' "
		+ "AND ("
		+ "EXISTS (SELECT 1 FROM issues sp WHERE sp.id = d.depends_on_issue_id AND sp.status <> 'closed' AND sp.status <> 'pinned') "
		+ "OR EXISTS (SELECT 1 FROM wisps sp WHERE sp.id = d.depends_on_wisp_id AND sp.status <> 'closed' AND sp.status <> 'pinned')"
		+ ")"
		+ ")";

	/**
		Directly marks `source` as blocked when a newly added `blocks` or
		`conditional-blocks` edge targets an open local issue or wisp
		(`issueops.markDirectBlockingDependencySourceInTx`).
	**/
	public static function markDirectBlockingDependencySourceInTx(tx:UnitOfWorkTx, source:String, srcIsWisp:Bool, target:String,
			targetKind:DepTargetKind):BlockedUpdateOutcome {
		final sourceTable = srcIsWisp ? "wisps" : "issues";
		final targetTable = switch targetKind {
			case DepTargetIssue: "issues";
			case DepTargetWisp: "wisps";
			case DepTargetExternal:
				return BlockedUpdated(false);
		};
		final sql = 'UPDATE $sourceTable s SET s.is_blocked = 1, s.updated_at = s.updated_at '
			+ 'WHERE s.id = ? AND s.is_blocked = 0 AND s.status <> \'closed\' AND s.status <> \'pinned\' '
			+ 'AND EXISTS (SELECT 1 FROM (SELECT id, status FROM $targetTable WHERE id = ?) AS t '
			+ 'WHERE t.status <> \'closed\' AND t.status <> \'pinned\')';
		final res = tx.execNative(sql, source, target);
		if (res.error != null)
			return BlockedUpdateError(res.error.text());
		var issuesChanged = false;
		if (!srcIsWisp && res.result != null) {
			final rowsRes = res.result.rowsAffected();
			if (rowsRes.error == null && isPositiveInt64(rowsRes.value))
				issuesChanged = true;
		}
		return BlockedUpdated(issuesChanged);
	}

	/** Drops `source` from its plane's affected list after direct marking (`issueops.RemoveSourceFromAffected`). */
	public static function removeSourceFromAffected(source:String, srcIsWisp:Bool, affected:AffectedBlockedIds):AffectedBlockedIds {
		if (srcIsWisp)
			return {issueIds: affected.issueIds, wispIds: removeId(affected.wispIds, source)};
		return {issueIds: removeId(affected.issueIds, source), wispIds: affected.wispIds};
	}

	/** Computes durable and ephemeral IDs whose `is_blocked` may change after `id` flips active <-> closed/pinned (`AffectedByStatusChangeInTx`). */
	public static function affectedByStatusChangeInTx(tx:UnitOfWorkTx, id:String, isWisp:Bool):AffectedBlockedLookup {
		final issueSeed = isWisp ? new Array<String>() : [id];
		final issueSeen = new Map<String, Bool>();
		final wispSeed = isWisp ? [id] : new Array<String>();
		final wispSeen = new Map<String, Bool>();
		if (isWisp)
			wispSeen.set(id, true);
		else
			issueSeen.set(id, true);

		final targetCol = isWisp ? "depends_on_wisp_id" : "depends_on_issue_id";
		final depErr = loadBlockingDependersForIdsInTx(tx, targetCol, [id], issueSeed, issueSeen, wispSeed, wispSeen);
		if (depErr != null)
			return AffectedError(depErr);

		final parentWaitErr = loadWaitersWhoseSpawnerIsParentOfInTx(tx, id, isWisp, issueSeed, issueSeen, wispSeed, wispSeen);
		if (parentWaitErr != null)
			return AffectedError(parentWaitErr);

		final spawnerWaitErr = loadWaitersOnSpawnerIdsInTx(tx, [id], issueSeed, issueSeen, wispSeed, wispSeen);
		if (spawnerWaitErr != null)
			return AffectedError(spawnerWaitErr);
		return expandByParentChildDescendantsInTx(tx, issueSeed, wispSeed, issueSeen, wispSeen);
	}

	/**
		Checks whether `issueId` is marked `is_blocked = 1` and returns live open
		direct blockers (`issueops.IsBlockedInTx`, `dependency_queries.go:906-995`).

		A bare `is_blocked = 1` with zero live direct blockers returns `Blocked([])`
		so callers can distinguish a transitive/stale flag from a live direct block.
	**/
	public static function isBlockedInTx(tx:UnitOfWorkTx, issueId:String):IsBlockedLookup {
		var blocked = false;
		var found = false;
		for (table in ["issues", "wisps"]) {
			final queried = tx.queryNative('SELECT is_blocked FROM $table WHERE id = ?', issueId);
			if (queried.error != null) {
				if (table == "wisps" && isTableNotExist(queried.error))
					continue;
				return IsBlockedError('read is_blocked from $table: ${queried.error.text()}');
			}
			final rows = queried.rows;
			if (rows.next()) {
				final flag = new beadshx.nativeextern.database.sql.NullInt64();
				final scanErr = rows.scanNative(flag);
				final closeErr = rows.closeNative();
				if (scanErr != null)
					return IsBlockedError('read is_blocked from $table: ${scanErr.text()}');
				if (closeErr != null)
					return IsBlockedError('read is_blocked from $table: ${closeErr.text()}');
				blocked = flag.valid && isPositiveInt64(flag.value);
				found = true;
				break;
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return IsBlockedError('read is_blocked from $table: ${rowErr.text()}');
			if (closeErr != null)
				return IsBlockedError('read is_blocked from $table: ${closeErr.text()}');
		}
		if (!found || !blocked)
			return NotBlocked;

		final edges = new Array<{dependsOnId:String, depType:String}>();
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			final sql = 'SELECT COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external) AS depends_on_id, type '
				+ 'FROM $depTable WHERE issue_id = ? AND type IN (\'blocks\', \'waits-for\', \'conditional-blocks\')';
			final queried = tx.queryNative(sql, issueId);
			if (queried.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(queried.error))
					continue;
				return IsBlockedError('check blockers from $depTable: ${queried.error.text()}');
			}
			final rows = queried.rows;
			while (rows.next()) {
				final depId = new NullString();
				final depType = new NullString();
				final scanErr = rows.scanNative(depId, depType);
				if (scanErr != null) {
					rows.closeNative();
					return IsBlockedError('scan blocker edge: ${scanErr.text()}');
				}
				if (depId.valid && depType.valid)
					edges.push({dependsOnId: depId.string, depType: depType.string});
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return IsBlockedError('blocker edge rows from $depTable: ${rowErr.text()}');
			if (closeErr != null)
				return IsBlockedError('blocker edge rows from $depTable: ${closeErr.text()}');
		}

		if (edges.length == 0)
			return Blocked([]);

		final blockerIds = [for (e in edges) e.dependsOnId];
		final statusMap = switch loadStatusByIdInTx(tx, blockerIds) {
			case StatusMapLoaded(map): map;
			case StatusMapError(message):
				return IsBlockedError('check blocker status: $message');
		};

		final blockers = new Array<String>();
		for (e in edges) {
			final status = statusMap.get(e.dependsOnId);
			if (status == null || status == "closed" || status == "pinned")
				continue;
			if (e.depType != "blocks")
				blockers.push('${e.dependsOnId} (${e.depType})');
			else
				blockers.push(e.dependsOnId);
		}
		return Blocked(blockers);
	}

	/**
		Returns live open direct blockers of `id` when `is_blocked = 1`
		(`issueops.IsBlockedInTx`, used by `EnforceClosePolicyInTx`).
	**/
	public static function listLiveDirectBlockersInTx(tx:UnitOfWorkTx, id:String, isWisp:Bool):StoreResult<Array<String>> {
		final depTable = isWisp ? "wisp_dependencies" : "dependencies";
		final blockers = new Array<String>();
		final seen = new Map<String, Bool>();
		final queries = [
			'SELECT DISTINCT d.depends_on_issue_id FROM $depTable d JOIN issues t ON t.id = d.depends_on_issue_id WHERE d.issue_id = ? AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') AND t.status <> \'closed\' AND t.status <> \'pinned\'',
			'SELECT DISTINCT d.depends_on_wisp_id FROM $depTable d JOIN wisps t ON t.id = d.depends_on_wisp_id WHERE d.issue_id = ? AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') AND t.status <> \'closed\' AND t.status <> \'pinned\'',
			'SELECT DISTINCT COALESCE(d.depends_on_issue_id, d.depends_on_wisp_id) FROM $depTable d WHERE d.issue_id = ? AND d.type = \'waits-for\' AND ($WAITS_FOR_GATE_BLOCKED_SQL)'
		];
		for (qIndex in 0...queries.length) {
			final queried = tx.queryNative(queries[qIndex], id);
			if (queried.error != null) {
				if ((isWisp || qIndex == 1) && isTableNotExist(queried.error))
					continue;
				return Failure('list live blockers for $id: ${queried.error.text()}');
			}
			final rows = queried.rows;
			while (rows.next()) {
				final blocker = new NullString();
				final scanErr = rows.scanNative(blocker);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('list live blockers: scan: ${scanErr.text()}');
				}
				if (blocker.valid && blocker.string != "" && !seen.exists(blocker.string)) {
					seen.set(blocker.string, true);
					blockers.push(blocker.string);
				}
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('list live blockers: rows: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('list live blockers: close: ${closeErr.text()}');
		}
		blockers.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		return Success(blockers);
	}

	/**
		Returns sorted IDs of active (non-closed, non-pinned) issues/wisps that
		became unblocked when `closedIssueId` closed (`issueops.GetNewlyUnblockedByCloseInTx`).
	**/
	public static function newlyUnblockedByCloseInTx(tx:UnitOfWorkTx, closedIssueId:String):UnblockedIdsLookup {
		final candidateSet = new Map<String, Bool>();
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			final sql = 'SELECT issue_id FROM $depTable '
				+ 'WHERE (depends_on_issue_id = ? OR depends_on_wisp_id = ? OR depends_on_external = ?) '
				+ 'AND type = \'blocks\'';
			final queried = tx.queryNative(sql, closedIssueId, closedIssueId, closedIssueId);
			if (queried.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(queried.error))
					continue;
				return UnblockedIdsError('find blocked candidates from $depTable: ${queried.error.text()}');
			}
			final rows = queried.rows;
			while (rows.next()) {
				final id = new NullString();
				final scanErr = rows.scanNative(id);
				if (scanErr != null) {
					rows.closeNative();
					return UnblockedIdsError('scan candidate from $depTable: ${scanErr.text()}');
				}
				if (id.valid)
					candidateSet.set(id.string, true);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return UnblockedIdsError('candidate rows from $depTable: ${rowErr.text()}');
			if (closeErr != null)
				return UnblockedIdsError('candidate rows from $depTable: ${closeErr.text()}');
		}

		final candidateIds = [for (id in candidateSet.keys()) id];
		if (candidateIds.length == 0)
			return UnblockedIds([]);
		candidateIds.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);

		final candStatuses = switch loadStatusByIdInTx(tx, candidateIds) {
			case StatusMapLoaded(map): map;
			case StatusMapError(message):
				return UnblockedIdsError('check candidate status: $message');
		};
		final activeIds = new Array<String>();
		for (id in candidateIds) {
			final st = candStatuses.get(id);
			if (st != null && st != "closed" && st != "pinned")
				activeIds.push(id);
		}
		if (activeIds.length == 0)
			return UnblockedIds([]);

		final stillBlocked = new Map<String, Bool>();
		var start = 0;
		while (start < activeIds.length) {
			final end = start + QUERY_BATCH_SIZE < activeIds.length ? start + QUERY_BATCH_SIZE : activeIds.length;
			final batch = activeIds.slice(start, end);
			final ph = placeholders(batch.length);
			final batchArgs = dynamicArgs(batch);
			batchArgs.push(closedIssueId);

			final remainingByCand = new Map<String, Array<String>>();
			final remainingBlockerSet = new Map<String, Bool>();
			for (depTable in ["dependencies", "wisp_dependencies"]) {
				final sql = 'SELECT issue_id, COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external) AS depends_on_id '
					+ 'FROM $depTable WHERE issue_id IN ($ph) AND type = \'blocks\' '
					+ 'AND COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external) != ?';
				final queried = tx.queryNative(sql, ...batchArgs);
				if (queried.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(queried.error))
						continue;
					return UnblockedIdsError('check remaining blockers from $depTable: ${queried.error.text()}');
				}
				final rows = queried.rows;
				while (rows.next()) {
					final candId = new NullString();
					final blockerId = new NullString();
					final scanErr = rows.scanNative(candId, blockerId);
					if (scanErr != null) {
						rows.closeNative();
						return UnblockedIdsError('scan remaining blocker: ${scanErr.text()}');
					}
					if (candId.valid && blockerId.valid) {
						var list = remainingByCand.get(candId.string);
						if (list == null) {
							list = new Array<String>();
							remainingByCand.set(candId.string, list);
						}
						list.push(blockerId.string);
						remainingBlockerSet.set(blockerId.string, true);
					}
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return UnblockedIdsError('remaining blocker rows from $depTable: ${rowErr.text()}');
				if (closeErr != null)
					return UnblockedIdsError('remaining blocker rows from $depTable: ${closeErr.text()}');
			}

			final remainingBlockerIds = [for (id in remainingBlockerSet.keys()) id];
			if (remainingBlockerIds.length > 0) {
				final blockerStatuses = switch loadStatusByIdInTx(tx, remainingBlockerIds) {
					case StatusMapLoaded(map): map;
					case StatusMapError(message):
						return UnblockedIdsError('check remaining blocker status: $message');
				};
				for (candId in remainingByCand.keys()) {
					final blockers = remainingByCand.get(candId);
					if (blockers == null)
						continue;
					for (blockerId in blockers) {
						final st = blockerStatuses.get(blockerId);
						if (st != null && st != "closed" && st != "pinned") {
							stillBlocked.set(candId, true);
							break;
						}
					}
				}
			}
			start = end;
		}

		final unblocked = new Array<String>();
		for (id in activeIds)
			if (!stillBlocked.exists(id))
				unblocked.push(id);
		return UnblockedIds(unblocked);
	}

	/** Computes durable and ephemeral IDs whose `is_blocked` may change after adding or removing an edge. */
	public static function affectedByDepChangeInTx(tx:UnitOfWorkTx, source:String, srcIsWisp:Bool, target:String, depType:String):AffectedBlockedLookup {
		if (depType != "blocks" && depType != "conditional-blocks" && depType != "waits-for" && depType != "parent-child")
			return AffectedFound({issueIds: [], wispIds: []});

		final issueSeed = srcIsWisp ? new Array<String>() : [source];
		final issueSeen = new Map<String, Bool>();
		final wispSeed = srcIsWisp ? [source] : new Array<String>();
		final wispSeen = new Map<String, Bool>();
		if (srcIsWisp)
			wispSeen.set(source, true);
		else
			issueSeen.set(source, true);

		if (depType == "parent-child" && target != "") {
			final err = loadWaitersOnSpawnerIdsInTx(tx, [target], issueSeed, issueSeen, wispSeed, wispSeen);
			if (err != null)
				return AffectedError(err);
		}
		return expandByParentChildDescendantsInTx(tx, issueSeed, wispSeed, issueSeen, wispSeen);
	}

	/**
		Computes surviving durable and ephemeral IDs whose `is_blocked` may
		change after deleting `deletedIssues` and `deletedWisps`
		(`issueops.AffectedByDeletionInTx`, `blocked_state.go:594-653`).

		Must be called BEFORE deleting the rows so incoming edges and
		parent-child relationships can still be queried.
	**/
	public static function affectedByDeletionInTx(tx:UnitOfWorkTx, deletedIssues:Array<String>, deletedWisps:Array<String>):AffectedBlockedLookup {
		if (deletedIssues.length == 0 && deletedWisps.length == 0)
			return AffectedFound({issueIds: [], wispIds: []});

		final issueSeen = new Map<String, Bool>();
		final wispSeen = new Map<String, Bool>();
		for (id in deletedIssues)
			issueSeen.set(id, true);
		for (id in deletedWisps)
			wispSeen.set(id, true);

		final issueSeed = new Array<String>();
		final wispSeed = new Array<String>();

		final err1 = loadBlockingDependersForIdsInTx(tx, "depends_on_issue_id", deletedIssues, issueSeed, issueSeen, wispSeed, wispSeen);
		if (err1 != null)
			return AffectedError(err1);
		final err2 = loadBlockingDependersForIdsInTx(tx, "depends_on_wisp_id", deletedWisps, issueSeed, issueSeen, wispSeed, wispSeen);
		if (err2 != null)
			return AffectedError(err2);

		final err3 = loadWaitersOnSpawnerIdsByColInTx(tx, "depends_on_issue_id", deletedIssues, issueSeed, issueSeen, wispSeed, wispSeen);
		if (err3 != null)
			return AffectedError(err3);
		final err4 = loadWaitersOnSpawnerIdsByColInTx(tx, "depends_on_wisp_id", deletedWisps, issueSeed, issueSeen, wispSeed, wispSeen);
		if (err4 != null)
			return AffectedError(err4);

		for (id in deletedIssues) {
			final err = loadWaitersWhoseSpawnerIsParentOfInTx(tx, id, false, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err != null)
				return AffectedError(err);
		}
		for (id in deletedWisps) {
			final err = loadWaitersWhoseSpawnerIsParentOfInTx(tx, id, true, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err != null)
				return AffectedError(err);
		}

		final childErr1 = appendChildrenInTx(tx, "dependencies", "depends_on_issue_id", deletedIssues, issueSeen, issueSeed);
		if (childErr1 != null)
			return AffectedError(childErr1);
		final childErr2 = appendChildrenInTx(tx, "wisp_dependencies", "depends_on_issue_id", deletedIssues, wispSeen, wispSeed);
		if (childErr2 != null)
			return AffectedError(childErr2);
		final childErr3 = appendChildrenInTx(tx, "dependencies", "depends_on_wisp_id", deletedWisps, issueSeen, issueSeed);
		if (childErr3 != null)
			return AffectedError(childErr3);
		final childErr4 = appendChildrenInTx(tx, "wisp_dependencies", "depends_on_wisp_id", deletedWisps, wispSeen, wispSeed);
		if (childErr4 != null)
			return AffectedError(childErr4);

		return expandByParentChildDescendantsInTx(tx, issueSeed, wispSeed, issueSeen, wispSeen);
	}

	/** Monotonically marks `is_blocked = 1` across `affected` until fixpoint (`issueops.MarkIsBlockedInTx`). */
	public static function markIsBlockedInTx(tx:UnitOfWorkTx, affected:AffectedBlockedIds):BlockedUpdateOutcome {
		if (affected.issueIds.length == 0 && affected.wispIds.length == 0)
			return BlockedUpdated(false);
		var issuesChanged = false;
		while (true) {
			var changed = false;
			final issueRes = runMarkBatchedInTx(tx, markBlockedTemplate("issues", "dependencies"), affected.issueIds);
			switch issueRes {
				case BatchedChanged(didChange):
					if (didChange) {
						changed = true;
						issuesChanged = true;
					}
				case BatchedError(message):
					return BlockedUpdateError(message);
			}
			final wispRes = runMarkBatchedInTx(tx, markBlockedTemplate("wisps", "wisp_dependencies"), affected.wispIds);
			switch wispRes {
				case BatchedChanged(didChange):
					if (didChange)
						changed = true;
				case BatchedError(message):
					return BlockedUpdateError(message);
			}
			if (!changed)
				return BlockedUpdated(issuesChanged);
		}
	}

	/** Recomputes `is_blocked` (both mark and unmark) across `affected` until fixpoint (`issueops.RecomputeIsBlockedInTx`). */
	public static function recomputeIsBlockedInTx(tx:UnitOfWorkTx, affected:AffectedBlockedIds):BlockedUpdateOutcome {
		if (affected.issueIds.length == 0 && affected.wispIds.length == 0)
			return BlockedUpdated(false);
		var issuesChanged = false;
		while (true) {
			var changed = false;
			final issueRes = runMarkUnmarkBatchedInTx(tx, markBlockedTemplate("issues", "dependencies"), unmarkBlockedTemplate("issues", "dependencies"),
				affected.issueIds);
			switch issueRes {
				case BatchedChanged(didChange):
					if (didChange) {
						changed = true;
						issuesChanged = true;
					}
				case BatchedError(message):
					return BlockedUpdateError(message);
			}
			final wispRes = runMarkUnmarkBatchedInTx(tx, markBlockedTemplate("wisps", "wisp_dependencies"),
				unmarkBlockedTemplate("wisps", "wisp_dependencies"), affected.wispIds);
			switch wispRes {
				case BatchedChanged(didChange):
					if (didChange)
						changed = true;
				case BatchedError(message):
					return BlockedUpdateError(message);
			}
			if (!changed)
				return BlockedUpdated(issuesChanged);
		}
	}

	/**
		Recomputes `is_blocked` across `affected` until fixpoint and sums the
		total rows corrected across every mark/unmark pass (`issueops.recomputeIsBlockedCounting`).
	**/
	public static function recomputeIsBlockedCountingInTx(tx:UnitOfWorkTx, affected:AffectedBlockedIds):BlockedCountOutcome {
		if (affected.issueIds.length == 0 && affected.wispIds.length == 0)
			return BlockedCountUpdated(0, false);
		var total = 0;
		var issuesChanged = false;
		while (true) {
			var passChanged = 0;
			switch runMarkUnmarkBatchedCountingInTx(tx, markBlockedTemplate("issues", "dependencies"), unmarkBlockedTemplate("issues", "dependencies"),
				affected.issueIds) {
				case BatchedCount(n):
					if (n > 0) {
						passChanged += n;
						issuesChanged = true;
					}
				case BatchedCountError(message):
					return BlockedCountError(message);
			}
			switch runMarkUnmarkBatchedCountingInTx(tx, markBlockedTemplate("wisps", "wisp_dependencies"),
				unmarkBlockedTemplate("wisps", "wisp_dependencies"), affected.wispIds) {
				case BatchedCount(n):
					passChanged += n;
				case BatchedCountError(message):
					return BlockedCountError(message);
			}
			total += passChanged;
			if (passChanged == 0)
				return BlockedCountUpdated(total, issuesChanged);
		}
	}

	static function markBlockedTemplate(issueTable:String, depTable:String):String {
		return 'UPDATE $issueTable i SET i.is_blocked = 1, i.updated_at = i.updated_at '
			+ 'WHERE i.id IN (%s) '
			+ 'AND i.is_blocked = 0 '
			+ 'AND i.status <> \'closed\' AND i.status <> \'pinned\' '
			+ 'AND ('
			+ 'EXISTS (SELECT 1 FROM $depTable d JOIN issues t ON t.id = d.depends_on_issue_id '
			+ 'WHERE d.issue_id = i.id AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') '
			+ 'AND t.status <> \'closed\' AND t.status <> \'pinned\') '
			+ 'OR EXISTS (SELECT 1 FROM $depTable d JOIN wisps t ON t.id = d.depends_on_wisp_id '
			+ 'WHERE d.issue_id = i.id AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') '
			+ 'AND t.status <> \'closed\' AND t.status <> \'pinned\') '
			+ 'OR EXISTS (SELECT 1 FROM $depTable d JOIN issues p ON p.id = d.depends_on_issue_id '
			+ 'WHERE d.issue_id = i.id AND d.type = \'parent-child\' AND p.is_blocked = 1) '
			+ 'OR EXISTS (SELECT 1 FROM $depTable d JOIN wisps p ON p.id = d.depends_on_wisp_id '
			+ 'WHERE d.issue_id = i.id AND d.type = \'parent-child\' AND p.is_blocked = 1) '
			+ 'OR EXISTS (SELECT 1 FROM $depTable d WHERE d.issue_id = i.id AND d.type = \'waits-for\' '
			+ 'AND ($WAITS_FOR_GATE_BLOCKED_SQL))'
			+ ')';
	}

	static function unmarkBlockedTemplate(issueTable:String, depTable:String):String {
		return 'UPDATE $issueTable i SET i.is_blocked = 0, i.updated_at = i.updated_at '
			+ 'WHERE i.id IN (%s) '
			+ 'AND i.is_blocked = 1 '
			+ 'AND ('
			+ 'i.status = \'closed\' OR i.status = \'pinned\' '
			+ 'OR ('
			+ 'NOT EXISTS (SELECT 1 FROM $depTable d JOIN issues t ON t.id = d.depends_on_issue_id '
			+ 'WHERE d.issue_id = i.id AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') '
			+ 'AND t.status <> \'closed\' AND t.status <> \'pinned\') '
			+ 'AND NOT EXISTS (SELECT 1 FROM $depTable d JOIN wisps t ON t.id = d.depends_on_wisp_id '
			+ 'WHERE d.issue_id = i.id AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') '
			+ 'AND t.status <> \'closed\' AND t.status <> \'pinned\') '
			+ 'AND NOT EXISTS (SELECT 1 FROM $depTable d JOIN issues p ON p.id = d.depends_on_issue_id '
			+ 'WHERE d.issue_id = i.id AND d.type = \'parent-child\' AND p.is_blocked = 1) '
			+ 'AND NOT EXISTS (SELECT 1 FROM $depTable d JOIN wisps p ON p.id = d.depends_on_wisp_id '
			+ 'WHERE d.issue_id = i.id AND d.type = \'parent-child\' AND p.is_blocked = 1) '
			+ 'AND NOT EXISTS (SELECT 1 FROM $depTable d WHERE d.issue_id = i.id AND d.type = \'waits-for\' '
			+ 'AND ($WAITS_FOR_GATE_BLOCKED_SQL))'
			+ '))';
	}

	static function runMarkBatchedInTx(tx:UnitOfWorkTx, markTemplate:String, ids:Array<String>):BatchedUpdateOutcome {
		if (ids.length == 0)
			return BatchedChanged(false);
		var changed = false;
		var start = 0;
		while (start < ids.length) {
			final end = start + QUERY_BATCH_SIZE < ids.length ? start + QUERY_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final sql = StringTools.replace(markTemplate, "%s", placeholders(batch.length));
			final execRes = tx.execNative(sql, ...dynamicArgs(batch));
			if (execRes.error != null)
				return BatchedError('mark is_blocked: ${execRes.error.text()}');
			if (execRes.result != null) {
				final rowsRes = execRes.result.rowsAffected();
				if (rowsRes.error != null)
					return BatchedError('mark is_blocked (rows affected): ${rowsRes.error.text()}');
				if (isPositiveInt64(rowsRes.value))
					changed = true;
			}
			start = end;
		}
		return BatchedChanged(changed);
	}

	static function runMarkUnmarkBatchedInTx(tx:UnitOfWorkTx, markTemplate:String, unmarkTemplate:String, ids:Array<String>):BatchedUpdateOutcome {
		if (ids.length == 0)
			return BatchedChanged(false);
		var changed = false;
		var start = 0;
		while (start < ids.length) {
			final end = start + QUERY_BATCH_SIZE < ids.length ? start + QUERY_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final args = dynamicArgs(batch);

			final markRes = tx.execNative(StringTools.replace(markTemplate, "%s", ph), ...args);
			if (markRes.error != null)
				return BatchedError('recompute is_blocked (mark): ${markRes.error.text()}');
			if (markRes.result != null) {
				final rowsRes = markRes.result.rowsAffected();
				if (rowsRes.error != null)
					return BatchedError('recompute is_blocked (mark rows affected): ${rowsRes.error.text()}');
				if (isPositiveInt64(rowsRes.value))
					changed = true;
			}

			final unmarkRes = tx.execNative(StringTools.replace(unmarkTemplate, "%s", ph), ...args);
			if (unmarkRes.error != null)
				return BatchedError('recompute is_blocked (unmark): ${unmarkRes.error.text()}');
			if (unmarkRes.result != null) {
				final rowsRes = unmarkRes.result.rowsAffected();
				if (rowsRes.error != null)
					return BatchedError('recompute is_blocked (unmark rows affected): ${rowsRes.error.text()}');
				if (isPositiveInt64(rowsRes.value))
					changed = true;
			}
			start = end;
		}
		return BatchedChanged(changed);
	}

	static function runMarkUnmarkBatchedCountingInTx(tx:UnitOfWorkTx, markTemplate:String, unmarkTemplate:String, ids:Array<String>):BatchedCountOutcome {
		if (ids.length == 0)
			return BatchedCount(0);
		var changed = 0;
		var start = 0;
		while (start < ids.length) {
			final end = start + QUERY_BATCH_SIZE < ids.length ? start + QUERY_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final args = dynamicArgs(batch);

			final markRes = tx.execNative(StringTools.replace(markTemplate, "%s", ph), ...args);
			if (markRes.error != null)
				return BatchedCountError('recompute is_blocked (mark): ${markRes.error.text()}');
			if (markRes.result != null) {
				final rowsRes = markRes.result.rowsAffected();
				if (rowsRes.error != null)
					return BatchedCountError('recompute is_blocked (mark rows affected): ${rowsRes.error.text()}');
				changed += int64ToInt(rowsRes.value);
			}

			final unmarkRes = tx.execNative(StringTools.replace(unmarkTemplate, "%s", ph), ...args);
			if (unmarkRes.error != null)
				return BatchedCountError('recompute is_blocked (unmark): ${unmarkRes.error.text()}');
			if (unmarkRes.result != null) {
				final rowsRes = unmarkRes.result.rowsAffected();
				if (rowsRes.error != null)
					return BatchedCountError('recompute is_blocked (unmark rows affected): ${rowsRes.error.text()}');
				changed += int64ToInt(rowsRes.value);
			}
			start = end;
		}
		return BatchedCount(changed);
	}

	static function int64ToInt(value:go.NativeInt64):Int {
		final parsed = Std.parseInt(StrconvPkg.formatInt(value, 10));
		return parsed != null ? parsed : 0;
	}

	static function isPositiveInt64(value:go.NativeInt64):Bool {
		return NativeIntegers.fromInt64(value).compare(JsonInteger.fromInt(0)) > 0;
	}

	static function expandByParentChildDescendantsInTx(tx:UnitOfWorkTx, issueSeed:Array<String>, wispSeed:Array<String>, issueSeen:Map<String, Bool>,
			wispSeen:Map<String, Bool>):AffectedBlockedLookup {
		final issueQueue = issueSeed.copy();
		final wispQueue = wispSeed.copy();
		var issueHead = 0;
		var wispHead = 0;

		while (issueHead < issueQueue.length || wispHead < wispQueue.length) {
			if (issueHead < issueQueue.length) {
				final end = issueHead + QUERY_BATCH_SIZE < issueQueue.length ? issueHead + QUERY_BATCH_SIZE : issueQueue.length;
				final batch = issueQueue.slice(issueHead, end);
				issueHead = end;
				final err1 = appendChildrenInTx(tx, "dependencies", "depends_on_issue_id", batch, issueSeen, issueQueue);
				if (err1 != null)
					return AffectedError(err1);
				final err2 = appendChildrenInTx(tx, "wisp_dependencies", "depends_on_issue_id", batch, wispSeen, wispQueue);
				if (err2 != null)
					return AffectedError(err2);
			}
			if (wispHead < wispQueue.length) {
				final end = wispHead + QUERY_BATCH_SIZE < wispQueue.length ? wispHead + QUERY_BATCH_SIZE : wispQueue.length;
				final batch = wispQueue.slice(wispHead, end);
				wispHead = end;
				final err1 = appendChildrenInTx(tx, "dependencies", "depends_on_wisp_id", batch, issueSeen, issueQueue);
				if (err1 != null)
					return AffectedError(err1);
				final err2 = appendChildrenInTx(tx, "wisp_dependencies", "depends_on_wisp_id", batch, wispSeen, wispQueue);
				if (err2 != null)
					return AffectedError(err2);
			}
		}
		return AffectedFound({issueIds: issueQueue, wispIds: wispQueue});
	}

	static function appendChildrenInTx(tx:UnitOfWorkTx, depTable:String, parentCol:String, parentIds:Array<String>, seen:Map<String, Bool>,
			queue:Array<String>):Null<String> {
		if (parentIds.length == 0)
			return null;
		final query = 'SELECT issue_id FROM $depTable WHERE type = \'parent-child\' AND $parentCol = ?';
		for (parentId in parentIds) {
			final queried = tx.queryNative(query, parentId);
			if (queried.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(queried.error))
					continue;
				return 'expand children from $depTable on $parentCol: ${queried.error.text()}';
			}
			final rows = queried.rows;
			while (rows.next()) {
				final child = new NullString();
				final scanErr = rows.scanNative(child);
				if (scanErr != null) {
					rows.closeNative();
					return 'expand children: scan: ${scanErr.text()}';
				}
				if (child.valid && !seen.exists(child.string)) {
					seen.set(child.string, true);
					queue.push(child.string);
				}
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return 'expand children: rows: ${rowErr.text()}';
			if (closeErr != null)
				return 'expand children: close: ${closeErr.text()}';
		}
		return null;
	}

	static function loadBlockingDependersInTx(tx:UnitOfWorkTx, targetCol:String, targetId:String, issueSeed:Array<String>, issueSeen:Map<String, Bool>,
			wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		for (isWisp in [false, true]) {
			final depTable = isWisp ? "wisp_dependencies" : "dependencies";
			final query = 'SELECT issue_id FROM $depTable WHERE (type = \'blocks\' OR type = \'conditional-blocks\') AND $targetCol = ?';
			final queried = tx.queryNative(query, targetId);
			if (queried.error != null) {
				if (isWisp && isTableNotExist(queried.error))
					continue;
				return 'load blocking dependers from $depTable: ${queried.error.text()}';
			}
			final rows = queried.rows;
			final targetSeed = isWisp ? wispSeed : issueSeed;
			final targetSeen = isWisp ? wispSeen : issueSeen;
			while (rows.next()) {
				final depender = new NullString();
				final scanErr = rows.scanNative(depender);
				if (scanErr != null) {
					rows.closeNative();
					return 'load blocking dependers: scan: ${scanErr.text()}';
				}
				if (depender.valid && !targetSeen.exists(depender.string)) {
					targetSeen.set(depender.string, true);
					targetSeed.push(depender.string);
				}
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return 'load blocking dependers: rows: ${rowErr.text()}';
			if (closeErr != null)
				return 'load blocking dependers: close: ${closeErr.text()}';
		}
		return null;
	}

	static function loadWaitersOnSpawnerIdsInTx(tx:UnitOfWorkTx, spawnerIds:Array<String>, issueSeed:Array<String>, issueSeen:Map<String, Bool>,
			wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		final err1 = loadWaitersOnSpawnerIdsByColInTx(tx, "depends_on_issue_id", spawnerIds, issueSeed, issueSeen, wispSeed, wispSeen);
		if (err1 != null)
			return err1;
		return loadWaitersOnSpawnerIdsByColInTx(tx, "depends_on_wisp_id", spawnerIds, issueSeed, issueSeen, wispSeed, wispSeen);
	}

	static function loadWaitersOnSpawnerIdsByColInTx(tx:UnitOfWorkTx, targetCol:String, spawnerIds:Array<String>, issueSeed:Array<String>,
			issueSeen:Map<String, Bool>, wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		if (spawnerIds.length == 0)
			return null;
		for (spawnerId in spawnerIds) {
			for (isWisp in [false, true]) {
				final depTable = isWisp ? "wisp_dependencies" : "dependencies";
				final query = 'SELECT issue_id FROM $depTable WHERE type = \'waits-for\' AND $targetCol = ?';
				final queried = tx.queryNative(query, spawnerId);
				if (queried.error != null) {
					if (isWisp && isTableNotExist(queried.error))
						continue;
					return 'load waiters from $depTable: ${queried.error.text()}';
				}
				final rows = queried.rows;
				final targetSeed = isWisp ? wispSeed : issueSeed;
				final targetSeen = isWisp ? wispSeen : issueSeen;
				while (rows.next()) {
					final waiter = new NullString();
					final scanErr = rows.scanNative(waiter);
					if (scanErr != null) {
						rows.closeNative();
						return 'load waiters: scan: ${scanErr.text()}';
					}
					if (waiter.valid && !targetSeen.exists(waiter.string)) {
						targetSeen.set(waiter.string, true);
						targetSeed.push(waiter.string);
					}
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return 'load waiters: rows: ${rowErr.text()}';
				if (closeErr != null)
					return 'load waiters: close: ${closeErr.text()}';
			}
		}
		return null;
	}

	static function loadBlockingDependersForIdsInTx(tx:UnitOfWorkTx, targetCol:String, ids:Array<String>, issueSeed:Array<String>,
			issueSeen:Map<String, Bool>, wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		if (ids.length == 0)
			return null;
		for (id in ids) {
			for (isWisp in [false, true]) {
				final depTable = isWisp ? "wisp_dependencies" : "dependencies";
				final query = 'SELECT issue_id FROM $depTable WHERE $targetCol = ? AND (type = \'blocks\' OR type = \'conditional-blocks\')';
				final queried = tx.queryNative(query, id);
				if (queried.error != null) {
					if (isWisp && isTableNotExist(queried.error))
						continue;
					return 'load dependers from $depTable: ${queried.error.text()}';
				}
				final rows = queried.rows;
				final targetSeed = isWisp ? wispSeed : issueSeed;
				final targetSeen = isWisp ? wispSeen : issueSeen;
				while (rows.next()) {
					final depender = new NullString();
					final scanErr = rows.scanNative(depender);
					if (scanErr != null) {
						rows.closeNative();
						return 'load dependers: scan: ${scanErr.text()}';
					}
					if (depender.valid && !targetSeen.exists(depender.string)) {
						targetSeen.set(depender.string, true);
						targetSeed.push(depender.string);
					}
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return 'load dependers: rows: ${rowErr.text()}';
				if (closeErr != null)
					return 'load dependers: close: ${closeErr.text()}';
			}
		}
		return null;
	}

	static function loadWaitersWhoseSpawnerIsParentOfInTx(tx:UnitOfWorkTx, childId:String, childIsWisp:Bool, issueSeed:Array<String>,
			issueSeen:Map<String, Bool>, wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		final depTable = childIsWisp ? "wisp_dependencies" : "dependencies";
		final queried = tx.queryNative('SELECT depends_on_issue_id, depends_on_wisp_id FROM $depTable WHERE issue_id = ? AND type = \'parent-child\'', childId);
		if (queried.error != null) {
			if (childIsWisp && isTableNotExist(queried.error))
				return null;
			return 'waiters on parent of $childId: load parents: ${queried.error.text()}';
		}
		final rows = queried.rows;
		final issueParentIds = new Array<String>();
		final wispParentIds = new Array<String>();
		while (rows.next()) {
			final ip = new NullString();
			final wp = new NullString();
			final scanErr = rows.scanNative(ip, wp);
			if (scanErr != null) {
				rows.closeNative();
				return 'waiters on parent of $childId: scan: ${scanErr.text()}';
			}
			if (ip.valid)
				issueParentIds.push(ip.string);
			if (wp.valid)
				wispParentIds.push(wp.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'waiters on parent of $childId: rows: ${rowErr.text()}';
		if (closeErr != null)
			return 'waiters on parent of $childId: close: ${closeErr.text()}';

		if (issueParentIds.length > 0) {
			final err = loadWaitersOnSpawnerIdsByColInTx(tx, "depends_on_issue_id", issueParentIds, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err != null)
				return err;
		}
		if (wispParentIds.length > 0) {
			final err = loadWaitersOnSpawnerIdsByColInTx(tx, "depends_on_wisp_id", wispParentIds, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err != null)
				return err;
		}
		return null;
	}

	static function loadStatusByIdInTx(tx:UnitOfWorkTx, ids:Array<String>):StatusMapLookup {
		final statusById = new Map<String, String>();
		if (ids.length == 0)
			return StatusMapLoaded(statusById);
		final unique = new Array<String>();
		final seen = new Map<String, Bool>();
		for (id in ids) {
			if (!seen.exists(id)) {
				seen.set(id, true);
				unique.push(id);
			}
		}
		var start = 0;
		while (start < unique.length) {
			final end = start + QUERY_BATCH_SIZE < unique.length ? start + QUERY_BATCH_SIZE : unique.length;
			final batch = unique.slice(start, end);
			final ph = placeholders(batch.length);
			final args = dynamicArgs(batch);
			for (table in ["issues", "wisps"]) {
				final queried = tx.queryNative('SELECT id, status FROM $table WHERE id IN ($ph)', ...args);
				if (queried.error != null) {
					if (table == "wisps" && isTableNotExist(queried.error))
						continue;
					return StatusMapError('load status from $table: ${queried.error.text()}');
				}
				final rows = queried.rows;
				while (rows.next()) {
					final idVal = new NullString();
					final statusVal = new NullString();
					final scanErr = rows.scanNative(idVal, statusVal);
					if (scanErr != null) {
						rows.closeNative();
						return StatusMapError('scan status from $table: ${scanErr.text()}');
					}
					if (idVal.valid && statusVal.valid)
						statusById.set(idVal.string, statusVal.string);
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return StatusMapError('rows status from $table: ${rowErr.text()}');
				if (closeErr != null)
					return StatusMapError('close status from $table: ${closeErr.text()}');
			}
			start = end;
		}
		return StatusMapLoaded(statusById);
	}

	static function removeId(ids:Array<String>, target:String):Array<String> {
		final out = new Array<String>();
		for (id in ids)
			if (id != target)
				out.push(id);
		return out;
	}

	static function placeholders(count:Int):String {
		return [for (_ in 0...count) "?"].join(",");
	}

	static function dynamicArgs(items:Array<String>):Array<Dynamic> {
		return [for (item in items) (item : Dynamic)];
	}
}

private enum BatchedUpdateOutcome {
	BatchedChanged(changed:Bool);
	BatchedError(message:String);
}

private enum BatchedCountOutcome {
	BatchedCount(count:Int);
	BatchedCountError(message:String);
}

private enum StatusMapLookup {
	StatusMapLoaded(map:Map<String, String>);
	StatusMapError(message:String);
}
