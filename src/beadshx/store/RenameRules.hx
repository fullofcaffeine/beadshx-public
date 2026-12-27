package beadshx.store;

import beadshx.diagnostic.Diagnostic.causeText;
import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;
import beadshx.domain.IdentifierFailure.identifierFailureCause;
import beadshx.domain.IssuePrefix;
import beadshx.relation.DependencyRead.compareUtf8;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.uow.DerivedRowId;
import haxe.Int64;
import haxe.Json;
import haxe.crypto.Sha256;
import haxe.io.Bytes;

/** Text fields scanned and rewritten during `bd rename` and `bd rename-prefix`. */
typedef RenameTextFields = {
	final title:String;
	final description:String;
	final design:String;
	final notes:String;
	final acceptanceCriteria:String;
}

/** Result of rewriting ID references across one issue's five text fields. */
typedef RenameTextRewriteResult = {
	final changed:Bool;
	final title:String;
	final description:String;
	final design:String;
	final notes:String;
	final acceptanceCriteria:String;
}

/** Prefix count entry returned by `sortedPrefixCounts`. */
typedef PrefixCountEntry = {
	final prefix:String;
	final count:Int;
}

/** Minimal issue record needed for prefix repair planning (`bd rename-prefix --repair`). */
typedef RepairCandidate = {
	final id:String;
	final title:String;
	final description:String;
	final design:String;
	final acceptanceCriteria:String;
	final notes:String;
	final createdAt:String;
}

/** One planned issue rename during `bd rename-prefix --repair`. */
typedef PlannedRepairRename = {
	final oldId:String;
	final newId:String;
	final prefix:String;
	final number:Int;
	final candidate:RepairCandidate;
}

/** Complete deterministic plan for `bd rename-prefix --repair`. */
typedef RepairPrefixPlan = {
	final targetPrefix:String;
	final correctIssues:Array<RepairCandidate>;
	final renames:Array<PlannedRepairRename>;
	final renameMap:Map<String, String>;
}

/** One dependency edge captured before rename for events-journal replay. */
typedef RenameJournalEdge = {
	final source:String;
	final target:String;
	final kind:String;
	final metadata:String;
}

/**
	Pure, target-neutral business rules for `bd rename` and `bd rename-prefix`
	(`cmd/bd/rename.go`, `cmd/bd/rename_prefix.go`, `internal/utils/issue_id.go`,
	`internal/eventsjournal/activation.go`).

	Why: keeping regex-equivalent ID/prefix validation, word-boundary text
	rewriting, prefix detection/repair planning, RFC3339-to-UnixNano hash ID
	generation, dependency PK rekeying, and events-journal activation pure lets
	both `--interp` unit tests and compiled Go binaries run the exact same logic.
**/
final class RenameRules {
	static inline final HEX = "0123456789abcdef";

	/**
		Reports whether `newId` matches upstream `cmd/bd/rename.go:60`:
		`^[a-z]+-[a-zA-Z0-9._-]+$`.
	**/
	public static function isValidRenameId(newId:String):Bool {
		final dash = newId.indexOf("-");
		if (dash <= 0 || dash == newId.length - 1)
			return false;
		for (i in 0...dash) {
			final c = newId.charCodeAt(i);
			if (c < "a".code || c > "z".code)
				return false;
		}
		for (i in (dash + 1)...newId.length) {
			final c = newId.charCodeAt(i);
			final ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == ".".code
				|| c == "_".code || c == "-".code;
			if (!ok)
				return false;
		}
		return true;
	}

	/**
		Validates `<old-id>` and `<new-id>` for `bd rename`, matching
		`cmd/bd/rename.go:56-63`. Returns `null` when valid.
	**/
	public static function validateRenameArgs(oldId:String, newId:String, quote:String->String):Null<String> {
		if (oldId == newId)
			return "old and new IDs are the same";
		if (!isValidRenameId(newId))
			return 'invalid new ID format ${quote(newId)}: must be prefix-suffix (e.g., bd-dolt)';
		return null;
	}

	/**
		Validates a new prefix for `bd rename-prefix`, delegating directly to
		`IssuePrefix.parse` (`cmd/bd/rename_prefix.go:223-240`). Returns the
		trimmed prefix (`strings.TrimRight(raw, "-")`) on success or upstream's
		exact error text on failure.
	**/
	public static function validateAndNormalizePrefix(raw:String):StoreResult<String> {
		return switch IssuePrefix.parse(raw) {
			case Parsed(prefix):
				Success(prefix.withoutFinalHyphens());
			case Rejected(failure):
				Failure(causeText(identifierFailureCause(failure, s -> Json.stringify(s))));
		};
	}

	/** Trims all trailing `-` characters (`strings.TrimRight(value, "-")`). */
	public static function trimFinalHyphens(value:String):String {
		var end = value.length;
		while (end > 0 && value.charCodeAt(end - 1) == "-".code)
			end--;
		return end == value.length ? value : value.substr(0, end);
	}

	/**
		Replaces every match of Go's `\b` + `regexp.QuoteMeta(needle)` + `\b`
		with `replacement` (`cmd/bd/rename.go:112`).

		In Go RE2, `\b` holds between an ASCII word byte `[0-9A-Za-z_]` and a
		non-word byte (or string start/end).
	**/
	public static function replaceWordBoundary(text:String, needle:String, replacement:String):String {
		if (needle == "" || text.length < needle.length)
			return text;
		final firstIsWord = isWordChar(needle.charCodeAt(0));
		final lastIsWord = isWordChar(needle.charCodeAt(needle.length - 1));
		final out = new StringBuf();
		var pos = 0;
		final limit = text.length - needle.length;
		var changed = false;
		while (pos <= limit) {
			final found = text.indexOf(needle, pos);
			if (found < 0) {
				out.add(text.substr(pos));
				return changed ? out.toString() : text;
			}
			final prevIsWord = found > 0 && isWordChar(text.charCodeAt(found - 1));
			final afterIdx = found + needle.length;
			final nextIsWord = afterIdx < text.length && isWordChar(text.charCodeAt(afterIdx));
			if (prevIsWord != firstIsWord && lastIsWord != nextIsWord) {
				out.add(text.substr(pos, found - pos));
				out.add(replacement);
				pos = afterIdx;
				changed = true;
			} else {
				out.add(text.substr(pos, found - pos + 1));
				pos = found + 1;
			}
		}
		if (pos < text.length)
			out.add(text.substr(pos));
		return changed ? out.toString() : text;
	}

	/**
		Rewrites all word-boundary occurrences of `oldId` to `newId` across the
		five text fields of an issue (`cmd/bd/rename.go:123-143`).
	**/
	public static function rewriteIssueTextReferences(fields:RenameTextFields, oldId:String, newId:String):RenameTextRewriteResult {
		final title = replaceWordBoundary(fields.title, oldId, newId);
		final description = replaceWordBoundary(fields.description, oldId, newId);
		final design = replaceWordBoundary(fields.design, oldId, newId);
		final notes = replaceWordBoundary(fields.notes, oldId, newId);
		final acceptanceCriteria = replaceWordBoundary(fields.acceptanceCriteria, oldId, newId);
		final changed = title != fields.title
			|| description != fields.description
			|| design != fields.design
			|| notes != fields.notes
			|| acceptanceCriteria != fields.acceptanceCriteria;
		return {
			changed: changed,
			title: title,
			description: description,
			design: design,
			notes: notes,
			acceptanceCriteria: acceptanceCriteria
		};
	}

	/**
		Extracts the prefix from an issue ID, matching `utils.ExtractIssuePrefix`
		(`internal/utils/issue_id.go:23-100`).
	**/
	public static function extractIssuePrefix(issueId:String):String {
		final lastIdx = issueId.lastIndexOf("-");
		if (lastIdx <= 0)
			return "";
		final suffix = issueId.substr(lastIdx + 1);
		if (suffix.length == 0)
			return issueId.substr(0, lastIdx);
		final dotIdx = suffix.indexOf(".");
		final basePart = dotIdx > 0 ? suffix.substr(0, dotIdx) : suffix;
		if (isNumeric(basePart) || isLikelyHash(basePart))
			return issueId.substr(0, lastIdx);
		final firstIdx = issueId.indexOf("-");
		if (firstIdx <= 0)
			return "";
		return issueId.substr(0, firstIdx);
	}

	/**
		Extracts the leading integer from the suffix after the last hyphen,
		matching `utils.ExtractIssueNumber` (`internal/utils/issue_id.go:183-191`).
	**/
	public static function extractIssueNumber(issueId:String):Int {
		final idx = issueId.lastIndexOf("-");
		if (idx < 0 || idx == issueId.length - 1)
			return 0;
		return sscanfLeadingInt(issueId.substr(idx + 1));
	}

	/**
		Counts distinct non-empty prefixes across `ids`, matching
		`detectPrefixes` (`cmd/bd/rename_prefix.go:243-252`).
	**/
	public static function detectPrefixes(ids:Array<String>):Map<String, Int> {
		final counts = new Map<String, Int>();
		for (id in ids) {
			final prefix = extractIssuePrefix(id);
			if (prefix != "") {
				final cur = counts.get(prefix);
				counts.set(prefix, cur == null ? 1 : cur + 1);
			}
		}
		return counts;
	}

	/** Returns prefix counts sorted by prefix in UTF-8 byte order. */
	public static function sortedPrefixCounts(prefixes:Map<String, Int>):Array<PrefixCountEntry> {
		final entries = new Array<PrefixCountEntry>();
		for (prefix in prefixes.keys()) {
			final count = prefixes.get(prefix);
			entries.push({prefix: prefix, count: count != null ? count : 0});
		}
		entries.sort((a, b) -> compareUtf8(a.prefix, b.prefix));
		return entries;
	}

	/**
		Maps `oldId` from `oldPrefix` to `newPrefix`, matching `rewriteIssueID`
		(`cmd/bd/rename_prefix.go:410-420`, including GH#4827 and PR #5135
		prefix-shortening semantics).
	**/
	public static function rewriteIssueId(oldPrefix:String, newPrefix:String, oldId:String):String {
		final oldP = trimFinalHyphens(oldPrefix);
		final newP = trimFinalHyphens(newPrefix);
		if (oldP == "" || newP == "")
			return oldId;
		final needle = oldP + "-";
		if (StringTools.startsWith(oldId, needle))
			return newP + "-" + oldId.substr(needle.length);
		return oldId;
	}

	/**
		Replaces every match of Go's `\b<QuoteMeta(oldP)>-(\d+)\b` with
		`<newP>-$1`, matching `renamePrefixInDB` (`cmd/bd/rename_prefix.go:428-450`).
	**/
	public static function rewritePrefixNumericReferences(text:String, oldPrefix:String, newPrefix:String):String {
		final oldP = trimFinalHyphens(oldPrefix);
		final newP = trimFinalHyphens(newPrefix);
		if (oldP == "" || newP == "" || text == "")
			return text;
		final needle = oldP + "-";
		final firstIsWord = isWordChar(oldP.charCodeAt(0));
		final out = new StringBuf();
		var pos = 0;
		var changed = false;
		while (pos < text.length) {
			final found = text.indexOf(needle, pos);
			if (found < 0) {
				out.add(text.substr(pos));
				return changed ? out.toString() : text;
			}
			final prevIsWord = found > 0 && isWordChar(text.charCodeAt(found - 1));
			var digitsEnd = found + needle.length;
			while (digitsEnd < text.length && isDigit(text.charCodeAt(digitsEnd)))
				digitsEnd++;
			final hasDigits = digitsEnd > found + needle.length;
			final nextIsWord = digitsEnd < text.length && isWordChar(text.charCodeAt(digitsEnd));
			if (prevIsWord != firstIsWord && hasDigits && !nextIsWord) {
				out.add(text.substr(pos, found - pos));
				out.add(newP);
				out.add("-");
				out.add(text.substr(found + needle.length, digitsEnd - (found + needle.length)));
				pos = digitsEnd;
				changed = true;
			} else {
				out.add(text.substr(pos, found - pos + 1));
				pos = found + 1;
			}
		}
		return changed ? out.toString() : text;
	}

	/**
		Replaces every match of Go's `\b[a-z][a-z0-9-]*-[a-z0-9]+\b` whose token
		exists in `renameMap`, matching `repairPrefixes`
		(`cmd/bd/rename_prefix.go:337-366`).
	**/
	public static function rewriteRepairIdReferences(text:String, renameMap:Map<String, String>):String {
		if (text == "")
			return text;
		final out = new StringBuf();
		var pos = 0;
		var changed = false;
		while (pos < text.length) {
			final c = text.charCodeAt(pos);
			final prevIsWord = pos > 0 && isWordChar(text.charCodeAt(pos - 1));
			if (!prevIsWord && c >= "a".code && c <= "z".code) {
				// Consume longest run of [a-z0-9-] starting at pos, then backtrack
				// to the longest prefix ending in -[a-z0-9]+ at a word boundary.
				var end = pos + 1;
				while (end < text.length && isLowerAlnumOrHyphen(text.charCodeAt(end)))
					end++;
				var matchedEnd = -1;
				var probe = end;
				while (probe > pos + 2) {
					final lastChar = text.charCodeAt(probe - 1);
					final nextIsWord = probe < text.length && isWordChar(text.charCodeAt(probe));
					if (isLowerAlnum(lastChar) && !nextIsWord) {
						final candidate = text.substr(pos, probe - pos);
						final lastHyphen = candidate.lastIndexOf("-");
						if (lastHyphen > 0 && lastHyphen < candidate.length - 1) {
							var suffixOk = true;
							for (k in (lastHyphen + 1)...candidate.length) {
								if (!isLowerAlnum(candidate.charCodeAt(k))) {
									suffixOk = false;
									break;
								}
							}
							if (suffixOk) {
								matchedEnd = probe;
								break;
							}
						}
					}
					probe--;
				}
				if (matchedEnd > pos) {
					final token = text.substr(pos, matchedEnd - pos);
					final replacement = renameMap.get(token);
					if (replacement != null) {
						out.add(replacement);
						changed = true;
					} else {
						out.add(token);
					}
					pos = matchedEnd;
					continue;
				}
			}
			out.addChar(c);
			pos++;
		}
		return changed ? out.toString() : text;
	}

	/**
		Converts an RFC3339 / RFC3339Nano timestamp string to UTC `UnixNano`
		(`Int64`), matching Go's `time.Time.UnixNano()` (including signed 64-bit
		wrapping for Go's zero time `0001-01-01T00:00:00Z`).
	**/
	public static function rfc3339ToUnixNano(raw:String):Int64 {
		final s = goTrimSpace(raw);
		if (s.length < 19)
			return zeroTimeUnixNano();
		final year = Std.parseInt(s.substr(0, 4));
		final month = Std.parseInt(s.substr(5, 2));
		final day = Std.parseInt(s.substr(8, 2));
		final hour = Std.parseInt(s.substr(11, 2));
		final minute = Std.parseInt(s.substr(14, 2));
		final second = Std.parseInt(s.substr(17, 2));
		if (year == null || month == null || day == null || hour == null || minute == null || second == null)
			return zeroTimeUnixNano();

		var idx = 19;
		var nanos = 0;
		if (idx < s.length && s.charCodeAt(idx) == ".".code) {
			idx++;
			var digits = 0;
			var scale = 100000000;
			while (idx < s.length && isDigit(s.charCodeAt(idx))) {
				if (digits < 9) {
					nanos += (s.charCodeAt(idx) - "0".code) * scale;
					scale = Std.int(scale / 10);
				}
				digits++;
				idx++;
			}
		}

		var offsetSeconds = 0;
		if (idx < s.length) {
			final tz = s.charCodeAt(idx);
			if (tz == "+".code || tz == "-".code) {
				final sign = tz == "+".code ? 1 : -1;
				final offHour = Std.parseInt(s.substr(idx + 1, 2));
				final offMin = Std.parseInt(s.substr(idx + 4, 2));
				if (offHour != null && offMin != null)
					offsetSeconds = sign * (offHour * 3600 + offMin * 60);
			}
		}

		final days = daysFromCivil(year, month, day);
		final unixSeconds:Int64 = Int64.ofInt(days) * Int64.ofInt(86400) + Int64.ofInt(hour * 3600 + minute * 60 + second - offsetSeconds);
		return unixSeconds * Int64.ofInt(1000000000) + Int64.ofInt(nanos);
	}

	/**
		Generates a deterministic hash-based ID for an issue during
		`bd rename-prefix --repair`, matching `generateRepairHashID`
		(`cmd/bd/rename_prefix.go:473-508`).
	**/
	public static function generateRepairHashId(prefix:String, title:String, description:String, actor:String, createdAtRfc3339:String,
			usedIds:Map<String, Bool>):StoreResult<String> {
		final createdNano = Int64.toStr(rfc3339ToUnixNano(createdAtRfc3339));
		var attempts = 0;
		var newId = hashRepairCandidate(prefix, title, description, actor, createdNano, 0);
		while (usedIds.exists(newId) && attempts < 100) {
			attempts++;
			newId = hashRepairCandidate(prefix, title, description, actor, createdNano, attempts);
		}
		if (usedIds.exists(newId))
			return Failure('failed to generate unique ID after $attempts attempts');
		return Success(newId);
	}

	/**
		Builds the complete deterministic rename plan for
		`bd rename-prefix <target> --repair` (`cmd/bd/rename_prefix.go:264-311`).
	**/
	public static function planRepairRenames(targetPrefix:String, candidates:Array<RepairCandidate>, actor:String):StoreResult<RepairPrefixPlan> {
		final normalizedTarget = trimFinalHyphens(targetPrefix);
		final correct = new Array<RepairCandidate>();
		final incorrect = new Array<{
			candidate:RepairCandidate,
			prefix:String,
			number:Int,
			index:Int
		}>();
		for (idx in 0...candidates.length) {
			final item = candidates[idx];
			final prefix = extractIssuePrefix(item.id);
			final number = extractIssueNumber(item.id);
			if (prefix == normalizedTarget) {
				correct.push(item);
			} else {
				incorrect.push({
					candidate: item,
					prefix: prefix,
					number: number,
					index: idx
				});
			}
		}

		// Sort incorrect issues by prefix lexicographically, then by number, preserving input order on ties.
		incorrect.sort((a, b) -> {
			final cmpPrefix = compareUtf8(a.prefix, b.prefix);
			if (cmpPrefix != 0)
				return cmpPrefix;
			if (a.number != b.number)
				return a.number < b.number ? -1 : 1;
			return a.index - b.index;
		});

		final usedIds = new Map<String, Bool>();
		for (item in correct)
			usedIds.set(item.id, true);

		final renames = new Array<PlannedRepairRename>();
		final renameMap = new Map<String, String>();
		for (item in incorrect) {
			switch generateRepairHashId(normalizedTarget, item.candidate.title, item.candidate.description, actor, item.candidate.createdAt, usedIds) {
				case Failure(message):
					return Failure('failed to generate hash ID for ${item.candidate.id}: $message');
				case Success(newId):
					usedIds.set(newId, true);
					renameMap.set(item.candidate.id, newId);
					renames.push({
						oldId: item.candidate.id,
						newId: newId,
						prefix: item.prefix,
						number: item.number,
						candidate: item.candidate
					});
			}
		}

		return Success({
			targetPrefix: normalizedTarget,
			correctIssues: correct,
			renames: renames,
			renameMap: renameMap
		});
	}

	/**
		Recomputes the deterministic UUIDv5 primary key for a dependency edge
		(`depid.New(sourceId, targetId)`), used when rekeying dependency rows
		across `UpdateIssueIDInDependenciesInTx`.
	**/
	public static function dependencyRowId(sourceId:String, targetId:String):String {
		return DerivedRowId.newDependencyId(sourceId, targetId);
	}

	/**
		Determines whether the durable events journal is active for a workspace,
		matching `internal/eventsjournal/activation.go:62-110`:
		1. `BD_EVENTS_JOURNAL` env var (when present and parseable)
		2. Workspace `config.yaml` `events-journal` value (when parseable)
		3. Default `false`.
	**/
	public static function eventsJournalEnabled(envValue:Null<String>, configValue:Null<String>):Bool {
		final envBool = parseActivationBool(envValue);
		if (envBool != null)
			return envBool;
		final cfgBool = parseActivationBool(configValue);
		if (cfgBool != null)
			return cfgBool;
		return false;
	}

	/**
		Computes the post-rename journal replay edge list for a rename from
		`oldId` to `newId`: deduplicates by `(source, target, kind, metadata)`
		and sorts deterministically by `(source, target, kind)`.
	**/
	public static function sortAndDedupeJournalEdges(edges:Array<RenameJournalEdge>):Array<RenameJournalEdge> {
		final byKey = new Map<String, RenameJournalEdge>();
		for (edge in edges) {
			final key = '${edge.source}\x00${edge.target}\x00${edge.kind}\x00${edge.metadata}';
			byKey.set(key, edge);
		}
		final unique = [for (edge in byKey) edge];
		unique.sort((a, b) -> {
			final cmpSrc = compareUtf8(a.source, b.source);
			if (cmpSrc != 0)
				return cmpSrc;
			final cmpDst = compareUtf8(a.target, b.target);
			if (cmpDst != 0)
				return cmpDst;
			return compareUtf8(a.kind, b.kind);
		});
		return unique;
	}

	/** Remaps one captured journal edge's endpoints from `oldId` to `newId`. */
	public static function remapJournalEdge(edge:RenameJournalEdge, oldId:String, newId:String):RenameJournalEdge {
		return {
			source: edge.source == oldId ? newId : edge.source,
			target: edge.target == oldId ? newId : edge.target,
			kind: edge.kind,
			metadata: edge.metadata
		};
	}

	static function hashRepairCandidate(prefix:String, title:String, description:String, actor:String, createdNano:String, nonce:Int):String {
		final content = '$title|$description|$actor|$createdNano|$nonce';
		final digest = Sha256.make(Bytes.ofString(content));
		final out = new StringBuf();
		out.add(prefix);
		out.add("-");
		for (i in 0...4) {
			final b = digest.get(i);
			out.addChar(HEX.charCodeAt((b >> 4) & 0x0f));
			out.addChar(HEX.charCodeAt(b & 0x0f));
		}
		return out.toString();
	}

	static function zeroTimeUnixNano():Int64 {
		// Go's `time.Time{}.UnixNano()` (0001-01-01T00:00:00Z wrapped as signed int64).
		return Int64.parseString("-6795364578871345152");
	}

	/** Howard Hinnant's proleptic Gregorian days-since-1970-01-01 formula. */
	static function daysFromCivil(year:Int, month:Int, day:Int):Int {
		final y = year - (month <= 2 ? 1 : 0);
		final era = Std.int((y >= 0 ? y : y - 399) / 400);
		final yoe = y - era * 400;
		final mp = month + (month > 2 ? -3 : 9);
		final doy = Std.int((153 * mp + 2) / 5) + day - 1;
		final doe = yoe * 365 + Std.int(yoe / 4) - Std.int(yoe / 100) + doy;
		return era * 146097 + doe - 719468;
	}

	static function parseActivationBool(raw:Null<String>):Null<Bool> {
		if (raw == null)
			return null;
		final trimmed = goTrimSpace(raw);
		if (trimmed == "")
			return null;
		return switch trimmed {
			case "1" | "t" | "T" | "true" | "TRUE" | "True": true;
			case "0" | "f" | "F" | "false" | "FALSE" | "False": false;
			case _:
				switch trimmed.toLowerCase() {
					case "yes" | "on": true;
					case "no" | "off": false;
					case _: null;
				}
		};
	}

	static function isWordChar(code:Int):Bool {
		return (code >= "0".code && code <= "9".code)
			|| (code >= "A".code && code <= "Z".code)
			|| (code >= "a".code && code <= "z".code)
			|| code == "_".code;
	}

	static function isDigit(code:Int):Bool {
		return code >= "0".code && code <= "9".code;
	}

	static function isLowerAlnum(code:Int):Bool {
		return (code >= "a".code && code <= "z".code) || (code >= "0".code && code <= "9".code);
	}

	static function isLowerAlnumOrHyphen(code:Int):Bool {
		return isLowerAlnum(code) || code == "-".code;
	}

	static function isNumeric(s:String):Bool {
		if (s.length == 0)
			return false;
		for (i in 0...s.length)
			if (!isDigit(s.charCodeAt(i)))
				return false;
		return true;
	}

	static function isLikelyHash(s:String):Bool {
		if (s.length < 3 || s.length > 8)
			return false;
		var hasDigit = s.length == 3;
		for (i in 0...s.length) {
			final c = s.charCodeAt(i);
			if (isDigit(c))
				hasDigit = true;
			final alnum = isDigit(c) || (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code);
			if (!alnum)
				return false;
		}
		return hasDigit;
	}

	static function sscanfLeadingInt(s:String):Int {
		var idx = 0;
		while (idx < s.length) {
			final c = s.charCodeAt(idx);
			if (c == " ".code || c == "\t".code || c == "\r".code)
				idx++;
			else
				break;
		}
		var sign = 1;
		if (idx < s.length && (s.charCodeAt(idx) == "+".code || s.charCodeAt(idx) == "-".code)) {
			if (s.charCodeAt(idx) == "-".code)
				sign = -1;
			idx++;
		}
		var acc = 0;
		var sawDigit = false;
		while (idx < s.length && isDigit(s.charCodeAt(idx))) {
			acc = acc * 10 + (s.charCodeAt(idx) - "0".code);
			sawDigit = true;
			idx++;
		}
		return sawDigit ? sign * acc : 0;
	}
}
