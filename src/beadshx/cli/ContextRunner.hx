package beadshx.cli;

import beadshx.cli.ContextView.ContextInfoData;
import beadshx.cli.ContextView.applyContextBackendIdentity;
import beadshx.config.ConfigProbes;
import beadshx.config.DirectoryConfigValue;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.config.WorkspaceEnvironment;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.ProxiedServerRules.PROXIED_ROOT_PATH_ENV;
import beadshx.store.ProxiedServerRules.PROXIED_SIDECAR_FILE;
import beadshx.store.ProxiedServerRules.decodeProxiedClientInfo;
import beadshx.store.ProxiedServerRules.resolveSidecarPath;
import beadshx.store.ServerOpen;
import beadshx.store.ServerOpenRules;
import beadshx.store.StoreResult;
import beadshx.workspace.BeadsDirSearch;
import beadshx.workspace.GitContext;
import beadshx.workspace.GoWorkspace;
import beadshx.workspace.RedirectLookups;
import beadshx.workspace.RedirectSource;
import beadshx.workspace.WorkspaceConfigFile.ConfigFileRead;
import beadshx.workspace.WorkspaceConfigFile.doltProxiedServerMode;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;
import beadshx.workspace.WorkspaceConfigFile.readConfigFile;

/** Resolution outcome for `bd context` (`cmd/bd/context_cmd.go:78-112`). */
enum ContextResolveOutcome {
	/** Resolved complete context snapshot without opening any database. */
	ContextResolved(info:ContextInfoData);

	/** `beads.GetRepoContext()` failed (`--json` writes `{"error": ...}` to stdout + exit 1). */
	ContextRepoError(message:String);

	/** `applyContextBackend()` failed (plain `HandleError` to stderr + exit 1). */
	ContextBackendError(message:String);
}

private typedef WorkDirGitInfo = {
	final commonDir:String;
	final repoRoot:String;
	final mainRepoRoot:String;
	final isWorktree:Bool;
}

private enum WorkDirGitResult {
	WorkDirGitOk(info:WorkDirGitInfo);
	WorkDirGitErr(message:String);
}

/**
	Confined `@:goNative` runner for `bd context` (`cmd/bd/context_cmd.go`,
	`internal/beads/context.go`).

	Why: assembles the effective repository, backend, server/proxied-dir, data-dir,
	and sync-remote snapshot strictly from git, filesystem metadata, and config
	files without ever opening a database or rewriting legacy `config.json`.
**/
@:goNative
final class ContextRunner {
	/**
		Resolves the complete `ContextInfoData` snapshot for `bd context`.

		@param directory Optional `-C` / `--directory` flag value.
		@param databasePath Optional `--db` / `BEADS_DB` / `BD_DB` path.
		@param bdVersion Current `bd` version string (`InfoChanges.currentVersion`).
		@return Resolved snapshot or categorized error matching upstream's error routes.
	**/
	public static function resolveContext(directory:String, databasePath:String, bdVersion:String):ContextResolveOutcome {
		final workDir = effectiveWorkDir(directory);
		final beadsDir = resolveContextBeadsDir(directory, databasePath, workDir);
		if (beadsDir == "")
			return ContextRepoError("cannot resolve repo context: no .beads directory found");

		// SEC-003 safe boundary check (`internal/beads/context.go:112-114`).
		if (!RedirectLookups.isPathInSafeBoundary(beadsDir))
			return ContextRepoError('cannot resolve repo context: BEADS_DIR points to unsafe location: ${beadsDir}');

		final redirectStatus = PrimeRunner.redirectInfo(directory);
		final gitRes = inspectWorkDirGit(workDir);
		var isExternal = redirectStatus.isRedirected;
		if (!isExternal) {
			switch gitRes {
				case WorkDirGitOk(gitInfo):
					final beadsCommon = gitCommonDirForPath(beadsDir);
					if (beadsCommon != null && gitInfo.commonDir != beadsCommon)
						isExternal = true;
				case WorkDirGitErr(_):
			}
		}

		final repoRoot = if (isExternal) {
			repoRootForBeadsDir(beadsDir);
		} else {
			switch gitRes {
				case WorkDirGitOk(gitInfo):
					gitInfo.mainRepoRoot;
				case WorkDirGitErr(errMsg):
					return ContextRepoError('cannot resolve repo context: cannot determine repository root: ${errMsg}');
			};
		};

		final cwdRepoRoot = switch gitRes {
			case WorkDirGitOk(gitInfo): gitInfo.repoRoot;
			case WorkDirGitErr(_): "";
		};
		final isWorktree = switch gitRes {
			case WorkDirGitOk(gitInfo): gitInfo.isWorktree;
			case WorkDirGitErr(_): false;
		};

		final role = isExternal ? "contributor" : readGitBeadsRole(repoRoot);

		// Strict read-only LoadForDiscovery (`configfile.LoadForDiscovery`): never rewrites config.json.
		final fields:Map<String, String> = switch readConfigFile(beadsDir) {
			case ConfigFileFields(decoded): decoded;
			case ConfigFileAbsent | ConfigFileUnreadable: new Map<String, String>();
		};
		final config = LayeredConfig.forWorkspace(beadsDir);

		final rawBackend = resolveBackendName(fields);
		final rawDoltMode = resolveDoltMode(fields, config);
		final rawDatabase = resolveDoltDatabase(fields);
		final identity = applyContextBackendIdentity(rawBackend, rawDoltMode, rawDatabase);

		final projectId = mapField(fields, "project_id");
		var serverHost = "";
		var serverPort = 0;
		if (doltServerMode(fields, config)) {
			serverHost = ServerOpenRules.resolveServerHost(environmentValue("BEADS_DOLT_SERVER_HOST"), mapField(fields, "dolt_server_host"),
				config.getString("dolt.host"));
			serverPort = ServerOpen.resolveDefaultPort(beadsDir, fields, config, []).port;
		}

		var proxiedDir = "";
		if (doltProxiedServerMode(fields)) {
			switch resolveProxiedServerRootPath(beadsDir, fields, config) {
				case Failure(message):
					return ContextBackendError('resolve proxied server root: ${message}');
				case Success(path):
					proxiedDir = path;
			}
		}

		final envDataDir = environmentValue("BEADS_DOLT_DATA_DIR");
		final dataDir = envDataDir != "" ? envDataDir : mapField(fields, "dolt_data_dir");

		var syncRemote = DirectoryConfigValue.read(beadsDir, "sync.remote");
		if (syncRemote == "")
			syncRemote = DirectoryConfigValue.read(beadsDir, "sync.git-remote");

		return ContextResolved({
			beadsDir: beadsDir,
			repoRoot: repoRoot,
			cwdRepoRoot: cwdRepoRoot,
			isRedirected: isExternal,
			isWorktree: isWorktree,
			backend: identity.backend,
			doltMode: identity.doltMode,
			serverHost: serverHost,
			serverPort: serverPort,
			proxiedDir: proxiedDir,
			database: identity.database,
			dataDir: dataDir,
			projectId: projectId,
			syncRemote: syncRemote,
			syncGitRemote: syncRemote,
			role: role,
			bdVersion: bdVersion
		});
	}

	/** Resolves `.beads` matching `selectedNoDBBeadsDir` + `prepareSelectedNoDBContext` + `FindBeadsDir`. */
	static function resolveContextBeadsDir(directory:String, databasePath:String, workDir:String):String {
		final trimmedDir = goTrimSpace(directory);
		if (databasePath != "" || environmentValue("BEADS_DB") != "" || environmentValue("BD_DB") != "") {
			final selected = WorkspaceEnvironment.noStoreBeadsDir(new GoWorkspace(), {directory: directory, databasePath: databasePath});
			if (selected != "") {
				final followed = RedirectSource.followRedirect(RedirectSource.reusedCanonicalBeadsDir(selected));
				if (RedirectSource.isDirectory(followed) && RedirectSource.hasBeadsProjectFiles(followed))
					return followed;
			}
		}
		if (trimmedDir != "") {
			final envBeadsDir = environmentValue("BEADS_DIR");
			if (envBeadsDir != "") {
				final followed = RedirectSource.followRedirect(RedirectSource.reusedCanonicalBeadsDir(envBeadsDir));
				if (RedirectSource.isDirectory(followed) && RedirectSource.hasBeadsProjectFiles(followed))
					return followed;
			}
			return BeadsDirSearch.findBeadsDirFrom(workDir);
		}
		return BeadsDirSearch.findBeadsDir();
	}

	/** Upstream `configfile.Config.GetBackend` (`internal/configfile/configfile.go:297-312`). */
	static function resolveBackendName(fields:Map<String, String>):String {
		return switch mapField(fields, "backend") {
			case "postgres": "postgres";
			case "mysql": "mysql";
			case "sqlite": "sqlite";
			case _: "dolt";
		};
	}

	/** Upstream `configfile.Config.GetDoltMode` (`internal/configfile/configfile.go:471-479`). */
	static function resolveDoltMode(fields:Map<String, String>, config:LayeredConfig):String {
		final explicit = mapField(fields, "dolt_mode");
		if (explicit == "")
			return config.hostImpliesServerMode("", mapField(fields, "dolt_server_host")) ? "server" : "embedded";
		return explicit;
	}

	/** Upstream `configfile.Config.GetDoltDatabase` (`internal/configfile/configfile.go:560-568`). */
	static function resolveDoltDatabase(fields:Map<String, String>):String {
		final envDb = environmentValue("BEADS_DOLT_SERVER_DATABASE");
		if (envDb != "")
			return envDb;
		final configured = mapField(fields, "dolt_database");
		return configured != "" ? configured : ServerOpenRules.DEFAULT_DATABASE;
	}

	/**
		Side-effect-free port of `doltserver.ResolveProxiedServerRootPath`:
		`BEADS_PROXIED_SERVER_ROOT_PATH` > sidecar `root_path` > side-effect-free Dolt dir path.
	**/
	static function resolveProxiedServerRootPath(beadsDir:String, fields:Map<String, String>, config:LayeredConfig):StoreResult<String> {
		final envRoot = environmentValue(PROXIED_ROOT_PATH_ENV);
		if (envRoot != "")
			return Success(resolveSidecarPath(beadsDir, envRoot, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));

		final sidecarPath = FilepathPkg.join(beadsDir, PROXIED_SIDECAR_FILE);
		final read = OsPkg.readFile(sidecarPath);
		if (read.value2 == null) {
			switch decodeProxiedClientInfo(BytesPkg.newBuffer(read.value1).stringValue()) {
				case Failure(message):
					return Failure('parsing ${PROXIED_SIDECAR_FILE}: ${message}');
				case Success(info):
					if (info.rootPath != "")
						return Success(resolveSidecarPath(beadsDir, info.rootPath, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));
			}
		} else if (!OsPkg.isNotExist(read.value2)) {
			return Failure('reading ${PROXIED_SIDECAR_FILE}: ${read.value2.text()}');
		}

		if (config.sharedServerMode()) {
			final overrideDir = environmentValue("BEADS_SHARED_SERVER_DIR");
			if (overrideDir != "")
				return Success(FilepathPkg.join(overrideDir, "dolt"));
			final home = OsPkg.userHomeDir();
			if (home.value2 == null && home.value1 != "")
				return Success(FilepathPkg.join(home.value1, ".beads", "shared-server", "dolt"));
		}
		final envDataDir = environmentValue("BEADS_DOLT_DATA_DIR");
		if (envDataDir != "")
			return Success(resolveSidecarPath(beadsDir, envDataDir, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));
		return Success(ConfigProbes.doltDirectory(beadsDir, fields));
	}

	/** Runs `git rev-parse --git-dir --git-common-dir --show-toplevel` in `workDir` (`internal/git/gitdir.go:30-79`). */
	static function inspectWorkDirGit(workDir:String):WorkDirGitResult {
		final cmd = ExecPkg.command("git", "rev-parse", "--git-dir", "--git-common-dir", "--show-toplevel");
		if (workDir != "")
			cmd.dir = workDir;
		final res = cmd.output();
		if (res.value2 != null)
			return WorkDirGitErr('not a git repository: ${res.value2.message}');
		final lines = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()).split("\n");
		if (lines.length < 3)
			return WorkDirGitErr('unexpected git rev-parse output: got ${lines.length} lines, expected 3');

		final gitDirRaw = goTrimSpace(lines[0]);
		final commonDirRaw = goTrimSpace(lines[1]);
		final repoRootRaw = goTrimSpace(lines[2]);

		final absCommon = resolvePathAgainst(workDir, commonDirRaw);
		final absGitDir = resolvePathAgainst(workDir, gitDirRaw);
		final isWorktree = absGitDir != absCommon;

		var root = repoRootRaw;
		final resolved = FilepathPkg.evalSymlinks(root);
		if (resolved.value2 == null)
			root = resolved.value1;
		final canonical = GitContext.canonicalizeCase(root);
		if (canonical != "")
			root = canonical;

		var mainRoot = isWorktree ? FilepathPkg.dir(absCommon) : root;
		if (isWorktree) {
			final resolvedMain = FilepathPkg.evalSymlinks(mainRoot);
			if (resolvedMain.value2 == null)
				mainRoot = resolvedMain.value1;
			final canonicalMain = GitContext.canonicalizeCase(mainRoot);
			if (canonicalMain != "")
				mainRoot = canonicalMain;
		}

		return WorkDirGitOk({
			commonDir: absCommon,
			repoRoot: root,
			mainRepoRoot: mainRoot,
			isWorktree: isWorktree
		});
	}

	/** Upstream `getGitCommonDirForPath` (`internal/beads/context.go:173-195`). */
	static function gitCommonDirForPath(path:String):Null<String> {
		final cmd = ExecPkg.command("git", "-C", path, "rev-parse", "--git-common-dir");
		final res = cmd.output();
		if (res.value2 != null)
			return null;
		var result = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
		if (!FilepathPkg.isAbs(result)) {
			final abs = FilepathPkg.abs(path);
			if (abs.value2 != null)
				return null;
			result = FilepathPkg.join(abs.value1, result);
		}
		result = FilepathPkg.clean(result);
		final resolved = FilepathPkg.evalSymlinks(result);
		if (resolved.value2 == null)
			result = resolved.value1;
		return result;
	}

	/** Upstream `repoRootForBeadsDir` (`internal/beads/context.go:199-215`). */
	static function repoRootForBeadsDir(beadsDir:String):String {
		final cmd = ExecPkg.command("git", "-C", beadsDir, "rev-parse", "--show-toplevel");
		final res = cmd.output();
		if (res.value2 == null) {
			final out = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
			if (out != "")
				return out;
		}
		return FilepathPkg.dir(beadsDir);
	}

	/**
		Reads `beads.role` from `repoRoot` matching `RepoContext.GitOutput`
		(`internal/beads/context.go:236-253, 570-581`).
	**/
	static function readGitBeadsRole(repoRoot:String):String {
		if (repoRoot == "")
			return "";
		final cmd = ExecPkg.command("git", "-c", "core.hooksPath=", "config", "--get", "beads.role");
		cmd.dir = repoRoot;
		final gitDir = FilepathPkg.join(repoRoot, ".git");
		final baseEnv = OsPkg.environ();
		final env = [for (i in 0...baseEnv.length) baseEnv[i]];
		env.push("GIT_TEMPLATE_DIR=");
		env.push('GIT_DIR=${gitDir}');
		env.push('GIT_WORK_TREE=${repoRoot}');
		cmd.env = go.NativeStringSlice.fromArray(env);
		final res = cmd.output();
		if (res.value2 != null)
			return "";
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
	}

	static function resolvePathAgainst(baseDir:String, raw:String):String {
		if (FilepathPkg.isAbs(raw))
			return FilepathPkg.clean(raw);
		if (baseDir != "")
			return FilepathPkg.clean(FilepathPkg.join(baseDir, raw));
		final abs = FilepathPkg.abs(raw);
		return abs.value2 == null ? abs.value1 : FilepathPkg.clean(raw);
	}

	static function effectiveWorkDir(directory:String):String {
		final trimmed = goTrimSpace(directory);
		if (trimmed != "") {
			final abs = FilepathPkg.abs(trimmed);
			return abs.value2 == null ? abs.value1 : trimmed;
		}
		final wd = OsPkg.getwd();
		return wd.value2 == null ? wd.value1 : "";
	}

	static function mapField(fields:Map<String, String>, key:String):String {
		final value = fields.get(key);
		return value == null ? "" : value;
	}
}
