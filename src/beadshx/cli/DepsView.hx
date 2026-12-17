package beadshx.cli;

import beadshx.config.LayeredConfig.goQuote;
import beadshx.store.SqlDependencyWriter.DependencyEdgeInput;
import haxe.Json;

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final DEP_ADD_ROUTE_UNAVAILABLE = "dep add is not available yet for server-mode or proxied workspaces in this build";

final DEP_REMOVE_ROUTE_UNAVAILABLE = "dep remove is not available yet for server-mode or proxied workspaces in this build";
final DEP_RELATE_ROUTE_UNAVAILABLE = "dep relate is not available yet for server-mode or proxied workspaces in this build";
final DEP_UNRELATE_ROUTE_UNAVAILABLE = "dep unrelate is not available yet for server-mode or proxied workspaces in this build";
final DEP_BLOCKS_ROUTE_UNAVAILABLE = "dep --blocks is not available yet for server-mode or proxied workspaces in this build";

/** Well-known built-in dependency types (`internal/types/types.go:WellKnownDependencyTypes`). */
final WELL_KNOWN_DEP_TYPES:Array<String> = [
	"blocks",
	"parent-child",
	"conditional-blocks",
	"waits-for",
	"related",
	"discovered-from",
	"replies-to",
	"relates-to",
	"duplicates",
	"supersedes",
	"authored-by",
	"assigned-to",
	"approved-by",
	"attests",
	"tracks",
	"until",
	"caused-by",
	"validates",
	"delegated-from"
];

/** Canonicalizes CLI dependency type aliases (`cmd/bd/create_deps.go:canonicalDependencyType`). */
function canonicalDependencyType(raw:String):String {
	return switch raw {
		case "" | "depends-on" | "blocked-by": "blocks";
		case _: raw;
	};
}

/** Validates a canonical dependency type against the well-known built-in vocabulary (`cmd/bd/create_deps.go:validateDependencyType`). */
function validateDependencyType(depType:String):Null<String> {
	final validList = WELL_KNOWN_DEP_TYPES.concat(["depends-on", "blocked-by"]).join(", ");
	if (depType == "" || depType.length > 32)
		return 'invalid dependency type ${goQuote(depType)} (must be non-empty, max 32 chars); valid types: $validList';
	for (known in WELL_KNOWN_DEP_TYPES)
		if (depType == known)
			return null;
	return 'unknown dependency type ${goQuote(depType)}; valid types: $validList';
}

/** Validates an `external:<project>:<capability>` dependency target (`cmd/bd/dep.go:validateExternalRef`). */
function validateExternalRef(ref:String):Null<String> {
	if (!StringTools.startsWith(ref, "external:"))
		return "external reference must start with 'external:'";
	final rest = ref.substr("external:".length);
	final sep = rest.indexOf(":");
	if (sep < 0)
		return 'invalid external reference format: expected \'external:<project>:<capability>\', got \'$ref\'';
	final project = rest.substr(0, sep);
	final capability = rest.substr(sep + 1);
	if (project == "")
		return "external reference missing project name";
	if (capability == "")
		return "external reference missing capability name";
	return null;
}

/**
	Reports whether an explicit dependency conflicts with hierarchy encoded in a
	dotted issue ID (`cmd/bd/dep.go:isDisallowedHierarchicalDependency`).
**/
function isDisallowedHierarchicalDependency(fromId:String, toId:String, depType:String):Bool {
	final lastDot = fromId.lastIndexOf(".");
	if (lastDot < 0)
		return false;
	final immediateParent = fromId.substr(0, lastDot);
	final isAncestor = immediateParent == toId || StringTools.startsWith(fromId, toId + ".");
	if (!isAncestor)
		return false;
	return depType != "parent-child" || toId != immediateParent;
}

/** Human-readable edge phrase (`cmd/bd/dep_relation.go:depRelationFor`). */
function depRelationPhrase(depType:String):String {
	return switch depType {
		case "blocks": "depends on";
		case "parent-child": "is a child of";
		case "conditional-blocks": "conditionally depends on";
		case "waits-for": "waits for";
		case "related": "is related to";
		case "relates-to": "relates to";
		case "discovered-from": "was discovered from";
		case "replies-to": "replies to";
		case "duplicates": "duplicates";
		case "supersedes": "is superseded by";
		case "authored-by": "was authored by";
		case "assigned-to": "is assigned to";
		case "approved-by": "was approved by";
		case "attests": "attests";
		case "tracks": "tracks";
		case "until": "is active until";
		case "caused-by": "was caused by";
		case "validates": "validates";
		case "delegated-from": "was delegated from";
		case _: depType;
	};
}

/** Upstream `formatFeedbackIDParen(id, title)`. */
function formatFeedbackIdParen(id:String, title:String):String {
	if (title == "")
		return id;
	return '$id ($title)';
}

/** Upstream `dep add --json` output (alphabetical keys). */
function renderDepAddJson(issueId:String, dependsOnId:String, depType:String):String {
	return "{\n" + '  "depends_on_id": ${Json.stringify(dependsOnId)},\n' + '  "issue_id": ${Json.stringify(issueId)},\n' + '  "status": "added",\n'
		+ '  "type": ${Json.stringify(depType)}\n' + "}\n";
}

/** Upstream `dep add` human output. */
function renderDepAddHuman(issueId:String, issueTitle:String, dependsOnId:String, targetTitle:String, depType:String, styles:TerminalStyles):String {
	return
		'${styles.renderPass("✓")} Added dependency: ${formatFeedbackIdParen(issueId, issueTitle)} ${depRelationPhrase(depType)} ${formatFeedbackIdParen(dependsOnId, targetTitle)} ($depType)\n';
}

/** Upstream `dep <blocker> --blocks <blocked> --json` output (alphabetical keys). */
function renderDepBlocksJson(blockerId:String, blockedId:String, depType:String):String {
	return "{\n" + '  "blocked_id": ${Json.stringify(blockedId)},\n' + '  "blocker_id": ${Json.stringify(blockerId)},\n' + '  "status": "added",\n'
		+ '  "type": ${Json.stringify(depType)}\n' + "}\n";
}

/** Upstream `dep <blocker> --blocks <blocked>` human output. */
function renderDepBlocksHuman(blockerId:String, blockerTitle:String, blockedId:String, blockedTitle:String, styles:TerminalStyles):String {
	return
		'${styles.renderPass("✓")} Added dependency: ${formatFeedbackIdParen(blockerId, blockerTitle)} blocks ${formatFeedbackIdParen(blockedId, blockedTitle)}\n';
}

/** Upstream `dep remove --json` output (alphabetical keys). */
function renderDepRemoveJson(issueId:String, dependsOnId:String):String {
	return "{\n"
		+ '  "depends_on_id": ${Json.stringify(dependsOnId)},\n'
		+ '  "issue_id": ${Json.stringify(issueId)},\n'
		+ '  "status": "removed"\n'
		+ "}\n";
}

/** Upstream `dep remove` human output. */
function renderDepRemoveHuman(issueId:String, issueTitle:String, dependsOnId:String, targetTitle:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Removed dependency: ${formatFeedbackIdParen(issueId, issueTitle)} → ${formatFeedbackIdParen(dependsOnId, targetTitle)}\n';
}

/** Upstream `dep add --file ... --json` output (alphabetical keys). */
function renderBulkDepAddJson(edges:Array<DependencyEdgeInput>):String {
	final items = new Array<String>();
	for (edge in edges) {
		items.push("    {\n"
			+ '      "depends_on_id": ${Json.stringify(edge.dependsOnId)},\n'
			+ '      "issue_id": ${Json.stringify(edge.issueId)},\n'
			+ '      "type": ${Json.stringify(edge.depType)}\n'
			+ "    }");
	}
	return "{\n"
		+ '  "count": ${edges.length},\n'
		+ '  "dependencies": [\n'
		+ items.join(",\n")
		+ "\n  ],\n"
		+ '  "status": "added"\n'
		+ "}\n";
}

/** Upstream `dep add --file` human output. */
function renderBulkDepAddHuman(count:Int, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Added $count dependencies\n';
}

/** Upstream `dep relate --json` output (alphabetical keys). */
function renderDepRelateJson(id1:String, id2:String):String {
	return "{\n" + '  "id1": ${Json.stringify(id1)},\n' + '  "id2": ${Json.stringify(id2)},\n' + '  "related": true\n' + "}\n";
}

/** Upstream `dep relate` human output (`cmd/bd/relate.go:138`). */
function renderDepRelateHuman(id1:String, id2:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Linked $id1 ↔ $id2\n';
}

/** Upstream `dep unrelate --json` output (alphabetical keys). */
function renderDepUnrelateJson(id1:String, id2:String):String {
	return "{\n" + '  "id1": ${Json.stringify(id1)},\n' + '  "id2": ${Json.stringify(id2)},\n' + '  "unrelated": true\n' + "}\n";
}

/** Upstream `dep unrelate` human output (`cmd/bd/relate.go:212`). */
function renderDepUnrelateHuman(id1:String, id2:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Unlinked $id1 ↔ $id2\n';
}
