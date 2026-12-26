package beadshx.cli;

import beadshx.cli.MigrateRules.MigrateInspectPlan;

/**
	Exact help pages and human-readable renderers for `bd migrate`,
	`bd migrate schema`, and `bd migrate sync <branch>` (`cmd/bd/migrate.go`).

	Why: isolating help text and terminal output formatting into a target-neutral
	module guarantees byte-for-byte parity with pinned upstream Beads v1.2.1 and
	allows full verification under Haxe `--interp`.
**/
final class MigrateView {
	/**
		Renders `bd migrate --help`, matching pinned upstream Beads v1.2.1 byte-for-byte.

		@param globalFlags Formatted Global Flags section from `Application.upstreamGlobalFlags()`.
		@return Complete help output ending with a newline.
	**/
	public static function migrateHelp(globalFlags:String):String {
		return [
			"Database migration and data transformation commands.",
			"",
			"Without subcommand, checks and updates database metadata to current version.",
			"",
			"Subcommands:",
			"  hooks                            Plan git hook migration to marker-managed format",
			"  issues                           Move issues between repositories",
			"  schema                           Apply pending schema migrations (idempotent)",
			"  sync                             Set up sync.branch workflow for multi-clone setups",
			"  from-server-to-proxied-server           [EXPERIMENTAL] Switch server mode to proxied-server mode",
			"  from-proxied-server-to-server           [EXPERIMENTAL] Switch proxied-server mode to server mode",
			"  from-shared-server-to-proxied-server    [EXPERIMENTAL] Switch shared-server mode to proxied-server mode",
			"  from-proxied-server-to-shared-server    [EXPERIMENTAL] Switch proxied-server mode to shared-server mode",
			"",
			"On a remote-backed database with pending schema migrations bd refuses to",
			"migrate in place (#4259): migrating two clones independently forks the schema",
			"so bd dolt pull can no longer merge — the break is silent and unrecoverable.",
			"Use --force to confirm you are the single designated migrator, after which you",
			"should publish the migrated schema with 'bd dolt push'. The env-var equivalent",
			"BD_ALLOW_REMOTE_MIGRATE=1 remains supported for scripted/CI use.",
			"",
			"",
			"Usage:",
			"  bd migrate [flags]",
			"  bd migrate [command]",
			"",
			"Available Commands:",
			"  from-proxied-server-to-server        [EXPERIMENTAL] Switch a proxied-server repo to server mode",
			"  from-proxied-server-to-shared-server [EXPERIMENTAL] Switch a proxied-server repo back to shared-server mode",
			"  from-server-to-proxied-server        [EXPERIMENTAL] Switch a server-mode repo to proxied-server mode",
			"  from-shared-server-to-proxied-server [EXPERIMENTAL] Switch a shared-server repo to proxied-server mode",
			"  hooks                                Plan or apply git hook migration to marker-managed format",
			"  issues                               Move issues between repositories",
			"  legacy-sqlite                        Read an authenticated legacy SQLite database as JSONL",
			"  schema                               Apply pending schema migrations (idempotent)",
			"  sync                                 Set up sync.branch workflow for multi-clone setups",
			"",
			"Flags:",
			"      --dry-run          Show what would be done without making changes",
			"      --force            Bypass the remote-migrate gate as the single designated migrator (equivalent to BD_ALLOW_REMOTE_MIGRATE=1)",
			"  -h, --help             help for migrate",
			"      --inspect          Show migration plan and database state for AI agent analysis",
			"      --json             Output migration statistics in JSON format",
			"      --update-repo-id   Update repository ID (use after changing git remote)",
			"      --yes              Auto-confirm prompts",
			""
		].join("\n")
			+ "\n"
			+ stripJsonGlobalFlag(globalFlags)
			+ "\nUse \"bd migrate [command] --help\" for more information about a command.\n";
	}

	/**
		Renders `bd migrate schema --help`, matching pinned upstream Beads v1.2.1 byte-for-byte.

		@param globalFlags Formatted Global Flags section from `Application.upstreamGlobalFlags()`.
		@return Complete help output ending with a newline.
	**/
	public static function migrateSchemaHelp(globalFlags:String):String {
		return [
			"Apply pending schema migrations idempotently.",
			"",
			"Schema migrations also run automatically on store open, so this subcommand",
			"is typically a no-op. It exists to make migration explicit and observable",
			"in CI, release gates, and recovery scenarios.",
			"",
			"Example:",
			"  bd migrate schema",
			"  bd migrate schema --json",
			"",
			"Usage:",
			"  bd migrate schema [flags]",
			"",
			"Flags:",
			"      --force   Bypass the remote-migrate gate as the single designated migrator (equivalent to BD_ALLOW_REMOTE_MIGRATE=1)",
			"  -h, --help    help for schema",
			"      --json    Output in JSON format",
			""
		].join("\n") + "\n" + stripJsonGlobalFlag(globalFlags);
	}

	/**
		Renders `bd migrate sync --help`, matching pinned upstream Beads v1.2.1 byte-for-byte.

		@param globalFlags Formatted Global Flags section from `Application.upstreamGlobalFlags()`.
		@return Complete help output ending with a newline.
	**/
	public static function migrateSyncHelp(globalFlags:String):String {
		return [
			"Configure separate branch workflow for multi-clone setups.",
			"",
			"This sets the sync.branch config value so that issue data is committed",
			"to a dedicated branch, keeping your main branch clean.",
			"",
			"Example:",
			"  bd migrate sync beads-sync",
			"",
			"Usage:",
			"  bd migrate sync <branch> [flags]",
			"",
			"Flags:",
			"      --dry-run   Show what would be done without making changes",
			"  -h, --help      help for sync",
			"      --json      Output in JSON format",
			""
		].join("\n") + "\n" + stripJsonGlobalFlag(globalFlags);
	}

	/** Renders human output for `bd migrate` when already at the current version (`migrate.go:139-142`). */
	public static function renderMigrateCurrentHuman(currentVersion:String, styles:TerminalStyles):String {
		return 'Dolt database version: $currentVersion\n' + '${styles.pass.render("✓ Version matches")}\n'
			+ '${styles.pass.render("✓ All metadata fields present")}\n';
	}

	/** Renders human output for `bd migrate --dry-run` (`migrate.go:159-169`). */
	public static function renderMigrateDryRunHuman(needsVersionUpdate:Bool, currentVersion:String, targetVersion:String, needsRepoId:Bool,
			needsCloneId:Bool):String {
		final buf = new StringBuf();
		buf.add("Dry run mode - no changes will be made\n");
		if (needsVersionUpdate)
			buf.add('Would update Dolt version: $currentVersion → $targetVersion\n');
		if (needsRepoId)
			buf.add("Would set repo_id\n");
		if (needsCloneId)
			buf.add("Would set clone_id\n");
		return buf.toString();
	}

	/** Renders human output for `bd migrate --inspect` (`migrate.go:487-491, 559-579`). */
	public static function renderMigrateInspectHuman(plan:MigrateInspectPlan):String {
		if (!plan.dbExists) {
			final warning = plan.warnings.length > 0 ? plan.warnings[0] : "Database does not exist";
			return "\nMigration Inspection\n" + "====================\n" + "Database: missing\n" + '\n⚠ $warning\n';
		}
		final buf = new StringBuf();
		buf.add("\nMigration Inspection\n");
		buf.add("====================\n");
		buf.add('Schema Version: ${plan.schemaVersion}\n');
		buf.add('Issue Count: ${plan.issueCount}\n');
		buf.add("Registered Migrations: 0\n");
		if (plan.warnings.length > 0) {
			buf.add("\nWarnings:\n");
			for (w in plan.warnings)
				buf.add('  ⚠ $w\n');
		}
		if (plan.missingConfig.length > 0) {
			buf.add("\nMissing Config:\n");
			for (k in plan.missingConfig)
				buf.add('  - $k\n');
		}
		buf.add("\n");
		return buf.toString();
	}

	/** Renders human output for `bd migrate --update-repo-id --dry-run` (`migrate.go:381-385`). */
	public static function renderMigrateUpdateRepoIdDryRunHuman(oldDisplay:String, newDisplay:String):String {
		return "Dry run mode - no changes will be made\n"
			+ "Would update repository ID:\n"
			+ '  Old: $oldDisplay\n'
			+ '  New: $newDisplay\n';
	}

	/** Renders the interactive confirmation prompt for `bd migrate --update-repo-id` (`migrate.go:389-402`). */
	public static function renderMigrateUpdateRepoIdConfirmPrompt(oldDisplay:String, newDisplay:String, source:String):String {
		final buf = new StringBuf();
		buf.add("WARNING: Changing repository ID can break sync if other clones exist.\n");
		if (source == MigrateRules.REPO_ID_SOURCE_PATH) {
			buf.add("The new ID is a path hash (this checkout has no origin remote); it is\n");
			buf.add("local to this host but will propagate to every clone on the next sync.\n");
			buf.add("On a synced clone, keep the stored ID instead (see 'bd doctor').\n");
		}
		buf.add("\n");
		buf.add('Current repo ID: $oldDisplay\n');
		buf.add('New repo ID:     $newDisplay\n\n');
		buf.add("Continue? [y/N] ");
		return buf.toString();
	}

	/** Renders human output for successful `bd migrate --update-repo-id` (`migrate.go:447-450`). */
	public static function renderMigrateUpdateRepoIdSuccessHuman(oldDisplay:String, newDisplay:String, styles:TerminalStyles):String {
		return '${styles.pass.render("✓ Repository ID updated")}\n\n' + '  Old: $oldDisplay\n' + '  New: $newDisplay\n';
	}

	/** Renders human output for `bd migrate schema` (`migrate.go:654-659`). */
	public static function renderMigrateSchemaHuman(applied:Int, latestVersion:Int, styles:TerminalStyles):String {
		if (applied == 0)
			return styles.pass.render('✓ Schema already at v$latestVersion') + "\n";
		return styles.pass.render('✓ Applied $applied schema migration(s); schema now at v$latestVersion') + "\n";
	}

	/** Renders human output for `bd migrate sync <branch> --dry-run` (`migrate.go:708-714`). */
	public static function renderMigrateSyncDryRunHuman(previous:String, branch:String):String {
		final buf = new StringBuf();
		buf.add("Dry run mode - no changes will be made\n");
		if (previous == branch)
			buf.add('sync.branch already set to \'$branch\'\n');
		else
			buf.add('Would set sync.branch: \'$previous\' → \'$branch\'\n');
		return buf.toString();
	}

	/** Renders human output for `bd migrate sync <branch>` when unchanged (`migrate.go:725-727`). */
	public static function renderMigrateSyncNoopHuman(branch:String, styles:TerminalStyles):String {
		final line = styles.pass.render('✓ sync.branch already set to \'$branch\'');
		return '$line\nNo changes needed\n';
	}

	/** Renders human output for `bd migrate sync <branch>` on update (`migrate.go:753-760`). */
	public static function renderMigrateSyncSuccessHuman(branch:String, styles:TerminalStyles):String {
		return '${styles.pass.render("✓ Enabled separate branch workflow")}\n\n'
			+ 'Set sync.branch to \'$branch\'\n\n'
			+ "Next steps:\n"
			+ "  1. No restart required. sync.branch is active immediately.\n"
			+ "     bd dolt push\n\n"
			+ "  2. Your existing data is preserved - no changes to git history\n"
			+ "  3. Future issue updates are stored in Dolt directly\n";
	}

	/**
		Removes the root `--json` line from `globalFlags` because `bd migrate`,
		`bd migrate schema`, and `bd migrate sync` register local `--json` flags
		so Cobra omits `--json` from their `Global Flags:` section.
	**/
	static function stripJsonGlobalFlag(globalFlags:String):String {
		return StringTools.replace(globalFlags, "      --json                      Output in JSON format\n", "");
	}
}
