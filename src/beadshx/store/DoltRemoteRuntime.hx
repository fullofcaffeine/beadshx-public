package beadshx.store;

import beadshx.cli.InitRunner;
import beadshx.config.ConfigShow.WorkspaceMetadataFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.DB;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.SqlPkg;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.mysql.Config;
import beadshx.nativeextern.mysql.MysqlPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.syscall.SyscallPkg;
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
import beadshx.store.ServerOpenRules.parseCredentialsPassword;
import beadshx.store.ServerProbe;
import beadshx.store.ServerSessionRules.mysqlTlsConfig;
import beadshx.workspace.BeadsDirSearch;
import haxe.Int64;

/**
	Result of probing a Dolt SQL server via real MySQL protocol handshake and
	`SELECT @@version` (`runExternalDoltStatus`, `cmd/bd/dolt.go:1250-1268`).
**/
typedef DoltMysqlStatusProbe = {
	final running:Bool;
	final version:String;
	final errorMessage:String;
}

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
	/** Default restrictive file mode (`0o600`) for newly created `.beads/config.yaml`. */
	static inline final CONFIG_YAML_DEFAULT_MODE = 384;

	/** Upper permission mask (`0o644`) so existing `.beads/config.yaml` permissions are never widened. */
	static inline final CONFIG_YAML_MAX_MODE = 420;

	/** Maximum byte size (1 MiB) allowed for bounded config, port, PID, and state file reads. */
	static inline final MAX_BOUNDED_FILE_BYTES = 1024 * 1024;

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
		(`doltutil.PersistedRemotes`, GH#2118 / GH#4619), enforcing `lstat`
		non-symlink, regular-file, and 1 MiB size bounds before reading.

		@param dir Dolt repository directory containing `.dolt/repo_state.json`.
		@return Parsed `RemoteEntry` list, empty when absent, or an error message.
	**/
	public static function readPersistedRemotes(dir:String):StoreResult<Array<RemoteEntry>> {
		final statePath = FilepathPkg.join(dir, ".dolt", "repo_state.json");
		final raw = switch readRegularFileBounded(statePath, MAX_BOUNDED_FILE_BYTES) {
			case Failure(err):
				return Failure(err);
			case Success(content):
				if (content == null)
					return Success([]);
				content;
		};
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
			final st = OsPkg.lstat(statePath);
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
		`git remote get-url -- origin`, returning `null` if unavailable or unset
		(`gitOriginGetURL`, `cmd/bd/dolt_remote_guard.go`).

		@param workDir Optional working directory override.
		@return Trimmed git origin URL, or `null` when unavailable.
	**/
	public static function gitOriginGetUrl(workDir:String):Null<String> {
		final ctxRes = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final cmd = ExecPkg.commandContext(ctxRes.context, "git", "remote", "get-url", "--", "origin");
		if (goTrimSpace(workDir) != "")
			cmd.dir = goTrimSpace(workDir);
		final out = cmd.output();
		ctxRes.cancel();
		if (out.value2 != null)
			return null;
		final url = goTrimSpace(BytesPkg.newBuffer(out.value1).stringValue());
		if (url == "")
			return null;
		return url;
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

		Refuses symlinked `<beadsDir>` or `<beadsDir>/config.yaml`, rejects
		non-regular files and files larger than 1 MiB, and writes atomically
		with mode `0600` (or the existing restrictive mode clamped to `<= 0644`).

		@param beadsDir Active `.beads` workspace directory.
		@param key Top-level YAML key to write or update.
		@param value Scalar string value to persist.
		@return `null` on success, or an error message on failure.
	**/
	public static function setYamlConfigInDir(beadsDir:String, key:String, value:String):Null<String> {
		final dirErr = InitRunner.refuseSymlink(beadsDir);
		if (dirErr != null)
			return dirErr;
		final configPath = FilepathPkg.join(beadsDir, "config.yaml");
		var content = "";
		var writeMode = CONFIG_YAML_DEFAULT_MODE;
		final inspected = readRegularFileBoundedWithMode(configPath, MAX_BOUNDED_FILE_BYTES);
		switch inspected {
			case Failure(err):
				return 'read config.yaml: ${err}';
			case Success(loaded):
				if (loaded != null) {
					content = loaded.content;
					writeMode = clampConfigWriteMode(loaded.modeBits);
				}
		}
		final updated = DoltRemoteRules.updateYamlKeyPure(content, key, value);
		return writeFileAtomicNoSymlink(beadsDir, configPath, updated, writeMode);
	}

	/**
		Comments out `key` in `<beadsDir>/config.yaml` atomically
		(`config.UnsetYamlConfig`, `internal/config/yaml_config.go`).

		Refuses symlinked `<beadsDir>` or `<beadsDir>/config.yaml`, rejects
		non-regular files and files larger than 1 MiB, and preserves restrictive
		permissions clamped to `<= 0644`.

		@param beadsDir Active `.beads` workspace directory.
		@param key Top-level YAML key to comment out.
		@return `null` on success (or when absent), or an error message on failure.
	**/
	public static function unsetYamlConfigInDir(beadsDir:String, key:String):Null<String> {
		final dirErr = InitRunner.refuseSymlink(beadsDir);
		if (dirErr != null)
			return dirErr;
		final configPath = FilepathPkg.join(beadsDir, "config.yaml");
		final loaded = switch readRegularFileBoundedWithMode(configPath, MAX_BOUNDED_FILE_BYTES) {
			case Failure(err):
				return 'read config.yaml: ${err}';
			case Success(res):
				if (res == null)
					return null;
				res;
		};
		final updated = DoltRemoteRules.commentOutYamlKeyPure(loaded.content, key);
		return writeFileAtomicNoSymlink(beadsDir, configPath, updated, clampConfigWriteMode(loaded.modeBits));
	}

	/**
		Best-effort stages and commits `<beadsDir>/config.yaml` in git when it is
		not gitignored (`commitBeadsConfig`, `cmd/bd/sync_remote.go`).

		Refuses to stage symlinked `.beads` or `config.yaml` and separates all
		path arguments with `"--"`.

		@param beadsDir Active `.beads` directory path.
		@param workDir Optional git working directory override.
		@param message Git commit message.
	**/
	public static function commitBeadsConfig(beadsDir:String, workDir:String, message:String):Void {
		if (InitRunner.refuseSymlink(beadsDir) != null)
			return;
		final repoDir = goTrimSpace(workDir) != "" ? goTrimSpace(workDir) : FilepathPkg.dir(beadsDir);
		final configPath = FilepathPkg.join(beadsDir, "config.yaml");
		if (InitRunner.refuseSymlink(configPath) != null)
			return;

		// Skip if config.yaml is gitignored so we never force-add ignored files.
		final ignCtx = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final ignCmd = ExecPkg.commandContext(ignCtx.context, "git", "check-ignore", "-q", "--", configPath);
		ignCmd.dir = repoDir;
		final ignErr = ignCmd.runNative();
		ignCtx.cancel();
		if (ignErr == null)
			return;

		final addCtx = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final addCmd = ExecPkg.commandContext(addCtx.context, "git", "add", "--", configPath);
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
		Performs a bounded MySQL greeting probe against `host:port` using
		`ServerProbe.probeSqlServer` (`doltserver.ProbeSQLServer`,
		`cmd/bd/dolt.go:2250-2255`), draining the greeting cleanly so the server
		never sees a TCP RST and rejecting silent non-MySQL sockets.

		@param host Target Dolt SQL server hostname or IP.
		@param port Target TCP port.
		@return `true` only when `host:port` answers with a server greeting.
	**/
	public static function probeServerTcp(host:String, port:Int):Bool {
		if (host == "" || port <= 0)
			return false;
		final addr = NetPkg.joinHostPort(host, Std.string(port));
		final timeout = TimePkg.parseDuration("3s").value1;
		return switch ServerProbe.probeSqlServer("tcp", addr, timeout) {
			case ProbeReachable(greeted): greeted;
			case ProbeUnreachable(_): false;
		};
	}

	/**
		Performs an honest MySQL protocol ping and best-effort `SELECT @@version`
		against `host:port` for `bd dolt status` (`runExternalDoltStatus`,
		`cmd/bd/dolt.go:1250-1268`).

		Unlike raw TCP dialing, this rejects non-Dolt/non-MySQL listeners that
		accept TCP connections without completing the MySQL handshake.

		@param host Target Dolt SQL server hostname or IP.
		@param port Target TCP port.
		@param user MySQL username.
		@param tls Whether TLS is required.
		@return Reachability flag, server version string when available, and any error.
	**/
	public static function probeServerMysqlStatus(host:String, port:Int, user:String, tls:Bool):DoltMysqlStatusProbe {
		if (host == "" || port <= 0) {
			return {
				running: false,
				version: "",
				errorMessage: 'cannot reach Dolt server at ${host}:${port}'
			};
		}
		final timeout = TimePkg.parseDuration("5s").value1;
		final cfg:Config = MysqlPkg.newConfig();
		cfg.user = user;
		cfg.passwd = resolveServerPassword(host, port);
		cfg.net = "tcp";
		cfg.addr = NetPkg.joinHostPort(host, Std.string(port));
		cfg.parseTime = true;
		cfg.allowNativePasswords = true;
		cfg.tlsConfig = mysqlTlsConfig(tls);
		cfg.timeout = timeout;
		cfg.readTimeout = timeout;
		cfg.writeTimeout = timeout;

		final connRes = MysqlPkg.newConnector(cfg);
		if (connRes.value2 != null) {
			return {
				running: false,
				version: "",
				errorMessage: connRes.value2.text()
			};
		}
		final db:DB = SqlPkg.openDB(connRes.value1);
		db.setMaxOpenConns(1);
		db.setMaxIdleConns(0);

		final timed = ContextPkg.withTimeout(ContextPkg.background(), timeout);
		final pingErr = db.pingContext(timed.context);
		if (pingErr != null) {
			timed.cancel();
			db.close();
			return {
				running: false,
				version: "",
				errorMessage: pingErr.message
			};
		}

		var version = "";
		final begun = db.beginTx(timed.context, new TxOptions());
		if (begun.value2 == null && begun.value1 != null) {
			final tx = begun.value1;
			final q = tx.queryNativeContext(timed.context, "SELECT @@version");
			if (q.error == null && q.rows != null) {
				if (q.rows.next()) {
					final dest = new NullString();
					if (q.rows.scanNative(dest) == null && dest.valid)
						version = dest.string;
				}
				q.rows.closeNative();
			}
			tx.rollback();
		}
		timed.cancel();
		db.close();
		return {
			running: true,
			version: version,
			errorMessage: ""
		};
	}

	/**
		Reads `<beadsDir>/dolt-server.pid` with bounded `lstat` regular-file
		checks and reports the positive PID when `signal(0)` confirms the process
		is alive, or `0` otherwise (`doltserver.IsRunning` read-only check).

		@param beadsDir Active `.beads` workspace directory.
		@return Live managed Dolt server PID, or `0` when absent/stale.
	**/
	public static function probeLocalManagedServerPid(beadsDir:String):Int {
		if (beadsDir == "" || isSymlinkPath(beadsDir))
			return 0;
		final pidFile = FilepathPkg.join(beadsDir, "dolt-server.pid");
		final raw = switch readRegularFileBounded(pidFile, MAX_BOUNDED_FILE_BYTES) {
			case Success(content) if (content != null): content;
			case _: return 0;
		};
		final parsed = StrconvPkg.atoi(goTrimSpace(raw));
		if (parsed.value2 != null || parsed.value1 <= 0)
			return 0;
		final found = OsPkg.findProcess(parsed.value1);
		final proc = found.value1;
		if (found.value2 != null || proc == null)
			return 0;
		return proc.signal(SyscallPkg.signal(0)) == null ? parsed.value1 : 0;
	}

	/**
		Resolves the effective Dolt server port following `doltserver.DefaultConfig`
		precedence (env `BEADS_DOLT_SERVER_PORT` > `.beads/dolt-server.port` >
		`config.yaml` `dolt.port` > deprecated `metadata.json` `dolt_server_port`),
		guarding `.beads/dolt-server.port` with bounded `lstat` regular-file checks.

		@param beadsDir Active `.beads` directory.
		@param metaPort Port from `metadata.json` (`0` when unset).
		@param yamlPort Port text from `config.yaml` (`""` when unset).
		@return Resolved positive TCP port, or `0` when undetermined.
	**/
	public static function resolveServerPort(beadsDir:String, metaPort:Int, yamlPort:String):Int {
		final envPort = goTrimSpace(OsPkg.getenv("BEADS_DOLT_SERVER_PORT"));
		if (envPort != "") {
			final parsed = Std.parseInt(envPort);
			if (parsed != null && parsed > 0)
				return parsed;
		}
		if (beadsDir != "" && !isSymlinkPath(beadsDir)) {
			final portFile = FilepathPkg.join(beadsDir, "dolt-server.port");
			switch readRegularFileBounded(portFile, MAX_BOUNDED_FILE_BYTES) {
				case Success(content) if (content != null):
					final parsed = Std.parseInt(goTrimSpace(content));
					if (parsed != null && parsed > 0)
						return parsed;
				case _:
			}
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

		Separates the URL argument with `"--"` and filters parsed refs strictly
		to exact matches in `[GIT_DOLT_DATA_REF, GIT_DOLT_INFO_REF]`.

		@param gitUrl Validated git-compatible remote URL.
		@return Present Dolt data-plane ref names, or a subprocess error.
	**/
	public static function lsRemoteDoltDataRefs(gitUrl:String):StoreResult<Array<String>> {
		final ctxRes = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("60s").value1);
		final cmd = ExecPkg.commandContext(ctxRes.context, "git", "ls-remote", "--", gitUrl, DoltRemoteRules.GIT_DOLT_DATA_REF,
			DoltRemoteRules.GIT_DOLT_INFO_REF);
		final res = cmd.combinedOutput();
		ctxRes.cancel();
		final outStr = BytesPkg.newBuffer(res.value1).stringValue();
		if (res.value2 != null)
			return Failure('git ls-remote ${gitUrl} failed: ${goTrimSpace(outStr)}: ${res.value2.message}');
		return Success(DoltRemoteRules.parseLsRemoteRefsOutput(outStr));
	}

	/**
		Deletes the specified Dolt data-plane refs on `gitUrl` with git client-side
		hooks disabled via `GIT_CONFIG_PARAMETERS='core.hooksPath=/dev/null'` and
		a bounded 60-second timeout (`deleteGitDoltDataRefs`,
		`cmd/bd/dolt_remote_reset_data.go:142-154`).

		Separates `gitUrl` with `"--"` and refuses any ref outside
		`[GIT_DOLT_DATA_REF, GIT_DOLT_INFO_REF]`.

		@param gitUrl Validated git-compatible remote URL.
		@param refs Dolt data-plane refs to delete on `gitUrl`.
		@return `Success(true)` on deletion, or an error message.
	**/
	public static function deleteGitDoltDataRefs(gitUrl:String, refs:Array<String>):StoreResult<Bool> {
		final args = ["push", "--", gitUrl];
		for (ref in refs) {
			if (ref != DoltRemoteRules.GIT_DOLT_DATA_REF && ref != DoltRemoteRules.GIT_DOLT_INFO_REF)
				return Failure('refusing to delete unexpected remote ref ${ref}');
			args.push(":" + ref);
		}
		final ctxRes = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("60s").value1);
		final cmd = ExecPkg.commandContext(ctxRes.context, "git", ...args);
		cmd.env = envWithNoGitHooks();
		final res = cmd.combinedOutput();
		ctxRes.cancel();
		final outStr = BytesPkg.newBuffer(res.value1).stringValue();
		if (res.value2 != null)
			return Failure('git push (delete ${refs.join(", ")}) failed: ${goTrimSpace(outStr)}: ${res.value2.message}');
		return Success(true);
	}

	/**
		Verifies that `targetDir` does not resolve (via `filepath.EvalSymlinks`)
		equal to or inside `activeBeadsDir`, preventing `bd dolt remote reset-data`
		from wiping the active workspace's own `.beads/` store.

		@param targetDir Candidate local `file://` remote directory.
		@param activeBeadsDir Active workspace `.beads` directory.
		@return `null` when safe, or a fail-closed refusal message.
	**/
	public static function refuseResetTargetInsideBeadsDir(targetDir:String, activeBeadsDir:String):Null<String> {
		if (goTrimSpace(activeBeadsDir) == "")
			return null;
		final absTarget = FilepathPkg.abs(FilepathPkg.clean(targetDir));
		if (absTarget.value2 != null)
			return 'refusing to clear remote store ${targetDir}: cannot resolve path: ${absTarget.value2.message}';
		final evalTarget = FilepathPkg.evalSymlinks(absTarget.value1);
		if (evalTarget.value2 != null)
			return 'refusing to clear remote store ${targetDir}: cannot resolve symlinks: ${evalTarget.value2.message}';

		final absBeads = FilepathPkg.abs(FilepathPkg.clean(activeBeadsDir));
		if (absBeads.value2 != null)
			return 'refusing to clear remote store ${targetDir}: cannot resolve workspace beads dir: ${absBeads.value2.message}';
		final evalBeads = FilepathPkg.evalSymlinks(absBeads.value1);
		if (evalBeads.value2 != null)
			return 'refusing to clear remote store ${targetDir}: cannot resolve workspace symlinks: ${evalBeads.value2.message}';

		final rel = FilepathPkg.rel(evalBeads.value1, evalTarget.value1);
		if (rel.value2 != null)
			return null;
		final relPath = rel.value1;
		if (relPath == "."
			|| (relPath != ".."
				&& !StringTools.startsWith(relPath, "../")
				&& !StringTools.startsWith(relPath, "..\\")
				&& !FilepathPkg.isAbs(relPath))) {
			return 'refusing to clear remote store ${targetDir}: target resolves inside active workspace .beads directory (${activeBeadsDir})';
		}
		return null;
	}

	/**
		Removes all child entries inside a native Dolt file-store directory while
		preserving the directory itself so the follow-up force-push rebuilds it
		(`clearDoltFileStore`, `cmd/bd/dolt_remote_reset_data.go:175-186`).

		Refuses symlinks, non-directories, and any target resolving via
		`evalSymlinks` equal to or inside `activeBeadsDir`.

		@param dir Target Dolt file-store directory to clear.
		@param activeBeadsDir Active workspace `.beads` directory that must never be wiped.
		@return `Success(true)` when cleared, or a failure message.
	**/
	public static function clearDoltFileStore(dir:String, activeBeadsDir:String = ""):StoreResult<Bool> {
		final dirLstat = OsPkg.lstat(FilepathPkg.clean(dir));
		if (dirLstat.value2 != null)
			return Failure('reading remote store ${dir}: ${dirLstat.value2.text()}');
		if (dirLstat.value1 == null || dirLstat.value1.mode().isSymlink() || !dirLstat.value1.isDir())
			return Failure('refusing to clear non-directory or symlinked remote store ${dir}');
		final selfWipeErr = refuseResetTargetInsideBeadsDir(dir, activeBeadsDir);
		if (selfWipeErr != null)
			return Failure(selfWipeErr);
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

	static function readRegularFileBounded(path:String, maxBytes:Int):StoreResult<Null<String>> {
		return switch readRegularFileBoundedWithMode(path, maxBytes) {
			case Failure(err): Failure(err);
			case Success(loaded):
				if (loaded == null) Success(null) else Success(loaded.content);
		};
	}

	static function readRegularFileBoundedWithMode(path:String, maxBytes:Int):StoreResult<Null<{content:String, modeBits:Int}>> {
		final cleaned = FilepathPkg.clean(path);
		final lstat = OsPkg.lstat(cleaned);
		if (lstat.value2 != null) {
			if (OsPkg.isNotExist(lstat.value2))
				return Success(null);
			return Failure(lstat.value2.text());
		}
		final info = lstat.value1;
		if (info == null)
			return Failure('missing file metadata for ${cleaned}');
		final mode = info.mode();
		if (mode.isSymlink() || !mode.isRegular())
			return Failure('refusing non-regular or symlinked file: ${cleaned}');
		final size = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
		if (Int64.compare(size, Int64.ofInt(0)) < 0 || Int64.compare(size, Int64.ofInt(maxBytes)) > 0)
			return Failure('file exceeds ${maxBytes} bytes: ${cleaned}');
		final read = OsPkg.readFile(cleaned);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return Success(null);
			return Failure(read.value2.text());
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		if (raw.length > maxBytes)
			return Failure('file exceeds ${maxBytes} bytes: ${cleaned}');
		return Success({content: raw, modeBits: parsePermBits(mode.perm().toString())});
	}

	static function parsePermBits(permText:String):Int {
		if (permText == null || permText.length < 10)
			return 0;
		var bits = 0;
		if (permText.charCodeAt(1) == "r".code)
			bits |= 0x100;
		if (permText.charCodeAt(2) == "w".code)
			bits |= 0x80;
		if (permText.charCodeAt(3) == "x".code)
			bits |= 0x40;
		if (permText.charCodeAt(4) == "r".code)
			bits |= 0x20;
		if (permText.charCodeAt(5) == "w".code)
			bits |= 0x10;
		if (permText.charCodeAt(6) == "x".code)
			bits |= 0x8;
		if (permText.charCodeAt(7) == "r".code)
			bits |= 0x4;
		if (permText.charCodeAt(8) == "w".code)
			bits |= 0x2;
		if (permText.charCodeAt(9) == "x".code)
			bits |= 0x1;
		return bits;
	}

	static function clampConfigWriteMode(existingBits:Int):Int {
		final masked = existingBits > 0 ? (existingBits & CONFIG_YAML_MAX_MODE) : CONFIG_YAML_DEFAULT_MODE;
		return (masked & 0x180) == 0 ? CONFIG_YAML_DEFAULT_MODE : masked;
	}

	static function writeFileAtomicNoSymlink(beadsDir:String, targetPath:String, content:String, modeBits:Int):Null<String> {
		final dirErr = InitRunner.refuseSymlink(beadsDir);
		if (dirErr != null)
			return dirErr;
		final linkErr = InitRunner.refuseSymlink(targetPath);
		if (linkErr != null)
			return linkErr;
		return switch AtomicFileWriter.writeString(targetPath, content, modeBits) {
			case AtomicWritten: null;
			case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): msg;
		};
	}

	static function resolveServerPassword(host:String, port:Int):String {
		final fromEnv = OsPkg.getenv("BEADS_DOLT_PASSWORD");
		if (fromEnv != "")
			return fromEnv;
		var credPath = goTrimSpace(OsPkg.getenv("BEADS_CREDENTIALS_FILE"));
		if (credPath == "") {
			if (Sys.systemName() == "Windows") {
				final appdata = goTrimSpace(OsPkg.getenv("APPDATA"));
				if (appdata != "")
					credPath = FilepathPkg.join(appdata, "beads", "credentials");
			} else {
				final home = OsPkg.userHomeDir();
				if (home.value2 == null && home.value1 != "")
					credPath = FilepathPkg.join(home.value1, ".config", "beads", "credentials");
			}
		}
		if (credPath == "")
			return "";
		return switch readRegularFileBounded(credPath, MAX_BOUNDED_FILE_BYTES) {
			case Success(raw) if (raw != null):
				parseCredentialsPassword(raw, '${host}:${port}');
			case _:
				"";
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
