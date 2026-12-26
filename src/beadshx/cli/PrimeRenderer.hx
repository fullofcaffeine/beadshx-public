package beadshx.cli;

import beadshx.config.ConfigKeys.ConfigSetting;
import beadshx.relation.DependencyRead.compareUtf8;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue;
import haxe.Json;
import haxe.io.Bytes;

/** Agent git/commit authority policy profile (`internal/config/agent_profile.go`). */
enum AgentProfile {
	ProfileConservative;
	ProfileMinimal;
	ProfileTeamMaintainer;
}

/** Result of resolving `agent.profile` / `BD_AGENT_PROFILE` (`internal/config/agent_profile.go:56-70`). */
typedef AgentProfileResolution = {
	final profile:AgentProfile;
	final warning:Null<String>;
}

/** Resolved memory injection caps (`primeMemoryCaps`, `cmd/bd/prime.go:494-510`). */
typedef PrimeMemoryCaps = {
	final maxCount:Int;
	final maxChars:Int;
}

/** Pure inputs for rendering `bd prime` default CLI or MCP workflow markdown. */
typedef PrimeRenderInputs = {
	final stealthMode:Bool;
	final ephemeral:Bool;
	final noPush:Bool;
	final localOnly:Bool;
	final doltSync:Bool;
	final profile:AgentProfile;
	final isRedirected:Bool;
	final redirectTargetDir:String;
	final memories:String;
}

/** Prefix used in the Dolt `config` table for persistent memories (`internal/storage/kvkeys`). */
inline final MEMORY_CONFIG_KEY_PREFIX:String = "kv.memory.";

/** Default `BEADS_PRIME_TIMEOUT` duration in milliseconds (`10s`, `cmd/bd/prime.go:40`). */
inline final PRIME_STORE_TIMEOUT_DEFAULT_MS:Int = 10000;

/** Integration block marker checked by `primeDivergenceReminder` (`cmd/bd/prime_divergence.go:11`). */
inline final BEADS_INTEGRATION_MARKER:String = "BEGIN BEADS INTEGRATION";

/** One-line reminder appended when `AGENTS.md` and `CLAUDE.md` are independent managed files (`cmd/bd/prime_divergence.go:59`). */
inline final PRIME_DIVERGENCE_NOTE:String = "\n> **Note**: AGENTS.md and CLAUDE.md are independent files (not symlinked and not sharing an inode). Mirror substantive edits across both, or symlink one to the other.\n";

/** Host-truncation recovery directive prepended to default and memories-only prime output (`cmd/bd/prime.go:413`). */
inline final PRIME_TRUNCATION_DIRECTIVE:String = "[bd prime] If this output is truncated by your host, read the full persisted hook output before continuing; it may contain project memories and session rules not visible in the preview.\n\n";

/**
	Resolves `agent.profile` / `BD_AGENT_PROFILE` (`internal/config/agent_profile.go:56-70`).

	Empty values default silently to `ProfileConservative`. Unrecognized non-empty
	values emit upstream's warning text and fall back to `ProfileConservative`.

	@param raw Value read from layered config (`agent.profile` / `BD_AGENT_PROFILE`).
	@return `{profile, warning}` with `warning == null` when valid or unset.
**/
function resolveAgentProfile(raw:String):AgentProfileResolution {
	final normalized = goTrimSpace(raw).toLowerCase();
	if (normalized == "")
		return {profile: ProfileConservative, warning: null};
	return switch normalized {
		case "conservative": {profile: ProfileConservative, warning: null};
		case "minimal": {profile: ProfileMinimal, warning: null};
		case "team-maintainer": {profile: ProfileTeamMaintainer, warning: null};
		case _:
			{
				profile: ProfileConservative,
				warning: 'Warning: invalid agent.profile ${Json.stringify(normalized)} in config (valid: conservative, minimal, team-maintainer), using "conservative"\n'
			};
	};
}

/**
	Resolves the effective memory-injection caps (`primeMemoryCaps`, `cmd/bd/prime.go:494-510`).

	An explicitly passed flag wins over config — including an explicit `0` meaning
	"force unlimited". Negative values clamp to `0` (uncapped).

	@param flagMaxCount Value of `--max-memories`.
	@param flagMaxCountSet Whether `--max-memories` was explicitly passed on the CLI.
	@param configMaxCount Value of `prime.max-memories` from layered config.
	@param flagMaxChars Value of `--max-memory-chars`.
	@param flagMaxCharsSet Whether `--max-memory-chars` was explicitly passed on the CLI.
	@param configMaxChars Value of `prime.max-memory-chars` from layered config.
	@return Non-negative `{maxCount, maxChars}` caps (`0` = unlimited).
**/
function resolvePrimeMemoryCaps(flagMaxCount:Int, flagMaxCountSet:Bool, configMaxCount:Int, flagMaxChars:Int, flagMaxCharsSet:Bool,
		configMaxChars:Int):PrimeMemoryCaps {
	var maxCount = flagMaxCount;
	if (!flagMaxCountSet && maxCount == 0)
		maxCount = configMaxCount;
	var maxChars = flagMaxChars;
	if (!flagMaxCharsSet && maxChars == 0)
		maxChars = configMaxChars;
	if (maxCount < 0)
		maxCount = 0;
	if (maxChars < 0)
		maxChars = 0;
	return {maxCount: maxCount, maxChars: maxChars};
}

/**
	Narrows raw `config` table rows to the persistent memory plane by matching
	and stripping the exact `"kv.memory."` prefix (`memoryops.MemoriesFromConfig`,
	`internal/storage/memoryops/memories.go:67-75`).

	@param settings Key/value pairs read from the Dolt `config` table.
	@return Map from user memory key to stored memory text.
**/
function extractMemoriesFromConfig(settings:Array<ConfigSetting>):Map<String, String> {
	final memories = new Map<String, String>();
	for (entry in settings) {
		if (StringTools.startsWith(entry.key, MEMORY_CONFIG_KEY_PREFIX))
			memories.set(entry.key.substr(MEMORY_CONFIG_KEY_PREFIX.length), entry.value);
	}
	return memories;
}

/**
	Truncates `s` to at most `maxLen` UTF-8 bytes without splitting a multi-byte
	code point, appending `"..."` when `maxLen > 3` (`truncate`,
	`cmd/bd/worktree_cmd.go:2320-2342`).

	@param s UTF-8 input string.
	@param maxLen Maximum byte budget.
	@return Valid UTF-8 string whose byte length is `<= maxLen` (or `""` if `maxLen <= 0`).
**/
function truncateUtf8Bytes(s:String, maxLen:Int):String {
	if (maxLen <= 0)
		return "";
	final bytes = Bytes.ofString(s);
	if (bytes.length <= maxLen)
		return s;
	if (maxLen <= 3) {
		var cut = maxLen;
		while (cut > 0 && !isValidUtf8Prefix(bytes, cut))
			cut--;
		return bytes.sub(0, cut).toString();
	}
	var cut = maxLen - 3;
	while (cut > 0 && !isValidUtf8Prefix(bytes, cut))
		cut--;
	return bytes.sub(0, cut).toString() + "...";
}

/** Reports whether `bytes[0...length)` ends on a valid UTF-8 code-point boundary. */
private function isValidUtf8Prefix(bytes:Bytes, length:Int):Bool {
	if (length == 0)
		return true;
	var idx = 0;
	while (idx < length) {
		final b0 = bytes.get(idx);
		if (b0 < 0x80) {
			idx += 1;
		} else if ((b0 & 0xE0) == 0xC0) {
			if (idx + 2 > length)
				return false;
			final b1 = bytes.get(idx + 1);
			if ((b1 & 0xC0) != 0x80 || b0 < 0xC2)
				return false;
			idx += 2;
		} else if ((b0 & 0xF0) == 0xE0) {
			if (idx + 3 > length)
				return false;
			final b1 = bytes.get(idx + 1);
			final b2 = bytes.get(idx + 2);
			if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80)
				return false;
			if (b0 == 0xE0 && b1 < 0xA0)
				return false;
			if (b0 == 0xED && b1 >= 0xA0)
				return false;
			idx += 3;
		} else if ((b0 & 0xF8) == 0xF0) {
			if (idx + 4 > length)
				return false;
			final b1 = bytes.get(idx + 1);
			final b2 = bytes.get(idx + 2);
			final b3 = bytes.get(idx + 3);
			if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80)
				return false;
			if (b0 == 0xF0 && b1 < 0x90)
				return false;
			if (b0 > 0xF4 || (b0 == 0xF4 && b1 >= 0x90))
				return false;
			idx += 4;
		} else {
			return false;
		}
	}
	return true;
}

/**
	Renders the persistent memories section for `bd prime` with whole-memory count
	and byte-budget caps (`renderPrimeMemories`, `cmd/bd/prime.go:523-593`).

	Keys are emitted in UTF-8 byte order; at least one memory is always emitted
	when `memories` is non-empty; any elision banner precedes the entries and
	names only the cap that actually fired.

	@param memories Map of user memory key to value.
	@param compact `true` for MCP compact list formatting, `false` for full CLI headings.
	@param maxCount Entry cap (`0` = unlimited).
	@param maxChars Total UTF-8 byte budget for rendered entries (`0` = unlimited).
	@return Rendered markdown section (including leading `\n`), or `""` when empty.
**/
function renderPrimeMemories(memories:Map<String, String>, compact:Bool, maxCount:Int, maxChars:Int):String {
	final keys = [for (k in memories.keys()) k];
	if (keys.length == 0)
		return "";
	keys.sort(compareUtf8);

	final entries = new Array<String>();
	var used = 0;
	var countCapHit = false;
	var charCapHit = false;

	for (k in keys) {
		if (maxCount > 0 && entries.length >= maxCount) {
			countCapHit = true;
			break;
		}
		final rawVal = memories.get(k);
		final entry = if (compact) {
			final singleLine = StringTools.replace(rawVal, "\n", " ");
			final truncated = truncateUtf8Bytes(singleLine, 150);
			'- **${k}**: ${truncated}\n';
		} else {
			'### ${k}\n${rawVal}\n\n';
		};
		final entryBytes = Bytes.ofString(entry).length;
		if (maxChars > 0 && entries.length > 0 && used + entryBytes > maxChars) {
			charCapHit = true;
			break;
		}
		entries.push(entry);
		used += entryBytes;
	}

	final elided = keys.length - entries.length;
	final noteCount = countCapHit ? maxCount : 0;
	final noteChars = charCapHit ? maxChars : 0;

	final sb = new StringBuf();
	if (compact) {
		if (elided > 0) {
			sb.add('\n## Memories (showing ${entries.length} of ${keys.length})\n');
			sb.add('- ${elided} more not shown (${primeMemoryCapNote(noteCount, noteChars)}); browse with `bd memories <keyword>`\n');
		} else {
			sb.add("\n## Memories\n");
		}
	} else {
		if (elided > 0)
			sb.add('\n## Persistent Memories (showing ${entries.length} of ${keys.length}, alphabetical)\n\n');
		else
			sb.add('\n## Persistent Memories (${keys.length})\n\n');
		sb.add("Stored via `bd remember`. Update in place with `bd remember --key <key> \"new content\"`. Search with `bd memories <keyword>`. Remove with `bd forget <key>`.\n\n");
		if (elided > 0)
			sb.add('> ${elided} more memories are not shown here (${primeMemoryCapNote(noteCount, noteChars)}). Browse the full set with `bd memories <keyword>` or recall one with `bd remember <key>`.\n\n');
	}
	for (entry in entries)
		sb.add(entry);
	return sb.toString();
}

/** Formats the active cap label for the elision banner (`primeMemoryCapNote`, `cmd/bd/prime.go:584-593`). */
function primeMemoryCapNote(maxCount:Int, maxChars:Int):String {
	final parts = new Array<String>();
	if (maxCount > 0)
		parts.push('max-memories=${maxCount}');
	if (maxChars > 0)
		parts.push('max-memory-chars=${maxChars}');
	return "capped by " + parts.join(", ");
}

/**
	Renders the storage timeout notice injected when opening the store for memory
	injection exceeds `BEADS_PRIME_TIMEOUT` (`formatPrimeMemoryTimeout`,
	`cmd/bd/prime.go:595-604`).

	@param compact `true` for MCP compact mode, `false` for CLI mode.
	@param roundedDurationText Go `timeout.Round(time.Millisecond).String()` text (defaults to `"10s"`).
	@return Formatted markdown timeout notice.
**/
function formatPrimeMemoryTimeout(compact:Bool, roundedDurationText:String):String {
	final dur = roundedDurationText == "" ? "10s" : roundedDurationText;
	final msg = 'Skipped: timed out after ${dur} opening beads storage. Another bd process or stale storage lock may be blocking memory injection; run `bd doctor` and stop stuck bd processes before retrying.';
	if (compact)
		return "\n## Memories\n- " + msg + "\n";
	return "\n## Persistent Memories\n\n" + msg + "\n";
}

/**
	Renders the `--memories-only` output (`outputMemoriesOnlyContext`,
	`cmd/bd/prime.go:415-423`).

	@param memoriesSection Rendered memories section (from `renderPrimeMemories` or `formatPrimeMemoryTimeout`), or `""` when none exist.
	@return Complete markdown output for `--memories-only`.
**/
function renderPrimeMemoriesOnly(memoriesSection:String):String {
	if (memoriesSection != "")
		return PRIME_TRUNCATION_DIRECTIVE + memoriesSection;
	return PRIME_TRUNCATION_DIRECTIVE + "# Beads Persistent Memories\n\nNo memories stored. Use `bd remember \"insight\"` to add one.\n";
}

/**
	Renders the redirect notice prepended when `.beads/redirect` is active
	(`getRedirectNotice`, `cmd/bd/prime.go:383-396`).

	@param isRedirected Whether local `.beads` is redirected.
	@param targetDir Resolved redirect target directory.
	@param verbose `true` for CLI mode, `false` for MCP mode.
	@return Formatted redirect notice or `""` when not redirected.
**/
function renderRedirectNotice(isRedirected:Bool, targetDir:String, verbose:Bool):String {
	if (!isRedirected)
		return "";
	if (verbose)
		return '> ⚠️ **Redirected**: Local .beads → ${targetDir}\n> You share issues with other clones using this redirect.\n\n';
	return '**Note**: Beads redirected to ${targetDir} (shared with other clones)\n\n';
}

/**
	Renders the `bd dolt push`/`bd dolt pull` bullets for CLI mode when a Dolt
	sync remote is configured (`primeDoltSyncBullets`, `cmd/bd/prime.go:370-380`).

	@param doltSync Whether a Dolt sync remote (`sync.remote` / `sync.git-remote`) is configured.
	@param pushFirst Whether `push` precedes `pull`.
	@return Bullet lines ending with `\n`, or `""` when `doltSync` is `false`.
**/
function renderPrimeDoltSyncBullets(doltSync:Bool, pushFirst:Bool):String {
	if (!doltSync)
		return "";
	if (pushFirst)
		return "- `bd dolt push` - Push beads to Dolt remote\n" + "- `bd dolt pull` - Pull beads from Dolt remote\n";
	return "- `bd dolt pull` - Pull beads updates from Dolt remote\n" + "- `bd dolt push` - Push beads to Dolt remote\n";
}

/**
	Renders minimal MCP workflow context (`outputMCPContext`, `cmd/bd/prime.go:607-684`).

	@param input Pure mode, git-state, profile, redirect, and memory inputs.
	@return Complete MCP markdown output.
**/
function renderPrimeMcpContext(input:PrimeRenderInputs):String {
	var closeProtocol:String;
	var profileRule:String;
	if (input.stealthMode) {
		closeProtocol = "Before saying \"done\": bd close <completed-ids>";
		profileRule = "Git authority: no git operations in this context";
	} else if (input.localOnly) {
		if (input.profile == ProfileTeamMaintainer) {
			closeProtocol = "Before saying \"done\": bd close <completed-ids>; run checks; run git status and commit local changes as routine work (agent.profile=team-maintainer); do not push, pull, or run remote sync.";
			profileRule = "Git authority: local-only/no-remote. No git remote configured. Profile: team-maintainer active (agent.profile=team-maintainer) - local commits are routine; do not push, pull, or run remote sync. Explicit no-commit instructions still override.";
		} else {
			closeProtocol = "Before saying \"done\": bd close <completed-ids>; run checks; report git status and proposed handoff (local-only/no remote sync)";
			profileRule = "Git authority: local-only/no-remote. No git remote configured. Do not push, pull, or run remote sync. Local git operations follow active user, orchestrator, and repository authority.";
		}
	} else if (input.ephemeral) {
		closeProtocol = "Before saying \"done\": bd close <completed-ids>; run checks; report git status and proposed handoff (no push - ephemeral branch)";
		profileRule = "Profile model: conservative by default; commit only with explicit user/orchestrator authority";
	} else if (input.noPush) {
		closeProtocol = "Before saying \"done\": bd close <completed-ids>; run checks; report git status and proposed handoff (push disabled)";
		profileRule = "Profile model: conservative by default; push only with explicit user/orchestrator authority";
	} else if (input.profile == ProfileTeamMaintainer) {
		if (input.doltSync) {
			closeProtocol = "Before saying \"done\": bd close <completed-ids>; run checks; commit, bd dolt push, and git push as part of routine work (agent.profile=team-maintainer), unless current instructions say otherwise.";
		} else {
			closeProtocol = "Before saying \"done\": bd close <completed-ids>; run checks; commit and git push as part of routine work (agent.profile=team-maintainer), unless current instructions say otherwise.";
		}
		profileRule = "Profile: team-maintainer active (agent.profile=team-maintainer) - commit, sync, and push are routine; explicit no-commit/no-push instructions still override.";
	} else {
		closeProtocol = "Before saying \"done\": bd close <completed-ids>; run checks. Then follow the active profile — conservative reports handoff; team-maintainer may commit/sync/push when explicitly enabled.";
		profileRule = "Default: do not commit, push, or run dolt remote sync without explicit authority. Team-maintainer behavior is opt-in and still subordinate to user/orchestrator instructions.";
	}

	final redirectNotice = renderRedirectNotice(input.isRedirected, input.redirectTargetDir, false);
	final sb = new StringBuf();
	sb.add(PRIME_TRUNCATION_DIRECTIVE);
	sb.add("# Beads Issue Tracker Active\n\n");
	sb.add(redirectNotice);
	if (input.memories != "") {
		sb.add(input.memories);
		sb.add("\n");
	}
	sb.add("# 🚨 SESSION CLOSE PROTOCOL 🚨\n\n");
	sb.add(closeProtocol);
	sb.add("\n\n## Core Rules\n");
	sb.add("- **Default**: Use beads for ALL task tracking (`bd create`, `bd ready`, `bd close`)\n");
	sb.add("- **Prohibited**: Do NOT use TodoWrite, TaskCreate, or markdown files for task tracking\n");
	sb.add("- **Workflow**: Create beads issue BEFORE writing code, mark in_progress when starting\n");
	sb.add("- **Memory**: Use `bd remember` for persistent knowledge. Do NOT use MEMORY.md files.\n");
	sb.add("- Persistence you don't need beats lost context\n");
	sb.add("- ");
	sb.add(profileRule);
	sb.add("\n\nStart: Check `ready` tool for available work.\n");
	return sb.toString();
}

/**
	Renders full CLI workflow context (`outputCLIContext`, `cmd/bd/prime.go:687-953`).

	@param input Pure mode, git-state, profile, redirect, and memory inputs.
	@return Complete CLI markdown output.
**/
function renderPrimeCliContext(input:PrimeRenderInputs):String {
	var closeProtocol:String;
	var closeNote = "";
	var syncSection:String;
	var completingWorkflow:String;
	var gitWorkflowRule:String;
	var profileRule:String;

	if (input.stealthMode) {
		closeProtocol = "[ ] bd close <id1> <id2> ...   (close completed issues)";
		syncSection = "### Sync & Collaboration\n- `bd search <query>` - Search issues by keyword";
		completingWorkflow = "**Completing work:**\n```bash\nbd close <id1> <id2> ...    # Close all completed issues at once\n```";
		gitWorkflowRule = "Git workflow: stealth mode (no git ops)";
		profileRule = "Git authority: no git operations in this context";
	} else if (input.localOnly) {
		closeNote = "**Note:** No git remote configured. Do not push, pull, or run remote sync. Local git operations follow active user, orchestrator, and repository authority.";
		syncSection = "### Sync & Collaboration\n- `bd search <query>` - Search issues by keyword";
		if (input.profile == ProfileTeamMaintainer) {
			closeProtocol = "[ ] 1. bd close <id1> <id2> ...   (close completed issues)\n"
				+ "[ ] 2. run quality gates        (tests, linters, builds when relevant)\n"
				+ "[ ] 3. git status               (check what changed)\n"
				+ "[ ] 4. team-maintainer: commit local changes; do not push or run remote sync";
			completingWorkflow = "**Completing work:**\n```bash\n"
				+ "bd close <id1> <id2> ...    # Close all completed issues at once\n"
				+ "git status                  # Check changed files\n"
				+ "git add <files> && git commit -m \"...\"\n"
				+ "# Local-only/no-remote: do not push, pull, or run remote sync\n"
				+ "```";
			gitWorkflowRule = "Git workflow: local-only/no-remote; team-maintainer commits locally but does not push or run remote sync";
			profileRule = "Git authority: local-only/no-remote. Profile: team-maintainer active (agent.profile=team-maintainer) - local commits are routine; explicit no-commit instructions still override.";
		} else {
			closeProtocol = "[ ] 1. bd close <id1> <id2> ...   (close completed issues)\n"
				+ "[ ] 2. run quality gates        (tests, linters, builds when relevant)\n"
				+ "[ ] 3. git status               (check what changed)\n"
				+ "[ ] 4. report handoff           (local-only/no remote sync; wait for authority)";
			completingWorkflow = "**Completing work:**\n```bash\n"
				+ "bd close <id1> <id2> ...    # Close all completed issues at once\n"
				+ "git status                  # Report changed files and proposed commands\n"
				+ "# Local-only/no-remote: do not push, pull, or run remote sync\n"
				+ "```";
			gitWorkflowRule = "Git workflow: local-only/no-remote; no push, pull, or remote sync";
			profileRule = "Git authority: local-only/no-remote. Local git operations follow active user, orchestrator, and repository authority.";
		}
	} else if (input.ephemeral) {
		closeProtocol = "[ ] 1. bd close <id1> <id2> ...   (close completed issues)\n"
			+ "[ ] 2. run quality gates        (tests, linters, builds when relevant)\n"
			+ "[ ] 3. git status               (check what changed)\n"
			+ "[ ] 4. report handoff           (changed files, validation, proposed commit if authorized)";
		closeNote = "**Note:** This is an ephemeral branch (no upstream). Do not push it unless the user or orchestrator explicitly says to.";
		syncSection = "### Sync & Collaboration\n" + renderPrimeDoltSyncBullets(input.doltSync, false) + "- `bd search <query>` - Search issues by keyword";
		final doltPullStep = input.doltSync ? "bd dolt pull                # Pull latest beads from main\n" : "";
		completingWorkflow = "**Completing work:**\n```bash\n"
			+ "bd close <id1> <id2> ...    # Close all completed issues at once\n"
			+ doltPullStep
			+ "git status                  # Report changed files and proposed commit; wait for authority\n"
			+ "# Merge to main locally only when the active instructions grant that authority\n"
			+ "```";
		gitWorkflowRule = "Git workflow: conservative by default on ephemeral branches";
		profileRule = "Profile model: conservative/minimal report handoff; team-maintainer may commit only when explicitly enabled";
	} else if (input.noPush) {
		closeProtocol = "[ ] 1. bd close <id1> <id2> ...   (close completed issues)\n"
			+ "[ ] 2. run quality gates        (tests, linters, builds when relevant)\n"
			+ "[ ] 3. git status               (check what changed)\n"
			+ "[ ] 4. report handoff           (push disabled; wait for explicit authority)";
		closeNote = "**Note:** Push disabled via config. Do not push unless the user or orchestrator explicitly says to.";
		syncSection = "### Sync & Collaboration\n" + renderPrimeDoltSyncBullets(input.doltSync, true) + "- `bd search <query>` - Search issues by keyword";
		completingWorkflow = "**Completing work:**\n```bash\n"
			+ "bd close <id1> <id2> ...    # Close all completed issues at once\n"
			+ "git status                  # Report changed files and proposed commands\n"
			+ "# Do not push unless current instructions explicitly allow it\n"
			+ "```";
		gitWorkflowRule = "Git workflow: push disabled; report handoff unless explicitly authorized";
		profileRule = "Profile model: conservative/minimal report handoff; team-maintainer still respects no-push/user instructions";
	} else if (input.profile == ProfileTeamMaintainer) {
		closeProtocol = "[ ] 1. bd close <id1> <id2> ...   (close completed issues)\n"
			+ "[ ] 2. run quality gates        (tests, linters, builds when relevant)\n"
			+ "[ ] 3. git status               (check what changed)\n"
			+ "[ ] 4. team-maintainer: commit, sync, push as part of routine work (unless current instructions say otherwise)";
		closeNote = "**Policy:** agent.profile=team-maintainer is active. Commit, sync, and push as part of routine work; explicit \"do not commit\"/\"do not push\" instructions still override.";
		syncSection = "### Sync & Collaboration\n" + renderPrimeDoltSyncBullets(input.doltSync, true) + "- `bd search <query>` - Search issues by keyword";
		final doltPushStep = input.doltSync ? "bd dolt push\n" : "";
		completingWorkflow = "**Completing work:**\n```bash\n"
			+ "bd close <id1> <id2> ...    # Close all completed issues at once\n"
			+ "git status                  # Check changed files\n"
			+ "# team-maintainer: commit, sync, push are routine unless instructions forbid it\n"
			+ "git add . && git commit -m \"...\"\n"
			+ doltPushStep
			+ "git push\n"
			+ "```";
		gitWorkflowRule = "Git workflow: team-maintainer active - commit/push are routine unless explicitly restricted";
		profileRule = "Profile: team-maintainer active (agent.profile=team-maintainer) - commit, sync, and push are routine; explicit no-commit/no-push instructions still override.";
	} else {
		closeProtocol = "[ ] 1. bd close <id1> <id2> ...   (close completed issues)\n"
			+ "[ ] 2. run quality gates        (tests, linters, builds when relevant)\n"
			+ "[ ] 3. git status               (check what changed)\n"
			+ "[ ] 4. follow active profile    (conservative: report handoff; team-maintainer: commit/sync/push if enabled)";
		closeNote = "**Policy:** Conservative is the default. Commit, sync, or push only when the active user, orchestrator, or repository profile grants that authority.";
		syncSection = "### Sync & Collaboration\n" + renderPrimeDoltSyncBullets(input.doltSync, true) + "- `bd search <query>` - Search issues by keyword";
		final doltPushComment = input.doltSync ? "# bd dolt push\n" : "";
		completingWorkflow = "**Completing work:**\n```bash\n"
			+ "bd close <id1> <id2> ...    # Close all completed issues at once\n"
			+ "git status                  # Check changed files\n"
			+ "# Conservative/minimal/default: report status and proposed commands; wait for approval\n"
			+ "# Team-maintainer opt-in only, unless current instructions forbid it:\n"
			+ "# git add . && git commit -m \"...\"\n"
			+ doltPushComment
			+ "# git push\n"
			+ "```";
		gitWorkflowRule = "Git workflow: conservative by default; commit/push only with explicit user/orchestrator or team-maintainer authority";
		profileRule = "Default: do not commit, push, or run dolt remote sync without explicit authority. Team-maintainer behavior is opt-in and still subordinate to user/orchestrator instructions.";
	}

	final redirectNotice = renderRedirectNotice(input.isRedirected, input.redirectTargetDir, true);
	final sb = new StringBuf();
	sb.add(PRIME_TRUNCATION_DIRECTIVE);
	sb.add("# Beads Workflow Context\n\n");
	sb.add("> **Context Recovery**: Run `bd prime` after compaction, clear, or new session\n");
	sb.add("> Hooks auto-call this in Claude Code and Codex when a beads workspace is resolved\n\n");
	sb.add(redirectNotice);
	if (input.memories != "") {
		sb.add(input.memories);
		sb.add("\n");
	}
	sb.add("# 🚨 SESSION CLOSE PROTOCOL 🚨\n\n");
	sb.add("**CRITICAL**: Before saying \"done\" or \"complete\", you MUST run this checklist:\n\n");
	sb.add("```\n");
	sb.add(closeProtocol);
	sb.add("\n```\n\n");
	sb.add(closeNote);
	sb.add("\n\n## Core Rules\n");
	sb.add("- **Default**: Use beads for ALL task tracking (`bd create`, `bd ready`, `bd close`)\n");
	sb.add("- **Prohibited**: Do NOT use TodoWrite, TaskCreate, or markdown files for task tracking\n");
	sb.add("- **Workflow**: Create beads issue BEFORE writing code, mark in_progress when starting\n");
	sb.add("- **Memory**: Use `bd remember \"insight\"` for persistent knowledge across sessions. Do NOT use MEMORY.md files — they fragment across accounts. Search with `bd memories <keyword>`.\n");
	sb.add("- Persistence you don't need beats lost context\n");
	sb.add("- ");
	sb.add(profileRule);
	sb.add("\n- ");
	sb.add(gitWorkflowRule);
	sb.add("\n- Session management: check `bd ready` for available work\n\n");
	sb.add("## Essential Commands\n\n");
	sb.add("### Finding Work\n");
	sb.add("- `bd ready` - Show issues ready to work (no blockers)\n");
	sb.add("- `bd list --status=open` - All open issues\n");
	sb.add("- `bd list --status=in_progress` - Your active work\n");
	sb.add("- `bd show <id>` - Detailed issue view with dependencies\n\n");
	sb.add("### Creating & Updating\n");
	sb.add("- `bd create --title=\"Summary of this issue\" --description=\"Why this issue exists and what needs to be done\" --type=task|bug|feature --priority=2` - New issue\n");
	sb.add("  - Priority: 0-4 or P0-P4 (0=critical, 2=medium, 4=backlog). NOT \"high\"/\"medium\"/\"low\"\n");
	sb.add("- `bd create ... --parent=<id>` - Hierarchical child (task under epic, subtask under task; inherits parent labels)\n");
	sb.add("- `bd update <id> --claim` - Claim work\n");
	sb.add("- `bd unclaim <id>` - Release stuck issue (agent crashed)\n");
	sb.add("- `bd update <id> --assignee=username` - Assign to someone\n");
	sb.add("- `bd update <id> --if-assignee=<expected> --assignee=<new>` - Atomic reassign: applies only if the assignee still matches (--if-status=<expected> guards status; --if-assignee='' requires unassigned). Mismatch exits non-zero with nothing written — never retry blindly\n");
	sb.add("- `bd update <id> --title/--description/--notes/--design` - Update fields inline\n");
	sb.add("- `bd close <id>` - Mark complete\n");
	sb.add("- `bd close <id1> <id2> ...` - Close multiple issues at once (more efficient)\n");
	sb.add("- `bd close <id> --reason=\"explanation\"` - Close with reason\n");
	sb.add("- **Tip**: When creating multiple issues/tasks/epics, use parallel subagents for efficiency\n");
	sb.add("- **WARNING**: Do NOT use `bd edit` - it opens $EDITOR (vim/nano) which blocks agents\n\n");
	sb.add("### Dependencies & Blocking\n");
	sb.add("- `bd dep add <issue> <depends-on>` - Add dependency (issue depends on depends-on)\n");
	sb.add("- `bd blocked` - Show all blocked issues\n");
	sb.add("- `bd show <id>` - See what's blocking/blocked by this issue\n\n");
	sb.add(syncSection);
	sb.add("\n\n### Project Health\n");
	sb.add("- `bd stats` - Project statistics (open/closed/blocked counts)\n");
	sb.add("- `bd doctor` - Check for issues (sync problems, missing hooks)\n");
	sb.add("- `bd doctor --check=conventions` - Check for convention drift (lint, stale, orphans)\n\n");
	sb.add("### Quality Tools\n");
	sb.add("- `bd create --validate` - Check description has required sections\n");
	sb.add("- `bd create --acceptance=\"criteria\"` - Set acceptance criteria (checked by --validate)\n");
	sb.add("- `bd create --design=\"decisions\"` - Record design decisions\n");
	sb.add("- `bd create --notes=\"context\"` - Add supplementary notes\n");
	sb.add("- `bd config set validation.on-create warn` - Auto-validate on every create\n");
	sb.add("- `bd lint` - Check existing issues for missing sections\n\n");
	sb.add("### Lifecycle & Hygiene\n");
	sb.add("- `bd defer <id> --until=\"date\"` - Defer work to a future date\n");
	sb.add("- `bd supersede <id> --with=<new-id>` - Mark issue as superseded\n");
	sb.add("- `bd close <id> --suggest-next` - Show newly unblocked issues after closing\n");
	sb.add("- `bd stale` - Find issues with no recent activity\n");
	sb.add("- `bd orphans` - Find issues with broken dependencies\n");
	sb.add("- `bd preflight` - Pre-PR checks (lint, stale, orphans)\n");
	sb.add("- `bd human <id>` - Flag for human decision (list/respond/dismiss)\n\n");
	sb.add("### Structured Workflows\n");
	sb.add("- `bd formula list` - See available workflow templates\n");
	sb.add("- `bd mol pour <name>` - Start structured workflow from formula\n\n");
	sb.add("## Common Workflows\n\n");
	sb.add("**Starting work:**\n```bash\n");
	sb.add("bd ready           # Find available work\n");
	sb.add("bd show <id>       # Review issue details\n");
	sb.add("bd update <id> --claim  # Claim it\n");
	sb.add("```\n\n");
	sb.add(completingWorkflow);
	sb.add("\n\n**Creating dependent work:**\n```bash\n");
	sb.add("# Run bd create commands in parallel (use subagents for many items)\n");
	sb.add("bd create --title=\"Implement feature X\" --description=\"Why this issue exists and what needs to be done\" --type=feature\n");
	sb.add("bd create --title=\"Write tests for X\" --description=\"Why this issue exists and what needs to be done\" --type=task\n");
	sb.add("bd dep add beads-yyy beads-xxx  # Tests depend on Feature (Feature blocks tests)\n");
	sb.add("```\n");
	return sb.toString();
}

/**
	Renders the compact SessionStart hook JSON envelope (`outputHookJSON`,
	`cmd/bd/prime.go:263-277`), matching Go's `json.NewEncoder(w).Encode`:
	single line, HTML-escaped `<`/`>`/`&`, no `schema_version`, trailing `\n`.

	@param content Raw markdown content (may be `""`).
	@return Valid compact JSON line ending with `\n`.
**/
function renderPrimeHookJson(content:String):String {
	final encoded = escapeGoJsonHtml(Json.stringify(content));
	return '{"hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":${encoded}}}\n';
}

/**
	Inspects raw `~/.claude/settings.json` text and reports whether any key under
	`mcpServers` contains `"beads"` case-insensitively (`isMCPActive`,
	`cmd/bd/prime.go:299-317`).

	@param rawJson Contents of `~/.claude/settings.json`.
	@return `true` if a beads MCP server entry is present, `false` otherwise.
**/
private final MCP_SETTINGS_STRUCT:GoJsonStruct = {
	packageName: "main",
	name: "claudeSettings",
	fields: [{tag: "mcpServers", kind: GoObjectField("map[string]interface{}")}]
};

function isMcpActiveFromSettingsJson(rawJson:String):Bool {
	if (rawJson == "")
		return false;
	final serversRaw = switch decodeGoStruct(rawJson, MCP_SETTINGS_STRUCT) {
		case GoJsonDecoded(fields): fields.get("mcpServers");
		case GoJsonFailed(_) | GoJsonUnsupported: null;
	};
	if (serversRaw == null)
		return false;
	final validated = switch JsonValue.parse(serversRaw, "mcpServers") {
		case Success(v): v;
		case Failure(_): return false;
	};
	for (line in validated.renderHumanLines()) {
		final trimmed = StringTools.ltrim(line);
		final colonIdx = trimmed.indexOf(":");
		if (colonIdx > 0 && trimmed.substr(0, colonIdx).toLowerCase().indexOf("beads") >= 0)
			return true;
	}
	return false;
}

/**
	Pure decision rule for `primeDivergenceReminder` (`cmd/bd/prime_divergence.go:21-71`).

	Returns `PRIME_DIVERGENCE_NOTE` iff both `AGENTS.md` and `CLAUDE.md` exist as
	independent regular non-symlink files (distinct inodes) that each contain
	`BEADS_INTEGRATION_MARKER`; otherwise returns `""`.

	@param agentsExists Whether `Lstat(AGENTS.md)` succeeded.
	@param claudeExists Whether `Lstat(CLAUDE.md)` succeeded.
	@param agentsIsRegular Whether `AGENTS.md` is a regular file.
	@param claudeIsRegular Whether `CLAUDE.md` is a regular file.
	@param agentsIsSymlink Whether `AGENTS.md` has `ModeSymlink`.
	@param claudeIsSymlink Whether `CLAUDE.md` has `ModeSymlink`.
	@param sameFile Whether `os.SameFile(agentsInfo, claudeInfo)` returned `true`.
	@param agentsContent File contents of `AGENTS.md`, or `null` on read error.
	@param claudeContent File contents of `CLAUDE.md`, or `null` on read error.
	@return Reminder note or `""`.
**/
function evaluatePrimeDivergence(agentsExists:Bool, claudeExists:Bool, agentsIsRegular:Bool, claudeIsRegular:Bool, agentsIsSymlink:Bool, claudeIsSymlink:Bool,
		sameFile:Bool, agentsContent:Null<String>, claudeContent:Null<String>):String {
	if (!agentsExists || !claudeExists)
		return "";
	if (agentsIsSymlink || claudeIsSymlink)
		return "";
	if (!agentsIsRegular || !claudeIsRegular)
		return "";
	if (sameFile)
		return "";
	if (agentsContent == null || claudeContent == null)
		return "";
	if (agentsContent.indexOf(BEADS_INTEGRATION_MARKER) < 0 || claudeContent.indexOf(BEADS_INTEGRATION_MARKER) < 0)
		return "";
	return PRIME_DIVERGENCE_NOTE;
}

/**
	Parses `BEADS_PRIME_TIMEOUT` into milliseconds (`primeStoreTimeout`,
	`cmd/bd/prime.go:45-63`), supporting Go duration units (`ms`, `s`, `m`, `h`)
	as well as bare numeric seconds (e.g. `"5"` -> `5000`), falling back to
	`10000` (`10s`) on empty, zero, negative, or unparseable values.

	@param raw Raw `BEADS_PRIME_TIMEOUT` environment value.
	@return Positive timeout duration in milliseconds.
**/
function parsePrimeTimeoutMillis(raw:String):Int {
	final trimmed = goTrimSpace(raw);
	if (trimmed == "")
		return PRIME_STORE_TIMEOUT_DEFAULT_MS;
	final direct = parseSimpleGoDurationMillis(trimmed);
	if (direct != null && direct > 0)
		return direct;
	final asSeconds = parseSimpleGoDurationMillis(trimmed + "s");
	if (asSeconds != null && asSeconds > 0)
		return asSeconds;
	return PRIME_STORE_TIMEOUT_DEFAULT_MS;
}

/** Pure Go-style positive duration parser for `ns`/`us`/`µs`/`ms`/`s`/`m`/`h` sequences. */
private function parseSimpleGoDurationMillis(raw:String):Null<Int> {
	if (raw == "" || StringTools.startsWith(raw, "-"))
		return null;
	var pos = 0;
	if (StringTools.startsWith(raw, "+"))
		pos = 1;
	if (pos >= raw.length)
		return null;
	var totalMs:Float = 0.0;
	while (pos < raw.length) {
		final numStart = pos;
		var hasDigit = false;
		while (pos < raw.length && raw.charCodeAt(pos) >= "0".code && raw.charCodeAt(pos) <= "9".code) {
			hasDigit = true;
			pos++;
		}
		if (pos < raw.length && raw.charAt(pos) == ".") {
			pos++;
			while (pos < raw.length && raw.charCodeAt(pos) >= "0".code && raw.charCodeAt(pos) <= "9".code) {
				hasDigit = true;
				pos++;
			}
		}
		if (!hasDigit)
			return null;
		final num = Std.parseFloat(raw.substr(numStart, pos - numStart));
		if (Math.isNaN(num))
			return null;
		final unitStart = pos;
		while (pos < raw.length && !(raw.charCodeAt(pos) >= "0".code && raw.charCodeAt(pos) <= "9".code) && raw.charAt(pos) != ".")
			pos++;
		final unit = raw.substr(unitStart, pos - unitStart);
		final mult:Float = switch unit {
			case "ns": 0.000001;
			case "us" | "µs" | "μs": 0.001;
			case "ms": 1.0;
			case "s": 1000.0;
			case "m": 60000.0;
			case "h": 3600000.0;
			case _: return null;
		};
		totalMs += num * mult;
	}
	final rounded = Math.round(totalMs);
	return rounded > 0 ? rounded : null;
}

/**
	Renders the `bd prime --help` page, matching `bd-upstream prime --help`
	byte-for-byte (`cmd/bd/prime.go:85-123, 219-227`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function primeHelp(globalFlags:String):String {
	return [
		"Output essential Beads workflow context in AI-optimized markdown format.",
		"",
		"Automatically detects if MCP server is active and adapts output:",
		"- MCP mode: Brief workflow reminders (~50 tokens)",
		"- CLI mode: Full command reference (~1-2k tokens)",
		"",
		"Designed for Claude Code, Gemini CLI, and Codex SessionStart hooks to prevent",
		"agents from forgetting bd workflow after context compaction.",
		"",
		"Config options:",
		"- no-git-ops: When true, outputs stealth mode (no git commands in session close protocol).",
		"  Set via: bd config set no-git-ops true",
		"  Useful when you want to control when commits happen manually.",
		"- agent.profile: Explicit policy profile for git/commit authority wording",
		"  (conservative | minimal | team-maintainer; default conservative).",
		"  Set via: bd config set agent.profile team-maintainer",
		"  Or per-session: BD_AGENT_PROFILE=team-maintainer (env var takes precedence).",
		"  See docs/getting-started/ide-setup.md#policy-profiles for what each profile means.",
		"",
		"\tWorkflow customization:",
		"\t- Place a .beads/PRIME.md file in the local clone or resolved workspace to override the default workflow text. Persistent memories (from bd remember) are still appended so memory injection keeps working under a custom template.",
		"\t- Use --export to dump the default content for customization.",
		"\t- Use --memories-only for hook contexts that should inject only persistent memories; this returns only the memories section even when a custom PRIME.md is present.",
		"\t- Use --no-memories to omit the persistent memories section (useful when the memories section is large and would dominate a context budget). --memories-only takes precedence if both are set.",
		"",
		"Memory injection caps:",
		"\tLarge memory sets can exceed what a session-start hook host will ingest,",
		"\tand hosts truncate silently. Cap what prime injects with --max-memories N",
		"\tand/or --max-memory-chars N (or the prime.max-memories /",
		"\tprime.max-memory-chars config keys; an explicit flag wins, and an explicit",
		"\t0 forces unlimited). Caps apply at whole-memory boundaries, at least one",
		"\tmemory is always emitted, and a banner ahead of the entries reports how",
		"\tmany were elided and how to browse the rest with bd memories.",
		"\t--max-memory-chars caps the total bytes of the injected memory entries;",
		"\tthe section header and elision banner are excluded from the budget.",
		"",
		"Usage:",
		"  bd prime [flags]",
		"",
		"Flags:",
		"      --export                 Output default content (ignores PRIME.md override)",
		"      --full                   Force full CLI output (ignore MCP detection)",
		"  -h, --help                   help for prime",
		"      --hook-json              Wrap output in the SessionStart hook JSON envelope (Claude Code, Gemini CLI, Codex)",
		"      --max-memories int       Cap injected persistent memories to N entries (0 = unlimited; falls back to the prime.max-memories config key)",
		"      --max-memory-chars int   Cap the total bytes of injected memory entries, at whole-memory boundaries; section header and banner are not counted (0 = unlimited; falls back to the prime.max-memory-chars config key)",
		"      --mcp                    Force MCP mode (minimal output)",
		"      --memories-only          Output only persistent memories for compact hook contexts",
		"      --no-memories            Omit the persistent memories section (ignored when --memories-only is set, which wins)",
		"      --stealth                Stealth mode (no git operations, flush only)",
		""
	].join("\n") + "\n" + globalFlags;
}

/** Matches Go's `encoding/json` HTML escaping of `<`, `>`, `&`, U+2028, and U+2029. */
private function escapeGoJsonHtml(raw:String):String {
	var out = StringTools.replace(raw, "&", "\\u0026");
	out = StringTools.replace(out, "<", "\\u003c");
	out = StringTools.replace(out, ">", "\\u003e");
	out = StringTools.replace(out, String.fromCharCode(0x2028), "\\u2028");
	out = StringTools.replace(out, String.fromCharCode(0x2029), "\\u2029");
	return out;
}
