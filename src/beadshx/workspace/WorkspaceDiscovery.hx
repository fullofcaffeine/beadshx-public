package beadshx.workspace;

import beadshx.diagnostic.Diagnostic;

/** Workspace discovery is explicit and distinguishes absence from a valid path. */
enum WorkspaceDiscovery {
	Found(location:WorkspaceLocation);
	NotFound;

	/** A -C directory or --db path that selects no workspace, as the command reports it. */
	InvalidSelection(diagnostic:Diagnostic);
}
