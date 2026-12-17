package beadshx.store;

import beadshx.store.CustomConfig.goTrimSpace;
import haxe.io.Bytes;

/**
	Target-neutral claim/unclaim identity, pool, status, and commit-message rules
	(BHX-M09-04).

	Mirrors upstream `internal/storage/issueops/identity.go` (`canonicalActor`,
	`actorMatches`), `internal/storage/issueops/claim.go` (`ParseClaimPools`),
	`internal/storage/issueops/release_role.go` (`releasableStatus`),
	`internal/types/validation.go` (`CheckFieldLen("actor", ...)`), and
	`cmd/bd/dolt_autocommit.go` (`formatDoltAutoCommitMessage`).
**/
final class ClaimRules {
	public static inline final MAX_ACTOR_RUNES = 255;

	/**
		Upstream `canonicalActor` (`internal/storage/issueops/identity.go:29-49`):
		collapses any run of `.`, `_`, or `-` to one `_` so layer-respelled
		Gas Town identities compare equal. Empty stays empty.
	**/
	public static function canonicalActor(value:String):String {
		if (value == "")
			return "";
		final out = new StringBuf();
		var inSeparator = false;
		final bytes = Bytes.ofString(value);
		var index = 0;
		while (index < bytes.length) {
			final byte = bytes.get(index);
			if (byte == ".".code || byte == "_".code || byte == "-".code) {
				if (!inSeparator) {
					out.addChar("_".code);
					inSeparator = true;
				}
				index++;
			} else if (byte < 0x80) {
				out.addChar(byte);
				inSeparator = false;
				index++;
			} else {
				// Copy multi-byte UTF-8 sequence verbatim.
				var width = 1;
				if ((byte & 0xe0) == 0xc0 && index + 1 < bytes.length)
					width = 2;
				else if ((byte & 0xf0) == 0xe0 && index + 2 < bytes.length)
					width = 3;
				else if ((byte & 0xf8) == 0xf0 && index + 3 < bytes.length)
					width = 4;
				out.add(bytes.getString(index, width));
				inSeparator = false;
				index += width;
			}
		}
		return out.toString();
	}

	/**
		Upstream `actorMatches`: exact byte match fast path, falling back to
		canonicalized separator-insensitive equality.
	**/
	public static function actorMatches(left:String, right:String):Bool {
		return left == right || canonicalActor(left) == canonicalActor(right);
	}

	/**
		Upstream `ParseClaimPools`: splits comma-separated `claim.pools` config
		into trimmed non-empty pool alias strings (exact-string membership).
	**/
	public static function parseClaimPools(raw:String):Array<String> {
		final pools = new Array<String>();
		if (raw == "")
			return pools;
		for (part in raw.split(",")) {
			final trimmed = goTrimSpace(part);
			if (trimmed != "")
				pools.push(trimmed);
		}
		return pools;
	}

	/** Whether `assignee` is an exact-string match for a configured pool alias. */
	public static function isPoolAssignee(assignee:String, pools:Array<String>):Bool {
		if (assignee == "")
			return false;
		for (pool in pools)
			if (pool == assignee)
				return true;
		return false;
	}

	/** Upstream `types.CheckFieldLen("actor", value)` (`VARCHAR(255)` rune bound). */
	public static function checkActorLength(actor:String):Null<String> {
		final count = utf8RuneCount(actor);
		if (count > MAX_ACTOR_RUNES)
			return 'field exceeds maximum length: actor is $count characters (max $MAX_ACTOR_RUNES)';
		return null;
	}

	/** Whether `status` may be released by `bd unclaim` (`open` or `in_progress`). */
	public static function isReleasableStatus(status:String):Bool {
		return status == "open" || status == "in_progress";
	}

	/**
		Upstream `formatDoltAutoCommitMessage` (`cmd/bd/dolt_autocommit.go:165-196`):
		sorts unique non-empty IDs (max 5) into `bd: <cmd> (auto-commit) by <actor> [ids]`.
	**/
	public static function formatAutoCommitMessage(command:String, actor:String, issueIds:Array<String>):String {
		final cmd = goTrimSpace(command);
		final effectiveCmd = cmd == "" ? "write" : cmd;
		final trimmedActor = goTrimSpace(actor);
		final effectiveActor = trimmedActor == "" ? "unknown" : trimmedActor;

		final seen = new Map<String, Bool>();
		final unique = new Array<String>();
		for (raw in issueIds) {
			final id = goTrimSpace(raw);
			if (id == "" || seen.exists(id))
				continue;
			seen.set(id, true);
			unique.push(id);
		}
		unique.sort((left, right) -> left < right ? -1 : left == right ? 0 : 1);
		final shown = unique.length > 5 ? unique.slice(0, 5) : unique;
		if (shown.length == 0)
			return 'bd: $effectiveCmd (auto-commit) by $effectiveActor';
		return 'bd: $effectiveCmd (auto-commit) by $effectiveActor [${shown.join(", ")}]';
	}

	/** Counts UTF-8 runes matching Go's `unicode/utf8.RuneCountInString`. */
	public static function utf8RuneCount(value:String):Int {
		final bytes = Bytes.ofString(value);
		final len = bytes.length;
		var index = 0;
		var count = 0;
		while (index < len) {
			final b0 = bytes.get(index);
			if (b0 < 0x80) {
				index += 1;
			} else if ((b0 & 0xe0) == 0xc0 && index + 1 < len && (bytes.get(index + 1) & 0xc0) == 0x80) {
				final cp = ((b0 & 0x1f) << 6) | (bytes.get(index + 1) & 0x3f);
				index += cp >= 0x80 ? 2 : 1;
			} else if ((b0 & 0xf0) == 0xe0
				&& index + 2 < len
				&& (bytes.get(index + 1) & 0xc0) == 0x80 && (bytes.get(index + 2) & 0xc0) == 0x80) {
				final cp = ((b0 & 0x0f) << 12) | ((bytes.get(index + 1) & 0x3f) << 6) | (bytes.get(index + 2) & 0x3f);
				index += (cp >= 0x800 && !(cp >= 0xd800 && cp <= 0xdfff)) ? 3 : 1;
			} else if ((b0 & 0xf8) == 0xf0
				&& index + 3 < len
				&& (bytes.get(index + 1) & 0xc0) == 0x80
					&& (bytes.get(index + 2) & 0xc0) == 0x80 && (bytes.get(index + 3) & 0xc0) == 0x80) {
				final cp = ((b0 & 0x07) << 18) | ((bytes.get(index + 1) & 0x3f) << 12) | ((bytes.get(index + 2) & 0x3f) << 6) | (bytes.get(index + 3) & 0x3f);
				index += (cp >= 0x10000 && cp <= 0x10ffff) ? 4 : 1;
			} else {
				index += 1;
			}
			count += 1;
		}
		return count;
	}
}
