package beadshx.store;

import beadshx.domain.CustomStatus as DomainCustomStatus;
import beadshx.domain.IssueStatus;
import beadshx.domain.IssueType;
import beadshx.domain.StatusCategory;
import beadshx.domain.StorageClass;
import haxe.Int64;
import haxe.crypto.Sha256;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/** One dependency edge decoded from a JSONL issue line (`types.Dependency`). */
typedef ImportDependency = {
	final id:String;
	final issueId:String;
	final dependsOnId:String;
	final depType:String;
	final createdAt:String;
	final createdBy:String;
	final metadata:String;
	final threadId:String;
}

/** One comment decoded from a JSONL issue line (`types.Comment`), accepting string or legacy int64 `id`. */
typedef ImportComment = {
	final id:String;
	final issueId:String;
	final author:String;
	final text:String;
	final createdAt:String;
}

/** One compound-molecule bond reference decoded from a JSONL issue line (`types.BondRef`). */
typedef ImportBondRef = {
	final sourceId:String;
	final bondType:String;
	final bondPoint:String;
}

/** One persistent memory entry decoded from a JSONL line with `"_type":"memory"`. */
typedef ImportMemory = {
	final key:String;
	final value:String;
}

/** Full issue record decoded from one JSONL line (`types.Issue` + `wisp_plane` override). */
typedef ImportIssue = {
	final id:String;
	final title:String;
	final description:String;
	final design:String;
	final acceptanceCriteria:String;
	final notes:String;
	final specId:String;
	final status:String;
	final priority:Int;
	final issueType:String;
	final assignee:String;
	final owner:String;
	final estimatedMinutes:OptionalInt;
	final createdAt:String;
	final createdBy:String;
	final updatedAt:String;
	final startedAt:Null<String>;
	final closedAt:Null<String>;
	final closeReason:String;
	final closedBySession:String;
	final leaseExpiresAt:Null<String>;
	final heartbeatAt:Null<String>;
	final leaseGrantedNode:String;
	final dueAt:Null<String>;
	final deferUntil:Null<String>;
	final externalRef:Null<String>;
	final sourceSystem:String;
	final sourceRepo:String;
	final metadata:String;
	final compactionLevel:Int;
	final compactedAt:Null<String>;
	final compactedAtCommit:Null<String>;
	final originalSize:Int;
	final labels:Array<String>;
	final dependencies:Array<ImportDependency>;
	final comments:Array<ImportComment>;
	final sender:String;
	final ephemeral:Bool;
	final noHistory:Bool;
	final wispType:String;
	final storageClass:String;
	final pinned:Bool;
	final isTemplate:Bool;
	final bondedFrom:Array<ImportBondRef>;
	final awaitType:String;
	final awaitId:String;
	final timeoutNanos:Int64;
	final waiters:Array<String>;
	final molType:String;
	final workType:String;
	final eventKind:String;
	final actor:String;
	final target:String;
	final payload:String;
	final wispPlaneOverride:Null<Bool>;
}

/** Pure projection of an existing local issue for stale-guard comparison and 13-field diffing. */
typedef LocalIssueComparable = {
	final id:String;
	final status:String;
	final priority:Int;
	final issueType:String;
	final assignee:String;
	final title:String;
	final description:String;
	final design:String;
	final acceptanceCriteria:String;
	final notes:String;
	final closeReason:String;
	final externalRef:Null<String>;
	final estimatedMinutes:OptionalInt;
	final metadata:String;
	final updatedAt:String;
}

/** Summary of fields modified on one existing local issue (`ImportChange` in `cmd/bd/import_shared.go`). */
typedef ImportChange = {
	final id:String;
	final changes:String;
}

/** Pre-write classification of incoming issues against local store rows (`importChangePlan`). */
typedef ImportChangePlan = {
	final updates:Array<ImportChange>;
	final tieKeptLocal:Array<String>;
	final newIds:Array<String>;
	final newCount:Int;
}

/** Output of `ImportRules.filterStaleImportIssues`. */
typedef ImportFilterResult = {
	final filtered:Array<ImportIssue>;
	final staleSkippedIds:Array<String>;
	final plan:ImportChangePlan;
}

/** Output of `ImportRules.classifyDryRunImport` matching `classifyDryRunImport`. */
typedef ImportDryRunClassification = {
	final created:Int;
	final updated:Int;
	final unchanged:Int;
	final skipped:Int;
	final importedIds:Array<String>;
	final staleSkippedIds:Array<String>;
	final updatedIssues:Array<ImportChange>;
	final tieKeptLocalIds:Array<String>;
}

/** Final outcome assembled from pre-filter classification and transactional write results. */
typedef ImportAssembledOutcome = {
	final created:Int;
	final updated:Int;
	final skipped:Int;
	final importedIds:Array<String>;
	final staleSkippedIds:Array<String>;
	final skippedDependencies:Array<String>;
	final updatedIssues:Array<ImportChange>;
	final tieKeptLocalIds:Array<String>;
}

/** Outcome of parsing one raw line from a JSONL stream. */
enum ImportJsonlLineOutcome {
	LineSkipped;
	LineMemory(memory:ImportMemory);
	LineIssue(issue:ImportIssue);
	LineError(message:String);
}

/** Result of filtering cross-bucket regular <-> wisp dependencies in one batch. */
typedef MixedBucketFilterResult = {
	final issues:Array<ImportIssue>;
	final skipped:Array<String>;
}

/** One issue's dependencies deferred to Phase 2 of a chunked import. */
typedef DeferredImportEdges = {
	final origIndex:Int;
	final issue:ImportIssue;
	final deps:Array<ImportDependency>;
}

/** Ordered issues, original indices, Phase-1 narrowed issues, and Phase-2 deferred edges for chunked import. */
typedef ImportChunkPlan = {
	final ordered:Array<ImportIssue>;
	final orderedIndices:Array<Int>;
	final phase1Issues:Array<ImportIssue>;
	final deferred:Array<DeferredImportEdges>;
}

/** Result of title-based `--dedup` filtering against existing open issues. */
typedef TitleDedupResult = {
	final kept:Array<ImportIssue>;
	final skipped:Int;
}

/**
	Pure, target-neutral domain rules for `bd import` (`cmd/bd/import.go`,
	`cmd/bd/import_shared.go`, `internal/storage/issueops/create.go`).

	Why: keeps JSONL record decoding, wisp-plane resolution, title deduplication,
	whole-second stale filtering, 13-field diffing, content hashing, validation,
	cross-bucket dependency filtering, and Kahn chunk ordering 100% deterministic
	and testable under Haxe `--interp` with zero native Go or SQL imports.
**/
final class ImportRules {
	public static inline final DEFAULT_CHUNK_SIZE = 250;
	public static inline final INTER_CHUNK_PAUSE_MS = 150;
	public static inline final MAX_FIELD_RUNES = 255;
	public static inline final MAX_TITLE_BYTES = 500;
	public static inline final GO_ZERO_TIME = "0001-01-01T00:00:00Z";

	static inline final HEX = "0123456789abcdef";

	/** Go zero time (`0001-01-01T00:00:00Z`) in Unix seconds: `-62135596800`. */
	static final GO_ZERO_EPOCH_SECONDS:Int64 = Int64.parseString("-62135596800");

	/**
		Parses one raw JSONL line using upstream `parseImportRecords` rules
		(`cmd/bd/import.go:241-288`, `cmd/bd/import_shared.go:1062-1119`):
		- Skips empty lines (`""`), `"_schema"` header lines, and `"tombstone"` rows.
		- Recognizes `"_type":"memory"` lines (keeping entries where both `key`
		  and `value` are non-empty).
		- Decodes full `types.Issue` fields (ignoring unknown fields), accepting
		  both string and legacy int64 `Comment.id`, applying `wisp_plane` /
		  legacy `wisp` / promoted `no_history` plane rules, and defaulting
		  empty `status` to `"open"` and `issue_type` to `"task"` while preserving
		  `priority: 0`.
	**/
	public static function parseJsonlLine(line:String):ImportJsonlLineOutcome {
		if (line == "")
			return LineSkipped;

		final parsed = new ImportJsonParser(line).parse();
		final members = switch parsed {
			case JsonInvalid(reason):
				return LineError('failed to parse JSONL line: $reason');
			case JsonParsed(JObject(fields)):
				fields;
			case JsonParsed(other):
				return LineError('failed to parse JSONL line: json: cannot unmarshal ${jsonKindName(other)} into Go value of type map[string]json.RawMessage');
		};

		// Peek exact keys matching Go's `map[string]json.RawMessage` lookup.
		if (findExactMember(members, "_schema") != null)
			return LineSkipped;

		final rawType = findExactMember(members, "_type");
		if (rawType != null) {
			switch rawType.value {
				case JString("memory"):
					return decodeMemoryRecord(members);
				case _:
			}
		}

		return decodeIssueRecord(members);
	}

	/**
		Reports whether `issue` routes to the `wisps` table (`issueops.IsWisp`).
		`wispPlaneOverride`, when non-null, wins over `ephemeral` / `noHistory`.
	**/
	public static function isWisp(issue:ImportIssue):Bool {
		if (issue.wispPlaneOverride != null)
			return issue.wispPlaneOverride;
		return issue.ephemeral || issue.noHistory;
	}

	/**
		Reports whether every issue in `issues` routes to wisps by flags alone
		(`issueops.AllWisps` in `internal/storage/issueops/create.go:601-608`).
	**/
	public static function allWisps(issues:Array<ImportIssue>):Bool {
		for (issue in issues) {
			if (!issue.ephemeral && !issue.noHistory)
				return false;
		}
		return true;
	}

	/**
		Reports whether a dependency type affects `bd ready` (`types.DependencyType.AffectsReadyWork`):
		`blocks`, `parent-child`, `conditional-blocks`, or `waits-for`.
	**/
	public static function affectsReadyWork(depType:String):Bool {
		return depType == "blocks" || depType == "parent-child" || depType == "conditional-blocks" || depType == "waits-for";
	}

	/**
		Reports whether a Go `FileMode.String()` value has the `ModeCharDevice`
		type bit set (`'c'` before the 9 Unix permission characters).
	**/
	public static function modeTextIsCharDevice(modeText:String):Bool {
		return modeText.length > 9 && modeText.substr(0, modeText.length - 9).indexOf("c") >= 0;
	}

	/**
		Formats the Dolt commit message produced after importing issues and/or
		memories (`cmd/bd/import.go:344-348`).
	**/
	public static function formatCommitMessage(createdCount:Int, memoryCount:Int, sourceBaseName:String):String {
		var message = 'bd import: $createdCount issues';
		if (memoryCount > 0)
			message += ', $memoryCount memories';
		message += ' from $sourceBaseName';
		return message;
	}

	/**
		Computes the exact upstream SHA-256 content hash for an imported issue
		(`types.Issue.ComputeContentHash` in `internal/types/types.go:195-248`).
	**/
	public static function computeContentHash(issue:ImportIssue):String {
		final buffer = new BytesBuffer();
		inline function writeField(value:String):Void {
			buffer.add(Bytes.ofString(value));
			buffer.addByte(0);
		}
		writeField(issue.title);
		writeField(issue.description);
		writeField(issue.design);
		writeField(issue.acceptanceCriteria);
		writeField(issue.notes);
		writeField(issue.specId);
		writeField(issue.status);
		writeField(Std.string(issue.priority));
		writeField(issue.issueType);
		writeField(issue.assignee);
		writeField(issue.owner);
		writeField(issue.createdBy);
		writeField(issue.externalRef != null ? issue.externalRef : "");
		writeField(issue.sourceSystem);
		writeField(issue.pinned ? "pinned" : "");
		writeField(issue.metadata);
		writeField(issue.isTemplate ? "template" : "");
		for (br in issue.bondedFrom) {
			writeField(br.sourceId);
			writeField(br.bondType);
			writeField(br.bondPoint);
		}
		writeField(issue.awaitType);
		writeField(issue.awaitId);
		writeField(Int64.toStr(issue.timeoutNanos));
		for (waiter in issue.waiters)
			writeField(waiter);
		writeField(issue.molType);
		writeField(issue.workType);
		writeField(issue.eventKind);
		writeField(issue.actor);
		writeField(issue.target);
		writeField(issue.payload);

		final sum = Sha256.make(buffer.getBytes());
		return bytesToHex(sum);
	}

	/**
		Validates a prepared import issue against upstream `types.Issue.ValidateWithCustom`
		(`internal/types/types.go:377-435`), returning `null` when valid or the
		first validation error message.
	**/
	public static function validateImportIssue(issue:ImportIssue, customStatuses:Array<String>, customTypes:Array<String>):Null<String> {
		final titleBytes = Bytes.ofString(issue.title).length;
		if (titleBytes == 0)
			return "title is required";
		if (titleBytes > MAX_TITLE_BYTES)
			return 'title must be $MAX_TITLE_BYTES characters or less (got $titleBytes)';
		if (issue.priority < 0 || issue.priority > 4)
			return 'priority must be between 0 and 4 (got ${issue.priority})';

		final domainStatuses = [
			for (name in customStatuses)
				({
					name:IssueStatus.ofStored(name), category:StatusCategory.UNSPECIFIED
				} : DomainCustomStatus)
		];
		switch IssueStatus.parse(issue.status, domainStatuses) {
			case Valid(_):
			case Invalid(_):
				return 'invalid status: ${issue.status}';
		}

		switch IssueType.parse(issue.issueType, customTypes) {
			case Valid(_):
			case Invalid(_):
				return 'invalid issue type: ${issue.issueType}';
		}

		switch issue.estimatedMinutes {
			case IntAbsent:
			case IntPresent(minutes) if (minutes < 0):
				return "estimated_minutes cannot be negative";
			case IntPresent(_):
		}

		final hasClosedAt = issue.closedAt != null && issue.closedAt != "" && !isZeroTimestamp(issue.closedAt);
		if (issue.status == "closed" && !hasClosedAt)
			return "closed issues must have closed_at timestamp";
		if (issue.status != "closed" && hasClosedAt)
			return "non-closed issues cannot have closed_at timestamp";

		if (issue.metadata != "") {
			switch new ImportJsonParser(issue.metadata).parse() {
				case JsonParsed(_):
				case JsonInvalid(_):
					return "metadata must be valid JSON";
			}
		}

		if (issue.ephemeral && issue.noHistory)
			return "ephemeral and no_history are mutually exclusive";

		final sc = StorageClass.ofStored(issue.storageClass);
		if (!sc.isValid())
			return 'invalid storage class "${issue.storageClass}" (must be versioned, unversioned, or ephemeral)';
		if (issue.storageClass != "") {
			final wispFlags = issue.ephemeral || issue.noHistory;
			if (wispFlags && issue.storageClass != "ephemeral")
				return 'storage class "${issue.storageClass}" conflicts with ephemeral/no_history (wisp-plane records are storage class ephemeral)';
			if (!wispFlags && issue.storageClass == "ephemeral")
				return "storage class ephemeral requires the ephemeral flag (create with --ephemeral)";
		}

		final assigneeErr = checkFieldLen("assignee", issue.assignee);
		if (assigneeErr != null)
			return assigneeErr;
		final ownerErr = checkFieldLen("owner", issue.owner);
		if (ownerErr != null)
			return ownerErr;
		return null;
	}

	/**
		Checks UTF-8 rune length against the 255-rune VARCHAR column limit
		(`types.CheckFieldLen`).
	**/
	public static function checkFieldLen(name:String, value:String):Null<String> {
		final count = utf8RuneCount(value);
		if (count > MAX_FIELD_RUNES)
			return 'field exceeds maximum length: $name is $count characters (max $MAX_FIELD_RUNES)';
		return null;
	}

	/**
		Reports whether `ts` is empty or represents Go's zero `time.Time`
		(`0001-01-01T00:00:00Z`).
	**/
	public static function isZeroTimestamp(ts:Null<String>):Bool {
		if (ts == null || ts == "")
			return true;
		final secs = parseTimestampEpochSeconds(ts);
		return secs != null && Int64.compare(secs, GO_ZERO_EPOCH_SECONDS) == 0;
	}

	/**
		Parses an RFC3339 / RFC3339Nano / MySQL UTC datetime string into whole
		UTC Unix epoch seconds (truncating any sub-second fractional digits,
		matching Go `t.UTC().Truncate(time.Second).Unix()`). Returns `null` if
		`ts` is empty or malformed.
	**/
	public static function parseTimestampEpochSeconds(ts:String):Null<Int64> {
		if (ts == "" || ts.length < 19)
			return null;
		// YYYY-MM-DD[T|t| ]HH:MM:SS[(.fraction)][Z|z|+HH:MM|-HH:MM]
		if (ts.charAt(4) != "-" || ts.charAt(7) != "-" || ts.charAt(13) != ":" || ts.charAt(16) != ":")
			return null;
		final sep = ts.charAt(10);
		if (sep != "T" && sep != "t" && sep != " ")
			return null;

		final year = parseFixedDigits(ts, 0, 4);
		final month = parseFixedDigits(ts, 5, 2);
		final day = parseFixedDigits(ts, 8, 2);
		final hour = parseFixedDigits(ts, 11, 2);
		final minute = parseFixedDigits(ts, 14, 2);
		final second = parseFixedDigits(ts, 17, 2);
		if (year == null || month == null || day == null || hour == null || minute == null || second == null)
			return null;
		if (month < 1 || month > 12)
			return null;
		if (day < 1 || day > daysInMonth(year, month))
			return null;
		if (hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59)
			return null;

		var pos = 19;
		if (pos < ts.length && ts.charAt(pos) == ".") {
			pos++;
			final fracStart = pos;
			while (pos < ts.length && isAsciiDigit(ts.charCodeAt(pos)))
				pos++;
			if (pos == fracStart || pos - fracStart > 9)
				return null;
		}

		var offsetSeconds = 0;
		if (pos == ts.length) {
			// Bare MySQL DATETIME (only valid with space separator, treated as UTC).
			if (sep != " ")
				return null;
		} else {
			final tzChar = ts.charAt(pos);
			if (tzChar == "Z" || tzChar == "z") {
				pos++;
				if (pos != ts.length)
					return null;
			} else if (tzChar == "+" || tzChar == "-") {
				if (pos + 6 != ts.length || ts.charAt(pos + 3) != ":")
					return null;
				final tzHour = parseFixedDigits(ts, pos + 1, 2);
				final tzMin = parseFixedDigits(ts, pos + 4, 2);
				if (tzHour == null || tzMin == null || tzHour > 23 || tzMin > 59)
					return null;
				final totalOffset = tzHour * 3600 + tzMin * 60;
				offsetSeconds = tzChar == "+" ? totalOffset : -totalOffset;
			} else {
				return null;
			}
		}

		final days = daysFromCivil(year, month, day);
		final daySeconds = Int64.ofInt(hour * 3600 + minute * 60 + second - offsetSeconds);
		return Int64.add(Int64.mul(days, Int64.ofInt(86400)), daySeconds);
	}

	/**
		Formats whole UTC Unix epoch seconds as MySQL `DATETIME(0)` text
		(`"YYYY-MM-DD HH:MM:SS"`).
	**/
	public static function formatEpochSecondsSqlUtc(epochSeconds:Int64):String {
		final secPerDay = Int64.ofInt(86400);
		final dm = Int64.divMod(epochSeconds, secPerDay);
		var days = dm.quotient;
		var rem = Int64.toInt(dm.modulus);
		if (rem < 0) {
			rem += 86400;
			days = Int64.sub(days, Int64.ofInt(1));
		}
		final civil = civilFromDays(days);
		final hour = Std.int(rem / 3600);
		final remMin = rem - hour * 3600;
		final minute = Std.int(remMin / 60);
		final second = remMin - minute * 60;
		return padZero(civil.year, 4) + "-" + padZero(civil.month, 2) + "-" + padZero(civil.day, 2) + " " + padZero(hour, 2) + ":" + padZero(minute, 2)
			+ ":" + padZero(second, 2);
	}

	/**
		Converts a valid RFC3339 / MySQL timestamp string to UTC `"YYYY-MM-DD HH:MM:SS"`,
		or returns `null` when empty, zero, or invalid.
	**/
	public static function toSqlUtcDatetime(ts:Null<String>):Null<String> {
		if (ts == null || ts == "" || isZeroTimestamp(ts))
			return null;
		final secs = parseTimestampEpochSeconds(ts);
		return secs != null ? formatEpochSecondsSqlUtc(secs) : null;
	}

	/**
		Removes incoming issues whose lowercase title matches any existing
		non-closed local issue (`filterDuplicatesByTitle` in `cmd/bd/import.go:487-510`).
	**/
	public static function filterDuplicatesByTitle(issues:Array<ImportIssue>, existing:Array<{title:String, status:String}>):TitleDedupResult {
		final openTitles = new Map<String, Bool>();
		for (item in existing) {
			if (item.status != "closed")
				openTitles.set(item.title.toLowerCase(), true);
		}
		final kept = new Array<ImportIssue>();
		var skipped = 0;
		for (issue in issues) {
			if (openTitles.exists(issue.title.toLowerCase())) {
				skipped++;
				continue;
			}
			kept.push(issue);
		}
		return {kept: kept, skipped: skipped};
	}

	/**
		Summarizes differences between a local issue row and an incoming import
		row across the exact 13 fields in upstream `importRowChangeSummary`
		(`cmd/bd/import_shared.go:896-942`). Returns `""` when all 13 match.
	**/
	public static function importRowChangeSummary(local:LocalIssueComparable, incoming:ImportIssue):String {
		final parts = new Array<String>();
		if (local.status != incoming.status)
			parts.push('status ${local.status} → ${incoming.status}');
		if (local.priority != incoming.priority)
			parts.push('priority ${local.priority} → ${incoming.priority}');
		if (local.issueType != incoming.issueType)
			parts.push('type ${local.issueType} → ${incoming.issueType}');
		if (local.assignee != incoming.assignee)
			parts.push("assignee");
		if (local.title != incoming.title)
			parts.push("title");
		if (local.description != incoming.description)
			parts.push("description");
		if (local.design != incoming.design)
			parts.push("design");
		if (local.acceptanceCriteria != incoming.acceptanceCriteria)
			parts.push("acceptance_criteria");
		if (local.notes != incoming.notes)
			parts.push(incoming.notes == "" ? "notes cleared" : "notes");
		if (local.closeReason != incoming.closeReason)
			parts.push("close_reason");
		if (!nullableStringEqual(local.externalRef, incoming.externalRef))
			parts.push("external_ref");
		if (!optionalIntEqual(local.estimatedMinutes, incoming.estimatedMinutes))
			parts.push("estimate");
		if (local.metadata != incoming.metadata)
			parts.push("metadata");
		return parts.join(", ");
	}

	/**
		Pre-filters incoming issues against existing local rows using whole-second
		UTC `updated_at` comparison (`filterStaleImportIssues` in `cmd/bd/import_shared.go:673-785`):
		- Strictly older incoming rows are dropped into `staleSkippedIds`.
		- Same-second ties are kept for aux-table merge and recorded in
		  `plan.tieKeptLocal` when the 13-field diff is non-empty.
		- Strictly newer incoming rows are kept and recorded in `plan.updates`
		  when the 13-field diff is non-empty.
		- Missing/zero incoming `updated_at` or empty ID rows are kept and
		  classified by existence against `localById`.
	**/
	public static function filterStaleImportIssues(issues:Array<ImportIssue>, localById:Map<String, LocalIssueComparable>):ImportFilterResult {
		final updates = new Array<ImportChange>();
		final tieKeptLocal = new Array<String>();
		final newIds = new Array<String>();
		final newIdsSeen = new Map<String, Bool>();
		var newCount = 0;

		function addNew(id:String):Void {
			newCount++;
			if (id == "" || newIdsSeen.exists(id))
				return;
			newIdsSeen.set(id, true);
			newIds.push(id);
		}

		var hasAnyId = false;
		for (issue in issues) {
			if (issue.id != "") {
				hasAnyId = true;
				break;
			}
		}
		if (!hasAnyId) {
			for (issue in issues)
				addNew(issue.id);
			return {
				filtered: issues.copy(),
				staleSkippedIds: [],
				plan: {
					updates: updates,
					tieKeptLocal: tieKeptLocal,
					newIds: newIds,
					newCount: newCount
				}
			};
		}

		// Upstream ignores local rows whose UpdatedAt is zero.
		final validLocal = new Map<String, LocalIssueComparable>();
		var hasAnyValidLocal = false;
		for (id => local in localById) {
			if (id != "" && !isZeroTimestamp(local.updatedAt)) {
				validLocal.set(id, local);
				hasAnyValidLocal = true;
			}
		}
		if (!hasAnyValidLocal) {
			for (issue in issues)
				addNew(issue.id);
			return {
				filtered: issues.copy(),
				staleSkippedIds: [],
				plan: {
					updates: updates,
					tieKeptLocal: tieKeptLocal,
					newIds: newIds,
					newCount: newCount
				}
			};
		}

		final filtered = new Array<ImportIssue>();
		final skippedIds = new Array<String>();
		for (issue in issues) {
			if (issue.id == "" || isZeroTimestamp(issue.updatedAt)) {
				final local = issue.id != "" ? validLocal.get(issue.id) : null;
				if (local != null) {
					updates.push({
						id: issue.id,
						changes: importRowChangeSummary(local, issue)
					});
				} else {
					addNew(issue.id);
				}
				filtered.push(issue);
				continue;
			}
			final local = validLocal.get(issue.id);
			if (local == null) {
				filtered.push(issue);
				addNew(issue.id);
				continue;
			}
			final incomingSec = parseTimestampEpochSeconds(issue.updatedAt);
			final localSec = parseTimestampEpochSeconds(local.updatedAt);
			if (incomingSec == null || localSec == null) {
				filtered.push(issue);
				continue;
			}
			final cmp = Int64.compare(incomingSec, localSec);
			if (cmp < 0) {
				skippedIds.push(issue.id);
				continue;
			}
			final summary = importRowChangeSummary(local, issue);
			if (summary != "") {
				if (cmp == 0)
					tieKeptLocal.push(issue.id);
				else
					updates.push({id: issue.id, changes: summary});
			}
			filtered.push(issue);
		}

		return {
			filtered: filtered,
			staleSkippedIds: skippedIds,
			plan: {
				updates: updates,
				tieKeptLocal: tieKeptLocal,
				newIds: newIds,
				newCount: newCount
			}
		};
	}

	/**
		Classifies incoming rows purely by local existence without stale checks
		(`classifyImportIssuesExistence` in `cmd/bd/import_shared.go:793-844`),
		used by `--dry-run --allow-stale`.
	**/
	public static function classifyImportIssuesExistence(issues:Array<ImportIssue>, localById:Map<String, LocalIssueComparable>):ImportChangePlan {
		final updates = new Array<ImportChange>();
		final newIds = new Array<String>();
		final newIdsSeen = new Map<String, Bool>();
		var newCount = 0;

		for (issue in issues) {
			final local = issue.id != "" ? localById.get(issue.id) : null;
			if (local == null) {
				newCount++;
				if (issue.id != "" && !newIdsSeen.exists(issue.id)) {
					newIdsSeen.set(issue.id, true);
					newIds.push(issue.id);
				}
				continue;
			}
			updates.push({
				id: issue.id,
				changes: importRowChangeSummary(local, issue)
			});
		}
		return {
			updates: updates,
			tieKeptLocal: [],
			newIds: newIds,
			newCount: newCount
		};
	}

	/**
		Computes the complete `--dry-run` classification against `localById`
		(`classifyDryRunImport` in `cmd/bd/import_shared.go:849-889`).
	**/
	public static function classifyDryRunImport(issues:Array<ImportIssue>, localById:Map<String, LocalIssueComparable>,
			allowStale:Bool):ImportDryRunClassification {
		if (issues.length == 0) {
			return {
				created: 0,
				updated: 0,
				unchanged: 0,
				skipped: 0,
				importedIds: [],
				staleSkippedIds: [],
				updatedIssues: [],
				tieKeptLocalIds: []
			};
		}
		if (allowStale) {
			final plan = classifyImportIssuesExistence(issues, localById);
			return {
				created: plan.newCount,
				updated: plan.updates.length,
				unchanged: 0,
				skipped: 0,
				importedIds: plan.newIds,
				staleSkippedIds: [],
				updatedIssues: plan.updates,
				tieKeptLocalIds: []
			};
		}
		final res = filterStaleImportIssues(issues, localById);
		final created = res.plan.newCount;
		final updated = res.plan.updates.length;
		return {
			created: created,
			updated: updated,
			unchanged: res.filtered.length - created - updated,
			skipped: res.staleSkippedIds.length,
			importedIds: res.plan.newIds,
			staleSkippedIds: res.staleSkippedIds,
			updatedIssues: res.plan.updates,
			tieKeptLocalIds: res.plan.tieKeptLocal
		};
	}

	/**
		Folds in-transaction stale rejections and skipped dependencies into the
		pre-filter classification (`assembleImportResult` in `cmd/bd/import_shared.go:187-217`).
	**/
	public static function assembleImportOutcome(assignedIds:Array<String>, staleSkippedIds:Array<String>, plan:ImportChangePlan,
			staleRejectedSet:Map<String, Bool>, skippedDependencies:Array<String>):ImportAssembledOutcome {
		final allStaleSkipped = staleSkippedIds.copy();
		final importedIds = new Array<String>();
		for (id in assignedIds) {
			if (staleRejectedSet.exists(id)) {
				allStaleSkipped.push(id);
				continue;
			}
			importedIds.push(id);
		}
		final updatedIssues = new Array<ImportChange>();
		for (change in plan.updates) {
			if (staleRejectedSet.exists(change.id))
				continue;
			updatedIssues.push(change);
		}
		return {
			created: importedIds.length,
			updated: updatedIssues.length,
			skipped: allStaleSkipped.length,
			importedIds: importedIds,
			staleSkippedIds: allStaleSkipped,
			skippedDependencies: skippedDependencies.copy(),
			updatedIssues: updatedIssues,
			tieKeptLocalIds: plan.tieKeptLocal.copy()
		};
	}

	/**
		Drops same-batch dependency edges crossing regular <-> wisp storage
		planes and reports each skipped edge (`FilterCreateIssuesMixedBucketDependencies`
		with `SkipDependencyValidationErrors: true`, `internal/storage/issueops/create.go:400-477`).
	**/
	public static function filterMixedBucketDependencies(issues:Array<ImportIssue>):MixedBucketFilterResult {
		final batchWispById = new Map<String, Bool>();
		var hasRegular = false;
		var hasWisp = false;
		for (issue in issues) {
			final wisp = isWisp(issue);
			if (wisp)
				hasWisp = true;
			else
				hasRegular = true;
			if (issue.id != "")
				batchWispById.set(issue.id, wisp);
		}
		if (!hasRegular || !hasWisp)
			return {issues: issues.copy(), skipped: []};

		final out = new Array<ImportIssue>();
		final skipped = new Array<String>();
		final skippedSeen = new Map<String, Bool>();
		for (issue in issues) {
			final keptDeps = new Array<ImportDependency>();
			var changed = false;
			for (dep in issue.dependencies) {
				var sourceId = issue.id;
				var sourceIsWisp = isWisp(issue);
				if (dep.issueId != "") {
					sourceId = dep.issueId;
					if (batchWispById.exists(sourceId))
						sourceIsWisp = batchWispById.get(sourceId);
				}
				if (batchWispById.exists(dep.dependsOnId) && sourceIsWisp != batchWispById.get(dep.dependsOnId)) {
					changed = true;
					final reason = '$sourceId -> ${dep.dependsOnId}: cross-bucket dependency between regular issue and wisp in the same batch';
					if (!skippedSeen.exists(reason)) {
						skippedSeen.set(reason, true);
						skipped.push(reason);
					}
					continue;
				}
				keptDeps.push(dep);
			}
			out.push(changed ? withDependencies(issue, keptDeps) : issue);
		}
		return {issues: out, skipped: skipped};
	}

	/**
		Reorders `issues` using Kahn's topological sort in file order over
		intra-batch readiness-affecting edges (`blocks`, `parent-child`,
		`conditional-blocks`, `waits-for`, plus `waits-for` spawner children and
		duplicate-ID chaining), breaking cycles by emitting a cycle participant
		(`orderImportIssuesForChunking` in `cmd/bd/import_shared.go:460-648`).
	**/
	public static function orderImportIssuesForChunking(issues:Array<ImportIssue>):Array<ImportIssue> {
		final indices = orderImportIndicesForChunking(issues);
		return [for (idx in indices) issues[idx]];
	}

	/**
		Returns the permutation of input indices in Kahn chunk order matching
		`orderImportIssuesForChunking`.
	**/
	public static function orderImportIndicesForChunking(issues:Array<ImportIssue>):Array<Int> {
		final n = issues.length;
		if (n == 0)
			return [];
		if (n == 1)
			return [0];

		final indicesById = new Map<String, Array<Int>>();
		final childrenBySpawnerId = new Map<String, Array<Int>>();
		for (i in 0...n) {
			final issue = issues[i];
			if (issue.id != "") {
				var list = indicesById.get(issue.id);
				if (list == null) {
					list = [];
					indicesById.set(issue.id, list);
				}
				list.push(i);
			}
			for (dep in issue.dependencies) {
				if (dep.depType == "parent-child" && dep.dependsOnId != "") {
					var children = childrenBySpawnerId.get(dep.dependsOnId);
					if (children == null) {
						children = [];
						childrenBySpawnerId.set(dep.dependsOnId, children);
					}
					children.push(i);
				}
			}
		}

		final dependents:Array<Array<Int>> = [for (_ in 0...n) []];
		final blockers:Array<Array<Int>> = [for (_ in 0...n) []];
		final indegree:Array<Int> = [for (_ in 0...n) 0];

		inline function addEdge(target:Int, dependent:Int):Void {
			dependents[target].push(dependent);
			blockers[dependent].push(target);
			indegree[dependent]++;
		}
		function addEdgesBefore(dependent:Int, targets:Null<Array<Int>>):Void {
			if (targets == null)
				return;
			for (target in targets) {
				if (target != dependent)
					addEdge(target, dependent);
			}
		}

		for (i in 0...n) {
			for (dep in issues[i].dependencies) {
				if (dep.dependsOnId == "" || !affectsReadyWork(dep.depType))
					continue;
				addEdgesBefore(i, indicesById.get(dep.dependsOnId));
				if (dep.depType == "waits-for")
					addEdgesBefore(i, childrenBySpawnerId.get(dep.dependsOnId));
			}
		}

		// Chain duplicate IDs in file order so the last row wins the upsert.
		for (indices in indicesById) {
			for (k in 1...indices.length)
				addEdge(indices[k - 1], indices[k]);
		}

		final emitted = new Map<Int, Bool>();
		final queue = new Array<Int>();
		for (i in 0...n) {
			if (indegree[i] == 0)
				queue.push(i);
		}
		var qHead = 0;
		final orderedIndices = new Array<Int>();

		function nextCycleParticipant():Int {
			var start = 0;
			while (start < n && emitted.exists(start))
				start++;
			final seen = new Map<Int, Bool>();
			var v = start;
			while (!seen.exists(v)) {
				seen.set(v, true);
				var next = -1;
				for (b in blockers[v]) {
					if (!emitted.exists(b)) {
						next = b;
						break;
					}
				}
				if (next == -1)
					return v;
				v = next;
			}
			return v;
		}

		while (orderedIndices.length < n) {
			if (qHead >= queue.length)
				queue.push(nextCycleParticipant());
			final i = queue[qHead++];
			if (emitted.exists(i))
				continue;
			emitted.set(i, true);
			orderedIndices.push(i);
			for (j in dependents[i]) {
				indegree[j]--;
				if (indegree[j] == 0 && !emitted.exists(j))
					queue.push(j);
			}
		}
		return orderedIndices;
	}

	/**
		Plans a chunked import over `issues`: orders rows topologically via Kahn
		and splits each row's dependencies into inline (same or earlier chunk) vs
		deferred (target first written in a later chunk), without mutating input
		records (`partitionChunkedImportDeps` in `cmd/bd/import_shared.go:340-377`).
	**/
	public static function planChunkedImport(issues:Array<ImportIssue>, chunkSize:Int = DEFAULT_CHUNK_SIZE):ImportChunkPlan {
		final effectiveChunkSize = chunkSize > 0 ? chunkSize : DEFAULT_CHUNK_SIZE;
		final orderedIndices = orderImportIndicesForChunking(issues);
		final ordered = [for (idx in orderedIndices) issues[idx]];
		final firstChunkOf = new Map<String, Int>();
		for (pos in 0...ordered.length) {
			final id = ordered[pos].id;
			if (id != "" && !firstChunkOf.exists(id))
				firstChunkOf.set(id, Std.int(pos / effectiveChunkSize));
		}

		final phase1Issues = new Array<ImportIssue>();
		final deferred = new Array<DeferredImportEdges>();
		for (pos in 0...ordered.length) {
			final issue = ordered[pos];
			if (issue.dependencies.length == 0) {
				phase1Issues.push(issue);
				continue;
			}
			final rowChunk = Std.int(pos / effectiveChunkSize);
			final inlineDeps = new Array<ImportDependency>();
			final laterDeps = new Array<ImportDependency>();
			for (dep in issue.dependencies) {
				if (firstChunkOf.exists(dep.dependsOnId) && firstChunkOf.get(dep.dependsOnId) > rowChunk)
					laterDeps.push(dep);
				else
					inlineDeps.push(dep);
			}
			if (laterDeps.length == 0) {
				phase1Issues.push(issue);
			} else {
				phase1Issues.push(withDependencies(issue, inlineDeps));
				deferred.push({origIndex: orderedIndices[pos], issue: issue, deps: laterDeps});
			}
		}

		return {
			ordered: ordered,
			orderedIndices: orderedIndices,
			phase1Issues: phase1Issues,
			deferred: deferred
		};
	}

	/**
		Builds a Phase-2 deferred-dependency issue copy stripped of labels and
		comments so Phase 2 wires edges only (`wireDeferredImportDeps`).

		When `assignedId` is provided (from Phase-1 ID generation on ID-less
		records), stamps `id` onto the copy so Phase-2 `conflictSkip` resolves the
		existing Phase-1 row instead of minting a duplicate.

		@param issue Original imported issue record.
		@param deferredDeps Cross-chunk dependencies deferred to Phase 2.
		@param assignedId Optional Phase-1 assigned ID overriding empty `issue.id`.
		@return Narrowed issue copy carrying only `deferredDeps`.
	**/
	public static function stripForDeferredDeps(issue:ImportIssue, deferredDeps:Array<ImportDependency>, ?assignedId:String):ImportIssue {
		final resolvedId = (assignedId != null && assignedId != "") ? assignedId : issue.id;
		return {
			id: resolvedId,
			title: issue.title,
			description: issue.description,
			design: issue.design,
			acceptanceCriteria: issue.acceptanceCriteria,
			notes: issue.notes,
			specId: issue.specId,
			status: issue.status,
			priority: issue.priority,
			issueType: issue.issueType,
			assignee: issue.assignee,
			owner: issue.owner,
			estimatedMinutes: issue.estimatedMinutes,
			createdAt: issue.createdAt,
			createdBy: issue.createdBy,
			updatedAt: issue.updatedAt,
			startedAt: issue.startedAt,
			closedAt: issue.closedAt,
			closeReason: issue.closeReason,
			closedBySession: issue.closedBySession,
			leaseExpiresAt: issue.leaseExpiresAt,
			heartbeatAt: issue.heartbeatAt,
			leaseGrantedNode: issue.leaseGrantedNode,
			dueAt: issue.dueAt,
			deferUntil: issue.deferUntil,
			externalRef: issue.externalRef,
			sourceSystem: issue.sourceSystem,
			sourceRepo: issue.sourceRepo,
			metadata: issue.metadata,
			compactionLevel: issue.compactionLevel,
			compactedAt: issue.compactedAt,
			compactedAtCommit: issue.compactedAtCommit,
			originalSize: issue.originalSize,
			labels: [],
			dependencies: deferredDeps,
			comments: [],
			sender: issue.sender,
			ephemeral: issue.ephemeral,
			noHistory: issue.noHistory,
			wispType: issue.wispType,
			storageClass: issue.storageClass,
			pinned: issue.pinned,
			isTemplate: issue.isTemplate,
			bondedFrom: issue.bondedFrom,
			awaitType: issue.awaitType,
			awaitId: issue.awaitId,
			timeoutNanos: issue.timeoutNanos,
			waiters: issue.waiters,
			molType: issue.molType,
			workType: issue.workType,
			eventKind: issue.eventKind,
			actor: issue.actor,
			target: issue.target,
			payload: issue.payload,
			wispPlaneOverride: issue.wispPlaneOverride
		};
	}

	/** Returns a shallow copy of `issue` with `dependencies` replaced. */
	static function withDependencies(issue:ImportIssue, dependencies:Array<ImportDependency>):ImportIssue {
		return {
			id: issue.id,
			title: issue.title,
			description: issue.description,
			design: issue.design,
			acceptanceCriteria: issue.acceptanceCriteria,
			notes: issue.notes,
			specId: issue.specId,
			status: issue.status,
			priority: issue.priority,
			issueType: issue.issueType,
			assignee: issue.assignee,
			owner: issue.owner,
			estimatedMinutes: issue.estimatedMinutes,
			createdAt: issue.createdAt,
			createdBy: issue.createdBy,
			updatedAt: issue.updatedAt,
			startedAt: issue.startedAt,
			closedAt: issue.closedAt,
			closeReason: issue.closeReason,
			closedBySession: issue.closedBySession,
			leaseExpiresAt: issue.leaseExpiresAt,
			heartbeatAt: issue.heartbeatAt,
			leaseGrantedNode: issue.leaseGrantedNode,
			dueAt: issue.dueAt,
			deferUntil: issue.deferUntil,
			externalRef: issue.externalRef,
			sourceSystem: issue.sourceSystem,
			sourceRepo: issue.sourceRepo,
			metadata: issue.metadata,
			compactionLevel: issue.compactionLevel,
			compactedAt: issue.compactedAt,
			compactedAtCommit: issue.compactedAtCommit,
			originalSize: issue.originalSize,
			labels: issue.labels,
			dependencies: dependencies,
			comments: issue.comments,
			sender: issue.sender,
			ephemeral: issue.ephemeral,
			noHistory: issue.noHistory,
			wispType: issue.wispType,
			storageClass: issue.storageClass,
			pinned: issue.pinned,
			isTemplate: issue.isTemplate,
			bondedFrom: issue.bondedFrom,
			awaitType: issue.awaitType,
			awaitId: issue.awaitId,
			timeoutNanos: issue.timeoutNanos,
			waiters: issue.waiters,
			molType: issue.molType,
			workType: issue.workType,
			eventKind: issue.eventKind,
			actor: issue.actor,
			target: issue.target,
			payload: issue.payload,
			wispPlaneOverride: issue.wispPlaneOverride
		};
	}

	/** Decodes a `"_type":"memory"` JSON object into `LineMemory` or `LineSkipped`. */
	static function decodeMemoryRecord(members:Array<ImportJsonField>):ImportJsonlLineOutcome {
		var key = "";
		var value = "";
		for (member in members) {
			final folded = member.key.toLowerCase();
			if (folded == "key") {
				switch member.value {
					case JNull:
					case JString(s):
						key = s;
					case other:
						return
							LineError('failed to parse memory record: json: cannot unmarshal ${jsonKindName(other)} into Go struct field memoryRecord.key of type string');
				}
			} else if (folded == "value") {
				switch member.value {
					case JNull:
					case JString(s):
						value = s;
					case other:
						return
							LineError('failed to parse memory record: json: cannot unmarshal ${jsonKindName(other)} into Go struct field memoryRecord.value of type string');
				}
			}
		}
		if (key != "" && value != "")
			return LineMemory({key: key, value: value});
		return LineSkipped;
	}

	/** Decodes a JSON object into a normalized `ImportIssue`, applying plane overrides and defaults. */
	static function decodeIssueRecord(members:Array<ImportJsonField>):ImportJsonlLineOutcome {
		var id = "";
		var title = "";
		var description = "";
		var design = "";
		var acceptanceCriteria = "";
		var notes = "";
		var specId = "";
		var status = "";
		var priority = 0;
		var issueType = "";
		var assignee = "";
		var owner = "";
		var estimatedMinutes:OptionalInt = IntAbsent;
		var createdAt = "";
		var createdBy = "";
		var updatedAt = "";
		var startedAt:Null<String> = null;
		var closedAt:Null<String> = null;
		var closeReason = "";
		var closedBySession = "";
		var leaseExpiresAt:Null<String> = null;
		var heartbeatAt:Null<String> = null;
		var leaseGrantedNode = "";
		var dueAt:Null<String> = null;
		var deferUntil:Null<String> = null;
		var externalRef:Null<String> = null;
		var sourceSystem = "";
		var metadata = "";
		var compactionLevel = 0;
		var compactedAt:Null<String> = null;
		var compactedAtCommit:Null<String> = null;
		var originalSize = 0;
		var labels:Array<String> = [];
		var dependencies:Array<ImportDependency> = [];
		var comments:Array<ImportComment> = [];
		var sender = "";
		var ephemeral = false;
		var noHistory = false;
		var wispType = "";
		var storageClass = "";
		var pinned = false;
		var isTemplate = false;
		var bondedFrom:Array<ImportBondRef> = [];
		var awaitType = "";
		var awaitId = "";
		var timeoutNanos:Int64 = Int64.ofInt(0);
		var waiters:Array<String> = [];
		var molType = "";
		var workType = "";
		var eventKind = "";
		var actor = "";
		var target = "";
		var payload = "";

		inline function failField(fieldName:String, goType:String, value:ImportJsonValue):ImportJsonlLineOutcome {
			return
				LineError('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(value)} into Go struct field Issue.$fieldName of type $goType');
		}

		for (member in members) {
			final key = member.key.toLowerCase();
			final val = member.value;
			switch key {
				case "id":
					switch val {
						case JNull:
						case JString(s): id = s;
						case _: return failField("id", "string", val);
					}
				case "title":
					switch val {
						case JNull:
						case JString(s): title = s;
						case _: return failField("title", "string", val);
					}
				case "description":
					switch val {
						case JNull:
						case JString(s): description = s;
						case _: return failField("description", "string", val);
					}
				case "design":
					switch val {
						case JNull:
						case JString(s): design = s;
						case _: return failField("design", "string", val);
					}
				case "acceptance_criteria":
					switch val {
						case JNull:
						case JString(s): acceptanceCriteria = s;
						case _: return failField("acceptance_criteria", "string", val);
					}
				case "notes":
					switch val {
						case JNull:
						case JString(s): notes = s;
						case _: return failField("notes", "string", val);
					}
				case "spec_id":
					switch val {
						case JNull:
						case JString(s): specId = s;
						case _: return failField("spec_id", "string", val);
					}
				case "status":
					switch val {
						case JNull:
						case JString(s): status = s;
						case _: return failField("status", "types.Status", val);
					}
				case "priority":
					switch val {
						case JNull:
						case JNumber(tok):
							final parsedInt = parseStrictInt(tok);
							if (parsedInt == null)
								return
									LineError('failed to parse issue from JSONL: json: cannot unmarshal number $tok into Go struct field Issue.priority of type int');
							priority = parsedInt;
						case _: return failField("priority", "int", val);
					}
				case "issue_type":
					switch val {
						case JNull:
						case JString(s): issueType = s;
						case _: return failField("issue_type", "types.IssueType", val);
					}
				case "is_blocked":
					switch val {
						case JNull:
						case JBool(_):
						case _: return failField("is_blocked", "bool", val);
					}
				case "assignee":
					switch val {
						case JNull:
						case JString(s): assignee = s;
						case _: return failField("assignee", "string", val);
					}
				case "owner":
					switch val {
						case JNull:
						case JString(s): owner = s;
						case _: return failField("owner", "string", val);
					}
				case "estimated_minutes":
					switch val {
						case JNull:
							estimatedMinutes = IntAbsent;
						case JNumber(tok):
							final parsedInt = parseStrictInt(tok);
							if (parsedInt == null)
								return
									LineError('failed to parse issue from JSONL: json: cannot unmarshal number $tok into Go struct field Issue.estimated_minutes of type int');
							estimatedMinutes = IntPresent(parsedInt);
						case _: return failField("estimated_minutes", "int", val);
					}
				case "created_at":
					switch decodeTimestampField("created_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): if (ts != null) createdAt = ts;
					}
				case "created_by":
					switch val {
						case JNull:
						case JString(s): createdBy = s;
						case _: return failField("created_by", "string", val);
					}
				case "updated_at":
					switch decodeTimestampField("updated_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): if (ts != null) updatedAt = ts;
					}
				case "started_at":
					switch decodeTimestampField("started_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): startedAt = ts;
					}
				case "closed_at":
					switch decodeTimestampField("closed_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): closedAt = ts;
					}
				case "close_reason":
					switch val {
						case JNull:
						case JString(s): closeReason = s;
						case _: return failField("close_reason", "string", val);
					}
				case "closed_by_session":
					switch val {
						case JNull:
						case JString(s): closedBySession = s;
						case _: return failField("closed_by_session", "string", val);
					}
				case "lease_expires_at":
					switch decodeTimestampField("lease_expires_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): leaseExpiresAt = ts;
					}
				case "heartbeat_at":
					switch decodeTimestampField("heartbeat_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): heartbeatAt = ts;
					}
				case "lease_granted_node":
					switch val {
						case JNull:
						case JString(s): leaseGrantedNode = s;
						case _: return failField("lease_granted_node", "string", val);
					}
				case "due_at":
					switch decodeTimestampField("due_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): dueAt = ts;
					}
				case "defer_until":
					switch decodeTimestampField("defer_until", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): deferUntil = ts;
					}
				case "external_ref":
					switch val {
						case JNull: externalRef = null;
						case JString(s): externalRef = s;
						case _: return failField("external_ref", "string", val);
					}
				case "source_system":
					switch val {
						case JNull:
						case JString(s): sourceSystem = s;
						case _: return failField("source_system", "string", val);
					}
				case "metadata":
					switch val {
						case JNull: metadata = "";
						case _: metadata = member.raw;
					}
				case "compaction_level":
					switch val {
						case JNull:
						case JNumber(tok):
							final parsedInt = parseStrictInt(tok);
							if (parsedInt == null)
								return
									LineError('failed to parse issue from JSONL: json: cannot unmarshal number $tok into Go struct field Issue.compaction_level of type int');
							compactionLevel = parsedInt;
						case _: return failField("compaction_level", "int", val);
					}
				case "compacted_at":
					switch decodeTimestampField("compacted_at", val) {
						case Failure(msg): return LineError(msg);
						case Success(ts): compactedAt = ts;
					}
				case "compacted_at_commit":
					switch val {
						case JNull: compactedAtCommit = null;
						case JString(s): compactedAtCommit = s;
						case _: return failField("compacted_at_commit", "string", val);
					}
				case "original_size":
					switch val {
						case JNull:
						case JNumber(tok):
							final parsedInt = parseStrictInt(tok);
							if (parsedInt == null)
								return
									LineError('failed to parse issue from JSONL: json: cannot unmarshal number $tok into Go struct field Issue.original_size of type int');
							originalSize = parsedInt;
						case _: return failField("original_size", "int", val);
					}
				case "labels":
					switch decodeStringSliceField("labels", val) {
						case Failure(msg): return LineError(msg);
						case Success(list): labels = list;
					}
				case "dependencies":
					switch decodeDependenciesField(val) {
						case Failure(msg): return LineError(msg);
						case Success(list): dependencies = list;
					}
				case "comments":
					switch decodeCommentsField(val) {
						case Failure(msg): return LineError(msg);
						case Success(list): comments = list;
					}
				case "sender":
					switch val {
						case JNull:
						case JString(s): sender = s;
						case _: return failField("sender", "string", val);
					}
				case "ephemeral":
					switch val {
						case JNull:
						case JBool(b): ephemeral = b;
						case _: return failField("ephemeral", "bool", val);
					}
				case "no_history":
					switch val {
						case JNull:
						case JBool(b): noHistory = b;
						case _: return failField("no_history", "bool", val);
					}
				case "wisp_type":
					switch val {
						case JNull:
						case JString(s): wispType = s;
						case _: return failField("wisp_type", "types.WispType", val);
					}
				case "storage_class":
					switch val {
						case JNull:
						case JString(s): storageClass = s;
						case _: return failField("storage_class", "types.StorageClass", val);
					}
				case "pinned":
					switch val {
						case JNull:
						case JBool(b): pinned = b;
						case _: return failField("pinned", "bool", val);
					}
				case "is_template":
					switch val {
						case JNull:
						case JBool(b): isTemplate = b;
						case _: return failField("is_template", "bool", val);
					}
				case "bonded_from":
					switch decodeBondRefsField(val) {
						case Failure(msg): return LineError(msg);
						case Success(list): bondedFrom = list;
					}
				case "await_type":
					switch val {
						case JNull:
						case JString(s): awaitType = s;
						case _: return failField("await_type", "string", val);
					}
				case "await_id":
					switch val {
						case JNull:
						case JString(s): awaitId = s;
						case _: return failField("await_id", "string", val);
					}
				case "timeout":
					switch val {
						case JNull:
						case JNumber(tok):
							final parsedInt64 = parseStrictInt64(tok);
							if (parsedInt64 == null)
								return
									LineError('failed to parse issue from JSONL: json: cannot unmarshal number $tok into Go struct field Issue.timeout of type time.Duration');
							timeoutNanos = parsedInt64;
						case _: return failField("timeout", "time.Duration", val);
					}
				case "waiters":
					switch decodeStringSliceField("waiters", val) {
						case Failure(msg): return LineError(msg);
						case Success(list): waiters = list;
					}
				case "source_formula":
					switch val {
						case JNull:
						case JString(_):
						case _: return failField("source_formula", "string", val);
					}
				case "source_location":
					switch val {
						case JNull:
						case JString(_):
						case _: return failField("source_location", "string", val);
					}
				case "mol_type":
					switch val {
						case JNull:
						case JString(s): molType = s;
						case _: return failField("mol_type", "types.MolType", val);
					}
				case "work_type":
					switch val {
						case JNull:
						case JString(s): workType = s;
						case _: return failField("work_type", "types.WorkType", val);
					}
				case "event_kind":
					switch val {
						case JNull:
						case JString(s): eventKind = s;
						case _: return failField("event_kind", "string", val);
					}
				case "actor":
					switch val {
						case JNull:
						case JString(s): actor = s;
						case _: return failField("actor", "string", val);
					}
				case "target":
					switch val {
						case JNull:
						case JString(s): target = s;
						case _: return failField("target", "string", val);
					}
				case "payload":
					switch val {
						case JNull:
						case JString(s): payload = s;
						case _: return failField("payload", "string", val);
					}
				case _:
					// Unknown fields are ignored, matching Go encoding/json default.
			}
		}

		// Skip tombstone rows from legacy exports.
		if (status == "tombstone")
			return LineSkipped;

		// Apply applyImportWispPlane (`cmd/bd/import_shared.go:1094-1119`).
		var wispPlaneOverride:Null<Bool> = null;
		final planeMember = findExactMember(members, "wisp_plane");
		final planeMarker = planeMember != null && switch planeMember.value {
			case JBool(true): true;
			case _: false;
		};
		if (planeMarker) {
			wispPlaneOverride = true;
		} else {
			final legacyWisp = findExactMember(members, "wisp");
			final legacyFlag = !ephemeral && legacyWisp != null && switch legacyWisp.value {
				case JBool(true): true;
				case _: false;
			};
			if (legacyFlag) {
				ephemeral = true;
			} else if (noHistory && !ephemeral) {
				wispPlaneOverride = false;
			}
		}

		// Apply Issue.SetDefaults (`internal/types/types.go:491-502`).
		if (status == "")
			status = "open";
		if (issueType == "")
			issueType = "task";

		return LineIssue({
			id: id,
			title: title,
			description: description,
			design: design,
			acceptanceCriteria: acceptanceCriteria,
			notes: notes,
			specId: specId,
			status: status,
			priority: priority,
			issueType: issueType,
			assignee: assignee,
			owner: owner,
			estimatedMinutes: estimatedMinutes,
			createdAt: createdAt,
			createdBy: createdBy,
			updatedAt: updatedAt,
			startedAt: startedAt,
			closedAt: closedAt,
			closeReason: closeReason,
			closedBySession: closedBySession,
			leaseExpiresAt: leaseExpiresAt,
			heartbeatAt: heartbeatAt,
			leaseGrantedNode: leaseGrantedNode,
			dueAt: dueAt,
			deferUntil: deferUntil,
			externalRef: externalRef,
			sourceSystem: sourceSystem,
			sourceRepo: "",
			metadata: metadata,
			compactionLevel: compactionLevel,
			compactedAt: compactedAt,
			compactedAtCommit: compactedAtCommit,
			originalSize: originalSize,
			labels: labels,
			dependencies: dependencies,
			comments: comments,
			sender: sender,
			ephemeral: ephemeral,
			noHistory: noHistory,
			wispType: wispType,
			storageClass: storageClass,
			pinned: pinned,
			isTemplate: isTemplate,
			bondedFrom: bondedFrom,
			awaitType: awaitType,
			awaitId: awaitId,
			timeoutNanos: timeoutNanos,
			waiters: waiters,
			molType: molType,
			workType: workType,
			eventKind: eventKind,
			actor: actor,
			target: target,
			payload: payload,
			wispPlaneOverride: wispPlaneOverride
		});
	}

	static function decodeTimestampField(fieldName:String, value:ImportJsonValue):StoreResult<Null<String>> {
		return switch value {
			case JNull:
				Success(null);
			case JString(s):
				if (parseTimestampEpochSeconds(s) == null)
					Failure('failed to parse issue from JSONL: parsing time "$s" as "2006-01-02T15:04:05Z07:00": invalid timestamp'); else Success(s);
			case _:
				Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(value)} into Go struct field Issue.$fieldName of type time.Time');
		};
	}

	static function decodeStringSliceField(fieldName:String, value:ImportJsonValue):StoreResult<Array<String>> {
		return switch value {
			case JNull:
				Success([]);
			case JArray(items):
				final out = new Array<String>();
				for (item in items) {
					switch item {
						case JNull: out.push("");
						case JString(s): out.push(s);
						case _:
							return
								Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(item)} into Go struct field Issue.$fieldName of type string');
					}
				}
				Success(out);
			case _:
				Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(value)} into Go struct field Issue.$fieldName of type []string');
		};
	}

	static function decodeDependenciesField(value:ImportJsonValue):StoreResult<Array<ImportDependency>> {
		return switch value {
			case JNull:
				Success([]);
			case JArray(items):
				final out = new Array<ImportDependency>();
				for (item in items) {
					switch item {
						case JNull:
						case JObject(fields):
							var id = "";
							var issueId = "";
							var dependsOnId = "";
							var depType = "";
							var createdAt = "";
							var createdBy = "";
							var metadata = "";
							var threadId = "";
							for (f in fields) {
								switch f.key.toLowerCase() {
									case "id":
										switch f.value {
											case JNull:
											case JString(s): id = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Dependency.id');
										}
									case "issue_id":
										switch f.value {
											case JNull:
											case JString(s): issueId = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Dependency.issue_id');
										}
									case "depends_on_id":
										switch f.value {
											case JNull:
											case JString(s): dependsOnId = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Dependency.depends_on_id');
										}
									case "type":
										switch f.value {
											case JNull:
											case JString(s): depType = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Dependency.type');
										}
									case "created_at":
										switch decodeTimestampField("dependencies.created_at", f.value) {
											case Failure(msg): return Failure(msg);
											case Success(ts): if (ts != null) createdAt = ts;
										}
									case "created_by":
										switch f.value {
											case JNull:
											case JString(s): createdBy = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Dependency.created_by');
										}
									case "metadata":
										switch f.value {
											case JNull:
											case JString(s): metadata = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Dependency.metadata');
										}
									case "thread_id":
										switch f.value {
											case JNull:
											case JString(s): threadId = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Dependency.thread_id');
										}
									case _:
								}
							}
							out.push({
								id: id,
								issueId: issueId,
								dependsOnId: dependsOnId,
								depType: depType,
								createdAt: createdAt,
								createdBy: createdBy,
								metadata: metadata,
								threadId: threadId
							});
						case _:
							return
								Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(item)} into Go value of type types.Dependency');
					}
				}
				Success(out);
			case _:
				Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(value)} into Go struct field Issue.dependencies of type []*types.Dependency');
		};
	}

	/** Decodes `comments`, accepting BOTH string and legacy int64 `id` (`types.Comment.UnmarshalJSON`). */
	static function decodeCommentsField(value:ImportJsonValue):StoreResult<Array<ImportComment>> {
		return switch value {
			case JNull:
				Success([]);
			case JArray(items):
				final out = new Array<ImportComment>();
				for (item in items) {
					switch item {
						case JNull:
						case JObject(fields):
							var id = "";
							var issueId = "";
							var author = "";
							var text = "";
							var createdAt = "";
							for (f in fields) {
								switch f.key.toLowerCase() {
									case "id":
										switch f.value {
											case JNull:
											case JString(s): id = s;
											case JNumber(tok): id = tok;
											case _:
												// Best-effort matching Comment.UnmarshalJSON falling through when neither string nor number.
										}
									case "issue_id":
										switch f.value {
											case JNull:
											case JString(s): issueId = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Comment.issue_id');
										}
									case "author":
										switch f.value {
											case JNull:
											case JString(s): author = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Comment.author');
										}
									case "text":
										switch f.value {
											case JNull:
											case JString(s): text = s;
											case _: return Failure('failed to parse issue from JSONL: invalid Comment.text');
										}
									case "created_at":
										switch decodeTimestampField("comments.created_at", f.value) {
											case Failure(msg): return Failure(msg);
											case Success(ts): if (ts != null) createdAt = ts;
										}
									case _:
								}
							}
							out.push({
								id: id,
								issueId: issueId,
								author: author,
								text: text,
								createdAt: createdAt
							});
						case _:
							return
								Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(item)} into Go value of type types.Comment');
					}
				}
				Success(out);
			case _:
				Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(value)} into Go struct field Issue.comments of type []*types.Comment');
		};
	}

	/** Decodes `bonded_from`, supporting legacy `proto_id` fallback (`types.BondRef.UnmarshalJSON`). */
	static function decodeBondRefsField(value:ImportJsonValue):StoreResult<Array<ImportBondRef>> {
		return switch value {
			case JNull:
				Success([]);
			case JArray(items):
				final out = new Array<ImportBondRef>();
				for (item in items) {
					switch item {
						case JNull:
						case JObject(fields):
							var sourceId = "";
							var protoId = "";
							var bondType = "";
							var bondPoint = "";
							for (f in fields) {
								switch f.key.toLowerCase() {
									case "source_id":
										switch f.value {
											case JNull:
											case JString(s): sourceId = s;
											case _: return Failure('failed to parse issue from JSONL: invalid BondRef.source_id');
										}
									case "proto_id":
										switch f.value {
											case JNull:
											case JString(s): protoId = s;
											case _: return Failure('failed to parse issue from JSONL: invalid BondRef.proto_id');
										}
									case "bond_type":
										switch f.value {
											case JNull:
											case JString(s): bondType = s;
											case _: return Failure('failed to parse issue from JSONL: invalid BondRef.bond_type');
										}
									case "bond_point":
										switch f.value {
											case JNull:
											case JString(s): bondPoint = s;
											case _: return Failure('failed to parse issue from JSONL: invalid BondRef.bond_point');
										}
									case _:
								}
							}
							if (sourceId == "" && protoId != "")
								sourceId = protoId;
							out.push({sourceId: sourceId, bondType: bondType, bondPoint: bondPoint});
						case _:
							return
								Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(item)} into Go value of type types.BondRef');
					}
				}
				Success(out);
			case _:
				Failure('failed to parse issue from JSONL: json: cannot unmarshal ${jsonKindName(value)} into Go struct field Issue.bonded_from of type []types.BondRef');
		};
	}

	static function findExactMember(members:Array<ImportJsonField>, key:String):Null<ImportJsonField> {
		var found:Null<ImportJsonField> = null;
		for (member in members) {
			if (member.key == key)
				found = member;
		}
		return found;
	}

	static function jsonKindName(value:ImportJsonValue):String {
		return switch value {
			case JObject(_): "object";
			case JArray(_): "array";
			case JString(_): "string";
			case JNumber(_): "number";
			case JBool(_): "bool";
			case JNull: "null";
		};
	}

	static function parseStrictInt(token:String):Null<Int> {
		final i64 = parseStrictInt64(token);
		if (i64 == null)
			return null;
		if (Int64.compare(i64, Int64.ofInt(2147483647)) > 0 || Int64.compare(i64, Int64.ofInt(-2147483648)) < 0)
			return null;
		return Int64.toInt(i64);
	}

	static function parseStrictInt64(token:String):Null<Int64> {
		if (token == "")
			return null;
		final negative = StringTools.startsWith(token, "-");
		final digits = negative ? token.substr(1) : token;
		if (digits == "")
			return null;
		for (i in 0...digits.length) {
			if (!isAsciiDigit(digits.charCodeAt(i)))
				return null;
		}
		final limit = negative ? "9223372036854775808" : "9223372036854775807";
		if (digits.length > limit.length || (digits.length == limit.length && digits > limit))
			return null;
		return Int64.parseString(token);
	}

	static function nullableStringEqual(a:Null<String>, b:Null<String>):Bool {
		if (a == null || b == null)
			return a == null && b == null;
		return a == b;
	}

	static function optionalIntEqual(a:OptionalInt, b:OptionalInt):Bool {
		return switch [a, b] {
			case [IntAbsent, IntAbsent]: true;
			case [IntPresent(x), IntPresent(y)]: x == y;
			case _: false;
		};
	}

	static function parseFixedDigits(s:String, start:Int, len:Int):Null<Int> {
		var value = 0;
		for (i in 0...len) {
			final c = s.charCodeAt(start + i);
			if (!isAsciiDigit(c))
				return null;
			value = value * 10 + (c - "0".code);
		}
		return value;
	}

	static inline function isAsciiDigit(code:Int):Bool {
		return code >= "0".code && code <= "9".code;
	}

	static function isLeapYear(year:Int):Bool {
		return (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);
	}

	static function daysInMonth(year:Int, month:Int):Int {
		return switch month {
			case 1 | 3 | 5 | 7 | 8 | 10 | 12: 31;
			case 4 | 6 | 9 | 11: 30;
			case 2: isLeapYear(year) ? 29 : 28;
			case _: 0;
		};
	}

	/** Howard Hinnant's exact civil-date to Unix days algorithm. */
	static function daysFromCivil(year:Int, month:Int, day:Int):Int64 {
		final y = month <= 2 ? year - 1 : year;
		final era = y >= 0 ? Std.int(y / 400) : Std.int((y - 399) / 400);
		final yoe = y - era * 400;
		final mAdj = month > 2 ? month - 3 : month + 9;
		final doy = Std.int((153 * mAdj + 2) / 5) + day - 1;
		final doe = yoe * 365 + Std.int(yoe / 4) - Std.int(yoe / 100) + doy;
		return Int64.sub(Int64.add(Int64.mul(Int64.ofInt(era), Int64.ofInt(146097)), Int64.ofInt(doe)), Int64.ofInt(719468));
	}

	/** Howard Hinnant's exact Unix days to civil-date inverse algorithm. */
	static function civilFromDays(days:Int64):{year:Int, month:Int, day:Int} {
		final z = Int64.add(days, Int64.ofInt(719468));
		final eraInt64 = Int64.compare(z,
			Int64.ofInt(0)) >= 0 ? Int64.div(z, Int64.ofInt(146097)) : Int64.div(Int64.sub(z, Int64.ofInt(146096)), Int64.ofInt(146097));
		final era = Int64.toInt(eraInt64);
		final doe = Int64.toInt(Int64.sub(z, Int64.mul(eraInt64, Int64.ofInt(146097))));
		final yoe = Std.int((doe - Std.int(doe / 1460) + Std.int(doe / 36524) - Std.int(doe / 146096)) / 365);
		var y = yoe + era * 400;
		final doy = doe - (365 * yoe + Std.int(yoe / 4) - Std.int(yoe / 100));
		final mp = Std.int((5 * doy + 2) / 153);
		final d = doy - Std.int((153 * mp + 2) / 5) + 1;
		final m = mp < 10 ? mp + 3 : mp - 9;
		if (m <= 2)
			y++;
		return {year: y, month: m, day: d};
	}

	static function padZero(value:Int, width:Int):String {
		return StringTools.lpad(Std.string(value), "0", width);
	}

	static function utf8RuneCount(value:String):Int {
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

	static function bytesToHex(bytes:Bytes):String {
		final out = new StringBuf();
		for (i in 0...bytes.length) {
			final b = bytes.get(i);
			out.addChar(HEX.charCodeAt((b >> 4) & 0x0f));
			out.addChar(HEX.charCodeAt(b & 0x0f));
		}
		return out.toString();
	}
}

private typedef ImportJsonField = {
	final key:String;
	final value:ImportJsonValue;
	final raw:String;
}

private enum ImportJsonValue {
	JObject(fields:Array<ImportJsonField>);
	JArray(values:Array<ImportJsonValue>);
	JString(value:String);
	JNumber(token:String);
	JBool(value:Bool);
	JNull;
}

private enum ImportJsonParseResult {
	JsonParsed(value:ImportJsonValue);
	JsonInvalid(reason:String);
}

private final class ImportJsonContainer {
	public final isObject:Bool;
	public final fields = new Array<ImportJsonField>();
	public final values = new Array<ImportJsonValue>();
	public var key = "";
	public var valueStart = 0;

	public function new(isObject:Bool) {
		this.isObject = isObject;
	}

	public function finish():ImportJsonValue {
		return isObject ? JObject(fields) : JArray(values);
	}
}

/** Pure iterative RFC 8259 JSON parser preserving raw member slices for `metadata`. */
private final class ImportJsonParser {
	final source:String;
	var index = 0;
	var error:Null<String> = null;

	public function new(source:String) {
		this.source = source;
	}

	public function parse():ImportJsonParseResult {
		final value = parseValue();
		if (error != null)
			return JsonInvalid(error);
		skipWhitespace();
		if (index != source.length)
			return JsonInvalid('invalid character \'${source.charAt(index)}\' after top-level value');
		return JsonParsed(value);
	}

	function parseValue():ImportJsonValue {
		final open = new Array<ImportJsonContainer>();
		while (true) {
			skipWhitespace();
			if (index >= source.length) {
				error = "unexpected end of JSON input";
				return JNull;
			}
			final ch = source.charAt(index);
			var value:ImportJsonValue;
			if (ch == "{" || ch == "[") {
				index++;
				final container = new ImportJsonContainer(ch == "{");
				skipWhitespace();
				if (!consumeIf(container.isObject ? "}" : "]")) {
					if (container.isObject && !startMember(container))
						return JNull;
					open.push(container);
					continue;
				}
				value = container.finish();
			} else {
				value = parseScalar(ch);
				if (error != null)
					return JNull;
			}
			var readNext = false;
			while (!readNext) {
				if (open.length == 0)
					return value;
				final container = open[open.length - 1];
				if (container.isObject)
					container.fields.push({key: container.key, value: value, raw: source.substring(container.valueStart, index)});
				else
					container.values.push(value);
				skipWhitespace();
				if (consumeIf(container.isObject ? "}" : "]")) {
					open.pop();
					value = container.finish();
				} else if (!consumeIf(",")) {
					error = index < source.length ? 'invalid character \'${source.charAt(index)}\' in JSON container' : "unexpected end of JSON input";
					return JNull;
				} else if (container.isObject && !startMember(container)) {
					return JNull;
				} else {
					readNext = true;
				}
			}
		}
	}

	function startMember(container:ImportJsonContainer):Bool {
		skipWhitespace();
		if (index >= source.length || source.charAt(index) != '"') {
			error = index < source.length ? 'invalid character \'${source.charAt(index)}\' looking for beginning of object key string' : "unexpected end of JSON input";
			return false;
		}
		container.key = parseString();
		if (error != null)
			return false;
		skipWhitespace();
		if (!consumeIf(":")) {
			error = index < source.length ? 'invalid character \'${source.charAt(index)}\' after object key' : "unexpected end of JSON input";
			return false;
		}
		skipWhitespace();
		container.valueStart = index;
		return true;
	}

	function parseScalar(ch:String):ImportJsonValue {
		return switch ch {
			case '"': JString(parseString());
			case "t": consumeLiteral("true", JBool(true));
			case "f": consumeLiteral("false", JBool(false));
			case "n": consumeLiteral("null", JNull);
			case _: parseNumber();
		};
	}

	function parseString():String {
		if (!consumeIf('"')) {
			error = "expected string";
			return "";
		}
		final output = new StringBuf();
		while (index < source.length) {
			final ch = source.charAt(index++);
			if (ch == '"')
				return output.toString();
			if (ch != "\\") {
				if (source.charCodeAt(index - 1) < 32) {
					error = "invalid control character in string literal";
					return "";
				}
				output.add(ch);
				continue;
			}
			if (index >= source.length)
				break;
			final esc = source.charAt(index++);
			switch esc {
				case '"' | "\\" | "/":
					output.add(esc);
				case "b":
					output.add(String.fromCharCode(8));
				case "f":
					output.add(String.fromCharCode(12));
				case "n":
					output.add("\n");
				case "r":
					output.add("\r");
				case "t":
					output.add("\t");
				case "u":
					final code = parseUnicodeCodePoint();
					if (code >= 0)
						output.add(String.fromCharCode(code));
					else
						return "";
				case _:
					error = 'invalid character \'$esc\' in string escape code';
					return "";
			}
		}
		error = "unexpected end of JSON input";
		return "";
	}

	function parseUnicodeCodePoint():Int {
		final first = parseHexUnit();
		if (first < 0)
			return -1;
		if (first >= 0xDC00 && first <= 0xDFFF)
			return 0xFFFD;
		if (first < 0xD800 || first > 0xDBFF)
			return first;
		final saved = index;
		if (source.substr(index, 2) == "\\u") {
			index += 2;
			final second = parseHexUnit();
			if (second < 0)
				return -1;
			if (second >= 0xDC00 && second <= 0xDFFF)
				return 0x10000 + ((first - 0xD800) << 10) + second - 0xDC00;
			index = saved;
		}
		return 0xFFFD;
	}

	function parseHexUnit():Int {
		if (index + 4 > source.length) {
			error = "unexpected end of JSON input";
			return -1;
		}
		var val = 0;
		for (_ in 0...4) {
			final c = source.charCodeAt(index++);
			final d = c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1;
			if (d < 0) {
				error = "invalid hex digit in \\u escape";
				return -1;
			}
			val = val * 16 + d;
		}
		return val;
	}

	function parseNumber():ImportJsonValue {
		final start = index;
		while (index < source.length) {
			final c = source.charAt(index);
			if (c == "," || c == "]" || c == "}" || isWs(c))
				break;
			index++;
		}
		final token = source.substring(start, index);
		if (!isJsonNumber(token)) {
			error = 'invalid character \'${token.charAt(0)}\' looking for beginning of value';
			return JNull;
		}
		return JNumber(token);
	}

	static function isJsonNumber(token:String):Bool {
		if (token == "")
			return false;
		var p = token.charAt(0) == "-" ? 1 : 0;
		if (p >= token.length)
			return false;
		if (token.charAt(p) == "0") {
			p++;
		} else {
			final first = token.charAt(p);
			if (first < "1" || first > "9")
				return false;
			while (p < token.length && token.charAt(p) >= "0" && token.charAt(p) <= "9")
				p++;
		}
		if (p < token.length && token.charAt(p) == ".") {
			p++;
			final fracStart = p;
			while (p < token.length && token.charAt(p) >= "0" && token.charAt(p) <= "9")
				p++;
			if (p == fracStart)
				return false;
		}
		if (p < token.length && (token.charAt(p) == "e" || token.charAt(p) == "E")) {
			p++;
			if (p < token.length && (token.charAt(p) == "+" || token.charAt(p) == "-"))
				p++;
			final expStart = p;
			while (p < token.length && token.charAt(p) >= "0" && token.charAt(p) <= "9")
				p++;
			if (p == expStart)
				return false;
		}
		return p == token.length;
	}

	function consumeLiteral(literal:String, value:ImportJsonValue):ImportJsonValue {
		if (source.substr(index, literal.length) != literal) {
			error = 'invalid character \'${source.charAt(index)}\' looking for beginning of value';
			return JNull;
		}
		index += literal.length;
		return value;
	}

	function consumeIf(ch:String):Bool {
		if (index >= source.length || source.charAt(index) != ch)
			return false;
		index++;
		return true;
	}

	function skipWhitespace():Void {
		while (index < source.length && isWs(source.charAt(index)))
			index++;
	}

	static inline function isWs(ch:String):Bool {
		return ch == " " || ch == "\t" || ch == "\r" || ch == "\n";
	}
}
