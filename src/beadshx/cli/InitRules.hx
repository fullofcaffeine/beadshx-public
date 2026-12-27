package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.workspace.WorkspaceGateRules.isRemoteServerHost;
import haxe.Json;
import haxe.crypto.Sha256;
import haxe.io.Bytes;

/**
	Outcome of checking a remote Dolt ref (`refs/dolt/data`) against the caller's
	init flags (`cmd/bd/init_safety.go:RemoteSafetyAction`).
**/
enum RemoteSafetyAction {
	/** Remote has no Dolt history; proceed with normal local initialization. */
	ActionNoRemoteData;

	/** Remote has Dolt history and caller did not override; adopt via bootstrap/clone. */
	ActionBootstrap;

	/** Remote has Dolt history and caller passed a local override without `--discard-remote`. */
	ActionRefuseDivergence;

	/** Caller passed `--discard-remote` in non-interactive mode without matching destroy token. */
	ActionRequireDestroyToken;

	/** Caller authorized remote divergence (`--discard-remote` + valid token or TTY prompt). */
	ActionProceedWithDivergence;
}

/**
	Pure input to ADR-0002 `InitRules.checkRemoteSafety` (`cmd/bd/init_safety.go:RemoteSafetyInput`).
**/
typedef RemoteSafetyInput = {
	final force:Bool;
	final reinitLocal:Bool;
	final fromJsonl:Bool;
	final discardRemote:Bool;
	final destroyToken:String;
	final expectedToken:String;
	final remoteHasDoltData:Bool;
	final isInteractive:Bool;
}

/**
	Decision returned by `InitRules.checkRemoteSafety` (`cmd/bd/init_safety.go:RemoteSafetyDecision`).
**/
typedef RemoteSafetyDecision = {
	final action:RemoteSafetyAction;
	final reason:String;
	final exitCode:Int;
	final userMessage:String;
}

/**
	Result of probing a remote's `refs/dolt/data` ref (`resolveRemoteHasDoltDataProbe`).
**/
typedef RemoteProbeResolution = {
	final remoteHasDoltData:Bool;
	final note:String;
}

/**
	Removed backend tombstone flag descriptor (`cmd/bd/init.go:removedBackendInitFlags`).
**/
typedef RemovedBackendFlagSpec = {
	final name:String;
	final origin:String;
	final rationale:String;
}

/**
	Flags and ambient inputs validated before any filesystem mutation during `bd init`.
**/
typedef InitFlagValidationInput = {
	final backend:String;
	final database:String;
	final role:String;
	final agentsProfile:String;
	final agentsFile:String;
	final contributor:Bool;
	final team:Bool;
	final remote:String;
	final remoteChanged:Bool;
	final server:Bool;
	final serverHost:String;
	final serverPort:Int;
	final serverPortChanged:Bool;
	final serverSocket:String;
	final serverSocketChanged:Bool;
	final serverUser:String;
	final serverTls:Bool;
	final sharedServer:Bool;
	final external:Bool;
	final debug:Bool;
	final proxiedServer:Bool;
	final teamServer:Bool;
	final proxiedServerFlagUsed:String;
	final removedFlagValues:Map<String, String>;
	final nonInteractive:Bool;
	final envServerMode:String;
	final envSharedServer:String;
	final envProxiedServer:String;
	final configDoltHost:String;
	final envDoltHost:String;
	final configDoltPort:String;
	final envDoltPort:String;
	final userConfigDisplayPath:String;
}

/**
	Result of pre-filesystem `bd init` flag and mode validation.
**/
enum InitFlagValidationResult {
	/** All flags are valid for embedded Slice 1 initialization. */
	InitFlagsValid;

	/** Validation failed with an upstream-compatible error message. */
	InitFlagsInvalid(message:String);
}

/**
	Result of evaluating a remote `dolt.host` conflict while embedded mode is active.
**/
typedef RemoteHostConflict = {
	final host:String;
	final source:String;
	final includesPort:Bool;
}

/**
	Parsed metadata from a `<!-- BEGIN BEADS INTEGRATION ... -->` marker line.
**/
typedef AgentsSectionMeta = {
	final version:Int;
	final profile:String;
	final hash:String;
}

/**
	Conditional rendering options for `AGENTS.md` managed sections (`agents.RenderOpts`).
**/
typedef AgentsRenderOpts = {
	final hasRemote:Bool;
	final noPush:Bool;
}

/**
	Outcome of replacing an existing managed beads section inside `AGENTS.md`.
**/
enum AgentsReplaceOutcome {
	/** Section was already up to date or updated cleanly. */
	AgentsReplaced(content:String, changed:Bool);

	/** No `BEGIN BEADS INTEGRATION` marker was present in the file. */
	AgentsNoSection;

	/** Markers were malformed (missing `END` or `END` before `BEGIN`). */
	AgentsMalformed(message:String);
}

/**
	Outcome of stripping the bd-managed section from a project-root `.gitignore`.
**/
typedef GitignoreStripOutcome = {
	final changed:Bool;
	final removeFile:Bool;
	final content:String;
}

/**
	Outcome of merging new lines into `.git/info/exclude`.
**/
typedef ExcludeMergeOutcome = {
	final added:Array<String>;
	final content:String;
}

/**
	Structured plan returned by `bd bootstrap` detection and rendered in human or `--json` form
	(`cmd/bd/bootstrap.go:BootstrapPlan`).
**/
typedef BootstrapPlan = {
	final action:String;
	final reason:String;
	final beadsDir:String;
	final database:String;
	final syncRemote:String;
	final backupDir:String;
	final jsonlFile:String;
	final hasExisting:Bool;
}

/**
	Pure, target-neutral rules, templates, and ADR-0002 safety invariants for
	`bd init` and `bd bootstrap`.

	Why: keeping prefix normalization, database name validation, flag and
	tombstone validation, ADR-0002 divergence/destroy-token decisions, gitignore/
	exclude/config/metadata/`AGENTS.md` merging, and `BootstrapPlan` classification
	strictly target-neutral allows exhaustive testing under Haxe `--interp` with
	zero native or storage dependencies.
**/
final class InitRules {
	/** Exit code when a local-source init conflicts with remote `refs/dolt/data` (ADR-0002). */
	public static inline final EXIT_REMOTE_DIVERGENCE_REFUSED = 10;

	/** Exit code when local data already exists and re-init is declined or omitted (ADR-0002). */
	public static inline final EXIT_LOCAL_EXISTS_REFUSED = 11;

	/** Exit code when non-interactive destructive init lacks a valid `--destroy-token` (ADR-0002). */
	public static inline final EXIT_DESTROY_TOKEN_MISSING = 12;

	/** Current Beads version written to `.beads/.local_version` and `local_metadata.bd_version`. */
	public static inline final CURRENT_BD_VERSION = "1.2.1";

	/** Current managed marker version for `AGENTS.md` (`internal/templates/agents/render.go`). */
	public static inline final AGENTS_MARKER_VERSION = 1;

	/** Upstream rationale for removed PostgreSQL/MySQL storage backends (`configfile.RemovedBackendRationale`). */
	public static inline final REMOVED_BACKEND_RATIONALE = "direct support for general-purpose server databases was rolled back to keep Beads simple and resource-light";

	/** Upstream rationale for the removed SQLite storage backend (`configfile.RemovedSQLiteRationale`). */
	public static inline final REMOVED_SQLITE_RATIONALE = "the SQLite backend was rolled back to consolidate storage on a single engine and dialect and keep Beads simple and robust";

	/** The 5 removed-backend tombstone flags kept in the parser to emit rollback guidance. */
	public static final REMOVED_BACKEND_FLAGS:Array<RemovedBackendFlagSpec> = [
		{
			name: "pg-url",
			origin: "the removed PostgreSQL/MySQL initialization paths",
			rationale: REMOVED_BACKEND_RATIONALE
		},
		{
			name: "pg-schema",
			origin: "the removed PostgreSQL/MySQL initialization paths",
			rationale: REMOVED_BACKEND_RATIONALE
		},
		{
			name: "mysql-url",
			origin: "the removed PostgreSQL/MySQL initialization paths",
			rationale: REMOVED_BACKEND_RATIONALE
		},
		{
			name: "mysql-database",
			origin: "the removed PostgreSQL/MySQL initialization paths",
			rationale: REMOVED_BACKEND_RATIONALE
		},
		{
			name: "sqlite-path",
			origin: "the removed SQLite initialization path",
			rationale: REMOVED_SQLITE_RATIONALE
		}
	];

	/** Canonical `.beads/.gitignore` content (`cmd/bd/doctor/gitignore.go:GitignoreTemplate`). */
	public static final BEADS_GITIGNORE_TEMPLATE:String = "# Dolt database (managed by Dolt, not git)\n"
		+ "dolt/\n"
		+ "embeddeddolt/\n"
		+ "proxieddb/\n"
		+ "\n"
		+ "# Runtime files\n"
		+ "bd.sock\n"
		+ "bd.sock.startlock\n"
		+ "sync-state.json\n"
		+ "last-touched\n"
		+ ".exclusive-lock\n"
		+ "\n"
		+ "# Daemon runtime (lock, log, pid)\n"
		+ "daemon.*\n"
		+ "\n"
		+ "# Push state (runtime, per-machine)\n"
		+ "push-state.json\n"
		+ "\n"
		+ "# Lock files (various runtime locks)\n"
		+ "*.lock\n"
		+ "\n"
		+ "# Credential key (encryption key for federation peer auth — never commit)\n"
		+ ".beads-credential-key\n"
		+ "\n"
		+ "# Local version tracking (prevents upgrade notification spam after git ops)\n"
		+ ".local_version\n"
		+ "\n"
		+ "proxied_server_client_info.json\n"
		+ "\n"
		+ "# Worktree redirect file (contains relative path to main repo's .beads/)\n"
		+ "# Must not be committed as paths would be wrong in other clones\n"
		+ "redirect\n"
		+ "\n"
		+ "# Sync state (local-only, per-machine)\n"
		+ "# These files are machine-specific and should not be shared across clones\n"
		+ ".sync.lock\n"
		+ "\n"
		+ "# Workspace operation gate (internal/workspacegate): physical-root gate\n"
		+ "# files live beside the guarded root inside .beads (e.g. dolt.gate.lock)\n"
		+ "*.gate.lock*\n"
		+ "export-state/\n"
		+ "export-state.json\n"
		+ "last_pull\n"
		+ "\n"
		+ "# Ephemeral store (SQLite - wisps/molecules, intentionally not versioned)\n"
		+ "ephemeral.sqlite3\n"
		+ "ephemeral.sqlite3-journal\n"
		+ "ephemeral.sqlite3-wal\n"
		+ "ephemeral.sqlite3-shm\n"
		+ "\n"
		+ "# Dolt server management (auto-started by bd)\n"
		+ "dolt-server.pid\n"
		+ "dolt-server.log\n"
		+ "dolt-server.lock\n"
		+ "dolt-server.port\n"
		+ "dolt-server.activity\n"
		+ "\n"
		+ "# Debug-mode pprof artifacts (written when dolt.debug: true in config.yaml)\n"
		+ "dolt-pprof/\n"
		+ "\n"
		+ "# Corrupt backup directories (created by bd doctor --fix recovery)\n"
		+ "*.corrupt.backup/\n"
		+ "\n"
		+ "# Backup data (auto-exported JSONL, local-only)\n"
		+ "backup/\n"
		+ "\n"
		+ "# Per-project environment file (Dolt connection config, GH#2520)\n"
		+ ".env\n"
		+ "\n"
		+ "# Legacy files (from pre-Dolt versions)\n"
		+ "*.db\n"
		+ "*.db?*\n"
		+ "*.db-journal\n"
		+ "*.db-wal\n"
		+ "*.db-shm\n"
		+ "db.sqlite\n"
		+ "bd.db\n"
		+ "# NOTE: Do NOT add negation patterns here.\n"
		+ "# They would override fork protection in .git/info/exclude.\n"
		+ "# Config files (metadata.json, config.yaml) are tracked by git by default\n"
		+ "# since no pattern above ignores them.\n";

	/** Required patterns appended into an existing `.beads/.gitignore` when missing. */
	public static final BEADS_GITIGNORE_REQUIRED_PATTERNS:Array<String> = [
		"*.db?*",
		".env",
		"redirect",
		"last-touched",
		"bd.sock.startlock",
		".sync.lock",
		"*.gate.lock*",
		"export-state/",
		"export-state.json",
		"last_pull",
		"dolt/",
		"embeddeddolt/",
		"proxieddb/",
		"ephemeral.sqlite3",
		"dolt-server.pid",
		"dolt-server.log",
		"dolt-server.lock",
		"dolt-server.port",
		"dolt-server.activity",
		"daemon.*",
		"*.lock",
		"*.corrupt.backup/",
		".beads-credential-key",
		"proxied_server_client_info.json",
		".local_version",
		"backup/"
	];

	/** Header added to the project-root `.gitignore` by `bd init`. */
	public static inline final PROJECT_GITIGNORE_HEADER = "# Beads / Dolt files (added by bd init)";

	/** Patterns managed in the project-root `.gitignore` (or `.git/info/exclude` in stealth). */
	public static final PROJECT_GITIGNORE_PATTERNS:Array<String> = [".dolt/", "*.db", ".beads-credential-key", ".beads/proxieddb/", "*.gate.lock*"];

	/** Header used when routing project-root patterns into `.git/info/exclude` in stealth mode. */
	public static inline final PROJECT_EXCLUDE_HEADER = "# Beads: Dolt files kept local via .git/info/exclude (stealth / no-git-ops)";

	/** Header added to `.git/info/exclude` by `bd init --stealth`. */
	public static inline final STEALTH_EXCLUDE_HEADER = "# Beads stealth mode (added by bd init --stealth)";

	/** Patterns added to `.git/info/exclude` by `bd init --stealth`. */
	public static final STEALTH_EXCLUDE_PATTERNS:Array<String> = [".beads/", ".claude/settings.local.json"];

	/** Header added to `.git/info/exclude` by `bd init --setup-exclude` / fork detection. */
	public static inline final FORK_EXCLUDE_HEADER = "# Beads fork protection (bd init)";

	/** Patterns added to `.git/info/exclude` for fork workflows. */
	public static final FORK_EXCLUDE_PATTERNS:Array<String> = [".beads/", "**/RECOVERY*.md", "**/SESSION*.md"];

	/** Canonical `.beads/README.md` content (`cmd/bd/init_templates.go:BeadsReadmeTemplate`). */
	public static final BEADS_README_TEMPLATE:String = "# Beads - AI-Native Issue Tracking\n"
		+ "\n"
		+
		"Welcome to Beads! This repository uses **Beads** for issue tracking - a modern, AI-native tool designed to live directly in your codebase alongside your code.\n"
		+ "\n"
		+ "## What is Beads?\n"
		+ "\n"
		+
		"Beads is issue tracking that lives in your repo, making it perfect for AI coding agents and developers who want their issues close to their code. No web UI required - everything works through the CLI and integrates seamlessly with git.\n"
		+ "\n"
		+ "**Learn more:** [github.com/steveyegge/beads](https://github.com/steveyegge/beads)\n"
		+ "\n"
		+ "## Quick Start\n"
		+ "\n"
		+ "### Essential Commands\n"
		+ "\n"
		+ "```bash\n"
		+ "# Create new issues\n"
		+ "bd create \"Add user authentication\"\n"
		+ "\n"
		+ "# View all issues\n"
		+ "bd list\n"
		+ "\n"
		+ "# View issue details\n"
		+ "bd show <issue-id>\n"
		+ "\n"
		+ "# Update issue status\n"
		+ "bd update <issue-id> --claim\n"
		+ "bd update <issue-id> --status done\n"
		+ "\n"
		+ "# Sync with Dolt remote\n"
		+ "bd dolt push\n"
		+ "```\n"
		+ "\n"
		+ "### Working with Issues\n"
		+ "\n"
		+ "Issues in Beads are:\n"
		+ "- **Git-native**: Stored in Dolt database with version control and branching\n"
		+ "- **AI-friendly**: CLI-first design works perfectly with AI coding agents\n"
		+ "- **Branch-aware**: Issues can follow your branch workflow\n"
		+ "- **Sync-ready**: Uses Dolt remotes for backup and team sharing\n"
		+ "\n"
		+ "## Why Beads?\n"
		+ "\n"
		+ "✨ **AI-Native Design**\n"
		+ "- Built specifically for AI-assisted development workflows\n"
		+ "- CLI-first interface works seamlessly with AI coding agents\n"
		+ "- No context switching to web UIs\n"
		+ "\n"
		+ "🚀 **Developer Focused**\n"
		+ "- Issues live in your repo, right next to your code\n"
		+ "- Works offline, syncs when you push\n"
		+ "- Fast, lightweight, and stays out of your way\n"
		+ "\n"
		+ "🔧 **Git Integration**\n"
		+ "- Dolt-native sync via bd dolt push / bd dolt pull\n"
		+ "- Branch-aware issue tracking\n"
		+ "- Dolt-native three-way merge resolution\n"
		+ "\n"
		+ "## Get Started with Beads\n"
		+ "\n"
		+ "Try Beads in your own projects:\n"
		+ "\n"
		+ "```bash\n"
		+ "# Install Beads\n"
		+ "curl -sSL https://raw.githubusercontent.com/steveyegge/beads/main/scripts/install.sh | bash\n"
		+ "\n"
		+ "# Initialize in your repo\n"
		+ "bd init\n"
		+ "\n"
		+ "# Create your first issue\n"
		+ "bd create \"Try out Beads\"\n"
		+ "```\n"
		+ "\n"
		+ "## Learn More\n"
		+ "\n"
		+ "- **Documentation**: [github.com/steveyegge/beads/docs](https://github.com/steveyegge/beads/tree/main/docs)\n"
		+ "- **Quick Start Guide**: Run `bd quickstart`\n"
		+ "- **Examples**: [github.com/steveyegge/beads/examples](https://github.com/steveyegge/beads/tree/main/examples)\n"
		+ "\n"
		+ "---\n"
		+ "\n"
		+ "*Beads: Issue tracking that moves at the speed of thought* ⚡\n";

	/** Minimal profile body (`internal/templates/agents/defaults/beads-section-minimal.md`). */
	public static final BEADS_SECTION_MINIMAL_BODY:String = "## Beads Issue Tracker\n"
		+ "\n"
		+ "This project uses **bd (beads)** for issue tracking. Run `bd prime` to see full workflow context and commands.\n"
		+ "\n"
		+ "### Quick Reference\n"
		+ "\n"
		+ "```bash\n"
		+ "bd ready              # Find available work\n"
		+ "bd show <id>          # View issue details\n"
		+ "bd update <id> --claim  # Claim work\n"
		+ "bd close <id>         # Complete work\n"
		+ "```\n"
		+ "\n"
		+ "### Rules\n"
		+ "\n"
		+ "- Use `bd` for ALL task tracking — do NOT use TodoWrite, TaskCreate, or markdown TODO lists\n"
		+ "- Run `bd prime` for detailed command reference and session close protocol\n"
		+ "- Use `bd remember` for persistent knowledge — do NOT use MEMORY.md files\n"
		+ "\n"
		+
		"**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.\n"
		+ "\n"
		+ "## Agent Context Profiles\n"
		+ "\n"
		+ "The managed Beads block is task-tracking guidance, not permission to override repository, user, or orchestrator instructions.\n"
		+ "\n"
		+
		"- **Conservative (default)**: Use `bd` for task tracking. Do not run git commits, git pushes, or Dolt remote sync unless explicitly asked. At handoff, report changed files, validation, and suggested next commands.\n"
		+
		"- **Minimal**: Keep tool instruction files as pointers to `bd prime`; use the same conservative git policy unless active instructions say otherwise.\n"
		+
		"- **Team-maintainer**: Only when the repository explicitly opts in, agents may close beads, run quality gates, commit, and push as part of session close. A current \"do not commit\" or \"do not push\" instruction still wins.\n"
		+ "\n"
		+ "## Session Completion\n"
		+ "\n"
		+ "This protocol applies when ending a Beads implementation workflow. It is subordinate to explicit user, repository, and orchestrator instructions.\n"
		+ "\n"
		+ "1. **File issues for remaining work** - Create beads for anything that needs follow-up\n"
		+ "2. **Run quality gates** (if code changed) - Tests, linters, builds\n"
		+ "3. **Update issue status** - Close finished work, update in-progress items\n"
		+ "4. **Handle git/sync by active profile**:\n"
		+ "   ```bash\n"
		+ "   # Conservative/minimal/default: report status and proposed commands; wait for approval.\n"
		+ "   git status\n"
		+ "\n"
		+ "   # Team-maintainer opt-in only, unless current instructions forbid it:\n"
		+ "   git pull --rebase\n"
		+ "   bd dolt push\n"
		+ "   git push\n"
		+ "   git status\n"
		+ "   ```\n"
		+ "5. **Hand off** - Summarize changes, validation, issue status, and any blocked sync/commit/push step\n"
		+ "\n"
		+ "**Critical rules:**\n"
		+ "- Explicit user or orchestrator instructions override this Beads block.\n"
		+ "- Do not commit or push without clear authority from the active profile or the current user request.\n"
		+ "- If a required sync or push is blocked, stop and report the exact command and error.";

	/** Full profile body (`internal/templates/agents/defaults/beads-section.md`, markers stripped). */
	public static final BEADS_SECTION_FULL_BODY:String = "## Issue Tracking with bd (beads)\n"
		+ "\n"
		+ "**IMPORTANT**: This project uses **bd (beads)** for ALL issue tracking. Do NOT use markdown TODOs, task lists, or other tracking methods.\n"
		+ "\n"
		+ "### Why bd?\n"
		+ "\n"
		+ "- Dependency-aware: Track blockers and relationships between issues\n"
		+ "- Git-friendly: Dolt-powered version control with native sync\n"
		+ "- Agent-optimized: JSON output, ready work detection, discovered-from links\n"
		+ "- Prevents duplicate tracking systems and confusion\n"
		+ "\n"
		+ "### Quick Start\n"
		+ "\n"
		+ "**Check for ready work:**\n"
		+ "\n"
		+ "```bash\n"
		+ "bd ready --json\n"
		+ "```\n"
		+ "\n"
		+ "**Create new issues:**\n"
		+ "\n"
		+ "```bash\n"
		+ "bd create \"Issue title\" --description=\"Detailed context\" -t bug|feature|task -p 0-4 --json\n"
		+ "bd create \"Issue title\" --description=\"What this issue is about\" -p 1 --deps discovered-from:bd-123 --json\n"
		+ "```\n"
		+ "\n"
		+ "**Claim and update:**\n"
		+ "\n"
		+ "```bash\n"
		+ "bd update <id> --claim --json\n"
		+ "bd update bd-42 --priority 1 --json\n"
		+ "```\n"
		+ "\n"
		+ "**Complete work:**\n"
		+ "\n"
		+ "```bash\n"
		+ "bd close bd-42 --reason \"Completed\" --json\n"
		+ "```\n"
		+ "\n"
		+ "### Issue Types\n"
		+ "\n"
		+ "- `bug` - Something broken\n"
		+ "- `feature` - New functionality\n"
		+ "- `task` - Work item (tests, docs, refactoring)\n"
		+ "- `epic` - Large feature with subtasks\n"
		+ "- `chore` - Maintenance (dependencies, tooling)\n"
		+ "\n"
		+ "### Priorities\n"
		+ "\n"
		+ "- `0` - Critical (security, data loss, broken builds)\n"
		+ "- `1` - High (major features, important bugs)\n"
		+ "- `2` - Medium (default, nice-to-have)\n"
		+ "- `3` - Low (polish, optimization)\n"
		+ "- `4` - Backlog (future ideas)\n"
		+ "\n"
		+ "### Workflow for AI Agents\n"
		+ "\n"
		+ "1. **Check ready work**: `bd ready` shows unblocked issues\n"
		+ "2. **Claim your task atomically**: `bd update <id> --claim`\n"
		+ "3. **Work on it**: Implement, test, document\n"
		+ "4. **Discover new work?** Create linked issue:\n"
		+ "   - `bd create \"Found bug\" --description=\"Details about what was found\" -p 1 --deps discovered-from:<parent-id>`\n"
		+ "5. **Complete**: `bd close <id> --reason \"Done\"`\n"
		+ "\n"
		+ "### Quality\n"
		+ "- Use `--acceptance` and `--design` fields when creating issues\n"
		+ "- Use `--validate` to check description completeness\n"
		+ "\n"
		+ "### Lifecycle\n"
		+ "- `bd defer <id>` / `bd supersede <id>` for issue management\n"
		+ "- `bd stale` / `bd orphans` / `bd lint` for hygiene\n"
		+ "- `bd human <id>` to flag for human decisions\n"
		+ "- `bd formula list` / `bd mol pour <name>` for structured workflows\n"
		+ "\n"
		+ "### Sync\n"
		+ "\n"
		+ "bd stores issue history in Dolt:\n"
		+ "\n"
		+ "- Each write auto-commits to Dolt history\n"
		+ "- Use `bd dolt push`/`bd dolt pull` for remote sync\n"
		+ "- Do not treat `.beads/issues.jsonl` as the sync protocol\n"
		+ "\n"
		+
		"**Architecture in one line:** issues live in a local Dolt DB; sync uses `refs/dolt/data` on your git remote; `.beads/issues.jsonl` is a passive export. See https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md for details and anti-patterns.\n"
		+ "\n"
		+ "### Important Rules\n"
		+ "\n"
		+ "- ✅ Use bd for ALL task tracking\n"
		+ "- ✅ Always use `--json` flag for programmatic use\n"
		+ "- ✅ Link discovered work with `discovered-from` dependencies\n"
		+ "- ✅ Check `bd ready` before asking \"what should I work on?\"\n"
		+ "- ❌ Do NOT create markdown TODO lists\n"
		+ "- ❌ Do NOT use external issue trackers\n"
		+ "- ❌ Do NOT duplicate tracking systems\n"
		+ "\n"
		+ "For more details, see README.md and https://github.com/gastownhall/beads/blob/main/docs/getting-started/quickstart.md.\n"
		+ "\n"
		+ "## Agent Context Profiles\n"
		+ "\n"
		+ "The managed Beads block is task-tracking guidance, not permission to override repository, user, or orchestrator instructions.\n"
		+ "\n"
		+
		"- **Conservative (default)**: Use `bd` for task tracking. Do not run git commits, git pushes, or Dolt remote sync unless explicitly asked. At handoff, report changed files, validation, and suggested next commands.\n"
		+
		"- **Minimal**: Keep tool instruction files as pointers to `bd prime`; use the same conservative git policy unless active instructions say otherwise.\n"
		+
		"- **Team-maintainer**: Only when the repository explicitly opts in, agents may close beads, run quality gates, commit, and push as part of session close. A current \"do not commit\" or \"do not push\" instruction still wins.\n"
		+ "\n"
		+ "## Session Completion\n"
		+ "\n"
		+ "This protocol applies when ending a Beads implementation workflow. It is subordinate to explicit user, repository, and orchestrator instructions.\n"
		+ "\n"
		+ "1. **File issues for remaining work** - Create beads for anything that needs follow-up\n"
		+ "2. **Run quality gates** (if code changed) - Tests, linters, builds\n"
		+ "3. **Update issue status** - Close finished work, update in-progress items\n"
		+ "4. **Handle git/sync by active profile**:\n"
		+ "   ```bash\n"
		+ "   # Conservative/minimal/default: report status and proposed commands; wait for approval.\n"
		+ "   git status\n"
		+ "\n"
		+ "   # Team-maintainer opt-in only, unless current instructions forbid it:\n"
		+ "   git pull --rebase\n"
		+ "   bd dolt push\n"
		+ "   git push\n"
		+ "   git status\n"
		+ "   ```\n"
		+ "5. **Hand off** - Summarize changes, validation, issue status, and any blocked sync/commit/push step\n"
		+ "\n"
		+ "**Critical rules:**\n"
		+ "- Explicit user or orchestrator instructions override this Beads block.\n"
		+ "- Do not commit or push without clear authority from the active profile or the current user request.\n"
		+ "- If a required sync or push is blocked, stop and report the exact command and error.";

	/** Header above the managed beads block in newly created `AGENTS.md` (`defaults/agents.md.tmpl`). */
	public static final AGENTS_DEFAULT_PREAMBLE:String = "# Agent Instructions\n"
		+ "\n"
		+ "This project uses **bd** (beads) for issue tracking. Run `bd prime` for full workflow context.\n"
		+ "\n"
		+ "> **Architecture in one line:** Issues live in a local Dolt database\n"
		+ "> (`.beads/dolt/`); cross-machine sync uses `bd dolt push/pull` (a\n"
		+ "> git-compatible protocol), stored under `refs/dolt/data` on your git\n"
		+ "> remote — separate from `refs/heads/*` where your code lives.\n"
		+ "> `.beads/issues.jsonl` is a passive export, not the wire protocol.\n"
		+ ">\n"
		+ "> See [sync-concepts](https://github.com/gastownhall/beads/blob/main/docs/core-concepts/sync-concepts.md)\n"
		+ "> for the one-screen overview and anti-patterns (don't treat JSONL as the\n"
		+ "> source of truth; don't `bd import` during normal operation; don't\n"
		+ "> reach for third-party Dolt hosting before trying the default).\n"
		+ "\n"
		+ "## Quick Reference\n"
		+ "\n"
		+ "```bash\n"
		+ "bd ready              # Find available work\n"
		+ "bd show <id>          # View issue details\n"
		+ "bd update <id> --claim  # Claim work atomically\n"
		+ "bd close <id>         # Complete work\n"
		+ "bd dolt push          # Push beads data to remote\n"
		+ "```\n"
		+ "\n"
		+ "## Non-Interactive Shell Commands\n"
		+ "\n"
		+ "**ALWAYS use non-interactive flags** with file operations to avoid hanging on confirmation prompts.\n"
		+ "\n"
		+
		"Shell commands like `cp`, `mv`, and `rm` may be aliased to include `-i` (interactive) mode on some systems, causing the agent to hang indefinitely waiting for y/n input.\n"
		+ "\n"
		+ "**Use these forms instead:**\n"
		+ "```bash\n"
		+ "# Force overwrite without prompting\n"
		+ "cp -f source dest           # NOT: cp source dest\n"
		+ "mv -f source dest           # NOT: mv source dest\n"
		+ "rm -f file                  # NOT: rm file\n"
		+ "\n"
		+ "# For recursive operations\n"
		+ "rm -rf directory            # NOT: rm -r directory\n"
		+ "cp -rf source dest          # NOT: cp -r source dest\n"
		+ "```\n"
		+ "\n"
		+ "**Other commands that may prompt:**\n"
		+ "- `scp` - use `-o BatchMode=yes` for non-interactive\n"
		+ "- `ssh` - use `-o BatchMode=yes` to fail instead of prompting\n"
		+ "- `apt-get` - use `-y` flag\n"
		+ "- `brew` - use `HOMEBREW_NO_AUTO_UPDATE=1` env var\n"
		+ "\n";

	/**
		Normalizes a raw issue prefix so it forms a valid identifier for both
		issue IDs and the derived Dolt database name (`cmd/bd/init.go:normalizeIssuePrefix`).

		Strips leading dots (e.g. `".claude"` -> `"claude"`), strips trailing
		hyphens (`"my-app-"` -> `"my-app"`), replaces remaining dots with
		underscores (`"foo.bar"` -> `"foo_bar"`), and prepends `"bd_"` when the
		first character is not an ASCII letter or underscore (e.g. `"001"` -> `"bd_001"`).

		@param raw Raw `--prefix`, config `issue-prefix`, or directory basename.
		@return Normalized issue prefix.
	**/
	public static function normalizeIssuePrefix(raw:String):String {
		var prefix = raw;
		while (prefix.length > 0 && prefix.charAt(0) == ".")
			prefix = prefix.substr(1);
		while (prefix.length > 0 && prefix.charAt(prefix.length - 1) == "-")
			prefix = prefix.substr(0, prefix.length - 1);
		prefix = StringTools.replace(prefix, ".", "_");
		if (prefix.length > 0) {
			final c = prefix.charCodeAt(0);
			final validStart = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || c == "_".code;
			if (!validStart)
				prefix = "bd_" + prefix;
		}
		return prefix;
	}

	/**
		Derives the Dolt database name from a normalized issue prefix by replacing
		hyphens with underscores (`cmd/bd/init.go:dbNameFromPrefix`).

		@param prefix Normalized issue prefix.
		@return Derived database identifier.
	**/
	public static function dbNameFromPrefix(prefix:String):String {
		return StringTools.replace(prefix, "-", "_");
	}

	/**
		Replaces hyphens and dots with underscores for embedded Dolt database
		naming (`cmd/bd/database_name.go:sanitizeDBName`).

		@param name Raw database name candidate.
		@return Sanitized database name.
	**/
	public static function sanitizeDbName(name:String):String {
		return StringTools.replace(StringTools.replace(name, "-", "_"), ".", "_");
	}

	/**
		Validates a Dolt database name against upstream's `ValidateDatabaseName`
		rule (`^[a-zA-Z][a-zA-Z0-9_-]{0,63}$`, max length 64).

		@param name Candidate database name.
		@return `null` when valid, or upstream's exact validation error message.
	**/
	public static function validateDatabaseName(name:String):Null<String> {
		if (name == "")
			return "database name cannot be empty";
		if (name.length > 64)
			return "database name too long";
		final first = name.charCodeAt(0);
		final firstLetter = (first >= "a".code && first <= "z".code) || (first >= "A".code && first <= "Z".code);
		if (!firstLetter)
			return 'invalid database name: $name';
		for (i in 1...name.length) {
			final c = name.charCodeAt(i);
			final ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code
				|| c == "-".code;
			if (!ok)
				return 'invalid database name: $name';
		}
		return null;
	}

	/**
		Validates a database name for embedded Dolt mode, rejecting hyphens with
		upstream's guidance (`internal/storage/embeddeddolt/store.go`).

		@param name Candidate embedded database name.
		@return `null` when valid, or upstream's embedded database name error.
	**/
	public static function validateEmbeddedDatabaseName(name:String):Null<String> {
		if (name == "")
			return "database name cannot be empty";
		if (name.indexOf("-") >= 0) {
			return
				'embeddeddolt: invalid database name: "$name"; hyphens are not allowed in embedded mode — replace with underscores in .beads/metadata.json dolt_database field, or run \'bd doctor\'';
		}
		final baseErr = validateDatabaseName(name);
		if (baseErr != null)
			return 'embeddeddolt: $baseErr';
		return null;
	}

	/**
		Reports whether an explicit `--prefix` conflicts with an existing
		workspace's database name during `--init-if-missing`
		(`cmd/bd/init.go:initIfMissingPrefixMismatch`).

		@param existingDbName Recorded database name of the initialized workspace.
		@param requestedPrefix Raw `--prefix` flag passed by the caller.
		@return `true` when the requested prefix resolves to a different database.
	**/
	public static function initIfMissingPrefixMismatch(existingDbName:String, requestedPrefix:String):Bool {
		if (existingDbName == "" || requestedPrefix == "")
			return false;
		final requested = dbNameFromPrefix(normalizeIssuePrefix(requestedPrefix));
		return requested != "" && existingDbName.toLowerCase() != requested.toLowerCase();
	}

	/**
		Reports whether an explicit `--database` conflicts with an existing
		workspace's database name during `--init-if-missing`
		(`cmd/bd/init.go:initIfMissingDatabaseMismatch`).

		@param existingDbName Recorded database name of the initialized workspace.
		@param requestedDatabase Raw `--database` flag passed by the caller.
		@return `true` when both are known and differ case-insensitively.
	**/
	public static function initIfMissingDatabaseMismatch(existingDbName:String, requestedDatabase:String):Bool {
		if (existingDbName == "" || requestedDatabase == "")
			return false;
		return existingDbName.toLowerCase() != requestedDatabase.toLowerCase();
	}

	/**
		Resolves non-interactive mode for `bd init`: explicit flag, `BD_NON_INTERACTIVE=1`,
		`CI=true`/`1`, or non-terminal stdin (`cmd/bd/init.go:isNonInteractiveInit`).

		@param flagExplicit Whether `--non-interactive` was passed.
		@param envNonInteractive Value of `BD_NON_INTERACTIVE`.
		@param envCi Value of `CI`.
		@param stdinIsTerminal Whether `os.Stdin` is a TTY.
		@return `true` when interactive prompts must be skipped.
	**/
	public static function isNonInteractiveInit(flagExplicit:Bool, envNonInteractive:String, envCi:String, stdinIsTerminal:Bool):Bool {
		if (flagExplicit)
			return true;
		if (envNonInteractive == "1" || envNonInteractive.toLowerCase() == "true")
			return true;
		if (envCi == "1" || envCi.toLowerCase() == "true")
			return true;
		return !stdinIsTerminal;
	}

	/**
		Resolves non-interactive mode for `bd bootstrap`: `--yes`/`-y`/`--non-interactive`,
		`BD_NON_INTERACTIVE=1`, `CI=true`/`1`, or non-terminal stdin.

		@param flagExplicit Whether `--yes`, `-y`, or `--non-interactive` was passed.
		@param envNonInteractive Value of `BD_NON_INTERACTIVE`.
		@param envCi Value of `CI`.
		@param stdinIsTerminal Whether `os.Stdin` is a TTY.
		@return `true` when confirmation prompts must be skipped.
	**/
	public static function isNonInteractiveBootstrap(flagExplicit:Bool, envNonInteractive:String, envCi:String, stdinIsTerminal:Bool):Bool {
		return isNonInteractiveInit(flagExplicit, envNonInteractive, envCi, stdinIsTerminal);
	}

	/**
		Validates a custom `--agents-file` filename (`internal/config/config.go:ValidateAgentsFile`).

		Must be non-empty, at most 255 characters, contain no `/` or `\`, and end
		with `.md` (case-insensitive).

		@param filename Custom filename passed via `--agents-file`.
		@return `null` when valid, or upstream's exact validation error.
	**/
	public static function validateAgentsFile(filename:String):Null<String> {
		if (filename == "")
			return "agents file name must not be empty";
		if (filename.length > 255)
			return "agents file name exceeds 255 characters";
		if (filename.indexOf("/") >= 0 || filename.indexOf("\\") >= 0)
			return 'agents file must be a simple filename without path separators, got ${Json.stringify(filename)}';
		final dot = filename.lastIndexOf(".");
		final ext = dot >= 0 ? filename.substr(dot).toLowerCase() : "";
		if (ext != ".md")
			return 'agents file must have .md extension, got ${Json.stringify(ext)}';
		return null;
	}

	/**
		Detects whether a remote `dolt.host` is configured via YAML or env while
		server mode is disabled (`cmd/bd/init.go:detectInitRemoteHostConflict`).

		Loopback hosts (`127.0.0.1`, `localhost`, `::1`, `[::1]`) are ignored as
		local ambient settings; non-loopback hosts conflict with embedded mode.

		@param configHost Value of `dolt.host` from config.yaml.
		@param envHost Value of `BEADS_DOLT_SERVER_HOST`.
		@param configPort Value of `dolt.port` from config.yaml.
		@param envPort Value of `BEADS_DOLT_SERVER_PORT`.
		@return Conflict descriptor, or `null` when no conflict exists.
	**/
	public static function detectInitRemoteHostConflict(configHost:String, envHost:String, configPort:String, envPort:String):Null<RemoteHostConflict> {
		final trimmedEnv = goTrimSpace(envHost);
		if (trimmedEnv != "" && isRemoteServerHost(trimmedEnv))
			return {host: trimmedEnv, source: "BEADS_DOLT_SERVER_HOST", includesPort: goTrimSpace(envPort) != ""};
		final trimmedCfg = goTrimSpace(configHost);
		if (trimmedCfg != "" && isRemoteServerHost(trimmedCfg))
			return {host: trimmedCfg, source: "config.yaml", includesPort: goTrimSpace(configPort) != ""};
		return null;
	}

	/**
		Validates all `bd init` flags, mutual exclusions, removed-backend
		tombstones, Slice 2 fail-closed routes, database naming, `--role`,
		`--agents-profile`, `--agents-file`, and remote `dolt.host` conflicts
		before any filesystem mutation occurs.

		@param input Collected CLI flags and ambient settings.
		@return `InitFlagsValid` or `InitFlagsInvalid(message)`.
	**/
	public static function validateInitFlags(input:InitFlagValidationInput):InitFlagValidationResult {
		// 1. Mutual exclusions for server / proxied-server flags (upstream order).
		if (input.server && input.proxiedServer)
			return InitFlagsInvalid("--server and --proxied-server are mutually exclusive");
		if (input.proxiedServer
			&& (input.sharedServer || input.external || input.serverHost != "" || input.serverPortChanged || input.serverSocketChanged
				|| input.serverUser != "" || input.serverTls)) {
			return InitFlagsInvalid("--proxied-server cannot be combined with --shared-server, --external, or --server-* flags");
		}
		if (!input.proxiedServer && (input.teamServer || input.proxiedServerFlagUsed != "")) {
			final flagName = input.teamServer ? "--team-server" : input.proxiedServerFlagUsed;
			return InitFlagsInvalid('$flagName requires --proxied-server');
		}

		// 2. Removed-backend tombstone flags (`--pg-url`, `--pg-schema`, `--mysql-url`, `--mysql-database`, `--sqlite-path`).
		for (spec in REMOVED_BACKEND_FLAGS) {
			if (input.removedFlagValues.exists(spec.name)) {
				return InitFlagsInvalid('--${spec.name} is no longer supported (${spec.origin}): ${spec.rationale}. '
					+ 'Beads now uses Dolt ("--backend dolt", the default); export legacy data with an older bd release and import it into Dolt.');
			}
		}

		// 3. `--backend` validation (Dolt is the only supported backend).
		final backend = goTrimSpace(input.backend).toLowerCase();
		if (backend != "" && backend != "dolt") {
			return switch backend {
				case "postgres" | "mysql" | "sqlite":
					final rationale = backend == "sqlite" ? REMOVED_SQLITE_RATIONALE : REMOVED_BACKEND_RATIONALE;
					InitFlagsInvalid('storage backend ${Json.stringify(backend)} is no longer supported: $rationale; '
						+ 'use Dolt (the default backend) or export legacy data with a bd version that supports $backend and import it into Dolt');
				case _:
					InitFlagsInvalid('unsupported backend ${Json.stringify(input.backend)}: only "dolt" is supported');
			};
		}

		// 4. `--database` generic identifier validation.
		if (input.database != "") {
			final dbErr = validateDatabaseName(input.database);
			if (dbErr != null)
				return InitFlagsInvalid('invalid --database value: $dbErr');
		}

		// 5. `--role` validation.
		if (input.role != "" && input.role != "maintainer" && input.role != "contributor")
			return InitFlagsInvalid('invalid --role value ${Json.stringify(input.role)}: must be "maintainer" or "contributor"');

		// 6. `--agents-profile` and `--agents-file` validation.
		if (input.agentsProfile != "" && input.agentsProfile != "minimal" && input.agentsProfile != "full")
			return InitFlagsInvalid('invalid --agents-profile value ${Json.stringify(input.agentsProfile)}: must be "minimal" or "full"');
		if (input.agentsFile != "") {
			final fileErr = validateAgentsFile(input.agentsFile);
			if (fileErr != null)
				return InitFlagsInvalid('invalid --agents-file: $fileErr');
		}

		// 7. Reject interactive wizards under non-interactive mode (upstream behavior).
		if (input.nonInteractive && (input.contributor || input.team)) {
			final which = input.contributor ? "--contributor" : "--team";
			return InitFlagsInvalid('$which requires interactive mode and cannot be used with --non-interactive (use --role instead)');
		}

		// 8. Slice 2 fail-closed guards for interactive wizards, remote clone, and server/proxied modes.
		if (input.contributor)
			return InitFlagsInvalid("bd init --contributor is not available yet in this build (Slice 2); use --role contributor instead");
		if (input.team)
			return InitFlagsInvalid("bd init --team is not available yet in this build (Slice 2); use --role maintainer instead");
		if (input.remoteChanged || input.remote != "")
			return InitFlagsInvalid("bd init --remote is not available yet in this build (Slice 2); initialize locally or clone with upstream bd");

		final serverModeEnv = input.envServerMode == "1";
		final sharedEnv = input.envSharedServer == "1" || input.envSharedServer.toLowerCase() == "true";
		final proxiedEnv = input.envProxiedServer == "1";
		if (input.proxiedServer || proxiedEnv)
			return InitFlagsInvalid("bd init --proxied-server is not available yet in this build (Slice 2); embedded mode is supported");
		if (input.sharedServer || sharedEnv)
			return InitFlagsInvalid("bd init --shared-server is not available yet in this build (Slice 2); embedded mode is supported");
		if (input.server || serverModeEnv || input.external || input.serverHost != "" || input.serverPortChanged || input.serverSocketChanged
			|| input.serverUser != "" || input.serverTls || input.debug) {
			return
				InitFlagsInvalid("bd init server mode (--server / --server-* / --external / --debug) is not available yet in this build (Slice 2); embedded mode is supported");
		}

		// 9. Embedded mode cannot use hyphens in `--database`.
		if (input.database != "") {
			final embErr = validateEmbeddedDatabaseName(input.database);
			if (embErr != null)
				return InitFlagsInvalid(embErr);
		}

		// 10. Reject remote `dolt.host` when server mode is not enabled.
		final conflict = detectInitRemoteHostConflict(input.configDoltHost, input.envDoltHost, input.configDoltPort, input.envDoltPort);
		if (conflict != null) {
			final detail = conflict.includesPort ? 'dolt.host (${conflict.host}) and dolt.port are' : 'dolt.host (${conflict.host}) is';
			return InitFlagsInvalid('$detail set via ${conflict.source} but server mode is not enabled.\n'
				+ '  Embedded mode has no host/port — these settings require server mode.\n'
				+ '  Set dolt.mode: server in ${input.userConfigDisplayPath} or pass --server to bd init.');
		}

		return InitFlagsValid;
	}

	/**
		Formats the expected destructive confirmation token (`DESTROY-<prefix>`)
		(`cmd/bd/init_safety.go:FormatDestroyToken`).

		Runtime error output MUST NEVER echo this value; it is used solely for
		exact comparison against `--destroy-token` or interactive TTY prompts.

		@param prefix Normalized issue prefix.
		@return Expected token string `DESTROY-<prefix>`.
	**/
	public static function formatDestroyToken(prefix:String):String {
		return 'DESTROY-$prefix';
	}

	/**
		Translates a `git ls-remote <url> refs/dolt/data` probe into a fail-closed
		boolean and optional warning note (`resolveRemoteHasDoltDataProbe`).

		Any probe error is treated as UNKNOWN -> `remoteHasDoltData = true` so
		network/auth failures never silently authorize destructive local divergence.

		@param syncUrl Remote URL that was probed.
		@param hasData Whether the probe observed `refs/dolt/data`.
		@param probeError Error string from the probe, or `null` on success.
		@return Resolution with `remoteHasDoltData` and optional diagnostic note.
	**/
	public static function resolveRemoteHasDoltDataProbe(syncUrl:String, hasData:Bool, probeError:Null<String>):RemoteProbeResolution {
		if (probeError != null && probeError != "") {
			return {
				remoteHasDoltData: true,
				note: 'could not verify refs/dolt/data on $syncUrl ($probeError); treating remote as having Dolt history'
			};
		}
		return {remoteHasDoltData: hasData, note: ""};
	}

	/**
		ADR-0002 remote safety chokepoint (`cmd/bd/init_safety.go:CheckRemoteSafety`).

		Evaluates observed remote `refs/dolt/data` presence against caller flags
		without any filesystem or network access. Refusal messages strictly avoid
		echoing any destroy-token value or copy-pasteable destructive command.

		@param input Flag and remote observation state.
		@return Structured action, reason, exit code, and ADR-compliant refusal message.
	**/
	public static function checkRemoteSafety(input:RemoteSafetyInput):RemoteSafetyDecision {
		if (!input.remoteHasDoltData) {
			return {
				action: ActionNoRemoteData,
				reason: "no-remote-data",
				exitCode: 0,
				userMessage: ""
			};
		}

		final userOverride = input.force || input.reinitLocal || input.fromJsonl || input.discardRemote;
		if (!userOverride) {
			return {
				action: ActionBootstrap,
				reason: "bootstrap-from-remote",
				exitCode: 0,
				userMessage: ""
			};
		}

		if (!input.discardRemote) {
			return {
				action: ActionRefuseDivergence,
				reason: "force-without-discard-remote",
				exitCode: EXIT_REMOTE_DIVERGENCE_REFUSED,
				userMessage: refusalMessageDivergence()
			};
		}

		if (!input.isInteractive) {
			if (input.expectedToken == "" || input.destroyToken != input.expectedToken) {
				return {
					action: ActionRequireDestroyToken,
					reason: "destroy-token-missing-or-wrong",
					exitCode: EXIT_DESTROY_TOKEN_MISSING,
					userMessage: refusalMessageTokenMissing()
				};
			}
		}

		return {
			action: ActionProceedWithDivergence,
			reason: "authorized-divergence",
			exitCode: 0,
			userMessage: ""
		};
	}

	/**
		Checks whether a non-interactive `--reinit-local` / `--force` over an
		existing database with issues (`existingIssues > 0`) is authorized by
		`--destroy-token`.

		@param existingIssues Number of existing rows found in `issues`.
		@param prefix Normalized issue prefix used to compute the expected token.
		@param destroyToken Caller-supplied `--destroy-token` value.
		@return `true` when authorized, `false` when exit code `12` must be returned.
	**/
	public static function isLocalReinitTokenAuthorized(existingIssues:Int, prefix:String, destroyToken:String):Bool {
		if (existingIssues <= 0)
			return true;
		final expected = formatDestroyToken(prefix);
		return prefix != "" && destroyToken == expected;
	}

	/**
		Returns the ADR-0002 divergence refusal message (never echoes a destroy
		token or a copy-pasteable destructive command).
	**/
	public static function refusalMessageDivergence():String {
		return "bd init refuses: remote 'origin' already has Dolt history (refs/dolt/data).\n"
			+ "\n"
			+ "  Why: this init mode would create or reuse local history instead of\n"
			+ "       adopting the remote. --force / --reinit-local bypasses only the\n"
			+ "       LOCAL data-safety guard; --from-jsonl selects JSONL as the local\n"
			+ "       source. Neither authorizes silent divergence of remote history.\n"
			+ "\n"
			+ "  Next:\n"
			+ "    Adopt the remote (recommended):\n"
			+ "      bd bootstrap\n"
			+ "\n"
			+ "    Diagnose first:\n"
			+ "      bd doctor\n"
			+ "\n"
			+ "    Overwrite the remote intentionally (destructive):\n"
			+ "      See 'bd help init-safety' for the --discard-remote workflow.";
	}

	/**
		Returns the ADR-0002 missing/wrong destroy-token refusal message for
		`--discard-remote` in non-interactive mode (never echoes the token value).
	**/
	public static function refusalMessageTokenMissing():String {
		return "bd init refuses: --discard-remote requires an explicit destroy-token in non-interactive mode.\n"
			+ "\n"
			+ "  Why: Destructive cross-boundary operations cannot be authorized\n"
			+ "       silently. The token exists so automation has to make a\n"
			+ "       deliberate, project-specific choice.\n"
			+ "\n"
			+ "  Next:\n"
			+ "    See 'bd help init-safety' for the destroy-token format.\n"
			+ "    Or re-run interactively (attached to a TTY) and confirm at the prompt.";
	}

	/**
		Returns the ADR-0002 refusal message when `--reinit-local` / `--force`
		runs non-interactively over existing issues without a valid destroy token.
		Deliberately omits the token value and any copy-pasteable command.
	**/
	public static function refusalMessageLocalReinitTokenMissing(existingIssues:Int):String {
		return
			'bd init refuses: --reinit-local over an existing database ($existingIssues issues) requires an explicit destroy-token in non-interactive mode.\n'
			+ "\n"
			+ "  Why: Re-initializing over existing issues cannot be authorized silently.\n"
			+ "       The token exists so automation has to make a deliberate, project-specific choice.\n"
			+ "\n"
			+ "  Next:\n"
			+ "    See 'bd help init-safety' for the destroy-token format.\n"
			+ "    Or re-run interactively (attached to a TTY) and confirm at the prompt.";
	}

	/**
		Reports whether `cwd` is inside a `.beads` directory segment (e.g.
		`.../.beads` or `.../.beads/subdir`), which `bd init` refuses to prevent
		nested `.beads/.beads/` layouts.

		@param cwd Cleaned current working directory path.
		@return `true` when any path segment equals `.beads`.
	**/
	public static function isInsideBeadsDir(cwd:String):Bool {
		final normalized = StringTools.replace(cwd, "\\", "/");
		for (part in normalized.split("/")) {
			if (part == ".beads")
				return true;
		}
		return false;
	}

	/**
		Reports whether `content` contains `pattern` as an exact trimmed line
		(`cmd/bd/init_stealth.go:containsExactPattern`).

		@param content Existing ignore or exclude file contents.
		@param pattern Exact pattern line to match.
		@return `true` when an exact line match exists.
	**/
	public static function containsExactPattern(content:String, pattern:String):Bool {
		for (line in content.split("\n")) {
			if (goTrimSpace(line) == pattern)
				return true;
		}
		return false;
	}

	/**
		Computes the updated `.beads/.gitignore` text: creates from
		`BEADS_GITIGNORE_TEMPLATE` when absent, or appends only missing required
		patterns while preserving existing user customizations.

		@param existing Current file text, or `null` when the file does not exist.
		@return Updated file contents (or `null` when no change is required).
	**/
	public static function mergeBeadsGitignore(existing:Null<String>):Null<String> {
		if (existing == null)
			return BEADS_GITIGNORE_TEMPLATE;
		final missing = new Array<String>();
		for (pattern in BEADS_GITIGNORE_REQUIRED_PATTERNS) {
			if (!containsExactPattern(existing, pattern))
				missing.push(pattern);
		}
		if (missing.length == 0)
			return null;
		final buf = new StringBuf();
		buf.add(existing);
		if (existing.length > 0 && !StringTools.endsWith(existing, "\n"))
			buf.add("\n");
		buf.add("\n# Added by bd init\n");
		for (pattern in missing) {
			buf.add(pattern);
			buf.add("\n");
		}
		return buf.toString();
	}

	/**
		Computes the updated project-root `.gitignore` text by appending any
		missing `PROJECT_GITIGNORE_PATTERNS` under `PROJECT_GITIGNORE_HEADER`.

		@param existing Current `.gitignore` text, or `null` when absent.
		@return Updated file contents, or `null` when all patterns are already present.
	**/
	public static function mergeProjectGitignore(existing:Null<String>):Null<String> {
		final base = existing == null ? "" : existing;
		final missing = new Array<String>();
		for (pattern in PROJECT_GITIGNORE_PATTERNS) {
			if (!containsExactPattern(base, pattern))
				missing.push(pattern);
		}
		if (missing.length == 0)
			return null;
		final buf = new StringBuf();
		buf.add(base);
		if (base.length > 0 && !StringTools.endsWith(base, "\n"))
			buf.add("\n");
		if (base.length > 0)
			buf.add("\n");
		buf.add(PROJECT_GITIGNORE_HEADER);
		buf.add("\n");
		for (pattern in missing) {
			buf.add(pattern);
			buf.add("\n");
		}
		return buf.toString();
	}

	/**
		Merges `patterns` into `.git/info/exclude` under `header`, appending only
		patterns not already present as exact lines (`cmd/bd/init_stealth.go:addExcludePatterns`).

		@param existing Existing `.git/info/exclude` content (empty string when absent).
		@param header Comment header placed above newly added patterns.
		@param patterns Ordered ignore patterns to ensure.
		@return Added pattern list and resulting file content.
	**/
	public static function mergeExcludePatterns(existing:String, header:String, patterns:Array<String>):ExcludeMergeOutcome {
		final added = new Array<String>();
		for (p in patterns) {
			if (!containsExactPattern(existing, p))
				added.push(p);
		}
		if (added.length == 0)
			return {added: [], content: existing};
		final buf = new StringBuf();
		buf.add(existing);
		if (existing.length > 0 && !StringTools.endsWith(existing, "\n"))
			buf.add("\n");
		buf.add("\n");
		buf.add(header);
		buf.add("\n");
		for (p in added) {
			buf.add(p);
			buf.add("\n");
		}
		return {added: added, content: buf.toString()};
	}

	/**
		Strips the bd-managed section (`PROJECT_GITIGNORE_HEADER` + directly
		following managed patterns) from a project-root `.gitignore`, signaling
		file removal when no other content remains (`removeBeadsProjectGitignoreSection`).

		@param existing Existing project-root `.gitignore` content.
		@return Outcome indicating whether the file changed, should be removed, and new text.
	**/
	public static function stripBeadsProjectGitignoreSection(existing:String):GitignoreStripOutcome {
		final managed = new Map<String, Bool>();
		for (p in PROJECT_GITIGNORE_PATTERNS)
			managed.set(p, true);

		final lines = existing.split("\n");
		final out = new Array<String>();
		var changed = false;
		var i = 0;
		while (i < lines.length) {
			if (goTrimSpace(lines[i]) == PROJECT_GITIGNORE_HEADER) {
				changed = true;
				if (out.length > 0 && goTrimSpace(out[out.length - 1]) == "")
					out.pop();
				i++;
				while (i < lines.length && managed.exists(goTrimSpace(lines[i])))
					i++;
				continue;
			}
			out.push(lines[i]);
			i++;
		}
		if (!changed)
			return {changed: false, removeFile: false, content: existing};
		final joined = out.join("\n");
		if (goTrimSpace(joined) == "")
			return {changed: true, removeFile: true, content: ""};
		return {changed: true, removeFile: false, content: joined};
	}

	/**
		Renders the initial `.beads/config.yaml` template (`cmd/bd/init_templates.go:renderInitConfigYAML`).

		@param prefix Issue prefix (uncommented only in `noDbMode`).
		@param noDbMode Whether JSONL-only `--no-db` mode is active.
		@return Full YAML document text.
	**/
	public static function renderInitConfigYaml(prefix:String, noDbMode:Bool):String {
		final noDbLine = noDbMode ? "no-db: true  # JSONL-only mode, no database" : "# no-db: false";
		final prefixLine = (noDbMode && prefix != "") ? 'issue-prefix: ${Json.stringify(prefix)}' : "# issue-prefix: \"\"";
		return "# Beads Configuration File\n"
			+ "# This file configures default behavior for all bd commands in this repository\n"
			+ "# All settings can also be set via environment variables (BD_* prefix)\n"
			+ "# or overridden with command-line flags\n"
			+ "\n"
			+ "# Issue prefix for this repository (used by bd init)\n"
			+ "# If not set, bd init will auto-detect from directory name\n"
			+ "# Example: issue-prefix: \"myproject\" creates issues like \"myproject-1\", \"myproject-2\", etc.\n"
			+ '$prefixLine\n'
			+ "\n"
			+ "# Use no-db mode: JSONL-only, no Dolt database\n"
			+ "# When true, .beads/issues.jsonl is the only local store\n"
			+ '$noDbLine\n'
			+ "\n"
			+ "# Enable JSON output by default\n"
			+ "# json: false\n"
			+ "\n"
			+ "# Feedback title formatting for mutating commands (create/update/close/dep/edit)\n"
			+ "# 0 = hide titles, N > 0 = truncate to N characters\n"
			+ "# output:\n"
			+ "#   title-length: 255\n"
			+ "\n"
			+ "# Default actor for audit trails (overridden by BEADS_ACTOR or --actor)\n"
			+ "# actor: \"\"\n"
			+ "\n"
			+ "# Optional JSONL sidecar for explicit agent/tool interaction audit records.\n"
			+ "# Issue history is always recorded in the database and is visible with\n"
			+ "# bd history <id> --events; this only controls .beads/interactions.jsonl.\n"
			+ "# audit:\n"
			+ "#   enabled: false\n"
			+ "\n"
			+ "# Export events (audit trail) to .beads/events.jsonl on each flush/sync\n"
			+ "# When enabled, new events are appended incrementally using a high-water mark.\n"
			+ "# Use 'bd export --events' to trigger manually regardless of this setting.\n"
			+ "# events-export: false\n"
			+ "\n"
			+ "# Multi-repo configuration (experimental - bd-307)\n"
			+ "# Allows hydrating from multiple repositories and routing writes to the correct database\n"
			+ "# repos:\n"
			+ "#   primary: \".\"  # Primary repo (where this database lives)\n"
			+ "#   additional:   # Additional repos to hydrate from (read-only)\n"
			+ "#     - ~/beads-planning  # Personal planning repo\n"
			+ "#     - ~/work-planning   # Work planning repo\n"
			+ "\n"
			+ "# Dolt-native backup (periodic backup for off-machine recovery)\n"
			+ "# This is full database backup only. Cross-machine sync uses Dolt remotes.\n"
			+ "# backup:\n"
			+ "#   enabled: false     # Disable auto-backup entirely\n"
			+ "#   interval: 15m      # Minimum time between auto-backups\n"
			+ "#   git-push: false    # Disable git push (backup locally only)\n"
			+ "#   git-repo: \"\"       # Separate git repo for backups (default: project repo)\n"
			+ "\n"
			+ "# Optional JSONL auto-export for viewers, interchange, and issue-level migration.\n"
			+ "# Disabled by default; enable only when an integration needs fresh .beads/issues.jsonl.\n"
			+ "# Use relative paths under .beads/ for JSONL import/export filenames.\n"
			+ "# export:\n"
			+ "#   auto: false\n"
			+ "#   path: issues.jsonl\n"
			+ "#   interval: 60s\n"
			+ "#   git-add: false\n"
			+ "# import:\n"
			+ "#   path: issues.jsonl\n"
			+ "\n"
			+ "# Integration settings (access with 'bd config get/set')\n"
			+ "# Non-secret keys (stored in the database):\n"
			+ "# - jira.url, jira.project\n"
			+ "# - linear.team_id\n"
			+ "# - github.org, github.repo\n"
			+ "#\n"
			+ "# Secret keys (stored in this file but prefer env vars to avoid git exposure):\n"
			+ "# - linear.api_key  → use LINEAR_API_KEY env var instead\n"
			+ "# - github.token    → use GITHUB_TOKEN env var instead\n";
	}

	/**
		Upserts a top-level or one-level-dotted YAML scalar key (such as
		`no-git-ops` or `agents.file`) inside `.beads/config.yaml` while
		preserving comments and unrelated lines.

		@param content Existing YAML file text.
		@param key Top-level key (e.g. `"no-git-ops"`) or dotted key (e.g. `"agents.file"`).
		@param renderedValue Pre-formatted YAML scalar value (e.g. `"true"` or `'"BEADS.md"'`).
		@return Updated YAML document text.
	**/
	public static function upsertYamlKey(content:String, key:String, renderedValue:String):String {
		final dot = key.indexOf(".");
		if (dot < 0)
			return upsertTopLevelYamlKey(content, key, renderedValue);
		final section = key.substr(0, dot);
		final child = key.substr(dot + 1);
		final lines = content.split("\n");
		final out = new Array<String>();
		var inSection = false;
		var sectionSeen = false;
		var updated = false;
		for (i in 0...lines.length) {
			final line = lines[i];
			final trimmed = goTrimSpace(line);
			final isTopLevel = line.length > 0 && line.charAt(0) != " " && line.charAt(0) != "\t" && !StringTools.startsWith(trimmed, "#");
			if (isTopLevel) {
				if (inSection && !updated) {
					out.push('  $child: $renderedValue');
					updated = true;
				}
				inSection = trimmed == '$section:';
				if (inSection)
					sectionSeen = true;
				out.push(line);
				continue;
			}
			if (inSection && !StringTools.startsWith(trimmed, "#") && StringTools.startsWith(trimmed, '$child:')) {
				out.push('  $child: $renderedValue');
				updated = true;
				continue;
			}
			out.push(line);
		}
		if (inSection && !updated) {
			out.push('  $child: $renderedValue');
			updated = true;
		}
		if (!sectionSeen) {
			if (out.length > 0 && out[out.length - 1] != "")
				out.push("");
			out.push('$section:');
			out.push('  $child: $renderedValue');
		}
		var result = out.join("\n");
		if (!StringTools.endsWith(result, "\n"))
			result += "\n";
		return result;
	}

	/** Replaces or appends a top-level YAML scalar key while leaving comments intact. */
	static function upsertTopLevelYamlKey(content:String, key:String, renderedValue:String):String {
		final lines = content.split("\n");
		final out = new Array<String>();
		var replaced = false;
		for (line in lines) {
			final trimmed = goTrimSpace(line);
			final isTopLevel = line.length > 0 && line.charAt(0) != " " && line.charAt(0) != "\t";
			if (isTopLevel && !StringTools.startsWith(trimmed, "#") && StringTools.startsWith(trimmed, '$key:')) {
				if (!replaced) {
					out.push('$key: $renderedValue');
					replaced = true;
				}
				continue;
			}
			out.push(line);
		}
		if (!replaced) {
			if (out.length > 0 && out[out.length - 1] == "")
				out.pop();
			if (out.length > 0 && out[out.length - 1] != "")
				out.push("");
			out.push('$key: $renderedValue');
		}
		var result = out.join("\n");
		if (!StringTools.endsWith(result, "\n"))
			result += "\n";
		return result;
	}

	/**
		Renders `.beads/metadata.json` for embedded mode in upstream's exact
		`configfile.Config` field order (2-space indented JSON with trailing
		newline), preserving any optional integer or version fields already present.

		@param doltDatabase Embedded Dolt database name (e.g. `"demo"`).
		@param projectId Workspace UUIDv4 project identity (omitted if empty).
		@param existingFields Optional existing decoded fields to preserve (`deletions_retention_days`, `stale_closed_issues_days`, `last_bd_version`, `global_dolt_database`, `global_project_id`).
		@return Pretty-printed JSON string terminated by `\n`.
	**/
	public static function renderEmbeddedMetadataJson(doltDatabase:String, projectId:String, ?existingFields:Map<String, String>):String {
		final lines = new Array<String>();
		lines.push('  "database": "dolt"');
		lines.push('  "backend": "dolt"');
		if (existingFields != null) {
			final ret = existingFields.get("deletions_retention_days");
			if (ret != null && ret != "" && ret != "0")
				lines.push('  "deletions_retention_days": $ret');
		}
		lines.push('  "dolt_mode": "embedded"');
		lines.push('  "dolt_database": ${Json.stringify(doltDatabase)}');
		if (projectId != "")
			lines.push('  "project_id": ${Json.stringify(projectId)}');
		if (existingFields != null) {
			final globalDb = existingFields.get("global_dolt_database");
			if (globalDb != null && globalDb != "")
				lines.push('  "global_dolt_database": ${Json.stringify(globalDb)}');
			final globalPid = existingFields.get("global_project_id");
			if (globalPid != null && globalPid != "")
				lines.push('  "global_project_id": ${Json.stringify(globalPid)}');
			final staleDays = existingFields.get("stale_closed_issues_days");
			if (staleDays != null && staleDays != "" && staleDays != "0")
				lines.push('  "stale_closed_issues_days": $staleDays');
			final lastVer = existingFields.get("last_bd_version");
			if (lastVer != null && lastVer != "")
				lines.push('  "last_bd_version": ${Json.stringify(lastVer)}');
		}
		return "{\n" + lines.join(",\n") + "\n}\n";
	}

	/**
		Strips `bd dolt push` directives from an `AGENTS.md` template body when
		no Dolt remote is configured (`internal/templates/agents/render.go:stripDoltPushReferences`).

		@param body Raw template section body without markers.
		@return Body with `bd dolt push` lines removed.
	**/
	public static function stripDoltPushReferences(body:String):String {
		final padded = StringTools.replace('\n$body\n', "\n   bd dolt push\n", "\n");
		final unwrapped = padded.substr(1, padded.length - 2);
		return StringTools.replace(unwrapped, "- Use `bd dolt push`/`bd dolt pull` for remote sync\n", "");
	}

	/**
		Computes the first 8 lowercase hex characters of SHA-256 over `body`,
		matching `internal/templates/agents/render.go:computeHash`.

		@param body Rendered section body without markers.
		@return 8-character lowercase hex digest prefix.
	**/
	public static function computeAgentsSectionHash(body:String):String {
		return Sha256.make(Bytes.ofString(body)).toHex().substr(0, 8);
	}

	/**
		Renders the managed `AGENTS.md` section body for `profile` and `opts`
		without surrounding HTML markers.

		@param profile `"minimal"` or `"full"` (defaults to `"full"` for any non-minimal value, matching upstream).
		@param opts Conditional rendering options (`hasRemote`, `noPush`).
		@return Rendered markdown section body.
	**/
	public static function agentsTemplateBody(profile:String, opts:AgentsRenderOpts):String {
		var body = profile == "minimal" ? BEADS_SECTION_MINIMAL_BODY : BEADS_SECTION_FULL_BODY;
		if (!opts.hasRemote || opts.noPush)
			body = stripDoltPushReferences(body);
		return body;
	}

	/**
		Renders the complete versioned `<!-- BEGIN BEADS INTEGRATION ... -->`
		section for `AGENTS.md` (`agents.RenderSectionWithOpts`).

		@param profile `"minimal"` or `"full"`.
		@param opts Conditional rendering options (`hasRemote`, `noPush`).
		@return Marker-wrapped markdown section ending with `\n`.
	**/
	public static function renderAgentsSection(profile:String, opts:AgentsRenderOpts):String {
		final normalized = profile == "minimal" ? "minimal" : "full";
		final body = agentsTemplateBody(normalized, opts);
		final hash = computeAgentsSectionHash(body);
		final begin = '<!-- BEGIN BEADS INTEGRATION v:$AGENTS_MARKER_VERSION profile:$normalized hash:$hash -->';
		return '$begin\n$body\n<!-- END BEADS INTEGRATION -->\n';
	}

	/**
		Parses metadata (`v`, `profile`, `hash`) from a `<!-- BEGIN BEADS INTEGRATION ... -->`
		marker line (`agents.ParseMarker`).

		@param line Marker line (may contain trailing lines; only the first line is inspected).
		@return Parsed metadata, or `null` when `line` is not a valid begin marker.
	**/
	public static function parseAgentsMarker(line:String):Null<AgentsSectionMeta> {
		final nl = line.indexOf("\n");
		final first = goTrimSpace(nl >= 0 ? line.substr(0, nl) : line);
		final prefix = "<!-- BEGIN BEADS INTEGRATION";
		if (!StringTools.startsWith(first, prefix))
			return null;
		var inner = first.substr(prefix.length);
		if (StringTools.endsWith(inner, "-->"))
			inner = inner.substr(0, inner.length - 3);
		inner = goTrimSpace(inner);
		var version = 0;
		var profile = "";
		var hash = "";
		if (inner != "") {
			for (rawPart in inner.split(" ")) {
				final part = goTrimSpace(rawPart);
				if (part == "")
					continue;
				final colon = part.indexOf(":");
				if (colon <= 0)
					continue;
				final k = part.substr(0, colon);
				final v = part.substr(colon + 1);
				switch k {
					case "v":
						final parsed = Std.parseInt(v);
						if (parsed != null)
							version = parsed;
					case "profile":
						profile = v;
					case "hash":
						hash = v;
					case _:
				}
			}
		}
		return {version: version, profile: profile, hash: hash};
	}

	/**
		Replaces an existing beads integration section in `content` with a
		freshly rendered section for `profile` and `opts` (`agents.ReplaceSectionWithOpts`).

		@param content Existing file text.
		@param profile Target profile (`"minimal"` or `"full"`).
		@param opts Conditional rendering options.
		@return `AgentsReplaced`, `AgentsNoSection`, or `AgentsMalformed`.
	**/
	public static function replaceAgentsSection(content:String, profile:String, opts:AgentsRenderOpts):AgentsReplaceOutcome {
		final beginIdx = content.indexOf("<!-- BEGIN BEADS INTEGRATION");
		if (beginIdx < 0)
			return AgentsNoSection;
		final endMarker = "<!-- END BEADS INTEGRATION -->";
		final endIdx = content.indexOf(endMarker);
		if (endIdx < 0)
			return AgentsMalformed('malformed beads section markers: BEGIN marker at offset $beginIdx but no END marker');
		if (endIdx < beginIdx)
			return AgentsMalformed('malformed beads section markers: END marker at offset $endIdx before BEGIN at $beginIdx');

		final normalized = profile == "minimal" ? "minimal" : "full";
		final meta = parseAgentsMarker(content.substr(beginIdx));
		final expectedHash = computeAgentsSectionHash(agentsTemplateBody(normalized, opts));
		if (meta != null && meta.hash == expectedHash && meta.profile == normalized)
			return AgentsReplaced(content, false);

		var endOfEnd = endIdx + endMarker.length;
		if (endOfEnd < content.length && content.charAt(endOfEnd) == "\n")
			endOfEnd++;
		final replaced = content.substr(0, beginIdx) + renderAgentsSection(normalized, opts) + content.substr(endOfEnd);
		return AgentsReplaced(replaced, true);
	}

	/**
		Computes the new contents of an `AGENTS.md` file (or custom agents file)
		during `bd init`, preserving an existing `full` profile when `minimal` is
		requested (`cmd/bd/init_agent.go:updateAgentFile`).

		@param existing Existing file text, or `null` when creating the file.
		@param customTemplate Custom template file text, or `null` to use the embedded default.
		@param requestedProfile `"minimal"` or `"full"` (empty defaults to `"minimal"`).
		@param opts Conditional rendering options.
		@return Structured update outcome with new text, whether modified, status message, or error.
	**/
	public static function applyAgentsUpdate(existing:Null<String>, customTemplate:Null<String>, requestedProfile:String, opts:AgentsRenderOpts):{
		final ok:Bool;
		final content:String;
		final changed:Bool;
		final created:Bool;
		final preservedFull:Bool;
		final error:String;
	} {
		final profile = requestedProfile == "" ? "minimal" : requestedProfile;
		if (existing == null) {
			var newContent = customTemplate != null ? customTemplate : (AGENTS_DEFAULT_PREAMBLE
				+ renderAgentsSection("full", {hasRemote: true, noPush: false}));
			if (newContent.indexOf("BEGIN BEADS INTEGRATION") >= 0) {
				switch replaceAgentsSection(newContent, profile, opts) {
					case AgentsReplaced(replaced, true):
						newContent = replaced;
					case _:
				}
			}
			return {
				ok: true,
				content: newContent,
				changed: true,
				created: true,
				preservedFull: false,
				error: ""
			};
		}

		final beginIdx = existing.indexOf("<!-- BEGIN BEADS INTEGRATION");
		if (beginIdx >= 0) {
			var effectiveProfile = profile;
			var preservedFull = false;
			final existingMeta = parseAgentsMarker(existing.substr(beginIdx));
			if (existingMeta != null && existingMeta.profile == "full" && profile == "minimal") {
				effectiveProfile = "full";
				preservedFull = true;
			}
			return switch replaceAgentsSection(existing, effectiveProfile, opts) {
				case AgentsReplaced(updated, changed):
					{
						ok: true,
						content: updated,
						changed: changed,
						created: false,
						preservedFull: preservedFull,
						error: ""
					};
				case AgentsMalformed(message):
					{
						ok: false,
						content: existing,
						changed: false,
						created: false,
						preservedFull: preservedFull,
						error: message
					};
				case AgentsNoSection:
					{
						ok: false,
						content: existing,
						changed: false,
						created: false,
						preservedFull: preservedFull,
						error: "no beads section markers found"
					};
			};
		}

		var appended = existing;
		if (appended.length > 0 && !StringTools.endsWith(appended, "\n"))
			appended += "\n";
		appended += "\n" + renderAgentsSection(profile, opts);
		return {
			ok: true,
			content: appended,
			changed: true,
			created: false,
			preservedFull: false,
			error: ""
		};
	}

	/**
		Reports whether `rawUrl` looks like a git code-hosting repository rather
		than a Dolt data remote (`cmd/bd/bootstrap.go:isGitCodeRepoURL`).

		@param rawUrl Remote URL configured in `sync.remote`.
		@return `true` when `rawUrl` targets a code forge or ends with `.git`.
	**/
	public static function isGitCodeRepoUrl(rawUrl:String):Bool {
		for (prefix in ["dolthub://", "s3://", "gs://", "az://", "file://"]) {
			if (StringTools.startsWith(rawUrl, prefix))
				return false;
		}
		if (StringTools.endsWith(rawUrl.toLowerCase(), ".git"))
			return true;
		final host = urlHostname(rawUrl);
		return switch host {
			case "github.com" | "gitlab.com" | "bitbucket.org" | "codeberg.org": true;
			case _: StringTools.endsWith(host, ".github.com") || StringTools.endsWith(host, ".gitlab.com");
		};
	}

	/**
		Extracts the lowercase hostname from a URL (`scheme://[user@]host[:port]/path`
		or SCP `git@host:path`) without importing `net/url` (`cmd/bd/bootstrap.go:urlHostname`).

		@param rawUrl Raw remote URL.
		@return Lowercase hostname, or `""` when unrecognized.
	**/
	public static function urlHostname(rawUrl:String):String {
		final sep = rawUrl.indexOf("://");
		if (sep >= 0) {
			var rest = rawUrl.substr(sep + 3);
			final at = rest.indexOf("@");
			if (at >= 0)
				rest = rest.substr(at + 1);
			final slash = rest.indexOf("/");
			if (slash >= 0)
				rest = rest.substr(0, slash);
			final colon = rest.indexOf(":");
			if (colon >= 0)
				rest = rest.substr(0, colon);
			return rest.toLowerCase();
		}
		final at = rawUrl.indexOf("@");
		if (at >= 0) {
			final rest = rawUrl.substr(at + 1);
			final colon = rest.indexOf(":");
			if (colon >= 0)
				return rest.substr(0, colon).toLowerCase();
		}
		return "";
	}

	/**
		Infers the issue prefix for `bd bootstrap` from config `issue-prefix`,
		falling back to the directory name of the repository root, normalized
		identically to `bd init`.

		@param configuredPrefix Value of `issue-prefix` in `config.yaml`.
		@param fallbackDirName Basename of the repository root directory.
		@return Normalized prefix (defaults to `"bd"` if empty).
	**/
	public static function inferBootstrapPrefix(configuredPrefix:String, fallbackDirName:String):String {
		final candidate = goTrimSpace(configuredPrefix) != "" ? goTrimSpace(configuredPrefix) : goTrimSpace(fallbackDirName);
		final normalized = normalizeIssuePrefix(candidate);
		return normalized != "" ? normalized : "bd";
	}
}
