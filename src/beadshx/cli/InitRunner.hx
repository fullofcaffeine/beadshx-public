package beadshx.cli;

import beadshx.cli.HooksView.normalizeRemoteUrl;
import beadshx.cli.InitRules.AgentsRenderOpts;
import beadshx.cli.InitRules.BEADS_README_TEMPLATE;
import beadshx.cli.InitRules.BootstrapPlan;
import beadshx.cli.InitRules.CURRENT_BD_VERSION;
import beadshx.cli.InitRules.FORK_EXCLUDE_HEADER;
import beadshx.cli.InitRules.FORK_EXCLUDE_PATTERNS;
import beadshx.cli.InitRules.PROJECT_EXCLUDE_HEADER;
import beadshx.cli.InitRules.PROJECT_GITIGNORE_PATTERNS;
import beadshx.cli.InitRules.STEALTH_EXCLUDE_HEADER;
import beadshx.cli.InitRules.STEALTH_EXCLUDE_PATTERNS;
import beadshx.cli.InitView.existingDatabaseError;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.bufio.BufioPkg;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.term.TermPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.url.UrlPkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.store.AtomicFileWriter;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.ImportRules;
import beadshx.store.ImportRules.ImportIssue;
import beadshx.store.SqlImportWriter;
import beadshx.store.StoreResult;
import beadshx.workspace.BeadsDirSearch;
import beadshx.workspace.GitContext;
import beadshx.workspace.LegacyUpgradeGuard;
import beadshx.workspace.RedirectSource;
import beadshx.workspace.WorkspaceGateRules.modeTextIsSymlink;
import haxe.Int64;
import haxe.Json;
import haxe.crypto.Sha256;
import haxe.io.Bytes;

/** Result of inspecting a target `.beads` directory before initialization (`checkExistingBeadsDataAt`). */
enum ExistingDataCheck {
	/** Directory is absent or partial with no existing database; safe to initialize. */
	ExistingDataNone;

	/** An active initialized database already exists at `location`. */
	ExistingDataAlreadyInitialized(location:String, message:String);

	/** Metadata is malformed, uses a removed/unknown backend, or storage directory is unreadable. */
	ExistingDataOperationalError(message:String);
}

/** Result of probing a git remote for `refs/dolt/data`. */
typedef RemoteDoltProbeResult = {
	final hasData:Bool;
	final error:Null<String>;
}

/** Result of updating `AGENTS.md` (or a custom `--agents-file`). */
typedef AgentsFileUpdateResult = {
	final ok:Bool;
	final created:Bool;
	final changed:Bool;
	final preservedFull:Bool;
	final error:String;
}

/** Result of importing a local JSONL file during `bd init --from-jsonl` or `bd bootstrap`. */
typedef LocalJsonlImportResult = {
	final created:Int;
	final memories:Int;
	final warnings:Array<String>;
}

/** Result of detecting the next `bd bootstrap` action for a workspace. */
typedef BootstrapDetectResult = {
	final plan:BootstrapPlan;
	final warning:String;
}

/** Result of loading `.beads/metadata.json` for `bd init` or `bd bootstrap`. */
enum LoadedMetadataOutcome {
	/** No `metadata.json` file exists yet. */
	MetadataFileAbsent;

	/** Decoded key/value map from `metadata.json`. */
	MetadataFileLoaded(fields:Map<String, String>);

	/** File exists but could not be read or decoded (fail-closed). */
	MetadataFileFailed(message:String);
}

/**
	Confined `@:goNative` filesystem, git, metadata, config, agents-file,
	fingerprint, and local-JSONL import runner for `bd init` and `bd bootstrap`.

	Why: isolates all `os`, `os/exec`, `path/filepath`, `bufio`, `golang.org/x/term`,
	and `github.com/google/uuid` interactions inside one `@:goNative` class so
	`InitRules.hx` and `InitView.hx` remain 100% pure and testable under `--interp`.
**/
@:goNative
final class InitRunner {
	static inline final MODE_0700 = 0x1c0;
	static inline final MODE_0755 = 0x1ed;
	static inline final MODE_0600 = 0x180;
	static inline final MODE_0644 = 0x1a4;
	static inline final MAX_INIT_TEXT_FILE_BYTES = 1024 * 1024;
	static inline final RFC3339 = "2006-01-02T15:04:05Z07:00";

	/**
		Returns the effective working directory for `bd init` / `bd bootstrap`,
		honoring `-C`/`--directory` when supplied or `os.Getwd()` otherwise.

		@param directory Optional `-C` directory override.
		@return Cleaned absolute working directory path, or `""` on error.
	**/
	public static function effectiveWorkDir(directory:String):String {
		final trimmed = goTrimSpace(directory);
		if (trimmed != "") {
			final abs = FilepathPkg.abs(trimmed);
			return abs.value2 == null ? FilepathPkg.clean(abs.value1) : FilepathPkg.clean(trimmed);
		}
		final cwd = OsPkg.getwd();
		return cwd.value2 == null ? FilepathPkg.clean(cwd.value1) : "";
	}

	/**
		Resolves the target `.beads` directory for `bd init`, honoring `BEADS_DIR`
		first, then worktree fallback (when in a linked worktree), then `<workDir>/.beads`.

		@param directory Optional `-C` directory override.
		@return Resolved `.beads` path, or `""` when working directory is unavailable.
	**/
	public static function resolveInitBeadsDir(directory:String):String {
		final envBeadsDir = goTrimSpace(OsPkg.getenv("BEADS_DIR"));
		if (envBeadsDir != "")
			return RedirectSource.canonicalizePath(envBeadsDir);
		final workDir = effectiveWorkDir(directory);
		if (workDir == "")
			return "";
		if (isGitRepo(directory) && isGitWorktree(directory)) {
			final fallback = BeadsDirSearch.worktreeFallbackBeadsDirForRepository(workDir);
			if (fallback != "")
				return fallback;
		}
		return FilepathPkg.join(workDir, ".beads");
	}

	/**
		Reports whether `BEADS_DIR` is explicitly set in the process environment.

		@return `true` when `BEADS_DIR` is non-empty.
	**/
	public static function hasExplicitBeadsDir():Bool {
		return goTrimSpace(OsPkg.getenv("BEADS_DIR")) != "";
	}

	/**
		Resolves an existing `.beads` directory for `bd bootstrap`, honoring `-C`.

		@param directory Optional `-C` directory override.
		@return Discovered `.beads` directory, or `""` when none is found.
	**/
	public static function findBootstrapBeadsDir(directory:String):String {
		final trimmed = goTrimSpace(directory);
		if (trimmed != "") {
			final abs = FilepathPkg.abs(trimmed);
			return BeadsDirSearch.findBeadsDirFrom(abs.value2 == null ? abs.value1 : trimmed);
		}
		return BeadsDirSearch.findBeadsDir();
	}

	/**
		Reports whether `os.Stdin` is attached to an interactive terminal.

		@return `true` when stdin is a TTY.
	**/
	public static function isStdinTerminal():Bool {
		return OsPkg.stdin != null && TermPkg.isTerminal(go.NativeUintptr.toInt(OsPkg.stdin.fd()));
	}

	/**
		Reads one trimmed line from `os.Stdin` for interactive confirmation prompts.

		@return Trimmed line text, or `""` on EOF or error.
	**/
	public static function readInteractiveLine():String {
		if (OsPkg.stdin == null)
			return "";
		final scanner = BufioPkg.newScanner(OsPkg.stdin);
		if (!scanner.scan())
			return "";
		return goTrimSpace(scanner.text());
	}

	/**
		Returns a freshly generated CSPRNG UUIDv4 project identifier.

		@return Lowercase RFC 4122 UUIDv4 string.
	**/
	public static function generateProjectId():String {
		return UuidPkg.newString();
	}

	/**
		Returns the current UTC timestamp formatted in RFC 3339 (`last_import_time`).

		@return UTC RFC 3339 timestamp string.
	**/
	public static function nowUtcRfc3339():String {
		return TimePkg.now().utc().format(RFC3339);
	}

	/**
		Returns the value of environment variable `name`, or `""` when unset.

		@param name Environment variable name.
		@return Variable value or `""`.
	**/
	public static function envValue(name:String):String {
		return OsPkg.getenv(name);
	}

	/**
		Returns the display path of the user's global `config.yaml` for error guidance.

		@return Display path string (e.g. `~/.config/bd/config.yaml`).
	**/
	public static function userConfigDisplayPath():String {
		final cfgDir = OsPkg.userConfigDir();
		if (cfgDir.value2 == null && cfgDir.value1 != "")
			return FilepathPkg.join(cfgDir.value1, "bd", "config.yaml");
		return "~/.config/bd/config.yaml";
	}

	/**
		Returns `filepath.Base(path)` using native OS path rules.

		@param path Input path.
		@return Final path element.
	**/
	public static function baseName(path:String):String {
		return FilepathPkg.base(path);
	}

	/**
		Returns `filepath.Dir(path)` using native OS path rules.

		@param path Input path.
		@return Parent directory path.
	**/
	public static function dirName(path:String):String {
		return FilepathPkg.dir(path);
	}

	/**
		Joins two path elements using native OS path rules.

		@param base Base directory path.
		@param child Child path segment.
		@return Joined path.
	**/
	public static function joinPath(base:String, child:String):String {
		return FilepathPkg.join(base, child);
	}

	/**
		Reports whether `path` exists on disk (file or directory).

		@param path Filesystem path to stat.
		@return `true` when `os.Stat` succeeds.
	**/
	public static function pathExists(path:String):Bool {
		return OsPkg.stat(path).value2 == null;
	}

	/**
		Loads `.beads/metadata.json` failing closed on unreadable or malformed JSON.

		@param beadsDir Target `.beads` directory.
		@return Absent, loaded map, or fail-closed error message.
	**/
	public static function loadExistingMetadata(beadsDir:String):LoadedMetadataOutcome {
		final metaPath = FilepathPkg.join(beadsDir, "metadata.json");
		if (OsPkg.stat(metaPath).value2 != null)
			return MetadataFileAbsent;
		return switch readMetadataFields(beadsDir) {
			case MetadataAbsent: MetadataFileAbsent;
			case MetadataFields(fields): MetadataFileLoaded(fields);
			case MetadataFieldsLegacyOnly: MetadataFileAbsent;
			case MetadataFieldsUndecodable(error): MetadataFileFailed('failed to load $metaPath: $error');
			case MetadataFieldsUnsupported: MetadataFileFailed('failed to load $metaPath: unsupported metadata JSON structure');
		};
	}

	/**
		Walks ancestor directories above `beadsDir` looking for a workspace-level
		`.beads/metadata.json` (`cmd/bd/bootstrap.go:findParentConfig`).

		@param beadsDir Starting `.beads` directory.
		@return Absent, loaded ancestor fields, or fail-closed error.
	**/
	public static function findParentMetadata(beadsDir:String):LoadedMetadataOutcome {
		var current = FilepathPkg.dir(FilepathPkg.dir(FilepathPkg.clean(beadsDir)));
		while (true) {
			final candidate = FilepathPkg.join(current, ".beads");
			if (OsPkg.stat(FilepathPkg.join(candidate, "metadata.json")).value2 == null)
				return loadExistingMetadata(candidate);
			final parent = FilepathPkg.dir(current);
			if (parent == current)
				return MetadataFileAbsent;
			current = parent;
		}
	}

	/**
		Checks whether `beadsDir` already contains initialized Beads data, failing
		closed on malformed `metadata.json`, removed/unknown backends, unreadable
		storage directories, historical SQLite databases, redirect target databases,
		or existing `embeddeddolt/<db>/.dolt` repositories
		(`cmd/bd/init.go:checkExistingBeadsDataAt`).

		@param beadsDir Target `.beads` directory.
		@param prefix Normalized issue prefix for refusal hints.
		@return `ExistingDataNone`, `ExistingDataAlreadyInitialized`, or `ExistingDataOperationalError`.
	**/
	public static function checkExistingBeadsDataAt(beadsDir:String, prefix:String):ExistingDataCheck {
		final dirStat = OsPkg.stat(beadsDir);
		if (dirStat.value2 != null) {
			if (OsPkg.isNotExist(dirStat.value2))
				return ExistingDataNone;
			return ExistingDataOperationalError('failed to stat $beadsDir: ${dirStat.value2.text()}');
		}

		// Fail closed on malformed metadata.json or removed/unknown backends.
		final fields = switch loadExistingMetadata(beadsDir) {
			case MetadataFileFailed(message):
				return
					ExistingDataOperationalError('$message; refusing to reinitialize automatically (restore the metadata or use --reinit-local after safeguarding existing data)');
			case MetadataFileAbsent:
				null;
			case MetadataFileLoaded(decoded):
				decoded;
		};

		// Enforce legacy upgrade and removed/unknown backend guard before any mutation.
		switch LegacyUpgradeGuard.check(beadsDir, () -> false) {
			case GuardRefused(error):
				return ExistingDataOperationalError(error);
			case GuardLoadFailed(error):
				return ExistingDataOperationalError('failed to load metadata: $error');
			case GuardUnknown:
				return ExistingDataOperationalError('failed to inspect metadata in $beadsDir');
			case GuardPasses:
		}

		// Check redirect target if `.beads/redirect` points to an already-initialized workspace.
		final redirected = RedirectSource.followRedirect(beadsDir);
		if (redirected != "" && redirected != beadsDir) {
			final targetCheck = checkEmbeddedDirectory(redirected, prefix);
			switch targetCheck {
				case ExistingDataNone:
				case other:
					return other;
			}
		}

		// Check historical SQLite `beads.db` presence.
		final sqlitePath = FilepathPkg.join(beadsDir, "beads.db");
		final sqliteStat = OsPkg.stat(sqlitePath);
		if (sqliteStat.value2 == null && sqliteStat.value1 != null && !sqliteStat.value1.isDir()) {
			return ExistingDataOperationalError('found legacy SQLite database at $sqlitePath; preserve .beads unchanged and migrate before reinitializing');
		}

		// Inspect configured mode in metadata.json when present.
		if (fields != null) {
			final mode = fieldOrEmpty(fields, "dolt_mode").toLowerCase();
			if (mode == "proxied-server") {
				final proxiedRoot = FilepathPkg.join(beadsDir, "dolt");
				if (RedirectSource.isDirectory(proxiedRoot))
					return ExistingDataAlreadyInitialized(proxiedRoot, existingDatabaseError(proxiedRoot));
				return ExistingDataNone;
			}
			if (mode == "server") {
				final doltDir = FilepathPkg.join(beadsDir, "dolt");
				if (RedirectSource.isDirectory(doltDir))
					return ExistingDataAlreadyInitialized(doltDir, existingDatabaseError(doltDir));
			}
		}

		return checkEmbeddedDirectory(beadsDir, prefix);
	}

	/** Inspects `<beadsDir>/embeddeddolt` for initialized `<db>/.dolt` subdirectories, failing closed on read errors. */
	static function checkEmbeddedDirectory(beadsDir:String, prefix:String):ExistingDataCheck {
		final embeddedRoot = FilepathPkg.join(beadsDir, "embeddeddolt");
		final readRes = OsPkg.readDir(embeddedRoot);
		if (readRes.value2 != null) {
			if (OsPkg.isNotExist(readRes.value2))
				return ExistingDataNone;
			return ExistingDataOperationalError('failed to read embedded dolt directory $embeddedRoot: ${readRes.value2.text()}');
		}
		final entries = readRes.value1;
		for (i in 0...entries.length) {
			final entry = entries[i];
			if (!entry.isDir())
				continue;
			final dotDolt = FilepathPkg.join(embeddedRoot, entry.name(), ".dolt");
			final st = OsPkg.stat(dotDolt);
			if (st.value2 == null && st.value1 != null && st.value1.isDir()) {
				final location = FilepathPkg.join(embeddedRoot, entry.name());
				return ExistingDataAlreadyInitialized(location, existingDatabaseError(location));
			}
		}
		return ExistingDataNone;
	}

	/**
		Returns the Dolt database name recorded in an existing workspace's
		`metadata.json`, falling back to the single `<db>/.dolt` directory under
		`embeddeddolt/` if present.

		@param beadsDir Target `.beads` directory.
		@return Existing database name, or `""` when undetermined.
	**/
	public static function existingWorkspaceDbName(beadsDir:String):String {
		switch loadExistingMetadata(beadsDir) {
			case MetadataFileLoaded(fields):
				final db = goTrimSpace(fieldOrEmpty(fields, "dolt_database"));
				if (db != "")
					return db;
			case _:
		}
		final embeddedRoot = FilepathPkg.join(beadsDir, "embeddeddolt");
		final readRes = OsPkg.readDir(embeddedRoot);
		if (readRes.value2 != null)
			return "";
		final entries = readRes.value1;
		for (i in 0...entries.length) {
			final entry = entries[i];
			if (!entry.isDir())
				continue;
			final dotDolt = FilepathPkg.join(embeddedRoot, entry.name(), ".dolt");
			final st = OsPkg.stat(dotDolt);
			if (st.value2 == null && st.value1 != null && st.value1.isDir())
				return entry.name();
		}
		return "";
	}

	/**
		Reports whether `directory` (or CWD) is inside a Git work tree.

		@param directory Optional `-C` directory override.
		@return `true` when `git rev-parse --git-dir` succeeds.
	**/
	public static function isGitRepo(directory:String):Bool {
		final cmd = gitCmd(directory, ["rev-parse", "--git-dir"]);
		return cmd.run() == null;
	}

	/**
		Reports whether the current repository is a bare Git repository.

		@param directory Optional `-C` directory override.
		@return `true` when `git rev-parse --is-bare-repository` prints `"true"`.
	**/
	public static function isBareGitRepo(directory:String):Bool {
		final res = gitCmd(directory, ["rev-parse", "--is-bare-repository"]).output();
		if (res.value2 != null)
			return false;
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()) == "true";
	}

	/**
		Reports whether `directory` is inside a linked Git worktree.

		@param directory Optional `-C` directory override.
		@return `true` when `--git-dir` differs from `--git-common-dir`.
	**/
	public static function isGitWorktree(directory:String):Bool {
		final res = gitCmd(directory, ["rev-parse", "--git-dir", "--git-common-dir"]).output();
		if (res.value2 != null)
			return false;
		final lines = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()).split("\n");
		if (lines.length < 2)
			return false;
		final workDir = effectiveWorkDir(directory);
		final gDir = resolveRelative(workDir, goTrimSpace(lines[0]));
		final cDir = resolveRelative(workDir, goTrimSpace(lines[1]));
		return gDir != cDir;
	}

	/**
		Returns the Git repository top-level directory, or `""` outside Git.

		@param directory Optional `-C` directory override.
		@return Cleaned repository root path, or `""`.
	**/
	public static function gitRepoRoot(directory:String):String {
		final res = gitCmd(directory, ["rev-parse", "--show-toplevel"]).output();
		if (res.value2 != null)
			return "";
		return FilepathPkg.clean(goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()));
	}

	/**
		Runs `git init` in `directory` (or CWD).

		@param directory Optional `-C` directory override.
		@return `null` on success, or an error string.
	**/
	public static function gitInit(directory:String):Null<String> {
		final res = gitCmd(directory, ["init"]).combinedOutput();
		if (res.value2 != null)
			return 'git init failed: ${res.value2.message} (${goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue())})';
		GitContext.reset();
		return null;
	}

	/**
		Reads `remote.origin.url` from git config, or `""` when unset.

		@param directory Optional `-C` directory override.
		@return Origin URL or `""`.
	**/
	public static function gitOriginGetUrl(directory:String):String {
		final res = gitCmd(directory, ["config", "--get", "remote.origin.url"]).output();
		if (res.value2 != null)
			return "";
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
	}

	/**
		Reports whether the git repository has any configured remotes (`git remote`).

		@param directory Optional `-C` directory override.
		@return `true` when at least one remote is configured.
	**/
	public static function gitHasAnyRemotes(directory:String):Bool {
		final res = gitCmd(directory, ["remote"]).output();
		if (res.value2 != null)
			return false;
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()) != "";
	}

	/**
		Returns `remote.upstream.url` when the repository is a fork with an
		`upstream` remote, or `""` otherwise.

		@param directory Optional `-C` directory override.
		@return Upstream remote URL or `""`.
	**/
	public static function detectForkUpstreamUrl(directory:String):String {
		final res = gitCmd(directory, ["config", "--get", "remote.upstream.url"]).output();
		if (res.value2 != null)
			return "";
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
	}

	/**
		Probes a git remote URL for `refs/dolt/data` with a 10-second timeout
		and `GIT_TERMINAL_PROMPT=0` (`cmd/bd/sync_git.go:gitRemoteHasDoltDataRefStatus`).

		@param directory Optional `-C` directory override.
		@param remoteUrl Remote URL or remote name (`"origin"`).
		@return `{hasData, error}` where non-null `error` must be treated fail-closed.
	**/
	public static function gitRemoteHasDoltDataRefStatus(directory:String, remoteUrl:String):RemoteDoltProbeResult {
		final timeout = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("10s").value1);
		final cmd = ExecPkg.commandContext(timeout.context, "git", "ls-remote", remoteUrl, "refs/dolt/data");
		final workDir = effectiveWorkDir(directory);
		if (workDir != "")
			cmd.dir = workDir;
		cmd.env = envWithOverride("GIT_TERMINAL_PROMPT", "0");
		final res = cmd.combinedOutput();
		timeout.cancel();
		if (res.value2 != null) {
			final outText = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
			final detail = outText != "" ? outText : res.value2.message;
			return {hasData: false, error: detail};
		}
		final out = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
		return {hasData: out != "", error: null};
	}

	/**
		Reads `beads.role` from local git config, or `""` when unset.

		@param directory Optional `-C` directory override.
		@return Configured role (`"maintainer"`, `"contributor"`, or `""`).
	**/
	public static function getBeadsRole(directory:String):String {
		final res = gitCmd(directory, ["config", "--get", "beads.role"]).output();
		if (res.value2 != null)
			return "";
		return goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
	}

	/**
		Sets `beads.role` in local git config (`git config beads.role <role>`).

		@param directory Optional `-C` directory override.
		@param role `"maintainer"` or `"contributor"`.
		@return `null` on success, or an error string.
	**/
	public static function setBeadsRole(directory:String, role:String):Null<String> {
		final res = gitCmd(directory, ["config", "beads.role", role]).combinedOutput();
		if (res.value2 != null)
			return 'failed to set beads.role: ${res.value2.message}';
		return null;
	}

	/**
		Computes the repository fingerprint along with its derivation source
		(`internal/beads/fingerprint.go:ComputeRepoIDForPathWithSource`).

		Hashes the canonicalized `remote.origin.url` when available (`source = "remote"`),
		or the symlink-resolved main repository root path otherwise (`source = "path"`,
		using `--git-common-dir` so worktrees match the main checkout), returning
		the first 16 bytes (32 lowercase hex characters) of SHA-256.

		@param directory Optional `-C` directory or `.beads` path override.
		@return `{id, source}` where `id` is 32-character hex (`""` outside a git repo) and `source` is `"remote"`, `"path"`, or `""`.
	**/
	public static function computeRepoIdWithSource(directory:String):{id:String, source:String} {
		final originUrl = gitOriginGetUrl(directory);
		if (originUrl != "") {
			final canonical = canonicalizeGitUrl(originUrl);
			if (canonical != "")
				return {id: Sha256.make(Bytes.ofString(canonical)).toHex().substr(0, 32), source: "remote"};
		}
		final root = mainRepoRootForPath(directory);
		if (root == "")
			return {id: "", source: ""};
		return {id: Sha256.make(Bytes.ofString(normalizedRepoPath(root))).toHex().substr(0, 32), source: "path"};
	}

	/**
		Computes the repository fingerprint (`internal/beads/fingerprint.go:ComputeRepoIDForPath`).

		Hashes the canonicalized `remote.origin.url` when available, or the
		symlink-resolved main repository root path otherwise (using
		`--git-common-dir` so worktrees match the main checkout), returning the
		first 16 bytes (32 lowercase hex characters) of SHA-256.

		@param directory Optional `-C` directory override.
		@return 32-character hex fingerprint, or `""` outside a git repository.
	**/
	public static function computeRepoId(directory:String):String {
		return computeRepoIdWithSource(directory).id;
	}

	/**
		Computes the per-clone fingerprint (`internal/beads/fingerprint.go:GetCloneIDForPath`).

		Hashes `<hostname>:<normalizedMainRepoRoot>` and returns the first 8 bytes
		(16 lowercase hex characters) of SHA-256.

		@param directory Optional `-C` directory override.
		@return 16-character hex clone identifier, or `""` outside a git repository.
	**/
	public static function computeCloneId(directory:String):String {
		final hostRes = OsPkg.hostname();
		if (hostRes.value2 != null)
			return "";
		final hostname = hostRes.value1;
		final root = mainRepoRootForPath(directory);
		if (root == "")
			return "";
		final normalized = normalizedRepoPath(root);
		return Sha256.make(Bytes.ofString('$hostname:$normalized')).toHex().substr(0, 16);
	}

	/**
		Returns the main repository root (parent of `--git-common-dir` in a linked
		worktree, or `--show-toplevel` in a normal repo), mirroring
		`internal/beads/fingerprint.go:mainRepoRootForPath`.
	**/
	static function mainRepoRootForPath(directory:String):String {
		final res = gitCmd(directory, ["rev-parse", "--show-toplevel", "--git-common-dir"]).output();
		if (res.value2 != null)
			return "";
		final lines = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue()).split("\n");
		if (lines.length < 2)
			return "";
		final toplevel = goTrimSpace(lines[0]);
		final commonRaw = goTrimSpace(lines[1]);
		final absTopRes = FilepathPkg.abs(toplevel);
		final absTop = absTopRes.value2 == null ? absTopRes.value1 : toplevel;
		final workDir = effectiveWorkDir(directory);
		final commonJoined = FilepathPkg.isAbs(commonRaw) ? commonRaw : (workDir != "" ? FilepathPkg.join(workDir, commonRaw) : commonRaw);
		final absCommonRes = FilepathPkg.abs(commonJoined);
		if (absCommonRes.value2 != null)
			return absTop;
		final absCommon = absCommonRes.value1;
		final absGitDir = FilepathPkg.join(absTop, ".git");
		return absCommon != absGitDir ? FilepathPkg.dir(absCommon) : absTop;
	}

	/**
		Normalizes a repository root path with `Abs` + `EvalSymlinks` + slash
		separators (`internal/beads/fingerprint.go:normalizedRepoPath`).
	**/
	static function normalizedRepoPath(repoPath:String):String {
		final absRes = FilepathPkg.abs(repoPath);
		final absPath = absRes.value2 == null ? absRes.value1 : repoPath;
		final evalRes = FilepathPkg.evalSymlinks(absPath);
		final resolved = evalRes.value2 == null ? evalRes.value1 : absPath;
		return StringTools.replace(resolved, "\\", "/");
	}

	/**
		Refuses a live or dangling symbolic link at `path` via `os.Lstat`, and
		fails closed on any non-`ENOENT` stat error.

		@param path Target file or directory path to inspect without following a final symlink.
		@return `null` when `path` is absent or not a symbolic link, or an error string.
	**/
	public static function refuseSymlink(path:String):Null<String> {
		final cleaned = FilepathPkg.clean(path);
		final lstat = OsPkg.lstat(cleaned);
		final lstatErr = lstat.value2;
		if (lstatErr != null) {
			if (OsPkg.isNotExist(lstatErr))
				return null;
			return 'failed to stat $cleaned: ${lstatErr.text()}';
		}
		final info = lstat.value1;
		if (info != null && modeTextIsSymlink(info.mode().toString()))
			return '$cleaned is a symlink; refusing to follow symbolic link';
		return null;
	}

	/**
		Checks that none of the target files or directories touched by `bd init`
		is a live or dangling symbolic link before mutating workspace state.

		@param beadsDir Target `.beads` directory path.
		@param effectiveRoot Repository or working root directory.
		@param agentsFilename Target agents markdown filename, or `""` when skipped.
		@return `null` when all target paths are safe, or the first refusal error.
	**/
	public static function validateInitTargetPaths(beadsDir:String, effectiveRoot:String, agentsFilename:String):Null<String> {
		final targets = [
			beadsDir,
			FilepathPkg.join(beadsDir, ".gitignore"),
			FilepathPkg.join(beadsDir, "metadata.json"),
			FilepathPkg.join(beadsDir, "config.yaml"),
			FilepathPkg.join(beadsDir, "README.md"),
			FilepathPkg.join(beadsDir, ".local_version")
		];
		if (effectiveRoot != "") {
			targets.push(FilepathPkg.join(effectiveRoot, ".gitignore"));
			if (agentsFilename != "")
				targets.push(FilepathPkg.join(effectiveRoot, agentsFilename));
		}
		for (target in targets) {
			final err = refuseSymlink(target);
			if (err != null)
				return err;
		}
		return null;
	}

	/**
		Ensures `<beadsDir>` exists with mode `0700` (`os.MkdirAll` + `os.Chmod`),
		refusing live or dangling symlinks at `<beadsDir>`.

		@param beadsDir Target `.beads` directory path.
		@return `null` on success, or an error string.
	**/
	public static function ensureBeadsDir(beadsDir:String):Null<String> {
		final linkErr = refuseSymlink(beadsDir);
		if (linkErr != null)
			return linkErr;
		final mkErr = OsPkg.mkdirAll(beadsDir, FsPkg.fileMode(MODE_0700));
		if (mkErr != null)
			return 'failed to create .beads directory: ${mkErr.text()}';
		final postLinkErr = refuseSymlink(beadsDir);
		if (postLinkErr != null)
			return postLinkErr;
		final chmodErr = OsPkg.chmod(beadsDir, FsPkg.fileMode(MODE_0700));
		if (chmodErr != null)
			return 'failed to chmod .beads directory: ${chmodErr.text()}';
		return null;
	}

	/**
		Creates or append-merges `<beadsDir>/.gitignore` atomically with mode `0600`.

		@param beadsDir Target `.beads` directory.
		@return `null` on success, or an error string.
	**/
	public static function ensureBeadsGitignore(beadsDir:String):Null<String> {
		final path = FilepathPkg.join(beadsDir, ".gitignore");
		final linkErr = refuseSymlink(path);
		if (linkErr != null)
			return linkErr;
		final existing = switch readRegularFileBounded(path, MAX_INIT_TEXT_FILE_BYTES) {
			case Failure(err): return 'failed to read $path: $err';
			case Success(content): content;
		};
		final updated = InitRules.mergeBeadsGitignore(existing);
		if (updated == null)
			return null;
		return writeStringAtomic(path, updated, MODE_0600, path);
	}

	/**
		Creates or append-merges the project-root `.gitignore` atomically with
		Dolt and workspace-gate ignore patterns (`0644`).

		@param repoRoot Repository or project root directory.
		@return `null` on success, or an error string.
	**/
	public static function ensureProjectGitignore(repoRoot:String):Null<String> {
		final path = FilepathPkg.join(repoRoot, ".gitignore");
		final linkErr = refuseSymlink(path);
		if (linkErr != null)
			return linkErr;
		final existing = switch readRegularFileBounded(path, MAX_INIT_TEXT_FILE_BYTES) {
			case Failure(err): return 'failed to read $path: $err';
			case Success(content): content;
		};
		final updated = InitRules.mergeProjectGitignore(existing);
		if (updated == null)
			return null;
		return writeStringAtomic(path, updated, MODE_0644, path);
	}

	/**
		Removes any leaked bd-managed section from `<repoRoot>/.gitignore` during
		stealth initialization, deleting the file if it becomes empty or writing
		atomically otherwise.

		@param repoRoot Repository root directory.
		@return `null` on success, or an error string.
	**/
	public static function removeBeadsProjectGitignoreSection(repoRoot:String):Null<String> {
		final path = FilepathPkg.join(repoRoot, ".gitignore");
		final linkErr = refuseSymlink(path);
		if (linkErr != null)
			return linkErr;
		final content = switch readRegularFileBounded(path, MAX_INIT_TEXT_FILE_BYTES) {
			case Failure(err): return 'failed to read $path: $err';
			case Success(null): return null;
			case Success(raw): raw;
		};
		final stripped = InitRules.stripBeadsProjectGitignoreSection(content);
		if (!stripped.changed)
			return null;
		if (stripped.removeFile) {
			final remErr = OsPkg.remove(path);
			if (remErr != null)
				return 'failed to remove emptied $path: ${remErr.text()}';
			return null;
		}
		return writeStringAtomic(path, stripped.content, MODE_0644, path);
	}

	/**
		Adds stealth ignore patterns (`.beads/`, `.claude/settings.local.json`)
		and project Dolt patterns to `.git/info/exclude` (`cmd/bd/init_stealth.go`).

		@param directory Optional `-C` directory override.
		@return `null` on success (or when outside a git repo), or an error string.
	**/
	public static function setupStealthExclude(directory:String):Null<String> {
		final err1 = addExcludePatterns(directory, STEALTH_EXCLUDE_HEADER, STEALTH_EXCLUDE_PATTERNS);
		if (err1 != null)
			return err1;
		return addExcludePatterns(directory, PROJECT_EXCLUDE_HEADER, PROJECT_GITIGNORE_PATTERNS);
	}

	/**
		Adds fork-protection patterns (`.beads/`, `**\/RECOVERY*.md`, `**\/SESSION*.md`)
		to `.git/info/exclude` (`cmd/bd/init_stealth.go:setupForkExclude`).

		@param directory Optional `-C` directory override.
		@return `null` on success, or an error string.
	**/
	public static function setupForkExclude(directory:String):Null<String> {
		return addExcludePatterns(directory, FORK_EXCLUDE_HEADER, FORK_EXCLUDE_PATTERNS);
	}

	/**
		Atomically writes `<beadsDir>/metadata.json` (`0600`) via temp file,
		chmod, fsync, and rename, refusing any symlink at the target path.

		@param beadsDir Target `.beads` directory.
		@param content Rendered JSON payload.
		@return `null` on success, or an error string.
	**/
	public static function writeMetadataJsonAtomic(beadsDir:String, content:String):Null<String> {
		final target = FilepathPkg.join(beadsDir, "metadata.json");
		return writeStringAtomic(target, content, MODE_0600, "metadata.json");
	}

	/**
		Creates `<beadsDir>/config.yaml` (`0600`) atomically from the canonical
		template when it does not already exist, refusing live or dangling symlinks.

		@param beadsDir Target `.beads` directory.
		@param prefix Normalized issue prefix.
		@return `null` on success, or an error string.
	**/
	public static function ensureConfigYaml(beadsDir:String, prefix:String):Null<String> {
		final path = FilepathPkg.clean(FilepathPkg.join(beadsDir, "config.yaml"));
		final lstat = OsPkg.lstat(path);
		final lstatErr = lstat.value2;
		if (lstatErr == null) {
			final info = lstat.value1;
			if (info != null && modeTextIsSymlink(info.mode().toString()))
				return '$path is a symlink; refusing to follow symbolic link';
			return null;
		}
		if (!OsPkg.isNotExist(lstatErr))
			return 'failed to stat config.yaml: ${lstatErr.text()}';
		final body = InitRules.renderInitConfigYaml(prefix, false);
		return writeStringAtomic(path, body, MODE_0600, "config.yaml");
	}

	/**
		Updates or inserts one YAML key in `<beadsDir>/config.yaml` (`0600`)
		atomically, refusing live or dangling symlinks.

		@param beadsDir Target `.beads` directory.
		@param key Top-level or one-level dotted key (e.g. `"no-git-ops"`, `"agents.file"`).
		@param renderedValue Pre-formatted YAML scalar (e.g. `"true"` or `'"BEADS.md"'`).
		@return `null` on success, or an error string.
	**/
	public static function setConfigYamlKey(beadsDir:String, key:String, renderedValue:String):Null<String> {
		final path = FilepathPkg.join(beadsDir, "config.yaml");
		final linkErr = refuseSymlink(path);
		if (linkErr != null)
			return linkErr;
		final existing = switch readRegularFileBounded(path, MAX_INIT_TEXT_FILE_BYTES) {
			case Failure(err): return 'failed to read config.yaml: $err';
			case Success(null): InitRules.renderInitConfigYaml("", false);
			case Success(content): content;
		};
		final updated = InitRules.upsertYamlKey(existing, key, renderedValue);
		return writeStringAtomic(path, updated, MODE_0600, "config.yaml");
	}

	/**
		Creates `<beadsDir>/README.md` (`0644`) atomically when it does not
		already exist, refusing live or dangling symlinks.

		@param beadsDir Target `.beads` directory.
		@return `null` on success, or an error string.
	**/
	public static function ensureReadme(beadsDir:String):Null<String> {
		final path = FilepathPkg.clean(FilepathPkg.join(beadsDir, "README.md"));
		final lstat = OsPkg.lstat(path);
		final lstatErr = lstat.value2;
		if (lstatErr == null) {
			final info = lstat.value1;
			if (info != null && modeTextIsSymlink(info.mode().toString()))
				return '$path is a symlink; refusing to follow symbolic link';
			return null;
		}
		if (!OsPkg.isNotExist(lstatErr))
			return 'failed to stat README.md: ${lstatErr.text()}';
		return writeStringAtomic(path, BEADS_README_TEMPLATE, MODE_0644, "README.md");
	}

	/**
		Writes the pinned version witness `<beadsDir>/.local_version` (`0600`)
		atomically, refusing live or dangling symlinks.

		@param beadsDir Target `.beads` directory.
		@return `null` on success, or an error string.
	**/
	public static function writeLocalVersion(beadsDir:String):Null<String> {
		final path = FilepathPkg.join(beadsDir, ".local_version");
		return writeStringAtomic(path, '$CURRENT_BD_VERSION\n', MODE_0600, ".local_version");
	}

	/**
		Creates or updates `AGENTS.md` (or a custom `--agents-file`) inside
		`workDir` atomically using `InitRules.applyAgentsUpdate`, refusing live
		or dangling symlinks.

		@param workDir Project root directory.
		@param filename Target markdown filename (e.g. `"AGENTS.md"`).
		@param templatePath Optional custom template path (`--agents-template`).
		@param profile Requested profile (`"minimal"`, `"full"`, or `""`).
		@param opts Conditional render options (`hasRemote`, `noPush`).
		@return Structured update outcome.
	**/
	public static function updateAgentsFile(workDir:String, filename:String, templatePath:String, profile:String,
			opts:AgentsRenderOpts):AgentsFileUpdateResult {
		final targetPath = FilepathPkg.join(workDir, filename);
		final linkErr = refuseSymlink(targetPath);
		if (linkErr != null) {
			return {
				ok: false,
				created: false,
				changed: false,
				preservedFull: false,
				error: linkErr
			};
		}
		final existing:Null<String> = switch readRegularFileBounded(targetPath, MAX_INIT_TEXT_FILE_BYTES) {
			case Failure(err):
				return {
					ok: false,
					created: false,
					changed: false,
					preservedFull: false,
					error: 'failed to read $filename: $err'
				};
			case Success(content):
				content;
		};

		var customTemplate:Null<String> = null;
		if (existing == null && templatePath != "") {
			switch readRegularFileBounded(templatePath, MAX_INIT_TEXT_FILE_BYTES) {
				case Failure(err):
					return {
						ok: false,
						created: false,
						changed: false,
						preservedFull: false,
						error: 'failed to read template $templatePath: $err'
					};
				case Success(null):
					return {
						ok: false,
						created: false,
						changed: false,
						preservedFull: false,
						error: 'failed to read template $templatePath: no such file or directory'
					};
				case Success(content):
					customTemplate = content;
			}
		}

		final plan = InitRules.applyAgentsUpdate(existing, customTemplate, profile, opts);
		if (!plan.ok) {
			return {
				ok: false,
				created: false,
				changed: false,
				preservedFull: plan.preservedFull,
				error: 'failed to update beads section in $filename: ${plan.error}'
			};
		}
		if (!plan.changed) {
			return {
				ok: true,
				created: false,
				changed: false,
				preservedFull: plan.preservedFull,
				error: ""
			};
		}
		final writeErr = writeStringAtomic(targetPath, plan.content, MODE_0644, filename);
		if (writeErr != null) {
			return {
				ok: false,
				created: false,
				changed: false,
				preservedFull: plan.preservedFull,
				error: writeErr
			};
		}
		return {
			ok: true,
			created: plan.created,
			changed: true,
			preservedFull: plan.preservedFull,
			error: ""
		};
	}

	/**
		Stages `.beads/`, the agents file, and `.gitignore` (when present) and
		creates the initial bootstrap git commit with `-c core.hooksPath=` and
		`--no-verify` so installed hooks never self-deadlock while init holds
		the exclusive workspace gate (`cmd/bd/init.go:2129-2175`).

		@param directory Optional `-C` directory override.
		@param agentsFile Agents filename to stage when present.
		@return `null` on success or nothing-to-commit, or a warning message.
	**/
	public static function commitBeadsInitFiles(directory:String, agentsFile:String):Null<String> {
		final workDir = effectiveWorkDir(directory);
		final addBeads = gitCmd(directory, ["add", ".beads/"]).combinedOutput();
		if (addBeads.value2 != null)
			return null;

		final extras = [agentsFile, ".gitignore"];
		for (rel in extras) {
			if (rel == "")
				continue;
			final full = workDir != "" ? FilepathPkg.join(workDir, rel) : rel;
			if (OsPkg.stat(full).value2 == null)
				gitCmd(directory, ["add", rel]).run();
		}

		final commit = gitCmd(directory, [
			"-c",
			"core.hooksPath=",
			"commit",
			"--no-verify",
			"-m",
			"bd init: initialize beads issue tracking"
		]).combinedOutput();
		if (commit.value2 != null) {
			final out = BytesPkg.newBuffer(commit.value1).stringValue();
			if (out.indexOf("nothing to commit") >= 0 || out.indexOf("nothing added to commit") >= 0)
				return null;
			return 'Warning: failed to commit beads files: ${commit.value2.message}';
		}
		return null;
	}

	/**
		Resolves the configured JSONL import path under `beadsDir`
		(`import.path` from config.yaml, defaulting to `"issues.jsonl"`).

		@param beadsDir Target `.beads` directory.
		@param config Layered config for the workspace.
		@return Full path to the JSONL file.
	**/
	public static function configuredImportJsonlPath(beadsDir:String, config:LayeredConfig):String {
		final configured = goTrimSpace(config.getString("import.path"));
		final rel = configured != "" ? configured : "issues.jsonl";
		return FilepathPkg.isAbs(rel) ? rel : FilepathPkg.join(beadsDir, rel);
	}

	/**
		Imports issues and memories from a local JSONL file into an embedded
		Dolt database by reusing Wave 2 `ImportStreamReader`, `ImportRules`,
		`SqlImportWriter`, and `EmbeddedWriteAccess`.

		@param beadsDir Target `.beads` directory.
		@param databaseName Target Dolt database name.
		@param jsonlPath Path to the JSONL file.
		@param actor Actor name for imported audit records.
		@param yamlCustomStatuses Configured custom statuses from `config.yaml`.
		@param yamlCustomTypes Configured custom types from `config.yaml`.
		@return Count of imported issues/memories and any skipped-dependency warnings.
	**/
	public static function importLocalJsonl(beadsDir:String, databaseName:String, jsonlPath:String, actor:String, yamlCustomStatuses:Array<String>,
			yamlCustomTypes:Array<String>):StoreResult<LocalJsonlImportResult> {
		final parsed = switch ImportStreamReader.parseFile(jsonlPath) {
			case Failure(message):
				return Failure(message);
			case Success(records):
				records;
		};

		final dirtyTables = new Map<String, Bool>();
		final warnings = new Array<String>();
		var importedMemories = 0;

		if (parsed.memories.length > 0) {
			switch EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> SqlImportWriter.writeMemoriesInTx(tx, parsed.memories), "") {
				case Failure(message):
					return Failure(message);
				case Success(count):
					importedMemories = count;
					dirtyTables.set("config", true);
			}
		}

		var created = 0;
		final issues = parsed.issues;
		if (issues.length > 0) {
			if (issues.length <= ImportRules.DEFAULT_CHUNK_SIZE) {
				switch EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> SqlImportWriter.importBatchInTx(tx, {
					issues: issues,
					actor: actor,
					rejectStaleUpserts: false,
					conflictSkip: false,
					yamlCustomStatuses: yamlCustomStatuses,
					yamlCustomTypes: yamlCustomTypes
				}), "") {
					case Failure(message):
						return Failure(message);
					case Success(res):
						created = res.assignedIds.length;
						for (t in res.dirtyTables)
							dirtyTables.set(t, true);
						for (s in res.skippedDependencies)
							warnings.push(s);
				}
			} else {
				final mixed = ImportRules.filterMixedBucketDependencies(issues);
				for (s in mixed.skipped)
					warnings.push(s);
				final chunkSize = ImportRules.DEFAULT_CHUNK_SIZE;
				final plan = ImportRules.planChunkedImport(mixed.issues, chunkSize);
				final total = plan.phase1Issues.length;
				var start = 0;
				while (start < total) {
					final end = start + chunkSize < total ? start + chunkSize : total;
					if (start > 0)
						ImportStreamReader.sleepMs(ImportRules.INTER_CHUNK_PAUSE_MS);
					final slice = plan.phase1Issues.slice(start, end);
					switch EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> SqlImportWriter.importBatchInTx(tx, {
						issues: slice,
						actor: actor,
						rejectStaleUpserts: false,
						conflictSkip: false,
						yamlCustomStatuses: yamlCustomStatuses,
						yamlCustomTypes: yamlCustomTypes
					}), "") {
						case Failure(message):
							return Failure(message);
						case Success(res):
							created += res.assignedIds.length;
							for (t in res.dirtyTables)
								dirtyTables.set(t, true);
							for (s in res.skippedDependencies)
								warnings.push(s);
					}
					start += chunkSize;
				}
				final depRows = [for (d in plan.deferred) ImportRules.stripForDeferredDeps(d.issue, d.deps)];
				var depStart = 0;
				while (depStart < depRows.length) {
					final depEnd = depStart + chunkSize < depRows.length ? depStart + chunkSize : depRows.length;
					ImportStreamReader.sleepMs(ImportRules.INTER_CHUNK_PAUSE_MS);
					final slice = depRows.slice(depStart, depEnd);
					switch EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> SqlImportWriter.importBatchInTx(tx, {
						issues: slice,
						actor: actor,
						rejectStaleUpserts: false,
						conflictSkip: true,
						yamlCustomStatuses: yamlCustomStatuses,
						yamlCustomTypes: yamlCustomTypes
					}), "") {
						case Failure(message):
							return Failure(message);
						case Success(res):
							for (t in res.dirtyTables)
								dirtyTables.set(t, true);
							for (s in res.skippedDependencies)
								warnings.push(s);
					}
					depStart += chunkSize;
				}
			}
		}

		final tables = [for (t in dirtyTables.keys()) t];
		tables.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		if (tables.length > 0) {
			final msg = ImportRules.formatCommitMessage(created, importedMemories, FilepathPkg.base(jsonlPath));
			switch EmbeddedWriteAccess.commitPendingTables(beadsDir, databaseName, tables, msg, "") {
				case Success(_):
				case Failure(message):
					if (message.toLowerCase().indexOf("nothing to commit") < 0)
						return Failure('commit: $message');
			}
		}

		return Success({created: created, memories: importedMemories, warnings: warnings});
	}

	/**
		Detects the right `bd bootstrap` action for `beadsDir` and its metadata,
		matching upstream precedence (`cmd/bd/bootstrap.go:detectBootstrapAction`):
		1. Existing local database (`embeddeddolt/` non-empty) -> `"none"`
		2. Configured `sync.remote` (rejecting git code-repo URLs) -> `"sync"`
		3. Git `origin` advertising `refs/dolt/data` -> `"sync"`
		4. Non-empty `.beads/backup/issues.jsonl` -> `"restore"`
		5. `.beads/issues.jsonl` present -> `"jsonl-import"`
		6. Otherwise -> `"init"`

		@param directory Optional `-C` directory override.
		@param beadsDir Target `.beads` directory.
		@param metadata Decoded `metadata.json` fields (may be empty).
		@param config Layered config for `beadsDir`.
		@return Structured `BootstrapPlan` plus an optional stderr warning.
	**/
	public static function detectBootstrapAction(directory:String, beadsDir:String, metadata:Map<String, String>, config:LayeredConfig):BootstrapDetectResult {
		final dbName = resolveBootstrapDbName(metadata);
		final embeddedPath = FilepathPkg.join(beadsDir, "embeddeddolt");

		// 1. Existing local embedded Dolt database takes precedence (GH#5037).
		final embStat = OsPkg.stat(embeddedPath);
		if (embStat.value2 == null && embStat.value1 != null && embStat.value1.isDir()) {
			final rd = OsPkg.readDir(embeddedPath);
			if (rd.value2 == null && rd.value1.length > 0) {
				return {
					plan: {
						action: "none",
						reason: 'Database already exists at $embeddedPath',
						beadsDir: beadsDir,
						database: dbName,
						syncRemote: "",
						backupDir: "",
						jsonlFile: "",
						hasExisting: true
					},
					warning: ""
				};
			}
		}

		// 2. Configured sync.remote (or deprecated sync.git-remote).
		var syncRemote = goTrimSpace(config.getString("sync.remote"));
		if (syncRemote == "")
			syncRemote = goTrimSpace(config.getString("sync.git-remote"));
		if (syncRemote != "") {
			if (InitRules.isGitCodeRepoUrl(syncRemote)) {
				return {
					plan: {
						action: "none",
						reason: 'sync.remote ${Json.stringify(syncRemote)} rejected: git code-repository URL (not a Dolt remote)',
						beadsDir: beadsDir,
						database: dbName,
						syncRemote: "",
						backupDir: "",
						jsonlFile: "",
						hasExisting: false
					},
					warning: 'error: sync.remote ${Json.stringify(syncRemote)} looks like a git code-repository URL, not a Dolt remote — skipping clone\n'
				};
			}
			return {
				plan: {
					action: "sync",
					reason: 'sync.remote configured — will clone from $syncRemote',
					beadsDir: beadsDir,
					database: dbName,
					syncRemote: syncRemote,
					backupDir: "",
					jsonlFile: "",
					hasExisting: false
				},
				warning: ""
			};
		}

		// 3. Auto-detect git origin advertising refs/dolt/data.
		if (isGitRepo(directory) && !isBareGitRepo(directory)) {
			final originUrl = gitOriginGetUrl(directory);
			if (originUrl != "") {
				final probe = gitRemoteHasDoltDataRefStatus(directory, originUrl);
				if (probe.error == null && probe.hasData) {
					return {
						plan: {
							action: "sync",
							reason: 'Found Dolt data on git origin (refs/dolt/data) — will clone from $originUrl',
							beadsDir: beadsDir,
							database: dbName,
							syncRemote: normalizeRemoteUrl(originUrl),
							backupDir: "",
							jsonlFile: "",
							hasExisting: false
						},
						warning: ""
					};
				}
			}
		}

		// 4. Backup JSONL files (.beads/backup/issues.jsonl non-empty).
		final backupDir = FilepathPkg.join(beadsDir, "backup");
		final backupIssues = FilepathPkg.join(backupDir, "issues.jsonl");
		final bStat = OsPkg.stat(backupIssues);
		if (bStat.value2 == null && bStat.value1 != null && StrconvPkg.formatInt(bStat.value1.size(), 10) != "0") {
			return {
				plan: {
					action: "restore",
					reason: 'Backup files found — will restore from $backupDir',
					beadsDir: beadsDir,
					database: dbName,
					syncRemote: "",
					backupDir: backupDir,
					jsonlFile: "",
					hasExisting: false
				},
				warning: ""
			};
		}

		// 5. Git-tracked JSONL (.beads/issues.jsonl exists).
		final gitJsonl = FilepathPkg.join(beadsDir, "issues.jsonl");
		if (OsPkg.stat(gitJsonl).value2 == null) {
			return {
				plan: {
					action: "jsonl-import",
					reason: 'Git-tracked issues.jsonl found — will import from $gitJsonl',
					beadsDir: beadsDir,
					database: dbName,
					syncRemote: "",
					backupDir: "",
					jsonlFile: gitJsonl,
					hasExisting: false
				},
				warning: ""
			};
		}

		// 6. Fresh local initialization.
		return {
			plan: {
				action: "init",
				reason: "No existing database, remote, or backup — will create fresh database",
				beadsDir: beadsDir,
				database: dbName,
				syncRemote: "",
				backupDir: "",
				jsonlFile: "",
				hasExisting: false
			},
			warning: ""
		};
	}

	/** Resolves the Dolt database name from metadata fields, defaulting to `"beads"`. */
	public static function resolveBootstrapDbName(metadata:Map<String, String>):String {
		final db = goTrimSpace(fieldOrEmpty(metadata, "dolt_database"));
		return db != "" ? db : "beads";
	}

	/** Adds missing `patterns` to `.git/info/exclude` atomically under `header`, refusing symlinks. */
	static function addExcludePatterns(directory:String, header:String, patterns:Array<String>):Null<String> {
		final excludePath = resolveGitExcludePath(directory);
		if (excludePath == null)
			return null;
		final infoDir = FilepathPkg.dir(excludePath);
		final dirLinkErr = refuseSymlink(infoDir);
		if (dirLinkErr != null)
			return dirLinkErr;
		final mkErr = OsPkg.mkdirAll(infoDir, FsPkg.fileMode(MODE_0755));
		if (mkErr != null)
			return 'failed to create git info directory: ${mkErr.text()}';
		final linkErr = refuseSymlink(excludePath);
		if (linkErr != null)
			return linkErr;
		final existing = switch readRegularFileBounded(excludePath, MAX_INIT_TEXT_FILE_BYTES) {
			case Failure(err): return 'failed to read git exclude file: $err';
			case Success(null): "";
			case Success(content): content;
		};
		final merged = InitRules.mergeExcludePatterns(existing, header, patterns);
		if (merged.added.length == 0)
			return null;
		return writeStringAtomic(excludePath, merged.content, MODE_0644, "git exclude file");
	}

	/** Reads `path` only when `os.Lstat` confirms a non-symlink regular file within `maxBytes`. */
	static function readRegularFileBounded(path:String, maxBytes:Int):StoreResult<Null<String>> {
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
		return Success(raw);
	}

	/** Refuses symlinks at `path` and atomically writes `content` with `modeBits`. */
	static function writeStringAtomic(path:String, content:String, modeBits:Int, label:String):Null<String> {
		final linkErr = refuseSymlink(path);
		if (linkErr != null)
			return linkErr;
		return switch AtomicFileWriter.writeString(path, content, modeBits) {
			case AtomicWritten: null;
			case AtomicCreateFailed(message) | AtomicWriteFailed(message) | AtomicFinalizeFailed(message):
				'failed to write $label: $message';
		};
	}

	/** Resolves `<git-common-dir>/info/exclude` so worktrees share the main repo's exclude file. */
	static function resolveGitExcludePath(directory:String):Null<String> {
		final res = gitCmd(directory, ["rev-parse", "--git-common-dir"]).output();
		if (res.value2 != null)
			return null;
		final gitDir = goTrimSpace(BytesPkg.newBuffer(res.value1).stringValue());
		if (gitDir == "")
			return null;
		final workDir = effectiveWorkDir(directory);
		final absGitDir = resolveRelative(workDir, gitDir);
		return FilepathPkg.join(absGitDir, "info", "exclude");
	}

	/** Canonicalizes a git remote URL identically to `internal/beads/fingerprint.go:canonicalizeGitURL`. */
	static function canonicalizeGitUrl(rawUrl:String):String {
		final trimmed = goTrimSpace(rawUrl);
		if (trimmed.indexOf("://") >= 0) {
			final parsed = UrlPkg.parse(trimmed);
			if (parsed.value2 != null || parsed.value1 == null)
				return "";
			final u = parsed.value1;
			final host = stripDefaultPort(u.host.toLowerCase());
			var path = u.path;
			while (StringTools.endsWith(path, "/"))
				path = path.substr(0, path.length - 1);
			if (StringTools.endsWith(path, ".git"))
				path = path.substr(0, path.length - 4);
			return host + path;
		}
		final colon = trimmed.indexOf(":");
		final slash = trimmed.indexOf("/");
		if (colon > 0 && (slash < 0 || colon < slash)) {
			if (!(colon == 1 && trimmed.length > 2 && (trimmed.charAt(2) == "/" || trimmed.charAt(2) == "\\"))) {
				var hostPart = trimmed.substr(0, colon);
				var pathPart = trimmed.substr(colon + 1);
				final at = hostPart.lastIndexOf("@");
				if (at >= 0)
					hostPart = hostPart.substr(at + 1);
				while (StringTools.endsWith(pathPart, "/"))
					pathPart = pathPart.substr(0, pathPart.length - 1);
				if (StringTools.endsWith(pathPart, ".git"))
					pathPart = pathPart.substr(0, pathPart.length - 4);
				if (!StringTools.startsWith(pathPart, "/"))
					pathPart = "/" + pathPart;
				return hostPart.toLowerCase() + pathPart;
			}
		}
		return StringTools.replace(FilepathPkg.clean(trimmed), "\\", "/");
	}

	/** Removes standard default ports (`:22`, `:80`, `:443`) from a lowercase URL host string. */
	static function stripDefaultPort(host:String):String {
		final colon = host.lastIndexOf(":");
		if (colon < 0 || host.indexOf("]") > colon)
			return host;
		final port = host.substr(colon + 1);
		if (port == "22" || port == "80" || port == "443")
			return host.substr(0, colon);
		return host;
	}

	/** Builds a `git` subprocess command anchored to `directory` when supplied. */
	static function gitCmd(directory:String, args:Array<String>):beadshx.nativeextern.exec.Cmd {
		final cmd = ExecPkg.command("git", ...args);
		final workDir = effectiveWorkDir(directory);
		if (workDir != "")
			cmd.dir = workDir;
		return cmd;
	}

	/** Resolves `path` relative to `base` when it is not already absolute. */
	static function resolveRelative(base:String, path:String):String {
		if (FilepathPkg.isAbs(path))
			return FilepathPkg.clean(path);
		return base != "" ? FilepathPkg.clean(FilepathPkg.join(base, path)) : FilepathPkg.clean(path);
	}

	/** Returns the current process environment with `key` set to `value`. */
	static function envWithOverride(key:String, value:String):go.NativeStringSlice {
		final current = OsPkg.environ();
		final out = new Array<String>();
		final prefix = '$key=';
		for (i in 0...current.length) {
			final entry = current[i];
			if (!StringTools.startsWith(entry, prefix))
				out.push(entry);
		}
		out.push('$key=$value');
		return go.NativeStringSlice.fromArray(out);
	}

	/** Returns the map value for `key`, or `""` when the key is missing or null. */
	static function fieldOrEmpty(fields:Map<String, String>, key:String):String {
		final v = fields.get(key);
		return v == null ? "" : v;
	}
}
