package beadshx.domain;

import beadshx.domain.IssueActor.actorMatches;
import beadshx.store.CustomConfig.goTrimSpace;
import haxe.io.Bytes;

/**
	The fields of an issue that upstream's lifecycle guards read
	(internal/validation/issue.go). `Issue` has them all.

	Upstream's guards also pass a nil issue, leaving the check to Exists();
	here the caller resolves the issue first, and a missing one is
	IdentifierFailure.IssueNotFound.
**/
typedef IssueGuardView = {
	final status:IssueStatus;
	final issueType:IssueType;
	final assignee:IssueActor;
	final pinned:Bool;
	final isTemplate:Bool;
}

/** Upstream NotTemplate (internal/validation/issue.go:38-50): a template is read-only; `bd update` and `bd close` refuse it. */
function checkNotTemplate(id:IssueId, issue:IssueGuardView):Null<IssueFailure> {
	return issue.isTemplate ? TemplateReadOnly(id.toString()) : null;
}

/**
	Upstream NotPinned (internal/validation/issue.go:52-72): without `force`,
	an issue that is pinned in either of upstream's two ways, the pinned flag
	or the pinned status, refuses the change. A closed issue with the flag is
	refused too.
**/
function checkNotPinned(id:IssueId, issue:IssueGuardView, force:Bool):Null<IssueFailure> {
	return !force && (issue.pinned || issue.status.toString() == "pinned") ? IssuePinned(id.toString()) : null;
}

/**
	Upstream AssigneeMatches (internal/validation/issue.go:123-148), the
	authority of `bd close`: an unassigned issue, or an actor who is the
	assignee under actorMatches; `force` passes any actor.
**/
function checkAssigneeMatches(id:IssueId, issue:IssueGuardView, actor:String, force:Bool):Null<IssueFailure> {
	final assignee = issue.assignee.toString();
	if (force || assignee == "" || actorMatches(assignee, actor))
		return null;
	return AssigneeMismatch(id.toString(), assignee, actor);
}

/**
	Upstream AssigneeNotStolen (internal/validation/issue.go:150-195), the fence
	of `bd update -a` and `bd assign`: the change is refused only when every
	clause holds: the issue has an assignee; neither `actor` nor `newAssignee`
	is that assignee under actorMatches; the status is in_progress; and the
	assignee is not a claim.pools alias. `poolAliases` is read only when the
	cheaper clauses refuse, and null gives no aliases, so the fence fails
	closed. `force` passes any change.
**/
function checkAssigneeNotStolen(id:IssueId, issue:IssueGuardView, actor:String, newAssignee:String, poolAliases:Null<() -> Array<String>>,
		force:Bool):Null<IssueFailure> {
	final holder = issue.assignee.toString();
	if (force || holder == "" || actorMatches(holder, actor) || actorMatches(holder, newAssignee))
		return null;
	if (issue.status.toString() != "in_progress")
		return null;
	if (poolAliases != null && poolAliases().indexOf(holder) >= 0)
		return null;
	return ClaimHeldByOther(id.toString(), holder);
}

/** Upstream NotClosed (internal/validation/issue.go:197-208). */
function checkNotClosed(id:IssueId, issue:IssueGuardView):Null<IssueFailure> {
	return issue.status.toString() == "closed" ? IssueAlreadyClosed(id.toString()) : null;
}

/** Upstream NotHooked (internal/validation/issue.go:210-221): without `force`, a hooked issue refuses the change. */
function checkNotHooked(id:IssueId, issue:IssueGuardView, force:Bool):Null<IssueFailure> {
	return !force && issue.status.toString() == "hooked" ? IssueHooked(id.toString()) : null;
}

/** Upstream HasStatus (internal/validation/issue.go:223-236): the status is one of `allowed`; a reopen asks for closed. */
function checkHasStatus(id:IssueId, issue:IssueGuardView, allowed:Array<IssueStatus>):Null<IssueFailure> {
	final names = allowed.map(status -> status.toString());
	final status = issue.status.toString();
	return names.indexOf(status) >= 0 ? null : StatusNotAllowed(id.toString(), status, names);
}

/** Upstream HasType (internal/validation/issue.go:238-251). */
function checkHasType(id:IssueId, issue:IssueGuardView, allowed:Array<IssueType>):Null<IssueFailure> {
	final names = allowed.map(issueType -> issueType.toString());
	final issueType = issue.issueType.toString();
	return names.indexOf(issueType) >= 0 ? null : TypeNotAllowed(id.toString(), issueType, names);
}

/** Upstream EpicHasOpenChildren (internal/validation/issue.go:253-268): without `force`, an epic with open children refuses the close. */
function checkEpicHasNoOpenChildren(id:IssueId, issue:IssueGuardView, force:Bool, openChildCount:Int):Null<IssueFailure> {
	if (force || issue.issueType.toString() != "epic" || openChildCount <= 0)
		return null;
	return EpicHasOpenChildren(id.toString(), openChildCount);
}

/**
	Upstream IsFailureClose (internal/types/types.go:1520-1551): whether the
	close reason says the issue failed, so that a conditional-blocks
	dependent runs. The reason, in lower case, contains a failure keyword.
**/
function isFailureClose(closeReason:String):Bool {
	if (closeReason == "")
		return false;
	final lower = closeReason.toLowerCase();
	for (keyword in [
		"failed",
		"rejected",
		"wontfix",
		"won't fix",
		"canceled",
		"cancelled",
		"abandoned",
		"blocked",
		"error",
		"timeout",
		"aborted"
	])
		if (lower.indexOf(keyword) >= 0)
			return true;
	return false;
}

/**
	Upstream ValidateCloseReason (internal/validation/template.go:125-136),
	which `validation.on-close` applies: after Go's strings.TrimSpace the
	reason is not empty, not `closed` in any case (strings.EqualFold, which
	also folds the long s, U+017F), and at least 20 bytes long.
**/
function checkCloseReason(reason:String):Null<IssueFailure> {
	final trimmed = goTrimSpace(reason);
	if (trimmed == "" || foldsToClosed(trimmed))
		return CloseReasonEmpty;
	final bytes = Bytes.ofString(trimmed).length;
	return bytes < 20 ? CloseReasonTerse(bytes) : null;
}

/** strings.EqualFold(text, "closed"): each rune folds to the letter, and only `s` has a non-ASCII fold (U+017F). */
private function foldsToClosed(text:String):Bool {
	if (text.length != 6)
		return false;
	for (index in 0...6) {
		final code = text.charCodeAt(index);
		final letter = "closed".charCodeAt(index);
		final folded = code >= "A".code && code <= "Z".code ? code + 32 : code;
		if (folded != letter && !(letter == "s".code && code == 0x17F))
			return false;
	}
	return true;
}
