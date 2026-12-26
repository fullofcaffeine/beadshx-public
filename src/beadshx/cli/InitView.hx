package beadshx.cli;

import beadshx.cli.CatalogViews.CatalogField;
import beadshx.cli.CatalogViews.CatalogJson;
import beadshx.cli.CatalogViews.field;
import beadshx.cli.CatalogViews.renderCatalogJson;
import beadshx.cli.InitRules.BootstrapPlan;

/**
	Pure, target-neutral help pages, human diagnostics, and JSON renderers for
	`bd init` and `bd bootstrap`.

	Why: isolates all human and JSON formatting from native filesystem, git, and
	Dolt handles so every message and ADR-0002 no-echo guarantee can be verified
	under Haxe `--interp`.
**/
final class InitView {
	/**
		Renders the `bd init --help` page matching pinned upstream Beads v1.2.1.

		@param globalFlags Formatted global flags block from `Application`.
		@return Complete help output string.
	**/
	public static function initHelp(globalFlags:String):String {
		return "Initialize bd in the current directory by creating a .beads/ directory\n"
			+ "and its storage (a Dolt database by default). Optionally specify a custom issue prefix.\n"
			+ "\n"
			+ "Dolt is the default and only supported storage backend, with full version\n"
			+ "control (history, branching, sync).\n"
			+ "\n"
			+ "Use --database to specify an existing server database name, overriding the\n"
			+ "default prefix-based naming. This is useful when an external tool (e.g. an orchestrator)\n"
			+ "has already created the database.\n"
			+ "\n"
			+ "With --stealth: configures per-repository git settings for invisible beads usage:\n"
			+ "  • .git/info/exclude to prevent beads files from being committed\n"
			+ "  Perfect for personal use without affecting repo collaborators.\n"
			+ "  To set up a specific AI tool, run: bd setup <claude|cursor|aider|...> --stealth\n"
			+ "\n"
			+ "By default, beads uses an embedded Dolt engine (no external server needed).\n"
			+ "Pass --server to use an external dolt sql-server instead. In server mode,\n"
			+ "set connection details with --server-host, --server-port, and --server-user.\n"
			+ "Password should be set via BEADS_DOLT_PASSWORD environment variable.\n"
			+ "\n"
			+ "Auto-export is optional. When enabled, bd exports issues to\n"
			+ ".beads/issues.jsonl after write commands (throttled to once per 60s). This is\n"
			+ "for viewers (bv), interchange, and issue-level migration; not backup.\n"
			+ "Cross-machine sync and backups use Dolt remotes/backups, not JSONL import/export.\n"
			+ "To enable: bd config set export.auto true\n"
			+ "\n"
			+ "Non-interactive mode (--non-interactive or BD_NON_INTERACTIVE=1):\n"
			+ "  Skips all interactive prompts, using sensible defaults:\n"
			+ "  • Role defaults to \"maintainer\" (override with --role)\n"
			+ "  • Fork exclude auto-configured when fork detected\n"
			+ "  • Auto-export left at default (disabled)\n"
			+ "  • --contributor and --team flags are rejected (wizards require interaction)\n"
			+ "  Also auto-detected when stdin is not a terminal or CI=true is set.\n"
			+ "\n"
			+ "Usage:\n"
			+ "  bd init [flags]\n"
			+ "\n"
			+ "Flags:\n"
			+ "      --agents-file string                                 Custom filename for agent instructions (default: AGENTS.md)\n"
			+
			"      --agents-profile string                              AGENTS.md profile: 'minimal' (default, pointer to bd prime) or 'full' (complete command reference)\n"
			+ "      --agents-template string                             Path to custom AGENTS.md template (overrides embedded default)\n"
			+
			"      --backend string                                     Storage backend: dolt (default). Removed backends (postgres, mysql, sqlite) print migration guidance.\n"
			+ "      --contributor                                        Run OSS contributor setup wizard\n"
			+
			"      --debug                                              Run the managed Dolt sql-server with --loglevel=debug and CPU profiling (--prof cpu). Persisted to config.yaml as dolt.debug. No effect on externally-managed servers.\n"
			+
			"      --destroy-token string                               Explicit confirmation token for destructive re-init in non-interactive mode (format: 'DESTROY-<prefix>')\n"
			+
			"      --discard-remote                                     Authorize discarding the configured remote's Dolt history when re-initializing. Requires --destroy-token in non-interactive mode; see 'bd help init-safety'.\n"
			+
			"      --external                                           Server is externally managed (skip server startup); use with --shared-server or --server\n"
			+
			"      --force                                              Deprecated alias for --reinit-local. Bypasses only the LOCAL data-safety guard; does NOT authorize remote divergence (see 'bd help init-safety').\n"
			+
			"      --from-jsonl                                         Import issues from configured import.path; refuses remote history unless --discard-remote authorizes replacement\n"
			+ "  -h, --help                                               help for init\n"
			+
			"      --init-if-missing                                    If the workspace is already initialized, skip init and exit 0 instead of failing (idempotent init for scaffolds)\n"
			+ "      --non-interactive                                    Skip all interactive prompts (auto-detected in CI or non-TTY environments)\n"
			+ "  -p, --prefix string                                      Issue prefix (default: current directory name)\n"
			+
			"      --proxied-server                                     [EXPERIMENTAL] Use a per-workspace proxied dolt sql-server (proxy + child dolt) rooted at .beads/dolt\n"
			+ "  -q, --quiet                                              Suppress output (quiet mode)\n"
			+
			"      --reinit-local                                       Re-initialize local .beads/ over existing local data. Does NOT authorize remote divergence; see --discard-remote.\n"
			+ "      --remote string                                      Dolt remote URL to clone from and persist as sync.remote\n"
			+ "      --role string                                        Set beads role without prompting: \"maintainer\" or \"contributor\"\n"
			+ "      --server                                             Use external dolt sql-server instead of embedded engine\n"
			+ "      --server-host string                                 Dolt server host (default: 127.0.0.1)\n"
			+ "      --server-port int                                    Dolt server port (default: 3307)\n"
			+
			"      --server-socket string                               Unix domain socket path (overrides host/port; pass '' to ignore an ambient BEADS_DOLT_SERVER_SOCKET and use TCP)\n"
			+
			"      --server-tls                                         Require TLS for the init-time Dolt server connection (overrides BEADS_DOLT_SERVER_TLS for this run; not persisted - set the env var or credentials file for later commands)\n"
			+ "      --server-user string                                 Dolt server MySQL user (default: root)\n"
			+ "      --setup-exclude                                      Configure .git/info/exclude to keep beads files local (for forks)\n"
			+
			"      --shared-server                                      Enable shared Dolt server mode (all projects share one server at ~/.beads/shared-server/)\n"
			+ "      --skip-agents                                        Skip AGENTS.md and Claude/Codex/Cursor setup generation\n"
			+ "      --skip-hooks                                         Skip git hooks installation\n"
			+ "      --stealth                                            Enable stealth mode: global gitattributes and gitignore, no local repo tracking\n"
			+ "      --team                                               Run team workflow setup wizard\n"
			+
			"      --team-server                                        [EXPERIMENTAL] The shared database's schema is managed by beads-team-server (bts): bd never creates the database or runs schema migrations, only verifies the schema version (proxied-server mode only). Not related to --team.\n"
			+ "\n"
			+ globalFlags;
	}

	/**
		Renders the `bd bootstrap --help` page matching pinned upstream Beads v1.2.1.

		@param globalFlags Formatted global flags block from `Application`.
		@return Complete help output string.
	**/
	public static function bootstrapHelp(globalFlags:String):String {
		return "Bootstrap sets up the beads database without destroying existing data.\n"
			+ "Unlike 'bd init --force', bootstrap will never delete existing issues.\n"
			+ "\n"
			+ "Bootstrap auto-detects the right action:\n"
			+ "  • If sync.remote is configured: clones from the remote\n"
			+ "  • If git origin has Dolt data (refs/dolt/data): clones from git and wires origin for future push/pull\n"
			+ "  • If .beads/backup/*.jsonl exists: restores from backup\n"
			+ "  • If .beads/issues.jsonl exists: imports from git-tracked JSONL\n"
			+ "  • If no database exists: creates a fresh one\n"
			+ "  • If database already exists: validates and reports status\n"
			+ "\n"
			+ "This is the recommended command for:\n"
			+ "  • Setting up beads on a fresh clone\n"
			+ "  • Recovering after moving to a new machine\n"
			+ "  • Repairing a broken database configuration\n"
			+ "\n"
			+ "Non-interactive mode (--non-interactive, --yes/-y, or BD_NON_INTERACTIVE=1):\n"
			+ "  Skips the confirmation prompt before executing the bootstrap plan.\n"
			+ "  Also auto-detected when stdin is not a terminal or CI=true is set.\n"
			+ "\n"
			+ "Usage:\n"
			+ "  bd bootstrap [flags]\n"
			+ "\n"
			+ "Examples:\n"
			+ "  bd bootstrap              # Auto-detect and set up\n"
			+ "  bd bootstrap --dry-run    # Show what would be done\n"
			+ "  bd bootstrap --json       # Output plan as JSON\n"
			+ "  bd bootstrap --yes        # Skip confirmation prompt\n"
			+ "\n"
			+ "Flags:\n"
			+ "      --dry-run           Show what would be done without doing it\n"
			+ "  -h, --help              help for bootstrap\n"
			+ "      --non-interactive   Alias for --yes\n"
			+ "  -y, --yes               Skip confirmation prompts (for CI/automation)\n"
			+ "\n"
			+ globalFlags;
	}

	/**
		Renders the deprecation warning emitted when `--force` is passed instead
		of `--reinit-local`.
	**/
	public static function forceDeprecationWarning():String {
		return "Warning: --force is deprecated; use --reinit-local instead (see 'bd help init-safety').\n";
	}

	/**
		Renders the existing-database refusal message when `bd init` is invoked
		on an already-initialized directory without `--reinit-local` or
		`--init-if-missing`.

		@param location Path of the existing `.beads` / Dolt database detected.
		@return Formatted refusal message.
	**/
	public static function existingDatabaseError(location:String):String {
		return 'beads is already initialized ($location).\n'
			+ "  To avoid losing existing issues, bd init refuses to overwrite an existing database.\n"
			+ "  Next:\n"
			+ "    Check workspace health:  bd doctor\n"
			+ "    Skip if initialized:     bd init --init-if-missing\n"
			+ "    Re-initialize locally:   bd init --reinit-local (see 'bd help init-safety')";
	}

	/**
		Renders the final human-readable success banner printed by `bd init` when
		`--quiet` is not set.

		@param prefix Normalized issue prefix.
		@param databaseName Dolt database name.
		@param stealth Whether `--stealth` mode was enabled.
		@param hooksInstalled Whether git hooks were installed.
		@param agentsFile Updated agent instructions file name, or `""` when skipped.
		@param importedCount Number of issues imported via `--from-jsonl`.
		@return Formatted multi-line summary.
	**/
	public static function renderInitSummary(prefix:String, databaseName:String, stealth:Bool, hooksInstalled:Bool, agentsFile:String,
			importedCount:Int):String {
		final buf = new StringBuf();
		buf.add('\n✓ bd initialized successfully!\n\n');
		buf.add('  Backend: dolt (embedded)\n');
		buf.add('  Database: $databaseName\n');
		buf.add('  Issue prefix: $prefix\n');
		buf.add('  Issues will be named: $prefix-<hash> (e.g., $prefix-a3f2dd)\n');
		if (stealth)
			buf.add("  Stealth mode: enabled (.git/info/exclude configured, no-git-ops: true)\n");
		if (hooksInstalled)
			buf.add("  Git hooks: installed (.beads/hooks/)\n");
		if (agentsFile != "")
			buf.add('  Agent instructions: $agentsFile\n');
		if (importedCount > 0)
			buf.add('  Imported issues: $importedCount\n');
		buf.add("\nRun bd quickstart to get started.\n");
		return buf.toString();
	}

	/**
		Renders a `BootstrapPlan` in human-readable form matching upstream's
		`printBootstrapPlan` (`cmd/bd/bootstrap.go:534-558`).

		@param plan Detected bootstrap plan.
		@return Human-readable plan description.
	**/
	public static function renderBootstrapPlanHuman(plan:BootstrapPlan):String {
		return switch plan.action {
			case "none":
				'✓ Database already exists: ${plan.beadsDir}\n  Nothing to do.\n';
			case "sync":
				'Bootstrap plan: clone from remote\n  Remote: ${plan.syncRemote}\n  Database: ${plan.database}\n';
			case "restore":
				'Bootstrap plan: restore from backup\n  Backup dir: ${plan.backupDir}\n';
			case "jsonl-import":
				'Bootstrap plan: import from git-tracked JSONL\n  JSONL file: ${plan.jsonlFile}\n  Database: ${plan.database}\n';
			case "init":
				'Bootstrap plan: create fresh database\n  Database: ${plan.database}\n';
			case _:
				'Bootstrap plan: ${plan.action}\n  Reason: ${plan.reason}\n';
		};
	}

	/**
		Renders a `BootstrapPlan` as 2-space indented JSON matching upstream's
		`BootstrapPlan` struct tags (`action`, `reason`, `beads_dir`, `database`,
		optional `sync_remote`/`backup_dir`/`jsonl_file`, `has_existing`).

		@param plan Detected bootstrap plan.
		@param envelope Whether `BD_JSON_ENVELOPE` is active.
		@return Pretty-printed JSON string terminated by `\n`.
	**/
	public static function renderBootstrapPlanJson(plan:BootstrapPlan, envelope:Bool):String {
		final fields = new Array<CatalogField>();
		fields.push(field("action", JsonText(plan.action)));
		fields.push(field("reason", JsonText(plan.reason)));
		fields.push(field("beads_dir", JsonText(plan.beadsDir)));
		fields.push(field("database", JsonText(plan.database)));
		if (plan.syncRemote != "")
			fields.push(field("sync_remote", JsonText(plan.syncRemote)));
		if (plan.backupDir != "")
			fields.push(field("backup_dir", JsonText(plan.backupDir)));
		if (plan.jsonlFile != "")
			fields.push(field("jsonl_file", JsonText(plan.jsonlFile)));
		fields.push(field("has_existing", JsonNumber(plan.hasExisting ? "true" : "false")));
		if (envelope)
			fields.push(field("schema_version", JsonNumber("1")));
		return renderCatalogJson(JsonObject(fields));
	}

	/**
		Renders the JSON response when `bd bootstrap --json` finds no `.beads`
		directory and no remote `refs/dolt/data` (`cmd/bd/bootstrap.go`).

		@param reason Diagnostic explanation.
		@param suggestion Recommended next command (e.g. `"bd init"`).
		@param envelope Whether `BD_JSON_ENVELOPE` is active.
		@return Pretty-printed JSON string terminated by `\n`.
	**/
	public static function renderNoWorkspaceBootstrapJson(reason:String, suggestion:String, envelope:Bool):String {
		final fields = [
			field("action", JsonText("none")),
			field("reason", JsonText(reason)),
			field("suggestion", JsonText(suggestion))
		];
		if (envelope)
			fields.push(field("schema_version", JsonNumber("1")));
		return renderCatalogJson(JsonObject(fields));
	}
}
