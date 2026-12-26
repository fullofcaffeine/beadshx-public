package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import haxe.Json;

/** The four git hook names inspected by `bd admin reset` (`cmd/bd/reset.go:118`). */
final RESET_HOOK_NAMES:Array<String> = ["pre-commit", "post-merge", "pre-push", "post-checkout"];

/** Section start marker injected by Beads hook installation (`cmd/bd/hooks.go:35`). */
final HOOK_SECTION_BEGIN_PREFIX = "# --- BEGIN BEADS INTEGRATION";

/** Section end marker injected by Beads hook installation (`cmd/bd/hooks.go:36`). */
final HOOK_SECTION_END_PREFIX = "# --- END BEADS INTEGRATION";

/** Inline hook provenance marker from legacy `bd init` (`cmd/bd/hooks.go:31`). */
final INLINE_HOOK_MARKER = "# bd (beads)";

/** Versioned legacy hook header prefix (`cmd/bd/hooks.go:26`). */
final HOOK_VERSION_PREFIX = "# bd-hooks-version: ";

/** Thin shim hook header prefix (`cmd/bd/hooks.go:27`). */
final SHIM_VERSION_PREFIX = "# bd-shim ";

/**
	Hook ownership classification used by `bd admin reset` (`hookOwnership`,
	`cmd/bd/reset.go:206-220`).
**/
enum ResetHookOwnership {
	/** No Beads provenance marker; `reset` must neither remove nor mention it. */
	HookNotOurs;

	/** Beads wrote the entire hook file; `reset` removes it and restores any `.backup`. */
	HookBdOwned;

	/** User-owned hook with an injected Beads section; `reset` preserves it and reports it. */
	HookUserOwnedWithBdSection;
}

/**
	One removable or preserved item discovered by `bd admin reset` (`resetItem`,
	`cmd/bd/reset.go:105-109`).
**/
typedef ResetItem = {
	final type:String;
	final path:String;
	final description:String;
}

/** Result of stripping a Beads integration section from a git hook file. */
typedef ResetHookSectionRemoval = {
	final content:String;
	final found:Bool;
}

/** Hook classification output mapping one hook file to either removal or preservation. */
typedef ResetHookDisposition = {
	final remove:Null<ResetItem>;
	final preserve:Null<ResetItem>;
}

/**
	Renders the `bd admin` group help page, matching `bd-upstream admin --help`
	byte-for-byte (`cmd/bd/admin.go:22-35`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function adminGroupHelp(globalFlags:String):String {
	return [
		"Administrative commands for beads database maintenance.",
		"",
		"These commands are for advanced users and should be used carefully:",
		"  cleanup   Delete closed issues (issue lifecycle)",
		"  compact   Compact old closed issues to save space (storage optimization)",
		"  reset     Remove all beads data and configuration (full reset)",
		"",
		"For routine maintenance, prefer 'bd doctor --fix' which handles common repairs",
		"automatically. Use these admin commands for targeted database operations.",
		"",
		"Usage:",
		"  bd admin [command]",
		"",
		"Available Commands:",
		"  cleanup     Delete closed issues to reduce database size",
		"  compact     Compact old closed issues to save space",
		"  reset       Remove all beads data and configuration",
		"",
		"Flags:",
		"  -h, --help   help for admin",
		""
	].join("\n") + "\n" + globalFlags + "\nUse \"bd admin [command] --help\" for more information about a command.\n";
}

/**
	Renders the `bd admin reset --help` page, matching `bd-upstream admin reset --help`
	byte-for-byte (`cmd/bd/reset.go:17-40`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function adminResetHelp(globalFlags:String):String {
	return [
		"Reset beads to an uninitialized state, removing all local data.",
		"",
		"This command removes:",
		"  - The .beads directory (database, JSONL, config)",
		"  - Git hooks installed by bd",
		"  - Sync branch worktrees",
		"",
		"By default, shows what would be deleted (dry-run mode).",
		"Use --force to actually perform the reset.",
		"",
		"Examples:",
		"  bd reset              # Show what would be deleted",
		"  bd reset --force      # Actually delete everything",
		"",
		"Usage:",
		"  bd admin reset [flags]",
		"",
		"Flags:",
		"      --force   Actually perform the reset (required)",
		"  -h, --help    help for reset",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Stops a repository-scoped `bd admin reset` from deleting the user-global
	`~/.beads` directory (`refuseGlobalBeadsDir`, `cmd/bd/reset.go:185-202`).

	When `home` is empty, there is no global directory to protect. When `beadsDir`
	resolves to `<home>/.beads` AND `repoRoot` is not `home` itself, returns
	upstream's refusal naming both paths. When `repoRoot` IS `home`, `~/.beads`
	is that repository's own beads directory and the reset is allowed.

	@param beadsDir Resolved `.beads` directory that reset would delete.
	@param repoRoot Resolved git repository root.
	@param home Resolved user home directory (may be empty).
	@param joinPath Path joiner matching `filepath.Join`.
	@param pathsEqual Normalized path equality predicate matching `utils.PathsEqual`.
	@return Refusal message text, or `null` when resetting `beadsDir` is safe.
**/
function refuseGlobalBeadsDir(beadsDir:String, repoRoot:String, home:String, joinPath:(String, String) -> String,
		pathsEqual:(String, String) -> Bool):Null<String> {
	if (home == "")
		return null;
	if (!pathsEqual(beadsDir, joinPath(home, ".beads")))
		return null;
	if (pathsEqual(repoRoot, home))
		return null;
	return 'refusing to reset: this repository has no .beads of its own, so beads resolved to the '
		+ 'user-global directory\n  repository:  ${repoRoot}\n  would remove: ${beadsDir}\n'
		+ "Removing global beads state is not part of resetting a repository. "
		+ "Delete that directory yourself if you mean to.";
}

/**
	Cleans and normalizes a POSIX or Windows path purely in memory for path
	comparison tests (collapses `.`, `..`, duplicate separators, and trailing
	separators, and optionally lowercases for case-insensitive filesystems).

	@param path Raw path string to normalize.
	@param caseInsensitive Whether to fold case (macOS / Windows).
	@return Cleaned normalized path string.
**/
function normalizePathForComparisonPure(path:String, caseInsensitive:Bool):String {
	if (path == "")
		return "";
	final slash = StringTools.replace(path, "\\", "/");
	final isAbs = StringTools.startsWith(slash, "/");
	final stack = new Array<String>();
	for (segment in slash.split("/")) {
		if (segment == "" || segment == ".")
			continue;
		if (segment == "..") {
			if (stack.length > 0 && stack[stack.length - 1] != "..")
				stack.pop();
			else if (!isAbs)
				stack.push("..");
		} else {
			stack.push(segment);
		}
	}
	var cleaned = (isAbs ? "/" : "") + stack.join("/");
	if (cleaned == "")
		cleaned = isAbs ? "/" : ".";
	return caseInsensitive ? cleaned.toLowerCase() : cleaned;
}

/**
	Removes only the Beads integration section from a git hook file's content
	(`removeHookSection`, `cmd/bd/hooks.go:385-437`).

	Handles valid BEGIN...END pairs (consuming one preceding blank line when
	present), orphaned BEGIN blocks, orphaned END markers, and reversed markers.

	@param content Full UTF-8 text of a git hook file.
	@return Stripped text and whether any Beads section marker was found.
**/
function removeHookSection(content:String):ResetHookSectionRemoval {
	final beginIdx = content.indexOf(HOOK_SECTION_BEGIN_PREFIX);
	final endIdx = content.indexOf(HOOK_SECTION_END_PREFIX);

	if (beginIdx < 0 && endIdx < 0)
		return {content: content, found: false};

	if (beginIdx >= 0 && endIdx >= 0 && beginIdx < endIdx) {
		var lineStart = beginIdx > 0 ? content.substr(0, beginIdx).lastIndexOf("\n") : -1;
		lineStart = lineStart < 0 ? 0 : lineStart + 1;

		var endOfSection = endIdx + HOOK_SECTION_END_PREFIX.length;
		final restAfterPrefix = content.substr(endOfSection);
		final nlIdx = restAfterPrefix.indexOf("\n");
		if (nlIdx >= 0)
			endOfSection += nlIdx + 1;
		else
			endOfSection = content.length;

		if (lineStart >= 2 && content.charCodeAt(lineStart - 1) == "\n".code && content.charCodeAt(lineStart - 2) == "\n".code)
			lineStart--;

		return {content: content.substr(0, lineStart) + content.substr(endOfSection), found: true};
	}

	var result = content;
	if (beginIdx >= 0) {
		final idx = result.indexOf(HOOK_SECTION_BEGIN_PREFIX);
		if (idx >= 0)
			result = removeOrphanedBeginBlock(result, idx);
	}
	if (endIdx >= 0) {
		final newEndIdx = result.indexOf(HOOK_SECTION_END_PREFIX);
		if (newEndIdx >= 0)
			result = removeMarkerLine(result, newEndIdx, HOOK_SECTION_END_PREFIX);
	}
	while (StringTools.endsWith(result, "\n\n\n"))
		result = result.substr(0, result.length - 1);

	return {content: result, found: true};
}

/**
	Reports whether remaining hook content after stripping Beads' section holds
	nothing except an optional leading shebang and blank lines
	(`isOnlyShebangOrBlank`, `cmd/bd/reset.go:281-299`).

	Comments count as user content here (deliberately stricter than hook
	preservation) because `bd admin reset` deletes files without a backup when
	Beads only injected a section.

	@param content Hook text remaining after removing Beads' section.
	@return `true` only when no non-blank non-shebang lines exist.
**/
function isOnlyShebangOrBlank(content:String):Bool {
	var seenContent = false;
	for (line in content.split("\n")) {
		final trimmed = goTrimSpace(line);
		if (trimmed == "")
			continue;
		if (!seenContent && StringTools.startsWith(trimmed, "#!")) {
			seenContent = true;
			continue;
		}
		return false;
	}
	return true;
}

/**
	Classifies ownership of a git hook file from its text (`classifyResetHook`,
	`cmd/bd/reset.go:234-258`).

	Sectioned files are `HookBdOwned` only if stripping Beads' section leaves
	nothing but an optional shebang and blank lines; otherwise they are
	`HookUserOwnedWithBdSection`. Legacy inline, versioned, and thin-shim files
	are `HookBdOwned`; all other files are `HookNotOurs`.

	@param content Full UTF-8 text of the hook file.
	@return Hook ownership verdict governing whether reset deletes or preserves it.
**/
function classifyResetHookContent(content:String):ResetHookOwnership {
	if (content.indexOf(HOOK_SECTION_BEGIN_PREFIX) >= 0) {
		final stripped = removeHookSection(content).content;
		return isOnlyShebangOrBlank(stripped) ? HookBdOwned : HookUserOwnedWithBdSection;
	}
	if (content.indexOf(INLINE_HOOK_MARKER) >= 0 || content.indexOf(HOOK_VERSION_PREFIX) >= 0 || content.indexOf(SHIM_VERSION_PREFIX) >= 0)
		return HookBdOwned;
	return HookNotOurs;
}

/**
	Builds the removal or preservation record for one inspected git hook
	(`collectResetItems`, `cmd/bd/reset.go:125-140`).

	@param hookName Hook basename such as `"pre-commit"`.
	@param hookPath Full path to the hook file inside `<gitCommonDir>/hooks`.
	@param ownership Verdict returned by `classifyResetHookContent`.
	@return Struct containing either `remove`, `preserve`, or neither.
**/
function resetItemForHook(hookName:String, hookPath:String, ownership:ResetHookOwnership):ResetHookDisposition {
	return switch ownership {
		case HookBdOwned:
			{
				remove: {
					type: "hook",
					path: hookPath,
					description: 'Remove git hook: ${hookName}'
				},
				preserve: null
			};
		case HookUserOwnedWithBdSection:
			{
				remove: null,
				preserve: {
					type: "hook",
					path: hookPath,
					description: 'Keep git hook ${hookName}: it is your file with a beads section in it (remove the section with \'bd hooks uninstall\')'
				}
			};
		case HookNotOurs:
			{remove: null, preserve: null};
	};
}

/** Builds the `ResetItem` for `<gitCommonDir>/beads-worktrees` (`cmd/bd/reset.go:146-150`). */
function resetWorktreesItem(worktreesDir:String):ResetItem {
	return {
		type: "worktrees",
		path: worktreesDir,
		description: "Remove sync branch worktrees"
	};
}

/** Builds the `ResetItem` for the `.beads` directory (`cmd/bd/reset.go:154-158`). */
function resetBeadsDirItem(beadsDir:String):ResetItem {
	return {
		type: "directory",
		path: beadsDir,
		description: "Remove .beads directory (database, JSONL, config)"
	};
}

/** Renders human output when Beads is not initialized (`cmd/bd/reset.go:82-83`). */
function renderResetNotInitializedHuman():String {
	return "Beads is not initialized in this repository.\nNothing to reset.\n";
}

/** Renders `outputJSON` payload when Beads is not initialized (`cmd/bd/reset.go:77-80`). */
function renderResetNotInitializedJson():String {
	return '{\n  "message": "beads not initialized",\n  "reset": false,\n  "schema_version": 1\n}\n';
}

/** Renders `outputJSON` payload when invoked outside a git repository (`cmd/bd/reset.go:64-66`). */
function renderResetNotGitRepoJson():String {
	return '{\n  "error": "not a git repository",\n  "schema_version": 1\n}\n';
}

/**
	Renders human dry-run preview output for `bd admin reset` without `--force`
	(`showResetPreview` + `printPreservedHooks`, `cmd/bd/reset.go:313-348`).

	@param items Items that would be removed.
	@param preserved User-owned hooks with Beads sections that will be left in place.
	@param renderWarn Styling function matching `ui.RenderWarn`.
	@param renderFail Styling function matching `ui.RenderFail`.
	@param renderPass Styling function matching `ui.RenderPass`.
	@return Complete dry-run preview text ending with a newline.
**/
function renderResetPreviewHuman(items:Array<ResetItem>, preserved:Array<ResetItem>, renderWarn:String->String, renderFail:String->String,
		renderPass:String->String):String {
	final out = new StringBuf();
	out.add('${renderWarn("Reset preview (dry-run mode)")}\n\n');
	out.add("The following will be removed:\n\n");
	for (item in items) {
		out.add('  ${renderFail("•")} ${item.description}\n');
		if (item.type != "config")
			out.add('    ${item.path}\n');
	}
	appendPreservedHooksHuman(out, preserved, renderPass);
	out.add('\n${renderFail("⚠ This operation cannot be undone!")}\n\n');
	out.add('To proceed, run: ${renderWarn("bd reset --force")}\n');
	return out.toString();
}

/**
	Renders `outputJSON` payload for `bd admin reset --json` in dry-run mode
	(`cmd/bd/reset.go:302-310`).

	Keys follow Go map alphabetical order (`dry_run`, `items`, optional
	`preserved`, `schema_version`) and are compatible with `writeRenderedJsonStdout`.

	@param items Items that would be removed.
	@param preserved Preserved hooks (omitted when empty).
	@return Pretty-printed JSON document ending with a newline.
**/
function renderResetPreviewJson(items:Array<ResetItem>, preserved:Array<ResetItem>):String {
	final fields = new Array<String>();
	fields.push('  "dry_run": true');
	fields.push('  "items": ${encodeResetItemsArray(items)}');
	if (preserved.length > 0)
		fields.push('  "preserved": ${encodeResetItemsArray(preserved)}');
	fields.push('  "schema_version": 1');
	return escapeResetJsonHtml('{\n${fields.join(",\n")}\n}\n');
}

/**
	Renders human output after `bd admin reset --force` completes
	(`performReset`, `cmd/bd/reset.go:354-413`).

	@param removedLines Confirmation lines emitted while removing each item.
	@param preserved User-owned hooks with Beads sections that were left in place.
	@param errors Non-fatal deletion errors accumulated during reset.
	@param renderPass Styling function matching `ui.RenderPass`.
	@return Complete human output ending with a newline.
**/
function renderResetResultHuman(removedLines:Array<String>, preserved:Array<ResetItem>, errors:Array<String>, renderPass:String->String):String {
	final out = new StringBuf();
	for (line in removedLines)
		out.add(line);
	appendPreservedHooksHuman(out, preserved, renderPass);
	out.add("\n");
	if (errors.length > 0) {
		out.add("Completed with errors:\n");
		for (err in errors)
			out.add('  • ${err}\n');
	} else {
		out.add('${renderPass("✓")} Reset complete\n\n');
		out.add("To reinitialize beads, run: bd init\n");
	}
	return out.toString();
}

/**
	Renders `outputJSON` payload after `bd admin reset --force --json` completes
	(`performReset`, `cmd/bd/reset.go:386-398`).

	Keys follow Go map alphabetical order (optional `errors`, optional `preserved`,
	`reset`, `schema_version`, `success`) and are compatible with
	`writeRenderedJsonStdout`.

	@param preserved Preserved hooks (omitted when empty).
	@param errors Deletion error messages (omitted when empty).
	@return Pretty-printed JSON document ending with a newline.
**/
function renderResetResultJson(preserved:Array<ResetItem>, errors:Array<String>):String {
	final fields = new Array<String>();
	if (errors.length > 0)
		fields.push('  "errors": ${encodeStringArray(errors)}');
	if (preserved.length > 0)
		fields.push('  "preserved": ${encodeResetItemsArray(preserved)}');
	fields.push('  "reset": true');
	fields.push('  "schema_version": 1');
	fields.push('  "success": ${errors.length == 0 ? "true" : "false"}');
	return escapeResetJsonHtml('{\n${fields.join(",\n")}\n}\n');
}

/** Escapes HTML-sensitive characters matching Go's `encoding/json.HTMLEscape`. */
function escapeResetJsonHtml(json:String):String {
	var escaped = StringTools.replace(json, "&", "\\u0026");
	escaped = StringTools.replace(escaped, "<", "\\u003c");
	escaped = StringTools.replace(escaped, ">", "\\u003e");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2028), "\\u2028");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2029), "\\u2029");
	return escaped;
}

private function appendPreservedHooksHuman(out:StringBuf, preserved:Array<ResetItem>, renderPass:String->String):Void {
	if (preserved.length == 0)
		return;
	out.add("\nLeft in place (not installed by bd):\n\n");
	for (item in preserved) {
		out.add('  ${renderPass("•")} ${item.description}\n');
		out.add('    ${item.path}\n');
	}
}

private function encodeResetItemsArray(items:Array<ResetItem>):String {
	if (items.length == 0)
		return "[]";
	final rendered = [
		for (item in items)
			'    {\n'
			+ '      "type": ${Json.stringify(item.type)},\n'
			+ '      "path": ${Json.stringify(item.path)},\n'
			+ '      "description": ${Json.stringify(item.description)}\n'
			+ '    }'];
	return '[\n${rendered.join(",\n")}\n  ]';
}

private function encodeStringArray(values:Array<String>):String {
	if (values.length == 0)
		return "[]";
	final rendered = [for (v in values) '    ${Json.stringify(v)}'];
	return '[\n${rendered.join(",\n")}\n  ]';
}

private function removeOrphanedBeginBlock(content:String, beginIdx:Int):String {
	var lineStart = beginIdx > 0 ? content.substr(0, beginIdx).lastIndexOf("\n") : -1;
	lineStart = lineStart < 0 ? 0 : lineStart + 1;

	final afterBegin = content.substr(beginIdx);
	final lines = splitAfterNewline(afterBegin);
	var blockEnd = content.length;
	var scanned = beginIdx;
	for (index in 0...lines.length) {
		final line = lines[index];
		if (index == 0) {
			scanned += line.length;
			continue;
		}
		if (goTrimSpace(line) == "") {
			blockEnd = scanned + line.length;
			break;
		}
		if (line.indexOf(HOOK_SECTION_BEGIN_PREFIX) >= 0) {
			blockEnd = scanned;
			break;
		}
		scanned += line.length;
	}
	return content.substr(0, lineStart) + content.substr(blockEnd);
}

private function removeMarkerLine(content:String, markerIdx:Int, markerPrefix:String):String {
	var lineStart = markerIdx > 0 ? content.substr(0, markerIdx).lastIndexOf("\n") : -1;
	lineStart = lineStart < 0 ? 0 : lineStart + 1;

	var lineEnd = markerIdx + markerPrefix.length;
	final restAfterPrefix = content.substr(lineEnd);
	final nlIdx = restAfterPrefix.indexOf("\n");
	if (nlIdx >= 0)
		lineEnd += nlIdx + 1;
	else
		lineEnd = content.length;

	return content.substr(0, lineStart) + content.substr(lineEnd);
}

private function splitAfterNewline(text:String):Array<String> {
	final result = new Array<String>();
	var start = 0;
	while (start < text.length) {
		final nl = text.indexOf("\n", start);
		if (nl < 0) {
			result.push(text.substr(start));
			break;
		}
		result.push(text.substr(start, nl - start + 1));
		start = nl + 1;
	}
	return result;
}
