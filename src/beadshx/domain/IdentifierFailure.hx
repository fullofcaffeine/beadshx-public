package beadshx.domain;

import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.DiagnosticCode;

/**
	The result of parsing one identifier: the value, or the typed reason why
	upstream refuses the input.
**/
enum IdentifierParse<T> {
	/** The input is valid. The value keeps the input's exact bytes. */
	Parsed(value:T);

	/** The input is not valid; `failure` says why. */
	Rejected(failure:IdentifierFailure);
}

/**
	Why upstream refuses an identifier, or a lookup by one (BHX-M07-01).

	Why: each identifier was a plain string, so a refused form had only a
	message, and nothing could tell two refusals apart that print alike.
	What: one case for each form that upstream v1.2.1 refuses. Each case keeps
	the input that it refuses, as typed. `identifierFailureCode` gives its
	diagnostic code and `identifierFailureCause` upstream's words.
	How: a command wraps the code and the cause in the Diagnostic of its own
	upstream route, for example with `handleErrorRespectJson(code, cause)`.
	The parser does not choose the route, because upstream reports the same
	refusal on different routes in different commands.
**/
enum IdentifierFailure {
	/** An explicit issue ID without a hyphen (upstream ValidateIDFormat, internal/validation/bead.go:59-76). */
	IssueIdWithoutHyphen(id:String);

	/** No issue matches a partial issue ID (upstream ResolvePartialID, internal/utils/id_parser.go:127-129 and :214-216). */
	IssueNotFound(input:String);

	/**
		A partial issue ID matches more than one issue (upstream ResolvePartialID,
		internal/utils/id_parser.go:218-225). `matches` are the full IDs, sorted
		by their bytes.
	**/
	IssueIdAmbiguous(input:String, matches:Array<String>);

	/** A new issue prefix that is empty after its final hyphens go (upstream validatePrefix, cmd/bd/rename_prefix.go:223-228). */
	PrefixEmpty(prefix:String);

	/**
		A new issue prefix that does not start with a lowercase letter or has a
		character other than a lowercase letter, a digit or a hyphen (upstream
		validatePrefix, cmd/bd/rename_prefix.go:230-233). `trimmed` is the
		prefix without its final hyphens, as upstream's message shows it.
	**/
	PrefixMalformed(prefix:String, trimmed:String);

	/**
		An explicit issue ID whose prefix is neither the database prefix nor an
		allowed prefix: it belongs to another workspace (upstream
		ValidateIDPrefixAllowed, internal/validation/bead.go:139-168).
		`databasePrefix` is without its final hyphen; `allowedPrefixes` is the
		allowed_prefixes value as configured.
	**/
	PrefixMismatch(id:String, databasePrefix:String, allowedPrefixes:String);

	/** A child of `parentId` would pass the hierarchy depth limit (upstream CheckHierarchyDepth, internal/types/id_generator.go:110-127). */
	HierarchyTooDeep(parentId:String, maxDepth:Int);

	/**
		metadata.json's project ID and the database's `_project_id` name two
		workspaces (upstream validateWorkspaceIdentity, cmd/bd/main.go:2090-2135).
		Upstream presents it with its own block: UpstreamDiagnostics.workspaceIdentityMismatch.
	**/
	WorkspaceIdentityMismatch(configured:String, stored:String);

	/**
		A commit hash that is shorter than 32 characters but has only base32
		characters: an abbreviation, as `bd history` shows one. Upstream's
		doltCommitHashRE refuses it (internal/storage/issueops/blocked_merge.go:12-15).
	**/
	RevisionTruncated(revision:String);

	/** Any other value that is not a Dolt commit hash (internal/storage/issueops/blocked_merge.go:12-15). */
	RevisionMalformed(revision:String);

	/** An empty server database name (upstream ValidateDatabaseName, internal/storage/dolt/history.go:29-33). */
	DatabaseNameEmpty;

	/** A server database name of more than 64 bytes (internal/storage/dolt/history.go:34-36). */
	DatabaseNameTooLong(name:String);

	/** A server database name that is not `^[a-zA-Z_][a-zA-Z0-9_\-]*$` (internal/storage/dolt/history.go:18-19 and :37-39). */
	DatabaseNameMalformed(name:String);

	/** An embedded database name of more than 64 bytes (upstream db.ValidateIdentifier, internal/storage/domain/db/ddl.go:15-18). */
	EmbeddedDatabaseNameTooLong(name:String);

	/** An embedded database name that is not `^[a-zA-Z_][a-zA-Z0-9_]*$` (internal/storage/domain/db/ddl.go:9 and :19-21). */
	EmbeddedDatabaseNameMalformed(name:String);

	/** An empty remote name (upstream ValidateRemoteName, internal/remotecache/url.go:192-195). */
	RemoteNameEmpty;

	/** A remote name of more than 64 bytes (internal/remotecache/url.go:196-198). */
	RemoteNameTooLong(name:String);

	/** A remote name that starts with a hyphen (internal/remotecache/url.go:199-201). */
	RemoteNameStartsWithDash(name:String);

	/** A remote name that is not `^[a-zA-Z][a-zA-Z0-9_-]*$` (internal/remotecache/url.go:54-57 and :202-204). */
	RemoteNameMalformed(name:String);

	/** A dependency target that does not start with `external:` where one must (upstream validateExternalRef, cmd/bd/dep.go:1360-1362). */
	ExternalReferenceWithoutScheme(reference:String);

	/** An external reference without the second colon (cmd/bd/dep.go:1364-1367). */
	ExternalReferenceMalformed(reference:String);

	/** An external reference with an empty project (cmd/bd/dep.go:1372-1374). */
	ExternalReferenceWithoutProject(reference:String);

	/** An external reference with an empty capability (cmd/bd/dep.go:1375-1377). */
	ExternalReferenceWithoutCapability(reference:String);
}

/**
	The stable diagnostic code of `failure`. The reserved validation codes say
	that no command reports the failure yet; the typed application ports of
	BHX-M07-08 adopt them.
**/
function identifierFailureCode(failure:IdentifierFailure):DiagnosticCode {
	return switch failure {
		case IssueNotFound(_): NotFoundIssue;
		case IssueIdAmbiguous(_, _): AmbiguityIssueId;
		case PrefixMismatch(_, _, _): ValidationPrefixMismatch;
		case HierarchyTooDeep(_, _): ValidationHierarchyTooDeep;
		case WorkspaceIdentityMismatch(_, _): ConflictWorkspaceIdentityMismatch;
		case IssueIdWithoutHyphen(_) | PrefixEmpty(_) | PrefixMalformed(_, _) | RevisionTruncated(_) | RevisionMalformed(_) | DatabaseNameEmpty |
			DatabaseNameTooLong(_) | DatabaseNameMalformed(_) | EmbeddedDatabaseNameTooLong(_) | EmbeddedDatabaseNameMalformed(_) | RemoteNameEmpty |
			RemoteNameTooLong(_) | RemoteNameStartsWithDash(_) | RemoteNameMalformed(_) | ExternalReferenceWithoutScheme(_) | ExternalReferenceMalformed(_) |
			ExternalReferenceWithoutProject(_) | ExternalReferenceWithoutCapability(_):
			ValidationInvalidIdentifier;
	};
}

/**
	Upstream's words for `failure`, byte for byte. `quote` is Go's
	strconv.Quote, which upstream's `%q` applies (the same parameter as
	ListFormatView's), so that this module stays free of native code.

	A commit hash has no message of its own upstream: its one refusal of a
	value that is not a hash says `invalid from-commit %q`, after the context
	`recompute is_blocked after merge: ` (internal/storage/issueops/blocked_merge.go:121-123),
	so a caller wraps the cause in its own context.
**/
function identifierFailureCause(failure:IdentifierFailure, quote:String->String):DiagnosticCause {
	return CauseMessage(switch failure {
		case IssueIdWithoutHyphen(id):
			'invalid ID format \'${id}\' (expected format: prefix-hash or prefix-hash.number, e.g., \'bd-a3f8e9\' or \'bd-a3f8e9.1\')';
		case IssueNotFound(input):
			'no issue found matching ${quote(input)}';
		case IssueIdAmbiguous(input, matches):
			'ambiguous issue ID: ${quote(input)} matches ${matches.length} issues: [${matches.join(" ")}]\nUse more characters to disambiguate';
		case PrefixEmpty(_):
			"prefix cannot be empty";
		case PrefixMalformed(_, trimmed):
			'prefix must start with a lowercase letter and contain only lowercase letters, numbers, and hyphens: ${trimmed}';
		case PrefixMismatch(id, databasePrefix, allowedPrefixes) if (allowedPrefixes != ""):
			'prefix mismatch: database uses \'${databasePrefix}-\' (allowed: ${allowedPrefixes}) but ID \'${id}\' doesn\'t match any allowed prefix (use --force to override)';
		case PrefixMismatch(id, databasePrefix, _):
			'prefix mismatch: database uses \'${databasePrefix}-\' but ID \'${id}\' doesn\'t match (use --force to override)';
		case HierarchyTooDeep(parentId, maxDepth):
			'maximum hierarchy depth (${maxDepth}) exceeded for parent ${parentId}';
		case WorkspaceIdentityMismatch(_, _):
			"workspace identity mismatch detected";
		case RevisionTruncated(revision) | RevisionMalformed(revision):
			'invalid from-commit ${quote(revision)}';
		case DatabaseNameEmpty:
			"database name cannot be empty";
		case DatabaseNameTooLong(_):
			"database name too long";
		case DatabaseNameMalformed(name):
			'invalid database name: ${name}';
		case EmbeddedDatabaseNameTooLong(name):
			'identifier too long: ${quote(name)} (max 64 chars)';
		case EmbeddedDatabaseNameMalformed(name):
			'invalid identifier: ${quote(name)}';
		case RemoteNameEmpty:
			"remote name cannot be empty";
		case RemoteNameTooLong(_):
			"remote name too long (max 64 characters)";
		case RemoteNameStartsWithDash(_):
			"remote name must not start with a dash";
		case RemoteNameMalformed(_):
			"remote name must start with a letter and contain only alphanumeric characters, hyphens, and underscores";
		case ExternalReferenceWithoutScheme(_):
			"external reference must start with 'external:'";
		case ExternalReferenceMalformed(reference):
			'invalid external reference format: expected \'external:<project>:<capability>\', got \'${reference}\'';
		case ExternalReferenceWithoutProject(_):
			"external reference missing project name";
		case ExternalReferenceWithoutCapability(_):
			"external reference missing capability name";
	});
}
