package beadshx.cli;

import haxe.Json;
import haxe.io.Bytes;
import beadshx.store.IssueListItem;

/**
	Upstream `bd label list-all` on a proxied server counts the labels of a bead that
	sits in the wisps table without being ephemeral (`--no-history`) from the durable
	`labels` table. The shared search read reports that bead's `wisp_labels` rows, so
	this route waits for its own reader.
**/
final LABEL_LIST_ALL_ROUTE_UNAVAILABLE = "label list-all is not available yet for proxied workspaces in this build";

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final LABEL_ADD_ROUTE_UNAVAILABLE = "label add is not available yet for server-mode or proxied workspaces in this build";

final LABEL_REMOVE_ROUTE_UNAVAILABLE = "label remove is not available yet for server-mode or proxied workspaces in this build";

/** Parsed positional arguments for `bd label add [issue-id...] [label[,label...]]`. */
typedef LabelAddArgs = {
	final issueIds:Array<String>;
	final labels:Array<String>;
}

/** One label and the number of issues that carry it. */
typedef LabelCount = {
	final label:String;
	final count:Int;
}

/** Upstream countLabelsAcrossIssues, then `sort.Strings`: every label once, in byte order, with its issue count. */
function countLabels(issues:Array<IssueListItem>):Array<LabelCount> {
	final counts = new Map<String, Int>();
	final labels = new Array<String>();
	for (issue in issues)
		for (label in issue.labels) {
			final seen = counts.get(label);
			if (seen == null)
				labels.push(label);
			counts.set(label, seen == null ? 1 : seen + 1);
		}
	// haxe.go compares strings as Go does, byte by byte.
	labels.sort((left, right) -> left < right ? -1 : left == right ? 0 : 1);
	final result = new Array<LabelCount>();
	for (label in labels) {
		final count = counts.get(label);
		result.push({label: label, count: count == null ? 0 : count});
	}
	return result;
}

/** Upstream `bd label list`: the issue's labels, in the detail read's order. */
function renderIssueLabelsHuman(issueId:String, labels:Array<String>, styles:TerminalStyles):String {
	if (labels.length == 0)
		return '\n${issueId} has no labels\n';
	final rendered = new StringBuf();
	// Upstream label list (cmd/bd/label.go:550) accents its mark.
	rendered.add('\n${styles.renderAccent("🏷")} Labels for ${issueId}:\n');
	for (label in labels)
		rendered.add('  - ${label}\n');
	rendered.add("\n");
	return rendered.toString();
}

/** Upstream `outputJSON(labels)`: a string array, or `[]` for none. */
function renderIssueLabelsJson(labels:Array<String>):String {
	if (labels.length == 0)
		return "[]\n";
	final lines = new Array<String>();
	for (label in labels)
		lines.push('  ${Json.stringify(label)}');
	return "[\n" + lines.join(",\n") + "\n]\n";
}

/** Upstream `bd label list-all`: each name padded to the longest name, measured in bytes like Go's `len`. */
function renderLabelCountsHuman(counts:Array<LabelCount>, styles:TerminalStyles):String {
	if (counts.length == 0)
		return "\nNo labels found in database\n";
	var width = 0;
	for (entry in counts) {
		final length = Bytes.ofString(entry.label).length;
		if (length > width)
			width = length;
	}
	final rendered = new StringBuf();
	// Upstream label list-all (cmd/bd/label.go:369) accents its mark.
	rendered.add('\n${styles.renderAccent("🏷")} All labels (${counts.length} unique):\n');
	for (entry in counts) {
		rendered.add('  ${entry.label}');
		for (_ in Bytes.ofString(entry.label).length...width)
			rendered.add(" ");
		rendered.add('  (${entry.count} issues)\n');
	}
	rendered.add("\n");
	return rendered.toString();
}

/** Upstream `outputJSON([]labelInfo)`: `{"label", "count"}` objects, or `[]` for none. */
function renderLabelCountsJson(counts:Array<LabelCount>):String {
	if (counts.length == 0)
		return "[]\n";
	final lines = ["["];
	for (index in 0...counts.length) {
		final entry = counts[index];
		lines.push("  {");
		lines.push('    "label": ${Json.stringify(entry.label)},');
		lines.push('    "count": ${entry.count}');
		lines.push(index == counts.length - 1 ? "  }" : "  },");
	}
	lines.push("]");
	return lines.join("\n") + "\n";
}

/**
	Upstream `parseLabelArgs` + `splitLabelArg` (`cmd/bd/label.go:189-207`):
	all arguments before the last are issue IDs; the last argument is split on
	commas, trimmed, with empty entries dropped.
**/
function parseLabelAddArgs(args:Array<String>):LabelAddArgs {
	if (args.length < 2)
		return {issueIds: [], labels: []};
	final issueIds = args.slice(0, args.length - 1);
	final rawLabels = args[args.length - 1].split(",");
	final labels = new Array<String>();
	for (part in rawLabels) {
		final trimmed = StringTools.trim(part);
		if (trimmed != "")
			labels.push(trimmed);
	}
	return {issueIds: issueIds, labels: labels};
}

/** Upstream `reportLabelEdit` human output (`cmd/bd/label.go:172-184`). */
function renderLabelAddHuman(issueIds:Array<String>, labels:Array<String>, styles:TerminalStyles):String {
	return renderLabelEditHuman(issueIds, labels, false, styles);
}

/** Upstream `reportLabelEdit` human output for `label remove` (`cmd/bd/label.go:172-184`). */
function renderLabelRemoveHuman(issueIds:Array<String>, labels:Array<String>, styles:TerminalStyles):String {
	return renderLabelEditHuman(issueIds, labels, true, styles);
}

function renderLabelEditHuman(issueIds:Array<String>, labels:Array<String>, removed:Bool, styles:TerminalStyles):String {
	final noun = labels.length > 1 ? "labels" : "label";
	final labelDesc = labels.join("', '");
	final check = styles.renderPass("✓");
	final verb = removed ? "Removed" : "Added";
	final prep = removed ? "from" : "to";
	final rendered = new StringBuf();
	for (issueId in issueIds)
		rendered.add('${check} ${verb} ${noun} \'${labelDesc}\' ${prep} ${issueId}\n');
	return rendered.toString();
}

/** Upstream `reportLabelEdit` JSON output (`cmd/bd/label.go:159-170`, keys in alphabetical order). */
function renderLabelAddJson(issueIds:Array<String>, labels:Array<String>):String {
	return renderLabelEditJson(issueIds, labels, "added");
}

/** Upstream `reportLabelEdit` JSON output for `label remove` (`cmd/bd/label.go:159-170`). */
function renderLabelRemoveJson(issueIds:Array<String>, labels:Array<String>):String {
	return renderLabelEditJson(issueIds, labels, "removed");
}

function renderLabelEditJson(issueIds:Array<String>, labels:Array<String>, status:String):String {
	final total = issueIds.length * labels.length;
	if (total == 0)
		return "[]\n";
	final lines = ["["];
	var written = 0;
	for (issueId in issueIds)
		for (label in labels) {
			written++;
			lines.push("  {");
			lines.push('    "issue_id": ${Json.stringify(issueId)},');
			lines.push('    "label": ${Json.stringify(label)},');
			lines.push('    "status": ${Json.stringify(status)}');
			lines.push(written == total ? "  }" : "  },");
		}
	lines.push("]");
	return lines.join("\n") + "\n";
}
