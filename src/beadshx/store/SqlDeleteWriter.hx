package beadshx.store;

import beadshx.cli.DeleteView.DeletePreviewIssue;
import beadshx.cli.DeleteView.DeleteTxResult;
import beadshx.cli.DeleteView.MAX_CASCADE_RESULTS;
import beadshx.cli.DeleteView.SingleDeletePreviewData;
import beadshx.cli.DeleteView.SinglePreviewDepRecord;
import beadshx.cli.DeleteView.expandCascadeClosure;
import beadshx.cli.DeleteView.rewriteDeletedReference;
import beadshx.cli.DeleteView.uniqueStrings;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlBlockedState.AffectedBlockedIds;
import beadshx.store.SqlIssueRow.SQL_ISSUE_COLUMNS;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;
import beadshx.store.UpdateRules.UpdateFieldValue;
import beadshx.store.UpdateRules.UpdateIssuePatch;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.UpdateRules.UpdateNullableText;
import beadshx.store.uow.SqlWriteBoundary.SqlResult;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.Json;

/**
	Haxe-owned SQL implementation of `bd delete` inside a single unit-of-work
	transaction (`internal/storage/issueops/delete_role.go`, `delete.go`,
	`journal.go`, `journal_dependencies.go`, `embeddeddolt/deleter.go`).

	Why: executes existence probe, external-dependent guard, BFS cascade
	expansion (capped at 10,000), pre-delete neighborhood hydration, row counts,
	conditional `bd_events_journal` emission, `issues`/`wisps`/`leases` deletion,
	`SqlBlockedState` recomputation, and `[deleted:<id>]` neighbor text rewrite
	within one SQL snapshot so no partial state can escape on error.

	What: runs purely over `UnitOfWorkTx` with zero `cgo` build tag and zero
	edits to `EmbeddedWritePort`.
**/
@:goNative
final class SqlDeleteWriter {
	static inline final DELETE_BATCH_SIZE = 50;
	static inline final DEP_TARGET_EXPR = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static final DELETE_CASCADE_TABLES = [
		"issues",
		"dependencies",
		"labels",
		"comments",
		"events",
		"provenance_events",
		"child_counters",
		"issue_snapshots",
		"compaction_snapshots"
	];

	/**
		Reports whether `bd_events_journal` is enabled for `beadsDir`, matching
		upstream `eventsjournal.EnabledFor` (`internal/eventsjournal/activation.go:53-110`):
		`BD_EVENTS_JOURNAL` env var wins when parseable; otherwise workspace
		`config.yaml` `events-journal`; default is `false`.
	**/
	public static function isEventsJournalEnabled(beadsDir:String):Bool {
		final envRaw = environmentValue("BD_EVENTS_JOURNAL");
		final envParsed = parseJournalBool(envRaw);
		if (envParsed != null)
			return envParsed;
		if (beadsDir == "")
			return false;
		final config = LayeredConfig.forWorkspace(beadsDir);
		final cfgParsed = parseJournalBool(config.getString("events-journal"));
		return cfgParsed != null ? cfgParsed : false;
	}

	/**
		Executes `issueops.DeleteInTx` inside `tx` for already-deduplicated exact `ids`.

		When `dryRun` is `true`, performs only `SELECT` reads and returns counts
		with an empty commit message so zero rows change and no Dolt commit runs.
	**/
	public static function deleteInTx(tx:UnitOfWorkTx, beadsDir:String, rawIds:Array<String>, actor:String, cascade:Bool, force:Bool, dryRun:Bool,
			commitNow:Bool):UnitOfWorkBodyOutcome<DeleteTxResult> {
		final ids = uniqueStrings(rawIds);
		if (ids.length == 0) {
			return TxCommit({
				deleted: 0,
				dependencies: 0,
				labels: 0,
				events: 0,
				referencesUpdated: 0,
				orphaned: [],
				dryRun: dryRun
			}, "");
		}

		// 1. Existence probe across both planes (`WispIDSetInTx` + `issues` probe).
		final initialWispSet = switch wispIdSetInTx(tx, ids) {
			case Failure(message):
				return TxAbort(StorageError, 'delete: classify planes: $message');
			case Success(set): set;
		};
		final missing = switch findMissingIdsInTx(tx, ids, initialWispSet) {
			case Failure(message):
				return TxAbort(StorageError, 'delete: resolve ids: $message');
			case Success(list): list;
		};
		if (missing.length > 0)
			return TxAbort(NotFound, 'issues not found: ${missing.join(", ")}');

		final idSet = new Map<String, Bool>();
		for (id in ids)
			idSet.set(id, true);

		// 2. External-dependent guard when `!cascade`.
		var orphaned = new Array<String>();
		if (!cascade) {
			final external = switch externalDependentsBySourceInTx(tx, ids, idSet) {
				case Failure(message):
					return TxAbort(StorageError, 'delete: check dependents: $message');
				case Success(bySource): bySource;
			};
			if (!force) {
				for (id in ids) {
					final deps = external.get(id);
					if (deps != null && deps.length > 0) {
						return TxAbort(ValidationFailed,
							'issue $id has dependents not in deletion set; use --cascade to delete them or --force to orphan them');
					}
				}
			} else {
				final orphanSet = new Map<String, Bool>();
				for (deps in external) {
					for (depId in deps)
						orphanSet.set(depId, true);
				}
				orphaned = sortedKeys(orphanSet);
			}
		}

		// 3. Resolve full deletion set (exact IDs or BFS cascade closure) and partition by plane.
		final allIds = if (cascade) {
			switch expandCascadeClosure(ids, batch -> queryDirectDependentsBatchInTx(tx, batch), MAX_CASCADE_RESULTS) {
				case Failure(message):
					return TxAbort(ValidationFailed, 'delete: expand cascade: $message');
				case Success(closure): closure;
			};
		} else {
			ids.copy();
		};

		final allWispSet = switch wispIdSetInTx(tx, allIds) {
			case Failure(message):
				return TxAbort(StorageError, 'delete: partition delete ids: $message');
			case Success(set): set;
		};
		final wispIds = new Array<String>();
		final regularIds = new Array<String>();
		for (id in allIds) {
			if (allWispSet.exists(id))
				wispIds.push(id);
			else
				regularIds.push(id);
		}

		// 4. Hydrate surviving neighbor rows BEFORE deleting edges.
		final neighbors = if (!dryRun) {
			switch loadDeleteNeighborsInTx(tx, allIds) {
				case Failure(message):
					return TxAbort(StorageError, message);
				case Success(rows): rows;
			};
		} else {
			[];
		};

		// 5. Count associated dependencies, labels, and events.
		final counts = switch countAssociatedRowsInTx(tx, allIds, regularIds, wispIds) {
			case Failure(message):
				return TxAbort(StorageError, message);
			case Success(c): c;
		};

		if (dryRun) {
			return TxCommit({
				deleted: regularIds.length + wispIds.length,
				dependencies: counts.dependencies,
				labels: counts.labels,
				events: counts.events,
				referencesUpdated: 0,
				orphaned: orphaned,
				dryRun: true
			}, "");
		}

		// 6. Compute affected blocked-state targets BEFORE deletion.
		final affected = switch affectedByDeletionInTx(tx, regularIds, wispIds) {
			case Failure(message):
				return TxAbort(StorageError, 'affected by batch delete: $message');
			case Success(idsPair): idsPair;
		};

		final journalOn = isEventsJournalEnabled(beadsDir);
		final journaledRegulars = if (journalOn) {
			switch existingIssueIdsInTableInTx(tx, "issues", regularIds) {
				case Failure(message):
					return TxAbort(StorageError, 'journal: resolve deleted ids in issues: $message');
				case Success(existing): existing;
			};
		} else {
			[];
		};

		// 7. Journal dependency removals before edges disappear (when enabled).
		if (journalOn) {
			final jDepErr = recordDependencyRemovalsForIssuesInTx(tx, allIds);
			if (jDepErr != null)
				return TxAbort(StorageError, 'journal dependency removals for batch delete: $jDepErr');
		}

		// 8. Delete wisps (row + journal delete + cross-plane inbound deps in `dependencies`).
		for (wispId in wispIds) {
			final delRes = tx.execNative("DELETE FROM wisps WHERE id = ?", wispId);
			if (delRes.error != null)
				return TxAbort(StorageError, 'delete wisp $wispId: delete issue from wisps: ${delRes.error.text()}');
			final nRows = rowsAffectedInt(delRes.result);
			if (nRows == 0)
				return TxAbort(NotFound, 'delete wisp $wispId: not found: issue $wispId');
			if (journalOn) {
				final jErr = recordJournalRowInTx(tx, "delete", wispId, null, null);
				if (jErr != null)
					return TxAbort(StorageError, jErr);
			}
			final crossDel = tx.execNative("DELETE FROM dependencies WHERE depends_on_wisp_id = ?", wispId);
			if (crossDel.error != null)
				return TxAbort(StorageError, 'delete wisp $wispId from dependencies: ${crossDel.error.text()}');
		}

		// 9. Delete regular issues in batches of 50 (+ leases).
		var totalRegularsDeleted = 0;
		var start = 0;
		while (start < regularIds.length) {
			final end = start + DELETE_BATCH_SIZE < regularIds.length ? start + DELETE_BATCH_SIZE : regularIds.length;
			final batch = regularIds.slice(start, end);
			final ph = placeholders(batch.length);

			final delIssues = tx.execStrings('DELETE FROM issues WHERE id IN ($ph)', batch);
			if (delIssues.error != null)
				return TxAbort(StorageError, 'delete issues: ${delIssues.error.text()}');
			totalRegularsDeleted += rowsAffectedInt(delIssues.result);

			final delLeases = tx.execStrings('DELETE FROM leases WHERE issue_id IN ($ph)', batch);
			if (delLeases.error != null && !isTableNotExist(delLeases.error))
				return TxAbort(StorageError, 'delete leases: ${delLeases.error.text()}');
			start = end;
		}
		final actualDeleted = totalRegularsDeleted + wispIds.length;

		// 10. Journal regular deletes (when enabled).
		if (journalOn) {
			for (regId in journaledRegulars) {
				final jErr = recordJournalRowInTx(tx, "delete", regId, null, null);
				if (jErr != null)
					return TxAbort(StorageError, jErr);
			}
		}

		// 11. Recompute `is_blocked` across surviving affected rows and journal any flips.
		final blockedBefore = journalOn ? captureBlockedSnapshotInTx(tx, affected) : null;
		switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
			case BlockedUpdated(_):
				if (journalOn && blockedBefore != null) {
					final blockedJournalErr = recordBlockedJournalChangesInTx(tx, blockedBefore, affected);
					if (blockedJournalErr != null)
						return TxAbort(StorageError, blockedJournalErr);
				}
			case BlockedUpdateError(message):
				return TxAbort(StorageError, 'recompute is_blocked after batch delete: $message');
		}

		// 12. Rewrite `[deleted:<id>]` text references in surviving connected neighbors.
		final rewrittenCount = switch rewriteDeletedReferencesInTx(tx, allIds, neighbors, actor, journalOn) {
			case Failure(message):
				return TxAbort(StorageError, message);
			case Success(count): count;
		};

		// 13. Mark all Dolt-versioned cascade tables dirty and build commit message.
		if (regularIds.length > 0) {
			for (table in DELETE_CASCADE_TABLES)
				tx.markDirty(table);
		} else if (wispIds.length > 0) {
			tx.markDirty("dependencies");
		}
		final commitMessage = (commitNow && actualDeleted > 0) ? 'bd: delete $actualDeleted issue(s)' : "";
		return TxCommit({
			deleted: actualDeleted,
			dependencies: counts.dependencies,
			labels: counts.labels,
			events: counts.events,
			referencesUpdated: rewrittenCount,
			orphaned: orphaned,
			dryRun: false
		}, commitMessage);
	}

	/**
		Loads read-only edge and neighbor details for single-issue human delete
		previews (`cmd/bd/delete.go:renderSingleDeletePreview`).
	**/
	public static function loadSingleDeletePreviewInTx(tx:UnitOfWorkTx, issueId:String):UnitOfWorkBodyOutcome<SingleDeletePreviewData> {
		final selfMap = switch loadPreviewIssuesInTx(tx, [issueId]) {
			case Failure(message):
				return TxAbort(StorageError, message);
			case Success(m): m;
		};
		final self = selfMap.get(issueId);
		if (self == null)
			return TxAbort(NotFound, 'issue $issueId not found');

		final wispSet = switch wispIdSetInTx(tx, [issueId]) {
			case Failure(message):
				return TxAbort(StorageError, message);
			case Success(set): set;
		};
		final ownDepTable = wispSet.exists(issueId) ? "wisp_dependencies" : "dependencies";

		final depRecords = new Array<SinglePreviewDepRecord>();
		final outgoingTargetIds = new Array<String>();
		final outgoingQuery = tx.queryNative('SELECT issue_id, $DEP_TARGET_EXPR AS depends_on_id, type FROM $ownDepTable WHERE issue_id = ?', issueId);
		if (outgoingQuery.error != null) {
			if (!(ownDepTable == "wisp_dependencies" && isTableNotExist(outgoingQuery.error)))
				return TxAbort(StorageError, 'getting dependency records: ${outgoingQuery.error.text()}');
		} else {
			final rows = outgoingQuery.rows;
			while (rows.next()) {
				final src = new NullString();
				final dst = new NullString();
				final typ = new NullString();
				final scanErr = rows.scanNative(src, dst, typ);
				if (scanErr != null) {
					rows.closeNative();
					return TxAbort(StorageError, 'getting dependency records: ${scanErr.text()}');
				}
				if (src.valid && dst.valid && typ.valid) {
					depRecords.push({issueId: src.string, dependsOnId: dst.string, depType: typ.string});
					outgoingTargetIds.push(dst.string);
				}
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return TxAbort(StorageError, 'getting dependency records: ${rowErr.text()}');
			if (closeErr != null)
				return TxAbort(StorageError, 'getting dependency records: ${closeErr.text()}');
		}

		final dependentIds = new Array<String>();
		final depSeen = new Map<String, Bool>();
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			final q = tx.queryNative('SELECT issue_id FROM $depTable WHERE $DEP_TARGET_EXPR = ?', issueId);
			if (q.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
					continue;
				return TxAbort(StorageError, 'getting dependents: ${q.error.text()}');
			}
			final rows = q.rows;
			while (rows.next()) {
				final idVal = new NullString();
				final scanErr = rows.scanNative(idVal);
				if (scanErr != null) {
					rows.closeNative();
					return TxAbort(StorageError, 'getting dependents: ${scanErr.text()}');
				}
				if (idVal.valid && !depSeen.exists(idVal.string)) {
					depSeen.set(idVal.string, true);
					dependentIds.push(idVal.string);
				}
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return TxAbort(StorageError, 'getting dependents: ${rowErr.text()}');
			if (closeErr != null)
				return TxAbort(StorageError, 'getting dependents: ${closeErr.text()}');
		}

		final hydrateIds = new Array<String>();
		final hydrateSeen = new Map<String, Bool>();
		for (id in outgoingTargetIds) {
			if (!hydrateSeen.exists(id)) {
				hydrateSeen.set(id, true);
				hydrateIds.push(id);
			}
		}
		for (id in dependentIds) {
			if (!hydrateSeen.exists(id)) {
				hydrateSeen.set(id, true);
				hydrateIds.push(id);
			}
		}
		final hydrated = switch loadPreviewIssuesInTx(tx, hydrateIds) {
			case Failure(message):
				return TxAbort(StorageError, 'getting dependencies: $message');
			case Success(m): m;
		};

		final dependents = new Array<DeletePreviewIssue>();
		for (id in dependentIds) {
			final row = hydrated.get(id);
			if (row != null)
				dependents.push(row);
		}
		final connectedIds = [for (id in hydrated.keys()) id];
		connectedIds.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		final connectedIssues = new Array<DeletePreviewIssue>();
		for (id in connectedIds) {
			final row = hydrated.get(id);
			if (row != null)
				connectedIssues.push(row);
		}

		return TxCommit({
			issue: self,
			depRecords: depRecords,
			dependents: dependents,
			connectedIssues: connectedIssues
		}, "");
	}

	/**
		Records one row in `bd_events_journal` when journaling is active
		(`internal/storage/issueops/journal.go:insertEventRow`).

		Shared with `SqlPromoteWriter` and `SqlEpicReader` so journal sequence
		allocation and healing never drift across writers.
	**/
	public static function recordIssueEventJournalInTx(tx:UnitOfWorkTx, op:String, issueId:String):Null<String> {
		final snapJson = switch loadJournalIssueJsonInTx(tx, issueId) {
			case Failure(message): return 'journal: snapshot $op for $issueId: $message';
			case Success(json): json;
		};
		return recordJournalRowInTx(tx, op, issueId, snapJson, null);
	}

	static function parseJournalBool(raw:String):Null<Bool> {
		final v = goTrimSpace(raw);
		if (v == "")
			return null;
		return switch v.toLowerCase() {
			case "1" | "t" | "true" | "yes" | "on": true;
			case "0" | "f" | "false" | "no" | "off": false;
			case _: null;
		};
	}

	static function wispIdSetInTx(tx:UnitOfWorkTx, ids:Array<String>):StoreResult<Map<String, Bool>> {
		final set = new Map<String, Bool>();
		if (ids.length == 0)
			return Success(set);
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final q = tx.queryStrings('SELECT id FROM wisps WHERE id IN ($ph)', batch);
			if (q.error != null) {
				if (isTableNotExist(q.error))
					return Success(set);
				return Failure('wisp id set: ${q.error.text()}');
			}
			final rows = q.rows;
			while (rows.next()) {
				final idVal = new NullString();
				final scanErr = rows.scanNative(idVal);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('wisp id set: scan: ${scanErr.text()}');
				}
				if (idVal.valid)
					set.set(idVal.string, true);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('wisp id set: rows: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('wisp id set: close: ${closeErr.text()}');
			start = end;
		}
		return Success(set);
	}

	static function findMissingIdsInTx(tx:UnitOfWorkTx, ids:Array<String>, wispSet:Map<String, Bool>):StoreResult<Array<String>> {
		final present = new Map<String, Bool>();
		final permIds = new Array<String>();
		for (id in ids) {
			if (wispSet.exists(id))
				present.set(id, true);
			else
				permIds.push(id);
		}
		final foundPerm = switch existingIssueIdsInTableInTx(tx, "issues", permIds) {
			case Failure(message): return Failure(message);
			case Success(list): list;
		};
		for (id in foundPerm)
			present.set(id, true);
		final missing = new Array<String>();
		for (id in ids) {
			if (!present.exists(id))
				missing.push(id);
		}
		return Success(missing);
	}

	static function existingIssueIdsInTableInTx(tx:UnitOfWorkTx, table:String, ids:Array<String>):StoreResult<Array<String>> {
		if (ids.length == 0)
			return Success([]);
		final exists = new Map<String, Bool>();
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final q = tx.queryStrings('SELECT id FROM $table WHERE id IN ($ph)', batch);
			if (q.error != null) {
				if (table == "wisps" && isTableNotExist(q.error))
					return Success([]);
				return Failure(q.error.text());
			}
			final rows = q.rows;
			while (rows.next()) {
				final idVal = new NullString();
				final scanErr = rows.scanNative(idVal);
				if (scanErr != null) {
					rows.closeNative();
					return Failure(scanErr.text());
				}
				if (idVal.valid)
					exists.set(idVal.string, true);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure(rowErr.text());
			if (closeErr != null)
				return Failure(closeErr.text());
			start = end;
		}
		final actual = new Array<String>();
		for (id in ids) {
			if (exists.exists(id))
				actual.push(id);
		}
		return Success(actual);
	}

	static function externalDependentsBySourceInTx(tx:UnitOfWorkTx, ids:Array<String>, idSet:Map<String, Bool>):StoreResult<Map<String, Array<String>>> {
		final bySource = new Map<String, Map<String, Bool>>();
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			for (depTable in ["dependencies", "wisp_dependencies"]) {
				final q = tx.queryStrings('SELECT $DEP_TARGET_EXPR AS depends_on_id, issue_id FROM $depTable WHERE $DEP_TARGET_EXPR IN ($ph)', batch);
				if (q.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
						continue;
					return Failure('query dependents from $depTable: ${q.error.text()}');
				}
				final rows = q.rows;
				while (rows.next()) {
					final target = new NullString();
					final dependent = new NullString();
					final scanErr = rows.scanNative(target, dependent);
					if (scanErr != null) {
						rows.closeNative();
						return Failure('scan dependent: ${scanErr.text()}');
					}
					if (!target.valid || !dependent.valid || idSet.exists(dependent.string))
						continue;
					var set = bySource.get(target.string);
					if (set == null) {
						set = new Map<String, Bool>();
						bySource.set(target.string, set);
					}
					set.set(dependent.string, true);
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return Failure('iterate dependents from $depTable: ${rowErr.text()}');
				if (closeErr != null)
					return Failure('close dependents from $depTable: ${closeErr.text()}');
			}
			start = end;
		}
		final out = new Map<String, Array<String>>();
		for (target in bySource.keys())
			out.set(target, sortedKeys(bySource.get(target)));
		return Success(out);
	}

	static function queryDirectDependentsBatchInTx(tx:UnitOfWorkTx, batch:Array<String>):StoreResult<Array<String>> {
		final ph = placeholders(batch.length);
		final found = new Array<String>();
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			final q = tx.queryStrings('SELECT issue_id FROM $depTable WHERE $DEP_TARGET_EXPR IN ($ph)', batch);
			if (q.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
					continue;
				return Failure('query dependents for batch from $depTable: ${q.error.text()}');
			}
			final rows = q.rows;
			while (rows.next()) {
				final depId = new NullString();
				final scanErr = rows.scanNative(depId);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('scan dependent: ${scanErr.text()}');
				}
				if (depId.valid)
					found.push(depId.string);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('iterate dependents for batch from $depTable: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('close dependents for batch from $depTable: ${closeErr.text()}');
		}
		return Success(found);
	}

	static function loadDeleteNeighborsInTx(tx:UnitOfWorkTx, ids:Array<String>):StoreResult<Array<NeighborRow>> {
		if (ids.length == 0)
			return Success([]);
		final deleting = new Map<String, Bool>();
		for (id in ids)
			deleting.set(id, true);
		final neighborSet = new Map<String, Bool>();
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final doubled = batch.concat(batch);
			for (depTable in ["dependencies", "wisp_dependencies"]) {
				final q = tx.queryStrings('SELECT issue_id, $DEP_TARGET_EXPR AS depends_on_id FROM $depTable WHERE issue_id IN ($ph) OR $DEP_TARGET_EXPR IN ($ph)',
					doubled);
				if (q.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
						continue;
					return Failure('query neighbors from $depTable: ${q.error.text()}');
				}
				final rows = q.rows;
				while (rows.next()) {
					final src = new NullString();
					final dst = new NullString();
					final scanErr = rows.scanNative(src, dst);
					if (scanErr != null) {
						rows.closeNative();
						return Failure('scan neighbor: ${scanErr.text()}');
					}
					if (src.valid && src.string != "" && !deleting.exists(src.string))
						neighborSet.set(src.string, true);
					if (dst.valid && dst.string != "" && !deleting.exists(dst.string))
						neighborSet.set(dst.string, true);
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return Failure('iterate neighbors from $depTable: ${rowErr.text()}');
				if (closeErr != null)
					return Failure('close neighbors from $depTable: ${closeErr.text()}');
			}
			start = end;
		}
		final sortedIds = sortedKeys(neighborSet);
		if (sortedIds.length == 0)
			return Success([]);
		final loaded = switch loadPreviewIssuesInTx(tx, sortedIds) {
			case Failure(message): return Failure('hydrate neighbors: $message');
			case Success(m): m;
		};
		final out = new Array<NeighborRow>();
		for (id in sortedIds) {
			final item = loaded.get(id);
			if (item != null) {
				out.push({
					id: item.id,
					description: item.description,
					notes: item.notes,
					design: item.design,
					acceptanceCriteria: item.acceptanceCriteria
				});
			}
		}
		return Success(out);
	}

	static function loadPreviewIssuesInTx(tx:UnitOfWorkTx, ids:Array<String>):StoreResult<Map<String, DeletePreviewIssue>> {
		final byId = new Map<String, DeletePreviewIssue>();
		if (ids.length == 0)
			return Success(byId);
		final wispSet = switch wispIdSetInTx(tx, ids) {
			case Failure(message): return Failure(message);
			case Success(s): s;
		};
		final wispIds = new Array<String>();
		final permIds = new Array<String>();
		for (id in ids) {
			if (wispSet.exists(id))
				wispIds.push(id);
			else
				permIds.push(id);
		}
		for (pair in [{table: "issues", list: permIds}, {table: "wisps", list: wispIds}]) {
			var start = 0;
			while (start < pair.list.length) {
				final end = start + DELETE_BATCH_SIZE < pair.list.length ? start + DELETE_BATCH_SIZE : pair.list.length;
				final batch = pair.list.slice(start, end);
				final ph = placeholders(batch.length);
				final q = tx.queryStrings('SELECT id, title, description, notes, design, acceptance_criteria FROM ${pair.table} WHERE id IN ($ph)', batch);
				if (q.error != null) {
					if (pair.table == "wisps" && isTableNotExist(q.error))
						break;
					return Failure('load issues from ${pair.table}: ${q.error.text()}');
				}
				final rows = q.rows;
				while (rows.next()) {
					final idVal = new NullString();
					final titleVal = new NullString();
					final descVal = new NullString();
					final notesVal = new NullString();
					final designVal = new NullString();
					final accVal = new NullString();
					final scanErr = rows.scanNative(idVal, titleVal, descVal, notesVal, designVal, accVal);
					if (scanErr != null) {
						rows.closeNative();
						return Failure('scan preview issue: ${scanErr.text()}');
					}
					if (idVal.valid) {
						byId.set(idVal.string, {
							id: idVal.string,
							title: titleVal.valid ? titleVal.string : "",
							description: descVal.valid ? descVal.string : "",
							notes: notesVal.valid ? notesVal.string : "",
							design: designVal.valid ? designVal.string : "",
							acceptanceCriteria: accVal.valid ? accVal.string : ""
						});
					}
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return Failure('iterate preview issues: ${rowErr.text()}');
				if (closeErr != null)
					return Failure('close preview issues: ${closeErr.text()}');
				start = end;
			}
		}
		return Success(byId);
	}

	static function countAssociatedRowsInTx(tx:UnitOfWorkTx, allIds:Array<String>, regularIds:Array<String>,
			wispIds:Array<String>):StoreResult<{dependencies:Int, labels:Int, events:Int}> {
		final deletedSet = new Map<String, Bool>();
		for (id in allIds)
			deletedSet.set(id, true);

		var depsCount = switch countRowsForIdsInTx(tx, "dependencies", regularIds, false) {
			case Failure(m): return Failure('count dependencies: $m');
			case Success(n): n;
		};
		depsCount += switch countRowsForIdsInTx(tx, "wisp_dependencies", wispIds, true) {
			case Failure(m): return Failure('count wisp dependencies: $m');
			case Success(n): n;
		};

		var labelsCount = switch countRowsForIdsInTx(tx, "labels", regularIds, false) {
			case Failure(m): return Failure('count labels: $m');
			case Success(n): n;
		};
		labelsCount += switch countRowsForIdsInTx(tx, "wisp_labels", wispIds, true) {
			case Failure(m): return Failure('count wisp labels: $m');
			case Success(n): n;
		};

		var eventsCount = switch countRowsForIdsInTx(tx, "events", regularIds, false) {
			case Failure(m): return Failure('count events: $m');
			case Success(n): n;
		};
		eventsCount += switch countRowsForIdsInTx(tx, "wisp_events", wispIds, true) {
			case Failure(m): return Failure('count wisp events: $m');
			case Success(n): n;
		};

		// Add inbound dependencies from non-deleted sources across both dep tables.
		var start = 0;
		while (start < allIds.length) {
			final end = start + DELETE_BATCH_SIZE < allIds.length ? start + DELETE_BATCH_SIZE : allIds.length;
			final batch = allIds.slice(start, end);
			final ph = placeholders(batch.length);
			for (depTable in ["dependencies", "wisp_dependencies"]) {
				final q = tx.queryStrings('SELECT issue_id FROM $depTable WHERE $DEP_TARGET_EXPR IN ($ph)', batch);
				if (q.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
						continue;
					return Failure('count inbound dependencies from $depTable: ${q.error.text()}');
				}
				final rows = q.rows;
				while (rows.next()) {
					final issId = new NullString();
					final scanErr = rows.scanNative(issId);
					if (scanErr != null) {
						rows.closeNative();
						return Failure('scan inbound dependency: ${scanErr.text()}');
					}
					if (issId.valid && !deletedSet.exists(issId.string))
						depsCount++;
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return Failure('iterate inbound dependencies from $depTable: ${rowErr.text()}');
				if (closeErr != null)
					return Failure('close inbound dependencies from $depTable: ${closeErr.text()}');
			}
			start = end;
		}

		return Success({dependencies: depsCount, labels: labelsCount, events: eventsCount});
	}

	static function countRowsForIdsInTx(tx:UnitOfWorkTx, table:String, ids:Array<String>, optionalTable:Bool):StoreResult<Int> {
		if (ids.length == 0)
			return Success(0);
		var total = 0;
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final q = tx.queryStrings('SELECT COUNT(*) FROM $table WHERE issue_id IN ($ph)', batch);
			if (q.error != null) {
				if (optionalTable && isTableNotExist(q.error))
					return Success(0);
				return Failure(q.error.text());
			}
			final rows = q.rows;
			if (rows.next()) {
				final cnt = new NullInt64();
				final scanErr = rows.scanNative(cnt);
				final closeErr = rows.closeNative();
				if (scanErr != null)
					return Failure(scanErr.text());
				if (closeErr != null)
					return Failure(closeErr.text());
				if (cnt.valid) {
					final parsed = Std.parseInt(NativeIntegers.fromInt64(cnt.value).wireValue());
					if (parsed != null)
						total += parsed;
				}
			} else {
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return Failure(rowErr.text());
				if (closeErr != null)
					return Failure(closeErr.text());
			}
			start = end;
		}
		return Success(total);
	}

	/** Mirrors `issueops.AffectedByDeletionInTx` (`internal/storage/issueops/blocked_state.go:594-653`). */
	static function affectedByDeletionInTx(tx:UnitOfWorkTx, deletedIssues:Array<String>, deletedWisps:Array<String>):StoreResult<AffectedBlockedIds> {
		if (deletedIssues.length == 0 && deletedWisps.length == 0)
			return Success({issueIds: [], wispIds: []});

		final issueSeen = new Map<String, Bool>();
		final wispSeen = new Map<String, Bool>();
		for (id in deletedIssues)
			issueSeen.set(id, true);
		for (id in deletedWisps)
			wispSeen.set(id, true);
		final issueSeed = new Array<String>();
		final wispSeed = new Array<String>();

		for (spec in [
			{col: "depends_on_issue_id", ids: deletedIssues},
			{col: "depends_on_wisp_id", ids: deletedWisps}
		]) {
			final err1 = loadDependersForIdsInTx(tx, spec.col, spec.ids, true, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err1 != null)
				return Failure(err1);
			final err2 = loadWaitersOnSpawnerByColInTx(tx, spec.col, spec.ids, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err2 != null)
				return Failure(err2);
			final err3 = appendChildrenForParentsInTx(tx, "dependencies", spec.col, spec.ids, issueSeen, issueSeed);
			if (err3 != null)
				return Failure(err3);
			final err4 = appendChildrenForParentsInTx(tx, "wisp_dependencies", spec.col, spec.ids, wispSeen, wispSeed);
			if (err4 != null)
				return Failure(err4);
		}
		for (id in deletedIssues) {
			final err = loadWaitersOnParentOfInTx(tx, id, false, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err != null)
				return Failure(err);
		}
		for (id in deletedWisps) {
			final err = loadWaitersOnParentOfInTx(tx, id, true, issueSeed, issueSeen, wispSeed, wispSeen);
			if (err != null)
				return Failure(err);
		}

		// Expand parent-child descendants to fixpoint.
		var issueHead = 0;
		var wispHead = 0;
		while (issueHead < issueSeed.length || wispHead < wispSeed.length) {
			if (issueHead < issueSeed.length) {
				final batch = issueSeed.slice(issueHead, issueSeed.length);
				issueHead = issueSeed.length;
				final e1 = appendChildrenForParentsInTx(tx, "dependencies", "depends_on_issue_id", batch, issueSeen, issueSeed);
				if (e1 != null)
					return Failure(e1);
				final e2 = appendChildrenForParentsInTx(tx, "wisp_dependencies", "depends_on_issue_id", batch, wispSeen, wispSeed);
				if (e2 != null)
					return Failure(e2);
			}
			if (wispHead < wispSeed.length) {
				final batch = wispSeed.slice(wispHead, wispSeed.length);
				wispHead = wispSeed.length;
				final e3 = appendChildrenForParentsInTx(tx, "dependencies", "depends_on_wisp_id", batch, issueSeen, issueSeed);
				if (e3 != null)
					return Failure(e3);
				final e4 = appendChildrenForParentsInTx(tx, "wisp_dependencies", "depends_on_wisp_id", batch, wispSeen, wispSeed);
				if (e4 != null)
					return Failure(e4);
			}
		}
		return Success({issueIds: issueSeed, wispIds: wispSeed});
	}

	static function loadDependersForIdsInTx(tx:UnitOfWorkTx, targetCol:String, ids:Array<String>, blockingOnly:Bool, issueSeed:Array<String>,
			issueSeen:Map<String, Bool>, wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		if (ids.length == 0)
			return null;
		final typeClause = blockingOnly ? " AND (type = 'blocks' OR type = 'conditional-blocks')" : "";
		for (id in ids) {
			for (isWisp in [false, true]) {
				final depTable = isWisp ? "wisp_dependencies" : "dependencies";
				final q = tx.queryNative('SELECT issue_id FROM $depTable WHERE $targetCol = ?$typeClause', id);
				if (q.error != null) {
					if (isWisp && isTableNotExist(q.error))
						continue;
					return 'load dependers from $depTable: ${q.error.text()}';
				}
				final rows = q.rows;
				final seed = isWisp ? wispSeed : issueSeed;
				final seen = isWisp ? wispSeen : issueSeen;
				while (rows.next()) {
					final dep = new NullString();
					final scanErr = rows.scanNative(dep);
					if (scanErr != null) {
						rows.closeNative();
						return 'load dependers: scan: ${scanErr.text()}';
					}
					if (dep.valid && !seen.exists(dep.string)) {
						seen.set(dep.string, true);
						seed.push(dep.string);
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

	static function loadWaitersOnSpawnerByColInTx(tx:UnitOfWorkTx, targetCol:String, spawnerIds:Array<String>, issueSeed:Array<String>,
			issueSeen:Map<String, Bool>, wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		if (spawnerIds.length == 0)
			return null;
		for (spawnerId in spawnerIds) {
			for (isWisp in [false, true]) {
				final depTable = isWisp ? "wisp_dependencies" : "dependencies";
				final q = tx.queryNative('SELECT issue_id FROM $depTable WHERE type = \'waits-for\' AND $targetCol = ?', spawnerId);
				if (q.error != null) {
					if (isWisp && isTableNotExist(q.error))
						continue;
					return 'load waiters from $depTable: ${q.error.text()}';
				}
				final rows = q.rows;
				final seed = isWisp ? wispSeed : issueSeed;
				final seen = isWisp ? wispSeen : issueSeen;
				while (rows.next()) {
					final waiter = new NullString();
					final scanErr = rows.scanNative(waiter);
					if (scanErr != null) {
						rows.closeNative();
						return 'load waiters: scan: ${scanErr.text()}';
					}
					if (waiter.valid && !seen.exists(waiter.string)) {
						seen.set(waiter.string, true);
						seed.push(waiter.string);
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

	static function loadWaitersOnParentOfInTx(tx:UnitOfWorkTx, childId:String, childIsWisp:Bool, issueSeed:Array<String>, issueSeen:Map<String, Bool>,
			wispSeed:Array<String>, wispSeen:Map<String, Bool>):Null<String> {
		final depTable = childIsWisp ? "wisp_dependencies" : "dependencies";
		final q = tx.queryNative('SELECT depends_on_issue_id, depends_on_wisp_id FROM $depTable WHERE issue_id = ? AND type = \'parent-child\'', childId);
		if (q.error != null) {
			if (childIsWisp && isTableNotExist(q.error))
				return null;
			return 'waiters on parent of $childId: ${q.error.text()}';
		}
		final rows = q.rows;
		final issueParents = new Array<String>();
		final wispParents = new Array<String>();
		while (rows.next()) {
			final ip = new NullString();
			final wp = new NullString();
			final scanErr = rows.scanNative(ip, wp);
			if (scanErr != null) {
				rows.closeNative();
				return 'waiters on parent of $childId: scan: ${scanErr.text()}';
			}
			if (ip.valid)
				issueParents.push(ip.string);
			if (wp.valid)
				wispParents.push(wp.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'waiters on parent of $childId: rows: ${rowErr.text()}';
		if (closeErr != null)
			return 'waiters on parent of $childId: close: ${closeErr.text()}';

		final e1 = loadWaitersOnSpawnerByColInTx(tx, "depends_on_issue_id", issueParents, issueSeed, issueSeen, wispSeed, wispSeen);
		if (e1 != null)
			return e1;
		return loadWaitersOnSpawnerByColInTx(tx, "depends_on_wisp_id", wispParents, issueSeed, issueSeen, wispSeed, wispSeen);
	}

	static function appendChildrenForParentsInTx(tx:UnitOfWorkTx, depTable:String, parentCol:String, parentIds:Array<String>, seen:Map<String, Bool>,
			queue:Array<String>):Null<String> {
		if (parentIds.length == 0)
			return null;
		for (parentId in parentIds) {
			final q = tx.queryNative('SELECT issue_id FROM $depTable WHERE type = \'parent-child\' AND $parentCol = ?', parentId);
			if (q.error != null) {
				if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
					return null;
				return 'expand children from $depTable on $parentCol: ${q.error.text()}';
			}
			final rows = q.rows;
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

	static function rewriteDeletedReferencesInTx(tx:UnitOfWorkTx, deletedIds:Array<String>, neighbors:Array<NeighborRow>, actor:String,
			journalOn:Bool):StoreResult<Int> {
		if (neighbors.length == 0)
			return Success(0);
		final touched = new Map<String, Bool>();
		final effectiveActor = actor != "" ? actor : "system";
		for (delId in deletedIds) {
			for (neighbor in neighbors) {
				final descR = rewriteDeletedReference(neighbor.description, delId);
				final notesR = rewriteDeletedReference(neighbor.notes, delId);
				final designR = rewriteDeletedReference(neighbor.design, delId);
				final accR = rewriteDeletedReference(neighbor.acceptanceCriteria, delId);
				if (!descR.changed && !notesR.changed && !designR.changed && !accR.changed)
					continue;
				if (descR.changed)
					neighbor.description = descR.text;
				if (notesR.changed)
					neighbor.notes = notesR.text;
				if (designR.changed)
					neighbor.design = designR.text;
				if (accR.changed)
					neighbor.acceptanceCriteria = accR.text;

				final patch:UpdateIssuePatch = {
					title: FieldUnset,
					description: descR.changed ? FieldSet(descR.text) : FieldUnset,
					design: designR.changed ? FieldSet(designR.text) : FieldUnset,
					acceptanceCriteria: accR.changed ? FieldSet(accR.text) : FieldUnset,
					notes: notesR.changed ? FieldSet(notesR.text) : FieldUnset,
					appendNotes: FieldUnset,
					specId: FieldUnset,
					awaitId: FieldUnset,
					status: FieldUnset,
					priority: FieldUnset,
					issueType: FieldUnset,
					assignee: FieldUnset,
					owner: FieldUnset,
					closedBySession: FieldUnset,
					estimatedMinutes: FieldUnset,
					externalRef: NullableUnset,
					dueAt: NullableUnset,
					deferUntil: NullableUnset,
					labels: {
						add: [],
						remove: [],
						replace: FieldUnset
					},
					parentId: FieldUnset,
					metadata: {mergeJson: null, setEntries: [], unsetKeys: []},
					persistence: FieldUnset
				};
				final req:UpdateIssueRequest = {
					actor: effectiveActor,
					issueId: neighbor.id,
					nodeId: "",
					patch: patch,
					claim: false,
					forceAssigneeTransfer: false,
					forceClosePolicy: false,
					expectedAssigneeSet: false,
					expectedAssignee: "",
					expectedStatus: null,
					expectedVersion: null,
					provenance: "",
					yamlCustomStatuses: [],
					yamlCustomTypes: []
				};
				switch SqlUpdateWriter.updateIssueInTx(tx, req, false) {
					case TxCommit(_, _):
						touched.set(neighbor.id, true);
						if (journalOn) {
							final jErr = recordIssueEventJournalInTx(tx, "update", neighbor.id);
							if (jErr != null)
								return Failure('rewrite references in ${neighbor.id}: $jErr');
						}
					case TxAbort(_, message):
						return Failure('rewrite references in ${neighbor.id}: $message');
				}
			}
		}
		var count = 0;
		for (_ in touched.keys())
			count++;
		return Success(count);
	}

	static function recordDependencyRemovalsForIssuesInTx(tx:UnitOfWorkTx, ids:Array<String>):Null<String> {
		if (ids.length == 0)
			return null;
		final edgesByKey = new Map<String, {
			source:String,
			target:String,
			kind:String,
			metadata:String
		}>();
		for (depTable in ["dependencies", "wisp_dependencies"]) {
			var start = 0;
			while (start < ids.length) {
				final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
				final batch = ids.slice(start, end);
				final ph = placeholders(batch.length);
				final doubled = batch.concat(batch);
				final q = tx.queryStrings('SELECT issue_id, $DEP_TARGET_EXPR AS target, type, metadata FROM $depTable WHERE issue_id IN ($ph) OR $DEP_TARGET_EXPR IN ($ph)',
					doubled);
				if (q.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
						break;
					return 'journal: query dependency removals from $depTable: ${q.error.text()}';
				}
				final rows = q.rows;
				while (rows.next()) {
					final src = new NullString();
					final dst = new NullString();
					final typ = new NullString();
					final meta = new NullString();
					final scanErr = rows.scanNative(src, dst, typ, meta);
					if (scanErr != null) {
						rows.closeNative();
						return 'journal: scan dependency removal from $depTable: ${scanErr.text()}';
					}
					if (src.valid && dst.valid && typ.valid) {
						final m = meta.valid ? meta.string : "";
						final key = '${src.string}\x00${dst.string}\x00${typ.string}\x00$m';
						edgesByKey.set(key, {
							source: src.string,
							target: dst.string,
							kind: typ.string,
							metadata: m
						});
					}
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return 'journal: iterate dependency removals from $depTable: ${rowErr.text()}';
				if (closeErr != null)
					return 'journal: close dependency removals from $depTable: ${closeErr.text()}';
				start = end;
			}
		}
		final edges = [for (e in edgesByKey) e];
		edges.sort((a, b) -> {
			if (a.source != b.source)
				return a.source < b.source ? -1 : 1;
			if (a.target != b.target)
				return a.target < b.target ? -1 : 1;
			return a.kind < b.kind ? -1 : a.kind == b.kind ? 0 : 1;
		});
		for (edge in edges) {
			final issueJson:Null<String> = switch loadJournalIssueJsonInTx(tx, edge.source) {
				case Success(s): s;
				case Failure(_): null;
			};
			final metaVal = edge.metadata != "" ? edge.metadata : "{}";
			final depJson = ExportIssueLine.escapeHtml('{"kind":${Json.stringify(edge.kind)},"target":${Json.stringify(edge.target)},"metadata":${Json.stringify(metaVal)}}');
			final err = recordJournalRowInTx(tx, "dep_remove", edge.source, issueJson, depJson);
			if (err != null)
				return err;
		}
		return null;
	}

	/**
		Records a dependency journal row (`dep_add` or `dep_remove`) carrying the
		post-mutation issue snapshot and edge JSON (`issueops.RecordDepEventInTx`).
	**/
	public static function recordDepEventJournalInTx(tx:UnitOfWorkTx, op:String, sourceId:String, kind:String, targetId:String, metadata:String):Null<String> {
		final issueJson:Null<String> = switch loadJournalIssueJsonInTx(tx, sourceId) {
			case Success(s): s;
			case Failure(_): null;
		};
		final metaVal = metadata != "" ? metadata : "{}";
		final depJson = ExportIssueLine.escapeHtml('{"kind":${Json.stringify(kind)},"target":${Json.stringify(targetId)},"metadata":${Json.stringify(metaVal)}}');
		return recordJournalRowInTx(tx, op, sourceId, issueJson, depJson);
	}

	/**
		Records an engine-only `comment` journal row carrying the post-mutation
		issue snapshot and comment JSON (`issueops.RecordCommentEventInTx`).
	**/
	public static function recordCommentEventJournalInTx(tx:UnitOfWorkTx, issueId:String, commentId:String, author:String, text:String,
			createdAtRfc3339:String, source:String):Null<String> {
		final issueJson = switch loadJournalIssueJsonInTx(tx, issueId) {
			case Failure(message): return 'journal: snapshot comment for $issueId: $message';
			case Success(s): s;
		};
		final commentJson = ExportIssueLine.escapeHtml('{"id":${Json.stringify(commentId)},"author":${Json.stringify(author)},"text":${Json.stringify(text)},"created_at":${Json.stringify(createdAtRfc3339)},"source":${Json.stringify(source)}}');
		return recordJournalRowInTx(tx, "comment", issueId, issueJson, null, commentJson);
	}

	/** Captures pre-recompute `is_blocked` flags across affected durable and wisp rows (`captureBlockedJournalSnapshot`). */
	public static function captureBlockedSnapshotInTx(tx:UnitOfWorkTx, affected:AffectedBlockedIds):{issues:Map<String, Bool>, wisps:Map<String, Bool>} {
		return {
			issues: readBlockedMapInTx(tx, "issues", affected.issueIds),
			wisps: readBlockedMapInTx(tx, "wisps", affected.wispIds)
		};
	}

	/** Emits `update` journal rows for every affected bead whose `is_blocked` value flipped (`recordBlockedJournalChanges`). */
	public static function recordBlockedJournalChangesInTx(tx:UnitOfWorkTx, before:{issues:Map<String, Bool>, wisps:Map<String, Bool>},
			affected:AffectedBlockedIds):Null<String> {
		final after = captureBlockedSnapshotInTx(tx, affected);
		final issueChanged = diffBlockedMaps(before.issues, after.issues);
		for (changedId in issueChanged) {
			final err = recordIssueEventJournalInTx(tx, "update", changedId);
			if (err != null)
				return 'journal: record derived is_blocked update for $changedId: $err';
		}
		final wispChanged = diffBlockedMaps(before.wisps, after.wisps);
		for (changedId in wispChanged) {
			final err = recordIssueEventJournalInTx(tx, "update", changedId);
			if (err != null)
				return 'journal: record derived is_blocked update for $changedId: $err';
		}
		return null;
	}

	static function readBlockedMapInTx(tx:UnitOfWorkTx, table:String, ids:Array<String>):Map<String, Bool> {
		final out = new Map<String, Bool>();
		if (ids.length == 0)
			return out;
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final q = tx.queryStrings('SELECT id, is_blocked FROM $table WHERE id IN ($ph)', batch);
			if (q.error != null)
				return out;
			final rows = q.rows;
			while (rows.next()) {
				final idVal = new NullString();
				final blkVal = new NullInt64();
				if (rows.scanNative(idVal, blkVal) != null)
					break;
				if (idVal.valid)
					out.set(idVal.string, blkVal.valid && NativeIntegers.fromInt64(blkVal.value).wireValue() != "0");
			}
			rows.closeNative();
			start = end;
		}
		return out;
	}

	static function diffBlockedMaps(before:Map<String, Bool>, after:Map<String, Bool>):Array<String> {
		final changed = new Array<String>();
		for (id => afterVal in after) {
			if (before.exists(id) && before.get(id) != afterVal)
				changed.push(id);
		}
		changed.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		return changed;
	}

	static function recordJournalRowInTx(tx:UnitOfWorkTx, op:String, issueId:String, issueJson:Null<String>, depJson:Null<String>,
			?commentJson:Null<String>):Null<String> {
		final nowText = TimePkg.now().utc().format(AUX_TIME_LAYOUT);
		final seq = switch nextEventSeqInTx(tx) {
			case Failure(message): return message;
			case Success(v): v;
		};
		final ins = insertJournalRowWithSeqInTx(tx, seq, nowText, op, issueId, issueJson, depJson, commentJson);
		if (ins.error == null)
			return null;
		final errText = ins.error.text().toLowerCase();
		if (errText.indexOf("duplicate") < 0 && errText.indexOf("primary key") < 0)
			return 'journal: record $op for $issueId: ${ins.error.text()}';
		final healErr = healEventSeqCounterInTx(tx);
		if (healErr != null)
			return healErr;
		final retrySeq = switch nextEventSeqInTx(tx) {
			case Failure(message): return message;
			case Success(v): v;
		};
		final retryIns = insertJournalRowWithSeqInTx(tx, retrySeq, nowText, op, issueId, issueJson, depJson, commentJson);
		if (retryIns.error != null)
			return 'journal: record $op for $issueId: ${retryIns.error.text()}';
		return null;
	}

	static function insertJournalRowWithSeqInTx(tx:UnitOfWorkTx, seq:go.NativeInt64, nowText:String, op:String, issueId:String, issueJson:Null<String>,
			depJson:Null<String>, ?commentJson:Null<String>):beadshx.store.uow.SqlWriteBoundary.WriteExecResult {
		if (commentJson != null) {
			if (issueJson != null)
				return
					tx.execNative('INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, ?, ?, ?, NULL, ?)',
						seq, nowText,
					op, issueId, issueJson, commentJson);
			return
				tx.execNative('INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, ?, ?, NULL, NULL, ?)',
					seq, nowText,
				op, issueId, commentJson);
		}
		if (issueJson != null && depJson != null)
			return tx.execNative('INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, ?, ?, ?, ?, NULL)',
				seq, nowText, op, issueId, issueJson, depJson);
		if (issueJson != null)
			return
				tx.execNative('INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, ?, ?, ?, NULL, NULL)',
					seq, nowText,
				op, issueId, issueJson);
		if (depJson != null)
			return
				tx.execNative('INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, ?, ?, NULL, ?, NULL)',
					seq, nowText,
				op, issueId, depJson);
		return tx.execNative('INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, ?, ?, NULL, NULL, NULL)',
			seq, nowText,
			op, issueId);
	}

	static function nextEventSeqInTx(tx:UnitOfWorkTx):StoreResult<go.NativeInt64> {
		final upd = tx.execNative("UPDATE bd_events_seq SET next_seq = next_seq + 1 WHERE id = 0");
		if (upd.error != null)
			return Failure('journal: increment seq: ${upd.error.text()}');
		if (rowsAffectedInt(upd.result) == 0) {
			final healErr = healEventSeqCounterInTx(tx);
			if (healErr != null)
				return Failure(healErr);
			final upd2 = tx.execNative("UPDATE bd_events_seq SET next_seq = next_seq + 1 WHERE id = 0");
			if (upd2.error != null)
				return Failure('journal: increment seq after heal: ${upd2.error.text()}');
		}
		final q = tx.queryNative("SELECT next_seq FROM bd_events_seq WHERE id = 0");
		if (q.error != null)
			return Failure('journal: read seq: ${q.error.text()}');
		final rows = q.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.closeNative();
			return Failure('journal: read seq: ${rowErr != null ? rowErr.text() : "no row"}');
		}
		final val = new NullInt64();
		final scanErr = rows.scanNative(val);
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return Failure('journal: scan seq: ${scanErr.text()}');
		if (closeErr != null)
			return Failure('journal: close seq: ${closeErr.text()}');
		return Success(val.value);
	}

	static function healEventSeqCounterInTx(tx:UnitOfWorkTx):Null<String> {
		final seed = tx.execNative("INSERT IGNORE INTO bd_events_seq (id, next_seq) VALUES (0, 0)");
		if (seed.error != null)
			return 'journal: seed seq row: ${seed.error.text()}';
		final sync = tx.execNative("UPDATE bd_events_seq SET next_seq = GREATEST(next_seq, COALESCE((SELECT MAX(seq) FROM bd_events_journal), 0)) WHERE id = 0");
		if (sync.error != null)
			return 'journal: heal seq counter: ${sync.error.text()}';
		return null;
	}

	static function loadJournalIssueJsonInTx(tx:UnitOfWorkTx, issueId:String):StoreResult<String> {
		for (pair in [
			{table: "issues", labelTable: "labels"},
			{table: "wisps", labelTable: "wisp_labels"}
		]) {
			final q = tx.queryNative('SELECT $SQL_ISSUE_COLUMNS FROM ${pair.table} LEFT JOIN leases ON leases.issue_id = ${pair.table}.id WHERE ${pair.table}.id = ?',
				issueId);
			if (q.error != null) {
				if (pair.table == "wisps" && isTableNotExist(q.error))
					continue;
				return Failure(q.error.text());
			}
			final rows = q.rows;
			if (!rows.next()) {
				final rowErr = rows.errNative();
				rows.closeNative();
				if (rowErr != null)
					return Failure(rowErr.text());
				continue;
			}
			final fields:SqlIssueFields = switch scanSqlIssueFieldsNative(rows, issueId) {
				case SqlIssueScanned(f): f;
				case SqlIssueScanFailure(e):
					rows.closeNative();
					return Failure(e.text());
				case SqlIssueDecodeFailure(m):
					rows.closeNative();
					return Failure(m);
			};
			final closeErr = rows.closeNative();
			if (closeErr != null)
				return Failure(closeErr.text());

			final labels = new Array<String>();
			final lq = tx.queryNative('SELECT label FROM ${pair.labelTable} WHERE issue_id = ? ORDER BY label', issueId);
			if (lq.error == null) {
				final lrows = lq.rows;
				while (lrows.next()) {
					final lv = new NullString();
					if (lrows.scanNative(lv) == null && lv.valid)
						labels.push(lv.string);
				}
				lrows.closeNative();
			}

			var isBlocked = false;
			final bq = tx.queryNative('SELECT is_blocked FROM ${pair.table} WHERE id = ?', issueId);
			if (bq.error == null) {
				final brows = bq.rows;
				if (brows.next()) {
					final bv = new NullInt64();
					if (brows.scanNative(bv) == null && bv.valid)
						isBlocked = NativeIntegers.fromInt64(bv.value).wireValue() != "0";
				}
				brows.closeNative();
			}

			return SqlReclaimWriter.encodeJournalIssueJson(fields, labels, isBlocked);
		}
		return Failure('not found: issue $issueId');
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

	static function sortedKeys(set:Map<String, Bool>):Array<String> {
		final list = [for (k in set.keys()) k];
		list.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		return list;
	}

	static function placeholders(count:Int):String {
		return [for (_ in 0...count) "?"].join(",");
	}
}

private typedef NeighborRow = {
	final id:String;
	var description:String;
	var notes:String;
	var design:String;
	var acceptanceCriteria:String;
}
