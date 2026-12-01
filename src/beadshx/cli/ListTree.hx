package beadshx.cli;

import beadshx.store.IssueListItem;

/** The tree of a list view: its roots, and the children of each issue by the issue's ID (listTree). */
typedef ListTree = {
	final roots:Array<IssueListItem>;
	final children:Map<String, Array<IssueListItem>>;
}

/**
	Prints one issue of the tree walk (walkListTree): `line` comes before the
	issue's line, and `below` before each line under it, such as a --deps row.
**/
typedef ListTreeVisit = (item:IssueListItem, line:String, below:String) -> Void;

/** The state of one walkListTree. */
private typedef ListTreeWalk = {
	final tree:ListTree;
	final order:(items:Array<IssueListItem>) -> Array<IssueListItem>;
	final visit:ListTreeVisit;

	/** The issues on the path from the current root, by ID. */
	final path:Map<String, Bool>;

	/** The issues at which a path repeated, in the order of their first repeat. */
	final repeated:Array<String>;

	/** The same issues, by ID, so that each is reported once. */
	final reported:Map<String, Bool>;
}

/**
	Upstream buildIssueTreeWithDeps (cmd/bd/list_tree.go:26-103): the
	children of each issue that the list shows, and the roots, in list order.

	Each `parent-child` row of an issue nests the issue under its parent when
	the list shows that parent, so an issue nests under each of its parents
	in the list. An issue that no row nests nests under the issue whose ID is
	its own without the last dotted part, when the list shows that issue.
	The other issues are the roots. Upstream reads the rows with
	GetAllDependencyRecords; each list read brings an issue's own rows with
	the issue (IssueListItem.dependencies).
**/
function listTree(items:Array<IssueListItem>, byId:Map<String, IssueListItem>):ListTree {
	final children = new Map<String, Array<IssueListItem>>();
	final nested = new Map<String, Bool>();
	final nest = (parent:String, child:IssueListItem) -> {
		final group = children.get(parent);
		if (group == null)
			children.set(parent, [child]);
		else
			group.push(child);
		nested.set(child.id, true);
	};
	final edges = new Map<String, Bool>();
	for (item in items)
		for (dependency in item.dependencies) {
			final edge = dependency.dependsOnId + "\x00" + item.id;
			if (dependency.dependencyType != "parent-child" || !byId.exists(dependency.dependsOnId) || edges.exists(edge))
				continue;
			edges.set(edge, true);
			nest(dependency.dependsOnId, item);
		}
	for (item in items) {
		final separator = item.id.lastIndexOf(".");
		if (!nested.exists(item.id) && separator > 0 && byId.exists(item.id.substr(0, separator)))
			nest(item.id.substr(0, separator), item);
	}
	return {roots: [for (item in items) if (!nested.exists(item.id)) item], children: children};
}

/**
	Upstream displayPrettyListWithDepsMode's walk (cmd/bd/list_tree.go:187-192)
	and printPrettyTree (cmd/bd/list_tree.go:114-143): each root, then the
	issues below it, depth first. It stops at a parent-child cycle.

	Why: `bd dep add` and `bd import` refuse a parent-child cycle, but a direct
	SQL write can make one, and so can a Dolt merge of two clones. When a root
	reaches it, upstream recurses without end. bdhx stops instead, as
	limits.md records.
	What: `visit` prints each issue; `order` orders the roots, and the children
	of each issue each time they print. An issue that is already on the path
	from its root prints once more, and the walk does not go below it. So the
	walk is upstream's, cut at the first repeat on each path. Returns the IDs
	of the repeated issues, each once, in the order of their first repeat.
	How: the IDs on the current path, as a set.
**/
function walkListTree(tree:ListTree, order:(items:Array<IssueListItem>) -> Array<IssueListItem>, visit:ListTreeVisit):Array<String> {
	final walk:ListTreeWalk = {
		tree: tree,
		order: order,
		visit: visit,
		path: new Map<String, Bool>(),
		repeated: [],
		reported: new Map<String, Bool>()
	};
	for (root in order(tree.roots)) {
		visit(root, "", "");
		walk.path.set(root.id, true);
		walkListChildren(walk, root.id, "");
		walk.path.remove(root.id);
	}
	return walk.repeated;
}

/** The text of the warning about a cycle at `id` (walkListTree). */
function listTreeCycleWarning(id:String):String {
	return 'Warning: parent-child cycle at ${id}; the tree stops there\n';
}

private function walkListChildren(walk:ListTreeWalk, parent:String, prefix:String):Void {
	final group = walk.tree.children.get(parent);
	if (group == null)
		return;
	final ordered = walk.order(group);
	for (index in 0...ordered.length) {
		final child = ordered[index];
		final last = index == ordered.length - 1;
		final extension = prefix + (last ? "    " : "│   ");
		walk.visit(child, prefix + (last ? "└── " : "├── "), extension);
		if (walk.path.exists(child.id)) {
			if (!walk.reported.exists(child.id)) {
				walk.reported.set(child.id, true);
				walk.repeated.push(child.id);
			}
			continue;
		}
		walk.path.set(child.id, true);
		walkListChildren(walk, child.id, extension);
		walk.path.remove(child.id);
	}
}
