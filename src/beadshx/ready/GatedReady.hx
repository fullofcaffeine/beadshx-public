package beadshx.ready;

import beadshx.store.GatedMoleculeReads;
import beadshx.store.IssueListItem;

/**
	Discovers gate-resumable molecules from copied issue and dependency facts.

	Haxe owns gate selection, parent traversal, hook exclusion, deduplication,
	and ordering. Storage supplies only typed rows and the exact ready issue set.
**/
final class GatedReady {
	static inline final MAX_PARENT_DEPTH = 50;

	public static function discover(readyIssues:Array<IssueListItem>, candidates:Array<IssueListItem>):Array<GatedMolecule> {
		final byId = new Map<String, IssueListItem>();
		final parentOf = new Map<String, String>();
		for (issue in candidates) {
			byId.set(issue.id, issue);
			for (dependency in issue.dependencies)
				if (dependency.dependencyType == "parent-child" && !parentOf.exists(issue.id))
					parentOf.set(issue.id, dependency.dependsOnId);
		}

		final readyIds = new Map<String, Bool>();
		for (issue in readyIssues)
			readyIds.set(issue.id, true);

		final hookedMolecules = new Map<String, Bool>();
		for (issue in candidates)
			if (issue.status == "hooked") {
				hookedMolecules.set(issue.id, true);
				final root = moleculeRoot(issue.id, byId, parentOf);
				if (root != null)
					hookedMolecules.set(root.id, true);
			}

		final gates = [
			for (issue in candidates)
				if (issue.issueType == "gate" && issue.status == "closed") issue
		];
		final resultByRoot = new Map<String, GatedMolecule>();
		for (gate in gates) {
			for (dependent in candidates) {
				if (!readyIds.exists(dependent.id) || !dependsOn(dependent, gate.id))
					continue;
				final root = moleculeRoot(dependent.id, byId, parentOf);
				if (root == null || hookedMolecules.exists(root.id) || resultByRoot.exists(root.id))
					continue;
				resultByRoot.set(root.id, {
					moleculeId: root.id,
					moleculeTitle: root.title,
					closedGate: gate,
					readyStep: dependent
				});
			}
		}

		final result = [for (molecule in resultByRoot) molecule];
		result.sort(function(left, right) return compareStrings(left.moleculeId, right.moleculeId));
		return result;
	}

	/**
		Upstream findGateReadyMolecules after its ready read
		(cmd/bd/mol_ready_gated.go:156-243), one store call for each of its
		reads: the hooked issues and their molecules, whose failures only drop
		the hook filter; each closed gate's dependents, whose failure skips the
		gate; the molecules of the ready dependents; and each molecule's
		record, whose failure skips the molecule. The first ready dependent of
		a molecule, in the order of the gates and their dependents, is its
		ready step.
	**/
	public static function discoverFromReads(closedGates:Array<IssueListItem>, readyIssues:Array<IssueListItem>,
			reads:GatedMoleculeReads):Array<GatedMolecule> {
		final readyIds = new Map<String, Bool>();
		for (issue in readyIssues)
			readyIds.set(issue.id, true);
		final hookedMolecules = new Map<String, Bool>();
		switch reads.hookedIssues() {
			case Success(hooked) if (hooked.length > 0):
				final hookedIds = [for (issue in hooked) issue.id];
				for (id in hookedIds)
					hookedMolecules.set(id, true);
				for (root in parentMolecules(reads, hookedIds))
					hookedMolecules.set(root, true);
			case Success(_) | Failure(_):
		}
		final readyDependents = new Array<{gate:IssueListItem, dependent:IssueListItem}>();
		for (gate in closedGates)
			switch reads.dependents(gate.id) {
				case Failure(_):
				case Success(dependents):
					for (dependent in dependents)
						if (readyIds.exists(dependent.id))
							readyDependents.push({gate: gate, dependent: dependent});
			}
		final roots = parentMolecules(reads, [for (pair in readyDependents) pair.dependent.id]);
		final byMolecule = new Map<String, GatedMolecule>();
		for (pair in readyDependents) {
			final moleculeId = roots.get(pair.dependent.id);
			if (moleculeId == null || moleculeId == "" || hookedMolecules.exists(moleculeId) || byMolecule.exists(moleculeId))
				continue;
			switch reads.issue(moleculeId) {
				case Failure(_):
				case Success(molecule):
					byMolecule.set(moleculeId, {
						moleculeId: moleculeId,
						moleculeTitle: molecule.title,
						closedGate: pair.gate,
						readyStep: pair.dependent
					});
			}
		}
		final result = [for (molecule in byMolecule) molecule];
		result.sort(function(left, right) return compareStrings(left.moleculeId, right.moleculeId));
		return result;
	}

	/**
		Upstream findParentMolecules (cmd/bd/mol_current.go:390-490): each ID's
		parent-child chain, walked one level at a time with one dependency read
		for the whole level, up to 50 levels, then one read of the roots; a root
		that is an epic, a molecule or carries the template label is the ID's
		molecule. A failure of either read leaves no molecules.
	**/
	static function parentMolecules(reads:GatedMoleculeReads, ids:Array<String>):Map<String, String> {
		final result = new Map<String, String>();
		if (ids.length == 0)
			return result;
		final rootOf = new Map<String, String>();
		var current = new Map<String, String>();
		for (id in ids)
			current.set(id, id);
		var depth = 0;
		while (depth < MAX_PARENT_DEPTH && current.keys().hasNext()) {
			final toCheck = uniqueValues(current);
			final records = switch reads.dependencyRecords(toCheck) {
				case Failure(_): return result;
				case Success(value): value;
			};
			final parentOf = new Map<String, String>();
			for (child => rows in records)
				for (row in rows)
					if (row.type == "parent-child") {
						parentOf.set(child, row.dependsOnId);
						break;
					}
			final next = new Map<String, String>();
			for (start => ancestor in current) {
				final parent = parentOf.get(ancestor);
				if (parent != null)
					next.set(start, parent);
				else
					rootOf.set(start, ancestor);
			}
			current = next;
			depth++;
		}
		for (start => ancestor in current)
			rootOf.set(start, ancestor);
		final roots = switch reads.issuesByIds(uniqueValues(rootOf)) {
			case Failure(_): return result;
			case Success(value): value;
		};
		final molecules = new Map<String, Bool>();
		for (root in roots)
			if (root.issueType == "epic" || root.issueType == "molecule" || root.labels.indexOf("template") >= 0)
				molecules.set(root.id, true);
		for (start => root in rootOf)
			if (molecules.exists(root))
				result.set(start, root);
		return result;
	}

	static function uniqueValues(values:Map<String, String>):Array<String> {
		final seen = new Map<String, Bool>();
		final unique = new Array<String>();
		for (value in values)
			if (!seen.exists(value)) {
				seen.set(value, true);
				unique.push(value);
			}
		return unique;
	}

	static function dependsOn(issue:IssueListItem, targetId:String):Bool {
		for (dependency in issue.dependencies)
			if (dependency.dependsOnId == targetId)
				return true;
		return false;
	}

	static function moleculeRoot(id:String, byId:Map<String, IssueListItem>, parentOf:Map<String, String>):Null<IssueListItem> {
		var current = id;
		final visited = new Map<String, Bool>();
		var depth = 0;
		while (depth < MAX_PARENT_DEPTH && parentOf.exists(current) && !visited.exists(current)) {
			visited.set(current, true);
			current = parentOf.get(current);
			depth++;
		}
		final root = byId.get(current);
		if (root == null)
			return null;
		if (root.issueType == "epic" || root.issueType == "molecule" || root.labels.indexOf("template") >= 0)
			return root;
		return null;
	}

	static function compareStrings(left:String, right:String):Int {
		return left < right ? -1 : left == right ? 0 : 1;
	}
}
