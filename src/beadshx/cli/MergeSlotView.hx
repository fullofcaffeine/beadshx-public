package beadshx.cli;

import beadshx.cli.MergeSlotRules.MergeSlotStatus;
import beadshx.cli.MergeSlotRules.escapeJsonHtml;
import haxe.Json;

/**
	Pure, target-neutral Cobra help pages, human output renderers, and JSON
	encoders for `bd merge-slot` and all four subcommands (`create`, `check`,
	`acquire`, `release`; `cmd/bd/merge_slot.go`, `beadshx-m13-05`).

	Why: isolates every byte of help text, human status/queue formatting, and
	raw `json.NewEncoder(os.Stdout)` payload rendering (including `null` for
	empty `holder` / `waiters` on `check --json`) so pure `--interp` tests can
	verify exact parity without Go or OS dependencies.
**/
final class MergeSlotView {
	/** Server-mode refusal for mutating merge-slot writes in this build. */
	public static inline final MERGE_SLOT_SERVER_WRITE_UNAVAILABLE = "merge-slot writes are not available yet for server-mode workspaces in this build";

	/** Exact upstream error when neither `--holder` nor actor is available (`cmd/bd/merge_slot.go:228`). */
	public static inline final NO_HOLDER_ERROR = "no holder specified; use --holder or set BEADS_ACTOR env var";

	/** Exact upstream hint when `acquire` fails because the slot is held (`cmd/bd/merge_slot.go:252`). */
	public static inline final HELD_WAIT_HINT = "Use --wait to add yourself to the waiters queue.";

	// =========================================================================
	// Cobra Help Pages (`cmd/bd/merge_slot.go:15-114`)
	// =========================================================================

	/**
		Renders `bd merge-slot --help` and bare `bd merge-slot`
		(`cmd/bd/merge_slot.go:15-37`).

		@param globalFlags Pre-rendered Global Flags section ending with a newline.
		@return Complete Cobra group help text.
	**/
	public static function mergeSlotGroupHelp(globalFlags:String):String {
		return [
			"Merge-slot gates serialize conflict resolution in the merge queue.",
			"",
			"A merge slot is an exclusive access primitive: only one agent can hold it at a time.",
			"This prevents \"monkey knife fights\" where multiple polecats race to resolve conflicts",
			"and create cascading conflicts.",
			"",
			"Each rig has one merge slot bead: <prefix>-merge-slot (labeled gt:slot).",
			"The slot uses:",
			"  - status=open: slot is available",
			"  - status=in_progress: slot is held",
			"  - metadata.holder: who currently holds the slot",
			"  - metadata.waiters: priority-ordered queue of waiters",
			"",
			"Examples:",
			"  bd merge-slot create              # Create merge slot for current rig",
			"  bd merge-slot check               # Check if slot is available",
			"  bd merge-slot acquire             # Try to acquire the slot",
			"  bd merge-slot release             # Release the slot",
			"",
			"Usage:",
			"  bd merge-slot [command]",
			"",
			"Available Commands:",
			"  acquire     Acquire the merge slot",
			"  check       Check merge slot availability",
			"  create      Create a merge slot bead for the current rig",
			"  release     Release the merge slot",
			"",
			"Flags:",
			"  -h, --help   help for merge-slot",
			""
		].join("\n") + "\n" + globalFlags + "\nUse \"bd merge-slot [command] --help\" for more information about a command.\n";
	}

	/**
		Renders `bd merge-slot create --help` (`cmd/bd/merge_slot.go:39-50`).

		@param globalFlags Pre-rendered Global Flags section ending with a newline.
		@return Complete Cobra subcommand help text.
	**/
	public static function mergeSlotCreateHelp(globalFlags:String):String {
		return [
			"Create a merge slot bead for serialized conflict resolution.",
			"",
			"The slot ID is automatically generated based on the beads prefix (e.g., gt-merge-slot).",
			"The slot is created with status=open (available).",
			"",
			"Usage:",
			"  bd merge-slot create [flags]",
			"",
			"Flags:",
			"  -h, --help   help for create",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/**
		Renders `bd merge-slot check --help` (`cmd/bd/merge_slot.go:52-65`).

		@param globalFlags Pre-rendered Global Flags section ending with a newline.
		@return Complete Cobra subcommand help text.
	**/
	public static function mergeSlotCheckHelp(globalFlags:String):String {
		return [
			"Check if the merge slot is available or held.",
			"",
			"Returns:",
			"  - available: slot can be acquired",
			"  - held by <holder>: slot is currently held",
			"  - not found: no merge slot exists for this rig",
			"",
			"Usage:",
			"  bd merge-slot check [flags]",
			"",
			"Flags:",
			"  -h, --help   help for check",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/**
		Renders `bd merge-slot acquire --help` (`cmd/bd/merge_slot.go:67-84,105-106`).

		@param globalFlags Pre-rendered Global Flags section ending with a newline.
		@return Complete Cobra subcommand help text.
	**/
	public static function mergeSlotAcquireHelp(globalFlags:String):String {
		return [
			"Attempt to acquire the merge slot for exclusive access.",
			"",
			"If the slot is available (status=open), it will be acquired:",
			"  - status set to in_progress",
			"  - holder set to the requester",
			"",
			"If the slot is held (status=in_progress), the command fails unless",
			"--wait is passed, which adds the requester to the waiters queue.",
			"",
			"Use --holder to specify who is acquiring (default: BEADS_ACTOR env var).",
			"",
			"Usage:",
			"  bd merge-slot acquire [flags]",
			"",
			"Flags:",
			"  -h, --help            help for acquire",
			"      --holder string   Who is acquiring the slot (default: BEADS_ACTOR)",
			"      --wait            Add to waiters list if slot is held",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/**
		Renders `bd merge-slot release --help` (`cmd/bd/merge_slot.go:86-97,107`).

		@param globalFlags Pre-rendered Global Flags section ending with a newline.
		@return Complete Cobra subcommand help text.
	**/
	public static function mergeSlotReleaseHelp(globalFlags:String):String {
		return [
			"Release the merge slot after conflict resolution is complete.",
			"",
			"Sets status back to open and clears the holder field.",
			"If there are waiters, the highest-priority waiter should then acquire.",
			"",
			"Usage:",
			"  bd merge-slot release [flags]",
			"",
			"Flags:",
			"  -h, --help            help for release",
			"      --holder string   Who is releasing the slot (for verification)",
			""
		].join("\n") + "\n" + globalFlags;
	}

	// =========================================================================
	// Human Renderers (`cmd/bd/merge_slot.go`)
	// =========================================================================

	/**
		Renders human stdout for `bd merge-slot create` (`cmd/bd/merge_slot.go:146`).

		@param slotId Created or existing merge-slot bead ID.
		@param renderPass Terminal pass-glyph styler (`styles.renderPass`).
		@return Human confirmation line ending with `\n`.
	**/
	public static function renderCreateHuman(slotId:String, renderPass:String->String):String {
		return '${renderPass("✓")} Created merge slot: ${slotId}\n';
	}

	/**
		Renders human stdout for `bd merge-slot check` when the slot bead does
		not exist yet (`cmd/bd/merge_slot.go:175-176`).

		@param slotId Expected canonical slot bead ID.
		@return Two-line human message ending with `\n`.
	**/
	public static function renderCheckNotFoundHuman(slotId:String):String {
		return 'Merge slot not found: ${slotId}\nRun \'bd merge-slot create\' to create one.\n';
	}

	/**
		Renders human stdout for `bd merge-slot check` when the slot bead exists
		(`cmd/bd/merge_slot.go:194-205`).

		@param status Current merge-slot availability, holder, and waiters queue.
		@param renderPass Terminal pass-glyph styler (`styles.renderPass`).
		@param renderAccent Terminal accent-glyph styler (`styles.renderAccent`).
		@return Human status block ending with `\n`.
	**/
	public static function renderCheckHuman(status:MergeSlotStatus, renderPass:String->String, renderAccent:String->String):String {
		if (status.available)
			return '${renderPass("✓")} Merge slot available: ${status.slotId}\n';

		final lines = new Array<String>();
		lines.push('${renderAccent("○")} Merge slot held: ${status.slotId}');
		lines.push('  Holder: ${status.holder}');
		if (status.waiters.length > 0) {
			lines.push('  Waiters: ${status.waiters.length}');
			for (i in 0...status.waiters.length)
				lines.push('    ${i + 1}. ${status.waiters[i]}');
		}
		return lines.join("\n") + "\n";
	}

	/**
		Renders human stdout when `bd merge-slot acquire` grants the slot
		(`cmd/bd/merge_slot.go:290-291`).

		@param slotId Acquired merge-slot bead ID.
		@param holder New holder identity.
		@param renderPass Terminal pass-glyph styler (`styles.renderPass`).
		@return Two-line human confirmation ending with `\n`.
	**/
	public static function renderAcquireGrantedHuman(slotId:String, holder:String, renderPass:String->String):String {
		return '${renderPass("✓")} Acquired merge slot: ${slotId}\n  Holder: ${holder}\n';
	}

	/**
		Renders human stdout when `bd merge-slot acquire --wait` queues the
		requester behind an active holder (`cmd/bd/merge_slot.go:271-272`).

		@param holder Current holder identity.
		@param position 1-based queue position reported to the waiter.
		@param renderAccent Terminal accent-glyph styler (`styles.renderAccent`).
		@return Human queue notice ending with `\n` (printed before silent exit 1).
	**/
	public static function renderAcquireWaitingHuman(holder:String, position:Int, renderAccent:String->String):String {
		return '${renderAccent("○")} Slot held by ${holder}, added to waiters queue (position ${position})\n';
	}

	/**
		Formats the error message passed to `HandleErrorWithHint` when
		`bd merge-slot acquire` fails in human mode without `--wait`
		(`cmd/bd/merge_slot.go:251`).

		@param holder Current holder identity.
		@return Exact error message string (`"slot held by: <holder>"`).
	**/
	public static function renderAcquireHeldMessage(holder:String):String {
		return 'slot held by: ${holder}';
	}

	/**
		Renders human stdout for `bd merge-slot release` (`cmd/bd/merge_slot.go:326`).

		@param slotId Released merge-slot bead ID.
		@param renderPass Terminal pass-glyph styler (`styles.renderPass`).
		@return Human confirmation line ending with `\n`.
	**/
	public static function renderReleaseHuman(slotId:String, renderPass:String->String):String {
		return '${renderPass("✓")} Released merge slot: ${slotId}\n';
	}

	// =========================================================================
	// JSON Renderers (`cmd/bd/merge_slot.go`, raw `json.NewEncoder(os.Stdout)`)
	// =========================================================================

	/**
		Renders `bd merge-slot create --json` (`cmd/bd/merge_slot.go:136-144`).

		@param slotId Created or existing merge-slot bead ID.
		@param status Current bead status string.
		@return Pretty-printed JSON object ending with `\n`.
	**/
	public static function renderCreateJson(slotId:String, status:String):String {
		return formatSortedJsonObject([
			{key: "id", val: Json.stringify(slotId)},
			{key: "status", val: Json.stringify(status)}
		]);
	}

	/**
		Renders `bd merge-slot check --json` when the slot bead is missing
		(`cmd/bd/merge_slot.go:165-174`).

		@param slotId Expected canonical slot bead ID.
		@return Pretty-printed JSON object ending with `\n`.
	**/
	public static function renderCheckNotFoundJson(slotId:String):String {
		return formatSortedJsonObject([
			{key: "available", val: "false"},
			{key: "error", val: Json.stringify("not found")},
			{key: "id", val: Json.stringify(slotId)}
		]);
	}

	/**
		Renders `bd merge-slot check --json` when the slot bead exists
		(`cmd/bd/merge_slot.go:182-192`).

		Matches Go's `nilIfEmpty(status.Holder)` and nil-slice marshaling: an
		empty `holder` renders as `null` and an empty `waiters` list renders as
		`null`.

		@param status Current merge-slot availability, holder, and waiters queue.
		@return Pretty-printed JSON object ending with `\n`.
	**/
	public static function renderCheckJson(status:MergeSlotStatus):String {
		final holderVal = status.holder == "" ? "null" : Json.stringify(status.holder);
		final waitersVal = status.waiters.length == 0 ? "null" : renderStringArrayJson(status.waiters);
		return formatSortedJsonObject([
			{key: "available", val: status.available ? "true" : "false"},
			{key: "holder", val: holderVal},
			{key: "id", val: Json.stringify(status.slotId)},
			{key: "waiters", val: waitersVal}
		]);
	}

	/**
		Renders `bd merge-slot acquire --json` when the slot is granted
		(`cmd/bd/merge_slot.go:279-288`).

		@param slotId Acquired merge-slot bead ID.
		@param holder New holder identity.
		@return Pretty-printed JSON object ending with `\n`.
	**/
	public static function renderAcquireGrantedJson(slotId:String, holder:String):String {
		return formatSortedJsonObject([
			{key: "acquired", val: "true"},
			{key: "holder", val: Json.stringify(holder)},
			{key: "id", val: Json.stringify(slotId)}
		]);
	}

	/**
		Renders `bd merge-slot acquire --json` when the slot is held and `--wait`
		was not passed (`cmd/bd/merge_slot.go:237-249`).

		@param slotId Merge-slot bead ID.
		@param holder Current holder identity.
		@return Pretty-printed JSON object ending with `\n`.
	**/
	public static function renderAcquireHeldJson(slotId:String, holder:String):String {
		return formatSortedJsonObject([
			{key: "acquired", val: "false"},
			{key: "holder", val: Json.stringify(holder)},
			{key: "id", val: Json.stringify(slotId)}
		]);
	}

	/**
		Renders `bd merge-slot acquire --wait --json` when the requester is added
		to the waiters queue (`cmd/bd/merge_slot.go:256-270`).

		@param slotId Merge-slot bead ID.
		@param holder Current holder identity.
		@param position 1-based queue position.
		@return Pretty-printed JSON object ending with `\n`.
	**/
	public static function renderAcquireWaitingJson(slotId:String, holder:String, position:Int):String {
		return formatSortedJsonObject([
			{key: "acquired", val: "false"},
			{key: "holder", val: Json.stringify(holder)},
			{key: "id", val: Json.stringify(slotId)},
			{key: "position", val: Std.string(position)},
			{key: "waiting", val: "true"}
		]);
	}

	/**
		Renders `bd merge-slot release --json` (`cmd/bd/merge_slot.go:314-323`).

		@param slotId Released merge-slot bead ID.
		@return Pretty-printed JSON object ending with `\n`.
	**/
	public static function renderReleaseJson(slotId:String):String {
		return formatSortedJsonObject([{key: "id", val: Json.stringify(slotId)}, {key: "released", val: "true"}]);
	}

	// =========================================================================
	// Helpers
	// =========================================================================

	static function formatSortedJsonObject(entries:Array<{key:String, val:String}>):String {
		final sorted = entries.copy();
		sorted.sort((a, b) -> a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
		final lines = [for (e in sorted) '  ${Json.stringify(e.key)}: ${e.val}'];
		return escapeJsonHtml('{\n${lines.join(",\n")}\n}\n');
	}

	static function renderStringArrayJson(items:Array<String>):String {
		final rendered = [for (item in items) '    ${Json.stringify(item)}'];
		return '[\n${rendered.join(",\n")}\n  ]';
	}
}
