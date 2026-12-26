package beadshx.workspace;

import beadshx.cli.InfoChanges.VersionChange;
import beadshx.config.ConfigShow.METADATA_CONFIG;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue;
import beadshx.store.JsonValue.decodeGoStruct;
import beadshx.store.StoreResult;
import haxe.Json;

/** Alias matching `InfoChanges.VersionChange` for changelog filtering callers. */
typedef VersionChangeEntry = VersionChange;

/** Gitignored file under `.beads/` storing the last `bd` version used locally (`cmd/bd/version_tracking.go:23`). */
inline final LOCAL_VERSION_FILE:String = ".local_version";

/** Clone-local `local_metadata` key storing the last reconciled CLI version (`internal/workapi/versionreconcile.go:24`). */
inline final METADATA_KEY_VERSION:String = "bd_version";

/** Clone-local `local_metadata` key storing the highest CLI version ever reconciled (`internal/workapi/versionreconcile.go:25`). */
inline final METADATA_KEY_VERSION_MAX:String = "bd_version_max";

/**
	Pure reconciliation decision for `local_metadata.bd_version` and
	`local_metadata.bd_version_max` (`internal/workapi/versionreconcile.go:32-45`).

	`recordVersion` and `recordHighWaterMark` are separate flags because a workspace
	catching up to a high-water mark left by a newer binary advances `bd_version`
	without overwriting `bd_version_max`. Both flags are always `false` on a no-op,
	downgrade refusal, or validation failure.
**/
typedef VersionReconcilePlan = {
	final noOp:Bool;
	final downgrade:Bool;
	final migrated:Bool;
	final previous:String;
	final current:String;
	final recordVersion:Bool;
	final recordHighWaterMark:Bool;
	final validationError:Null<String>;
}

/**
	Outcome of comparing the running `bd` version against `.beads/.local_version`
	(`cmd/bd/version_tracking.go:50-77`).
**/
typedef VersionUpgradeSignal = {
	final upgraded:Bool;
	final previousVersion:String;
	final shouldWriteLocalVersion:Bool;
}

/** Result of updating `last_bd_version` in a `.beads/metadata.json` payload. */
typedef MetadataAckUpdate = {
	final previousVersion:String;
	final encoded:String;
}

/**
	Invocation-scoped version-upgrade tracking state mirroring upstream globals
	`versionUpgradeDetected`, `previousVersion`, and `upgradeAcknowledged`
	(`cmd/bd/main.go:70-72`).

	Why: isolates per-invocation version tracking from process globals so tests
	and command handlers can inspect, acknowledge, and reset state cleanly.
**/
final class UpgradeSessionState {
	public var upgraded:Bool = false;
	public var previousVersion:String = "";
	public var acknowledged:Bool = false;

	/** Creates a fresh un-upgraded tracking state for one CLI invocation. */
	public function new() {}

	/** Resets all tracking flags to their initial pre-run values. */
	public function reset():Void {
		upgraded = false;
		previousVersion = "";
		acknowledged = false;
	}

	/**
		Applies a `.local_version` upgrade signal detected during pre-run
		(`cmd/bd/version_tracking.go:63-69`).

		Only positive upgrades set `upgraded` and `previousVersion`; first runs,
		unchanged versions, and downgrades leave both unchanged.

		@param signal Detection outcome produced by `detectLocalVersionUpgrade`.
	**/
	public function applySignal(signal:VersionUpgradeSignal):Void {
		if (signal.upgraded) {
			upgraded = true;
			previousVersion = signal.previousVersion;
		}
	}

	/**
		Marks the current version as acknowledged after `bd upgrade ack`,
		suppressing subsequent upgrade notifications in the same session
		(`cmd/bd/upgrade.go:202-203`).
	**/
	public function markAcknowledged():Void {
		acknowledged = true;
		upgraded = false;
	}

	/**
		Consumes the one-shot upgrade notification for `bd list` and `bd ready`
		(`maybeShowUpgradeNotification`, `cmd/bd/version_tracking.go:143-160`).

		Returns `null` when no upgrade was detected or the notice has already been
		shown or acknowledged; otherwise marks `acknowledged = true` and returns
		the rendered notification text.

		@param currentVersion Running CLI version (e.g. `"1.2.1"`).
		@param serverMode `true` when the active workspace runs in SQL-server mode.
		@return Rendered notification text ending with `\n\n`, or `null`.
	**/
	public function consumeNotification(currentVersion:String, serverMode:Bool):Null<String> {
		if (!upgraded || acknowledged)
			return null;
		acknowledged = true;
		return renderUpgradeNotification(previousVersion, currentVersion, serverMode);
	}
}

/**
	Compares two dotted version strings component by component, reading a missing
	or non-numeric component as `0` (`compareDottedVersions`,
	`internal/workapi/versionreconcile.go:112-137`, and `doctor.CompareVersions`,
	`cmd/bd/doctor/version.go:259-290`).

	Each `.`-delimited segment parses its leading decimal integer like Go's
	`fmt.Sscanf(part, "%d", &p)`. Deliberately NOT strict semver: `"1.2.0"` and
	`"1.2.0-rc1"` compare equal (`0`) so pre-release and release counterparts do
	not refuse each other.

	@param a First version string.
	@param b Second version string.
	@return `-1` when `a < b`, `0` when `a == b`, or `1` when `a > b`.
**/
function compareDottedVersions(a:String, b:String):Int {
	final partsA = a.split(".");
	final partsB = b.split(".");
	final maxLen = partsA.length > partsB.length ? partsA.length : partsB.length;
	for (i in 0...maxLen) {
		final p1 = i < partsA.length ? parseLeadingDecimalInt(partsA[i]) : 0;
		final p2 = i < partsB.length ? parseLeadingDecimalInt(partsB[i]) : 0;
		if (p1 < p2)
			return -1;
		if (p1 > p2)
			return 1;
	}
	return 0;
}

/**
	Validates the CLI version before reconciling `local_metadata` markers
	(`ValidateReconcileVersion`, `internal/workapi/versionreconcile.go:58-63`).

	Refusing empty/whitespace versions prevents overwriting a real marker with `""`,
	which would silently disable the cross-version downgrade guard.

	@param v Candidate CLI version string to record.
	@return `null` when valid, or upstream's validation error message when blank.
**/
function validateReconcileVersion(v:String):Null<String> {
	if (v == null || goTrimSpace(v) == "")
		return "validation failed: cli version must not be empty";
	return null;
}

/**
	Plans how recording `cliVersion` updates a workspace whose `local_metadata`
	markers currently read `recorded` (`bd_version`) and `highWaterMark`
	(`bd_version_max`) (`PlanVersionReconcile`,
	`internal/workapi/versionreconcile.go:73-102`).

	Check order is part of the contract:
	1. Validate `cliVersion` (blank version plans zero writes).
	2. Exact match `recorded == cliVersion` short-circuits as `noOp` without
	   consulting `highWaterMark`.
	3. Downgrade guard refuses when `cliVersion < recorded` OR
	   `cliVersion < highWaterMark`, leaving both markers untouched.
	4. Otherwise records `bd_version`, and advances `bd_version_max` only when
	   `highWaterMark` is empty or strictly below `cliVersion`.

	@param cliVersion Running binary's version string.
	@param recorded Current `local_metadata.bd_version` value (or `""` if unset).
	@param highWaterMark Current `local_metadata.bd_version_max` value (or `""` if unset).
	@return Typed reconciliation plan and marker write flags.
**/
function planVersionReconcile(cliVersion:String, recorded:String, highWaterMark:String):VersionReconcilePlan {
	final validationErr = validateReconcileVersion(cliVersion);
	if (validationErr != null) {
		return {
			noOp: false,
			downgrade: false,
			migrated: false,
			previous: "",
			current: "",
			recordVersion: false,
			recordHighWaterMark: false,
			validationError: validationErr
		};
	}

	if (recorded == cliVersion) {
		return {
			noOp: true,
			downgrade: false,
			migrated: false,
			previous: recorded,
			current: recorded,
			recordVersion: false,
			recordHighWaterMark: false,
			validationError: null
		};
	}

	final refuse = (recorded != "" && compareDottedVersions(cliVersion, recorded) < 0)
		|| (highWaterMark != "" && compareDottedVersions(cliVersion, highWaterMark) < 0);
	if (refuse) {
		return {
			noOp: false,
			downgrade: true,
			migrated: false,
			previous: recorded,
			current: recorded,
			recordVersion: false,
			recordHighWaterMark: false,
			validationError: null
		};
	}

	return {
		noOp: false,
		downgrade: false,
		migrated: true,
		previous: recorded,
		current: cliVersion,
		recordVersion: true,
		recordHighWaterMark: highWaterMark == "" || compareDottedVersions(cliVersion, highWaterMark) > 0,
		validationError: null
	};
}

/**
	Detects whether `currentVersion` is an upgrade over `lastVersion` read from
	`.beads/.local_version`, and whether `.local_version` should be rewritten on
	non-preview, non-readonly runs (`trackBdVersionFile`,
	`cmd/bd/version_tracking.go:60-76`).

	Only strictly newer versions (`compareDottedVersions(current, last) > 0`) flag
	`upgraded = true` and populate `previousVersion`. Downgrades and first runs
	keep `upgraded = false` and `previousVersion = ""`, while still setting
	`shouldWriteLocalVersion = true` whenever `lastVersion != currentVersion`.

	@param currentVersion Running CLI version (e.g. `"1.2.1"`).
	@param lastVersion Raw or trimmed contents of `.beads/.local_version` (or `""` if absent).
	@return Detection signal and local-version write decision.
**/
function detectLocalVersionUpgrade(currentVersion:String, lastVersion:String):VersionUpgradeSignal {
	final trimmedLast = lastVersion == null ? "" : goTrimSpace(lastVersion);
	var upgraded = false;
	var prev = "";
	if (trimmedLast != "" && trimmedLast != currentVersion && compareDottedVersions(currentVersion, trimmedLast) > 0) {
		upgraded = true;
		prev = trimmedLast;
	}
	return {
		upgraded: upgraded,
		previousVersion: prev,
		shouldWriteLocalVersion: trimmedLast != currentVersion
	};
}

/**
	Returns all changelog entries newer than `sinceVersion` (`getVersionsSince`,
	`cmd/bd/version_tracking.go:101-139`).

	`entries` is ordered newest-first (matching `InfoChanges.recent`):
	- Empty `sinceVersion` or a version absent from `entries` returns a copy of
	  all `entries` in their original order.
	- Index `0` (already on the newest documented release) returns an empty array.
	- Any found index `k > 0` returns entries `0 .. k - 1` reversed into
	  chronological order (oldest first).

	@param entries Newest-first changelog entries (such as `InfoChanges.recent`).
	@param sinceVersion Previously used CLI version string.
	@return Matching changelog entries.
**/
function getVersionsSince(entries:Array<VersionChange>, sinceVersion:String):Array<VersionChange> {
	if (sinceVersion == "")
		return entries.copy();

	var startIdx = -1;
	for (i in 0...entries.length) {
		if (entries[i].version == sinceVersion) {
			startIdx = i;
			break;
		}
	}

	if (startIdx == -1)
		return entries.copy();

	if (startIdx == 0)
		return [];

	final result = new Array<VersionChange>();
	var idx = startIdx - 1;
	while (idx >= 0) {
		result.push(entries[idx]);
		idx--;
	}
	return result;
}

/**
	Renders the one-time upgrade notification printed by `bd list` and `bd ready`
	in human mode (`maybeShowUpgradeNotification`,
	`cmd/bd/version_tracking.go:153-160`).

	@param prevVersion Previous CLI version detected from `.beads/.local_version`.
	@param currentVersion Running CLI version.
	@param serverMode `true` when the active workspace uses Dolt SQL server mode.
	@return Notification lines terminated by a blank line.
**/
function renderUpgradeNotification(prevVersion:String, currentVersion:String, serverMode:Bool):String {
	final out = new StringBuf();
	out.add('🔄 bd upgraded from v${prevVersion} to v${currentVersion} since last use\n');
	out.add("💡 Run 'bd upgrade review' to see what changed\n");
	if (serverMode)
		out.add("💊 Run 'bd doctor' to verify upgrade completed cleanly\n");
	out.add("\n");
	return out.toString();
}

/**
	Validates and updates a `.beads/metadata.json` document for `bd upgrade ack`
	(`cmd/bd/upgrade.go:187-200`, `internal/configfile/configfile.go:19-76, 154-176`).

	- When `existingRaw` is `null` (file absent), constructs `DefaultConfig()`
	  (`database: "beads.db"`) with `last_bd_version` set to `lastBdVersion`.
	- When `existingRaw` is present, validates all known `configfile.Config` fields
	  via `decodeGoStruct(existingRaw, METADATA_CONFIG)`, extracts the previous
	  `last_bd_version`, writes all known fields in exact Go struct order (stripping
	  absolute `dolt_data_dir` paths), and preserves any additional custom top-level
	  JSON keys present in `existingRaw`.

	@param existingRaw Raw UTF-8 contents of `metadata.json` (or `null` when absent).
	@param lastBdVersion Current CLI version to store under `last_bd_version`.
	@param isAbsPath Platform predicate reporting whether a path is absolute.
	@return `{previousVersion, encoded}` on success, or Go-compatible parse error text.
**/
function updateMetadataJsonForAck(existingRaw:Null<String>, lastBdVersion:String, isAbsPath:String->Bool):StoreResult<MetadataAckUpdate> {
	if (existingRaw == null) {
		final defaults = new Map<String, String>();
		defaults.set("database", "beads.db");
		return Success({
			previousVersion: "",
			encoded: encodeMetadataJson(defaults, [], lastBdVersion, isAbsPath)
		});
	}

	final fields = switch decodeGoStruct(existingRaw, METADATA_CONFIG) {
		case GoJsonDecoded(decoded): decoded;
		case GoJsonFailed(message): return Failure(message);
		case GoJsonUnsupported: return Failure("invalid JSON");
	};
	final prevRaw = fields.get("last_bd_version");
	final previousVersion = prevRaw != null ? prevRaw : "";
	final extraMembers = extractExtraTopLevelMembers(existingRaw);
	return Success({
		previousVersion: previousVersion,
		encoded: encodeMetadataJson(fields, extraMembers, lastBdVersion, isAbsPath)
	});
}

/**
	Escapes HTML-sensitive characters (`&`, `<`, `>`) and Unicode line/paragraph
	separators matching Go's `encoding/json.HTMLEscape`.

	@param json Serialized JSON document text.
	@return HTML-escaped JSON document text.
**/
function escapeVersionJsonHtml(json:String):String {
	var escaped = StringTools.replace(json, "&", "\\u0026");
	escaped = StringTools.replace(escaped, "<", "\\u003c");
	escaped = StringTools.replace(escaped, ">", "\\u003e");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2028), "\\u2028");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2029), "\\u2029");
	return escaped;
}

/**
	Encodes `.beads/metadata.json` in exact `configfile.Config` struct field order
	plus any preserved extra top-level JSON members, with `last_bd_version` set to
	`lastBdVersion`.
**/
private function encodeMetadataJson(fields:Map<String, String>, extraMembers:Array<{key:String, raw:String}>, lastBdVersion:String,
		isAbsPath:String->Bool):String {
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
	pushString("project_id", fields.get("project_id"));
	pushString("global_dolt_database", fields.get("global_dolt_database"));
	pushString("global_project_id", fields.get("global_project_id"));
	pushInt("stale_closed_issues_days", fields.get("stale_closed_issues_days"));
	pushString("last_bd_version", lastBdVersion);

	for (extra in extraMembers) {
		final formatted = JsonValue.fromValidatedNative(extra.raw).renderIndented("  ", "  ");
		entries.push('  ${Json.stringify(extra.key)}: ${formatted}');
	}

	return escapeVersionJsonHtml('{\n${entries.join(",\n")}\n}');
}

/**
	Extracts top-level JSON object members whose key does not match any known
	`configfile.Config` tag (exact or Go case-folded), preserving original member
	order and last-wins duplicate semantics.
**/
private function extractExtraTopLevelMembers(raw:String):Array<{key:String, raw:String}> {
	final knownFolded = new Map<String, Bool>();
	for (f in METADATA_CONFIG.fields)
		knownFolded.set(foldAsciiKey(f.tag), true);

	final result = new Array<{key:String, raw:String}>();
	final indexByKey = new Map<String, Int>();
	var pos = skipJsonWhitespace(raw, 0);
	if (pos >= raw.length || raw.charAt(pos) != "{")
		return result;
	pos++;

	while (pos < raw.length) {
		pos = skipJsonWhitespace(raw, pos);
		if (pos >= raw.length || raw.charAt(pos) == "}")
			break;
		if (raw.charAt(pos) != '"')
			break;

		final keyEnd = scanJsonStringEnd(raw, pos);
		if (keyEnd < 0)
			break;
		final rawKeyToken = raw.substring(pos, keyEnd);
		final decodedKey = decodeJsonStringLiteral(rawKeyToken);
		pos = skipJsonWhitespace(raw, keyEnd);
		if (pos >= raw.length || raw.charAt(pos) != ":")
			break;
		pos = skipJsonWhitespace(raw, pos + 1);
		final valStart = pos;
		final valEnd = scanJsonValueEnd(raw, valStart);
		if (valEnd < 0)
			break;
		final rawValue = raw.substring(valStart, valEnd);
		if (!knownFolded.exists(foldAsciiKey(decodedKey))) {
			final existingIdx = indexByKey.get(decodedKey);
			if (existingIdx != null) {
				result[existingIdx] = {key: decodedKey, raw: rawValue};
			} else {
				indexByKey.set(decodedKey, result.length);
				result.push({key: decodedKey, raw: rawValue});
			}
		}
		pos = skipJsonWhitespace(raw, valEnd);
		if (pos < raw.length && raw.charAt(pos) == ",") {
			pos++;
			continue;
		}
		break;
	}
	return result;
}

/** Parses the leading decimal integer of `part`, matching Go's `fmt.Sscanf(part, "%d", &n)`. */
private function parseLeadingDecimalInt(part:String):Int {
	var i = 0;
	final len = part.length;
	while (i < len) {
		final c = part.charCodeAt(i);
		if (c == " ".code || c == "\t".code || c == "\n".code || c == "\r".code || c == 0x0B || c == 0x0C) {
			i++;
		} else {
			break;
		}
	}
	if (i >= len)
		return 0;

	var negative = false;
	final first = part.charCodeAt(i);
	if (first == "-".code) {
		negative = true;
		i++;
	} else if (first == "+".code) {
		i++;
	}

	var value = 0;
	var digits = 0;
	while (i < len) {
		final c = part.charCodeAt(i);
		if (c >= "0".code && c <= "9".code) {
			value = value * 10 + (c - "0".code);
			digits++;
			i++;
		} else {
			break;
		}
	}
	if (digits == 0)
		return 0;
	return negative ? -value : value;
}

/** Folds ASCII letters and `encoding/json` simple-fold equivalents for key matching. */
private function foldAsciiKey(name:String):String {
	final folded = new StringBuf();
	for (i in 0...name.length) {
		final code:Int = name.charCodeAt(i);
		if (code >= "a".code && code <= "z".code)
			folded.addChar(code - 32);
		else if (code == 0x17F)
			folded.add("S");
		else if (code == 0x212A)
			folded.add("K");
		else
			folded.add(name.charAt(i));
	}
	return folded.toString();
}

private function skipJsonWhitespace(source:String, start:Int):Int {
	var i = start;
	while (i < source.length) {
		final c = source.charAt(i);
		if (c == " " || c == "\t" || c == "\r" || c == "\n")
			i++;
		else
			break;
	}
	return i;
}

private function scanJsonStringEnd(source:String, start:Int):Int {
	if (start >= source.length || source.charAt(start) != '"')
		return -1;
	var i = start + 1;
	var escaped = false;
	while (i < source.length) {
		final c = source.charAt(i);
		if (escaped) {
			escaped = false;
		} else if (c == "\\") {
			escaped = true;
		} else if (c == '"') {
			return i + 1;
		}
		i++;
	}
	return -1;
}

private function scanJsonValueEnd(source:String, start:Int):Int {
	if (start >= source.length)
		return -1;
	final first = source.charAt(start);
	if (first == '"')
		return scanJsonStringEnd(source, start);
	if (first == "{" || first == "[") {
		var depth = 0;
		var i = start;
		while (i < source.length) {
			final c = source.charAt(i);
			if (c == '"') {
				final next = scanJsonStringEnd(source, i);
				if (next < 0)
					return -1;
				i = next;
				continue;
			}
			if (c == "{" || c == "[") {
				depth++;
			} else if (c == "}" || c == "]") {
				depth--;
				if (depth == 0)
					return i + 1;
			}
			i++;
		}
		return -1;
	}
	var i = start;
	while (i < source.length) {
		final c = source.charAt(i);
		if (c == "," || c == "}" || c == "]" || c == " " || c == "\t" || c == "\r" || c == "\n")
			break;
		i++;
	}
	return i;
}

private function decodeJsonStringLiteral(rawToken:String):String {
	if (rawToken.length < 2)
		return rawToken;
	final out = new StringBuf();
	var i = 1;
	final limit = rawToken.length - 1;
	while (i < limit) {
		final c = rawToken.charAt(i++);
		if (c != "\\") {
			out.add(c);
			continue;
		}
		if (i >= limit)
			break;
		final esc = rawToken.charAt(i++);
		switch esc {
			case '"' | "\\" | "/":
				out.add(esc);
			case "b":
				out.addChar(8);
			case "f":
				out.addChar(12);
			case "n":
				out.add("\n");
			case "r":
				out.add("\r");
			case "t":
				out.add("\t");
			case "u":
				if (i + 4 <= limit) {
					final hex = Std.parseInt("0x" + rawToken.substr(i, 4));
					if (hex != null)
						out.addChar(hex);
					i += 4;
				}
			case _:
				out.add(esc);
		}
	}
	return out.toString();
}
