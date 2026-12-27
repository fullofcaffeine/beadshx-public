package beadshx.cli;

import beadshx.store.DuplicatesRules;
import beadshx.store.DuplicatesRules.DuplicateCandidate;
import beadshx.store.DuplicatesRules.SimilarPair;
import haxe.Json;

/** Server-mode `duplicates --auto-merge` writes stay refused in this build. */
final DUPLICATES_AUTO_MERGE_ROUTE_UNAVAILABLE = "duplicates --auto-merge is not available yet for server-mode workspaces in this build";

/** Missing AI API key refusal matching `cmd/bd/find_duplicates.go:106`. */
final FIND_DUPLICATES_AI_KEY_REQUIRED = "--method ai requires ANTHROPIC_API_KEY, MINIMAX_API_KEY, or ai.api_key in config";

/** Honest refusal when an AI API key is configured in a build without an external LLM SDK. */
final FIND_DUPLICATES_AI_UNAVAILABLE = "find-duplicates --method ai is not available yet in this build";

/** Per-group auto-merge outcome matching `performMerge` (`cmd/bd/duplicates.go:380-452`). */
typedef MergeResultView = {
	final target:String;
	final sources:Array<String>;
	final closed:Array<String>;
	final linked:Array<String>;
	final reparented:Array<String>;
	final errors:Array<String>;
}

/**
	Renders the `bd duplicates --help` page, matching `bd-upstream duplicates --help`
	byte-for-byte (`cmd/bd/duplicates.go:14-29,188-192`).
**/
function duplicatesHelp(globalFlags:String):String {
	return [
		"Find issues with identical content (title, description, design, acceptance criteria).",
		"Groups issues by content hash and reports duplicates with suggested merge targets.",
		"The merge target is chosen by:",
		"1. Reference count (most referenced issue wins)",
		"2. Lexicographically smallest ID if reference counts are equal",
		"Only groups issues with matching status (open with open, closed with closed).",
		"Example:",
		"  bd duplicates                    # Show all duplicate groups",
		"  bd duplicates --auto-merge       # Automatically merge all duplicates",
		"  bd duplicates --dry-run          # Show what would be merged",
		"",
		"Usage:",
		"  bd duplicates [flags]",
		"",
		"Flags:",
		"      --auto-merge   Automatically merge all duplicates",
		"      --dry-run      Show what would be merged without making changes",
		"  -h, --help         help for duplicates",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd find-duplicates --help` page, matching
	`bd-upstream find-duplicates --help` byte-for-byte
	(`cmd/bd/find_duplicates.go:27-71`, `cmd/bd/max_rows.go:25-33`).
**/
function findDuplicatesHelp(globalFlags:String):String {
	return [
		"Find issues that are semantically similar but not exact duplicates.",
		"",
		"Unlike 'bd duplicates' which finds exact content matches, find-duplicates",
		"uses text similarity or AI to find issues that discuss the same topic",
		"with different wording.",
		"",
		"Approaches:",
		"  mechanical  Token-based text similarity (default, no API key needed)",
		"  ai          LLM-based semantic comparison (requires ANTHROPIC_API_KEY, MINIMAX_API_KEY, or ai.api_key)",
		"",
		"The mechanical approach tokenizes titles and descriptions, then computes",
		"Jaccard similarity between all issue pairs. It's fast and free but may",
		"miss semantically similar issues with very different wording.",
		"",
		"The AI approach sends candidate pairs to an Anthropic-compatible model for semantic comparison.",
		"It first uses mechanical pre-filtering to reduce the number of API calls,",
		"then asks the LLM to judge whether the remaining pairs are true duplicates.",
		"",
		"Examples:",
		"  bd find-duplicates                       # Mechanical similarity (default)",
		"  bd find-duplicates --threshold 0.4       # Lower threshold = more results",
		"  bd find-duplicates --method ai           # Use AI for semantic comparison",
		"  bd find-duplicates --status open         # Only check open issues",
		"  bd find-duplicates --limit 20            # Show top 20 pairs",
		"  bd find-duplicates --json                # JSON output",
		"",
		"Usage:",
		"  bd find-duplicates [flags]",
		"",
		"Aliases:",
		"  find-duplicates, find-dups",
		"",
		"Flags:",
		"  -h, --help              help for find-duplicates",
		"  -n, --limit int         Maximum number of pairs to show (default 50)",
		"      --max-rows int      Hard upper bound on rows fetched from storage. Returns a non-zero exit (code 2) and an error to stderr if exceeded. 0 disables (the default). Overrides BEADS_MAX_ROWS for this invocation. Useful in CI/agent rigs that want a circuit breaker against pathological queries. Not supported under --proxied-server: an explicit --max-rows or BEADS_MAX_ROWS cap errors out rather than silently going unenforced.",
		"      --method string     Detection method: mechanical, ai (default \"mechanical\")",
		"      --model string      AI model to use (only with --method ai; default from config ai.model)",
		"  -s, --status string     Filter by status (default: non-closed)",
		"      --threshold float   Similarity threshold (0.0-1.0, lower = more results) (default 0.5)",
		"",
		globalFlags
	].join("\n");
}

/** Renders `bd duplicates` human message when no duplicate groups exist (`cmd/bd/duplicates.go:93`). */
function renderNoDuplicatesHuman():String {
	return "No duplicates found!\n";
}

/** Renders `bd duplicates --json` payload when no duplicate groups exist (`cmd/bd/duplicates.go:96-99`). */
function renderNoDuplicatesJson():String {
	return '{\n' + '  "duplicate_groups": 0,\n' + '  "groups": [],\n' + '  "schema_version": 1\n' + '}\n';
}

/** Renders `bd duplicates` human report (`cmd/bd/duplicates.go:149-185`). */
function renderDuplicatesHuman(groups:Array<Array<DuplicateCandidate>>, refCounts:Map<String, Int>, autoMerge:Bool, dryRun:Bool, styles:TerminalStyles):String {
	final out = new StringBuf();
	out.add('${styles.renderWarn("🔍")} Found ${groups.length} duplicate group(s):\n\n');
	for (i in 0...groups.length) {
		final group = groups[i];
		final target = DuplicatesRules.chooseMergeTarget(group, refCounts);
		if (target == null)
			continue;
		out.add('${styles.renderAccent("━━")} Group ${i + 1}: ${group[0].title}\n');
		for (issue in group) {
			final refs = refCounts.exists(issue.id) ? refCounts.get(issue.id) : 0;
			final weight = DuplicatesRules.structuralWeight(issue.dependentCount, issue.dependencyCount);
			final marker = issue.id == target.id ? styles.renderPass("→ ") : "  ";
			out.add('$marker${issue.id} (${issue.status}, P${issue.priority}, weight=$weight, $refs refs)\n');
		}
		final sources = DuplicatesRules.mergeSourcesOf(group, target.id);
		final sourcesJoined = sources.join(" ");
		out.add('  ${styles.renderAccent("Note:")} Duplicate: $sourcesJoined (same content as ${target.id})\n');
		out.add('  ${styles.renderAccent("Suggested:")} bd close $sourcesJoined && bd dep add $sourcesJoined ${target.id} --type related\n\n');
	}
	if (autoMerge) {
		if (dryRun)
			out.add('${styles.renderWarn("⚠")} Dry run - would execute ${groups.length} merge(s)\n');
		else
			out.add('${styles.renderPass("✓")} Merged ${groups.length} group(s)\n');
	} else {
		out.add('${styles.renderAccent("💡")} Run with --auto-merge to execute all suggested merges\n');
	}
	return out.toString();
}

/**
	Renders `bd duplicates --json` payload (`cmd/bd/duplicates.go:136-148,333-373`),
	with Go map keys sorted in alphabetical byte order and `schema_version: 1`
	ready for `writeRenderedJsonStdout`.
**/
function renderDuplicatesJson(groups:Array<Array<DuplicateCandidate>>, refCounts:Map<String, Int>, autoMerge:Bool, dryRun:Bool,
		mergeResults:Null<Array<MergeResultView>>):String {
	final mergeCommands = new Array<String>();
	final groupJsonItems = new Array<String>();
	for (group in groups) {
		final target = DuplicatesRules.chooseMergeTarget(group, refCounts);
		if (target == null)
			continue;
		final sources = DuplicatesRules.mergeSourcesOf(group, target.id);
		final sourcesJoined = sources.join(" ");
		mergeCommands.push('# Duplicate: $sourcesJoined (same content as ${target.id})\n'
			+ '# Suggested action: bd close $sourcesJoined && bd dep add $sourcesJoined ${target.id} --type related');

		final issueItems = new Array<String>();
		for (issue in group) {
			final refs = refCounts.exists(issue.id) ? refCounts.get(issue.id) : 0;
			final weight = DuplicatesRules.structuralWeight(issue.dependentCount, issue.dependencyCount);
			issueItems.push([
				"        {",
				'          "dependencies": ${issue.dependencyCount},',
				'          "dependents": ${issue.dependentCount},',
				'          "id": ${jsonQuote(issue.id)},',
				'          "is_merge_target": ${issue.id == target.id ? "true" : "false"},',
				'          "priority": ${issue.priority},',
				'          "references": $refs,',
				'          "status": ${jsonQuote(issue.status)},',
				'          "title": ${jsonQuote(issue.title)},',
				'          "weight": $weight',
				"        }"
			].join("\n"));
		}
		final issuesBlock = issueItems.length == 0 ? "[]" : '[\n${issueItems.join(",\n")}\n      ]';
		final sourcesBlock = encodeStringArrayIndented(sources, "        ", "      ");
		final note = 'Duplicate: $sourcesJoined (same content as ${target.id})';
		final suggestedAction = 'bd close $sourcesJoined && bd dep add $sourcesJoined ${target.id} --type related';
		groupJsonItems.push([
			"    {",
			'      "issues": $issuesBlock,',
			'      "note": ${jsonQuote(note)},',
			'      "suggested_action": ${jsonQuote(suggestedAction)},',
			'      "suggested_sources": $sourcesBlock,',
			'      "suggested_target": ${jsonQuote(target.id)},',
			'      "title": ${jsonQuote(group[0].title)}',
			"    }"
		].join("\n"));
	}

	final topFields = new Array<String>();
	topFields.push('  "duplicate_groups": ${groups.length}');
	final groupsBlock = groupJsonItems.length == 0 ? "[]" : '[\n${groupJsonItems.join(",\n")}\n  ]';
	topFields.push('  "groups": $groupsBlock');
	if (autoMerge || dryRun) {
		topFields.push('  "merge_commands": ${encodeStringArrayIndented(mergeCommands, "    ", "  ")}');
		if (autoMerge && !dryRun) {
			final results = mergeResults != null ? mergeResults : [];
			topFields.push('  "merge_results": ${encodeMergeResultsArray(results)}');
		}
	}
	topFields.push('  "schema_version": 1');
	return '{\n${topFields.join(",\n")}\n}\n';
}

/**
	Formats `ratio * 100` rounded to the nearest integer using Go's `%.0f`
	round-half-to-even (banker's rounding) semantics.
**/
function formatPercentRounded(ratio:Float):String {
	final scaled = ratio * 100.0;
	final sign = scaled < 0.0 ? -1 : 1;
	final absVal = Math.abs(scaled);
	final floorVal = Math.floor(absVal);
	final frac = absVal - floorVal;
	var rounded = Std.int(floorVal);
	if (frac > 0.5) {
		rounded++;
	} else if (frac == 0.5) {
		if ((rounded & 1) == 1)
			rounded++;
	}
	if (rounded == 0)
		return "0";
	return Std.string(sign * rounded);
}

/** Renders `bd find-duplicates` human message when fewer than 2 issues exist (`cmd/bd/find_duplicates.go:168`). */
function renderFindDuplicatesNotEnoughHuman():String {
	return "Not enough issues to compare (need at least 2)\n";
}

/** Renders `bd find-duplicates --json` payload when fewer than 2 issues exist (`cmd/bd/find_duplicates.go:163-166`). */
function renderFindDuplicatesNotEnoughJson():String {
	return '{\n' + '  "count": 0,\n' + '  "pairs": [],\n' + '  "schema_version": 1\n' + '}\n';
}

/** Renders `bd find-duplicates` human output (`cmd/bd/find_duplicates.go:222-240`). */
function renderFindDuplicatesHuman(pairs:Array<SimilarPair>, threshold:Float, styles:TerminalStyles):String {
	final thresholdPct = formatPercentRounded(threshold);
	if (pairs.length == 0)
		return 'No similar issues found (threshold: $thresholdPct%)\n';
	final out = new StringBuf();
	out.add('${styles.renderWarn("🔍")} Found ${pairs.length} potential duplicate pair(s) (threshold: $thresholdPct%):\n\n');
	for (i in 0...pairs.length) {
		final p = pairs[i];
		final pct = formatPercentRounded(p.similarity);
		out.add('${styles.renderAccent("━━")} Pair ${i + 1} ($pct% similar):\n');
		out.add('  ${styles.renderPass(p.issueA.id)} ${p.issueA.title}\n');
		out.add('  ${styles.renderPass(p.issueB.id)} ${p.issueB.title}\n');
		if (p.reason != "")
			out.add('  ${styles.renderAccent("Reason:")} ${p.reason}\n');
		out.add('  ${styles.renderAccent("Compare:")} bd show ${p.issueA.id} ${p.issueB.id}\n\n');
	}
	return out.toString();
}

/**
	Renders `bd find-duplicates --json` payload (`cmd/bd/find_duplicates.go:192-220`),
	matching Go `outputJSON` alphabetical key order across every nested object in
	default mode (`envelope = false`) and Go `pairJSON` struct field order when
	`BD_JSON_ENVELOPE=1` (`envelope = true`).
**/
function renderFindDuplicatesJson(pairs:Array<SimilarPair>, method:String, threshold:Float, ?formatFloat:Float->String, envelope:Bool = false):String {
	final fmtFloat = formatFloat != null ? formatFloat : defaultJsonFloat;
	final pairItems = new Array<String>();
	for (p in pairs) {
		final fields = if (envelope) {
			final ordered = [
				'      "issue_a_id": ${jsonQuote(p.issueA.id)}',
				'      "issue_b_id": ${jsonQuote(p.issueB.id)}',
				'      "issue_a_title": ${jsonQuote(p.issueA.title)}',
				'      "issue_b_title": ${jsonQuote(p.issueB.title)}',
				'      "similarity": ${fmtFloat(p.similarity)}',
				'      "method": ${jsonQuote(p.method)}'
			];
			if (p.reason != "")
				ordered.push('      "reason": ${jsonQuote(p.reason)}');
			ordered;
		} else {
			final sorted = [
				'      "issue_a_id": ${jsonQuote(p.issueA.id)}',
				'      "issue_a_title": ${jsonQuote(p.issueA.title)}',
				'      "issue_b_id": ${jsonQuote(p.issueB.id)}',
				'      "issue_b_title": ${jsonQuote(p.issueB.title)}',
				'      "method": ${jsonQuote(p.method)}'
			];
			if (p.reason != "")
				sorted.push('      "reason": ${jsonQuote(p.reason)}');
			sorted.push('      "similarity": ${fmtFloat(p.similarity)}');
			sorted;
		};
		pairItems.push('    {\n${fields.join(",\n")}\n    }');
	}
	final pairsBlock = pairItems.length == 0 ? "[]" : '[\n${pairItems.join(",\n")}\n  ]';
	return [
		"{",
		'  "count": ${pairs.length},',
		'  "method": ${jsonQuote(method)},',
		'  "pairs": $pairsBlock,',
		'  "schema_version": 1,',
		'  "threshold": ${fmtFloat(threshold)}',
		"}",
		""
	].join("\n");
}

private function jsonQuote(value:String):String {
	var encoded = Json.stringify(value);
	encoded = StringTools.replace(encoded, "&", "\\u0026");
	encoded = StringTools.replace(encoded, "<", "\\u003c");
	encoded = StringTools.replace(encoded, ">", "\\u003e");
	return encoded;
}

private function defaultJsonFloat(value:Float):String {
	if (value == 0.0)
		return "0";
	final text = Json.stringify(value);
	return StringTools.endsWith(text, ".0") ? text.substr(0, text.length - 2) : text;
}

private function encodeStringArrayIndented(values:Array<String>, itemIndent:String, closeIndent:String):String {
	if (values.length == 0)
		return "[]";
	final rendered = [for (v in values) '$itemIndent${jsonQuote(v)}'];
	return '[\n${rendered.join(",\n")}\n$closeIndent]';
}

private function encodeMergeResultsArray(results:Array<MergeResultView>):String {
	if (results.length == 0)
		return "[]";
	final items = new Array<String>();
	for (res in results) {
		items.push([
			"    {",
			'      "closed": ${encodeStringArrayIndented(res.closed, "        ", "      ")},',
			'      "errors": ${encodeStringArrayIndented(res.errors, "        ", "      ")},',
			'      "linked": ${encodeStringArrayIndented(res.linked, "        ", "      ")},',
			'      "reparented": ${encodeStringArrayIndented(res.reparented, "        ", "      ")},',
			'      "sources": ${encodeStringArrayIndented(res.sources, "        ", "      ")},',
			'      "target": ${jsonQuote(res.target)}',
			"    }"
		].join("\n"));
	}
	return '[\n${items.join(",\n")}\n  ]';
}
