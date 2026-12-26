package beadshx.remote;

import beadshx.diagnostic.ExitObservation;
import beadshx.diagnostic.ExitObservation.exitStatus;
import beadshx.remote.DoltRemoteRules;
import haxe.Json;
import haxe.crypto.Sha256;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/**
	One table's outstanding post-merge constraint violations
	(`storage.ConstraintViolation`, `internal/storage/version_control.go:82-85`).
**/
typedef SyncConstraintViolation = {
	final table:String;
	final count:Int;
}

/**
	Non-row merge blockers reported by `GetMergeBlockers`
	(`storage.MergeBlockers`, `internal/storage/version_control.go:92-100`).
**/
typedef SyncMergeBlockers = {
	final merging:Bool;
	final schemaConflictTables:Array<String>;
	final constraintViolations:Array<SyncConstraintViolation>;
}

/**
	One attempt's transient failure recorded in `SyncOutcome.transients`
	(`cmd/bd/sync.go:131-136`).
**/
typedef SyncTransient = {
	final attempt:Int;
	final kind:String;
	final error:String;
}

/**
	One run of the `bd sync` federation loop (`syncOutcome`, `cmd/bd/sync.go:69-129`).
**/
typedef SyncOutcome = {
	var status:String;
	var attempts:Int;
	var conflicts:Array<String>;
	var conflictsPreexisting:Bool;
	var conflictsLive:Bool;
	var rowsCorrected:Int;
	var pulled:Bool;
	var pushed:Bool;
	var pushSkipped:Bool;
	var lastPushError:String;
	var lastRecomputeError:String;
	var discardedPullError:String;
	var transients:Array<SyncTransient>;
	var dirtyGraphFingerprint:String;
	var dirtyGraphStuckTicks:Int;
	var constraintViolations:Array<SyncConstraintViolation>;
}

/**
	Persisted cross-tick dirty-graph marker stored in `.beads/sync-state.json`
	(`syncState`, `cmd/bd/sync.go:1115-1121`).
**/
typedef SyncState = {
	final dirtyGraphFingerprint:String;
	final stuckTicks:Int;
	final firstSeen:String;
}

/** Outcome of one `pull` step inside `runSyncLoop`. */
enum SyncPullStepResult {
	SyncPullOk;
	SyncPullConflicts(tables:Array<String>);
	SyncPullError(message:String);
}

/** Outcome of one live `dolt_conflicts` probe inside `runSyncLoop`. */
enum SyncConflictsStepResult {
	SyncConflictsOk(tables:Array<String>);
	SyncConflictsError(message:String);
}

/** Outcome of one guarded `RecomputeAllBlocked` step inside `runSyncLoop`. */
enum SyncRecomputeStepResult {
	SyncRecomputeOk(rowsCorrected:Int);
	SyncRecomputeDirtyGraph(message:String);
	SyncRecomputeError(message:String);
}

/** Outcome of one `push` step inside `runSyncLoop`. */
enum SyncPushStepResult {
	SyncPushOk;
	SyncPushError(message:String);
}

/** Outcome of sampling `DirtyGraphFingerprint` on a dirty-graph attempt. */
enum SyncFingerprintStepResult {
	SyncFingerprintOk(fingerprint:String);
	SyncFingerprintError(message:String);
}

/** Outcome of probing `GetMergeBlockers` on a dirty-graph attempt. */
enum SyncMergeBlockersStepResult {
	SyncMergeBlockersOk(blockers:SyncMergeBlockers);
	SyncMergeBlockersError(message:String);
}

/**
	Injected store and progress hooks for `SyncLoopRules.runSyncLoop`
	(`syncOps`, `cmd/bd/sync.go:151-177`).

	Why: isolating every external operation behind typed callbacks lets pure
	`--interp` tests deterministically exercise every conflict union, push race,
	dirty-graph retry, constraint-violation escalation, and cancellation path
	without touching Dolt or the filesystem.
**/
typedef SyncLoopDeps = {
	final pull:() -> SyncPullStepResult;
	final conflicts:() -> SyncConflictsStepResult;
	final recompute:() -> SyncRecomputeStepResult;
	final push:() -> SyncPushStepResult;
	final ?dirtyFingerprint:() -> SyncFingerprintStepResult;
	final ?mergeBlockers:() -> SyncMergeBlockersStepResult;
	final ?checkCanceled:() -> Null<String>;
	final ?progress:String->Void;
}

/** Return value of `SyncLoopRules.runSyncLoop`: outcome plus optional hard error (exit 1). */
typedef SyncLoopRunResult = {
	final outcome:SyncOutcome;
	final error:Null<String>;
}

/** Cross-tick dirty-progress classification produced by `SyncLoopRules.classifyDirtyProgress`. */
typedef DirtyProgressDecision = {
	final next:SyncState;
	final stuck:Bool;
}

/**
	Pure target-neutral state machine, classifiers, fingerprinting, and
	`.beads/sync-state.json` codec for `bd sync` (`cmd/bd/sync.go`,
	`internal/storage/issueops/blocked_consistency.go`, `beadshx-m13-04`).

	Why: keeps every federation-loop invariant (positive conflict detection from
	captured + live sources, unconditional `is_blocked` repair, bounded push-race
	and dirty-graph retries, immediate positive escalation on graph-table
	constraint violations, 3-tick cross-run dirty-stuck escalation, and exact
	0/1/2/3/4 exit-code mapping) deterministic and verifiable under `--interp`.
**/
final class SyncLoopRules {
	/** Process exit code when sync succeeds or has nothing to do (`0`). */
	public static inline final EXIT_SYNC_OK = 0;

	/** Process exit code for transport, auth, usage, adoption, or storage errors (`1`). */
	public static inline final EXIT_SYNC_ERROR = 1;

	/** Process exit code when sync halts on a merge conflict (`2`, `ExitSyncConflict`). */
	public static inline final EXIT_SYNC_CONFLICT = 2;

	/** Process exit code when bounded retries exhaust on a transient condition (`3`, `ExitSyncRetriesExhausted`). */
	public static inline final EXIT_SYNC_RETRIES_EXHAUSTED = 3;

	/** Process exit code when the dirty working set is stuck (`4`, `ExitSyncDirtyStuck`). */
	public static inline final EXIT_SYNC_DIRTY_STUCK = 4;

	/** Default pull->push attempt budget (`defaultSyncAttempts`, `cmd/bd/sync.go:50`). */
	public static inline final DEFAULT_SYNC_ATTEMPTS = 3;

	/** Consecutive identical-fingerprint dirty runs required to escalate to exit 4 (`syncStuckTicks`, `cmd/bd/sync.go:1106`). */
	public static inline final SYNC_STUCK_TICKS = 3;

	/** Local scratch filename inside `.beads/` (`syncStateFile`, `cmd/bd/sync.go:1112`). */
	public static inline final SYNC_STATE_FILE = "sync-state.json";

	/** File mode `0o600` (384) used when persisting `.beads/sync-state.json`. */
	public static inline final SYNC_STATE_FILE_MODE = 384;

	/** Outcome status strings emitted in `--json` output (`cmd/bd/sync.go:53-60`). */
	public static inline final STATUS_OK = "ok";

	public static inline final STATUS_CONFLICT = "conflict";
	public static inline final STATUS_RETRIES_EXHAUSTED = "retries-exhausted";
	public static inline final STATUS_DIRTY_STUCK = "dirty-stuck";
	public static inline final STATUS_DISABLED = "disabled";
	public static inline final STATUS_NO_REMOTE = "no-remote";

	/** Per-attempt transient failure kind strings (`cmd/bd/sync.go:63-66`). */
	public static inline final TRANSIENT_PUSH_RACE = "push-race";

	public static inline final TRANSIENT_DIRTY_GRAPH = "dirty-graph";

	/** Version-controlled graph tables guarded by `RecomputeAllBlocked` (`issueops/blocked_consistency.go:23`). */
	public static final BLOCKED_RECOMPUTE_GRAPH_TABLES:Array<String> = ["issues", "dependencies"];

	/** Commit message used when `RecomputeAllBlocked` repairs `issues.is_blocked` (`versioncontrolops/blocked_recompute.go:16`). */
	public static inline final BLOCKED_RECOMPUTE_COMMIT_MSG = "bd: recompute is_blocked (full)";

	/** Sentinel prefix matching `issueops.ErrBlockedRecomputeDirtyGraph` (`issueops/blocked_consistency.go:28`). */
	public static inline final ERR_BLOCKED_RECOMPUTE_DIRTY_GRAPH = "is_blocked recompute needs a clean working set";

	/** Go zero-value RFC3339 timestamp string treated as absent when decoding `sync-state.json`. */
	static inline final ZERO_TIME_RFC3339 = "0001-01-01T00:00:00Z";

	/** Narrow push-race matcher (`pushRacePattern`, `cmd/bd/sync.go:461-462`). */
	static final PUSH_RACE_PATTERN = ~/behind|fast.?forward|not\s+(an\s+)?ancestor|stale\s+info|fetch\s+first|contains\s+work\s+that\s+you\s+do\s+not\s+have/i;

	/** Bare Dolt `Error 1105: no remote` matcher (`bareNoRemotePattern`, `cmd/bd/sync.go:535`). */
	static final BARE_NO_REMOTE_PATTERN = ~/\bno remote\b/i;

	/** Creates a zero-initialized `SyncOutcome` with the given `status`. */
	public static function emptyOutcome(status:String = STATUS_OK):SyncOutcome {
		return {
			status: status,
			attempts: 0,
			conflicts: [],
			conflictsPreexisting: false,
			conflictsLive: false,
			rowsCorrected: 0,
			pulled: false,
			pushed: false,
			pushSkipped: false,
			lastPushError: "",
			lastRecomputeError: "",
			discardedPullError: "",
			transients: [],
			dirtyGraphFingerprint: "",
			dirtyGraphStuckTicks: 0,
			constraintViolations: []
		};
	}

	/** Creates a zero-initialized `SyncState` representing no armed stuck marker. */
	public static function emptySyncState():SyncState {
		return {
			dirtyGraphFingerprint: "",
			stuckTicks: 0,
			firstSeen: ""
		};
	}

	/** Reports whether any transient failure recorded on `outcome` has `kind` (`syncOutcome.sawTransient`). */
	public static function sawTransient(outcome:SyncOutcome, kind:String):Bool {
		for (t in outcome.transients) {
			if (t.kind == kind)
				return true;
		}
		return false;
	}

	/**
		Maps a final `SyncOutcome.status` to its upstream process exit code using
		the reserved `ExitObservation` taxonomy (`cmd/bd/sync.go:860-869`).
	**/
	public static function exitCodeForStatus(status:String):Int {
		return switch status {
			case STATUS_CONFLICT: exitStatus(SyncConflict);
			case STATUS_RETRIES_EXHAUSTED: exitStatus(SyncRetriesExhausted);
			case STATUS_DIRTY_STUCK: exitStatus(SyncDirtyStuck);
			case _: EXIT_SYNC_OK;
		};
	}

	/**
		Executes the full `bd sync` federation loop (`runSyncLoop`, `cmd/bd/sync.go:238-397`):
		pre-flight conflict check -> bounded `pull -> positive conflict union ->
		unconditional guarded recompute-blocked -> push` retry cycle.
	**/
	public static function runSyncLoop(deps:SyncLoopDeps, maxAttempts:Int):SyncLoopRunResult {
		final limit = maxAttempts < 1 ? 1 : maxAttempts;
		final out = emptyOutcome(STATUS_OK);
		var evidenceSamples = new Array<String>();
		var evidenceUnavailable = false;

		function report(msg:String):Void {
			if (deps.progress != null)
				deps.progress(msg);
		}

		// Pre-flight: detect live conflicts left by a previous halted sync or manual merge.
		switch deps.conflicts() {
			case SyncConflictsError(err):
				return {outcome: out, error: 'conflict check: $err'};
			case SyncConflictsOk(rawPre):
				final preConflicts = conflictTablesFromNames(rawPre);
				if (preConflicts.length > 0) {
					out.status = STATUS_CONFLICT;
					out.conflicts = preConflicts;
					out.conflictsPreexisting = true;
					out.conflictsLive = true;
					return {outcome: out, error: null};
				}
		}

		for (attempt in 1...limit + 1) {
			if (deps.checkCanceled != null) {
				final cancelErr = deps.checkCanceled();
				if (cancelErr != null)
					return {outcome: out, error: cancelErr};
			}
			out.attempts = attempt;
			report('pull (attempt $attempt/$limit)');

			var merged = new Array<String>();
			var pullErr:Null<String> = null;
			switch deps.pull() {
				case SyncPullOk:
				case SyncPullConflicts(rawMerged):
					final tables = conflictTablesFromNames(rawMerged);
					if (tables.length > 0)
						merged = tables;
					else
						pullErr = "merge conflicts reported with no conflicted tables";
				case SyncPullError(err):
					pullErr = err;
			}

			// Positive conflict check runs whether or not pull erred, unioned with merge-captured tables.
			var live = new Array<String>();
			var conflictErr:Null<String> = null;
			switch deps.conflicts() {
				case SyncConflictsOk(rawLive):
					live = conflictTablesFromNames(rawLive);
				case SyncConflictsError(err):
					conflictErr = err;
			}

			final conflicts = unionTables(merged, live);
			if (conflicts.length > 0) {
				out.status = STATUS_CONFLICT;
				out.conflicts = conflicts;
				out.conflictsLive = live.length > 0;
				if (pullErr != null && merged.length == 0)
					out.discardedPullError = pullErr;
				return {outcome: out, error: null};
			}
			if (pullErr != null)
				return {outcome: out, error: 'pull: $pullErr'};
			if (conflictErr != null)
				return {outcome: out, error: 'conflict check: $conflictErr'};

			report("recompute-blocked");
			switch deps.recompute() {
				case SyncRecomputeError(err):
					return {outcome: out, error: 'recompute-blocked: $err'};
				case SyncRecomputeDirtyGraph(err):
					out.lastRecomputeError = err;
					out.lastPushError = "";
					out.transients.push({
						attempt: attempt,
						kind: TRANSIENT_DIRTY_GRAPH,
						error: err
					});

					// Observe dirty-graph fingerprint for cross-tick stuck detection.
					if (deps.dirtyFingerprint == null) {
						evidenceUnavailable = true;
					} else {
						switch deps.dirtyFingerprint() {
							case SyncFingerprintError(_):
								evidenceUnavailable = true;
							case SyncFingerprintOk(fp):
								if (fp == "") evidenceUnavailable = true; else evidenceSamples.push(fp);
						}
					}

					// Positive immediate escalation on graph-table constraint violations (exit 4).
					final violations = graphConstraintViolations(deps);
					if (violations.length > 0) {
						out.status = STATUS_DIRTY_STUCK;
						out.constraintViolations = violations;
						report("recompute-blocked: constraint violations on the dirty graph table(s) — escalating");
						return {outcome: out, error: null};
					}

					report("recompute-blocked: working set dirty (concurrent writer) — re-pulling and retrying");
					continue;
				case SyncRecomputeOk(corrected):
					out.lastRecomputeError = "";
					// Working set demonstrably advanced; drop earlier dirty-graph samples.
					evidenceSamples = new Array<String>();
					evidenceUnavailable = false;
					out.rowsCorrected += corrected;
					out.pulled = true;
			}

			report("push");
			switch deps.push() {
				case SyncPushOk:
					out.status = STATUS_OK;
					out.pushed = true;
					out.lastPushError = "";
					return {outcome: out, error: null};
				case SyncPushError(pushErr):
					if (!isPushRaceErr(pushErr))
						return {outcome: out, error: 'push: $pushErr'};
					out.lastPushError = pushErr;
					out.transients.push({
						attempt: attempt,
						kind: TRANSIENT_PUSH_RACE,
						error: pushErr
					});
					report("push race (non-fast-forward) — re-pulling and retrying");
			}
		}

		out.status = STATUS_RETRIES_EXHAUSTED;
		out.dirtyGraphFingerprint = foldDirtyEvidence(evidenceSamples, evidenceUnavailable);
		return {outcome: out, error: null};
	}

	/**
		Folds this run's dirty-graph evidence against the previous persisted
		`.beads/sync-state.json` marker and reports the next marker plus whether
		this run escalates to `dirty-stuck` (`classifyDirtyProgress`,
		`cmd/bd/sync.go:1130-1147`).
	**/
	public static function classifyDirtyProgress(out:SyncOutcome, prev:Null<SyncState>, nowIso:String):DirtyProgressDecision {
		final blocked = out.status == STATUS_RETRIES_EXHAUSTED && out.lastRecomputeError != "" && out.dirtyGraphFingerprint != "";
		if (!blocked)
			return {next: emptySyncState(), stuck: false};

		var stuckTicks = 1;
		var firstSeen = nowIso;
		if (prev != null && prev.dirtyGraphFingerprint == out.dirtyGraphFingerprint) {
			stuckTicks = prev.stuckTicks + 1;
			if (prev.firstSeen != "" && prev.firstSeen != ZERO_TIME_RFC3339)
				firstSeen = prev.firstSeen;
		}
		return {
			next: {
				dirtyGraphFingerprint: out.dirtyGraphFingerprint,
				stuckTicks: stuckTicks,
				firstSeen: firstSeen
			},
			stuck: stuckTicks >= SYNC_STUCK_TICKS
		};
	}

	/**
		Applies `classifyDirtyProgress` directly to `out` in-place and returns the
		next `SyncState` to persist (`applyDirtyProgress`, `cmd/bd/sync.go:1162-1167`).
	**/
	public static function applyDirtyProgressInPlace(out:SyncOutcome, prev:Null<SyncState>, nowIso:String):SyncState {
		final decision = classifyDirtyProgress(out, prev, nowIso);
		out.dirtyGraphStuckTicks = decision.next.stuckTicks;
		if (decision.stuck)
			out.status = STATUS_DIRTY_STUCK;
		return decision.next;
	}

	/**
		Encodes `SyncState` into compact JSON matching Go's `json.Marshal(&syncState)`
		for `.beads/sync-state.json` (`cmd/bd/sync.go:1115-1121, 1192`).
	**/
	public static function encodeSyncStateJson(state:SyncState):String {
		final fields = new Array<String>();
		if (state.dirtyGraphFingerprint != "")
			fields.push('"dirty_graph_fingerprint":${Json.stringify(state.dirtyGraphFingerprint)}');
		if (state.stuckTicks != 0)
			fields.push('"stuck_ticks":${state.stuckTicks}');
		if (state.firstSeen != "" && state.firstSeen != ZERO_TIME_RFC3339)
			fields.push('"first_seen":${Json.stringify(state.firstSeen)}');
		return '{${fields.join(",")}}';
	}

	/**
		Decodes `.beads/sync-state.json` into `SyncState`, degrading any malformed
		or corrupt content to an empty marker so the detector never breaks a sync
		(`loadSyncState`, `cmd/bd/sync.go:1170-1180`).
	**/
	public static function decodeSyncStateJson(raw:String):SyncState {
		if (raw == null || StringTools.trim(raw) == "")
			return emptySyncState();
		final parsed:Dynamic = try {
			Json.parse(raw);
		} catch (_:haxe.Exception) {
			return emptySyncState();
		};
		if (parsed == null || !Reflect.isObject(parsed))
			return emptySyncState();

		final fpVal:Dynamic = Reflect.field(parsed, "dirty_graph_fingerprint");
		final fp = Std.isOfType(fpVal, String) ? (fpVal : String) : "";

		final ticksVal:Dynamic = Reflect.field(parsed, "stuck_ticks");
		final ticks = if (Std.isOfType(ticksVal, Int)) {
			(ticksVal : Int);
		} else if (Std.isOfType(ticksVal, Float)) {
			final f:Float = ticksVal;
			Math.isFinite(f) ? Std.int(f) : 0;
		} else {
			0;
		};

		final firstVal:Dynamic = Reflect.field(parsed, "first_seen");
		var firstSeen = Std.isOfType(firstVal, String) ? (firstVal : String) : "";
		if (firstSeen == ZERO_TIME_RFC3339)
			firstSeen = "";

		return {
			dirtyGraphFingerprint: fp,
			stuckTicks: ticks,
			firstSeen: firstSeen
		};
	}

	/**
		Reports whether `table` is one of the version-controlled graph tables
		guarded by `RecomputeAllBlocked` (`issueops.IsBlockedRecomputeGraphTable`).
	**/
	public static function isBlockedRecomputeGraphTable(table:String):Bool {
		return BLOCKED_RECOMPUTE_GRAPH_TABLES.indexOf(table) >= 0;
	}

	/**
		Reports whether `column` is a `dolt_diff` commit-metadata column excluded
		from `DirtyGraphFingerprint` (`issueops/blocked_consistency.go:213-220`).
	**/
	public static function isDiffCommitMetadataColumn(column:String):Bool {
		return switch column.toLowerCase() {
			case "from_commit" | "to_commit" | "from_commit_date" | "to_commit_date": true;
			case _: false;
		};
	}

	/**
		Computes the order-independent SHA-256 table signature for
		`DirtyGraphFingerprint` (`dirtyGraphTableSignature`,
		`internal/storage/issueops/blocked_consistency.go:160-192`).
	**/
	public static function computeDirtyTableSignature(columns:Array<String>, rows:Array<Array<Null<String>>>):String {
		final rowBytes = new Array<Bytes>();
		for (row in rows) {
			final buf = new BytesBuffer();
			for (i in 0...columns.length) {
				final col = columns[i];
				if (isDiffCommitMetadataColumn(col))
					continue;
				buf.addString(col);
				buf.addByte("=".code);
				final val = i < row.length ? row[i] : null;
				buf.addString(val == null ? "<nil>" : val);
				buf.addByte(0);
			}
			rowBytes.push(buf.getBytes());
		}
		rowBytes.sort(compareBytes);

		final all = new BytesBuffer();
		for (rb in rowBytes) {
			all.addBytes(rb, 0, rb.length);
			all.addByte(0xff);
		}
		return Sha256.make(all.getBytes()).toHex();
	}

	/**
		Reports whether `errMsg` indicates diverged histories with no common
		ancestor (`isDivergedHistoryErr`, `cmd/bd/dolt.go:353-361`).

		Note: intentionally narrower than `DoltRemoteRules.isDivergedHistoryError`
		so ordinary non-fast-forward push races are NOT misclassified as hard
		divergence (`cmd/bd/sync.go:472-480`).
	**/
	public static function isSyncDivergedHistoryErr(errMsg:String):Bool {
		if (errMsg == null || errMsg == "")
			return false;
		final lower = errMsg.toLowerCase();
		return lower.indexOf("no common ancestor") >= 0
			|| lower.indexOf("can't find common ancestor") >= 0
			|| lower.indexOf("cannot find common ancestor") >= 0;
	}

	/**
		Reports whether a push error indicates another replica won the push race
		(`isPushRaceErr`, `cmd/bd/sync.go:461-480`).

		Excludes hard divergence (no common ancestor) and ancestor PK mismatch,
		and never treats a bare "rejected" as a retryable race.
	**/
	public static function isPushRaceErr(errMsg:String):Bool {
		if (errMsg == null || errMsg == "")
			return false;
		if (isSyncDivergedHistoryErr(errMsg) || DoltRemoteRules.isAncestorPkMismatchError(errMsg))
			return false;
		return PUSH_RACE_PATTERN.match(errMsg);
	}

	/**
		Reports whether `errMsg` matches upstream `isRemoteNotFoundErr`
		(`cmd/bd/dolt.go:192-198`): contains both `"remote"` and `"not found"`.
	**/
	public static function isSyncRemoteNotFoundErr(errMsg:String):Bool {
		if (errMsg == null || errMsg == "")
			return false;
		final lower = errMsg.toLowerCase();
		return lower.indexOf("remote") >= 0 && lower.indexOf("not found") >= 0;
	}

	/**
		Reports whether a sync failure sounds like the benign unconfigured-remote
		case (`isNoRemoteConfiguredErr`, `cmd/bd/sync.go:535-551`).

		Strict superset of `isSyncRemoteNotFoundErr`, additionally matching Dolt's
		bare `Error 1105: no remote`. Always paired with a structural empty-remotes
		confirmation before exiting 0.
	**/
	public static function isNoRemoteConfiguredErr(errMsg:String):Bool {
		if (errMsg == null || errMsg == "")
			return false;
		return isSyncRemoteNotFoundErr(errMsg) || BARE_NO_REMOTE_PATTERN.match(errMsg);
	}

	/**
		Normalizes raw conflicted table names (`""` -> `"(unknown)"`), deduplicates,
		and sorts lexicographically (`conflictTables`, `cmd/bd/sync.go:599-615`).
	**/
	public static function conflictTablesFromNames(rawTables:Array<String>):Array<String> {
		final seen = new Map<String, Bool>();
		final out = new Array<String>();
		for (raw in rawTables) {
			final name = (raw == null || raw == "") ? "(unknown)" : raw;
			if (seen.exists(name))
				continue;
			seen.set(name, true);
			out.push(name);
		}
		out.sort(compareStrings);
		return out;
	}

	/**
		Merges two conflicted-table lists, deduplicated and sorted lexicographically
		(`unionTables`, `cmd/bd/sync.go:578-595`).
	**/
	public static function unionTables(a:Array<String>, b:Array<String>):Array<String> {
		if (a.length == 0 && b.length == 0)
			return [];
		final seen = new Map<String, Bool>();
		final out = new Array<String>();
		for (list in [a, b]) {
			for (name in list) {
				if (seen.exists(name))
					continue;
				seen.set(name, true);
				out.push(name);
			}
		}
		out.sort(compareStrings);
		return out;
	}

	/**
		Formats the `ErrBlockedRecomputeDirtyGraph` error text naming the sorted
		dirty graph tables (`GuardBlockedRecomputeWorkingSet`,
		`internal/storage/issueops/blocked_consistency.go:47-48`).
	**/
	public static function formatDirtyGraphError(dirtyTables:Array<String>):String {
		final sorted = dirtyTables.copy();
		sorted.sort(compareStrings);
		return '${ERR_BLOCKED_RECOMPUTE_DIRTY_GRAPH}: commit or discard pending changes to ${sorted.join(", ")} first';
	}

	static function foldDirtyEvidence(samples:Array<String>, unavailable:Bool):String {
		if (unavailable || samples.length == 0)
			return "";
		final first = samples[0];
		for (i in 1...samples.length) {
			if (samples[i] != first)
				return "";
		}
		return first;
	}

	static function graphConstraintViolations(deps:SyncLoopDeps):Array<SyncConstraintViolation> {
		if (deps.mergeBlockers == null)
			return [];
		return switch deps.mergeBlockers() {
			case SyncMergeBlockersError(_):
				[];
			case SyncMergeBlockersOk(blockers):
				final out = new Array<SyncConstraintViolation>();
				for (v in blockers.constraintViolations) {
					if (isBlockedRecomputeGraphTable(v.table))
						out.push(v);
				}
				out;
		};
	}

	static function compareStrings(a:String, b:String):Int {
		return a < b ? -1 : a > b ? 1 : 0;
	}

	static function compareBytes(a:Bytes, b:Bytes):Int {
		final minLen = a.length < b.length ? a.length : b.length;
		for (i in 0...minLen) {
			final ba = a.get(i);
			final bb = b.get(i);
			if (ba != bb)
				return ba < bb ? -1 : 1;
		}
		return a.length < b.length ? -1 : a.length > b.length ? 1 : 0;
	}
}
