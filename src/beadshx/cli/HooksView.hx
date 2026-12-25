package beadshx.cli;

import beadshx.config.ConfigDrift.hookVersion;

/** The five git hook names executed by `bd hooks run` (`cmd/bd/hooks.go:24`, `:1874-1887`). */
final SUPPORTED_HOOK_NAMES:Array<String> = ["pre-commit", "post-merge", "pre-push", "post-checkout", "prepare-commit-msg"];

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

/** Global Flags block printed under `bd hooks` and `bd hooks run` help, matching upstream Cobra output. */
final HOOKS_GLOBAL_FLAGS:String = [
	"Global Flags:",
	"      --actor string              Actor name for audit trail (default: $BEADS_ACTOR, git user.name, $USER)",
	"      --cpu-profile               Generate CPU profile for performance analysis",
	"      --database string           Run against a different server database for this invocation, without changing the project's configured database (proxied-server mode only)",
	"      --db string                 Database path (default: auto-discover .beads/*.db). In proxied-server mode, a value that isn't an existing path is treated as a database name override (see --database)",
	"  -C, --directory string          Change to this directory before running the command (like git -C)",
	"      --dolt-auto-commit string   Dolt auto-commit policy (off|on|batch). 'on': commit after each write. 'batch': defer commits to bd dolt commit; uncommitted changes persist in the working set until then (a live batch-mode bd process also flushes on SIGTERM/SIGHUP). Applies to embedded and direct SQL-server modes; proxied-server routes are unaffected. Default: on. Override via config key dolt.auto-commit",
	"      --global                    Use the global shared-server database (beads_global)",
	"      --ignore-schema-skew        Proceed despite forward schema drift (some queries may fail)",
	"      --json                      Output in JSON format",
	"      --mem-profile string        Write heap profile to FILE on exit (also respects BEADS_MEM_PROFILE)",
	"      --no-color                  Disable color output (also: NO_COLOR=1 or CLICOLOR=0)",
	"  -q, --quiet                     Suppress non-essential output (errors only)",
	"      --readonly                  Read-only mode: block write operations (for worker sandboxes)",
	"      --sandbox                   Sandbox mode: disables Dolt auto-push",
	"  -v, --verbose                   Enable verbose/debug output"
].join("\n") + "\n";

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
	Reports whether a git hook file's text is managed by Beads (`IsBdHook` in
	upstream `getHookVersion`, `cmd/bd/hooks.go:561-610`).

	Returns `true` when any line starts with `# --- BEGIN BEADS INTEGRATION`,
	`# bd-shim `, or `# bd-hooks-version: `, or when `# bd (beads)` appears
	anywhere in the file. Used by chained `.old` hook execution to avoid
	recursively invoking Beads again.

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
