import beadshx.cli.SyncView;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.diagnostic.DiagnosticCode.diagnosticContract;
import beadshx.diagnostic.ExitObservation;
import beadshx.diagnostic.ExitObservation.exitStatus;
import beadshx.remote.SyncLoopRules;
import beadshx.remote.SyncLoopRules.SyncConflictsStepResult;
import beadshx.remote.SyncLoopRules.SyncFingerprintStepResult;
import beadshx.remote.SyncLoopRules.SyncLoopDeps;
import beadshx.remote.SyncLoopRules.SyncMergeBlockersStepResult;
import beadshx.remote.SyncLoopRules.SyncOutcome;
import beadshx.remote.SyncLoopRules.SyncPullStepResult;
import beadshx.remote.SyncLoopRules.SyncPushStepResult;
import beadshx.remote.SyncLoopRules.SyncRecomputeStepResult;
import beadshx.remote.SyncLoopRules.SyncState;
import beadshx.store.JsonValue;
import beadshx.store.JsonValue.ParsedJsonValue;
import haxe.Json;

/**
	Pure target-neutral unit test suite for `SyncLoopRules` and `SyncView`
	(`beadshx-m13-04` Slice 2).
**/
class Main {
	static var passed:Int = 0;

	static function assertTrue(cond:Bool, label:String):Void {
		if (!cond)
			throw 'FAIL: $label';
		passed++;
	}

	static function assertEq<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw 'FAIL ($label): expected <$expected>, got <$actual>';
		passed++;
	}

	static function assertArrEq(actual:Array<String>, expected:Array<String>, label:String):Void {
		assertEq(actual.join(","), expected.join(","), label);
	}

	static function main():Void {
		testExitCodesAndDiagnosticContracts();
		testClassifiersAndFingerprinting();
		testHappyPathAndNoPush();
		testConflictDetectionAndUnion();
		testPushRaceRetriesAndExhaustion();
		testDirtyGraphRetriesAndCrossTickStuck();
		testPositiveConstraintViolationEscalation();
		testCancellationAndHardErrors();
		testSyncStateCodec();
		testSyncViewHelpJsonAndHuman();
		Sys.println('sync_loop: PASS ($passed assertions)');
	}

	static function testExitCodesAndDiagnosticContracts():Void {
		assertEq(SyncLoopRules.exitCodeForStatus(SyncLoopRules.STATUS_OK), 0, "ok exit 0");
		assertEq(SyncLoopRules.exitCodeForStatus(SyncLoopRules.STATUS_DISABLED), 0, "disabled exit 0");
		assertEq(SyncLoopRules.exitCodeForStatus(SyncLoopRules.STATUS_NO_REMOTE), 0, "no-remote exit 0");
		assertEq(SyncLoopRules.exitCodeForStatus(SyncLoopRules.STATUS_CONFLICT), 2, "conflict exit 2");
		assertEq(SyncLoopRules.exitCodeForStatus(SyncLoopRules.STATUS_RETRIES_EXHAUSTED), 3, "retries-exhausted exit 3");
		assertEq(SyncLoopRules.exitCodeForStatus(SyncLoopRules.STATUS_DIRTY_STUCK), 4, "dirty-stuck exit 4");

		assertEq(exitStatus(diagnosticContract(ConflictSync).exit), SyncLoopRules.EXIT_SYNC_CONFLICT, "ConflictSync == 2");
		assertEq(exitStatus(diagnosticContract(ConflictSyncRetriesExhausted).exit), SyncLoopRules.EXIT_SYNC_RETRIES_EXHAUSTED,
			"ConflictSyncRetriesExhausted == 3");
		assertEq(exitStatus(diagnosticContract(ConflictSyncDirtyStuck).exit), SyncLoopRules.EXIT_SYNC_DIRTY_STUCK, "ConflictSyncDirtyStuck == 4");
	}

	static function testClassifiersAndFingerprinting():Void {
		// Exact push-race cases from cmd/bd/sync_test.go:TestIsPushRaceErr.
		assertTrue(!SyncLoopRules.isPushRaceErr(""), "empty not push race");
		assertTrue(SyncLoopRules.isPushRaceErr("local branch is behind remote"), "behind");
		assertTrue(SyncLoopRules.isPushRaceErr("hint: Updates were rejected because the tip of your current branch is behind its remote counterpart"),
			"behind its remote counterpart");
		assertTrue(SyncLoopRules.isPushRaceErr("push failed: non-fast-forward update"), "hyphenated fast-forward");
		assertTrue(SyncLoopRules.isPushRaceErr("updates were not fast forward"), "spaced fast forward");
		assertTrue(SyncLoopRules.isPushRaceErr("not a fastforward push"), "fastforward");
		assertTrue(SyncLoopRules.isPushRaceErr("PUSH FAILED: NON-FAST-FORWARD"), "uppercase non-fast-forward");
		assertTrue(SyncLoopRules.isPushRaceErr("remote branch is not an ancestor"), "not an ancestor");
		assertTrue(SyncLoopRules.isPushRaceErr("! [rejected] main -> main (stale info)"), "stale info");
		assertTrue(SyncLoopRules.isPushRaceErr("! [rejected] main -> main (fetch first)"), "fetch first");
		assertTrue(SyncLoopRules.isPushRaceErr("the remote contains work that you do not have locally"), "contains work");

		// Permanent rejections and hard divergence must NEVER be retried as push races.
		assertTrue(!SyncLoopRules.isPushRaceErr("push to remote rejected"), "bare rejection not race");
		assertTrue(!SyncLoopRules.isPushRaceErr("remote rejected: refs/heads/main is a protected branch"), "protected branch not race");
		assertTrue(!SyncLoopRules.isPushRaceErr("push rejected by pre-receive hook"), "pre-receive hook not race");
		assertTrue(!SyncLoopRules.isPushRaceErr("dial tcp: connection refused"), "transport not race");
		assertTrue(!SyncLoopRules.isPushRaceErr("permission denied"), "auth not race");
		assertTrue(!SyncLoopRules.isPushRaceErr("merge failed: no common ancestor"), "no common ancestor not race");
		assertTrue(!SyncLoopRules.isPushRaceErr("cannot find common ancestor for merge"), "cannot find common ancestor not race");
		assertTrue(!SyncLoopRules.isPushRaceErr("push to remote: no common ancestor (non-fast-forward)"),
			"wrapped divergence excluded even with fast-forward text");
		assertTrue(!SyncLoopRules.isPushRaceErr("cannot merge with different primary key sets on table 'issues' (behind)"), "pk mismatch excluded");

		// Exact no-remote cases from cmd/bd/sync_test.go:TestIsNoRemoteConfiguredErr.
		assertTrue(!SyncLoopRules.isNoRemoteConfiguredErr(""), "empty not no-remote");
		assertTrue(SyncLoopRules.isNoRemoteConfiguredErr("fetch from origin/main: Error 1105: no remote"), "bare no remote");
		assertTrue(SyncLoopRules.isNoRemoteConfiguredErr('remote "mini" not found'), "remote not found");
		assertTrue(SyncLoopRules.isNoRemoteConfiguredErr("not found: remote origin"), "not found remote after");
		assertTrue(SyncLoopRules.isNoRemoteConfiguredErr("Error 1105: NO REMOTE"), "uppercase NO REMOTE");
		assertTrue(!SyncLoopRules.isNoRemoteConfiguredErr("remote repository does not exist"), "remote repo missing false");
		assertTrue(!SyncLoopRules.isNoRemoteConfiguredErr("permission denied"), "auth false");
		assertTrue(!SyncLoopRules.isNoRemoteConfiguredErr("dial tcp: connection refused"), "transport false");
		assertTrue(SyncLoopRules.isNoRemoteConfiguredErr("branch main not found on remote-tracking ref"), "branch missing matches hint");
		assertTrue(!SyncLoopRules.isSyncRemoteNotFoundErr("Error 1105: no remote"), "narrower remote-not-found rejects bare no remote");
		assertTrue(SyncLoopRules.isSyncRemoteNotFoundErr('remote "origin" not found'), "narrower remote-not-found accepts remote not found");

		// Dirty-graph table allowlist and SHA-256 signature properties.
		assertTrue(SyncLoopRules.isBlockedRecomputeGraphTable("issues"), "issues is graph table");
		assertTrue(SyncLoopRules.isBlockedRecomputeGraphTable("dependencies"), "dependencies is graph table");
		assertTrue(!SyncLoopRules.isBlockedRecomputeGraphTable("labels"), "labels not graph table");
		assertTrue(!SyncLoopRules.isBlockedRecomputeGraphTable("wisps"), "wisps not graph table");

		final cols = [
			"from_commit",
			"to_commit",
			"from_commit_date",
			"to_commit_date",
			"to_id",
			"to_title"
		];
		final sigA = SyncLoopRules.computeDirtyTableSignature(cols, [
			["head1", null, "2026-01-01", null, "bd-2", "Second"],
			["head1", null, "2026-01-01", null, "bd-1", "First"]
		]);
		final sigAReorderedNewHead = SyncLoopRules.computeDirtyTableSignature(cols, [
			["head99", "work", "2026-02-02", "2026-02-03", "bd-1", "First"],
			["head99", "work", "2026-02-02", "2026-02-03", "bd-2", "Second"]
		]);
		final sigB = SyncLoopRules.computeDirtyTableSignature(cols, [
			["head1", null, "2026-01-01", null, "bd-1", "First"],
			["head1", null, "2026-01-01", null, "bd-2", "Edited"]
		]);
		final sigNull = SyncLoopRules.computeDirtyTableSignature(["to_id", "to_notes"], [["bd-1", null]]);
		final sigEmpty = SyncLoopRules.computeDirtyTableSignature(["to_id", "to_notes"], [["bd-1", ""]]);
		assertEq(sigA.length, 64, "sha256 hex length 64");
		assertEq(sigA, sigAReorderedNewHead, "signature order-independent and ignores commit metadata");
		assertTrue(sigA != sigB, "signature sensitive to row change");
		assertTrue(sigNull != sigEmpty, "signature distinguishes SQL NULL from empty string");
	}

	static function testHappyPathAndNoPush():Void {
		final steps = new Array<String>();
		final res = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(2),
			push: () -> SyncPushOk,
			progress: s -> steps.push(s)
		}, 3);

		assertEq(res.error, null, "happy path no error");
		assertEq(res.outcome.status, SyncLoopRules.STATUS_OK, "happy path status ok");
		assertEq(res.outcome.attempts, 1, "happy path 1 attempt");
		assertEq(res.outcome.rowsCorrected, 2, "happy path rows corrected");
		assertTrue(res.outcome.pulled, "happy path pulled");
		assertTrue(res.outcome.pushed, "happy path pushed");
		assertTrue(!res.outcome.pushSkipped, "happy path pushSkipped false");
		assertArrEq(steps, ["pull (attempt 1/3)", "recompute-blocked", "push"], "happy path progress steps");

		// Simulate no-push adjustment matching SyncCommand.
		final noPushOut = res.outcome;
		noPushOut.pushed = false;
		noPushOut.pushSkipped = true;
		assertEq(SyncLoopRules.exitCodeForStatus(noPushOut.status), 0, "no-push exits 0");
		assertTrue(!noPushOut.pushed && noPushOut.pushSkipped, "no-push flags set");
	}

	static function testConflictDetectionAndUnion():Void {
		// 1. Pre-existing live conflicts halt BEFORE pull/recompute/push.
		var pulls = 0;
		var recomputes = 0;
		var pushes = 0;
		final pre = SyncLoopRules.runSyncLoop({
			pull: () -> {
				pulls++;
				SyncPullOk;
			},
			conflicts: () -> SyncConflictsOk(["issues", "dependencies", "issues"]),
			recompute: () -> {
				recomputes++;
				SyncRecomputeOk(0);
			},
			push: () -> {
				pushes++;
				SyncPushOk;
			}
		}, 3);
		assertEq(pre.error, null, "preexisting conflict not hard error");
		assertEq(pre.outcome.status, SyncLoopRules.STATUS_CONFLICT, "preexisting status conflict");
		assertEq(pre.outcome.attempts, 0, "preexisting 0 attempts");
		assertArrEq(pre.outcome.conflicts, ["dependencies", "issues"], "preexisting sorted deduped");
		assertTrue(pre.outcome.conflictsPreexisting, "preexisting flag true");
		assertTrue(pre.outcome.conflictsLive, "preexisting live flag true");
		assertEq(pulls, 0, "preexisting skipped pull");
		assertEq(recomputes, 0, "preexisting skipped recompute");
		assertEq(pushes, 0, "preexisting skipped push");

		// 2. Captured-only conflict (aborted embedded SQL merge: dolt_conflicts empty after pull).
		final captured = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullConflicts(["issues"]),
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(0),
			push: () -> SyncPushOk
		}, 3);
		assertEq(captured.error, null, "captured conflict not hard error");
		assertEq(captured.outcome.status, SyncLoopRules.STATUS_CONFLICT, "captured status conflict");
		assertArrEq(captured.outcome.conflicts, ["issues"], "captured table");
		assertTrue(!captured.outcome.conflictsPreexisting, "captured not preexisting");
		assertTrue(!captured.outcome.conflictsLive, "captured merge aborted -> conflictsLive false");
		assertEq(captured.outcome.discardedPullError, "", "captured has no discarded pull error");

		// 3. Union of captured + live tables, plus empty table name normalized to "(unknown)".
		var conflictCall = 0;
		final unionRes = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullConflicts(["issues"]),
			conflicts: () -> {
				conflictCall++;
				conflictCall == 1 ? SyncConflictsOk([]) : SyncConflictsOk(["", "dependencies", "issues"]);
			},
			recompute: () -> SyncRecomputeOk(0),
			push: () -> SyncPushOk
		}, 3);
		assertEq(unionRes.outcome.status, SyncLoopRules.STATUS_CONFLICT, "union status conflict");
		assertArrEq(unionRes.outcome.conflicts, ["(unknown)", "dependencies", "issues"], "union sorted with (unknown)");
		assertTrue(unionRes.outcome.conflictsLive, "union live true because live was non-empty");

		// 4. Transport pull error racing a live conflict populates discarded_pull_error.
		var liveCall = 0;
		final raced = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullError("dial tcp: connection refused"),
			conflicts: () -> {
				liveCall++;
				liveCall == 1 ? SyncConflictsOk([]) : SyncConflictsOk(["issues"]);
			},
			recompute: () -> SyncRecomputeOk(0),
			push: () -> SyncPushOk
		}, 3);
		assertEq(raced.error, null, "raced live conflict returns conflict outcome");
		assertEq(raced.outcome.status, SyncLoopRules.STATUS_CONFLICT, "raced status conflict");
		assertTrue(raced.outcome.conflictsLive, "raced live true");
		assertEq(raced.outcome.discardedPullError, "dial tcp: connection refused", "discarded pull error preserved");

		// 5. Empty SyncPullConflicts([]) must NOT vanish into a clean pull.
		final emptyMce = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullConflicts([]),
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(0),
			push: () -> SyncPushOk
		}, 3);
		assertTrue(emptyMce.error != null && emptyMce.error.indexOf("pull:") == 0, "empty MergeConflictsError surfaces pull error");
	}

	static function testPushRaceRetriesAndExhaustion():Void {
		// 1. Push race on attempt 1, succeeds on attempt 2, rowsCorrected summed.
		var pushCalls = 0;
		var recomputeCalls = 0;
		final recovered = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> {
				recomputeCalls++;
				SyncRecomputeOk(recomputeCalls == 1 ? 1 : 3);
			},
			push: () -> {
				pushCalls++;
				pushCalls == 1 ? SyncPushError("branch is behind its remote counterpart") : SyncPushOk;
			}
		}, 3);
		assertEq(recovered.error, null, "push race retry no error");
		assertEq(recovered.outcome.status, SyncLoopRules.STATUS_OK, "push race retry ok");
		assertEq(recovered.outcome.attempts, 2, "push race retry attempts=2");
		assertEq(recovered.outcome.rowsCorrected, 4, "rows corrected summed across attempts");
		assertTrue(recovered.outcome.pushed, "pushed true after recovery");
		assertEq(recovered.outcome.lastPushError, "", "lastPushError cleared on success");
		assertEq(recovered.outcome.transients.length, 1, "1 transient recorded");
		assertEq(recovered.outcome.transients[0].kind, SyncLoopRules.TRANSIENT_PUSH_RACE, "transient kind push-race");
		assertEq(recovered.outcome.transients[0].attempt, 1, "transient attempt 1");

		// 2. Push race exhausts all 3 attempts -> exit 3.
		final exhausted = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(0),
			push: () -> SyncPushError("! [rejected] main -> main (non-fast-forward)")
		}, 3);
		assertEq(exhausted.error, null, "exhausted not exit 1");
		assertEq(exhausted.outcome.status, SyncLoopRules.STATUS_RETRIES_EXHAUSTED, "status retries-exhausted");
		assertEq(SyncLoopRules.exitCodeForStatus(exhausted.outcome.status), 3, "exit 3");
		assertEq(exhausted.outcome.attempts, 3, "attempts 3");
		assertTrue(!exhausted.outcome.pushed, "pushed false");
		assertEq(exhausted.outcome.lastPushError, "! [rejected] main -> main (non-fast-forward)", "lastPushError kept");
		assertEq(exhausted.outcome.lastRecomputeError, "", "lastRecomputeError empty");
		assertEq(exhausted.outcome.transients.length, 3, "3 push-race transients");

		// 3. Push race on attempt 1 then conflict on attempt 2 sets pulled=true.
		var pullIdx = 0;
		final raceThenConflict = SyncLoopRules.runSyncLoop({
			pull: () -> {
				pullIdx++;
				pullIdx == 1 ? SyncPullOk : SyncPullConflicts(["issues"]);
			},
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(1),
			push: () -> SyncPushError("stale info")
		}, 3);
		assertEq(raceThenConflict.outcome.status, SyncLoopRules.STATUS_CONFLICT, "race then conflict exits conflict");
		assertTrue(raceThenConflict.outcome.pulled, "pulled true from earlier attempt");
		assertEq(raceThenConflict.outcome.attempts, 2, "attempts 2");

		// 4. Non-positive maxAttempts floors at 1.
		var floorPushes = 0;
		final floored = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(0),
			push: () -> {
				floorPushes++;
				SyncPushError("fetch first");
			}
		}, 0);
		assertEq(floorPushes, 1, "maxAttempts=0 floors to 1");
		assertEq(floored.outcome.attempts, 1, "floored attempts 1");
		assertEq(floored.outcome.status, SyncLoopRules.STATUS_RETRIES_EXHAUSTED, "floored retries-exhausted");
	}

	static function testDirtyGraphRetriesAndCrossTickStuck():Void {
		final dirtyErr = SyncLoopRules.formatDirtyGraphError(["issues"]);

		// 1. Identical dirty fingerprint across all attempts folds into DirtyGraphFingerprint.
		var fpCalls = 0;
		final stuckRun = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk,
			dirtyFingerprint: () -> {
				fpCalls++;
				SyncFingerprintOk("issues:aaa");
			}
		}, 3);
		assertEq(stuckRun.error, null, "dirty exhaustion no hard error");
		assertEq(stuckRun.outcome.status, SyncLoopRules.STATUS_RETRIES_EXHAUSTED, "loop itself returns retries-exhausted");
		assertEq(stuckRun.outcome.dirtyGraphFingerprint, "issues:aaa", "identical fingerprint folded");
		assertEq(stuckRun.outcome.lastRecomputeError, dirtyErr, "lastRecomputeError set");
		assertEq(stuckRun.outcome.lastPushError, "", "lastPushError empty");
		assertEq(fpCalls, 3, "sampled once per blocked attempt");

		// Cross-tick progression: tick 1 -> tick 2 -> tick 3 escalates to exit 4!
		final t1 = "2026-12-26T06:00:00Z";
		final t2 = "2026-12-26T06:01:00Z";
		final t3 = "2026-12-26T06:02:00Z";
		final d1 = SyncLoopRules.classifyDirtyProgress(stuckRun.outcome, SyncLoopRules.emptySyncState(), t1);
		assertTrue(!d1.stuck, "tick 1 does not escalate");
		assertEq(d1.next.stuckTicks, 1, "tick 1 count=1");
		assertEq(d1.next.firstSeen, t1, "tick 1 firstSeen");

		final d2 = SyncLoopRules.classifyDirtyProgress(stuckRun.outcome, d1.next, t2);
		assertTrue(!d2.stuck, "tick 2 does not escalate");
		assertEq(d2.next.stuckTicks, 2, "tick 2 count=2");
		assertEq(d2.next.firstSeen, t1, "tick 2 preserves original firstSeen");

		final d3 = SyncLoopRules.classifyDirtyProgress(stuckRun.outcome, d2.next, t3);
		assertTrue(d3.stuck, "tick 3 escalates to dirty-stuck");
		assertEq(d3.next.stuckTicks, 3, "tick 3 count=3");
		assertEq(d3.next.firstSeen, t1, "tick 3 preserves original firstSeen");

		// applyDirtyProgressInPlace promotes outcome status to dirty-stuck (exit 4).
		final promoted = SyncLoopRules.applyDirtyProgressInPlace(stuckRun.outcome, d2.next, t3);
		assertEq(promoted.stuckTicks, 3, "promoted ticks 3");
		assertEq(stuckRun.outcome.dirtyGraphStuckTicks, 3, "outcome ticks 3");
		assertEq(stuckRun.outcome.status, SyncLoopRules.STATUS_DIRTY_STUCK, "outcome status dirty-stuck");
		assertEq(SyncLoopRules.exitCodeForStatus(stuckRun.outcome.status), 4, "promoted exits 4");

		// New fingerprint resets count back to 1 with new firstSeen.
		final otherFp = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_RETRIES_EXHAUSTED);
		otherFp.lastRecomputeError = dirtyErr;
		otherFp.dirtyGraphFingerprint = "issues:bbb";
		final resetNew = SyncLoopRules.classifyDirtyProgress(otherFp, d3.next, t3);
		assertTrue(!resetNew.stuck, "changed fingerprint does not escalate");
		assertEq(resetNew.next.stuckTicks, 1, "changed fingerprint resets to 1");
		assertEq(resetNew.next.dirtyGraphFingerprint, "issues:bbb", "new fingerprint stored");
		assertEq(resetNew.next.firstSeen, t3, "new fingerprint records new firstSeen");

		// Non-dirty outcomes (ok, conflict, push-race exhaustion, empty fingerprint) clear the marker.
		for (clearing in [
			SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_OK),
			SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_CONFLICT),
			{
				final o = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_RETRIES_EXHAUSTED);
				o.lastPushError = "non-fast-forward";
				o.dirtyGraphFingerprint = "issues:aaa";
				o;
			},
			{
				final o = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_RETRIES_EXHAUSTED);
				o.lastRecomputeError = dirtyErr;
				o;
			}
		]) {
			final cleared = SyncLoopRules.classifyDirtyProgress(clearing, d2.next, t3);
			assertTrue(!cleared.stuck, "clearing status never escalates");
			assertEq(cleared.next.dirtyGraphFingerprint, "", "marker fingerprint cleared");
			assertEq(cleared.next.stuckTicks, 0, "marker ticks cleared");
		}

		// 2. Moving fingerprints, empty sample, unavailable sample, or null hook produce "".
		final movingFps = ["issues:aaa", "issues:bbb", "issues:aaa"];
		var moveIdx = 0;
		final moving = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk,
			dirtyFingerprint: () -> SyncFingerprintOk(movingFps[moveIdx++])
		}, 3);
		assertEq(moving.outcome.dirtyGraphFingerprint, "", "moving fingerprints prove nothing");

		var errSampleIdx = 0;
		final middleErr = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk,
			dirtyFingerprint: () -> {
				errSampleIdx++;
				errSampleIdx == 2 ? SyncFingerprintError("timeout") : SyncFingerprintOk("issues:aaa");
			}
		}, 3);
		assertEq(middleErr.outcome.dirtyGraphFingerprint, "", "one failed sample disqualifies run");

		final cleanSample = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk,
			dirtyFingerprint: () -> SyncFingerprintOk("")
		}, 3);
		assertEq(cleanSample.outcome.dirtyGraphFingerprint, "", "clean sample proves nothing");

		final nilHook = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk
		}, 2);
		assertEq(nilHook.outcome.dirtyGraphFingerprint, "", "nil fingerprint hook proves nothing");

		// 3. Successful repair mid-run drops earlier dirty evidence AND mixed transients are both recorded.
		var recStep = 0;
		final dirtyThenRace = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> {
				recStep++;
				recStep == 1 ? SyncRecomputeDirtyGraph(dirtyErr) : SyncRecomputeOk(0);
			},
			push: () -> SyncPushError("non-fast-forward"),
			dirtyFingerprint: () -> SyncFingerprintOk("issues:aaa")
		}, 3);
		assertEq(dirtyThenRace.outcome.status, SyncLoopRules.STATUS_RETRIES_EXHAUSTED, "dirty then push race exhausted");
		assertEq(dirtyThenRace.outcome.dirtyGraphFingerprint, "", "successful repair dropped dirty evidence");
		assertEq(dirtyThenRace.outcome.lastRecomputeError, "", "lastRecomputeError cleared by successful repair");
		assertEq(dirtyThenRace.outcome.lastPushError, "non-fast-forward", "lastPushError names final attempt");
		assertTrue(SyncLoopRules.sawTransient(dirtyThenRace.outcome, SyncLoopRules.TRANSIENT_DIRTY_GRAPH), "saw dirty-graph");
		assertTrue(SyncLoopRules.sawTransient(dirtyThenRace.outcome, SyncLoopRules.TRANSIENT_PUSH_RACE), "saw push-race");
		assertEq(dirtyThenRace.outcome.transients.length, 3, "all 3 attempts recorded");

		// 4. Push race then dirty graph clears lastPushError and sets lastRecomputeError.
		var recStep2 = 0;
		final raceThenDirty = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> {
				recStep2++;
				recStep2 == 1 ? SyncRecomputeOk(0) : SyncRecomputeDirtyGraph(dirtyErr);
			},
			push: () -> SyncPushError("behind remote")
		}, 2);
		assertEq(raceThenDirty.outcome.lastPushError, "", "dirty attempt cleared lastPushError");
		assertEq(raceThenDirty.outcome.lastRecomputeError, dirtyErr, "final attempt dirty error kept");
		assertEq(raceThenDirty.outcome.transients.length, 2, "both transients recorded");
		assertEq(raceThenDirty.outcome.transients[0].kind, SyncLoopRules.TRANSIENT_PUSH_RACE, "first push-race");
		assertEq(raceThenDirty.outcome.transients[1].kind, SyncLoopRules.TRANSIENT_DIRTY_GRAPH, "second dirty-graph");
	}

	static function testPositiveConstraintViolationEscalation():Void {
		final dirtyErr = SyncLoopRules.formatDirtyGraphError(["issues", "dependencies"]);

		// 1. Graph-table constraint violations escalate immediately on attempt 1 -> exit 4!
		var pullCount = 0;
		final immediate = SyncLoopRules.runSyncLoop({
			pull: () -> {
				pullCount++;
				SyncPullOk;
			},
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk,
			mergeBlockers: () -> SyncMergeBlockersOk({
				merging: false,
				schemaConflictTables: [],
				constraintViolations: [
					{table: "labels", count: 1},
					{table: "issues", count: 3},
					{table: "dependencies", count: 2}
				]
			})
		}, 3);
		assertEq(immediate.error, null, "constraint violation escalation no hard error");
		assertEq(pullCount, 1, "escalated on very first attempt");
		assertEq(immediate.outcome.attempts, 1, "attempts=1");
		assertEq(immediate.outcome.status, SyncLoopRules.STATUS_DIRTY_STUCK, "status dirty-stuck");
		assertEq(SyncLoopRules.exitCodeForStatus(immediate.outcome.status), 4, "exit 4");
		assertEq(immediate.outcome.constraintViolations.length, 2, "filtered to graph tables only");
		assertEq(immediate.outcome.constraintViolations[0].table, "issues", "first violation issues");
		assertEq(immediate.outcome.constraintViolations[0].count, 3, "issues count 3");
		assertEq(immediate.outcome.constraintViolations[1].table, "dependencies", "second violation dependencies");
		assertEq(immediate.outcome.constraintViolations[1].count, 2, "dependencies count 2");

		// Cross-tick classifyDirtyProgress clears stale marker and leaves status dirty-stuck.
		final armed:SyncState = {dirtyGraphFingerprint: "issues:old", stuckTicks: 2, firstSeen: "2026-12-26T05:00:00Z"};
		final nextAfterViol = SyncLoopRules.applyDirtyProgressInPlace(immediate.outcome, armed, "2026-12-26T06:00:00Z");
		assertEq(nextAfterViol.dirtyGraphFingerprint, "", "positive violation clears cross-tick marker");
		assertEq(immediate.outcome.dirtyGraphStuckTicks, 0, "positive violation does not claim tick history");
		assertEq(immediate.outcome.status, SyncLoopRules.STATUS_DIRTY_STUCK, "status stays dirty-stuck");

		// 2. Non-graph-table violations alone do NOT escalate; loop retries normally.
		final nonGraph = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk,
			mergeBlockers: () -> SyncMergeBlockersOk({
				merging: false,
				schemaConflictTables: [],
				constraintViolations: [{table: "labels", count: 5}]
			})
		}, 2);
		assertEq(nonGraph.outcome.status, SyncLoopRules.STATUS_RETRIES_EXHAUSTED, "non-graph violation does not escalate");
		assertEq(nonGraph.outcome.attempts, 2, "retried full budget");

		// 3. Failing mergeBlockers probe degrades safely to retry (never escalates on unavailable evidence).
		final probeErr = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeDirtyGraph(dirtyErr),
			push: () -> SyncPushOk,
			mergeBlockers: () -> SyncMergeBlockersError("permission denied")
		}, 2);
		assertEq(probeErr.outcome.status, SyncLoopRules.STATUS_RETRIES_EXHAUSTED, "failed mergeBlockers falls back to retry");
		assertEq(probeErr.outcome.attempts, 2, "retried full budget on probe error");
	}

	static function testCancellationAndHardErrors():Void {
		// Cancellation between attempts stops without burning remaining budget.
		var attemptsSeen = 0;
		final canceled = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(0),
			push: () -> SyncPushError("non-fast-forward"),
			checkCanceled: () -> {
				attemptsSeen++;
				attemptsSeen >= 2 ? "context canceled" : null;
			}
		}, 5);
		assertEq(canceled.error, "context canceled", "cancellation error surfaced");
		assertEq(canceled.outcome.attempts, 1, "stopped before attempt 2");

		// Non-race push error fails immediately without retrying.
		var pushTries = 0;
		final permDenied = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeOk(0),
			push: () -> {
				pushTries++;
				SyncPushError("permission denied");
			}
		}, 3);
		assertEq(permDenied.error, "push: permission denied", "push step wrapped");
		assertEq(pushTries, 1, "non-race push error did not retry");

		// Hard recompute error fails immediately.
		final recFail = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsOk([]),
			recompute: () -> SyncRecomputeError("disk full"),
			push: () -> SyncPushOk
		}, 3);
		assertEq(recFail.error, "recompute-blocked: disk full", "recompute step wrapped");

		// Pre-flight conflict check error fails immediately.
		final preErr = SyncLoopRules.runSyncLoop({
			pull: () -> SyncPullOk,
			conflicts: () -> SyncConflictsError("db closed"),
			recompute: () -> SyncRecomputeOk(0),
			push: () -> SyncPushOk
		}, 3);
		assertEq(preErr.error, "conflict check: db closed", "conflict check wrapped");
	}

	static function testSyncStateCodec():Void {
		final original:SyncState = {
			dirtyGraphFingerprint: "issues:abc123 dependencies:def456",
			stuckTicks: 2,
			firstSeen: "2026-12-26T06:00:00Z"
		};
		final encoded = SyncLoopRules.encodeSyncStateJson(original);
		assertEq(encoded, '{"dirty_graph_fingerprint":"issues:abc123 dependencies:def456","stuck_ticks":2,"first_seen":"2026-12-26T06:00:00Z"}',
			"encoded sync-state.json matches Go json.Marshal");
		final decoded = SyncLoopRules.decodeSyncStateJson(encoded);
		assertEq(decoded.dirtyGraphFingerprint, original.dirtyGraphFingerprint, "round-trip fingerprint");
		assertEq(decoded.stuckTicks, 2, "round-trip ticks");
		assertEq(decoded.firstSeen, original.firstSeen, "round-trip first_seen");

		// Zero time and corrupt JSON degrade safely.
		final zeroTime = SyncLoopRules.decodeSyncStateJson('{"dirty_graph_fingerprint":"x","stuck_ticks":1,"first_seen":"0001-01-01T00:00:00Z"}');
		assertEq(zeroTime.firstSeen, "", "Go zero time decoded as empty");
		final corrupt = SyncLoopRules.decodeSyncStateJson("{not valid json");
		assertEq(corrupt.dirtyGraphFingerprint, "", "corrupt json fingerprint empty");
		assertEq(corrupt.stuckTicks, 0, "corrupt json ticks 0");
		final empty = SyncLoopRules.decodeSyncStateJson("");
		assertEq(empty.dirtyGraphFingerprint, "", "empty json fingerprint empty");
	}

	static function testSyncViewHelpJsonAndHuman():Void {
		// 1. Help page matches upstream Cobra wording & flag column alignment.
		final gflags = "Global Flags:\n      --json   Output in JSON format\n";
		final help = SyncView.syncHelp(gflags);
		assertTrue(help.indexOf("Run one full synchronization cycle against the Dolt remote.") == 0, "help starts with Long");
		assertTrue(help.indexOf("Usage:\n  bd sync [flags]") >= 0, "help usage line");
		assertTrue(help.indexOf("      --attempts int    Maximum pull/push attempts before reporting a transient retry exhaustion (exit 3) (default 3)") >= 0,
			"help --attempts default 3 aligned at col 24");
		assertTrue(help.indexOf("  -h, --help            help for sync") >= 0, "help -h aligned");
		assertTrue(help.indexOf("      --no-adopt        Never derive a Dolt remote from git origin (also BD_NO_REMOTE_ADOPT=1)") >= 0,
			"help --no-adopt aligned");
		assertTrue(help.indexOf("      --remote string   Sync with a specific named remote instead of the default") >= 0, "help --remote aligned");
		assertTrue(help.indexOf("  -y, --yes             Consent to adopting a Dolt remote derived from git origin when none is configured") >= 0,
			"help -y aligned");
		assertTrue(help.indexOf("  4  the dirty working set is stuck") >= 0, "help documents exit 4");

		// 2. JSON rendering: disabled / no-remote (legacy + envelope struct order).
		final disabledJson = SyncView.renderSyncOutcomeJson(SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_DISABLED), false);
		assertEq(disabledJson, '{\n  "attempts": 0,\n  "pushed": false,\n  "rows_corrected": 0,\n  "schema_version": 1,\n  "status": "disabled"\n}\n',
			"disabled legacy JSON exact");
		final disabledEnv = SyncView.renderSyncOutcomeJson(SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_DISABLED), true);
		assertEq(disabledEnv, '{\n  "status": "disabled",\n  "attempts": 0,\n  "rows_corrected": 0,\n  "pushed": false\n}\n',
			"disabled envelope payload struct order");

		final noRemoteJson = SyncView.renderSyncOutcomeJson(SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_NO_REMOTE), false);
		assertTrue(noRemoteJson.indexOf('"status": "no-remote"') >= 0, "no-remote JSON status");

		// 3. JSON rendering: full rich outcome with conflicts, transients, and constraint_violations.
		final rich:SyncOutcome = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_DIRTY_STUCK);
		rich.attempts = 2;
		rich.conflicts = ["dependencies", "issues"];
		rich.conflictsPreexisting = true;
		rich.conflictsLive = true;
		rich.rowsCorrected = 5;
		rich.pulled = true;
		rich.pushed = false;
		rich.pushSkipped = true;
		rich.lastPushError = "behind";
		rich.lastRecomputeError = "dirty";
		rich.discardedPullError = "net err";
		rich.transients = [
			{attempt: 1, kind: SyncLoopRules.TRANSIENT_PUSH_RACE, error: "behind"},
			{attempt: 2, kind: SyncLoopRules.TRANSIENT_DIRTY_GRAPH, error: ""}
		];
		rich.dirtyGraphFingerprint = "issues:aaa";
		rich.dirtyGraphStuckTicks = 3;
		rich.constraintViolations = [{table: "issues", count: 4}];

		final richLegacy = SyncView.renderSyncOutcomeJson(rich, false);
		assertEq(JsonValue.rawTopLevelString(richLegacy, "status"), "dirty-stuck", "parsed legacy status");
		switch JsonValue.parseTyped(richLegacy) {
			case ObjectValue(fields):
				switch JsonValue.objectField(fields, "schema_version") {
					case NumberValue(tok): assertEq(tok, "1", "parsed legacy schema_version");
					case _: assertTrue(false, "parsed legacy schema_version is number");
				}
			case _:
				assertTrue(false, "parsed legacy JSON object");
		}
		assertTrue(richLegacy.indexOf('"attempts"') < richLegacy.indexOf('"conflicts"'), "legacy keys sorted a<c");
		assertTrue(richLegacy.indexOf('"conflicts_live"') < richLegacy.indexOf('"conflicts_preexisting"'), "legacy keys sorted live<preexisting");
		assertTrue(richLegacy.indexOf('"count": 4,\n      "table": "issues"') >= 0, "legacy violation keys sorted count<table");
		assertTrue(richLegacy.indexOf('"attempt": 1,\n      "error": "behind",\n      "kind": "push-race"') >= 0,
			"legacy transient keys sorted attempt<error<kind");
		assertTrue(richLegacy.indexOf('"attempt": 2,\n      "kind": "dirty-graph"') >= 0, "empty transient error omitted");

		final richEnv = SyncView.renderSyncOutcomeJson(rich, true);
		assertEq(JsonValue.rawTopLevelString(richEnv, "status"), "dirty-stuck", "parsed envelope status");
		assertTrue(richEnv.indexOf("schema_version") < 0, "envelope payload omits schema_version");
		assertTrue(richEnv.indexOf('"status"') < richEnv.indexOf('"attempts"'), "envelope struct order status<attempts");
		assertTrue(richEnv.indexOf('"conflicts_preexisting"') < richEnv.indexOf('"conflicts_live"'), "envelope struct order preexisting<live");
		assertTrue(richEnv.indexOf('"table": "issues",\n      "count": 4') >= 0, "envelope violation struct order table<count");
		assertTrue(richEnv.indexOf('"attempt": 1,\n      "kind": "push-race",\n      "error": "behind"') >= 0,
			"envelope transient struct order attempt<kind<error");

		// 4. Human output & -q/--quiet suppression rules.
		final okOut = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_OK);
		okOut.rowsCorrected = 3;
		okOut.pushed = true;
		final okHuman = SyncView.renderSyncOutcomeHuman(okOut, false, false);
		assertEq(okHuman.stdout, "Recomputed is_blocked: 3 row(s) corrected.\nSync complete.\n", "ok human with rows corrected");
		assertEq(okHuman.stderr, "", "ok human empty stderr");
		final okQuiet = SyncView.renderSyncOutcomeHuman(okOut, false, true);
		assertEq(okQuiet.stdout, "", "-q suppresses ok stdout");
		assertEq(okQuiet.stderr, "", "-q ok empty stderr");

		final noPushHuman = SyncView.renderSyncOutcomeHuman(SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_OK), true, false);
		assertEq(noPushHuman.stdout, "Sync complete (push skipped: rig is local-only, no-push: true).\n", "no-push human stdout");

		// Conflict human: NOT suppressed by -q, distinguishes preexisting vs live vs aborted + notes.
		final preConflict = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_CONFLICT);
		preConflict.conflicts = ["issues"];
		preConflict.conflictsPreexisting = true;
		preConflict.conflictsLive = true;
		final preMsg = SyncView.renderSyncOutcomeHuman(preConflict, false, true);
		assertEq(preMsg.stdout, "", "conflict stdout empty");
		assertTrue(preMsg.stderr.indexOf("ALREADY in a conflicted state") >= 0, "preexisting wording kept under -q");
		assertTrue(preMsg.stderr.indexOf(SyncView.CONFLICTS_RESOLVE_HINT) >= 0, "preexisting resolve hint");

		final liveConflict = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_CONFLICT);
		liveConflict.conflicts = ["issues"];
		liveConflict.conflictsLive = true;
		liveConflict.discardedPullError = "connection reset";
		final liveMsg = SyncView.renderSyncOutcomeHuman(liveConflict, false, false).stderr;
		assertTrue(liveMsg.indexOf("LIVE in the working set") >= 0, "live conflict wording");
		assertTrue(liveMsg.indexOf("pull error: connection reset") >= 0, "discarded pull error surfaced");

		final abortedConflict = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_CONFLICT);
		abortedConflict.conflicts = ["issues"];
		abortedConflict.pulled = true;
		abortedConflict.lastRecomputeError = "dirty";
		final abortedMsg = SyncView.renderSyncOutcomeHuman(abortedConflict, false, false).stderr;
		assertTrue(abortedMsg.indexOf("aborted and the working set restored") >= 0, "aborted conflict wording");
		assertTrue(abortedMsg.indexOf("completed its pull and is_blocked repair") >= 0, "earlier pulled note");
		assertTrue(abortedMsg.indexOf("is NOT repaired, and has NOT been published") >= 0, "earlier dirty recompute note");

		// Retries-exhausted human: push-race vs dirty-graph + mixed transient note.
		final mixedExhausted = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_RETRIES_EXHAUSTED);
		mixedExhausted.attempts = 2;
		mixedExhausted.lastRecomputeError = "dirty issues";
		mixedExhausted.transients = [
			{attempt: 1, kind: SyncLoopRules.TRANSIENT_PUSH_RACE, error: "behind"},
			{attempt: 2, kind: SyncLoopRules.TRANSIENT_DIRTY_GRAPH, error: "dirty issues"}
		];
		final mixedMsg = SyncView.renderSyncOutcomeHuman(mixedExhausted, false, true).stderr;
		assertTrue(mixedMsg.indexOf("kept finding a dirty working set after 2 attempt(s)") >= 0, "dirty exhausted headline");
		assertTrue(mixedMsg.indexOf("BOTH transient conditions") >= 0, "mixed transient note present");

		final raceOnly = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_RETRIES_EXHAUSTED);
		raceOnly.attempts = 3;
		raceOnly.lastPushError = "behind";
		raceOnly.transients = [{attempt: 1, kind: SyncLoopRules.TRANSIENT_PUSH_RACE, error: "behind"}];
		final raceMsg = SyncView.renderSyncOutcomeHuman(raceOnly, false, false).stderr;
		assertTrue(raceMsg.indexOf("push-race retries exhausted after 3 attempt(s)") >= 0, "push-race headline");
		assertTrue(raceMsg.indexOf("BOTH transient conditions") < 0, "single-condition omits mixed note");

		// Dirty-stuck human: tick inference vs positive constraint violations (neither tells operator to retry next tick).
		final tickStuck = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_DIRTY_STUCK);
		tickStuck.dirtyGraphStuckTicks = 4;
		tickStuck.lastRecomputeError = "dirty issues";
		final tickMsg = SyncView.renderSyncOutcomeHuman(tickStuck, false, true).stderr;
		assertTrue(tickMsg.indexOf("4 consecutive sync run(s)") >= 0, "tick count reported");
		assertTrue(tickMsg.indexOf("Nothing is advancing") >= 0, "tick evidence reported");
		assertTrue(tickMsg.indexOf("retry on the next tick") < 0, "stuck never tells operator to wait");

		final violStuck = SyncLoopRules.emptyOutcome(SyncLoopRules.STATUS_DIRTY_STUCK);
		violStuck.constraintViolations = [{table: "issues", count: 3}];
		violStuck.lastRecomputeError = "dirty issues";
		final violMsg = SyncView.renderSyncOutcomeHuman(violStuck, false, true).stderr;
		assertTrue(violMsg.indexOf("constraint violation: issues (3 row(s))") >= 0, "violation table+count reported");
		assertTrue(violMsg.indexOf("consecutive sync run(s)") < 0, "positive violation omits tick count");
		assertTrue(violMsg.indexOf("retry on the next tick") < 0, "positive violation never tells operator to wait");

		// Hard error guidance.
		assertTrue(SyncView.renderSyncErrorGuidance("", "no common ancestor").indexOf("Local and remote Dolt histories have diverged") >= 0,
			"diverged guidance");
		assertTrue(SyncView.renderSyncErrorGuidance("mini", 'remote "mini" not found').indexOf('Remote "mini" is not configured.') >= 0,
			"named remote guidance");
		assertEq(SyncView.renderSyncErrorGuidance("", 'remote "origin" not found'), "", "default remote skips named-remote hint");
		assertTrue(SyncView.renderSyncErrorGuidance("", "cannot merge with different primary key sets on table 'issues'").indexOf('table "issues"') >= 0,
			"pk mismatch guidance");
		assertTrue(SyncView.renderLocalOnlyHuman().indexOf("dolt.local-only=true") >= 0, "local-only human");
		assertEq(SyncView.renderAdoptedNoticeHuman(), "sync: configured Dolt remote origin from git origin.\n", "adopted notice");
		assertEq(SyncView.renderProgressLine("push"), "sync: push\n", "progress line");
	}
}
