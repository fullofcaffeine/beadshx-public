package beadshx.cli;

import beadshx.store.RenameRules.PrefixCountEntry;
import haxe.Json;

/** Server-mode rename writes stay refused in this build. */
final RENAME_ROUTE_UNAVAILABLE = "rename is not available yet for server-mode workspaces in this build";

/** Server-mode rename-prefix writes stay refused in this build. */
final RENAME_PREFIX_ROUTE_UNAVAILABLE = "rename-prefix is not available yet for server-mode workspaces in this build";

/** One old -> new ID rename pair for display helpers. */
typedef RenameIdPair = {
	final oldId:String;
	final newId:String;
}

/**
	Renders the `bd rename --help` page, matching `bd-upstream rename --help`
	byte-for-byte (`cmd/bd/rename.go:16-36`).
**/
function renameHelp(globalFlags:String):String {
	return [
		"Rename an issue from one ID to another.",
		"",
		"This updates:",
		"- The issue's primary ID",
		"- All references in other issues (descriptions, titles, notes, etc.)",
		"- Dependencies pointing to/from this issue",
		"- Labels, comments, and events",
		"",
		"Examples:",
		"  bd rename bd-w382l bd-dolt     # Rename to memorable ID",
		"  bd rename gt-abc123 gt-auth    # Use descriptive ID",
		"",
		"Note: The new ID must use a valid prefix for this database.",
		"",
		"Usage:",
		"  bd rename <old-id> <new-id> [flags]",
		"",
		"Flags:",
		"  -h, --help   help for rename",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd rename-prefix --help` page, matching
	`bd-upstream rename-prefix --help` byte-for-byte
	(`cmd/bd/rename_prefix.go:23-56,510-514`).
**/
function renamePrefixHelp(globalFlags:String):String {
	return [
		"Rename the issue prefix for all issues in the database.",
		"This will update all issue IDs and all text references across all fields.",
		"",
		"USE CASES:",
		"- Shortening long prefixes (e.g., 'knowledge-work-' → 'kw-')",
		"- Rebranding project naming conventions",
		"- Consolidating multiple prefixes after database corruption",
		"- Migrating to team naming standards",
		"",
		"Prefix validation rules:",
		"- Allowed characters: lowercase letters, numbers, hyphens",
		"- Must start with a letter",
		"- Must end with a hyphen (e.g., 'kw-', 'work-')",
		"- Cannot be empty or just a hyphen",
		"",
		"Multiple prefix detection and repair:",
		"If issues have multiple prefixes (corrupted database), use --repair to consolidate them.",
		"The --repair flag will rename all issues with incorrect prefixes to the new prefix,",
		"preserving issues that already have the correct prefix.",
		"",
		"EXAMPLES:",
		"  bd rename-prefix kw-                # Rename from 'knowledge-work-' to 'kw-'",
		"  bd rename-prefix mtg- --repair      # Consolidate multiple prefixes into 'mtg-'",
		"  bd rename-prefix team- --dry-run    # Preview changes without applying",
		"",
		"NOTE: This is a rare operation. Most users never need this command.",
		"",
		"Usage:",
		"  bd rename-prefix <new-prefix> [flags]",
		"",
		"Flags:",
		"      --dry-run   Preview changes without applying them",
		"  -h, --help      help for rename-prefix",
		"      --repair    Repair database with multiple prefixes by consolidating them",
		"",
		globalFlags
	].join("\n");
}

/** Renders the confirmation line of `bd rename` (`cmd/bd/rename.go:96`). */
function renderRenameHuman(oldId:String, newId:String, styles:TerminalStyles):String {
	return 'Renamed ${styles.renderWarn(oldId)} -> ${styles.renderAccent(newId)}\n';
}

/** Renders the stderr listing when `bd rename-prefix` detects multiple prefixes (`cmd/bd/rename_prefix.go:102-106`). */
function renderMultiplePrefixesStderr(counts:Array<PrefixCountEntry>, styles:TerminalStyles):String {
	final out = new StringBuf();
	out.add('${styles.renderFail("✗")} Multiple prefixes detected in database:\n');
	for (entry in counts)
		out.add('  - ${styles.renderWarn(entry.prefix)}: ${entry.count} issues\n');
	out.add("\n");
	return out.toString();
}

/**
	Renders upstream `HandleErrorWithHint` stderr payloads when multiple
	prefixes are detected without `--repair` (`cmd/bd/rename_prefix.go:109-112`,
	`cmd/bd/errors.go:99-107`).
**/
function renderMultiplePrefixesHintError(newPrefix:String, useEnvelope:Bool):{human:String, json:String} {
	final message = "cannot rename with multiple prefixes. Use --repair to consolidate.";
	final hint = 'Example: bd rename-prefix $newPrefix --repair';
	final human = 'Error: $message\nHint: $hint\n';
	final json = if (useEnvelope) {'{\n'
		+ '  "data": {\n'
		+ '    "error": ${jsonQuote(message)},\n'
		+ '    "hint": ${jsonQuote(hint)}\n'
		+ '  },\n'
		+ '  "schema_version": 1\n'
		+ '}\n';
	} else {
		'{\n' + '  "error": ${jsonQuote(message)},\n' + '  "hint": ${jsonQuote(hint)},\n' + '  "schema_version": 1\n' + '}\n';
	};
	return {human: human, json: json};
}

/** Renders `bd rename-prefix` output when the database has zero issues (`cmd/bd/rename_prefix.go:129`). */
function renderRenamePrefixEmptyHuman(newPrefix:String):String {
	return 'No issues to rename. Updating prefix to $newPrefix\n';
}

/** Renders `bd rename-prefix --dry-run` config-only repair notice (`cmd/bd/rename_prefix.go:155`). */
function renderRenamePrefixConfigRepairDryRunHuman(oldPrefix:String, newPrefix:String, issueCount:Int):String {
	return
		'DRY RUN: config prefix disagrees with issue IDs — would repair config only: \'$oldPrefix\' -> \'$newPrefix\' ($issueCount issue IDs already correct)\n';
}

/** Renders `bd rename-prefix` config-only repair confirmation (`cmd/bd/rename_prefix.go:162`). */
function renderRenamePrefixConfigRepairHuman(oldPrefix:String, newPrefix:String, issueCount:Int, styles:TerminalStyles):String {
	return
		'${styles.renderPass("✓")} Repaired config prefix: \'${styles.renderAccent(oldPrefix)}\' -> \'${styles.renderAccent(newPrefix)}\' ($issueCount issue IDs already correct, none rewritten)\n';
}

/**
	Renders upstream's raw `json.NewEncoder(os.Stdout)` object emitted after
	the human confirmation line on config-only repair with `--json`
	(`cmd/bd/rename_prefix.go:163-175`, no `schema_version` or envelope).
**/
function renderRenamePrefixConfigRepairRawJson(oldPrefix:String, newPrefix:String):String {
	return '{\n' + '  "config_repaired": true,\n' + '  "issues_count": 0,\n' + '  "new_prefix": ${jsonQuote(newPrefix)},\n'
		+ '  "old_prefix": ${jsonQuote(oldPrefix)}\n' + '}\n';
}

/** Renders `bd rename-prefix --dry-run` preview (`cmd/bd/rename_prefix.go:180-192`). */
function renderRenamePrefixDryRunHuman(detected:String, newPrefix:String, pairs:Array<RenameIdPair>, styles:TerminalStyles):String {
	final out = new StringBuf();
	out.add('DRY RUN: Would rename issues from prefix \'$detected\' to \'$newPrefix\'\n\n');
	out.add("Sample changes:\n");
	var shown = 0;
	for (pair in pairs) {
		if (shown < 5) {
			out.add('  ${styles.renderAccent(pair.oldId)} -> ${styles.renderAccent(pair.newId)}\n');
			shown++;
		}
	}
	final remaining = pairs.length - shown;
	if (remaining > 0)
		out.add('... and $remaining more issues\n');
	return out.toString();
}

/** Renders `bd rename-prefix` progress header (`cmd/bd/rename_prefix.go:196`). */
function renderRenamePrefixStartHuman(detected:String, newPrefix:String):String {
	return 'Renaming issues from prefix \'$detected\' to \'$newPrefix\'...\n';
}

/** Renders `bd rename-prefix` completion line (`cmd/bd/rename_prefix.go:204`). */
function renderRenamePrefixSuccessHuman(detected:String, newPrefix:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Successfully renamed prefix from ${styles.renderAccent(detected)} to ${styles.renderAccent(newPrefix)}\n';
}

/**
	Renders upstream's raw `json.NewEncoder(os.Stdout)` object emitted after
	the human confirmation line on live rename-prefix with `--json`
	(`cmd/bd/rename_prefix.go:206-217`, no `schema_version` or envelope).
**/
function renderRenamePrefixSuccessRawJson(detected:String, newPrefix:String, issuesCount:Int):String {
	return '{\n'
		+ '  "issues_count": $issuesCount,\n'
		+ '  "new_prefix": ${jsonQuote(newPrefix)},\n'
		+ '  "old_prefix": ${jsonQuote(detected)}\n'
		+ '}\n';
}

/** Renders `bd rename-prefix --repair --dry-run` preview (`cmd/bd/rename_prefix.go:313-328`). */
function renderRepairDryRunHuman(targetPrefix:String, correctCount:Int, planned:Array<RenameIdPair>, styles:TerminalStyles):String {
	final out = new StringBuf();
	out.add('DRY RUN: Would repair ${planned.length} issues with incorrect prefixes\n\n');
	out.add('Issues with correct prefix (${styles.renderAccent(targetPrefix)}): $correctCount\n');
	out.add('Issues to repair: ${planned.length}\n\n');
	out.add("Planned renames (showing first 10):\n");
	for (i in 0...planned.length) {
		if (i >= 10) {
			out.add('... and ${planned.length - 10} more\n');
			break;
		}
		final pair = planned[i];
		out.add('  ${styles.renderWarn(pair.oldId)} -> ${styles.renderAccent(pair.newId)}\n');
	}
	return out.toString();
}

/** Renders `bd rename-prefix --repair` header (`cmd/bd/rename_prefix.go:332-334`). */
function renderRepairStartHuman(targetPrefix:String, correctCount:Int, repairCount:Int, styles:TerminalStyles):String {
	return 'Repairing database with multiple prefixes...\n'
		+ '  Issues with correct prefix (${styles.renderAccent(targetPrefix)}): $correctCount\n'
		+ '  Issues to repair: $repairCount\n\n';
}

/** Renders one renamed line during `bd rename-prefix --repair` (`cmd/bd/rename_prefix.go:373`). */
function renderRepairLineHuman(oldId:String, newId:String, styles:TerminalStyles):String {
	return '  Renamed ${styles.renderWarn(oldId)} -> ${styles.renderAccent(newId)}\n';
}

/** Renders completion summary for `bd rename-prefix --repair` (`cmd/bd/rename_prefix.go:381-383`). */
function renderRepairDoneHuman(prefixesFound:Int, targetPrefix:String, repairedCount:Int, unchangedCount:Int, styles:TerminalStyles):String {
	return '\n${styles.renderPass("✓")} Successfully consolidated $prefixesFound prefixes into ${styles.renderAccent(targetPrefix)}\n'
		+ '  $repairedCount issues repaired, $unchangedCount issues unchanged\n';
}

/**
	Renders upstream's raw `json.NewEncoder(os.Stdout)` object emitted after
	the human summary on `bd rename-prefix --repair --json`
	(`cmd/bd/rename_prefix.go:385-395`, no `schema_version` or envelope).
**/
function renderRepairDoneRawJson(targetPrefix:String, prefixesFound:Int, repairedCount:Int, unchangedCount:Int):String {
	return '{\n' + '  "issues_repaired": $repairedCount,\n' + '  "issues_unchanged": $unchangedCount,\n' + '  "prefixes_found": $prefixesFound,\n'
		+ '  "target_prefix": ${jsonQuote(targetPrefix)}\n' + '}\n';
}

private function jsonQuote(value:String):String {
	var encoded = Json.stringify(value);
	encoded = StringTools.replace(encoded, "&", "\\u0026");
	encoded = StringTools.replace(encoded, "<", "\\u003c");
	encoded = StringTools.replace(encoded, ">", "\\u003e");
	return encoded;
}
