package beadshx.store;

import beadshx.config.LayeredConfig.goQuote;
import beadshx.domain.IssueStatus;
import beadshx.domain.IssueType;
import beadshx.store.CustomConfig.goTrimSpace;
import haxe.Json;
import haxe.io.Bytes;

/** Explicit presence wrapper distinguishing unset fields from zero values (`issueops.Field[T]`). */
enum UpdateFieldValue<T> {
	FieldUnset;
	FieldSet(value:T);
}

/** Explicit nullable text update distinguishing unset, clear-to-SQL-NULL, and concrete text. */
enum UpdateNullableText {
	NullableUnset;
	NullableClear;
	NullableSet(value:String);
}

/** Explicit persistence plane target (`--ephemeral` / `--persistent` / `--no-history` / `--history`). */
enum PersistenceMode {
	PersistenceEphemeral;
	PersistenceNoHistory;
	PersistencePersistent;
}

/** Typed metadata mutation patch (`--metadata`, `--set-metadata`, `--unset-metadata`). */
typedef UpdateMetadataPatch = {
	final mergeJson:Null<String>;
	final setEntries:Array<{key:String, rawJsonValue:String}>;
	final unsetKeys:Array<String>;
}

/** Typed label mutation patch (`--add-label`, `--remove-label`, `--set-labels`). */
typedef UpdateLabelPatch = {
	final add:Array<String>;
	final remove:Array<String>;
	final replace:UpdateFieldValue<Array<String>>;
}

/** Typed full patch for one `bd update` mutation (`issueops.IssuePatch`). */
typedef UpdateIssuePatch = {
	final title:UpdateFieldValue<String>;
	final description:UpdateFieldValue<String>;
	final design:UpdateFieldValue<String>;
	final acceptanceCriteria:UpdateFieldValue<String>;
	final notes:UpdateFieldValue<String>;
	final appendNotes:UpdateFieldValue<String>;
	final specId:UpdateFieldValue<String>;
	final awaitId:UpdateFieldValue<String>;
	final status:UpdateFieldValue<String>;
	final priority:UpdateFieldValue<Int>;
	final issueType:UpdateFieldValue<String>;
	final assignee:UpdateFieldValue<String>;
	final owner:UpdateFieldValue<String>;
	final closedBySession:UpdateFieldValue<String>;
	final estimatedMinutes:UpdateFieldValue<Int>;
	final externalRef:UpdateNullableText;
	final dueAt:UpdateNullableText;
	final deferUntil:UpdateNullableText;
	final labels:UpdateLabelPatch;
	final parentId:UpdateFieldValue<String>;
	final metadata:UpdateMetadataPatch;
	final persistence:UpdateFieldValue<PersistenceMode>;
}

/** Full guarded update request executed atomically inside one `UnitOfWorkTx`. */
typedef UpdateIssueRequest = {
	final actor:String;
	final issueId:String;
	final nodeId:String;
	final patch:UpdateIssuePatch;
	final claim:Bool;
	final forceAssigneeTransfer:Bool;
	final forceClosePolicy:Bool;
	final expectedAssigneeSet:Bool;
	final expectedAssignee:String;
	final expectedStatus:Null<String>;
	final expectedVersion:Null<String>;
	final provenance:String;
	final yamlCustomStatuses:Array<String>;
	final yamlCustomTypes:Array<String>;
}

/** Outcome returned from one atomic `SqlUpdateWriter.updateIssueInTx` transaction. */
typedef UpdateTxResult = {
	final issue:IssueListItem;
	final changed:Bool;
	final isWisp:Bool;
}

/**
	Target-neutral `bd update` validation, identity, metadata, lease, event, and
	conditional-guard rules (BHX-M09-05).

	Why: mirrors upstream `internal/storage/issueops/update.go`, `aggregate.go`,
	`update_cas.go`, `internal/validation/issue.go`, `internal/storage/metadata.go`,
	and `cmd/bd/update.go` so every pure rule is testable without Go or SQL.
**/
final class UpdateRules {
	public static inline final MAX_TITLE_BYTES = 500;
	public static inline final MAX_FIELD_RUNES = 255;

	/** Sentinel prefix on stale CAS guard failures (`--if-assignee` / `--if-status` -> exit code 13). */
	public static inline final GUARD_ASSIGNEE_MISMATCH_PREFIX = "assignee mismatch:";

	public static inline final GUARD_STATUS_MISMATCH_PREFIX = "status mismatch:";
	public static inline final GUARD_VERSION_MISMATCH_PREFIX = "version mismatch:";

	/** Creates an empty patch with every field unset. */
	public static function emptyPatch():UpdateIssuePatch {
		return {
			title: FieldUnset,
			description: FieldUnset,
			design: FieldUnset,
			acceptanceCriteria: FieldUnset,
			notes: FieldUnset,
			appendNotes: FieldUnset,
			specId: FieldUnset,
			awaitId: FieldUnset,
			status: FieldUnset,
			priority: FieldUnset,
			issueType: FieldUnset,
			assignee: FieldUnset,
			owner: FieldUnset,
			closedBySession: FieldUnset,
			estimatedMinutes: FieldUnset,
			externalRef: NullableUnset,
			dueAt: NullableUnset,
			deferUntil: NullableUnset,
			labels: {
				add: [],
				remove: [],
				replace: FieldUnset
			},
			parentId: FieldUnset,
			metadata: {mergeJson: null, setEntries: [], unsetKeys: []},
			persistence: FieldUnset
		};
	}

	/**
		Upstream `CanonicalActor` (`internal/validation/issue.go:91-111`):
		collapses any run of `.`, `_`, or `-` to one `_` so Gas Town identity
		spellings compare equal. Empty stays empty.
	**/
	public static function canonicalActor(value:String):String {
		if (value == "")
			return "";
		final out = new StringBuf();
		var inSeparator = false;
		final bytes = Bytes.ofString(value);
		var index = 0;
		while (index < bytes.length) {
			final b = bytes.get(index);
			if (b == ".".code || b == "_".code || b == "-".code) {
				if (!inSeparator) {
					out.addChar("_".code);
					inSeparator = true;
				}
				index++;
			} else if (b < 0x80) {
				out.addChar(b);
				inSeparator = false;
				index++;
			} else {
				var width = 1;
				if ((b & 0xe0) == 0xc0 && index + 1 < bytes.length)
					width = 2;
				else if ((b & 0xf0) == 0xe0 && index + 2 < bytes.length)
					width = 3;
				else if ((b & 0xf8) == 0xf0 && index + 3 < bytes.length)
					width = 4;
				out.add(bytes.getString(index, width));
				inSeparator = false;
				index += width;
			}
		}
		return out.toString();
	}

	/** Upstream `ActorMatches`: exact match fast path, then canonicalized equality. */
	public static function actorMatches(left:String, right:String):Bool {
		return left == right || canonicalActor(left) == canonicalActor(right);
	}

	/** Upstream `ParseClaimPools`: comma-separated trimmed pool alias strings. */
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

	/** Exact-string membership check for configured `claim.pools` aliases. */
	public static function isPoolAssignee(assignee:String, pools:Array<String>):Bool {
		if (assignee == "")
			return false;
		for (pool in pools)
			if (pool == assignee)
				return true;
		return false;
	}

	/** Counts UTF-8 runes matching Go's `unicode/utf8.RuneCountInString`. */
	public static function utf8RuneCount(value:String):Int {
		return SqlLabelWriter.utf8RuneCount(value);
	}

	/** Upstream `types.CheckFieldLen(field, value)` (255-rune VARCHAR bound). */
	public static function checkFieldLen(field:String, value:String):Null<String> {
		final count = utf8RuneCount(value);
		if (count > MAX_FIELD_RUNES)
			return 'field exceeds maximum length: $field is $count characters (max $MAX_FIELD_RUNES)';
		return null;
	}

	/** Whether `status` is a built-in status or listed in `customStatuses`. */
	public static function isValidStatusWithCustom(status:String, customStatuses:Array<String>):Bool {
		return IssueStatus.ofStored(status).isBuiltIn() || customStatuses.indexOf(status) >= 0;
	}

	/** Whether `issueType` is a built-in type or listed in `customTypes`. */
	public static function isValidIssueTypeWithCustom(issueType:String, customTypes:Array<String>):Bool {
		return switch IssueType.parse(issueType, customTypes) {
			case Valid(_): true;
			case Invalid(_): false;
		};
	}

	/**
		Upstream `ValidateMetadataKey` (`internal/storage/metadata.go:216-221`):
		`^[a-zA-Z_][a-zA-Z0-9_./]*$`.
	**/
	public static function validateMetadataKey(key:String):Null<String> {
		if (key == "")
			return 'invalid metadata key ${goQuote(key)}: must match ^[a-zA-Z_][a-zA-Z0-9_./]*$$';
		final first = key.charCodeAt(0);
		final firstOk = (first >= "a".code && first <= "z".code) || (first >= "A".code && first <= "Z".code) || first == "_".code;
		if (!firstOk)
			return 'invalid metadata key ${goQuote(key)}: must match ^[a-zA-Z_][a-zA-Z0-9_./]*$$';
		for (i in 1...key.length) {
			final c = key.charCodeAt(i);
			final ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code
				|| c == ".".code || c == "/".code;
			if (!ok)
				return 'invalid metadata key ${goQuote(key)}: must match ^[a-zA-Z_][a-zA-Z0-9_./]*$$';
		}
		return null;
	}

	/**
		Upstream `parseSetMetadataFlags` (`cmd/bd/update.go:790-800`): splits
		`key=value` and encodes every value as a JSON string (`GH#4146`).
	**/
	public static function parseSetMetadataFlags(flags:Array<String>):StoreResult<Array<{key:String, rawJsonValue:String}>> {
		final entries = new Array<{key:String, rawJsonValue:String}>();
		for (flag in flags) {
			final eq = flag.indexOf("=");
			if (eq <= 0)
				return Failure('invalid --set-metadata: expected key=value, got ${goQuote(flag)}');
			final key = flag.substr(0, eq);
			final val = flag.substr(eq + 1);
			entries.push({key: key, rawJsonValue: Json.stringify(val)});
		}
		return Success(entries);
	}

	/** Upstream `errStrayFlagValuePositional` (`cmd/bd/update.go:843-850`). */
	public static function errStrayFlagValuePositional(args:Array<String>):Null<String> {
		for (arg in args) {
			if (arg.indexOf("=") >= 0) {
				return
					'positional argument ${goQuote(arg)} contains \'=\', which no issue id does — this is a mis-typed flag value; repeat the flag per pair, e.g. --set-metadata a=1 --set-metadata b=2';
			}
		}
		return null;
	}

	/** Upstream `validation.NotTemplate` (`internal/validation/issue.go:40-50`). */
	public static function validateIssueUpdatable(id:String, isTemplate:Bool):Null<String> {
		if (isTemplate)
			return 'cannot modify template $id: templates are read-only; use \'bd mol pour\' to create a work item';
		return null;
	}

	/**
		Upstream `validation.AssigneeNotStolen` (`internal/validation/issue.go:179-195`)
		for CLI preflight before opening the mutation transaction.
	**/
	public static function validateIssueReassignable(id:String, currentStatus:String, currentAssignee:String, actor:String, newAssignee:String,
			pools:Array<String>, force:Bool):Null<String> {
		if (force)
			return null;
		if (currentAssignee == "" || actorMatches(currentAssignee, actor) || actorMatches(currentAssignee, newAssignee))
			return null;
		if (currentStatus != "in_progress")
			return null;
		if (isPoolAssignee(currentAssignee, pools))
			return null;
		return
			'cannot reassign $id: held by ${goQuote(currentAssignee)} (in_progress); coordinate with the holder (bd mail $currentAssignee) — pass --force only if their claim is abandoned (crashed agent, expired lease), or use bd reclaim';
	}

	/**
		Upstream `AuthorizeAssigneeTransferWithPools` (`internal/storage/issueops/aggregate.go:160-174`)
		enforced inside the mutation transaction.
	**/
	public static function authorizeAssigneeTransferWithPools(id:String, currentStatus:String, currentAssignee:String, actor:String,
			assigneeField:UpdateFieldValue<String>, expectedAssigneeSet:Bool, forceAssigneeTransfer:Bool, pools:Array<String>):Null<String> {
		final newAssignee = switch assigneeField {
			case FieldUnset: return null;
			case FieldSet(val): val;
		};
		if (actorMatches(newAssignee, currentAssignee)
			|| expectedAssigneeSet
			|| forceAssigneeTransfer
			|| currentStatus != "in_progress"
			|| currentAssignee == ""
			|| actorMatches(currentAssignee, actor))
			return null;
		if (isPoolAssignee(currentAssignee, pools))
			return null;
		return 'issue already claimed: issue $id is assigned to ${goQuote(currentAssignee)}';
	}

	/** Upstream `ValidateUpdateRequest` (`internal/storage/issueops/aggregate.go:72-99`). */
	public static function validateUpdateRequest(request:UpdateIssueRequest):Null<String> {
		if (request.actor == "" || request.issueId == "")
			return "validation failed: update requires actor and issue ID";
		final actorErr = checkFieldLen("actor", request.actor);
		if (actorErr != null)
			return 'validation failed: $actorErr';
		if (request.claim && (request.expectedAssigneeSet || request.expectedStatus != null))
			return "validation failed: claim cannot use expected assignee or status";
		final hasAssignee = switch request.patch.assignee {
			case FieldSet(_): true;
			case FieldUnset: false;
		};
		if (request.forceAssigneeTransfer && (request.claim || !hasAssignee || request.expectedAssigneeSet))
			return "validation failed: invalid forced assignee transfer";
		switch request.patch.title {
			case FieldSet(title):
				final byteLen = Bytes.ofString(title).length;
				if (byteLen == 0)
					return "validation failed: update title: title is required";
				if (byteLen > MAX_TITLE_BYTES)
					return 'validation failed: update title: title must be $MAX_TITLE_BYTES characters or less (got $byteLen)';
			case FieldUnset:
		}
		switch request.patch.priority {
			case FieldSet(priority):
				if (priority < 0 || priority > 4)
					return 'validation failed: update priority: priority must be between 0 and 4 (got $priority)';
			case FieldUnset:
		}
		switch request.patch.estimatedMinutes {
			case FieldSet(minutes):
				if (minutes < 0)
					return "validation failed: update estimated_minutes: estimated_minutes cannot be negative";
			case FieldUnset:
		}
		switch request.patch.assignee {
			case FieldSet(assignee):
				final err = checkFieldLen("assignee", assignee);
				if (err != null)
					return 'validation failed: $err';
			case FieldUnset:
		}
		switch request.patch.owner {
			case FieldSet(owner):
				final err = checkFieldLen("owner", owner);
				if (err != null)
					return 'validation failed: $err';
			case FieldUnset:
		}
		final meta = request.patch.metadata;
		if (meta.mergeJson != null && (meta.setEntries.length > 0 || meta.unsetKeys.length > 0))
			return "validation failed: cannot combine metadata replacement with incremental metadata edits";
		for (entry in meta.setEntries) {
			final keyErr = validateMetadataKey(entry.key);
			if (keyErr != null)
				return 'validation failed: $keyErr';
		}
		for (key in meta.unsetKeys) {
			final keyErr = validateMetadataKey(key);
			if (keyErr != null)
				return 'validation failed: $keyErr';
		}
		return null;
	}

	/**
		Whether `patch` carries at least one regular field update that
		`--if-assignee`/`--if-status` guards cover (`cmd/bd/update.go:957-967`).
		Label and parent edits alone are NOT covered.
	**/
	public static function hasFieldUpdateForGuard(patch:UpdateIssuePatch):Bool {
		return patch.title != FieldUnset
			|| patch.description != FieldUnset
			|| patch.design != FieldUnset
			|| patch.acceptanceCriteria != FieldUnset
			|| patch.notes != FieldUnset
			|| patch.appendNotes != FieldUnset
			|| patch.specId != FieldUnset
			|| patch.awaitId != FieldUnset
			|| patch.status != FieldUnset
			|| patch.priority != FieldUnset
			|| patch.issueType != FieldUnset
			|| patch.assignee != FieldUnset
			|| patch.owner != FieldUnset
			|| patch.closedBySession != FieldUnset
			|| patch.estimatedMinutes != FieldUnset
			|| patch.externalRef != NullableUnset
			|| patch.dueAt != NullableUnset
			|| patch.deferUntil != NullableUnset
			|| patch.persistence != FieldUnset
			|| patch.metadata.mergeJson != null
			|| patch.metadata.setEntries.length > 0
			|| patch.metadata.unsetKeys.length > 0;
	}

	/** Whether `patch` carries any requested change at all (including labels/parent). */
	public static function hasAnyUpdateInPatch(patch:UpdateIssuePatch):Bool {
		return hasFieldUpdateForGuard(patch) || patch.labels.add.length > 0 || patch.labels.remove.length > 0 || patch.labels.replace != FieldUnset
			|| patch.parentId != FieldUnset;
	}

	/** Upstream `DetermineEventType` (`internal/storage/issueops/update.go:253-276`). */
	public static function determineEventType(oldStatus:String, statusChanged:Bool, newStatus:String):String {
		if (!statusChanged)
			return "updated";
		if (newStatus == "closed")
			return "closed";
		if (oldStatus == "closed")
			return "reopened";
		return "status_changed";
	}

	/**
		Upstream `ManageLeaseOnUpdate` (`internal/storage/issueops/update.go:209-250`):
		returns `true` when the update ends or transfers an active claim and any
		existing lease row must be deleted.
	**/
	public static function shouldClearLeaseOnUpdate(oldStatus:String, oldAssignee:String, statusChanged:Bool, newStatus:String, assigneeChanged:Bool,
			newAssignee:String):Bool {
		if (!statusChanged && !assigneeChanged)
			return false;
		final effectiveStatus = statusChanged ? newStatus : oldStatus;
		final effectiveAssignee = assigneeChanged ? newAssignee : oldAssignee;
		final sameClaim = effectiveStatus == "in_progress" && effectiveAssignee != "" && oldStatus == "in_progress" && effectiveAssignee == oldAssignee;
		return !sameClaim;
	}

	/** Upstream `replacesExistingNotes` (`cmd/bd/update.go:802-805`). */
	public static function replacesExistingNotes(existingNotes:String, notesField:UpdateFieldValue<String>):Bool {
		return switch notesField {
			case FieldSet(newNotes): existingNotes != "" && newNotes != existingNotes;
			case FieldUnset: false;
		};
	}

	/** Whether an error message represents a stale `--if-assignee`/`--if-status` guard refusal (exit 13). */
	public static function isGuardMismatchMessage(message:String):Bool {
		return StringTools.startsWith(message, GUARD_ASSIGNEE_MISMATCH_PREFIX)
			|| StringTools.startsWith(message, GUARD_STATUS_MISMATCH_PREFIX);
	}

	/**
		Upstream `AllowLastTouchedFallback` (`cmd/bd/last_touched.go:32-43`, `bd-m00pb`):
		precedence is `BD_LAST_TOUCHED_FALLBACK` (any non-empty value wins; only `"1"` or
		`"true"` enables) > `BD_NON_INTERACTIVE` (`"1"`/`"true"` denies) > `CI` (`"1"`/`"true"`
		denies) > `stdinIsTerminal`.
	**/
	public static function allowLastTouchedFallback(fallbackEnv:String, nonInteractiveEnv:String, ciEnv:String, stdinIsTerminal:Bool):Bool {
		if (fallbackEnv != "")
			return fallbackEnv == "1" || fallbackEnv == "true";
		if (nonInteractiveEnv == "1" || nonInteractiveEnv == "true")
			return false;
		if (ciEnv == "1" || ciEnv == "true")
			return false;
		return stdinIsTerminal;
	}
}
