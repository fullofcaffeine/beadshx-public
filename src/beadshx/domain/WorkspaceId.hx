package beadshx.domain;

import beadshx.domain.IdentifierFailure;

/**
	The identity of one workspace's project: metadata.json's `project_id` and
	the database's `_project_id`.

	Why: the two values must name the same project, or the command would read
	or write another project's database. What: the exact bytes of one project
	ID. Upstream makes a UUID v4 (configfile.GenerateProjectID,
	internal/configfile/configfile.go:648-659), or a `<nanoseconds>-<pid>`
	fallback, but it never checks the form of a value that it reads, so any
	value is kept as it is. How: `parse` gives none for an empty value, which
	upstream reads as "no identity yet"; `verifyWorkspaceIdentity` compares two.
**/
abstract WorkspaceId(String) {
	private inline function new(value:String) {
		this = value;
	}

	/** The project ID, or null for an empty value: a pre-identity workspace or a new database (cmd/bd/main.go:2109-2117). */
	public static function parse(raw:String):Null<WorkspaceId> {
		return raw == "" ? null : new WorkspaceId(raw);
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream validateWorkspaceIdentity's comparison (cmd/bd/main.go:2090-2135):
	when metadata.json's project ID and the database's `_project_id` are both
	present and their bytes differ, they name two workspaces. Application's
	workspaceIdentityRefusal decides when a command makes the comparison.
**/
function verifyWorkspaceIdentity(configured:Null<WorkspaceId>, stored:Null<WorkspaceId>):Null<IdentifierFailure> {
	if (configured == null || stored == null || configured.toString() == stored.toString())
		return null;
	return WorkspaceIdentityMismatch(configured.toString(), stored.toString());
}
