package beadshx.store;

import beadshx.config.ConfigShow.WorkspaceMetadataFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.remote.DoltRemoteRules;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.remote.DoltRemoteRules.RepoStateParseResult;
import beadshx.remote.DoltRemoteRules.ResetDataClassifyResult;
import beadshx.remote.DoltRemoteRules.ResetDataDirProbe;
import beadshx.remote.SyncLoopRules;
import beadshx.remote.SyncLoopRules.SyncState;
import beadshx.store.AtomicFileWriter.AtomicWriteOutcome;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.workspace.BeadsDirSearch;
import haxe.Int64;

/**
	Metadata values resolved for `bd dolt show` and `bd dolt status` without
	opening a Dolt SQL store (`cmd/bd/dolt.go:1904-2003, 1065-1118`).
**/
typedef DoltWorkspaceMetadata = {
	final backend:String;
	final database:String;
	final doltMode:String;
	final host:String;
	final port:Int;
	final user:String;
	final tls:Bool;
	final proxiedServer:Bool;
}

/**
	Confined `@:goNative` OS, filesystem, git, and network helpers for `bd dolt`
	commands (`cmd/bd/dolt.go`, `cmd/bd/dolt_remote_guard.go`,
	`cmd/bd/sync_remote.go`, `internal/config/yaml_config.go`).

	Why: isolates filesystem probes (`.dolt/repo_state.json`, `.beads/config.yaml`,
	`dolt-server.port`), git subprocess calls (`git remote get-url origin`,
	`git rev-parse --git-dir`, committing `.beads/config.yaml`), and TCP server
	probes from pure rules in `DoltRemoteRules.hx` and pure views in `DoltView.hx`.
**/
@:goNative
final class DoltRemoteRuntime {
	/** Mode `0o644` for `.beads/config.yaml` writes. */
	static inline final CONFIG_YAML_MODE = 420;

	/**
		Resolves the active `.beads` directory for no-DB `bd dolt` commands,
		honoring `-C` (`directoryFlag`) and `BEADS_DIR` (`selectedDoltBeadsDir`,
		`cmd/bd/dolt.go:1828-1841`).
	**/
	public static function resolveDoltBeadsDir(directoryFlag:String):String {
		final trimmed = goTrimSpace(directoryFlag);
		if (trimmed != "") {
			final abs = FilepathPkg.abs(trimmed);
			return BeadsDirSearch.findBeadsDirFrom(abs.value2 == null ? abs.value1 : trimmed);
		}
		return BeadsDirSearch.findBeadsDir();
	}

	/**
		Reads `<beadsDir>/metadata.json` for `bd dolt show` and `bd dolt status`.
	**/
	public static function loadWorkspaceMetadata(beadsDir:String):StoreResult<DoltWorkspaceMetadata> {
		return switch readMetadataFields(beadsDir) {
			case MetadataAbsent:
				Success(defaultMetadata());
			case MetadataFieldsUndecodable(error):
				Failure('loading config: ${error}');
			case MetadataFieldsUnsupported:
				Failure("loading config: unsupported metadata.json structure");
			case MetadataFieldsLegacyOnly:
				Success(defaultMetadata());
			case MetadataFields(fields):
				final rawBackend = fieldOr(fields, "backend", "");
				final backend = rawBackend == "" ? "dolt" : rawBackend;
				final rawDb = fieldOr(fields, "dolt_database", "");
				final database = rawDb == "" ? "beads" : rawDb;
				final rawMode = fieldOr(fields, "dolt_mode", "");
				final doltMode = rawMode == "" ? "embedded" : rawMode;
				final rawHost = fieldOr(fields, "dolt_server_host", "");
				final host = rawHost == "" ? "127.0.0.1" : rawHost;
				final portVal = Std.parseInt(fieldOr(fields, "dolt_server_port", "0"));
				final port = portVal != null && portVal > 0 ? portVal : 0;
				final rawUser = fieldOr(fields, "dolt_server_user", "");
				final user = rawUser == "" ? "root" : rawUser;
				final tls = fieldOr(fields, "dolt_server_tls", "false") == "true";
				final proxied = doltMode == "proxied-server";
				Success({
					backend: backend,
					database: database,
					doltMode: doltMode,
					host: host,
					port: port,
					user: user,
					tls: tls,
					proxiedServer: proxied
				});
		};
	}

	/**
		Reads persisted Dolt remotes from `<dir>/.dolt/repo_state.json`
		(`doltutil.PersistedRemotes`, GH#2118 / GH#4619).
	**/
	public static function readPersistedRemotes(dir:String):StoreResult<Array<RemoteEntry>> {
		final statePath = FilepathPkg.join(dir, ".dolt", "repo_state.json");
		final read = OsPkg.readFile(statePath);
		final readErr = read.value2;
		if (readErr != null) {
			if (OsPkg.isNotExist(readErr))
				return Success([]);
			return Failure(readErr.text());
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		return switch DoltRemoteRules.parseRepoStateRemotesJson(raw) {
			case RepoStateParsed(remotes): Success(remotes);
			case RepoStateParseError(message): Failure(message);
		};
	}

	/**
		Reports whether any persisted Dolt remote exists on disk in the active
		mode's `.dolt/repo_state.json` (GH#2118 cold-start guard).
	**/
	public static function hasPersistedRemote(beadsDir:String, databaseName:String, embedded:Bool):Bool {
		final remotes = persistedRemotesForMode(beadsDir, databaseName, embedded, null);
		return remotes.length > 0;
	}

	/**
		Resolves persisted remotes for `bd dolt show` or `ensureDoltRemote`
		cold-start recovery (`resolveDoltShowRemotes`, `cmd/bd/dolt.go:1857-1902`).

		Probes ONLY the active mode's candidate directories (`embeddeddolt` +
		`embeddeddolt/<db>` in embedded mode; `dolt` + `dolt/<db>` in server mode);
		the first existing `.dolt/repo_state.json` is authoritative even when its
		remotes list is empty. Corrupt/unreadable files emit a warning via
		`warnStderr` instead of silently returning none.
	**/
	public static function persistedRemotesForMode(beadsDir:String, databaseName:String, embedded:Bool, warnStderr:Null<String->Void>):Array<RemoteEntry> {
		if (beadsDir == "")
			return [];
		final baseDir = FilepathPkg.join(beadsDir, embedded ? "embeddeddolt" : "dolt");
		final candidates = [baseDir];
		if (databaseName != "")
			candidates.push(FilepathPkg.join(baseDir, databaseName));

		for (dir in candidates) {
			final statePath = FilepathPkg.join(dir, ".dolt", "repo_state.json");
			final st = OsPkg.stat(statePath);
			if (st.value2 != null)
				continue;
			return switch readPersistedRemotes(dir) {
				case Success(remotes):
					remotes;
				case Failure(err):
					if (warnStderr != null)
						warnStderr('could not read remotes from ${statePath}: ${err}');
					[];
			};
		}
		return [];
	}

	/**
		Reads the git `origin` remote URL for the active repository via
		`git remote get-url origin`, returning `null` if unavailable or unset
		(`gitOriginGetURL`, `cmd/bd/dolt_remote_guard.go`).
	**/
	public static function gitOriginGetUrl(workDir:String):Null<String> {
		final ctxRes = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final cmd = ExecPkg.commandContext(ctxRes.context, "git", "remote", "get-url", "origin");
		if (goTrimSpace(workDir) != "")
			cmd.dir = goTrimSpace(workDir);
		final out = cmd.output();
		ctxRes.cancel();
		if (out.value2 != null)
			return null;
		final url = goTrimSpace(BytesPkg.newBuffer(out.value1).stringValue());
		return url == "" ? null : url;
	}

	/**
		Reports whether `workDir` (or CWD when empty) is inside a git repository
		(`isGitRepo`, `cmd/bd/dolt.go:1644,1758`).
	**/
	public static function isGitRepo(workDir:String):Bool {
		final ctxRes = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final cmd = ExecPkg.commandContext(ctxRes.context, "git", "rev-parse", "--git-dir");
		if (goTrimSpace(workDir) != "")
			cmd.dir = goTrimSpace(workDir);
		final out = cmd.output();
		ctxRes.cancel();
		return out.value2 == null;
	}

	/**
		Writes or updates `key: value` in `<beadsDir>/config.yaml` atomically
		(`config.SetYamlConfigInDir`, `internal/config/yaml_config.go`).
		Returns `null` on success or an error message on failure.
	**/
	public static function setYamlConfigInDir(beadsDir:String, key:String, value:String):Null<String> {
		final configPath = FilepathPkg.join(beadsDir, "config.yaml");
		var content = "";
		final read = OsPkg.readFile(configPath);
		if (read.value2 == null) {
			content = BytesPkg.newBuffer(read.value1).stringValue();
		} else if (!OsPkg.isNotExist(read.value2)) {
			return 'read config.yaml: ${read.value2.text()}';
		}
		final updated = DoltRemoteRules.updateYamlKeyPure(content, key, value);
		return writeFileAtomic(configPath, updated);
	}

	/**
		Comments out `key` in `<beadsDir>/config.yaml` atomically
		(`config.UnsetYamlConfig`, `internal/config/yaml_config.go`).
		Returns `null` on success or an error message on failure.
	**/
	public static function unsetYamlConfigInDir(beadsDir:String, key:String):Null<String> {
		final configPath = FilepathPkg.join(beadsDir, "config.yaml");
		final read = OsPkg.readFile(configPath);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return null;
			return 'read config.yaml: ${read.value2.text()}';
		}
		final content = BytesPkg.newBuffer(read.value1).stringValue();
		final updated = DoltRemoteRules.commentOutYamlKeyPure(content, key);
		return writeFileAtomic(configPath, updated);
	}

	/**
		Best-effort stages and commits `<beadsDir>/config.yaml` in git when it is
		not gitignored (`commitBeadsConfig`, `cmd/bd/sync_remote.go`).
	**/
	public static function commitBeadsConfig(beadsDir:String, workDir:String, message:String):Void {
		final repoDir = goTrimSpace(workDir) != "" ? goTrimSpace(workDir) : FilepathPkg.dir(beadsDir);
		final configPath = FilepathPkg.join(beadsDir, "config.yaml");

		// Skip if config.yaml is gitignored so we never force-add ignored files.
		final ignCtx = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final ignCmd = ExecPkg.commandContext(ignCtx.context, "git", "check-ignore", "-q", configPath);
		ignCmd.dir = repoDir;
		final ignErr = ignCmd.runNative();
		ignCtx.cancel();
		if (ignErr == null)
			return;

		final addCtx = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final addCmd = ExecPkg.commandContext(addCtx.context, "git", "add", configPath);
		addCmd.dir = repoDir;
		final addErr = addCmd.runNative();
		addCtx.cancel();
		if (addErr != null)
			return;

		final commitCtx = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("10s").value1);
		final commitCmd = ExecPkg.commandContext(commitCtx.context, "git", "commit", "-m", message, "--", configPath);
		commitCmd.dir = repoDir;
		commitCmd.runNative();
		commitCtx.cancel();
	}

	/** Reports whether `path` exists on disk and is a directory. */
	public static function isDirectory(path:String):Bool {
		final st = OsPkg.stat(path);
		return st.value2 == null && st.value1 != null && st.value1.isDir();
	}

	/**
		Performs a bounded TCP dial check against `host:port` for read-only
		`bd dolt show` server reachability diagnostics.
	**/
	public static function probeServerTcp(host:String, port:Int):Bool {
		if (host == "" || port <= 0)
			return false;
		final addr = NetPkg.joinHostPort(host, Std.string(port));
		final timeout = TimePkg.parseDuration("3s").value1;
		final dialed = NetPkg.dialTimeout("tcp", addr, timeout);
		if (dialed.value2 != null || dialed.value1 == null)
			return false;
		dialed.value1.close();
		return true;
	}

	/**
		Resolves the effective Dolt server port following `doltserver.DefaultConfig`
		precedence (env `BEADS_DOLT_SERVER_PORT` > `.beads/dolt-server.port` >
		`config.yaml` `dolt.port` > deprecated `metadata.json` `dolt_server_port`).
	**/
	public static function resolveServerPort(beadsDir:String, metaPort:Int, yamlPort:String):Int {
		final envPort = goTrimSpace(OsPkg.getenv("BEADS_DOLT_SERVER_PORT"));
		if (envPort != "") {
			final parsed = Std.parseInt(envPort);
			if (parsed != null && parsed > 0)
				return parsed;
		}
		final portFile = FilepathPkg.join(beadsDir, "dolt-server.port");
		final read = OsPkg.readFile(portFile);
		if (read.value2 == null) {
			final parsed = Std.parseInt(goTrimSpace(BytesPkg.newBuffer(read.value1).stringValue()));
			if (parsed != null && parsed > 0)
				return parsed;
		}
		if (goTrimSpace(yamlPort) != "") {
			final parsed = Std.parseInt(goTrimSpace(yamlPort));
			if (parsed != null && parsed > 0)
				return parsed;
		}
		if (metaPort > 0)
			return metaPort;
		return 0;
	}

	/** Returns the process environment variable value or `null` when unset. */
	public static function envValue(name:String):Null<String> {
		return Sys.getEnv(name);
	}

	/** Joins path segments using Go's OS-native separator (`filepath.Join`). */
	public static function joinPath(base:String, child:String):String {
		return FilepathPkg.join(base, child);
	}

	static inline final MAX_SYNC_STATE_BYTES = 1024 * 1024;

	static function isSymlinkPath(path:String):Bool {
		final st = OsPkg.lstat(FilepathPkg.clean(path));
		if (st.value2 != null)
			return !OsPkg.isNotExist(st.value2);
		return st.value1 != null && st.value1.mode().isSymlink();
	}

	/**
		Reads `<beadsDir>/sync-state.json`, degrading missing, symlinked,
		non-regular, oversized, or corrupt files to an empty `SyncState` so the
		cross-tick detector never fails a sync (`loadSyncState`,
		`cmd/bd/sync.go:1170-1180`).
	**/
	public static function loadSyncState(beadsDir:String):SyncState {
		if (beadsDir == "" || isSymlinkPath(beadsDir))
			return SyncLoopRules.emptySyncState();
		final statePath = FilepathPkg.join(beadsDir, SyncLoopRules.SYNC_STATE_FILE);
		final lstat = OsPkg.lstat(statePath);
		if (lstat.value2 != null || lstat.value1 == null)
			return SyncLoopRules.emptySyncState();
		final mode = lstat.value1.mode();
		if (mode.isSymlink() || !mode.isRegular())
			return SyncLoopRules.emptySyncState();
		final size = Int64.parseString(StrconvPkg.formatInt(lstat.value1.size(), 10));
		if (Int64.compare(size, Int64.ofInt(0)) < 0 || Int64.compare(size, Int64.ofInt(MAX_SYNC_STATE_BYTES)) > 0)
			return SyncLoopRules.emptySyncState();
		final read = OsPkg.readFile(statePath);
		if (read.value2 != null)
			return SyncLoopRules.emptySyncState();
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		return SyncLoopRules.decodeSyncStateJson(raw);
	}

	/**
		Atomically persists `<beadsDir>/sync-state.json` (mode `0600`) when armed,
		or removes the scratch file when cleared (`saveSyncState`,
		`cmd/bd/sync.go:1182-1200`). Best-effort: I/O failures never fail a sync.
		Refuses symbolic links.
	**/
	public static function saveSyncState(beadsDir:String, state:Null<SyncState>):Void {
		if (beadsDir == "" || isSymlinkPath(beadsDir))
			return;
		final statePath = FilepathPkg.join(beadsDir, SyncLoopRules.SYNC_STATE_FILE);
		if (isSymlinkPath(statePath))
			return;
		if (state == null || state.dirtyGraphFingerprint == "") {
			OsPkg.remove(statePath);
			return;
		}
		final encoded = SyncLoopRules.encodeSyncStateJson(state);
		AtomicFileWriter.writeString(statePath, encoded, SyncLoopRules.SYNC_STATE_FILE_MODE);
	}

	/** Returns the current UTC wall-clock timestamp formatted as RFC3339Nano. */
	public static function nowRfc3339Utc():String {
		return TimePkg.now().utc().format("2006-01-02T15:04:05.999999999Z07:00");
	}

	/**
		Classifies a remote URL for `bd dolt remote reset-data` by inspecting
		local `file://` or bare absolute paths on disk (`classifyResetDataRemote`,
		`cmd/bd/dolt_remote_reset_data.go:57-82`).
	**/
	public static function classifyResetDataRemote(url:String):ResetDataClassifyResult {
		return DoltRemoteRules.classifyResetDataRemotePure(url, probeResetDataDir);
	}

	/**
		Lists whichever Dolt data-plane refs (`refs/dolt/data`,
		`refs/heads/__dolt_remote_info__`) currently exist on `gitUrl`
		(`lsRemoteDoltDataRefs`, `cmd/bd/dolt_remote_reset_data.go:120-136`).
	**/
	public static function lsRemoteDoltDataRefs(gitUrl:String):StoreResult<Array<String>> {
		final ctxRes = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("60s").value1);
		final cmd = ExecPkg.commandContext(ctxRes.context, "git", "ls-remote", gitUrl, DoltRemoteRules.GIT_DOLT_DATA_REF, DoltRemoteRules.GIT_DOLT_INFO_REF);
		final res = cmd.combinedOutput();
		ctxRes.cancel();
		final outStr = BytesPkg.newBuffer(res.value1).stringValue();
		if (res.value2 != null)
			return Failure('git ls-remote ${gitUrl} failed: ${goTrimSpace(outStr)}: ${res.value2.message}');
		return Success(DoltRemoteRules.parseLsRemoteRefsOutput(outStr));
	}

	/**
		Deletes the specified Dolt data-plane refs on `gitUrl` with git client-side
		hooks disabled via `GIT_CONFIG_PARAMETERS='core.hooksPath='`
		(`deleteGitDoltDataRefs`, `cmd/bd/dolt_remote_reset_data.go:142-154`).
	**/
	public static function deleteGitDoltDataRefs(gitUrl:String, refs:Array<String>):StoreResult<Bool> {
		final args = ["push", gitUrl];
		for (ref in refs)
			args.push(":" + ref);
		final cmd = ExecPkg.commandContext(ContextPkg.background(), "git", ...args);
		cmd.env = envWithNoGitHooks();
		final res = cmd.combinedOutput();
		final outStr = BytesPkg.newBuffer(res.value1).stringValue();
		if (res.value2 != null)
			return Failure('git push (delete ${refs.join(", ")}) failed: ${goTrimSpace(outStr)}: ${res.value2.message}');
		return Success(true);
	}

	/**
		Removes all child entries inside a native Dolt file-store directory while
		preserving the directory itself so the follow-up force-push rebuilds it
		(`clearDoltFileStore`, `cmd/bd/dolt_remote_reset_data.go:175-186`).
	**/
	public static function clearDoltFileStore(dir:String):StoreResult<Bool> {
		final dirLstat = OsPkg.lstat(FilepathPkg.clean(dir));
		if (dirLstat.value2 != null)
			return Failure('reading remote store ${dir}: ${dirLstat.value2.text()}');
		if (dirLstat.value1 == null || dirLstat.value1.mode().isSymlink() || !dirLstat.value1.isDir())
			return Failure('refusing to clear non-directory or symlinked remote store ${dir}');
		final read = OsPkg.readDir(dir);
		if (read.value2 != null)
			return Failure('reading remote store ${dir}: ${read.value2.text()}');
		final entries = read.value1;
		for (i in 0...entries.length) {
			final entryPath = FilepathPkg.join(dir, entries[i].name());
			final entryLstat = OsPkg.lstat(entryPath);
			final remErr = if (entryLstat.value2 == null
				&& entryLstat.value1 != null
				&& !entryLstat.value1.mode().isSymlink()
				&& entryLstat.value1.isDir()) {
				OsPkg.removeAll(entryPath);
			} else {
				OsPkg.remove(entryPath);
			};
			if (remErr != null)
				return Failure('clearing remote store ${dir}: ${remErr.text()}');
		}
		return Success(true);
	}

	static function probeResetDataDir(path:String):ResetDataDirProbe {
		final read = OsPkg.readDir(path);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return DirNotExist;
			return DirReadError(read.value2.text());
		}
		if (read.value1.length == 0)
			return DirEmpty;
		if (isBareGitRepoDir(path))
			return DirBareGitRepo;
		final manifest = OsPkg.stat(FilepathPkg.join(path, "manifest"));
		if (manifest.value2 == null)
			return DirDoltFileStore;
		return DirUnrecognized;
	}

	static function isBareGitRepoDir(dir:String):Bool {
		final head = OsPkg.stat(FilepathPkg.join(dir, "HEAD"));
		if (head.value2 != null || head.value1 == null || head.value1.isDir())
			return false;
		final objects = OsPkg.stat(FilepathPkg.join(dir, "objects"));
		return objects.value2 == null && objects.value1 != null && objects.value1.isDir();
	}

	static function envWithNoGitHooks():go.NativeStringSlice {
		final current = OsPkg.environ();
		final out = new Array<String>();
		final prefix = "GIT_CONFIG_PARAMETERS=";
		var existing:Null<String> = null;
		for (i in 0...current.length) {
			final entry = current[i];
			if (StringTools.startsWith(entry, prefix))
				existing = entry.substr(prefix.length);
			else
				out.push(entry);
		}
		out.push(prefix + DoltRemoteRules.appendNoHooksParam(existing));
		return go.NativeStringSlice.fromArray(out);
	}

	static function writeFileAtomic(targetPath:String, content:String):Null<String> {
		return switch AtomicFileWriter.writeString(targetPath, content, CONFIG_YAML_MODE) {
			case AtomicWritten: null;
			case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): msg;
		};
	}

	static function defaultMetadata():DoltWorkspaceMetadata {
		return {
			backend: "dolt",
			database: "beads",
			doltMode: "embedded",
			host: "127.0.0.1",
			port: 0,
			user: "root",
			tls: false,
			proxiedServer: false
		};
	}

	static function fieldOr(fields:Map<String, String>, key:String, fallback:String):String {
		final v = fields.get(key);
		return v != null ? v : fallback;
	}
}
