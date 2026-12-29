package beadshx.cli;

import beadshx.cli.CatalogViews.CatalogField;
import beadshx.cli.CatalogViews.CatalogJson;
import beadshx.cli.CatalogViews.field;
import beadshx.cli.CatalogViews.orderFields;
import beadshx.cli.CatalogViews.renderCatalogJson;
import beadshx.cli.InfoChanges.VersionChange;
import beadshx.workspace.VersionTrackingRules.escapeVersionJsonHtml;
import haxe.Json;

/** Horizontal divider length printed by `bd upgrade review` (`strings.Repeat("=", 60)`). */
private inline final REVIEW_DIVIDER = "============================================================";

/**
	Renders the `bd upgrade` group help page (`bd upgrade`, `bd upgrade --help`,
	and `bd help upgrade`), matching `cmd/bd/upgrade.go:13-25` byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function upgradeGroupHelp(globalFlags:String):String {
	return [
		"Commands for checking bd version upgrades and reviewing changes.",
		"",
		"The upgrade command helps you stay aware of bd version changes:",
		"  - bd upgrade status: Check if bd version changed since last use",
		"  - bd upgrade review: Show what's new since your last version",
		"  - bd upgrade ack: Acknowledge the current version",
		"",
		"Version tracking is automatic - bd updates metadata.json on every run.",
		"",
		"Usage:",
		"  bd upgrade [command]",
		"",
		"Available Commands:",
		"  ack         Acknowledge the current bd version",
		"  review      Review changes since last bd version",
		"  status      Check if bd version has changed",
		"",
		"Flags:",
		"  -h, --help   help for upgrade",
		""
	].join("\n") + "\n" + globalFlags + '\nUse "bd upgrade [command] --help" for more information about a command.\n';
}

/**
	Renders the `bd upgrade status --help` page (`cmd/bd/upgrade.go:27-37`)
	byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function upgradeStatusHelp(globalFlags:String):String {
	return [
		"Check if bd has been upgraded since you last used it.",
		"",
		"This command uses the version tracking that happens automatically",
		"at startup to detect if bd was upgraded.",
		"",
		"Examples:",
		"  bd upgrade status",
		"  bd upgrade status --json",
		"",
		"Usage:",
		"  bd upgrade status [flags]",
		"",
		"Flags:",
		"  -h, --help   help for status",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the `bd upgrade review --help` page (`cmd/bd/upgrade.go:79-92`)
	byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function upgradeReviewHelp(globalFlags:String):String {
	return [
		"Show what's new in bd since the last version you used.",
		"",
		"Unlike 'bd info --whats-new' which shows the last 3 versions,",
		"this command shows ALL changes since your specific last version.",
		"",
		"If you're upgrading from an old version, you'll see the complete",
		"changelog of everything that changed since then.",
		"",
		"Examples:",
		"  bd upgrade review",
		"  bd upgrade review --json",
		"",
		"Usage:",
		"  bd upgrade review [flags]",
		"",
		"Flags:",
		"  -h, --help   help for review",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders the `bd upgrade ack --help` page (`cmd/bd/upgrade.go:157-171`)
	byte-for-byte.

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function upgradeAckHelp(globalFlags:String):String {
	return [
		"Mark the current bd version as acknowledged.",
		"",
		"This updates metadata.json to record that you've seen the current",
		"version. Mainly useful after reviewing upgrade changes to suppress",
		"future upgrade notifications.",
		"",
		"Note: Version tracking happens automatically, so you don't need to",
		"run this command unless you want to explicitly mark acknowledgement.",
		"",
		"Examples:",
		"  bd upgrade ack",
		"  bd upgrade ack --json",
		"",
		"Usage:",
		"  bd upgrade ack [flags]",
		"",
		"Flags:",
		"  -h, --help   help for ack",
		""
	].join("\n") + "\n" + globalFlags;
}

/**
	Renders human output for `bd upgrade status` (`cmd/bd/upgrade.go:60-74`).

	@param upgraded Whether a version upgrade was detected on this run.
	@param previousVersion Previous version recorded before upgrade (empty if none).
	@param currentVersion Running CLI version (e.g. `"1.2.1"`).
	@param newVersionsCount Count of changelog versions newer than `previousVersion`.
	@return Human-readable status text ending with `\n`.
**/
function renderUpgradeStatusHuman(upgraded:Bool, previousVersion:String, currentVersion:String, newVersionsCount:Int):String {
	if (upgraded) {
		final out = new StringBuf();
		out.add('✨ bd upgraded from v${previousVersion} to v${currentVersion}\n');
		if (newVersionsCount > 0) {
			out.add('   ${newVersionsCount} version${pluralizeVersionCount(newVersionsCount)} with changes available\n');
			out.add("\n");
			out.add("Run 'bd upgrade review' to see what changed\n");
		}
		return out.toString();
	}
	if (previousVersion == "")
		return 'bd version: v${currentVersion} (first run or version tracking just enabled)\n';
	return 'bd version: v${currentVersion} (no upgrade detected)\n';
}

/**
	Renders `outputJSON` payload for `bd upgrade status --json`
	(`cmd/bd/upgrade.go:48-58`).

	Keys follow Go map alphabetical order (`changes_available`, `current_version`,
	`previous_version`, `schema_version`, `upgraded`) with `previous_version` and
	`changes_available` omitted when `upgraded` is `false`. Compatible with
	`writeJsonStdout` and `BD_JSON_ENVELOPE=1`.

	@param upgraded Whether a version upgrade was detected on this run.
	@param previousVersion Previous version recorded before upgrade.
	@param currentVersion Running CLI version (e.g. `"1.2.1"`).
	@param changesAvailable `true` when at least one changelog entry follows `previousVersion`.
	@return Pretty-printed HTML-escaped JSON document ending with `\n`.
**/
function renderUpgradeStatusJson(upgraded:Bool, previousVersion:String, currentVersion:String, changesAvailable:Bool):String {
	final fields = new Array<CatalogField>();
	if (upgraded) {
		fields.push(field("changes_available", JsonNumber(changesAvailable ? "true" : "false")));
		fields.push(field("current_version", JsonText(currentVersion)));
		fields.push(field("previous_version", JsonText(previousVersion)));
		fields.push(field("schema_version", JsonNumber("1")));
		fields.push(field("upgraded", JsonNumber("true")));
	} else {
		fields.push(field("current_version", JsonText(currentVersion)));
		fields.push(field("schema_version", JsonNumber("1")));
		fields.push(field("upgraded", JsonNumber("false")));
	}
	return escapeVersionJsonHtml(renderCatalogJson(JsonObject(fields)));
}

/**
	Renders human output for `bd upgrade review` (`cmd/bd/upgrade.go:105-153`).

	Also used for the upstream quirk where `bd upgrade review --json` prints human
	text whenever `previousVersion == ""` or `!upgraded` (`cmd/bd/upgrade.go:105-115`).

	@param upgraded Whether a version upgrade was detected on this run.
	@param previousVersion Previous version recorded before upgrade (empty if none).
	@param currentVersion Running CLI version (e.g. `"1.2.1"`).
	@param newVersions Changelog entries returned by `getVersionsSince`.
	@return Human-readable review text ending with `\n`.
**/
function renderUpgradeReviewHuman(upgraded:Bool, previousVersion:String, currentVersion:String, newVersions:Array<VersionChange>):String {
	if (previousVersion == "")
		return "No previous version recorded\nRun 'bd info --whats-new' to see recent changes\n";

	if (!upgraded)
		return 'You\'re already on v${currentVersion} (no upgrade detected)\nRun \'bd info --whats-new\' to see recent changes\n';

	final out = new StringBuf();
	out.add('\n🔄 Upgraded from v${previousVersion} to v${currentVersion}\n');
	out.add('${REVIEW_DIVIDER}\n\n');

	if (newVersions.length == 0) {
		out.add('v${currentVersion} is newer than v${previousVersion} but not in changelog\n');
		out.add("Run 'bd info --whats-new' to see recent documented changes\n");
		return out.toString();
	}

	for (vc in newVersions) {
		final marker = vc.version == currentVersion ? " ← current" : "";
		out.add('## v${vc.version} (${vc.date})${marker}\n\n');
		for (change in vc.changes)
			out.add('  • ${change}\n');
		out.add("\n");
	}

	out.add("💡 Run 'bd upgrade ack' to mark this version as seen\n\n");
	return out.toString();
}

/**
	Renders `outputJSON` payload for `bd upgrade review --json` when an upgrade
	was detected (`cmd/bd/upgrade.go:119-125`).

	Without `BD_JSON_ENVELOPE=1` (`structOrder = false`), Go's `outputJSON`
	round-trips the payload through `map[string]interface{}`, so every
	`VersionChange` element sorts its keys alphabetically (`changes`, `date`,
	`version`). With `BD_JSON_ENVELOPE=1` (`structOrder = true`), each
	`VersionChange` keeps Go struct field order (`version`, `date`, `changes`).

	@param currentVersion Running CLI version (e.g. `"1.2.1"`).
	@param previousVersion Previous version recorded before upgrade.
	@param newVersions Changelog entries returned by `getVersionsSince`.
	@param structOrder `true` when `BD_JSON_ENVELOPE=1` preserves struct field order.
	@return Pretty-printed HTML-escaped JSON document ending with `\n`.
**/
function renderUpgradeReviewJson(currentVersion:String, previousVersion:String, newVersions:Array<VersionChange>, structOrder:Bool = false):String {
	final encodedVersions = [
		for (vc in newVersions)
			JsonObject(orderFields([
				field("version", JsonText(vc.version)),
				field("date", JsonText(vc.date)),
				field("changes", JsonList([for (change in vc.changes) JsonText(change)]))
			], structOrder))
	];
	return escapeVersionJsonHtml(renderCatalogJson(JsonObject([
		field("current_version", JsonText(currentVersion)),
		field("new_versions", JsonList(encodedVersions)),
		field("previous_version", JsonText(previousVersion)),
		field("schema_version", JsonNumber("1"))
	])));
}

/**
	Renders human output for `bd upgrade ack` (`cmd/bd/upgrade.go:213-219`).

	@param currentVersion Running CLI version (e.g. `"1.2.1"`).
	@param previousVersion Previous `last_bd_version` read from `metadata.json`.
	@return Confirmation line ending with `\n`.
**/
function renderUpgradeAckHuman(currentVersion:String, previousVersion:String):String {
	if (previousVersion == currentVersion)
		return '✓ Already on v${currentVersion}\n';
	if (previousVersion == "")
		return '✓ Acknowledged bd v${currentVersion}\n';
	return '✓ Acknowledged upgrade from v${previousVersion} to v${currentVersion}\n';
}

/**
	Renders `outputJSON` payload for `bd upgrade ack --json`
	(`cmd/bd/upgrade.go:205-211`).

	Keys follow Go map alphabetical order (`acknowledged`, `current_version`,
	`previous_version`, `schema_version`) and are compatible with
	`writeJsonStdout` and `BD_JSON_ENVELOPE=1`.

	@param currentVersion Running CLI version (e.g. `"1.2.1"`).
	@param previousVersion Previous `last_bd_version` read from `metadata.json`.
	@return Pretty-printed HTML-escaped JSON document ending with `\n`.
**/
function renderUpgradeAckJson(currentVersion:String, previousVersion:String):String {
	return
		escapeVersionJsonHtml('{\n  "acknowledged": true,\n  "current_version": ${Json.stringify(currentVersion)},\n  "previous_version": ${Json.stringify(previousVersion)},\n  "schema_version": 1\n}\n');
}

/**
	Formats `HandleErrorWithHint` stderr JSON payload for `bd upgrade ack` when
	no active workspace is found (`cmd/bd/errors.go:57-78, 99-107`).

	@param message Primary error message.
	@param hint Actionable diagnostic hint.
	@param envelope `true` when `BD_JSON_ENVELOPE=1` is active.
	@return Pretty-printed JSON error object ending with `\n`.
**/
function renderUpgradeErrorWithHintJson(message:String, hint:String, envelope:Bool):String {
	if (envelope) {
		return
			escapeVersionJsonHtml('{\n  "data": {\n    "error": ${Json.stringify(message)},\n    "hint": ${Json.stringify(hint)}\n  },\n  "schema_version": 1\n}\n');
	}
	return escapeVersionJsonHtml('{\n  "error": ${Json.stringify(message)},\n  "hint": ${Json.stringify(hint)},\n  "schema_version": 1\n}\n');
}

/** Returns `""` for count `1` and `"s"` otherwise (`pluralize`, `cmd/bd/upgrade.go:224-229`). */
private function pluralizeVersionCount(count:Int):String {
	return count == 1 ? "" : "s";
}
