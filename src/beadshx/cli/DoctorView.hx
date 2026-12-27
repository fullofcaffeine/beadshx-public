package beadshx.cli;

import beadshx.cli.CatalogViews.CatalogField;
import beadshx.cli.CatalogViews.CatalogJson;
import beadshx.cli.CatalogViews.field;
import beadshx.cli.CatalogViews.orderFields;
import beadshx.cli.CatalogViews.renderCatalogJson;
import beadshx.cli.DoctorRules.ArtifactFinding;
import beadshx.cli.DoctorRules.ArtifactReport;
import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.DoctorRules.PollutionResult;
import beadshx.cli.ExportView.escapeJsonHtml;
import haxe.Json;

/**
	Pure, target-neutral help text, human output, and JSON views for `bd doctor`
	(`cmd/bd/doctor.go`, `cmd/bd/doctor_health.go`, `cmd/bd/doctor_artifacts.go`,
	`cmd/bd/doctor_conventions.go`, `cmd/bd/doctor_pollution.go`).

	Why: isolating all human prose, ANSI styling calls, Cobra flag alignment, and
	JSON/envelope formatting into a pure module allows exhaustive Haxe `--interp`
	verification against pinned upstream Beads v1.2.1 outputs.
**/
final class DoctorView {
	/** Light horizontal separator matching `ui.SeparatorLight` (`internal/ui/styles.go:423`). */
	static inline final SEPARATOR_LIGHT = "──────────────────────────────────────────";

	/** Tree detail prefix matching `ui.TreeLast` (`internal/ui/styles.go:417`). */
	static inline final TREE_LAST = "└─ ";

	/**
		Renders the exact Cobra `bd doctor --help` page matching pinned upstream
		Beads v1.2.1 (`cmd/bd/doctor.go:68-191, 343-355`, `cmd/bd/doctor_pollution.go:144-152`).

		Because `doctor` declares its own local `-v, --verbose` flag, Cobra omits
		the shadowed `-v, --verbose` line from `Global Flags:`; this helper strips
		that line so callers can pass `upstreamGlobalFlags()` directly.

		@param globalFlags Formatted Global Flags section from `Application`.
		@return Complete help output string.
	**/
	public static function doctorHelp(globalFlags:String):String {
		final filteredGlobals = stripShadowedVerboseGlobalFlag(globalFlags);
		return [
			"Sanity check the beads installation for the current directory or specified path.",
			"",
			"This command checks:",
			"  - If .beads/ directory exists",
			"  - Database version and migration status",
			"  - Schema compatibility (all required tables and columns present)",
			"  - Whether using hash-based vs sequential IDs",
			"  - If CLI version is current (checks GitHub releases)",
			"  - If Claude plugin is current (when running in Claude Code)",
			"  - File permissions",
			"  - Circular dependencies",
			"  - Git hooks (pre-commit, post-merge, pre-push)",
			"  - .beads/.gitignore up to date",
			"  - Metadata.json version tracking (LastBdVersion field)",
			"",
			"Storage Availability:",
			"  Full diagnostics, --perf, --deep, --server, --migration, and",
			"  --check=validate currently require Dolt server mode. Embedded Dolt",
			"  supports --check=artifacts, --check=conventions, and",
			"  --check=pollution. --check-health has a limited hook-health fallback.",
			"  Unsupported combinations return a notice without changing storage.",
			"",
			"Performance Mode (--perf):",
			"  Run performance diagnostics on your database:",
			"  - Times key operations (bd ready, bd list, bd show, etc.)",
			"  - Collects system info (OS, arch, database stats)",
			"  - Generates CPU profile for analysis",
			"  - Outputs shareable report for bug reports",
			"",
			"Export Mode (--output):",
			"  Save diagnostics to a JSON file for historical analysis and bug reporting.",
			"  Includes timestamp and platform info for tracking intermittent issues.",
			"",
			"Specific Check Mode (--check):",
			"  Run a specific check in detail. Available checks:",
			"  - artifacts: Detect and optionally clean beads classic artifacts",
			"    (stale JSONL, SQLite files, cruft .beads dirs). Use with --clean.",
			"  - conventions: Check for convention drift (lint warnings, stale",
			"    issues, orphaned issues). Advisory only - warns, never blocks.",
			"  - pollution: Detect and optionally clean test issues from database",
			"  - validate: Run focused data-integrity checks (duplicates, orphaned",
			"    deps, test pollution, git conflicts). Use with --fix to auto-repair.",
			"",
			"Deep Validation Mode (--deep):",
			"  Validate full graph integrity. May be slow on large databases.",
			"  Additional checks:",
			"  - Parent consistency: All parent-child deps point to existing issues",
			"  - Dependency integrity: All deps reference valid issues",
			"  - Epic completeness: Find epics ready to close (all children closed)",
			"  - Agent bead integrity: Agent beads have valid state values",
			"  - Mail thread integrity: Thread IDs reference existing issues",
			"  - Molecule integrity: Molecules have valid parent-child structures",
			"",
			"Server Mode (--server):",
			"  Run health checks for Dolt server mode connections (bd-dolt.2.3):",
			"  - Server reachable: Can connect to configured host:port?",
			"  - Dolt version: Is it a Dolt server (not vanilla MySQL)?",
			"  - Database exists: Does the 'beads' database exist?",
			"  - Schema compatible: Can query beads tables?",
			"  - Connection pool: Pool health metrics",
			"",
			"Legacy Dolt Migration Validation Mode (--migration):",
			"  Retained for older SQLite-to-Dolt migration workflows and available only in",
			"  Dolt server mode. It is not the migration path for removed backends",
			"  (PostgreSQL, MySQL, SQLite); those fail closed with export/import guidance.",
			"  Combine",
			"  with --json for machine-parseable diagnostic output.",
			"",
			"Agent Mode (--agent):",
			"  Output diagnostics designed for AI agent consumption. Instead of terse",
			"  pass/fail messages, each issue includes:",
			"  - Observed state: what the system actually looks like",
			"  - Expected state: what it should look like",
			"  - Explanation: full prose context about the issue and why it matters",
			"  - Commands: exact remediation commands to run",
			"  - Source files: where in the codebase to investigate further",
			"  - Severity: blocking (prevents operation), degraded (partial function),",
			"    or advisory (informational only)",
			"  ZFC-compliant: Go observes and reports, the agent decides and acts.",
			"  Combine with --json for structured agent-facing output.",
			"",
			"Suppressing Warnings:",
			"  Suppress specific warnings by setting doctor.suppress.<check-slug> config:",
			"    bd config set doctor.suppress.pending-migrations true",
			"    bd config set doctor.suppress.git-hooks true",
			"  Check names are converted to slugs: \"Git Hooks\" → \"git-hooks\".",
			"  Only warnings are suppressed; errors and passing checks always show.",
			"  To unsuppress: bd config unset doctor.suppress.<slug>",
			"",
			"Examples:",
			"  bd doctor              # Check current directory",
			"  bd doctor /path/to/repo # Check specific repository",
			"  bd doctor --json       # Machine-readable output",
			"  bd doctor --agent      # Agent-facing diagnostic output",
			"  bd doctor --agent --json  # Structured agent diagnostics (JSON)",
			"  bd doctor --fix        # Automatically fix issues (with confirmation)",
			"  bd doctor --fix --yes  # Automatically fix issues (no confirmation)",
			"  bd doctor --fix -i     # Confirm each fix individually",
			"  bd doctor --fix --fix-child-parent  # Also fix child→parent deps (opt-in)",
			"  bd doctor --fix --force # Force repair even when database can't be opened",
			"  bd doctor --fix --source=jsonl # Rebuild database from a JSONL export",
			"  bd doctor --dry-run    # Preview what --fix would do without making changes",
			"  bd doctor --perf       # Performance diagnostics",
			"  bd doctor --output diagnostics.json  # Export diagnostics to file",
			"  bd doctor --check=artifacts           # Show classic artifacts (JSONL, SQLite, cruft dirs)",
			"  bd doctor --check=artifacts --clean  # Delete safe-to-delete artifacts (with confirmation)",
			"  bd doctor --check=conventions        # Convention drift check (lint, stale, orphans)",
			"  bd doctor --check=pollution          # Show potential test issues",
			"  bd doctor --check=pollution --clean  # Delete test issues (with confirmation)",
			"  bd doctor --check=validate         # Data-integrity checks only",
			"  bd doctor --check=validate --fix   # Auto-fix data-integrity issues",
			"  bd doctor --deep             # Full graph integrity validation",
			"  bd doctor --server           # Dolt server mode health checks",
			"  bd doctor --migration=pre    # Legacy Dolt-server migration diagnostic",
			"  bd doctor --migration=post   # Legacy Dolt-server completion diagnostic",
			"  bd doctor --migration=pre --json  # Machine-parseable legacy diagnostic",
			"",
			"Usage:",
			"  bd doctor [path] [flags]",
			"",
			"Flags:",
			"      --agent                                   Agent-facing diagnostic mode: rich context for AI agents (ZFC-compliant)",
			"      --check string                            Run specific check in detail (e.g., 'pollution')",
			"      --check-health                            Quick health check for git hooks (silent on success)",
			"      --clean                                   For pollution check: delete detected test issues",
			"      --deep                                    Validate full graph integrity",
			"      --dry-run                                 Preview fixes without making changes",
			"      --fix                                     Automatically fix issues where possible",
			"      --fix-child-parent                        Remove child→parent dependencies (opt-in)",
			"  -h, --help                                    help for doctor",
			"  -i, --interactive                             Confirm each fix individually",
			"      --migration string                        Run legacy Dolt-server migration diagnostics: 'pre' or 'post'",
			"      --orchestrator                            Running in orchestrator multi-workspace mode (routes.jsonl is expected, higher duplicate tolerance)",
			"      --orchestrator-duplicates-threshold int   Duplicate tolerance threshold for orchestrator mode (wisps are ephemeral) (default 1000)",
			"  -o, --output string                           Export diagnostics to JSON file",
			"      --perf                                    Run performance diagnostics and generate CPU profile",
			"      --server                                  Run Dolt server mode health checks (connectivity, version, schema)",
			"  -v, --verbose                                 Show all checks (default shows only warnings/errors)",
			"  -y, --yes                                     Skip confirmation prompt (for non-interactive use)",
			"",
			filteredGlobals
		].join("\n");
	}

	/**
		Renders the proxied-server notice written to stderr (`cmd/bd/doctor.go:222`).

		@return Exact note line ending with `\n`.
	**/
	public static function renderProxiedServerUnsupportedNote():String {
		return "Note: 'bd doctor' is not yet supported in proxied-server mode.\n";
	}

	/**
		Renders the human warning emitted to stdout when `bd doctor` encounters a
		legacy SQLite or legacy Dolt workspace (`printLegacyUpgradeDiagnostic`,
		`cmd/bd/doctor.go:388-390`).

		@param message Legacy upgrade refusal text.
		@return Two-line stdout warning text.
	**/
	public static function renderLegacyUpgradeHuman(message:String):String {
		return 'Warning: ${message}\nFollow ${DoctorRules.LEGACY_UPGRADE_GUIDE} for the layout-specific migration path.\n';
	}

	/**
		Renders the JSON document for `printLegacyUpgradeDiagnostic`
		(`cmd/bd/doctor.go:380-387`), suitable for `writeRenderedJsonStdout`
		(which handles HTML escaping and `BD_JSON_ENVELOPE=1` wrapping).

		@param message Legacy upgrade refusal text.
		@return Pretty-printed JSON object in sorted map key order with `"schema_version": 1`.
	**/
	public static function renderLegacyUpgradeJson(message:String):String {
		return renderCatalogJson(JsonObject([
			field("code", JsonText("legacy_upgrade_required")),
			field("guide", JsonText(DoctorRules.LEGACY_UPGRADE_GUIDE)),
			field("message", JsonText(message)),
			field("schema_version", JsonNumber("1")),
			field("status", JsonText("warning"))
		]));
	}

	/**
		Renders the human prose stub emitted to stderr by `printEmbeddedUnsupported`
		(`cmd/bd/doctor.go:428-437`).

		@param commandLabel Label such as `"doctor"`, `"doctor --perf"`, or `"doctor --check=validate"`.
		@return Exact prose stub ending with `\n`.
	**/
	public static function renderEmbeddedUnsupportedHuman(commandLabel:String):String {
		final out = new StringBuf();
		out.add('Note: \'bd ${commandLabel}\' is not yet supported in embedded mode.\n\n');
		out.add("For embedded mode troubleshooting:\n");
		for (hint in DoctorRules.EMBEDDED_HINTS)
			out.add('  • ${hint}\n');
		out.add("\n");
		out.add("Checks available in embedded mode:\n");
		out.add("  • bd doctor --check=artifacts\n");
		out.add("  • bd doctor --check=conventions\n");
		out.add("  • bd doctor --check=pollution\n");
		return out.toString();
	}

	/**
		Renders the structured JSON payload emitted directly to stderr by
		`printEmbeddedUnsupported` when `--json` or `--agent` is set
		(`cmd/bd/doctor.go:411-425`).

		Follows Go's alphabetical map key order and supports both default flat
		`schema_version` injection and `BD_JSON_ENVELOPE=1` wrapping.

		@param commandLabel Label such as `"doctor"`, `"doctor --perf"`, or `"doctor --check=validate"`.
		@param envelope Whether `BD_JSON_ENVELOPE=1` is active.
		@return Pretty-printed, HTML-escaped JSON document ending with `\n`.
	**/
	public static function renderEmbeddedUnsupportedJson(commandLabel:String, envelope:Bool):String {
		final supported = JsonList([for (item in DoctorRules.EMBEDDED_SUPPORTED_CHECKS) JsonText(item)]);
		final unsupported = JsonList([for (item in DoctorRules.EMBEDDED_UNSUPPORTED_CHECKS) JsonText(item)]);
		final hints = JsonList([for (item in DoctorRules.EMBEDDED_HINTS) JsonText(item)]);
		final errorText = '\'bd ${commandLabel}\' is not yet supported in embedded mode';
		if (envelope) {
			final inner = JsonObject([
				field("checks_supported_in_embedded_mode", supported),
				field("checks_unsupported_in_embedded_mode", unsupported),
				field("code", JsonText("embedded_unsupported")),
				field("command", JsonText(commandLabel)),
				field("error", JsonText(errorText)),
				field("hints", hints),
				field("mode", JsonText("embedded")),
				field("unsupported", JsonNumber("true"))
			]);
			return escapeJsonHtml(renderCatalogJson(JsonObject([field("data", inner), field("schema_version", JsonNumber("1"))])));
		}
		return escapeJsonHtml(renderCatalogJson(JsonObject([
			field("checks_supported_in_embedded_mode", supported),
			field("checks_unsupported_in_embedded_mode", unsupported),
			field("code", JsonText("embedded_unsupported")),
			field("command", JsonText(commandLabel)),
			field("error", JsonText(errorText)),
			field("hints", hints),
			field("mode", JsonText("embedded")),
			field("schema_version", JsonNumber("1")),
			field("unsupported", JsonNumber("true"))
		])));
	}

	/**
		Renders upstream `HandleErrorWithHint`'s stderr output in either human text
		or JSON (`cmd/bd/errors.go:57-78, 99-107`).

		@param message Primary error message.
		@param hint Actionable hint line (omitted in JSON when empty).
		@param jsonMode Whether `--json` is active.
		@param envelope Whether `BD_JSON_ENVELOPE=1` is active.
		@return Complete stderr output ending with `\n`.
	**/
	public static function renderErrorWithHintStderr(message:String, hint:String, jsonMode:Bool, envelope:Bool):String {
		if (!jsonMode)
			return 'Error: ${message}\nHint: ${hint}\n';
		final innerFields = [field("error", JsonText(message))];
		if (hint != "")
			innerFields.push(field("hint", JsonText(hint)));
		if (envelope) {
			return escapeJsonHtml(renderCatalogJson(JsonObject([field("data", JsonObject(innerFields)), field("schema_version", JsonNumber("1"))])));
		}
		innerFields.push(field("schema_version", JsonNumber("1")));
		return escapeJsonHtml(renderCatalogJson(JsonObject(innerFields)));
	}

	/**
		Renders the stderr hint block emitted by `bd doctor --check-health` when
		issues are detected (`printCheckHealthHint`, `cmd/bd/doctor_health.go:193-201`).

		@param issues Non-empty list of health issues.
		@return Complete stderr hint block ending with `\n`.
	**/
	public static function renderCheckHealthHint(issues:Array<String>):String {
		final out = new StringBuf();
		out.add("💡 bd doctor recommends a health check:\n");
		for (issue in issues)
			out.add('   • ${issue}\n');
		out.add("   Run 'bd doctor' for details, or 'bd doctor --fix' to auto-repair\n");
		out.add('   (Suppress with: bd config set ${DoctorRules.CONFIG_KEY_HINTS_DOCTOR} false)\n');
		return out.toString();
	}

	/**
		Renders human-readable output for `bd doctor --check=artifacts` in
		read-only mode (`cmd/bd/doctor_artifacts.go:20-114`).

		@param report Scanned classic artifact report.
		@param styles Active terminal styles for muted descriptions.
		@param clean Whether `--clean` was passed (emits manual-review notice when `safeDeleteCount == 0`).
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderArtifactsHuman(report:ArtifactReport, styles:TerminalStyles, clean:Bool = false):String {
		if (report.totalCount == 0)
			return "No classic artifacts detected.\n";
		final out = new StringBuf();
		out.add('Found ${report.totalCount} classic artifact(s) (${report.safeDeleteCount} safe to delete):\n\n');
		if (report.sqliteArtifacts.length > 0) {
			out.add('SQLite Artifacts (${report.sqliteArtifacts.length}):\n');
			for (finding in report.sqliteArtifacts) {
				final safeTag = finding.safeDelete ? " [safe]" : "";
				out.add('  ${finding.path}${safeTag}\n');
				out.add('    ${styles.renderMuted(finding.description)}\n');
			}
			out.add("\n");
		}
		if (report.cruftBeadsDirs.length > 0) {
			out.add('Cruft .beads Directories (${report.cruftBeadsDirs.length}):\n');
			for (finding in report.cruftBeadsDirs) {
				final safeTag = finding.safeDelete ? " [safe]" : "";
				out.add('  ${finding.path}${safeTag}\n');
				out.add('    ${styles.renderMuted(finding.description)}\n');
			}
			out.add("\n");
		}
		if (report.redirectIssues.length > 0) {
			out.add('Redirect Issues (${report.redirectIssues.length}):\n');
			for (finding in report.redirectIssues) {
				out.add('  ${finding.path}\n');
				out.add('    ${styles.renderMuted(finding.description)}\n');
			}
			out.add("\n");
		}
		if (!clean)
			out.add("Run 'bd doctor --check=artifacts --clean' to remove safe-to-delete artifacts.\n");
		else if (report.safeDeleteCount == 0)
			out.add("No artifacts are safe to auto-delete. Manual review required.\n");
		return out.toString();
	}

	/**
		Renders JSON output for `bd doctor --check=artifacts --json`
		(`cmd/bd/doctor_artifacts.go:21-25, 42-65`), suitable for
		`writeRenderedJsonStdout`.

		@param report Scanned classic artifact report.
		@param alwaysDetailed When `true` (post-`--clean` re-scan), emits all summary keys even if `totalCount == 0` with `"findings": null`.
		@return Pretty-printed JSON object in Go alphabetical map key order with `"schema_version": 1`.
	**/
	public static function renderArtifactsJson(report:ArtifactReport, alwaysDetailed:Bool = false):String {
		if (report.totalCount == 0 && !alwaysDetailed) {
			return renderCatalogJson(JsonObject([field("schema_version", JsonNumber("1")), field("total_count", JsonNumber("0"))]));
		}
		final findings = new Array<CatalogJson>();
		for (list in [report.sqliteArtifacts, report.cruftBeadsDirs, report.redirectIssues]) {
			for (finding in list) {
				findings.push(JsonObject([
					field("description", JsonText(finding.description)),
					field("path", JsonText(finding.path)),
					field("safe_delete", JsonNumber(finding.safeDelete ? "true" : "false")),
					field("type", JsonText(finding.type))
				]));
			}
		}
		final encodedFindings:CatalogJson = findings.length == 0 ? JsonNumber("null") : JsonList(findings);
		return renderCatalogJson(JsonObject([
			field("cruft_beads_dirs", JsonNumber('${report.cruftBeadsDirs.length}')),
			field("findings", encodedFindings),
			field("redirect_issues", JsonNumber('${report.redirectIssues.length}')),
			field("safe_delete_count", JsonNumber('${report.safeDeleteCount}')),
			field("schema_version", JsonNumber("1")),
			field("sqlite_artifacts", JsonNumber('${report.sqliteArtifacts.length}')),
			field("total_count", JsonNumber('${report.totalCount}'))
		]));
	}

	/**
		Renders human-readable output for `bd doctor --check=conventions`
		(`cmd/bd/doctor_conventions.go:52-92`).

		@param checks Composite lint, stale, and orphans check list.
		@param styles Active terminal styles.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderConventionsHuman(checks:Array<DoctorCheck>, styles:TerminalStyles):String {
		final out = new StringBuf();
		out.add("\n");
		out.add(styles.category.render("CONVENTIONS") + "\n");
		var passCount = 0;
		var warnCount = 0;
		for (check in checks) {
			var icon = "";
			switch check.status {
				case DoctorRules.STATUS_OK:
					icon = styles.renderPass("✓");
					passCount++;
				case DoctorRules.STATUS_WARNING:
					icon = styles.renderWarn("⚠");
					warnCount++;
				case _:
			}
			out.add('  ${icon}  ${check.name}');
			if (check.message != "")
				out.add(styles.renderMuted(" " + check.message));
			out.add("\n");
			if (check.detail != "")
				out.add('     ${styles.renderMuted(TREE_LAST)}${styles.renderMuted(check.detail)}\n');
			if (check.fix != "")
				out.add('     ${styles.renderMuted("Fix: " + check.fix)}\n');
		}
		out.add("\n");
		out.add(styles.renderMuted(SEPARATOR_LIGHT) + "\n");
		out.add('${styles.renderPass("✓")} ${passCount} passed  ${styles.renderWarn("⚠")} ${warnCount} warnings\n');
		if (warnCount == 0) {
			out.add("\n");
			out.add(styles.renderPass("✓ All convention checks passed") + "\n");
		}
		return out.toString();
	}

	/**
		Renders JSON output for `bd doctor --check=conventions --json`
		(`cmd/bd/doctor_conventions.go:33-50`), suitable for `writeRenderedJsonStdout`.

		Without `BD_JSON_ENVELOPE=1`, Go's `wrapWithSchemaVersion` round-trips the
		struct through `map[string]interface{}` (alphabetical keys at every level).
		With `BD_JSON_ENVELOPE=1` (`structOrder == true`), struct field order is
		preserved (`path`, `checks`, `overall_ok`, and `name`, `status`, `message`,
		optional `detail`/`fix`/`category`), with `"schema_version": 1` placed last
		for `wrapJsonDocument` to lift into the outer envelope.

		@param path Absolute target path.
		@param checks Composite conventions checks.
		@param structOrder `true` when `BD_JSON_ENVELOPE=1` is active.
		@return Pretty-printed JSON document ending with `\n`.
	**/
	public static function renderConventionsJson(path:String, checks:Array<DoctorCheck>, structOrder:Bool):String {
		final overallOk = DoctorRules.conventionsOverallOk(checks);
		final encodedChecks = [
			for (check in checks) {
				final cFields:Array<CatalogField> = [
					field("name", JsonText(check.name)),
					field("status", JsonText(check.status)),
					field("message", JsonText(check.message))
				];
				if (check.detail != "") cFields.push(field("detail", JsonText(check.detail)));
				if (check.fix != "") cFields.push(field("fix", JsonText(check.fix)));
				if (check.category != "") cFields.push(field("category", JsonText(check.category)));
				JsonObject(orderFields(cFields, structOrder));
			}
		];
		final topFields:Array<CatalogField> = [
			field("path", JsonText(path)),
			field("checks", JsonList(encodedChecks)),
			field("overall_ok", JsonNumber(overallOk ? "true" : "false"))
		];
		final ordered = orderFields(topFields, structOrder);
		if (structOrder) {
			ordered.push(field("schema_version", JsonNumber("1")));
		} else {
			ordered.push(field("schema_version", JsonNumber("1")));
			ordered.sort((left, right) -> left.key < right.key ? -1 : (left.key > right.key ? 1 : 0));
		}
		return renderCatalogJson(JsonObject(ordered));
	}

	/**
		Renders human-readable output for `bd doctor --check=pollution`
		(`cmd/bd/doctor_pollution.go:39-111`).

		@param results Flagged pollution findings.
		@param showCleanHint Whether to append the `--clean` hint (true in read-only mode, false when `--clean` is active).
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderPollutionHuman(results:Array<PollutionResult>, showCleanHint:Bool = true):String {
		if (results.length == 0)
			return "No test pollution detected!\n";
		final split = DoctorRules.splitPollutionByConfidence(results);
		final out = new StringBuf();
		out.add('Found ${results.length} potential test issues:\n\n');
		if (split.high.length > 0) {
			out.add("High Confidence (score ≥ 0.9):\n");
			for (entry in split.high) {
				out.add('  ${entry.id}: ${DoctorRules.goQuotePure(entry.title)} (score: ${DoctorRules.formatScoreTwoDecimals(entry.score)})\n');
				for (reason in entry.reasons)
					out.add('    - ${reason}\n');
			}
			out.add('  (Total: ${split.high.length} issues)\n\n');
		}
		if (split.medium.length > 0) {
			out.add("Medium Confidence (score 0.7-0.9):\n");
			for (entry in split.medium) {
				out.add('  ${entry.id}: ${DoctorRules.goQuotePure(entry.title)} (score: ${DoctorRules.formatScoreTwoDecimals(entry.score)})\n');
				for (reason in entry.reasons)
					out.add('    - ${reason}\n');
			}
			out.add('  (Total: ${split.medium.length} issues)\n\n');
		}
		if (showCleanHint)
			out.add("Run 'bd doctor --check=pollution --clean' to delete these issues (with confirmation).\n");
		return out.toString();
	}

	/**
		Renders JSON output for `bd doctor --check=pollution --json`
		(`cmd/bd/doctor_pollution.go:40-45, 62-81`), suitable for
		`writeRenderedJsonStdout`.

		@param results Flagged pollution findings.
		@param formatFloat Optional float-to-JSON formatter (defaults to `Json.stringify`; Go callers pass `EventsView.goJsonFloat64`).
		@return Pretty-printed JSON object in Go alphabetical map key order with `"schema_version": 1`.
	**/
	public static function renderPollutionJson(results:Array<PollutionResult>, ?formatFloat:Float->String):String {
		if (results.length == 0) {
			return renderCatalogJson(JsonObject([
				field("issues", JsonList([])),
				field("polluted_count", JsonNumber("0")),
				field("schema_version", JsonNumber("1"))
			]));
		}
		final fmtFloat = formatFloat != null ? formatFloat : (v->Json.stringify(v));
		final split = DoctorRules.splitPollutionByConfidence(results);
		final encodedIssues = [
			for (entry in results)
				JsonObject([
					field("created_at", JsonText(entry.createdAt)),
					field("id", JsonText(entry.id)),
					field("reasons", JsonList([for (reason in entry.reasons) JsonText(reason)])),
					field("score", JsonNumber(fmtFloat(entry.score))),
					field("title", JsonText(entry.title))
				])
		];
		return renderCatalogJson(JsonObject([
			field("high_confidence", JsonNumber('${split.high.length}')),
			field("issues", JsonList(encodedIssues)),
			field("medium_confidence", JsonNumber('${split.medium.length}')),
			field("polluted_count", JsonNumber('${results.length}')),
			field("schema_version", JsonNumber("1"))
		]));
	}

	/**
		Renders upstream's exact 3-line stderr circuit-breaker diagnostic when
		`BEADS_MAX_ROWS` is exceeded (`handleMaxRowsError`, `cmd/bd/max_rows.go:175-185`).

		@param found Number of rows observed.
		@param source Attribution source (defaults to `"BEADS_MAX_ROWS"` when empty).
		@param cap Configured row cap.
		@return Exact 3-line stderr error block.
	**/
	public static function renderMaxRowsExceededStderr(found:Int, source:String, cap:Int):String {
		final effectiveSource = source != "" ? source : "BEADS_MAX_ROWS";
		return 'Error: too many rows: ${found} found, ${effectiveSource}=${cap} exceeded.\n'
			+ "       Refine the query (add filters, set --limit), or raise the cap with\n"
			+ "       --max-rows N or BEADS_MAX_ROWS=N.\n";
	}

	/** Removes the shadowed `-v, --verbose` global flag line from `globalFlags`. */
	static function stripShadowedVerboseGlobalFlag(globalFlags:String):String {
		if (globalFlags == "")
			return "";
		final endsWithNewline = StringTools.endsWith(globalFlags, "\n");
		final lines = (endsWithNewline ? globalFlags.substr(0, globalFlags.length - 1) : globalFlags).split("\n");
		final kept = [
			for (line in lines)
				if (!StringTools.startsWith(StringTools.trim(line), "-v, --verbose")) line
		];
		return kept.join("\n") + (endsWithNewline ? "\n" : "");
	}
}
