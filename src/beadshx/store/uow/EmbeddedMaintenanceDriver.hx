package beadshx.store.uow;

import beadshx.store.MaintenanceRuntime;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.NullTime;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.CustomStatus;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.CustomConfig.parseCustomStatusConfig;
import beadshx.store.CustomConfig.parseStatusFallback;
import beadshx.store.DatabaseErrors.isDuplicateKey;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedDatabaseName.resolveEmbeddedDatabaseName;
import beadshx.store.EmbeddedSession;
import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.InvalidDatabaseName;
import beadshx.store.InvalidDatabaseName.InvalidDatabaseNameStep;
import beadshx.store.MaintenanceRules;
import beadshx.store.MaintenanceRules.DoltCommitLogEntry;
import beadshx.store.MaintenanceRules.SweepCandidate;
import beadshx.store.MaintenanceRules.SweepResultData;
import beadshx.store.MaintenanceStoreAccess;
import beadshx.store.MaintenanceStorePort;
import beadshx.store.MaintenanceStorePort.GcDeleteResult;
import beadshx.store.MaintenanceStorePort.MaintenanceSweepRequest;
import beadshx.store.MaintenanceStorePort.PruneRemoteRefsResult;
import beadshx.store.MaintenanceStorePort.RemoteRefsAndTags;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.SqlBlockedState;
import beadshx.store.SqlBlockedState.AffectedBlockedLookup;
import beadshx.store.SqlBlockedState.BlockedUpdateOutcome;
import beadshx.store.SqlDeleteWriter;
import beadshx.store.SqlIssueRow;
import beadshx.store.SqlWispRouting;
import beadshx.store.StoreResult;
import beadshx.store.uow.EmbeddedWriteSession.EmbeddedWriteConfig;
import beadshx.store.uow.SqlUnitOfWorkRunner.AttemptOpenResult;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;
import haxe.Int64;

/** Planned deletion partition and preview counts computed inside one snapshot. */
private typedef SweepPlan = {
	final result:SweepResultData;
	final allIds:Array<String>;
	final wispIds:Array<String>;
	final regularIds:Array<String>;
}

/** One non-done bead row inspected during open-bead reference scanning. */
private typedef NotDoneTextRow = {
	final id:String;
	final isWisp:Bool;
	final description:String;
	final notes:String;
}

/** Dependency edge captured before deletion for events-journal recording. */
private typedef JournalDepEdge = {
	final source:String;
	final target:String;
	final kind:String;
	final metadata:String;
}

/**
	CGO-backed embedded Dolt driver implementing `MaintenanceStorePort` for
	deterministic maintenance and GC commands (`bd purge`, `bd prune`,
	`bd compact`, `bd gc`).

	Why: keeps `EmbeddedWritePort.hx` and `EmbeddedStorePort.hx` untouched while
	providing exact upstream SQL semantics for single-transaction sweeps,
	per-issue GC decay deletes, pinned-connection Dolt history compaction,
	remote-ref pruning, and `CALL DOLT_GC('--archive-level', '0')`.
**/
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedMaintenanceDriver implements MaintenanceStorePort {
	static inline final DELETE_BATCH_SIZE = 50;
	static inline final DEP_TARGET_EXPR = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";
	static inline final GO_RFC3339_NANO = "2006-01-02T15:04:05.999999999Z07:00";
	static inline final GO_RFC3339 = "2006-01-02T15:04:05Z07:00";
	static inline final GO_MYSQL_DATETIME = "2006-01-02 15:04:05";
	static inline final GO_MYSQL_DATETIME_FRAC = "2006-01-02 15:04:05.999999999";

	/** Package-init hook installing this CGO driver into `MaintenanceStoreAccess`. */
	public static final installed:Bool = MaintenanceStoreAccess.install(new EmbeddedMaintenanceDriver());

	static final READ_WORDING = EmbeddedReadWording.forNoun("maintenance", true);

	/** Creates the embedded Dolt maintenance storage driver. */
	public function new() {}

	/**
		Executes a unified single-transaction sweep (`issueops.SweepInTx` +
		`embeddeddolt/sweeper.go` semantics) on either the ephemeral or durable plane.

		Dry-run requests execute in a rolled-back read-only transaction; live
		requests execute in one write transaction followed by at most one
		selective Dolt version commit (`bd: sweep N <tier> bead(s)`).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name (or empty for workspace default).
		@param request Sweep filters, cutoff, dry-run, reference-protection, and commit flags.
		@return `Success(SweepResultData)` or `Failure(reason)`.
	**/
	public function sweep(beadsDir:String, databaseName:String, request:MaintenanceSweepRequest):StoreResult<SweepResultData> {
		if (request.idPattern != "") {
			final globErr = MaintenanceRules.validateGlobPattern(request.idPattern);
			if (globErr != null)
				return Failure('validation failed: --pattern ${MaintenanceRules.quoteGoString(request.idPattern)} is not a valid glob: ${globErr}');
		}

		if (request.dryRun) {
			return READ_WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName, (context, readTx) -> {
				return switch planSweepInTx(context, readTx, request) {
					case Failure(message): Failure(message);
					case Success(plan): Success(plan.result);
				};
			}));
		}

		final config:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		return switch EmbeddedWriteSession.run(config, tx -> {
			final plan = switch planSweepInTx(tx.context, tx.readTxForQuery(), request) {
				case Failure(message):
					return TxAbort(StorageError, message);
				case Success(value):
					value;
			};

			if (plan.allIds.length == 0)
				return TxCommit(plan.result, "");

			final deletedCount = switch executeDeleteResolvedSetInTx(tx, plan.wispIds, plan.regularIds, plan.allIds, request.eventsJournalEnabled) {
				case Failure(message):
					return TxAbort(StorageError, message);
				case Success(count):
					count;
			};

			final finalResult:SweepResultData = {
				dryRun: false,
				swept: deletedCount,
				dependencies: plan.result.dependencies,
				labels: plan.result.labels,
				events: plan.result.events,
				skips: plan.result.skips,
				referencedIds: plan.result.referencedIds
			};

			if (request.commitNow && deletedCount > 0) {
				for (table in MaintenanceRules.allSweepDirtyTables())
					tx.markDirty(table);
				return TxCommit(finalResult, MaintenanceRules.formatSweepCommitMessage(deletedCount, request.tier));
			}
			return TxCommit(finalResult, "");
		}) {
			case UoWCommitted(value, _, _): Success(value);
			case UoWFailed(failure): Failure(failure.formattedMessage());
		};
	}

	/**
		Lists closed candidates across both `issues` and `wisps` whose `closed_at`
		is strictly before `cutoffRfc3339` for `bd gc` Phase 1.

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param cutoffRfc3339 RFC 3339 UTC timestamp bound.
		@return `Success(candidates)` ordered by default priority/created/id order, or `Failure`.
	**/
	public function listClosedCandidates(beadsDir:String, databaseName:String, cutoffRfc3339:String):StoreResult<Array<SweepCandidate>> {
		return READ_WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName,
			(context, readTx) -> queryCandidatesInTx(context, readTx, null, true, cutoffRfc3339)));
	}

	/**
		Deletes closed issues one-by-one for `bd gc` Phase 1 (`EmbeddedDoltStore.DeleteIssue`
		semantics: SQL commit only per issue, leaving Dolt version commit to post-run auto-commit).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param ids Candidate issue IDs to delete.
		@param eventsJournalEnabled Whether `bd_events_journal` recording is active.
		@return `Success({deleted, warnings})`.
	**/
	public function deleteIssuesForGc(beadsDir:String, databaseName:String, ids:Array<String>, eventsJournalEnabled:Bool):StoreResult<GcDeleteResult> {
		final config:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		var deleted = 0;
		final warnings = new Array<String>();
		for (id in ids) {
			final outcome = EmbeddedWriteSession.run(config, tx -> {
				return switch deleteSingleIssueInTx(tx, id, eventsJournalEnabled) {
					case Failure(message): TxAbort(StorageError, message);
					case Success(_): TxCommit(true, "");
				};
			});
			switch outcome {
				case UoWCommitted(_, _, _):
					deleted++;
				case UoWFailed(failure):
					warnings.push('failed to delete ${id}: ${failure.formattedMessage()}');
			}
		}
		return Success({deleted: deleted, warnings: warnings});
	}

	/**
		Commits any pending working-set changes via `CALL DOLT_COMMIT('-Am', ?)`,
		treating Dolt's "nothing to commit" error as a clean no-op.

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param message Commit message to record.
		@return `Success(true)` if committed, `Success(false)` if nothing to commit, or `Failure`.
	**/
	public function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		final config:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		return switch EmbeddedWriteSession.commitPending(config, message) {
			case UoWCommitted(committed, _, _): Success(committed);
			case UoWFailed(failure): Failure(failure.formattedMessage());
		};
	}

	/**
		Reads `dolt_log` entries ordered newest-first (`limit <= 0` reads full history).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param limit Maximum commits to read, or `0` for all commits.
		@return `Success(entries)` or `Failure`.
	**/
	public function doltLog(beadsDir:String, databaseName:String, limit:Int):StoreResult<Array<DoltCommitLogEntry>> {
		return READ_WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName, (context, readTx) -> {
			final queried = if (limit > 0) readTx.queryNativeContext(context,
				"SELECT commit_hash, committer, email, date, message FROM dolt_log ORDER BY date DESC LIMIT ?",
				limit); else readTx.queryNativeContext(context, "SELECT commit_hash, committer, email, date, message FROM dolt_log ORDER BY date DESC");
			if (queried.error != null)
				return Failure('failed to get commit log: ${queried.error.text()}');
			final rows = queried.rows;
			final entries = new Array<DoltCommitLogEntry>();
			while (rows.next()) {
				final hash = new NullString();
				final author = new NullString();
				final email = new NullString();
				final date = new NullTime();
				final message = new NullString();
				final scanErr = rows.scanNative(hash, author, email, date, message);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('failed to scan commit log: ${scanErr.text()}');
				}
				entries.push({
					hash: SqlIssueRow.value(hash),
					author: SqlIssueRow.value(author),
					email: SqlIssueRow.value(email),
					dateMs: date.valid ? MaintenanceRuntime.timeToUnixMs(date.time.utc()) : Int64.ofInt(0),
					message: SqlIssueRow.value(message)
				});
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('failed to iterate commit log: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('failed to close commit log: ${closeErr.text()}');
			return Success(entries);
		}));
	}

	/**
		Squashes old Dolt commits into one base commit and replays `recentHashes`
		on a single pinned `*sql.Conn` (`internal/storage/versioncontrolops/compact.go`).

		On any error after creating `compact-tmp`, best-effort checks out `main`
		and deletes `compact-tmp` so future compactions are not blocked.

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param initialHash Oldest root commit hash in `dolt_log`.
		@param boundaryHash Newest old-window commit hash where `compact-tmp` starts.
		@param oldCommits Count of squashed commits for the base commit message.
		@param recentHashes Recent commit hashes ordered oldest-first to cherry-pick.
		@return `Success(true)` or `Failure`.
	**/
	public function compactHistory(beadsDir:String, databaseName:String, initialHash:String, boundaryHash:String, oldCommits:Int,
			recentHashes:Array<String>):StoreResult<Bool> {
		return withNonTxWriteDB(beadsDir, databaseName, (context, database) -> {
			final connRes = database.connNativeContext(context);
			if (connRes.error != null)
				return Failure('embeddeddolt: acquire connection for compact: ${connRes.error.text()}');
			final conn = connRes.conn;
			var branchCreated = false;

			function execStep(stepName:String, query:String, ?arg:String):Null<String> {
				final res = arg == null ? conn.execNativeContext(context, query) : conn.execNativeContext(context, query, arg);
				if (res.error != null)
					return 'compact step ${MaintenanceRules.quoteGoString(stepName)}: ${res.error.text()}';
				return null;
			}

			function fail(message:String):StoreResult<Bool> {
				if (branchCreated) {
					conn.execNativeContext(context, "CALL DOLT_CHECKOUT('main')");
					conn.execNativeContext(context, "CALL DOLT_BRANCH('-D', 'compact-tmp')");
				}
				conn.closeNative();
				return Failure(message);
			}

			var err = execStep("create temp branch", "CALL DOLT_BRANCH('compact-tmp', ?)", boundaryHash);
			if (err != null)
				return fail(err);
			branchCreated = true;

			err = execStep("checkout temp", "CALL DOLT_CHECKOUT('compact-tmp')");
			if (err != null)
				return fail(err);

			err = execStep("soft reset to initial", "CALL DOLT_RESET('--soft', ?)", initialHash);
			if (err != null)
				return fail(err);

			final commitMsg = MaintenanceRules.formatCompactCommitMessage(oldCommits);
			err = execStep("commit squashed base", "CALL DOLT_COMMIT('-Am', ?)", commitMsg);
			if (err != null)
				return fail(err);

			for (hash in recentHashes) {
				final shortHash = hash.length > 8 ? hash.substr(0, 8) : hash;
				err = execStep('cherry-pick ${shortHash}', "CALL DOLT_CHERRY_PICK('--allow-empty', ?)", hash);
				if (err != null)
					return fail(err);
			}

			err = execStep("checkout main", "CALL DOLT_CHECKOUT('main')");
			if (err != null)
				return fail(err);

			err = execStep("reset main to compacted", "CALL DOLT_RESET('--hard', 'compact-tmp')");
			if (err != null)
				return fail(err);

			err = execStep("delete temp branch", "CALL DOLT_BRANCH('-D', 'compact-tmp')");
			if (err != null)
				return fail(err);

			final closeErr = conn.closeNative();
			if (closeErr != null && !Errors.matches(closeErr, ContextPkg.canceled))
				return Failure(closeErr.text());
			return Success(true);
		});
	}

	/**
		Runs `CALL DOLT_GC('--archive-level', '0')` on a non-transactional
		embedded Dolt connection (`internal/storage/versioncontrolops/gc.go`).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@return `Success(true)` or `Failure`.
	**/
	public function doltGc(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return withNonTxWriteDB(beadsDir, databaseName, (context, database) -> {
			final res = database.execNativeContext(context, "CALL DOLT_GC('--archive-level', '0')");
			if (res.error != null)
				return Failure('dolt gc: ${res.error.text()}');
			return Success(true);
		});
	}

	/**
		Measures the approximate on-disk size in bytes of the active embedded
		Dolt database directory (`<beadsDir>/embeddeddolt/<db>`).

		Fails closed when the resolved database name is not a valid embedded
		Dolt identifier (`^[a-zA-Z_][a-zA-Z0-9_]*$`) so crafted names cannot
		traverse outside `<beadsDir>/embeddeddolt`.

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@return `Success(bytes)` or `Failure`.
	**/
	public function activeDatabaseSize(beadsDir:String, databaseName:String):StoreResult<Int64> {
		final resolved = resolveEmbeddedDatabaseName(beadsDir, databaseName);
		final dbName = goTrimSpace(resolved);
		if (!isEmbeddedDatabaseIdentifier(dbName))
			return Failure(InvalidDatabaseName.error(resolved, OpenSqlName));
		final dir = FilepathPkg.join(beadsDir, "embeddeddolt", dbName);
		return MaintenanceRuntime.measureDirectorySize(dir);
	}

	/**
		Lists cached remote-tracking refs and user tags in a read-only transaction
		without deleting any refs (`bd gc`).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@return `Success({remoteRefs, tags})` or `Failure`.
	**/
	public function listRemoteRefsAndTags(beadsDir:String, databaseName:String):StoreResult<RemoteRefsAndTags> {
		return READ_WORDING.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName, (context, readTx) -> {
			final refs = switch querySingleStringColumnReadTx(context, readTx, "SELECT name FROM dolt_remote_branches ORDER BY name") {
				case Success(values): values;
				case Failure(_): [];
			};
			final tags = switch querySingleStringColumnReadTx(context, readTx, "SELECT tag_name FROM dolt_tags ORDER BY tag_name") {
				case Success(values): values;
				case Failure(_): [];
			};
			return Success({remoteRefs: refs, tags: tags});
		}));
	}

	/**
		Deletes every cached remote-tracking ref and lists remaining tags ahead of
		post-squash GC (`versioncontrolops.PruneRemoteRefs` + `ListTags`).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@return `Success(PruneRemoteRefsResult)` containing partial pruned refs and any non-fatal errors.
	**/
	public function pruneRemoteRefsAndListTags(beadsDir:String, databaseName:String):StoreResult<PruneRemoteRefsResult> {
		return withNonTxWriteDB(beadsDir, databaseName, (context, database) -> {
			final pruned = new Array<String>();
			var pruneError:Null<String> = null;
			switch querySingleStringColumnDB(context, database, "SELECT name FROM dolt_remote_branches ORDER BY name", "list remote-tracking refs",
				"scan remote-tracking ref") {
				case Failure(message):
					pruneError = message;
				case Success(refs):
					for (name in refs) {
						final delRes = database.execNativeContext(context, "CALL DOLT_BRANCH('-D', '-r', ?)", name);
						if (delRes.error != null) {
							pruneError = 'delete remote-tracking ref ${name}: ${delRes.error.text()}';
							break;
						}
						pruned.push(name);
					}
			}

			var tags = new Array<String>();
			var tagsError:Null<String> = null;
			switch querySingleStringColumnDB(context, database, "SELECT tag_name FROM dolt_tags ORDER BY tag_name", "list tags", "scan tag") {
				case Failure(message):
					tagsError = message;
				case Success(values):
					tags = values;
			}

			return Success({
				pruned: pruned,
				tags: tags,
				pruneError: pruneError,
				tagsError: tagsError
			});
		});
	}

	/**
		Opens a non-transactional `WriteDB` after enforcing toolchain pin, schema
		skew checks, and closing any cached read-only session, runs `body`, and
		closes database + connector cleanly.
	**/
	static function withNonTxWriteDB<T>(beadsDir:String, databaseName:String, body:(Context, WriteDB) -> StoreResult<T>):StoreResult<T> {
		final pinRefusal = checkToolchainPinBeforeOpen(beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);

		if (!SchemaSkewChecks.isChecked(beadsDir))
			EmbeddedSession.openForCommand(beadsDir, databaseName);
		EmbeddedSession.closeCached();

		final context = ContextPkg.background();
		final opened = EmbeddedWriteSession.openWriteDatabase({beadsDir: beadsDir, selectedDatabase: databaseName}, context);
		return switch opened {
			case AttemptOpenFailed(failure):
				Failure(failure.formattedMessage());
			case AttemptOpened(database, closeConnector):
				var outcome:StoreResult<T>;
				try {
					outcome = body(context, database);
				} catch (error:haxe.Exception) {
					closeNonTxResources(database, closeConnector);
					throw error;
				}
				final closeErrors = closeNonTxResources(database, closeConnector);
				switch outcome {
					case Failure(message):
						if (closeErrors.length == 0) Failure(message); else Failure(message + "\n" + closeErrors.join("\n"));
					case Success(value):
						if (closeErrors.length == 0) Success(value); else Failure(closeErrors.join("\n"));
				}
		};
	}

	/** Closes `database` and `closeConnector`, filtering spurious `context.Canceled`. */
	static function closeNonTxResources(database:WriteDB, closeConnector:Null<() -> go.NativeError>):Array<String> {
		final failures = new Array<String>();
		if (database != null) {
			final dbErr = database.closeNative();
			if (dbErr != null && !Errors.matches(dbErr, ContextPkg.canceled))
				failures.push(dbErr.text());
		}
		if (closeConnector != null) {
			final connErr = closeConnector();
			if (connErr != null && !Errors.matches(connErr, ContextPkg.canceled))
				failures.push(connErr.text());
		}
		return failures;
	}

	/**
		Plans a sweep inside an active transaction: queries candidates, filters in
		exact upstream order, optionally scans open-bead references, partitions
		surviving IDs by plane, and counts associated rows (`dependencies`,
		`labels`, `events`).
	**/
	static function planSweepInTx(context:Context, readTx:Tx, request:MaintenanceSweepRequest):StoreResult<SweepPlan> {
		final ephemeralFilter:Null<Bool> = switch request.tier {
			case SweepEphemeral: true;
			case SweepDurable: false;
		};
		final candidates = switch queryCandidatesInTx(context, readTx, ephemeralFilter, request.hasCutoff, request.cutoffRfc3339) {
			case Failure(message):
				return Failure('listing sweep candidates: ${message}');
			case Success(rows):
				rows;
		};

		final filtered = MaintenanceRules.filterSweepCandidates(candidates, request.idPattern, request.hasCutoff ? request.cutoffMs : null);
		var kept = filtered.kept;
		var skips = filtered.skips;
		var referencedIds = new Array<String>();

		if (request.protectReferenced && kept.length > 0) {
			final referencedSet = switch scanSweepReferencesInTx(context, readTx, kept, request.yamlCustomStatuses) {
				case Failure(message):
					return Failure(message);
				case Success(set):
					set;
			};
			final partitioned = MaintenanceRules.partitionSweepReferenced(kept, referencedSet);
			kept = partitioned.kept;
			referencedIds = partitioned.sample;
			skips = {
				pinned: skips.pinned,
				referenced: partitioned.referencedCount,
				unreadable: skips.unreadable,
				notClosed: skips.notClosed,
				unknownClosedAt: skips.unknownClosedAt,
				closedAtOrAfterCutoff: skips.closedAtOrAfterCutoff
			};
		}

		if (kept.length == 0) {
			return Success({
				result: {
					dryRun: request.dryRun,
					swept: 0,
					dependencies: 0,
					labels: 0,
					events: 0,
					skips: skips,
					referencedIds: referencedIds
				},
				allIds: [],
				wispIds: [],
				regularIds: []
			});
		}

		final allIds = [for (c in kept) c.id];
		final planes = switch partitionWispIdsInTx(context, readTx, allIds) {
			case Failure(message):
				return Failure('partition delete ids: ${message}');
			case Success(value):
				value;
		};

		final counts = switch countAssociatedRowsInTx(context, readTx, planes.wispIds, planes.regularIds, allIds) {
			case Failure(message):
				return Failure(message);
			case Success(value):
				value;
		};

		return Success({
			result: {
				dryRun: request.dryRun,
				swept: planes.regularIds.length + planes.wispIds.length,
				dependencies: counts.dependencies,
				labels: counts.labels,
				events: counts.events,
				skips: skips,
				referencedIds: referencedIds
			},
			allIds: allIds,
			wispIds: planes.wispIds,
			regularIds: planes.regularIds
		});
	}

	/**
		Queries closed candidate rows matching `ephemeralFilter` (`true` -> wisps
		with fallback to issues; `false` -> issues + non-ephemeral wisps; `null`
		-> issues + all wisps), deduplicating with `wisps` winning and sorting in
		upstream default order (`priority ASC, created_at DESC, id ASC`).
	**/
	static function queryCandidatesInTx(context:Context, readTx:Tx, ephemeralFilter:Null<Bool>, hasCutoff:Bool,
			cutoffRfc3339:String):StoreResult<Array<SweepCandidate>> {
		if (ephemeralFilter == true) {
			final wispRes = queryCandidatesFromTableInTx(context, readTx, "wisps", true, hasCutoff, cutoffRfc3339);
			switch wispRes {
				case Failure(message):
					return Failure('search wisps (ephemeral filter): ${message}');
				case Success(rows):
					if (rows.length > 0)
						return Success(rows);
			}
			return switch queryCandidatesFromTableInTx(context, readTx, "issues", true, hasCutoff, cutoffRfc3339) {
				case Failure(message): Failure('search issues: ${message}');
				case Success(rows): Success(rows);
			};
		}

		final issueRows = switch queryCandidatesFromTableInTx(context, readTx, "issues", ephemeralFilter, hasCutoff, cutoffRfc3339) {
			case Failure(message):
				return Failure('search issues: ${message}');
			case Success(rows):
				rows;
		};

		final wispRows = switch queryCandidatesFromTableInTx(context, readTx, "wisps", ephemeralFilter, hasCutoff, cutoffRfc3339) {
			case Failure(message):
				return Failure('search wisps (merge): ${message}');
			case Success(rows):
				rows;
		};

		if (wispRows.length == 0)
			return Success(issueRows);

		final wispSeen = new Map<String, Bool>();
		for (w in wispRows)
			wispSeen.set(w.id, true);
		final merged = new Array<SweepCandidate>();
		for (r in issueRows)
			if (!wispSeen.exists(r.id))
				merged.push(r);
		for (w in wispRows)
			merged.push(w);
		merged.sort(MaintenanceRules.compareCandidatesDefaultOrder);
		return Success(merged);
	}

	/** Queries closed candidates from a single table (`issues` or `wisps`). */
	static function queryCandidatesFromTableInTx(context:Context, readTx:Tx, table:String, ephemeralFilter:Null<Bool>, hasCutoff:Bool,
			cutoffRfc3339:String):StoreResult<Array<SweepCandidate>> {
		final clauses = ["status = 'closed'"];
		final args = new Array<go.NativeAny>();
		if (ephemeralFilter == true)
			clauses.push("ephemeral = 1");
		else if (ephemeralFilter == false)
			clauses.push("(ephemeral = 0 OR ephemeral IS NULL)");
		if (hasCutoff) {
			clauses.push("closed_at < ?");
			args.push(go.NativeAny.ofString(cutoffRfc3339));
		}
		final sql = 'SELECT id, status, pinned, closed_at, priority, created_at FROM ${table} WHERE ${clauses.join(" AND ")} '
			+ 'ORDER BY priority ASC, created_at DESC, id ASC';
		final queried = readTx.queryAnyContext(context, sql, ...args);
		if (queried.error != null) {
			if (table == "wisps" && isTableNotExist(queried.error))
				return Success([]);
			return Failure(queried.error.text());
		}
		final rows = queried.rows;
		final out = new Array<SweepCandidate>();
		while (rows.next()) {
			final id = new NullString();
			final status = new NullString();
			final pinned = new NullInt64();
			final closedAt = new NullTime();
			final priority = new NullInt64();
			final createdAt = new NullString();
			final scanErr = rows.scanNative(id, status, pinned, closedAt, priority, createdAt);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan candidate from ${table}: ${scanErr.text()}');
			}
			final hasClosed = closedAt.valid && !closedAt.time.isZero();
			out.push({
				id: SqlIssueRow.value(id),
				status: SqlIssueRow.value(status),
				pinned: SqlIssueRow.nativeFlag(pinned),
				hasClosedAt: hasClosed,
				closedAtMs: hasClosed ? MaintenanceRuntime.timeToUnixMs(closedAt.time.utc()) : Int64.ofInt(0),
				priority: priority.valid ? Int64.toInt(nativeInt64ToHaxe(priority.value)) : 0,
				createdAtMs: parseCreatedAtMs(createdAt)
			});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate candidates from ${table}: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close candidates from ${table}: ${closeErr.text()}');
		return Success(out);
	}

	/**
		Scans all non-done issues/wisps (`description`, `notes`, `comments`,
		`wisp_comments`) inside the same snapshot for literal word-bounded mentions
		of any candidate ID (`issueops.sweepReferencedInTx`).

		Reading custom statuses is fail-closed so an active custom status is never
		silently dropped from protection.
	**/
	static function scanSweepReferencesInTx(context:Context, readTx:Tx, candidates:Array<SweepCandidate>,
			yamlCustomStatuses:Array<String>):StoreResult<Map<String, Bool>> {
		final customStatuses = switch resolveCustomStatusesStrictInTx(context, readTx, yamlCustomStatuses) {
			case Failure(message):
				return Failure('reading custom statuses for reference scan: ${message}');
			case Success(statuses):
				statuses;
		};

		final notDoneStatuses = MaintenanceRules.notDoneStatusesForSweep(customStatuses);
		final notDoneRows = switch queryNotDoneTextRowsInTx(context, readTx, notDoneStatuses) {
			case Failure(message):
				return Failure('scanning open beads for references: ${message}');
			case Success(rows):
				rows;
		};

		final regularIds = new Array<String>();
		final wispIds = new Array<String>();
		for (row in notDoneRows) {
			if (row.isWisp)
				wispIds.push(row.id);
			else
				regularIds.push(row.id);
		}

		final commentTexts = new Array<String>();
		switch loadCommentTextsInTx(context, readTx, "comments", regularIds, commentTexts) {
			case Failure(message):
				return Failure('scanning open beads for references: ${message}');
			case Success(_):
		}
		switch loadCommentTextsInTx(context, readTx, "wisp_comments", wispIds, commentTexts) {
			case Failure(message):
				return Failure('scanning open beads for references: ${message}');
			case Success(_):
		}

		final texts = new Array<String>();
		for (row in notDoneRows) {
			if (row.description != "")
				texts.push(row.description);
			if (row.notes != "")
				texts.push(row.notes);
		}
		for (text in commentTexts)
			if (text != "")
				texts.push(text);

		final candidateIds = [for (c in candidates) c.id];
		return Success(MaintenanceRules.findReferencedCandidateIds(candidateIds, texts));
	}

	/**
		Fail-closed port of `issueops.ResolveCustomStatusesDetailedInTx`
		(`internal/storage/issueops/config_helpers.go:172-225`).
	**/
	static function resolveCustomStatusesStrictInTx(context:Context, readTx:Tx, yamlCustomStatuses:Array<String>):StoreResult<Array<CustomStatus>> {
		final queried = readTx.queryNativeContext(context, "SELECT name, category FROM custom_statuses ORDER BY name");
		if (queried.error != null) {
			if (!isTableNotExist(queried.error))
				return Failure('query custom_statuses: ${queried.error.text()}');
		} else {
			final rows = queried.rows;
			final result = new Array<CustomStatus>();
			while (rows.next()) {
				final name = new NullString();
				final category = new NullString();
				final scanErr = rows.scanNative(name, category);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('scan custom_statuses: ${scanErr.text()}');
				}
				result.push({name: SqlIssueRow.value(name), category: SqlIssueRow.value(category)});
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('reading custom_statuses: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('reading custom_statuses: ${closeErr.text()}');
			if (result.length > 0)
				return Success(result);
		}

		final cfgQueried = readTx.queryNativeContext(context, "SELECT value FROM config WHERE `key` = ?", "status.custom");
		if (cfgQueried.error != null) {
			if (yamlCustomStatuses.length > 0)
				return Success(parseStatusFallback(yamlCustomStatuses));
			return Failure('get config status.custom: ${cfgQueried.error.text()}');
		}
		final cfgRows = cfgQueried.rows;
		var configVal = "";
		if (cfgRows.next()) {
			final val = new NullString();
			final scanErr = cfgRows.scanNative(val);
			if (scanErr != null) {
				cfgRows.closeNative();
				if (yamlCustomStatuses.length > 0)
					return Success(parseStatusFallback(yamlCustomStatuses));
				return Failure('get config status.custom: ${scanErr.text()}');
			}
			configVal = SqlIssueRow.value(val);
		}
		final cfgRowErr = cfgRows.errNative();
		final cfgCloseErr = cfgRows.closeNative();
		if (cfgRowErr != null || cfgCloseErr != null) {
			if (yamlCustomStatuses.length > 0)
				return Success(parseStatusFallback(yamlCustomStatuses));
			final errText = cfgRowErr != null ? cfgRowErr.text() : cfgCloseErr.text();
			return Failure('get config status.custom: ${errText}');
		}
		if (configVal != "") {
			final parsed = parseCustomStatusConfig(configVal);
			return Success(parsed != null ? parsed : []);
		}
		if (yamlCustomStatuses.length > 0)
			return Success(parseStatusFallback(yamlCustomStatuses));
		return Success([]);
	}

	/** Reads `id`, `description`, and `notes` for all non-done issues and wisps. */
	static function queryNotDoneTextRowsInTx(context:Context, readTx:Tx, statuses:Array<String>):StoreResult<Array<NotDoneTextRow>> {
		if (statuses.length == 0)
			return Success([]);
		final ph = placeholders(statuses.length);
		final args = nativeStringArgs(statuses);

		final issueRows = switch queryTextRowsFromTableInTx(context, readTx, "issues", false, ph, args) {
			case Failure(message): return Failure(message);
			case Success(rows): rows;
		};
		final wispRows = switch queryTextRowsFromTableInTx(context, readTx, "wisps", true, ph, args) {
			case Failure(message): return Failure(message);
			case Success(rows): rows;
		};

		if (wispRows.length == 0)
			return Success(issueRows);
		final wispSeen = new Map<String, Bool>();
		for (w in wispRows)
			wispSeen.set(w.id, true);
		final merged = new Array<NotDoneTextRow>();
		for (r in issueRows)
			if (!wispSeen.exists(r.id))
				merged.push(r);
		for (w in wispRows)
			merged.push(w);
		return Success(merged);
	}

	/** Reads non-done text columns from one issue table (`issues` or `wisps`). */
	static function queryTextRowsFromTableInTx(context:Context, readTx:Tx, table:String, isWisp:Bool, statusPlaceholders:String,
			statusArgs:Array<go.NativeAny>):StoreResult<Array<NotDoneTextRow>> {
		final sql = 'SELECT id, description, notes FROM ${table} WHERE status IN (${statusPlaceholders})';
		final queried = readTx.queryAnyContext(context, sql, ...statusArgs);
		if (queried.error != null) {
			if (isWisp && isTableNotExist(queried.error))
				return Success([]);
			return Failure(queried.error.text());
		}
		final rows = queried.rows;
		final out = new Array<NotDoneTextRow>();
		while (rows.next()) {
			final id = new NullString();
			final desc = new NullString();
			final notes = new NullString();
			final scanErr = rows.scanNative(id, desc, notes);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan ${table} text: ${scanErr.text()}');
			}
			out.push({
				id: SqlIssueRow.value(id),
				isWisp: isWisp,
				description: SqlIssueRow.value(desc),
				notes: SqlIssueRow.value(notes)
			});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate ${table} text: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close ${table} text: ${closeErr.text()}');
		return Success(out);
	}

	/** Loads comment text bodies for `ids` in batches from `comments` or `wisp_comments`. */
	static function loadCommentTextsInTx(context:Context, readTx:Tx, table:String, ids:Array<String>, out:Array<String>):StoreResult<Bool> {
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final args = nativeStringArgs(batch);
			final queried = readTx.queryAnyContext(context, 'SELECT text FROM ${table} WHERE issue_id IN (${ph})', ...args);
			if (queried.error != null) {
				if (table == "wisp_comments" && isTableNotExist(queried.error))
					return Success(true);
				return Failure('query ${table}: ${queried.error.text()}');
			}
			final rows = queried.rows;
			while (rows.next()) {
				final text = new NullString();
				final scanErr = rows.scanNative(text);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('scan ${table}: ${scanErr.text()}');
				}
				out.push(SqlIssueRow.value(text));
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('iterate ${table}: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('close ${table}: ${closeErr.text()}');
			start = end;
		}
		return Success(true);
	}

	/** Partitions `ids` into `wispIds` (present in `wisps`) and `regularIds`, preserving order. */
	static function partitionWispIdsInTx(context:Context, readTx:Tx, ids:Array<String>):StoreResult<{wispIds:Array<String>, regularIds:Array<String>}> {
		final wispSet = new Map<String, Bool>();
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final args = nativeStringArgs(batch);
			final queried = readTx.queryAnyContext(context, 'SELECT id FROM wisps WHERE id IN (${ph})', ...args);
			if (queried.error != null) {
				if (isTableNotExist(queried.error))
					break;
				return Failure('query wisps partition: ${queried.error.text()}');
			}
			final rows = queried.rows;
			while (rows.next()) {
				final id = new NullString();
				final scanErr = rows.scanNative(id);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('scan wisps partition: ${scanErr.text()}');
				}
				if (id.valid)
					wispSet.set(id.string, true);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('iterate wisps partition: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('close wisps partition: ${closeErr.text()}');
			start = end;
		}
		final wispIds = new Array<String>();
		final regularIds = new Array<String>();
		for (id in ids) {
			if (wispSet.exists(id))
				wispIds.push(id);
			else
				regularIds.push(id);
		}
		return Success({wispIds: wispIds, regularIds: regularIds});
	}

	/**
		Counts `dependencies` (outgoing + external inbound), `labels`, and `events`
		across both planes matching `issueops.DeleteResolvedSetInTx` (`delete.go:209-275`).
	**/
	static function countAssociatedRowsInTx(context:Context, readTx:Tx, wispIds:Array<String>, regularIds:Array<String>,
			allIds:Array<String>):StoreResult<{dependencies:Int, labels:Int, events:Int}> {
		var depsCount = 0;
		switch countRowsForIssueIdsInTx(context, readTx, "dependencies", regularIds, false) {
			case Failure(m):
				return Failure('count dependencies: ${m}');
			case Success(n):
				depsCount += n;
		}
		switch countRowsForIssueIdsInTx(context, readTx, "wisp_dependencies", wispIds, true) {
			case Failure(m):
				return Failure('count wisp dependencies: ${m}');
			case Success(n):
				depsCount += n;
		}

		var labelsCount = 0;
		switch countRowsForIssueIdsInTx(context, readTx, "labels", regularIds, false) {
			case Failure(m):
				return Failure('count labels: ${m}');
			case Success(n):
				labelsCount += n;
		}
		switch countRowsForIssueIdsInTx(context, readTx, "wisp_labels", wispIds, true) {
			case Failure(m):
				return Failure('count wisp labels: ${m}');
			case Success(n):
				labelsCount += n;
		}

		var eventsCount = 0;
		switch countRowsForIssueIdsInTx(context, readTx, "events", regularIds, false) {
			case Failure(m):
				return Failure('count events: ${m}');
			case Success(n):
				eventsCount += n;
		}
		switch countRowsForIssueIdsInTx(context, readTx, "wisp_events", wispIds, true) {
			case Failure(m):
				return Failure('count wisp events: ${m}');
			case Success(n):
				eventsCount += n;
		}

		final deletedSet = new Map<String, Bool>();
		for (id in allIds)
			deletedSet.set(id, true);

		var start = 0;
		while (start < allIds.length) {
			final end = start + DELETE_BATCH_SIZE < allIds.length ? start + DELETE_BATCH_SIZE : allIds.length;
			final batch = allIds.slice(start, end);
			final ph = placeholders(batch.length);
			final args = nativeStringArgs(batch);
			for (depTable in ["dependencies", "wisp_dependencies"]) {
				final sql = 'SELECT issue_id FROM ${depTable} WHERE ${DEP_TARGET_EXPR} IN (${ph})';
				final queried = readTx.queryAnyContext(context, sql, ...args);
				if (queried.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(queried.error))
						continue;
					return Failure('count inbound dependencies from ${depTable}: ${queried.error.text()}');
				}
				final rows = queried.rows;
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
					return Failure('iterate inbound dependencies from ${depTable}: ${rowErr.text()}');
				if (closeErr != null)
					return Failure('close inbound dependencies from ${depTable}: ${closeErr.text()}');
			}
			start = end;
		}

		return Success({dependencies: depsCount, labels: labelsCount, events: eventsCount});
	}

	/** Batched `SELECT COUNT(*) FROM <table> WHERE issue_id IN (...)`. */
	static function countRowsForIssueIdsInTx(context:Context, readTx:Tx, table:String, ids:Array<String>, optional:Bool):StoreResult<Int> {
		var total = 0;
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final args = nativeStringArgs(batch);
			final queried = readTx.queryAnyContext(context, 'SELECT COUNT(*) FROM ${table} WHERE issue_id IN (${ph})', ...args);
			if (queried.error != null) {
				if (optional && isTableNotExist(queried.error))
					return Success(0);
				return Failure(queried.error.text());
			}
			final rows = queried.rows;
			if (rows.next()) {
				final count = new NullInt64();
				final scanErr = rows.scanNative(count);
				if (scanErr != null) {
					rows.closeNative();
					return Failure(scanErr.text());
				}
				if (count.valid)
					total += Int64.toInt(nativeInt64ToHaxe(count.value));
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure(rowErr.text());
			if (closeErr != null)
				return Failure(closeErr.text());
			start = end;
		}
		return Success(total);
	}

	/**
		Executes batched deletion for a pre-resolved sweep set (`DeleteResolvedSetInTx`):
		computes affected blocked IDs, optionally records journal `dep_remove`/`delete`
		rows, deletes wisps + wisp cross-plane deps, deletes durable issues + leases,
		and recomputes `is_blocked`.
	**/
	static function executeDeleteResolvedSetInTx(tx:UnitOfWorkTx, wispIds:Array<String>, regularIds:Array<String>, allIds:Array<String>,
			eventsJournalEnabled:Bool):StoreResult<Int> {
		final affected = switch SqlBlockedState.affectedByDeletionInTx(tx, regularIds, wispIds) {
			case AffectedError(message):
				return Failure('affected by batch delete: ${message}');
			case AffectedFound(ids):
				ids;
		};

		var journalRegulars = new Array<String>();
		if (eventsJournalEnabled) {
			journalRegulars = switch existingIdsInTableInTx(tx, "issues", regularIds) {
				case Failure(message): return Failure(message);
				case Success(existing): existing;
			};
			switch recordDependencyRemovalsForIssuesInTx(tx, allIds) {
				case Failure(message):
					return Failure('journal dependency removals for batch delete: ${message}');
				case Success(_):
			}
		}

		for (id in wispIds) {
			switch deleteIssueRowInTx(tx, id, true, eventsJournalEnabled) {
				case Failure(message):
					return Failure('delete wisp ${id}: ${message}');
				case Success(_):
			}
		}

		var totalRegularsDeleted = 0;
		var start = 0;
		while (start < regularIds.length) {
			final end = start + DELETE_BATCH_SIZE < regularIds.length ? start + DELETE_BATCH_SIZE : regularIds.length;
			final batch = regularIds.slice(start, end);
			final ph = placeholders(batch.length);
			final delRes = tx.execStrings('DELETE FROM issues WHERE id IN (${ph})', batch);
			if (delRes.error != null)
				return Failure('delete issues: ${delRes.error.text()}');
			if (delRes.result != null) {
				final rowsRes = delRes.result.rowsAffected();
				if (rowsRes.error == null)
					totalRegularsDeleted += Int64.toInt(nativeInt64ToHaxe(rowsRes.value));
			}

			final leaseRes = tx.execStrings('DELETE FROM leases WHERE issue_id IN (${ph})', batch);
			if (leaseRes.error != null)
				return Failure('delete leases: ${leaseRes.error.text()}');
			start = end;
		}

		if (eventsJournalEnabled) {
			for (id in journalRegulars) {
				switch insertDeleteJournalRowInTx(tx, id) {
					case Failure(message):
						return Failure(message);
					case Success(_):
				}
			}
		}

		var beforeBlocked:Null<{issues:Map<String, Bool>, wisps:Map<String, Bool>}> = null;
		if (eventsJournalEnabled)
			beforeBlocked = SqlDeleteWriter.captureBlockedSnapshotInTx(tx, affected);
		switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
			case BlockedUpdateError(message):
				return Failure('recompute is_blocked after batch delete: ${message}');
			case BlockedUpdated(_):
		}
		if (beforeBlocked != null) {
			final bErr = SqlDeleteWriter.recordBlockedJournalChangesInTx(tx, beforeBlocked, affected);
			if (bErr != null)
				return Failure(bErr);
		}

		return Success(totalRegularsDeleted + wispIds.length);
	}

	/**
		Deletes a single issue or wisp inside `tx` (`issueops.DeleteIssueInTx`,
		used by `bd gc` Phase 1), journaling `dep_remove`, `delete`, and derived
		`is_blocked` `update` rows when `eventsJournalEnabled` is active.

		@param tx Active unit-of-work transaction.
		@param id Target issue or wisp ID.
		@param eventsJournalEnabled Whether `bd_events_journal` recording is active.
		@return `Success(true)` or `Failure`.
	**/
	static function deleteSingleIssueInTx(tx:UnitOfWorkTx, id:String, eventsJournalEnabled:Bool):StoreResult<Bool> {
		final isWisp = SqlWispRouting.isActiveWispInTx(tx.context, tx.readTxForQuery(), id);
		final deletedIssues = isWisp ? new Array<String>() : [id];
		final deletedWisps = isWisp ? [id] : new Array<String>();
		final affected = switch SqlBlockedState.affectedByDeletionInTx(tx, deletedIssues, deletedWisps) {
			case AffectedError(message):
				return Failure('affected by delete for ${id}: ${message}');
			case AffectedFound(ids):
				ids;
		};

		if (eventsJournalEnabled) {
			switch recordDependencyRemovalsForIssuesInTx(tx, [id]) {
				case Failure(message):
					return Failure('journal dependency removals for ${id}: ${message}');
				case Success(_):
			}
		}

		switch deleteIssueRowInTx(tx, id, isWisp, eventsJournalEnabled) {
			case Failure(message):
				return Failure(message);
			case Success(_):
		}

		var beforeBlocked:Null<{issues:Map<String, Bool>, wisps:Map<String, Bool>}> = null;
		if (eventsJournalEnabled)
			beforeBlocked = SqlDeleteWriter.captureBlockedSnapshotInTx(tx, affected);
		switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
			case BlockedUpdateError(message):
				return Failure('recompute is_blocked after delete for ${id}: ${message}');
			case BlockedUpdated(_):
		}
		if (beforeBlocked != null) {
			final bErr = SqlDeleteWriter.recordBlockedJournalChangesInTx(tx, beforeBlocked, affected);
			if (bErr != null)
				return Failure(bErr);
		}
		return Success(true);
	}

	/** Deletes one row from `wisps` or `issues`, journals delete, and clears cross-plane dep or lease. */
	static function deleteIssueRowInTx(tx:UnitOfWorkTx, id:String, isWisp:Bool, eventsJournalEnabled:Bool):StoreResult<Bool> {
		final table = isWisp ? "wisps" : "issues";
		final res = tx.execNative('DELETE FROM ${table} WHERE id = ?', id);
		if (res.error != null)
			return Failure('delete issue from ${table}: ${res.error.text()}');
		if (res.result != null) {
			final rowsRes = res.result.rowsAffected();
			if (rowsRes.error != null)
				return Failure('get rows affected: ${rowsRes.error.text()}');
			if (Int64.compare(nativeInt64ToHaxe(rowsRes.value), Int64.ofInt(0)) == 0)
				return Failure('not found: issue ${id}');
		}
		if (eventsJournalEnabled) {
			switch insertDeleteJournalRowInTx(tx, id) {
				case Failure(message):
					return Failure(message);
				case Success(_):
			}
		}
		if (isWisp) {
			final depRes = tx.execNative("DELETE FROM dependencies WHERE depends_on_wisp_id = ?", id);
			if (depRes.error != null)
				return Failure('delete wisp ${id} from dependencies: ${depRes.error.text()}');
		} else {
			final leaseRes = tx.execNative("DELETE FROM leases WHERE issue_id = ?", id);
			if (leaseRes.error != null)
				return Failure('delete lease for ${id}: ${leaseRes.error.text()}');
		}
		return Success(true);
	}

	/** Returns IDs from `ids` currently present in `table`, preserving caller order. */
	static function existingIdsInTableInTx(tx:UnitOfWorkTx, table:String, ids:Array<String>):StoreResult<Array<String>> {
		if (ids.length == 0)
			return Success([]);
		final exists = new Map<String, Bool>();
		var start = 0;
		while (start < ids.length) {
			final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
			final batch = ids.slice(start, end);
			final ph = placeholders(batch.length);
			final queried = tx.queryStrings('SELECT id FROM ${table} WHERE id IN (${ph})', batch);
			if (queried.error != null)
				return Failure(queried.error.text());
			final rows = queried.rows;
			while (rows.next()) {
				final id = new NullString();
				final scanErr = rows.scanNative(id);
				if (scanErr != null) {
					rows.closeNative();
					return Failure(scanErr.text());
				}
				if (id.valid)
					exists.set(id.string, true);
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
		for (id in ids)
			if (exists.exists(id))
				actual.push(id);
		return Success(actual);
	}

	/**
		Records deterministic `dep_remove` rows in `bd_events_journal` for all
		edges touching `ids`, delegating each row to
		`SqlDeleteWriter.recordDepEventJournalInTx` so surviving-issue snapshots
		and HTML-escaped `dep_json` match upstream `issueops.RecordDepEventInTx`.

		@param tx Active unit-of-work transaction.
		@param ids Issue/wisp IDs about to be deleted.
		@return `Success(true)` or `Failure`.
	**/
	static function recordDependencyRemovalsForIssuesInTx(tx:UnitOfWorkTx, ids:Array<String>):StoreResult<Bool> {
		if (ids.length == 0)
			return Success(true);
		final byKey = new Map<String, JournalDepEdge>();
		for (table in ["dependencies", "wisp_dependencies"]) {
			var start = 0;
			while (start < ids.length) {
				final end = start + DELETE_BATCH_SIZE < ids.length ? start + DELETE_BATCH_SIZE : ids.length;
				final batch = ids.slice(start, end);
				final ph = placeholders(batch.length);
				final doubled = batch.concat(batch);
				final sql = 'SELECT issue_id, ${DEP_TARGET_EXPR} AS target, type, metadata FROM ${table} '
					+ 'WHERE issue_id IN (${ph}) OR ${DEP_TARGET_EXPR} IN (${ph})';
				final queried = tx.queryStrings(sql, doubled);
				if (queried.error != null) {
					if (table == "wisp_dependencies" && isTableNotExist(queried.error))
						break;
					return Failure('journal: query dependency removals from ${table}: ${queried.error.text()}');
				}
				final rows = queried.rows;
				while (rows.next()) {
					final src = new NullString();
					final tgt = new NullString();
					final kind = new NullString();
					final meta = new NullString();
					final scanErr = rows.scanNative(src, tgt, kind, meta);
					if (scanErr != null) {
						rows.closeNative();
						return Failure('journal: scan dependency removal from ${table}: ${scanErr.text()}');
					}
					final edge:JournalDepEdge = {
						source: SqlIssueRow.value(src),
						target: SqlIssueRow.value(tgt),
						kind: SqlIssueRow.value(kind),
						metadata: SqlIssueRow.value(meta)
					};
					final key = edge.source + "\x00" + edge.target + "\x00" + edge.kind + "\x00" + edge.metadata;
					byKey.set(key, edge);
				}
				final rowErr = rows.errNative();
				final closeErr = rows.closeNative();
				if (rowErr != null)
					return Failure('journal: iterate dependency removals from ${table}: ${rowErr.text()}');
				if (closeErr != null)
					return Failure('journal: close dependency removals from ${table}: ${closeErr.text()}');
				start = end;
			}
		}

		final edges = [for (e in byKey) e];
		edges.sort((a, b) -> {
			if (a.source != b.source)
				return a.source < b.source ? -1 : 1;
			if (a.target != b.target)
				return a.target < b.target ? -1 : 1;
			if (a.kind != b.kind)
				return a.kind < b.kind ? -1 : 1;
			if (a.metadata != b.metadata)
				return a.metadata < b.metadata ? -1 : 1;
			return 0;
		});

		for (edge in edges) {
			final jErr = SqlDeleteWriter.recordDepEventJournalInTx(tx, "dep_remove", edge.source, edge.kind, edge.target, edge.metadata);
			if (jErr != null)
				return Failure(jErr);
		}
		return Success(true);
	}

	/**
		Inserts one `"delete"` row into `bd_events_journal` (`issue_json = NULL`,
		`dep_json = NULL`, `comment_json = NULL`), allocating `seq` from
		`bd_events_seq` with self-heal on duplicate/missing counter
		(`issueops.RecordDeleteInTx`).

		@param tx Active unit-of-work transaction.
		@param issueId Deleted issue or wisp ID.
		@return `Success(true)` or `Failure`.
	**/
	static function insertDeleteJournalRowInTx(tx:UnitOfWorkTx, issueId:String):StoreResult<Bool> {
		final nowText = TimePkg.now().utc().format(GO_MYSQL_DATETIME);
		final doInsert = (seq:Int64) -> {
			return tx.execNative('INSERT INTO bd_events_journal (seq, ts, op, issue_id, issue_json, dep_json, comment_json) '
				+ 'VALUES (${Int64.toStr(seq)}, ?, \'delete\', ?, NULL, NULL, NULL)',
				nowText, issueId);
		};

		var seq = switch nextEventSeqInTx(tx) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		final firstRes = doInsert(seq);
		if (firstRes.error != null) {
			if (!isDuplicateKey(firstRes.error))
				return Failure('journal: record delete for ${issueId}: ${firstRes.error.text()}');
			switch healEventSeqCounterInTx(tx) {
				case Failure(message):
					return Failure(message);
				case Success(_):
			}
			seq = switch nextEventSeqInTx(tx) {
				case Failure(message): return Failure(message);
				case Success(value): value;
			};
			final retryRes = doInsert(seq);
			if (retryRes.error != null)
				return Failure('journal: record delete for ${issueId} after seq counter heal: ${retryRes.error.text()}');
		}
		return Success(true);
	}

	/** Allocates the next monotonic journal sequence number inside `tx`. */
	static function nextEventSeqInTx(tx:UnitOfWorkTx):StoreResult<Int64> {
		final adv1 = tx.execNative("UPDATE bd_events_seq SET next_seq = next_seq + 1 WHERE id = 0");
		if (adv1.error != null)
			return Failure('journal: advance seq counter: ${adv1.error.text()}');
		var affected = Int64.ofInt(0);
		if (adv1.result != null) {
			final rowsRes = adv1.result.rowsAffected();
			if (rowsRes.error != null)
				return Failure('journal: advance seq counter: ${rowsRes.error.text()}');
			affected = nativeInt64ToHaxe(rowsRes.value);
		}
		if (Int64.compare(affected, Int64.ofInt(0)) == 0) {
			switch healEventSeqCounterInTx(tx) {
				case Failure(message):
					return Failure(message);
				case Success(_):
			}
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
			return Failure('journal: read seq counter: ${rowErr != null ? rowErr.text() : "sql: no rows in result set"}');
		}
		final val = new NullInt64();
		final scanErr = rows.scanNative(val);
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return Failure('journal: read seq counter: ${scanErr.text()}');
		if (closeErr != null)
			return Failure('journal: read seq counter: ${closeErr.text()}');
		return Success(val.valid ? nativeInt64ToHaxe(val.value) : Int64.ofInt(0));
	}

	/** Seeds and raises `bd_events_seq` to the journal high-water mark (`healEventSeqCounter`). */
	static function healEventSeqCounterInTx(tx:UnitOfWorkTx):StoreResult<Bool> {
		final seed = tx.execNative("INSERT IGNORE INTO bd_events_seq (id, next_seq) VALUES (0, 0)");
		if (seed.error != null)
			return Failure('journal: seed seq counter: ${seed.error.text()}');
		final raise = tx.execNative("UPDATE bd_events_seq SET next_seq = GREATEST(next_seq, COALESCE((SELECT MAX(seq) FROM bd_events_journal), 0)) WHERE id = 0");
		if (raise.error != null)
			return Failure('journal: raise seq counter to high-water mark: ${raise.error.text()}');
		return Success(true);
	}

	/** Queries a single string column on a read transaction. */
	static function querySingleStringColumnReadTx(context:Context, readTx:Tx, sql:String):StoreResult<Array<String>> {
		final queried = readTx.queryNativeContext(context, sql);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final values = new Array<String>();
		while (rows.next()) {
			final item = new NullString();
			final scanErr = rows.scanNative(item);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			if (item.valid)
				values.push(item.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		return Success(values);
	}

	/** Queries a single string column on a non-transactional `WriteDB` with upstream error prefixes. */
	static function querySingleStringColumnDB(context:Context, database:WriteDB, sql:String, queryLabel:String, scanLabel:String):StoreResult<Array<String>> {
		final queried = database.queryNativeContext(context, sql);
		if (queried.error != null)
			return Failure('${queryLabel}: ${queried.error.text()}');
		final rows = queried.rows;
		final values = new Array<String>();
		while (rows.next()) {
			final item = new NullString();
			final scanErr = rows.scanNative(item);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('${scanLabel}: ${scanErr.text()}');
			}
			if (item.valid)
				values.push(item.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		return Success(values);
	}

	/** Parses a scanned `created_at` text column into UTC epoch milliseconds (0 on parse failure). */
	static function parseCreatedAtMs(field:NullString):Int64 {
		if (!field.valid || field.string == "")
			return Int64.ofInt(0);
		for (layout in [GO_RFC3339_NANO, GO_RFC3339, GO_MYSQL_DATETIME_FRAC, GO_MYSQL_DATETIME]) {
			final parsed = TimePkg.parse(layout, field.string);
			if (parsed.value2 == null)
				return MaintenanceRuntime.timeToUnixMs(parsed.value1);
		}
		return Int64.ofInt(0);
	}

	/** Converts a native Go `int64` to a Haxe `haxe.Int64` without floating-point precision loss. */
	static inline function nativeInt64ToHaxe(value:go.NativeInt64):Int64 {
		return Int64.parseString(StrconvPkg.formatInt(value, 10));
	}

	/** Builds a comma-separated list of `count` SQL `?` placeholders. */
	static function placeholders(count:Int):String {
		final items = [for (_ in 0...count) "?"];
		return items.join(",");
	}

	/**
		Converts typed string arguments into `Array<go.NativeAny>` for variadic
		`database/sql` bind calls.

		@param items Typed SQL bind string values.
		@return Boxed `go.NativeAny` array in identical order.
	**/
	static function nativeStringArgs(items:Array<String>):Array<go.NativeAny> {
		return [for (item in items) go.NativeAny.ofString(item)];
	}
}
