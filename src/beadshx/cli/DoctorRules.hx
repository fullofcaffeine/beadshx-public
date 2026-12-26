package beadshx.cli;

import beadshx.cli.CommentsView.rfc3339Millis;
import beadshx.cli.ExportView.isPollutionTitle;
import beadshx.domain.IssueTemplate.lintIssue;
import beadshx.domain.IssueType;
import beadshx.store.CustomConfig.goTrimSpace;
import haxe.io.Bytes;

/** One diagnostic check produced by `bd doctor` (`cmd/bd/doctor.go:26-33`). */
typedef DoctorCheck = {
	final name:String;
	final status:String;
	final message:String;
	final detail:String;
	final fix:String;
	final category:String;
}

/** One classic artifact detected by `bd doctor --check=artifacts` (`cmd/bd/doctor/artifacts.go:11-16`). */
typedef ArtifactFinding = {
	final path:String;
	final type:String;
	final description:String;
	final safeDelete:Bool;
}

/** Complete read-only classic artifact report (`cmd/bd/doctor/artifacts.go:19-25`). */
typedef ArtifactReport = {
	final sqliteArtifacts:Array<ArtifactFinding>;
	final cruftBeadsDirs:Array<ArtifactFinding>;
	final redirectIssues:Array<ArtifactFinding>;
	final totalCount:Int;
	final safeDeleteCount:Int;
}

/** Recognized `--check=<name>` selectors (`cmd/bd/doctor.go:256-271`). */
enum DoctorCheckKind {
	CheckArtifacts;
	CheckConventions;
	CheckPollution;
	CheckValidate;
}

/** Validation outcome for `--check=<name>`. */
enum DoctorCheckValidation {
	CheckValid(kind:DoctorCheckKind);
	CheckUnknown(raw:String);
}

/** Validation outcome for `--migration=<phase>` (`cmd/bd/doctor.go:1331-1342`). */
enum MigrationPhaseValidation {
	MigrationPhaseValid(phase:String);
	MigrationPhaseInvalid(raw:String);
}

/** Resolved env-only `BEADS_MAX_ROWS` guardrail (`cmd/bd/max_rows.go:127-140`). */
typedef MaxRowsEnvResult = {
	final maxRows:Int;
	final source:String;
	final warning:String;
}

/** Minimal issue fields needed for `conventions.lint` (`cmd/bd/doctor_conventions.go:132-137`). */
typedef ConventionsLintInput = {
	final issueType:String;
	final description:String;
	final acceptanceCriteria:String;
}

/** Minimal open issue fields needed for `conventions.orphans` (`cmd/bd/doctor/git.go:885-892`). */
typedef DoctorOrphanCandidate = {
	final id:String;
	final title:String;
	final status:String;
}

/** One orphaned issue match found in git commit history (`cmd/bd/doctor/git.go:931-950`). */
typedef DoctorOrphanMatch = {
	final id:String;
	final title:String;
	final status:String;
	final latestCommit:String;
	final latestCommitMessage:String;
}

/** Minimal issue fields needed by `detectTestPollution` (`cmd/bd/detect_pollution.go:33-97`). */
typedef PollutionIssueInput = {
	final id:String;
	final title:String;
	final description:String;
	final createdAt:String;
}

/** One scored test-pollution finding (`cmd/bd/detect_pollution.go:17-21`). */
typedef PollutionResult = {
	final id:String;
	final title:String;
	final createdAt:String;
	final score:Float;
	final reasons:Array<String>;
}

/** High- and medium-confidence buckets for pollution output (`cmd/bd/doctor_pollution.go:50-60`). */
typedef PollutionConfidenceSplit = {
	final high:Array<PollutionResult>;
	final medium:Array<PollutionResult>;
}

/** Pure inputs to `DoctorRules.resolveRoute` matching `cmd/bd/doctor.go:221-295`. */
typedef DoctorRouteInput = {
	final proxiedServer:Bool;
	final embeddedMode:Bool;
	final orchestratorRoot:Bool;
	final fix:Bool;
	final checkHealth:Bool;
	final perf:Bool;
	final checkFlag:String;
	final clean:Bool;
	final yes:Bool;
	final deep:Bool;
	final server:Bool;
	final migration:String;
}

/** Execution route decided by `DoctorRules.resolveRoute` (Slice 1 compatibility contract). */
enum DoctorRoute {
	RouteProxiedUnsupported;
	RouteOrchestratorFixRefusal;
	RouteCheckHealth;
	RouteEmbeddedUnsupported(commandLabel:String);
	RouteServerSlice2Unavailable(featureLabel:String);
	RouteArtifacts(clean:Bool, yes:Bool);
	RouteConventions;
	RoutePollution(clean:Bool, yes:Bool);
	RouteUnknownCheck(name:String);
	RouteInvalidMigration(phase:String);
}

/** Full execution route decided by `DoctorRules.resolveExecutionRoute` (Slice 2). */
enum DoctorExecutionRoute {
	ExecProxiedUnsupported;
	ExecOrchestratorFixRefusal;
	ExecCheckHealth;
	ExecEmbeddedUnsupported(commandLabel:String);
	ExecArtifacts(clean:Bool, yes:Bool);
	ExecConventions;
	ExecPollution(clean:Bool, yes:Bool);
	ExecValidate;
	ExecDeep;
	ExecServerHealth;
	ExecFullDiagnostics;
	ExecServerUnavailable(featureLabel:String);
	ExecUnknownCheck(name:String);
	ExecInvalidMigration(phase:String);
}

/**
	Pure, target-neutral domain rules for `bd doctor` Slice 1 (`beadshx-m12-07`):
	embedded-mode gating, flag/check/migration validation, quick hook version
	checking, classic artifact classification, convention checks (lint, stale,
	orphans), and test-pollution scoring.

	Why: isolating all diagnostic predicates, thresholds, and dispatch precedence
	from native filesystem/git/store handles keeps every rule deterministically
	verifiable under Haxe `--interp`.
**/
final class DoctorRules {
	public static inline final STATUS_OK = "ok";
	public static inline final STATUS_WARNING = "warning";
	public static inline final STATUS_ERROR = "error";
	public static inline final CATEGORY_CONVENTIONS = "Conventions";
	public static inline final CONFIG_KEY_HINTS_DOCTOR = "hints.doctor";
	public static inline final LEGACY_UPGRADE_GUIDE = "docs/getting-started/upgrading.md#cross-era-upgrades";
	public static inline final DEFAULT_ORCHESTRATOR_DUPLICATES_THRESHOLD = 1000;
	public static inline final CONVENTIONS_STALE_DAYS = 14;
	public static inline final CONVENTIONS_STALE_LIMIT = 100;
	public static inline final POLLUTION_THRESHOLD = 0.7;
	public static inline final POLLUTION_HIGH_THRESHOLD = 0.9;

	/** Supported `--check=<name>` modes in embedded Dolt (`cmd/bd/doctor.go:408`). */
	public static final EMBEDDED_SUPPORTED_CHECKS:Array<String> = ["artifacts", "conventions", "pollution"];

	/** Server-only `--check=<name>` modes refused in embedded Dolt (`cmd/bd/doctor.go:409`). */
	public static final EMBEDDED_UNSUPPORTED_CHECKS:Array<String> = ["validate"];

	/** Troubleshooting hints emitted by `printEmbeddedUnsupported` (`cmd/bd/doctor.go:402-407`). */
	public static final EMBEDDED_HINTS:Array<String> = [
		"Verify database exists:  ls -la .beads/embeddeddolt/",
		"Check bd version:        bd version",
		"Reinitialize if needed:  bd init --reinit-local",
		"Switch to server mode:   bd init --server"
	];

	/** Four git hooks inspected by `CheckHooksQuick` (`cmd/bd/doctor/quick.go:28`). */
	public static final QUICK_HOOK_NAMES:Array<String> = ["pre-commit", "post-merge", "pre-push", "post-checkout"];

	/** Marker embedded in `LegacyUpgradeGuard.refusalText` distinguishing legacy upgrades from backend errors. */
	static final LEGACY_UPGRADE_REFUSAL_MARKER = "explicit migration is required before this bd version can open or modify the workspace";

	/** Go's zero `time.Time{}.Unix() / 60` bucket (`-62135596800 / 60`). */
	static inline final GO_ZERO_TIME_MINUTE = -1035593280.0;

	/**
		Decides the exact `bd doctor` dispatch route matching `cmd/bd/doctor.go:221-295`.

		Precedence:
		1. Proxied server mode notice (exit 0).
		2. `--fix` at an orchestrator workspace root refusal (exit 1).
		3. `--check-health` (runs in both embedded and server mode).
		4. `--perf` (embedded-unsupported exit 0, or Slice 2 unavailable in server mode).
		5. `--check=<name>` (`artifacts`, `conventions`, `pollution`, `validate`, or unknown check error).
		6. Embedded-mode gate for bare `bd doctor`, `--deep`, `--server`, and `--migration` (exit 0).
		7. Server-mode `--migration` validation (`pre`/`post`) or Slice 2 unavailable.

		@param input Parsed flags and resolved workspace mode facts.
		@return Exact `DoctorRoute` to execute.
	**/
	public static function resolveRoute(input:DoctorRouteInput):DoctorRoute {
		if (input.proxiedServer)
			return RouteProxiedUnsupported;
		if (input.fix && input.orchestratorRoot)
			return RouteOrchestratorFixRefusal;
		if (input.checkHealth)
			return RouteCheckHealth;
		if (input.perf)
			return input.embeddedMode ? RouteEmbeddedUnsupported("doctor --perf") : RouteServerSlice2Unavailable("doctor --perf");
		if (input.checkFlag != "") {
			return switch validateCheckFlag(input.checkFlag) {
				case CheckValid(CheckArtifacts): RouteArtifacts(input.clean, input.yes);
				case CheckValid(CheckConventions): RouteConventions;
				case CheckValid(CheckPollution): RoutePollution(input.clean, input.yes);
				case CheckValid(CheckValidate):
					input.embeddedMode ? RouteEmbeddedUnsupported("doctor --check=validate") : RouteServerSlice2Unavailable("doctor --check=validate");
				case CheckUnknown(raw): RouteUnknownCheck(raw);
			};
		}
		if (input.embeddedMode)
			return RouteEmbeddedUnsupported("doctor");
		if (input.deep)
			return RouteServerSlice2Unavailable("doctor --deep");
		if (input.server)
			return RouteServerSlice2Unavailable("doctor --server");
		if (input.migration != "") {
			return switch validateMigrationPhase(input.migration) {
				case MigrationPhaseInvalid(raw): RouteInvalidMigration(raw);
				case MigrationPhaseValid(phase): RouteServerSlice2Unavailable('doctor --migration=${phase}');
			};
		}
		return RouteServerSlice2Unavailable("doctor");
	}

	/**
		Decides the full Slice 2 `bd doctor` execution route matching
		`cmd/bd/doctor.go:221-298`, preserving the exact embedded-mode unsupported
		gate (`code: "embedded_unsupported"`, exit 0) while dispatching server-mode
		`--check=validate`, `--deep`, `--server`, and full `bd doctor` (`--fix`,
		`--dry-run`, `--agent`, `--output`).

		@param input Parsed flags and resolved workspace mode facts.
		@return Exact `DoctorExecutionRoute` to execute.
	**/
	public static function resolveExecutionRoute(input:DoctorRouteInput):DoctorExecutionRoute {
		if (input.proxiedServer)
			return ExecProxiedUnsupported;
		if (input.fix && input.orchestratorRoot)
			return ExecOrchestratorFixRefusal;
		if (input.checkHealth)
			return ExecCheckHealth;
		if (input.perf)
			return input.embeddedMode ? ExecEmbeddedUnsupported("doctor --perf") : ExecServerUnavailable("doctor --perf");
		if (input.checkFlag != "") {
			return switch validateCheckFlag(input.checkFlag) {
				case CheckValid(CheckArtifacts): ExecArtifacts(input.clean, input.yes);
				case CheckValid(CheckConventions): ExecConventions;
				case CheckValid(CheckPollution): ExecPollution(input.clean, input.yes);
				case CheckValid(CheckValidate):
					input.embeddedMode ? ExecEmbeddedUnsupported("doctor --check=validate") : ExecValidate;
				case CheckUnknown(raw): ExecUnknownCheck(raw);
			};
		}
		if (input.embeddedMode)
			return ExecEmbeddedUnsupported("doctor");
		if (input.deep)
			return ExecDeep;
		if (input.server)
			return ExecServerHealth;
		if (input.migration != "") {
			return switch validateMigrationPhase(input.migration) {
				case MigrationPhaseInvalid(raw): ExecInvalidMigration(raw);
				case MigrationPhaseValid(phase): ExecServerUnavailable('doctor --migration=${phase}');
			};
		}
		return ExecFullDiagnostics;
	}

	/**
		Validates `--check=<name>` against upstream's four supported check names
		(`cmd/bd/doctor.go:256-271`).

		@param raw Raw `--check` flag value.
		@return `CheckValid` for `artifacts`, `conventions`, `pollution`, `validate`; otherwise `CheckUnknown`.
	**/
	public static function validateCheckFlag(raw:String):DoctorCheckValidation {
		return switch raw {
			case "artifacts": CheckValid(CheckArtifacts);
			case "conventions": CheckValid(CheckConventions);
			case "pollution": CheckValid(CheckPollution);
			case "validate": CheckValid(CheckValidate);
			case _: CheckUnknown(raw);
		};
	}

	/**
		Validates `--migration=<phase>` (`cmd/bd/doctor.go:1331-1342`).

		@param raw Raw `--migration` flag value.
		@return `MigrationPhaseValid` for `"pre"` or `"post"`; otherwise `MigrationPhaseInvalid`.
	**/
	public static function validateMigrationPhase(raw:String):MigrationPhaseValidation {
		return switch raw {
			case "pre" | "post": MigrationPhaseValid(raw);
			case _: MigrationPhaseInvalid(raw);
		};
	}

	/**
		Reports whether an error returned by `LegacyUpgradeGuard` is a legacy
		workspace upgrade refusal (which `bd doctor` prints as a warning and exits 0)
		rather than a removed/unknown backend or unreadable config error (exit 1).

		@param message Refusal text from `LegacyUpgradeGuard.refusal`.
		@return `true` iff `message` came from `legacyUpgradeRefusalError`.
	**/
	public static function isLegacyUpgradeRefusalMessage(message:String):Bool {
		return message.indexOf(LEGACY_UPGRADE_REFUSAL_MARKER) >= 0;
	}

	/**
		Parses `BEADS_MAX_ROWS` without a CLI flag (`resolveMaxRowsEnvOnly`,
		`cmd/bd/max_rows.go:127-140`).

		On an invalid or negative value, returns `maxRows = 0`, `source = ""`,
		and upstream's exact stderr warning string.

		@param raw Value of `BEADS_MAX_ROWS` (`""` when unset or empty).
		@return Parsed row cap, attribution source, and optional warning line.
	**/
	public static function parseMaxRowsEnvOnly(raw:String):MaxRowsEnvResult {
		if (raw == "")
			return {maxRows: 0, source: "", warning: ""};
		final parsed = parseStrictNonNegativeInt(raw);
		if (parsed == null)
			return {
				maxRows: 0,
				source: "",
				warning: 'Warning: BEADS_MAX_ROWS=${goQuotePure(raw)} is not a non-negative integer; ignoring.\n'
			};
		return {maxRows: parsed, source: "BEADS_MAX_ROWS", warning: ""};
	}

	/**
		Compares two dotted semantic version strings identically to upstream's
		`doctor.CompareVersions` (`cmd/bd/doctor/version.go:259-290`).

		@param v1 First version string (e.g. `"0.49.0"`).
		@param v2 Second version string (e.g. `"1.2.1"`).
		@return `-1` if `v1 < v2`, `0` if equal, `1` if `v1 > v2`.
	**/
	public static function compareVersions(v1:String, v2:String):Int {
		final parts1 = v1.split(".");
		final parts2 = v2.split(".");
		final maxLen = parts1.length > parts2.length ? parts1.length : parts2.length;
		for (i in 0...maxLen) {
			final p1 = i < parts1.length ? leadingDecimalInt(parts1[i]) : 0;
			final p2 = i < parts2.length ? leadingDecimalInt(parts2[i]) : 0;
			if (p1 < p2)
				return -1;
			if (p1 > p2)
				return 1;
		}
		return 0;
	}

	/**
		Extracts the version from the first line containing `"bd-hooks-version:"`
		in a git hook file (`cmd/bd/doctor/quick.go:42-62`).

		Modern section-marker hooks and thin shims do not contain this marker and
		return `null` so `CheckHooksQuick` treats them as current.

		@param content Full UTF-8 text of a git hook file.
		@return Trimmed hook version string, or `null` when no legacy version marker exists.
	**/
	public static function extractQuickHookVersion(content:String):Null<String> {
		if (content.indexOf("bd-hooks-version:") < 0)
			return null;
		for (line in content.split("\n")) {
			if (line.indexOf("bd-hooks-version:") >= 0) {
				final colon = line.indexOf(":");
				if (colon >= 0)
					return goTrimSpace(line.substr(colon + 1));
				return null;
			}
		}
		return null;
	}

	/**
		Evaluates `doctor.CheckHooksQuick` over already-read hook file contents
		(`cmd/bd/doctor/quick.go:28-74`).

		Checks `pre-commit`, `post-merge`, `pre-push`, and `post-checkout` in
		upstream's order. Hooks that are missing or lack `"bd-hooks-version:"` are
		skipped; hooks whose version differs from `cliVersion` are reported using
		the oldest version found.

		@param contentsByHook Map of hook basename to UTF-8 content (missing hooks omitted).
		@param cliVersion Current CLI version (e.g. `"1.2.1"`).
		@return Diagnostic issue line, or `""` when all checked hooks are healthy.
	**/
	public static function checkHooksQuickFromContents(contentsByHook:Map<String, String>, cliVersion:String):String {
		final outdatedHooks = new Array<String>();
		var oldestVersion = "";
		for (hookName in QUICK_HOOK_NAMES) {
			final content = contentsByHook.get(hookName);
			if (content == null)
				continue;
			final hookVersion = extractQuickHookVersion(content);
			if (hookVersion == null)
				continue;
			if (hookVersion != cliVersion) {
				outdatedHooks.push(hookName);
				if (oldestVersion == "" || compareVersions(hookVersion, oldestVersion) < 0)
					oldestVersion = hookVersion;
			}
		}
		if (outdatedHooks.length == 0)
			return "";
		if (outdatedHooks.length == 1)
			return 'Git hook ${outdatedHooks[0]} outdated (${oldestVersion} → ${cliVersion})';
		return 'Git hooks outdated: ${outdatedHooks.join(", ")} (${oldestVersion} → ${cliVersion})';
	}

	/**
		Reports whether a `.beads` directory path sits in a redirect-only worktree
		or orchestrator leaf location (`isRedirectExpectedDir`,
		`cmd/bd/doctor/artifacts.go:197-239`).

		@param parentName Basename of the parent directory of `.beads`.
		@param grandparentName Basename of the grandparent directory of `.beads`.
		@param hasRigSibling Whether the parent contains a `mayor/` or `polecats/` directory.
		@param hasCanonicalMayorRig Whether `<parent>/mayor/rig/.beads` exists.
		@return `true` when `.beads` is expected to contain only a `redirect` file.
	**/
	public static function isRedirectExpectedLocation(parentName:String, grandparentName:String, hasRigSibling:Bool, hasCanonicalMayorRig:Bool):Bool {
		if (grandparentName == "polecats")
			return true;
		if (grandparentName == "crew")
			return true;
		if (parentName == "rig" && grandparentName == "refinery")
			return true;
		if (grandparentName == "beads-worktrees")
			return true;
		if (hasRigSibling && hasCanonicalMayorRig)
			return true;
		return false;
	}

	/**
		Classifies a single entry inside a Dolt-backed `.beads` directory for
		leftover SQLite artifacts (`scanSQLiteArtifacts`,
		`cmd/bd/doctor/artifacts.go:257-294`).

		@param entryPath Full path to the entry.
		@param name Entry basename.
		@param isDir Whether the entry is a directory.
		@return `ArtifactFinding` for `beads.db`, `beads.db-shm`, `beads.db-wal`, or `beads.backup-*.db`; otherwise `null`.
	**/
	public static function classifySqliteArtifact(entryPath:String, name:String, isDir:Bool):Null<ArtifactFinding> {
		if (isDir)
			return null;
		if (name == "beads.db" || name == "beads.db-shm" || name == "beads.db-wal") {
			return {
				path: entryPath,
				type: "sqlite",
				description: "SQLite database file (Dolt is active backend)",
				safeDelete: name == "beads.db-shm" || name == "beads.db-wal"};
		}
		if (StringTools.startsWith(name, "beads.backup-") && StringTools.endsWith(name, ".db")) {
			return {
				path: entryPath,
				type: "sqlite",
				description: "pre-migration backup",
				safeDelete: true
			};
		}
		return null;
	}

	/**
		Classifies extra entries in a redirect-expected `.beads` directory as a
		cruft-directory finding (`scanCruftBeadsDir`,
		`cmd/bd/doctor/artifacts.go:298-334`).

		@param beadsDir Full path to the `.beads` directory.
		@param entryNames Sorted basenames of entries directly inside `beadsDir`.
		@return `ArtifactFinding` when non-`redirect`/non-`.gitkeep` entries exist, otherwise `null`.
	**/
	public static function classifyCruftBeadsEntries(beadsDir:String, entryNames:Array<String>):Null<ArtifactFinding> {
		final extraFiles = new Array<String>();
		for (name in entryNames) {
			if (name == "redirect" || name == ".gitkeep")
				continue;
			extraFiles.push(name);
		}
		if (extraFiles.length == 0)
			return null;
		final desc = extraFiles.length > 5 ? 'should be redirect-only but contains ${extraFiles.length} extra files' : 'should be redirect-only but contains: ${extraFiles.join(", ")}';
		return {
			path: beadsDir,
			type: "cruft-beads",
			description: desc,
			safeDelete: true
		};
	}

	/**
		Extracts the first non-empty, non-comment target line from a `.beads/redirect`
		file (`validateRedirect`, `cmd/bd/doctor/artifacts.go:350-361`).

		@param content Raw text of `.beads/redirect`.
		@return Trimmed target path string, or `""` if empty or comment-only.
	**/
	public static function parseRedirectTargetLine(content:String):String {
		final trimmedAll = goTrimSpace(content);
		for (rawLine in trimmedAll.split("\n")) {
			final line = goTrimSpace(rawLine);
			if (line != "" && !StringTools.startsWith(line, "#"))
				return line;
		}
		return "";
	}

	/**
		Reports whether a filename counts as a recognizable SQLite database inside
		a redirect target (`hasDatabaseOrMetadata`, `cmd/bd/doctor/artifacts.go:435-441`).

		@param baseName File basename inside the redirect target directory.
		@return `true` for non-backup `*.db` files other than `vc.db`.
	**/
	public static function isRecognizableDatabaseFileName(baseName:String):Bool {
		return StringTools.endsWith(baseName, ".db") && baseName.indexOf(".backup") < 0 && baseName != "vc.db";
	}

	/**
		Computes totals and builds an `ArtifactReport` from collected finding lists
		(`ScanForArtifacts`, `cmd/bd/doctor/artifacts.go:132-146`).

		@param sqliteArtifacts Detected SQLite artifacts.
		@param cruftBeadsDirs Detected cruft `.beads` directories.
		@param redirectIssues Detected invalid redirect files.
		@return Completed `ArtifactReport` with exact total and safe-delete counts.
	**/
	public static function buildArtifactReport(sqliteArtifacts:Array<ArtifactFinding>, cruftBeadsDirs:Array<ArtifactFinding>,
			redirectIssues:Array<ArtifactFinding>):ArtifactReport {
		final total = sqliteArtifacts.length + cruftBeadsDirs.length + redirectIssues.length;
		var safe = 0;
		for (list in [sqliteArtifacts, cruftBeadsDirs, redirectIssues]) {
			for (finding in list) {
				if (finding.safeDelete)
					safe++;
			}
		}
		return {
			sqliteArtifacts: sqliteArtifacts,
			cruftBeadsDirs: cruftBeadsDirs,
			redirectIssues: redirectIssues,
			totalCount: total,
			safeDeleteCount: safe
		};
	}

	/**
		Evaluates `conventions.lint` across all open issues using upstream's exact
		template rules (`runConventionsLint`, `cmd/bd/doctor_conventions.go:132-154`).

		@param openIssues Open issues read from storage.
		@return Advisory `DoctorCheck` (`status: "ok"` or `"warning"`).
	**/
	public static function evaluateConventionsLint(openIssues:Array<ConventionsLintInput>):DoctorCheck {
		var warningCount = 0;
		for (issue in openIssues) {
			final failure = lintIssue({
				issueType: IssueType.ofStored(issue.issueType),
				description: issue.description,
				acceptanceCriteria: issue.acceptanceCriteria
			});
			if (failure != null)
				warningCount++;
		}
		if (warningCount == 0) {
			return {
				name: "conventions.lint",
				status: STATUS_OK,
				message: 'all ${openIssues.length} open issues pass template checks',
				detail: "",
				fix: "",
				category: CATEGORY_CONVENTIONS
			};
		}
		return {
			name: "conventions.lint",
			status: STATUS_WARNING,
			message: '${warningCount} of ${openIssues.length} open issues missing recommended sections',
			detail: "",
			fix: "bd lint",
			category: CATEGORY_CONVENTIONS
		};
	}

	/**
		Evaluates `conventions.stale` from the count of issues inactive for 14+ days
		(`runConventionsStale`, `cmd/bd/doctor_conventions.go:180-195`).

		@param staleCount Number of stale open/in_progress issues returned by `GetStaleIssues`.
		@return Advisory `DoctorCheck` (`status: "ok"` or `"warning"`).
	**/
	public static function evaluateConventionsStale(staleCount:Int):DoctorCheck {
		if (staleCount == 0) {
			return {
				name: "conventions.stale",
				status: STATUS_OK,
				message: "no issues inactive for 14+ days",
				detail: "",
				fix: "",
				category: CATEGORY_CONVENTIONS
			};
		}
		return {
			name: "conventions.stale",
			status: STATUS_WARNING,
			message: '${staleCount} issues inactive for 14+ days',
			detail: "",
			fix: "bd stale",
			category: CATEGORY_CONVENTIONS
		};
	}

	/**
		Evaluates `conventions.orphans` from orphan detection output
		(`runConventionsOrphans`, `cmd/bd/doctor_conventions.go:199-226`).

		@param orphanCount Number of open/in_progress issues referenced in git commits.
		@param skippedNoHistory `true` when git history could not be read (e.g. unborn repo).
		@return Advisory `DoctorCheck` (`status: "ok"` or `"warning"`).
	**/
	public static function evaluateConventionsOrphans(orphanCount:Int, skippedNoHistory:Bool):DoctorCheck {
		if (skippedNoHistory) {
			return {
				name: "conventions.orphans",
				status: STATUS_OK,
				message: "orphan check skipped (no git history)",
				detail: "",
				fix: "",
				category: CATEGORY_CONVENTIONS
			};
		}
		if (orphanCount == 0) {
			return {
				name: "conventions.orphans",
				status: STATUS_OK,
				message: "no orphaned issues found",
				detail: "",
				fix: "",
				category: CATEGORY_CONVENTIONS
			};
		}
		return {
			name: "conventions.orphans",
			status: STATUS_WARNING,
			message: '${orphanCount} issues referenced in commits but still open',
			detail: "",
			fix: "bd orphans",
			category: CATEGORY_CONVENTIONS
		};
	}

	/**
		Matches `(<prefix>-[a-z0-9.]+)` references in `git log --oneline --all`
		output against open/in_progress issue candidates (`doctor.FindOrphanedIssues`,
		`cmd/bd/doctor/git.go:906-952`).

		@param candidates Open and in_progress issues from storage.
		@param prefix Effective issue prefix (e.g. `"bd"`).
		@param gitLog Raw stdout of `git log --oneline --all`.
		@return Unique matched orphaned issues with their most recent referencing commit.
	**/
	public static function matchOrphanCommits(candidates:Array<DoctorOrphanCandidate>, prefix:String, gitLog:String):Array<DoctorOrphanMatch> {
		if (candidates.length == 0 || prefix == "")
			return [];
		final byId = new Map<String, DoctorOrphanCandidate>();
		for (candidate in candidates)
			byId.set(candidate.id, candidate);
		final recorded = new Map<String, Bool>();
		final matches = new Array<DoctorOrphanMatch>();
		final reference = new EReg('\\(${EReg.escape(prefix)}-[a-z0-9.]+\\)', "");
		for (line in gitLog.split("\n")) {
			if (line == "")
				continue;
			final spaceIdx = line.indexOf(" ");
			final commitHash = spaceIdx >= 0 ? line.substr(0, spaceIdx) : line;
			final commitMsg = spaceIdx >= 0 ? line.substr(spaceIdx + 1) : "";
			var offset = 0;
			while (offset < line.length && reference.matchSub(line, offset)) {
				final pos = reference.matchedPos();
				final token = reference.matched(0);
				final issueId = token.substr(1, token.length - 2);
				final candidate = byId.get(issueId);
				if (candidate != null && !recorded.exists(issueId)) {
					recorded.set(issueId, true);
					matches.push({
						id: candidate.id,
						title: candidate.title,
						status: candidate.status,
						latestCommit: commitHash,
						latestCommitMessage: commitMsg
					});
				}
				offset = pos.pos + pos.len;
			}
		}
		return matches;
	}

	/**
		Computes `overall_ok` for `--check=conventions --json`
		(`cmd/bd/doctor_conventions.go:34-40`).

		@param checks Composite conventions checks.
		@return `true` iff every check has `status == "ok"`.
	**/
	public static function conventionsOverallOk(checks:Array<DoctorCheck>):Bool {
		for (c in checks) {
			if (c.status != STATUS_OK)
				return false;
		}
		return true;
	}

	/**
		Reports whether `title` starts with a test-pollution prefix
		(`^(test|benchmark|sample|tmp|temp|debug|dummy)[-_\s]`,
		`cmd/bd/detect_pollution.go:25-31`).

		@param title Issue title string.
		@return `true` when `title` starts with a test prefix.
	**/
	public static function isTestIssueTitle(title:String):Bool {
		return isPollutionTitle(title);
	}

	/**
		Reports whether `id` matches `^[a-z]+-\d+$` (`cmd/bd/detect_pollution.go:35`).

		@param id Issue ID string.
		@return `true` iff `id` consists of one or more ASCII lowercase letters, `'-'`, and one or more ASCII digits.
	**/
	public static function isSequentialIssueId(id:String):Bool {
		final dash = id.indexOf("-");
		if (dash <= 0 || dash >= id.length - 1)
			return false;
		for (i in 0...dash) {
			final c = id.charCodeAt(i);
			if (c == null || c < "a".code || c > "z".code)
				return false;
		}
		for (i in (dash + 1)...id.length) {
			final c = id.charCodeAt(i);
			if (c == null || c < "0".code || c > "9".code)
				return false;
		}
		return true;
	}

	/**
		Scores issues for test pollution identically to upstream's
		`detectTestPollution` (`cmd/bd/detect_pollution.go:33-97`).

		Signals and weights:
		- Test prefix (`^(test|benchmark|sample|tmp|temp|debug|dummy)[-_\s]`): `+0.7`
		- Sequential ID (`^[a-z]+-\d+$`) with description `< 20` UTF-8 bytes: `+0.4`
		- Empty/whitespace-only description: `+0.2`; else `< 20` UTF-8 bytes: `+0.1`
		- Burst creation (`>= 10` issues in the same Unix minute): `+0.3`
		- Generic test title substring (`"issue for testing"`, `"test issue"`, `"sample issue"`): `+0.5`
		- Threshold: `score >= 0.7`

		@param issues All issues loaded from storage.
		@return Flagged issues in input order with IEEE-754 scores and reasons.
	**/
	public static function detectTestPollution(issues:Array<PollutionIssueInput>):Array<PollutionResult> {
		final results = new Array<PollutionResult>();
		final countsByMinute = new Map<String, Int>();
		final minuteKeys = new Array<String>();
		for (issue in issues) {
			final key = createdAtMinuteKey(issue.createdAt);
			minuteKeys.push(key);
			final prev = countsByMinute.get(key);
			countsByMinute.set(key, prev == null ? 1 : prev + 1);
		}
		for (index in 0...issues.length) {
			final issue = issues[index];
			var score:Float = 0.0;
			final reasons = new Array<String>();
			final titleLower = issue.title.toLowerCase();
			final descBytes = Bytes.ofString(issue.description).length;

			if (isTestIssueTitle(issue.title)) {
				score += 0.7;
				reasons.push("Title starts with test prefix");
			}
			if (isSequentialIssueId(issue.id) && descBytes < 20) {
				score += 0.4;
				reasons.push("Sequential ID with minimal description");
			}
			if (goTrimSpace(issue.description).length == 0) {
				score += 0.2;
				reasons.push("No description");
			} else if (descBytes < 20) {
				score += 0.1;
				reasons.push("Very short description");
			}
			final bucketCount = countsByMinute.get(minuteKeys[index]);
			if (bucketCount != null && bucketCount >= 10) {
				score += 0.3;
				reasons.push('Created with ${bucketCount - 1} other issues in same minute');
			}
			if (titleLower.indexOf("issue for testing") >= 0
				|| titleLower.indexOf("test issue") >= 0
				|| titleLower.indexOf("sample issue") >= 0) {
				score += 0.5;
				reasons.push("Generic test title");
			}
			if (score >= POLLUTION_THRESHOLD) {
				results.push({
					id: issue.id,
					title: issue.title,
					createdAt: issue.createdAt,
					score: score,
					reasons: reasons
				});
			}
		}
		return results;
	}

	/**
		Splits pollution findings into high-confidence (`score >= 0.9`) and
		medium-confidence (`score < 0.9`) buckets (`cmd/bd/doctor_pollution.go:50-60`).

		@param results Flagged pollution findings.
		@return Partitioned high and medium lists preserving input order.
	**/
	public static function splitPollutionByConfidence(results:Array<PollutionResult>):PollutionConfidenceSplit {
		final high = new Array<PollutionResult>();
		final medium = new Array<PollutionResult>();
		for (entry in results) {
			if (entry.score >= POLLUTION_HIGH_THRESHOLD)
				high.push(entry);
			else
				medium.push(entry);
		}
		return {high: high, medium: medium};
	}

	/**
		Formats a float to 2 fixed decimal places matching Go's `fmt.Sprintf("%.2f", score)`.

		@param value Non-negative pollution score.
		@return Fixed two-decimal representation (e.g. `"0.90"`, `"1.10"`).
	**/
	public static function formatScoreTwoDecimals(value:Float):String {
		final scaled = Math.round(value * 100.0);
		final whole = Std.int(scaled / 100);
		final frac = scaled % 100;
		final fracStr = frac < 10 ? '0${frac}' : '${frac}';
		return '${whole}.${fracStr}';
	}

	/**
		Quotes a string identically to Go's `strconv.Quote` / `fmt.Sprintf("%q", s)`
		for printable UTF-8 text and ASCII control characters.

		@param value Raw string to quote.
		@return Double-quoted Go string literal.
	**/
	public static function goQuotePure(value:String):String {
		final out = new StringBuf();
		out.add('"');
		for (i in 0...value.length) {
			final code = value.charCodeAt(i);
			if (code == null)
				continue;
			switch code {
				case "\"".code:
					out.add('\\"');
				case "\\".code:
					out.add('\\\\');
				case 7:
					out.add('\\a');
				case 8:
					out.add('\\b');
				case 12:
					out.add('\\f');
				case 10:
					out.add('\\n');
				case 13:
					out.add('\\r');
				case 9:
					out.add('\\t');
				case 11:
					out.add('\\v');
				case _ if (code < 0x20 || code == 0x7f):
					out.add('\\x${StringTools.hex(code, 2).toLowerCase()}');
				case _:
					out.add(value.charAt(i));
			}
		}
		out.add('"');
		return out.toString();
	}

	/** Computes the Unix minute bucket key matching Go's `issue.CreatedAt.Unix() / 60`. */
	static function createdAtMinuteKey(createdAt:String):String {
		final millis = rfc3339Millis(createdAt);
		if (millis == null)
			return Std.string(GO_ZERO_TIME_MINUTE);
		final unixSeconds = Math.floor(millis / 1000.0);
		final minute = unixSeconds >= 0 ? Math.floor(unixSeconds / 60.0) : Math.ceil(unixSeconds / 60.0);
		return Std.string(minute);
	}

	/** Parses leading ASCII digits like `fmt.Sscanf(part, "%d", &n)` (returns `0` when none). */
	static function leadingDecimalInt(part:String):Int {
		final trimmed = goTrimSpace(part);
		if (trimmed == "")
			return 0;
		var i = 0;
		var sign = 1;
		if (trimmed.charCodeAt(0) == "-".code) {
			sign = -1;
			i = 1;
		} else if (trimmed.charCodeAt(0) == "+".code) {
			i = 1;
		}
		var hasDigit = false;
		var acc = 0;
		while (i < trimmed.length) {
			final c = trimmed.charCodeAt(i);
			if (c == null || c < "0".code || c > "9".code)
				break;
			hasDigit = true;
			acc = acc * 10 + (c - "0".code);
			i++;
		}
		return hasDigit ? sign * acc : 0;
	}

	/** Strict base-10 non-negative integer parser matching Go's `strconv.Atoi` + `n >= 0`. */
	static function parseStrictNonNegativeInt(raw:String):Null<Int> {
		if (raw == "")
			return null;
		var i = 0;
		if (raw.charCodeAt(0) == "+".code) {
			if (raw.length == 1)
				return null;
			i = 1;
		}
		var acc:Float = 0;
		while (i < raw.length) {
			final c = raw.charCodeAt(i);
			if (c == null || c < "0".code || c > "9".code)
				return null;
			acc = acc * 10 + (c - "0".code);
			if (acc > 2147483647.0)
				return null;
			i++;
		}
		return Std.int(acc);
	}
}
