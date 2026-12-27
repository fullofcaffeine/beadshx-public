package beadshx.cli;

import beadshx.cli.CatalogViews.CatalogField;
import beadshx.cli.CatalogViews.CatalogJson;
import beadshx.cli.CatalogViews.field;
import beadshx.cli.CatalogViews.orderFields;
import beadshx.cli.CatalogViews.renderCatalogJson;
import beadshx.cli.RulesAnalyzer.AuditResult;
import beadshx.cli.RulesAnalyzer.ContradictionReport;
import beadshx.cli.RulesAnalyzer.MergeCandidate;
import beadshx.cli.RulesAnalyzer.RuleFile;
import beadshx.cli.RulesAnalyzer.formatFloat2;
import beadshx.cli.RulesAnalyzer.formatJsonFloat;
import beadshx.cli.RulesAnalyzer.quoteGoString;

/** One result item emitted by `bd rules compact --auto --json` (`cmd/bd/rules.go:773-778`). */
typedef CompactAutoItem = {
	final group:String;
	final output:String;
	final rulesMerged:Int;
	final applied:Bool;
}

/**
	Renders `bd rules audit` human-readable output (`runRulesAudit`,
	`cmd/bd/rules.go:690-737`).

	@param rulesPath Display path passed via `--path`.
	@param threshold Similarity threshold passed via `--threshold`.
	@param result Completed audit result.
	@return Human-readable report ending with `\n`.
**/
function renderRulesAuditHuman(rulesPath:String, threshold:Float, result:AuditResult):String {
	final sb = new StringBuf();
	final contradictions = result.contradictions == null ? [] : result.contradictions;
	final mergeCandidates = result.mergeCandidates == null ? [] : result.mergeCandidates;

	sb.add('Rules Audit — ${rulesPath}\n');
	sb.add(repeatString("=", 60) + "\n\n");

	sb.add("Summary:\n");
	sb.add('  Total rules:        ${result.totalRules}\n');
	sb.add('  Token estimate:     ~${result.tokenEstimate}\n');
	sb.add('  Contradictions:     ${contradictions.length}\n');

	var mergeRuleCount = 0;
	for (mc in mergeCandidates)
		mergeRuleCount += mc.rules.length;
	if (mergeCandidates.length > 0)
		sb.add('  Merge candidates:   ${mergeCandidates.length} groups (${mergeRuleCount} rules)\n');
	else
		sb.add("  Merge candidates:   0\n");
	sb.add("\n");

	if (contradictions.length > 0) {
		sb.add("Contradictions:\n");
		final rows = new Array<Array<String>>();
		rows.push(["  Rule A", "Rule B", "Tension"]);
		rows.push(["  ------", "------", "-------"]);
		for (c in contradictions)
			rows.push(['  ${c.ruleA}', c.ruleB, c.tension]);
		sb.add(renderTabwriterTable(rows, 2, 2));
		sb.add("\n");
	}

	if (mergeCandidates.length > 0) {
		sb.add('Merge Candidates (similarity > ${formatFloat2(threshold)}):\n');
		for (i in 0...mergeCandidates.length) {
			final mc = mergeCandidates[i];
			sb.add('  Group ${i + 1} — ${quoteGoString(mc.groupLabel)} (score: ${formatFloat2(mc.score)})\n');
			for (r in mc.rules)
				sb.add('    → ${r}\n');
			final suggested = StringTools.replace(mc.groupLabel, " ", "-") + ".md";
			sb.add('    Suggested: merge into ${suggested}\n\n');
		}
		sb.add("Run `bd rules compact --auto` to apply suggested merges.\n");
	}
	return sb.toString();
}

/**
	Renders `bd rules audit --json` matching upstream `outputJSON(result)`
	(`cmd/bd/rules.go:50-56, 686-688`, `cmd/bd/output.go:27-99`).

	@param result Completed audit result.
	@param structOrder `true` when `BD_JSON_ENVELOPE=1`, `false` otherwise.
	@return Pretty-printed JSON ending with `\n`.
**/
function renderRulesAuditJson(result:AuditResult, structOrder:Bool, ?formatFloat:Float->String):String {
	final fmtFloat = formatFloat != null ? formatFloat : formatJsonFloat;
	final contradictionsJson:CatalogJson = result.contradictions == null ? JsonNumber("null") : JsonList([
		for (c in result.contradictions)
			encodeContradictionJson(c, structOrder, fmtFloat)
	]);
	final mergeJson:CatalogJson = result.mergeCandidates == null ? JsonNumber("null") : JsonList([
		for (mc in result.mergeCandidates)
			encodeMergeCandidateJson(mc, structOrder, fmtFloat)
	]);

	final fields = new Array<CatalogField>();
	fields.push(field("total_rules", JsonNumber(Std.string(result.totalRules))));
	fields.push(field("token_estimate", JsonNumber(Std.string(result.tokenEstimate))));
	fields.push(field("contradictions", contradictionsJson));
	fields.push(field("merge_candidates", mergeJson));
	if (result.rules != null && result.rules.length > 0) {
		fields.push(field("rules", JsonList([for (r in result.rules) encodeRuleFileJson(r, structOrder)])));
	}
	fields.push(field("schema_version", JsonNumber("1")));
	return renderCatalogJson(JsonObject(orderFields(fields, structOrder)));
}

private function encodeRuleFileJson(r:RuleFile, structOrder:Bool):CatalogJson {
	final fields = new Array<CatalogField>();
	fields.push(field("path", JsonText(r.path)));
	fields.push(field("name", JsonText(r.name)));
	fields.push(field("title", JsonText(r.title)));
	fields.push(field("do_lines", r.doLines.length == 0 ? JsonNumber("null") : JsonList([for (l in r.doLines) JsonText(l)])));
	fields.push(field("dont_lines", r.dontLines.length == 0 ? JsonNumber("null") : JsonList([for (l in r.dontLines) JsonText(l)])));
	if (r.body != "")
		fields.push(field("body", JsonText(r.body)));
	fields.push(field("keywords", r.keywords.length == 0 ? JsonNumber("null") : JsonList([for (k in r.keywords) JsonText(k)])));
	fields.push(field("tokens", JsonNumber(Std.string(r.tokens))));
	return JsonObject(orderFields(fields, structOrder));
}

private function encodeContradictionJson(c:ContradictionReport, structOrder:Bool, fmtFloat:Float->String):CatalogJson {
	return JsonObject(orderFields([
		field("rule_a", JsonText(c.ruleA)),
		field("rule_b", JsonText(c.ruleB)),
		field("tension", JsonText(c.tension)),
		field("do_line_a", JsonText(c.doLineA)),
		field("dont_line_b", JsonText(c.dontLineB)),
		field("scope_score", JsonNumber(fmtFloat(c.scopeScore)))
	], structOrder));
}

private function encodeMergeCandidateJson(mc:MergeCandidate, structOrder:Bool, fmtFloat:Float->String):CatalogJson {
	return JsonObject(orderFields([
		field("group_label", JsonText(mc.groupLabel)),
		field("rules", JsonList([for (r in mc.rules) JsonText(r)])),
		field("score", JsonNumber(fmtFloat(mc.score)))
	], structOrder));
}

/**
	Renders one `bd rules compact --auto` human block (`cmd/bd/rules.go:823-833`).

	@param groupLabel Merge group label.
	@param merged Merged markdown body.
	@param dryRun Whether `--dry-run` is active.
	@return Formatted preview or applied block ending with `\n\n`.
**/
function renderRulesCompactAutoBlockHuman(groupLabel:String, merged:String, dryRun:Bool):String {
	final divider = repeatString("─", 40);
	final header = dryRun ? 'Preview merge → ${groupLabel}.md:\n' : 'Merged → ${groupLabel}.md:\n';
	return header + divider + "\n" + merged + divider + "\n\n";
}

/**
	Renders the JSON output for `bd rules compact --auto --json` when no merge
	candidates were found (`cmd/bd/rules.go:766-768`).
**/
function renderRulesCompactNoCandidatesJson():String {
	return renderCatalogJson(JsonObject([
		field("schema_version", JsonNumber("1")),
		field("status", JsonText("no merge candidates found"))
	]));
}

/**
	Renders the JSON output for `bd rules compact --auto --json`
	(`cmd/bd/rules.go:773-779, 836-838`).

	Because Go's `results` is a slice (`[]compactResult`), upstream `outputJSON`
	omits `schema_version` without `BD_JSON_ENVELOPE=1` and preserves struct field
	order (`group`, `output`, `rules_merged`, `applied`). When `items` is empty,
	Go's `var results []compactResult` marshals as `null\n`.

	@param items Compacted group results.
	@return Pretty-printed JSON array (or `null\n`) ending with `\n`.
**/
function renderRulesCompactAutoJson(items:Array<CompactAutoItem>):String {
	if (items.length == 0)
		return "null\n";
	return renderCatalogJson(JsonList([
		for (item in items)
			JsonObject([
				field("group", JsonText(item.group)),
				field("output", JsonText(item.output)),
				field("rules_merged", JsonNumber(Std.string(item.rulesMerged))),
				field("applied", JsonNumber(item.applied ? "true" : "false"))
			])
	]));
}

/**
	Renders `bd rules compact --group ... --json` (`cmd/bd/rules.go:865-872`).

	@param label Derived group label.
	@param merged Merged markdown body.
	@param ruleCount Number of source rules merged.
	@param dryRun Value of `--dry-run`.
	@param envelope Whether `BD_JSON_ENVELOPE=1` is active.
	@return Pretty-printed JSON ending with `\n`.
**/
function renderRulesCompactGroupJson(label:String, merged:String, ruleCount:Int, dryRun:Bool, envelope:Bool):String {
	// Upstream constructs map[string]interface{}{"group", "output", "rules", "dry_run"},
	// so keys are always sorted alphabetically in both legacy and envelope modes.
	final fields = [
		field("dry_run", JsonNumber(dryRun ? "true" : "false")),
		field("group", JsonText(label)),
		field("output", JsonText(merged)),
		field("rules", JsonNumber(Std.string(ruleCount)))
	];
	if (envelope) {
		fields.push(field("schema_version", JsonNumber("1")));
		return renderCatalogJson(JsonObject(fields));
	}
	fields.push(field("schema_version", JsonNumber("1")));
	return renderCatalogJson(JsonObject(orderFields(fields, false)));
}

/**
	Renders `bd rules compact --group ...` human output (`cmd/bd/rules.go:874-893`).

	@param outName Target merged filename (e.g. `"agent.md"`).
	@param merged Merged markdown body.
	@param ruleCount Number of source rules merged.
	@param dryRun Value of `--dry-run`.
	@return Human output ending with `\n`.
**/
function renderRulesCompactGroupHuman(outName:String, merged:String, ruleCount:Int, dryRun:Bool, includeFooter:Bool = true):String {
	final divider = repeatString("─", 40);
	final sb = new StringBuf();
	if (dryRun)
		sb.add('Preview merge → ${outName}:\n');
	else
		sb.add('Merged → ${outName}:\n');
	sb.add(divider + "\n");
	sb.add(merged);
	sb.add(divider + "\n");
	if (!dryRun && includeFooter)
		sb.add('\nCreated ${outName}, deleted ${ruleCount} source files.\n');
	return sb.toString();
}

/**
	Formats tab-separated rows matching Go's `text/tabwriter.NewWriter(w, minwidth, 4, padding, ' ', 0)`
	(`cmd/bd/rules.go:714-720`).

	@param rows Matrix of cells per line (last column has no trailing pad).
	@param minWidth Minimum column width before padding.
	@param padding Minimum spaces between columns.
	@return Aligned lines ending with `\n`.
**/
function renderTabwriterTable(rows:Array<Array<String>>, minWidth:Int, padding:Int):String {
	if (rows.length == 0)
		return "";
	var cols = 0;
	for (row in rows)
		if (row.length > cols)
			cols = row.length;
	final widths = [for (_ in 0...cols) 0];
	for (row in rows) {
		for (c in 0...row.length - 1) {
			final cellLen = row[c].length;
			if (cellLen > widths[c])
				widths[c] = cellLen;
		}
	}
	final sb = new StringBuf();
	for (row in rows) {
		for (c in 0...row.length) {
			final cell = row[c];
			sb.add(cell);
			if (c < row.length - 1) {
				var targetWidth = widths[c] + padding;
				if (targetWidth < minWidth)
					targetWidth = minWidth;
				final padCount = targetWidth - cell.length;
				for (_ in 0...padCount)
					sb.add(" ");
			}
		}
		sb.add("\n");
	}
	return sb.toString();
}

/**
	Renders the `bd rules` group help page (`cmd/bd/rules.go:631-635`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function rulesGroupHelp(globalFlags:String):String {
	return [
		"Audit and compact Claude rules",
		"",
		"Usage:",
		"  bd rules [command]",
		"",
		"Available Commands:",
		"  audit       Scan rules for contradictions and merge opportunities",
		"  compact     Merge related rules into composites",
		"",
		"Flags:",
		"  -h, --help   help for rules",
		""
	].join("\n") + "\n" + globalFlags + "\nUse \"bd rules [command] --help\" for more information about a command.\n";
}

/**
	Renders the `bd rules audit --help` page (`cmd/bd/rules.go:637-643, 655-656`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function rulesAuditHelp(globalFlags:String):String {
	return [
		"Scan rules for contradictions and merge opportunities",
		"",
		"Usage:",
		"  bd rules audit [flags]",
		"",
		"Flags:",
		"  -h, --help              help for audit",
		"      --path string       Path to rules directory (default \".claude/rules/\")",
		"      --threshold float   Jaccard similarity threshold (default 0.6)",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the `bd rules compact --help` page (`cmd/bd/rules.go:645-651, 659-662`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function rulesCompactHelp(globalFlags:String):String {
	return [
		"Merge related rules into composites",
		"",
		"Usage:",
		"  bd rules compact [flags]",
		"",
		"Flags:",
		"      --auto            Apply audit suggestions",
		"      --dry-run         Preview without applying",
		"      --group strings   Rule names to merge",
		"  -h, --help            help for compact",
		"      --path string     Path to rules directory (default \".claude/rules/\")",
		""
	].join("\n") + "\n" + globalFlags;
}

private function repeatString(s:String, count:Int):String {
	final sb = new StringBuf();
	for (_ in 0...count)
		sb.add(s);
	return sb.toString();
}
