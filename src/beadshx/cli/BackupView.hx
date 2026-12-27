package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue;
import beadshx.store.StoreResult;
import haxe.Int64;
import haxe.Json;

/** Default Dolt backup remote name registered by `bd backup init` (`cmd/bd/backup_dolt.go:28`). */
final DEFAULT_DOLT_BACKUP_NAME = "default";

/** Auto-backup remote name registered by `BackupDatabase` (`internal/storage/embeddeddolt/version_control.go:732`). */
final BACKUP_EXPORT_NAME = "backup_export";

/** Go's zero `time.Time` JSON encoding (`0001-01-01T00:00:00Z`). */
final ZERO_BACKUP_TIMESTAMP = "0001-01-01T00:00:00Z";

/** Refusal message when a server-mode workspace attempts embedded-only backup operations in this build. */
final BACKUP_SERVER_ROUTE_UNAVAILABLE = "backup is not available yet for server-mode workspaces in this build";

/**
	Watermark record persisted in `<backupDir>/backup_state.json`
	(`backupState`, `cmd/bd/backup_export.go:19-22`).
**/
typedef BackupStateRecord = {
	final lastDoltCommit:String;
	final timestamp:String;
}

/**
	Destination metadata persisted in `.beads/dolt-backup.json`
	(`doltBackupConfig`, `cmd/bd/backup_dolt.go:211-215`).
**/
typedef DoltBackupConfigRecord = {
	final backupUrl:String;
	final backupName:String;
	final createdAt:String;
}

/**
	Last-sync timing metadata persisted in `.beads/dolt-backup-state.json`
	(`doltBackupState`, `cmd/bd/backup_dolt.go:218-221`).
**/
typedef DoltBackupStateRecord = {
	final lastSync:String;
	final duration:String;
}

/**
	Pre-formatted inputs for rendering `bd backup status` human output
	(`cmd/bd/backup.go:98-146` and `cmd/bd/backup_dolt.go:311-331`, `:389-391`).
**/
typedef BackupStatusHumanInput = {
	final hasBackup:Bool;
	final lastBackupRfc3339:String;
	final lastBackupAgo:String;
	final lastDoltCommit:String;
	final autoEnabled:Bool;
	final autoEnabledFromDefault:Bool;
	final intervalText:String;
	final hasDolt:Bool;
	final doltDestination:String;
	final doltConfiguredRfc3339:String;
	final hasDoltSync:Bool;
	final doltLastSyncRfc3339:String;
	final doltLastSyncAgo:String;
	final doltSyncDuration:String;
	final databaseSizeBytes:Null<Int64>;
}

/**
	Pre-formatted inputs for rendering `bd backup status --json` raw JSON output
	(`cmd/bd/backup.go:82-96` and `cmd/bd/backup_dolt.go:334-356`, `:394-399`).
**/
typedef BackupStatusJsonInput = {
	final lastDoltCommit:String;
	final backupTimestampJson:String;
	final doltConfigured:Bool;
	final doltBackupUrl:String;
	final doltBackupName:String;
	final doltCreatedAtRfc3339:String;
	final hasDoltSync:Bool;
	final doltLastSyncRfc3339:String;
	final doltSyncDuration:String;
	final databaseSizeBytes:Null<Int64>;
}

/**
	Renders the `bd backup` group help page, matching `bd-upstream backup --help`
	byte-for-byte (`cmd/bd/backup.go:14-45`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function backupGroupHelp(globalFlags:String):String {
	return [
		"Back up your beads database for off-machine recovery.",
		"",
		"This is a Dolt-native database backup. It preserves the database state,",
		"including tables, branches, commit history, and working-set data. This is",
		"different from 'bd export', which writes issue records to JSONL for migration",
		"and interoperability.",
		"",
		"Commands:",
		"  bd backup init <path>    Set up a backup destination (filesystem or DoltHub)",
		"  bd backup sync           Push to configured backup destination",
		"  bd backup restore [path] Restore from a backup directory",
		"  bd backup remove         Remove backup destination",
		"  bd backup status         Show backup status",
		"",
		"DoltHub is recommended for cloud backup:",
		"  bd backup init https://doltremoteapi.dolthub.com/<user>/<repo>",
		"  Set DOLT_REMOTE_USER and DOLT_REMOTE_PASSWORD for authentication.",
		"",
		"Auto-backup default:",
		"  When backup.enabled is unset, auto-backup turns ON in embedded mode if a",
		"  git remote exists, and stays OFF in sql-server / shared-server mode. In",
		"  server mode many bd clients share one Dolt server, and each would register",
		"  a server-side backup remote under the same name pointing at its own local",
		"  dir and full-sync the whole database — a self-amplifying storm. To back up",
		"  a shared server, run 'bd backup' explicitly (or set backup.enabled=true and",
		"  coordinate destinations). 'bd config get backup.enabled' shows the effective",
		"  value and its source.",
		"",
		"Usage:",
		"  bd backup [command]",
		"",
		"Available Commands:",
		"  init        Set up a Dolt backup destination",
		"  remove      Remove the configured backup destination",
		"  restore     Restore database from a Dolt backup",
		"  status      Show last backup status",
		"  sync        Push database to configured Dolt backup",
		"",
		"Flags:",
		"  -h, --help   help for backup",
		""
	].join("\n") + "\n" + globalFlags + "\nUse \"bd backup [command] --help\" for more information about a command.\n";
}

/**
	Renders the `bd backup init --help` page, matching `bd-upstream backup init --help`
	byte-for-byte (`cmd/bd/backup_dolt.go:30-48`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function backupInitHelp(globalFlags:String):String {
	return [
		"Configure a filesystem path or URL as a backup destination.",
		"",
		"The path can be a local directory (external drive, NAS, Dropbox folder) or a",
		"DoltHub remote URL. If the destination was previously configured, it is",
		"updated to the new path.",
		"",
		"Filesystem examples:",
		"  bd backup add /mnt/usb/beads-backup",
		"  bd backup add ~/Dropbox/beads-backup",
		"",
		"DoltHub (recommended for cloud backup):",
		"  bd backup add https://doltremoteapi.dolthub.com/myuser/beads-backup",
		"",
		"After adding, run 'bd backup sync' to push your data.",
		"",
		"Usage:",
		"  bd backup init <path> [flags]",
		"",
		"Aliases:",
		"  init, add",
		"",
		"Flags:",
		"  -h, --help   help for init",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the `bd backup sync --help` page, matching `bd-upstream backup sync --help`
	byte-for-byte (`cmd/bd/backup_dolt.go:116-126`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function backupSyncHelp(globalFlags:String):String {
	return [
		"Sync the current beads database to the configured Dolt backup destination.",
		"",
		"This pushes the entire database state (all branches, full history) to the",
		"backup location configured with 'bd backup init'.",
		"",
		"The backup is atomic — if the sync fails, the previous backup state is preserved.",
		"",
		"Run 'bd backup init <path>' first to configure a destination.",
		"",
		"Usage:",
		"  bd backup sync [flags]",
		"",
		"Flags:",
		"  -h, --help   help for sync",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the `bd backup remove --help` page, matching `bd-upstream backup remove --help`
	byte-for-byte (`cmd/bd/backup_dolt.go:401-409`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function backupRemoveHelp(globalFlags:String):String {
	return [
		"Remove the configured backup destination.",
		"",
		"This unregisters the backup remote from Dolt and removes the local",
		"backup configuration. The backup data at the destination is not deleted.",
		"",
		"Usage:",
		"  bd backup remove [flags]",
		"",
		"Aliases:",
		"  remove, rm",
		"",
		"Flags:",
		"  -h, --help   help for remove",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the `bd backup restore --help` page, matching `bd-upstream backup restore --help`
	byte-for-byte (`cmd/bd/backup_restore.go:17-33`, `:77`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function backupRestoreHelp(globalFlags:String):String {
	return [
		"Restore the beads database from a Dolt-native backup.",
		"",
		"By default, reads from .beads/backup/ (or the configured backup directory).",
		"Optionally specify a path to a directory containing a Dolt backup.",
		"",
		"This restores a full database backup created by 'bd backup sync' or an",
		"equivalent Dolt backup. JSONL files produced by 'bd export' are issue exports,",
		"not restore targets for this command.",
		"",
		"Use --force to overwrite an existing database with the backup contents.",
		"",
		"The database must already be initialized (run 'bd init' first if needed).",
		"To initialize and restore in one step, use: bd init && bd backup restore",
		"",
		"Usage:",
		"  bd backup restore [path] [flags]",
		"",
		"Flags:",
		"      --force   Overwrite existing database with backup contents",
		"  -h, --help    help for restore",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the `bd backup status --help` page, matching `bd-upstream backup status --help`
	byte-for-byte (`cmd/bd/backup.go:52-56`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function backupStatusHelp(globalFlags:String):String {
	return [
		"Show last backup status",
		"",
		"Usage:",
		"  bd backup status [flags]",
		"",
		"Flags:",
		"  -h, --help   help for status",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Extracts the Cobra `Usage:` block from a full help page, for commands whose
	upstream definition leaves `SilenceUsage` false (`backup`, `backup init`,
	`backup sync`, `backup remove`).

	@param helpText Complete help page string containing `Usage:\n`.
	@return Substring starting at `Usage:\n`, or `helpText` if absent.
**/
function extractUsageSection(helpText:String):String {
	final index = helpText.indexOf("Usage:\n");
	return index >= 0 ? helpText.substr(index) : helpText;
}

/**
	Formats a byte count as a human-readable binary unit string matching upstream
	`formatBytes` (`cmd/bd/compact.go:913-924`).

	Values below `1024` render as `"<n> B"`. Larger values divide by powers of
	`1024` (`KB`, `MB`, `GB`, `TB`, `PB`, `EB`) and round to one decimal digit
	using IEEE half-to-even rounding with exact 64-bit integer arithmetic.

	@param bytes Signed 64-bit byte count.
	@return Formatted size string such as `"0 B"`, `"512 B"`, `"1.5 KB"`, or `"1.0 GB"`.
**/
function formatBytes(bytes:Int64):String {
	final unit = Int64.ofInt(1024);
	if (bytes < unit)
		return '${Int64.toStr(bytes)} B';
	var div = unit;
	var exp = 0;
	var n = bytes / unit;
	while (n >= unit && exp < 5) {
		div = div * unit;
		exp++;
		n = n / unit;
	}
	final units = "KMGTPE";
	final suffix = units.charAt(exp);
	var whole = bytes / div;
	final rem = bytes % div;
	var tenth = 0;
	if (exp < 5) {
		final scaled = rem * Int64.ofInt(10);
		final q = scaled / div;
		final leftover = scaled % div;
		tenth = Int64.toInt(q);
		final doubled = leftover * Int64.ofInt(2);
		if (doubled > div) {
			tenth++;
		} else if (doubled == div) {
			final combined = Int64.toInt(whole) * 10 + tenth;
			if (combined % 2 != 0)
				tenth++;
		}
	} else {
		// exp == 5 means div == 1024^6 == 1024 * divHi; split rem to avoid int64 overflow on rem*10.
		final divHi = div / unit;
		final remHi = rem / unit;
		final remLo = rem % unit;
		final loScaled = remLo * Int64.ofInt(10);
		final carry = loScaled / unit;
		final lowRem = loScaled % unit;
		final hiNum = remHi * Int64.ofInt(10) + carry;
		tenth = Int64.toInt(hiNum / divHi);
		final hiRem = hiNum % divHi;
		final hiDoubled = hiRem * Int64.ofInt(2);
		if (hiDoubled > divHi || (hiDoubled == divHi && lowRem > Int64.ofInt(0))) {
			tenth++;
		} else if (hiDoubled == divHi && lowRem == Int64.ofInt(0)) {
			final combined = Int64.toInt(whole) * 10 + tenth;
			if (combined % 2 != 0)
				tenth++;
		}
	}
	if (tenth >= 10) {
		tenth = 0;
		whole = whole + Int64.ofInt(1);
	}
	return '${Int64.toStr(whole)}.${tenth} ${suffix}B';
}

/**
	Converts a user-supplied filesystem path or remote URL into a Dolt backup URL
	(`resolveDoltBackupURL`, `cmd/bd/backup_dolt.go:187-208`).

	Remote URLs (`https://`, `http://`, `file://`, `aws://`, `gs://`) are returned
	unchanged. Paths beginning with `~/` expand against `homeDir` via `joinPath`,
	then all filesystem paths are resolved through `absPath` and prefixed with
	`"file://"`.

	@param raw User-provided path or URL argument.
	@param homeDir Resolved user home directory (may be empty if unavailable).
	@param joinPath Path joiner matching `filepath.Join`.
	@param absPath Absolute path resolver matching `filepath.Abs` with raw fallback.
	@return Dolt backup URL string.
**/
function resolveDoltBackupUrl(raw:String, homeDir:String, joinPath:(String, String) -> String, absPath:String->String):String {
	if (StringTools.startsWith(raw, "https://")
		|| StringTools.startsWith(raw, "http://")
		|| StringTools.startsWith(raw, "file://")
		|| StringTools.startsWith(raw, "aws://")
		|| StringTools.startsWith(raw, "gs://"))
		return raw;

	var path = raw;
	if (StringTools.startsWith(path, "~/"))
		path = joinPath(homeDir, path.substr(2));

	return "file://" + absPath(path);
}

/**
	Extracts the conflicting remote name from a Dolt `"address conflict with a remote"`
	error (`versioncontrolops.ExtractAddressConflictName`,
	`internal/storage/versioncontrolops/backup.go:70-86`).

	@param errorText Raw error message returned by `CALL DOLT_BACKUP('add', ...)`.
	@return Conflicting remote name inside single quotes, or `""` if no match.
**/
function extractAddressConflictName(errorText:String):String {
	if (errorText == null || errorText == "")
		return "";
	final marker = "address conflict with a remote: '";
	final idx = errorText.indexOf(marker);
	if (idx < 0)
		return "";
	final rest = errorText.substr(idx + marker.length);
	final end = rest.indexOf("'");
	if (end < 0)
		return "";
	return rest.substr(0, end);
}

/**
	Reports whether a Dolt backup error indicates that the named backup remote
	already exists (`cmd/bd/backup_dolt.go:78`).

	@param errorText Raw error message text.
	@return `true` when `errorText` contains `"already exists"`.
**/
function isBackupAlreadyExistsError(errorText:String):Bool {
	return errorText != null && errorText.indexOf("already exists") >= 0;
}

/**
	Reports whether a Dolt backup error indicates that no backup destination is
	configured (`cmd/bd/backup_dolt.go:158-159`, `:431`).

	@param errorText Raw error message text.
	@return `true` when `errorText` contains `"no backup"` or `"not found"`.
**/
function isBackupNotConfiguredError(errorText:String):Bool {
	return errorText != null && (errorText.indexOf("no backup") >= 0 || errorText.indexOf("not found") >= 0);
}

/**
	Reports whether a Dolt commit error indicates a clean working set with nothing
	to commit (`issueops.IsNothingToCommitError`,
	`internal/storage/issueops/commit_pending.go:132-144`).

	@param errorText Raw error message text.
	@return `true` when the message describes a clean/empty commit.
**/
function isNothingToCommitError(errorText:String):Bool {
	if (errorText == null || errorText == "")
		return false;
	final lower = errorText.toLowerCase();
	if (lower.indexOf("nothing to commit") >= 0)
		return true;
	return lower.indexOf("no changes") >= 0 && lower.indexOf("commit") >= 0;
}

/**
	Reports whether `host` refers to the local machine (`configfile.IsLocalHostString`,
	`internal/configfile/configfile.go:444-450`).

	@param host Hostname or IP address string.
	@return `true` for empty, `localhost`, `127.0.0.1`, `::1`, `[::1]`, or `0.0.0.0`.
**/
function isLocalHostString(host:String):Bool {
	return ["", "localhost", "127.0.0.1", "::1", "[::1]", "0.0.0.0"].contains(goTrimSpace(host).toLowerCase());
}

/**
	Determines whether auto-backup is enabled from effective config source,
	explicit boolean value, server mode, and git remote presence
	(`isBackupAutoEnabled`, `cmd/bd/backup_auto.go:33-41`).

	@param sourceIsDefault Whether `backup.enabled` came from its default rather than env or config file.
	@param explicitBool Boolean value of `backup.enabled` when explicitly configured.
	@param usesSqlServer Whether the active workspace runs in SQL-server or shared-server mode.
	@param hasGitRemote Whether the current git repository has at least one configured remote.
	@return `true` when auto-backup should run.
**/
function isBackupAutoEnabled(sourceIsDefault:Bool, explicitBool:Bool, usesSqlServer:Bool, hasGitRemote:Bool):Bool {
	if (!sourceIsDefault)
		return explicitBool;
	if (usesSqlServer)
		return false;
	return hasGitRemote;
}

/**
	Computes whether the Dolt server shares a filesystem with this client from
	the effective host precedence chain (`BEADS_DOLT_SERVER_HOST` >
	`metadata.json` when `dolt_mode != "embedded"` > `config.yaml dolt.host`),
	matching `clientServerShareFilesystem` (`cmd/bd/backup_auto.go:64-84`).

	@param envServerHost Value of `BEADS_DOLT_SERVER_HOST` (empty if unset).
	@param metadataDoltMode Value of `dolt_mode` from `metadata.json` (empty if absent).
	@param metadataServerHost Value of `dolt_server_host` from `metadata.json` (empty if absent).
	@param yamlDoltHost Value of `dolt.host` from layered config (empty if unset).
	@return `true` when the effective host refers to the local machine.
**/
function clientServerShareFilesystem(envServerHost:String, metadataDoltMode:String, metadataServerHost:String, yamlDoltHost:String):Bool {
	var host = envServerHost;
	if (host == "" && metadataDoltMode.toLowerCase() != "embedded")
		host = metadataServerHost;
	if (host == "")
		host = yamlDoltHost;
	return isLocalHostString(host);
}

/**
	Reports whether auto-backup should skip due to the throttle window
	(`cmd/bd/backup_auto.go:145-153`).

	A configured interval of `0` falls back to the 15-minute (`900s`) default.

	@param timestampIsZero Whether the persisted `backup_state.json` timestamp is zero/absent.
	@param elapsedSeconds Seconds elapsed since the persisted attempt timestamp.
	@param intervalSeconds Configured `backup.interval` in seconds (`0` selects default `900`).
	@return `true` when the last attempt is still within the throttle window.
**/
function shouldSkipAutoBackupThrottle(timestampIsZero:Bool, elapsedSeconds:Float, intervalSeconds:Float):Bool {
	final effectiveInterval = intervalSeconds == 0 ? 900.0 : intervalSeconds;
	return !timestampIsZero && elapsedSeconds < effectiveInterval;
}

/**
	Reports whether auto-backup should skip because Dolt HEAD has not changed
	since the last successful backup (`cmd/bd/backup_auto.go:161-164`).

	@param currentCommit Current `SELECT HASHOF('HEAD')` hash.
	@param lastDoltCommit Persisted `last_dolt_commit` watermark from `backup_state.json`.
	@return `true` when a previous backup recorded the exact same commit hash.
**/
function shouldSkipAutoBackupUnchanged(currentCommit:String, lastDoltCommit:String):Bool {
	return lastDoltCommit != "" && currentCommit == lastDoltCommit;
}

/**
	Returns the first 8 characters of a commit hash, or the full string if shorter
	(`truncateHash`, `cmd/bd/backup_export.go:188-193`).

	@param hash Commit hash text.
	@return Truncated hash prefix.
**/
function truncateHash(hash:String):String {
	return hash.length > 8 ? hash.substr(0, 8) : hash;
}

/**
	Escapes HTML-sensitive characters (`&`, `<`, `>`) and Unicode line/paragraph
	separators matching Go's `encoding/json.HTMLEscape`.

	@param json Serialized JSON document text.
	@return HTML-escaped JSON document text.
**/
function escapeBackupJsonHtml(json:String):String {
	var escaped = StringTools.replace(json, "&", "\\u0026");
	escaped = StringTools.replace(escaped, "<", "\\u003c");
	escaped = StringTools.replace(escaped, ">", "\\u003e");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2028), "\\u2028");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2029), "\\u2029");
	return escaped;
}

/**
	Encodes a `backup_state.json` record in Go's 2-space `json.MarshalIndent`
	struct field order (`last_dolt_commit`, `timestamp`).

	@param state Backup watermark state to serialize.
	@return Pretty-printed JSON matching upstream `saveBackupState`.
**/
function encodeBackupStateJson(state:BackupStateRecord):String {
	final ts = state.timestamp == "" ? ZERO_BACKUP_TIMESTAMP : state.timestamp;
	return escapeBackupJsonHtml('{\n  "last_dolt_commit": ${Json.stringify(state.lastDoltCommit)},\n  "timestamp": ${Json.stringify(ts)}\n}');
}

/**
	Parses a `backup_state.json` payload into a typed `BackupStateRecord`.

	@param raw Raw UTF-8 JSON bytes read from `backup_state.json`.
	@return Decoded watermark record, or a parse failure message.
**/
function parseBackupStateJson(raw:String):StoreResult<BackupStateRecord> {
	return switch validateJsonObject(raw, "backup state") {
		case Failure(message): Failure(message);
		case Success(trimmed):
			if (trimmed == "null")
				return Success({lastDoltCommit: "", timestamp: ZERO_BACKUP_TIMESTAMP});
			final commit = JsonValue.rawTopLevelString(trimmed, "last_dolt_commit");
			final ts = JsonValue.rawTopLevelString(trimmed, "timestamp");
			Success({
				lastDoltCommit: commit != null ? commit : "",
				timestamp: ts != null && ts != "" ? ts : ZERO_BACKUP_TIMESTAMP});
	};
}

/**
	Encodes a `.beads/dolt-backup.json` record in Go's 2-space `json.MarshalIndent`
	struct field order (`backup_url`, `backup_name`, `created_at`).

	@param cfg Dolt backup destination config to serialize.
	@return Pretty-printed JSON matching upstream `saveDoltBackupConfig`.
**/
function encodeDoltBackupConfigJson(cfg:DoltBackupConfigRecord):String {
	final created = cfg.createdAt == "" ? ZERO_BACKUP_TIMESTAMP : cfg.createdAt;
	return
		escapeBackupJsonHtml('{\n  "backup_url": ${Json.stringify(cfg.backupUrl)},\n  "backup_name": ${Json.stringify(cfg.backupName)},\n  "created_at": ${Json.stringify(created)}\n}');
}

/**
	Parses a `.beads/dolt-backup.json` payload into a typed `DoltBackupConfigRecord`.

	@param raw Raw UTF-8 JSON bytes read from `dolt-backup.json`.
	@return Decoded config record, or a parse failure message.
**/
function parseDoltBackupConfigJson(raw:String):StoreResult<DoltBackupConfigRecord> {
	return switch validateJsonObject(raw, "dolt backup config") {
		case Failure(message): Failure(message);
		case Success(trimmed):
			if (trimmed == "null")
				return Success({backupUrl: "", backupName: "", createdAt: ZERO_BACKUP_TIMESTAMP});
			final url = JsonValue.rawTopLevelString(trimmed, "backup_url");
			final name = JsonValue.rawTopLevelString(trimmed, "backup_name");
			final created = JsonValue.rawTopLevelString(trimmed, "created_at");
			Success({
				backupUrl: url != null ? url : "",
				backupName: name != null ? name : "",
				createdAt: created != null && created != "" ? created : ZERO_BACKUP_TIMESTAMP});
	};
}

/**
	Encodes a `.beads/dolt-backup-state.json` record in Go's 2-space `json.MarshalIndent`
	struct field order (`last_sync`, `duration`).

	@param state Dolt backup last-sync state to serialize.
	@return Pretty-printed JSON matching upstream `updateDoltBackupState`.
**/
function encodeDoltBackupStateJson(state:DoltBackupStateRecord):String {
	final lastSync = state.lastSync == "" ? ZERO_BACKUP_TIMESTAMP : state.lastSync;
	return escapeBackupJsonHtml('{\n  "last_sync": ${Json.stringify(lastSync)},\n  "duration": ${Json.stringify(state.duration)}\n}');
}

/**
	Parses a `.beads/dolt-backup-state.json` payload into a typed `DoltBackupStateRecord`.

	@param raw Raw UTF-8 JSON bytes read from `dolt-backup-state.json`.
	@return Decoded last-sync state record, or a parse failure message.
**/
function parseDoltBackupStateJson(raw:String):StoreResult<DoltBackupStateRecord> {
	return switch validateJsonObject(raw, "dolt backup state") {
		case Failure(message): Failure(message);
		case Success(trimmed):
			if (trimmed == "null")
				return Success({lastSync: ZERO_BACKUP_TIMESTAMP, duration: ""});
			final lastSync = JsonValue.rawTopLevelString(trimmed, "last_sync");
			final duration = JsonValue.rawTopLevelString(trimmed, "duration");
			Success({
				lastSync: lastSync != null && lastSync != "" ? lastSync : ZERO_BACKUP_TIMESTAMP,
				duration: duration != null ? duration : ""
			});
	};
}

/**
	Renders human output for `bd backup init <path>` (`cmd/bd/backup_dolt.go:110-111`).

	@param backupUrl Resolved backup destination URL.
	@return Two-line confirmation text ending with a newline.
**/
function renderBackupInitHuman(backupUrl:String):String {
	return 'Backup destination configured: ${backupUrl}\nRun \'bd backup sync\' to push your data.\n';
}

/**
	Renders `outputJSON` payload for `bd backup init <path> --json`
	(`cmd/bd/backup_dolt.go:103-107`).

	Keys follow Go map alphabetical order (`backup_name`, `backup_url`,
	`initialized`, `schema_version`) and are compatible with `writeJsonStdout`
	and `BD_JSON_ENVELOPE=1`.

	@param backupUrl Resolved backup destination URL.
	@param backupName Registered Dolt backup remote name (`"default"`).
	@return Pretty-printed JSON document ending with a newline.
**/
function renderBackupInitJson(backupUrl:String, backupName:String):String {
	return
		'{\n  "backup_name": ${Json.stringify(backupName)},\n  "backup_url": ${Json.stringify(backupUrl)},\n  "initialized": true,\n  "schema_version": 1\n}\n';
}

/**
	Renders human output for `bd backup sync` (`cmd/bd/backup_dolt.go:179`).

	@param roundedDuration Duration rounded to 1ms (e.g. `"12ms"` or `"1.234s"`).
	@return Single-line confirmation text ending with a newline.
**/
function renderBackupSyncHuman(roundedDuration:String):String {
	return 'Backup synced in ${roundedDuration}\n';
}

/**
	Renders `outputJSON` payload for `bd backup sync --json`
	(`cmd/bd/backup_dolt.go:173-176`).

	Keys follow Go map alphabetical order (`duration`, `schema_version`, `synced`)
	and are compatible with `writeJsonStdout` and `BD_JSON_ENVELOPE=1`.

	@param duration Full Go `time.Duration.String()` text.
	@return Pretty-printed JSON document ending with a newline.
**/
function renderBackupSyncJson(duration:String):String {
	return '{\n  "duration": ${Json.stringify(duration)},\n  "schema_version": 1,\n  "synced": true\n}\n';
}

/**
	Renders human output for `bd backup remove` (`cmd/bd/backup_dolt.go:452`).

	@return Confirmation line ending with a newline.
**/
function renderBackupRemoveHuman():String {
	return "Backup destination removed.\n";
}

/**
	Renders `outputJSON` payload for `bd backup remove --json`
	(`cmd/bd/backup_dolt.go:449`).

	Keys follow Go map alphabetical order (`removed`, `schema_version`) and are
	compatible with `writeJsonStdout` and `BD_JSON_ENVELOPE=1`.

	@return Pretty-printed JSON document ending with a newline.
**/
function renderBackupRemoveJson():String {
	return '{\n  "removed": true,\n  "schema_version": 1\n}\n';
}

/**
	Renders the human output for `bd backup status` (`cmd/bd/backup.go:98-146`,
	`cmd/bd/backup_dolt.go:311-331`, `:389-391`).

	@param input Pre-formatted backup, config, Dolt backup, and DB size values.
	@return Complete human-readable status output ending with a newline.
**/
function renderBackupStatusHuman(input:BackupStatusHumanInput):String {
	final out = new StringBuf();
	if (!input.hasBackup && !input.hasDolt) {
		out.add("No backup has been performed yet.\n\n");
		out.add("Setup:\n");
		out.add("  bd backup init <path>    Set up a backup destination\n");
		out.add("  bd backup sync           Push to backup destination\n");
		final dbBytes = input.databaseSizeBytes;
		if (dbBytes != null)
			out.add('  Database size: ${formatBytes(dbBytes)}\n');
		return out.toString();
	}

	if (input.hasBackup) {
		out.add("Backup:\n");
		out.add('  Last backup: ${input.lastBackupRfc3339} (${input.lastBackupAgo} ago)\n');
		out.add('  Dolt commit: ${input.lastDoltCommit}\n');
	}

	final enabledNote = if (input.autoEnabledFromDefault) {
		input.autoEnabled ? " (auto: git remote detected)" : " (auto: no git remote)";
	} else {
		"";
	};
	out.add('\nConfig: enabled=${input.autoEnabled}${enabledNote} interval=${input.intervalText}\n');

	if (input.hasDolt) {
		out.add("\nDolt Backup:\n");
		out.add('  Destination: ${input.doltDestination}\n');
		out.add('  Configured:  ${input.doltConfiguredRfc3339}\n');
		if (!input.hasDoltSync) {
			out.add("  Last sync:   never\n");
		} else {
			out.add('  Last sync:   ${input.doltLastSyncRfc3339} (${input.doltLastSyncAgo} ago, took ${input.doltSyncDuration})\n');
		}
	}

	final dbBytes = input.databaseSizeBytes;
	if (dbBytes != null)
		out.add('  Database size: ${formatBytes(dbBytes)}\n');

	return out.toString();
}

/**
	Renders the raw `bd backup status --json` payload matching upstream
	`cmd/bd/backup.go:82-96` byte-for-byte.

	CRITICAL UPSTREAM QUIRK: upstream marshals `result` directly with 2-space
	`json.MarshalIndent` + `\n` instead of `outputJSON`, so there is NO
	`schema_version` field and NO `BD_JSON_ENVELOPE=1` wrapper. Callers MUST
	write this directly to stdout without passing it through `writeJsonStdout`.

	@param input Pre-formatted status fields.
	@return HTML-escaped 2-space indented JSON document ending with a newline.
**/
function renderBackupStatusRawJson(input:BackupStatusJsonInput):String {
	final backupTs = input.backupTimestampJson == "" ? ZERO_BACKUP_TIMESTAMP : input.backupTimestampJson;
	final topEntries = new Array<String>();

	final backupBlock = '  "backup": {\n'
		+ '    "last_dolt_commit": ${Json.stringify(input.lastDoltCommit)},\n'
		+ '    "timestamp": ${Json.stringify(backupTs)}\n'
		+ '  }';
	topEntries.push(backupBlock);

	final dbBytes = input.databaseSizeBytes;
	if (dbBytes != null) {
		final sizeBlock = '  "database_size": {\n' + '    "bytes": ${Int64.toStr(dbBytes)},\n' + '    "human": ${Json.stringify(formatBytes(dbBytes))}\n'
			+ '  }';
		topEntries.push(sizeBlock);
	}

	final doltEntries = new Array<String>();
	if (!input.doltConfigured) {
		doltEntries.push('    "configured": false');
	} else {
		doltEntries.push('    "backup_name": ${Json.stringify(input.doltBackupName)}');
		doltEntries.push('    "backup_url": ${Json.stringify(input.doltBackupUrl)}');
		doltEntries.push('    "configured": true');
		doltEntries.push('    "created_at": ${Json.stringify(input.doltCreatedAtRfc3339)}');
		if (input.hasDoltSync) {
			doltEntries.push('    "last_sync": ${Json.stringify(input.doltLastSyncRfc3339)}');
			doltEntries.push('    "sync_duration": ${Json.stringify(input.doltSyncDuration)}');
		}
	}
	final doltBlock = '  "dolt": {\n${doltEntries.join(",\n")}\n  }';
	topEntries.push(doltBlock);

	return escapeBackupJsonHtml('{\n${topEntries.join(",\n")}\n}\n');
}

/**
	Renders human output for `bd backup restore` (`cmd/bd/backup_restore.go:68-70`).

	Note: when `--json` is active, upstream prints nothing on stdout and exits 0.

	@param passMark Styled or plain checkmark rendered via `ui.RenderPass("✓")`.
	@return Confirmation line ending with a newline.
**/
function renderBackupRestoreHuman(passMark:String):String {
	return '${passMark} Restore complete\n';
}

/**
	Formats the missing-directory error returned by `validateBackupRestoreDir`
	(`cmd/bd/backup_restore.go:161-166`).

	@param dir Backup directory path that was not found on disk.
	@return Upstream error message text.
**/
function formatBackupDirNotFoundError(dir:String):String {
	return 'backup directory not found: ${dir}\nRun \'bd backup\' first to create a backup';
}

/**
	Encodes a `.beads/metadata.json` document matching `configfile.Config.Save`
	(`internal/configfile/configfile.go:19-70`, `:154-176`) with `project_id`
	updated to `projectId`.

	Preserves exact Go struct field order, 2-space indentation, `omitempty`
	rules (`database` is always written), HTML escaping, and strips any absolute
	`dolt_data_dir` path just as `Config.Save` does.

	@param fields Decoded `metadata.json` fields keyed by JSON tag.
	@param projectId Restored `_project_id` value to persist as `project_id`.
	@param isAbsPath Platform predicate reporting whether a path is absolute.
	@return Pretty-printed JSON payload matching `configfile.Config.Save`.
**/
function encodeMetadataConfigJson(fields:Map<String, String>, projectId:String, isAbsPath:String->Bool):String {
	final entries = new Array<String>();
	final databaseVal = fields.exists("database") ? fields.get("database") : "";
	entries.push('  "database": ${Json.stringify(databaseVal != null ? databaseVal : "")}');

	inline function pushString(tag:String, value:Null<String>):Void {
		if (value != null && value != "")
			entries.push('  "${tag}": ${Json.stringify(value)}');
	}
	inline function pushInt(tag:String, raw:Null<String>):Void {
		if (raw != null && raw != "" && raw != "0")
			entries.push('  "${tag}": ${raw}');
	}
	inline function pushBool(tag:String, raw:Null<String>):Void {
		if (raw == "true")
			entries.push('  "${tag}": true');
	}

	pushString("backend", fields.get("backend"));
	pushInt("deletions_retention_days", fields.get("deletions_retention_days"));
	pushString("dolt_mode", fields.get("dolt_mode"));
	pushString("dolt_server_host", fields.get("dolt_server_host"));
	pushInt("dolt_server_port", fields.get("dolt_server_port"));
	pushString("dolt_server_socket", fields.get("dolt_server_socket"));
	pushString("dolt_server_user", fields.get("dolt_server_user"));
	pushString("dolt_database", fields.get("dolt_database"));
	pushBool("dolt_server_tls", fields.get("dolt_server_tls"));
	final dataDir = fields.get("dolt_data_dir");
	if (dataDir != null && dataDir != "" && !isAbsPath(dataDir))
		pushString("dolt_data_dir", dataDir);
	pushInt("dolt_remotesapi_port", fields.get("dolt_remotesapi_port"));
	pushBool("dolt_team_server", fields.get("dolt_team_server"));
	pushString("postgres_dsn", fields.get("postgres_dsn"));
	pushString("postgres_schema", fields.get("postgres_schema"));
	pushString("mysql_dsn", fields.get("mysql_dsn"));
	pushString("mysql_database", fields.get("mysql_database"));
	pushString("sqlite_path", fields.get("sqlite_path"));
	pushString("project_id", projectId);
	pushString("global_dolt_database", fields.get("global_dolt_database"));
	pushString("global_project_id", fields.get("global_project_id"));
	pushInt("stale_closed_issues_days", fields.get("stale_closed_issues_days"));
	pushString("last_bd_version", fields.get("last_bd_version"));

	return escapeBackupJsonHtml('{\n${entries.join(",\n")}\n}');
}

/** Validates that `raw` is a syntactically valid JSON object (or `null`), returning trimmed text. */
private function validateJsonObject(raw:String, context:String):StoreResult<String> {
	return switch JsonValue.parse(raw, context) {
		case Failure(message): Failure(message);
		case Success(_):
			final trimmed = StringTools.trim(raw);
			if (trimmed != "null" && !StringTools.startsWith(trimmed, "{"))
				return Failure('$context must be a JSON object');
			Success(trimmed);
	};
}
