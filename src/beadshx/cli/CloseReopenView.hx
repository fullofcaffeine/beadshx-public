package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.SqlCloseReopenWriter.CloseItemRefusalKind;
import beadshx.store.StoreResult;
import haxe.io.Bytes;

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final CLOSE_ROUTE_UNAVAILABLE = "close is not available yet for server-mode or proxied workspaces in this build";

final REOPEN_ROUTE_UNAVAILABLE = "reopen is not available yet for server-mode or proxied workspaces in this build";
final CLOSE_CONTINUE_UNAVAILABLE = "close --continue is not available yet in this build";
final CLOSE_CLAIM_NEXT_UNAVAILABLE = "close --claim-next is not available yet in this build";
final CLOSE_NO_ID_NON_INTERACTIVE = "no issue ID provided (the last-touched fallback only applies in interactive sessions; pass an explicit issue ID or set BD_LAST_TOUCHED_FALLBACK=1)";
final CLOSE_NO_ID_NO_LAST_TOUCHED = "no issue ID provided and no last touched issue";

/** Resolved positional close reasons and adjusted ID list (`cmd/bd/close.go:429-455`). */
typedef ResolvedCloseReasons = {
	final reasons:Array<String>;
	final args:Array<String>;
}

/**
	Upstream `AllowLastTouchedFallback()` (`cmd/bd/last_touched.go:32-43`).

	Precedence: `BD_LAST_TOUCHED_FALLBACK` (explicit value wins, only `"1"` or
	`"true"` enables) > `BD_NON_INTERACTIVE` / `CI` (deny) > stdin TTY.
**/
function allowLastTouchedFallback(envGet:String->String, stdinIsTerminal:Bool):Bool {
	final explicit = envGet("BD_LAST_TOUCHED_FALLBACK");
	if (explicit != "")
		return explicit == "1" || explicit == "true";
	final nonInteractive = envGet("BD_NON_INTERACTIVE");
	if (nonInteractive == "1" || nonInteractive == "true")
		return false;
	final ci = envGet("CI");
	if (ci == "1" || ci == "true")
		return false;
	return stdinIsTerminal;
}

/**
	Upstream `validation.CanonicalActor` (`internal/validation/issue.go:91-111`):
	collapses any run of `.`, `_`, or `-` separators into a single `_`.
**/
function canonicalActor(value:String):String {
	if (value == "")
		return "";
	final out = new StringBuf();
	var inSep = false;
	for (i in 0...value.length) {
		final ch = value.charAt(i);
		if (ch == "." || ch == "_" || ch == "-") {
			if (!inSep) {
				out.add("_");
				inSep = true;
			}
		} else {
			out.add(ch);
			inSep = false;
		}
	}
	return out.toString();
}

/** Upstream `validation.ActorMatches` (`internal/validation/issue.go:119-121`). */
function actorMatches(assignee:String, actor:String):Bool {
	return assignee == actor || canonicalActor(assignee) == canonicalActor(actor);
}

/**
	Upstream `closeDirectCheckOne` / `validateIssueClosable`
	(`cmd/bd/close_direct.go:69-97`, `cmd/bd/show_unit_helpers.go:27-35`,
	`internal/validation/issue.go:40-148`).

	Skipped when `status == "closed"` so an idempotent re-close of a pinned or
	reassigned closed bead still succeeds cleanly.
**/
function validateIssueClosable(id:String, isTemplate:Bool, pinned:Bool, status:String, assignee:String, actor:String, force:Bool):Null<String> {
	if (status == "closed")
		return null;
	if (isTemplate)
		return 'cannot modify template $id: templates are read-only; use \'bd mol pour\' to create a work item';
	if (!force && (pinned || status == "pinned"))
		return 'cannot modify pinned issue $id (use --force to override)';
	if (!force && assignee != "" && !actorMatches(assignee, actor))
		return
			'cannot close $id: assignee is "${escapeGoDoubleQuotes(assignee)}", actor is "${escapeGoDoubleQuotes(actor)}"; reclaim or use --force to override';
	return null;
}

/**
	Upstream `resolveCloseReasons` + `collectCloseReasonFlags` + `resolveReasonFile`
	(`cmd/bd/close.go:429-493, 671-687`).
**/
function resolveCloseReasons(calledAsDone:Bool, reasonValues:Array<String>, resolution:String, message:String, comment:String, reasonFileSet:Bool,
		reasonFilePath:String, args:Array<String>, readFile:String->StoreResult<String>, quote:String->String):StoreResult<ResolvedCloseReasons> {
	final reasons = new Array<String>();
	for (r in reasonValues)
		if (r != "")
			reasons.push(r);

	if (reasons.length == 0) {
		if (resolution != "")
			reasons.push(resolution);
		else if (message != "")
			reasons.push(message);
		else if (comment != "")
			reasons.push(comment);
	}

	if (reasonFileSet) {
		if (reasons.length > 0)
			return Failure("cannot specify both --reason-file and --reason/--resolution/--message/--comment");
		switch readFile(reasonFilePath) {
			case Failure(err):
				return Failure('reading reason file ${quote(reasonFilePath)}: $err');
			case Success(content):
				if (goTrimSpace(content) == "")
					return Failure('--reason-file ${quote(reasonFilePath)} is empty; close reason is required');
				reasons.push(content);
		}
	}

	var updatedArgs = args.copy();
	if (reasons.length == 0 && calledAsDone && updatedArgs.length >= 2) {
		reasons.push(updatedArgs[updatedArgs.length - 1]);
		updatedArgs = updatedArgs.slice(0, updatedArgs.length - 1);
	}

	if (reasons.length == 0)
		reasons.push("Closed");

	if (reasons.length > 1 && reasons.length != updatedArgs.length)
		return Failure('got ${reasons.length} close reasons for ${updatedArgs.length} issue IDs; provide exactly one shared reason or one reason per issue');

	return Success({reasons: reasons, args: updatedArgs});
}

/** Upstream `reasonForCloseIndex` (`cmd/bd/close.go:488-493`). */
function reasonForCloseIndex(reasons:Array<String>, index:Int):String {
	return reasons.length == 1 ? reasons[0] : reasons[index];
}

/**
	Upstream `validation.ValidateCloseReason` (`internal/validation/template.go:127-136`).

	Returns `null` when valid, or the exact upstream message when the trimmed
	reason is empty/default (`"Closed"`, ASCII case-insensitive) or shorter than
	20 UTF-8 bytes.
**/
function validateCloseReason(reason:String):Null<String> {
	final trimmed = goTrimSpace(reason);
	final byteLen = Bytes.ofString(trimmed).length;
	if (trimmed == "" || (byteLen == 6 && trimmed.toLowerCase() == "closed"))
		return "close reason is empty or default; provide a summary of what was done";
	if (byteLen < 20)
		return 'close reason is terse ($byteLen chars); aim for 20+ characters describing what was done';
	return null;
}

/**
	Upstream `validateCloseReasons` (`cmd/bd/close.go:514-530`).

	Validates each resolved close reason when `mode` (`validation.on-close`) is
	`"error"` (stopping at the first failure) or `"warn"` (collecting all
	warnings). Any other mode returns an empty list.
**/
function collectCloseReasonValidationErrors(mode:String, reasons:Array<String>):Array<String> {
	if (mode != "error" && mode != "warn")
		return [];
	final errors = new Array<String>();
	for (reason in reasons) {
		final err = validateCloseReason(reason);
		if (err != null) {
			errors.push(err);
			if (mode == "error")
				return errors;
		}
	}
	return errors;
}

/** Upstream `formatFeedbackID(id, title)` (`cmd/bd/feedback.go:9-15`). */
function formatFeedbackId(id:String, title:String):String {
	return title == "" ? id : '$id — $title';
}

/** Upstream `closeDirectRefusal` (`cmd/bd/close_direct.go:212-221`). */
function formatCloseDirectRefusal(id:String, kind:CloseItemRefusalKind, message:String):String {
	return switch kind {
		case CloseBlocked(_): '$message (use --force to override)';
		case CloseOpenChildren(_): message;
		case CloseNotFound | CloseStorageError: 'Error closing $id: $message';
	};
}

/** Upstream `reopenNoOpMessage` (`cmd/bd/reopen.go:152-157`). */
function formatReopenNoOpMessage(id:String, status:String):String {
	if (status == "open")
		return '$id is already open';
	return '$id is not closed (status: $status); nothing to do';
}

/** Upstream `bd close` human confirmation (`cmd/bd/close.go:243`). */
function renderCloseHuman(id:String, title:String, reason:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Closed ${formatFeedbackId(id, title)}: $reason\n';
}

/** Upstream `bd reopen` human confirmation (`cmd/bd/reopen.go:111-115`). */
function renderReopenHuman(id:String, reason:String, styles:TerminalStyles):String {
	final suffix = reason != "" ? ': $reason' : "";
	return '${styles.renderAccent("↻")} Reopened $id$suffix\n';
}

private function escapeGoDoubleQuotes(value:String):String {
	final escaped = StringTools.replace(value, "\\", "\\\\");
	return StringTools.replace(escaped, "\"", "\\\"");
}
