package beadshx.cli;

import beadshx.store.ImportRules.ImportChange;
import haxe.Json;

/** Server and proxied import stays refused in this build (`beadshx-m10-06`). */
final IMPORT_ROUTE_UNAVAILABLE = "import is not available yet for server-mode or proxied workspaces in this build";

/**
	Structured summary rendered by `bd import` in both JSON (`--json`) and
	human stderr formats (`importResultJSON` in `cmd/bd/import.go:196-210`).
**/
typedef ImportResultView = {
	final source:String;
	final created:Int;
	final updated:Int;
	final unchanged:Int;
	final skipped:Int;
	final dedupSkipped:Int;
	final memories:Int;
	final ids:Array<String>;
	final updatedIssues:Array<ImportChange>;
	final tieKeptLocalIds:Array<String>;
	final staleSkippedIds:Array<String>;
	final skippedDependencies:Array<String>;
	final dryRun:Bool;
}

/**
	Renders the `bd import --help` page, matching `bd-upstream import --help`
	byte-for-byte (`cmd/bd/import.go:21-116`).
**/
function importHelp(globalFlags:String):String {
	return [
		"Import issues from a JSONL file (newline-delimited JSON) into the database.",
		"",
		"If no file is specified, imports from the configured import.path under .beads/",
		"(default: issues.jsonl). Use \"-\" to read from stdin; redirecting stdin without",
		"\"-\" or a file argument is an error, so a typo'd 'bd import < file' cannot",
		"silently import the default file instead. This is the incremental counterpart to",
		"'bd export': new issues are created and existing issues are updated (upsert",
		"semantics).",
		"",
		"Memory records (lines with \"_type\":\"memory\") are automatically detected and",
		"imported as persistent memories (equivalent to 'bd remember'). This makes",
		"'bd export | bd import' a full round-trip for both issues and memories.",
		"",
		"Each JSONL line should map to an issue. The importer accepts every field",
		"'bd export' emits — see 'bd export' output for the canonical schema. Only",
		"\"title\" is required; everything else is optional.",
		"",
		"Common fields:",
		"  title                  Required. Short summary.",
		"  description            Long-form body.",
		"  design, notes,         Additional content sections.",
		"    acceptance_criteria",
		"  issue_type             bug | feature | task | epic | chore | ...",
		"  priority               0-4 (0 = critical). 0 is preserved (no omitempty).",
		"  status                 open | in_progress | blocked | closed | ...",
		"                         (rows with status \"tombstone\" are skipped)",
		"  assignee, owner,       Ownership metadata.",
		"    created_by",
		"  labels                 Array of strings.",
		"  dependencies           Array of {issue_id, depends_on_id, type, ...}.",
		"  comments               Array of comment objects.",
		"  external_ref,          Cross-system identifiers (e.g. \"gh-9\").",
		"    source_system",
		"  due_at, defer_until    RFC3339 timestamps for scheduling.",
		"  metadata               Arbitrary JSON object preserved verbatim.",
		"",
		"Timestamps (created_at, updated_at, started_at, closed_at) are preserved",
		"when present in the JSONL and otherwise filled in by the importer. The",
		"legacy \"wisp\" boolean is accepted as an alias for \"ephemeral\".",
		"",
		"By default a row only rewrites an existing local issue when its",
		"updated_at is strictly newer. Older rows are skipped (reported as",
		"stale_skipped_ids) and rows with the same updated_at keep every local",
		"column — updated_at has second granularity, so a timestamp tie can be",
		"two distinct same-second updates, and the local row wins the tie",
		"(reported as tie_kept_local_ids; the row's labels/comments/dependencies",
		"still merge). The guard is also enforced inside the upsert itself, so a",
		"local update that lands while the import is running is preserved rather",
		"than overwritten. Existing issues that the import did rewrite are listed",
		"with a field-level summary (updated_issues), so local state changed by",
		"an import is visible. To deliberately restore an older snapshot, pass",
		"--allow-stale, which imports every row even when it overwrites newer",
		"local state.",
		"",
		"Large imports are written in bounded transactions (a few hundred issues",
		"each, with a short pause between commits) with progress on stderr, so",
		"concurrent bd commands keep working while the import runs instead of",
		"stalling on one batch-wide write lock. Rows land in dependency order",
		"with their blocking edges in the same transaction, so a half-finished",
		"import never shows a blocked issue as ready. If an import fails partway,",
		"the already-committed chunks are durable and the command exits nonzero;",
		"re-running the same import is safe and converges (rows upsert,",
		"labels/comments/dependencies deduplicate).",
		"",
		"EXAMPLES:",
		"  bd import                        # Import from configured import.path",
		"  bd import backup.jsonl           # Import from a specific file",
		"  bd import -i backup.jsonl        # Legacy alias for a specific file",
		"  bd import -                      # Read JSONL from stdin",
		"  cat issues.jsonl | bd import -   # Pipe JSONL from another tool",
		"  bd import --dry-run              # Show what would be imported",
		"  bd import --dedup                # Skip issues with duplicate titles",
		"  bd import --allow-stale old.jsonl # Restore an older snapshot (overwrites newer local rows)",
		"  bd import --json                 # Structured output with created and skipped IDs",
		"",
		"Usage:",
		"  bd import [file|-] [flags]",
		"",
		"Flags:",
		"      --allow-stale    Import rows even when older than the local issue (required to restore an older snapshot)",
		"      --dedup          Skip lines whose title matches an existing open issue",
		"      --dry-run        Show what would be imported without importing",
		"  -h, --help           help for import",
		"  -i, --input string   Read JSONL from a specific file",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders `result` as pretty-printed 2-space-indented JSON matching upstream
	`outputJSON(importResultJSON)` (`cmd/bd/output.go:27-99`):
	- When `enveloped` is false (default), Go's `wrapWithSchemaVersion` flattens
	  the struct through `map[string]interface{}`, sorting all object keys in
	  UTF-8 byte order and inserting `"schema_version": 1` in sorted position.
	- When `enveloped` is true (`BD_JSON_ENVELOPE=1`), the caller's
	  `writeJsonStdout` strips `"schema_version": 1` and wraps the body under
	  `"data"`, so this function preserves exact Go struct field order (and
	  `id` before `changes` in `updated_issues`).
**/
function renderImportJson(result:ImportResultView, enveloped:Bool):String {
	final fields = new Array<String>();
	if (!enveloped) {
		fields.push('  "created": ${result.created}');
		if (result.dedupSkipped > 0)
			fields.push('  "dedup_skipped": ${result.dedupSkipped}');
		if (result.dryRun)
			fields.push('  "dry_run": true');
		if (result.ids.length > 0)
			fields.push('  "ids": ${renderStringArrayPretty(result.ids)}');
		if (result.memories > 0)
			fields.push('  "memories": ${result.memories}');
		fields.push('  "schema_version": 1');
		fields.push('  "skipped": ${result.skipped}');
		if (result.skippedDependencies.length > 0)
			fields.push('  "skipped_dependencies": ${renderStringArrayPretty(result.skippedDependencies)}');
		fields.push('  "source": ${Json.stringify(result.source)}');
		if (result.staleSkippedIds.length > 0)
			fields.push('  "stale_skipped_ids": ${renderStringArrayPretty(result.staleSkippedIds)}');
		if (result.tieKeptLocalIds.length > 0)
			fields.push('  "tie_kept_local_ids": ${renderStringArrayPretty(result.tieKeptLocalIds)}');
		if (result.unchanged > 0)
			fields.push('  "unchanged": ${result.unchanged}');
		if (result.updated > 0)
			fields.push('  "updated": ${result.updated}');
		if (result.updatedIssues.length > 0)
			fields.push('  "updated_issues": ${renderChangesArrayPretty(result.updatedIssues, false)}');
	} else {
		// Exact struct declaration order for BD_JSON_ENVELOPE=1 `"data"` payload.
		fields.push('  "source": ${Json.stringify(result.source)}');
		fields.push('  "created": ${result.created}');
		if (result.updated > 0)
			fields.push('  "updated": ${result.updated}');
		if (result.unchanged > 0)
			fields.push('  "unchanged": ${result.unchanged}');
		fields.push('  "skipped": ${result.skipped}');
		if (result.dedupSkipped > 0)
			fields.push('  "dedup_skipped": ${result.dedupSkipped}');
		if (result.memories > 0)
			fields.push('  "memories": ${result.memories}');
		if (result.ids.length > 0)
			fields.push('  "ids": ${renderStringArrayPretty(result.ids)}');
		if (result.updatedIssues.length > 0)
			fields.push('  "updated_issues": ${renderChangesArrayPretty(result.updatedIssues, true)}');
		if (result.tieKeptLocalIds.length > 0)
			fields.push('  "tie_kept_local_ids": ${renderStringArrayPretty(result.tieKeptLocalIds)}');
		if (result.staleSkippedIds.length > 0)
			fields.push('  "stale_skipped_ids": ${renderStringArrayPretty(result.staleSkippedIds)}');
		if (result.skippedDependencies.length > 0)
			fields.push('  "skipped_dependencies": ${renderStringArrayPretty(result.skippedDependencies)}');
		if (result.dryRun)
			fields.push('  "dry_run": true');
		fields.push('  "schema_version": 1');
	}
	return '{\n${fields.join(",\n")}\n}\n';
}

/** Builds an empty-file `ImportResultView` for `size == 0` JSON output (`cmd/bd/import.go:181`). */
function emptyFileImportResult(source:String):ImportResultView {
	return {
		source: source,
		created: 0,
		updated: 0,
		unchanged: 0,
		skipped: 0,
		dedupSkipped: 0,
		memories: 0,
		ids: [],
		updatedIssues: [],
		tieKeptLocalIds: [],
		staleSkippedIds: [],
		skippedDependencies: [],
		dryRun: false
	};
}

/** Renders the human stderr notice for a 0-byte input file (`cmd/bd/import.go:183`). */
function renderEmptyFileHuman(path:String):String {
	return 'Empty file: $path\n';
}

/** Renders the human stderr line for `bd import --dry-run` (`cmd/bd/import.go:404-424`). */
function renderImportDryRunHuman(result:ImportResultView, memoriesCount:Int, source:String, dedupHits:Int):String {
	final considered = result.created + result.updated + result.unchanged;
	final out = new StringBuf();
	out.add('Would import $considered issues (${result.created} new, ${result.updated} updated, ${result.unchanged} unchanged) and $memoriesCount memories from $source');
	if (dedupHits > 0)
		out.add(' ($dedupHits duplicates skipped)');
	if (result.staleSkippedIds.length > 0)
		out.add(' (${result.staleSkippedIds.length} stale skipped)');
	out.add("\n");
	return out.toString();
}

/** Renders the human stderr summary for a completed `bd import` (`cmd/bd/import.go:428-459`). */
function renderImportOutcomeHuman(result:ImportResultView, source:String, dedupHits:Int):String {
	final out = new StringBuf();
	out.add('Imported ${result.created} issues');
	if (result.memories > 0)
		out.add(' and ${result.memories} memories');
	out.add(' from $source');
	if (dedupHits > 0)
		out.add(' ($dedupHits duplicates skipped)');
	final staleSkipped = result.skipped - dedupHits;
	if (staleSkipped > 0)
		out.add(' ($staleSkipped stale skipped; use --allow-stale to restore older rows)');
	out.add("\n");
	if (result.updatedIssues.length > 0) {
		out.add('Updated ${result.updatedIssues.length} existing issue(s):\n');
		for (change in result.updatedIssues)
			out.add('  ${change.id}: ${change.changes}\n');
	}
	if (result.tieKeptLocalIds.length > 0) {
		out.add('Kept local state for ${result.tieKeptLocalIds.length} issue(s) with the same updated_at but different content (use --allow-stale to overwrite): ${result.tieKeptLocalIds.join(", ")}\n');
	}
	for (skipped in result.skippedDependencies)
		out.add('Skipped dependency: $skipped\n');
	return out.toString();
}

/** Renders one Phase-1 chunk progress line to stderr (`cmd/bd/import_shared.go:390`). */
function renderChunkProgress(committed:Int, total:Int):String {
	return 'bd import: $committed/$total issues committed\n';
}

/** Renders one Phase-2 deferred-dependency progress line to stderr (`cmd/bd/import_shared.go:433`). */
function renderDeferredDepProgress(wired:Int, total:Int):String {
	return 'bd import: deferred dependencies wired for $wired/$total issues\n';
}

private function renderStringArrayPretty(values:Array<String>):String {
	final lines = [for (value in values) '    ${Json.stringify(value)}'];
	return '[\n${lines.join(",\n")}\n  ]';
}

private function renderChangesArrayPretty(changes:Array<ImportChange>, structOrder:Bool):String {
	final items = new Array<String>();
	for (change in changes) {
		final fields = new Array<String>();
		if (structOrder) {
			fields.push('      "id": ${Json.stringify(change.id)}');
			if (change.changes != "")
				fields.push('      "changes": ${Json.stringify(change.changes)}');
		} else {
			if (change.changes != "")
				fields.push('      "changes": ${Json.stringify(change.changes)}');
			fields.push('      "id": ${Json.stringify(change.id)}');
		}
		items.push('    {\n${fields.join(",\n")}\n    }');
	}
	return '[\n${items.join(",\n")}\n  ]';
}
