package beadshx.diagnostic;

import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.commandOwnedError;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;

/*
	Diagnostics whose upstream text is fixed apart from a few values, built in
	one place so that the contract test pins their bytes.
 */
/** Cobra's error for a command that it does not know, with its hint on a second line. */
function unknownCommand(name:String):Diagnostic {
	return handleError(UsageUnknownCommand, CauseMessage('unknown command "${name}" for "bd"'), "Run 'bd --help' for usage.\n");
}

/**
	Upstream's row-cap refusal (cmd/bd/max_rows.go): the count, the cap and
	where the cap came from, BEADS_MAX_ROWS when `source` is empty, then how
	to refine the query; exit status 2.
**/
function rowCapExceeded(found:Int, source:String, cap:Int):Diagnostic {
	final attributedSource = source == "" ? "BEADS_MAX_ROWS" : source;
	return handleError(PermissionRowCap, CauseMessage('too many rows: ${found} found, ${attributedSource}=${cap} exceeded.'),
		"       Refine the query (add filters, set --limit), or raise the cap with\n" + "       --max-rows N or BEADS_MAX_ROWS=N.\n");
}

/** Upstream's pre-run when it finds no database, with `hint` (workspaceDiagHint) and the BEADS_DIR advice. */
function databaseNotFound(hint:String):Diagnostic {
	return handleError(NotFoundWorkspace, CauseMessage("no beads database found"),
		'Hint: ${hint}\n' + "      or set BEADS_DIR to point to your .beads directory\n");
}

/**
	Upstream gatherListInput's refusal of --skip-labels with a label filter
	(cmd/bd/list_input.go): its own lowercase text on stderr in every mode and
	exit status 2. `conflicts` are the conflicting flags as typed.
**/
function listSkipLabelsConflict(conflicts:Array<String>):Diagnostic {
	final text = "error: --skip-labels cannot be combined with --label,\n"
		+ "       --label-any, --label-pattern, --label-regex,\n"
		+ "       --exclude-label, or --no-labels (the filter).\n"
		+ '       (got: --skip-labels ${conflicts.join(" ")})\n'
		+ "reason: --skip-labels suppresses the labels JOIN that those\n"
		+ "        filters depend on.\n\n"
		+ "To filter by labels: drop --skip-labels.\n"
		+ "To get a label-free result fast: drop --label flags.\n";
	return commandOwnedError(UsageListFlagConflict, CauseMessage('--skip-labels cannot be combined with ${conflicts.join(" ")}'), text);
}

/**
	Upstream CheckReadonly's refusal of `operation` in read-only mode: as
	stderr text in every mode where upstream checks before its JSON handling
	(`plain`), else respecting --json.
**/
function readOnlyRefusal(operation:String, plain:Bool):Diagnostic {
	final cause = CauseMessage('operation \'${operation}\' is not allowed in read-only mode');
	return plain ? handleError(PermissionReadOnly, cause) : handleErrorRespectJson(PermissionReadOnly, cause);
}

/**
	Upstream validateWorkspaceIdentity's stop (cmd/bd/main.go:2116-2132): the
	project ID of metadata.json, `configProjectId`, and the database's
	`_project_id`, `databaseProjectId`, differ. Upstream prints this text on
	stderr in every output mode, then exits 1 through SilentExit.
**/
function workspaceIdentityMismatch(configProjectId:String, databaseProjectId:String):Diagnostic {
	final text = "Error: workspace identity mismatch detected\n\n"
		+ '  metadata.json project_id: ${configProjectId}\n'
		+ '  database _project_id:     ${databaseProjectId}\n\n'
		+ "This means the CLI config and database belong to different projects.\n"
		+ "Possible causes:\n"
		+ "  • BEADS_DIR points to a different project's .beads/\n"
		+ "  • Dolt server endpoint changed and now serves a different database\n"
		+ "  • metadata.json was copied from another project\n\n"
		+ "Recovery: run 'bd doctor --fix' or 'bd bootstrap' to reconcile workspace metadata "
		+ "with the authoritative database when shared-server metadata drifted.\n"
		+ "To diagnose: bd context --json\n"
		+ "To override: set BEADS_SKIP_IDENTITY_CHECK=1\n";
	return commandOwnedError(ConflictWorkspaceIdentityMismatch, CauseMessage("workspace identity mismatch detected"), text);
}
