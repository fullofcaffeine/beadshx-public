import beadshx.cli.DoctorRules;
import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.DoctorRules.DoctorRoute;
import beadshx.cli.DoctorRules.DoctorRouteInput;
import beadshx.cli.DoctorRules.PollutionIssueInput;
import beadshx.cli.DoctorView;
import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.TextStyle;

/**
	Pure target-neutral `--interp` contract suite for `DoctorRules.hx` and
	`DoctorView.hx` (`beadshx-m12-07` Slice 1).

	Pins upstream `cmd/bd/doctor.go`, `doctor_health.go`, `doctor_artifacts.go`,
	`doctor_conventions.go`, `doctor_pollution.go`, `detect_pollution.go`,
	`max_rows.go`, `doctor/quick.go`, `doctor/artifacts.go`, `doctor/git.go`,
	and `doctor/version.go` without any `@:goNative` imports.
**/
class Main {
	static var checks = 0;

	static function main():Void {
		helpPageContracts();
		routeAndValidationContracts();
		embeddedUnsupportedContracts();
		errorHintAndLegacyContracts();
		maxRowsEnvContracts();
		checkHooksQuickContracts();
		artifactsClassificationAndViewContracts();
		conventionsRulesAndViewContracts();
		pollutionScoringAndViewContracts();
		targetScopingAndSafetyRuleContracts();
		Sys.println('doctor_rules Haxe contracts: PASS (${checks} assertions)');
	}

	static function helpPageContracts():Void {
		final globals = [
			"Global Flags:",
			"      --actor string           Actor name for audit trail (default: $BD_ACTOR, git user.name, $USER)",
			"  -C, --directory string       Run as if bd was started in this directory",
			"      --json                   Output in JSON format",
			"  -q, --quiet                  Suppress non-essential output (errors only)",
			"  -v, --verbose                Enable verbose/debug output",
			""
		].join("\n");
		final help = DoctorView.doctorHelp(globals);

		assertTrue(StringTools.startsWith(help, "Sanity check the beads installation for the current directory or specified path.\n"), "doctor help header");
		assertTrue(help.indexOf("Storage Availability:\n  Full diagnostics, --perf, --deep, --server, --migration, and\n") >= 0, "storage availability prose");
		assertTrue(help.indexOf("\nUsage:\n  bd doctor [path] [flags]\n\nFlags:\n") >= 0, "doctor usage section");
		assertTrue(help.indexOf("      --orchestrator-duplicates-threshold int   Duplicate tolerance threshold for orchestrator mode (wisps are ephemeral) (default 1000)\n") >= 0,
			"orchestrator threshold default and column 48 alignment");
		assertTrue(help.indexOf("  -v, --verbose                                 Show all checks (default shows only warnings/errors)\n") >= 0,
			"local -v/--verbose padded to column 48");
		assertTrue(help.indexOf("  -i, --interactive                             Confirm each fix individually\n") >= 0, "local -i/--interactive");
		assertTrue(help.indexOf("  -o, --output string                           Export diagnostics to JSON file\n") >= 0, "local -o/--output");
		assertTrue(help.indexOf("  -y, --yes                                     Skip confirmation prompt (for non-interactive use)\n") >= 0, "local -y/--yes");
		assertTrue(help.indexOf("      --check string                            Run specific check in detail (e.g., 'pollution')\n") >= 0, "local --check");
		assertTrue(help.indexOf("      --check-health                            Quick health check for git hooks (silent on success)\n") >= 0,
			"local --check-health");
		assertTrue(help.indexOf("      --clean                                   For pollution check: delete detected test issues\n") >= 0, "local --clean");
		assertTrue(help.indexOf("      --deep                                    Validate full graph integrity\n") >= 0, "local --deep");
		assertTrue(help.indexOf("      --fix                                     Automatically fix issues where possible\n") >= 0, "local --fix without -f");

		final globalsStart = help.indexOf("\nGlobal Flags:\n");
		assertTrue(globalsStart >= 0, "global flags section present");
		final globalsTail = help.substr(globalsStart);
		assertTrue(globalsTail.indexOf("--json") >= 0, "non-shadowed global flag kept");
		assertTrue(globalsTail.indexOf("-v, --verbose") < 0, "shadowed -v, --verbose stripped from Global Flags");
	}

	static function routeAndValidationContracts():Void {
		equal(DoctorRules.validateCheckFlag("artifacts"), CheckValid(CheckArtifacts));
		equal(DoctorRules.validateCheckFlag("conventions"), CheckValid(CheckConventions));
		equal(DoctorRules.validateCheckFlag("pollution"), CheckValid(CheckPollution));
		equal(DoctorRules.validateCheckFlag("validate"), CheckValid(CheckValidate));
		equal(DoctorRules.validateCheckFlag("bogus"), CheckUnknown("bogus"));

		equal(DoctorRules.validateMigrationPhase("pre"), MigrationPhaseValid("pre"));
		equal(DoctorRules.validateMigrationPhase("post"), MigrationPhaseValid("post"));
		equal(DoctorRules.validateMigrationPhase("during"), MigrationPhaseInvalid("during"));

		// Precedence: proxied server beats everything.
		equal(DoctorRules.resolveRoute(baseRoute({proxiedServer: true, checkHealth: true, checkFlag: "artifacts"})), RouteProxiedUnsupported);

		// Orchestrator root --fix refuses before --check-health / --check / embedded gate.
		equal(DoctorRules.resolveRoute(baseRoute({fix: true, orchestratorRoot: true, checkHealth: true})), RouteOrchestratorFixRefusal);
		equal(DoctorRules.resolveRoute(baseRoute({fix: false, orchestratorRoot: true, checkHealth: true})), RouteCheckHealth);

		// --check-health runs in both embedded and server modes.
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, checkHealth: true, perf: true})), RouteCheckHealth);
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false, checkHealth: true})), RouteCheckHealth);

		// --perf in embedded vs server mode.
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, perf: true, checkFlag: "artifacts"})), RouteEmbeddedUnsupported("doctor --perf"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false, perf: true})), RouteServerSlice2Unavailable("doctor --perf"));

		// --check=<name> in embedded mode.
		equal(DoctorRules.resolveRoute(baseRoute({
			embeddedMode: true,
			checkFlag: "artifacts",
			clean: true,
			yes: true
		})), RouteArtifacts(true, true));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, checkFlag: "conventions"})), RouteConventions);
		equal(DoctorRules.resolveRoute(baseRoute({
			embeddedMode: true,
			checkFlag: "pollution",
			clean: false,
			yes: false
		})), RoutePollution(false, false));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, checkFlag: "validate"})), RouteEmbeddedUnsupported("doctor --check=validate"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, checkFlag: "bogus"})), RouteUnknownCheck("bogus"));

		// Bare doctor, --deep, --server, --migration in embedded mode all hit printEmbeddedUnsupported("doctor").
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true})), RouteEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, deep: true})), RouteEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, server: true})), RouteEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, migration: "pre"})), RouteEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: true, migration: "bogus"})), RouteEmbeddedUnsupported("doctor"));

		// Server mode routes validate --migration phase and fail closed on Slice 2 paths.
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false, checkFlag: "validate"})), RouteServerSlice2Unavailable("doctor --check=validate"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false, deep: true})), RouteServerSlice2Unavailable("doctor --deep"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false, server: true})), RouteServerSlice2Unavailable("doctor --server"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false, migration: "pre"})), RouteServerSlice2Unavailable("doctor --migration=pre"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false, migration: "bogus"})), RouteInvalidMigration("bogus"));
		equal(DoctorRules.resolveRoute(baseRoute({embeddedMode: false})), RouteServerSlice2Unavailable("doctor"));
	}

	static function embeddedUnsupportedContracts():Void {
		final prose = DoctorView.renderEmbeddedUnsupportedHuman("doctor");
		final expectedProse = [
			"Note: 'bd doctor' is not yet supported in embedded mode.",
			"",
			"For embedded mode troubleshooting:",
			"  • Verify database exists:  ls -la .beads/embeddeddolt/",
			"  • Check bd version:        bd version",
			"  • Reinitialize if needed:  bd init --reinit-local",
			"  • Switch to server mode:   bd init --server",
			"",
			"Checks available in embedded mode:",
			"  • bd doctor --check=artifacts",
			"  • bd doctor --check=conventions",
			"  • bd doctor --check=pollution",
			""
		].join("\n");
		equal(prose, expectedProse);

		final perfProse = DoctorView.renderEmbeddedUnsupportedHuman("doctor --perf");
		assertTrue(StringTools.startsWith(perfProse, "Note: 'bd doctor --perf' is not yet supported in embedded mode.\n\n"), "perf prose header");

		final flatJson = DoctorView.renderEmbeddedUnsupportedJson("doctor", false);
		final expectedFlat = [
			"{",
			'  "checks_supported_in_embedded_mode": [',
			'    "artifacts",',
			'    "conventions",',
			'    "pollution"',
			"  ],",
			'  "checks_unsupported_in_embedded_mode": [',
			'    "validate"',
			"  ],",
			'  "code": "embedded_unsupported",',
			'  "command": "doctor",',
			'  "error": "\'bd doctor\' is not yet supported in embedded mode",',
			'  "hints": [',
			'    "Verify database exists:  ls -la .beads/embeddeddolt/",',
			'    "Check bd version:        bd version",',
			'    "Reinitialize if needed:  bd init --reinit-local",',
			'    "Switch to server mode:   bd init --server"',
			"  ],",
			'  "mode": "embedded",',
			'  "schema_version": 1,',
			'  "unsupported": true',
			"}",
			""
		].join("\n");
		equal(flatJson, expectedFlat);

		final envelopedJson = DoctorView.renderEmbeddedUnsupportedJson("doctor --check=validate", true);
		assertTrue(StringTools.startsWith(envelopedJson, '{\n  "data": {\n    "checks_supported_in_embedded_mode": [\n'), "enveloped data wrapper");
		assertTrue(envelopedJson.indexOf('"command": "doctor --check=validate"') >= 0, "enveloped command label");
		assertTrue(envelopedJson.indexOf('"error": "\'bd doctor --check=validate\' is not yet supported in embedded mode"') >= 0, "enveloped error label");
		assertTrue(StringTools.endsWith(envelopedJson, '    "unsupported": true\n  },\n  "schema_version": 1\n}\n'), "enveloped schema_version at outer level");

		equal(DoctorView.renderProxiedServerUnsupportedNote(), "Note: 'bd doctor' is not yet supported in proxied-server mode.\n");
	}

	static function errorHintAndLegacyContracts():Void {
		equal(DoctorView.renderErrorWithHintStderr('unknown check "bogus"', "Available checks: artifacts, conventions, pollution, validate", false, false),
			'Error: unknown check "bogus"\nHint: Available checks: artifacts, conventions, pollution, validate\n');

		final errJson = DoctorView.renderErrorWithHintStderr('unknown check "bogus"', "Available checks: artifacts, conventions, pollution, validate", true,
			false);
		equal(errJson, [
			"{",
			'  "error": "unknown check \\"bogus\\"",',
			'  "hint": "Available checks: artifacts, conventions, pollution, validate",',
			'  "schema_version": 1',
			"}",
			""
		].join("\n"));

		final errEnv = DoctorView.renderErrorWithHintStderr('unknown check "bogus"', "Available checks: artifacts, conventions, pollution, validate", true,
			true);
		equal(errEnv, [
			"{",
			'  "data": {',
			'    "error": "unknown check \\"bogus\\"",',
			'    "hint": "Available checks: artifacts, conventions, pollution, validate"',
			"  },",
			'  "schema_version": 1',
			"}",
			""
		].join("\n"));

		final legacyMsg = "historical SQLite workspace detected; explicit migration is required before this bd version can open or modify the workspace. Preserve .beads unchanged and follow docs/getting-started/upgrading.md#cross-era-upgrades";
		assertTrue(DoctorRules.isLegacyUpgradeRefusalMessage(legacyMsg), "detects legacy upgrade refusal");
		assertTrue(!DoctorRules.isLegacyUpgradeRefusalMessage('storage backend "postgres" is no longer supported'), "does not misclassify removed backend");

		equal(DoctorView.renderLegacyUpgradeHuman(legacyMsg),
			'Warning: ${legacyMsg}\nFollow docs/getting-started/upgrading.md#cross-era-upgrades for the layout-specific migration path.\n');
		final legacyJson = DoctorView.renderLegacyUpgradeJson(legacyMsg);
		assertTrue(legacyJson.indexOf('"code": "legacy_upgrade_required"') >= 0, "legacy json code");
		assertTrue(legacyJson.indexOf('"guide": "docs/getting-started/upgrading.md#cross-era-upgrades"') >= 0, "legacy json guide");
		assertTrue(legacyJson.indexOf('"status": "warning"') >= 0, "legacy json status");
		assertTrue(legacyJson.indexOf('"schema_version": 1') >= 0, "legacy json schema_version");
	}

	static function maxRowsEnvContracts():Void {
		final empty = DoctorRules.parseMaxRowsEnvOnly("");
		equal(empty.maxRows, 0);
		equal(empty.source, "");
		equal(empty.warning, "");

		final zero = DoctorRules.parseMaxRowsEnvOnly("0");
		equal(zero.maxRows, 0);
		equal(zero.source, "BEADS_MAX_ROWS");
		equal(zero.warning, "");

		final positive = DoctorRules.parseMaxRowsEnvOnly("25");
		equal(positive.maxRows, 25);
		equal(positive.source, "BEADS_MAX_ROWS");
		equal(positive.warning, "");

		final neg = DoctorRules.parseMaxRowsEnvOnly("-5");
		equal(neg.maxRows, 0);
		equal(neg.source, "");
		equal(neg.warning, 'Warning: BEADS_MAX_ROWS="-5" is not a non-negative integer; ignoring.\n');

		final nonInt = DoctorRules.parseMaxRowsEnvOnly("abc");
		equal(nonInt.maxRows, 0);
		equal(nonInt.warning, 'Warning: BEADS_MAX_ROWS="abc" is not a non-negative integer; ignoring.\n');

		equal(DoctorView.renderMaxRowsExceededStderr(3, "BEADS_MAX_ROWS", 2),
			"Error: too many rows: 3 found, BEADS_MAX_ROWS=2 exceeded.\n" + "       Refine the query (add filters, set --limit), or raise the cap with\n" +
			"       --max-rows N or BEADS_MAX_ROWS=N.\n");
	}

	static function checkHooksQuickContracts():Void {
		equal(DoctorRules.compareVersions("0.49.0", "1.2.1"), -1);
		equal(DoctorRules.compareVersions("1.2.1", "1.2.1"), 0);
		equal(DoctorRules.compareVersions("1.10.0", "1.2.1"), 1);
		equal(DoctorRules.compareVersions("0.50", "0.50.0"), 0);
		equal(DoctorRules.compareVersions("0.49.1-rc1", "0.49.1"), 0);

		// Modern section marker hooks & thin shims have no legacy bd-hooks-version marker.
		equal(DoctorRules.extractQuickHookVersion("#!/usr/bin/env sh\n# --- BEGIN BEADS INTEGRATION v1.2.1 ---\nbd hooks run pre-commit \"$@\"\n"), null);
		equal(DoctorRules.extractQuickHookVersion("#!/usr/bin/env sh\n# bd-shim v2\nexec bd hooks run pre-commit \"$@\"\n"), null);
		equal(DoctorRules.extractQuickHookVersion("#!/bin/sh\n# bd-hooks-version: 0.49.0\nbd sync\n"), "0.49.0");
		equal(DoctorRules.extractQuickHookVersion("#!/bin/sh\n# bd-hooks-version:   1.2.1  \n"), "1.2.1");

		// Empty / current hooks -> healthy ("").
		equal(DoctorRules.checkHooksQuickFromContents(new Map(), "1.2.1"), "");
		final healthyMap:Map<String, String> = [
			"pre-commit" => "#!/bin/sh\n# bd-hooks-version: 1.2.1\n",
			"post-merge" => "#!/usr/bin/env sh\n# --- BEGIN BEADS INTEGRATION v1.2.1 ---\n",
			"pre-push" => "#!/bin/sh\necho custom user hook\n"
		];
		equal(DoctorRules.checkHooksQuickFromContents(healthyMap, "1.2.1"), "");

		// Single outdated hook.
		final singleMap:Map<String, String> = [
			"pre-commit" => "#!/bin/sh\n# bd-hooks-version: 0.49.0\n",
			"post-merge" => "#!/bin/sh\n# bd-hooks-version: 1.2.1\n"
		];
		final singleIssue = DoctorRules.checkHooksQuickFromContents(singleMap, "1.2.1");
		equal(singleIssue, "Git hook pre-commit outdated (0.49.0 → 1.2.1)");

		// Multiple outdated hooks -> deterministic order & oldest version selected.
		final multiMap:Map<String, String> = [
			"post-checkout" => "#!/bin/sh\n# bd-hooks-version: 0.55.0\n",
			"pre-commit" => "#!/bin/sh\n# bd-hooks-version: 0.50.0\n",
			"pre-push" => "#!/bin/sh\n# bd-hooks-version: 0.42.3\n"
		];
		equal(DoctorRules.checkHooksQuickFromContents(multiMap, "1.2.1"), "Git hooks outdated: pre-commit, pre-push, post-checkout (0.42.3 → 1.2.1)");

		final hint = DoctorView.renderCheckHealthHint([singleIssue]);
		equal(hint, [
			"💡 bd doctor recommends a health check:",
			"   • Git hook pre-commit outdated (0.49.0 → 1.2.1)",
			"   Run 'bd doctor' for details, or 'bd doctor --fix' to auto-repair",
			"   (Suppress with: bd config set hints.doctor false)",
			""
		].join("\n"));
	}

	static function artifactsClassificationAndViewContracts():Void {
		// Redirect-expected locations.
		assertTrue(DoctorRules.isRedirectExpectedLocation("worker-a", "polecats", false, false), "polecats/<name>/.beads");
		assertTrue(DoctorRules.isRedirectExpectedLocation("alice", "crew", false, false), "crew/<name>/.beads");
		assertTrue(DoctorRules.isRedirectExpectedLocation("rig", "refinery", false, false), "refinery/rig/.beads");
		assertTrue(DoctorRules.isRedirectExpectedLocation("main", "beads-worktrees", false, false), "beads-worktrees/<name>/.beads");
		assertTrue(DoctorRules.isRedirectExpectedLocation("myrig", "town", true, true), "rig root with mayor/rig/.beads");
		assertTrue(!DoctorRules.isRedirectExpectedLocation("myrig", "town", true, false), "rig root without mayor/rig/.beads");
		assertTrue(!DoctorRules.isRedirectExpectedLocation("project", "workspace", false, false), "normal repo");

		// SQLite artifact classification.
		final db = DoctorRules.classifySqliteArtifact("/repo/.beads/beads.db", "beads.db", false);
		assertTrue(db != null && db.type == "sqlite" && !db.safeDelete, "beads.db not safe-delete");
		final wal = DoctorRules.classifySqliteArtifact("/repo/.beads/beads.db-wal", "beads.db-wal", false);
		assertTrue(wal != null && wal.safeDelete, "beads.db-wal safe-delete");
		final shm = DoctorRules.classifySqliteArtifact("/repo/.beads/beads.db-shm", "beads.db-shm", false);
		assertTrue(shm != null && shm.safeDelete, "beads.db-shm safe-delete");
		final bak = DoctorRules.classifySqliteArtifact("/repo/.beads/beads.backup-20260101.db", "beads.backup-20260101.db", false);
		assertTrue(bak != null && bak.safeDelete && bak.description == "pre-migration backup", "pre-migration backup safe-delete");
		equal(DoctorRules.classifySqliteArtifact("/repo/.beads/dolt", "dolt", true), null);
		equal(DoctorRules.classifySqliteArtifact("/repo/.beads/metadata.json", "metadata.json", false), null);

		// Cruft .beads classification.
		equal(DoctorRules.classifyCruftBeadsEntries("/repo/polecats/w/.beads", ["redirect", ".gitkeep"]), null);
		final smallCruft = DoctorRules.classifyCruftBeadsEntries("/repo/polecats/w/.beads", ["redirect", "issues.jsonl", "config.yaml"]);
		assertTrue(smallCruft != null
			&& smallCruft.safeDelete
			&& smallCruft.description == "should be redirect-only but contains: issues.jsonl, config.yaml",
			"small cruft lists names");
		final bigCruft = DoctorRules.classifyCruftBeadsEntries("/repo/polecats/w/.beads", ["a", "b", "c", "d", "e", "f"]);
		assertTrue(bigCruft != null
			&& bigCruft.description == "should be redirect-only but contains 6 extra files", "more than 5 files summarizes count");

		// Redirect target parsing and recognizable db filename.
		equal(DoctorRules.parseRedirectTargetLine("# comment\n\n  ../../.beads  \n# trailing\n"), "../../.beads");
		equal(DoctorRules.parseRedirectTargetLine("# only comment\n   \n"), "");
		assertTrue(DoctorRules.isRecognizableDatabaseFileName("beads.db"), "beads.db recognized");
		assertTrue(!DoctorRules.isRecognizableDatabaseFileName("beads.backup-1.db"), "backup db excluded");
		assertTrue(!DoctorRules.isRecognizableDatabaseFileName("vc.db"), "vc.db excluded");

		// Empty artifact report rendering.
		final plainStyles = TerminalStyles.plain(_ -> new IdentityStyle());
		final emptyReport = DoctorRules.buildArtifactReport([], [], []);
		equal(emptyReport.totalCount, 0);
		equal(emptyReport.safeDeleteCount, 0);
		equal(DoctorView.renderArtifactsHuman(emptyReport, plainStyles), "No classic artifacts detected.\n");
		equal(DoctorView.renderArtifactsJson(emptyReport), '{\n  "schema_version": 1,\n  "total_count": 0\n}\n');

		// Populated artifact report rendering.
		final populated = DoctorRules.buildArtifactReport([db, wal], [smallCruft], [
			{
				path: "/repo/wt/.beads/redirect",
				type: "redirect",
				description: "redirect target does not exist: ../missing/.beads",
				safeDelete: false
			}
		]);
		equal(populated.totalCount, 4);
		equal(populated.safeDeleteCount, 2);

		final human = DoctorView.renderArtifactsHuman(populated, plainStyles, false);
		assertTrue(StringTools.startsWith(human, "Found 4 classic artifact(s) (2 safe to delete):\n\nSQLite Artifacts (2):\n"), "artifacts human header");
		assertTrue(human.indexOf("  /repo/.beads/beads.db\n    SQLite database file (Dolt is active backend)\n") >= 0, "non-safe has no [safe] tag");
		assertTrue(human.indexOf("  /repo/.beads/beads.db-wal [safe]\n") >= 0, "safe artifact has [safe] tag");
		assertTrue(human.indexOf("Cruft .beads Directories (1):\n") >= 0, "cruft section");
		assertTrue(human.indexOf("Redirect Issues (1):\n") >= 0, "redirect section");
		assertTrue(StringTools.endsWith(human, "Run 'bd doctor --check=artifacts --clean' to remove safe-to-delete artifacts.\n"), "artifacts clean hint");

		// Non-safe-only report with --clean prints manual review required.
		final manualOnly = DoctorRules.buildArtifactReport([db], [], []);
		final cleanManual = DoctorView.renderArtifactsHuman(manualOnly, plainStyles, true);
		assertTrue(StringTools.endsWith(cleanManual, "No artifacts are safe to auto-delete. Manual review required.\n"), "manual review notice");

		final artifactsJson = DoctorView.renderArtifactsJson(populated);
		assertTrue(artifactsJson.indexOf('"cruft_beads_dirs": 1') >= 0, "artifacts json cruft count");
		assertTrue(artifactsJson.indexOf('"redirect_issues": 1') >= 0, "artifacts json redirect count");
		assertTrue(artifactsJson.indexOf('"safe_delete_count": 2') >= 0, "artifacts json safe_delete_count");
		assertTrue(artifactsJson.indexOf('"sqlite_artifacts": 2') >= 0, "artifacts json sqlite_artifacts");
		assertTrue(artifactsJson.indexOf('"total_count": 4') >= 0, "artifacts json total_count");
	}

	static function conventionsRulesAndViewContracts():Void {
		// Lint: bug requires Steps to Reproduce + Acceptance Criteria; task/feature requires Acceptance Criteria;
		// epic accepts Success Criteria or Acceptance Criteria; chore has no required sections.
		final passingIssues = [
			{
				issueType: "bug",
				description: "## Steps to Reproduce\nRun cmd\n## Acceptance Criteria\nPasses",
				acceptanceCriteria: ""
			},
			{
				issueType: "task",
				description: "Implement check",
				acceptanceCriteria: "Unit tests pass"
			},
			{
				issueType: "epic",
				description: "## Acceptance Criteria\nShipped",
				acceptanceCriteria: ""
			},
			{
				issueType: "chore",
				description: "",
				acceptanceCriteria: ""
			}
		];
		final lintPass = DoctorRules.evaluateConventionsLint(passingIssues);
		equal(lintPass.status, "ok");
		equal(lintPass.message, "all 4 open issues pass template checks");
		equal(lintPass.fix, "");

		final failingIssues = passingIssues.concat([
			{issueType: "bug", description: "broken", acceptanceCriteria: ""},
			{issueType: "decision", description: "short", acceptanceCriteria: ""}
		]);
		final lintWarn = DoctorRules.evaluateConventionsLint(failingIssues);
		equal(lintWarn.status, "warning");
		equal(lintWarn.message, "2 of 6 open issues missing recommended sections");
		equal(lintWarn.fix, "bd lint");

		// Stale & orphans.
		final staleOk = DoctorRules.evaluateConventionsStale(0);
		equal(staleOk.status, "ok");
		equal(staleOk.message, "no issues inactive for 14+ days");
		final staleWarn = DoctorRules.evaluateConventionsStale(3);
		equal(staleWarn.status, "warning");
		equal(staleWarn.message, "3 issues inactive for 14+ days");
		equal(staleWarn.fix, "bd stale");

		final orphansSkipped = DoctorRules.evaluateConventionsOrphans(0, true);
		equal(orphansSkipped.status, "ok");
		equal(orphansSkipped.message, "orphan check skipped (no git history)");

		final orphansMatched = DoctorRules.matchOrphanCommits([
			{id: "demo-1", title: "First", status: "open"},
			{id: "demo-2.1", title: "Nested", status: "in_progress"},
			{id: "demo-3", title: "Unreferenced", status: "open"}
		], "demo",
			"abc1234 feat: land (demo-1) and (demo-2.1)\ndef5678 repeat (demo-1)\n9999999 other (other-1)\n");
		equal(orphansMatched.length, 2);
		equal(orphansMatched[0].id, "demo-1");
		equal(orphansMatched[0].latestCommit, "abc1234");
		equal(orphansMatched[1].id, "demo-2.1");

		final orphansWarn = DoctorRules.evaluateConventionsOrphans(orphansMatched.length, false);
		equal(orphansWarn.status, "warning");
		equal(orphansWarn.message, "2 issues referenced in commits but still open");
		equal(orphansWarn.fix, "bd orphans");

		final allOkChecks:Array<DoctorCheck> = [lintPass, staleOk, DoctorRules.evaluateConventionsOrphans(0, false)];
		assertTrue(DoctorRules.conventionsOverallOk(allOkChecks), "overall_ok true when all ok");
		final plainStyles = TerminalStyles.plain(_ -> new IdentityStyle());
		final humanOk = DoctorView.renderConventionsHuman(allOkChecks, plainStyles);
		assertTrue(humanOk.indexOf("CONVENTIONS\n") >= 0, "conventions heading");
		assertTrue(humanOk.indexOf("✓ 3 passed  ⚠ 0 warnings\n") >= 0, "3 passed 0 warnings summary");
		assertTrue(StringTools.endsWith(humanOk, "\n✓ All convention checks passed\n"), "all passed footer");

		final mixedChecks:Array<DoctorCheck> = [lintWarn, staleOk, orphansWarn];
		assertTrue(!DoctorRules.conventionsOverallOk(mixedChecks), "overall_ok false when any warning");
		final humanWarn = DoctorView.renderConventionsHuman(mixedChecks, plainStyles);
		assertTrue(humanWarn.indexOf("  ⚠  conventions.lint 2 of 6 open issues missing recommended sections\n     Fix: bd lint\n") >= 0, "lint fix line");
		assertTrue(StringTools.endsWith(humanWarn, "✓ 1 passed  ⚠ 2 warnings\n"), "1 passed 2 warnings summary");
		assertTrue(humanWarn.indexOf("All convention checks passed") < 0, "no all-passed footer on warnings");

		// JSON non-envelope uses sorted map keys; envelope mode preserves struct field order.
		final sortedJson = DoctorView.renderConventionsJson("/repo", mixedChecks, false);
		assertTrue(StringTools.startsWith(sortedJson, '{\n  "checks": [\n    {\n      "category": "Conventions",\n      "fix": "bd lint",\n'),
			"non-envelope sorted map order");
		assertTrue(sortedJson.indexOf('"overall_ok": false') >= 0, "overall_ok false in json");
		assertTrue(sortedJson.indexOf('"path": "/repo"') >= 0, "path in json");

		final structJson = DoctorView.renderConventionsJson("/repo", mixedChecks, true);
		assertTrue(StringTools.startsWith(structJson,
			'{\n  "path": "/repo",\n  "checks": [\n    {\n      "name": "conventions.lint",\n      "status": "warning",\n'),
			"envelope preserves struct order");
		assertTrue(StringTools.endsWith(structJson, '  "overall_ok": false,\n  "schema_version": 1\n}\n'), "envelope lifts schema_version");
	}

	static function pollutionScoringAndViewContracts():Void {
		assertTrue(DoctorRules.isTestIssueTitle("test-something"), "test- prefix");
		assertTrue(DoctorRules.isTestIssueTitle("Debug_run"), "case-insensitive debug_ prefix");
		assertTrue(DoctorRules.isTestIssueTitle("benchmark latency"), "benchmark space prefix");
		assertTrue(!DoctorRules.isTestIssueTitle("testing framework"), "testing without separator is not a prefix");

		assertTrue(DoctorRules.isSequentialIssueId("bd-123"), "sequential lowercase-digits");
		assertTrue(!DoctorRules.isSequentialIssueId("bd-a1b2"), "hash ID is not sequential");
		assertTrue(!DoctorRules.isSequentialIssueId("bd-1.2"), "dotted ID is not sequential");

		// 1. Clean issue -> score 0.0 -> excluded.
		// 2. Hash ID + test prefix + empty desc -> IEEE-754 0.7 + 0.2 = 0.8999999999999999 (< 0.9 -> medium bucket!).
		// 3. Sequential ID + generic "test issue" title + empty desc -> 0.7 + 0.4 + 0.2 + 0.5 = 1.8 (>= 0.9 -> high bucket!).
		// 4. Non-test title + sequential ID + short desc (0.4 + 0.1 = 0.5 < 0.7) -> excluded unless in a 10-issue burst (+0.3 = 0.8 -> medium!).
		final baseIssues:Array<PollutionIssueInput> = [
			{
				id: "app-abc1",
				title: "Fix login timeout on slow network",
				description: "Detailed production bug report with reproduction steps and logs.",
				createdAt: "2026-04-01T10:00:05Z"
			},
			{
				id: "app-abc2",
				title: "test-ephemeral check",
				description: "",
				createdAt: "2026-04-01T10:05:10Z"
			},
			{
				id: "app-42",
				title: "Test issue for smoke",
				description: "",
				createdAt: "2026-04-01T10:06:00Z"
			}
		];
		final detected = DoctorRules.detectTestPollution(baseIssues);
		equal(detected.length, 2);
		equal(detected[0].id, "app-abc2");
		equal(detected[1].id, "app-42");

		final split = DoctorRules.splitPollutionByConfidence(detected);
		equal(split.high.length, 1);
		equal(split.high[0].id, "app-42");
		equal(split.medium.length, 1);
		equal(split.medium[0].id, "app-abc2");
		equal(DoctorRules.formatScoreTwoDecimals(detected[0].score), "0.90");
		equal(DoctorRules.formatScoreTwoDecimals(detected[1].score), "1.80");

		// Burst of 10 sequential short-description issues in the same minute pushes score from 0.5 to 0.8.
		final burst = new Array<PollutionIssueInput>();
		for (i in 1...11) {
			burst.push({
				id: 'proj-${i}',
				title: 'Item ${i}',
				description: "short",
				createdAt: '2026-04-02T12:00:${i < 10 ? "0" + i : "" + i}Z'
			});
		}
		final burstDetected = DoctorRules.detectTestPollution(burst);
		equal(burstDetected.length, 10);
		assertTrue(burstDetected[0].reasons.indexOf("Created with 9 other issues in same minute") >= 0, "burst reason matches upstream");

		// Empty and populated pollution views.
		equal(DoctorView.renderPollutionHuman([]), "No test pollution detected!\n");
		equal(DoctorView.renderPollutionJson([]), '{\n  "issues": [],\n  "polluted_count": 0,\n  "schema_version": 1\n}\n');

		final human = DoctorView.renderPollutionHuman(detected);
		assertTrue(StringTools.startsWith(human, "Found 2 potential test issues:\n\nHigh Confidence (score ≥ 0.9):\n"), "pollution high header");
		assertTrue(human.indexOf('  app-42: "Test issue for smoke" (score: 1.80)\n') >= 0, "high item formatted with %q and %.2f");
		assertTrue(human.indexOf("Medium Confidence (score 0.7-0.9):\n") >= 0, "pollution medium header");
		assertTrue(human.indexOf('  app-abc2: "test-ephemeral check" (score: 0.90)\n') >= 0, "0.7+0.2 falls in medium bucket and formats 0.90");
		assertTrue(StringTools.endsWith(human, "Run 'bd doctor --check=pollution --clean' to delete these issues (with confirmation).\n"),
			"pollution clean hint");

		final json = DoctorView.renderPollutionJson(detected);
		assertTrue(json.indexOf('"high_confidence": 1') >= 0, "pollution json high count");
		assertTrue(json.indexOf('"medium_confidence": 1') >= 0, "pollution json medium count");
		assertTrue(json.indexOf('"polluted_count": 2') >= 0, "pollution json total count");
		assertTrue(json.indexOf('"score": 0.8999999999999999') >= 0, "IEEE-754 score preserved in JSON");
		assertTrue(json.indexOf('"score": 1.8') >= 0, "high score rendered cleanly");

		equal(DoctorRules.goQuotePure('say "hi"\n'), '"say \\"hi\\"\\n"');
	}

	static function targetScopingAndSafetyRuleContracts():Void {
		// Target path scoping (`[P0-2]`): rebind Invocation.directory only when positional `[path]` is given without explicit `--db` / `BEADS_DB`.
		assertTrue(DoctorRules.shouldScopeInvocationToTargetPath("/tmp/other-repo", "", null), "positional path without --db scopes invocation");
		assertTrue(DoctorRules.shouldScopeInvocationToTargetPath("./sibling", "", ""), "relative positional path without --db scopes invocation");
		assertTrue(!DoctorRules.shouldScopeInvocationToTargetPath("", "", null), "empty pathArg does not rebind");
		assertTrue(DoctorRules.shouldScopeInvocationToTargetPath("   ", "", null), "non-empty whitespace pathArg scopes consistently with resolveTargetPath");
		assertTrue(!DoctorRules.shouldScopeInvocationToTargetPath("/tmp/other", "/explicit/.beads/beads.db", null), "explicit databasePath prevents rebind");
		assertTrue(!DoctorRules.shouldScopeInvocationToTargetPath("/tmp/other", "", "/explicit/db"), "explicit databaseFlag prevents rebind");

		// Strict child containment for `fixPermissions` (`[P0-3 #2]`).
		assertTrue(DoctorRules.isStrictChildRelativePath("dolt"), "direct child dolt allowed");
		assertTrue(DoctorRules.isStrictChildRelativePath("embeddeddolt/beads"), "nested child allowed");
		assertTrue(!DoctorRules.isStrictChildRelativePath(""), "empty rel path rejected");
		assertTrue(!DoctorRules.isStrictChildRelativePath("."), "dot (beadsDir itself) rejected");
		assertTrue(!DoctorRules.isStrictChildRelativePath(".."), "dot-dot rejected");
		assertTrue(!DoctorRules.isStrictChildRelativePath("../outside"), "posix escape rejected");
		assertTrue(!DoctorRules.isStrictChildRelativePath("..\\outside"), "windows escape rejected");
		assertTrue(!DoctorRules.isStrictChildRelativePath("/etc/passwd"), "absolute path rejected");

		// Read-only / dry-run directory permission check (`[P0-4 #3]`).
		assertTrue(DoctorRules.hasOwnerReadWriteExecPerm("-rwx------"), "0700 grants owner rwx");
		assertTrue(DoctorRules.hasOwnerReadWriteExecPerm("-rwxr-xr-x"), "0755 grants owner rwx");
		assertTrue(!DoctorRules.hasOwnerReadWriteExecPerm("-r-x------"), "0500 lacks owner write");
		assertTrue(!DoctorRules.hasOwnerReadWriteExecPerm("-rw-------"), "0600 lacks owner execute");
		assertTrue(!DoctorRules.hasOwnerReadWriteExecPerm("----------"), "0000 rejected");
		assertTrue(!DoctorRules.hasOwnerReadWriteExecPerm(""), "empty perm string rejected");
	}

	static function baseRoute(overrides:{
		?proxiedServer:Bool,
		?embeddedMode:Bool,
		?orchestratorRoot:Bool,
		?fix:Bool,
		?checkHealth:Bool,
		?perf:Bool,
		?checkFlag:String,
		?clean:Bool,
		?yes:Bool,
		?deep:Bool,
		?server:Bool,
		?migration:String
	}):DoctorRouteInput {
		return {
			proxiedServer: overrides.proxiedServer == true,
			embeddedMode: overrides.embeddedMode != null ? overrides.embeddedMode : true,
			orchestratorRoot: overrides.orchestratorRoot == true,
			fix: overrides.fix == true,
			checkHealth: overrides.checkHealth == true,
			perf: overrides.perf == true,
			checkFlag: overrides.checkFlag != null ? overrides.checkFlag : "",
			clean: overrides.clean == true,
			yes: overrides.yes == true,
			deep: overrides.deep == true,
			server: overrides.server == true,
			migration: overrides.migration != null ? overrides.migration : ""
		};
	}

	static function assertTrue(condition:Bool, label:String):Void {
		checks++;
		if (!condition)
			throw 'assertion failed: ${label}';
	}

	static function equal<T>(actual:T, expected:T):Void {
		checks++;
		if (Std.string(actual) != Std.string(expected))
			throw 'assertion failed: expected ${Std.string(expected)}, got ${Std.string(actual)}';
	}
}

private final class IdentityStyle implements TextStyle {
	public function new() {}

	public function render(text:String):String {
		return text;
	}
}
