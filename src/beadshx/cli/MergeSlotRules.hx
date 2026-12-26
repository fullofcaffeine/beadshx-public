package beadshx.cli;

import haxe.Json;

/**
	Parsed JSON metadata stored on a merge-slot bead (`slotMeta`,
	`internal/storage/merge_slot.go:20-23`).

	Both fields use Go `omitempty` semantics when encoded back to SQL, so an
	unheld slot with no waiters encodes as `{}`.
**/
typedef MergeSlotMeta = {
	final holder:String;
	final waiters:Array<String>;
}

/**
	Current availability and queue state returned by `bd merge-slot check`
	(`storage.MergeSlotStatus`, `internal/storage/storage.go:614-619`).
**/
typedef MergeSlotStatus = {
	final slotId:String;
	final available:Bool;
	final holder:String;
	final waiters:Array<String>;
}

/**
	Result of creating or reusing the workspace merge-slot bead
	(`storage.MergeSlotCreateImpl`, `internal/storage/merge_slot.go:37-61`).
**/
typedef MergeSlotCreateResult = {
	final id:String;
	final status:String;
	final created:Bool;
}

/**
	Outcome of attempting to acquire the merge slot
	(`storage.MergeSlotResult`, `internal/storage/storage.go:622-635`).
**/
typedef MergeSlotAcquireResult = {
	final slotId:String;
	final acquired:Bool;
	final waiting:Bool;
	final holder:String;
	final position:Int;
}

/**
	Pure state transition plan for `bd merge-slot acquire`
	(`internal/storage/merge_slot.go:103-143`).
**/
enum MergeSlotAcquirePlan {
	/** Slot was open; grant exclusive ownership and preserve existing waiters. */
	AcquireGrant(nextStatus:String, nextMeta:MergeSlotMeta, result:MergeSlotAcquireResult);

	/** Slot was held and `--wait` was passed; ensure requester is queued. */
	AcquireQueueWaiter(nextMeta:MergeSlotMeta, changed:Bool, result:MergeSlotAcquireResult);

	/** Slot was held without `--wait`; refuse acquisition without mutating the slot. */
	AcquireRejectedHeld(result:MergeSlotAcquireResult);
}

/**
	Pure state transition plan for `bd merge-slot release`
	(`internal/storage/merge_slot.go:166-183`).
**/
enum MergeSlotReleasePlan {
	/** Explicit `--holder` did not match `meta.holder` (checked BEFORE open check). */
	ReleaseError(message:String);

	/** Slot is already open and holder check passed; idempotent no-op. */
	ReleaseNoOp;

	/** Slot was held; set status back to `open`, clear `holder`, preserve `waiters`. */
	ReleaseClearHolder(nextStatus:String, nextMeta:MergeSlotMeta);
}

/**
	Incremental metadata patch inputs targeting `SqlUpdateWriter` so a slot's
	metadata converges cleanly to `nextMeta`.
**/
typedef SlotMetadataPatchSpec = {
	final setEntries:Array<{key:String, rawJsonValue:String}>;
	final unsetKeys:Array<String>;
}

/**
	Pure, target-neutral domain rules for `bd merge-slot`
	(`internal/storage/merge_slot.go`, `cmd/bd/merge_slot.go`, `beadshx-m13-05`).

	Why: isolates canonical slot ID derivation, `{"holder","waiters"}` metadata
	encoding with Go `omitempty` semantics, waiter queue deduplication, acquire
	and release state transitions, and holder-before-open validation order in
	zero-I/O Haxe that runs identically under `--interp` unit tests and compiled
	Go binaries.
**/
final class MergeSlotRules {
	/** Default issue prefix fallback when `issue_prefix` config is unset (`internal/storage/merge_slot.go:29`). */
	public static inline final DEFAULT_SLOT_PREFIX = "bd";

	/** Canonical suffix appended to `<prefix>` to form the merge-slot bead ID. */
	public static inline final SLOT_ID_SUFFIX = "-merge-slot";

	/** Cosmetic label attached to every created merge-slot bead (`internal/storage/merge_slot.go:17`). */
	public static inline final MERGE_SLOT_LABEL = "gt:slot";

	/** Canonical title of the merge-slot bead (`internal/storage/merge_slot.go:47`). */
	public static inline final MERGE_SLOT_TITLE = "Merge Slot";

	/** Canonical description of the merge-slot bead (`internal/storage/merge_slot.go:48`). */
	public static inline final MERGE_SLOT_DESCRIPTION = "Exclusive access slot for serialized conflict resolution in the merge queue.";

	/** Canonical issue type of the merge-slot bead (`internal/storage/merge_slot.go:49`). */
	public static inline final MERGE_SLOT_ISSUE_TYPE = "task";

	/** Canonical priority of the merge-slot bead (`internal/storage/merge_slot.go:51`). */
	public static inline final MERGE_SLOT_PRIORITY = 0;

	/**
		Derives the canonical merge-slot bead ID `<prefix>-merge-slot` from the
		database `issue_prefix` value (`storage.MergeSlotID`,
		`internal/storage/merge_slot.go:28-34`).

		Strips a single trailing `"-"` from non-empty `issuePrefix`, and falls
		back to `"bd"` when `issuePrefix` is null or empty.

		@param issuePrefix Raw `issue_prefix` value from the `config` table.
		@return Canonical slot bead ID (e.g. `"gt-merge-slot"` or `"bd-merge-slot"`).
	**/
	public static function deriveSlotId(issuePrefix:Null<String>):String {
		var prefix = DEFAULT_SLOT_PREFIX;
		if (issuePrefix != null && issuePrefix != "") {
			prefix = StringTools.endsWith(issuePrefix, "-") ? issuePrefix.substr(0, issuePrefix.length - 1) : issuePrefix;
		}
		return prefix + SLOT_ID_SUFFIX;
	}

	/**
		Parses `{"holder":"...","waiters":[...]}` from an issue's raw `metadata`
		JSON text (`parseSlotMeta`, `internal/storage/merge_slot.go:189-195`).

		Empty, null, malformed, or non-object metadata returns an empty
		`{holder: "", waiters: []}` without failing.

		@param rawMetadata Raw JSON string stored in the `metadata` column.
		@return Decoded holder string and ordered waiters queue.
	**/
	public static function parseSlotMeta(rawMetadata:Null<String>):MergeSlotMeta {
		if (rawMetadata == null || StringTools.trim(rawMetadata) == "")
			return {holder: "", waiters: []};

		final parsed:Dynamic = try {
			Json.parse(rawMetadata);
		} catch (_:haxe.Exception) {
			return {holder: "", waiters: []};
		};
		if (parsed == null || !Reflect.isObject(parsed) || Std.isOfType(parsed, Array))
			return {holder: "", waiters: []};

		final holderField:Dynamic = Reflect.field(parsed, "holder");
		final holder = Std.isOfType(holderField, String) ? (holderField : String) : "";

		final waiters = new Array<String>();
		final waitersField:Dynamic = Reflect.field(parsed, "waiters");
		if (waitersField != null && Std.isOfType(waitersField, Array)) {
			final list:Array<Dynamic> = cast waitersField;
			for (entry in list) {
				if (entry == null)
					waiters.push("");
				else if (Std.isOfType(entry, String))
					waiters.push((entry : String));
			}
		}

		return {holder: holder, waiters: waiters};
	}

	/**
		Encodes `meta` to compact JSON matching Go's `json.Marshal(slotMeta)`
		with `omitempty` on both `holder` and `waiters` and HTML escaping of
		`<`, `>`, and `&` (`encodeSlotMeta`, `internal/storage/merge_slot.go:198-204`).

		@param meta Slot holder and waiters queue to serialize.
		@return Compact JSON object string (e.g. `"{}"`, `'{"holder":"alice"}'`).
	**/
	public static function encodeSlotMeta(meta:MergeSlotMeta):String {
		final fields = new Array<String>();
		if (meta.holder != "")
			fields.push('"holder":${escapeJsonHtml(Json.stringify(meta.holder))}');
		if (meta.waiters.length > 0)
			fields.push('"waiters":${encodeWaitersJson(meta.waiters)}');
		return '{${fields.join(",")}}';
	}

	/**
		Encodes a non-empty waiters queue as a compact JSON string array with
		Go-compatible HTML escaping.

		@param waiters Ordered waiter identifiers.
		@return Compact JSON array string (e.g. `'["bob","carol"]'`).
	**/
	public static function encodeWaitersJson(waiters:Array<String>):String {
		final encoded = [for (w in waiters) escapeJsonHtml(Json.stringify(w))];
		return '[${encoded.join(",")}]';
	}

	/**
		Resolves the requester identity for `bd merge-slot acquire`: explicit
		`--holder` takes precedence over the resolved actor; returns `null` when
		both are empty (`cmd/bd/merge_slot.go:223-229`).

		@param flagHolder Explicit `--holder` flag value (empty when omitted).
		@param actor Resolved actor from `--actor` / `BEADS_ACTOR` / git / `$USER`.
		@return Non-empty holder identity, or `null` if none is available.
	**/
	public static function resolveAcquireHolder(flagHolder:String, actor:String):Null<String> {
		if (flagHolder != "")
			return flagHolder;
		if (actor != "")
			return actor;
		return null;
	}

	/**
		Computes the exact atomic state transition for `bd merge-slot acquire`
		(`internal/storage/merge_slot.go:100-143`).

		- When `currentStatus == "open"`, grants the slot (`status="in_progress"`,
		  `holder=holder`) while preserving any existing `waiters`.
		- When held and `wait == false`, refuses without modifying metadata.
		- When held and `wait == true`, appends `holder` to `waiters` only if not
		  already present (preserving queue order) and reports 1-based `position`
		  as `nextWaiters.length` (matching upstream even when already waiting).

		@param slotId Canonical merge-slot bead ID.
		@param currentStatus Current issue status (`"open"`, `"in_progress"`, etc.).
		@param meta Current parsed slot metadata.
		@param holder Non-empty requester identity.
		@param wait Whether `--wait` was requested.
		@return Typed acquire state transition plan.
	**/
	public static function planAcquire(slotId:String, currentStatus:String, meta:MergeSlotMeta, holder:String, wait:Bool):MergeSlotAcquirePlan {
		if (currentStatus != "open") {
			if (!wait) {
				return AcquireRejectedHeld({
					slotId: slotId,
					acquired: false,
					waiting: false,
					holder: meta.holder,
					position: 0
				});
			}

			var alreadyWaiting = false;
			for (w in meta.waiters) {
				if (w == holder) {
					alreadyWaiting = true;
					break;
				}
			}
			final nextWaiters = meta.waiters.copy();
			if (!alreadyWaiting)
				nextWaiters.push(holder);

			final nextMeta:MergeSlotMeta = {
				holder: meta.holder,
				waiters: nextWaiters
			};
			return AcquireQueueWaiter(nextMeta, !alreadyWaiting, {
				slotId: slotId,
				acquired: false,
				waiting: true,
				holder: meta.holder,
				position: nextWaiters.length
			});
		}

		final nextMeta:MergeSlotMeta = {
			holder: holder,
			waiters: meta.waiters.copy()
		};
		return AcquireGrant("in_progress", nextMeta, {
			slotId: slotId,
			acquired: true,
			waiting: false,
			holder: holder,
			position: 0
		});
	}

	/**
		Computes the exact atomic state transition for `bd merge-slot release`
		(`internal/storage/merge_slot.go:164-183`).

		The explicit `--holder` check runs BEFORE the open-status check: passing
		`--holder alice` against an already-open slot (`meta.holder == ""`) fails
		with `"slot held by , not alice"`, matching upstream Go exactly.

		@param slotId Canonical merge-slot bead ID.
		@param currentStatus Current issue status.
		@param meta Current parsed slot metadata.
		@param holder Optional `--holder` verification string (empty skips check).
		@return Typed release transition plan.
	**/
	public static function planRelease(slotId:String, currentStatus:String, meta:MergeSlotMeta, holder:String):MergeSlotReleasePlan {
		if (holder != "" && meta.holder != holder)
			return ReleaseError('slot held by ${meta.holder}, not ${holder}');

		if (currentStatus == "open")
			return ReleaseNoOp;

		return ReleaseClearHolder("open", {
			holder: "",
			waiters: meta.waiters.copy()
		});
	}

	/**
		Builds the incremental `setEntries` and `unsetKeys` metadata patch so
		`SqlUpdateWriter.updateIssueInTx` produces the exact same JSON as
		`encodeSlotMeta(nextMeta)`.

		@param existingRaw Current raw metadata JSON string from the issue row.
		@param nextMeta Target slot metadata after the transition.
		@return Incremental set/unset key operations for `UpdateMetadataPatch`.
	**/
	public static function buildMetadataPatch(existingRaw:Null<String>, nextMeta:MergeSlotMeta):SlotMetadataPatchSpec {
		final setEntries = new Array<{key:String, rawJsonValue:String}>();
		final unsetKeys = new Array<String>();

		if (nextMeta.holder != "")
			setEntries.push({key: "holder", rawJsonValue: Json.stringify(nextMeta.holder)});
		else
			unsetKeys.push("holder");

		if (nextMeta.waiters.length > 0)
			setEntries.push({key: "waiters", rawJsonValue: encodeWaitersJson(nextMeta.waiters)});
		else
			unsetKeys.push("waiters");

		// Remove any stray top-level metadata keys that are valid metadata identifiers
		// so the stored JSON matches Go's full slotMeta struct replacement.
		if (existingRaw != null && StringTools.trim(existingRaw) != "") {
			final parsed:Dynamic = try {
				Json.parse(existingRaw);
			} catch (_:haxe.Exception) {
				null;
			};
			if (parsed != null && Reflect.isObject(parsed) && !Std.isOfType(parsed, Array)) {
				final extras = new Array<String>();
				for (key in Reflect.fields(parsed)) {
					if (key != "holder" && key != "waiters" && isSafeMetadataKey(key))
						extras.push(key);
				}
				extras.sort((a, b) -> a < b ? -1 : a > b ? 1 : 0);
				for (k in extras)
					unsetKeys.push(k);
			}
		}

		return {setEntries: setEntries, unsetKeys: unsetKeys};
	}

	/**
		Reports whether a storage read failure message indicates a missing issue
		(`SqlIssueReader.readIssueInTx` returns `"not found: issue <id>"`).

		@param message Failure text returned by a store query.
		@return `true` when the error represents an absent issue row.
	**/
	public static function isNotFoundError(message:String):Bool {
		return StringTools.startsWith(message, "not found:");
	}

	/**
		Escapes `<`, `>`, and `&` to match Go's `encoding/json` default HTML
		escaping (`SetEscapeHTML(true)`).

		@param json Serialized JSON text.
		@return JSON text with HTML-significant characters escaped.
	**/
	public static function escapeJsonHtml(json:String):String {
		final ampersands = StringTools.replace(json, "&", "\\u0026");
		final lessThan = StringTools.replace(ampersands, "<", "\\u003c");
		return StringTools.replace(lessThan, ">", "\\u003e");
	}

	static function isSafeMetadataKey(key:String):Bool {
		if (key == "")
			return false;
		final first = key.charCodeAt(0);
		final firstOk = (first >= "a".code && first <= "z".code) || (first >= "A".code && first <= "Z".code) || first == "_".code;
		if (!firstOk)
			return false;
		for (i in 1...key.length) {
			final c = key.charCodeAt(i);
			final ok = (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code
				|| c == ".".code || c == "/".code;
			if (!ok)
				return false;
		}
		return true;
	}
}
