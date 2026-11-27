package beadshx.ready;

import beadshx.relation.DependencyCycle.walkBlockingCycles;
import beadshx.relation.RelatedIssue;
import beadshx.relation.RelatedIssue.relatedIssue;
import beadshx.store.IssueListItem;
import beadshx.store.IssueRecord;
import beadshx.store.ReadyExplainReads;

/** One issue on upstream's blocked list and the IDs of its blockers, in upstream's order. */
typedef BlockedEntry = {
	final issue:RelatedIssue;
	final blockedBy:Array<String>;
}

/** One dependency row of a ready issue, as far as the explanation reads it. */
typedef ReadyDependency = {
	final dependsOnId:String;
	final type:String;
}

/** The `blocks` edges from an issue and to it. */
typedef ReadyDependencyCounts = {
	final dependencies:Int;
	final dependents:Int;
}

/**
	What upstream's explanation reads after the ready and the blocked lists
	(cmd/bd/ready.go:471-503): the ready issues' counts and dependency rows,
	the blockers' records and the cycles. A part that upstream could not read
	is empty.
**/
typedef ReadyExplainFacts = {
	final counts:Map<String, ReadyDependencyCounts>;
	final dependencies:Map<String, Array<ReadyDependency>>;
	final blockers:Map<String, ReadyBlockerInfo>;
	final cycles:Array<Array<String>>;
}

/**
	Builds `ready --explain` policy from copied storage facts.

	The storage boundary supplies issue rows, dependency edges, the exact ready
	set, and upstream's blocked list and cycles. Haxe owns the explanation,
	blocker hydration, parent selection, and the stand-in lists where no
	Haxe-owned SQL reads them; no native facade owns this public command
	behavior.
**/
final class ReadyExplain {
	/**
		Ports upstream types.BuildReadyExplanation (internal/types/types.go:1718-1810).
		`blocked` is upstream's GetBlockedIssues list, kept in its order. Each
		ready issue takes its counts and its resolved blockers and parent from
		its dependency rows in `facts`; each blocker its title, status and
		priority from its record, and a blocker without a record keeps only its
		ID, as upstream's.
	**/
	public static function build(readyIssues:Array<IssueListItem>, blocked:Array<BlockedEntry>, facts:ReadyExplainFacts):ReadyExplanation {
		final ready = new Array<ReadyExplainItem>();
		for (issue in readyIssues) {
			var parent:Null<String> = null;
			final resolved = new Array<String>();
			final found = facts.dependencies.get(issue.id);
			final dependencies = found == null ? [] : found;
			for (dependency in dependencies) {
				switch dependency.type {
					case "blocks" | "conditional-blocks" | "waits-for":
						resolved.push(dependency.dependsOnId);
					case "parent-child" if (parent == null):
						parent = dependency.dependsOnId;
					case _:
				}
			}
			final counts = facts.counts.get(issue.id);
			final item:ReadyExplainItem = {
				issue: issue,
				reason: resolved.length == 0 ? "no blocking dependencies" : '${resolved.length} blocker(s) resolved',
				resolvedBlockers: resolved.length == 0 ? null : resolved,
				dependencyCount: counts == null ? 0 : counts.dependencies,
				dependentCount: counts == null ? 0 : counts.dependents,
				parent: parent
			};
			ready.push(item);
		}

		final blockedItems = new Array<BlockedExplainItem>();
		for (entry in blocked) {
			final blockers = new Array<ReadyBlockerInfo>();
			for (id in entry.blockedBy) {
				final blocker = facts.blockers.get(id);
				blockers.push(blocker == null ? {
					id: id,
					title: "",
					status: "",
					priority: 0
				} : blocker);
			}
			blockedItems.push({issue: entry.issue, blockedBy: blockers, blockedByCount: entry.blockedBy.length});
		}

		return {ready: ready, blocked: blockedItems, cycles: facts.cycles};
	}

	/** Upstream's blocker IDs, each once, in the order of the blocked list: GetIssuesByIDs reads their records. */
	public static function blockerIds(blocked:Array<BlockedEntry>):Array<String> {
		final seen = new Map<String, Bool>();
		final ids = new Array<String>();
		for (entry in blocked)
			for (id in entry.blockedBy)
				if (!seen.exists(id)) {
					seen.set(id, true);
					ids.push(id);
				}
		return ids;
	}

	/** The facts of an embedded workspace, from upstream's own four reads. */
	public static function factsFromReads(reads:ReadyExplainReads):ReadyExplainFacts {
		final counts = new Map<String, ReadyDependencyCounts>();
		for (id => value in reads.counts)
			counts.set(id, {dependencies: value.dependencies, dependents: value.dependents});
		final dependencies = new Map<String, Array<ReadyDependency>>();
		for (id => rows in reads.dependencies)
			dependencies.set(id, [for (row in rows) {dependsOnId: row.dependsOnId, type: row.type}]);
		final blockers = new Map<String, ReadyBlockerInfo>();
		for (issue in reads.blockers)
			blockers.set(issue.id, blockerInfo(issue));
		return {
			counts: counts,
			dependencies: dependencies,
			blockers: blockers,
			cycles: reads.cycles
		};
	}

	/**
		The facts where no Haxe-owned SQL makes upstream's reads (server-mode and
		proxied workspaces): the counts and dependency rows that the counted
		ready read carries, and the candidates' records for the blockers.
	**/
	public static function factsFromRows(readyIssues:Array<IssueListItem>, candidates:Array<IssueListItem>, cycles:Array<Array<String>>):ReadyExplainFacts {
		final counts = new Map<String, ReadyDependencyCounts>();
		final dependencies = new Map<String, Array<ReadyDependency>>();
		for (issue in readyIssues) {
			counts.set(issue.id, {dependencies: issue.dependencyCount, dependents: issue.dependentCount});
			dependencies.set(issue.id, [
				for (dependency in issue.dependencies)
					{dependsOnId: dependency.dependsOnId, type: dependency.dependencyType}
			]);
		}
		final blockers = new Map<String, ReadyBlockerInfo>();
		for (issue in candidates)
			blockers.set(issue.id, blockerInfo(issue));
		return {
			counts: counts,
			dependencies: dependencies,
			blockers: blockers,
			cycles: cycles
		};
	}

	static function blockerInfo(issue:IssueRecord):ReadyBlockerInfo {
		return {
			id: issue.id,
			title: issue.title,
			status: issue.status,
			priority: issue.priority
		};
	}

	/**
		The blocked list where no Haxe-owned SQL reads the stored `is_blocked` flag yet
		(server-mode and proxied workspaces): each candidate with an open blocker, in
		the candidates' order, named by its blocking annotations. It differs from
		upstream's list when a stored flag disagrees with the blocking edges.
	**/
	public static function blockedFromEdges(candidates:Array<IssueListItem>):Array<BlockedEntry> {
		return [
			for (issue in candidates)
				if (issue.blockedBy.length > 0) {issue: relatedIssue(issue, issue.labels, issue.longFields, ""), blockedBy: issue.blockedBy}
		];
	}

	/**
		The cycles where no Haxe-owned SQL reads the blocking graph yet (server-mode and
		proxied workspaces), walked as upstream DetectCyclesInTx walks them (see
		walkBlockingCycles). The graph holds the candidates' own `blocks` and
		`conditional-blocks` edges in the candidates' order, and like upstream each
		cycle leaves out a member without a record. An edge from an ID without a
		record is not among the candidates' edges, so a cycle through such an ID is
		missing here.
	**/
	public static function cyclesFromEdges(candidates:Array<IssueListItem>):Array<Array<String>> {
		final known = new Map<String, Bool>();
		final graph = new Map<String, Array<String>>();
		for (issue in candidates) {
			known.set(issue.id, true);
			for (dependency in issue.dependencies)
				if (dependency.dependencyType == "blocks" || dependency.dependencyType == "conditional-blocks") {
					var targets = graph.get(dependency.issueId);
					if (targets == null) {
						targets = [];
						graph.set(dependency.issueId, targets);
					}
					targets.push(dependency.dependsOnId);
				}
		}
		final cycles = new Array<Array<String>>();
		for (path in walkBlockingCycles(graph)) {
			final members = [for (id in path) if (known.exists(id)) id];
			if (members.length > 0)
				cycles.push(members);
		}
		return cycles;
	}
}
