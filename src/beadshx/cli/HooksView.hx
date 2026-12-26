package beadshx.cli;

import beadshx.cli.CatalogViews.CatalogJson;
import beadshx.cli.CatalogViews.field;
import beadshx.cli.CatalogViews.renderCatalogJson;
import beadshx.config.ConfigDrift.HookStatus;
import beadshx.config.ConfigDrift.hookVersion;
import beadshx.store.CustomConfig.goTrimSpace;

/** Outcome of stripping the Beads integration section from a hook file (`removeHookSection`). */
typedef HookSectionRemoval = {
	final content:String;
	final found:Bool;
}

/** The five git hook names managed by `bd hooks` (`cmd/bd/hooks.go:24`, `:1874-1887`). */
final SUPPORTED_HOOK_NAMES:Array<String> = ["pre-commit", "post-merge", "pre-push", "post-checkout", "prepare-commit-msg"];

/** Current Beads version embedded in generated git hook section markers (`cmd/bd/version.go`). */
inline final HOOK_SECTION_VERSION:String = "1.2.1";

/** Prefix of the start marker for a managed hook section (`cmd/bd/hooks.go:35`). */
inline final HOOK_SECTION_BEGIN_PREFIX:String = "# --- BEGIN BEADS INTEGRATION";

/** Prefix of the end marker for a managed hook section (`cmd/bd/hooks.go:36`). */
inline final HOOK_SECTION_END_PREFIX:String = "# --- END BEADS INTEGRATION";

/** Inline hook marker emitted by legacy `bd init` hooks (`cmd/bd/hooks.go:31`). */
inline final INLINE_HOOK_MARKER:String = "# bd (beads)";

/** Default soft deadline (in seconds) for a Beads hook invocation (`cmd/bd/hooks.go:56`). */
inline final HOOK_TIMEOUT_SECONDS:Int = 300;

/** Maximum recursive cleanup passes when repairing malformed markers (`cmd/bd/hooks.go:144`). */
inline final MAX_INJECT_DEPTH:Int = 5;

/**
	Environment variable names and prefixes scrubbed from git subprocesses
	spawned inside hooks (`scrubGitHookEnv`, `cmd/bd/export_auto.go:770-781`).
**/
final GIT_HOOK_SCRUB_VARS:Array<String> = [
	"GIT_DIR",
	"GIT_WORK_TREE",
	"GIT_INDEX_FILE",
	"GIT_COMMON_DIR",
	"GIT_PREFIX",
	"GIT_OBJECT_DIRECTORY",
	"GIT_ALTERNATE_OBJECT_DIRECTORIES",
	"GIT_CEILING_DIRECTORIES",
	"GIT_DISCOVERY_ACROSS_FILESYSTEM",
	"GIT_CONFIG*"
];

/** Dolt-native URL schemes that do not receive a `git+` prefix (`internal/doltremote/remote.go`). */
private final DOLT_NATIVE_SCHEMES:Array<String> = [
	"dolthub://",
	"file://",
	"aws://",
	"gs://",
	"git+https://",
	"git+ssh://",
	"git+http://",
	"git+file://"
];

/**
	Reports whether `hookName` is one of the five git hooks supported by `bd hooks run`.

	@param hookName Hook name passed as the first positional argument to `bd hooks run`.
	@return `true` when `hookName` is in `SUPPORTED_HOOK_NAMES`, `false` otherwise.
**/
function isSupportedHookName(hookName:String):Bool {
	return SUPPORTED_HOOK_NAMES.contains(hookName);
}

/**
	Builds the full begin-marker comment line for a managed Beads hook section
	(`hookSectionBeginLine`, `cmd/bd/hooks.go:39-41`).

	@param version Beads version stamped into the marker (defaults to `"1.2.1"`).
	@return Begin marker line without a trailing newline.
**/
function hookSectionBeginLine(version:String = HOOK_SECTION_VERSION):String {
	return '${HOOK_SECTION_BEGIN_PREFIX} v${version} ---';
}

/**
	Builds the full end-marker comment line for a managed Beads hook section
	(`hookSectionEndLine`, `cmd/bd/hooks.go:44-46`).

	@param version Beads version stamped into the marker (defaults to `"1.2.1"`).
	@return End marker line without a trailing newline.
**/
function hookSectionEndLine(version:String = HOOK_SECTION_VERSION):String {
	return '${HOOK_SECTION_END_PREFIX} v${version} ---';
}

/**
	Generates the self-contained POSIX shell integration section for one git hook
	(`generateHookSection`, `cmd/bd/hooks.go:73-132`).

	The generated block checks whether `bd` is on `PATH`, enforces a soft timeout
	using GNU coreutils `timeout`/`gtimeout` or Perl `alarm` (falling back to an
	explicitly warned unbounded run), treats exit code 3 (uninitialized database)
	as a non-blocking skip, and propagates any other non-zero exit code without
	blocking user hook code placed after the section.

	@param hookName One of the five managed git hook names.
	@param version Beads version stamped into the section markers (defaults to `"1.2.1"`).
	@return Complete section text beginning with the BEGIN marker and ending with `\n`.
**/
function generateHookSection(hookName:String, version:String = HOOK_SECTION_VERSION):String {
	final timeoutStr = Std.string(HOOK_TIMEOUT_SECONDS);
	return hookSectionBeginLine(version)
		+ "\n"
		+ "# This section is managed by beads. Do not remove these markers.\n"
		+ "if command -v bd >/dev/null 2>&1; then\n"
		+ "  export BD_GIT_HOOK=1\n"
		+ "  _bd_timeout=${BEADS_HOOK_TIMEOUT:-"
		+ timeoutStr
		+ "}\n"
		+ "  case \"$_bd_timeout\" in\n"
		+ "    *[!0-9]*|'') _bd_timeout_invalid=1 ;;\n"
		+ "    *[1-9]*) _bd_timeout_invalid=0 ;;\n"
		+ "    *) _bd_timeout_invalid=1 ;;\n"
		+ "  esac\n"
		+ "  if [ \"$_bd_timeout_invalid\" -eq 1 ]; then\n"
		+ "    echo >&2 \"beads: invalid BEADS_HOOK_TIMEOUT; using "
		+ timeoutStr
		+ " seconds\"\n"
		+ "    _bd_timeout="
		+ timeoutStr
		+ "\n"
		+ "  fi\n"
		+ "  _bd_timeout_backend=none\n"
		+ "  _bd_timeout_command=\n"
		+ "  for _bd_timeout_candidate in timeout gtimeout; do\n"
		+ "    if command -v \"$_bd_timeout_candidate\" >/dev/null 2>&1; then\n"
		+ "      if _bd_timeout_version=\"$(\"$_bd_timeout_candidate\" --version 2>/dev/null)\"; then\n"
		+ "        case \"$_bd_timeout_version\" in\n"
		+ "          \"timeout (GNU coreutils) \"*) _bd_timeout_command=$_bd_timeout_candidate; break ;;\n"
		+ "        esac\n"
		+ "      fi\n"
		+ "    fi\n"
		+ "  done\n"
		+ "  if [ -n \"$_bd_timeout_command\" ]; then\n"
		+ "    _bd_timeout_backend=coreutils\n"
		+ "    if \"$_bd_timeout_command\" -- \"$_bd_timeout\" bd hooks run "
		+ hookName
		+ " \"$@\"; then\n"
		+ "      _bd_exit=0\n"
		+ "    else\n"
		+ "      _bd_exit=$?\n"
		+ "    fi\n"
		+ "  elif command -v perl >/dev/null 2>&1; then\n"
		+ "    _bd_timeout_backend=perl\n"
		+ "    if perl -e 'alarm shift; exec @ARGV' -- \"$_bd_timeout\" bd hooks run "
		+ hookName
		+ " \"$@\"; then\n"
		+ "      _bd_exit=0\n"
		+ "    else\n"
		+ "      _bd_exit=$?\n"
		+ "    fi\n"
		+ "  else\n"
		+ "    echo >&2 \"beads: hook '"
		+ hookName
		+ "' running without timeout; install coreutils or perl to enable BEADS_HOOK_TIMEOUT\"\n"
		+ "    if bd hooks run "
		+ hookName
		+ " \"$@\"; then\n"
		+ "      _bd_exit=0\n"
		+ "    else\n"
		+ "      _bd_exit=$?\n"
		+ "    fi\n"
		+ "  fi\n"
		+
		"  if { [ \"$_bd_timeout_backend\" = coreutils ] && [ \"$_bd_exit\" -eq 124 ]; } || { [ \"$_bd_timeout_backend\" = perl ] && [ \"$_bd_exit\" -eq 142 ]; }; then\n"
		+ "    echo >&2 \"beads: hook '"
		+ hookName
		+ "' timed out after ${_bd_timeout}s — continuing without beads\"\n"
		+ "    _bd_exit=0\n"
		+ "  fi\n"
		+ "  if [ \"$_bd_exit\" -eq 3 ]; then\n"
		+ "    echo >&2 \"beads: database not initialized — skipping hook '"
		+ hookName
		+ "'\"\n"
		+ "    _bd_exit=0\n"
		+ "  fi\n"
		+ "  if [ \"$_bd_exit\" -ne 0 ]; then exit \"$_bd_exit\"; fi\n"
		+ "fi\n"
		+ hookSectionEndLine(version)
		+ "\n";
}

/**
	Merges a generated Beads section into existing hook file text
	(`injectHookSection`, `cmd/bd/hooks.go:139-206`).

	- When a valid `BEGIN ... END` pair exists, replaces only the lines from the
	  BEGIN marker through the END marker (inclusive).
	- When broken markers exist (orphaned BEGIN, orphaned END, or reversed order),
	  cleans up stale markers up to `MAX_INJECT_DEPTH` passes before injecting.
	- When no markers exist and the hook terminates in an `exec` or `if ... exec ... fi`
	  block, injects above that block so the Beads section remains reachable (GH#3537).
	- Otherwise appends the section after a blank line at the end of the file.

	@param existing Existing hook file text.
	@param section Generated Beads section text (ending with `\n`).
	@return Updated hook file text.
**/
function injectHookSection(existing:String, section:String):String {
	return injectHookSectionWithDepth(existing, section, 0);
}

private function injectHookSectionWithDepth(existing:String, section:String, depth:Int):String {
	if (depth > MAX_INJECT_DEPTH) {
		var result = existing;
		if (!StringTools.endsWith(result, "\n"))
			result += "\n";
		return result + "\n" + section;
	}

	final beginIdx = existing.indexOf(HOOK_SECTION_BEGIN_PREFIX);
	final endIdx = existing.indexOf(HOOK_SECTION_END_PREFIX);

	if (beginIdx != -1 && endIdx != -1 && beginIdx < endIdx) {
		final prevNl = existing.substr(0, beginIdx).lastIndexOf("\n");
		final lineStart = prevNl == -1 ? 0 : prevNl + 1;

		var endOfEndMarker = endIdx + HOOK_SECTION_END_PREFIX.length;
		final restAfterPrefix = existing.substr(endOfEndMarker);
		final nlIdx = restAfterPrefix.indexOf("\n");
		endOfEndMarker = nlIdx != -1 ? endOfEndMarker + nlIdx + 1 : existing.length;

		return existing.substr(0, lineStart) + section + existing.substr(endOfEndMarker);
	} else if (beginIdx != -1) {
		final cleaned = removeOrphanedBeginBlock(existing, beginIdx);
		return injectHookSectionWithDepth(cleaned, section, depth + 1);
	} else if (endIdx != -1) {
		final cleaned = removeMarkerLine(existing, endIdx, HOOK_SECTION_END_PREFIX);
		return injectHookSectionWithDepth(cleaned, section, depth + 1);
	}

	final injectAt = findExecBlockInjectionPoint(existing);
	if (injectAt >= 0)
		return existing.substr(0, injectAt) + section + "\n" + existing.substr(injectAt);

	var result = existing;
	if (!StringTools.endsWith(result, "\n"))
		result += "\n";
	return result + "\n" + section;
}

/**
	Finds the character offset immediately before a trailing `exec` or
	`if/elif/else/fi` ladder containing `exec` when only harmless tail filler
	follows it (`findExecBlockInjectionPoint`, `cmd/bd/hooks.go:231-291`, GH#3537).

	Appending below a terminating `exec` makes appended hook lines unreachable
	because `exec` replaces the shell process. Returns `-1` when the hook does
	not end in an exec-terminated chain.

	@param content Existing hook file text (without Beads section markers).
	@return Zero-based offset where the Beads section should be inserted, or `-1`.
**/
function findExecBlockInjectionPoint(content:String):Int {
	var trimEnd = content.length;
	while (trimEnd > 0 && content.charCodeAt(trimEnd - 1) == "\n".code)
		trimEnd--;
	final lines = content.substr(0, trimEnd).split("\n");

	var lastExecLine = -1;
	var i = lines.length - 1;
	while (i >= 0) {
		final trimmed = goTrimSpace(lines[i]);
		if (isExecLine(trimmed)) {
			lastExecLine = i;
			break;
		}
		if (!isAllowedAfterExec(trimmed))
			return -1;
		i--;
	}
	if (lastExecLine == -1)
		return -1;

	var blockStartLine = lastExecLine;
	i = lastExecLine - 1;
	while (i >= 0) {
		final line = lines[i];
		final trimmed = goTrimSpace(line);
		if (trimmed == "" || StringTools.startsWith(trimmed, "#")) {
			i--;
			continue;
		}
		if (StringTools.startsWith(trimmed, "elif ")
			|| trimmed == "else"
			|| StringTools.startsWith(trimmed, "else ")
			|| trimmed == "then") {
			i--;
			continue;
		}
		if (line != trimmed) {
			i--;
			continue;
		}
		if (StringTools.startsWith(trimmed, "if "))
			blockStartLine = i;
		break;
	}

	var offset = 0;
	for (lineIndex in 0...blockStartLine)
		offset += lines[lineIndex].length + 1;
	return offset;
}

private function isExecLine(trimmed:String):Bool {
	return trimmed == "exec" || StringTools.startsWith(trimmed, "exec ") || StringTools.startsWith(trimmed, "exec\t");
}

private function isAllowedAfterExec(trimmed:String):Bool {
	if (trimmed == "" || StringTools.startsWith(trimmed, "#"))
		return true;
	switch trimmed {
		case "fi" | "else" | "done" | "esac" | "}" | ";;":
			return true;
		case _:
	}
	if (StringTools.startsWith(trimmed, "elif ") || StringTools.startsWith(trimmed, "else "))
		return true;
	if (StringTools.startsWith(trimmed, "exit"))
		return true;
	if (StringTools.startsWith(trimmed, "echo ") || StringTools.startsWith(trimmed, "echo\t"))
		return true;
	return false;
}

private function splitAfterNewline(text:String):Array<String> {
	final result = new Array<String>();
	var start = 0;
	while (true) {
		final nl = text.indexOf("\n", start);
		if (nl == -1) {
			result.push(text.substr(start));
			break;
		}
		result.push(text.substr(start, nl - start + 1));
		start = nl + 1;
	}
	return result;
}

private function removeOrphanedBeginBlock(content:String, beginIdx:Int):String {
	final prevNl = content.substr(0, beginIdx).lastIndexOf("\n");
	final lineStart = prevNl == -1 ? 0 : prevNl + 1;

	final afterBegin = content.substr(beginIdx);
	var blockEnd = content.length;

	final lines = splitAfterNewline(afterBegin);
	var scanned = beginIdx;
	for (i in 0...lines.length) {
		final line = lines[i];
		if (i == 0) {
			scanned += line.length;
			continue;
		}
		final trimmed = goTrimSpace(line);
		if (trimmed == "") {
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
	final prevNl = content.substr(0, markerIdx).lastIndexOf("\n");
	final lineStart = prevNl == -1 ? 0 : prevNl + 1;

	var lineEnd = markerIdx + markerPrefix.length;
	final restAfterPrefix = content.substr(lineEnd);
	final nlIdx = restAfterPrefix.indexOf("\n");
	lineEnd = nlIdx != -1 ? lineEnd + nlIdx + 1 : content.length;

	return content.substr(0, lineStart) + content.substr(lineEnd);
}

/**
	Removes only the Beads integration section from a hook file, leaving surrounding
	user logic intact (`removeHookSection`, `cmd/bd/hooks.go:385-437`).

	Handles valid `BEGIN ... END` pairs (consuming one preceding blank line when
	present) as well as broken/orphaned or reversed markers.

	@param content Full UTF-8 text of the hook file.
	@return `{content, found}` where `found` is `true` if any Beads marker was removed.
**/
function removeHookSection(content:String):HookSectionRemoval {
	final beginIdx = content.indexOf(HOOK_SECTION_BEGIN_PREFIX);
	final endIdx = content.indexOf(HOOK_SECTION_END_PREFIX);

	if (beginIdx == -1 && endIdx == -1)
		return {content: content, found: false};

	if (beginIdx != -1 && endIdx != -1 && beginIdx < endIdx) {
		final prevNl = content.substr(0, beginIdx).lastIndexOf("\n");
		var lineStart = prevNl == -1 ? 0 : prevNl + 1;

		var endOfSection = endIdx + HOOK_SECTION_END_PREFIX.length;
		final restAfterPrefix = content.substr(endOfSection);
		final nlIdx = restAfterPrefix.indexOf("\n");
		endOfSection = nlIdx != -1 ? endOfSection + nlIdx + 1 : content.length;

		if (lineStart >= 2 && content.charCodeAt(lineStart - 1) == "\n".code && content.charCodeAt(lineStart - 2) == "\n".code)
			lineStart--;

		return {content: content.substr(0, lineStart) + content.substr(endOfSection), found: true};
	}

	var result = content;
	if (beginIdx != -1) {
		final currentBegin = result.indexOf(HOOK_SECTION_BEGIN_PREFIX);
		if (currentBegin != -1)
			result = removeOrphanedBeginBlock(result, currentBegin);
	}
	if (endIdx != -1) {
		final newEndIdx = result.indexOf(HOOK_SECTION_END_PREFIX);
		if (newEndIdx != -1)
			result = removeMarkerLine(result, newEndIdx, HOOK_SECTION_END_PREFIX);
	}

	while (StringTools.endsWith(result, "\n\n\n"))
		result = result.substr(0, result.length - 1);

	return {content: result, found: true};
}

/**
	Reports whether hook content contains no executable statements — only blank
	lines, comments, or an optional `#!` shebang (`isOnlyShebangOrEmpty`,
	`cmd/bd/hooks.go:449-458`, GH#3536).

	@param content Hook text to inspect.
	@return `true` when no non-comment executable line exists.
**/
function isOnlyShebangOrEmpty(content:String):Bool {
	for (line in content.split("\n")) {
		final trimmed = goTrimSpace(line);
		if (trimmed == "" || StringTools.startsWith(trimmed, "#!") || StringTools.startsWith(trimmed, "#"))
			continue;
		return false;
	}
	return true;
}

/**
	Decides whether a preexisting hook file from a previous hooks directory should
	be preserved when installing into `.beads/hooks` or `.beads-hooks`
	(`shouldPreserveHookContent`, `cmd/bd/hooks.go:479-498`, GH#3536).

	Skips wholly Beads-managed hooks (legacy `# bd (beads)` inline hooks, or
	marker hooks whose non-Beads remainder is empty/shebang/comments), normalizes
	CRLF after stripping a Beads section, and sanitizes Husky v8/v9 helper lines
	when `fromHusky` is `true`.

	@param content Raw text of the preexisting hook file.
	@param fromHusky `true` when copying from `.husky` or `.husky/_`.
	@return Transformed hook text to write into the target directory, or `null` to skip.
**/
function shouldPreserveHookContent(content:String, fromHusky:Bool):Null<String> {
	if (content.indexOf(INLINE_HOOK_MARKER) >= 0)
		return null;
	var current = content;
	if (current.indexOf(HOOK_SECTION_BEGIN_PREFIX) >= 0) {
		final stripped = removeHookSection(current).content;
		if (isOnlyShebangOrEmpty(stripped))
			return null;
		current = StringTools.replace(stripped, "\r\n", "\n");
	}
	if (fromHusky)
		current = sanitizeHuskyHook(current);
	return current;
}

/**
	Reports whether a hooks directory path looks like a Husky hooks directory
	(`.husky` or `.husky/_`) (`isHuskyDir`, `cmd/bd/hooks.go:1181-1196`).

	@param dir Path to inspect (POSIX or Windows separators).
	@return `true` when the directory base name is `.husky` or `_` directly under `.husky`.
**/
function isHuskyDir(dir:String):Bool {
	if (dir == "")
		return false;
	final normalized = stripTrailingSeparators(StringTools.replace(dir, "\\", "/"));
	final lastSlash = normalized.lastIndexOf("/");
	final base = lastSlash >= 0 ? normalized.substr(lastSlash + 1) : normalized;
	final parentPath = lastSlash > 0 ? normalized.substr(0, lastSlash) : (lastSlash == 0 ? "/" : ".");
	final parentSlash = parentPath.lastIndexOf("/");
	final parentBase = parentSlash >= 0 ? parentPath.substr(parentSlash + 1) : parentPath;
	return isHuskyDirNames(base, parentBase);
}

/**
	Reports whether `(base, parentBase)` identifies a Husky hooks directory
	(`.husky` or `.husky/_`).

	@param base Base name of the hooks directory (`filepath.Base(dir)`).
	@param parentBase Base name of its parent directory (`filepath.Base(filepath.Dir(dir))`).
	@return `true` when the pair matches `.husky` or `.husky/_`.
**/
function isHuskyDirNames(base:String, parentBase:String):Bool {
	return base == ".husky" || (base == "_" && parentBase == ".husky");
}

/**
	Rewrites a Husky v8/v9 hook so it runs standalone without `.husky/_/husky.sh`
	or `.husky/_/h` beside `$0` (`sanitizeHuskyHook`, `cmd/bd/hooks.go:1206-1253`, GH#3132).

	Removes any line sourcing the Husky helper script and injects
	`export PATH="$PWD/node_modules/.bin:$PATH"` right after the shebang (or at
	line 1 when no shebang is present). Non-Husky hooks are returned untouched.

	@param content Hook file text.
	@return Sanitized standalone hook text, or `content` unchanged if no Husky helper is sourced.
**/
function sanitizeHuskyHook(content:String):String {
	final normalized = StringTools.replace(content, "\r\n", "\n");
	final lines = normalized.split("\n");
	final out = new Array<String>();
	var sourcedHelper = false;

	for (line in lines) {
		final trimmed = goTrimSpace(line);
		if (isHuskyHelperSourceLine(trimmed)) {
			sourcedHelper = true;
			continue;
		}
		out.push(line);
	}

	if (!sourcedHelper)
		return content;

	final result = new Array<String>();
	var injected = false;
	final pathLine = "export PATH=\"$PWD/node_modules/.bin:$PATH\"";

	for (i in 0...out.length) {
		final line = out[i];
		result.push(line);
		if (!injected && i == 0 && StringTools.startsWith(goTrimSpace(line), "#!")) {
			result.push("# Injected by beads (GH#3132): husky helper layout not mirrored into this dir.");
			result.push(pathLine);
			injected = true;
		}
	}
	if (!injected)
		result.unshift(pathLine);

	return result.join("\n");
}

/**
	Reports whether a trimmed shell line sources a Husky v8 (`_/husky.sh`) or
	Husky v9 (`dirname ... /h`) helper script (`isHuskyHelperSourceLine`,
	`cmd/bd/hooks.go:1258-1277`).

	@param line Trimmed single line from a hook script.
	@return `true` if the line sources a recognized Husky helper.
**/
function isHuskyHelperSourceLine(line:String):Bool {
	if (line == "")
		return false;
	if (!StringTools.startsWith(line, ". ") && !StringTools.startsWith(line, "source "))
		return false;
	if (line.indexOf("/_/husky.sh") >= 0 || line.indexOf("\\_\\husky.sh") >= 0)
		return true;
	if (line.indexOf("dirname") >= 0
		&& (StringTools.endsWith(line, "/h\"") || StringTools.endsWith(line, "/h'") || StringTools.endsWith(line, "/h")))
		return true;
	return false;
}

/**
	Reports whether `hooksPath` is a Beads-managed `core.hooksPath` value
	(`.beads/hooks`, `.beads-hooks`, or their absolute forms under `resolvedRepoRoot`),
	matching `doctor.IsBeadsManagedHooksPath` (`cmd/bd/doctor/git.go:724-735`).

	For absolute paths on systems with symlinked prefixes (such as `/var` ->
	`/private/var`), callers with filesystem access should pass symlink-resolved
	prefixes for `resolvedRepoRoot` and `resolvedHooksPath`.

	@param resolvedRepoRoot Main repository root (symlink-resolved when available).
	@param hooksPath Raw `core.hooksPath` string read from git config.
	@param resolvedHooksPath Optional symlink-resolved form of `hooksPath`.
	@return `true` when `hooksPath` points to this repository's `.beads/hooks` or `.beads-hooks`.
**/
function isBeadsManagedHooksPath(resolvedRepoRoot:String, hooksPath:String, ?resolvedHooksPath:String):Bool {
	if (hooksPath == ".beads/hooks" || hooksPath == ".beads-hooks")
		return true;
	if (!isAbsolutePathText(hooksPath))
		return false;
	final root = stripTrailingSeparators(resolvedRepoRoot);
	final candidate = stripTrailingSeparators(resolvedHooksPath != null ? resolvedHooksPath : hooksPath);
	final sep = root.indexOf("\\") >= 0 && root.indexOf("/") < 0 ? "\\" : "/";
	final beadsHooks = root == sep ? sep + ".beads" + sep + "hooks" : root + sep + ".beads" + sep + "hooks";
	final sharedHooks = root == sep ? sep + ".beads-hooks" : root + sep + ".beads-hooks";
	return candidate == beadsHooks || candidate == sharedHooks;
}

private function isAbsolutePathText(path:String):Bool {
	if (StringTools.startsWith(path, "/") || StringTools.startsWith(path, "\\\\"))
		return true;
	return isWindowsDrivePath(path);
}

private function stripTrailingSeparators(path:String):String {
	var trimmed = path;
	while (trimmed.length > 1 && (StringTools.endsWith(trimmed, "/") || StringTools.endsWith(trimmed, "\\")))
		trimmed = trimmed.substr(0, trimmed.length - 1);
	return trimmed;
}

/**
	Renders the help page for `bd hooks` (`bd hooks`, `bd hooks --help`, and unknown subcommands).

	Matches upstream `hooksCmd` (`cmd/bd/hooks.go:646-658`) byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function hooksGroupHelp(globalFlags:String):String {
	return [
		"Install, uninstall, or list git hooks for beads integration.",
		"",
		"The hooks provide:",
		"- pre-commit: Run chained hooks before commit",
		"- post-merge: Run chained hooks after pull/merge",
		"- pre-push: Run chained hooks before push",
		"- post-checkout: Run chained hooks after branch checkout",
		"- prepare-commit-msg: Add agent identity trailers for forensics",
		"",
		"Usage:",
		"  bd hooks [command]",
		"",
		"Available Commands:",
		"  install     Install bd git hooks",
		"  list        List installed git hooks status",
		"  run         Execute a git hook (called by thin shims)",
		"  uninstall   Uninstall bd git hooks",
		"",
		"Flags:",
		"  -h, --help   help for hooks",
		""
	].join("\n") + "\n" + globalFlags + "\nUse \"bd hooks [command] --help\" for more information about a command.\n";
}

/**
	Renders the help page for `bd hooks install` (`bd hooks install --help`).

	Matches upstream `hooksInstallCmd` (`cmd/bd/hooks.go:660-679, 1896-1900`) byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function hooksInstallHelp(globalFlags:String):String {
	return [
		"Install git hooks for beads integration.",
		"",
		"By default, hooks are installed to .git/hooks/ in the current repository.",
		"Use --beads to install to .beads/hooks/ (recommended for Dolt backend).",
		"Use --shared to install to a versioned directory (.beads-hooks/) that can be",
		"committed to git and shared with team members.",
		"",
		"Hooks use section markers to coexist with existing hooks — any user content",
		"outside the markers is preserved across installs and upgrades.",
		"",
		"Installed hooks:",
		"  - pre-commit: Run chained hooks before commit",
		"  - post-merge: Run chained hooks after pull/merge",
		"  - pre-push: Run chained hooks before push",
		"  - post-checkout: Run chained hooks after branch checkout",
		"  - prepare-commit-msg: Add agent identity trailers (for orchestrator agents)",
		"",
		"Usage:",
		"  bd hooks install [flags]",
		"",
		"Flags:",
		"      --beads    Install hooks to .beads/hooks/ (recommended for Dolt backend)",
		"      --chain    No-op, kept for compatibility (existing hook content always runs alongside the bd section)",
		"      --force    No-op, kept for compatibility (section markers always preserve non-bd content)",
		"  -h, --help     help for install",
		"      --shared   Install hooks to .beads-hooks/ (versioned) instead of .git/hooks/",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the help page for `bd hooks uninstall` (`bd hooks uninstall --help`).

	Matches upstream `hooksUninstallCmd` (`cmd/bd/hooks.go:731-736`) byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function hooksUninstallHelp(globalFlags:String):String {
	return [
		"Remove bd git hooks from .git/hooks/ directory.",
		"",
		"Usage:",
		"  bd hooks uninstall [flags]",
		"",
		"Flags:",
		"  -h, --help   help for uninstall",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the help page for `bd hooks list` (`bd hooks list --help`).

	Matches upstream `hooksListCmd` (`cmd/bd/hooks.go:763-768`) byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function hooksListHelp(globalFlags:String):String {
	return [
		"Show the status of bd git hooks (installed, outdated, missing).",
		"",
		"Usage:",
		"  bd hooks list [flags]",
		"",
		"Flags:",
		"  -h, --help   help for list",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the help page for `bd hooks run` (`bd hooks run --help`).

	Matches upstream `hooksRunCmd` (`cmd/bd/hooks.go:1840-1856`) byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function hooksRunHelp(globalFlags:String):String {
	return [
		"Execute the logic for a git hook. This command is typically called by",
		"thin shim scripts installed in .git/hooks/.",
		"",
		"Supported hooks:",
		"  - pre-commit: Run chained hooks before commit",
		"  - post-merge: Run chained hooks after pull/merge",
		"  - pre-push: Run chained hooks before push",
		"  - post-checkout: Run chained hooks after branch checkout",
		"  - prepare-commit-msg: Add agent identity trailers for forensics",
		"",
		"The thin shim keeps delegated hook logic in sync with the installed bd",
		"version. Upgrading bd updates that delegated behavior. To adopt changes to the",
		"shim's generated shell policy, refresh it with 'bd hooks install'.",
		"",
		"Usage:",
		"  bd hooks run <hook-name> [args...] [flags]",
		"",
		"Flags:",
		"  -h, --help   help for run",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders raw 2-space indented JSON for `bd hooks install --json`
	(`cmd/bd/hooks.go:698-707`).

	Keys are sorted lexicographically like Go's `json.MarshalIndent` on a map,
	with no `schema_version` and no `BD_JSON_ENVELOPE` wrapper.

	@param shared Value of the `--shared` flag.
	@param chained Value of the `--chain` flag.
	@param beadsHooks Value of the `--beads` flag.
	@return Pretty-printed JSON ending with `\n`.
**/
function renderHooksInstallJson(shared:Bool, chained:Bool, beadsHooks:Bool):String {
	return escapeHooksJsonHtml(renderCatalogJson(JsonObject([
		field("beadsHooks", JsonNumber(beadsHooks ? "true" : "false")),
		field("chained", JsonNumber(chained ? "true" : "false")),
		field("message", JsonText("Git hooks installed successfully")),
		field("shared", JsonNumber(shared ? "true" : "false")),
		field("success", JsonNumber("true"))
	])));
}

/**
	Renders human-readable confirmation text for `bd hooks install`
	(`cmd/bd/hooks.go:708-726`).

	@param shared Value of the `--shared` flag.
	@param beadsHooks Value of the `--beads` flag (takes precedence over `shared`).
	@return Multi-line status text ready for standard output.
**/
function renderHooksInstallHuman(shared:Bool, beadsHooks:Bool):String {
	final lines = new Array<String>();
	lines.push("✓ Git hooks installed successfully");
	lines.push("");
	if (beadsHooks) {
		lines.push("Hooks installed to: .beads/hooks/");
		lines.push("Git config set: core.hooksPath=.beads/hooks");
		lines.push("");
	} else if (shared) {
		lines.push("Hooks installed to: .beads-hooks/");
		lines.push("Git config set: core.hooksPath=.beads-hooks");
		lines.push("");
		lines.push("⚠️  Remember to commit .beads-hooks/ to share with your team!");
		lines.push("");
	}
	lines.push("Installed hooks:");
	for (hookName in SUPPORTED_HOOK_NAMES)
		lines.push('  - ${hookName}');
	return lines.join("\n") + "\n";
}

/**
	Renders raw 2-space indented JSON for `bd hooks uninstall --json`
	(`cmd/bd/hooks.go:749-755`).

	@return Pretty-printed JSON ending with `\n`.
**/
function renderHooksUninstallJson():String {
	return escapeHooksJsonHtml(renderCatalogJson(JsonObject([
		field("message", JsonText("Git hooks uninstalled successfully")),
		field("success", JsonNumber("true"))
	])));
}

/**
	Renders human-readable confirmation text for `bd hooks uninstall`
	(`cmd/bd/hooks.go:757`).

	@return Confirmation line ending with `\n`.
**/
function renderHooksUninstallHuman():String {
	return "✓ Git hooks uninstalled successfully\n";
}

/**
	Renders raw 2-space indented JSON for `bd hooks list --json`
	(`cmd/bd/hooks.go:501-507, 779-784`).

	Uses Go's PascalCase `HookStatus` struct keys (`Name`, `Installed`, `Version`,
	`IsShim`, `Outdated`) in declaration order, with no `schema_version` and no
	`BD_JSON_ENVELOPE` wrapper.

	@param statuses Status list for the five managed git hooks.
	@return Pretty-printed JSON ending with `\n`.
**/
function renderHooksListJson(statuses:Array<HookStatus>):String {
	final items = [
		for (status in statuses)
			JsonObject([
				field("Name", JsonText(status.name)),
				field("Installed", JsonNumber(status.installed ? "true" : "false")),
				field("Version", JsonText(status.version)),
				field("IsShim", JsonNumber(status.isShim ? "true" : "false")),
				field("Outdated", JsonNumber(status.outdated ? "true" : "false"))
			])
	];
	return escapeHooksJsonHtml(renderCatalogJson(JsonObject([field("hooks", JsonList(items))])));
}

/**
	Renders human-readable hook status lines for `bd hooks list`
	(`cmd/bd/hooks.go:786-798`).

	@param statuses Status list for the five managed git hooks.
	@param currentVersion Current Beads version printed on outdated hooks (defaults to `"1.2.1"`).
	@return Multi-line status table ending with `\n`.
**/
function renderHooksListHuman(statuses:Array<HookStatus>, currentVersion:String = HOOK_SECTION_VERSION):String {
	final lines = ["Git hooks status:"];
	for (status in statuses) {
		if (!status.installed)
			lines.push('  ✗ ${status.name}: not installed');
		else if (status.isShim)
			lines.push('  ✓ ${status.name}: installed (shim ${status.version})');
		else if (status.outdated)
			lines.push('  ⚠ ${status.name}: installed (version ${status.version}, current: ${currentVersion}) - outdated');
		else
			lines.push('  ✓ ${status.name}: installed (version ${status.version})');
	}
	return lines.join("\n") + "\n";
}

private function escapeHooksJsonHtml(json:String):String {
	final ampersands = StringTools.replace(json, "&", "\\u0026");
	final lessThan = StringTools.replace(ampersands, "<", "\\u003c");
	return StringTools.replace(lessThan, ">", "\\u003e");
}

/**
	Reports whether a git hook file's text is managed by Beads (`IsBdHook` in
	upstream `getHookVersion`, `cmd/bd/hooks.go:561-610`).

	Returns `true` when any line starts with `# --- BEGIN BEADS INTEGRATION`,
	`# bd-shim `, or `# bd-hooks-version: `, or when `# bd (beads)` appears
	anywhere in the file. Used by chained `.old` hook execution and install/uninstall
	logic to identify Beads-owned hooks.

	@param content Full UTF-8 text of the hook file.
	@return `true` if the hook is a Beads-managed shim, section, legacy, or inline hook.
**/
function isBdManagedHookContent(content:String):Bool {
	final info = hookVersion(content);
	return info != null && info.isBdHook;
}

/**
	Appends an `Executed-By: <actor>` git trailer to a commit message when needed
	(`runPrepareCommitMsgHook`, `cmd/bd/hooks.go:1769-1823`).

	Returns `null` (meaning leave the commit message file untouched) if `actor`
	is empty or if any line already starts with `Executed-By:`. Otherwise strips
	trailing newlines, carriage returns, tabs, and spaces and appends
	`\n\nExecuted-By: <actor>\n`.

	@param commitMessage Existing contents of the commit message file.
	@param actor Value of `BD_ACTOR` from the process environment.
	@return Updated commit message text, or `null` when no modification is needed.
**/
function appendExecutedByTrailer(commitMessage:String, actor:String):Null<String> {
	if (actor == "")
		return null;
	for (line in commitMessage.split("\n"))
		if (StringTools.startsWith(line, "Executed-By:"))
			return null;
	var end = commitMessage.length;
	while (end > 0) {
		final code = commitMessage.charCodeAt(end - 1);
		if (code == "\n".code || code == "\r".code || code == "\t".code || code == " ".code)
			end--;
		else
			break;
	}
	final trimmed = commitMessage.substr(0, end);
	return '${trimmed}\n\nExecuted-By: ${actor}\n';
}

/**
	Expands a leading `~`, `~/...`, or `~\...` path segment against `homeDir`
	(`internal/git/gitdir.go:135-143`).

	Paths that do not start with `~`, `~/`, or `~\` (including `~user/...`) and
	calls with an empty `homeDir` are returned unchanged.

	@param path Raw path value (for example from `git config --get core.hooksPath`).
	@param homeDir Resolved user home directory, or `""` when unavailable.
	@return Expanded path string.
**/
function expandLeadingTilde(path:String, homeDir:String):String {
	if (homeDir == "")
		return path;
	if (path == "~")
		return homeDir;
	final isSlash = StringTools.startsWith(path, "~/");
	final isBackslash = StringTools.startsWith(path, "~\\");
	if (!isSlash && !isBackslash)
		return path;
	var rest = path.substr(2);
	while (StringTools.startsWith(rest, "/") || StringTools.startsWith(rest, "\\"))
		rest = rest.substr(1);
	var base = homeDir;
	while (base.length > 1 && (StringTools.endsWith(base, "/") || StringTools.endsWith(base, "\\")))
		base = base.substr(0, base.length - 1);
	if (rest == "")
		return base;
	final sep = (isBackslash && base.indexOf("/") < 0) ? "\\" : "/";
	if (base == "/" || base == "\\")
		return base + rest;
	return base + sep + rest;
}

/**
	Filters `KEY=VALUE` environment entries for subprocesses spawned from git hooks.

	Each entry in `stripVars` matches either:
	- a wildcard prefix ending in `*` (e.g. `"GIT_CONFIG*"` or `"GIT_*"`), removing
	  any environment entry whose text starts with the prefix before `*`;
	- an explicit `KEY=` prefix; or
	- an exact variable name `KEY`, matching entries starting with `KEY=`.

	@param env Current process environment entries (`"KEY=VALUE"`).
	@param stripVars Variable names or `*`-suffixed prefixes to remove.
	@return New array containing all kept environment entries in their original order.
**/
function filterHookSubprocessEnv(env:Array<String>, stripVars:Array<String>):Array<String> {
	final filtered = new Array<String>();
	for (entry in env) {
		var drop = false;
		for (pattern in stripVars) {
			if (pattern == "")
				continue;
			final matches = if (StringTools.endsWith(pattern, "*")) {
				StringTools.startsWith(entry, pattern.substr(0, pattern.length - 1));
			} else if (StringTools.endsWith(pattern, "=")) {
				StringTools.startsWith(entry, pattern);
			} else {
				StringTools.startsWith(entry, pattern + "=");
			};
			if (matches) {
				drop = true;
				break;
			}
		}
		if (!drop)
			filtered.push(entry);
	}
	return filtered;
}

/**
	Reports whether a Go `FileMode.Perm().String()` permission string (such as
	`"-rwxr-xr-x"`) has any execute bit set (`perm & 0111 != 0`).

	@param permissions Ten-character permission text from `FileMode.perm().toString()`.
	@return `true` when owner, group, or other execute bit is `'x'`.
**/
function hasAnyExecuteBit(permissions:String):Bool {
	return permissions.length >= 10 && (permissions.charAt(3) == "x" || permissions.charAt(6) == "x" || permissions.charAt(9) == "x");
}

/**
	Converts a git remote URL to Dolt's remote URL syntax for repair hints
	(`internal/doltremote/remote.go:Normalize`).

	@param url Raw URL from `git remote get-url origin`.
	@return Dolt-compatible remote URL (e.g. `https://...` -> `git+https://...`).
**/
function normalizeRemoteUrl(url:String):String {
	for (scheme in DOLT_NATIVE_SCHEMES)
		if (StringTools.startsWith(url, scheme))
			return url;
	if (StringTools.startsWith(url, "https://") || StringTools.startsWith(url, "http://") || StringTools.startsWith(url, "ssh://"))
		return "git+" + url;
	if (isWindowsDrivePath(url))
		return "git+" + url;
	if (isScpStyleGitUrl(url)) {
		final colon = url.indexOf(":");
		return 'git+ssh://${url.substr(0, colon)}/${url.substr(colon + 1)}';
	}
	return url;
}

private function isWindowsDrivePath(url:String):Bool {
	if (url.length < 3 || url.charAt(1) != ":")
		return false;
	final first = url.charCodeAt(0);
	final isLetter = (first >= "A".code && first <= "Z".code) || (first >= "a".code && first <= "z".code);
	final third = url.charAt(2);
	return isLetter && (third == "/" || third == "\\");
}

private function isScpStyleGitUrl(url:String):Bool {
	if (StringTools.startsWith(url, "git+"))
		return false;
	final colon = url.indexOf(":");
	if (colon <= 0)
		return false;
	final hostPart = url.substr(0, colon);
	if (hostPart.indexOf("/") >= 0)
		return false;
	if (hostPart.indexOf("@") >= 0)
		return true;
	return hostPart.indexOf(".") >= 0;
}
