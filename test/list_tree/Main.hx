import beadshx.cli.ListTree.listTree;
import beadshx.cli.ListTree.listTreeCycleWarning;
import beadshx.cli.ListTree.walkListTree;
import beadshx.store.IssueListDependency;
import beadshx.store.IssueListItem;
import beadshx.store.JsonInteger;
import beadshx.store.StoredMetadata;

/**
	Pins the walk of the `list` tree (ListTree): which issues it prints, with which
	connectors, and where it stops at a parent-child cycle.

	Upstream printPrettyTree (cmd/bd/list_tree.go:114-143) recurses without end when a
	root reaches such a cycle, which a direct SQL write or a Dolt merge of two clones can
	make. bdhx prints the issue that repeats on the path once more, does not go below it,
	and reports it once (limits.md, Commands and output). The parity suite runs the real
	views.
**/
final class Main {
	static var failures = 0;

	static function main():Void {
		treeContracts();
		cycleContracts();
		equal(listTreeCycleWarning("bd-a1"), "Warning: parent-child cycle at bd-a1; the tree stops there\n");
		if (failures > 0) {
			Sys.println('list tree Haxe contracts: ${failures} failure(s)');
			Sys.exit(1);
		}
		Sys.println("list tree Haxe contracts: PASS");
	}

	/** Trees without a cycle print as upstream's do: an issue under each parent in view. */
	static function treeContracts():Void {
		// A diamond prints its bottom under each parent; that is no repeat on one path.
		final diamond = walk([
			issue("t-r", []),
			issue("t-s", [parent("t-s", "t-r")]),
			issue("t-t", [parent("t-t", "t-s"), parent("t-t", "t-r")])
		]);
		equal(diamond.lines, ["t-r []", "├── t-s [│   ]", "│   └── t-t [│       ]", "└── t-t [    ]"].join("\n"));
		equal(diamond.repeated, "");
		// Without a parent-child row, an issue nests under its dotted parent in view.
		final dotted = walk([issue("t-a", []), issue("t-a.1", []), issue("t-b", [])]);
		equal(dotted.lines, ["t-a []", "└── t-a.1 [    ]", "t-b []"].join("\n"));
		equal(dotted.repeated, "");
	}

	static function cycleContracts():Void {
		// A root reaches the cycle t-c -> t-g -> t-c: t-c prints once more, then its sibling follows.
		final reached = walk([
			issue("t-e", []),
			issue("t-c", [parent("t-c", "t-e"), parent("t-c", "t-g")]),
			issue("t-g", [parent("t-g", "t-c")]),
			issue("t-h", [parent("t-h", "t-e")])
		]);
		equal(reached.lines, [
			"t-e []",
			"├── t-c [│   ]",
			"│   └── t-g [│       ]",
			"│       └── t-c [│           ]",
			"└── t-h [    ]"
		].join("\n"));
		equal(reached.repeated, "t-c");
		// Two roots reach the same cycle: each path stops at its repeat, and t-c is reported once.
		final twice = walk([
			issue("t-r1", []),
			issue("t-r2", []),
			issue("t-c", [parent("t-c", "t-r1"), parent("t-c", "t-r2"), parent("t-c", "t-g")]),
			issue("t-g", [parent("t-g", "t-c")])
		]);
		equal(twice.lines, [
			"t-r1 []",
			"└── t-c [    ]",
			"    └── t-g [        ]",
			"        └── t-c [            ]",
			"t-r2 []",
			"└── t-c [    ]",
			"    └── t-g [        ]",
			"        └── t-c [            ]"
		].join("\n"));
		equal(twice.repeated, "t-c");
		// An issue that is its own parent repeats right below itself.
		final self = walk([issue("t-r", []), issue("t-s", [parent("t-s", "t-r"), parent("t-s", "t-s")])]);
		equal(self.lines, ["t-r []", "└── t-s [    ]", "    └── t-s [        ]"].join("\n"));
		equal(self.repeated, "t-s");
		// Two cycles below one root are reported in the order that the walk reaches them.
		final two = walk([
			issue("t-r", []),
			issue("t-x", [parent("t-x", "t-r"), parent("t-x", "t-y")]),
			issue("t-y", [parent("t-y", "t-x")]),
			issue("t-a", [parent("t-a", "t-r"), parent("t-a", "t-b")]),
			issue("t-b", [parent("t-b", "t-a")])
		]);
		equal(two.lines, [
			"t-r []",
			"├── t-a [│   ]",
			"│   └── t-b [│       ]",
			"│       └── t-a [│           ]",
			"└── t-x [    ]",
			"    └── t-y [        ]",
			"        └── t-x [            ]"
		].join("\n"));
		equal(two.repeated, "t-a,t-x");
		// A cycle that no root reaches prints nothing, as upstream: its issues are children.
		final closed = walk([
			issue("t-u", []),
			issue("t-v", [parent("t-v", "t-w")]),
			issue("t-w", [parent("t-w", "t-v")])
		]);
		equal(closed.lines, "t-u []");
		equal(closed.repeated, "");
	}

	/**
		The walk of `items` in ID order: each visit as its line prefix, the ID and, in
		brackets, the prefix of the lines below it, and the repeated IDs.
	**/
	static function walk(items:Array<IssueListItem>):{lines:String, repeated:String} {
		final byId = new Map<String, IssueListItem>();
		for (item in items)
			byId.set(item.id, item);
		final lines = new Array<String>();
		final repeated = walkListTree(listTree(items, byId), byIdOrder, (item, line, below) -> lines.push('${line}${item.id} [${below}]'));
		return {lines: lines.join("\n"), repeated: repeated.join(",")};
	}

	static function byIdOrder(items:Array<IssueListItem>):Array<IssueListItem> {
		final ordered = items.copy();
		ordered.sort((left, right) -> left.id < right.id ? -1 : (left.id > right.id ? 1 : 0));
		return ordered;
	}

	static function parent(issueId:String, parentId:String):IssueListDependency {
		return {
			id: "",
			issueId: issueId,
			dependsOnId: parentId,
			dependencyType: "parent-child",
			createdAt: "2026-08-25T00:00:00Z",
			createdBy: "tester",
			metadata: "",
			threadId: ""
		};
	}

	static function issue(id:String, dependencies:Array<IssueListDependency>):IssueListItem {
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
			status: "open",
			priority: 2,
			issueType: "task",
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
				isBlocked: false,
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
				awaitType: "",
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
			labels: [],
			dependencies: dependencies,
			dependencyCount: dependencies.length,
			dependentCount: 0,
			commentCount: 0,
			parent: "",
			blockedBy: [],
			blocks: [],
			blockingParent: ""
		};
	}

	static function equal<T>(actual:T, expected:T):Void {
		if (actual != expected) {
			failures++;
			Sys.println('expected ${expected}, got ${actual}');
		}
	}
}
