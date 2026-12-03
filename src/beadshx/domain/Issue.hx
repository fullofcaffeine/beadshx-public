package beadshx.domain;

import beadshx.domain.IssueActor.checkFieldLength;
import beadshx.domain.IssuePersistence.checkPersistence;

/**
	The fields of an issue that upstream's issue check reads
	(Issue.ValidateWithCustom, internal/types/types.go:375-435). `Issue` has
	them all, so it passes wherever these fields are asked for.
**/
typedef IssueCoreFields = {
	final title:IssueTitle;
	final priority:IssuePriority;
	final status:IssueStatus;
	final issueType:IssueType;
	final estimatedMinutes:Null<EstimatedMinutes>;
	final closedAt:Null<IssueTime>;
	final metadata:IssueMetadata;
	final persistence:IssuePersistence;
	final assignee:IssueActor;
	final owner:IssueActor;
}

/**
	One issue, as upstream's Issue struct holds it (internal/types/types.go:17-190).

	Why: BeadsHX read an issue as rows of strings and JSON text
	(beadshx.store.IssueRecord, IssueLongFields, SqlIssueFields), so nothing
	said which value was a status, a type or a timestamp, and nothing could
	check a whole issue as upstream does. What: one typed value per field
	that upstream serializes or checks, grouped as upstream groups them. Every
	state that upstream stores is one value of the record: a closed issue, a
	custom status and type, a wisp, a no-history issue, a pinned issue, a
	template, a molecule with its bonds, a gate and an event. The record can
	also hold a stored state that upstream's check refuses, as upstream's
	struct can; `checkIssue` says which.
	How: the stores and codecs build the record with each type's `ofStored`;
	callers check new values with each type's `parse` and the whole issue with
	`checkIssue` or `checkImportedIssue`.

	Not here, by design: labels, dependencies and comments (BHX-M07-03 and
	BHX-M07-04), the `is_blocked` readiness projection (BHX-M07-03), the
	row_lock revision token (BHX-M07-08), and the fields that upstream never
	serializes (ContentHash, SourceRepo, IDPrefix, PrefixOverride,
	WispPlaneOverride, IsLitePartial).
**/
typedef Issue = {
	> IssueCoreFields,
	final id:IssueId;

	// Issue content. The text fields have no upstream bound; IssueTemplate checks their sections.
	final description:String;
	final design:String;
	final acceptanceCriteria:String;
	final notes:String;
	final specId:String;

	// Assignment: assignee, owner and estimatedMinutes are core fields.
	// Timestamps: closedAt is a core field.
	final createdAt:IssueTime;
	final createdBy:String;
	final updatedAt:IssueTime;

	/** When the issue moved to in_progress. */
	final startedAt:Null<IssueTime>;

	final closeReason:String;
	final closedBySession:String;

	// Leasing: from the node-local leases table; no lease is no value.
	final leaseExpiresAt:Null<IssueTime>;
	final heartbeatAt:Null<IssueTime>;
	final leaseGrantedNode:String;

	// Time-based scheduling.
	final dueAt:Null<IssueTime>;

	/** Hidden from `bd ready` until this time. */
	final deferUntil:Null<IssueTime>;

	// External integration. A NULL external_ref is no value; an empty one is present.
	final externalRef:Null<String>;
	final sourceSystem:String;

	// Compaction. A NULL compacted_at_commit is no value; an empty one is present.
	final compactionLevel:Int;
	final compactedAt:Null<IssueTime>;
	final compactedAtCommit:Null<String>;
	final originalSize:Int;

	// Messaging. Ephemeral and no_history are in the core persistence field.
	final sender:String;
	final wispType:WispType;

	// Context markers.

	/** A persistent context marker, not a work item; NotPinned also honors the pinned status. */
	final pinned:Bool;

	/** A read-only template molecule. */
	final isTemplate:Bool;

	// Bonding: the constituent protos of a compound molecule.
	final bondedFrom:Array<BondReference>;

	// Gate fields: the condition type (such as gh:run, timer, human, mail), its identifier, the timeout and the addresses to notify.
	final awaitType:String;
	final awaitId:String;
	final timeout:GateTimeout;
	final waiters:Array<String>;

	// Source tracing: where a formula step that made the issue was defined.
	final sourceFormula:String;
	final sourceLocation:String;

	// Molecule and work type.
	final molType:MoleculeType;
	final workType:WorkType;

	// Event fields: a namespaced event kind, the actor and target URIs, and an event-specific payload.
	final eventKind:String;
	final actor:String;
	final target:String;
	final payload:String;
}

/**
	Upstream Issue.ValidateWithCustom (internal/types/types.go:375-435): null
	when the issue passes, else the first refusal in upstream's order: title,
	priority, status, type, estimate, the closed_at rule, metadata, the
	persistence checks, then the assignee and owner bounds.

	The closed_at rule names the `closed` status only: a custom status in the
	done category has no closed_at. `customTypes` is the effective
	types.custom list; `event` is valid without it.
**/
function checkIssue(issue:IssueCoreFields, customStatuses:Array<CustomStatus>, customTypes:Array<String>):Null<IssueFailure> {
	final common = checkTitleToStatus(issue, customStatuses);
	if (common != null)
		return common;
	switch IssueType.parse(issue.issueType.toString(), customTypes) {
		case Invalid(failure):
			return failure;
		case Valid(_):
	}
	final lifecycle = checkEstimateToMetadata(issue);
	if (lifecycle != null)
		return lifecycle;
	final persistence = checkPersistence(issue.persistence);
	if (persistence != null)
		return persistence;
	return checkAssignment(issue);
}

/**
	Upstream Issue.ValidateForImport (internal/types/types.go:437-484), the
	federation trust model: the same checks as `checkIssue`, except that any
	type is trusted, the empty type included (SetDefaults makes it `task`),
	and the persistence checks do not run.
**/
function checkImportedIssue(issue:IssueCoreFields, customStatuses:Array<CustomStatus>):Null<IssueFailure> {
	final common = checkTitleToStatus(issue, customStatuses);
	if (common != null)
		return common;
	final lifecycle = checkEstimateToMetadata(issue);
	if (lifecycle != null)
		return lifecycle;
	return checkAssignment(issue);
}

private function checkTitleToStatus(issue:IssueCoreFields, customStatuses:Array<CustomStatus>):Null<IssueFailure> {
	switch IssueTitle.parse(issue.title.toString()) {
		case Invalid(failure):
			return failure;
		case Valid(_):
	}
	if (!issue.priority.isInRange())
		return PriorityOutOfRange(haxe.Int64.ofInt(issue.priority.toInt()));
	return issue.status.isValidWith(customStatuses) ? null : StatusInvalid(issue.status.toString());
}

private function checkEstimateToMetadata(issue:IssueCoreFields):Null<IssueFailure> {
	if (issue.estimatedMinutes != null && !issue.estimatedMinutes.isValid())
		return EstimateNegative;
	final closed = issue.status.toString() == "closed";
	if (closed && issue.closedAt == null)
		return ClosedWithoutClosedAt;
	if (!closed && issue.closedAt != null)
		return ClosedAtWithoutClosed;
	if (!issue.metadata.isAbsent() && !issue.metadata.isValidJson())
		return MetadataMalformed;
	return null;
}

private function checkAssignment(issue:IssueCoreFields):Null<IssueFailure> {
	final assignee = checkFieldLength("assignee", issue.assignee.toString());
	return assignee != null ? assignee : checkFieldLength("owner", issue.owner.toString());
}
