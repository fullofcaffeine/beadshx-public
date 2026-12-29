import beadshx.cli.MigrateRules;
import beadshx.cli.MigrateRules.MigrateJsonValue;
import beadshx.cli.MigrateRules.MigrationSqlEntry;
import beadshx.cli.MigrateView;
import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.StyleSpec;
import beadshx.cli.TerminalStyles.TextStyle;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.SchemaMigrationEmbed;

/** Plain no-op `TextStyle` for deterministic `--interp` view tests. */
private final class PlainStyle implements TextStyle {
	/** Creates a plain no-op style. */
	public function new() {}

	/** Returns `text` unchanged. */
	public function render(text:String):String {
		return text;
	}
}

/**
	Target-neutral `--interp` unit test suite for `MigrateRules`, `MigrateView`,
	`DerivedRowId`, and embedded migration metadata (`beadshx-m12-02`).
**/
class Main {
	static var passed = 0;

	/** Runs all pure `bd migrate` and migration-engine rule assertions. */
	static function main():Void {
		testTableTouchRegexes();
		testPendingDirtyTableFiltering();
		testDoltStatusHelpersAndDirtyErrors();
		testSyncBranchValidation();
		testRepoIdTruncationAndPathHashNotice();
		testForcedMigratePreviewConflict();
		testInspectPlanAndWarnings();
		testAllJsonPayloadsAndKeyOrdering();
		testJsonHtmlEscaping();
		testMigrateViewHelpAndHumanRenderers();
		testEmbeddedMigrationsAndDerivedRowIdParity();
		Sys.println('migrate_rules: $passed checks passed');
	}

	/** Verifies all 4 upstream SQL table-touch regexes (`schema.go:1233-1249`). */
	static function testTableTouchRegexes():Void {
		assertTrue(MigrateRules.migrationSqlTouchesTable("ALTER TABLE issues ADD COLUMN foo INT;", "issues"), "ALTER TABLE bare");
		assertTrue(MigrateRules.migrationSqlTouchesTable("alter table `issues` drop column bar;", "issues"), "ALTER TABLE backticked lowercase");
		assertTrue(MigrateRules.migrationSqlTouchesTable("UPDATE dependencies SET id = 'x';", "dependencies"), "UPDATE table");
		assertTrue(MigrateRules.migrationSqlTouchesTable("DELETE FROM events WHERE id = '1';", "events"), "DELETE FROM table");
		assertTrue(MigrateRules.migrationSqlTouchesTable("INSERT INTO config VALUES ('k', 'v');", "config"), "INSERT INTO table");
		assertTrue(MigrateRules.migrationSqlTouchesTable("INSERT IGNORE INTO custom_types (name) VALUES ('x');", "custom_types"), "INSERT IGNORE INTO");
		assertTrue(MigrateRules.migrationSqlTouchesTable("REPLACE INTO metadata (`key`, value) VALUES ('a', 'b');", "metadata"), "REPLACE INTO");
		assertTrue(MigrateRules.migrationSqlTouchesTable("TRUNCATE TABLE comments;", "comments"), "TRUNCATE TABLE");
		assertTrue(MigrateRules.migrationSqlTouchesTable("DROP TABLE legacy_tbl;", "legacy_tbl"), "DROP TABLE");
		assertTrue(MigrateRules.migrationSqlTouchesTable("CREATE TABLE IF NOT EXISTS leases (id INT);", "leases"), "CREATE TABLE IF NOT EXISTS");
		assertTrue(MigrateRules.migrationSqlTouchesTable("RENAME TABLE __temp__wisps TO wisps;", "wisps"), "RENAME TABLE TO target");
		assertTrue(MigrateRules.migrationSqlTouchesTable("RENAME TABLE old_events TO new_events;", "old_events"), "RENAME TABLE source");
		assertTrue(MigrateRules.migrationSqlTouchesTable("CREATE UNIQUE INDEX uk_foo ON wisp_dependencies (issue_id);", "wisp_dependencies"),
			"CREATE UNIQUE INDEX ON");
		assertTrue(MigrateRules.migrationSqlTouchesTable("CREATE INDEX idx_a ON issues (created_at);", "issues"), "CREATE INDEX ON");
		assertTrue(MigrateRules.migrationSqlTouchesTable("CREATE OR REPLACE VIEW ready_issues AS SELECT 1;", "ready_issues"), "CREATE OR REPLACE VIEW");
		assertTrue(MigrateRules.migrationSqlTouchesTable("ALTER VIEW blocked_issues AS SELECT 1;", "blocked_issues"), "ALTER VIEW");
		// PREPARE string SQL still matches (intentional raw-text scan).
		assertTrue(MigrateRules.migrationSqlTouchesTable("SET @stmt = 'ALTER TABLE issues ADD COLUMN z INT'; PREPARE s FROM @stmt;", "issues"),
			"PREPARE string DDL detected");

		// Negative cases: word boundaries and read-only SELECTs must not false-positive.
		assertFalse(MigrateRules.migrationSqlTouchesTable("ALTER TABLE issues_archive ADD COLUMN x INT;", "issues"), "word boundary excludes prefix");
		assertFalse(MigrateRules.migrationSqlTouchesTable("SELECT * FROM issues WHERE status = 'open';", "issues"), "plain SELECT does not touch");
		assertFalse(MigrateRules.migrationSqlTouchesTable("RENAME TABLE a TO b; SELECT * FROM c;", "c"), "RENAME TO stops at semicolon");
		assertFalse(MigrateRules.migrationSqlTouchesTable("CREATE INDEX idx ON a (x); SELECT * FROM b;", "b"), "CREATE INDEX ON stops at semicolon");
		assertFalse(MigrateRules.migrationSqlTouchesTable("", "issues"), "empty SQL returns false");
		assertFalse(MigrateRules.migrationSqlTouchesTable("ALTER TABLE issues ADD COLUMN x INT;", ""), "empty table returns false");
	}

	/** Verifies pending dirty-table filtering skips applied migrations and sorts matches. */
	static function testPendingDirtyTableFiltering():Void {
		final migrations:Array<MigrationSqlEntry> = [
			{version: 50, sql: "ALTER TABLE issues ADD COLUMN old_col INT;"},
			{version: 51, sql: "UPDATE comments SET text = '';"},
			{version: 52, sql: "ALTER TABLE `dependencies` ADD INDEX idx_x (issue_id);"},
			{version: 53, sql: "UPDATE comments SET text = 'again'; INSERT INTO labels VALUES ('a', 'b');"}
		];
		final touched = MigrateRules.pendingDirtyTablesForMigrations(migrations, 50, ["issues", "labels", "comments", "unrelated"]);
		assertEqual("comments,labels", touched.join(","), "only pending versions checked and output sorted");

		final noneAtLatest = MigrateRules.pendingDirtyTablesForMigrations(migrations, 53, ["issues", "labels", "comments"]);
		assertEqual(0, noneAtLatest.length, "no pending migrations -> empty touched list");

		final emptyDirty = MigrateRules.pendingDirtyTablesForMigrations(migrations, 0, []);
		assertEqual(0, emptyDirty.length, "no dirty tables -> empty touched list");
	}

	/** Verifies dolt_status table validation, SQL escaping, diff metadata filter, and dirty-table diagnostics. */
	static function testDoltStatusHelpersAndDirtyErrors():Void {
		assertTrue(MigrateRules.isValidDoltStatusTableName("issues"), "simple table valid");
		assertTrue(MigrateRules.isValidDoltStatusTableName("_tmp_123"), "leading underscore valid");
		assertFalse(MigrateRules.isValidDoltStatusTableName("1bad"), "leading digit rejected");
		assertFalse(MigrateRules.isValidDoltStatusTableName("-f"), "short flag table name rejected");
		assertFalse(MigrateRules.isValidDoltStatusTableName("--all"), "long flag table name rejected");
		assertFalse(MigrateRules.isValidDoltStatusTableName("a; DROP TABLE b"), "SQL injection rejected");
		assertFalse(MigrateRules.isValidDoltStatusTableName(""), "empty name rejected");

		assertEqual("'issues'", MigrateRules.sqlStringLiteral("issues"), "simple SQL literal");
		assertEqual("'a''b\\\\c'", MigrateRules.sqlStringLiteral("a'b\\c"), "quotes and backslashes escaped");

		assertTrue(MigrateRules.isDiffMetadataColumn("from_commit"), "from_commit ignored");
		assertTrue(MigrateRules.isDiffMetadataColumn("TO_COMMIT_DATE"), "case-insensitive diff metadata");
		assertFalse(MigrateRules.isDiffMetadataColumn("from_title"), "real diff column kept");

		assertEqual("add_date_indexes", MigrateRules.humanMigrationName("0033_add_date_indexes.up.sql"), "humanMigrationName strips prefix and suffix");
		assertEqual("plain", MigrateRules.humanMigrationName("plain.up.sql"), "humanMigrationName without underscore");

		final dirtyErr = MigrateRules.formatDirtyTablesError(["comments", "issues"]);
		assertEqual("pending schema migrations alter pre-existing dirty tables: comments, issues; run 'bd dolt commit' to commit the working set at the current schema, then re-run the migration (gastownhall/beads#4566)",
			dirtyErr, "exact DirtyTablesError wording");

		final roWarn = MigrateRules.formatDirtyTablesReadOnlyWarning(dirtyErr, false);
		assertTrue(roWarn.indexOf("Continuing without migrating. Run 'bd dolt commit'") >= 0, "readonly dirty warning");

		final recWarn = MigrateRules.formatDirtyTablesReadOnlyWarning(dirtyErr, true);
		assertTrue(recWarn.indexOf("Committing the working set at the current schema") >= 0, "reconcile dirty warning");
	}

	/** Verifies `bd migrate sync <branch>` validation rules (`cmd/bd/migrate.go:663-675`). */
	static function testSyncBranchValidation():Void {
		switch MigrateRules.validateSyncBranch("  beads-sync  ") {
			case Success(branch):
				assertEqual("beads-sync", branch, "trims surrounding spaces");
			case Failure(msg):
				throw 'unexpected failure: $msg';
		}
		switch MigrateRules.validateSyncBranch("feature/sync.v2") {
			case Success(branch):
				assertEqual("feature/sync.v2", branch, "allows slash and dot");
			case Failure(msg):
				throw 'unexpected failure: $msg';
		}
		for (bad in ["", "   ", "beads sync", "beads\tsync", "beads\nsync"]) {
			switch MigrateRules.validateSyncBranch(bad) {
				case Success(branch):
					throw 'expected failure for "$bad", got "$branch"';
				case Failure(msg):
					assertEqual("Branch name cannot be empty or contain whitespace", msg, 'rejects invalid branch');
			}
		}
	}

	/** Verifies `truncateId`, `displayOldRepoId`, and `pathHashRepoIdStampNotice` (`migrate_repo_id_notice_test.go`). */
	static function testRepoIdTruncationAndPathHashNotice():Void {
		assertEqual("abcdef12", MigrateRules.truncateId("abcdef1234567890", 8), "truncates long id to 8");
		assertEqual("short", MigrateRules.truncateId("short", 8), "keeps short id");

		assertEqual("none", MigrateRules.displayOldRepoId(""), "empty oldRepoId -> none");
		assertEqual("none", MigrateRules.displayOldRepoId("1234567"), "7-char oldRepoId -> none (exact upstream len>=8 rule)");
		assertEqual("12345678", MigrateRules.displayOldRepoId("1234567890"), "8+ char oldRepoId -> first 8");

		// Exact 4 cases from cmd/bd/migrate_repo_id_notice_test.go.
		final notice = MigrateRules.pathHashRepoIdStampNotice("aaaa1111", "bbbb2222", MigrateRules.REPO_ID_SOURCE_PATH);
		assertTrue(notice.indexOf("Warning: stamping a path-hash repository ID") == 0, "path hash replacing different id warns");
		assertTrue(notice.indexOf("will propagate to every clone on the next sync") >= 0, "path hash notice warns about sync propagation");
		assertEqual("", MigrateRules.pathHashRepoIdStampNotice("", "bbbb2222", MigrateRules.REPO_ID_SOURCE_PATH), "no stored id -> no notice");
		assertEqual("", MigrateRules.pathHashRepoIdStampNotice("aaaa1111", "aaaa1111", MigrateRules.REPO_ID_SOURCE_PATH), "unchanged id -> no notice");
		assertEqual("", MigrateRules.pathHashRepoIdStampNotice("aaaa1111", "bbbb2222", MigrateRules.REPO_ID_SOURCE_REMOTE), "remote source -> no notice");
	}

	/** Verifies `--force` + preview conflict checks (`cmd/bd/migrate_force_test.go`). */
	static function testForcedMigratePreviewConflict():Void {
		assertEqual(null, MigrateRules.forcedMigratePreviewConflict(true, false, true, false), "no force -> no conflict");
		assertEqual(null, MigrateRules.forcedMigratePreviewConflict(false, true, true, false), "non-migrate -> no conflict");
		assertEqual(null, MigrateRules.forcedMigratePreviewConflict(true, true, false, false), "force alone -> no conflict");
		assertEqual("dry-run", MigrateRules.forcedMigratePreviewConflict(true, true, true, false), "force + dry-run conflicts");
		assertEqual("inspect", MigrateRules.forcedMigratePreviewConflict(true, true, false, true), "force + inspect conflicts");
		assertEqual("dry-run", MigrateRules.forcedMigratePreviewConflict(true, true, true, true), "dry-run checked before inspect");

		assertEqual("--force cannot be combined with --dry-run: opening the store with the gate overridden applies pending migrations before the preview runs",
			MigrateRules.forcedMigratePreviewError("dry-run"), "exact force+dry-run error wording");
		assertEqual("--force cannot be combined with --inspect: opening the store with the gate overridden applies pending migrations before the preview runs",
			MigrateRules.forcedMigratePreviewError("inspect"), "exact force+inspect error wording");
	}

	/** Verifies `bd migrate --inspect` plan and warning generation (`cmd/bd/migrate.go:470-555`). */
	static function testInspectPlanAndWarnings():Void {
		final missing = MigrateRules.buildInspectPlan({
			dbExists: false,
			schemaVersion: "",
			issueCount: 5,
			issuePrefix: "bd",
			detectedPrefix: "",
			diagHint: "run 'bd where'"
		});
		assertFalse(missing.dbExists, "missing db sets dbExists=false");
		assertEqual("missing", missing.schemaVersion, "missing db schemaVersion=missing");
		assertEqual(0, missing.issueCount, "missing db resets issueCount=0");
		assertEqual(1, missing.warnings.length, "missing db emits 1 warning");
		assertEqual("Database does not exist - run 'bd where'", missing.warnings[0], "exact missing db warning");

		final staleNoPrefix = MigrateRules.buildInspectPlan({
			dbExists: true,
			schemaVersion: "0.50.0",
			issueCount: 3,
			issuePrefix: "",
			detectedPrefix: "mg",
			diagHint: ""
		});
		assertEqual(1, staleNoPrefix.missingConfig.length, "missing issue_prefix flagged");
		assertEqual("issue_prefix", staleNoPrefix.missingConfig[0], "missing_config contains issue_prefix");
		assertEqual(2, staleNoPrefix.warnings.length, "emits prefix and version mismatch warnings");
		assertEqual("issue_prefix config not set - may break commands after migration (detected: mg)", staleNoPrefix.warnings[0], "exact prefix warning");
		assertEqual("schema version mismatch (current: 0.50.0, expected: 1.2.1)", staleNoPrefix.warnings[1], "exact version warning");

		final healthy = MigrateRules.buildInspectPlan({
			dbExists: true,
			schemaVersion: "1.2.1",
			issueCount: 2,
			issuePrefix: "demo",
			detectedPrefix: "",
			diagHint: ""
		});
		assertEqual(0, healthy.missingConfig.length, "healthy db has no missing config");
		assertEqual(0, healthy.warnings.length, "healthy db has no warnings");
	}

	/** Verifies exact JSON key ordering and values for all `bd migrate` JSON payload variants. */
	static function testAllJsonPayloadsAndKeyOrdering():Void {
		// 1. Current
		assertEqual("{\n  \"message\": \"Dolt database already at version 1.2.1\",\n  \"schema_version\": 1,\n  \"status\": \"current\"\n}\n",
			MigrateRules.renderMigrateCurrentJson(), "current JSON exact key order");

		// 2. No databases
		assertEqual("{\n  \"message\": \"No Dolt database found in .beads/\",\n  \"schema_version\": 1,\n  \"status\": \"no_databases\"\n}\n",
			MigrateRules.renderMigrateNoDatabasesJson(), "no_databases JSON exact key order");

		// 3a. Dry-run with version update (includes current_version & target_version)
		final dryRunVer = MigrateRules.renderMigrateDryRunJson(true, "0.50.0", "1.2.1", false, true);
		assertEqual("{\n" + "  \"current_version\": \"0.50.0\",\n" + "  \"dry_run\": true,\n" + "  \"needs_clone_id\": true,\n"
			+ "  \"needs_repo_id\": false,\n" + "  \"needs_version_update\": true,\n" + "  \"schema_version\": 1,\n" + "  \"target_version\": \"1.2.1\"\n"
			+ "}\n",
			dryRunVer, "dry-run with version update JSON exact key order");

		// 3b. Dry-run without version update (omits current_version & target_version)
		final dryRunNoVer = MigrateRules.renderMigrateDryRunJson(false, "1.2.1", "1.2.1", true, false);
		assertEqual("{\n" + "  \"dry_run\": true,\n" + "  \"needs_clone_id\": false,\n" + "  \"needs_repo_id\": true,\n"
			+ "  \"needs_version_update\": false,\n" + "  \"schema_version\": 1\n" + "}\n",
			dryRunNoVer, "dry-run without version update omits version keys");

		// 4. Updated metadata success
		assertEqual("{\n" + "  \"backend\": \"dolt\",\n" + "  \"clone_id_set\": true,\n" + "  \"current_database\": \"demo\",\n"
			+ "  \"repo_id_set\": false,\n" + "  \"schema_version\": 1,\n" + "  \"status\": \"success\",\n" + "  \"version\": \"1.2.1\",\n"
			+ "  \"version_updated\": true\n" + "}\n",
			MigrateRules.renderMigrateSuccessJson("demo", "1.2.1", true, false, true), "migrate success JSON exact key order");

		// 5. Inspect JSON (registered_migrations == null, nested current_state sorted)
		final inspectPlan = MigrateRules.buildInspectPlan({
			dbExists: true,
			schemaVersion: "1.2.1",
			issueCount: 1,
			issuePrefix: "mg",
			detectedPrefix: "",
			diagHint: ""
		});
		assertEqual("{\n" + "  \"current_state\": {\n" + "    \"config\": {\n" + "      \"issue_prefix\": \"mg\"\n" + "    },\n"
			+ "    \"db_exists\": true,\n" + "    \"issue_count\": 1,\n" + "    \"missing_config\": [],\n" + "    \"schema_version\": \"1.2.1\"\n" + "  },\n"
			+ "  \"invariants_to_check\": [],\n" + "  \"registered_migrations\": null,\n" + "  \"schema_version\": 1,\n" + "  \"warnings\": []\n" + "}\n",
			MigrateRules.renderMigrateInspectJson(inspectPlan), "inspect JSON exact shape and key order");

		// 6. Update repo ID dry-run
		assertEqual("{\n" + "  \"dry_run\": true,\n" + "  \"new_repo_id\": \"bbbb2222\",\n" + "  \"old_repo_id\": \"aaaa1111\",\n"
			+ "  \"schema_version\": 1\n" + "}\n",
			MigrateRules.renderMigrateUpdateRepoIdDryRunJson("aaaa1111", "bbbb2222"), "update-repo-id dry-run JSON exact key order");

		// 7a. Update repo ID success without warning
		assertEqual("{\n" + "  \"new_repo_id\": \"bbbb2222\",\n" + "  \"old_repo_id\": \"none\",\n" + "  \"repo_id_source\": \"remote\",\n"
			+ "  \"schema_version\": 1,\n" + "  \"status\": \"success\"\n" + "}\n",
			MigrateRules.renderMigrateUpdateRepoIdSuccessJson("none", "bbbb2222", "remote", false), "update-repo-id success without warning");

		// 7b. Update repo ID success with path-hash warning
		assertEqual("{\n"
			+ "  \"new_repo_id\": \"bbbb2222\",\n"
			+ "  \"old_repo_id\": \"aaaa1111\",\n"
			+ "  \"repo_id_source\": \"path\",\n"
			+ "  \"schema_version\": 1,\n"
			+ "  \"status\": \"success\",\n"
			+ "  \"warning\": \"new repository ID is a path hash (no origin remote); it will propagate to every clone on the next sync\"\n"
			+ "}\n",
			MigrateRules.renderMigrateUpdateRepoIdSuccessJson("aaaa1111", "bbbb2222", "path", true), "update-repo-id success with path warning");

		// 8. Migrate schema (current & applied)
		assertEqual("{\n  \"applied\": 0,\n  \"latest_version\": 65,\n  \"schema_version\": 1,\n  \"status\": \"current\"\n}\n",
			MigrateRules.renderMigrateSchemaJson(0, 65), "migrate schema current JSON");
		assertEqual("{\n  \"applied\": 15,\n  \"latest_version\": 65,\n  \"schema_version\": 1,\n  \"status\": \"applied\"\n}\n",
			MigrateRules.renderMigrateSchemaJson(15, 65), "migrate schema applied JSON");

		// 9. Migrate sync (dry-run, noop, success)
		assertEqual("{\n  \"branch\": \"beads-sync\",\n  \"changed\": true,\n  \"dry_run\": true,\n  \"previous\": \"\",\n  \"schema_version\": 1\n}\n",
			MigrateRules.renderMigrateSyncDryRunJson("", "beads-sync"), "migrate sync dry-run JSON");
		assertEqual("{\n  \"branch\": \"beads-sync\",\n  \"message\": \"sync.branch already set to this value\",\n  \"schema_version\": 1,\n  \"status\": \"noop\"\n}\n",
			MigrateRules.renderMigrateSyncNoopJson("beads-sync"), "migrate sync noop JSON");
		assertEqual("{\n  \"branch\": \"beads-sync\",\n  \"message\": \"Enabled separate branch workflow\",\n  \"previous\": \"\",\n  \"schema_version\": 1,\n  \"status\": \"success\"\n}\n",
			MigrateRules.renderMigrateSyncSuccessJson("", "beads-sync"), "migrate sync success JSON");

		// 10. Structured error JSON
		assertEqual("{\n  \"error\": \"invalid_branch\",\n  \"message\": \"Branch name cannot be empty or contain whitespace\",\n  \"schema_version\": 1\n}\n",
			MigrateRules.renderMigrateErrorJson("invalid_branch", "Branch name cannot be empty or contain whitespace"), "structured error JSON");
	}

	/** Verifies Go `encoding/json` HTML escaping (`<`, `>`, `&`, `U+2028`, `U+2029`) in both object keys and string values. */
	static function testJsonHtmlEscaping():Void {
		final lineSep = String.fromCharCode(0x2028);
		final paraSep = String.fromCharCode(0x2029);

		final rawKey = 'k<1>&2>3${lineSep}4${paraSep}5';
		final rawVal = '<script>&${lineSep}${paraSep}</script>';
		final encoded = MigrateRules.encodeJson(MJObj([
			{
				key: "z_nested",
				value: MJObj([
					{key: 'inner<a&b>${lineSep}${paraSep}', value: MJArr([MJStr('item<x>&y>${lineSep}${paraSep}')])}
				])
			},
			{key: rawKey, value: MJStr(rawVal)}
		]));

		final expected = "{\n"
			+ "  \"k\\u003c1\\u003e\\u00262\\u003e3\\u20284\\u20295\": \"\\u003cscript\\u003e\\u0026\\u2028\\u2029\\u003c/script\\u003e\",\n"
			+ "  \"z_nested\": {\n"
			+ "    \"inner\\u003ca\\u0026b\\u003e\\u2028\\u2029\": [\n"
			+ "      \"item\\u003cx\\u003e\\u0026y\\u003e\\u2028\\u2029\"\n"
			+ "    ]\n"
			+ "  }\n"
			+ "}";
		assertEqual(expected, encoded, "encodeJson escapes <, >, &, U+2028, U+2029 in object keys and values");
		assertTrue(encoded.indexOf("<") < 0 && encoded.indexOf(">") < 0 && encoded.indexOf("&") < 0, "no unescaped HTML chars remain");
		assertTrue(encoded.indexOf(lineSep) < 0 && encoded.indexOf(paraSep) < 0, "no raw U+2028 or U+2029 remain");

		// Public migrate JSON renderers inherit Go HTML escaping on dynamic string payloads.
		final errJson = MigrateRules.renderMigrateErrorJson("bad<code&>", 'detail <tag> & ${lineSep}line${paraSep}para');
		assertEqual("{\n"
			+ "  \"error\": \"bad\\u003ccode\\u0026\\u003e\",\n"
			+ "  \"message\": \"detail \\u003ctag\\u003e \\u0026 \\u2028line\\u2029para\",\n"
			+ "  \"schema_version\": 1\n"
			+ "}\n",
			errJson, "renderMigrateErrorJson applies Go HTML escaping");

		final syncJson = MigrateRules.renderMigrateSyncSuccessJson('old<&>${lineSep}', 'new<branch>&${paraSep}');
		assertTrue(syncJson.indexOf('"previous": "old\\u003c\\u0026\\u003e\\u2028"') >= 0, "renderMigrateSyncSuccessJson escapes previous");
		assertTrue(syncJson.indexOf('"branch": "new\\u003cbranch\\u003e\\u0026\\u2029"') >= 0, "renderMigrateSyncSuccessJson escapes branch");
	}

	/** Verifies `MigrateView` help pages (including `--json` deduplication) and human renderers. */
	static function testMigrateViewHelpAndHumanRenderers():Void {
		final globalWithJson = "Global Flags:\n      --actor string   Actor\n      --json                      Output in JSON format\n  -v, --verbose        Verbose\n";
		final rootHelp = MigrateView.migrateHelp(globalWithJson);
		assertTrue(rootHelp.indexOf("Database migration and data transformation commands.") == 0, "migrate help intro");
		assertTrue(rootHelp.indexOf("--update-repo-id") >= 0, "migrate help has --update-repo-id");
		assertTrue(rootHelp.indexOf("      --json             Output migration statistics in JSON format") >= 0, "migrate help local --json");
		assertTrue(rootHelp.indexOf("      --json                      Output in JSON format") < 0, "migrate help strips duplicate global --json");
		assertTrue(StringTools.endsWith(rootHelp, "Use \"bd migrate [command] --help\" for more information about a command.\n"), "migrate help footer");

		final schemaHelp = MigrateView.migrateSchemaHelp(globalWithJson);
		assertTrue(schemaHelp.indexOf("Apply pending schema migrations idempotently.") == 0, "migrate schema help intro");
		assertTrue(schemaHelp.indexOf("--force") >= 0, "migrate schema help has --force");
		assertTrue(schemaHelp.indexOf("--dry-run") < 0, "migrate schema help omits --dry-run");
		assertTrue(schemaHelp.indexOf("--inspect") < 0, "migrate schema help omits --inspect");
		assertTrue(schemaHelp.indexOf("      --json                      Output in JSON format") < 0, "migrate schema strips duplicate global --json");

		final syncHelp = MigrateView.migrateSyncHelp(globalWithJson);
		assertTrue(syncHelp.indexOf("Usage:\n  bd migrate sync <branch> [flags]") >= 0, "migrate sync help usage");
		assertTrue(syncHelp.indexOf("--dry-run") >= 0, "migrate sync help has --dry-run");
		assertTrue(syncHelp.indexOf("      --json                      Output in JSON format") < 0, "migrate sync strips duplicate global --json");

		final styles = TerminalStyles.plain((_:StyleSpec) -> new PlainStyle());
		assertEqual("✓ Schema already at v65\n", MigrateView.renderMigrateSchemaHuman(0, 65, styles), "schema already current human");
		assertEqual("✓ Applied 15 schema migration(s); schema now at v65\n", MigrateView.renderMigrateSchemaHuman(15, 65, styles), "schema applied human");

		final curHuman = MigrateView.renderMigrateCurrentHuman("1.2.1", styles);
		assertTrue(curHuman.indexOf("Dolt database version: 1.2.1") >= 0
			&& curHuman.indexOf("✓ All metadata fields present") >= 0, "current human lines");

		final syncHuman = MigrateView.renderMigrateSyncSuccessHuman("beads-sync", styles);
		assertTrue(syncHuman.indexOf("✓ Enabled separate branch workflow") == 0
			&& syncHuman.indexOf("Set sync.branch to 'beads-sync'") >= 0,
			"sync success human");

		final promptPath = MigrateView.renderMigrateUpdateRepoIdConfirmPrompt("aaaa1111", "bbbb2222", MigrateRules.REPO_ID_SOURCE_PATH);
		assertTrue(promptPath.indexOf("The new ID is a path hash") >= 0
			&& StringTools.endsWith(promptPath, "Continue? [y/N] "), "path-hash confirm prompt");
		final promptRemote = MigrateView.renderMigrateUpdateRepoIdConfirmPrompt("aaaa1111", "bbbb2222", MigrateRules.REPO_ID_SOURCE_REMOTE);
		assertTrue(promptRemote.indexOf("The new ID is a path hash") < 0
			&& StringTools.endsWith(promptRemote, "Continue? [y/N] "), "remote confirm prompt");
	}

	/** Verifies compile-time embedded migration count (65 main + 24 ignored), SQL touch detection, and `DerivedRowId`. */
	static function testEmbeddedMigrationsAndDerivedRowIdParity():Void {
		final main = SchemaMigrationEmbed.loadMainMigrations();
		final ignored = SchemaMigrationEmbed.loadIgnoredMigrations();
		assertEqual(65, main.length, "65 main migrations embedded");
		assertEqual(65, main[main.length - 1].version, "latest main migration is v65");
		assertEqual(24, ignored.length, "24 ignored migrations embedded");
		assertEqual(24, ignored[ignored.length - 1].version, "latest ignored migration is v24");

		// Verify 0040 and 0041 are detected as hasCall=true (stored-procedure DrainCall path).
		assertTrue(main[39].version == 40 && main[39].hasCall, "v40 has CALL DOLT_COMMIT");
		assertTrue(main[40].version == 41 && main[40].hasCall, "v41 has CALL DOLT_COMMIT");

		// Verify real embedded SQL pending dirty-table scan from v50 -> v65 catches real mutated tables.
		final entries:Array<MigrationSqlEntry> = [for (m in main) {version: m.version, sql: m.sql}];
		final touchedV50 = MigrateRules.pendingDirtyTablesForMigrations(entries, 50, ["issues", "events", "unrelated_custom_table"]);
		assertTrue(touchedV50.indexOf("issues") >= 0, "v50->v65 touches issues");
		assertTrue(touchedV50.indexOf("events") >= 0, "v50->v65 touches events");
		assertTrue(touchedV50.indexOf("unrelated_custom_table") < 0, "v50->v65 does not touch unrelated_custom_table");

		// Verify all 65 main + 24 ignored migrations carry 64-char lowercase hex SHA-256 hashes.
		final hexRe = ~/^[0-9a-f]{64}$/;
		for (m in main)
			assertTrue(hexRe.match(m.contentHash), 'main v${m.version} valid sha256');
		for (m in ignored)
			assertTrue(hexRe.match(m.contentHash), 'ignored v${m.version} valid sha256');

		// Verify deterministic dependency and row IDs are stable across calls.
		final depId1 = DerivedRowId.newDependencyId("bd-1", "bd-2");
		final depId2 = DerivedRowId.newDependencyId("bd-1", "bd-2");
		assertEqual(depId1, depId2, "newDependencyId deterministic");
		assertEqual(36, depId1.length, "newDependencyId is CHAR(36) UUIDv5");
		assertEqual("5", depId1.charAt(14), "newDependencyId version nibble is 5");

		final d1 = DerivedRowId.digest(["bd-1", "created", "alice", null, "open", "", "2026-01-01 00:00:00"]);
		final d2 = DerivedRowId.digest(["bd-1", "created", "alice", "", "open", "", "2026-01-01 00:00:00"]);
		assertTrue(d1 != d2, "digest distinguishes NULL from empty string");
		final rowId = DerivedRowId.newId("events", 0, d1);
		assertEqual(36, rowId.length, "DerivedRowId.newId is CHAR(36) UUIDv5");
		assertEqual("5", rowId.charAt(14), "DerivedRowId.newId version nibble is 5");
	}

	static function assertEqual<T>(expected:T, actual:T, label:String):Void {
		if (expected != actual)
			throw 'FAIL [$label]: expected <$expected>, actual <$actual>';
		passed++;
	}

	/** Asserts that `condition` is true and increments the pass counter. */
	static function assertTrue(condition:Bool, label:String):Void {
		if (!condition)
			throw 'FAIL [$label]: expected true';
		passed++;
	}

	/** Asserts that `condition` is false and increments the pass counter. */
	static function assertFalse(condition:Bool, label:String):Void {
		if (condition)
			throw 'FAIL [$label]: expected false';
		passed++;
	}
}
