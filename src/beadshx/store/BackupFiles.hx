package beadshx.store;

import beadshx.cli.BackupView.BackupStateRecord;
import beadshx.cli.BackupView.DEFAULT_DOLT_BACKUP_NAME;
import beadshx.cli.BackupView.DoltBackupConfigRecord;
import beadshx.cli.BackupView.DoltBackupStateRecord;
import beadshx.cli.BackupView.ZERO_BACKUP_TIMESTAMP;
import beadshx.cli.BackupView.encodeBackupStateJson;
import beadshx.cli.BackupView.encodeDoltBackupConfigJson;
import beadshx.cli.BackupView.encodeDoltBackupStateJson;
import beadshx.cli.BackupView.encodeMetadataConfigJson;
import beadshx.cli.BackupView.formatBackupDirNotFoundError;
import beadshx.cli.BackupView.parseBackupStateJson;
import beadshx.cli.BackupView.parseDoltBackupConfigJson;
import beadshx.cli.BackupView.parseDoltBackupStateJson;
import beadshx.cli.BackupView.resolveDoltBackupUrl;
import beadshx.config.ConfigShow.WorkspaceMetadataFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.AtomicFileWriter.AtomicWriteOutcome;
import beadshx.workspace.WorkspaceGateRules.modeTextIsSymlink;
import haxe.Int64;

/**
	Filesystem, atomic JSON state, timestamp, and directory-sizing helpers for
	`bd backup` and post-run auto-backup (`cmd/bd/backup_export.go`,
	`cmd/bd/backup_dolt.go`, `internal/storage/directory_size.go`).

	Why: isolates all OS file I/O (`0700` directory creation, `0600` atomic JSON
	writes, non-symlink-following directory size walk, and Go `time` formatting)
	from pure rendering logic in `BackupView.hx`.
**/
@:goNative
final class BackupFiles {
	/** Mode `0o700` for backup directories (`cmd/bd/backup_export.go:39`, `:50`). */
	static inline final BACKUP_DIR_MODE = 448;

	/** Mode `0o600` for backup JSON metadata files (`AtomicFileWriter.writeString(..., 384)`). */
	static inline final BACKUP_FILE_MODE = 384;

	/** Go `time.RFC3339` layout used in human and Dolt JSON status displays. */
	static inline final RFC3339_LAYOUT = "2006-01-02T15:04:05Z07:00";

	/** Go `time.RFC3339Nano` layout matching `time.Time.MarshalJSON`. */
	static inline final RFC3339_NANO_LAYOUT = "2006-01-02T15:04:05.999999999Z07:00";

	/**
		Resolves and creates (`0700`) the backup directory (`backupDir`,
		`cmd/bd/backup_export.go:28-54`).

		When `gitRepoSetting` is non-empty, expands leading `~/` and checks
		`<gitRepo>/.git`. If valid, creates and returns `<gitRepo>/backup`;
		otherwise warns via `warnStderr` and falls back to `<beadsDir>/backup`.

		@param beadsDir Active `.beads` directory path.
		@param gitRepoSetting Value of `backup.git-repo` from layered config.
		@param warnStderr Callback receiving warning text (including newline).
		@param workDir Optional `-C` working directory override (empty uses process CWD).
		@return Created backup directory path, or a failure message.
	**/
	public static function resolveBackupDir(beadsDir:String, gitRepoSetting:String, warnStderr:String->Void, workDir:String = ""):StoreResult<String> {
		if (gitRepoSetting != "") {
			var gitRepo = gitRepoSetting;
			if (StringTools.startsWith(gitRepo, "~/"))
				gitRepo = FilepathPkg.join(userHomeDirOrEmpty(), gitRepo.substr(2));
			final resolvedRepo = (workDir != "" && !FilepathPkg.isAbs(gitRepo)) ? FilepathPkg.join(workDir, gitRepo) : gitRepo;
			final gitStat = OsPkg.stat(FilepathPkg.join(resolvedRepo, ".git"));
			if (gitStat.value2 != null) {
				warnStderr('Warning: backup.git-repo ${gitRepo} is not a git repo, falling back to .beads/backup\n');
			} else {
				final dir = FilepathPkg.join(resolvedRepo, "backup");
				return ensureSafeBackupDir(dir, "failed to create backup dir in git-repo");
			}
		}
		if (beadsDir == "")
			return Failure("no active beads workspace found");
		final dir = FilepathPkg.join(beadsDir, "backup");
		return ensureSafeBackupDir(dir, "failed to create backup directory");
	}

	/**
		Loads `<dir>/backup_state.json`, returning a zero watermark record when
		the file does not exist (`loadBackupState`, `cmd/bd/backup_export.go:57-71`).

		@param dir Resolved backup directory path.
		@return Parsed watermark state, or a read/parse error message.
	**/
	public static function loadBackupState(dir:String):StoreResult<BackupStateRecord> {
		final path = FilepathPkg.join(dir, "backup_state.json");
		final read = OsPkg.readFile(path);
		final readErr = read.value2;
		if (readErr != null) {
			if (OsPkg.isNotExist(readErr))
				return Success({lastDoltCommit: "", timestamp: ZERO_BACKUP_TIMESTAMP});
			return Failure('failed to read backup state: ${readErr.text()}');
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		return switch parseBackupStateJson(raw) {
			case Failure(message): Failure('failed to parse backup state: ${message}');
			case Success(state): Success(state);
		};
	}

	/**
		Atomically writes `<dir>/backup_state.json` with mode `0600`
		(`saveBackupState`, `cmd/bd/backup_export.go:74-80`).

		@param dir Resolved backup directory path.
		@param state Watermark state to write.
		@return `Success(true)` on commit, or a failure message.
	**/
	public static function saveBackupState(dir:String, state:BackupStateRecord):StoreResult<Bool> {
		final path = FilepathPkg.join(dir, "backup_state.json");
		return writeAtomic0600(path, encodeBackupStateJson(state));
	}

	/**
		Atomically writes `<beadsDir>/dolt-backup.json` with mode `0600`
		(`saveDoltBackupConfig`, `cmd/bd/backup_dolt.go:239-254`).

		@param beadsDir Active `.beads` directory path.
		@param backupUrl Resolved backup destination URL.
		@return `Success(true)` on commit, or a failure message.
	**/
	public static function saveDoltBackupConfig(beadsDir:String, backupUrl:String):StoreResult<Bool> {
		final path = FilepathPkg.join(beadsDir, "dolt-backup.json");
		final payload = encodeDoltBackupConfigJson({
			backupUrl: backupUrl,
			backupName: DEFAULT_DOLT_BACKUP_NAME,
			createdAt: nowUtcRfc3339Nano()
		});
		return writeAtomic0600(path, payload);
	}

	/**
		Loads `<beadsDir>/dolt-backup.json`, returning `Success(null)` when absent
		(`loadDoltBackupConfig`, `cmd/bd/backup_dolt.go:256-273`).

		@param beadsDir Active `.beads` directory path.
		@return Parsed destination config, `null` if absent, or a failure message.
	**/
	public static function loadDoltBackupConfig(beadsDir:String):StoreResult<Null<DoltBackupConfigRecord>> {
		final path = FilepathPkg.join(beadsDir, "dolt-backup.json");
		final read = OsPkg.readFile(path);
		final readErr = read.value2;
		if (readErr != null) {
			if (OsPkg.isNotExist(readErr))
				return Success(null);
			return Failure(readErr.text());
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		return switch parseDoltBackupConfigJson(raw) {
			case Failure(message): Failure(message);
			case Success(cfg): Success(cfg);
		};
	}

	/**
		Atomically writes `<beadsDir>/dolt-backup-state.json` with mode `0600`
		(`updateDoltBackupState`, `cmd/bd/backup_dolt.go:275-289`).

		@param beadsDir Active `.beads` directory path.
		@param durationText Go `time.Duration.String()` text for the completed sync.
		@return `Success(true)` on commit, or a failure message.
	**/
	public static function saveDoltBackupState(beadsDir:String, durationText:String):StoreResult<Bool> {
		final path = FilepathPkg.join(beadsDir, "dolt-backup-state.json");
		final payload = encodeDoltBackupStateJson({
			lastSync: nowUtcRfc3339Nano(),
			duration: durationText
		});
		return writeAtomic0600(path, payload);
	}

	/**
		Loads `<beadsDir>/dolt-backup-state.json`, returning `Success(null)` when
		absent (`loadDoltBackupState`, `cmd/bd/backup_dolt.go:291-308`).

		@param beadsDir Active `.beads` directory path.
		@return Parsed last-sync state, `null` if absent, or a failure message.
	**/
	public static function loadDoltBackupState(beadsDir:String):StoreResult<Null<DoltBackupStateRecord>> {
		final path = FilepathPkg.join(beadsDir, "dolt-backup-state.json");
		final read = OsPkg.readFile(path);
		final readErr = read.value2;
		if (readErr != null) {
			if (OsPkg.isNotExist(readErr))
				return Success(null);
			return Failure(readErr.text());
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		return switch parseDoltBackupStateJson(raw) {
			case Failure(message): Failure(message);
			case Success(state): Success(state);
		};
	}

	/**
		Best-effort removal of `.beads/dolt-backup.json` and
		`.beads/dolt-backup-state.json` (`cmd/bd/backup_dolt.go:440-446`).

		@param beadsDir Active `.beads` directory path.
	**/
	public static function removeDoltBackupFiles(beadsDir:String):Void {
		OsPkg.remove(FilepathPkg.join(beadsDir, "dolt-backup.json"));
		OsPkg.remove(FilepathPkg.join(beadsDir, "dolt-backup-state.json"));
	}

	/**
		Verifies that a backup restore source directory exists on disk, resolving
		a relative path against `-C <workDir>` while preserving the user-supplied
		`dir` text in any not-found error (`validateBackupRestoreDir`,
		`cmd/bd/backup_restore.go:161-166`).

		@param dir Backup directory path passed by the user or resolved via `resolveBackupDir`.
		@param workDir Optional `-C` working directory override (empty uses process CWD).
		@return Resolved path to pass to the storage restore driver, or upstream's not-found error.
	**/
	public static function validateBackupRestoreDir(dir:String, workDir:String = ""):StoreResult<String> {
		final resolved = (workDir != "" && !FilepathPkg.isAbs(dir)) ? FilepathPkg.join(workDir, dir) : dir;
		final stat = OsPkg.stat(resolved);
		final statErr = stat.value2;
		if (statErr != null && OsPkg.isNotExist(statErr))
			return Failure(formatBackupDirNotFoundError(dir));
		return Success(resolved);
	}

	/**
		Updates `project_id` in `<beadsDir>/metadata.json` to match `dbProjectId`
		after a `--force` restore (`syncProjectIDFromDB`, `cmd/bd/backup_restore.go:135-159`).

		Preserves all other `metadata.json` fields and writes atomically with
		mode `0600`. Returns `Success(false)` without writing when `dbProjectId`
		is empty, `metadata.json` is absent, or `project_id` already matches.

		@param beadsDir Active `.beads` directory path.
		@param dbProjectId Restored `_project_id` read from the database.
		@return `Success(true)` if updated, `Success(false)` if unchanged, or an error message.
	**/
	public static function syncMetadataProjectId(beadsDir:String, dbProjectId:String):StoreResult<Bool> {
		if (dbProjectId == "")
			return Success(false);
		return switch readMetadataFields(beadsDir) {
			case MetadataAbsent:
				Success(false);
			case MetadataFieldsUndecodable(error):
				Failure(error);
			case MetadataFieldsUnsupported | MetadataFieldsLegacyOnly:
				Failure("cannot update legacy or unsupported metadata.json");
			case MetadataFields(fields):
				if (fields.get("project_id") == dbProjectId)
					return Success(false);
				final encoded = encodeMetadataConfigJson(fields, dbProjectId, path -> FilepathPkg.isAbs(path));
				writeAtomic0600(FilepathPkg.join(beadsDir, "metadata.json"), encoded);
		};
	}

	/**
		Resolves a user-provided path or remote URL to a Dolt backup URL using OS
		home-directory and `filepath.Abs` resolution, honoring `-C <baseDir>`
		when `baseDir` is non-empty and `raw` is a relative filesystem path.

		@param raw Raw path or URL argument from `bd backup init <path>`.
		@param baseDir Optional `-C` working directory override (empty uses process CWD).
		@return Resolved Dolt backup URL.
	**/
	public static function resolveDoltBackupUrlNative(raw:String, baseDir:String = ""):String {
		return resolveDoltBackupUrl(raw, userHomeDirOrEmpty(), (left, right) -> FilepathPkg.join(left, right), path -> {
			final candidate = (baseDir != "" && !FilepathPkg.isAbs(path)) ? FilepathPkg.join(baseDir, path) : path;
			final resolved = FilepathPkg.abs(candidate);
			resolved.value2 == null ? resolved.value1 : candidate;
		});
	}

	/**
		Measures the total byte size of regular files under `root` without
		following descendant symbolic links (`MeasureDirectorySize`,
		`internal/storage/directory_size.go:18-66`).

		Resolves symlinks on `root` itself, verifies it is a directory, tolerates
		descendants disappearing mid-walk (`ENOENT`), and rejects missing roots,
		non-directory roots, permission errors, and 64-bit integer overflow.

		@param root Directory path to measure.
		@return Total regular-file byte count, or a failure message.
	**/
	public static function measureDirectorySize(root:String):StoreResult<Int64> {
		if (root == "")
			return Failure("directory path is empty");
		final resolved = FilepathPkg.evalSymlinks(root);
		final resolveErr = resolved.value2;
		if (resolveErr != null)
			return Failure(resolveErr.toString());
		final stat = OsPkg.stat(resolved.value1);
		final statErr = stat.value2;
		if (statErr != null)
			return Failure(statErr.text());
		final statInfo = stat.value1;
		if (statInfo == null || !statInfo.isDir())
			return Failure('${root} is not a directory');
		return walkDirectorySize(resolved.value1, true);
	}

	/**
		Returns the current UTC timestamp formatted with Go's `time.RFC3339Nano`.
	**/
	public static function nowUtcRfc3339Nano():String {
		return TimePkg.now().utc().format(RFC3339_NANO_LAYOUT);
	}

	/**
		Formats an RFC3339 / RFC3339Nano timestamp string as Go's `time.RFC3339`
		(whole seconds, preserving timezone offset).

		@param raw Timestamp string stored in JSON state.
		@return RFC3339-formatted timestamp, or `raw` if unparseable.
	**/
	public static function formatTimestampRfc3339(raw:String):String {
		final parsed = TimePkg.parse(RFC3339_NANO_LAYOUT, raw);
		if (parsed.value2 != null)
			return raw;
		return parsed.value1.format(RFC3339_LAYOUT);
	}

	/**
		Normalizes an RFC3339 / RFC3339Nano timestamp string to Go's
		`time.Time.MarshalJSON` (`time.RFC3339Nano`) representation.

		@param raw Timestamp string stored in JSON state.
		@return Canonical RFC3339Nano string, or `ZERO_BACKUP_TIMESTAMP` if empty/invalid.
	**/
	public static function formatTimestampRfc3339Nano(raw:String):String {
		if (raw == "")
			return ZERO_BACKUP_TIMESTAMP;
		final parsed = TimePkg.parse(RFC3339_NANO_LAYOUT, raw);
		if (parsed.value2 != null)
			return raw;
		return parsed.value1.format(RFC3339_NANO_LAYOUT);
	}

	/**
		Reports whether a stored timestamp represents Go's zero `time.Time`.

		@param raw Timestamp string stored in JSON state.
		@return `true` if empty, unparseable, or `time.Time.IsZero()`.
	**/
	public static function isTimestampZero(raw:String):Bool {
		if (raw == "")
			return true;
		final parsed = TimePkg.parse(RFC3339_NANO_LAYOUT, raw);
		return parsed.value2 != null || parsed.value1.isZero();
	}

	/**
		Returns elapsed seconds since a stored RFC3339 / RFC3339Nano timestamp.

		@param raw Timestamp string stored in JSON state.
		@return Elapsed seconds from `time.Since(ts).Seconds()`.
	**/
	public static function elapsedSecondsSince(raw:String):Float {
		final parsed = TimePkg.parse(RFC3339_NANO_LAYOUT, raw);
		if (parsed.value2 != null)
			return 0.0;
		return TimePkg.since(parsed.value1).seconds();
	}

	/**
		Returns `time.Since(ts).Round(time.Second).String()` for human status lines.

		@param raw Timestamp string stored in JSON state.
		@return Rounded duration string (e.g. `"5s"`, `"2m10s"`).
	**/
	public static function sinceRoundedSeconds(raw:String):String {
		final parsed = TimePkg.parse(RFC3339_NANO_LAYOUT, raw);
		if (parsed.value2 != null)
			return "0s";
		final oneSecond = TimePkg.parseDuration("1s").value1;
		return TimePkg.since(parsed.value1).round(oneSecond).toString();
	}

	/**
		Parses a Viper duration setting string matching `spf13/cast.ToDuration`:
		accepts Go `time.ParseDuration` strings (e.g. `"15m"`, `"30s"`) and bare
		integer nanosecond strings, returning `0s` when unparseable.

		@param raw Raw string read from layered config (`backup.interval`).
		@return Parsed Go `time.Duration` value.
	**/
	public static function parseViperDuration(raw:String):Duration {
		if (raw == "")
			return TimePkg.duration(0);
		final direct = TimePkg.parseDuration(raw);
		if (direct.value2 == null)
			return direct.value1;
		if (!containsDurationUnit(raw)) {
			final nanos = TimePkg.parseDuration(raw + "ns");
			if (nanos.value2 == null)
				return nanos.value1;
		}
		return TimePkg.duration(0);
	}

	/**
		Formats a Viper duration setting string as Go's `time.Duration.String()`
		(for example `"15m"` becomes `"15m0s"`).

		@param raw Raw string read from `backup.interval`.
		@return Canonical Go duration string.
	**/
	public static function formatConfigInterval(raw:String):String {
		return parseViperDuration(raw).toString();
	}

	/**
		Returns `duration.Round(time.Millisecond).String()` for `bd backup sync`
		human output (`cmd/bd/backup_dolt.go:179`).

		@param duration Measured sync duration.
		@return Duration string rounded to the nearest millisecond.
	**/
	public static function durationRoundMillisString(duration:Duration):String {
		final oneMilli = TimePkg.parseDuration("1ms").value1;
		return duration.round(oneMilli).toString();
	}

	/** Recursively sums regular file sizes under `dir` without following symlinks. */
	static function walkDirectorySize(dir:String, isRoot:Bool):StoreResult<Int64> {
		final listing = OsPkg.readDir(dir);
		final listErr = listing.value2;
		if (listErr != null) {
			if (!isRoot && OsPkg.isNotExist(listErr))
				return Success(Int64.ofInt(0));
			return Failure(listErr.text());
		}
		final entries = listing.value1;
		final maxInt64 = Int64.make(0x7FFFFFFF, 0xFFFFFFFF);
		var total = Int64.ofInt(0);
		for (index in 0...entries.length) {
			final entry = entries[index];
			final childPath = FilepathPkg.join(dir, entry.name());
			final stat = entry.info();
			final statErr = stat.value2;
			if (statErr != null) {
				if (OsPkg.isNotExist(statErr))
					continue;
				return Failure(statErr.text());
			}
			final info = stat.value1;
			if (info == null)
				return Failure('walk returned no file information for ${childPath}');
			if (info.isDir()) {
				switch walkDirectorySize(childPath, false) {
					case Failure(message):
						return Failure(message);
					case Success(subSize):
						if (subSize > maxInt64 - total)
							return Failure('directory size overflows int64 at ${childPath}');
						total = total + subSize;
				}
			} else if (info.mode().isRegular()) {
				final fileSize = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
				if (fileSize < Int64.ofInt(0) || fileSize > maxInt64 - total)
					return Failure('directory size overflows int64 at ${childPath}');
				total = total + fileSize;
			}
		}
		return Success(total);
	}

	/**
		Ensures `dir` exists (`0700`) and is not a live or dangling symbolic link,
		failing closed on any symlink or non-`ENOENT` `lstat` error.
	**/
	static function ensureSafeBackupDir(dir:String, errorPrefix:String):StoreResult<String> {
		final cleaned = FilepathPkg.clean(dir);
		final lstat = OsPkg.lstat(cleaned);
		final lstatErr = lstat.value2;
		if (lstatErr == null) {
			final info = lstat.value1;
			if (info != null && modeTextIsSymlink(info.mode().toString()))
				return Failure('${cleaned} is a symlink; refusing to follow symbolic link');
			if (info != null && !info.isDir())
				return Failure('${cleaned} is not a directory');
			return Success(dir);
		}
		if (!OsPkg.isNotExist(lstatErr))
			return Failure('failed to stat backup directory: ${lstatErr.text()}');
		final mkErr = OsPkg.mkdirAll(dir, FsPkg.fileMode(BACKUP_DIR_MODE));
		if (mkErr != null)
			return Failure('${errorPrefix}: ${mkErr.text()}');
		return Success(dir);
	}

	/** Writes `content` atomically to `path` with mode `0600`, refusing symlinks at `path`. */
	static function writeAtomic0600(path:String, content:String):StoreResult<Bool> {
		final cleaned = FilepathPkg.clean(path);
		final lstat = OsPkg.lstat(cleaned);
		final lstatErr = lstat.value2;
		if (lstatErr == null) {
			final info = lstat.value1;
			if (info != null && modeTextIsSymlink(info.mode().toString()))
				return Failure('${cleaned} is a symlink; refusing to follow symbolic link');
		} else if (!OsPkg.isNotExist(lstatErr)) {
			return Failure('failed to stat ${cleaned}: ${lstatErr.text()}');
		}
		return switch AtomicFileWriter.writeString(path, content, BACKUP_FILE_MODE) {
			case AtomicWritten: Success(true);
			case AtomicCreateFailed(message): Failure(message);
			case AtomicWriteFailed(message): Failure(message);
			case AtomicFinalizeFailed(message): Failure(message);
		};
	}

	/** Returns the user's home directory or `""` on error. */
	static function userHomeDirOrEmpty():String {
		final home = OsPkg.userHomeDir();
		return home.value2 == null ? home.value1 : "";
	}

	/** Reports whether `raw` already contains any Go duration unit letter. */
	static function containsDurationUnit(raw:String):Bool {
		for (unit in ["n", "s", "u", "µ", "μ", "m", "h"])
			if (raw.indexOf(unit) >= 0)
				return true;
		return false;
	}
}
