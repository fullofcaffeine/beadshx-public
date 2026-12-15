import beadshx.ready.MoleculeDependency;
import beadshx.ready.MoleculeReady;
import beadshx.ready.MoleculeStep;
import beadshx.ready.MoleculeSubgraph;
import beadshx.ready.GatedReady;
import beadshx.ready.ReadyExplain;
import beadshx.store.GatedMoleculeReads;
import beadshx.store.IssueListDependency;
import beadshx.store.IssueListItem;
import beadshx.store.JsonInteger;
import beadshx.store.StoredMetadata;
import beadshx.store.OptionalInt;
import beadshx.store.StoreResult;

final class Main {
	static var failures = 0;

	static function main():Void {
		blocksAndParallelizes();
		waitsForAnyChild();
		cyclesTerminate();
		hierarchicalFallbackRespectsReparenting();
		explainsReadyBlockedAndCycles();
		discoversAndFiltersGatedMolecules();
		discoversGatedMoleculesFromReads();
		if (failures > 0)
			throw '${failures} ready Haxe contract(s) failed';
		Sys.println("ready Haxe contracts: PASS");
	}

	static function blocksAndParallelizes():Void {
		final steps = [
			step("mol", "open"),
			step("mol.1", "open"),
			step("mol.2", "open"),
			step("mol.3", "open")
		];
		final dependencies = [
			parent("mol.1", "mol"),
			parent("mol.2", "mol"),
			parent("mol.3", "mol"),
			blocks("mol.3", "mol.1")
		];
		final analysis = MoleculeReady.analyze("mol", steps, dependencies);
		equal(analysis.totalSteps, 4);
		equal(analysis.readySteps, 3);
		final blocked = info(analysis, "mol.3");
		equal(blocked.isReady, false);
		equal(blocked.blockedBy.join(","), "mol.1");
		final first = info(analysis, "mol.1");
		equal(first.blocks.join(","), "mol.3");
	}

	static function waitsForAnyChild():Void {
		final steps = [
			step("mol", "open"),
			step("mol.spawn", "open"),
			step("mol.child", "closed"),
			step("mol.gate", "open")
		];
		final dependencies:Array<MoleculeDependency> = [
			parent("mol.spawn", "mol"),
			parent("mol.child", "mol.spawn"),
			parent("mol.gate", "mol"),
			{
				issueId: "mol.gate",
				dependsOnId: "mol.spawn",
				dependencyType: "waits-for",
				metadata: '{"gate":"any-children"}'
			}
		];
		final analysis = MoleculeReady.analyze("mol", steps, dependencies);
		equal(info(analysis, "mol.gate").isReady, true);
	}

	static function cyclesTerminate():Void {
		final steps = [step("mol", "open"), step("mol.1", "open"), step("mol.2", "open")];
		final analysis = MoleculeReady.analyze("mol", steps, [blocks("mol.1", "mol.2"), blocks("mol.2", "mol.1")]);
		equal(info(analysis, "mol.1").isReady, false);
		equal(info(analysis, "mol.2").isReady, false);
	}

	static function hierarchicalFallbackRespectsReparenting():Void {
		final ids = MoleculeSubgraph.collectIds("mol", [
			{id: "mol", parents: []},
			{id: "mol.1", parents: []},
			{id: "mol.1.1", parents: []},
			{id: "mol.2", parents: ["other"]},
			{id: "named-child", parents: ["mol"]},
			{id: "other", parents: []}
		]);
		equal(ids.join(","), "mol,named-child,mol.1,mol.1.1");
	}

	static function explainsReadyBlockedAndCycles():Void {
		final first = issue("first", "open", 1, [], [], 1, 1);
		final second = issue("second", "closed", 2, [], [], 1, 0);
		final ready = issue("ready", "open", 2, [edge("ready", "second", "blocks"), edge("ready", "parent", "parent-child")], [], 2, 0);
		final blocked = issue("blocked", "open", 2, [edge("blocked", "first", "blocks")], ["first"], 1, 0);
		final left = issue("left", "open", 2, [edge("left", "right", "conditional-blocks")], ["right"], 1, 0);
		final right = issue("right", "open", 2, [edge("right", "left", "blocks")], ["left"], 1, 0);
		final candidates = [first, second, ready, blocked, left, right];
		final fromEdges = ReadyExplain.blockedFromEdges(candidates);
		equal(fromEdges.length, 3);
		equal(fromEdges[0].issue.id, "blocked");
		// Upstream's GetIssuesByIDsInTx leaves the derived flag out of the blocked records.
		equal(fromEdges[0].issue.longFields.isBlocked, false);
		// The stand-in walk keeps edge order and starts from the nodes in byte order.
		final edgeCycles = ReadyExplain.cyclesFromEdges(candidates);
		final explanation = ReadyExplain.build([first, ready], fromEdges, ReadyExplain.factsFromRows([first, ready], candidates, edgeCycles));
		equal(explanation.ready.length, 2);
		equal(explanation.ready[0].reason, "no blocking dependencies");
		equal(explanation.ready[0].resolvedBlockers, null);
		equal(explanation.ready[1].reason, "1 blocker(s) resolved");
		equal(explanation.ready[1].resolvedBlockers.join(","), "second");
		equal(explanation.ready[1].parent, "parent");
		equal(explanation.blocked.length, 3);
		equal(explanation.blocked[0].blockedBy[0].title, "first");
		equal(explanation.cycles.length, 1);
		equal(explanation.cycles[0].join(","), "left,right");

		// Upstream's stored-flag list keeps its order and its blockers, also a closed one or
		// one without a record, which keeps only its ID.
		final storedBlocked = [
			{issue: fromEdges[2].issue, blockedBy: ["ghost"]},
			{issue: fromEdges[0].issue, blockedBy: ["first", "second"]}
		];
		final stored = ReadyExplain.build([first], storedBlocked, ReadyExplain.factsFromRows([first], candidates, [["right", "left"], ["first"]]));
		equal(stored.blocked.length, 2);
		equal(stored.blocked[0].issue.id, "right");
		equal(stored.blocked[0].blockedBy[0].id, "ghost");
		equal(stored.blocked[0].blockedBy[0].title, "");
		equal(stored.blocked[0].blockedBy[0].status, "");
		equal(stored.blocked[1].blockedByCount, 2);
		equal(stored.blocked[1].blockedBy[1].status, "closed");
		// Upstream's DetectCycles list keeps its order and each cycle's first member.
		equal(stored.cycles.length, 2);
		equal(stored.cycles[0].join(","), "right,left");
		equal(stored.cycles[1].join(","), "first");

		// Upstream's own reads: each blocker once, in the blocked list's order; a part whose read failed is empty.
		equal(ReadyExplain.blockerIds(storedBlocked).join(","), "ghost,first,second");
		final facts = ReadyExplain.factsFromReads({
			counts: ["ready" => {dependencies: 2, dependents: 3}],
			dependencies: [
				"ready" => [
					{dependsOnId: "second", type: "waits-for"},
					{dependsOnId: "parent", type: "parent-child"}
				]
			],
			cycles: [],
			blockers: [],
			failures: [null, null, null, null]
		});
		final fromReads = ReadyExplain.build([first, ready], storedBlocked, facts);
		equal(fromReads.ready[0].dependencyCount, 0);
		equal(fromReads.ready[1].dependentCount, 3);
		equal(fromReads.ready[1].resolvedBlockers.join(","), "second");
		equal(fromReads.ready[1].parent, "parent");
		equal(fromReads.blocked[1].blockedBy[0].title, "");
		equal(fromReads.cycles.length, 0);
	}

	static function discoversAndFiltersGatedMolecules():Void {
		final root = issue("mol", "in_progress", 2, [], [], 0, 0, "molecule");
		final gate = issue("mol.gate", "closed", 2, [edge("mol.gate", "mol", "parent-child")], [], 1, 1, "gate", [], "gh:run");
		final step = issue("mol.step", "open", 2, [edge("mol.step", "mol", "parent-child"), edge("mol.step", "mol.gate", "blocks")], [], 2, 0);
		final discovered = GatedReady.discover([step], [root, gate, step]);
		equal(discovered.length, 1);
		equal(discovered[0].moleculeId, "mol");
		equal(discovered[0].closedGate.id, "mol.gate");
		equal(discovered[0].readyStep.id, "mol.step");

		final openGate = issue("mol.gate", "open", 2, gate.dependencies, [], 1, 1, "gate");
		equal(GatedReady.discover([step], [root, openGate, step]).length, 0);

		final hook = issue("mol.hook", "hooked", 2, [edge("mol.hook", "mol", "parent-child")], [], 1, 0);
		equal(GatedReady.discover([step], [root, gate, step, hook]).length, 0);
	}

	/** Upstream findGateReadyMolecules skips each later read that fails, on its own. */
	static function discoversGatedMoleculesFromReads():Void {
		final root = issue("mol", "in_progress", 2, [], [], 0, 0, "molecule");
		final gate = issue("mol.gate", "closed", 2, [], [], 0, 0, "gate");
		final step = issue("mol.step", "open", 2, [], [], 0, 0);
		final hook = issue("mol.hook", "hooked", 2, [], [], 0, 0);
		final reads = new FakeGatedReads([root, gate, step, hook], ["mol.step" => "mol", "mol.gate" => "mol", "mol.hook" => "mol"], ["mol.gate" => [step]]);
		final found = GatedReady.discoverFromReads([gate], [step], reads);
		equal(found.length, 1);
		equal(found[0].moleculeId, "mol");
		equal(found[0].moleculeTitle, "mol");
		equal(found[0].closedGate.id, "mol.gate");
		equal(found[0].readyStep.id, "mol.step");
		// A step that is not ready, a failed dependents read and failed dependency records each find nothing.
		equal(GatedReady.discoverFromReads([gate], [], reads).length, 0);
		reads.failDependents = true;
		equal(GatedReady.discoverFromReads([gate], [step], reads).length, 0);
		reads.failDependents = false;
		reads.failRecords = true;
		equal(GatedReady.discoverFromReads([gate], [step], reads).length, 0);
		reads.failRecords = false;
		// A hooked issue of the molecule filters it out; a failed hooked read only drops that filter.
		reads.hooked = Success([hook]);
		equal(GatedReady.discoverFromReads([gate], [step], reads).length, 0);
		reads.hooked = Failure("hooked read failed");
		equal(GatedReady.discoverFromReads([gate], [step], reads).length, 1);
	}

	static function step(id:String, status:String):MoleculeStep {
		return {
			id: id,
			title: id,
			status: status,
			priority: 2,
			issueType: "task"
		};
	}

	static function parent(issueId:String, parentId:String):MoleculeDependency {
		return {
			issueId: issueId,
			dependsOnId: parentId,
			dependencyType: "parent-child",
			metadata: ""
		};
	}

	static function blocks(issueId:String, blockerId:String):MoleculeDependency {
		return {
			issueId: issueId,
			dependsOnId: blockerId,
			dependencyType: "blocks",
			metadata: ""
		};
	}

	static function edge(issueId:String, dependsOnId:String, dependencyType:String):IssueListDependency {
		return {
			id: '${issueId}-${dependsOnId}',
			issueId: issueId,
			dependsOnId: dependsOnId,
			dependencyType: dependencyType,
			createdAt: "2026-08-25T00:00:00Z",
			createdBy: "tester",
			metadata: "",
			threadId: ""
		};
	}

	static function issue(id:String, status:String, priority:Int, dependencies:Array<IssueListDependency>, blockedBy:Array<String>, dependencyCount:Int,
			dependentCount:Int, issueType:String = "task", labels:Array<String> = null, awaitType:String = ""):IssueListItem {
		final zero = switch JsonInteger.parse("0") {
			case Failure(message): throw message;
			case Success(value): value;
		};
		return {
			id: id,
			title: id,
			description: "",
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: status,
			priority: priority,
			issueType: issueType,
			assignee: "",
			owner: "fixture",
			estimatedMinutes: beadshx.store.OptionalIssueInteger.IntegerAbsent,
			createdAt: "2026-08-25T00:00:00Z",
			createdBy: "tester",
			updatedAt: "2026-08-25T00:00:00Z",
			startedAt: "",
			closedAt: "",
			closeReason: "",
			closedBySession: "",
			dueAt: "",
			deferUntil: "",
			externalRef: null,
			sourceSystem: "",
			metadata: StoredMetadata.fromSql(""),
			wispType: "",
			moleculeType: "",
			longFields: {
				contentHash: "",
				isBlocked: blockedBy.length > 0,
				leaseExpiresAt: "",
				heartbeatAt: "",
				leaseGrantedNode: "",
				rowVersion: zero,
				compactionLevel: 0,
				compactedAt: "",
				compactedAtCommit: null,
				originalSize: 0,
				sourceRepo: "",
				sender: "",
				ephemeral: false,
				noHistory: false,
				storageClass: "",
				pinned: false,
				template: false,
				bondedFrom: [],
				awaitType: awaitType,
				awaitId: "",
				timeout: "",
				timeoutNanos: zero,
				waiters: [],
				sourceFormula: "",
				sourceLocation: "",
				workType: "",
				eventKind: "",
				actor: "",
				target: "",
				payload: "",
				isLitePartial: false
			},
			labels: labels == null ? [] : labels,
			dependencies: dependencies,
			dependencyCount: dependencyCount,
			dependentCount: dependentCount,
			commentCount: 0,
			parent: "",
			blockedBy: blockedBy,
			blocks: [],
			blockingParent: ""
		};
	}

	static function info(analysis:beadshx.ready.MoleculeReadyAnalysis, id:String):beadshx.ready.MoleculeParallelInfo {
		for (value in analysis.steps)
			if (value.stepId == id)
				return value;
		throw 'missing analysis for ${id}';
	}

	static function equal<T>(actual:T, expected:T):Void {
		if (actual != expected) {
			failures++;
			Sys.println('expected ${expected}, got ${actual}');
		}
	}
}

/** Answers ready --gated's store calls from fixed issues, parents and dependents, and fails the ones a test asks for. */
private final class FakeGatedReads implements GatedMoleculeReads {
	public var failDependents = false;
	public var failRecords = false;
	public var hooked:StoreResult<Array<IssueListItem>> = Success([]);

	final issues = new Map<String, IssueListItem>();
	final parents:Map<String, String>;
	final dependentsOf:Map<String, Array<IssueListItem>>;

	public function new(all:Array<IssueListItem>, parents:Map<String, String>, dependentsOf:Map<String, Array<IssueListItem>>) {
		for (item in all)
			issues.set(item.id, item);
		this.parents = parents;
		this.dependentsOf = dependentsOf;
	}

	public function closedGates():StoreResult<Array<IssueListItem>> {
		return Success([
			for (item in issues)
				if (item.issueType == "gate" && item.status == "closed") item
		]);
	}

	public function hookedIssues():StoreResult<Array<IssueListItem>> {
		return hooked;
	}

	public function dependents(id:String):StoreResult<Array<IssueListItem>> {
		if (failDependents)
			return Failure("dependents read failed");
		final found = dependentsOf.get(id);
		return Success(found == null ? [] : found);
	}

	public function dependencyRecords(ids:Array<String>):StoreResult<Map<String, Array<{dependsOnId:String, type:String}>>> {
		if (failRecords)
			return Failure("dependency records read failed");
		final records = new Map<String, Array<{dependsOnId:String, type:String}>>();
		for (id in ids) {
			final parent = parents.get(id);
			records.set(id, parent == null ? [] : [{dependsOnId: parent, type: "parent-child"}]);
		}
		return Success(records);
	}

	public function issuesByIds(ids:Array<String>):StoreResult<Array<IssueListItem>> {
		return Success([for (id in ids) if (issues.exists(id)) issues.get(id)]);
	}

	public function issue(id:String):StoreResult<IssueListItem> {
		final found = issues.get(id);
		return found == null ? Failure('not found: issue $id') : Success(found);
	}
}
