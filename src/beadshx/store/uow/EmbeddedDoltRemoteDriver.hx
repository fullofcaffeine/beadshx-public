package beadshx.store.uow;

import beadshx.nativeextern.backoff.BackoffPkg;
import beadshx.nativeextern.backoff.ExponentialBackOff;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.Rows.ScanDestination;
import beadshx.nativeextern.doltdriver.Config;
import beadshx.nativeextern.doltdriver.Connector;
import beadshx.nativeextern.doltdriver.DoltDriverPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.remote.ConflictResolutionRules;
import beadshx.remote.ConflictResolutionRules.ConflictTableEntry;
import beadshx.remote.ConflictResolutionRules.MergeBlockersReadResult;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.ConflictResolutionRules.RowResolveOutcome;
import beadshx.remote.ConflictResolutionRules.RowResolveValidation;
import beadshx.remote.DoltRemoteRules;
import beadshx.remote.DoltRemoteRules.ConflictRow;
import beadshx.remote.DoltRemoteRules.IssuesMergeDecision;
import beadshx.remote.DoltRemoteRules.IssuesRowMergePlan;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.DoltRemoteRules.SchemaMigrationConflictDecision;
import beadshx.remote.DoltRemoteRules.SchemaMigrationHashBackfill;
import beadshx.remote.SyncLoopRules;
import beadshx.remote.SyncLoopRules.SyncConstraintViolation;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
import beadshx.remote.VcRules;
import beadshx.remote.VcRules.DiffEntry;
import beadshx.remote.VcRules.DiffIssueSnapshot;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.DoltRemoteStorePort;
import beadshx.store.DoltRemoteStorePort.DoltCommitOutcome;
import beadshx.store.DoltRemoteStorePort.DoltMergeConflictSummary;
import beadshx.store.DoltRemoteStorePort.DoltPullOutcome;
import beadshx.store.DoltRemoteStorePort.RecomputeAllBlockedOutcome;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedDatabaseName.resolveEmbeddedDatabaseName;
import beadshx.store.EmbeddedSession;
import beadshx.store.InvalidDatabaseName;
import beadshx.store.InvalidDatabaseName.InvalidDatabaseNameStep;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.SqlBlockedState;
import beadshx.store.SqlBlockedState.AffectedBlockedLookup;
import beadshx.store.SqlBlockedState.BlockedCountOutcome;
import beadshx.store.SqlBlockedState.BlockedUpdateOutcome;
import beadshx.store.StoreResult;
import beadshx.store.uow.EmbeddedWriteSession;
import beadshx.store.uow.SqlWriteBoundary.WriteConn;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import go.NativeAny;
import haxe.io.Path;

/** Internal classification of `SettleMerge` outcome on the pinned pull connection. */
private enum SettleMergeOutcome {
	SettleOk;
	SettleConflicts(conflicts:Array<DoltMergeConflictSummary>, message:String);
	SettleFailed(message:String);
}

/** Internal plan built during `TryAutoResolveMergeConflicts` all-or-nothing pre-screen. */
private enum TableResolveAction {
	ResolveTableStrategy(table:String, strategy:String, noticeKeys:Array<String>);
	ResolveSchemaMigrationsWithBackfill(backfills:Array<SchemaMigrationHashBackfill>);
	ResolveIssuesFieldMerge(plan:Array<IssuesRowMergePlan>);
	ResolveUnionTable(table:String, keyCols:Array<String>, rows:Array<ConflictRow>);
}

/** Internal outcome of `tryAutoResolveMergeConflicts`. */
private enum AutoResolveOutcome {
	AutoResolved;
	AutoDeclined;
	AutoError(message:String);
}

/** Internal outcome of `tryRepairFkCascadeViolations`. */
private enum FkRepairOutcome {
	FkRepairResult(repaired:Bool, hadViolations:Bool);
	FkRepairError(message:String);
}

/**
	CGO-backed embedded Dolt driver for `bd dolt` remote management, commit,
	push, and pull (`internal/storage/embeddeddolt/version_control.go`,
	`internal/storage/versioncontrolops/{remotes,envguards,mergesettle,automerge}.go`,
	`internal/storage/issueops/blocked_merge.go`, `beadshx-m13-04`).

	Why: Dolt version-control stored procedures (`DOLT_REMOTE`, `DOLT_COMMIT`,
	`DOLT_PUSH`, `DOLT_FETCH`, `DOLT_MERGE`, `DOLT_CONFLICTS_RESOLVE`) cannot run
	inside an explicit SQL transaction, and pull merges require session variables
	pinned to a single `*sql.Conn`. Living in `beadshx.store.uow` grants access
	to `WriteDB`, `WriteConn`, and `UnitOfWorkTx` without modifying
	`EmbeddedWritePort.hx`, `EmbeddedStorePort.hx`, or `SqlWriteBoundary.hx`.
**/
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedDoltRemoteDriver implements DoltRemoteStorePort {
	static inline final COMMIT_NAME = "beads";
	static inline final COMMIT_EMAIL = "beads@local";
	static inline final COMMIT_AUTHOR = "beads <beads@local>";
	static inline final MAX_CONNECTIONS = 2;
	static inline final DEFAULT_BRANCH = "main";
	static inline final DEFAULT_REMOTE = "origin";
	static inline final ERR_READ_ONLY = "embeddeddolt: store is read-only";
	static inline final MERGE_RECOMPUTE_SEED_CAP = 1000;
	static inline final IS_BLOCKED_RECOMPUTE_PENDING_KEY = "is_blocked_recompute_pending";

	static final installed:Bool = DoltRemoteStoreAccess.install(new EmbeddedDoltRemoteDriver());

	/** Creates the embedded Dolt remote driver instance registered at package init. */
	public function new() {}

	/** Reports `true` in CGO builds where the embedded Dolt driver is linked. */
	public function isAvailable():Bool {
		return true;
	}

	/**
		Lists configured Dolt remotes via `SELECT name, url FROM dolt_remotes`
		(`versioncontrolops.ListRemotes`).
	**/
	public function listRemotes(beadsDir:String, databaseName:String):StoreResult<Array<RemoteEntry>> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			queryRemotesOnDB(database, context);
		});
	}

	/**
		Registers a Dolt remote via `CALL DOLT_REMOTE('--', 'add', ?, ?)`
		(`EmbeddedDoltStore.AddRemote`).
	**/
	public function addRemote(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool> {
		final nameErr = DoltRemoteRules.validateRemoteName(name);
		if (nameErr != null)
			return Failure(nameErr);
		final urlErr = DoltRemoteRules.validateRemoteUrl(url);
		if (urlErr != null)
			return Failure(urlErr);

		return withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final res = database.execNativeContext(context, "CALL DOLT_REMOTE('--', 'add', ?, ?)", name, url);
			if (res.error != null)
				return Failure('add remote ${name}: ${res.error.text()}');
			Success(true);
		});
	}

	/**
		Unregisters a Dolt remote via `CALL DOLT_REMOTE('--', 'remove', ?)`
		(`versioncontrolops.RemoveRemote`), validating `name` before execution.

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param name Remote name to remove.
		@param readOnly Whether the store is read-only.
		@return `Success(true)` on removal, or an error message.
	**/
	public function removeRemote(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		final nameErr = DoltRemoteRules.validateRemoteName(name);
		if (nameErr != null)
			return Failure(nameErr);

		return withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final res = database.execNativeContext(context, "CALL DOLT_REMOTE('--', 'remove', ?)", name);
			if (res.error != null)
				return Failure('remove remote ${name}: ${res.error.text()}');
			Success(true);
		});
	}

	/**
		Reads the current HEAD commit hash via `SELECT HASHOF('HEAD')`, supporting
		lenient open (`skipSchemaCheck`) for `bd dolt commit`.
	**/
	public function currentCommit(beadsDir:String, databaseName:String, lenient:Bool):StoreResult<String> {
		return withDBConn(beadsDir, databaseName, false, false, lenient, (database, context) -> {
			queryCurrentHeadOnDB(database, context);
		});
	}

	/**
		Stages and commits all working-set changes via `CALL DOLT_COMMIT('-Am', ?)`,
		comparing pre- and post-commit HEAD hashes (`cmd/bd/dolt.go:735-755`).
	**/
	public function commitAll(beadsDir:String, databaseName:String, message:String, readOnly:Bool, lenient:Bool):StoreResult<DoltCommitOutcome> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);

		return withDBConn(beadsDir, databaseName, readOnly, true, lenient, (database, context) -> {
			final beforeHash = switch queryCurrentHeadOnDB(database, context) {
				case Success(h): h;
				case Failure(_): "";
			};
			final execRes = database.execNativeContext(context, "CALL DOLT_COMMIT('-Am', ?)", message);
			if (execRes.error != null) {
				final text = execRes.error.text();
				if (DoltRemoteRules.isNothingToCommitError(text))
					return Success({committed: false, beforeHash: beforeHash, afterHash: beforeHash});
				return Failure('dolt commit: ${text}');
			}
			final afterHash = switch queryCurrentHeadOnDB(database, context) {
				case Success(h): h;
				case Failure(_): "";
			};
			final moved = beforeHash == "" || afterHash == "" || afterHash != beforeHash;
			Success({committed: moved, beforeHash: beforeHash, afterHash: afterHash});
		});
	}

	/**
		Pushes the active branch to `remote` (or `"origin"` when empty) via
		`CALL DOLT_PUSH(..., '--', ?, ?)`, validating `targetRemote` at entry and
		wrapping execution in git hooks and trace environment guards
		(`versioncontrolops.Push` / `ForcePush`).
	**/
	public function push(beadsDir:String, databaseName:String, remote:String, force:Bool, readOnly:Bool):StoreResult<Bool> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);

		final targetRemote = goTrimSpace(remote) == "" ? DEFAULT_REMOTE : goTrimSpace(remote);
		final remoteErr = DoltRemoteRules.validateRemoteName(targetRemote);
		if (remoteErr != null)
			return Failure(remoteErr);

		return withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final branch = queryActiveBranchOnDB(database, context);
			final user = remoteAuthUser();
			final pushResult = withRemoteEnvGuards(() -> {
				final res = if (force) {
					user != "" ? database.execNativeContext(context, "CALL DOLT_PUSH('--force', '--user', ?, '--', ?, ?)", user, targetRemote,
						branch) : database.execNativeContext(context, "CALL DOLT_PUSH('--force', '--', ?, ?)", targetRemote, branch);
				} else {
					user != "" ? database.execNativeContext(context, "CALL DOLT_PUSH('--user', ?, '--', ?, ?)", user, targetRemote,
						branch) : database.execNativeContext(context, "CALL DOLT_PUSH('--', ?, ?)", targetRemote, branch);
				};
				if (res.error != null) {
					final verb = force ? "force push" : "push";
					return Failure('${verb} to ${targetRemote}/${branch}: ${res.error.text()}');
				}
				return Success(true);
			});
			pushResult;
		});
	}

	/**
		Pushes the active branch to `remote` (or `"origin"` when empty) under a
		bounded `context.WithTimeout` deadline (`cmd/bd/dolt_autopush.go:89-101,163-171`),
		validating `targetRemote` at entry and terminating flags with `'--'`.
	**/
	public function pushWithTimeout(beadsDir:String, databaseName:String, remote:String, timeoutSeconds:Float):StoreResult<Bool> {
		final targetRemote = goTrimSpace(remote) == "" ? DEFAULT_REMOTE : goTrimSpace(remote);
		final remoteErr = DoltRemoteRules.validateRemoteName(targetRemote);
		if (remoteErr != null)
			return Failure(remoteErr);

		final effectiveSecs = timeoutSeconds > 0.0 ? timeoutSeconds : 30.0;
		final timeoutMs = Math.round(effectiveSecs * 1000.0);
		final parsedDur = TimePkg.parseDuration('${timeoutMs > 0 ? timeoutMs : 1}ms');
		final timeoutDur = parsedDur.value2 == null ? parsedDur.value1 : constantDuration("30s");
		final bounded = ContextPkg.withTimeout(ContextPkg.background(), timeoutDur);
		final pushCtx = bounded.context;
		final cancel = bounded.cancel;

		return try {
			final outcome = withDBConnContext(beadsDir, databaseName, false, true, false, pushCtx, (database, context) -> {
				final branch = queryActiveBranchOnDB(database, context);
				final user = remoteAuthUser();
				withRemoteEnvGuards(() -> {
					final res = user != "" ? database.execNativeContext(context, "CALL DOLT_PUSH('--user', ?, '--', ?, ?)", user, targetRemote,
						branch) : database.execNativeContext(context, "CALL DOLT_PUSH('--', ?, ?)", targetRemote, branch);
					if (res.error != null) {
						final ctxErr = context.errNative();
						if (ctxErr != null && Errors.matches(ctxErr, ContextPkg.deadlineExceeded))
							return Failure("context deadline exceeded");
						return Failure('push to ${targetRemote}/${branch}: ${res.error.text()}');
					}
					final postCtxErr = context.errNative();
					if (postCtxErr != null && Errors.matches(postCtxErr, ContextPkg.deadlineExceeded))
						return Failure("context deadline exceeded");
					return Success(true);
				});
			});
			final expired = pushCtx.errNative() != null && Errors.matches(pushCtx.errNative(), ContextPkg.deadlineExceeded);
			cancel();
			switch outcome {
				case Failure(_) if (expired): Failure("context deadline exceeded");
				case _: outcome;
			};
		} catch (e:haxe.Exception) {
			cancel();
			throw e;
		};
	}

	/**
		Pulls commits from `remote` (or `"origin"` when empty):
		1. Validates `strategy` and `targetRemote` at entry.
		2. Commits pending local working-set changes first (GH#2474).
		3. Captures pre-merge HEAD commit hash.
		4. On a **pinned single `*sql.Conn`**, fetches `remote/<branch>` under
		   `withRemoteEnvGuards`, enables conflict/force-commit session flags,
		   merges `remote/<branch>`, runs `SettleMerge` (auto-merge + optional
		   `--strategy` + FK cascade repair + commit).
		5. Recomputes `issues.is_blocked` / `wisps.is_blocked` across merged diffs
		   and selectively commits `issues` if any `is_blocked` flag changed.
	**/
	public function pull(beadsDir:String, databaseName:String, remote:String, strategy:String, readOnly:Bool, onNotice:String->Void):DoltPullOutcome {
		if (readOnly)
			return PullFailed(ERR_READ_ONLY);

		final stratErr = DoltRemoteRules.validateConflictStrategy(strategy);
		if (stratErr != null)
			return PullFailed(stratErr);

		final targetRemote = goTrimSpace(remote) == "" ? DEFAULT_REMOTE : goTrimSpace(remote);
		final remoteErr = DoltRemoteRules.validateRemoteName(targetRemote);
		if (remoteErr != null)
			return PullFailed(remoteErr);

		// Step 1: commit pending local working-set changes before pulling (GH#2474).
		switch EmbeddedWriteSession.commitPending({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			readOnly: false
		}, "bd: pre-pull commit") {
			case UoWCommitted(_, _, _):
			case UoWFailed(failure):
				final msg = failure.formattedMessage();
				if (!DoltRemoteRules.isNothingToCommitError(msg))
					return PullFailed('pre-pull commit: ${msg}');
		}

		// Step 2 & 3: fetch, merge, and settle on ONE pinned *sql.Conn.
		var preHead = "";
		final mergeOutcome:SettleMergeOutcome = switch withDBConn(beadsDir, databaseName, false, true, false, (database, context) -> {
			final resolvedDb = resolveEmbeddedDatabaseName(beadsDir, databaseName);
			final connRes = database.connNativeContext(context);
			if (connRes.error != null || connRes.conn == null) {
				final errText = connRes.error != null ? connRes.error.text() : "nil sql.Conn";
				return Failure('acquire pinned connection for pull: ${errText}');
			}
			final conn:WriteConn = connRes.conn;

			final innerOutcome = try {
				runPinnedPull(conn, context, resolvedDb, targetRemote, strategy, onNotice, h -> preHead = h);
			} catch (e:haxe.Exception) {
				conn.closeNative();
				throw e;
			};
			conn.closeNative();
			Success(innerOutcome);
		}) {
			case Failure(msg): SettleFailed(msg);
			case Success(outcome): outcome;
		};

		switch mergeOutcome {
			case SettleConflicts(conflicts, message):
				return PullMergeConflicts(conflicts, message);
			case SettleFailed(message):
				return PullFailed(message);
			case SettleOk:
		}

		// Step 4: recompute denormalized `is_blocked` across merged diffs (bd-6dnrw.3).
		switch recomputeBlockedAfterPull(beadsDir, databaseName, preHead) {
			case Success(_):
			case Failure(err):
				markBlockedRecomputePendingBestEffort(beadsDir, databaseName, preHead);
				return PullFailed('recompute is_blocked after pull: ${err}');
		}

		return PullSucceeded;
	}

	/**
		Lists live conflicted tables via `SELECT \`table\`, num_conflicts FROM dolt_conflicts`
		(`versioncontrolops.GetConflicts`).
	**/
	public function listConflicts(beadsDir:String, databaseName:String):StoreResult<Array<DoltMergeConflictSummary>> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			getConflictsOnDB(database, context);
		});
	}

	/**
		Reads `dolt_merge_status`, `dolt_schema_conflicts`, and
		`dolt_constraint_violations` independently (`versioncontrolops.GetMergeBlockers`).
	**/
	public function getMergeBlockers(beadsDir:String, databaseName:String):StoreResult<SyncMergeBlockers> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			queryMergeBlockersOnDB(database, context);
		});
	}

	/**
		Runs the guarded full `is_blocked` recompute inside one unit-of-work
		transaction, refusing dirty `issues`/`dependencies` working-set edits with
		`RecomputeAllBlockedDirtyGraph` and selectively staging/committing `issues`
		when rows flip (`versioncontrolops.RecomputeAllBlockedOnConn`,
		`issueops.GuardBlockedRecomputeWorkingSet`).
	**/
	public function recomputeAllBlocked(beadsDir:String, databaseName:String, readOnly:Bool):RecomputeAllBlockedOutcome {
		if (readOnly)
			return RecomputeAllBlockedFailed(ERR_READ_ONLY);

		var dirtyGraphMsg:Null<String> = null;
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			readOnly: false
		}, tx -> {
			switch queryDirtyGraphTablesInTx(tx) {
				case Failure(err):
					return TxAbort(StorageError, 'check working set before is_blocked recompute: ${err}');
				case Success(dirty) if (dirty.length > 0):
					dirtyGraphMsg = SyncLoopRules.formatDirtyGraphError(dirty);
					return TxAbort(ValidationFailed, dirtyGraphMsg);
				case Success(_):
			}

			final issueIds = queryAllIdsInTx(tx, "issues", false);
			if (issueIds == null)
				return TxAbort(StorageError, "recompute all is_blocked: list issues");
			final wispIds = queryAllIdsInTx(tx, "wisps", true);
			if (wispIds == null)
				return TxAbort(StorageError, "recompute all is_blocked: list wisps");

			return switch SqlBlockedState.recomputeIsBlockedCountingInTx(tx, {issueIds: issueIds, wispIds: wispIds}) {
				case BlockedCountError(msg):
					TxAbort(StorageError, msg);
				case BlockedCountUpdated(rowsCorrected, issuesChanged):
					if (issuesChanged) {
						tx.markDirty("issues");
						TxCommit(rowsCorrected, SyncLoopRules.BLOCKED_RECOMPUTE_COMMIT_MSG);
					} else {
						TxCommit(rowsCorrected, "");
					}
			};
		});

		return switch result {
			case UoWCommitted(rowsCorrected, _, _):
				RecomputeAllBlockedOk(rowsCorrected);
			case UoWFailed(failure):
				if (dirtyGraphMsg != null) RecomputeAllBlockedDirtyGraph(dirtyGraphMsg) else RecomputeAllBlockedFailed(failure.formattedMessage());
		};
	}

	/**
		Fingerprints uncommitted working-set diffs in `issues` and `dependencies`
		(`issueops.DirtyGraphFingerprint`). Returns `""` when clean.
	**/
	public function dirtyGraphFingerprint(beadsDir:String, databaseName:String):StoreResult<String> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			final dirty = switch queryDirtyGraphTablesOnDB(database, context) {
				case Failure(err): return Failure('fingerprint dirty graph: ${err}');
				case Success(list): list;
			};
			if (dirty.length == 0)
				return Success("");

			final parts = new Array<String>();
			for (table in dirty) {
				final sig = switch dirtyGraphTableSignatureOnDB(database, context, table) {
					case Failure(err): return Failure('fingerprint dirty graph: ${table}: ${err}');
					case Success(s): s;
				};
				parts.push('${table}:${sig}');
			}
			Success(parts.join(" "));
		});
	}

	/**
		Lists all Dolt branch names ordered alphabetically
		(`versioncontrolops.ListBranches`, `internal/storage/versioncontrolops/branches.go:9-25`).
	**/
	public function listBranches(beadsDir:String, databaseName:String):StoreResult<Array<String>> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			final queried = database.queryNativeContext(context, "SELECT name FROM dolt_branches ORDER BY name");
			if (queried.error != null)
				return Failure('list branches: ${queried.error.text()}');
			final rows = queried.rows;
			final branches = new Array<String>();
			while (rows.next()) {
				final name = new NullString();
				final scanErr = rows.scanNative(name);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('scan branch: ${scanErr.text()}');
				}
				branches.push(name.valid ? name.string : "");
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('list branches: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('list branches: ${closeErr.text()}');
			Success(branches);
		});
	}

	/**
		Returns the active Dolt branch name via `SELECT active_branch()`
		(`versioncontrolops.CurrentBranch`, `internal/storage/versioncontrolops/branches.go:28-34`).
	**/
	public function currentBranch(beadsDir:String, databaseName:String):StoreResult<String> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			final queried = database.queryNativeContext(context, "SELECT active_branch()");
			if (queried.error != null)
				return Failure('get current branch: ${queried.error.text()}');
			final rows = queried.rows;
			var branch = "";
			var hasRow = false;
			if (rows.next()) {
				hasRow = true;
				final dest = new NullString();
				final scanErr = rows.scanNative(dest);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('get current branch: ${scanErr.text()}');
				}
				if (dest.valid)
					branch = dest.string;
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('get current branch: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('get current branch: ${closeErr.text()}');
			if (!hasRow)
				return Failure("get current branch: sql: no rows in result set");
			Success(branch);
		});
	}

	/**
		Creates a new Dolt branch from HEAD via `CALL DOLT_BRANCH('--', ?)`
		(`versioncontrolops.CreateBranch`, `internal/storage/versioncontrolops/branches.go:37-42`),
		validating `name` with `VcRules.validateBranchName` at entry.
	**/
	public function createBranch(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);
		final nameErr = VcRules.validateBranchName(name);
		if (nameErr != null)
			return Failure(nameErr);

		return withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final res = database.execNativeContext(context, "CALL DOLT_BRANCH('--', ?)", name);
			if (res.error != null)
				return Failure('create branch ${name}: ${res.error.text()}');
			Success(true);
		});
	}

	/**
		Queries `dolt_diff('<fromRef>', '<toRef>', 'issues')` after validating both
		refs with `VcRules.validateRef` (`internal/storage/issueops/diff.go:16-108`).
	**/
	public function diffIssues(beadsDir:String, databaseName:String, fromRef:String, toRef:String):StoreResult<Array<DiffEntry>> {
		final fromErr = VcRules.validateRef(fromRef);
		if (fromErr != null)
			return Failure('invalid fromRef: ${fromErr}');
		final toErr = VcRules.validateRef(toRef);
		if (toErr != null)
			return Failure('invalid toRef: ${toErr}');

		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			final sql = 'SELECT COALESCE(from_id, \'\') as from_id, COALESCE(to_id, \'\') as to_id, diff_type, '
				+ 'from_title, to_title, from_description, to_description, '
				+ 'from_status, to_status, from_priority, to_priority '
				+ 'FROM dolt_diff(\'${fromRef}\', \'${toRef}\', \'issues\')';
			final queried = database.queryNativeContext(context, sql);
			if (queried.error != null)
				return Failure('failed to get diff: ${queried.error.text()}');
			final rows = queried.rows;
			final entries = new Array<DiffEntry>();
			while (rows.next()) {
				final fromId = new NullString();
				final toId = new NullString();
				final diffType = new NullString();
				final fromTitle = new NullString();
				final toTitle = new NullString();
				final fromDesc = new NullString();
				final toDesc = new NullString();
				final fromStatus = new NullString();
				final toStatus = new NullString();
				final fromPriority = new NullInt64();
				final toPriority = new NullInt64();
				final scanErr = rows.scanNative(fromId, toId, diffType, fromTitle, toTitle, fromDesc, toDesc, fromStatus, toStatus, fromPriority, toPriority);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('failed to scan diff: ${scanErr.text()}');
				}
				final fromIdStr = fromId.valid ? fromId.string : "";
				final toIdStr = toId.valid ? toId.string : "";
				final diffTypeStr = diffType.valid ? diffType.string : "";
				final issueId = toIdStr != "" ? toIdStr : fromIdStr;
				final oldVal:Null<DiffIssueSnapshot> = (diffTypeStr != "added" && fromIdStr != "") ? {
					id: fromIdStr,
					title: fromTitle.valid ? fromTitle.string : "",
					description: fromDesc.valid ? fromDesc.string : "",
					status: fromStatus.valid ? fromStatus.string : "",
					priority: nullInt64ToInt(fromPriority)
				} : null;
				final newVal:Null<DiffIssueSnapshot> = (diffTypeStr != "removed" && toIdStr != "") ? {
					id: toIdStr,
					title: toTitle.valid ? toTitle.string : "",
					description: toDesc.valid ? toDesc.string : "",
					status: toStatus.valid ? toStatus.string : "",
					priority: nullInt64ToInt(toPriority)
				} : null;
				entries.push({
					issueId: issueId,
					diffType: diffTypeStr,
					oldValue: oldVal,
					newValue: newVal
				});
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('failed to get diff: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('failed to get diff: ${closeErr.text()}');
			Success(entries);
		});
	}

	/**
		Merges `branch` into the active branch without a conflict strategy
		(`EmbeddedDoltStore.Merge`, `versioncontrolops.Merge`), validating
		`branch` at entry, terminating flags with `'--'`, and recomputing
		`is_blocked` after any conflict-free merge.
	**/
	public function mergeBranch(beadsDir:String, databaseName:String, branch:String, readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);
		final branchErr = VcRules.validateBranchName(branch);
		if (branchErr != null)
			return Failure(branchErr);

		var preHead = "";
		final mergeRes = withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			preHead = switch queryCurrentHeadOnDB(database, context) {
				case Success(h): h;
				case Failure(_): "";
			};
			final res = database.execNativeContext(context, "CALL DOLT_MERGE('--author', ?, '--', ?)", COMMIT_AUTHOR, branch);
			if (res.error != null) {
				final text = res.error.text();
				switch getConflictsOnDB(database, context) {
					case Success(conflicts) if (conflicts.length > 0):
						return Success(conflicts);
					case Success(_) | Failure(_):
				}
				if (VcRules.isMergeConflictAutocommitError(text))
					return Failure(VcRules.formatMergeAutocommitConflictError(branch, text));
				return Failure('merge branch ${branch}: ${text}');
			}
			Success([]);
		});

		return switch mergeRes {
			case Failure(err):
				Failure(err);
			case Success(conflicts):
				if (conflicts.length == 0) {
					switch recomputeBlockedAfterPull(beadsDir, databaseName, preHead) {
						case Success(_):
						case Failure(rerr):
							markBlockedRecomputePendingBestEffort(beadsDir, databaseName, preHead);
							return Failure('merge succeeded but is_blocked recompute failed: ${rerr}');
					}
				}
				Success(conflicts);
		};
	}

	/**
		Merges `branch` into the active branch on a pinned single `*sql.Conn` with
		conflict-tolerant session flags (`EmbeddedDoltStore.MergeWithStrategy`,
		`versioncontrolops.MergeWithStrategy`), validating `branch` and `strategy`
		at entry, resolving every conflicted table with `strategy` (`"ours"` or
		`"theirs"`), repairing FK cascade violations, staging/committing, and
		recomputing `is_blocked`.
	**/
	public function mergeBranchWithStrategy(beadsDir:String, databaseName:String, branch:String, strategy:String,
			readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);
		final branchErr = VcRules.validateBranchName(branch);
		if (branchErr != null)
			return Failure(branchErr);

		final stratErr = VcRules.validateMergeStrategy(strategy);
		if (stratErr != null)
			return Failure(stratErr);

		var preHead = "";
		final mergeRes = withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final resolvedDb = resolveEmbeddedDatabaseName(beadsDir, databaseName);
			final connRes = database.connNativeContext(context);
			if (connRes.error != null || connRes.conn == null) {
				final errText = connRes.error != null ? connRes.error.text() : "nil sql.Conn";
				return Failure('embeddeddolt: pin connection: ${errText}');
			}
			final conn:WriteConn = connRes.conn;
			final innerRes = try {
				runPinnedMergeWithStrategy(conn, context, resolvedDb, branch, strategy, h -> preHead = h);
			} catch (e:haxe.Exception) {
				conn.closeNative();
				throw e;
			};
			conn.closeNative();
			innerRes;
		});

		return switch mergeRes {
			case Failure(err):
				Failure(err);
			case Success(conflicts):
				switch recomputeBlockedAfterPull(beadsDir, databaseName, preHead) {
					case Success(_):
					case Failure(rerr):
						markBlockedRecomputePendingBestEffort(beadsDir, databaseName, preHead);
						return Failure('merge succeeded but is_blocked recompute failed: ${rerr}');
				}
				Success(conflicts);
		};
	}

	/**
		Lists live conflicted tables from `dolt_conflicts` (sorted alphabetically)
		along with per-table identifying row keys from `dolt_conflicts_<table>`
		(`cmd/bd/conflicts.go:75-105`).
	**/
	public function listConflictTableKeys(beadsDir:String, databaseName:String):StoreResult<Array<ConflictTableEntry>> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			final tables = switch getConflictsOnDB(database, context) {
				case Failure(err): return Failure('failed to read conflicts: ${err}');
				case Success(list): list;
			};
			tables.sort((a, b) -> a.table < b.table ? -1 : a.table > b.table ? 1 : 0);

			final out = new Array<ConflictTableEntry>();
			for (t in tables) {
				final rows = switch getConflictRowsOnDB(database, context, t.table) {
					case Failure(err): return Failure('failed to read conflicts for ${t.table}: ${err}');
					case Success(list): list;
				};
				final keys = new Array<String>();
				for (r in rows) {
					if (r.key != "")
						keys.push(r.key);
				}
				final count = rows.length == 0 ? t.count : rows.length;
				out.push({
					table: t.table,
					count: count,
					keys: keys
				});
			}
			Success(out);
		});
	}

	/**
		Reads structured field-by-field live conflicted rows for `table`
		(`versioncontrolops.GetConflictRows`, `internal/storage/versioncontrolops/conflicts.go:116-147`).
	**/
	public function getConflictRows(beadsDir:String, databaseName:String, table:String):StoreResult<Array<ParsedConflictRow>> {
		final tblErr = ConflictResolutionRules.validateConflictTable(table);
		if (tblErr != null)
			return Failure(tblErr);
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			getConflictRowsOnDB(database, context, table);
		});
	}

	/**
		Reads `dolt_merge_status`, `dolt_schema_conflicts`, and
		`dolt_constraint_violations`, preserving partial results alongside any
		diagnostic error (`versioncontrolops.GetMergeBlockers`).
	**/
	public function readMergeBlockers(beadsDir:String, databaseName:String):StoreResult<MergeBlockersReadResult> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			Success(queryMergeBlockersPartialOnDB(database, context));
		});
	}

	/**
		Resolves all live conflicts in `table` wholesale via
		`CALL DOLT_CONFLICTS_RESOLVE('--ours|--theirs', '<table>')`
		(`versioncontrolops.ResolveConflicts`).
	**/
	public function resolveConflictsTable(beadsDir:String, databaseName:String, table:String, strategy:String, readOnly:Bool):StoreResult<Bool> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);
		final tblErr = ConflictResolutionRules.validateConflictTable(table);
		if (tblErr != null)
			return Failure('invalid table name: ${tblErr}');
		if (strategy != ConflictResolutionRules.STRATEGY_OURS && strategy != ConflictResolutionRules.STRATEGY_THEIRS)
			return Failure('unknown conflict resolution strategy: ${strategy}');

		return withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final flag = strategy == ConflictResolutionRules.STRATEGY_THEIRS ? "--theirs" : "--ours";
			final stmt = 'CALL DOLT_CONFLICTS_RESOLVE(\'${flag}\', \'${table}\')';
			final res = database.execNativeContext(context, stmt);
			if (res.error != null)
				return Failure('resolve conflicts: ${res.error.text()}');
			Success(true);
		});
	}

	/**
		Resolves named modify/modify rows of `table` by key on a single pinned
		`*sql.Conn` with conflict-tolerance session variables enabled, refusing
		delete/modify or missing-side rows (`versioncontrolops.ResolveConflictRows`).
	**/
	public function resolveConflictRows(beadsDir:String, databaseName:String, table:String, keys:Array<String>, strategy:String,
			readOnly:Bool):RowResolveOutcome {
		if (readOnly)
			return RowResolveFailed(0, ERR_READ_ONLY);
		final tblErr = ConflictResolutionRules.validateConflictTable(table);
		if (tblErr != null)
			return RowResolveFailed(0, tblErr);
		final stratErr = ConflictResolutionRules.validateConflictStrategyStrict(strategy);
		if (stratErr != null)
			return RowResolveFailed(0, stratErr);
		final keyCol = ConflictResolutionRules.rowKeyColumn(table);
		if (keyCol == null)
			return RowResolveFailed(0, 'per-row conflict resolution is not supported for table ${table}; resolve the whole table instead');
		if (keys.length == 0)
			return RowResolveSucceeded(0);

		final outcome = withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final resolvedDb = resolveEmbeddedDatabaseName(beadsDir, databaseName);
			final connRes = database.connNativeContext(context);
			if (connRes.error != null || connRes.conn == null) {
				final errText = connRes.error != null ? connRes.error.text() : "nil sql.Conn";
				return Failure('embeddeddolt: pin connection: ${errText}');
			}
			final conn:WriteConn = connRes.conn;
			final inner = try {
				runPinnedResolveConflictRows(conn, context, resolvedDb, table, keyCol, keys, strategy);
			} catch (e:haxe.Exception) {
				conn.closeNative();
				throw e;
			};
			conn.closeNative();
			Success(inner);
		});

		return switch outcome {
			case Failure(err): RowResolveFailed(0, err);
			case Success(res): res;
		};
	}

	/**
		Concludes a resolved merge with `CALL DOLT_COMMIT('-Am', ?)` (`tolerateEmpty=false`),
		recomputes `is_blocked` from `preHead`, and verifies `dolt_merge_status.is_merging`
		is false (`EmbeddedDoltStore.CommitMergeResolution` + `commitMergeResolution`,
		`cmd/bd/conflicts.go:380-403`).
	**/
	public function commitMergeResolution(beadsDir:String, databaseName:String, message:String, preHead:String, readOnly:Bool):StoreResult<Bool> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);

		final committed = withDBConn(beadsDir, databaseName, readOnly, true, false, (database, context) -> {
			final execRes = database.execNativeContext(context, "CALL DOLT_COMMIT('-Am', ?)", message);
			if (execRes.error != null)
				return Failure('commit failed: dolt commit: ${execRes.error.text()}');
			Success(true);
		});
		switch committed {
			case Failure(err):
				return Failure(err);
			case Success(_):
		}

		switch recomputeBlockedAfterPull(beadsDir, databaseName, preHead) {
			case Success(_):
			case Failure(rerr):
				markBlockedRecomputePendingBestEffort(beadsDir, databaseName, preHead);
				return Failure('is_blocked recompute failed: ${rerr}');
		}

		switch readMergeBlockers(beadsDir, databaseName) {
			case Success(after) if (after.error == null && after.blockers.merging):
				return Failure("commit did not conclude the merge: dolt still reports a merge in progress; conclude it with `bd dolt commit`");
			case Success(_) | Failure(_):
		}

		return Success(true);
	}

	/**
		Reports whether the working set has committable uncommitted changes,
		excluding `dolt_ignore`'d tables (`PendingChangeDetector.HasCommittablePending`,
		`internal/storage/dolt/store.go:3198-3211`).
	**/
	public function hasCommittablePending(beadsDir:String, databaseName:String):StoreResult<Bool> {
		return withDBConn(beadsDir, databaseName, false, false, false, (database, context) -> {
			final sql = "SELECT COUNT(*) FROM dolt_status s " + "WHERE NOT EXISTS (" + "SELECT 1 FROM dolt_ignore di " + "WHERE di.ignored = 1 "
				+ "AND s.table_name LIKE di.pattern" + ")";
			var queried = database.queryNativeContext(context, sql);
			if (queried.error != null && isMissingSystemTableError(queried.error))
				queried = database.queryNativeContext(context, "SELECT COUNT(*) FROM dolt_status");
			if (queried.error != null)
				return Failure('failed to check status: ${queried.error.text()}');
			final rows = queried.rows;
			var count = 0;
			if (rows.next()) {
				final n = new NullInt64();
				final scanErr = rows.scanNative(n);
				if (scanErr != null) {
					rows.closeNative();
					return Failure('failed to check status: ${scanErr.text()}');
				}
				count = nullInt64ToInt(n);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return Failure('failed to check status: ${rowErr.text()}');
			if (closeErr != null)
				return Failure('failed to check status: ${closeErr.text()}');
			Success(count > 0);
		});
	}

	// =========================================================================
	// Pinned-connection Fetch, Merge & SettleMerge (`versioncontrolops`)
	// =========================================================================

	static function runPinnedMergeWithStrategy(conn:WriteConn, context:Context, resolvedDb:String, branch:String, strategy:String,
			setPreHead:String->Void):StoreResult<Array<DoltMergeConflictSummary>> {
		final trimmedDb = goTrimSpace(resolvedDb);
		if (trimmedDb != "") {
			if (!isEmbeddedDatabaseIdentifier(trimmedDb))
				return Failure(InvalidDatabaseName.error(resolvedDb, OpenSqlName));
			final used = conn.execNativeContext(context, 'USE `$trimmedDb`');
			if (used.error != null)
				return Failure('select database on pinned merge connection: ${used.error.text()}');
		}

		setPreHead(queryCurrentHeadOnConn(conn, context));
		final preMergeClean = workingSetCleanOnConn(conn, context);

		final allowRes = conn.execNativeContext(context, "SET @@dolt_allow_commit_conflicts = 1");
		if (allowRes.error != null)
			return Failure('set dolt_allow_commit_conflicts: ${allowRes.error.text()}');

		final forceRes = conn.execNativeContext(context, "SET @@dolt_force_transaction_commit = 1");
		if (forceRes.error != null)
			return Failure('set dolt_force_transaction_commit: ${forceRes.error.text()}');

		final mergeRes = conn.execNativeContext(context, "CALL DOLT_MERGE('--author', ?, '--', ?)", COMMIT_AUTHOR, branch);
		var mergeErr:Null<String> = null;
		if (mergeRes.error != null) {
			final text = mergeRes.error.text();
			if (!DoltRemoteRules.isUpToDateMergeError(text))
				mergeErr = text;
		}

		final conflicts = switch getConflictsOnConn(conn, context) {
			case Failure(cErr):
				abortMergeOnConn(conn, context, preMergeClean);
				if (mergeErr != null)
					return Failure('merge branch ${branch}: ${mergeErr}');
				return Failure('check merge conflicts for branch ${branch}: ${cErr}');
			case Success(list):
				list;
		};

		if (conflicts.length == 0) {
			if (mergeErr != null) {
				abortMergeOnConn(conn, context, preMergeClean);
				return Failure('merge branch ${branch}: ${mergeErr}');
			}
			return Success([]);
		}

		final dirtyTables = new Array<String>();
		final seenTables = new Map<String, Bool>();
		for (c in conflicts) {
			final table = c.table == "" ? "issues" : c.table;
			final resolveErr = resolveConflictsWithStrategyOnConn(conn, context, table, strategy);
			if (resolveErr != null) {
				abortMergeOnConn(conn, context, preMergeClean);
				return Failure('resolve ${table} conflicts: ${resolveErr}');
			}
			if (!seenTables.exists(table)) {
				seenTables.set(table, true);
				dirtyTables.push(table);
			}
		}

		switch tryRepairFkCascadeViolationsOnConn(conn, context) {
			case FkRepairError(violErr):
				abortMergeOnConn(conn, context, preMergeClean);
				return Failure(violErr);
			case FkRepairResult(repaired, had) if (had && !repaired):
				abortMergeOnConn(conn, context, preMergeClean);
				return
					Failure('conflicts resolved with \'${strategy}\' strategy but merge left constraint violations bd cannot auto-repair; inspect dolt_constraint_violations and resolve before retrying');
			case FkRepairResult(_, _):
		}

		for (table in dirtyTables) {
			final addRes = conn.execNativeContext(context, "CALL DOLT_ADD(?)", table);
			if (addRes.error != null) {
				abortMergeOnConn(conn, context, preMergeClean);
				return Failure('conflicts resolved but commit failed: dolt add ${table}: ${addRes.error.text()}');
			}
		}

		final commitMsg = 'Resolve merge conflicts from ${branch} using ${strategy} strategy';
		final commitRes = conn.execNativeContext(context, "CALL DOLT_COMMIT('-m', ?, '--author', ?)", commitMsg, COMMIT_AUTHOR);
		if (commitRes.error != null) {
			final commitErrText = commitRes.error.text();
			if (!DoltRemoteRules.isNothingToCommitError(commitErrText)) {
				abortMergeOnConn(conn, context, preMergeClean);
				return Failure('conflicts resolved but commit failed: dolt commit: ${commitErrText}');
			}
		}

		return Success(conflicts);
	}

	static function nullInt64ToInt(value:NullInt64):Int {
		if (!value.valid)
			return 0;
		final parsed = Std.parseInt(StrconvPkg.formatInt(value.value, 10));
		return parsed != null ? parsed : 0;
	}

	static function runPinnedPull(conn:WriteConn, context:Context, resolvedDb:String, remote:String, strategy:String, onNotice:String->Void,
			setPreHead:String->Void):SettleMergeOutcome {
		final trimmedDb = goTrimSpace(resolvedDb);
		if (trimmedDb != "") {
			if (!isEmbeddedDatabaseIdentifier(trimmedDb))
				return SettleFailed(InvalidDatabaseName.error(resolvedDb, OpenSqlName));
			final used = conn.execNativeContext(context, 'USE `$trimmedDb`');
			if (used.error != null)
				return SettleFailed('select database on pinned pull connection: ${used.error.text()}');
		}

		final headHash = queryCurrentHeadOnConn(conn, context);
		setPreHead(headHash);

		final branch = queryActiveBranchOnConn(conn, context);
		final user = remoteAuthUser();

		// Fetch remote branch under remote environment guards.
		final fetchErr:Null<String> = withRemoteEnvGuards(() -> {
			final res = user != "" ? conn.execNativeContext(context, "CALL DOLT_FETCH('--user', ?, '--', ?, ?)", user, remote,
				branch) : conn.execNativeContext(context, "CALL DOLT_FETCH('--', ?, ?)", remote, branch);
			if (res.error != null)
				return 'fetch from ${remote}/${branch}: ${res.error.text()}';
			return null;
		});
		if (fetchErr != null)
			return SettleFailed(fetchErr);

		final preMergeClean = workingSetCleanOnConn(conn, context);

		final allowRes = conn.execNativeContext(context, "SET @@dolt_allow_commit_conflicts = 1");
		if (allowRes.error != null)
			return SettleFailed('set dolt_allow_commit_conflicts: ${allowRes.error.text()}');

		final forceRes = conn.execNativeContext(context, "SET @@dolt_force_transaction_commit = 1");
		if (forceRes.error != null)
			return SettleFailed('set dolt_force_transaction_commit: ${forceRes.error.text()}');

		final trackingRef = remote + "/" + branch;
		final mergeRes = conn.execNativeContext(context, "CALL DOLT_MERGE('--', ?)", trackingRef);
		var mergeErr:Null<String> = null;
		if (mergeRes.error != null) {
			final text = mergeRes.error.text();
			if (!DoltRemoteRules.isUpToDateMergeError(text))
				mergeErr = text;
		}

		return switch settleMergeOnConn(conn, context, mergeErr, preMergeClean, strategy, onNotice) {
			case SettleOk: SettleOk;
			case SettleConflicts(conflicts, message): SettleConflicts(conflicts, 'merge ${trackingRef}: ${message}');
			case SettleFailed(message): SettleFailed('merge ${trackingRef}: ${message}');
		};
	}

	static function settleMergeOnConn(conn:WriteConn, context:Context, mergeErr:Null<String>, preMergeClean:Bool, strategy:String,
			onNotice:String->Void):SettleMergeOutcome {
		var resolved = false;
		switch tryAutoResolveMergeConflicts(conn, context, onNotice) {
			case AutoResolved:
				resolved = true;
			case AutoDeclined:
				resolved = false;
			case AutoError(resolveErr):
				abortMergeOnConn(conn, context, preMergeClean);
				return SettleFailed(mergeErr != null ? mergeErr : resolveErr);
		}

		var strategyResolved = false;
		if (!resolved) {
			switch getConflictsOnConn(conn, context) {
				case Success(conflicts) if (conflicts.length > 0):
					if (strategy == "") {
						abortMergeOnConn(conn, context, preMergeClean);
						final tables = [for (c in conflicts) c.table];
						final msg = 'merge conflicts in ${tables.join(", ")} require operator resolution; merge aborted and working set restored';
						return SettleConflicts(conflicts, msg);
					}
					for (c in conflicts) {
						final table = c.table == "" ? "issues" : c.table;
						final resolveErr = resolveConflictsWithStrategyOnConn(conn, context, table, strategy);
						if (resolveErr != null) {
							abortMergeOnConn(conn, context, preMergeClean);
							return SettleFailed('resolve ${table} conflicts with \'${strategy}\' strategy: ${resolveErr}');
						}
						final addRes = conn.execNativeContext(context, "CALL DOLT_ADD(?)", table);
						if (addRes.error != null) {
							abortMergeOnConn(conn, context, preMergeClean);
							return SettleFailed('stage resolved ${table}: ${addRes.error.text()}');
						}
					}
					strategyResolved = true;
				case Success(_) | Failure(_):
			}
		}

		var repairedViol = false;
		var hadViol = false;
		switch tryRepairFkCascadeViolationsOnConn(conn, context, onNotice) {
			case FkRepairResult(repaired, had):
				repairedViol = repaired;
				hadViol = had;
			case FkRepairError(violErr):
				abortMergeOnConn(conn, context, preMergeClean);
				return SettleFailed(mergeErr != null ? mergeErr : violErr);
		}
		if (hadViol && !repairedViol) {
			abortMergeOnConn(conn, context, preMergeClean);
			return SettleFailed(mergeErr != null ? mergeErr : "merge produced unrepaired constraint violations; merge aborted");
		}

		if (resolved || strategyResolved || repairedViol) {
			final commitMsg = if (strategyResolved) {
				'Resolve merge conflicts using \'${strategy}\' strategy';
			} else if (resolved) {
				"auto-resolve merge conflicts: metadata, dependencies, schema_migrations, config, issues (field-level three-way merge), labels/comments/events (union)";
			} else {
				"Merge remote changes (repaired FK cascade violations)";
			};
			final commitRes = conn.execAnyContext(context, "CALL DOLT_COMMIT('-m', ?)", NativeAny.ofString(commitMsg));
			if (commitRes.error != null) {
				final commitErrText = commitRes.error.text();
				if (!DoltRemoteRules.isNothingToCommitError(commitErrText)) {
					abortMergeOnConn(conn, context, preMergeClean);
					return SettleFailed('commit resolved merge: ${commitErrText}');
				}
			}
			return SettleOk;
		}

		if (mergeErr != null) {
			abortMergeOnConn(conn, context, preMergeClean);
			return SettleFailed(mergeErr);
		}
		return SettleOk;
	}

	/**
		All-or-nothing auto-resolver matching `TryAutoResolveMergeConflicts`
		(`versioncontrolops/mergesettle.go` + `automerge.go`):
		pre-screens EVERY conflicted table before applying ANY write so a decline
		leaves `dolt_conflicts` completely untouched for reporting or `--strategy`.
	**/
	static function tryAutoResolveMergeConflicts(conn:WriteConn, context:Context, onNotice:String->Void):AutoResolveOutcome {
		final conflicts = switch getConflictsOnConn(conn, context) {
			case Failure(err): return AutoError(err);
			case Success(list): list;
		};
		if (conflicts.length == 0)
			return AutoDeclined;

		final actions = new Array<TableResolveAction>();
		for (c in conflicts) {
			final table = c.table;
			if (!DoltRemoteRules.isValidSqlIdentifier(table))
				return AutoDeclined;

			switch table {
				case "metadata":
					actions.push(ResolveTableStrategy("metadata", "theirs", []));
				case "dependencies":
					final rows = switch loadConflictRowsOnConn(conn, context, "dependencies") {
						case Failure(err): return AutoError(err);
						case Success(r): r;
					};
					for (row in rows) {
						if (!DoltRemoteRules.dependencyConflictIsAuditOnly(row))
							return AutoDeclined;
					}
					actions.push(ResolveTableStrategy("dependencies", "theirs", []));
				case "schema_migrations":
					final rows = switch loadConflictRowsOnConn(conn, context, "schema_migrations") {
						case Failure(err): return AutoError(err);
						case Success(r): r;
					};
					switch DoltRemoteRules.evaluateSchemaMigrationConflicts(rows) {
						case MigrationResolveOurs:
							actions.push(ResolveTableStrategy("schema_migrations", "ours", []));
						case MigrationResolveOursWithBackfill(backfills):
							actions.push(ResolveSchemaMigrationsWithBackfill(backfills));
						case MigrationResolveTheirs:
							actions.push(ResolveTableStrategy("schema_migrations", "theirs", []));
						case MigrationDecline:
							return AutoDeclined;
					}
				case "config":
					final rows = switch loadConflictRowsOnConn(conn, context, "config") {
						case Failure(err): return AutoError(err);
						case Success(r): r;
					};
					final keys = new Array<String>();
					for (row in rows) {
						if (!DoltRemoteRules.configConflictIsMemoryConvergent(row))
							return AutoDeclined;
						final ourK = DoltRemoteRules.conflictRowValue(row, "our", "key").value;
						final theirK = DoltRemoteRules.conflictRowValue(row, "their", "key").value;
						final k = ourK != null ? ourK : theirK;
						if (k != null)
							keys.push(k);
					}
					actions.push(ResolveTableStrategy("config", "theirs", keys));
				case "issues":
					final rows = switch loadConflictRowsOnConn(conn, context, "issues") {
						case Failure(err): return AutoError(err);
						case Success(r): r;
					};
					final dup = DoltRemoteRules.duplicateConflictKey(["id"], rows);
					if (dup != null) {
						onNotice('Notice: not auto-merging issues; several live conflict rows share the key ${dup}, which must be resolved by hand\n');
						return AutoDeclined;
					}
					final plans = new Array<IssuesRowMergePlan>();
					for (row in rows) {
						switch DoltRemoteRules.mergeIssuesConflictRow(row) {
							case IssuesMergeApproved(plan):
								plans.push(plan);
							case IssuesMergeDeclined:
								return AutoDeclined;
						}
					}
					actions.push(ResolveIssuesFieldMerge(plans));
				case "labels" | "comments" | "events":
					final keyCols = DoltRemoteRules.unionKeyColumns(table);
					if (keyCols == null)
						return AutoDeclined;
					final rows = switch loadConflictRowsOnConn(conn, context, table) {
						case Failure(err): return AutoError(err);
						case Success(r): r;
					};
					final dup = DoltRemoteRules.duplicateConflictKey(keyCols, rows);
					if (dup != null) {
						onNotice('Notice: not auto-merging ${table}; several live conflict rows share the key ${dup}, which must be resolved by hand\n');
						return AutoDeclined;
					}
					for (row in rows) {
						if (!DoltRemoteRules.unionConflictRowIsSafe(table, row))
							return AutoDeclined;
					}
					actions.push(ResolveUnionTable(table, keyCols, rows));
				case _:
					return AutoDeclined;
			}
		}

		// Every conflicted table passed pre-screening — apply all resolution actions.
		for (action in actions) {
			switch action {
				case ResolveTableStrategy(table, strategy, noticeKeys):
					if (table == "config" && noticeKeys.length > 0)
						onNotice('Notice: auto-resolved ${noticeKeys.length} memory config conflict(s) with the remote value (--${strategy}); local edits to ${noticeKeys.join(", ")} were superseded\n');
					final resolveErr = resolveConflictsWithStrategyOnConn(conn, context, table, strategy);
					if (resolveErr != null)
						return AutoError('auto-resolve ${table}: ${resolveErr}');
					final addRes = conn.execAnyContext(context, "CALL DOLT_ADD(?)", NativeAny.ofString(table));
					if (addRes.error != null)
						return AutoError('stage auto-resolved ${table}: ${addRes.error.text()}');
				case ResolveSchemaMigrationsWithBackfill(backfills):
					for (bf in backfills) {
						final parsedVer = StrconvPkg.parseInt(bf.version, 10, 64);
						final verArg:NativeAny = parsedVer.value2 == null ? ofInt64(parsedVer.value1) : NativeAny.ofString(bf.version);
						final upRes = conn.execAnyContext(context, "UPDATE `schema_migrations` SET `content_hash` = ? WHERE `version` = ?",
							NativeAny.ofString(bf.contentHash), verArg);
						if (upRes.error != null)
							return AutoError('backfill content_hash for migration ${bf.version}: ${upRes.error.text()}');
					}
					final resolveErr = resolveConflictsWithStrategyOnConn(conn, context, "schema_migrations", "ours");
					if (resolveErr != null)
						return AutoError('auto-resolve schema_migrations: ${resolveErr}');
					final addRes = conn.execAnyContext(context, "CALL DOLT_ADD(?)", NativeAny.ofString("schema_migrations"));
					if (addRes.error != null)
						return AutoError('stage auto-resolved schema_migrations: ${addRes.error.text()}');
				case ResolveIssuesFieldMerge(plans):
					final applyErr = applyIssuesFieldMergeOnConn(conn, context, plans, onNotice);
					if (applyErr != null)
						return AutoError(applyErr);
					final addRes = conn.execAnyContext(context, "CALL DOLT_ADD(?)", NativeAny.ofString("issues"));
					if (addRes.error != null)
						return AutoError('stage auto-merged issues: ${addRes.error.text()}');
				case ResolveUnionTable(table, keyCols, rows):
					final applyErr = applyUnionConflictDeletesOnConn(conn, context, table, keyCols, rows);
					if (applyErr != null)
						return AutoError(applyErr);
					final addRes = conn.execAnyContext(context, "CALL DOLT_ADD(?)", NativeAny.ofString(table));
					if (addRes.error != null)
						return AutoError('stage auto-merged ${table}: ${addRes.error.text()}');
			}
		}

		return AutoResolved;
	}

	static function applyIssuesFieldMergeOnConn(conn:WriteConn, context:Context, plans:Array<IssuesRowMergePlan>, onNotice:String->Void):Null<String> {
		for (m in plans) {
			if (m.lww.length > 0) {
				onNotice('Notice: auto-merged issue ${m.ourKey}; ${m.lww.join(", ")} settled last-write-wins (the older side\'s edit was superseded)\n');
			}
			if (m.columns.length > 0) {
				final sets = new Array<String>();
				final args = new Array<NativeAny>();
				for (i in 0...m.columns.length) {
					final col = m.columns[i];
					if (!DoltRemoteRules.isValidSqlIdentifier(col))
						return 'refusing to write unexpected column "${col}" of issues';
					sets.push('`$col` = ?');
					final v = m.values[i];
					if (v == null)
						args.push(NativeAny.nil());
					else
						args.push(NativeAny.ofString(v));
				}
				if (m.needsRowLockRefresh) {
					sets.push("`row_lock` = ?");
					args.push(ofInt64(freshRowLockDistinctFrom(m.ourRowLock, m.theirRowLock)));
				}
				args.push(NativeAny.ofString(m.ourKey));
				final stmt = 'UPDATE `issues` SET ${sets.join(", ")} WHERE `id` = ?';
				final execRes = conn.execAnyContext(context, stmt, ...args);
				if (execRes.error != null)
					return 'apply merged values for issue ${m.ourKey}: ${execRes.error.text()}';
			}
			final delRes = conn.execAnyContext(context, "DELETE FROM `dolt_conflicts_issues` WHERE `our_id` = ?", NativeAny.ofString(m.ourKey));
			if (delRes.error != null)
				return 'clear conflict row for issue ${m.ourKey}: ${delRes.error.text()}';
		}
		return null;
	}

	static function applyUnionConflictDeletesOnConn(conn:WriteConn, context:Context, table:String, keyCols:Array<String>,
			rows:Array<ConflictRow>):Null<String> {
		if (!DoltRemoteRules.isValidSqlIdentifier(table))
			return 'invalid conflict table: ${table}';
		final whereParts = new Array<String>();
		for (k in keyCols) {
			if (!DoltRemoteRules.isValidSqlIdentifier(k))
				return 'invalid key column: ${k}';
			whereParts.push('`our_${k}` = ?');
		}
		final delSql = 'DELETE FROM `dolt_conflicts_${table}` WHERE ${whereParts.join(" AND ")}';
		for (row in rows) {
			final args = new Array<NativeAny>();
			for (k in keyCols) {
				final v = DoltRemoteRules.conflictRowValue(row, "our", k).value;
				if (v == null)
					return 'missing key column ${k} in union conflict row for ${table}';
				args.push(NativeAny.ofString(v));
			}
			final res = conn.execAnyContext(context, delSql, ...args);
			if (res.error != null)
				return 'clear union conflict row in ${table}: ${res.error.text()}';
		}
		return null;
	}

	/**
		Repairs foreign-key cascade violations left by a merge when child rows
		reference issues deleted on the remote side (`TryRepairFKCascadeViolations`,
		`versioncontrolops/mergesettle.go:806-887`).

		Pre-screens EVERY violating table (`WHERE num_violations > 0`) before
		mutating ANY table, covers all 7 upstream FK child tables (`dependencies`,
		`labels`, `comments`, `events`, `issue_snapshots`, `compaction_snapshots`,
		`child_counters`), and re-queries `dolt_constraint_violations` after
		repair to confirm zero remaining violations.
	**/
	static function tryRepairFkCascadeViolationsOnConn(conn:WriteConn, context:Context, ?onNotice:Null<String->Void>):FkRepairOutcome {
		final tables = switch queryConstraintViolationTablesOnConn(conn, context) {
			case Failure(err):
				return FkRepairError(err);
			case Success(list):
				list;
		};

		if (tables.length == 0)
			return FkRepairResult(false, false);

		// Pass 1: validate EVERY violating table before touching any table.
		for (table in tables) {
			if (!DoltRemoteRules.isValidSqlIdentifier(table) || fkCascadeRepairDeleteSql(table) == "")
				return FkRepairResult(false, true);

			final vQuery = conn.queryNativeContext(context, 'SELECT violation_type, CAST(violation_info AS CHAR) FROM `dolt_constraint_violations_${table}`');
			if (vQuery.error != null)
				return FkRepairError('inspect constraint violations for ${table}: ${vQuery.error.text()}');
			final vRows = vQuery.rows;
			var allRepairable = true;
			while (vRows.next()) {
				final vType = new NullString();
				final vInfo = new NullString();
				final scanErr = vRows.scanNative(vType, vInfo);
				if (scanErr != null) {
					vRows.closeNative();
					return FkRepairError('scan constraint violation for ${table}: ${scanErr.text()}');
				}
				if (!vType.valid || !vInfo.valid || !DoltRemoteRules.isRepairableIssueFkViolation(vType.string, vInfo.string)) {
					allRepairable = false;
					break;
				}
			}
			final vRowErr = vRows.errNative();
			final vCloseErr = vRows.closeNative();
			if (vRowErr != null)
				return FkRepairError('iterate constraint violations for ${table}: ${vRowErr.text()}');
			if (vCloseErr != null)
				return FkRepairError('close constraint violations for ${table}: ${vCloseErr.text()}');
			if (!allRepairable)
				return FkRepairResult(false, true);
		}

		// Pass 2: delete orphaned child rows, clear violation markers, and stage each table.
		for (table in tables) {
			final delOrphanSql = fkCascadeRepairDeleteSql(table);
			final delRes = conn.execNativeContext(context, delOrphanSql);
			if (delRes.error != null)
				return FkRepairError('delete orphaned rows in ${table}: ${delRes.error.text()}');
			if (onNotice != null && delRes.result != null) {
				final ra = delRes.result.rowsAffected();
				if (ra.error == null) {
					final countText = StrconvPkg.formatInt(ra.value, 10);
					if (countText != "0")
						onNotice('Notice: repaired ${countText} orphaned ${table} row(s) after remote issue deletion\n');
				}
			}

			final clearRes = conn.execNativeContext(context, 'DELETE FROM `dolt_constraint_violations_${table}`');
			if (clearRes.error != null)
				return FkRepairError('clear constraint violations for ${table}: ${clearRes.error.text()}');

			final addRes = conn.execAnyContext(context, "CALL DOLT_ADD(?)", NativeAny.ofString(table));
			if (addRes.error != null)
				return FkRepairError('stage repaired ${table}: ${addRes.error.text()}');
		}

		// Pass 3: confirm zero residual constraint violations remain.
		switch queryConstraintViolationTablesOnConn(conn, context) {
			case Failure(err):
				return FkRepairError(err);
			case Success(remaining) if (remaining.length > 0):
				return FkRepairResult(false, true);
			case Success(_):
		}
		return FkRepairResult(true, true);
	}

	/**
		Lists tables with `num_violations > 0` in `dolt_constraint_violations`
		on a pinned connection (`constraintViolationTables`, `mergesettle.go:891-907`).
	**/
	static function queryConstraintViolationTablesOnConn(conn:WriteConn, context:Context):StoreResult<Array<String>> {
		final queried = conn.queryNativeContext(context, "SELECT `table` FROM dolt_constraint_violations WHERE num_violations > 0");
		if (queried.error != null) {
			if (isTableNotExist(queried.error))
				return Success([]);
			return Failure('query dolt_constraint_violations: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final tables = new Array<String>();
		while (rows.next()) {
			final tbl = new NullString();
			final scanErr = rows.scanNative(tbl);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan dolt_constraint_violations: ${scanErr.text()}');
			}
			if (tbl.valid && tbl.string != "")
				tables.push(tbl.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate dolt_constraint_violations: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close dolt_constraint_violations: ${closeErr.text()}');
		return Success(tables);
	}

	/**
		Returns the orphan-cleanup `DELETE` statement for one of the 7 upstream
		synced child tables holding a foreign key to `issues(id)`
		(`fkCascadeRepairDeletes`, `mergesettle.go:806-816`), or `""` for any
		other table.
	**/
	static function fkCascadeRepairDeleteSql(table:String):String {
		return switch table {
			case "dependencies":
				"DELETE FROM `dependencies` WHERE issue_id NOT IN (SELECT id FROM issues) " +
				"OR (depends_on_issue_id IS NOT NULL AND depends_on_issue_id NOT IN (SELECT id FROM issues))";
			case "labels":
				"DELETE FROM `labels` WHERE issue_id NOT IN (SELECT id FROM issues)";
			case "comments":
				"DELETE FROM `comments` WHERE issue_id NOT IN (SELECT id FROM issues)";
			case "events":
				"DELETE FROM `events` WHERE issue_id NOT IN (SELECT id FROM issues)";
			case "issue_snapshots":
				"DELETE FROM `issue_snapshots` WHERE issue_id NOT IN (SELECT id FROM issues)";
			case "compaction_snapshots":
				"DELETE FROM `compaction_snapshots` WHERE issue_id NOT IN (SELECT id FROM issues)";
			case "child_counters":
				"DELETE FROM `child_counters` WHERE parent_id NOT IN (SELECT id FROM issues)";
			case _:
				"";
		};
	}

	static function abortMergeOnConn(conn:WriteConn, context:Context, preMergeClean:Bool):Void {
		final abortRes = conn.execNativeContext(context, "CALL DOLT_MERGE('--abort')");
		if (abortRes.error != null && preMergeClean)
			conn.execNativeContext(context, "CALL DOLT_RESET('--hard')");
	}

	static function resolveConflictsWithStrategyOnConn(conn:WriteConn, context:Context, table:String, strategy:String):Null<String> {
		if (!DoltRemoteRules.isValidSqlIdentifier(table))
			return 'invalid conflict table: ${table}';
		final flag = strategy == "theirs" ? "--theirs" : "--ours";
		final res = conn.execNativeContext(context, "CALL DOLT_CONFLICTS_RESOLVE(?, ?)", flag, table);
		if (res.error != null)
			return res.error.text();
		return null;
	}

	static function loadConflictRowsOnConn(conn:WriteConn, context:Context, table:String):StoreResult<Array<ConflictRow>> {
		if (!DoltRemoteRules.isValidSqlIdentifier(table))
			return Failure('invalid conflict table: ${table}');
		final queried = conn.queryNativeContext(context, 'SELECT * FROM `dolt_conflicts_${table}`');
		if (queried.error != null)
			return Failure('query conflicts for table ${table}: ${queried.error.text()}');
		final rows = queried.rows;
		final colsRes = rows.columnsNative();
		if (colsRes.error != null) {
			rows.closeNative();
			return Failure('conflict columns for table ${table}: ${colsRes.error.text()}');
		}
		final cols = new Array<String>();
		final colCount = colsRes.columns.length;
		for (i in 0...colCount)
			cols.push(colsRes.columns[i]);

		final out = new Array<ConflictRow>();
		while (rows.next()) {
			final holders = [for (_ in 0...colCount) new NullString()];
			final dests:Array<ScanDestination> = [for (h in holders) h];
			final scanErr = rows.scanTyped(...dests);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan conflict row for table ${table}: ${scanErr.text()}');
			}
			final vals = new Array<Null<String>>();
			for (h in holders) {
				var cell:Null<String> = null;
				if (h.valid)
					cell = h.string;
				vals.push(cell);
			}
			out.push({cols: cols, vals: vals});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate conflicts for table ${table}: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close conflicts for table ${table}: ${closeErr.text()}');
		return Success(out);
	}

	static function getConflictsOnConn(conn:WriteConn, context:Context):StoreResult<Array<DoltMergeConflictSummary>> {
		final queried = conn.queryNativeContext(context, "SELECT `table`, num_conflicts FROM dolt_conflicts");
		if (queried.error != null) {
			if (isMissingSystemTableError(queried.error))
				return Success([]);
			return Failure('query dolt_conflicts: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final list = new Array<DoltMergeConflictSummary>();
		while (rows.next()) {
			final tbl = new NullString();
			final num = new NullInt64();
			final scanErr = rows.scanNative(tbl, num);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan dolt_conflicts: ${scanErr.text()}');
			}
			if (tbl.valid && tbl.string != "") {
				final countStr = num.valid ? StrconvPkg.formatInt(num.value, 10) : "0";
				final countInt = Std.parseInt(countStr);
				list.push({table: tbl.string, count: countInt != null ? countInt : 0});
			}
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate dolt_conflicts: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close dolt_conflicts: ${closeErr.text()}');
		return Success(list);
	}

	static function getConflictsOnDB(database:WriteDB, context:Context):StoreResult<Array<DoltMergeConflictSummary>> {
		final queried = database.queryNativeContext(context, "SELECT `table`, num_conflicts FROM dolt_conflicts");
		if (queried.error != null) {
			if (isMissingSystemTableError(queried.error))
				return Success([]);
			return Failure('get conflicts: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final list = new Array<DoltMergeConflictSummary>();
		while (rows.next()) {
			final tbl = new NullString();
			final num = new NullInt64();
			final scanErr = rows.scanNative(tbl, num);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan conflict: ${scanErr.text()}');
			}
			final countStr = num.valid ? StrconvPkg.formatInt(num.value, 10) : "0";
			final countInt = Std.parseInt(countStr);
			list.push({table: tbl.valid ? tbl.string : "", count: countInt != null ? countInt : 0});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('get conflicts: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close conflicts: ${closeErr.text()}');
		return Success(list);
	}

	static function queryMergeBlockersOnDB(database:WriteDB, context:Context):StoreResult<SyncMergeBlockers> {
		final res = queryMergeBlockersPartialOnDB(database, context);
		if (res.error != null)
			return Failure(res.error);
		return Success(res.blockers);
	}

	static function queryMergeBlockersPartialOnDB(database:WriteDB, context:Context):MergeBlockersReadResult {
		var merging = false;
		var schemaTables = new Array<String>();
		var violations = new Array<SyncConstraintViolation>();
		final errs = new Array<String>();

		switch queryMergeInProgressOnDB(database, context) {
			case Success(v):
				merging = v;
			case Failure(e):
				errs.push(e);
		}
		switch querySchemaConflictTablesOnDB(database, context) {
			case Success(v):
				schemaTables = v;
			case Failure(e):
				errs.push(e);
		}
		switch queryConstraintViolationsOnDB(database, context) {
			case Success(v):
				violations = v;
			case Failure(e):
				errs.push(e);
		}

		var errText:Null<String> = null;
		if (errs.length > 0)
			errText = errs.join("\n");
		return {
			blockers: {
				merging: merging,
				schemaConflictTables: schemaTables,
				constraintViolations: violations
			},
			error: errText
		};
	}

	static function getConflictRowsOnDB(database:WriteDB, context:Context, table:String):StoreResult<Array<ParsedConflictRow>> {
		final tblErr = ConflictResolutionRules.validateConflictTable(table);
		if (tblErr != null)
			return Failure(tblErr);
		final queried = database.queryNativeContext(context, 'SELECT * FROM `dolt_conflicts_${table}`');
		if (queried.error != null)
			return Failure('query conflicts for table ${table}: ${queried.error.text()}');
		final rows = queried.rows;
		final colsRes = rows.columnsNative();
		if (colsRes.error != null) {
			rows.closeNative();
			return Failure('conflict columns for table ${table}: ${colsRes.error.text()}');
		}
		final cols = new Array<String>();
		final colCount = colsRes.columns.length;
		for (i in 0...colCount)
			cols.push(colsRes.columns[i]);

		final out = new Array<ParsedConflictRow>();
		while (rows.next()) {
			final holders = [for (_ in 0...colCount) new NullString()];
			final dests:Array<ScanDestination> = [for (h in holders) h];
			final scanErr = rows.scanTyped(...dests);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan conflict row for table ${table}: ${scanErr.text()}');
			}
			final vals = new Array<Null<String>>();
			for (i in 0...colCount) {
				final h = holders[i];
				var cell:Null<String> = null;
				if (h.valid)
					cell = normalizeConflictDisplayCell(cols[i], h.string);
				vals.push(cell);
			}
			out.push(ConflictResolutionRules.buildConflictRow(table, cols, vals));
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate conflicts for table ${table}: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close conflicts for table ${table}: ${closeErr.text()}');
		return Success(out);
	}

	static function normalizeConflictDisplayCell(col:String, raw:String):String {
		final split = DoltRemoteRules.splitConflictColumn(col);
		if (split == null)
			return raw;
		final field = split.field;
		if (!StringTools.endsWith(field, "_at") && !StringTools.endsWith(field, "_until"))
			return raw;
		final parsed = TimePkg.parse("2006-01-02T15:04:05.999999999Z07:00", raw);
		if (parsed.value2 != null)
			return raw;
		return parsed.value1.utc().format("2006-01-02T15:04:05Z");
	}

	static function runPinnedResolveConflictRows(conn:WriteConn, context:Context, resolvedDb:String, table:String, keyCol:String, keys:Array<String>,
			strategy:String):RowResolveOutcome {
		final trimmedDb = goTrimSpace(resolvedDb);
		if (trimmedDb != "") {
			if (!isEmbeddedDatabaseIdentifier(trimmedDb))
				return RowResolveFailed(0, InvalidDatabaseName.error(resolvedDb, OpenSqlName));
			final used = conn.execNativeContext(context, 'USE `$trimmedDb`');
			if (used.error != null)
				return RowResolveFailed(0, 'select database on pinned resolve connection: ${used.error.text()}');
		}
		final allowRes = conn.execNativeContext(context, "SET @@dolt_allow_commit_conflicts = 1");
		if (allowRes.error != null)
			return RowResolveFailed(0, 'set dolt_allow_commit_conflicts: ${allowRes.error.text()}');
		final forceRes = conn.execNativeContext(context, "SET @@dolt_force_transaction_commit = 1");
		if (forceRes.error != null)
			return RowResolveFailed(0, 'set dolt_force_transaction_commit: ${forceRes.error.text()}');

		var resolved = 0;
		for (key in keys) {
			final loaded = loadSingleConflictRowOnConn(conn, context, table, keyCol, key);
			final rawRow = switch loaded {
				case Failure(err):
					return RowResolveFailed(resolved, err);
				case Success(r):
					r;
			};
			final stepErr = resolveOneConflictRowOnConn(conn, context, table, keyCol, key, strategy, rawRow);
			if (stepErr != null)
				return RowResolveFailed(resolved, stepErr);
			resolved++;
		}
		return RowResolveSucceeded(resolved);
	}

	static function loadSingleConflictRowOnConn(conn:WriteConn, context:Context, table:String, keyCol:String, key:String):StoreResult<ConflictRow> {
		final q = 'SELECT * FROM `dolt_conflicts_${table}` WHERE `our_${keyCol}` = ? OR `their_${keyCol}` = ?';
		final queried = conn.queryNativeContext(context, q, key, key);
		if (queried.error != null)
			return Failure('query conflict for ${table} ${key}: ${queried.error.text()}');
		final rows = queried.rows;
		final colsRes = rows.columnsNative();
		if (colsRes.error != null) {
			rows.closeNative();
			return Failure('conflict columns for table ${table}: ${colsRes.error.text()}');
		}
		final cols = new Array<String>();
		final colCount = colsRes.columns.length;
		for (i in 0...colCount)
			cols.push(colsRes.columns[i]);

		if (!rows.next()) {
			final err = rows.errNative();
			rows.closeNative();
			if (err != null)
				return Failure('query conflict for ${table} ${key}: ${err.text()}');
			return Failure('no live conflict for ${table} ${key}');
		}
		final holders = [for (_ in 0...colCount) new NullString()];
		final dests:Array<ScanDestination> = [for (h in holders) h];
		final scanErr = rows.scanTyped(...dests);
		if (scanErr != null) {
			rows.closeNative();
			return Failure('scan conflict for ${table} ${key}: ${scanErr.text()}');
		}
		final vals = new Array<Null<String>>();
		for (h in holders) {
			var cell:Null<String> = null;
			if (h.valid)
				cell = h.string;
			vals.push(cell);
		}

		if (rows.next()) {
			rows.closeNative();
			return Failure('multiple conflict rows for ${table} ${key}; resolve the whole table instead');
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('query conflict for ${table} ${key}: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('query conflict for ${table} ${key}: ${closeErr.text()}');
		return Success({cols: cols, vals: vals});
	}

	static function resolveOneConflictRowOnConn(conn:WriteConn, context:Context, table:String, keyCol:String, key:String, strategy:String,
			raw:ConflictRow):Null<String> {
		final validated = ConflictResolutionRules.validateRowResolveModifyModify(table, keyCol, key, strategy, raw);
		final plan = switch validated {
			case RowResolveRefused(msg):
				return msg;
			case RowResolveValid(ourKey, theirCols, theirVals):
				{ourKey: ourKey, theirCols: theirCols, theirVals: theirVals};
		};

		if (strategy == ConflictResolutionRules.STRATEGY_THEIRS) {
			final sets = new Array<String>();
			final args = new Array<NativeAny>();
			for (i in 0...plan.theirCols.length) {
				sets.push('`${plan.theirCols[i]}` = ?');
				final v = plan.theirVals[i];
				if (v == null)
					args.push(NativeAny.nil());
				else
					args.push(NativeAny.ofString(v));
			}
			args.push(NativeAny.ofString(plan.ourKey));
			final stmt = 'UPDATE `${table}` SET ${sets.join(", ")} WHERE `${keyCol}` = ?';
			final execRes = conn.execAnyContext(context, stmt, ...args);
			if (execRes.error != null)
				return 'apply their values for ${table} ${key}: ${execRes.error.text()}';
			final ra = execRes.result != null ? execRes.result.rowsAffected() : null;
			final zeroOrErr = ra == null || ra.error != null || StrconvPkg.formatInt(ra.value, 10) == "0";
			if (zeroOrErr) {
				switch conflictTargetStillPresentOnConn(conn, context, table, keyCol, plan.ourKey) {
					case Failure(err):
						return 'confirm ${table} ${key} still exists after writing their values: ${err}';
					case Success(false):
						return 'their values for ${table} ${key} matched no row (was it deleted concurrently?); conflict left unresolved';
					case Success(true):
				}
			}
		}

		final delStmt = 'DELETE FROM `dolt_conflicts_${table}` WHERE `our_${keyCol}` = ?';
		final delRes = conn.execNativeContext(context, delStmt, plan.ourKey);
		if (delRes.error != null)
			return 'clear conflict for ${table} ${key}: ${delRes.error.text()}';
		if (delRes.result != null) {
			final ra = delRes.result.rowsAffected();
			if (ra.error == null && StrconvPkg.formatInt(ra.value, 10) == "0")
				return 'conflict for ${table} ${key} was not cleared (no conflict row deleted)';
		}
		return null;
	}

	static function conflictTargetStillPresentOnConn(conn:WriteConn, context:Context, table:String, keyCol:String, key:String):StoreResult<Bool> {
		final tblErr = ConflictResolutionRules.validateConflictTable(table);
		if (tblErr != null)
			return Failure(tblErr);
		final colErr = ConflictResolutionRules.validateConflictTable(keyCol);
		if (colErr != null)
			return Failure(colErr);
		final queried = conn.queryNativeContext(context, 'SELECT COUNT(*) FROM `${table}` WHERE `${keyCol}` = ?', key);
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		var count = 0;
		if (rows.next()) {
			final n = new NullInt64();
			final scanErr = rows.scanNative(n);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			count = nullInt64ToInt(n);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		return Success(count > 0);
	}

	static function queryMergeInProgressOnDB(database:WriteDB, context:Context):StoreResult<Bool> {
		final queried = database.queryNativeContext(context, "SELECT CASE WHEN is_merging THEN 1 ELSE 0 END FROM dolt_merge_status");
		if (queried.error != null) {
			if (isMissingSystemTableError(queried.error))
				return Success(false);
			return Failure('query merge status: ${queried.error.text()}');
		}
		final rows = queried.rows;
		var merging = false;
		if (rows.next()) {
			final flag = new NullInt64();
			final scanErr = rows.scanNative(flag);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('query merge status: ${scanErr.text()}');
			}
			if (flag.valid) {
				final parsed = Std.parseInt(StrconvPkg.formatInt(flag.value, 10));
				merging = parsed != null && parsed != 0;
			}
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('query merge status: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close merge status: ${closeErr.text()}');
		return Success(merging);
	}

	static function querySchemaConflictTablesOnDB(database:WriteDB, context:Context):StoreResult<Array<String>> {
		final queried = database.queryNativeContext(context, "SELECT table_name FROM dolt_schema_conflicts");
		if (queried.error != null) {
			if (isMissingSystemTableError(queried.error))
				return Success([]);
			return Failure('query schema conflicts: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final tables = new Array<String>();
		while (rows.next()) {
			final tbl = new NullString();
			final scanErr = rows.scanNative(tbl);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan schema conflict: ${scanErr.text()}');
			}
			if (tbl.valid)
				tables.push(tbl.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate schema conflicts: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close schema conflicts: ${closeErr.text()}');
		return Success(tables);
	}

	static function queryConstraintViolationsOnDB(database:WriteDB, context:Context):StoreResult<Array<SyncConstraintViolation>> {
		final queried = database.queryNativeContext(context, "SELECT `table`, num_violations FROM dolt_constraint_violations WHERE num_violations > 0");
		if (queried.error != null) {
			if (isMissingSystemTableError(queried.error))
				return Success([]);
			return Failure('query constraint violations: ${queried.error.text()}');
		}
		final rows = queried.rows;
		final out = new Array<SyncConstraintViolation>();
		while (rows.next()) {
			final tbl = new NullString();
			final num = new NullInt64();
			final scanErr = rows.scanNative(tbl, num);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan constraint violation: ${scanErr.text()}');
			}
			final countInt = num.valid ? Std.parseInt(StrconvPkg.formatInt(num.value, 10)) : 0;
			out.push({
				table: tbl.valid ? tbl.string : "",
				count: countInt != null ? countInt : 0
			});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('iterate constraint violations: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('close constraint violations: ${closeErr.text()}');
		return Success(out);
	}

	static function queryDirtyGraphTablesInTx(tx:UnitOfWorkTx):StoreResult<Array<String>> {
		final queried = tx.queryNative("SELECT DISTINCT table_name FROM dolt_status WHERE table_name IN (?, ?)", "issues", "dependencies");
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final dirty = new Array<String>();
		while (rows.next()) {
			final name = new NullString();
			final scanErr = rows.scanNative(name);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			if (name.valid && name.string != "")
				dirty.push(name.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		dirty.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		return Success(dirty);
	}

	static function queryDirtyGraphTablesOnDB(database:WriteDB, context:Context):StoreResult<Array<String>> {
		final queried = database.queryNativeContext(context, "SELECT DISTINCT table_name FROM dolt_status WHERE table_name IN (?, ?)", "issues",
			"dependencies");
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final dirty = new Array<String>();
		while (rows.next()) {
			final name = new NullString();
			final scanErr = rows.scanNative(name);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			if (name.valid && name.string != "")
				dirty.push(name.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		dirty.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
		return Success(dirty);
	}

	static function dirtyGraphTableSignatureOnDB(database:WriteDB, context:Context, table:String):StoreResult<String> {
		if (!SyncLoopRules.isBlockedRecomputeGraphTable(table))
			return Failure('refusing to fingerprint unexpected table "${table}"');
		final queried = database.queryNativeContext(context, "SELECT * FROM dolt_diff('HEAD', 'WORKING', '" + table + "')");
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		final colsRes = rows.columnsNative();
		if (colsRes.error != null) {
			rows.closeNative();
			return Failure(colsRes.error.text());
		}
		final cols = new Array<String>();
		final colCount = colsRes.columns.length;
		for (i in 0...colCount)
			cols.push(colsRes.columns[i]);

		final rowVals = new Array<Array<Null<String>>>();
		while (rows.next()) {
			final holders = [for (_ in 0...colCount) new NullString()];
			final dests:Array<ScanDestination> = [for (h in holders) h];
			final scanErr = rows.scanTyped(...dests);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			final vals = new Array<Null<String>>();
			for (h in holders) {
				var cell:Null<String> = null;
				if (h.valid)
					cell = h.string;
				vals.push(cell);
			}
			rowVals.push(vals);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());

		return Success(SyncLoopRules.computeDirtyTableSignature(cols, rowVals));
	}

	static function isMissingSystemTableError(err:go.NativeError):Bool {
		if (err == null)
			return false;
		if (isTableNotExist(err))
			return true;
		final msg = err.text().toLowerCase();
		return msg.indexOf("table not found") >= 0 || msg.indexOf("doesn't exist") >= 0 || msg.indexOf("does not exist") >= 0
			|| msg.indexOf("unknown table") >= 0;
	}

	// =========================================================================
	// Post-Pull `is_blocked` Recomputation (`issueops/blocked_merge.go`)
	// =========================================================================

	static function recomputeBlockedAfterPull(beadsDir:String, databaseName:String, fromCommit:String):StoreResult<Bool> {
		return switch EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			readOnly: false
		}, tx -> {
			var effectiveFrom = fromCommit;
			final pending = readPendingBlockedRecompute(tx);
			final hadPending = pending != "";
			if (hadPending) {
				if (DoltRemoteRules.isValidDoltCommitRef(pending) && effectiveFrom != "")
					effectiveFrom = pending;
				else
					effectiveFrom = "";
			}

			final changed = switch recomputeBlockedScopedInTx(tx, effectiveFrom) {
				case Failure(msg):
					return TxAbort(StorageError, msg);
				case Success(didChange):
					didChange;
			};

			if (hadPending) {
				final delRes = tx.execNative("DELETE FROM metadata WHERE `key` = ?", IS_BLOCKED_RECOMPUTE_PENDING_KEY);
				if (delRes.error != null)
					return TxAbort(StorageError, 'clear pending marker: ${delRes.error.text()}');
				tx.markDirty("metadata");
			}
			if (changed) {
				tx.markDirty("issues");
				return TxCommit(true, "bd: recompute is_blocked after pull");
			}
			if (hadPending)
				return TxCommit(false, "bd: clear is_blocked_recompute_pending");
			return TxCommit(false, "");
		}) {
			case UoWCommitted(changed, _, _): Success(changed);
			case UoWFailed(failure): Failure(failure.formattedMessage());
		};
	}

	static function markBlockedRecomputePendingBestEffort(beadsDir:String, databaseName:String, fromCommit:String):Void {
		final value = DoltRemoteRules.isValidDoltCommitRef(fromCommit) ? fromCommit : "full";
		EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			readOnly: false
		}, tx -> {
			final res = tx.execNative("INSERT IGNORE INTO metadata (`key`, value) VALUES (?, ?)", IS_BLOCKED_RECOMPUTE_PENDING_KEY, value);
			if (res.error != null)
				return TxAbort(StorageError, res.error.text());
			tx.markDirty("metadata");
			return TxCommit(true, "");
		});
	}

	static function readPendingBlockedRecompute(tx:UnitOfWorkTx):String {
		final queried = tx.queryNative("SELECT value FROM metadata WHERE `key` = ?", IS_BLOCKED_RECOMPUTE_PENDING_KEY);
		if (queried.error != null)
			return "";
		final rows = queried.rows;
		var val = "";
		if (rows.next()) {
			final dest = new NullString();
			if (rows.scanNative(dest) == null && dest.valid)
				val = dest.string;
		}
		rows.closeNative();
		return val;
	}

	static function recomputeBlockedScopedInTx(tx:UnitOfWorkTx, fromCommit:String):StoreResult<Bool> {
		if (fromCommit == "")
			return recomputeBlockedForAllInTx(tx);
		if (!DoltRemoteRules.isValidDoltCommitRef(fromCommit))
			return Failure('invalid from-commit "${fromCommit}"');

		final head = queryCurrentHeadInTx(tx);
		if (head != "" && head == fromCommit) {
			final dirty = countDirtyIssuesOrDepsInTx(tx);
			if (dirty == 0)
				return Success(false);
		}

		final changedIssues = queryChangedIssueIdsInTx(tx, fromCommit);
		final changedDeps = queryChangedDepEdgesInTx(tx, fromCommit);
		if (changedIssues == null || changedDeps == null || changedIssues.length + changedDeps.length > MERGE_RECOMPUTE_SEED_CAP)
			return recomputeBlockedForAllInTx(tx);

		final issueSet = new Map<String, Bool>();
		final wispSet = new Map<String, Bool>();
		final issueIds = new Array<String>();
		final wispIds = new Array<String>();

		function addAffected(issues:Array<String>, wisps:Array<String>):Void {
			for (id in issues) {
				if (!issueSet.exists(id)) {
					issueSet.set(id, true);
					issueIds.push(id);
				}
			}
			for (id in wisps) {
				if (!wispSet.exists(id)) {
					wispSet.set(id, true);
					wispIds.push(id);
				}
			}
		}

		for (id in changedIssues) {
			switch SqlBlockedState.affectedByStatusChangeInTx(tx, id, false) {
				case AffectedFound(ids):
					addAffected(ids.issueIds, ids.wispIds);
				case AffectedError(msg):
					return Failure('expand merged issue ${id}: ${msg}');
			}
		}
		for (edge in changedDeps) {
			switch SqlBlockedState.affectedByDepChangeInTx(tx, edge.issueId, false, edge.target, edge.depType) {
				case AffectedFound(ids):
					addAffected(ids.issueIds, ids.wispIds);
				case AffectedError(msg):
					return Failure('expand merged edge ${edge.issueId}: ${msg}');
			}
		}

		return switch SqlBlockedState.recomputeIsBlockedInTx(tx, {issueIds: issueIds, wispIds: wispIds}) {
			case BlockedUpdated(changed): Success(changed);
			case BlockedUpdateError(msg): Failure(msg);
		};
	}

	static function recomputeBlockedForAllInTx(tx:UnitOfWorkTx):StoreResult<Bool> {
		final issueIds = queryAllIdsInTx(tx, "issues", false);
		if (issueIds == null)
			return Failure("load all issue IDs for is_blocked recompute");
		final wispIds = queryAllIdsInTx(tx, "wisps", true);
		return switch SqlBlockedState.recomputeIsBlockedInTx(tx, {issueIds: issueIds, wispIds: wispIds != null ? wispIds : []}) {
			case BlockedUpdated(changed): Success(changed);
			case BlockedUpdateError(msg): Failure(msg);
		};
	}

	static function queryAllIdsInTx(tx:UnitOfWorkTx, table:String, optional:Bool):Null<Array<String>> {
		final queried = tx.queryNative('SELECT id FROM `${table}`');
		if (queried.error != null) {
			if (optional && isTableNotExist(queried.error))
				return [];
			return null;
		}
		final rows = queried.rows;
		final ids = new Array<String>();
		while (rows.next()) {
			final dest = new NullString();
			if (rows.scanNative(dest) != null) {
				rows.closeNative();
				return null;
			}
			if (dest.valid)
				ids.push(dest.string);
		}
		final err = rows.errNative();
		rows.closeNative();
		return err != null ? null : ids;
	}

	static function queryChangedIssueIdsInTx(tx:UnitOfWorkTx, fromCommit:String):Null<Array<String>> {
		final queried = tx.queryNative('SELECT COALESCE(to_id, from_id) FROM dolt_diff(\'${fromCommit}\', \'WORKING\', \'issues\')');
		if (queried.error != null)
			return null;
		final rows = queried.rows;
		final ids = new Array<String>();
		while (rows.next()) {
			final dest = new NullString();
			if (rows.scanNative(dest) != null) {
				rows.closeNative();
				return null;
			}
			if (dest.valid && dest.string != "")
				ids.push(dest.string);
		}
		final err = rows.errNative();
		rows.closeNative();
		return err != null ? null : ids;
	}

	static function queryChangedDepEdgesInTx(tx:UnitOfWorkTx, fromCommit:String):Null<Array<{issueId:String, target:String, depType:String}>> {
		final sql = 'SELECT from_issue_id, COALESCE(from_depends_on_issue_id, from_depends_on_wisp_id, from_depends_on_external), from_type, '
			+ 'to_issue_id, COALESCE(to_depends_on_issue_id, to_depends_on_wisp_id, to_depends_on_external), to_type '
			+ 'FROM dolt_diff(\'${fromCommit}\', \'WORKING\', \'dependencies\')';
		final queried = tx.queryNative(sql);
		if (queried.error != null)
			return null;
		final rows = queried.rows;
		final edges = new Array<{issueId:String, target:String, depType:String}>();
		while (rows.next()) {
			final fId = new NullString();
			final fTarget = new NullString();
			final fType = new NullString();
			final tId = new NullString();
			final tTarget = new NullString();
			final tType = new NullString();
			if (rows.scanNative(fId, fTarget, fType, tId, tTarget, tType) != null) {
				rows.closeNative();
				return null;
			}
			if (fId.valid && fId.string != "" && fType.valid)
				edges.push({issueId: fId.string, target: fTarget.valid ? fTarget.string : "", depType: fType.string});
			if (tId.valid && tId.string != "" && tType.valid)
				edges.push({issueId: tId.string, target: tTarget.valid ? tTarget.string : "", depType: tType.string});
		}
		final err = rows.errNative();
		rows.closeNative();
		return err != null ? null : edges;
	}

	static function countDirtyIssuesOrDepsInTx(tx:UnitOfWorkTx):Int {
		final queried = tx.queryNative("SELECT COUNT(*) FROM dolt_status WHERE table_name IN ('issues', 'dependencies')");
		if (queried.error != null)
			return -1;
		final rows = queried.rows;
		var count = -1;
		if (rows.next()) {
			final n = new NullInt64();
			if (rows.scanNative(n) == null && n.valid) {
				final parsed = Std.parseInt(StrconvPkg.formatInt(n.value, 10));
				if (parsed != null)
					count = parsed;
			}
		}
		rows.closeNative();
		return count;
	}

	static function queryCurrentHeadInTx(tx:UnitOfWorkTx):String {
		for (sql in ["SELECT DOLT_HASHOF('HEAD')", "SELECT HASHOF('HEAD')"]) {
			final queried = tx.queryNative(sql);
			if (queried.error != null)
				continue;
			final rows = queried.rows;
			var hash = "";
			if (rows.next()) {
				final dest = new NullString();
				if (rows.scanNative(dest) == null && dest.valid)
					hash = dest.string;
			}
			rows.closeNative();
			if (hash != "")
				return hash;
		}
		return "";
	}

	// =========================================================================
	// Remote Environment Guards (`versioncontrolops/envguards.go`)
	// =========================================================================

	/**
		Wraps Dolt push/fetch calls so child git processes never fire user/repo git
		hooks (`GIT_CONFIG_PARAMETERS='core.hooksPath=/dev/null'`) and never corrupt
		git-remote-helper protocol output with stderr `GIT_TRACE*` / `GIT_CURL_VERBOSE`.
		Always restores every modified variable in `try / catch`.
	**/
	static function withRemoteEnvGuards<T>(fn:() -> T):T {
		final saved = new Array<{name:String, value:Null<String>}>();

		function saveAndSet(name:String, newValue:Null<String>):Void {
			saved.push({name: name, value: Sys.getEnv(name)});
			Sys.putEnv(name, newValue);
		}

		// 1. Neutralize git hooks via GIT_CONFIG_PARAMETERS.
		final existingParams = Sys.getEnv("GIT_CONFIG_PARAMETERS");
		saveAndSet("GIT_CONFIG_PARAMETERS", DoltRemoteRules.appendNoHooksParam(existingParams));

		// 2. Scrub stderr-directed GIT_TRACE* variables.
		for (name in DoltRemoteRules.GIT_TRACE_PATH_VARS) {
			final current = Sys.getEnv(name);
			if (DoltRemoteRules.shouldScrubGitTracePathValue(current, name))
				saveAndSet(name, null);
		}
		for (name in DoltRemoteRules.GIT_TRACE_ALWAYS_VARS) {
			final current = Sys.getEnv(name);
			if (current != null)
				saveAndSet(name, null);
		}

		function restore():Void {
			var i = saved.length - 1;
			while (i >= 0) {
				Sys.putEnv(saved[i].name, saved[i].value);
				i--;
			}
		}

		return try {
			final result = fn();
			restore();
			result;
		} catch (e:haxe.Exception) {
			restore();
			throw e;
		};
	}

	static function remoteAuthUser():String {
		final v = Sys.getEnv("DOLT_REMOTE_USER");
		return v == null ? "" : goTrimSpace(v);
	}

	// =========================================================================
	// Connection Lifecycle & Basic Queries
	// =========================================================================

	static function withDBConn<T>(beadsDir:String, databaseName:String, readOnly:Bool, mutating:Bool, lenient:Bool,
			fn:(WriteDB, Context) -> StoreResult<T>):StoreResult<T> {
		return withDBConnContext(beadsDir, databaseName, readOnly, mutating, lenient, ContextPkg.background(), fn);
	}

	static function withDBConnContext<T>(beadsDir:String, databaseName:String, readOnly:Bool, mutating:Bool, lenient:Bool, context:Context,
			fn:(WriteDB, Context) -> StoreResult<T>):StoreResult<T> {
		if (mutating && readOnly)
			return Failure(ERR_READ_ONLY);

		final pinRefusal = checkToolchainPinBeforeOpen(beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);

		if (!lenient && !SchemaSkewChecks.isChecked(beadsDir))
			EmbeddedSession.openForCommand(beadsDir, databaseName);

		EmbeddedSession.closeCached();

		final driverConfig = new Config();
		driverConfig.directory = Path.join([beadsDir, "embeddeddolt"]);
		driverConfig.database = resolveEmbeddedDatabaseName(beadsDir, databaseName);
		driverConfig.commitName = COMMIT_NAME;
		driverConfig.commitEmail = COMMIT_EMAIL;
		driverConfig.multiStatements = false;
		driverConfig.backOff = openRetryPolicy();

		final created = DoltDriverPkg.newConnector(driverConfig);
		final createErr = created.value2;
		if (createErr != null)
			return Failure('embeddeddolt: open db: ${createErr.toString()}');

		final connector:Connector = created.value1;
		final database:WriteDB = WriteSqlPkg.openWriteDoltDB(connector);
		final noLimit = constantDuration("0s");
		database.setMaxOpenConns(MAX_CONNECTIONS);
		database.setMaxIdleConns(MAX_CONNECTIONS);
		database.setConnMaxIdleTime(noLimit);
		database.setConnMaxLifetime(noLimit);

		function closeAll():Array<String> {
			final failures = new Array<String>();
			final dbErr = database.closeNative();
			if (dbErr != null && !Errors.matches(dbErr, ContextPkg.canceled))
				failures.push(dbErr.text());
			final connErr = connector.closeNative();
			if (connErr != null && !Errors.matches(connErr, ContextPkg.canceled))
				failures.push(connErr.text());
			return failures;
		}

		final pingErr = database.pingNativeContext(context);
		if (pingErr != null) {
			closeAll();
			return Failure('embeddeddolt: open db: ${pingErr.text()}');
		}

		final trimmedDatabase = goTrimSpace(driverConfig.database);
		if (trimmedDatabase != "") {
			if (!isEmbeddedDatabaseIdentifier(trimmedDatabase)) {
				closeAll();
				return Failure(InvalidDatabaseName.error(driverConfig.database, OpenSqlName));
			}
			final used = database.execNativeContext(context, 'USE `$trimmedDatabase`');
			final useErr = used.error;
			if (useErr != null) {
				closeAll();
				return Failure('embeddeddolt: open db: ${useErr.text()}');
			}
		}

		final outcome = try {
			fn(database, context);
		} catch (error:haxe.Exception) {
			closeAll();
			throw error;
		};
		final cleanupErrors = closeAll();
		if (cleanupErrors.length > 0) {
			return switch outcome {
				case Failure(primary): Failure(primary + "\n" + cleanupErrors.join("\n"));
				case Success(_): Failure(cleanupErrors.join("\n"));
			};
		}
		return outcome;
	}

	static function queryRemotesOnDB(database:WriteDB, context:Context):StoreResult<Array<RemoteEntry>> {
		final queried = database.queryNativeContext(context, "SELECT name, url FROM dolt_remotes");
		if (queried.error != null)
			return Failure('list remotes: ${queried.error.text()}');
		final rows = queried.rows;
		final remotes = new Array<RemoteEntry>();
		while (rows.next()) {
			final name = new NullString();
			final url = new NullString();
			final scanErr = rows.scanNative(name, url);
			if (scanErr != null) {
				rows.closeNative();
				return Failure('scan remote: ${scanErr.text()}');
			}
			remotes.push({
				name: name.valid ? name.string : "",
				url: url.valid ? url.string : ""
			});
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure('list remotes: ${rowErr.text()}');
		if (closeErr != null)
			return Failure('list remotes: ${closeErr.text()}');
		return Success(remotes);
	}

	static function queryCurrentHeadOnDB(database:WriteDB, context:Context):StoreResult<String> {
		final queried = database.queryNativeContext(context, "SELECT HASHOF('HEAD')");
		if (queried.error != null)
			return Failure(queried.error.text());
		final rows = queried.rows;
		var hash = "";
		var hasRow = false;
		if (rows.next()) {
			hasRow = true;
			final dest = new NullString();
			final scanErr = rows.scanNative(dest);
			if (scanErr != null) {
				rows.closeNative();
				return Failure(scanErr.text());
			}
			if (dest.valid)
				hash = dest.string;
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return Failure(rowErr.text());
		if (closeErr != null)
			return Failure(closeErr.text());
		if (!hasRow)
			return Failure("sql: no rows in result set");
		return Success(hash);
	}

	static function queryCurrentHeadOnConn(conn:WriteConn, context:Context):String {
		final queried = conn.queryNativeContext(context, "SELECT HASHOF('HEAD')");
		if (queried.error != null)
			return "";
		final rows = queried.rows;
		var hash = "";
		if (rows.next()) {
			final dest = new NullString();
			if (rows.scanNative(dest) == null && dest.valid)
				hash = dest.string;
		}
		rows.closeNative();
		return hash;
	}

	static function queryActiveBranchOnDB(database:WriteDB, context:Context):String {
		final queried = database.queryNativeContext(context, "SELECT active_branch()");
		if (queried.error != null)
			return DEFAULT_BRANCH;
		final rows = queried.rows;
		var branch = DEFAULT_BRANCH;
		if (rows.next()) {
			final dest = new NullString();
			if (rows.scanNative(dest) == null && dest.valid && goTrimSpace(dest.string) != "")
				branch = goTrimSpace(dest.string);
		}
		rows.closeNative();
		return branch;
	}

	static function queryActiveBranchOnConn(conn:WriteConn, context:Context):String {
		final queried = conn.queryNativeContext(context, "SELECT active_branch()");
		if (queried.error != null)
			return DEFAULT_BRANCH;
		final rows = queried.rows;
		var branch = DEFAULT_BRANCH;
		if (rows.next()) {
			final dest = new NullString();
			if (rows.scanNative(dest) == null && dest.valid && goTrimSpace(dest.string) != "")
				branch = goTrimSpace(dest.string);
		}
		rows.closeNative();
		return branch;
	}

	static function workingSetCleanOnConn(conn:WriteConn, context:Context):Bool {
		final queried = conn.queryNativeContext(context, "SELECT COUNT(*) FROM dolt_status");
		if (queried.error != null)
			return false;
		final rows = queried.rows;
		var clean = false;
		if (rows.next()) {
			final n = new NullInt64();
			if (rows.scanNative(n) == null && n.valid)
				clean = StrconvPkg.formatInt(n.value, 10) == "0";
		}
		rows.closeNative();
		return clean;
	}

	/** Stores a Go `int64` directly into `any` without a Haxe carrier. */
	static inline function ofInt64(value:go.NativeInt64):NativeAny {
		return cast value;
	}

	static function freshRowLockDistinctFrom(ourLock:Null<String>, theirLock:Null<String>):go.NativeInt64 {
		final zero = StrconvPkg.parseInt("0", 10, 64).value1;
		for (_ in 0...16) {
			final hex = StringTools.replace(UuidPkg.newString(), "-", "").substr(0, 15);
			final parsed = StrconvPkg.parseInt(hex, 16, 64);
			if (parsed.value2 == null && parsed.value1 != zero) {
				final rendered = StrconvPkg.formatInt(parsed.value1, 10);
				if (rendered != ourLock && rendered != theirLock)
					return parsed.value1;
			}
		}
		return StrconvPkg.parseInt("1", 10, 64).value1;
	}

	static function openRetryPolicy():ExponentialBackOff {
		final policy = BackoffPkg.newExponentialBackOff();
		policy.maxElapsedTime = constantDuration("0s");
		policy.maxInterval = constantDuration("5s");
		return policy;
	}

	static function constantDuration(text:String):Duration {
		return TimePkg.parseDuration(text).value1;
	}
}
