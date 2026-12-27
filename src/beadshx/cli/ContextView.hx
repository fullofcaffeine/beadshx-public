package beadshx.cli;

import beadshx.cli.CatalogViews.CatalogField;
import beadshx.cli.CatalogViews.CatalogJson;
import beadshx.cli.CatalogViews.field;
import beadshx.cli.CatalogViews.orderFields;
import beadshx.cli.CatalogViews.renderCatalogJson;

/** Effective backend identity and repository context snapshot (`ContextInfo`, `cmd/bd/context_cmd.go:15-33`). */
typedef ContextInfoData = {
	final beadsDir:String;
	final repoRoot:String;
	final cwdRepoRoot:String;
	final isRedirected:Bool;
	final isWorktree:Bool;
	final backend:String;
	final doltMode:String;
	final serverHost:String;
	final serverPort:Int;
	final proxiedDir:String;
	final database:String;
	final dataDir:String;
	final projectId:String;
	final syncRemote:String;
	final syncGitRemote:String;
	final role:String;
	final bdVersion:String;
}

/** Backend-identity slice computed by `applyContextBackendIdentity` (`domain.SetBackendIdentity`). */
typedef ContextBackendIdentity = {
	final backend:String;
	final doltMode:String;
	final database:String;
}

/**
	Applies upstream's `domain.ContextInfo.SetBackendIdentity` rule
	(`internal/storage/domain/context.go:137-143`).

	Only Dolt workspaces report `dolt_mode` and `database`; non-Dolt backends
	report empty strings for both so they are never mislabeled as embedded Dolt.

	@param backend Resolved backend name (`"dolt"`, `"postgres"`, `"mysql"`, `"sqlite"`, or registered backend name).
	@param doltMode Resolved Dolt mode (`"embedded"`, `"server"`, `"proxied-server"`).
	@param database Resolved Dolt database name.
	@return Normalized backend identity triple.
**/
function applyContextBackendIdentity(backend:String, doltMode:String, database:String):ContextBackendIdentity {
	if (backend == "dolt")
		return {backend: backend, doltMode: doltMode, database: database};
	return {backend: backend, doltMode: "", database: ""};
}

/**
	Renders `bd context` human-readable output (`printContextText`,
	`cmd/bd/context_cmd.go:157-210`).

	@param info Effective context snapshot.
	@return Human-readable text ending with `\n`.
**/
function renderContextHuman(info:ContextInfoData):String {
	final sb = new StringBuf();
	sb.add('bd version:     ${info.bdVersion}\n\n');

	sb.add("Repository:\n");
	sb.add('  beads dir:    ${info.beadsDir}\n');
	sb.add('  repo root:    ${info.repoRoot}\n');
	if (info.cwdRepoRoot != "" && info.cwdRepoRoot != info.repoRoot)
		sb.add('  cwd repo:     ${info.cwdRepoRoot}\n');
	if (info.isRedirected)
		sb.add("  redirected:   yes\n");
	if (info.isWorktree)
		sb.add("  worktree:     yes\n");
	if (info.role != "")
		sb.add('  role:         ${info.role}\n');
	sb.add("\n");

	sb.add("Backend:\n");
	sb.add('  type:         ${info.backend}\n');
	if (info.doltMode != "")
		sb.add('  mode:         ${info.doltMode}\n');
	if (info.database != "")
		sb.add('  database:     ${info.database}\n');
	if (info.serverHost != "")
		sb.add('  server:       ${info.serverHost}:${info.serverPort}\n');
	if (info.proxiedDir != "")
		sb.add('  proxied dir:  ${info.proxiedDir}\n');
	if (info.dataDir != "")
		sb.add('  data dir:     ${info.dataDir}\n');
	if (info.projectId != "")
		sb.add('  project id:   ${info.projectId}\n');

	if (info.syncRemote != "") {
		sb.add("\nSync:\n");
		sb.add('  remote:       ${info.syncRemote}\n');
	}
	return sb.toString();
}

/**
	Renders `bd context --json` output matching upstream `outputJSON(info)`
	(`cmd/bd/context_cmd.go:15-33, 114-116`, `cmd/bd/output.go:27-99`).

	When `structOrder` is `false` (default legacy `--json`), keys are sorted
	alphabetically and `"schema_version": 1` is included in sorted order. When
	`structOrder` is `true` (`BD_JSON_ENVELOPE=1`), struct declaration order is
	preserved with `"schema_version": 1` appended last so `Application.writeJsonStdout`
	strips it cleanly when wrapping in `{"data": ..., "schema_version": 1}`.

	@param info Effective context snapshot.
	@param structOrder `true` when `BD_JSON_ENVELOPE=1`, `false` otherwise.
	@return Pretty-printed JSON ending with `\n`.
**/
function renderContextJson(info:ContextInfoData, structOrder:Bool):String {
	final fields = new Array<CatalogField>();
	fields.push(field("beads_dir", JsonText(info.beadsDir)));
	fields.push(field("repo_root", JsonText(info.repoRoot)));
	if (info.cwdRepoRoot != "")
		fields.push(field("cwd_repo_root", JsonText(info.cwdRepoRoot)));
	fields.push(field("is_redirected", JsonNumber(info.isRedirected ? "true" : "false")));
	fields.push(field("is_worktree", JsonNumber(info.isWorktree ? "true" : "false")));
	fields.push(field("backend", JsonText(info.backend)));
	fields.push(field("dolt_mode", JsonText(info.doltMode)));
	if (info.serverHost != "")
		fields.push(field("server_host", JsonText(info.serverHost)));
	if (info.serverPort != 0)
		fields.push(field("server_port", JsonNumber(Std.string(info.serverPort))));
	if (info.proxiedDir != "")
		fields.push(field("proxied_dir", JsonText(info.proxiedDir)));
	fields.push(field("database", JsonText(info.database)));
	if (info.dataDir != "")
		fields.push(field("data_dir", JsonText(info.dataDir)));
	if (info.projectId != "")
		fields.push(field("project_id", JsonText(info.projectId)));
	if (info.syncRemote != "")
		fields.push(field("sync_remote", JsonText(info.syncRemote)));
	if (info.syncGitRemote != "")
		fields.push(field("sync_git_remote", JsonText(info.syncGitRemote)));
	if (info.role != "")
		fields.push(field("role", JsonText(info.role)));
	fields.push(field("bd_version", JsonText(info.bdVersion)));

	if (structOrder) {
		fields.push(field("schema_version", JsonNumber("1")));
		return renderCatalogJson(JsonObject(fields));
	}
	fields.push(field("schema_version", JsonNumber("1")));
	return renderCatalogJson(JsonObject(orderFields(fields, false)));
}

/**
	Renders the JSON error object written to stdout when `bd context --json` fails
	to resolve repo context (`cmd/bd/context_cmd.go:80-85`).

	@param message Full error message (e.g. `"cannot resolve repo context: ..."`).
	@return Pretty-printed JSON object with `error` and `schema_version: 1`, ending with `\n`.
**/
function renderContextErrorJson(message:String):String {
	return renderCatalogJson(JsonObject([field("error", JsonText(message)), field("schema_version", JsonNumber("1"))]));
}

/**
	Renders the `bd context --help` page, matching `bd-upstream context --help`
	byte-for-byte (`cmd/bd/context_cmd.go:35-48`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function contextHelp(globalFlags:String):String {
	return [
		"Show the effective backend identity information including repository paths,",
		"backend configuration, and sync settings.",
		"",
		"This command reads directly from config files and does not require the",
		"database to be open, making it useful for diagnostics in degraded states.",
		"",
		"Examples:",
		"  bd context           # Show context information",
		"  bd context --json    # Output in JSON format",
		"",
		"",
		"Usage:",
		"  bd context [flags]",
		"",
		"Flags:",
		"  -h, --help   help for context",
		""
	].join("\n") + "\n" + globalFlags;
}
