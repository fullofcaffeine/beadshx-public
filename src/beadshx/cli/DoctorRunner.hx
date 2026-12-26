package beadshx.cli;

import beadshx.cli.DoctorRules.ArtifactFinding;
import beadshx.cli.DoctorRules.ArtifactReport;
import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.git.GitRepositoryHistory;
import beadshx.git.GoGitHistory;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
import beadshx.workspace.BeadsDirSearch;
import beadshx.workspace.LegacyUpgradeGuard;
import beadshx.workspace.RedirectSource;
import beadshx.workspace.WorkspaceConfigFile.doltBackend;
import beadshx.workspace.WorkspaceConfigFile.doltProxiedServerMode;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;
import beadshx.workspace.WorkspaceConfigFile.readConfigFile;

/** Outcome of `validateDoctorWorkspaceBackend` (`cmd/bd/doctor.go:215-219, 365-375`). */
enum DoctorWorkspaceCheck {
	/** Workspace metadata is absent or valid Dolt; doctor may continue. */
	WorkspaceValid;

	/** Historical SQLite or legacy Dolt layout: doctor prints warning to stdout and exits 0. */
	WorkspaceLegacyUpgrade(message:String);

	/** Corrupt metadata or removed/unknown backend: doctor prints `Error: ...` to stderr and exits 1. */
	WorkspaceError(message:String);
}

/** Resolved storage mode flags governing `bd doctor` embedded-mode gating. */
typedef DoctorStorageMode = {
	final proxiedServer:Bool;
	final embeddedMode:Bool;
}

/**
	Confined `@:goNative` probes for `bd doctor` Slice 1 (`beadshx-m12-07`):
	target path resolution, repo `.beads` discovery, read-only legacy/backend
	validation, orchestrator root detection, quick git hook reading, recursive
	classic-artifact scanning, and git history opening for orphan checks.

	Why: keeps all direct `os`, `path/filepath`, and `os/exec` calls inside one
	small `@:goNative` boundary while `DoctorRules.hx` and `DoctorView.hx` remain
	pure and fully testable under Haxe `--interp`.
**/
@:goNative
final class DoctorRunner {
	/** Reads a process environment variable (`os.Getenv`). */
	public static function envValue(name:String):String {
		return OsPkg.getenv(name);
	}

	/**
		Resolves `bd doctor`'s target absolute path matching `cmd/bd/doctor.go:202-214`.

		Precedence:
		1. Explicit `[path]` positional argument when non-empty.
		2. `-C`/`--directory` target's resolved `.beads` parent directory (mirroring
		   `applyChangeDirSelection` setting `BEADS_DIR`).
		3. `BEADS_DIR` environment variable's parent directory.
		4. Current working directory `"."`.

		@param pathArg First positional argument passed to `bd doctor`, or `""`.
		@param directory Global `-C`/`--directory` flag value, or `""`.
		@return Absolute cleaned target path, or failure if `filepath.Abs` fails.
	**/
	public static function resolveTargetPath(pathArg:String, directory:String):StoreResult<String> {
		var checkPath:String;
		if (pathArg != "") {
			checkPath = pathArg;
		} else if (goTrimSpace(directory) != "") {
			final dirBeads = findDirectBeadsDir(directory);
			checkPath = dirBeads != "" ? FilepathPkg.dir(dirBeads) : directory;
		} else {
			final envBeads = OsPkg.getenv("BEADS_DIR");
			checkPath = envBeads != "" ? FilepathPkg.dir(envBeads) : ".";
		}
		final absRes = FilepathPkg.abs(checkPath);
		if (absRes.value2 != null)
			return Failure('failed to resolve path: ${absRes.value2.message}');
		return Success(absRes.value1);
	}

	/**
		Resolves the effective `.beads` directory for a repository path without
		walking up from CWD (`beads.ResolveBeadsDirForRepo`,
		`internal/beads/beads.go:1040-1077`).

		@param repoPath Target repository directory.
		@return Effective `.beads` path after following any valid redirect.
	**/
	public static function resolveBeadsDirForRepo(repoPath:String):String {
		final canonical = RedirectSource.canonicalizePath(repoPath);
		final localBeadsDir = FilepathPkg.join(canonical, ".beads");
		if (RedirectSource.isDirectory(localBeadsDir))
			return RedirectSource.followRedirect(localBeadsDir);

		final fallback = BeadsDirSearch.worktreeFallbackBeadsDirForRepository(canonical);
		if (fallback != "")
			return RedirectSource.followRedirect(fallback);

		return RedirectSource.followRedirect(localBeadsDir);
	}

	/**
		Finds the active `.beads` directory for direct-mode lazy store checks
		(`ensureDirectMode` / `beads.FindBeadsDir`), honoring `-C`/`--directory`.

		@param directory Global `-C`/`--directory` flag value, or `""`.
		@return Active `.beads` path, or `""` when no workspace is found.
	**/
	public static function findDirectBeadsDir(directory:String):String {
		final trimmed = goTrimSpace(directory);
		if (trimmed != "") {
			final absRes = FilepathPkg.abs(trimmed);
			return BeadsDirSearch.findBeadsDirFrom(absRes.value2 == null ? absRes.value1 : trimmed);
		}
		return BeadsDirSearch.findBeadsDir();
	}

	/**
		Validates workspace metadata and legacy layouts read-only before any check
		runs (`validateDoctorWorkspaceBackend`, `cmd/bd/doctor.go:365-375`).

		Never opens or modifies any database or rewrites `config.json`.

		@param absPath Absolute target path resolved for `bd doctor`.
		@return `WorkspaceValid`, `WorkspaceLegacyUpgrade`, or `WorkspaceError`.
	**/
	public static function validateWorkspaceBackend(absPath:String):DoctorWorkspaceCheck {
		final beadsDir = resolveBeadsDirForRepo(absPath);
		if (beadsDir == "")
			return WorkspaceValid;

		final fields:Null<Map<String, String>> = switch readMetadataFields(beadsDir) {
			case MetadataAbsent:
				null;
			case MetadataFields(decoded):
				decoded;
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				if (legacy == null)
					return WorkspaceError("loading config: failed to decode legacy config.json");
				legacy;
			case MetadataFieldsUndecodable(error):
				return WorkspaceError('loading config: ${error}');
			case MetadataFieldsUnsupported:
				return WorkspaceError("loading config: unsupported metadata.json");
		};

		final refusal = LegacyUpgradeGuard.refusal(beadsDir, fields, () -> LayeredConfig.forWorkspace(beadsDir).sharedServerMode());
		if (refusal != null) {
			return DoctorRules.isLegacyUpgradeRefusalMessage(refusal) ? WorkspaceLegacyUpgrade(refusal) : WorkspaceError(refusal);
		}
		return WorkspaceValid;
	}

	/**
		Detects whether `bd doctor` is running in proxied-server, server, or
		embedded mode (`loadServerModeFromBeadsDir` + `isEmbeddedMode`,
		`cmd/bd/main.go:460-486`, `cmd/bd/store_factory.go:21-38`).

		@param directory Global `-C`/`--directory` flag value, or `""`.
		@param databasePath Global `--db` flag or `BEADS_DB` path, or `""`.
		@return Storage mode flags (`proxiedServer` and `embeddedMode`).
	**/
	public static function detectStorageMode(directory:String, databasePath:String):DoctorStorageMode {
		var beadsDir = findDirectBeadsDir(directory);
		if (beadsDir == "" && databasePath != "") {
			final parent = FilepathPkg.dir(databasePath);
			final candidate = FilepathPkg.base(parent) == ".beads" ? parent : FilepathPkg.join(parent, ".beads");
			if (RedirectSource.isDirectory(candidate))
				beadsDir = candidate;
		}
		final config = beadsDir != "" ? LayeredConfig.forWorkspace(beadsDir) : LayeredConfig.atStartup();
		final fields = beadsDir != "" ? switch readConfigFile(beadsDir) {
			case ConfigFileFields(decoded): decoded;
			case ConfigFileAbsent | ConfigFileUnreadable: new Map<String, String>();
		} : new Map<String, String>();
		final proxied = beadsDir != "" && doltProxiedServerMode(fields);
		final server = !proxied && (doltServerMode(fields, config) || config.sharedServerMode());
		return {
			proxiedServer: proxied,
			embeddedMode: !proxied && !server};
	}

	/**
		Reports whether `absPath` is a multi-project orchestrator workspace root
		containing both `.beads/routes.jsonl` and `mayor/town.json`
		(`isOrchestratorRoot`, `cmd/bd/doctor_gastown_guard.go:17-33`).

		@param absPath Absolute target path.
		@return `true` when both orchestrator root markers exist.
	**/
	public static function isOrchestratorRoot(absPath:String):Bool {
		if (absPath == "")
			return false;
		if (OsPkg.stat(FilepathPkg.join(absPath, ".beads", "routes.jsonl")).value2 != null)
			return false;
		if (OsPkg.stat(FilepathPkg.join(absPath, "mayor", "town.json")).value2 != null)
			return false;
		return true;
	}

	/** Reports whether the target path's resolved `.beads` directory exists (`cmd/bd/doctor_health.go:24`). */
	public static function hasBeadsDirForRepo(absPath:String):Bool {
		final beadsDir = resolveBeadsDirForRepo(absPath);
		final stat = OsPkg.stat(beadsDir);
		return stat.value2 == null;
	}

	/**
		Runs `doctor.CheckHooksQuick` against the active git hooks directory
		(`cmd/bd/doctor/quick.go:15-74`).

		@param directory Optional `-C`/`--directory` target.
		@param cliVersion Current CLI version string (e.g. `"1.2.1"`).
		@return Outdated-hooks summary message, or `""` when healthy or outside git.
	**/
	public static function checkHooksQuick(directory:String, cliVersion:String):String {
		final hooksDir = GitHooksRunner.resolveHooksDir(directory);
		if (hooksDir == null)
			return "";
		if (OsPkg.stat(hooksDir).value2 != null)
			return "";
		final contents = new Map<String, String>();
		for (hookName in DoctorRules.QUICK_HOOK_NAMES) {
			final read = OsPkg.readFile(FilepathPkg.join(hooksDir, hookName));
			if (read.value2 == null)
				contents.set(hookName, BytesPkg.newBuffer(read.value1).stringValue());
		}
		return DoctorRules.checkHooksQuickFromContents(contents, cliVersion);
	}

	/**
		Recursively scans `rootPath` for classic beads artifacts in read-only mode
		(`doctor.ScanForArtifacts`, `cmd/bd/doctor/artifacts.go:97-147`).

		Skips `node_modules`, `vendor`, `__pycache__`, and `.git` internals (while
		scanning `.git/beads-worktrees`), and does not descend inside `.beads/` dirs.

		@param rootPath Absolute root path to scan.
		@return Completed `ArtifactReport` (matching upstream's tolerant walk semantics).
	**/
	public static function scanForArtifacts(rootPath:String):StoreResult<ArtifactReport> {
		final sqliteArtifacts = new Array<ArtifactFinding>();
		final cruftBeadsDirs = new Array<ArtifactFinding>();
		final redirectIssues = new Array<ArtifactFinding>();

		final rootStat = OsPkg.lstat(rootPath);
		final rootInfo = rootStat.value1;
		if (rootStat.value2 == null && rootInfo != null) {
			walkForArtifacts(rootPath, rootInfo.isDir(), sqliteArtifacts, cruftBeadsDirs, redirectIssues);
		}
		return Success(DoctorRules.buildArtifactReport(sqliteArtifacts, cruftBeadsDirs, redirectIssues));
	}

	/** Opens a bounded git history reader at `repoPath` for `conventions.orphans`, or `null` outside git. */
	public static function openGitHistoryForPath(repoPath:String):Null<GitRepositoryHistory> {
		return new GoGitHistory().openRepository(repoPath);
	}

	/**
		Reports whether `beadsDir` contains an existing Dolt database directory
		(honoring `dolt_data_dir` in `metadata.json`), matching `fix.hasDoltDir`
		(`cmd/bd/doctor/fix/artifacts.go:94-97`).

		@param beadsDir Resolved `.beads` directory path.
		@return `true` when the configured Dolt directory exists on disk.
	**/
	public static function hasDoltDir(beadsDir:String):Bool {
		final doltDir = switch readMetadataFields(beadsDir) {
			case MetadataFields(fields): ConfigProbes.doltDirectory(beadsDir, fields);
			case _: FilepathPkg.join(beadsDir, "dolt");
		};
		return isExistingDir(doltDir);
	}

	/**
		Reports whether the workspace at `absPath` is configured in stealth
		(`no-git-ops`) mode (`isStealthRepo`, `cmd/bd/doctor_fix.go:278`).

		@param absPath Absolute target workspace path.
		@return `true` when `no-git-ops` is enabled in workspace config.
	**/
	public static function isStealthRepo(absPath:String):Bool {
		final beadsDir = resolveBeadsDirForRepo(absPath);
		if (!isExistingDir(beadsDir))
			return false;
		return LayeredConfig.forWorkspace(beadsDir).getBool("no-git-ops");
	}

	/**
		Returns the current UTC timestamp formatted in RFC 3339 for `--json` and
		`--output` diagnostic reports (`cmd/bd/doctor.go:308`).

		@return UTC RFC 3339 timestamp string.
	**/
	public static function nowUtcRfc3339():String {
		return TimePkg.now().utc().format("2006-01-02T15:04:05Z07:00");
	}

	/**
		Returns the normalized host OS label for `platform.os_arch` in `--json`
		and `--output` diagnostics (`cmd/bd/doctor/perf.go:29`).

		@return Platform string such as `"darwin"` / `"linux"` / `"windows"`.
	**/
	public static function platformOsArch():String {
		return switch Sys.systemName() {
			case "Mac": "darwin";
			case "Linux": "linux";
			case "Windows": "windows";
			case other: other.toLowerCase();
		};
	}

	/**
		Resolves the target file path for `.beads/pollution-backup.jsonl`,
		honoring `-C`/`--directory` when supplied.

		@param directory Global `-C`/`--directory` flag value, or `""`.
		@return Path to write `pollution-backup.jsonl`.
	**/
	public static function resolvePollutionBackupPath(directory:String):String {
		final trimmed = goTrimSpace(directory);
		return trimmed != "" ? FilepathPkg.join(trimmed, ".beads", "pollution-backup.jsonl") : ".beads/pollution-backup.jsonl";
	}

	/** Recursive directory walker matching `filepath.Walk` in `ScanForArtifacts`. */
	static function walkForArtifacts(path:String, isDir:Bool, sqliteArtifacts:Array<ArtifactFinding>, cruftBeadsDirs:Array<ArtifactFinding>,
			redirectIssues:Array<ArtifactFinding>):Void {
		if (!isDir)
			return;
		final base = FilepathPkg.base(path);
		if (base == ".git") {
			scanGitWorktreeArtifacts(path, sqliteArtifacts, cruftBeadsDirs, redirectIssues);
			return;
		}
		if (base == "node_modules" || base == "vendor" || base == "__pycache__")
			return;
		if (base == ".beads") {
			scanBeadsDir(path, sqliteArtifacts, cruftBeadsDirs, redirectIssues);
			return;
		}
		final readRes = OsPkg.readDir(path);
		if (readRes.value2 != null)
			return;
		final entries = readRes.value1;
		for (i in 0...entries.length) {
			final entry = entries[i];
			final childPath = FilepathPkg.join(path, entry.name());
			walkForArtifacts(childPath, entry.isDir(), sqliteArtifacts, cruftBeadsDirs, redirectIssues);
		}
	}

	/** Scans `.git/beads-worktrees` for `.beads` directories (`cmd/bd/doctor/artifacts.go:152-169`). */
	static function scanGitWorktreeArtifacts(gitDir:String, sqliteArtifacts:Array<ArtifactFinding>, cruftBeadsDirs:Array<ArtifactFinding>,
			redirectIssues:Array<ArtifactFinding>):Void {
		final worktreesDir = FilepathPkg.join(gitDir, "beads-worktrees");
		final stat = OsPkg.stat(worktreesDir);
		final info = stat.value1;
		if (stat.value2 != null || info == null || !info.isDir())
			return;
		walkWorktreesForBeads(worktreesDir, sqliteArtifacts, cruftBeadsDirs, redirectIssues);
	}

	static function walkWorktreesForBeads(dir:String, sqliteArtifacts:Array<ArtifactFinding>, cruftBeadsDirs:Array<ArtifactFinding>,
			redirectIssues:Array<ArtifactFinding>):Void {
		if (FilepathPkg.base(dir) == ".beads") {
			scanBeadsDir(dir, sqliteArtifacts, cruftBeadsDirs, redirectIssues);
			return;
		}
		final readRes = OsPkg.readDir(dir);
		if (readRes.value2 != null)
			return;
		final entries = readRes.value1;
		for (i in 0...entries.length) {
			final entry = entries[i];
			if (!entry.isDir())
				continue;
			walkWorktreesForBeads(FilepathPkg.join(dir, entry.name()), sqliteArtifacts, cruftBeadsDirs, redirectIssues);
		}
	}

	/** Inspects a single `.beads` directory for SQLite, cruft, and redirect artifacts. */
	static function scanBeadsDir(beadsDir:String, sqliteArtifacts:Array<ArtifactFinding>, cruftBeadsDirs:Array<ArtifactFinding>,
			redirectIssues:Array<ArtifactFinding>):Void {
		final parent = FilepathPkg.dir(beadsDir);
		final parentName = FilepathPkg.base(parent);
		final grandparent = FilepathPkg.dir(parent);
		final grandparentName = FilepathPkg.base(grandparent);
		final hasRigSibling = isExistingDir(FilepathPkg.join(parent, "mayor")) || isExistingDir(FilepathPkg.join(parent, "polecats"));
		final hasCanonicalMayorRig = hasRigSibling && OsPkg.stat(FilepathPkg.join(parent, "mayor", "rig", ".beads")).value2 == null;
		final redirectExpected = DoctorRules.isRedirectExpectedLocation(parentName, grandparentName, hasRigSibling, hasCanonicalMayorRig);
		final hasRedirect = OsPkg.stat(FilepathPkg.join(beadsDir, "redirect")).value2 == null;

		if (isDoltBackend(beadsDir))
			scanSqliteArtifacts(beadsDir, sqliteArtifacts);
		if (redirectExpected)
			scanCruftBeadsDir(beadsDir, cruftBeadsDirs);
		if (hasRedirect)
			validateRedirect(beadsDir, redirectIssues);
	}

	/** Mirrors `doctor.IsDoltBackend(beadsDir)` (`cmd/bd/doctor/dolt.go:114`). */
	static function isDoltBackend(beadsDir:String):Bool {
		return switch readConfigFile(beadsDir) {
			case ConfigFileFields(fields): doltBackend(fields);
			case ConfigFileAbsent | ConfigFileUnreadable: true;
		};
	}

	static function scanSqliteArtifacts(beadsDir:String, out:Array<ArtifactFinding>):Void {
		final readRes = OsPkg.readDir(beadsDir);
		if (readRes.value2 != null)
			return;
		final entries = readRes.value1;
		for (i in 0...entries.length) {
			final entry = entries[i];
			final name = entry.name();
			final finding = DoctorRules.classifySqliteArtifact(FilepathPkg.join(beadsDir, name), name, entry.isDir());
			if (finding != null)
				out.push(finding);
		}
	}

	static function scanCruftBeadsDir(beadsDir:String, out:Array<ArtifactFinding>):Void {
		final readRes = OsPkg.readDir(beadsDir);
		if (readRes.value2 != null)
			return;
		final entries = readRes.value1;
		final names = [for (i in 0...entries.length) entries[i].name()];
		final finding = DoctorRules.classifyCruftBeadsEntries(beadsDir, names);
		if (finding != null)
			out.push(finding);
	}

	static function validateRedirect(beadsDir:String, out:Array<ArtifactFinding>):Void {
		final redirectPath = FilepathPkg.join(beadsDir, "redirect");
		final read = OsPkg.readFile(redirectPath);
		if (read.value2 != null) {
			out.push({
				path: redirectPath,
				type: "redirect",
				description: "redirect file unreadable",
				safeDelete: false
			});
			return;
		}
		final target = DoctorRules.parseRedirectTargetLine(BytesPkg.newBuffer(read.value1).stringValue());
		if (target == "") {
			out.push({
				path: redirectPath,
				type: "redirect",
				description: "redirect file is empty",
				safeDelete: false
			});
			return;
		}
		final resolvedTarget = FilepathPkg.isAbs(target) ? target : FilepathPkg.join(FilepathPkg.dir(beadsDir), target);
		final stat = OsPkg.stat(resolvedTarget);
		final info = stat.value1;
		if (stat.value2 != null || info == null) {
			out.push({
				path: redirectPath,
				type: "redirect",
				description: 'redirect target does not exist: ${target}',
				safeDelete: false
			});
			return;
		}
		if (!info.isDir()) {
			out.push({
				path: redirectPath,
				type: "redirect",
				description: 'redirect target is not a directory: ${target}',
				safeDelete: false
			});
			return;
		}
		if (!hasDatabaseOrMetadata(resolvedTarget)) {
			out.push({
				path: redirectPath,
				type: "redirect",
				description: 'redirect target has no database or metadata.json (ignored by bd): ${target}',
				safeDelete: false
			});
		}
	}

	static function hasDatabaseOrMetadata(dir:String):Bool {
		if (OsPkg.stat(FilepathPkg.join(dir, "metadata.json")).value2 == null)
			return true;
		if (isExistingDir(FilepathPkg.join(dir, "dolt")))
			return true;
		if (isExistingDir(FilepathPkg.join(dir, "embeddeddolt")))
			return true;
		return RedirectSource.hasDatabaseFile(dir);
	}

	static function isExistingDir(path:String):Bool {
		final stat = OsPkg.stat(path);
		final info = stat.value1;
		return stat.value2 == null && info != null && info.isDir();
	}
}
