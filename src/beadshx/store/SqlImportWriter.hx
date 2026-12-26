package beadshx.store;

import beadshx.domain.StorageClass;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.ImportRules.ImportDependency;
import beadshx.store.ImportRules.ImportIssue;
import beadshx.store.ImportRules.ImportMemory;
import beadshx.store.SqlBlockedState.DepTargetKind;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.Int64;
import haxe.Json;

/** Request payload for writing one bounded batch of imported issues inside a transaction. */
typedef ImportBatchTxRequest = {
	final issues:Array<ImportIssue>;
	final actor:String;
	final rejectStaleUpserts:Bool;
	final conflictSkip:Bool;
	final yamlCustomStatuses:Array<String>;
	final yamlCustomTypes:Array<String>;
}

/** Result of writing one batch of imported issues inside a unit-of-work transaction. */
typedef ImportBatchTxResult = {
	/** Assigned ID for each input issue (in input order, including generated IDs). */
	final assignedIds:Array<String>;

	/** Issue IDs rejected by the in-transaction `updated_at > incoming` stale guard. */
	final staleRejectedIds:Array<String>;

	/** Formatted skipped-dependency diagnostics (`"<src> -> <dst>: <reason>"`). */
	final skippedDependencies:Array<String>;

	/** Durable non-wisp tables modified during this transaction (for final Dolt staging). */
	final dirtyTables:Array<String>;
}

private typedef PersistedImportDep = {
	final source:String;
	final target:String;
	final depType:String;
	final sourceWisp:Bool;
}

/**
	Haxe-owned SQL implementation of `bd import` batch writes inside
	`UnitOfWorkTx` (`internal/storage/issueops/create.go`, `helpers.go`,
	`lease.go`, `config_metadata.go`).

	Why: runs purely over `UnitOfWorkTx` (no `cgo` build tag, zero new
	`EmbeddedWritePort` methods) and reuses `SqlCreateWriter`, `SqlUpdateWriter`,
	`SqlDependencyWriter`, `SqlCommentWriter`, and `SqlBlockedState` so `bdhx import`
	matches upstream upsert, in-tx stale guard, tie preservation, lease restore,
	label/comment/dependency persistence, child counter reconciliation, and
	`is_blocked` recomputation.
**/
@:goNative
final class SqlImportWriter {
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final ONE_SECOND_NANOS = 1000000000;
	static inline final MEMORY_CONFIG_PREFIX = "kv.memory.";

	/**
		Exact 20 upsert columns from `issueUpsertColumns` (`helpers.go:65-71`).
		`updated_at` MUST stay last because conditional `IF(VALUES(updated_at) > <table>.updated_at, ...)`
		assignments are evaluated sequentially.
	**/
	static final UPSERT_COLUMNS:Array<String> = [
		"content_hash",
		"title",
		"description",
		"design",
		"acceptance_criteria",
		"notes",
		"status",
		"priority",
		"issue_type",
		"assignee",
		"estimated_minutes",
		"started_at",
		"closed_at",
		"external_ref",
		"source_repo",
		"close_reason",
		"closed_by_session",
		"metadata",
		"row_lock",
		"updated_at"
	];

	/**
		Imports persistent memories into `config` (`kv.memory.<key>`) inside one
		SQL transaction (`REPLACE INTO config`), leaving Dolt commit to the caller.
	**/
	public static function writeMemoriesInTx(tx:UnitOfWorkTx, memories:Array<ImportMemory>):UnitOfWorkBodyOutcome<Int> {
		var count = 0;
		for (mem in memories) {
			final storageKey = MEMORY_CONFIG_PREFIX + mem.key;
			final res = tx.execNative("REPLACE INTO config (`key`, value) VALUES (?, ?)", storageKey, mem.value);
			if (res.error != null)
				return TxAbort(StorageError, 'failed to import memory "${mem.key}": set config $storageKey: ${res.error.text()}');
			count++;
		}
		return TxCommit(count, "");
	}

	/**
		Writes one `config` key-value entry inside `tx` (`issueops.SetConfigInTx`),
		stripping any trailing `-` when `key == "issue_prefix"`.
	**/
	public static function setConfigInTx(tx:UnitOfWorkTx, key:String, value:String):UnitOfWorkBodyOutcome<Bool> {
		final effectiveValue = (key == "issue_prefix" && StringTools.endsWith(value, "-")) ? value.substr(0, value.length - 1) : value;
		final res = tx.execNative("REPLACE INTO config (`key`, value) VALUES (?, ?)", key, effectiveValue);
		if (res.error != null)
			return TxAbort(StorageError, 'set config $key: ${res.error.text()}');
		return TxCommit(true, "");
	}

	/**
		Writes one batch of imported issues inside `tx` (`CreateIssuesInTxWithResult`):
		1. Loads prefix and custom status/type configuration.
		2. Filters cross-bucket regular <-> wisp dependencies leniently.
		3. For each issue: prepares timestamps/content hash, validates, assigns
		   missing ID, checks cross-table collision, runs conditional/plain 49-col
		   UPSERT (or `conflictSkip`), restores/reconciles durable lease, records
		   `created` event if new, persists labels and comments.
		4. Persists dependencies in two phases (`parent-child` first, then all
		   others) leniently, skipping missing targets, blocking-hierarchy conflicts,
		   and scheduling cycles into `skippedDependencies`.
		5. Reconciles hierarchical child counters (skipping missing parents).
		6. Recomputes `is_blocked` across accepted issues and affected dependers.
		Commits SQL with an empty Dolt commit message so the caller commits once
		after all chunks complete.
	**/
	public static function importBatchInTx(tx:UnitOfWorkTx, request:ImportBatchTxRequest, ?nowOverride:Time):UnitOfWorkBodyOutcome<ImportBatchTxResult> {
		if (request.issues.length == 0) {
			return TxCommit({
				assignedIds: [],
				staleRejectedIds: [],
				skippedDependencies: [],
				dirtyTables: []
			}, "");
		}

		final cfg = switch SqlCreateWriter.loadImportBatchConfigInTx(tx, request.yamlCustomStatuses, request.yamlCustomTypes) {
			case Success(loaded): loaded;
			case Failure(message): return TxAbort(ValidationFailed, message);
		};

		final mixedFiltered = ImportRules.filterMixedBucketDependencies(request.issues);
		final issues = mixedFiltered.issues;
		final skippedDependencies = new Array<String>();
		final skippedDepSet = new Map<String, Bool>();
		inline function recordSkippedDep(issueId:String, dependsOnId:String, reason:String):Void {
			final entry = '$issueId -> $dependsOnId: $reason';
			if (!skippedDepSet.exists(entry)) {
				skippedDepSet.set(entry, true);
				skippedDependencies.push(entry);
			}
		}
		for (msg in mixedFiltered.skipped) {
			if (!skippedDepSet.exists(msg)) {
				skippedDepSet.set(msg, true);
				skippedDependencies.push(msg);
			}
		}

		final dirtySet = new Map<String, Bool>();
		inline function markDirtyDurable(table:String):Void {
			if (table != "" && table != "wisps" && !StringTools.startsWith(table, "wisp_"))
				dirtySet.set(table, true);
		}

		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final nowSql = now.format(AUX_TIME_LAYOUT);
		final batchSeenIds = new Map<String, Bool>();
		for (issue in issues) {
			if (issue.id != "")
				batchSeenIds.set(issue.id, true);
		}

		final assignedIds = new Array<String>();
		final staleRejectedIds = new Array<String>();
		final accepted = new Array<{id:String, isWisp:Bool, issue:ImportIssue}>();

		for (issue in issues) {
			final createdSec = ImportRules.isZeroTimestamp(issue.createdAt) ? null : ImportRules.parseTimestampEpochSeconds(issue.createdAt);
			final updatedSec = ImportRules.isZeroTimestamp(issue.updatedAt) ? null : ImportRules.parseTimestampEpochSeconds(issue.updatedAt);
			final createdAtSql = createdSec != null ? ImportRules.formatEpochSecondsSqlUtc(createdSec) : nowSql;
			final updatedAtSql = updatedSec != null ? ImportRules.formatEpochSecondsSqlUtc(updatedSec) : nowSql;

			var closedAtSql:Null<String> = ImportRules.toSqlUtcDatetime(issue.closedAt);
			if (issue.status == "closed" && closedAtSql == null) {
				final baseCreated = createdSec != null ? createdSec : nowEpochSeconds(now);
				final baseUpdated = updatedSec != null ? updatedSec : nowEpochSeconds(now);
				final maxSec = Int64.compare(baseUpdated, baseCreated) > 0 ? baseUpdated : baseCreated;
				closedAtSql = ImportRules.formatEpochSecondsSqlUtc(Int64.add(maxSec, Int64.ofInt(1)));
			}

			final normalizedForValidation = withPreparedClosedAt(issue, closedAtSql);
			final validationErr = ImportRules.validateImportIssue(normalizedForValidation, cfg.customStatuses, cfg.customTypes);
			if (validationErr != null)
				return TxAbort(ValidationFailed, 'validation failed for issue ${issue.id}: $validationErr');

			final isWisp = ImportRules.isWisp(issue);
			final issueTable = isWisp ? "wisps" : "issues";
			final eventTable = isWisp ? "wisp_events" : "events";
			final labelTable = isWisp ? "wisp_labels" : "labels";
			final commentTable = isWisp ? "wisp_comments" : "comments";

			var issueId = issue.id;
			if (issueId == "") {
				if (request.conflictSkip)
					return TxAbort(ValidationFailed, "import conflictSkip requires a non-empty issue ID");
				final genPrefix = isWisp ? '${cfg.configPrefix}-wisp' : cfg.configPrefix;
				final createdTimeForHash = parseSqlUtcTime(createdAtSql, now);
				switch SqlCreateWriter.generateImportIssueIdInTx(tx, issueTable, genPrefix, issue.title, issue.description, request.actor, createdTimeForHash,
					batchSeenIds) {
					case Success(generated):
						issueId = generated.id;
						batchSeenIds.set(issueId, true);
						if (generated.counterUsed)
							markDirtyDurable("issue_counter");
					case Failure(message):
						return TxAbort(StorageError, 'failed to generate issue ID: $message');
				}
			}
			assignedIds.push(issueId);

			// Cross-table ID collision guard (`checkCrossTableIDCollision`, create.go:627-646).
			final siblingTable = isWisp ? "issues" : "wisps";
			switch checkCrossTableCollisionInTx(tx, issueId, siblingTable) {
				case CollisionError(message):
					return TxAbort(StorageError, message);
				case CollisionFound:
					if (request.conflictSkip)
						continue;
					return TxAbort(ValidationFailed,
						'cannot create "$issueId": ID already exists in the $siblingTable table (issues and wisps share one ID space)');
				case CollisionClear:
			}

			final existingCount = switch countByIdInTx(tx, issueTable, issueId) {
				case CountOk(n): n;
				case CountErr(message):
					return TxAbort(StorageError, 'failed to check issue existence for $issueId: $message');
			};

			var isNew = false;
			if (request.conflictSkip && existingCount > 0) {
				isNew = false;
			} else {
				if (request.rejectStaleUpserts && existingCount > 0) {
					switch countStoredNewerInTx(tx, issueTable, issueId, updatedAtSql) {
						case CountErr(message):
							return TxAbort(StorageError, 'failed to check issue staleness for $issueId: $message');
						case CountOk(newer) if (newer > 0):
							staleRejectedIds.push(issueId);
							continue;
						case CountOk(_):
					}
				}

				final contentHash = ImportRules.computeContentHash(normalizedForValidation);
				final upsertErr = upsertIssueRowInTx(tx, issueTable, issueId, normalizedForValidation, contentHash, createdAtSql, updatedAtSql, closedAtSql,
					request.rejectStaleUpserts);
				if (upsertErr != null)
					return TxAbort(StorageError, 'failed to insert issue $issueId: $upsertErr');
				isNew = existingCount == 0;
				markDirtyDurable(issueTable);
			}

			// Restore or reconcile durable lease row (`RestoreLeaseOnImportInTx`, lease.go:221-285).
			if (!isWisp) {
				final leaseErr = restoreLeaseOnImportInTx(tx, issueId, issue, isNew, nowSql);
				if (leaseErr != null)
					return TxAbort(StorageError, leaseErr);
			}

			if (isNew) {
				final evErr = SqlCreateWriter.recordImportCreatedEventInTx(tx, eventTable, isWisp, issueId, request.actor, nowSql);
				if (evErr != null)
					return TxAbort(StorageError, 'failed to record event for $issueId: $evErr');
				markDirtyDurable(eventTable);
			}

			if (issue.labels.length > 0) {
				switch SqlCreateWriter.persistImportLabelsInTx(tx, labelTable, eventTable, isWisp, issueId, issue.labels, request.actor, nowSql) {
					case Failure(message):
						return TxAbort(ValidationFailed, message);
					case Success(anyAdded):
						if (anyAdded) {
							markDirtyDurable(labelTable);
							markDirtyDurable(eventTable);
						}
				}
			}

			if (issue.comments.length > 0) {
				for (comment in issue.comments) {
					final commentCreatedSql = ImportRules.toSqlUtcDatetime(comment.createdAt);
					switch SqlCommentWriter.persistImportCommentInTx(tx, commentTable, issueId, comment.id, comment.author, comment.text, commentCreatedSql,
						now) {
						case Failure(message):
							return TxAbort(StorageError, message);
						case Success(inserted):
							if (inserted)
								markDirtyDurable(commentTable);
					}
				}
			}

			accepted.push({id: issueId, isWisp: isWisp, issue: issue});
		}

		// Persist dependencies leniently across accepted issues (`PersistDependenciesWithOptionsResult`).
		final persistedDeps = new Array<PersistedImportDep>();
		final pending = new Array<{
			dep:ImportDependency,
			issueId:String,
			depTable:String,
			sourceWisp:Bool
		}>();
		for (item in accepted) {
			for (dep in item.issue.dependencies) {
				final srcId = dep.issueId != "" ? dep.issueId : item.id;
				final srcWisp = isActiveWispInTx(tx, srcId);
				pending.push({
					dep: dep,
					issueId: srcId,
					depTable: srcWisp ? "wisp_dependencies" : "dependencies",
					sourceWisp: srcWisp
				});
			}
		}

		for (phase in 0...2) {
			final parentPhase = phase == 0;
			for (entry in pending) {
				final dep = entry.dep;
				if ((dep.depType == "parent-child") != parentPhase)
					continue;
				final srcId = entry.issueId;
				final dstId = dep.dependsOnId;
				final isCrossPrefix = SqlDependencyWriter.extractPrefix(srcId) != SqlDependencyWriter.extractPrefix(dstId);
				final isExternal = isCrossPrefix || SqlDependencyWriter.isExternalDepTarget(srcId, dstId);
				final targetKind:DepTargetKind = isExternal ? DepTargetExternal : (isActiveWispInTx(tx, dstId) ? DepTargetWisp : DepTargetIssue);
				final targetCol = switch targetKind {
					case DepTargetIssue: "depends_on_issue_id";
					case DepTargetWisp: "depends_on_wisp_id";
					case DepTargetExternal: "depends_on_external";
				};

				if (targetKind != DepTargetExternal) {
					final lookupTable = targetKind == DepTargetWisp ? "wisps" : "issues";
					switch rowExistsInTx(tx, lookupTable, dstId) {
						case RowCheckErr(message):
							return TxAbort(StorageError, 'failed to check dependency target $dstId for $srcId: $message');
						case RowCheckMissing:
							recordSkippedDep(srcId, dstId, "target not found");
							continue;
						case RowCheckFound:
					}
				}

				if (targetKind != DepTargetExternal && !isCrossPrefix) {
					final hierErr = SqlDependencyWriter.checkBlockingHierarchyForImportInTx(tx, srcId, dstId, dep.depType);
					if (hierErr != null) {
						recordSkippedDep(srcId, dstId, hierErr);
						continue;
					}
				}

				final cycleErr = SqlDependencyWriter.checkDependencyCycleForImportInTx(tx, srcId, dstId, dep.depType);
				if (cycleErr != null) {
					recordSkippedDep(srcId, dstId, cycleErr);
					continue;
				}

				final depCreatedSql = {
					final formatted = ImportRules.toSqlUtcDatetime(dep.createdAt);
					formatted != null ? formatted : nowSql;
				};
				final depCreatedBy = dep.createdBy != "" ? dep.createdBy : request.actor;
				final depMetadata = dep.metadata != "" ? dep.metadata : "{}";
				final depRowId = DerivedRowId.newDependencyId(srcId, dstId);

				final insertRes = tx.execNative('INSERT INTO ${entry.depTable} (id, issue_id, $targetCol, type, created_by, created_at, metadata, thread_id) '
					+ 'VALUES (?, ?, ?, ?, ?, ?, ?, ?) ON DUPLICATE KEY UPDATE type = type',
					depRowId, srcId, dstId, dep.depType, depCreatedBy, depCreatedSql, depMetadata, dep.threadId);
				if (insertRes.error != null)
					return TxAbort(StorageError, 'failed to insert dependency $srcId -> $dstId: ${insertRes.error.text()}');
				var affectedRows = 0;
				if (insertRes.result != null) {
					final aff = insertRes.result.rowsAffected();
					if (aff.error != null)
						return TxAbort(StorageError, 'failed to check dependency insert result for $srcId -> $dstId: ${aff.error.text()}');
					affectedRows = parseNativeInt64ToInt(aff.value);
				}
				if (affectedRows > 0) {
					markDirtyDurable(entry.depTable);
					persistedDeps.push({
						source: srcId,
						target: dstId,
						depType: dep.depType,
						sourceWisp: entry.sourceWisp
					});
					if (dep.depType == "parent-child") {
						final coordErr = SqlDependencyWriter.touchCoordinationInTx(tx, dstId, entry.depTable);
						if (coordErr != null)
							return TxAbort(StorageError, coordErr);
					}
				}
			}
		}

		// Reconcile hierarchical child counters (skipping missing parents).
		final counterCandidates = [for (item in accepted) {id: item.id, isWisp: item.isWisp}];
		switch SqlCreateWriter.reconcileImportChildCountersInTx(tx, counterCandidates) {
			case Failure(message):
				return TxAbort(StorageError, message);
			case Success(changedDurable):
				if (changedDurable)
					markDirtyDurable("child_counters");
		}

		// Recompute is_blocked across accepted issues and all rows affected by persisted deps.
		final recomputeIssueSeen = new Map<String, Bool>();
		final recomputeWispSeen = new Map<String, Bool>();
		final recomputeIssueIds = new Array<String>();
		final recomputeWispIds = new Array<String>();
		inline function addRecompute(id:String, wisp:Bool):Void {
			if (id == "")
				return;
			if (wisp) {
				if (!recomputeWispSeen.exists(id)) {
					recomputeWispSeen.set(id, true);
					recomputeWispIds.push(id);
				}
			} else if (!recomputeIssueSeen.exists(id)) {
				recomputeIssueSeen.set(id, true);
				recomputeIssueIds.push(id);
			}
		}
		for (item in accepted)
			addRecompute(item.id, item.isWisp);
		for (dep in persistedDeps) {
			switch SqlBlockedState.affectedByDepChangeInTx(tx, dep.source, dep.sourceWisp, dep.target, dep.depType) {
				case AffectedError(message):
					return TxAbort(StorageError, 'affected by created dependency ${dep.source} -> ${dep.target}: $message');
				case AffectedFound(affected):
					for (id in affected.issueIds)
						addRecompute(id, false);
					for (id in affected.wispIds)
						addRecompute(id, true);
			}
		}
		switch SqlBlockedState.recomputeIsBlockedInTx(tx, {issueIds: recomputeIssueIds, wispIds: recomputeWispIds}) {
			case BlockedUpdateError(message):
				return TxAbort(StorageError, 'recompute is_blocked for import batch: $message');
			case BlockedUpdated(issuesChanged):
				if (issuesChanged)
					markDirtyDurable("issues");
		}

		final dirtyTables = [for (table in dirtySet.keys()) table];
		dirtyTables.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);

		return TxCommit({
			assignedIds: assignedIds,
			staleRejectedIds: staleRejectedIds,
			skippedDependencies: skippedDependencies,
			dirtyTables: dirtyTables
		}, "");
	}

	/** Builds the 20-column `ON DUPLICATE KEY UPDATE` clause with `updated_at` last. */
	static function upsertAssignmentsSql(table:String, rejectStaleUpdate:Bool):String {
		final parts = new Array<String>();
		for (col in UPSERT_COLUMNS) {
			if (rejectStaleUpdate)
				parts.push('$col = IF(VALUES(updated_at) > $table.updated_at, VALUES($col), $table.$col)');
			else
				parts.push('$col = VALUES($col)');
		}
		return parts.join(", ");
	}

	static function upsertIssueRowInTx(tx:UnitOfWorkTx, table:String, issueId:String, issue:ImportIssue, contentHash:String, createdAtSql:String,
			updatedAtSql:String, closedAtSql:Null<String>, rejectStaleUpdate:Bool):Null<String> {
		final assigneeParam:Null<String> = issue.assignee != "" ? issue.assignee : null;
		final estimatedParam:Null<Int> = switch issue.estimatedMinutes {
			case IntAbsent: null;
			case IntPresent(v): v;
		};
		final startedAtSql = ImportRules.toSqlUtcDatetime(issue.startedAt);
		final compactedAtSql = ImportRules.toSqlUtcDatetime(issue.compactedAt);
		final originalSizeParam:Null<Int> = issue.originalSize != 0 ? issue.originalSize : null;
		final timeoutParam = StrconvPkg.parseInt(Int64.toStr(issue.timeoutNanos), 10, 64).value1;
		final waitersParam = issue.waiters.length == 0 ? "" : Json.stringify(issue.waiters);
		final dueAtSql = ImportRules.toSqlUtcDatetime(issue.dueAt);
		final deferUntilSql = ImportRules.toSqlUtcDatetime(issue.deferUntil);
		final metadataParam = issue.metadata != "" ? issue.metadata : "{}";
		final rowLock = SqlUpdateWriter.freshRowLock();
		final normalizedStorageClass = StorageClass.ofStored(issue.storageClass).normalize().toString();
		final storageClassParam:Null<String> = normalizedStorageClass != "" ? normalizedStorageClass : null;

		final sql = 'INSERT INTO $table ('
			+ 'id, content_hash, title, description, design, acceptance_criteria, notes, '
			+ 'status, priority, issue_type, assignee, estimated_minutes, '
			+ 'created_at, created_by, owner, updated_at, started_at, closed_at, external_ref, spec_id, '
			+ 'compaction_level, compacted_at, compacted_at_commit, original_size, '
			+ 'sender, ephemeral, no_history, wisp_type, pinned, is_template, '
			+ 'mol_type, work_type, source_system, source_repo, close_reason, closed_by_session, '
			+ 'event_kind, actor, target, payload, '
			+ 'await_type, await_id, timeout_ns, waiters, '
			+ 'due_at, defer_until, metadata, '
			+ 'row_lock, storage_class'
			+ ') VALUES ('
			+ '?, ?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, '
			+ '?, ?, ?, ?, '
			+ '?, ?, ?, '
			+ '?, ?'
			+ ') ON DUPLICATE KEY UPDATE '
			+ upsertAssignmentsSql(table, rejectStaleUpdate);

		final res = tx.execNative(sql, issueId, contentHash, issue.title, issue.description, issue.design, issue.acceptanceCriteria, issue.notes,
			issue.status, issue.priority, issue.issueType, assigneeParam, estimatedParam, createdAtSql, issue.createdBy, issue.owner, updatedAtSql,
			startedAtSql, closedAtSql, issue.externalRef, issue.specId, issue.compactionLevel, compactedAtSql, issue.compactedAtCommit, originalSizeParam,
			issue.sender, issue.ephemeral ? 1 : 0, issue.noHistory ? 1 : 0, issue.wispType, issue.pinned ? 1 : 0, issue.isTemplate ? 1 : 0, issue.molType,
			issue.workType, issue.sourceSystem, issue.sourceRepo, issue.closeReason, issue.closedBySession, issue.eventKind, issue.actor, issue.target,
			issue.payload, issue.awaitType, issue.awaitId, timeoutParam, waitersParam, dueAtSql, deferUntilSql, metadataParam, rowLock, storageClassParam);

		if (res.error != null)
			return 'insert issue into $table: ${res.error.text()}';
		return null;
	}

	/**
		Reconciles the ephemeral `leases` row for durable `issues` after upsert
		(`RestoreLeaseOnImportInTx`, `internal/storage/issueops/lease.go:221-285`).
		Never clobbers an unexpired local lease; drops orphaned leases when an
		existing issue is no longer a live `in_progress` claim by its holder.
	**/
	static function restoreLeaseOnImportInTx(tx:UnitOfWorkTx, issueId:String, issue:ImportIssue, isNew:Bool, nowSql:String):Null<String> {
		final leaseExpiresSql = ImportRules.toSqlUtcDatetime(issue.leaseExpiresAt);
		if (leaseExpiresSql != null) {
			final queried = tx.queryNative("SELECT status, COALESCE(assignee, '') FROM issues WHERE id = ?", issueId);
			if (queried.error != null)
				return 'read stored row for lease restore of $issueId: ${queried.error.text()}';
			final rows = queried.rows;
			var status = "";
			var assignee = "";
			if (rows.next()) {
				final stCell = new NullString();
				final asCell = new NullString();
				final scanErr = rows.scanNative(stCell, asCell);
				if (scanErr != null) {
					rows.closeNative();
					return 'read stored row for lease restore of $issueId: ${scanErr.text()}';
				}
				if (stCell.valid)
					status = stCell.string;
				if (asCell.valid)
					assignee = asCell.string;
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return 'read stored row for lease restore of $issueId: ${rowErr.text()}';
			if (closeErr != null)
				return 'read stored row for lease restore of $issueId: ${closeErr.text()}';

			if (status == "in_progress" && assignee != "") {
				final heartbeatSql = ImportRules.toSqlUtcDatetime(issue.heartbeatAt);
				final grantedAt = heartbeatSql != null ? heartbeatSql : nowSql;
				final heartbeatAt = heartbeatSql != null ? heartbeatSql : nowSql;
				final res = tx.execNative('INSERT INTO leases (issue_id, holder, granted_at, lease_expires_at, heartbeat_at, granted_node) '
					+ 'VALUES (?, ?, ?, ?, ?, ?) '
					+ 'ON DUPLICATE KEY UPDATE '
					+ 'holder = IF(leases.lease_expires_at >= ?, leases.holder, VALUES(holder)), '
					+ 'granted_at = IF(leases.lease_expires_at >= ?, leases.granted_at, VALUES(granted_at)), '
					+ 'heartbeat_at = IF(leases.lease_expires_at >= ?, leases.heartbeat_at, VALUES(heartbeat_at)), '
					+ 'granted_node = IF(leases.lease_expires_at >= ?, leases.granted_node, VALUES(granted_node)), '
					+ 'lease_expires_at = IF(leases.lease_expires_at >= ?, leases.lease_expires_at, VALUES(lease_expires_at))',
					issueId, assignee, grantedAt, leaseExpiresSql, heartbeatAt, issue.leaseGrantedNode, nowSql, nowSql, nowSql, nowSql, nowSql);
				if (res.error != null && !isTableNotExist(res.error))
					return 'restore lease for $issueId: ${res.error.text()}';
			}
		}

		if (!isNew) {
			final delRes = tx.execNative('DELETE FROM leases WHERE issue_id = ? '
				+ 'AND NOT EXISTS ('
				+ 'SELECT 1 FROM issues i WHERE i.id = ? AND i.status = \'in_progress\' AND i.assignee = leases.holder'
				+ ')',
				issueId, issueId);
			if (delRes.error != null && !isTableNotExist(delRes.error))
				return 'reconcile lease for $issueId: ${delRes.error.text()}';
		}
		return null;
	}

	static function checkCrossTableCollisionInTx(tx:UnitOfWorkTx, id:String, siblingTable:String):CollisionCheck {
		if (id == "")
			return CollisionClear;
		final queried = tx.queryNative('SELECT COUNT(*) FROM $siblingTable WHERE id = ?', id);
		if (queried.error != null) {
			if (siblingTable == "wisps" && isTableNotExist(queried.error))
				return CollisionClear;
			return CollisionError('failed to check cross-table ID collision for $id: ${queried.error.text()}');
		}
		final rows = queried.rows;
		var count = 0;
		if (rows.next()) {
			final cell = new NullInt64();
			final scanErr = rows.scanNative(cell);
			if (scanErr != null) {
				rows.closeNative();
				return CollisionError('failed to check cross-table ID collision for $id: ${scanErr.text()}');
			}
			if (cell.valid)
				count = parseNativeInt64ToInt(cell.value);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return CollisionError('failed to check cross-table ID collision for $id: ${rowErr.text()}');
		if (closeErr != null)
			return CollisionError('failed to check cross-table ID collision for $id: ${closeErr.text()}');
		return count > 0 ? CollisionFound : CollisionClear;
	}

	static function countByIdInTx(tx:UnitOfWorkTx, table:String, id:String):IntCountCheck {
		final queried = tx.queryNative('SELECT COUNT(*) FROM $table WHERE id = ?', id);
		if (queried.error != null)
			return CountErr(queried.error.text());
		return scanCountRows(queried.rows);
	}

	static function countStoredNewerInTx(tx:UnitOfWorkTx, table:String, id:String, incomingUpdatedAtSql:String):IntCountCheck {
		final queried = tx.queryNative('SELECT COUNT(*) FROM $table WHERE id = ? AND updated_at > ?', id, incomingUpdatedAtSql);
		if (queried.error != null)
			return CountErr(queried.error.text());
		return scanCountRows(queried.rows);
	}

	static function scanCountRows(rows:beadshx.nativeextern.database.sql.Rows):IntCountCheck {
		var count = 0;
		if (rows.next()) {
			final cell = new NullInt64();
			final scanErr = rows.scanNative(cell);
			if (scanErr != null) {
				rows.closeNative();
				return CountErr(scanErr.text());
			}
			if (cell.valid)
				count = parseNativeInt64ToInt(cell.value);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return CountErr(rowErr.text());
		if (closeErr != null)
			return CountErr(closeErr.text());
		return CountOk(count);
	}

	static function rowExistsInTx(tx:UnitOfWorkTx, table:String, id:String):RowCheck {
		final queried = tx.queryNative('SELECT 1 FROM $table WHERE id = ?', id);
		if (queried.error != null) {
			if (table == "wisps" && isTableNotExist(queried.error))
				return RowCheckMissing;
			return RowCheckErr(queried.error.text());
		}
		final rows = queried.rows;
		final found = rows.next();
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return RowCheckErr(rowErr.text());
		if (closeErr != null)
			return RowCheckErr(closeErr.text());
		return found ? RowCheckFound : RowCheckMissing;
	}

	static function isActiveWispInTx(tx:UnitOfWorkTx, id:String):Bool {
		final queried = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", id);
		if (queried.error != null)
			return false;
		final rows = queried.rows;
		final exists = rows.next();
		rows.closeNative();
		return exists;
	}

	static function parseSqlUtcTime(sqlUtc:String, fallback:Time):Time {
		final parsed = TimePkg.parse(AUX_TIME_LAYOUT, sqlUtc);
		return parsed.value2 == null ? parsed.value1.utc() : fallback;
	}

	static function nowEpochSeconds(now:Time):Int64 {
		return Int64.parseString(NativeIntegers.fromInt64(now.unix()).wireValue());
	}

	static function parseNativeInt64ToInt(value:go.NativeInt64):Int {
		final parsed = Std.parseInt(NativeIntegers.fromInt64(value).wireValue());
		return parsed != null ? parsed : 0;
	}

	static function withPreparedClosedAt(issue:ImportIssue, closedAtSql:Null<String>):ImportIssue {
		if (closedAtSql == null || issue.closedAt != null)
			return issue;
		return {
			id: issue.id,
			title: issue.title,
			description: issue.description,
			design: issue.design,
			acceptanceCriteria: issue.acceptanceCriteria,
			notes: issue.notes,
			specId: issue.specId,
			status: issue.status,
			priority: issue.priority,
			issueType: issue.issueType,
			assignee: issue.assignee,
			owner: issue.owner,
			estimatedMinutes: issue.estimatedMinutes,
			createdAt: issue.createdAt,
			createdBy: issue.createdBy,
			updatedAt: issue.updatedAt,
			startedAt: issue.startedAt,
			closedAt: closedAtSql,
			closeReason: issue.closeReason,
			closedBySession: issue.closedBySession,
			leaseExpiresAt: issue.leaseExpiresAt,
			heartbeatAt: issue.heartbeatAt,
			leaseGrantedNode: issue.leaseGrantedNode,
			dueAt: issue.dueAt,
			deferUntil: issue.deferUntil,
			externalRef: issue.externalRef,
			sourceSystem: issue.sourceSystem,
			sourceRepo: issue.sourceRepo,
			metadata: issue.metadata,
			compactionLevel: issue.compactionLevel,
			compactedAt: issue.compactedAt,
			compactedAtCommit: issue.compactedAtCommit,
			originalSize: issue.originalSize,
			labels: issue.labels,
			dependencies: issue.dependencies,
			comments: issue.comments,
			sender: issue.sender,
			ephemeral: issue.ephemeral,
			noHistory: issue.noHistory,
			wispType: issue.wispType,
			storageClass: issue.storageClass,
			pinned: issue.pinned,
			isTemplate: issue.isTemplate,
			bondedFrom: issue.bondedFrom,
			awaitType: issue.awaitType,
			awaitId: issue.awaitId,
			timeoutNanos: issue.timeoutNanos,
			waiters: issue.waiters,
			molType: issue.molType,
			workType: issue.workType,
			eventKind: issue.eventKind,
			actor: issue.actor,
			target: issue.target,
			payload: issue.payload,
			wispPlaneOverride: issue.wispPlaneOverride
		};
	}
}

private enum CollisionCheck {
	CollisionClear;
	CollisionFound;
	CollisionError(message:String);
}

private enum IntCountCheck {
	CountOk(count:Int);
	CountErr(message:String);
}

private enum RowCheck {
	RowCheckFound;
	RowCheckMissing;
	RowCheckErr(message:String);
}
