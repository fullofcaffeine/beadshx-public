package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import haxe.Json;

/** Server and proxied export stays refused in Slice 1 (`beadshx-m10-06`). */
final EXPORT_ROUTE_UNAVAILABLE = "export is not available yet for server-mode or proxied workspaces in this build";

/** Lowercase title prefixes treated as test or pollution records by `--scrub` (`cmd/bd/detect_pollution.go`). */
private final POLLUTION_PREFIXES = ["test", "benchmark", "sample", "tmp", "temp", "debug", "dummy"];

/**
	Renders the `bd export --help` page, matching `bd-upstream export --help`
	byte-for-byte.

	Because `export` declares its own local `--verbose` flag without `-v`, Cobra
	omits the shadowed `-v, --verbose` line from `Global Flags:`; this helper
	filters that line out of `globalFlags` so callers can pass
	`upstreamGlobalFlags()` directly.
**/
function exportHelp(globalFlags:String):String {
	final filteredGlobals = stripShadowedVerboseGlobalFlag(globalFlags);
	return [
		"Export all issues to JSONL (newline-delimited JSON) format.",
		"",
		"Each line is a complete JSON object representing one issue, including its",
		"labels, dependencies, and comments.",
		"",
		"This command is for issue export, migration, and interoperability. It exports",
		"records from the issues table; it is not a full database backup and does not",
		"capture Dolt branches, commit history, working-set state, or non-issue tables.",
		"For supported full backup/restore flows, use 'bd backup init', 'bd backup sync',",
		"and 'bd backup restore'.",
		"",
		"By default, exports only regular issues (excluding infrastructure beads",
		"like agents, roles, and messages). Use --all to include everything.",
		"",
		"Memories (from 'bd remember') are excluded by default because they may",
		"contain sensitive agent context. Use --include-memories or --all to",
		"include them.",
		"",
		"EXAMPLES:",
		"  bd export                              # Export issues to stdout",
		"  bd export -o issues.jsonl              # Export issues to file",
		"  bd export --include-memories           # Export issues + memories",
		"  bd export --all -o full.jsonl          # Include infra + templates + gates + memories",
		"  bd export --scrub -o clean.jsonl       # Exclude test/pollution records",
		"",
		"Usage:",
		"  bd export [flags]",
		"",
		"Flags:",
		"      --all                         Include all records (infra, templates, gates, memories)",
		"      --exclude-owner stringArray   Exclude issues created by this identity (repeatable; also reads export.exclude_owners config)",
		"  -h, --help                        help for export",
		"      --include-infra               Include infrastructure beads (agents, roles, messages)",
		"      --include-memories            Include persistent memories (from 'bd remember') in the export",
		"  -o, --output string               Output file path (default: stdout)",
		"      --scrub                       Exclude test/pollution records",
		"      --verbose                     Print filtered issue count when owners are excluded",
		"",
		filteredGlobals
	].join("\n");
}

/**
	Reports whether an issue title matches upstream's test/pollution prefix
	pattern `^(test|benchmark|sample|tmp|temp|debug|dummy)[-_\s]` on
	`strings.ToLower(title)` (`cmd/bd/detect_pollution.go:25-31`).
**/
function isPollutionTitle(title:String):Bool {
	final lower = title.toLowerCase();
	for (prefix in POLLUTION_PREFIXES) {
		if (StringTools.startsWith(lower, prefix) && lower.length > prefix.length) {
			final next = lower.charCodeAt(prefix.length);
			// RE2 \s matches [\t\n\f\r ] alongside '-' and '_'.
			if (next == "-".code || next == "_".code || next == " ".code || next == "\t".code || next == "\n".code || next == 12 || next == "\r".code)
				return true;
		}
	}
	return false;
}

/**
	Builds the owner exclusion set used to filter issues by `created_by`
	(`cmd/bd/export.go:378-410`).

	- Non-empty `--exclude-owner` CLI flag values are added verbatim with no
	  comma splitting or whitespace trimming.
	- `export.exclude_owners` from YAML and the database are split on `,`,
	  trimmed with `goTrimSpace`, and non-empty entries are added.
	- Legacy `export.exclude_owner` from YAML and the database are trimmed with
	  `goTrimSpace` and added when non-empty.
**/
function buildOwnerExcludeSet(flagOwners:Array<String>, yamlOwners:String, yamlOwner:String, dbOwners:String, dbOwner:String):Map<String, Bool> {
	final excluded = new Map<String, Bool>();
	for (owner in flagOwners) {
		if (owner != "")
			excluded.set(owner, true);
	}
	function addCommaOwners(raw:String):Void {
		if (raw == "")
			return;
		for (part in raw.split(",")) {
			final trimmed = goTrimSpace(part);
			if (trimmed != "")
				excluded.set(trimmed, true);
		}
	}
	function addSingleOwner(raw:String):Void {
		if (raw == "")
			return;
		final trimmed = goTrimSpace(raw);
		if (trimmed != "")
			excluded.set(trimmed, true);
	}
	addCommaOwners(yamlOwners);
	addSingleOwner(yamlOwner);
	addCommaOwners(dbOwners);
	addSingleOwner(dbOwner);
	return excluded;
}

/**
	Escapes HTML-sensitive characters (`&`, `<`, `>`) and Unicode line/paragraph
	separators (U+2028, U+2029) in a JSON string identically to Go's
	`encoding/json.HTMLEscape`.
**/
function escapeJsonHtml(line:String):String {
	var escaped = StringTools.replace(line, "&", "\\u0026");
	escaped = StringTools.replace(escaped, "<", "\\u003c");
	escaped = StringTools.replace(escaped, ">", "\\u003e");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2028), "\\u2028");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2029), "\\u2029");
	return escaped;
}

/**
	Renders one persistent memory record as a compact JSON line in Go's sorted
	map key order (`_type`, `key`, `value`) with HTML escaping matching
	`json.Marshal(map[string]string{...})` (`cmd/bd/export.go:290-296`).
**/
function renderMemoryJsonLine(userKey:String, value:String):String {
	return escapeJsonHtml('{"_type":"memory","key":${Json.stringify(userKey)},"value":${Json.stringify(value)}}');
}

/**
	Renders the stderr summary printed after exporting to a file (`-o`/`--output`),
	matching `cmd/bd/export.go:317-326`.

	Returns an empty string when `outputPath` is empty (stdout export prints no
	stderr summary, even when `verbose` is true).
**/
function renderExportSummaryStderr(issueCount:Int, memoryCount:Int, outputPath:String, verbose:Bool, filteredOwnerCount:Int):String {
	if (outputPath == "")
		return "";
	final summary = new StringBuf();
	if (memoryCount > 0)
		summary.add('Exported ${issueCount} issues and ${memoryCount} memories to ${outputPath}\n');
	else
		summary.add('Exported ${issueCount} issues to ${outputPath}\n');
	if (verbose && filteredOwnerCount > 0)
		summary.add('  (${filteredOwnerCount} filtered as personal by owner exclusion)\n');
	return summary.toString();
}

/** Removes the shadowed `-v, --verbose` global flag line from `globalFlags`. */
private function stripShadowedVerboseGlobalFlag(globalFlags:String):String {
	if (globalFlags == "")
		return "";
	final endsWithNewline = StringTools.endsWith(globalFlags, "\n");
	final lines = (endsWithNewline ? globalFlags.substr(0, globalFlags.length - 1) : globalFlags).split("\n");
	final kept = [
		for (line in lines)
			if (!StringTools.startsWith(StringTools.trim(line), "-v, --verbose")) line
	];
	return kept.join("\n") + (endsWithNewline ? "\n" : "");
}
