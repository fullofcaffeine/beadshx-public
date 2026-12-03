package beadshx.domain;

import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.domain.IssueType.RequiredSection;
import haxe.Int64;

/**
	The result of reading one issue value: the value, or the typed reason why
	upstream refuses it.
**/
enum IssueParse<T> {
	/** The input is valid. The value keeps the input's exact bytes. */
	Valid(value:T);

	/** The input is not valid; `failure` says why. */
	Invalid(failure:IssueFailure);
}

/**
	Why upstream refuses an issue value, a status.custom value, or an operation
	on an issue in its current state (BHX-M07-02).

	Why: each issue field was a plain string or number, so a refused value had
	only a message, and two refusals that print alike could not be told apart.
	What: one case for each refusal of upstream v1.2.1 in internal/types,
	internal/validation and the create checks of cmd/bd. Each case keeps the
	values that its message shows. `issueFailureCode` gives its diagnostic code
	and `issueFailureCause` upstream's words.
	How: a command wraps the code and the cause in the Diagnostic of its own
	upstream route, often with a context such as `validation failed for issue
	<id>: ` (internal/storage/issueops/create.go:557-559). The checks do not
	choose the route, because upstream reports one refusal on different routes
	in different commands.
**/
enum IssueFailure {
	/** An empty title (upstream ValidateIssueTitle, internal/types/types.go:337-340). */
	TitleMissing;

	/** A title of more than 500 bytes; `bytes` is its length (internal/types/types.go:341-343). */
	TitleTooLong(bytes:Int);

	/** A priority number outside 0 to 4 (upstream ValidateIssuePriority, internal/types/types.go:348-353). */
	PriorityOutOfRange(priority:Int64);

	/** A priority text that is not 0 to 4 or P0 to P4 (upstream ValidatePriority, internal/validation/bead.go:47-54). */
	PriorityMalformed(text:String);

	/** A status that is neither built in nor configured (internal/types/types.go:384-386 and :448-450). */
	StatusInvalid(status:String);

	/**
		A type that is neither built in nor configured (internal/types/types.go:387-389),
		or a text that is not a core type (upstream ParseIssueType,
		internal/validation/bead.go:32-43, which shows the text as given).
	**/
	IssueTypeInvalid(issueType:String);

	/** A negative estimate (upstream ValidateIssueEstimatedMinutes, internal/types/types.go:357-362). */
	EstimateNegative;

	/** A closed issue without closed_at (internal/types/types.go:393-396). */
	ClosedWithoutClosedAt;

	/** An issue with closed_at whose status is not `closed` (internal/types/types.go:397-399). */
	ClosedAtWithoutClosed;

	/** Metadata that is not one JSON value (encoding/json.Valid; internal/types/types.go:400-405). */
	MetadataMalformed;

	/** A metadata key that is not `^[a-zA-Z_][a-zA-Z0-9_./]*$` (upstream ValidateMetadataKey, internal/storage/metadata.go:211-221). */
	MetadataKeyMalformed(key:String);

	/** A bounded field of more than 255 characters (upstream CheckFieldLen, internal/types/types.go:287-303). */
	FieldTooLong(field:String, characters:Int);

	/** Both ephemeral and no_history (internal/types/types.go:406-409 and :961-963). */
	EphemeralWithNoHistory;

	/**
		A storage class that is not versioned, unversioned or ephemeral, from the
		issue check (internal/types/types.go:414-416) or upstream ParseStorageClass
		(internal/types/types.go:1029-1035).
	**/
	StorageClassInvalid(storageClass:String);

	/** A wisp-plane issue with a storage class other than ephemeral (internal/types/types.go:417-421). */
	StorageClassConflictsWithWispPlane(storageClass:String);

	/** The ephemeral storage class on an issue outside the wisp plane (internal/types/types.go:422-424). */
	StorageClassEphemeralOffWispPlane;

	/** A persistence mode that is not persistent, ephemeral or no_history (upstream NormalizePersistenceMode, internal/types/types.go:958-960). */
	PersistenceModeInvalid(mode:String);

	/** NormalizePersistenceMode's words for an unknown storage class (internal/types/types.go:964-966). */
	PersistenceStorageClassInvalid(storageClass:String);

	/** NormalizePersistenceMode's words for a wisp-plane issue with a durable class (internal/types/types.go:967-970). */
	PersistenceStorageClassConflict(storageClass:String);

	/** NormalizePersistenceMode's words for the ephemeral class outside the wisp plane (internal/types/types.go:971-973). */
	PersistenceEphemeralClassOffPlane;

	/** An unversioned issue asked to move to a wisp mode (internal/types/types.go:974-976). */
	PersistenceUnversionedDemotion(mode:String);

	/** A --mol-type value that is not swarm, patrol or work (cmd/bd/create.go:211-219). */
	MoleculeTypeInvalid(molType:String);

	/** A --wisp-type value that upstream does not know (cmd/bd/create.go:221-228). */
	WispTypeInvalid(wispType:String);

	/** A status.custom entry `name:` with an empty category (upstream ParseCustomStatusConfig, internal/types/types.go:625-631). */
	CustomStatusCategoryEmpty(entry:String);

	/** A status.custom category that is not active, wip, done or frozen (internal/types/types.go:632-635). */
	CustomStatusCategoryInvalid(category:String, name:String);

	/** A status.custom name that is not `^[a-z][a-z0-9_-]*$` (internal/types/types.go:641-643). */
	CustomStatusNameInvalid(name:String);

	/** A status.custom name that is a built-in status (internal/types/types.go:645-647). */
	CustomStatusBuiltInCollision(name:String);

	/** A status.custom name given twice (internal/types/types.go:649-651). */
	CustomStatusDuplicate(name:String);

	/** More than 50 custom statuses (internal/types/types.go:657-659). */
	CustomStatusesTooMany(count:Int);

	/**
		A description without a section that the type requires (upstream
		TemplateError, internal/validation/template.go:16-33 and :41-83). `issueType` is the
		type as upstream prints it; `missing` keeps upstream's order.
	**/
	TemplateSectionsMissing(issueType:String, missing:Array<RequiredSection>);

	/** An empty close reason, or `closed` in any case (upstream ValidateCloseReason, internal/validation/template.go:127-131). */
	CloseReasonEmpty;

	/** A close reason of fewer than 20 bytes after trimming (internal/validation/template.go:132-134). */
	CloseReasonTerse(bytes:Int);

	/** A change to a template (upstream NotTemplate, internal/validation/issue.go:40-50). */
	TemplateReadOnly(id:String);

	/** A change to a pinned issue without --force (upstream NotPinned, internal/validation/issue.go:62-72). */
	IssuePinned(id:String);

	/** A close by an actor who is not the assignee (upstream AssigneeMatches, internal/validation/issue.go:138-148). */
	AssigneeMismatch(id:String, assignee:String, actor:String);

	/** A reassignment of another actor's live claim (upstream AssigneeNotStolen, internal/validation/issue.go:179-195). */
	ClaimHeldByOther(id:String, holder:String);

	/** A close of a closed issue (upstream NotClosed, internal/validation/issue.go:198-208). */
	IssueAlreadyClosed(id:String);

	/** A change to a hooked issue without --force (upstream NotHooked, internal/validation/issue.go:211-221). */
	IssueHooked(id:String);

	/** A status outside the allowed list, which keeps upstream's order (upstream HasStatus, internal/validation/issue.go:224-236). */
	StatusNotAllowed(id:String, status:String, allowed:Array<String>);

	/** A type outside the allowed list (upstream HasType, internal/validation/issue.go:239-251). */
	TypeNotAllowed(id:String, issueType:String, allowed:Array<String>);

	/** A close of an epic with open children without --force (upstream EpicHasOpenChildren, internal/validation/issue.go:256-268). */
	EpicHasOpenChildren(id:String, openChildren:Int);
}

/**
	The stable diagnostic code of `failure`. The codes are reserved: no command
	reports these failures yet; the write commands and the typed application
	ports of BHX-M07-08 adopt them.
**/
function issueFailureCode(failure:IssueFailure):DiagnosticCode {
	return switch failure {
		case CustomStatusCategoryEmpty(_) | CustomStatusCategoryInvalid(_, _) | CustomStatusNameInvalid(_) | CustomStatusBuiltInCollision(_) |
			CustomStatusDuplicate(_) | CustomStatusesTooMany(_):
			ValidationInvalidCustomStatuses;
		case TemplateSectionsMissing(_, _) | CloseReasonEmpty | CloseReasonTerse(_):
			ValidationIssueContent;
		case TemplateReadOnly(_) | IssuePinned(_) | AssigneeMismatch(_, _, _) | ClaimHeldByOther(_, _) | IssueAlreadyClosed(_) | IssueHooked(_) |
			StatusNotAllowed(_, _, _) | TypeNotAllowed(_, _, _) | EpicHasOpenChildren(_, _):
			ConflictIssueState;
		case TitleMissing | TitleTooLong(_) | PriorityOutOfRange(_) | PriorityMalformed(_) | StatusInvalid(_) | IssueTypeInvalid(_) | EstimateNegative |
			ClosedWithoutClosedAt | ClosedAtWithoutClosed | MetadataMalformed | MetadataKeyMalformed(_) | FieldTooLong(_, _) | EphemeralWithNoHistory |
			StorageClassInvalid(_) | StorageClassConflictsWithWispPlane(_) | StorageClassEphemeralOffWispPlane | PersistenceModeInvalid(_) |
			PersistenceStorageClassInvalid(_) | PersistenceStorageClassConflict(_) | PersistenceEphemeralClassOffPlane | PersistenceUnversionedDemotion(_) |
			MoleculeTypeInvalid(_) | WispTypeInvalid(_):
			ValidationInvalidIssueField;
	};
}

/**
	Upstream's words for `failure`, byte for byte. `quote` is Go's
	strconv.Quote, which upstream's `%q` applies (the same parameter as
	IdentifierFailure's), so that this module stays free of native code.
**/
function issueFailureCause(failure:IssueFailure, quote:String->String):DiagnosticCause {
	return CauseMessage(switch failure {
		case TitleMissing:
			"title is required";
		case TitleTooLong(bytes):
			'title must be 500 characters or less (got ${bytes})';
		case PriorityOutOfRange(priority):
			'priority must be between 0 and 4 (got ${Int64.toStr(priority)})';
		case PriorityMalformed(text):
			'invalid priority ${quote(text)} (expected 0-4 or P0-P4, not words like high/medium/low)';
		case StatusInvalid(status):
			'invalid status: ${status}';
		case IssueTypeInvalid(issueType):
			'invalid issue type: ${issueType}';
		case EstimateNegative:
			"estimated_minutes cannot be negative";
		case ClosedWithoutClosedAt:
			"closed issues must have closed_at timestamp";
		case ClosedAtWithoutClosed:
			"non-closed issues cannot have closed_at timestamp";
		case MetadataMalformed:
			"metadata must be valid JSON";
		case MetadataKeyMalformed(key):
			'invalid metadata key ${quote(key)}: must match ^[a-zA-Z_][a-zA-Z0-9_./]*$';
		case FieldTooLong(field, characters):
			// fmt.Errorf("%w: %s is %d characters (max %d)", ErrFieldTooLong, ...).
			'field exceeds maximum length: ${field} is ${characters} characters (max 255)';
		case EphemeralWithNoHistory:
			"ephemeral and no_history are mutually exclusive";
		case StorageClassInvalid(storageClass):
			'invalid storage class ${quote(storageClass)} (must be versioned, unversioned, or ephemeral)';
		case StorageClassConflictsWithWispPlane(storageClass):
			'storage class ${quote(storageClass)} conflicts with ephemeral/no_history (wisp-plane records are storage class ephemeral)';
		case StorageClassEphemeralOffWispPlane:
			"storage class ephemeral requires the ephemeral flag (create with --ephemeral)";
		case PersistenceModeInvalid(mode):
			'invalid persistence mode ${quote(mode)}';
		case PersistenceStorageClassInvalid(storageClass):
			'invalid storage class ${quote(storageClass)}';
		case PersistenceStorageClassConflict(storageClass):
			'storage class ${quote(storageClass)} conflicts with ephemeral/no_history';
		case PersistenceEphemeralClassOffPlane:
			"storage class ephemeral requires ephemeral or no_history";
		case PersistenceUnversionedDemotion(mode):
			'cannot move unversioned record to persistence mode ${quote(mode)}';
		case MoleculeTypeInvalid(molType):
			'invalid mol-type ${quote(molType)} (must be swarm, patrol, or work)';
		case WispTypeInvalid(wispType):
			'invalid wisp-type ${quote(wispType)} (must be heartbeat, ping, patrol, gc_report, recovery, error, or escalation)';
		case CustomStatusCategoryEmpty(entry):
			'invalid custom status ${quote(entry)}: trailing colon with empty category';
		case CustomStatusCategoryInvalid(category, name):
			'invalid category ${quote(category)} for status ${quote(name)}: must be one of active, wip, done, frozen';
		case CustomStatusNameInvalid(name):
			'invalid status name ${quote(name)}: must match [a-z][a-z0-9_-]* (lowercase, letter-first, no spaces)';
		case CustomStatusBuiltInCollision(name):
			'custom status ${quote(name)} collides with built-in status';
		case CustomStatusDuplicate(name):
			'duplicate custom status name ${quote(name)}';
		case CustomStatusesTooMany(count):
			'too many custom statuses (${count}): maximum is 50';
		case TemplateSectionsMissing(issueType, missing):
			'missing required sections for ${issueType}:' + [for (section in missing) '\n  - ${section.heading} (${section.hint})'].join("");
		case CloseReasonEmpty:
			"close reason is empty or default; provide a summary of what was done";
		case CloseReasonTerse(bytes):
			'close reason is terse (${bytes} chars); aim for 20+ characters describing what was done';
		case TemplateReadOnly(id):
			'cannot modify template ${id}: templates are read-only; use \'bd mol pour\' to create a work item';
		case IssuePinned(id):
			'cannot modify pinned issue ${id} (use --force to override)';
		case AssigneeMismatch(id, assignee, actor):
			'cannot close ${id}: assignee is ${quote(assignee)}, actor is ${quote(actor)}; reclaim or use --force to override';
		case ClaimHeldByOther(id, holder):
			'cannot reassign ${id}: held by ${quote(holder)} (in_progress); coordinate with the holder (bd mail ${holder}) — pass --force only if their claim is abandoned (crashed agent, expired lease), or use bd reclaim';
		case IssueAlreadyClosed(id):
			'issue ${id} is already closed';
		case IssueHooked(id):
			'cannot modify hooked issue ${id} (use --force to override)';
		case StatusNotAllowed(id, status, allowed):
			// `%v` of a []types.Status: the values in brackets, separated by spaces.
			'issue ${id} has status ${status}, expected one of: [${allowed.join(" ")}]';
		case TypeNotAllowed(id, issueType, allowed):
			'issue ${id} has type ${issueType}, expected one of: [${allowed.join(" ")}]';
		case EpicHasOpenChildren(id, openChildren):
			'epic ${id} has ${openChildren} open child issue(s); close children first or use --force to override';
	});
}
