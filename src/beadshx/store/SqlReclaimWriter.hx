package beadshx.store;

import beadshx.config.LayeredConfig.goQuote;
import beadshx.nativeextern.bytes.Buffer;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.encoding.json.JsonPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.errors.Errors.ErrorMatch;
import beadshx.nativeextern.mysql.MySqlError;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.ReclaimRules.ReclaimFilter;
import beadshx.store.ReclaimRules.ReclaimedLease;
import beadshx.store.SqlIssueRow.SQL_READ_ISSUE;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.SqlIssueRow.scanSqlIssueFieldsNative;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import haxe.Json;

/** Input parameters for one transactional `bd reclaim` sweep. */
typedef ReclaimRequest = {
	/** Canonical non-negative Go duration string (e.g., `"10m0s"`, `"0s"`). */
	final olderThanCanonical:String;

	final filter:ReclaimFilter;
	final actor:String;
	final localNode:String;
	final journalEnabled:Bool;
}

/** Result of one atomic `SqlReclaimWriter.reclaimExpiredLeasesInTx` sweep. */
typedef ReclaimTxResult = {
	final reclaimed:Array<ReclaimedLease>;
	final warnings:Array<String>;
}

/**
	Haxe-owned SQL implementation of `bd reclaim` (`issueops.ReclaimExpiredLeasesInTx`,
	`internal/storage/issueops/lease.go:490-611`, `beadshx-m10-01`).

	Why: reverts durable `in_progress` issues whose ephemeral `leases` row expired
	strictly before `now - olderThan` back to `open` (`assignee = NULL`,
	`started_at = NULL`, fresh `row_lock`), records derived-ID `lease_reclaimed`
	audit events in `events`, emits `bd_events_journal` `update` entries when
	journaling is enabled, enforces the opt-in granting-replica guard, and runs
	purely over `UnitOfWorkTx` (reusing `SqlWriteBoundary` without touching
	`EmbeddedWritePort`).
**/
@:goNative
final class SqlReclaimWriter {
	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final CUTOFF_TIME_LAYOUT = "2006-01-02 15:04:05.999999";
	static inline final GO_ZERO_TIME = "0001-01-01T00:00:00Z";
	static inline final EVENT_LEASE_RECLAIMED = "lease_reclaimed";

	/** Generates a non-zero CSPRNG `int64` for `row_lock` (`issueops.freshRowLock`). */
	public static function freshRowLock():go.NativeInt64 {
		final hex = StringTools.replace(UuidPkg.newString(), "-", "").substr(0, 15);
		final parsed = StrconvPkg.parseInt(hex, 16, 64);
		if (parsed.value2 == null && parsed.value1 != StrconvPkg.parseInt("0", 10, 64).value1)
			return parsed.value1;
		return StrconvPkg.parseInt("1", 10, 64).value1;
	}

	/**
		Reverts stale-lease durable issues atomically inside `tx`
		(`issueops.ReclaimExpiredLeasesInTx`).
	**/
	public static function reclaimExpiredLeasesInTx(tx:UnitOfWorkTx, request:ReclaimRequest, commitNow:Bool, ?nowOverride:Time,
			?rowLockOverride:String):UnitOfWorkBodyOutcome<ReclaimTxResult> {
		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final negated = TimePkg.parseDuration("-" + request.olderThanCanonical);
		if (negated.value2 != null)
			return TxAbort(ValidationFailed, 'invalid --older-than duration: ${negated.value2.toString()}');

		final cutoff = now.add(negated.value1).utc();
		final cutoffSql = cutoff.format(CUTOFF_TIME_LAYOUT);
		final nowSql = now.format(AUX_TIME_LAYOUT);

		final scope = ReclaimRules.buildReclaimScopeSql(request.filter, "i");
		final replica = ReclaimRules.buildReplicaSql(request.filter, request.localNode);

		// 1. Snapshot stale durable candidates matching cutoff, replica guard, and scope.
		final scanSql = "SELECT l.issue_id, COALESCE(i.assignee, ''), COALESCE(l.granted_node, '') FROM leases l "
			+ "JOIN issues i ON i.id = l.issue_id "
			+ "WHERE i.status = 'in_progress' AND l.lease_expires_at < ?"
			+ replica.sql
			+ scope.sql;
		final scanArgs:Array<Dynamic> = [cutoffSql];
		for (arg in replica.args)
			scanArgs.push(arg);
		for (arg in scope.args)
			scanArgs.push(arg);

		final queried = tx.queryNative(scanSql, ...scanArgs);
		if (queried.error != null)
			return TxAbort(StorageError, 'scan for stale leases: ${queried.error.text()}');

		final stale = new Array<{id:String, previousOwner:String, grantedNode:String}>();
		final rows = queried.rows;
		while (rows.next()) {
			final issueId = new NullString();
			final owner = new NullString();
			final grantedNode = new NullString();
			final scanErr = rows.scanNative(issueId, owner, grantedNode);
			if (scanErr != null) {
				rows.closeNative();
				return TxAbort(StorageError, 'scan stale lease row: ${scanErr.text()}');
			}
			stale.push({
				id: issueId.valid ? issueId.string : "",
				previousOwner: owner.valid ? owner.string : "",
				grantedNode: grantedNode.valid ? grantedNode.string : ""
			});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return TxAbort(StorageError, 'iterate stale leases: ${rowErr.text()}');
		if (closeErr != null)
			return TxAbort(StorageError, 'close stale lease rows: ${closeErr.text()}');

		// 2. Best-effort audit of stale leases skipped by the granting-replica guard.
		final warnings = new Array<String>();
		if (replica.sql != "") {
			collectForeignSkipWarnings(tx, cutoffSql, request.localNode, scope, warnings);
		}

		if (stale.length == 0)
			return TxCommit({reclaimed: [], warnings: warnings}, "");

		// 3. Re-check expiry + replica per candidate, revert issue row, record audit + journal.
		final reclaimed = new Array<ReclaimedLease>();
		final zeroInt64 = parseInt64OrZero("0");

		for (candidate in stale) {
			final delArgs:Array<Dynamic> = [candidate.id, cutoffSql];
			for (arg in replica.args)
				delArgs.push(arg);
			final delRes = tx.execNative("DELETE FROM leases WHERE issue_id = ? AND lease_expires_at < ?" + replica.sql, ...delArgs);
			if (delRes.error != null)
				return TxAbort(StorageError, 'reclaim ${candidate.id}: ${delRes.error.text()}');
			final delAffected = delRes.result.rowsAffected();
			if (delAffected.error != null)
				return TxAbort(StorageError, 'reclaim ${candidate.id} rows affected: ${delAffected.error.text()}');
			if (delAffected.value == zeroInt64)
				continue; // rescued by concurrent heartbeat

			final nextLock = resolveRowLock(rowLockOverride);
			final updRes = tx.execNative("UPDATE issues SET status = 'open', assignee = NULL, started_at = NULL, updated_at = ?, row_lock = ? WHERE id = ? AND status = 'in_progress'",
				nowSql, nextLock, candidate.id);
			if (updRes.error != null)
				return TxAbort(StorageError, 'reclaim ${candidate.id}: ${updRes.error.text()}');
			final updAffected = updRes.result.rowsAffected();
			if (updAffected.error != null)
				return TxAbort(StorageError, 'reclaim ${candidate.id} rows affected: ${updAffected.error.text()}');
			if (updAffected.value == zeroInt64)
				continue; // no longer in_progress

			final eventErr = insertFullDerivedEvent(tx, candidate.id, EVENT_LEASE_RECLAIMED, request.actor, candidate.previousOwner, "", nowSql);
			if (eventErr != null)
				return TxAbort(StorageError, 'record reclaim event for ${candidate.id}: ${eventErr}');

			if (request.journalEnabled) {
				final journalErr = recordJournalUpdateInTx(tx, candidate.id, nowSql);
				if (journalErr != null)
					return TxAbort(StorageError, journalErr);
			}

			if (request.filter.anyReplica
				&& request.localNode != ""
				&& candidate.grantedNode != ""
				&& candidate.grantedNode != request.localNode) {
				warnings.push(ReclaimRules.formatForeignOverrideWarning(candidate.id, candidate.previousOwner, candidate.grantedNode, request.localNode,
					goQuote));
			}

			reclaimed.push({id: candidate.id, previousOwner: candidate.previousOwner});
			tx.markDirty("issues");
			tx.markDirty("events");
		}

		final ids = [for (r in reclaimed) r.id];
		final commitMessage = (commitNow && tx.hasVersionedDirtyTables()) ? formatAutoCommitMessage("reclaim", request.actor, ids) : "";
		return TxCommit({reclaimed: reclaimed, warnings: warnings}, commitMessage);
	}

	/**
		Best-effort port of `reportForeignSkips` (`internal/storage/issueops/lease.go:388-411`):
		queries stale leases declined by the granting-replica guard and appends
		operator warnings without aborting the sweep on read error.
	**/
	static function collectForeignSkipWarnings(tx:UnitOfWorkTx, cutoffSql:String, localNode:String, scope:ReclaimRules.ReclaimSqlFragment,
			warnings:Array<String>):Void {
		final sql = "SELECT l.issue_id, COALESCE(l.granted_node, ''), COALESCE(i.assignee, '') FROM leases l "
			+ "JOIN issues i ON i.id = l.issue_id "
			+ "WHERE i.status = 'in_progress' AND l.lease_expires_at < ? AND COALESCE(l.granted_node, '') NOT IN ('', ?)"
			+ scope.sql;
		final args:Array<Dynamic> = [cutoffSql, localNode];
		for (arg in scope.args)
			args.push(arg);

		final queried = tx.queryNative(sql, ...args);
		if (queried.error != null)
			return;
		final rows = queried.rows;
		while (rows.next()) {
			final id = new NullString();
			final grantedNode = new NullString();
			final holder = new NullString();
			if (rows.scanNative(id, grantedNode, holder) != null) {
				rows.closeNative();
				return;
			}
			warnings.push(ReclaimRules.formatForeignSkipWarning(id.valid ? id.string : "", holder.valid ? holder.string : "",
				grantedNode.valid ? grantedNode.string : "", localNode, goQuote));
		}
		rows.closeNative();
	}

	/** Mirrors upstream `RecordFullEventInTable(..., "events", ..., EventLeaseReclaimed, ...)`. */
	static function insertFullDerivedEvent(tx:UnitOfWorkTx, issueId:String, eventType:String, actor:String, oldValue:String, newValue:String,
			createdAt:String):Null<String> {
		final digest = DerivedRowId.digest([issueId, eventType, actor, oldValue, newValue, null, createdAt]);
		final queried = tx.queryNative("SELECT id FROM events WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value = ? AND new_value = ? AND comment IS NULL AND created_at = ?",
			issueId, eventType, actor, oldValue, newValue, createdAt);
		if (queried.error != null)
			return 'scan same-content events in events: ${queried.error.text()}';
		final rows = queried.rows;
		final taken = new Map<String, Bool>();
		while (rows.next()) {
			final scanned = new NullString();
			final scanErr = rows.scanNative(scanned);
			if (scanErr != null) {
				rows.closeNative();
				return 'scan same-content events in events: ${scanErr.text()}';
			}
			if (scanned.valid)
				taken.set(scanned.string, true);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'scan same-content events in events: ${rowErr.text()}';
		if (closeErr != null)
			return 'scan same-content events in events: ${closeErr.text()}';

		final id = DerivedRowId.firstFree("events", digest, taken);
		final inserted = tx.execNative("INSERT INTO events (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, NULL, ?)",
			id, issueId,
			eventType, actor, oldValue, newValue, createdAt);
		if (inserted.error != null)
			return 'record event in events: ${inserted.error.text()}';
		return null;
	}

	/**
		Mirrors upstream `RecordEventInTx(ctx, tx, EventUpdate, id)`
		(`internal/storage/issueops/journal.go:299-528`) for a durable `issues` row:
		snapshots post-mutation issue + labels + `is_blocked`, allocates a gapless
		commit-ordered `seq` from `bd_events_seq` (with self-heal on missing row
		or duplicate seq), and inserts one `update` row into `bd_events_journal`.
	**/
	static function recordJournalUpdateInTx(tx:UnitOfWorkTx, issueId:String, nowSql:String):Null<String> {
		final fields = switch readDurableIssueInTx(tx, issueId) {
			case Failure(message): return 'journal: snapshot update for ${issueId}: ${message}';
			case Success(v): v;
		};
		final labels = switch readLabelsInTx(tx, issueId) {
			case Failure(message): return 'journal: snapshot update for ${issueId}: ${message}';
			case Success(v): v;
		};
		final isBlocked = switch readIsBlockedInTx(tx, issueId) {
			case Failure(message): return 'journal: read is_blocked for ${issueId}: ${message}';
			case Success(v): v;
		};
		final issueJson = switch encodeJournalIssueJson(fields, labels, isBlocked) {
			case Failure(message): return 'journal: marshal issue ${issueId}: ${message}';
			case Success(v): v;
		};

		var seq = switch nextEventSeqInTx(tx) {
			case Failure(message): return message;
			case Success(v): v;
		};
		final insertSql = "INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) VALUES (?, ?, 'update', ?, ?, NULL, NULL)";
		final first = tx.execNative(insertSql, seq, nowSql, issueId, issueJson);
		if (first.error != null) {
			if (!isDuplicateKeyError(first.error))
				return 'journal: record update for ${issueId}: ${first.error.text()}';
			final healErr = healEventSeqCounterInTx(tx);
			if (healErr != null)
				return healErr;
			seq = switch nextEventSeqInTx(tx) {
				case Failure(message): return message;
				case Success(v): v;
			};
			final retry = tx.execNative(insertSql, seq, nowSql, issueId, issueJson);
			if (retry.error != null)
				return 'journal: record update for ${issueId} after seq counter heal: ${retry.error.text()}';
		}
		return null;
	}

	static function nextEventSeqInTx(tx:UnitOfWorkTx):StoreResult<go.NativeInt64> {
		final zeroInt64 = parseInt64OrZero("0");
		final adv1 = tx.execNative("UPDATE bd_events_seq SET next_seq = next_seq + 1 WHERE id = 0");
		if (adv1.error != null)
			return Failure('journal: advance seq counter: ${adv1.error.text()}');
		final aff1 = adv1.result.rowsAffected();
		if (aff1.error != null)
			return Failure('journal: advance seq counter: ${aff1.error.text()}');
		if (aff1.value == zeroInt64) {
			final healErr = healEventSeqCounterInTx(tx);
			if (healErr != null)
				return Failure(healErr);
			final adv2 = tx.execNative("UPDATE bd_events_seq SET next_seq = next_seq + 1 WHERE id = 0");
			if (adv2.error != null)
				return Failure('journal: advance seq counter: ${adv2.error.text()}');
		}
		final queried = tx.queryNative("SELECT next_seq FROM bd_events_seq WHERE id = 0");
		if (queried.error != null)
			return Failure('journal: read seq counter: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.closeNative();
			return Failure('journal: read seq counter: ${rowErr != null ? rowErr.text() : "no rows"}');
		}
		final seq = new NullInt64();
		final scanErr = rows.scanNative(seq);
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return Failure('journal: read seq counter: ${scanErr.text()}');
		if (rowErr != null)
			return Failure('journal: read seq counter: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('journal: read seq counter: ${closeErr.text()}');
		return Success(seq.valid ? seq.value : zeroInt64);
	}

	static function healEventSeqCounterInTx(tx:UnitOfWorkTx):Null<String> {
		final seed = tx.execNative("INSERT IGNORE INTO bd_events_seq (id, next_seq) VALUES (0, 0)");
		if (seed.error != null)
			return 'journal: seed seq counter: ${seed.error.text()}';
		final raise = tx.execNative("UPDATE bd_events_seq SET next_seq = GREATEST(next_seq, COALESCE((SELECT MAX(seq) FROM bd_events_journal), 0)) WHERE id = 0");
		if (raise.error != null)
			return 'journal: raise seq counter to high-water mark: ${raise.error.text()}';
		return null;
	}

	static function readDurableIssueInTx(tx:UnitOfWorkTx, issueId:String):StoreResult<SqlIssueFields> {
		final queried = tx.queryNative(SQL_READ_ISSUE, issueId);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.closeNative();
			return Failure(rowErr != null ? rowErr.text() : 'not found: issue ${issueId}');
		}
		return switch scanSqlIssueFieldsNative(rows, issueId) {
			case SqlIssueScanFailure(error):
				rows.closeNative();
				Failure(error.text());
			case SqlIssueDecodeFailure(message):
				rows.closeNative();
				Failure(message);
			case SqlIssueScanned(fields):
				final closeErr = rows.closeNative();
				closeErr != null ? Failure(closeErr.text()) : Success(fields);
		};
	}

	static function readLabelsInTx(tx:UnitOfWorkTx, issueId:String):StoreResult<Array<String>> {
		final queried = tx.queryNative("SELECT label FROM labels WHERE issue_id = ? ORDER BY label", issueId);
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

	static function readIsBlockedInTx(tx:UnitOfWorkTx, issueId:String):StoreResult<Bool> {
		final queried = tx.queryNative("SELECT is_blocked FROM issues WHERE id = ?", issueId);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.closeNative();
			return Failure(rowErr != null ? rowErr.text() : 'not found: issue ${issueId}');
		}
		final blocked = new NullInt64();
		final scanErr = rows.scanNative(blocked);
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return Failure(scanErr.text());
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		return Success(blocked.valid && NativeIntegers.fromInt64(blocked.value).wireValue() != "0");
	}

	/** Renders compact `types.Issue` JSON for `bd_events_journal.issue_json`, including `is_blocked` when true. */
	static function encodeJournalIssueJson(row:SqlIssueFields, labels:Array<String>, isBlocked:Bool):StoreResult<String> {
		final fields = ['"id":${Json.stringify(row.id)}', '"title":${Json.stringify(row.title)}'];
		inline function optional(name:String, value:String):Void {
			if (value != "")
				fields.push('"$name":${Json.stringify(value)}');
		}
		optional("description", row.description);
		optional("design", row.design);
		optional("acceptance_criteria", row.acceptanceCriteria);
		optional("notes", row.notes);
		optional("spec_id", row.specId);
		optional("status", row.status);
		fields.push('"priority":${row.priority.wireValue()}');
		optional("issue_type", row.issueType);
		if (isBlocked)
			fields.push('"is_blocked":true');
		optional("assignee", row.assignee);
		optional("owner", row.owner);
		switch row.estimatedMinutes {
			case IntegerAbsent:
			case IntegerPresent(value):
				fields.push('"estimated_minutes":${value.wireValue()}');
		}
		fields.push('"created_at":${Json.stringify(row.createdAt != "" ? row.createdAt : GO_ZERO_TIME)}');
		optional("created_by", row.createdBy);
		fields.push('"updated_at":${Json.stringify(row.updatedAt != "" ? row.updatedAt : GO_ZERO_TIME)}');
		optional("started_at", row.startedAt);
		optional("closed_at", row.closedAt);
		optional("close_reason", row.closeReason);
		optional("closed_by_session", row.closedBySession);
		optional("lease_expires_at", row.leaseExpiresAt);
		optional("heartbeat_at", row.heartbeatAt);
		optional("lease_granted_node", row.leaseGrantedNode);
		optional("due_at", row.dueAt);
		optional("defer_until", row.deferUntil);
		if (row.externalRef != null)
			fields.push('"external_ref":${Json.stringify(row.externalRef)}');
		optional("source_system", row.sourceSystem);
		if (!row.metadata.isAbsent()) {
			final compacted = new Buffer();
			final error = JsonPkg.compact(compacted, BytesPkg.newBufferString(row.metadata.wireValue()).bytes());
			if (error != null)
				return Failure(error.text());
			fields.push('"metadata":${compacted.stringValue()}');
		}
		if (row.compactionLevel.compare(0) != 0)
			fields.push('"compaction_level":${row.compactionLevel.wireValue()}');
		optional("compacted_at", row.compactedAt);
		if (row.compactedAtCommit != null)
			fields.push('"compacted_at_commit":${Json.stringify(row.compactedAtCommit)}');
		if (row.originalSize.compare(0) != 0)
			fields.push('"original_size":${row.originalSize.wireValue()}');
		if (labels.length > 0)
			fields.push('"labels":[${[for (l in labels) Json.stringify(l)].join(",")}]');
		optional("sender", row.sender);
		if (row.ephemeral)
			fields.push('"ephemeral":true');
		if (row.noHistory)
			fields.push('"no_history":true');
		optional("wisp_type", row.wispType);
		optional("storage_class", row.storageClass);
		if (row.pinned)
			fields.push('"pinned":true');
		if (row.template)
			fields.push('"is_template":true');
		optional("await_type", row.awaitType);
		optional("await_id", row.awaitId);
		if (row.timeoutNanos.compare(0) != 0)
			fields.push('"timeout":${row.timeoutNanos.wireValue()}');
		if (row.waiters.length > 0)
			fields.push('"waiters":[${[for (w in row.waiters) Json.stringify(w)].join(",")}]');
		optional("mol_type", row.moleculeType);
		optional("work_type", row.workType);
		optional("event_kind", row.eventKind);
		optional("actor", row.actor);
		optional("target", row.target);
		optional("payload", row.payload);
		return Success(ExportIssueLine.escapeHtml('{${fields.join(",")}}'));
	}

	static function isDuplicateKeyError(error:go.NativeError):Bool {
		if (error == null)
			return false;
		final matched:ErrorMatch<MySqlError> = Errors.asType(error);
		if (matched.matched)
			return matched.value.number == 1062;
		final lower = error.text().toLowerCase();
		return lower.indexOf("error 1062") >= 0 || lower.indexOf("duplicate entry") >= 0 || lower.indexOf("duplicate primary key") >= 0;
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
}
