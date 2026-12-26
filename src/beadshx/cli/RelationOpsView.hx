package beadshx.cli;

import haxe.Json;

/** Maximum length of a dependency type (`internal/types/types.go:MaxDependencyTypeLen`). */
final LINK_MAX_DEP_TYPE_LEN = 32;

/** Server-mode write refusal for `bd duplicate` (ADR 0009). */
final DUPLICATE_ROUTE_UNAVAILABLE = "duplicate is not available yet for server-mode workspaces in this build";

/** Server-mode write refusal for `bd supersede` (ADR 0009). */
final SUPERSEDE_ROUTE_UNAVAILABLE = "supersede is not available yet for server-mode workspaces in this build";

/** Server-mode and proxied write refusal for `bd link` (ADR 0009). */
final LINK_ROUTE_UNAVAILABLE = "link is not available yet for server-mode or proxied workspaces in this build";

/**
	Renders the `bd duplicate --help` page, matching `bd-upstream duplicate --help`
	byte-for-byte (`cmd/bd/duplicate.go:13-26`, `:49-52`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function duplicateHelp(globalFlags:String):String {
	return [
		"Mark an issue as a duplicate of a canonical issue.",
		"",
		"The duplicate issue is automatically closed with a reference to the canonical.",
		"This is essential for large issue databases with many similar reports.",
		"",
		"Examples:",
		"  bd duplicate bd-abc --of bd-xyz    # Mark bd-abc as duplicate of bd-xyz",
		"",
		"Usage:",
		"  bd duplicate <id> --of <canonical> [flags]",
		"",
		"Flags:",
		"  -h, --help        help for duplicate",
		"      --of string   Canonical issue ID (required)",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd supersede --help` page, matching `bd-upstream supersede --help`
	byte-for-byte (`cmd/bd/duplicate.go:28-41`, `:54-57`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function supersedeHelp(globalFlags:String):String {
	return [
		"Mark an issue as superseded by a newer version.",
		"",
		"The superseded issue is automatically closed with a reference to the replacement.",
		"Useful for design docs, specs, and evolving artifacts.",
		"",
		"Examples:",
		"  bd supersede bd-old --with bd-new    # Mark bd-old as superseded by bd-new",
		"",
		"Usage:",
		"  bd supersede <id> --with <new> [flags]",
		"",
		"Flags:",
		"  -h, --help          help for supersede",
		"      --with string   Replacement issue ID (required)",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd link --help` page, matching `bd-upstream link --help`
	byte-for-byte (`cmd/bd/link.go:13-28`, `:109-112`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function linkHelp(globalFlags:String):String {
	return [
		"Link two issues with a dependency.",
		"",
		"Shorthand for 'bd dep add <id1> <id2>'. By default creates a \"blocks\"",
		"dependency (id2 blocks id1). Use --type to specify a different relationship.",
		"",
		"Examples:",
		"  bd link bd-123 bd-456                    # bd-456 blocks bd-123",
		"  bd link bd-123 bd-456 --type related     # bd-123 related to bd-456",
		"  bd link bd-123 bd-456 --type parent-child",
		"",
		"Usage:",
		"  bd link <id1> <id2> [flags]",
		"",
		"Flags:",
		"  -h, --help          help for link",
		"  -t, --type string   Dependency type (blocks|tracks|related|parent-child|discovered-from) (default \"blocks\")",
		"",
		globalFlags
	].join("\n");
}

/**
	Validates `depType` for `bd link` (`types.DependencyType.IsValid`: non-empty
	and at most 32 bytes/chars, matching `cmd/bd/link.go:70-72`).

	@param depType Raw `--type` flag value.
	@return `null` when valid, or the exact upstream error string.
**/
function validateLinkDepType(depType:String, quote:String->String):Null<String> {
	if (depType != "" && depType.length <= LINK_MAX_DEP_TYPE_LEN)
		return null;
	return 'invalid dependency type ${quote(depType)}: must be non-empty and at most $LINK_MAX_DEP_TYPE_LEN characters';
}

/**
	Renders `outputJSON` for `bd duplicate <id> --of <canonical> --json`
	(`cmd/bd/duplicate.go:119-123`).

	Keys follow Go map alphabetical order (`canonical`, `duplicate`,
	`schema_version`, `status`) and are compatible with
	`writeRenderedJsonStdout` / `BD_JSON_ENVELOPE=1`.

	@param duplicateId Resolved duplicate issue ID.
	@param canonicalId Resolved canonical issue ID.
	@return Indented JSON object ending with a newline.
**/
function renderDuplicateJson(duplicateId:String, canonicalId:String):String {
	return [
		"{",
		'  "canonical": ${Json.stringify(canonicalId)},',
		'  "duplicate": ${Json.stringify(duplicateId)},',
		'  "schema_version": 1,',
		'  "status": "closed"',
		"}"
	].join("\n") + "\n";
}

/**
	Renders human output for `bd duplicate <id> --of <canonical>`
	(`cmd/bd/duplicate.go:126`).

	@param duplicateId Resolved duplicate issue ID.
	@param canonicalId Resolved canonical issue ID.
	@param styles Active terminal style set.
	@return Confirmation line ending with a newline.
**/
function renderDuplicateHuman(duplicateId:String, canonicalId:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Marked $duplicateId as duplicate of $canonicalId (closed)\n';
}

/**
	Renders `outputJSON` for `bd supersede <id> --with <new> --json`
	(`cmd/bd/duplicate.go:189-193`).

	Keys follow Go map alphabetical order (`replacement`, `schema_version`,
	`status`, `superseded`) and are compatible with `writeRenderedJsonStdout` /
	`BD_JSON_ENVELOPE=1`.

	@param supersededId Resolved superseded issue ID.
	@param replacementId Resolved replacement issue ID.
	@return Indented JSON object ending with a newline.
**/
function renderSupersedeJson(supersededId:String, replacementId:String):String {
	return [
		"{",
		'  "replacement": ${Json.stringify(replacementId)},',
		'  "schema_version": 1,',
		'  "status": "closed",',
		'  "superseded": ${Json.stringify(supersededId)}',
		"}"
	].join("\n") + "\n";
}

/**
	Renders human output for `bd supersede <id> --with <new>`
	(`cmd/bd/duplicate.go:196`).

	@param supersededId Resolved superseded issue ID.
	@param replacementId Resolved replacement issue ID.
	@param styles Active terminal style set.
	@return Confirmation line ending with a newline.
**/
function renderSupersedeHuman(supersededId:String, replacementId:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Marked $supersededId as superseded by $replacementId (closed)\n';
}

/**
	Renders `outputJSON` for `bd link <id1> <id2> --json`
	(`cmd/bd/link.go:96-101`).

	Keys follow Go map alphabetical order (`depends_on_id`, `issue_id`,
	`schema_version`, `status`, `type`) and are compatible with
	`writeRenderedJsonStdout` / `BD_JSON_ENVELOPE=1`.

	@param issueId Resolved source issue ID (`id1`).
	@param dependsOnId Resolved target issue ID (`id2`).
	@param depType Effective dependency type.
	@return Indented JSON object ending with a newline.
**/
function renderLinkJson(issueId:String, dependsOnId:String, depType:String):String {
	return [
		"{",
		'  "depends_on_id": ${Json.stringify(dependsOnId)},',
		'  "issue_id": ${Json.stringify(issueId)},',
		'  "schema_version": 1,',
		'  "status": "added",',
		'  "type": ${Json.stringify(depType)}',
		"}"
	].join("\n") + "\n";
}

/**
	Renders human output for `bd link <id1> <id2>` (`cmd/bd/link.go:103-104`).

	@param fromId Resolved source issue ID.
	@param fromTitle Title of `fromId` (or empty if unavailable).
	@param toId Resolved target issue ID.
	@param toTitle Title of `toId` (or empty if unavailable).
	@param depType Effective dependency type.
	@param styles Active terminal style set.
	@return Confirmation line ending with a newline.
**/
function renderLinkHuman(fromId:String, fromTitle:String, toId:String, toTitle:String, depType:String, styles:TerminalStyles):String {
	final fromLabel = fromTitle == "" ? fromId : '$fromId ($fromTitle)';
	final toLabel = toTitle == "" ? toId : '$toId ($toTitle)';
	return '${styles.renderPass("✓")} Linked: $fromLabel depends on $toLabel ($depType)\n';
}

/**
	Renders the post-add cycle warning block sent to stderr when `bd link`
	detects cycles in the workspace graph (`cmd/bd/dep_cycles.go:printCycleWarnings`).

	@param cycles List of detected cycle member ID arrays.
	@param styles Active terminal style set.
	@return Warning block ending with a blank line, or `""` when `cycles` is empty.
**/
function renderCycleWarningsStderr(cycles:Array<Array<String>>, styles:TerminalStyles):String {
	if (cycles.length == 0)
		return "";
	final buf = new StringBuf();
	buf.add('\n${styles.renderWarn("⚠")} Warning: Dependency cycle detected!\n');
	buf.add("This can hide issues from the ready work list and cause confusion.\n\n");
	buf.add("Cycle path:\n");
	for (cycle in cycles) {
		for (i in 0...cycle.length) {
			if (i == 0)
				buf.add('  ${cycle[i]}');
			else
				buf.add(' → ${cycle[i]}');
		}
		if (cycle.length > 0)
			buf.add(' → ${cycle[0]}');
		buf.add("\n");
	}
	buf.add("\nRun 'bd dep cycles' for detailed analysis.\n\n");
	return buf.toString();
}
