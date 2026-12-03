package beadshx.diagnostic;

import beadshx.diagnostic.DiagnosticCategory;
import beadshx.diagnostic.ExitObservation;
import beadshx.diagnostic.RouteId;

/** What the taxonomy promises for one code; see `diagnosticContract`. */
typedef DiagnosticContract = {
	final category:DiagnosticCategory;

	/** The upstream routes that the code's presentations use, in plan.json's terms. */
	final routes:Array<RouteId>;

	/** The upstream exit observation, and so the process exit status. */
	final exit:ExitObservation;

	/**
		Whether this build reports the failure today. A code that it does not
		report yet reserves the failure and exit status of an upstream command
		that the port has not reached, such as a write's stale guard.
	**/
	final emitted:Bool;
}

/**
	The stable internal code of an expected failure (BHX-M07-06).

	Why: the message alone cannot tell two failures apart that upstream prints
	alike, and its words change with the arguments. Tests, the compatibility
	plan and later logs need a name that does not change.
	What: a closed enum. `diagnosticCodeId` gives each code a stable id of the
	form `<category>.<name>`, and `diagnosticContract` its category, routes and
	exit status. compatibility/error-contracts/plan.json lists the same codes in
	this order (`diagnosticCodes`); test/diagnostics checks both.
	How: add a code here, in `diagnosticCodeId`, in `diagnosticContract` and in
	plan.json. Never reuse or rename an id: retire it instead.
**/
enum DiagnosticCode {
	/** Cobra and pflag refuse a flag, its value or the argument count before the pre-run. */
	UsageInvalidArguments;

	/** The command body refuses a flag value, such as a negative --max-rows or an unknown --sort. */
	UsageInvalidFlagValue;

	/** The command body refuses flags that it cannot combine. */
	UsageFlagConflict;

	/** The command body needs an argument or a flag that the invocation lacks. */
	UsageMissingArgument;

	/** Cobra finds no command with the name. */
	UsageUnknownCommand;

	/** A -C directory or --db path selects no usable workspace. */
	UsageInvalidSelection;

	/** `bd list --skip-labels` with a label filter: upstream's own text and exit status 2. */
	UsageListFlagConflict;

	/** A query expression does not parse or plan. */
	ValidationInvalidQuery;

	/** The store's validation refuses a value, such as an empty config key. */
	ValidationFailed;

	/** Reserved: `bd init --force` without the destroy token (exit status 12). */
	ValidationInitDestroyToken;

	/**
		Reserved: an identifier does not have the form that upstream accepts, such
		as an explicit issue ID without a hyphen, a prefix, a database or remote
		name, a commit hash or an external reference (beadshx.domain).
	**/
	ValidationInvalidIdentifier;

	/** Reserved: an explicit issue ID's prefix is neither the database's nor an allowed one, so it belongs to another workspace. */
	ValidationPrefixMismatch;

	/** Reserved: a new child would pass the hierarchy depth limit (upstream CheckHierarchyDepth). */
	ValidationHierarchyTooDeep;

	/**
		Reserved: an issue field has a value that upstream refuses, such as an
		empty title, a priority outside 0 to 4, an unknown status or type, a
		negative estimate, malformed metadata or an incoherent storage class
		(beadshx.domain.IssueFailure).
	**/
	ValidationInvalidIssueField;

	/** Reserved: a status.custom value that upstream ParseCustomStatusConfig refuses. */
	ValidationInvalidCustomStatuses;

	/** Reserved: an issue's text misses a required template section, or its close reason is empty or terse (bd lint, validation.on-close). */
	ValidationIssueContent;

	/** No workspace or database is found for the command. */
	NotFoundWorkspace;

	/** No issue matches the ID, or no current issue exists. */
	NotFoundIssue;

	/** No molecule or template matches the ID. */
	NotFoundMolecule;

	/** A partial issue ID matches more than one issue. */
	AmbiguityIssueId;

	/** A maintenance operation holds a workspace gate that the command needs. */
	ConflictWorkspaceGateBusy;

	/** metadata.json's project_id and the database's _project_id name different projects (upstream validateWorkspaceIdentity). */
	ConflictWorkspaceIdentityMismatch;

	/** Reserved: another actor holds the claim that `bd update --claim` asks for. */
	ConflictClaimHeld;

	/**
		Reserved: the issue's state refuses the operation: a template, a pinned or
		hooked issue, a closed issue, another actor's assignment or live claim, or
		an epic with open children (upstream internal/validation/issue.go).
	**/
	ConflictIssueState;

	/** Reserved: `bd sync` stops at a conflict (exit status 2). */
	ConflictSync;

	/** Reserved: `bd sync` ran out of retries (exit status 3). */
	ConflictSyncRetriesExhausted;

	/** Reserved: `bd sync` found its working set stuck dirty (exit status 4). */
	ConflictSyncDirtyStuck;

	/** Reserved: `bd init` found a remote that diverges from the local database (exit status 10). */
	ConflictInitRemoteDivergence;

	/** Reserved: `bd init` found a local database already (exit status 11). */
	ConflictInitLocalExists;

	/** Reserved: the database proxy child found its lock held (exit status 75, internal). */
	ConflictProxyChildLockHeld;

	/** Reserved: `bd update`'s revision guard saw another revision (exit status 13). */
	StaleRevisionUpdateGuard;

	/** The store does not open. */
	StorageOpenFailed;

	/** A store read, or the release of its session, fails. */
	StorageReadFailed;

	/** The workspace's metadata.json or config does not load. */
	StorageConfigUnreadable;

	/** Reserved: a Dolt server does not answer. Server opens report StorageOpenFailed today. */
	NetworkServerUnreachable;

	/** Reserved: the operator cancels an interactive prompt (exit status 130). */
	CancellationPrompt;

	/** Read-only mode refuses the operation, or cannot be guaranteed for the store. */
	PermissionReadOnly;

	/** The row cap refuses a result with more rows (exit status 2). */
	PermissionRowCap;

	/** The database schema is ahead of this binary: upstream's stale-binary block. */
	SchemaDatabaseAhead;

	/** Upstream's remote-migrate gate stops the open. */
	SchemaRemoteGateStopped;

	/** The schema check refuses the open with a plain open error. */
	SchemaOpenRefused;

	/** A legacy workspace needs an explicit migration before this version opens it. */
	SchemaLegacyUpgradeRequired;

	/** A JSON document does not encode. */
	InternalEncodeFailed;

	/** This build refuses a request that upstream serves ("... is not available yet ... in this build"). */
	UnavailableInBuild;

	/** A failure whose source still returns a bare message; see the follow-up of BHX-M07-06. */
	UnclassifiedUntypedMessage;
}

/** The stable id of `code`. */
function diagnosticCodeId(code:DiagnosticCode):String {
	return switch code {
		case UsageInvalidArguments: "usage.invalid-arguments";
		case UsageInvalidFlagValue: "usage.invalid-flag-value";
		case UsageFlagConflict: "usage.flag-conflict";
		case UsageMissingArgument: "usage.missing-argument";
		case UsageUnknownCommand: "usage.unknown-command";
		case UsageInvalidSelection: "usage.invalid-selection";
		case UsageListFlagConflict: "usage.list-flag-conflict";
		case ValidationInvalidQuery: "validation.invalid-query";
		case ValidationFailed: "validation.failed";
		case ValidationInitDestroyToken: "validation.init-destroy-token";
		case ValidationInvalidIdentifier: "validation.invalid-identifier";
		case ValidationPrefixMismatch: "validation.prefix-mismatch";
		case ValidationHierarchyTooDeep: "validation.hierarchy-too-deep";
		case ValidationInvalidIssueField: "validation.invalid-issue-field";
		case ValidationInvalidCustomStatuses: "validation.invalid-custom-statuses";
		case ValidationIssueContent: "validation.issue-content";
		case NotFoundWorkspace: "not-found.workspace";
		case NotFoundIssue: "not-found.issue";
		case NotFoundMolecule: "not-found.molecule";
		case AmbiguityIssueId: "ambiguity.issue-id";
		case ConflictWorkspaceGateBusy: "conflict.workspace-gate-busy";
		case ConflictWorkspaceIdentityMismatch: "conflict.workspace-identity-mismatch";
		case ConflictClaimHeld: "conflict.claim-held";
		case ConflictIssueState: "conflict.issue-state";
		case ConflictSync: "conflict.sync";
		case ConflictSyncRetriesExhausted: "conflict.sync-retries-exhausted";
		case ConflictSyncDirtyStuck: "conflict.sync-dirty-stuck";
		case ConflictInitRemoteDivergence: "conflict.init-remote-divergence";
		case ConflictInitLocalExists: "conflict.init-local-exists";
		case ConflictProxyChildLockHeld: "conflict.proxy-child-lock-held";
		case StaleRevisionUpdateGuard: "stale-revision.update-guard";
		case StorageOpenFailed: "storage.open-failed";
		case StorageReadFailed: "storage.read-failed";
		case StorageConfigUnreadable: "storage.config-unreadable";
		case NetworkServerUnreachable: "network.server-unreachable";
		case CancellationPrompt: "cancellation.prompt";
		case PermissionReadOnly: "permission.read-only";
		case PermissionRowCap: "permission.row-cap";
		case SchemaDatabaseAhead: "schema.database-ahead";
		case SchemaRemoteGateStopped: "schema.remote-gate-stopped";
		case SchemaOpenRefused: "schema.open-refused";
		case SchemaLegacyUpgradeRequired: "schema.legacy-upgrade-required";
		case InternalEncodeFailed: "internal.encode-failed";
		case UnavailableInBuild: "unavailable.in-build";
		case UnclassifiedUntypedMessage: "unclassified.untyped-message";
	};
}

/** The category, presentation routes, exit observation and status of `code`. */
function diagnosticContract(code:DiagnosticCode):DiagnosticContract {
	final textOrJson = [StderrTextRoute, JsonRespectingStdoutRoute];
	return switch code {
		case UsageInvalidArguments: contract(Usage, textOrJson, GeneralFailure);
		case UsageInvalidFlagValue: contract(Usage, textOrJson, GeneralFailure);
		case UsageFlagConflict: contract(Usage, textOrJson, GeneralFailure);
		case UsageMissingArgument: contract(Usage, textOrJson, GeneralFailure);
		case UsageUnknownCommand: contract(Usage, [StderrTextRoute], GeneralFailure);
		case UsageInvalidSelection: contract(Usage, [StderrTextRoute], GeneralFailure);
		case UsageListFlagConflict: contract(Usage, [CommandOwnedRoute], ListFlagConflict);
		case ValidationInvalidQuery: contract(Validation, textOrJson, GeneralFailure);
		case ValidationFailed: contract(Validation, textOrJson, GeneralFailure);
		case ValidationInitDestroyToken: reserved(Validation, [CommandOwnedRoute], InitDestroyTokenMissing);
		case ValidationInvalidIdentifier: reserved(Validation, textOrJson, GeneralFailure);
		case ValidationPrefixMismatch: reserved(Validation, textOrJson, GeneralFailure);
		case ValidationHierarchyTooDeep: reserved(Validation, [StderrTextRoute], GeneralFailure);
		case ValidationInvalidIssueField: reserved(Validation, textOrJson, GeneralFailure);
		case ValidationInvalidCustomStatuses: reserved(Validation, [StderrTextRoute], GeneralFailure);
		case ValidationIssueContent: reserved(Validation, [StderrTextRoute], GeneralFailure);
		case NotFoundWorkspace: contract(NotFound, [StderrTextRoute], GeneralFailure);
		case NotFoundIssue: contract(NotFound, textOrJson, GeneralFailure);
		case NotFoundMolecule: contract(NotFound, [JsonRespectingStdoutRoute], GeneralFailure);
		case AmbiguityIssueId: contract(Ambiguity, textOrJson, GeneralFailure);
		case ConflictWorkspaceGateBusy: contract(Conflict, [JsonRespectingStdoutRoute], GeneralFailure);
		case ConflictWorkspaceIdentityMismatch: contract(Conflict, [CommandOwnedRoute], GeneralFailure);
		case ConflictClaimHeld: reserved(Conflict, [CommandOwnedRoute], GeneralFailure);
		case ConflictIssueState: reserved(Conflict, [StderrTextRoute, JsonRespectingStdoutRoute, CommandOwnedRoute], GeneralFailure);
		case ConflictSync: reserved(Conflict, [CommandOwnedRoute], SyncConflict);
		case ConflictSyncRetriesExhausted: reserved(Conflict, [CommandOwnedRoute], SyncRetriesExhausted);
		case ConflictSyncDirtyStuck: reserved(Conflict, [CommandOwnedRoute], SyncDirtyStuck);
		case ConflictInitRemoteDivergence: reserved(Conflict, [CommandOwnedRoute], InitRemoteDivergence);
		case ConflictInitLocalExists: reserved(Conflict, [CommandOwnedRoute], InitLocalExists);
		case ConflictProxyChildLockHeld: reserved(Conflict, [SilentExitRoute], ProxyChildLockHeld);
		case StaleRevisionUpdateGuard: reserved(StaleRevision, [CommandOwnedRoute], UpdateStaleGuard);
		case StorageOpenFailed: contract(Storage, [StderrTextRoute], GeneralFailure);
		case StorageReadFailed: contract(Storage, textOrJson, GeneralFailure);
		case StorageConfigUnreadable: contract(Storage, [StderrTextRoute], GeneralFailure);
		case NetworkServerUnreachable: reserved(Network, [StderrTextRoute], GeneralFailure);
		case CancellationPrompt: reserved(Cancellation, [CommandOwnedRoute], PromptCanceled);
		case PermissionReadOnly: contract(Permission, textOrJson, GeneralFailure);
		case PermissionRowCap: contract(Permission, [StderrTextRoute], RowCapRefusal);
		case SchemaDatabaseAhead: contract(Schema, [CommandOwnedRoute, StructuredStderrRoute], GeneralFailure);
		case SchemaRemoteGateStopped: contract(Schema, [CommandOwnedRoute, StructuredStderrRoute], GeneralFailure);
		case SchemaOpenRefused: contract(Schema, [StderrTextRoute], GeneralFailure);
		case SchemaLegacyUpgradeRequired: contract(Schema, [StderrTextRoute], GeneralFailure);
		case InternalEncodeFailed: contract(Internal, [StderrTextRoute], GeneralFailure);
		case UnavailableInBuild: contract(Unavailable, textOrJson, GeneralFailure);
		case UnclassifiedUntypedMessage: contract(Unclassified, textOrJson, GeneralFailure);
	};
}

private function contract(category:DiagnosticCategory, routes:Array<RouteId>, exit:ExitObservation):DiagnosticContract {
	return {
		category: category,
		routes: routes,
		exit: exit,
		emitted: true
	};
}

private function reserved(category:DiagnosticCategory, routes:Array<RouteId>, exit:ExitObservation):DiagnosticContract {
	return {
		category: category,
		routes: routes,
		exit: exit,
		emitted: false
	};
}
