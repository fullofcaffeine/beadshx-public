package beadshx.cli;

import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.InitRules.containsExactPattern;
import beadshx.store.CustomConfig.goTrimSpace;

/** Action classified for one candidate file during `bd doctor --check=artifacts --clean`. */
enum ArtifactCleanupAction {
	/** Safe to remove automatically, with upstream's parenthetical reason label. */
	ArtifactRemove(reason:String);

	/** Must not be auto-deleted; printed as skipped with an explanation for manual review. */
	ArtifactSkip(reason:String);

	/** Not a classic artifact candidate; leave untouched and unlogged. */
	ArtifactIgnore;
}

/** Parsed response to the per-fix interactive prompt `[y/n/a/q]` (`cmd/bd/doctor_fix.go:167-190`). */
enum InteractiveFixChoice {
	ChoiceApprove;
	ChoiceSkip;
	ChoiceApproveAll;
	ChoiceQuit;
	ChoiceUnrecognized;
}

/** Result of applying `doctor.suppress.<slug>` warning filters (`cmd/bd/doctor.go:971-1001`). */
typedef DoctorSuppressionOutcome = {
	final checks:Array<DoctorCheck>;
	final suppressedCount:Int;
	final overallOk:Bool;
}

/**
	Pure, target-neutral rules for `bd doctor` Slice 2 (`beadshx-m12-07`):
	dependency-aware fix ordering (`orderDoctorFixes`), classic artifact deletion
	safety (including `#4692` co-located `redirect` + `metadata.json` preservation
	and path-escape checks), non-TTY and interactive confirmation guards, `--dry-run`
	plan rendering, `--fix-child-parent` opt-in guard, `doctor.suppress.<slug>`
	warning filtering, stale lock age thresholds, and server database name rules.

	Why: isolating every destructive safety predicate, fix priority, and suppression
	decision from filesystem and SQL handles lets `--interp` tests verify every edge
	case deterministically before touching any workspace or database.
**/
final class DoctorFixRules {
	/** Default priority assigned to unlisted fixes (e.g. graph-mutating repairs). */
	public static inline final DEFAULT_FIX_PRIORITY = 1000;

	/** Explicit terminal priority pinning `Blocked State` after every graph-mutating fix (`bd-6dnrw.37`). */
	public static inline final BLOCKED_STATE_FIX_PRIORITY = 1001;

	/** Config key prefix for suppressing individual doctor warnings (`cmd/bd/doctor/suppress.go:13`). */
	public static inline final SUPPRESS_CONFIG_PREFIX = "doctor.suppress.";

	/** Stale age threshold in seconds for `dolt.bootstrap.lock` (5 minutes). */
	public static inline final BOOTSTRAP_LOCK_STALE_SECONDS = 300.0;

	/** Stale age threshold in seconds for `.sync.lock` (1 hour). */
	public static inline final SYNC_LOCK_STALE_SECONDS = 3600.0;

	/** Stale age threshold in seconds for `*.startlock` files (30 seconds). */
	public static inline final START_LOCK_STALE_SECONDS = 30.0;

	/**
		Exact early dependency-aware fix order matching `orderDoctorFixes`
		(`cmd/bd/doctor_fix.go:212-226`).
	**/
	public static final DOCTOR_FIX_ORDER:Array<String> = [
		"Gitignore",
		"Project Gitignore",
		"Metadata Config",
		"Lock Files",
		"Circuit Breaker",
		"Permissions",
		"Database Config",
		"Config Values",
		"Database Integrity",
		"Database",
		"Fresh Clone",
		"Schema Compatibility",
		"Project Identity"
	];

	/**
		Required patterns that must appear in `.beads/.gitignore`
		(`cmd/bd/doctor/gitignore.go:112-139`).
	**/
	public static final REQUIRED_BEADS_GITIGNORE_PATTERNS:Array<String> = [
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

	/**
		Required exclusion patterns in the project-root `.gitignore`
		(`cmd/bd/doctor/gitignore.go:97-106`).
	**/
	public static final REQUIRED_PROJECT_GITIGNORE_PATTERNS:Array<String> = [".dolt/", "*.db", ".beads-credential-key", ".beads/proxieddb/", "*.gate.lock*"];

	/**
		Database prefixes flagged as stale leftover test/worker databases by
		`bd doctor --server` (`cmd/bd/doctor/server.go:168-175`).
	**/
	public static final STALE_DATABASE_PREFIXES:Array<String> = ["testdb_", "doctest_", "doctortest_", "beads_pt", "beads_vr", "beads_t"];

	/**
		Returns the numeric apply-order priority for a doctor check name
		(`cmd/bd/doctor_fix.go:212-247`).

		Early infrastructure fixes (`Gitignore`..`Project Identity`) return `0..12`,
		unlisted checks (including graph-mutating repairs such as `Dependency Keys`,
		`Orphaned Dependencies`, `Child-Parent Dependencies`, and
		`Cross-Table Duplicates`) return `1000`, and `Blocked State` returns `1001`
		so it always runs last.

		@param checkName Human-readable check name (e.g. `"Gitignore"`, `"Blocked State"`).
		@return Deterministic integer priority (lower runs first).
	**/
	public static function fixPriority(checkName:String):Int {
		if (checkName == "Blocked State")
			return BLOCKED_STATE_FIX_PRIORITY;
		for (i in 0...DOCTOR_FIX_ORDER.length) {
			if (DOCTOR_FIX_ORDER[i] == checkName)
				return i;
		}
		return DEFAULT_FIX_PRIORITY;
	}

	/**
		Returns a new array containing `fixes` sorted stably by `fixPriority`
		matching `orderDoctorFixes` (`cmd/bd/doctor_fix.go:208-256`).

		Preserves the original relative order of checks sharing the same priority
		(such as unlisted graph-mutating fixes at priority `1000`) while guaranteeing
		that `"Blocked State"` (`1001`) always runs last regardless of check append
		order.

		@param fixes Unordered list of fixable doctor checks.
		@return Deterministically ordered copy ready for sequential repair.
	**/
	public static function orderDoctorFixes(fixes:Array<DoctorCheck>):Array<DoctorCheck> {
		final ordered = fixes.copy();
		// Stable insertion sort guarantees target-neutral stability across Haxe `--interp` and Go.
		for (i in 1...ordered.length) {
			final current = ordered[i];
			final currentPrio = fixPriority(current.name);
			var j = i - 1;
			while (j >= 0 && fixPriority(ordered[j].name) > currentPrio) {
				ordered[j + 1] = ordered[j];
				j--;
			}
			ordered[j + 1] = current;
		}
		return ordered;
	}

	/**
		Collects all checks eligible for `--fix` or `--dry-run`: warnings and errors
		with a non-empty `fix` suggestion (`cmd/bd/doctor_fix.go:21-26, 58-63`).

		@param checks Full list of diagnostic checks.
		@return Fixable checks in original check order.
	**/
	public static function collectFixableChecks(checks:Array<DoctorCheck>):Array<DoctorCheck> {
		final out = new Array<DoctorCheck>();
		for (check in checks) {
			if ((check.status == DoctorRules.STATUS_WARNING || check.status == DoctorRules.STATUS_ERROR) && check.fix != "")
				out.push(check);
		}
		return out;
	}

	/**
		Classifies a JSONL file inside a Dolt-native `.beads` directory for
		`--check=artifacts --clean` (`cleanJSONLArtifacts`,
		`cmd/bd/doctor/fix/artifacts.go:138-183`).

		Safety invariants:
		- `issues.jsonl.new`: safe to remove.
		- `interactions.jsonl`: safe to remove ONLY when `sizeBytes == 0`; non-empty
		  files are preserved and skipped.
		- `issues.jsonl`: NEVER deleted automatically; always skipped for manual review.

		@param name Entry basename inside `.beads/`.
		@param sizeBytes File size in bytes.
		@return Cleanup action (`ArtifactRemove`, `ArtifactSkip`, or `ArtifactIgnore`).
	**/
	public static function classifyJsonlArtifactAction(name:String, sizeBytes:Int):ArtifactCleanupAction {
		return switch name {
			case "issues.jsonl.new":
				ArtifactRemove("JSONL artifact");
			case "interactions.jsonl":
				sizeBytes == 0 ? ArtifactRemove("empty interactions log") : ArtifactSkip("not empty");
			case "issues.jsonl":
				ArtifactSkip("issues.jsonl in dolt-native dir");
			case _:
				ArtifactIgnore;
		};
	}

	/**
		Classifies a SQLite artifact inside `.beads/` for `--check=artifacts --clean`
		(`cleanSQLiteArtifacts`, `cmd/bd/doctor/fix/artifacts.go:186-233`).

		Safety invariants:
		- Directories are always ignored.
		- `beads.db-shm` and `beads.db-wal`: safe to remove.
		- `beads.backup-*.db`: safe to remove.
		- `beads.db`: NEVER deleted automatically; skipped for manual review.

		@param name Entry basename inside `.beads/`.
		@param isDir Whether the entry is a directory.
		@return Cleanup action (`ArtifactRemove`, `ArtifactSkip`, or `ArtifactIgnore`).
	**/
	public static function classifySqliteCleanAction(name:String, isDir:Bool):ArtifactCleanupAction {
		if (isDir)
			return ArtifactIgnore;
		if (name == "beads.db-shm" || name == "beads.db-wal")
			return ArtifactRemove("SQLite WAL/SHM");
		if (name == "beads.db")
			return ArtifactSkip("needs review");
		if (StringTools.startsWith(name, "beads.backup-") && StringTools.endsWith(name, ".db"))
			return ArtifactRemove("pre-migration backup");
		return ArtifactIgnore;
	}

	/**
		Reports whether an entry inside a redirect-expected `.beads` directory must
		be preserved during `--check=artifacts --clean` (`cleanCruftBeadsDirFiles`,
		`cmd/bd/doctor/fix/artifacts.go:244-267`).

		Preserves:
		- `redirect`
		- `.gitkeep`
		- `metadata.json` whenever a `redirect` file co-exists in the same directory
		  (`#4692`: co-located redirect + `metadata.json` is a supported server-mode
		  topology where `metadata.json` supplies `dolt_database`).

		@param name Entry basename inside the redirect-expected `.beads` directory.
		@param hasRedirect Whether a `redirect` file exists in the same `.beads` directory.
		@return `true` if the entry must never be deleted.
	**/
	public static function shouldPreserveCruftEntry(name:String, hasRedirect:Bool):Bool {
		if (name == "redirect" || name == ".gitkeep")
			return true;
		if (name == "metadata.json" && hasRedirect)
			return true;
		return false;
	}

	/**
		Reports whether a relative path returned by `filepath.Rel` escapes its base
		directory (`cmd/bd/doctor/fix/artifacts.go:272-275`, `common.go:120`).

		@param relPath Relative path string (with `/` or `\` separators).
		@return `true` if `relPath` is empty, `".."`, starts with `"../"` / `"..\\"`, or is absolute.
	**/
	public static function isRelativePathEscape(relPath:String):Bool {
		if (relPath == "")
			return true;
		final normalized = StringTools.replace(relPath, "\\", "/");
		if (normalized == ".." || StringTools.startsWith(normalized, "../"))
			return true;
		if (StringTools.startsWith(normalized, "/"))
			return true;
		return false;
	}

	/**
		Validates purely whether `entryName` joined beneath `baseDir` stays strictly
		inside `baseDir` without path traversal separators or dot-dot segments.

		@param entryName Direct child entry name from directory listing.
		@return `true` when `entryName` is a safe single path segment inside `baseDir`.
	**/
	public static function isSafeDirectChildName(entryName:String):Bool {
		if (entryName == "" || entryName == "." || entryName == "..")
			return false;
		if (entryName.indexOf("/") >= 0 || entryName.indexOf("\\") >= 0)
			return false;
		return true;
	}

	/**
		Reports whether a user confirmation response accepts a `[y/N]` clean prompt
		(`cmd/bd/doctor_artifacts.go:120`, `cmd/bd/doctor_pollution.go:117`).

		Because the default is No, only `"y"` (case-insensitive after trimming)
		confirms cleanup.

		@param response Raw line read from stdin.
		@return `true` iff trimmed lowercase `response == "y"`.
	**/
	public static function isConfirmCleanAccepted(response:String):Bool {
		return goTrimSpace(response).toLowerCase() == "y";
	}

	/**
		Reports whether a user confirmation response accepts a `(Y/n)` fix prompt
		(`cmd/bd/doctor_fix.go:101-102`, `cmd/bd/doctor_validate.go:176-177`).

		Default is Yes: empty input, `"y"`, and `"yes"` (case-insensitive) proceed.

		@param response Raw line read from stdin.
		@return `true` when fix execution should continue.
	**/
	public static function isConfirmFixAccepted(response:String):Bool {
		final trimmed = goTrimSpace(response).toLowerCase();
		return trimmed == "" || trimmed == "y" || trimmed == "yes";
	}

	/**
		Parses one response to the per-fix interactive prompt `[y/n/a/q]`
		(`cmd/bd/doctor_fix.go:167-190`).

		@param response Raw line read from stdin.
		@return Parsed `InteractiveFixChoice`.
	**/
	public static function parseInteractiveFixChoice(response:String):InteractiveFixChoice {
		return switch goTrimSpace(response).toLowerCase() {
			case "y" | "yes": ChoiceApprove;
			case "n" | "no" | "": ChoiceSkip;
			case "a" | "all": ChoiceApproveAll;
			case "q" | "quit": ChoiceQuit;
			case _: ChoiceUnrecognized;
		};
	}

	/**
		Renders upstream's non-TTY `--fix` refusal notice written to stderr when
		stdin is not a terminal and `--yes` was not passed
		(`cmd/bd/doctor_fix.go:88-89`, `cmd/bd/doctor_validate.go:160-161`).

		@param styles Active terminal styles.
		@param validateMode `true` when invoked from `bd doctor --check=validate --fix`.
		@return Exact multi-line stderr refusal text.
	**/
	public static function renderNonTtyFixRefusal(styles:TerminalStyles, validateMode:Bool = false):String {
		final cmdHint = validateMode ? "bd doctor --validate --yes" : "bd doctor --fix --yes";
		return '\n${styles.renderWarn("⚠")} Running in non-interactive mode\n'
			+ '  To auto-fix issues without prompting, use: ${styles.renderAccent(cmdHint)}\n\n';
	}

	/**
		Renders upstream's non-TTY `-i`/`--interactive` refusal notice written to
		stderr (`cmd/bd/doctor_fix.go:118-119`).

		@param styles Active terminal styles.
		@return Exact multi-line stderr refusal text.
	**/
	public static function renderNonTtyInteractiveRefusal(styles:TerminalStyles):String {
		return '\n${styles.renderWarn("⚠")} Interactive mode requires a terminal\n' + "  Use 'bd doctor --fix --yes' for non-interactive mode\n\n";
	}

	/**
		Renders the `--dry-run` fix preview plan matching `previewFixes`
		(`cmd/bd/doctor_fix.go:19-54`).

		@param checks Full list of diagnostic checks.
		@param styles Active terminal styles.
		@return Exact stdout preview text ending with `\n`.
	**/
	public static function renderDryRunPlan(checks:Array<DoctorCheck>, styles:TerminalStyles):String {
		final fixable = collectFixableChecks(checks);
		if (fixable.length == 0)
			return "\n✓ No fixable issues found (dry-run)\n";
		final out = new StringBuf();
		out.add("\n[DRY-RUN] The following issues would be fixed with --fix:\n\n");
		for (i in 0...fixable.length) {
			final issue = fixable[i];
			out.add('  ${i + 1}. ${issue.name}\n');
			if (issue.status == DoctorRules.STATUS_ERROR)
				out.add('     Status: ${styles.renderFail("ERROR")}\n');
			else
				out.add('     Status: ${styles.renderWarn("WARNING")}\n');
			out.add('     Issue:  ${issue.message}\n');
			if (issue.detail != "")
				out.add('     Detail: ${issue.detail}\n');
			out.add('     Fix:    ${issue.fix}\n\n');
		}
		out.add('[DRY-RUN] Would attempt to fix ${fixable.length} issue(s)\n');
		out.add("Run 'bd doctor --fix' to apply these fixes\n");
		return out.toString();
	}

	/**
		Enforces the opt-in `--fix-child-parent` guard (`cmd/bd/doctor_fix.go:338-343`).

		Returns `null` when `--fix-child-parent` is enabled, or upstream's exact
		skip line when the caller did not opt in.

		@param fixChildParent Value of `--fix-child-parent`.
		@return `null` if permitted, otherwise warning skip line ending with `\n`.
	**/
	public static function childParentOptInGuard(fixChildParent:Bool):Null<String> {
		if (fixChildParent)
			return null;
		return "  ⚠ Child→parent deps require explicit opt-in: bd doctor --fix --fix-child-parent\n";
	}

	/**
		Converts a human-readable doctor check name to its config suppression slug
		matching `doctor.CheckNameToSlug` (`cmd/bd/doctor/suppress.go:70-78`).

		Example: `"Git Hooks"` -> `"git-hooks"`, `"CLI Version"` -> `"cli-version"`.

		@param name Check name string.
		@return Lowercase hyphenated slug with collapsed dashes and trimmed edges.
	**/
	public static function checkNameToSlug(name:String):String {
		var slug = StringTools.replace(name.toLowerCase(), " ", "-");
		while (slug.indexOf("--") >= 0)
			slug = StringTools.replace(slug, "--", "-");
		var start = 0;
		var end = slug.length;
		while (start < end && slug.charCodeAt(start) == "-".code)
			start++;
		while (end > start && slug.charCodeAt(end - 1) == "-".code)
			end--;
		return slug.substr(start, end - start);
	}

	/**
		Extracts enabled `doctor.suppress.<slug>` slugs from raw database config
		entries (`getSuppressedChecksFromStore`, `cmd/bd/doctor/suppress.go:47-66`).

		Only keys starting with `"doctor.suppress."` whose case-insensitive value
		equals `"true"` and whose slug is non-empty are included.

		@param configEntries Map of database `config` key -> value.
		@return Set of suppressed check slugs.
	**/
	public static function extractSuppressedSlugs(configEntries:Map<String, String>):Map<String, Bool> {
		final suppressed = new Map<String, Bool>();
		for (key => value in configEntries) {
			if (StringTools.startsWith(key, SUPPRESS_CONFIG_PREFIX) && value.toLowerCase() == "true") {
				final slug = key.substr(SUPPRESS_CONFIG_PREFIX.length);
				if (slug != "")
					suppressed.set(slug, true);
			}
		}
		return suppressed;
	}

	/**
		Filters out suppressed warnings while preserving all errors and passing (`ok`)
		checks (`cmd/bd/doctor.go:971-1001`).

		When at least one warning is suppressed, recomputes `overallOk` to `true`
		unless any remaining check has `status == "error"`, matching upstream's
		conservative post-suppression recompute.

		@param checks Unfiltered diagnostic checks.
		@param suppressed Set of suppressed check slugs.
		@param initialOverallOk `overall_ok` computed prior to suppression.
		@return Filtered checks, suppressed count, and updated `overallOk`.
	**/
	public static function applySuppressedWarnings(checks:Array<DoctorCheck>, suppressed:Map<String, Bool>, initialOverallOk:Bool):DoctorSuppressionOutcome {
		var hasAnySuppressedKey = false;
		for (_ in suppressed.keys()) {
			hasAnySuppressedKey = true;
			break;
		}
		if (!hasAnySuppressedKey) {
			return {
				checks: checks.copy(),
				suppressedCount: 0,
				overallOk: initialOverallOk
			};
		}

		var suppressedCount = 0;
		final filtered = new Array<DoctorCheck>();
		for (check in checks) {
			final slug = checkNameToSlug(check.name);
			if (suppressed.exists(slug) && check.status == DoctorRules.STATUS_WARNING) {
				suppressedCount++;
				continue;
			}
			filtered.push(check);
		}
		if (suppressedCount == 0) {
			return {
				checks: checks.copy(),
				suppressedCount: 0,
				overallOk: initialOverallOk
			};
		}

		var recomputedOk = true;
		for (check in filtered) {
			if (check.status == DoctorRules.STATUS_ERROR) {
				recomputedOk = false;
				break;
			}
		}
		return {
			checks: filtered,
			suppressedCount: suppressedCount,
			overallOk: recomputedOk
		};
	}

	/**
		Lists required patterns missing from `.beads/.gitignore`
		(`missingGitignorePatterns`, `cmd/bd/doctor/gitignore.go:240-248`).

		@param content Existing `.beads/.gitignore` contents.
		@return Missing pattern strings in upstream order.
	**/
	public static function missingBeadsGitignorePatterns(content:String):Array<String> {
		final missing = new Array<String>();
		for (pattern in REQUIRED_BEADS_GITIGNORE_PATTERNS) {
			if (!containsExactPattern(content, pattern))
				missing.push(pattern);
		}
		return missing;
	}

	/**
		Lists required exclusion patterns missing from project-root `.gitignore`
		(`CheckProjectGitignore`, `cmd/bd/doctor/gitignore.go:737-742`).

		@param content Existing project-root `.gitignore` (or `.git/info/exclude`) contents.
		@return Missing pattern strings in upstream order.
	**/
	public static function missingProjectGitignorePatterns(content:String):Array<String> {
		final missing = new Array<String>();
		for (pattern in REQUIRED_PROJECT_GITIGNORE_PATTERNS) {
			if (!containsExactPattern(content, pattern))
				missing.push(pattern);
		}
		return missing;
	}

	/**
		Reports whether a lock file directly inside `.beads/` exceeds its stale-age
		threshold (`cmd/bd/doctor/locks.go:13-81`, `fix/locks.go:25-75`).

		Never matches Dolt-internal files (such as `noms/LOCK`) or unrecognized names.

		@param lockName Basename of the lock file directly under `.beads/`.
		@param ageSeconds Elapsed wall-clock seconds since the file's mtime.
		@return `true` when the lock file is stale and safe to remove.
	**/
	public static function isStaleLockAgeSeconds(lockName:String, ageSeconds:Float):Bool {
		if (lockName == "dolt.bootstrap.lock")
			return ageSeconds > BOOTSTRAP_LOCK_STALE_SECONDS;
		if (lockName == ".sync.lock")
			return ageSeconds > SYNC_LOCK_STALE_SECONDS;
		if (StringTools.endsWith(lockName, ".startlock"))
			return ageSeconds > START_LOCK_STALE_SECONDS;
		return false;
	}

	/**
		Validates a Dolt SQL database identifier (`isValidIdentifier`,
		`cmd/bd/doctor/server.go:477-490`): non-empty, ASCII alphanumeric or `_`,
		and does not start with a digit.

		@param name Candidate database name.
		@return `true` when `name` is a valid unquoted SQL identifier.
	**/
	public static function isValidSqlIdentifier(name:String):Bool {
		if (name.length == 0)
			return false;
		for (i in 0...name.length) {
			final c = name.charCodeAt(i);
			if (c == null)
				return false;
			if (i == 0 && c >= "0".code && c <= "9".code)
				return false;
			final ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code;
			if (!ok)
				return false;
		}
		return true;
	}

	/**
		Reports whether `name` is a functional legacy hyphenated database name
		(`cmd/bd/doctor/server.go:383`): contains `'-'` and becomes a valid SQL
		identifier when hyphens are replaced with underscores.

		@param name Candidate database name.
		@return `true` for legacy hyphenated database names.
	**/
	public static function isHyphenatedLegacyDbName(name:String):Bool {
		return name.indexOf("-") >= 0 && isValidSqlIdentifier(StringTools.replace(name, "-", "_"));
	}

	/**
		Reports whether a Dolt server database name matches a leftover test or
		ephemeral worker database prefix (`checkStaleDatabases`,
		`cmd/bd/doctor/server.go:168-218`).

		@param dbName Database name returned by `SHOW DATABASES`.
		@return `true` when `dbName` should be flagged as stale.
	**/
	public static function isStaleDatabaseName(dbName:String):Bool {
		if (dbName == "information_schema" || dbName == "mysql")
			return false;
		for (prefix in STALE_DATABASE_PREFIXES) {
			if (StringTools.startsWith(dbName, prefix))
				return true;
		}
		return false;
	}
}
