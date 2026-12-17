package beadshx.store;

import beadshx.nativeextern.database.sql.NullString;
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
