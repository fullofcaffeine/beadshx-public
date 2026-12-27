import beadshx.cli.AutoPushRules;
import beadshx.cli.AutoPushRules.AutoPushGuardDecision;
import beadshx.cli.AutoPushRules.InvocationClassification;
import beadshx.cli.AutoPushRules.PushStateRecord;
import beadshx.cli.Command;
import beadshx.cli.CommandRegistry.OWNED_COMMANDS;
import beadshx.cli.CommandRegistry.acceptsCommandName;
import beadshx.cli.MergeSlotRules;
import beadshx.cli.MergeSlotRules.MergeSlotAcquirePlan;
import beadshx.cli.MergeSlotRules.MergeSlotMeta;
import beadshx.cli.MergeSlotRules.MergeSlotReleasePlan;
import beadshx.cli.MergeSlotRules.MergeSlotStatus;
import beadshx.cli.MergeSlotView;
import beadshx.config.ConfigKeys.isYamlOnlyKey;
import beadshx.remote.ConflictResolutionRules.ConflictTableEntry;
import beadshx.remote.ConflictResolutionRules.MergeBlockersReadResult;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.ConflictResolutionRules.RowResolveOutcome;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
import beadshx.remote.VcRules.DiffEntry;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.DoltRemoteStorePort;
import beadshx.store.DoltRemoteStorePort.DoltCommitOutcome;
import beadshx.store.DoltRemoteStorePort.DoltMergeConflictSummary;
import beadshx.store.DoltRemoteStorePort.DoltPullOutcome;
import beadshx.store.DoltRemoteStorePort.RecomputeAllBlockedOutcome;
import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import beadshx.store.StoreResult;

private final class StubAutoPushRemoteStore implements DoltRemoteStorePort {
	public var pushedRemotes:Array<String> = [];
	public var pushedTimeouts:Array<Float> = [];
	public var nextPushResult:StoreResult<Bool> = Success(true);

	public function new() {}

	public function isAvailable():Bool
		return true;

	public function listRemotes(beadsDir:String, databaseName:String):StoreResult<Array<RemoteEntry>>
		return Success([]);

	public function addRemote(beadsDir:String, databaseName:String, name:String, url:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function removeRemote(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function currentCommit(beadsDir:String, databaseName:String, lenient:Bool):StoreResult<String>
		return Success("0123456789abcdefghijklmnopqrstuv");

	public function commitAll(beadsDir:String, databaseName:String, message:String, readOnly:Bool, lenient:Bool):StoreResult<DoltCommitOutcome>
		return Success({committed: false, beforeHash: "0123456789abcdefghijklmnopqrstuv", afterHash: "0123456789abcdefghijklmnopqrstuv"});

	public function push(beadsDir:String, databaseName:String, remote:String, force:Bool, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function pushWithTimeout(beadsDir:String, databaseName:String, remote:String, timeoutSeconds:Float):StoreResult<Bool> {
		pushedRemotes.push(remote);
		pushedTimeouts.push(timeoutSeconds);
		return nextPushResult;
	}

	public function pull(beadsDir:String, databaseName:String, remote:String, strategy:String, readOnly:Bool, onNotice:String->Void):DoltPullOutcome
		return PullSucceeded;

	public function listConflicts(beadsDir:String, databaseName:String):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function getMergeBlockers(beadsDir:String, databaseName:String):StoreResult<SyncMergeBlockers>
		return Success({merging: false, schemaConflictTables: [], constraintViolations: []});

	public function recomputeAllBlocked(beadsDir:String, databaseName:String, readOnly:Bool):RecomputeAllBlockedOutcome
		return RecomputeAllBlockedOk(0);

	public function dirtyGraphFingerprint(beadsDir:String, databaseName:String):StoreResult<String>
		return Success("");

	public function listBranches(beadsDir:String, databaseName:String):StoreResult<Array<String>>
		return Success(["main"]);

	public function currentBranch(beadsDir:String, databaseName:String):StoreResult<String>
		return Success("main");

	public function createBranch(beadsDir:String, databaseName:String, name:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function diffIssues(beadsDir:String, databaseName:String, fromRef:String, toRef:String):StoreResult<Array<DiffEntry>>
		return Success([]);

	public function mergeBranch(beadsDir:String, databaseName:String, branch:String, readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function mergeBranchWithStrategy(beadsDir:String, databaseName:String, branch:String, strategy:String,
			readOnly:Bool):StoreResult<Array<DoltMergeConflictSummary>>
		return Success([]);

	public function listConflictTableKeys(beadsDir:String, databaseName:String):StoreResult<Array<ConflictTableEntry>>
		return Success([]);

	public function getConflictRows(beadsDir:String, databaseName:String, table:String):StoreResult<Array<ParsedConflictRow>>
		return Success([]);

	public function readMergeBlockers(beadsDir:String, databaseName:String):StoreResult<MergeBlockersReadResult>
		return Success({blockers: {merging: false, schemaConflictTables: [], constraintViolations: []}, error: null});

	public function resolveConflictsTable(beadsDir:String, databaseName:String, table:String, strategy:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function resolveConflictRows(beadsDir:String, databaseName:String, table:String, keys:Array<String>, strategy:String,
			readOnly:Bool):RowResolveOutcome
		return RowResolveSucceeded(keys.length);

	public function commitMergeResolution(beadsDir:String, databaseName:String, message:String, preHead:String, readOnly:Bool):StoreResult<Bool>
		return Success(true);

	public function hasCommittablePending(beadsDir:String, databaseName:String):StoreResult<Bool>
		return Success(false);
}

/**
	Comprehensive `--interp` unit test suite for Wave 7 Slice 1 (`beadshx-m13-05`
	Slice 2): `MergeSlotRules`, `MergeSlotView`, `AutoPushRules`, `ConfigKeys`,
	`CommandRegistry`, and `DoltRemoteStoreAccess.pushWithTimeout`.
**/
final class Main {
	static var assertions = 0;

	static function assertTrue(cond:Bool, label:String):Void {
		assertions++;
		if (!cond)
			throw 'ASSERTION FAILED: ${label}';
	}

	static function assertEquals<T>(expected:T, actual:T, label:String):Void {
		assertions++;
		if (expected != actual)
			throw 'ASSERTION FAILED (${label}): expected=${Std.string(expected)} actual=${Std.string(actual)}';
	}

	static function assertArrayEquals(expected:Array<String>, actual:Array<String>, label:String):Void {
		assertEquals(expected.length, actual.length, '${label} length');
		for (i in 0...expected.length)
			assertEquals(expected[i], actual[i], '${label}[${i}]');
	}

	static function assertFloatNear(expected:Float, actual:Float, eps:Float, label:String):Void {
		assertions++;
		if (Math.abs(expected - actual) > eps)
			throw 'ASSERTION FAILED (${label}): expected=${expected} actual=${actual}';
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		assertions++;
		if (haystack.indexOf(needle) < 0)
			throw 'ASSERTION FAILED (${label}): missing substring "${needle}" in:\n${haystack}';
	}

	static function main():Void {
		testMergeSlotIdDerivation();
		testMergeSlotMetadataCodec();
		testMergeSlotAcquireTransitions();
		testMergeSlotReleaseTransitions();
		testMergeSlotMetadataPatchBuilder();
		testMergeSlotHelpViews();
		testMergeSlotHumanAndJsonViews();
		testAutoPushGuards();
		testAutoPushRemoteAndInvocationClassification();
		testAutoPushStateCodec();
		testAutoPushDurations();
		testAutoPushDebounceAndChangeDetection();
		testAutoPushFailureThrottleAndWarnings();
		testRegistryConfigAndPortWiring();
		Sys.println('merge_slot_autopush tests: PASS (${assertions} assertions)');
	}

	// =========================================================================
	// 1. MergeSlotRules: Slot ID derivation
	// =========================================================================

	static function testMergeSlotIdDerivation():Void {
		assertEquals("bd-merge-slot", MergeSlotRules.deriveSlotId(null), "null prefix falls back to bd");
		assertEquals("bd-merge-slot", MergeSlotRules.deriveSlotId(""), "empty prefix falls back to bd");
		assertEquals("gt-merge-slot", MergeSlotRules.deriveSlotId("gt"), "plain prefix");
		assertEquals("gt-merge-slot", MergeSlotRules.deriveSlotId("gt-"), "trailing single dash stripped");
		assertEquals("my-rig-merge-slot", MergeSlotRules.deriveSlotId("my-rig"), "hyphenated prefix preserved");
		assertEquals("my-rig-merge-slot", MergeSlotRules.deriveSlotId("my-rig-"), "hyphenated prefix trailing dash stripped");
		assertEquals("gt--merge-slot", MergeSlotRules.deriveSlotId("gt--"), "only one trailing dash stripped matching strings.TrimSuffix");
		assertEquals("-merge-slot", MergeSlotRules.deriveSlotId("-"), "single dash prefix matches strings.TrimSuffix");

		assertEquals("gt:slot", MergeSlotRules.MERGE_SLOT_LABEL, "cosmetic slot label");
		assertEquals("Merge Slot", MergeSlotRules.MERGE_SLOT_TITLE, "slot title");
		assertEquals("task", MergeSlotRules.MERGE_SLOT_ISSUE_TYPE, "slot type");
		assertEquals(0, MergeSlotRules.MERGE_SLOT_PRIORITY, "slot priority");
		assertTrue(MergeSlotRules.isNotFoundError("not found: issue gt-merge-slot"), "not found matcher true");
		assertTrue(!MergeSlotRules.isNotFoundError("get issue: connection reset"), "not found matcher false");
	}

	// =========================================================================
	// 2. MergeSlotRules: Metadata JSON codec (`{"holder","waiters"}` omitempty)
	// =========================================================================

	static function testMergeSlotMetadataCodec():Void {
		// Empty / null / malformed parsing
		final emptyNull = MergeSlotRules.parseSlotMeta(null);
		assertEquals("", emptyNull.holder, "null meta holder");
		assertArrayEquals([], emptyNull.waiters, "null meta waiters");

		final emptyStr = MergeSlotRules.parseSlotMeta("");
		assertEquals("", emptyStr.holder, "empty meta holder");
		assertArrayEquals([], emptyStr.waiters, "empty meta waiters");

		final emptyObj = MergeSlotRules.parseSlotMeta("{}");
		assertEquals("", emptyObj.holder, "empty obj holder");
		assertArrayEquals([], emptyObj.waiters, "empty obj waiters");

		final malformed = MergeSlotRules.parseSlotMeta("{not valid json");
		assertEquals("", malformed.holder, "malformed meta holder");
		assertArrayEquals([], malformed.waiters, "malformed meta waiters");

		final arrRoot = MergeSlotRules.parseSlotMeta("[\"alice\"]");
		assertEquals("", arrRoot.holder, "array root holder");
		assertArrayEquals([], arrRoot.waiters, "array root waiters");

		// Populated parsing preserving queue order
		final full = MergeSlotRules.parseSlotMeta('{"holder":"agent-1","waiters":["agent-2","agent-3","agent-4"]}');
		assertEquals("agent-1", full.holder, "parsed holder");
		assertArrayEquals(["agent-2", "agent-3", "agent-4"], full.waiters, "parsed waiters order");

		final withNullWaiter = MergeSlotRules.parseSlotMeta('{"waiters":["w1",null,"w2"]}');
		assertEquals("", withNullWaiter.holder, "waiters-only holder");
		assertArrayEquals(["w1", "", "w2"], withNullWaiter.waiters, "waiters null element becomes empty string");

		// Encoding omitempty semantics
		assertEquals("{}", MergeSlotRules.encodeSlotMeta({holder: "", waiters: []}), "encode empty omitempty");
		assertEquals('{"holder":"alice"}', MergeSlotRules.encodeSlotMeta({holder: "alice", waiters: []}), "encode holder-only omits waiters");
		assertEquals('{"waiters":["bob","carol"]}', MergeSlotRules.encodeSlotMeta({holder: "", waiters: ["bob", "carol"]}), "encode waiters-only omits holder");
		assertEquals('{"holder":"alice","waiters":["bob"]}', MergeSlotRules.encodeSlotMeta({holder: "alice", waiters: ["bob"]}), "encode both fields");
		assertEquals('{"holder":"a\\u003cb\\u003e\\u0026c"}', MergeSlotRules.encodeSlotMeta({holder: "a<b>&c", waiters: []}), "encode escapes HTML chars");

		// Round-trip
		final roundTripped = MergeSlotRules.parseSlotMeta(MergeSlotRules.encodeSlotMeta({holder: "worker/alpha", waiters: ["worker/beta", "worker/gamma"]}));
		assertEquals("worker/alpha", roundTripped.holder, "round-trip holder");
		assertArrayEquals(["worker/beta", "worker/gamma"], roundTripped.waiters, "round-trip waiters");
	}

	// =========================================================================
	// 3. MergeSlotRules: Acquire & wait state transitions
	// =========================================================================

	static function testMergeSlotAcquireTransitions():Void {
		// Holder resolution precedence
		assertEquals("flag-holder", MergeSlotRules.resolveAcquireHolder("flag-holder", "actor-holder"), "--holder overrides actor");
		assertEquals("actor-holder", MergeSlotRules.resolveAcquireHolder("", "actor-holder"), "actor fallback when --holder empty");
		assertEquals(null, MergeSlotRules.resolveAcquireHolder("", ""), "null when both empty");

		// Open slot with existing waiters -> acquire grants in_progress AND preserves waiters
		final existingMeta:MergeSlotMeta = {holder: "", waiters: ["bob", "carol"]};
		switch MergeSlotRules.planAcquire("ms-merge-slot", "open", existingMeta, "alice", false) {
			case AcquireGrant(nextStatus, nextMeta, res):
				assertEquals("in_progress", nextStatus, "grant sets in_progress");
				assertEquals("alice", nextMeta.holder, "grant sets holder");
				assertArrayEquals(["bob", "carol"], nextMeta.waiters, "grant preserves existing waiters");
				assertEquals("ms-merge-slot", res.slotId, "grant result slotId");
				assertTrue(res.acquired, "grant acquired=true");
				assertTrue(!res.waiting, "grant waiting=false");
				assertEquals("alice", res.holder, "grant result holder");
				assertEquals(0, res.position, "grant position=0");
			case _:
				assertTrue(false, "expected AcquireGrant");
		}

		// Held slot without --wait -> rejected without modifying waiters
		final heldMeta:MergeSlotMeta = {holder: "alice", waiters: ["bob"]};
		switch MergeSlotRules.planAcquire("ms-merge-slot", "in_progress", heldMeta, "carol", false) {
			case AcquireRejectedHeld(res):
				assertEquals("ms-merge-slot", res.slotId, "held slotId");
				assertTrue(!res.acquired, "held acquired=false");
				assertTrue(!res.waiting, "held waiting=false");
				assertEquals("alice", res.holder, "held reports current holder");
				assertEquals(0, res.position, "held position=0");
			case _:
				assertTrue(false, "expected AcquireRejectedHeld");
		}

		// Held slot with --wait (new waiter) -> appended, changed=true, position=2
		switch MergeSlotRules.planAcquire("ms-merge-slot", "in_progress", heldMeta, "carol", true) {
			case AcquireQueueWaiter(nextMeta, changed, res):
				assertTrue(changed, "new waiter sets changed=true");
				assertEquals("alice", nextMeta.holder, "wait preserves holder");
				assertArrayEquals(["bob", "carol"], nextMeta.waiters, "new waiter appended in order");
				assertTrue(!res.acquired, "wait acquired=false");
				assertTrue(res.waiting, "wait waiting=true");
				assertEquals("alice", res.holder, "wait result reports current holder");
				assertEquals(2, res.position, "wait position is 1-based queue length");
			case _:
				assertTrue(false, "expected AcquireQueueWaiter (new)");
		}

		// Held slot with --wait (already waiting) -> deduped, changed=false, position=len(waiters)
		final twoWaitersMeta:MergeSlotMeta = {holder: "alice", waiters: ["bob", "carol"]};
		switch MergeSlotRules.planAcquire("ms-merge-slot", "in_progress", twoWaitersMeta, "bob", true) {
			case AcquireQueueWaiter(nextMeta, changed, res):
				assertTrue(!changed, "duplicate waiter sets changed=false");
				assertArrayEquals(["bob", "carol"], nextMeta.waiters, "duplicate waiter not re-added");
				assertTrue(res.waiting, "duplicate waiter still waiting=true");
				assertEquals(2, res.position, "duplicate waiter position equals len(waiters) matching Go");
			case _:
				assertTrue(false, "expected AcquireQueueWaiter (dedup)");
		}
	}

	// =========================================================================
	// 4. MergeSlotRules: Release transitions (holder check BEFORE open check!)
	// =========================================================================

	static function testMergeSlotReleaseTransitions():Void {
		// CRITICAL: holder check runs BEFORE open check!
		final openMeta:MergeSlotMeta = {holder: "", waiters: ["bob"]};
		switch MergeSlotRules.planRelease("ms-merge-slot", "open", openMeta, "alice") {
			case ReleaseError(msg):
				assertEquals("slot held by , not alice", msg, "open slot with mismatched --holder fails before open check");
			case _:
				assertTrue(false, "expected ReleaseError on open slot with --holder");
		}

		// Open slot with empty --holder -> idempotent no-op
		switch MergeSlotRules.planRelease("ms-merge-slot", "open", openMeta, "") {
			case ReleaseNoOp:
				assertTrue(true, "open slot with empty --holder is no-op");
			case _:
				assertTrue(false, "expected ReleaseNoOp");
		}

		// Held slot with wrong --holder -> error
		final heldMeta:MergeSlotMeta = {holder: "alice", waiters: ["bob", "carol"]};
		switch MergeSlotRules.planRelease("ms-merge-slot", "in_progress", heldMeta, "dave") {
			case ReleaseError(msg):
				assertEquals("slot held by alice, not dave", msg, "wrong holder error message");
			case _:
				assertTrue(false, "expected ReleaseError on wrong holder");
		}

		// Held slot with matching --holder -> sets open, clears holder, preserves waiters
		switch MergeSlotRules.planRelease("ms-merge-slot", "in_progress", heldMeta, "alice") {
			case ReleaseClearHolder(nextStatus, nextMeta):
				assertEquals("open", nextStatus, "release sets status=open");
				assertEquals("", nextMeta.holder, "release clears holder");
				assertArrayEquals(["bob", "carol"], nextMeta.waiters, "release preserves waiters");
			case _:
				assertTrue(false, "expected ReleaseClearHolder");
		}

		// Held slot with empty --holder -> unconditional release, preserves waiters
		switch MergeSlotRules.planRelease("ms-merge-slot", "in_progress", heldMeta, "") {
			case ReleaseClearHolder(nextStatus, nextMeta):
				assertEquals("open", nextStatus, "unconditional release sets open");
				assertEquals("", nextMeta.holder, "unconditional release clears holder");
				assertArrayEquals(["bob", "carol"], nextMeta.waiters, "unconditional release preserves waiters");
			case _:
				assertTrue(false, "expected ReleaseClearHolder (empty holder)");
		}
	}

	// =========================================================================
	// 5. MergeSlotRules: Metadata patch builder
	// =========================================================================

	static function testMergeSlotMetadataPatchBuilder():Void {
		final grantPatch = MergeSlotRules.buildMetadataPatch("{}", {holder: "alice", waiters: []});
		assertEquals(1, grantPatch.setEntries.length, "grant setEntries count");
		assertEquals("holder", grantPatch.setEntries[0].key, "grant sets holder");
		assertEquals('"alice"', grantPatch.setEntries[0].rawJsonValue, "grant holder JSON");
		assertArrayEquals(["waiters"], grantPatch.unsetKeys, "grant unsets empty waiters");

		final releaseWithWaiters = MergeSlotRules.buildMetadataPatch('{"holder":"alice","waiters":["bob"],"extra_key":1}', {holder: "", waiters: ["bob"]});
		assertEquals(1, releaseWithWaiters.setEntries.length, "release with waiters sets waiters");
		assertEquals("waiters", releaseWithWaiters.setEntries[0].key, "waiters key");
		assertEquals('["bob"]', releaseWithWaiters.setEntries[0].rawJsonValue, "waiters JSON");
		assertArrayEquals(["holder", "extra_key"], releaseWithWaiters.unsetKeys, "release unsets holder and stray key");

		final releaseEmpty = MergeSlotRules.buildMetadataPatch('{"holder":"alice"}', {holder: "", waiters: []});
		assertEquals(0, releaseEmpty.setEntries.length, "release empty sets nothing");
		assertArrayEquals(["holder", "waiters"], releaseEmpty.unsetKeys, "release empty unsets holder and waiters");
	}

	// =========================================================================
	// 6. MergeSlotView: Cobra Help Pages
	// =========================================================================

	static function testMergeSlotHelpViews():Void {
		final globalFlags = "Global Flags:\n      --json   Output in JSON format\n";

		final groupHelp = MergeSlotView.mergeSlotGroupHelp(globalFlags);
		assertContains(groupHelp, "Merge-slot gates serialize conflict resolution in the merge queue.", "group long header");
		assertContains(groupHelp, "  bd merge-slot [command]", "group usage");
		assertContains(groupHelp, "  acquire     Acquire the merge slot", "group acquire cmd");
		assertContains(groupHelp, "  check       Check merge slot availability", "group check cmd");
		assertContains(groupHelp, "  create      Create a merge slot bead for the current rig", "group create cmd");
		assertContains(groupHelp, "  release     Release the merge slot", "group release cmd");
		assertContains(groupHelp, "Use \"bd merge-slot [command] --help\" for more information about a command.\n", "group footer");

		final createHelp = MergeSlotView.mergeSlotCreateHelp(globalFlags);
		assertContains(createHelp, "Create a merge slot bead for serialized conflict resolution.", "create long");
		assertContains(createHelp, "  bd merge-slot create [flags]", "create usage");
		assertContains(createHelp, "  -h, --help   help for create", "create flags");

		final checkHelp = MergeSlotView.mergeSlotCheckHelp(globalFlags);
		assertContains(checkHelp, "Check if the merge slot is available or held.", "check long");
		assertContains(checkHelp, "  bd merge-slot check [flags]", "check usage");
		assertContains(checkHelp, "  -h, --help   help for check", "check flags");

		final acquireHelp = MergeSlotView.mergeSlotAcquireHelp(globalFlags);
		assertContains(acquireHelp, "Attempt to acquire the merge slot for exclusive access.", "acquire long");
		assertContains(acquireHelp, "  bd merge-slot acquire [flags]", "acquire usage");
		assertContains(acquireHelp, "  -h, --help            help for acquire", "acquire help flag alignment");
		assertContains(acquireHelp, "      --holder string   Who is acquiring the slot (default: BEADS_ACTOR)", "acquire holder flag alignment");
		assertContains(acquireHelp, "      --wait            Add to waiters list if slot is held", "acquire wait flag alignment");

		final releaseHelp = MergeSlotView.mergeSlotReleaseHelp(globalFlags);
		assertContains(releaseHelp, "Release the merge slot after conflict resolution is complete.", "release long");
		assertContains(releaseHelp, "  bd merge-slot release [flags]", "release usage");
		assertContains(releaseHelp, "  -h, --help            help for release", "release help flag alignment");
		assertContains(releaseHelp, "      --holder string   Who is releasing the slot (for verification)", "release holder flag alignment");
	}

	// =========================================================================
	// 7. MergeSlotView: Human & JSON Renderers
	// =========================================================================

	static function testMergeSlotHumanAndJsonViews():Void {
		final idFn = (s:String) -> s;

		// Create
		assertEquals("✓ Created merge slot: ms-merge-slot\n", MergeSlotView.renderCreateHuman("ms-merge-slot", idFn), "create human");
		assertEquals('{\n  "id": "ms-merge-slot",\n  "status": "open"\n}\n', MergeSlotView.renderCreateJson("ms-merge-slot", "open"), "create JSON");

		// Check: not found
		assertEquals("Merge slot not found: ms-merge-slot\nRun 'bd merge-slot create' to create one.\n",
			MergeSlotView.renderCheckNotFoundHuman("ms-merge-slot"), "check not found human");
		assertEquals('{\n  "available": false,\n  "error": "not found",\n  "id": "ms-merge-slot"\n}\n',
			MergeSlotView.renderCheckNotFoundJson("ms-merge-slot"), "check not found JSON");

		// Check: available (`holder: null`, `waiters: null`)
		final availStatus:MergeSlotStatus = {
			slotId: "ms-merge-slot",
			available: true,
			holder: "",
			waiters: []
		};
		assertEquals("✓ Merge slot available: ms-merge-slot\n", MergeSlotView.renderCheckHuman(availStatus, idFn, idFn), "check available human");
		assertEquals('{\n  "available": true,\n  "holder": null,\n  "id": "ms-merge-slot",\n  "waiters": null\n}\n',
			MergeSlotView.renderCheckJson(availStatus), "check available JSON null holder & waiters");

		// Check: held with no waiters
		final heldNoWaiters:MergeSlotStatus = {
			slotId: "ms-merge-slot",
			available: false,
			holder: "alice",
			waiters: []
		};
		assertEquals("○ Merge slot held: ms-merge-slot\n  Holder: alice\n", MergeSlotView.renderCheckHuman(heldNoWaiters, idFn, idFn),
			"check held without waiters human");
		assertEquals('{\n  "available": false,\n  "holder": "alice",\n  "id": "ms-merge-slot",\n  "waiters": null\n}\n',
			MergeSlotView.renderCheckJson(heldNoWaiters), "check held without waiters JSON");

		// Check: held with waiters
		final heldWithWaiters:MergeSlotStatus = {
			slotId: "ms-merge-slot",
			available: false,
			holder: "alice",
			waiters: ["bob", "carol"]
		};
		assertEquals("○ Merge slot held: ms-merge-slot\n  Holder: alice\n  Waiters: 2\n    1. bob\n    2. carol\n",
			MergeSlotView.renderCheckHuman(heldWithWaiters, idFn, idFn), "check held with waiters human");
		assertEquals('{\n  "available": false,\n  "holder": "alice",\n  "id": "ms-merge-slot",\n  "waiters": [\n    "bob",\n    "carol"\n  ]\n}\n',
			MergeSlotView.renderCheckJson(heldWithWaiters), "check held with waiters JSON");

		// Acquire: granted
		assertEquals("✓ Acquired merge slot: ms-merge-slot\n  Holder: alice\n", MergeSlotView.renderAcquireGrantedHuman("ms-merge-slot", "alice", idFn),
			"acquire granted human");
		assertEquals('{\n  "acquired": true,\n  "holder": "alice",\n  "id": "ms-merge-slot"\n}\n',
			MergeSlotView.renderAcquireGrantedJson("ms-merge-slot", "alice"), "acquire granted JSON");

		// Acquire: held without --wait
		assertEquals("slot held by: alice", MergeSlotView.renderAcquireHeldMessage("alice"), "acquire held error message");
		assertEquals("Use --wait to add yourself to the waiters queue.", MergeSlotView.HELD_WAIT_HINT, "acquire held hint");
		assertEquals('{\n  "acquired": false,\n  "holder": "alice",\n  "id": "ms-merge-slot"\n}\n',
			MergeSlotView.renderAcquireHeldJson("ms-merge-slot", "alice"), "acquire held JSON");

		// Acquire: held with --wait
		assertEquals("○ Slot held by alice, added to waiters queue (position 2)\n", MergeSlotView.renderAcquireWaitingHuman("alice", 2, idFn),
			"acquire waiting human");
		assertEquals('{\n  "acquired": false,\n  "holder": "alice",\n  "id": "ms-merge-slot",\n  "position": 2,\n  "waiting": true\n}\n',
			MergeSlotView.renderAcquireWaitingJson("ms-merge-slot", "alice", 2), "acquire waiting JSON");

		// Release
		assertEquals("✓ Released merge slot: ms-merge-slot\n", MergeSlotView.renderReleaseHuman("ms-merge-slot", idFn), "release human");
		assertEquals('{\n  "id": "ms-merge-slot",\n  "released": true\n}\n', MergeSlotView.renderReleaseJson("ms-merge-slot"), "release JSON");

		// HTML escaping in JSON
		assertEquals('{\n  "acquired": true,\n  "holder": "a\\u003cb\\u003e\\u0026c",\n  "id": "ms-merge-slot"\n}\n',
			MergeSlotView.renderAcquireGrantedJson("ms-merge-slot", "a<b>&c"), "JSON HTML escaping");
	}

	// =========================================================================
	// 8. AutoPushRules: Opt-in & safety guards
	// =========================================================================

	static function testAutoPushGuards():Void {
		// Sandbox wins over everything
		assertEquals(GuardSkipSandbox, AutoPushRules.evaluateGuard(true, false, false), "sandbox skips when disabled");
		assertEquals(GuardSkipSandbox, AutoPushRules.evaluateGuard(true, true, true), "sandbox takes precedence over local-only and opt-in");
		assertEquals("dolt auto-push: skipped (sandbox mode)\n", AutoPushRules.guardDebugMessage(GuardSkipSandbox), "sandbox debug msg");

		// Local-only wins over no-push and auto-push opt-in
		assertEquals(GuardSkipLocalOnly, AutoPushRules.evaluateGuard(false, true, false), "local-only skips when disabled");
		assertEquals(GuardSkipLocalOnly, AutoPushRules.evaluateGuard(false, true, true), "local-only skips even when auto-push=true");
		assertEquals(GuardSkipLocalOnly, AutoPushRules.evaluateGuard(false, true, true, true), "local-only takes precedence over no-push");
		assertEquals("dolt auto-push: skipped (dolt.local-only=true)\n", AutoPushRules.guardDebugMessage(GuardSkipLocalOnly), "local-only debug msg");

		// no-push (`BD_NO_PUSH=true` / `no-push: true`) skips even when auto-push=true
		assertEquals(GuardSkipNoPush, AutoPushRules.evaluateGuard(false, false, false, true), "no-push skips when disabled");
		assertEquals(GuardSkipNoPush, AutoPushRules.evaluateGuard(false, false, true, true), "no-push skips even when auto-push=true");
		assertEquals("dolt auto-push: skipped (no-push=true)\n", AutoPushRules.guardDebugMessage(GuardSkipNoPush), "no-push debug msg");

		// Explicit opt-in required (default off)
		assertEquals(GuardSkipDisabled, AutoPushRules.evaluateGuard(false, false, false), "default opt-in off skips silently");
		assertEquals(GuardSkipDisabled, AutoPushRules.evaluateGuard(false, false, false, false), "default opt-in off with no-push=false skips silently");
		assertEquals(null, AutoPushRules.guardDebugMessage(GuardSkipDisabled), "disabled guard emits no debug line");

		// Enabled when neither sandbox, local-only, nor no-push
		assertEquals(GuardProceed, AutoPushRules.evaluateGuard(false, false, true), "explicit opt-in proceeds");
		assertEquals(GuardProceed, AutoPushRules.evaluateGuard(false, false, true, false), "explicit opt-in proceeds with no-push=false");
		assertEquals(null, AutoPushRules.guardDebugMessage(GuardProceed), "proceed emits no guard debug line");
	}

	/**
		Verifies `"origin"` remote detection, exhaustive read-only invocation
		classification, and preview `--dry-run` detection in `AutoPushRules`.
	**/
	static function testAutoPushRemoteAndInvocationClassification():Void {
		// Remote lookup (`origin` absent vs present)
		assertTrue(!AutoPushRules.hasNamedRemote([], "origin"), "empty remotes list has no origin");
		assertTrue(!AutoPushRules.hasNamedRemote([{name: "upstream", url: "file:///tmp/up"}], "origin"), "non-origin remote does not match origin");
		assertTrue(AutoPushRules.hasNamedRemote([
			{name: "upstream", url: "file:///tmp/up"},
			{name: "origin", url: "file:///tmp/orig"}
		], "origin"), "origin remote detected");

		// Unconditionally read-only commands must never trigger auto-push
		final readOnlyCommands:Array<Command> = [
			MergeSlotCheck,
			VcStatus,
			Diff,
			RulesAudit,
			EpicStatus,
			FindDuplicates,
			Status,
			Info,
			Stale,
			Children,
			DepTree,
			DepCycles,
			GraphCheck,
			History,
			ConfigGet,
			ConfigValidate,
			ConfigDrift,
			LabelListAll,
			ConflictsList,
			ConflictsShow,
			DoltShow,
			DoltStatus,
			DoltRemoteList,
			Types,
			Statuses,
			BackupStatus,
			Todo,
			TodoList,
			List,
			Show,
			Count,
			Search,
			Query,
			Graph,
			Blocked,
			Comments,
			Ping,
			DepList,
			ConfigList,
			ConfigShow,
			LabelList,
			HooksList,
			EventsTail,
			EventsExport,
			Export,
			Snapshot
		];
		for (cmd in readOnlyCommands)
			assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(cmd)), 'command ${Std.string(cmd)} must be read-only');

		// Flag-dependent read-only vs mutating commands
		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Branch)), "bare branch is read-only");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Branch, {branchNameSet: true})), "branch <name> is mutating");

		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Orphans)), "bare orphans is read-only");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Orphans, {orphansFix: true})), "orphans --fix is mutating");

		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Ready)), "bare ready is read-only");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Ready, {readyClaim: true})), "ready --claim is mutating");

		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Duplicates)), "bare duplicates is read-only");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Duplicates, {duplicatesAutoMerge: true})),
			"duplicates --auto-merge is mutating");
		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Duplicates, {duplicatesAutoMerge: true, duplicatesDryRun: true})),
			"duplicates --auto-merge --dry-run is read-only");

		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Doctor)), "bare doctor is read-only");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Doctor, {doctorFix: true})), "doctor --fix is mutating");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Doctor, {doctorClean: true})), "doctor --clean is mutating");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Doctor, {doctorOutputPath: "report.json"})), "doctor --output is mutating");
		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(Doctor, {doctorFix: true, doctorDryRun: true})),
			"doctor --fix --dry-run is read-only");

		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(AdminCompact, {maintenanceStats: true})), "admin compact --stats is read-only");
		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(AdminCompact, {maintenanceAnalyze: true})),
			"admin compact --analyze is read-only");
		assertTrue(AutoPushRules.isReadOnlyCommandInvocation(classificationFor(AdminCompact, {maintenanceDolt: true, maintenanceDryRun: true})),
			"admin compact --dolt --dry-run is read-only");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(AdminCompact, {maintenanceDolt: true})), "admin compact --dolt is mutating");
		assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(AdminCompact, {maintenanceDolt: true, maintenanceAnalyze: true})),
			"admin compact --dolt --analyze is NOT read-only");

		// Mutating commands remain eligible for auto-push
		final mutatingCommands:Array<Command> = [
			Create,
			Update,
			Close,
			MergeSlotCreate,
			MergeSlotAcquire,
			MergeSlotRelease,
			VcCommit,
			VcMerge,
			DoltCommit,
			ConflictsResolve
		];
		for (cmd in mutatingCommands)
			assertTrue(!AutoPushRules.isReadOnlyCommandInvocation(classificationFor(cmd)), 'command ${Std.string(cmd)} must be mutating');

		// Preview `--dry-run` coverage (including Doctor, DoltCleanDatabases, Bootstrap)
		assertTrue(AutoPushRules.isPreviewCommandInvocation(classificationFor(Doctor, {doctorDryRun: true})), "doctor --dry-run is preview");
		assertTrue(!AutoPushRules.isPreviewCommandInvocation(classificationFor(Doctor)), "bare doctor is not preview");
		assertTrue(AutoPushRules.isPreviewCommandInvocation(classificationFor(DoltCleanDatabases, {doltDryRun: true})),
			"dolt clean-databases --dry-run is preview");
		assertTrue(!AutoPushRules.isPreviewCommandInvocation(classificationFor(DoltCleanDatabases)), "dolt clean-databases without --dry-run is not preview");
		assertTrue(AutoPushRules.isPreviewCommandInvocation(classificationFor(Bootstrap, {bootstrapDryRun: true})), "bootstrap --dry-run is preview");
		assertTrue(!AutoPushRules.isPreviewCommandInvocation(classificationFor(Bootstrap)), "bootstrap without --dry-run is not preview");
		assertTrue(AutoPushRules.isPreviewCommandInvocation(classificationFor(AdminCompact, {maintenanceStats: true})), "admin compact --stats is preview");
		assertTrue(!AutoPushRules.isPreviewCommandInvocation(classificationFor(AdminCompact, {maintenanceDolt: true, maintenanceStats: true})),
			"admin compact --dolt --stats is not preview");
		assertTrue(AutoPushRules.isPreviewCommandInvocation(classificationFor(AdminReset)), "admin reset without --force is preview");
		assertTrue(!AutoPushRules.isPreviewCommandInvocation(classificationFor(AdminReset, {resetForce: true})), "admin reset --force is not preview");
	}

	/** Builds a default `InvocationClassification` for `command` with optional flag overrides. */
	static function classificationFor(command:Command, ?overrides:{
		?branchNameSet:Bool,
		?orphansFix:Bool,
		?readyClaim:Bool,
		?duplicatesAutoMerge:Bool,
		?duplicatesDryRun:Bool,
		?doctorFix:Bool,
		?doctorClean:Bool,
		?doctorOutputPath:String,
		?doctorDryRun:Bool,
		?maintenanceDolt:Bool,
		?maintenanceStats:Bool,
		?maintenanceAnalyze:Bool,
		?maintenanceDryRun:Bool,
		?resetForce:Bool,
		?bootstrapDryRun:Bool,
		?createDryRun:Bool,
		?importDryRun:Bool,
		?deleteDryRun:Bool,
		?epicDryRun:Bool,
		?renamePrefixDryRun:Bool,
		?rulesDryRun:Bool,
		?doltDryRun:Bool
	}):InvocationClassification {
		return {
			command: command,
			branchNameSet: overrides != null && overrides.branchNameSet == true,
			orphansFix: overrides != null && overrides.orphansFix == true,
			readyClaim: overrides != null && overrides.readyClaim == true,
			duplicatesAutoMerge: overrides != null && overrides.duplicatesAutoMerge == true,
			duplicatesDryRun: overrides != null && overrides.duplicatesDryRun == true,
			doctorFix: overrides != null && overrides.doctorFix == true,
			doctorClean: overrides != null && overrides.doctorClean == true,
			doctorOutputPath: overrides != null && overrides.doctorOutputPath != null ? overrides.doctorOutputPath : "",
			doctorDryRun: overrides != null && overrides.doctorDryRun == true,
			maintenanceDolt: overrides != null && overrides.maintenanceDolt == true,
			maintenanceStats: overrides != null && overrides.maintenanceStats == true,
			maintenanceAnalyze: overrides != null && overrides.maintenanceAnalyze == true,
			maintenanceDryRun: overrides != null && overrides.maintenanceDryRun == true,
			resetForce: overrides != null && overrides.resetForce == true,
			bootstrapDryRun: overrides != null && overrides.bootstrapDryRun == true,
			createDryRun: overrides != null && overrides.createDryRun == true,
			importDryRun: overrides != null && overrides.importDryRun == true,
			deleteDryRun: overrides != null && overrides.deleteDryRun == true,
			epicDryRun: overrides != null && overrides.epicDryRun == true,
			renamePrefixDryRun: overrides != null && overrides.renamePrefixDryRun == true,
			rulesDryRun: overrides != null && overrides.rulesDryRun == true,
			doltDryRun: overrides != null && overrides.doltDryRun == true};
	}

	// =========================================================================
	// 9. AutoPushRules: `push-state.json` codec
	// =========================================================================

	static function testAutoPushStateCodec():Void {
		final sample:PushStateRecord = {
			lastPush: "2026-03-09T12:00:00Z",
			lastCommit: "0123456789abcdefghijklmnopqrstuv"
		};
		final encoded = AutoPushRules.encodePushStateJson(sample);
		assertEquals('{\n  "last_push": "2026-03-09T12:00:00Z",\n  "last_commit": "0123456789abcdefghijklmnopqrstuv"\n}', encoded,
			"encode push-state matches json.MarshalIndent");

		switch AutoPushRules.parsePushStateJson(encoded) {
			case Success(decoded):
				assertEquals(sample.lastPush, decoded.lastPush, "round-trip last_push");
				assertEquals(sample.lastCommit, decoded.lastCommit, "round-trip last_commit");
			case Failure(err):
				assertTrue(false, 'unexpected parse failure: ${err}');
		}

		// Missing fields default to empty string
		switch AutoPushRules.parsePushStateJson("{}") {
			case Success(decoded):
				assertEquals("", decoded.lastPush, "empty object last_push");
				assertEquals("", decoded.lastCommit, "empty object last_commit");
			case Failure(err):
				assertTrue(false, 'unexpected empty object failure: ${err}');
		}

		// Corrupt JSON rejected
		assertTrue(AutoPushRules.parsePushStateJson("not json").match(Failure(_)), "corrupt JSON fails");
		assertTrue(AutoPushRules.parsePushStateJson("[]").match(Failure(_)), "array root fails");
		assertTrue(AutoPushRules.parsePushStateJson('{"last_push": 123}').match(Failure(_)), "non-string last_push fails");
		assertTrue(AutoPushRules.parsePushStateJson('{"last_commit": true}').match(Failure(_)), "non-string last_commit fails");
	}

	// =========================================================================
	// 10. AutoPushRules: Duration parsing & formatting (`5m`, `30s`, compound)
	// =========================================================================

	static function testAutoPushDurations():Void {
		assertFloatNear(300.0, AutoPushRules.parseGoDurationSeconds("5m"), 1e-6, "parse 5m");
		assertFloatNear(30.0, AutoPushRules.parseGoDurationSeconds("30s"), 1e-6, "parse 30s");
		assertFloatNear(90.0, AutoPushRules.parseGoDurationSeconds("1m30s"), 1e-6, "parse 1m30s");
		assertFloatNear(0.5, AutoPushRules.parseGoDurationSeconds("500ms"), 1e-6, "parse 500ms");
		assertFloatNear(1.5, AutoPushRules.parseGoDurationSeconds("1.5s"), 1e-6, "parse 1.5s");
		assertFloatNear(7200.0, AutoPushRules.parseGoDurationSeconds("2h"), 1e-6, "parse 2h");
		assertFloatNear(0.0001, AutoPushRules.parseGoDurationSeconds("100us"), 1e-9, "parse 100us");
		assertFloatNear(0.0001, AutoPushRules.parseGoDurationSeconds("100µs"), 1e-9, "parse 100µs");
		assertFloatNear(0.0, AutoPushRules.parseGoDurationSeconds("0"), 1e-9, "parse 0");
		assertFloatNear(5.0, AutoPushRules.parseGoDurationSeconds("5000000000"), 1e-6, "parse bare integer nanos");
		assertEquals(null, AutoPushRules.parseGoDurationSeconds(""), "empty duration returns null");
		assertEquals(null, AutoPushRules.parseGoDurationSeconds(null), "null duration returns null");
		assertEquals(null, AutoPushRules.parseGoDurationSeconds("10d"), "unsupported unit returns null");
		assertEquals(null, AutoPushRules.parseGoDurationSeconds("abc"), "garbage duration returns null");

		// Defaults
		assertFloatNear(300.0, AutoPushRules.effectiveIntervalSeconds(null), 1e-6, "default interval null -> 5m");
		assertFloatNear(300.0, AutoPushRules.effectiveIntervalSeconds(""), 1e-6, "default interval empty -> 5m");
		assertFloatNear(300.0, AutoPushRules.effectiveIntervalSeconds("0"), 1e-6, "default interval 0 -> 5m");
		assertFloatNear(300.0, AutoPushRules.effectiveIntervalSeconds("bad"), 1e-6, "default interval invalid -> 5m");
		assertFloatNear(10.0, AutoPushRules.effectiveIntervalSeconds("10s"), 1e-6, "custom interval 10s");

		assertFloatNear(30.0, AutoPushRules.effectiveTimeoutSeconds(null), 1e-6, "default timeout null -> 30s");
		assertFloatNear(30.0, AutoPushRules.effectiveTimeoutSeconds("0s"), 1e-6, "default timeout 0s -> 30s");
		assertFloatNear(30.0, AutoPushRules.effectiveTimeoutSeconds("-5s"), 1e-6, "negative timeout -> 30s");
		assertFloatNear(45.0, AutoPushRules.effectiveTimeoutSeconds("45s"), 1e-6, "custom timeout 45s");

		// Go duration string formatting
		assertEquals("5m0s", AutoPushRules.formatGoDuration(300.0), "format 300s -> 5m0s");
		assertEquals("30s", AutoPushRules.formatGoDuration(30.0), "format 30s -> 30s");
		assertEquals("1m30s", AutoPushRules.formatGoDuration(90.0), "format 90s -> 1m30s");
		assertEquals("1h0m0s", AutoPushRules.formatGoDuration(3600.0), "format 3600s -> 1h0m0s");
		assertEquals("500ms", AutoPushRules.formatGoDuration(0.5), "format 0.5s -> 500ms");
		assertEquals("0s", AutoPushRules.formatGoDuration(0.0), "format 0s");
	}

	// =========================================================================
	// 11. AutoPushRules: Debounce & change detection
	// =========================================================================

	static function testAutoPushDebounceAndChangeDetection():Void {
		assertTrue(AutoPushRules.shouldThrottle(true, 10.0, 300.0), "throttled when elapsed < interval");
		assertTrue(!AutoPushRules.shouldThrottle(true, 300.0, 300.0), "not throttled when elapsed == interval");
		assertTrue(!AutoPushRules.shouldThrottle(true, 301.0, 300.0), "not throttled when elapsed > interval");
		assertTrue(!AutoPushRules.shouldThrottle(false, 1.0, 300.0), "not throttled without valid last_push");

		assertTrue(AutoPushRules.hasUnchangedCommit("abc123", "abc123"), "matching non-empty commits unchanged");
		assertTrue(!AutoPushRules.hasUnchangedCommit("abc123", "def456"), "differing commits changed");
		assertTrue(!AutoPushRules.hasUnchangedCommit("", "abc123"), "empty previous commit is not unchanged");
		assertTrue(!AutoPushRules.hasUnchangedCommit("", ""), "both empty is not unchanged");

		assertEquals("dolt auto-push: throttled (last push 42s ago, interval 5m0s)\n", AutoPushRules.formatThrottledDebug("42s", "5m0s"),
			"throttled debug message");
	}

	// =========================================================================
	// 12. AutoPushRules: Failure throttle & stderr warning formatting
	// =========================================================================

	static function testAutoPushFailureThrottleAndWarnings():Void {
		// Failure throttle updates last_push while preserving last_commit
		final prev:PushStateRecord = {
			lastPush: "2026-03-09T10:00:00Z",
			lastCommit: "oldcommit00000000000000000000000"
		};
		final afterFail = AutoPushRules.nextStateOnFailure(prev, "2026-03-09T12:00:00Z");
		assertEquals("2026-03-09T12:00:00Z", afterFail.lastPush, "failure updates last_push");
		assertEquals("oldcommit00000000000000000000000", afterFail.lastCommit, "failure preserves prior last_commit");

		final afterFirstFail = AutoPushRules.nextStateOnFailure(null, "2026-03-09T12:00:00Z");
		assertEquals("2026-03-09T12:00:00Z", afterFirstFail.lastPush, "first failure records last_push");
		assertEquals("", afterFirstFail.lastCommit, "first failure leaves last_commit empty");

		final afterSuccess = AutoPushRules.nextStateOnSuccess("2026-03-09T12:05:00Z", "newcommit11111111111111111111111");
		assertEquals("2026-03-09T12:05:00Z", afterSuccess.lastPush, "success records last_push");
		assertEquals("newcommit11111111111111111111111", afterSuccess.lastCommit, "success records new last_commit");

		// Timeout detection & formatting
		assertTrue(AutoPushRules.isTimeoutError("context deadline exceeded"), "exact timeout match");
		assertTrue(AutoPushRules.isTimeoutError("push to origin/main: context deadline exceeded"), "wrapped timeout match");
		assertTrue(!AutoPushRules.isTimeoutError("remote origin not found"), "regular error is not timeout");

		final timeoutWarn = AutoPushRules.formatFailureWarning("context deadline exceeded", "30s");
		assertEquals("Warning: dolt auto-push timed out after 30s (remote may be unreachable)\n", timeoutWarn, "timeout warning line");

		// Plain failure warning
		final plainWarn = AutoPushRules.formatFailureWarning("push to origin/main: network down", "30s");
		assertEquals("Warning: dolt auto-push failed: push to origin/main: network down\n", plainWarn, "plain failure warning");

		// Diverged history guidance appended via DoltRemoteRules + DoltView
		final divergedWarn = AutoPushRules.formatFailureWarning("push failed: no common ancestor", "30s");
		assertContains(divergedWarn, "Warning: dolt auto-push failed: push failed: no common ancestor\n", "diverged header");
		assertContains(divergedWarn, "Local and remote Dolt histories have diverged.", "diverged guidance");
		assertContains(divergedWarn, "bd dolt push --force", "diverged force push recovery");

		// Ordinary non-fast-forward race must NOT advise --force
		final raceWarn = AutoPushRules.formatFailureWarning("cannot update manifest: node is not a descendant", "30s");
		assertEquals("Warning: dolt auto-push failed: cannot update manifest: node is not a descendant\n", raceWarn,
			"non-fast-forward race omits diverged force-push guidance");

		// Ancestor PK mismatch guidance appended via DoltRemoteRules + DoltView
		final pkWarn = AutoPushRules.formatFailureWarning("cannot merge because table dependencies has different primary keys in its common ancestor", "30s");
		assertContains(pkWarn, "Warning: dolt auto-push failed: ", "PK mismatch header");
		assertContains(pkWarn, 'Dolt refused to merge: table "dependencies" has different primary keys across', "PK mismatch table guidance");
		assertContains(pkWarn, "This is a schema fork:", "PK mismatch explanation");
	}

	// =========================================================================
	// 13. CommandRegistry, ConfigKeys, & DoltRemoteStoreAccess.pushWithTimeout
	// =========================================================================

	static function testRegistryConfigAndPortWiring():Void {
		// CommandRegistry owns merge-slot and all 4 subcommands
		assertTrue(acceptsCommandName("merge-slot"), "registry accepts merge-slot");
		assertTrue(OWNED_COMMANDS.indexOf("merge-slot") >= 0, "OWNED_COMMANDS has merge-slot");
		assertTrue(OWNED_COMMANDS.indexOf("merge-slot acquire") >= 0, "OWNED_COMMANDS has merge-slot acquire");
		assertTrue(OWNED_COMMANDS.indexOf("merge-slot check") >= 0, "OWNED_COMMANDS has merge-slot check");
		assertTrue(OWNED_COMMANDS.indexOf("merge-slot create") >= 0, "OWNED_COMMANDS has merge-slot create");
		assertTrue(OWNED_COMMANDS.indexOf("merge-slot release") >= 0, "OWNED_COMMANDS has merge-slot release");

		// Ensure OWNED_COMMANDS remains strictly sorted in byte order
		for (i in 1...OWNED_COMMANDS.length)
			assertTrue(OWNED_COMMANDS[i - 1] < OWNED_COMMANDS[i], 'OWNED_COMMANDS sorted at ${i}: ${OWNED_COMMANDS[i - 1]} < ${OWNED_COMMANDS[i]}');

		// ConfigKeys recognizes all auto-push and local-only keys as YAML-only
		assertTrue(isYamlOnlyKey("dolt.auto-push"), "dolt.auto-push is YAML-only");
		assertTrue(isYamlOnlyKey("dolt.auto-push-interval"), "dolt.auto-push-interval is YAML-only");
		assertTrue(isYamlOnlyKey("dolt.auto-push-timeout"), "dolt.auto-push-timeout is YAML-only");
		assertTrue(isYamlOnlyKey("dolt.local-only"), "dolt.local-only is YAML-only");

		// Default UnavailableDoltRemoteStore refuses pushWithTimeout cleanly with NO_CGO_EMBEDDED_ERROR
		switch DoltRemoteStoreAccess.pushWithTimeout("/tmp/nonexistent", "beads", "origin", 30.0) {
			case Failure(err):
				assertEquals(NO_CGO_EMBEDDED_ERROR, err, "nocgo pushWithTimeout returns NO_CGO_EMBEDDED_ERROR");
			case Success(_):
				assertTrue(false, "expected nocgo failure");
		}

		// Stub installation forwards pushWithTimeout cleanly
		final stub = new StubAutoPushRemoteStore();
		DoltRemoteStoreAccess.install(stub);
		switch DoltRemoteStoreAccess.pushWithTimeout("/ws/.beads", "beads", "origin", 12.5) {
			case Success(ok):
				assertTrue(ok, "stub pushWithTimeout succeeds");
			case Failure(err):
				assertTrue(false, 'unexpected stub failure: ${err}');
		}
		assertArrayEquals(["origin"], stub.pushedRemotes, "stub captured remote");
		assertFloatNear(12.5, stub.pushedTimeouts[0], 1e-6, "stub captured timeoutSeconds");

		stub.nextPushResult = Failure("context deadline exceeded");
		switch DoltRemoteStoreAccess.pushWithTimeout("/ws/.beads", "beads", "origin", 0.5) {
			case Failure(err):
				assertTrue(AutoPushRules.isTimeoutError(err), "stub timeout error classified");
			case Success(_):
				assertTrue(false, "expected stub timeout failure");
		}

		// Command enum variants compile cleanly
		final cmds:Array<Command> = [MergeSlot, MergeSlotCreate, MergeSlotCheck, MergeSlotAcquire, MergeSlotRelease];
		assertEquals(5, cmds.length, "five MergeSlot Command enum variants");
	}
}
