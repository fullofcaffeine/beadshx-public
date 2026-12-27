package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
import haxe.Json;

/** Server and proxied writes for `bd delete` stay refused in this build (ADR 0009). */
final DELETE_ROUTE_UNAVAILABLE = "delete is not available yet for server-mode or proxied workspaces in this build";

/** Maximum number of issues discovered during `--cascade` traversal (`issueops/delete.go:20`). */
final MAX_CASCADE_RESULTS = 10000;

/** Outcome of `SqlDeleteWriter.deleteInTx`, mirroring `issueops.DeleteResult`. */
typedef DeleteTxResult = {
	final deleted:Int;
	final dependencies:Int;
	final labels:Int;
	final events:Int;
	final referencesUpdated:Int;
	final orphaned:Array<String>;
	final dryRun:Bool;
}

/** Outgoing dependency edge shown in `bd delete <id>` single-issue preview. */
typedef SinglePreviewDepRecord = {
	final issueId:String;
	final dependsOnId:String;
	final depType:String;
}

/** Lightweight issue projection used by delete previews and reference scanning. */
typedef DeletePreviewIssue = {
	final id:String;
	final title:String;
	final description:String;
	final notes:String;
	final design:String;
	final acceptanceCriteria:String;
}

/** Read-only neighborhood data for human single-issue delete previews (`cmd/bd/delete.go:194-263`). */
typedef SingleDeletePreviewData = {
	final issue:DeletePreviewIssue;
	final depRecords:Array<SinglePreviewDepRecord>;
	final dependents:Array<DeletePreviewIssue>;
	final connectedIssues:Array<DeletePreviewIssue>;
}

/** Result of rewriting deleted issue references inside one text field. */
typedef DeletedRefRewrite = {
	final changed:Bool;
	final text:String;
}

/**
	Renders the `bd delete --help` page, matching `bd-upstream delete --help`
	byte-for-byte (`cmd/bd/delete.go:19-52`, `:491-497`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function deleteHelp(globalFlags:String):String {
	return [
		"Delete one or more issues and clean up all references to them.",
		"This command will:",
		"1. Remove all dependency links (any type, both directions) involving the issues",
		"2. Update text references to \"[deleted:ID]\" in directly connected issues",
		"3. Permanently delete the issues from the database",
		"",
		"This is a destructive operation that cannot be undone. Use with caution.",
		"",
		"BATCH DELETION:",
		"Delete multiple issues at once:",
		"  bd delete bd-1 bd-2 bd-3 --force",
		"",
		"Delete from file (one ID per line):",
		"  bd delete --from-file deletions.txt --force",
		"",
		"Preview before deleting:",
		"  bd delete --from-file deletions.txt --dry-run",
		"",
		"DEPENDENCY HANDLING (the same on a local database and against a team server):",
		"Default: Fails if any issue has dependents not in deletion set",
		"  bd delete bd-1 bd-2",
		"",
		"Cascade: Recursively delete all dependents",
		"  bd delete bd-1 --cascade --force",
		"",
		"Force: Delete and orphan dependents",
		"  bd delete bd-1 --force",
		"",
		"Usage:",
		"  bd delete <issue-id> [issue-id...] [flags]",
		"",
		"Flags:",
		"      --cascade            Recursively delete all dependent issues",
		"      --dry-run            Preview what would be deleted without making changes",
		"  -f, --force              Actually delete (without this flag, shows preview)",
		"      --from-file string   Read issue IDs from file (one per line)",
		"  -h, --help               help for delete",
		"",
		globalFlags
	].join("\n");
}

/**
	Parses issue IDs from `--from-file` text (one ID per line), trimming
	whitespace and skipping blank lines and `#`-prefixed comments
	(`cmd/bd/delete.go:readIssueIDsFromFile`).

	@param content Raw text contents of the file.
	@return Ordered list of non-empty, non-comment issue IDs.
**/
function parseIssueIdsFromText(content:String):Array<String> {
	final ids = new Array<String>();
	final lines = content.split("\n");
	for (raw in lines) {
		final line = goTrimSpace(raw);
		if (line == "" || StringTools.startsWith(line, "#"))
			continue;
		ids.push(line);
	}
	return ids;
}

/**
	Deduplicates strings while preserving first-seen order (`cmd/bd/delete.go:uniqueStrings`).

	@param values Raw string list.
	@return Deduplicated string list in first-mention order.
**/
function uniqueStrings(values:Array<String>):Array<String> {
	final seen = new Map<String, Bool>();
	final out = new Array<String>();
	for (value in values) {
		if (!seen.exists(value)) {
			seen.set(value, true);
			out.push(value);
		}
	}
	return out;
}

/**
	Reports whether ASCII character code `c` belongs to `[A-Za-z0-9_-]`, matching
	the word-character class in upstream `issueops.DeletedReferencePattern`.

	@param code Character code to test.
	@return `true` when `code` is an ASCII letter, digit, underscore, or hyphen.
**/
function isReferenceWordChar(code:Int):Bool {
	return (code >= "A".code && code <= "Z".code)
		|| (code >= "a".code && code <= "z".code)
		|| (code >= "0".code && code <= "9".code)
		|| code == "_".code
		|| code == "-".code;
}

/**
	Reports whether `text` contains at least one ASCII word-boundary occurrence
	of `id`, matching upstream `DeletedReferencePattern(id).MatchString(text)`
	(`internal/storage/issueops/delete_role.go:360-366`).

	@param text Field text to inspect.
	@param id Deleted issue ID to search for.
	@return `true` if `id` appears at ASCII word boundaries.
**/
function matchesDeletedReference(text:String, id:String):Bool {
	if (text == "" || id == "")
		return false;
	var from = 0;
	while (from <= text.length - id.length) {
		final idx = text.indexOf(id, from);
		if (idx < 0)
			return false;
		final leftOk = idx == 0 || !isReferenceWordChar(text.charCodeAt(idx - 1));
		final after = idx + id.length;
		final rightOk = after == text.length || !isReferenceWordChar(text.charCodeAt(after));
		if (leftOk && rightOk)
			return true;
		from = idx + 1;
	}
	return false;
}

/**
	Rewrites word-boundary occurrences of `id` in `text` to `[deleted:<id>]`
	with exact leftmost-first non-overlapping boundary semantics matching Go's
	`DeletedReferencePattern(id).ReplaceAllString(text, "$1[deleted:"+id+"]$3")`
	(`internal/storage/issueops/delete_role.go:338-347`).

	@param text Original field text.
	@param id Deleted issue ID.
	@return `{changed, text}` with rewritten string and whether any replacement occurred.
**/
function rewriteDeletedReference(text:String, id:String):DeletedRefRewrite {
	if (text == "" || id == "")
		return {changed: false, text: text};
	final out = new StringBuf();
	var cursor = 0;
	var searchFrom = 0;
	var changed = false;
	while (searchFrom <= text.length - id.length) {
		final idx = text.indexOf(id, searchFrom);
		if (idx < 0)
			break;
		final atStart = idx == 0 && cursor == 0;
		final hasLeftSep = idx > cursor && !isReferenceWordChar(text.charCodeAt(idx - 1));
		final after = idx + id.length;
		final atEnd = after == text.length;
		final hasRightSep = !atEnd && !isReferenceWordChar(text.charCodeAt(after));
		if ((atStart || hasLeftSep) && (atEnd || hasRightSep)) {
			final matchStart = atStart ? 0 : idx - 1;
			final matchEnd = atEnd ? after : after + 1;
			if (matchStart > cursor)
				out.add(text.substring(cursor, matchStart));
			if (hasLeftSep)
				out.add(text.charAt(idx - 1));
			out.add('[deleted:$id]');
			if (hasRightSep)
				out.add(text.charAt(after));
			cursor = matchEnd;
			searchFrom = matchEnd;
			changed = true;
		} else {
			searchFrom = idx + 1;
		}
	}
	if (!changed)
		return {changed: false, text: text};
	if (cursor < text.length)
		out.add(text.substring(cursor));
	return {changed: true, text: out.toString()};
}

/**
	Computes the transitive closure of issues depending on `seedIds` via BFS
	capped at `maxResults`, mirroring upstream `issueops.FindAllDependentsInTx`
	(`internal/storage/issueops/delete.go:404-456`).

	@param seedIds Initial issue IDs to delete.
	@param loadDependents Callback returning direct dependent IDs for one batch.
	@param maxResults Safety cap (defaults to `MAX_CASCADE_RESULTS`).
	@return Sorted ascending deletion closure or the exact cap-exceeded failure.
**/
function expandCascadeClosure(seedIds:Array<String>, loadDependents:Array<String>->StoreResult<Array<String>>,
		maxResults:Int = 10000):StoreResult<Array<String>> {
	final result = new Map<String, Bool>();
	var count = 0;
	final queue = new Array<String>();
	for (id in seedIds) {
		if (!result.exists(id)) {
			result.set(id, true);
			count++;
		}
		queue.push(id);
	}
	final batchSize = 50;
	var head = 0;
	while (head < queue.length) {
		if (count > maxResults)
			return Failure('cascade traversal discovered over $maxResults issues; aborting to prevent runaway deletion');
		final end = head + batchSize < queue.length ? head + batchSize : queue.length;
		final batch = queue.slice(head, end);
		head = end;
		final deps = switch loadDependents(batch) {
			case Failure(message): return Failure(message);
			case Success(found): found;
		};
		for (depId in deps) {
			if (!result.exists(depId)) {
				result.set(depId, true);
				count++;
				queue.push(depId);
			}
		}
	}
	final sorted = [for (id in result.keys()) id];
	sorted.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
	return Success(sorted);
}

/**
	Renders the single-issue `bd delete <id> --force --json` payload
	(`cmd/bd/delete.go:174-178`).

	Keys are sorted in Go map alphabetical order (`deleted`,
	`dependencies_removed`, `references_updated`, `schema_version`) and are
	compatible with `writeRenderedJsonStdout` / `BD_JSON_ENVELOPE=1`.

	@param issueId Resolved deleted issue ID.
	@param result Deletion counts returned by `SqlDeleteWriter`.
	@return Indented JSON object ending with a newline.
**/
function renderSingleDeleteJson(issueId:String, result:DeleteTxResult):String {
	return [
		"{",
		'  "deleted": ${Json.stringify(issueId)},',
		'  "dependencies_removed": ${result.dependencies},',
		'  "references_updated": ${result.referencesUpdated},',
		'  "schema_version": 1',
		"}"
	].join("\n") + "\n";
}

/**
	Renders the batch/cascade `bd delete ... --force --json` payload
	(`cmd/bd/delete.go:372-380`).

	Keys follow Go map alphabetical order (`deleted`, `deleted_count`,
	`dependencies_removed`, `events_removed`, `labels_removed`,
	`orphaned_issues`, `references_updated`, `schema_version`). Empty
	`orphaned_issues` prints `null`, matching Go's `nil` slice from
	`workapi.SortedDeleteIDs`.

	@param resolvedIds Resolved request IDs in command order.
	@param result Deletion counts and orphaned IDs.
	@return Indented JSON object ending with a newline.
**/
function renderBatchDeleteJson(resolvedIds:Array<String>, result:DeleteTxResult):String {
	final lines = ["{"];
	lines.push(renderJsonStringListField("deleted", resolvedIds, ","));
	lines.push('  "deleted_count": ${result.deleted},');
	lines.push('  "dependencies_removed": ${result.dependencies},');
	lines.push('  "events_removed": ${result.events},');
	lines.push('  "labels_removed": ${result.labels},');
	if (result.orphaned.length == 0)
		lines.push('  "orphaned_issues": null,');
	else
		lines.push(renderJsonStringListField("orphaned_issues", result.orphaned, ","));
	lines.push('  "references_updated": ${result.referencesUpdated},');
	lines.push('  "schema_version": 1');
	lines.push("}");
	return lines.join("\n") + "\n";
}

/**
	Renders the preview `bd delete ... --json` payload for both single-ID and
	batch/cascade previews (`cmd/bd/delete.go:outputDeletionPreview`).

	Keys follow Go map alphabetical order (`cascade`, `dry_run`, optional
	`error`, `issue_ids`, `preview`, `schema_version`, and when `result != null`,
	`would_delete`, `would_orphan`, `would_remove_dependencies`,
	`would_remove_events`, `would_remove_labels`).

	@param issueIds Resolved target issue IDs.
	@param cascade Whether `--cascade` was passed.
	@param dryRun Whether `--dry-run` was explicitly passed.
	@param result Dry-run counts, or `null` when refused before counting.
	@param depError Refusal error message, or `null` when allowed.
	@return Indented JSON object ending with a newline.
**/
function renderDeletePreviewJson(issueIds:Array<String>, cascade:Bool, dryRun:Bool, result:Null<DeleteTxResult>, depError:Null<String>):String {
	final entries = new Array<String>();
	entries.push('  "cascade": ${cascade ? "true" : "false"}');
	entries.push('  "dry_run": ${dryRun ? "true" : "false"}');
	if (depError != null)
		entries.push('  "error": ${Json.stringify(depError)}');
	entries.push(renderJsonStringListField("issue_ids", issueIds, ""));
	entries.push('  "preview": true');
	entries.push('  "schema_version": 1');
	if (result != null) {
		entries.push('  "would_delete": ${result.deleted}');
		entries.push('  "would_orphan": ${result.orphaned.length}');
		entries.push('  "would_remove_dependencies": ${result.dependencies}');
		entries.push('  "would_remove_events": ${result.events}');
		entries.push('  "would_remove_labels": ${result.labels}');
	}
	return "{\n" + entries.join(",\n") + "\n}\n";
}

/**
	Renders upstream `outputJSONError(err, code)` written to stderr
	(`cmd/bd/output.go:114-135`), respecting `BD_JSON_ENVELOPE=1` and Go's
	HTML escaping (`&`, `<`, `>`).

	@param message Error message text.
	@param code Optional machine error code (empty omits `"code"`).
	@param envelope Whether `BD_JSON_ENVELOPE=1` is active.
	@return Indented JSON error object ending with a newline.
**/
function renderDeleteJsonStderrError(message:String, code:String, envelope:Bool):String {
	final raw = if (envelope) {
		final inner = new Array<String>();
		if (code != "")
			inner.push('    "code": ${Json.stringify(code)}');
		inner.push('    "error": ${Json.stringify(message)}');
		'{\n  "data": {\n${inner.join(",\n")}\n  },\n  "schema_version": 1\n}\n';
	} else {
		final fields = new Array<String>();
		if (code != "")
			fields.push('  "code": ${Json.stringify(code)}');
		fields.push('  "error": ${Json.stringify(message)}');
		fields.push('  "schema_version": 1');
		'{\n${fields.join(",\n")}\n}\n';
	};
	return escapeDeleteJsonHtml(raw);
}

/**
	Renders the human confirmation for a single live `bd delete <id> --force`
	(`cmd/bd/delete.go:182-184`).

	@param issueId Resolved deleted issue ID.
	@param result Deletion counts.
	@param styles Active terminal style set.
	@return Multi-line human confirmation ending with a newline.
**/
function renderSingleDeleteHuman(issueId:String, result:DeleteTxResult, styles:TerminalStyles):String {
	return [
		'${styles.renderPass("✓")} Deleted $issueId',
		'  Removed ${result.dependencies} dependency link(s)',
		'  Updated text references in ${result.referencesUpdated} issue(s)'
	].join("\n") + "\n";
}

/**
	Renders the human confirmation for a batch or cascade live delete
	(`cmd/bd/delete.go:384-392`).

	@param result Deletion counts and orphaned IDs.
	@param styles Active terminal style set.
	@return Multi-line human confirmation ending with a newline.
**/
function renderBatchDeleteHuman(result:DeleteTxResult, styles:TerminalStyles):String {
	final lines = [
		'${styles.renderPass("✓")} Deleted ${result.deleted} issue(s)',
		'  Removed ${result.dependencies} dependency link(s)',
		'  Removed ${result.labels} label(s)',
		'  Removed ${result.events} event(s)',
		'  Updated text references in ${result.referencesUpdated} issue(s)'
	];
	if (result.orphaned.length > 0)
		lines.push('  ${styles.renderWarn("⚠")} Orphaned ${result.orphaned.length} issue(s): ${result.orphaned.join(", ")}');
	return lines.join("\n") + "\n";
}

/**
	Renders the human single-issue delete preview (`cmd/bd/delete.go:renderSingleDeletePreview`).

	@param issueId Resolved issue ID.
	@param preview Connected edges and neighbor rows.
	@param dryRun Whether `--dry-run` was explicitly passed.
	@param result Dry-run counts.
	@param styles Active terminal style set.
	@return Multi-line human preview ending with a newline.
**/
function renderSingleDeletePreviewHuman(issueId:String, preview:SingleDeletePreviewData, dryRun:Bool, result:DeleteTxResult, styles:TerminalStyles):String {
	final buf = new StringBuf();
	buf.add('\n${styles.renderFail("⚠️  DELETE PREVIEW")}\n');
	buf.add('\nIssue to delete:\n');
	buf.add('  $issueId: ${preview.issue.title}\n');
	final totalDeps = preview.depRecords.length + preview.dependents.length;
	if (totalDeps > 0) {
		buf.add('\nDependency links to remove: $totalDeps\n');
		for (dep in preview.depRecords)
			buf.add('  ${dep.issueId} → ${dep.dependsOnId} (${dep.depType})\n');
		for (dependent in preview.dependents)
			buf.add('  ${dependent.id} → $issueId (inbound)\n');
	}
	if (preview.connectedIssues.length > 0) {
		buf.add('\nConnected issues where text references will be updated:\n');
		var issuesWithRefs = 0;
		for (conn in preview.connectedIssues) {
			final hasRefs = matchesDeletedReference(conn.description, issueId)
				|| (conn.notes != "" && matchesDeletedReference(conn.notes, issueId))
				|| (conn.design != "" && matchesDeletedReference(conn.design, issueId))
				|| (conn.acceptanceCriteria != "" && matchesDeletedReference(conn.acceptanceCriteria, issueId));
			if (hasRefs) {
				buf.add('  ${conn.id}: ${conn.title}\n');
				issuesWithRefs++;
			}
		}
		if (issuesWithRefs == 0)
			buf.add('  (none have text references)\n');
	}
	if (dryRun) {
		buf.add('\nWould delete: ${result.deleted} issues\n');
		buf.add('Would remove: ${result.dependencies} dependencies, ${result.labels} labels, ${result.events} events\n');
		if (result.orphaned.length > 0)
			buf.add('Would orphan: ${result.orphaned.length} issues\n');
		buf.add('\n(Dry-run mode - no changes made)\n');
	} else {
		buf.add('\n${styles.renderWarn("This operation cannot be undone!")}\n');
		buf.add('To proceed, run: ${styles.renderWarn('bd delete $issueId --force')}\n\n');
	}
	return buf.toString();
}

/**
	Renders the human batch/cascade/refusal delete preview
	(`cmd/bd/delete.go:outputDeletionPreview` + `:349-358`).

	@param issueIds Resolved target IDs in request order.
	@param titlesById Map of resolved ID -> title.
	@param cascade Whether `--cascade` was passed.
	@param dryRun Whether `--dry-run` was explicitly passed.
	@param result Dry-run counts, or `null` when refused before counting.
	@param depError Refusal error message, or `null` when allowed.
	@param includeConfirmationHint Whether to append the `--force` proceed prompt (batch non-dry-run success only).
	@param styles Active terminal style set.
	@return Multi-line human preview ending with a newline.
**/
function renderBatchDeletePreviewHuman(issueIds:Array<String>, titlesById:Map<String, String>, cascade:Bool, dryRun:Bool, result:Null<DeleteTxResult>,
		depError:Null<String>, includeConfirmationHint:Bool, styles:TerminalStyles):String {
	final buf = new StringBuf();
	buf.add('\n${styles.renderFail("⚠️  DELETE PREVIEW")}\n');
	buf.add('\nIssues to delete (${issueIds.length}):\n');
	for (id in issueIds) {
		final title = titlesById.get(id);
		if (title != null)
			buf.add('  $id: $title\n');
	}
	if (cascade)
		buf.add('\n${styles.renderWarn("⚠")} Cascade mode enabled - will also delete all dependent issues\n');
	if (depError != null)
		buf.add('\n${styles.renderFail(depError)}\n');
	if (result != null) {
		buf.add('\nWould delete: ${result.deleted} issues\n');
		buf.add('Would remove: ${result.dependencies} dependencies, ${result.labels} labels, ${result.events} events\n');
		if (result.orphaned.length > 0)
			buf.add('Would orphan: ${result.orphaned.length} issues\n');
		if (dryRun)
			buf.add('\n(Dry-run mode - no changes made)\n');
	}
	if (includeConfirmationHint && !dryRun && depError == null) {
		buf.add('\n${styles.renderWarn("This operation cannot be undone!")}\n');
		if (cascade)
			buf.add('To proceed with cascade deletion, run: ${styles.renderWarn('bd delete ${issueIds.join(" ")} --cascade --force')}\n');
		else
			buf.add('To proceed, run: ${styles.renderWarn('bd delete ${issueIds.join(" ")} --force')}\n');
	}
	return buf.toString();
}

private function renderJsonStringListField(key:String, values:Array<String>, trailingComma:String):String {
	if (values.length == 0)
		return '  "$key": []$trailingComma';
	final lines = ['  "$key": ['];
	for (i in 0...values.length) {
		final suffix = i == values.length - 1 ? "" : ",";
		lines.push('    ${Json.stringify(values[i])}$suffix');
	}
	lines.push('  ]$trailingComma');
	return lines.join("\n");
}

private function escapeDeleteJsonHtml(text:String):String {
	var escaped = StringTools.replace(text, "&", "\\u0026");
	escaped = StringTools.replace(escaped, "<", "\\u003c");
	escaped = StringTools.replace(escaped, ">", "\\u003e");
	return escaped;
}
