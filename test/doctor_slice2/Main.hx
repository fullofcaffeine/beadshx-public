import beadshx.cli.DoctorFixRules;
import beadshx.cli.DoctorFixRules.ArtifactCleanupAction;
import beadshx.cli.DoctorFixRules.InteractiveFixChoice;
import beadshx.cli.DoctorRules;
import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.DoctorRules.DoctorExecutionRoute;
import beadshx.cli.DoctorRules.DoctorRouteInput;
import beadshx.cli.DoctorServerView;
import beadshx.cli.DoctorServerView.DeepValidationResult;
import beadshx.cli.DoctorServerView.DoctorDiagnosticResult;
import beadshx.cli.DoctorServerView.ServerHealthResult;
import beadshx.cli.DoctorServerView.ValidateCheckEntry;
import beadshx.cli.DoctorView;
import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.TextStyle;

/**
	Pure target-neutral `--interp` contract suite for `DoctorFixRules.hx`,
	`DoctorServerView.hx`, `DoctorRules.hx`, and `DoctorView.hx`
	(`beadshx-m12-07` Slice 2).

	Verifies `orderDoctorFixes` (`Blocked State` pinned last at `1001`),
	`#4692` co-located `redirect` + `metadata.json` preservation, JSONL/SQLite
	artifact cleanup safety, path-escape guards, confirmation & non-TTY refusals,
	`--dry-run` plan rendering, `--fix-child-parent` opt-in guard,
	`doctor.suppress.<slug>` warning filtering, execution route precedence, and
	exact `--server`, `--check=validate`, `--deep`, `--output`, and `--agent`
	ZFC JSON and human renderers without any `@:goNative` imports.
**/
class Main {
	static var checks = 0;

	static function main():Void {
		orderDoctorFixesContracts();
		artifactSafetyAndRedirect4692Contracts();
		confirmationNonTtyAndDryRunContracts();
		suppressionGitignoreLockAndDbNameContracts();
		executionRouteAndSlice2ViewHelpersContracts();
		serverHealthViewContracts();
		validateViewContracts();
		deepValidationViewContracts();
		fullDoctorAndAgentViewContracts();
		stealthPrefixAndServerInvariantContracts();
		Sys.println('doctor_slice2 Haxe contracts: PASS (${checks} assertions)');
	}

	static function orderDoctorFixesContracts():Void {
		// Priorities match cmd/bd/doctor_fix.go:212-239.
		equal(DoctorFixRules.fixPriority("Gitignore"), 0);
		equal(DoctorFixRules.fixPriority("Project Gitignore"), 1);
		equal(DoctorFixRules.fixPriority("Metadata Config"), 2);
		equal(DoctorFixRules.fixPriority("Lock Files"), 3);
		equal(DoctorFixRules.fixPriority("Permissions"), 5);
		equal(DoctorFixRules.fixPriority("Project Identity"), 12);
		equal(DoctorFixRules.fixPriority("Orphaned Dependencies"), 1000);
		equal(DoctorFixRules.fixPriority("Child-Parent Dependencies"), 1000);
		equal(DoctorFixRules.fixPriority("Cross-Table Duplicates"), 1000);
		equal(DoctorFixRules.fixPriority("Unlisted Future Graph Fix"), 1000);
		equal(DoctorFixRules.fixPriority("Blocked State"), 1001);

		// Regression guard (bd-6dnrw.37): Blocked State runs AFTER every graph-mutating fix.
		final graphFixes = [
			mkCheck("Dependency Keys", "warning", "keys", "fix"),
			mkCheck("Blocked State", "warning", "stale", "fix"),
			mkCheck("Orphaned Dependencies", "warning", "orphans", "fix"),
			mkCheck("Child-Parent Dependencies", "warning", "child-parent", "fix"),
			mkCheck("Cross-Table Duplicates", "error", "dups", "fix")
		];
		final orderedGraph = DoctorFixRules.orderDoctorFixes(graphFixes);
		equal(namesOf(orderedGraph).join(","), "Dependency Keys,Orphaned Dependencies,Child-Parent Dependencies,Cross-Table Duplicates,Blocked State");
		// Original slice must not be mutated in place.
		equal(graphFixes[1].name, "Blocked State");

		// Blocked State stays last even when appended FIRST before unlisted future fixes.
		final futureFixes = [
			mkCheck("Blocked State", "warning", "stale", "fix"),
			mkCheck("Future Graph Fix", "warning", "future", "fix"),
			mkCheck("Child-Parent Dependencies", "warning", "child-parent", "fix")
		];
		final orderedFuture = DoctorFixRules.orderDoctorFixes(futureFixes);
		equal(orderedFuture[orderedFuture.length - 1].name, "Blocked State");
		equal(orderedFuture[0].name, "Future Graph Fix");
		equal(orderedFuture[1].name, "Child-Parent Dependencies");

		// Early ordered fixes sort ahead of unlisted graph fixes and Blocked State.
		final mixed = [
			mkCheck("Blocked State", "warning", "stale", "fix"),
			mkCheck("Orphaned Dependencies", "warning", "orphans", "fix"),
			mkCheck("Permissions", "error", "chmod", "fix"),
			mkCheck("Lock Files", "warning", "locks", "fix"),
			mkCheck("Metadata Config", "error", "meta", "fix"),
			mkCheck("Gitignore", "warning", "gi", "fix")
		];
		equal(namesOf(DoctorFixRules.orderDoctorFixes(mixed)).join(","),
			"Gitignore,Metadata Config,Lock Files,Permissions,Orphaned Dependencies,Blocked State");

		// collectFixableChecks keeps only warning/error checks with non-empty fix.
		final candidates = [
			mkCheck("OK Check", "ok", "good", "ignored fix"),
			mkCheck("Warn No Fix", "warning", "info", ""),
			mkCheck("Warn With Fix", "warning", "bad", "bd doctor --fix"),
			mkCheck("Err With Fix", "error", "broken", "bd init")
		];
		equal(namesOf(DoctorFixRules.collectFixableChecks(candidates)).join(","), "Warn With Fix,Err With Fix");
	}

	static function artifactSafetyAndRedirect4692Contracts():Void {
		// JSONL artifact safety in Dolt-native dirs.
		equal(DoctorFixRules.classifyJsonlArtifactAction("issues.jsonl.new", 128), ArtifactRemove("JSONL artifact"));
		equal(DoctorFixRules.classifyJsonlArtifactAction("interactions.jsonl", 0), ArtifactRemove("empty interactions log"));
		equal(DoctorFixRules.classifyJsonlArtifactAction("interactions.jsonl", 42), ArtifactSkip("not empty"));
		equal(DoctorFixRules.classifyJsonlArtifactAction("issues.jsonl", 0), ArtifactSkip("issues.jsonl in dolt-native dir"));
		equal(DoctorFixRules.classifyJsonlArtifactAction("issues.jsonl", 999), ArtifactSkip("issues.jsonl in dolt-native dir"));
		equal(DoctorFixRules.classifyJsonlArtifactAction("routes.jsonl", 10), ArtifactIgnore);

		// SQLite artifact safety.
		equal(DoctorFixRules.classifySqliteCleanAction("beads.db-wal", false), ArtifactRemove("SQLite WAL/SHM"));
		equal(DoctorFixRules.classifySqliteCleanAction("beads.db-shm", false), ArtifactRemove("SQLite WAL/SHM"));
		equal(DoctorFixRules.classifySqliteCleanAction("beads.backup-20260401.db", false), ArtifactRemove("pre-migration backup"));
		equal(DoctorFixRules.classifySqliteCleanAction("beads.db", false), ArtifactSkip("needs review"));
		equal(DoctorFixRules.classifySqliteCleanAction("beads.db-wal", true), ArtifactIgnore);
		equal(DoctorFixRules.classifySqliteCleanAction("dolt", true), ArtifactIgnore);
		equal(DoctorFixRules.classifySqliteCleanAction("metadata.json", false), ArtifactIgnore);

		// #4692: co-located redirect + metadata.json preservation in redirect-only dirs.
		assertTrue(DoctorFixRules.shouldPreserveCruftEntry("redirect", true), "preserve redirect when redirect present");
		assertTrue(DoctorFixRules.shouldPreserveCruftEntry("redirect", false), "preserve redirect even when flag false");
		assertTrue(DoctorFixRules.shouldPreserveCruftEntry(".gitkeep", true), "preserve .gitkeep with redirect");
		assertTrue(DoctorFixRules.shouldPreserveCruftEntry(".gitkeep", false), "preserve .gitkeep without redirect");
		assertTrue(DoctorFixRules.shouldPreserveCruftEntry("metadata.json", true), "#4692 preserve metadata.json when redirect co-exists");
		assertTrue(!DoctorFixRules.shouldPreserveCruftEntry("metadata.json", false), "delete stale metadata.json when redirect absent");
		assertTrue(!DoctorFixRules.shouldPreserveCruftEntry("issues.jsonl", true), "delete cruft issues.jsonl in redirect-only dir");
		assertTrue(!DoctorFixRules.shouldPreserveCruftEntry("config.yaml", true), "delete cruft config.yaml in redirect-only dir");

		// Path-escape guards.
		assertTrue(DoctorFixRules.isRelativePathEscape(""), "empty rel path rejected");
		assertTrue(DoctorFixRules.isRelativePathEscape(".."), "dot-dot rejected");
		assertTrue(DoctorFixRules.isRelativePathEscape("../outside"), "posix escape rejected");
		assertTrue(DoctorFixRules.isRelativePathEscape("..\\outside"), "windows escape rejected");
		assertTrue(DoctorFixRules.isRelativePathEscape("/etc/passwd"), "absolute path rejected");
		assertTrue(!DoctorFixRules.isRelativePathEscape("issues.jsonl"), "normal child allowed");
		assertTrue(!DoctorFixRules.isRelativePathEscape("..hidden"), "leading double-dot filename allowed");

		assertTrue(DoctorFixRules.isSafeDirectChildName("config.yaml"), "normal child name safe");
		assertTrue(!DoctorFixRules.isSafeDirectChildName(""), "empty name unsafe");
		assertTrue(!DoctorFixRules.isSafeDirectChildName("."), "dot unsafe");
		assertTrue(!DoctorFixRules.isSafeDirectChildName(".."), "dot-dot unsafe");
		assertTrue(!DoctorFixRules.isSafeDirectChildName("a/b"), "slash in child name unsafe");
		assertTrue(!DoctorFixRules.isSafeDirectChildName("a\\b"), "backslash in child name unsafe");
	}

	static function confirmationNonTtyAndDryRunContracts():Void {
		// [y/N] clean confirmation (strictly "y").
		assertTrue(DoctorFixRules.isConfirmCleanAccepted("y"), "clean accepts y");
		assertTrue(DoctorFixRules.isConfirmCleanAccepted(" Y \n"), "clean accepts trimmed uppercase Y");
		assertTrue(!DoctorFixRules.isConfirmCleanAccepted(""), "clean rejects empty default");
		assertTrue(!DoctorFixRules.isConfirmCleanAccepted("yes"), "clean matches upstream strings.ToLower(resp) != y");
		assertTrue(!DoctorFixRules.isConfirmCleanAccepted("n"), "clean rejects n");

		// (Y/n) fix confirmation.
		assertTrue(DoctorFixRules.isConfirmFixAccepted(""), "fix accepts empty default");
		assertTrue(DoctorFixRules.isConfirmFixAccepted("y"), "fix accepts y");
		assertTrue(DoctorFixRules.isConfirmFixAccepted("YES"), "fix accepts YES");
		assertTrue(!DoctorFixRules.isConfirmFixAccepted("n"), "fix rejects n");
		assertTrue(!DoctorFixRules.isConfirmFixAccepted("no"), "fix rejects no");

		// [y/n/a/q] interactive choices.
		equal(DoctorFixRules.parseInteractiveFixChoice("y"), ChoiceApprove);
		equal(DoctorFixRules.parseInteractiveFixChoice("Yes"), ChoiceApprove);
		equal(DoctorFixRules.parseInteractiveFixChoice(""), ChoiceSkip);
		equal(DoctorFixRules.parseInteractiveFixChoice("n"), ChoiceSkip);
		equal(DoctorFixRules.parseInteractiveFixChoice("NO"), ChoiceSkip);
		equal(DoctorFixRules.parseInteractiveFixChoice("a"), ChoiceApproveAll);
		equal(DoctorFixRules.parseInteractiveFixChoice("ALL"), ChoiceApproveAll);
		equal(DoctorFixRules.parseInteractiveFixChoice("q"), ChoiceQuit);
		equal(DoctorFixRules.parseInteractiveFixChoice("quit"), ChoiceQuit);
		equal(DoctorFixRules.parseInteractiveFixChoice("maybe"), ChoiceUnrecognized);

		// Non-TTY refusal formatting.
		final plain = TerminalStyles.plain(_ -> new IdentityStyle());
		equal(DoctorFixRules.renderNonTtyFixRefusal(plain, false),
			"\n⚠ Running in non-interactive mode\n  To auto-fix issues without prompting, use: bd doctor --fix --yes\n\n");
		equal(DoctorFixRules.renderNonTtyFixRefusal(plain, true),
			"\n⚠ Running in non-interactive mode\n  To auto-fix issues without prompting, use: bd doctor --validate --yes\n\n");
		equal(DoctorFixRules.renderNonTtyInteractiveRefusal(plain),
			"\n⚠ Interactive mode requires a terminal\n  Use 'bd doctor --fix --yes' for non-interactive mode\n\n");

		// --dry-run plan rendering (empty vs populated).
		equal(DoctorFixRules.renderDryRunPlan([mkCheck("Installation", "ok", "found", "")], plain), "\n✓ No fixable issues found (dry-run)\n");
		final dryPlan = DoctorFixRules.renderDryRunPlan([
			mkCheck("Metadata Config", "error", "metadata.json is missing", "Run 'bd doctor --fix'"),
			{
				name: "Gitignore",
				status: "warning",
				message: "Outdated .beads/.gitignore",
				detail: "Missing: backup/",
				fix: "Run: bd doctor --fix",
				category: "Git Integration"
			}
		], plain);
		assertTrue(StringTools.startsWith(dryPlan, "\n[DRY-RUN] The following issues would be fixed with --fix:\n\n"), "dry-run header");
		assertTrue(dryPlan.indexOf("  1. Metadata Config\n     Status: ERROR\n     Issue:  metadata.json is missing\n     Fix:    Run 'bd doctor --fix'\n") >= 0,
			"dry-run error card");
		assertTrue(dryPlan.indexOf("  2. Gitignore\n     Status: WARNING\n     Issue:  Outdated .beads/.gitignore\n     Detail: Missing: backup/\n     Fix:    Run: bd doctor --fix\n") >= 0,
			"dry-run warning card with detail");
		assertTrue(StringTools.endsWith(dryPlan, "[DRY-RUN] Would attempt to fix 2 issue(s)\nRun 'bd doctor --fix' to apply these fixes\n"), "dry-run footer");

		// --fix-child-parent opt-in guard.
		equal(DoctorFixRules.childParentOptInGuard(true), null);
		equal(DoctorFixRules.childParentOptInGuard(false), "  ⚠ Child→parent deps require explicit opt-in: bd doctor --fix --fix-child-parent\n");
	}

	static function suppressionGitignoreLockAndDbNameContracts():Void {
		// CheckNameToSlug.
		equal(DoctorFixRules.checkNameToSlug("Git Hooks"), "git-hooks");
		equal(DoctorFixRules.checkNameToSlug("CLI Version"), "cli-version");
		equal(DoctorFixRules.checkNameToSlug("Pending  Migrations"), "pending-migrations");
		equal(DoctorFixRules.checkNameToSlug("  -Leading Trailing- "), "leading-trailing");

		// extractSuppressedSlugs.
		final cfg:Map<String, String> = [
			"doctor.suppress.git-hooks" => "true",
			"doctor.suppress.pending-migrations" => "TRUE",
			"doctor.suppress.gitignore" => "false",
			"doctor.suppress." => "true",
			"other.key" => "true"
		];
		final suppressed = DoctorFixRules.extractSuppressedSlugs(cfg);
		assertTrue(suppressed.exists("git-hooks"), "lowercase true extracted");
		assertTrue(suppressed.exists("pending-migrations"), "uppercase TRUE extracted");
		assertTrue(!suppressed.exists("gitignore"), "false ignored");
		assertTrue(!suppressed.exists(""), "empty slug ignored");

		// Warning suppression preserves errors and OK checks, suppresses only matching warnings.
		final rawChecks = [
			mkCheck("Installation", "ok", "found", ""),
			mkCheck("Git Hooks", "warning", "outdated", "bd hooks install"),
			mkCheck("Pending Migrations", "error", "schema broken", "bd migrate"),
			mkCheck("Lock Files", "warning", "stale lock", "bd doctor --fix")
		];
		final suppRes = DoctorFixRules.applySuppressedWarnings(rawChecks, suppressed, false);
		equal(suppRes.suppressedCount, 1);
		equal(namesOf(suppRes.checks).join(","), "Installation,Pending Migrations,Lock Files");
		assertTrue(!suppRes.overallOk, "remaining error keeps overallOk false");

		// Suppressing the only warning (with zero errors) recomputes overallOk to true.
		final warnOnly = [
			mkCheck("Installation", "ok", "found", ""),
			mkCheck("Git Hooks", "warning", "outdated", "bd hooks install")
		];
		final suppWarnOnly = DoctorFixRules.applySuppressedWarnings(warnOnly, suppressed, false);
		equal(suppWarnOnly.suppressedCount, 1);
		equal(suppWarnOnly.checks.length, 1);
		assertTrue(suppWarnOnly.overallOk, "warning-only suppression flips overallOk to true");

		// OK check with matching slug is never suppressed.
		final okMatching = [mkCheck("Git Hooks", "ok", "hooks current", "")];
		final suppOk = DoctorFixRules.applySuppressedWarnings(okMatching, suppressed, true);
		equal(suppOk.suppressedCount, 0);
		equal(suppOk.checks.length, 1);

		// Missing gitignore patterns.
		final missingBeads = DoctorFixRules.missingBeadsGitignorePatterns("dolt/\n.env\n");
		assertTrue(missingBeads.indexOf("dolt/") < 0, "present pattern excluded");
		assertTrue(missingBeads.indexOf("backup/") >= 0, "missing backup/ detected");
		final missingProj = DoctorFixRules.missingProjectGitignorePatterns(".dolt/\n*.db\n");
		equal(missingProj.join(","), ".beads-credential-key,.beads/proxieddb/,*.gate.lock*");

		// Stale lock age rules (and Dolt-internal safety).
		assertTrue(!DoctorFixRules.isStaleLockAgeSeconds("dolt.bootstrap.lock", 300.0), "bootstrap lock at 5m boundary not stale");
		assertTrue(DoctorFixRules.isStaleLockAgeSeconds("dolt.bootstrap.lock", 301.0), "bootstrap lock > 5m stale");
		assertTrue(!DoctorFixRules.isStaleLockAgeSeconds(".sync.lock", 3599.0), "sync lock < 1h not stale");
		assertTrue(DoctorFixRules.isStaleLockAgeSeconds(".sync.lock", 3601.0), "sync lock > 1h stale");
		assertTrue(!DoctorFixRules.isStaleLockAgeSeconds("bd.sock.startlock", 30.0), "startlock at 30s not stale");
		assertTrue(DoctorFixRules.isStaleLockAgeSeconds("bd.sock.startlock", 31.0), "startlock > 30s stale");
		assertTrue(!DoctorFixRules.isStaleLockAgeSeconds("LOCK", 999999.0), "Dolt noms LOCK never matched");
		assertTrue(!DoctorFixRules.isStaleLockAgeSeconds("metadata.json", 999999.0), "metadata never matched");

		// SQL identifier & stale DB rules.
		assertTrue(DoctorFixRules.isValidSqlIdentifier("beads"), "simple identifier valid");
		assertTrue(DoctorFixRules.isValidSqlIdentifier("beads_proj_1"), "underscore+digits valid");
		assertTrue(!DoctorFixRules.isValidSqlIdentifier(""), "empty identifier invalid");
		assertTrue(!DoctorFixRules.isValidSqlIdentifier("1beads"), "leading digit invalid");
		assertTrue(!DoctorFixRules.isValidSqlIdentifier("beads-legacy"), "hyphen invalid strict identifier");
		assertTrue(DoctorFixRules.isHyphenatedLegacyDbName("beads-legacy"), "legacy hyphenated recognized");
		assertTrue(!DoctorFixRules.isHyphenatedLegacyDbName("1beads-legacy"), "leading-digit hyphenated rejected");
		assertTrue(!DoctorFixRules.isHyphenatedLegacyDbName("beads;DROP"), "SQL injection rejected");

		assertTrue(!DoctorFixRules.isStaleDatabaseName("information_schema"), "information_schema exempt");
		assertTrue(!DoctorFixRules.isStaleDatabaseName("mysql"), "mysql exempt");
		assertTrue(!DoctorFixRules.isStaleDatabaseName("beads"), "production beads exempt");
		assertTrue(DoctorFixRules.isStaleDatabaseName("testdb_1234abcd"), "testdb_ stale");
		assertTrue(DoctorFixRules.isStaleDatabaseName("doctest_foo"), "doctest_ stale");
		assertTrue(DoctorFixRules.isStaleDatabaseName("doctortest_bar"), "doctortest_ stale");
		assertTrue(DoctorFixRules.isStaleDatabaseName("beads_pt99"), "beads_pt stale");
		assertTrue(DoctorFixRules.isStaleDatabaseName("beads_vr12"), "beads_vr stale");
		assertTrue(DoctorFixRules.isStaleDatabaseName("beads_tabcd1234"), "beads_t stale");
	}

	static function executionRouteAndSlice2ViewHelpersContracts():Void {
		// Embedded mode gate remains strictly intact (code: "embedded_unsupported", exit 0).
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: true})), ExecEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: true, server: true})), ExecEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: true, deep: true})), ExecEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: true, fix: true})), ExecEmbeddedUnsupported("doctor"));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: true, checkFlag: "validate"})), ExecEmbeddedUnsupported("doctor --check=validate"));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: true, perf: true})), ExecEmbeddedUnsupported("doctor --perf"));

		// Embedded mode supports artifacts, conventions, pollution, and check-health.
		equal(DoctorRules.resolveExecutionRoute(baseRoute({
			embeddedMode: true,
			checkFlag: "artifacts",
			clean: true,
			yes: true
		})), ExecArtifacts(true, true));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({
			embeddedMode: true,
			checkFlag: "pollution",
			clean: true,
			yes: false
		})), ExecPollution(true, false));

		// Server mode dispatches Slice 2 routes directly.
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false, server: true})), ExecServerHealth);
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false, checkFlag: "validate"})), ExecValidate);
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false, deep: true})), ExecDeep);
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false})), ExecFullDiagnostics);
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false, fix: true})), ExecFullDiagnostics);
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false, migration: "bogus"})), ExecInvalidMigration("bogus"));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false, migration: "pre"})), ExecServerUnavailable("doctor --migration=pre"));
		equal(DoctorRules.resolveExecutionRoute(baseRoute({embeddedMode: false, perf: true})), ExecServerUnavailable("doctor --perf"));

		// Post-clean re-scan JSON (`alwaysDetailed = true`) emits full 6-key summary with `"findings": null`.
		final emptyReport = DoctorRules.buildArtifactReport([], [], []);
		final postCleanJson = DoctorView.renderArtifactsJson(emptyReport, true);
		assertTrue(postCleanJson.indexOf('"findings": null') >= 0, "post-clean empty findings serializes as null");
		assertTrue(postCleanJson.indexOf('"total_count": 0') >= 0, "post-clean total_count 0");
		assertTrue(postCleanJson.indexOf('"safe_delete_count": 0') >= 0, "post-clean safe_delete_count 0");

		// Pollution human output omits clean hint when `--clean` is active (`showCleanHint = false`).
		final pol = DoctorRules.detectTestPollution([
			{
				id: "app-42",
				title: "Test issue for smoke",
				description: "",
				createdAt: "2026-04-01T10:06:00Z"
			}
		]);
		final cleanHuman = DoctorView.renderPollutionHuman(pol, false);
		assertTrue(cleanHuman.indexOf("Found 1 potential test issues:") >= 0, "clean mode keeps findings list");
		assertTrue(cleanHuman.indexOf("Run 'bd doctor --check=pollution --clean'") < 0, "clean mode omits redundant hint");
	}

	static function serverHealthViewContracts():Void {
		final plain = TerminalStyles.plain(_ -> new IdentityStyle());
		final okResult:ServerHealthResult = {
			checks: [
				{
					name: "Server Reachable",
					status: "ok",
					message: "Connected to 127.0.0.1:3307",
					detail: "",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				{
					name: "Dolt Version",
					status: "ok",
					message: "Dolt 1.50.0",
					detail: "",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				{
					name: "Connection Pool",
					status: "ok",
					message: "Pool healthy",
					detail: "open: 1, in_use: 0, idle: 1",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				}
			],
			overallOk: true
		};

		// --server --json is compact single-line JSON with NO schema_version wrapper.
		final compact = DoctorServerView.renderServerHealthJson(okResult);
		assertTrue(StringTools.startsWith(compact, '{"checks":[{"name":"Server Reachable","status":"ok",'), "compact server json prefix");
		assertTrue(StringTools.endsWith(compact, '],"overall_ok":true}\n'), "compact server json suffix");
		assertTrue(compact.indexOf("\n") == compact.length - 1, "compact server json is single line");
		assertTrue(compact.indexOf("schema_version") < 0, "compact server json omits schema_version");

		final okHuman = DoctorServerView.renderServerHealthHuman(okResult, plain);
		assertTrue(StringTools.startsWith(okHuman, "Dolt Server Mode Health Check\n\n"), "server human header");
		assertTrue(okHuman.indexOf("  ✓  Server Reachable Connected to 127.0.0.1:3307\n") >= 0, "server check row");
		assertTrue(okHuman.indexOf("     └─ open: 1, in_use: 0, idle: 1\n") >= 0, "server tree detail");
		assertTrue(StringTools.endsWith(okHuman, "✓ 3 passed  ⚠ 0 warnings  ✗ 0 failed\n\n✓ All server health checks passed\n"), "server all-pass footer");

		final failResult:ServerHealthResult = {
			checks: [
				{
					name: "Server Reachable",
					status: "error",
					message: "Cannot connect to 127.0.0.1:3307",
					detail: "connection refused",
					fix: "Ensure dolt sql-server is running and accessible",
					category: DoctorServerView.CATEGORY_FEDERATION
				}
			],
			overallOk: false
		};
		final failHuman = DoctorServerView.renderServerHealthHuman(failResult, plain);
		assertTrue(failHuman.indexOf("⚠  FIXES NEEDED\n") >= 0, "fixes needed heading");
		assertTrue(failHuman.indexOf("Ensure dolt sql-server is running and accessible\n") >= 0, "fix line rendered");
	}

	static function validateViewContracts():Void {
		final plain = TerminalStyles.plain(_ -> new IdentityStyle());
		final entries:Array<ValidateCheckEntry> = [
			{check: mkCheck("Cross-Table Duplicates", "ok", "No cross-table duplicates", ""), fixable: true},
			{check: mkCheck("Duplicate Issues", "ok", "No duplicate issues", ""), fixable: false},
			{
				check: {
					name: "Orphaned Dependencies",
					status: "warning",
					message: "2 orphaned dependency reference(s)",
					detail: "a→missing, b→gone",
					fix: "Run 'bd doctor --fix' to remove orphaned dependencies",
					category: ""
				},
				fixable: true
			},
			{check: mkCheck("Test Pollution", "ok", "No test pollution detected", ""), fixable: false},
			{check: mkCheck("Git Conflicts", "ok", "No Dolt merge conflicts", ""), fixable: false}
		];
		assertTrue(!DoctorServerView.validateOverallOk(entries), "warning makes validate overall_ok false");

		final flatJson = DoctorServerView.renderValidateJson("/repo", entries, false);
		assertTrue(StringTools.startsWith(flatJson, '{\n  "checks": [\n'), "validate flat json sorted keys");
		assertTrue(flatJson.indexOf('"overall_ok": false') >= 0, "validate overall_ok false");
		assertTrue(flatJson.indexOf('"schema_version": 1') >= 0, "validate flat json schema_version");

		final envJson = DoctorServerView.renderValidateJson("/repo", entries, true);
		assertTrue(StringTools.startsWith(envJson, '{\n  "path": "/repo",\n  "checks": [\n'), "validate envelope struct order");

		final humanWarn = DoctorServerView.renderValidateHuman(entries, plain, false);
		assertTrue(humanWarn.indexOf("DATA INTEGRITY\n") >= 0, "validate category heading");
		assertTrue(humanWarn.indexOf("✓ 4 passed  ⚠ 1 warnings  ✗ 0 failed\n") >= 0, "validate counts");
		assertTrue(humanWarn.indexOf("Tip: Use 'bd doctor --check=validate --fix' to auto-repair fixable issues") >= 0, "validate fix tip");

		final humanAfterFix = DoctorServerView.renderValidateHuman(entries, plain, true);
		assertTrue(humanAfterFix.indexOf("Tip: Use 'bd doctor --check=validate --fix'") < 0, "validate omits tip when --fix already ran");

		final allOkEntries:Array<ValidateCheckEntry> = [
			{check: mkCheck("Cross-Table Duplicates", "ok", "No cross-table duplicates", ""), fixable: true}
		];
		assertTrue(DoctorServerView.validateOverallOk(allOkEntries), "all ok validate overall_ok true");
		assertTrue(StringTools.endsWith(DoctorServerView.renderValidateHuman(allOkEntries, plain, false), "✓ All data-integrity checks passed\n"),
			"validate all-passed footer");
	}

	static function deepValidationViewContracts():Void {
		final deep:DeepValidationResult = {
			parentConsistency: mkCheck("Parent Consistency", "ok", "All parent-child relationships valid", ""),
			dependencyIntegrity: {
				name: "Dependency Integrity",
				status: "error",
				message: "Found 1 broken dependencies",
				detail: "Examples: a→missing (blocks)",
				fix: "Run 'bd repair-deps' to remove broken dependencies",
				category: DoctorServerView.CATEGORY_METADATA
			},
			epicCompleteness: mkCheck("Epic Completeness", "warning", "Found 1 epics ready to close", "Run 'bd close <epic-id>' to close completed epics"),
			mailThreadIntegrity: mkCheck("Mail Thread Integrity", "ok", "All thread references valid", ""),
			moleculeIntegrity: mkCheck("Molecule Integrity", "ok", "No molecules to validate", ""),
			allChecks: [
				mkCheck("Parent Consistency", "ok", "All parent-child relationships valid", ""),
				{
					name: "Dependency Integrity",
					status: "error",
					message: "Found 1 broken dependencies",
					detail: "Examples: a→missing (blocks)",
					fix: "Run 'bd repair-deps' to remove broken dependencies",
					category: DoctorServerView.CATEGORY_METADATA
				},
				mkCheck("Epic Completeness", "warning", "Found 1 epics ready to close", "Run 'bd close <epic-id>' to close completed epics"),
				mkCheck("Mail Thread Integrity", "ok", "All thread references valid", ""),
				mkCheck("Molecule Integrity", "ok", "No molecules to validate", "")
			],
			totalIssues: 12,
			totalDependencies: 5,
			overallOk: false
		};

		equal(DoctorServerView.renderDeepValidationBanner(), "Running deep validation (may be slow on large databases)...\n\n");
		final deepJson = DoctorServerView.renderDeepValidationJson(deep);
		assertTrue(StringTools.startsWith(deepJson, '{\n  "parent_consistency": {\n'), "deep json struct order starts with parent_consistency");
		assertTrue(deepJson.indexOf('"total_issues": 12') >= 0, "deep json total_issues");
		assertTrue(deepJson.indexOf('"total_dependencies": 5') >= 0, "deep json total_dependencies");
		assertTrue(StringTools.endsWith(deepJson, '  "overall_ok": false\n}\n'), "deep json ends with overall_ok without schema_version");

		final deepHuman = DoctorServerView.renderDeepValidationHuman(deep);
		assertTrue(deepHuman.indexOf("Scanned: 12 issues, 5 dependencies\n\n") >= 0, "deep human counts");
		assertTrue(deepHuman.indexOf("[✓] Parent Consistency: All parent-child relationships valid\n") >= 0, "deep human pass icon");
		assertTrue(deepHuman.indexOf("[✗] Dependency Integrity: Found 1 broken dependencies\n") >= 0, "deep human error icon");
		assertTrue(deepHuman.indexOf("[!] Epic Completeness: Found 1 epics ready to close\n") >= 0, "deep human warn icon");
		assertTrue(StringTools.endsWith(deepHuman, "\nSome checks failed. See details above.\n"), "deep human fail footer");
	}

	static function fullDoctorAndAgentViewContracts():Void {
		final plain = TerminalStyles.plain(_ -> new IdentityStyle());
		final platform:Map<String, String> = ["os_arch" => "darwin", "backend" => "dolt"];
		final result:DoctorDiagnosticResult = {
			path: "/workspace/demo",
			checks: [
				{
					name: "Installation",
					status: "ok",
					message: ".beads/ directory found",
					detail: "",
					fix: "",
					category: DoctorServerView.CATEGORY_CORE
				},
				{
					name: "Gitignore",
					status: "warning",
					message: "Outdated .beads/.gitignore",
					detail: "Missing: backup/",
					fix: "Run: bd doctor --fix",
					category: DoctorServerView.CATEGORY_GIT
				},
				{
					name: "Metadata Config",
					status: "error",
					message: "metadata.json is missing",
					detail: "",
					fix: "Run 'bd doctor --fix' to regenerate with defaults",
					category: DoctorServerView.CATEGORY_CORE
				}
			],
			overallOk: false,
			cliVersion: "1.2.1",
			timestamp: "2026-04-01T12:00:00Z",
			platform: platform,
			suppressedCount: 2
		};

		// Full doctor JSON (flat & export).
		final docJson = DoctorServerView.renderDoctorResultJson(result, false);
		assertTrue(docJson.indexOf('"cli_version": "1.2.1"') >= 0, "doctor json cli_version");
		assertTrue(docJson.indexOf('"suppressed_count": 2') >= 0, "doctor json suppressed_count");
		assertTrue(docJson.indexOf('"schema_version": 1') >= 0, "doctor json schema_version");

		final exportJson = DoctorServerView.renderDoctorExportJson(result);
		assertTrue(StringTools.startsWith(exportJson, '{\n  "path": "/workspace/demo",\n'), "export json struct order");
		assertTrue(exportJson.indexOf('"timestamp": "2026-04-01T12:00:00Z"') >= 0, "export json timestamp");
		assertTrue(exportJson.indexOf('"backend": "dolt"') >= 0, "export json platform backend");
		assertTrue(exportJson.indexOf("schema_version") < 0, "export file omits schema_version");

		// Full doctor human output.
		final docHuman = DoctorServerView.renderDoctorHuman(result, false, plain);
		assertTrue(docHuman.indexOf("bd doctor v1.2.1") >= 0, "doctor human header");
		assertTrue(docHuman.indexOf("✓ 1 passed  ⚠ 1 warnings  ✗ 1 errors\n") >= 0, "doctor human counts");
		assertTrue(docHuman.indexOf("CORE SYSTEM (1/2 passed)\n") >= 0, "doctor human core category");
		assertTrue(docHuman.indexOf("GIT INTEGRATION (0/1 passed)\n") >= 0, "doctor human git category");
		assertTrue(docHuman.indexOf("(2 warnings suppressed via doctor.suppress config)\n") >= 0, "doctor human suppressed footer");

		// --agent ZFC wrapper.
		final freshDefault = DoctorServerView.enrichForAgent(mkCheck("Fresh Clone", "error", "database not found on configured server", ""));
		equal(freshDefault.severity, "blocking");
		assertTrue(freshDefault.explanation.indexOf("bd bootstrap") >= 0, "fresh clone bootstrap guidance");
		equal(freshDefault.commands.join(","), "bd bootstrap");

		final freshRemote = DoctorServerView.enrichForAgent(mkCheck("Fresh Clone", "error", "sync.remote is configured but database not found", ""));
		equal(freshRemote.commands.length, 2);
		equal(freshRemote.commands[0], "bd bootstrap");
		assertTrue(freshRemote.commands[1].indexOf("sync.remote") >= 0, "fresh clone sync.remote fallback command");

		final agentRes = DoctorServerView.buildAgentResult(result);
		equal(agentRes.passedCount, 1);
		equal(agentRes.diagnostics.length, 2);
		equal(agentRes.summary, "1 error(s) and 1 warning(s) found, 1 checks passed.");

		final agentJson = DoctorServerView.renderAgentResultJson(agentRes, true);
		assertTrue(StringTools.startsWith(agentJson, '{\n  "path": "/workspace/demo",\n  "overall_ok": false,\n'), "agent json struct order");
		assertTrue(agentJson.indexOf('"severity": "blocking"') >= 0, "agent json blocking severity");
		assertTrue(agentJson.indexOf('"passed_count": 1') >= 0, "agent json passed_count");

		final agentHuman = DoctorServerView.renderAgentDiagnosticsHuman(agentRes);
		assertTrue(StringTools.startsWith(agentHuman, "## bd doctor (agent diagnostic mode) v1.2.1\n\n"), "agent human heading");
		final errPos = agentHuman.indexOf("### ERROR: Metadata Config");
		final warnPos = agentHuman.indexOf("### WARNING: Gitignore");
		assertTrue(errPos >= 0 && warnPos > errPos, "agent human prints errors before warnings");
		assertTrue(StringTools.endsWith(agentHuman, "---\n1 other checks passed.\n"), "agent human footer");

		// All-passing agent result.
		final okAgent = DoctorServerView.buildAgentResult({
			path: "/workspace/ok",
			checks: [mkCheck("Installation", "ok", ".beads/ directory found", "")],
			overallOk: true,
			cliVersion: "1.2.1",
			timestamp: "",
			platform: null,
			suppressedCount: 0
		});
		equal(okAgent.summary, "All 1 checks passed. No issues found.");
		assertTrue(DoctorServerView.renderAgentDiagnosticsHuman(okAgent).indexOf("All checks passed. No action needed.\n") >= 0, "all-ok agent human");
		assertTrue(DoctorServerView.renderAgentResultJson(okAgent, true).indexOf('"diagnostics": null') >= 0, "empty agent diagnostics null");
	}

	static function stealthPrefixAndServerInvariantContracts():Void {
		// 1. Stealth Project Gitignore / `.git/info/exclude` parity (`[P1-6 #2]`).
		final fullExclude = ".dolt/\n*.db\n.beads-credential-key\n.beads/proxieddb/\n*.gate.lock*\n";
		final stealthOk = DoctorRules.evaluateStealthProjectExclude(fullExclude, null);
		equal(stealthOk.name, "Project Gitignore");
		equal(stealthOk.status, "ok");
		equal(stealthOk.message, "Dolt and credential files excluded via .git/info/exclude (stealth)");

		final stealthMissing = DoctorRules.evaluateStealthProjectExclude(".dolt/\n*.db\n", null);
		equal(stealthMissing.status, "warning");
		assertTrue(stealthMissing.message.indexOf(".git/info/exclude missing") >= 0, "stealth missing message");
		assertTrue(stealthMissing.detail.indexOf(".beads-credential-key") >= 0, "stealth missing detail lists patterns");

		final leakedGitignore = "# Beads / Dolt files (added by bd init)\n.dolt/\n";
		final stealthLeaked = DoctorRules.evaluateStealthProjectExclude(fullExclude, leakedGitignore);
		equal(stealthLeaked.status, "warning");
		assertTrue(stealthLeaked.message.indexOf("exposed in the tracked .gitignore") >= 0, "stealth leaked message");
		assertTrue(stealthLeaked.detail.indexOf("bd doctor --fix") >= 0, "stealth leaked detail");

		final stealthBoth = DoctorRules.evaluateStealthProjectExclude(".dolt/\n", leakedGitignore);
		equal(stealthBoth.status, "warning");
		assertTrue(stealthBoth.detail.indexOf("; ") >= 0, "stealth both missing and leaked joins details");

		// 2. Wildcard-safe child-parent prefix matching with `_` and `%` IDs (`[P3-1]`).
		final pred = DoctorRules.childParentPrefixSqlPredicate("d.issue_id", "d.depends_on_id");
		equal(pred, "LEFT(d.issue_id, CHAR_LENGTH(d.depends_on_id) + 1) = CONCAT(d.depends_on_id, '.')");
		assertTrue(pred.indexOf("LIKE") < 0, "prefix SQL predicate must not use LIKE");

		assertTrue(DoctorRules.isChildOfParentId("proj_a.1", "proj_a"), "literal underscore prefix matches");
		assertTrue(!DoctorRules.isChildOfParentId("projXa.1", "proj_a"), "underscore does not act as single-char wildcard");
		assertTrue(DoctorRules.isChildOfParentId("proj%1.2", "proj%1"), "literal percent prefix matches");
		assertTrue(!DoctorRules.isChildOfParentId("projXXX1.2", "proj%1"), "percent does not act as multi-char wildcard");
		assertTrue(!DoctorRules.isChildOfParentId("proj_a", "proj_a"), "equal ID is not its own child");
		assertTrue(!DoctorRules.isChildOfParentId("proj_a.1", ""), "empty parent ID never matches");

		// 3. Fresh clone server evaluation (`[P1-6 #2]`).
		final fcOk = DoctorRules.evaluateFreshCloneServer(true, true, "beads", "127.0.0.1", 3307, "", "");
		equal(fcOk.status, "ok");
		equal(fcOk.message, "Database exists on server");

		final fcMissing = DoctorRules.evaluateFreshCloneServer(false, true, "beads_app", "127.0.0.1", 3307, "", "");
		equal(fcMissing.status, "warning");
		assertTrue(fcMissing.message.indexOf('database "beads_app" not found') >= 0, "fresh clone missing db message");
		equal(fcMissing.fix, "bd bootstrap");

		final fcMissingRemote = DoctorRules.evaluateFreshCloneServer(false, true, "beads_app", "127.0.0.1", 3307, "origin", "");
		equal(fcMissingRemote.status, "warning");
		assertTrue(fcMissingRemote.message.indexOf("sync.remote is configured (origin)") >= 0, "fresh clone mentions sync.remote");

		final fcUnreach = DoctorRules.evaluateFreshCloneServer(false, false, "beads_app", "127.0.0.1", 3307, "", "connection refused");
		equal(fcUnreach.status, "warning");
		assertTrue(fcUnreach.message.indexOf("Dolt server unreachable") >= 0, "fresh clone unreachable message");
		assertTrue(fcUnreach.detail.indexOf("connection refused") >= 0, "fresh clone unreachable includes error");

		// 4. Repo fingerprint & project identity (`[P1-6 #2]`).
		final fpOk = DoctorRules.classifyRepoFingerprint("0123456789abcdef", "0123456789abcdef", true);
		equal(fpOk.status, "ok");
		equal(fpOk.message, "Verified (01234567)");

		final fpMismatchOrigin = DoctorRules.classifyRepoFingerprint("0123456789abcdef", "fedcba9876543210", true);
		equal(fpMismatchOrigin.status, "error");
		equal(fpMismatchOrigin.message, "Database belongs to different repository");

		final fpMismatchNoOrigin = DoctorRules.classifyRepoFingerprint("0123456789abcdef", "fedcba9876543210", false);
		equal(fpMismatchNoOrigin.status, "warning");
		assertTrue(fpMismatchNoOrigin.message.indexOf("no origin remote") >= 0, "path-hash mismatch without origin is warning");

		final pidOk = DoctorRules.classifyProjectIdentity("proj-123", "proj-123");
		equal(pidOk.status, "ok");
		equal(pidOk.message, "project_id: proj-123");

		final pidMismatch = DoctorRules.classifyProjectIdentity("proj-123", "proj-999");
		equal(pidMismatch.status, "error");
		assertTrue(pidMismatch.message.indexOf("Project ID mismatch") >= 0, "project id mismatch is error");

		final pidMissing = DoctorRules.classifyProjectIdentity("", "proj-999");
		equal(pidMissing.status, "warning");
		assertTrue(pidMissing.message.indexOf("metadata.json") >= 0, "missing local project id reported");

		// 5. Dolt database config & hook migration markers (`[P1-6 #2]`).
		equal(DoctorRules.evaluateDoltDatabaseConfig("beads_app", "server", true).status, "ok");
		equal(DoctorRules.evaluateDoltDatabaseConfig("bad;db", "server", false).status, "error");
		equal(DoctorRules.evaluateDoltDatabaseConfig("beads", "bogus", true).status, "error");

		equal(DoctorRules.classifyHookMigrationMarkers("#!/bin/sh\n# BEGIN BEADS INTEGRATION\n# END BEADS INTEGRATION\n"), "valid");
		equal(DoctorRules.classifyHookMigrationMarkers("#!/bin/sh\n# END BEADS INTEGRATION\n# BEGIN BEADS INTEGRATION\n"), "broken");
		equal(DoctorRules.classifyHookMigrationMarkers("#!/bin/sh\n# BEGIN BEADS INTEGRATION\n"), "broken");
		equal(DoctorRules.classifyHookMigrationMarkers("#!/bin/sh\necho hi\n"), "none");
		assertTrue(DoctorRules.isLegacyBdHookContent("# bd-shim v2\n"), "bd-shim is legacy");
		assertTrue(DoctorRules.isLegacyBdHookContent("# bd-hooks-version: 0.49.0\n"), "bd-hooks-version is legacy");
		assertTrue(!DoctorRules.isLegacyBdHookContent("#!/bin/sh\necho custom\n"), "custom script is not legacy");
	}

	static function mkCheck(name:String, status:String, message:String, fix:String):DoctorCheck {
		return {
			name: name,
			status: status,
			message: message,
			detail: "",
			fix: fix,
			category: ""
		};
	}

	static function namesOf(list:Array<DoctorCheck>):Array<String> {
		return [for (c in list) c.name];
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
