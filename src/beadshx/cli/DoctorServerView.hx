package beadshx.cli;

import beadshx.cli.CatalogViews.CatalogField;
import beadshx.cli.CatalogViews.CatalogJson;
import beadshx.cli.CatalogViews.field;
import beadshx.cli.CatalogViews.orderFields;
import beadshx.cli.CatalogViews.renderCatalogJson;
import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.ExportView.escapeJsonHtml;
import haxe.Json;

/** Top-level result for `bd doctor --server` (`cmd/bd/doctor/server.go:20-23`). */
typedef ServerHealthResult = {
	final checks:Array<DoctorCheck>;
	final overallOk:Bool;
}

/** One entry produced by `bd doctor --check=validate` (`cmd/bd/doctor_validate.go:14-17`). */
typedef ValidateCheckEntry = {
	final check:DoctorCheck;
	final fixable:Bool;
}

/** Full result for `bd doctor --deep` (`cmd/bd/doctor/deep.go:15-25`). */
typedef DeepValidationResult = {
	final parentConsistency:DoctorCheck;
	final dependencyIntegrity:DoctorCheck;
	final epicCompleteness:DoctorCheck;
	final mailThreadIntegrity:DoctorCheck;
	final moleculeIntegrity:DoctorCheck;
	final allChecks:Array<DoctorCheck>;
	final totalIssues:Int;
	final totalDependencies:Int;
	final overallOk:Bool;
}

/** Full diagnostic result for `bd doctor` (`cmd/bd/doctor.go:35-43`). */
typedef DoctorDiagnosticResult = {
	final path:String;
	final checks:Array<DoctorCheck>;
	final overallOk:Bool;
	final cliVersion:String;
	final timestamp:String;
	final platform:Null<Map<String, String>>;
	final suppressedCount:Int;
}

/** One enriched ZFC diagnostic for `bd doctor --agent` (`cmd/bd/doctor/agent.go:10-20`). */
typedef AgentDiagnostic = {
	final name:String;
	final status:String;
	final severity:String;
	final category:String;
	final explanation:String;
	final observed:String;
	final expected:String;
	final commands:Array<String>;
	final sourceFiles:Array<String>;
}

/** Top-level output for `bd doctor --agent` (`cmd/bd/doctor_agent.go:11-18`). */
typedef AgentDoctorResult = {
	final path:String;
	final overallOk:Bool;
	final cliVersion:String;
	final summary:String;
	final diagnostics:Array<AgentDiagnostic>;
	final passedCount:Int;
}

/**
	Pure, target-neutral JSON and human renderers plus ZFC `--agent` enrichment
	for `bd doctor` Slice 2 (`beadshx-m12-07`): `--server`, `--check=validate`,
	`--deep`, full `bd doctor`, `--output`, `--agent`, and `--fix`/`--clean`
	prompts and summaries.

	Why: keeping every JSON wire shape, category ordering, ZFC enricher, and
	terminal rendering function pure lets `--interp` tests assert exact parity
	with upstream Beads v1.2.1 without starting a Dolt server.
**/
final class DoctorServerView {
	/** Standard doctor category constants matching `cmd/bd/doctor/types.go:11-22`. */
	public static inline final CATEGORY_CORE = "Core System";

	public static inline final CATEGORY_GIT = "Git Integration";
	public static inline final CATEGORY_RUNTIME = "Runtime";
	public static inline final CATEGORY_DATA = "Data & Config";
	public static inline final CATEGORY_INTEGRATION = "Integrations";
	public static inline final CATEGORY_METADATA = "Metadata";
	public static inline final CATEGORY_MAINTENANCE = "Maintenance";
	public static inline final CATEGORY_PERFORMANCE = "Performance";
	public static inline final CATEGORY_FEDERATION = "Federation";
	public static inline final CATEGORY_DOLT = "Dolt Storage";

	/** Exact category display order (`cmd/bd/doctor/types.go:25-36`). */
	public static final CATEGORY_ORDER:Array<String> = [
		CATEGORY_CORE,
		CATEGORY_DATA,
		CATEGORY_GIT,
		CATEGORY_DOLT,
		CATEGORY_RUNTIME,
		CATEGORY_PERFORMANCE,
		CATEGORY_INTEGRATION,
		CATEGORY_FEDERATION,
		CATEGORY_METADATA,
		CATEGORY_MAINTENANCE
	];

	static inline final SEPARATOR_LIGHT = "──────────────────────────────────────────";
	static inline final TREE_LAST = "└─ ";
	static inline final ICON_PASS = "✓";
	static inline final ICON_WARN = "⚠";
	static inline final ICON_FAIL = "✗";

	/**
		Renders compact single-line JSON for `bd doctor --server --json` matching
		upstream's `json.Marshal(result)` + `fmt.Println` (`cmd/bd/doctor_health.go:108-112`).

		Note: upstream `--server --json` intentionally marshals `ServerHealthResult`
		directly in compact form without `outputJSON` / `schema_version` wrapping.

		@param result Server health check result.
		@return Compact HTML-escaped JSON line ending with `\n`.
	**/
	public static function renderServerHealthJson(result:ServerHealthResult):String {
		final checksJson = result.checks.length == 0 ? "null" : '[' + [for (c in result.checks) renderCompactCheck(c)].join(",") + ']';
		final raw = '{"checks":${checksJson},"overall_ok":${result.overallOk ? "true" : "false"}}';
		return escapeJsonHtml(raw) + "\n";
	}

	/**
		Renders human-readable output for `bd doctor --server` matching
		`runServerHealth` + `printServerHealthResult` (`cmd/bd/doctor_health.go:114-191`).

		@param result Server health check result.
		@param styles Active terminal styles.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderServerHealthHuman(result:ServerHealthResult, styles:TerminalStyles):String {
		final out = new StringBuf();
		out.add("Dolt Server Mode Health Check\n\n");
		var passCount = 0;
		var warnCount = 0;
		var failCount = 0;
		final warnings = new Array<DoctorCheck>();

		for (check in result.checks) {
			var icon = "";
			switch check.status {
				case DoctorRules.STATUS_OK:
					icon = styles.renderPass(ICON_PASS);
					passCount++;
				case DoctorRules.STATUS_WARNING:
					icon = styles.renderWarn(ICON_WARN);
					warnCount++;
					warnings.push(check);
				case DoctorRules.STATUS_ERROR:
					icon = styles.renderFail(ICON_FAIL);
					failCount++;
					warnings.push(check);
				case _:
			}
			out.add('  ${icon}  ${check.name}');
			if (check.message != "")
				out.add(styles.renderMuted(" " + check.message));
			out.add("\n");
			if (check.detail != "") {
				for (line in check.detail.split("\n"))
					out.add('     ${styles.renderMuted(TREE_LAST)}${styles.renderMuted(line)}\n');
			}
		}

		out.add("\n");
		out.add(styles.renderMuted(SEPARATOR_LIGHT) + "\n");
		out.add('${styles.renderPass(ICON_PASS)} ${passCount} passed  ${styles.renderWarn(ICON_WARN)} ${warnCount} warnings  ${styles.renderFail(ICON_FAIL)} ${failCount} failed\n');

		if (warnings.length > 0) {
			out.add("\n");
			out.add(styles.renderWarn('${ICON_WARN}  FIXES NEEDED') + "\n");
			for (i in 0...warnings.length) {
				final check = warnings[i];
				if (check.fix == "")
					continue;
				final line = '${check.name}: ${check.message}';
				if (check.status == DoctorRules.STATUS_ERROR)
					out.add('  ${styles.renderFail(ICON_FAIL)}  ${styles.renderFail('${i + 1}.')} ${styles.renderFail(line)}\n');
				else
					out.add('  ${styles.renderWarn(ICON_WARN)}  ${styles.renderWarn('${i + 1}.')} ${line}\n');
				out.add('        ${styles.renderMuted(TREE_LAST)}${check.fix}\n');
			}
		} else if (result.overallOk) {
			out.add("\n");
			out.add(styles.renderPass("✓ All server health checks passed") + "\n");
		}
		return out.toString();
	}

	/**
		Computes `overall_ok` for `bd doctor --check=validate`
		(`validateOverallOK`, `cmd/bd/doctor_validate.go:92-99`).

		Returns `false` if any check has status `"error"` or `"warning"`.

		@param entries Validate check entries.
		@return `true` iff all checks passed without errors or warnings.
	**/
	public static function validateOverallOk(entries:Array<ValidateCheckEntry>):Bool {
		for (entry in entries) {
			if (entry.check.status == DoctorRules.STATUS_ERROR || entry.check.status == DoctorRules.STATUS_WARNING)
				return false;
		}
		return true;
	}

	/**
		Renders JSON output for `bd doctor --check=validate --json`
		(`cmd/bd/doctor_validate.go:42-58`), suitable for `writeRenderedJsonStdout`.

		@param path Absolute target path.
		@param entries Five validate check entries.
		@param structOrder `true` when `BD_JSON_ENVELOPE=1` preserves struct field order.
		@return Pretty-printed JSON document ending with `\n`.
	**/
	public static function renderValidateJson(path:String, entries:Array<ValidateCheckEntry>, structOrder:Bool):String {
		final overallOk = validateOverallOk(entries);
		final checks = [for (entry in entries) encodeCheckCatalog(entry.check, structOrder)];
		final topFields:Array<CatalogField> = [
			field("path", JsonText(path)),
			field("checks", entries.length == 0 ? JsonNumber("null") : JsonList(checks)),
			field("overall_ok", JsonNumber(overallOk ? "true" : "false"))
		];
		return renderTopWithSchemaVersion(topFields, structOrder);
	}

	/**
		Renders human-readable output for `bd doctor --check=validate`
		(`printValidateChecks` + tip/footer, `cmd/bd/doctor_validate.go:61-77, 101-137`).

		@param entries Five validate check entries.
		@param styles Active terminal styles.
		@param fixMode Whether `--fix` was passed.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderValidateHuman(entries:Array<ValidateCheckEntry>, styles:TerminalStyles, fixMode:Bool):String {
		final overallOk = validateOverallOk(entries);
		final out = new StringBuf();
		out.add("\n");
		out.add(styles.category.render("DATA INTEGRITY") + "\n");
		var passCount = 0;
		var warnCount = 0;
		var failCount = 0;
		for (entry in entries) {
			final check = entry.check;
			var icon = "";
			switch check.status {
				case DoctorRules.STATUS_OK:
					icon = styles.renderPass(ICON_PASS);
					passCount++;
				case DoctorRules.STATUS_WARNING:
					icon = styles.renderWarn(ICON_WARN);
					warnCount++;
				case DoctorRules.STATUS_ERROR:
					icon = styles.renderFail(ICON_FAIL);
					failCount++;
				case _:
			}
			out.add('  ${icon}  ${check.name}');
			if (check.message != "")
				out.add(styles.renderMuted(" " + check.message));
			out.add("\n");
			if (check.detail != "")
				out.add('     ${styles.renderMuted(TREE_LAST)}${styles.renderMuted(check.detail)}\n');
		}
		out.add("\n");
		out.add(styles.renderMuted(SEPARATOR_LIGHT) + "\n");
		out.add('${styles.renderPass(ICON_PASS)} ${passCount} passed  ${styles.renderWarn(ICON_WARN)} ${warnCount} warnings  ${styles.renderFail(ICON_FAIL)} ${failCount} failed\n');

		if (!fixMode && !overallOk) {
			for (entry in entries) {
				if (entry.fixable && entry.check.status != DoctorRules.STATUS_OK) {
					out.add('\n${styles.renderMuted("Tip: Use \'bd doctor --check=validate --fix\' to auto-repair fixable issues")}\n');
					break;
				}
			}
		}
		if (overallOk) {
			out.add("\n");
			out.add(styles.renderPass("✓ All data-integrity checks passed") + "\n");
		}
		return out.toString();
	}

	/**
		Renders the banner printed at the start of `bd doctor --deep`
		(`cmd/bd/doctor_health.go:82-83`).

		@return Banner lines ending with `\n\n`.
	**/
	public static function renderDeepValidationBanner():String {
		return "Running deep validation (may be slow on large databases)...\n\n";
	}

	/**
		Renders pretty-printed JSON for `bd doctor --deep --json` matching
		`doctor.DeepValidationResultJSON` (`cmd/bd/doctor/deep.go:524-526`).

		Preserves exact struct field order without `schema_version` wrapping,
		matching upstream's `json.MarshalIndent(result, "", "  ")`.

		@param result Deep validation result.
		@return Pretty-printed HTML-escaped JSON document ending with `\n`.
	**/
	public static function renderDeepValidationJson(result:DeepValidationResult):String {
		final allChecksJson = result.allChecks.length == 0 ? JsonNumber("null") : JsonList([for (c in result.allChecks) encodeCheckCatalog(c, true)]);
		final obj = JsonObject([
			field("parent_consistency", encodeCheckCatalog(result.parentConsistency, true)),
			field("dependency_integrity", encodeCheckCatalog(result.dependencyIntegrity, true)),
			field("epic_completeness", encodeCheckCatalog(result.epicCompleteness, true)),
			field("mail_thread_integrity", encodeCheckCatalog(result.mailThreadIntegrity, true)),
			field("molecule_integrity", encodeCheckCatalog(result.moleculeIntegrity, true)),
			field("all_checks", allChecksJson),
			field("total_issues", JsonNumber('${result.totalIssues}')),
			field("total_dependencies", JsonNumber('${result.totalDependencies}')),
			field("overall_ok", JsonNumber(result.overallOk ? "true" : "false"))
		]);
		return escapeJsonHtml(renderCatalogJson(obj));
	}

	/**
		Renders human-readable output for `bd doctor --deep` matching
		`doctor.PrintDeepValidationResult` (`cmd/bd/doctor/deep.go:491-521`).

		@param result Deep validation result.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderDeepValidationHuman(result:DeepValidationResult):String {
		final out = new StringBuf();
		out.add("\nDeep Validation Results\n");
		out.add("========================\n");
		out.add('Scanned: ${result.totalIssues} issues, ${result.totalDependencies} dependencies\n\n');
		for (check in result.allChecks) {
			final icon = switch check.status {
				case DoctorRules.STATUS_OK: "✓";
				case DoctorRules.STATUS_WARNING: "!";
				case DoctorRules.STATUS_ERROR: "✗";
				case _: " ";
			};
			out.add('[${icon}] ${check.name}: ${check.message}\n');
			if (check.detail != "")
				out.add('    ${check.detail}\n');
			if (check.fix != "" && check.status != DoctorRules.STATUS_OK)
				out.add('    Fix: ${check.fix}\n');
		}
		out.add("\n");
		if (result.overallOk)
			out.add("All deep validation checks passed!\n");
		else
			out.add("Some checks failed. See details above.\n");
		return out.toString();
	}

	/**
		Renders JSON for `bd doctor --json` (`outputJSON(result)`,
		`cmd/bd/doctor.go:328-331`), suitable for `writeRenderedJsonStdout`.

		@param result Complete diagnostic result.
		@param structOrder `true` when `BD_JSON_ENVELOPE=1` preserves struct field order.
		@return Pretty-printed JSON document ending with `\n`.
	**/
	public static function renderDoctorResultJson(result:DoctorDiagnosticResult, structOrder:Bool):String {
		final topFields = buildDoctorResultFields(result, structOrder);
		return renderTopWithSchemaVersion(topFields, structOrder);
	}

	/**
		Renders JSON written to `--output <file>` matching `exportDiagnostics`
		(`cmd/bd/doctor.go:1098-1113`): 2-space indented struct JSON with HTML
		escaping and no `schema_version` wrapper.

		@param result Complete diagnostic result (including timestamp & platform).
		@return Pretty-printed JSON document ending with `\n`.
	**/
	public static function renderDoctorExportJson(result:DoctorDiagnosticResult):String {
		final topFields = buildDoctorResultFields(result, true);
		return escapeJsonHtml(renderCatalogJson(JsonObject(topFields)));
	}

	/**
		Renders human-readable output for full `bd doctor` matching
		`printDiagnostics` and `printAllChecks` (`cmd/bd/doctor.go:1115-1322`).

		@param result Complete diagnostic result.
		@param verbose Whether `-v`/`--verbose` is active.
		@param styles Active terminal styles.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderDoctorHuman(result:DoctorDiagnosticResult, verbose:Bool, styles:TerminalStyles):String {
		final checksByCategory = new Map<String, Array<DoctorCheck>>();
		final issuesByCategory = new Map<String, Array<DoctorCheck>>();
		var passCount = 0;
		var warnCount = 0;
		var failCount = 0;
		var hasIssues = false;

		for (check in result.checks) {
			final cat = check.category != "" ? check.category : "Other";
			var catList = checksByCategory.get(cat);
			if (catList == null) {
				catList = [];
				checksByCategory.set(cat, catList);
			}
			catList.push(check);

			switch check.status {
				case DoctorRules.STATUS_OK:
					passCount++;
				case DoctorRules.STATUS_WARNING:
					warnCount++;
					var issList = issuesByCategory.get(cat);
					if (issList == null) {
						issList = [];
						issuesByCategory.set(cat, issList);
					}
					issList.push(check);
					hasIssues = true;
				case DoctorRules.STATUS_ERROR:
					failCount++;
					var issList = issuesByCategory.get(cat);
					if (issList == null) {
						issList = [];
						issuesByCategory.set(cat, issList);
					}
					issList.push(check);
					hasIssues = true;
				case _:
			}
		}

		final out = new StringBuf();
		out.add('\nbd doctor v${result.cliVersion}');
		out.add('  ${styles.renderMuted(SEPARATOR_LIGHT)}  ${styles.renderPass(ICON_PASS)} ${passCount} passed  ${styles.renderWarn(ICON_WARN)} ${warnCount} warnings  ${styles.renderFail(ICON_FAIL)} ${failCount} errors\n');

		if (verbose) {
			out.add("\n");
			appendAllChecks(out, checksByCategory, styles);
		}

		if (hasIssues) {
			out.add("\n");
			for (category in CATEGORY_ORDER) {
				final issues = issuesByCategory.get(category);
				if (issues == null || issues.length == 0)
					continue;
				final sortedIssues = stableSortErrorsFirst(issues);
				final catChecks = checksByCategory.get(category);
				var catPass = 0;
				final catTotal = catChecks != null ? catChecks.length : 0;
				if (catChecks != null) {
					for (c in catChecks) {
						if (c.status == DoctorRules.STATUS_OK)
							catPass++;
					}
				}
				out.add('${styles.category.render(category.toUpperCase())} ${styles.renderMuted('(${catPass}/${catTotal} passed)')}\n');
				appendIssueLines(out, sortedIssues, styles);
				out.add("\n");
			}
			final otherIssues = issuesByCategory.get("Other");
			if (otherIssues != null && otherIssues.length > 0) {
				out.add('${styles.category.render("OTHER")}\n');
				appendIssueLines(out, otherIssues, styles);
				out.add("\n");
			}
			if (!verbose)
				out.add('${styles.renderMuted("Run with --verbose to see all checks")}\n');
		} else {
			out.add("\n");
			out.add('${styles.renderPass("✓ All checks passed")}\n');
			if (!verbose)
				out.add('${styles.renderMuted("Run with --verbose to see all checks")}\n');
		}

		if (result.suppressedCount > 0) {
			final noun = result.suppressedCount > 1 ? "warnings" : "warning";
			out.add('${styles.renderMuted('(${result.suppressedCount} ${noun} suppressed via doctor.suppress config)')}\n');
		}
		return out.toString();
	}

	/**
		Enriches one non-OK `DoctorCheck` into a ZFC-compliant `AgentDiagnostic`
		(`doctor.EnrichForAgent`, `cmd/bd/doctor/agent.go:35-143`).

		Uses specialized enrichers for known checks (e.g. `Installation`,
		`Permissions`, `Database`, `Schema Compatibility`, `Fresh Clone`,
		`Gitignore`, `Lock Files`, `Orphaned Dependencies`, `Blocked State`, etc.)
		and falls back cleanly to upstream's generic synthesis for any other check.

		@param dc Diagnostic check to enrich.
		@return Enriched `AgentDiagnostic` with severity, explanation, observed/expected, commands, and source files.
	**/
	public static function enrichForAgent(dc:DoctorCheck):AgentDiagnostic {
		final observedWithDetail = dc.detail != "" ? '${dc.message}\n${dc.detail}' : dc.message;
		return switch dc.name {
			case "Installation":
				{
					name: dc.name,
					status: dc.status,
					severity: "blocking",
					category: dc.category,
					explanation: "The .beads/ directory does not exist in this project. Beads cannot function without it. This is the data directory that holds the issue database, configuration, and metadata.",
					observed: dc.message,
					expected: ".beads/ directory exists at project root with config.yaml and dolt/ database inside",
					commands: ["bd init"],
					sourceFiles: ["cmd/bd/doctor/installation.go:CheckInstallation"]
				};
			case "Permissions":
				{
					name: dc.name,
					status: dc.status,
					severity: "blocking",
					category: dc.category,
					explanation: 'File permission issue in .beads/ directory: ${dc.message}. The database or directory cannot be read/written, which prevents all beads operations.',
					observed: dc.message,
					expected: ".beads/ directory and all contents are readable and writable by current user",
					commands: ["bd doctor --fix", "chmod -R u+rw .beads/"],
					sourceFiles: ["cmd/bd/doctor/installation.go:CheckPermissions"]
				};
			case "Database":
				final isError = dc.status == DoctorRules.STATUS_ERROR;
				{
					name: dc.name,
					status: dc.status,
					severity: isError ? "blocking" : "degraded",
					category: dc.category,
					explanation: isError ? 'The Dolt database is broken or missing: ${dc.message}. Without a working database, no beads commands will function.' : 'Database version mismatch: ${dc.message}. The database was last written by a different bd version. Auto-migration should resolve this.',
					observed: observedWithDetail,
					expected: isError ? "Dolt database opens successfully and contains bd_version metadata matching CLI version" : "Database bd_version metadata matches CLI version",
					commands: isError ? ["bd doctor --fix", "bd dolt status"] : ["bd doctor --fix"],
					sourceFiles: [
						"cmd/bd/doctor/database.go:CheckDatabaseVersion",
						"internal/storage/dolt/migrations.go"
					]
				};
			case "Schema Compatibility":
				{
					name: dc.name,
					status: dc.status,
					severity: "blocking",
					category: dc.category,
					explanation: 'The database schema is incompatible with the current CLI version: ${dc.message}. Core tables (issues, dependencies, metadata, config, wisps) must be queryable. This usually means a migration hasn\'t been applied.',
					observed: '${dc.message}\n${dc.detail}',
					expected: "All core tables (issues, dependencies, metadata, config, wisps) are queryable with the current schema",
					commands: ["bd migrate", "bd doctor --fix"],
					sourceFiles: [
						"cmd/bd/doctor/database.go:CheckSchemaCompatibility",
						"internal/storage/dolt/migrations.go"
					]
				};
			case "Database Integrity":
				{
					name: dc.name,
					status: dc.status,
					severity: "blocking",
					category: dc.category,
					explanation: 'Database integrity check failed: ${dc.message}. Basic queries against metadata and statistics tables failed, suggesting the database may be corrupted.',
					observed: '${dc.message}\n${dc.detail}',
					expected: "Metadata table readable, statistics query succeeds",
					commands: ["bd doctor --fix", "bd dolt status"],
					sourceFiles: ["cmd/bd/doctor/database.go:CheckDatabaseIntegrity"]
				};
			case "Fresh Clone":
				final hasSyncRemote = dc.message.indexOf("sync.remote") >= 0 || dc.detail.indexOf("sync.remote") >= 0;
				{
					name: dc.name,
					status: dc.status,
					severity: "blocking",
					category: dc.category,
					explanation: hasSyncRemote ? 'Fresh clone detected with sync.remote configured: ${dc.message}. Run bd bootstrap to recover the existing project database from its remote without creating a conflicting local history.' : 'Fresh clone detected: ${dc.message}. Run bd bootstrap to recover the existing project database safely before creating any local issues.',
					observed: observedWithDetail,
					expected: "Local workspace database is initialized and synchronized with the project's canonical Dolt database",
					commands: hasSyncRemote ? ["bd bootstrap", "bd config get sync.remote"] : ["bd bootstrap"],
					sourceFiles: ["cmd/bd/doctor/fresh_clone_server.go:CheckFreshClone"]
				};
			case "Gitignore":
				{
					name: dc.name,
					status: dc.status,
					severity: "degraded",
					category: dc.category,
					explanation: '.beads/.gitignore is missing or outdated: ${dc.message}. Without required ignore patterns, runtime locks, local credentials, or database directories may be committed to git.',
					observed: observedWithDetail,
					expected: ".beads/.gitignore exists and contains all required Beads/Dolt ignore patterns",
					commands: ["bd doctor --fix"],
					sourceFiles: ["cmd/bd/doctor/gitignore.go:CheckGitignore"]
				};
			case "Project Gitignore":
				{
					name: dc.name,
					status: dc.status,
					severity: "degraded",
					category: dc.category,
					explanation: 'Project-root .gitignore is missing Dolt/credential exclusion patterns: ${dc.message}.',
					observed: observedWithDetail,
					expected: "Project .gitignore excludes .dolt/, *.db, .beads-credential-key, .beads/proxieddb/, and *.gate.lock*",
					commands: ["bd doctor --fix"],
					sourceFiles: ["cmd/bd/doctor/gitignore.go:CheckProjectGitignore"]
				};
			case "Lock Files":
				{
					name: dc.name,
					status: dc.status,
					severity: "degraded",
					category: dc.category,
					explanation: 'Stale lock files detected in .beads/: ${dc.message}. Leftover locks from crashed processes can block bootstrap or sync operations.',
					observed: observedWithDetail,
					expected: "No stale bootstrap, sync, or startup lock files remain in .beads/",
					commands: ["bd doctor --fix"],
					sourceFiles: ["cmd/bd/doctor/locks.go:CheckStaleLockFiles"]
				};
			case "Orphaned Dependencies":
				{
					name: dc.name,
					status: dc.status,
					severity: "degraded",
					category: dc.category,
					explanation: 'Orphaned dependencies reference missing issues: ${dc.message}. Removing dangling edges restores graph integrity.',
					observed: observedWithDetail,
					expected: "All local dependency targets exist in issues or wisps",
					commands: ["bd doctor --fix"],
					sourceFiles: ["cmd/bd/doctor/validation.go:CheckOrphanedDependencies"]
				};
			case "Duplicate Issues":
				{
					name: dc.name,
					status: dc.status,
					severity: "degraded",
					category: dc.category,
					explanation: 'Duplicate open issues detected: ${dc.message}. Review and merge duplicates manually.',
					observed: observedWithDetail,
					expected: "No duplicate open issues with identical content",
					commands: ["bd duplicates"],
					sourceFiles: ["cmd/bd/doctor/validation.go:CheckDuplicateIssues"]
				};
			case "Test Pollution":
				{
					name: dc.name,
					status: dc.status,
					severity: "advisory",
					category: dc.category,
					explanation: 'Potential test issues detected in the database: ${dc.message}. Review and clean with --check=pollution.',
					observed: observedWithDetail,
					expected: "No test or scratch issues leaked into the database",
					commands: ["bd doctor --check=pollution"],
					sourceFiles: ["cmd/bd/doctor/validation.go:CheckTestPollution"]
				};
			case "Classic Artifacts":
				{
					name: dc.name,
					status: dc.status,
					severity: "advisory",
					category: dc.category,
					explanation: 'Leftover classic artifacts detected: ${dc.message}. Safe artifacts can be removed with --check=artifacts --clean.',
					observed: observedWithDetail,
					expected: "No stale SQLite/JSONL or redirect cruft artifacts remain",
					commands: ["bd doctor --check=artifacts --clean"],
					sourceFiles: ["cmd/bd/doctor/artifacts.go:CheckClassicArtifacts"]
				};
			case _:
				final severity = switch dc.status {
					case DoctorRules.STATUS_ERROR: "blocking";
					case DoctorRules.STATUS_WARNING: "degraded";
					case _: "advisory";
				};
				final explanation = new StringBuf();
				explanation.add('${dc.name} check reported ${dc.status}: ${dc.message}');
				if (dc.detail != "")
					explanation.add(' ${dc.detail}');
				if (dc.fix != "")
					explanation.add(' To fix: ${dc.fix}');
				{
					name: dc.name,
					status: dc.status,
					severity: severity,
					category: dc.category,
					explanation: explanation.toString(),
					observed: observedWithDetail,
					expected: "Check passes with status OK",
					commands: dc.fix != "" ? [dc.fix] : [],
					sourceFiles: []
				};
		};
	}

	/**
		Converts a `DoctorDiagnosticResult` into a ZFC-compliant `AgentDoctorResult`
		matching `buildAgentResult` (`cmd/bd/doctor_agent.go:22-71`).

		Only non-OK checks are included in `diagnostics`; passing checks increment
		`passedCount`.

		@param result Standard diagnostic result.
		@return Enriched `AgentDoctorResult`.
	**/
	public static function buildAgentResult(result:DoctorDiagnosticResult):AgentDoctorResult {
		var passedCount = 0;
		var errorCount = 0;
		var warnCount = 0;
		final diagnostics = new Array<AgentDiagnostic>();
		for (check in result.checks) {
			switch check.status {
				case DoctorRules.STATUS_OK:
					passedCount++;
				case DoctorRules.STATUS_ERROR:
					errorCount++;
					diagnostics.push(enrichForAgent(check));
				case DoctorRules.STATUS_WARNING:
					warnCount++;
					diagnostics.push(enrichForAgent(check));
				case _:
			}
		}
		final summary = if (result.overallOk) {
			'All ${passedCount} checks passed. No issues found.';
		} else {
			final parts = new Array<String>();
			if (errorCount > 0)
				parts.push('${errorCount} error(s)');
			if (warnCount > 0)
				parts.push('${warnCount} warning(s)');
			'${parts.join(" and ")} found, ${passedCount} checks passed.';
		};
		return {
			path: result.path,
			overallOk: result.overallOk,
			cliVersion: result.cliVersion,
			summary: summary,
			diagnostics: diagnostics,
			passedCount: passedCount
		};
	}

	/**
		Renders JSON for `bd doctor --agent --json` matching `outputJSON(agentResult)`
		(`cmd/bd/doctor.go:321-325`, `cmd/bd/doctor_agent.go:11-18`), suitable for
		`writeRenderedJsonStdout`.

		@param agent Enriched agent diagnostic result.
		@param structOrder `true` when `BD_JSON_ENVELOPE=1` preserves struct field order.
		@return Pretty-printed JSON document ending with `\n`.
	**/
	public static function renderAgentResultJson(agent:AgentDoctorResult, structOrder:Bool):String {
		final diagList:CatalogJson = if (agent.diagnostics.length == 0) {
			JsonNumber("null");
		} else {
			JsonList([
				for (d in agent.diagnostics) {
					final dFields:Array<CatalogField> = [
						field("name", JsonText(d.name)),
						field("status", JsonText(d.status)),
						field("severity", JsonText(d.severity)),
						field("category", JsonText(d.category)),
						field("explanation", JsonText(d.explanation)),
						field("observed", JsonText(d.observed)),
						field("expected", JsonText(d.expected))
					];
					if (d.commands.length > 0) dFields.push(field("commands", JsonList([for (c in d.commands) JsonText(c)])));
					if (d.sourceFiles.length > 0) dFields.push(field("source_files", JsonList([for (s in d.sourceFiles) JsonText(s)])));
					JsonObject(orderFields(dFields, structOrder));
				}
			]);
		};
		final topFields:Array<CatalogField> = [
			field("path", JsonText(agent.path)),
			field("overall_ok", JsonNumber(agent.overallOk ? "true" : "false")),
			field("cli_version", JsonText(agent.cliVersion)),
			field("summary", JsonText(agent.summary)),
			field("diagnostics", diagList),
			field("passed_count", JsonNumber('${agent.passedCount}'))
		];
		return renderTopWithSchemaVersion(topFields, structOrder);
	}

	/**
		Renders agent-facing markdown prose for `bd doctor --agent` matching
		`printAgentDiagnostics` (`cmd/bd/doctor_agent.go:75-128`).

		@param agent Enriched agent diagnostic result.
		@return Structured markdown prose ending with `\n`.
	**/
	public static function renderAgentDiagnosticsHuman(agent:AgentDoctorResult):String {
		final out = new StringBuf();
		out.add('## bd doctor (agent diagnostic mode) v${agent.cliVersion}\n\n');
		out.add('**Path:** ${agent.path}\n');
		out.add('**Status:** ${agent.summary}\n\n');
		if (agent.overallOk && agent.diagnostics.length == 0) {
			out.add("All checks passed. No action needed.\n");
			return out.toString();
		}
		for (d in agent.diagnostics) {
			if (d.status == DoctorRules.STATUS_ERROR)
				appendAgentDiagnostic(out, d);
		}
		for (d in agent.diagnostics) {
			if (d.status == DoctorRules.STATUS_WARNING)
				appendAgentDiagnostic(out, d);
		}
		out.add('---\n${agent.passedCount} other checks passed.\n');
		return out.toString();
	}

	/** Renders the `[y/N]` confirmation prompt for `bd doctor --check=artifacts --clean`. */
	public static function renderArtifactsCleanPrompt(safeDeleteCount:Int):String {
		return 'Delete ${safeDeleteCount} safe-to-delete artifact(s)? [y/N] ';
	}

	/** Renders the `[y/N]` confirmation prompt for `bd doctor --check=pollution --clean`. */
	public static function renderPollutionCleanPrompt(pollutedCount:Int):String {
		return '\nDelete ${pollutedCount} test issues? [y/N] ';
	}

	/** Renders the post-cleanup summary for `bd doctor --check=pollution --clean`. */
	public static function renderPollutionCleanSummary(deletedCount:Int, backupPath:String, styles:TerminalStyles):String {
		return '${styles.renderPass(ICON_PASS)} Deleted ${deletedCount} test issues\n\nCleanup complete. To restore, run: bd init --from-jsonl ${backupPath}\n';
	}

	/** Renders the numbered list of fixable issues printed before confirmation (`cmd/bd/doctor_fix.go:71-74`). */
	public static function renderFixableList(fixable:Array<DoctorCheck>):String {
		final out = new StringBuf();
		out.add("\nFixable issues:\n");
		for (i in 0...fixable.length)
			out.add('  ${i + 1}. ${fixable[i].name}: ${fixable[i].message}\n');
		return out.toString();
	}

	/** Renders the final `--fix` summary footer (`cmd/bd/doctor_fix.go:431-434`). */
	public static function renderFixSummary(fixedCount:Int, errorCount:Int):String {
		final out = new StringBuf();
		out.add('\nFix summary: ${fixedCount} fixed, ${errorCount} errors\n');
		if (errorCount > 0)
			out.add("\nSome fixes failed. Please review the errors above and apply manual fixes as needed.\n");
		return out.toString();
	}

	/** Renders the interactive `-i` prompt header (`cmd/bd/doctor_fix.go:127-132`). */
	public static function renderInteractiveIntro():String {
		return "\nReview each fix:\n" + "  [y]es - apply this fix\n" + "  [n]o  - skip this fix\n" + "  [a]ll - apply all remaining fixes\n"
			+ "  [q]uit - stop without applying more fixes\n\n";
	}

	/** Renders one issue block inside interactive `-i` fix review (`cmd/bd/doctor_fix.go:136-146`). */
	public static function renderInteractiveIssueCard(index:Int, total:Int, issue:DoctorCheck, styles:TerminalStyles):String {
		final out = new StringBuf();
		out.add('(${index + 1}/${total}) ${issue.name}\n');
		if (issue.status == DoctorRules.STATUS_ERROR)
			out.add('  Status: ${styles.renderFail("ERROR")}\n');
		else
			out.add('  Status: ${styles.renderWarn("WARNING")}\n');
		out.add('  Issue:  ${issue.message}\n');
		if (issue.detail != "")
			out.add('  Detail: ${issue.detail}\n');
		out.add('  Fix:    ${issue.fix}\n');
		return out.toString();
	}

	static function buildDoctorResultFields(result:DoctorDiagnosticResult, structOrder:Bool):Array<CatalogField> {
		final checksJson:CatalogJson = result.checks.length == 0 ? JsonNumber("null") : JsonList([for (c in result.checks) encodeCheckCatalog(c, structOrder)]);
		final fields:Array<CatalogField> = [
			field("path", JsonText(result.path)),
			field("checks", checksJson),
			field("overall_ok", JsonNumber(result.overallOk ? "true" : "false")),
			field("cli_version", JsonText(result.cliVersion))
		];
		if (result.timestamp != "")
			fields.push(field("timestamp", JsonText(result.timestamp)));
		if (result.platform != null) {
			final pKeys = [for (k in result.platform.keys()) k];
			pKeys.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
			if (pKeys.length > 0) {
				final pFields = [
					for (k in pKeys) {
						final val = result.platform.get(k);
						field(k, JsonText(val != null ? val : ""));
					}
				];
				fields.push(field("platform", JsonObject(pFields)));
			}
		}
		if (result.suppressedCount > 0)
			fields.push(field("suppressed_count", JsonNumber('${result.suppressedCount}')));
		return fields;
	}

	static function encodeCheckCatalog(check:DoctorCheck, structOrder:Bool):CatalogJson {
		final cFields:Array<CatalogField> = [
			field("name", JsonText(check.name)),
			field("status", JsonText(check.status)),
			field("message", JsonText(check.message))
		];
		if (check.detail != "")
			cFields.push(field("detail", JsonText(check.detail)));
		if (check.fix != "")
			cFields.push(field("fix", JsonText(check.fix)));
		if (check.category != "")
			cFields.push(field("category", JsonText(check.category)));
		return JsonObject(orderFields(cFields, structOrder));
	}

	static function renderCompactCheck(check:DoctorCheck):String {
		final parts = [
			'"name":${Json.stringify(check.name)}',
			'"status":${Json.stringify(check.status)}',
			'"message":${Json.stringify(check.message)}'
		];
		if (check.detail != "")
			parts.push('"detail":${Json.stringify(check.detail)}');
		if (check.fix != "")
			parts.push('"fix":${Json.stringify(check.fix)}');
		if (check.category != "")
			parts.push('"category":${Json.stringify(check.category)}');
		return '{${parts.join(",")}}';
	}

	static function renderTopWithSchemaVersion(topFields:Array<CatalogField>, structOrder:Bool):String {
		final ordered = orderFields(topFields, structOrder);
		ordered.push(field("schema_version", JsonNumber("1")));
		if (!structOrder)
			ordered.sort((left, right) -> left.key < right.key ? -1 : (left.key > right.key ? 1 : 0));
		return renderCatalogJson(JsonObject(ordered));
	}

	static function stableSortErrorsFirst(issues:Array<DoctorCheck>):Array<DoctorCheck> {
		final errs = new Array<DoctorCheck>();
		final rest = new Array<DoctorCheck>();
		for (check in issues) {
			if (check.status == DoctorRules.STATUS_ERROR)
				errs.push(check);
			else
				rest.push(check);
		}
		return errs.concat(rest);
	}

	static function appendIssueLines(out:StringBuf, issues:Array<DoctorCheck>, styles:TerminalStyles):Void {
		for (check in issues) {
			final line = '${check.name}: ${check.message}';
			if (check.status == DoctorRules.STATUS_ERROR)
				out.add('  ${styles.renderFail(ICON_FAIL)}  ${styles.renderFail(line)}\n');
			else
				out.add('  ${styles.renderWarn(ICON_WARN)}  ${line}\n');
			if (check.detail != "")
				out.add('      ${styles.renderMuted(check.detail)}\n');
			if (check.fix != "") {
				final lines = check.fix.split("\n");
				for (j in 0...lines.length) {
					if (j == 0)
						out.add('      ${styles.renderMuted(TREE_LAST)}${lines[j]}\n');
					else
						out.add('        ${lines[j]}\n');
				}
			}
		}
	}

	static function appendAllChecks(out:StringBuf, checksByCategory:Map<String, Array<DoctorCheck>>, styles:TerminalStyles):Void {
		for (category in CATEGORY_ORDER) {
			final checks = checksByCategory.get(category);
			if (checks == null || checks.length == 0)
				continue;
			out.add(styles.category.render(category.toUpperCase()) + "\n");
			appendVerboseCategoryLines(out, checks, styles);
			out.add("\n");
		}
		final otherChecks = checksByCategory.get("Other");
		if (otherChecks != null && otherChecks.length > 0) {
			out.add(styles.category.render("OTHER") + "\n");
			appendVerboseCategoryLines(out, otherChecks, styles);
			out.add("\n");
		}
	}

	static function appendVerboseCategoryLines(out:StringBuf, checks:Array<DoctorCheck>, styles:TerminalStyles):Void {
		for (check in checks) {
			final icon = switch check.status {
				case DoctorRules.STATUS_OK: styles.renderPass(ICON_PASS);
				case DoctorRules.STATUS_WARNING: styles.renderWarn(ICON_WARN);
				case DoctorRules.STATUS_ERROR: styles.renderFail(ICON_FAIL);
				case _: "";
			};
			out.add('  ${icon}  ${check.name}');
			if (check.message != "")
				out.add(styles.renderMuted(" " + check.message));
			out.add("\n");
			if (check.detail != "")
				out.add('     ${styles.renderMuted(TREE_LAST)}${styles.renderMuted(check.detail)}\n');
		}
	}

	static function appendAgentDiagnostic(out:StringBuf, d:AgentDiagnostic):Void {
		out.add('### ${d.status.toUpperCase()}: ${d.name}');
		if (d.category != "")
			out.add(' [${d.category}]');
		out.add("\n");
		out.add('Severity: ${d.severity}\n\n');
		out.add('${d.explanation}\n\n');
		out.add('- **Observed:** ${StringTools.replace(d.observed, "\n", "\n  ")}\n');
		out.add('- **Expected:** ${d.expected}\n');
		if (d.commands.length > 0) {
			out.add("- **To fix:**\n");
			for (cmd in d.commands)
				out.add('  - `${cmd}`\n');
		}
		if (d.sourceFiles.length > 0)
			out.add('- **Source:** ${d.sourceFiles.join(", ")}\n');
		out.add("\n");
	}
}
