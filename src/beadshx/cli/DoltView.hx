package beadshx.cli;

import beadshx.remote.DoltRemoteRules.AdoptOptIn;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import haxe.Json;

/**
	Inputs for rendering `bd dolt show` human and JSON output (`cmd/bd/dolt.go:1904-2003`).
**/
typedef DoltShowViewInput = {
	final backend:String;
	final database:String;
	final embedded:Bool;
	final dataDir:String;
	final host:String;
	final port:Int;
	final user:String;
	final tls:Bool;
	final sharedServer:Bool;
	final sharedServerDir:String;
	final connectionTested:Bool;
	final connectionOk:Bool;
	final remotes:Array<RemoteEntry>;
}

/**
	Inputs for rendering `bd dolt status` embedded mode output (`cmd/bd/dolt.go:1306-1336`).
**/
typedef DoltEmbeddedStatusInput = {
	final dataDir:String;
	final dataDirExists:Bool;
	final localOnly:Bool;
}

/**
	Inputs for rendering `bd dolt status` external server mode output (`cmd/bd/dolt.go:1224-1301`).
**/
typedef DoltExternalStatusInput = {
	final host:String;
	final port:Int;
	final user:String;
	final database:String;
	final tls:Bool;
	final running:Bool;
	final version:String;
	final errorMessage:String;
}

/**
	Inputs for rendering `bd dolt status` local bd-managed server mode output (`cmd/bd/dolt.go:1125-1153`).
**/
typedef DoltLocalStatusInput = {
	final running:Bool;
	final pid:Int;
	final port:Int;
	final expectedPort:Int;
	final dataDir:String;
	final logPath:String;
	final sharedServer:Bool;
	final debugMode:Bool;
	final debugProfileDir:String;
	final localOnly:Bool;
}

/**
	Pure target-neutral Cobra help pages and human/JSON renderers for `bd dolt`
	and its 9 ported subcommands (`cmd/bd/dolt.go`, `cmd/bd/dolt_remote_adopt.go`,
	`cmd/bd/output.go`, `beadshx-m13-04`).

	Why: keeping all presentation logic pure and free of Go/OS imports enables
	exact byte-for-byte verification under pure Haxe `--interp` unit tests.
**/
final class DoltView {
	/** Server-mode refusal message for embedded-only VC operations in this build. */
	public static inline final DOLT_SERVER_ROUTE_UNAVAILABLE = "dolt version-control commands are not available yet for server-mode workspaces in this build";

	/** Exact upstream embedded-mode refusal for `bd dolt clean-databases` (`cmd/bd/dolt.go:1448`). */
	public static inline final DOLT_CLEAN_DATABASES_EMBEDDED_ERROR = "'bd dolt clean-databases' is not supported in embedded mode (no Dolt server)";

	/** Exact port-source labels matching `doltserver.PortSourceLabels()` (`internal/doltserver/doltserver.go:681-743`). */
	public static final PORT_SOURCE_LABELS:Array<String> = [
		"Environment variable (BEADS_DOLT_SERVER_PORT)",
		"Port file (.beads/dolt-server.port; shared-server dir in shared mode)",
		"Dolt server config.yaml (listener.port, in the dolt data directory)",
		"Beads config.yaml / global config (dolt.port)",
		"metadata.json dolt_server_port (deprecated fallback)"
	];

	// =========================================================================
	// Cobra Help Pages (`cmd/bd/dolt.go`)
	// =========================================================================

	/** Renders `bd dolt --help` (`cmd/bd/dolt.go:31-94`). */
	public static function doltGroupHelp(globalFlags:String):String {
		return [
			"Configure and manage Dolt database settings and server lifecycle.",
			"",
			"Beads uses a dolt sql-server for all database operations. The server is",
			"auto-started transparently when needed. Use these commands for explicit",
			"control or diagnostics.",
			"",
			"Server lifecycle:",
			"  bd dolt start        Start the Dolt server for this project",
			"  bd dolt stop         Stop the Dolt server for this project",
			"  bd dolt status       Show Dolt server status",
			"",
			"Configuration:",
			"  bd dolt show         Show current Dolt configuration with connection test",
			"  bd dolt set <k> <v>  Set a configuration value",
			"  bd dolt test         Test server connection",
			"",
			"Version control:",
			"  bd dolt commit       Commit pending changes",
			"  bd dolt push         Push commits to Dolt remote",
			"  bd dolt pull         Pull commits from Dolt remote",
			"",
			"Remote management:",
			"  bd dolt remote add <name> <url>   Add a Dolt remote",
			"  bd dolt remote list                List configured remotes",
			"  bd dolt remote remove <name>       Remove a Dolt remote",
			"",
			"Configuration keys for 'bd dolt set':",
			"  database  Database name (default: issue prefix or \"beads\")",
			"  host      Server host (default: 127.0.0.1)",
			"  port      Server port (auto-detected; override with bd dolt set port <N>)",
			"  user      MySQL user (default: root)",
			"  data-dir  Custom dolt data directory (absolute path; default: .beads/dolt)",
			"",
			"Remote server authentication (password + TLS) is NOT stored via 'bd dolt set'",
			"(keeps secrets out of metadata.json). Configure them with:",
			"",
			"  BEADS_DOLT_PASSWORD       Server password (highest priority)",
			"  BEADS_DOLT_SERVER_TLS     Enable TLS (set to \"1\" or \"true\")",
			"  BEADS_DOLT_SERVER_USER    MySQL user override (else use 'bd dolt set user')",
			"  BEADS_CREDENTIALS_FILE    Optional path to credentials file",
			"",
			"  Default credentials file: ~/.config/beads/credentials (Linux/macOS)",
			"                            %APPDATA%\\beads\\credentials (Windows)",
			"  Format (INI, section = host:port of the resolved connection):",
			"    [127.0.0.1:3307]",
			"    password = secret",
			"",
			"  Password resolution: BEADS_DOLT_PASSWORD → credentials [host:port] → empty.",
			"  Full reference: docs/architecture/dolt.md (Environment Variables / Credentials).",
			"",
			"Flags for 'bd dolt set':",
			"  --update-config  Also write to config.yaml for team-wide defaults",
			"",
			"Examples:",
			"  bd dolt set database myproject",
			"  bd dolt set host 192.168.1.100 --update-config",
			"  bd dolt set data-dir /var/lib/beads-dolt/myproject",
			"  export BEADS_DOLT_PASSWORD=... BEADS_DOLT_SERVER_TLS=1",
			"  bd dolt test",
			"",
			"Usage:",
			"  bd dolt [command]",
			"",
			"Available Commands:",
			"  clean-databases Drop stale test databases from the Dolt server",
			"  commit          Create a Dolt commit from pending changes",
			"  killall         Kill all orphan Dolt server processes",
			"  pull            Pull commits from Dolt remote",
			"  push            Push commits to Dolt remote",
			"  remote          Manage Dolt remotes",
			"  set             Set a Dolt configuration value",
			"  show            Show current Dolt configuration with connection status",
			"  start           Start the Dolt SQL server for this project",
			"  status          Show Dolt engine status",
			"  stop            Stop the Dolt SQL server for this project",
			"  test            Test connection to Dolt server",
			"",
			"Flags:",
			"  -h, --help   help for dolt",
			""
		].join("\n") + "\n" + globalFlags + "\nUse \"bd dolt [command] --help\" for more information about a command.\n";
	}

	/** Renders `bd dolt remote --help` (`cmd/bd/dolt.go:1585-1595`). */
	public static function doltRemoteGroupHelp(globalFlags:String):String {
		return [
			"Manage Dolt remotes for push/pull replication.",
			"",
			"Subcommands:",
			"  add <name> <url>     Add a new remote",
			"  list                 List all configured remotes",
			"  remove <name>        Remove a remote",
			"  reset-data <name>    Replace a remote's data plane after a history squash",
			"",
			"Usage:",
			"  bd dolt remote [command]",
			"",
			"Available Commands:",
			"  add         Add a Dolt remote",
			"  list        List configured Dolt remotes",
			"  remove      Remove a Dolt remote",
			"  reset-data  Replace a remote's data plane in place after a history squash",
			"",
			"Flags:",
			"  -h, --help   help for remote",
			""
		].join("\n") + "\n" + globalFlags + "\nUse \"bd dolt remote [command] --help\" for more information about a command.\n";
	}

	/** Renders `bd dolt remote add --help` (`cmd/bd/dolt.go:1597-1602,1807`). */
	public static function doltRemoteAddHelp(globalFlags:String):String {
		return [
			"Add a Dolt remote",
			"",
			"Usage:",
			"  bd dolt remote add <name> <url> [flags]",
			"",
			"Flags:",
			"      --allow-git-origin   Allow adding a Dolt remote whose URL matches the git origin (proceed with a warning instead of aborting)",
			"  -h, --help               help for add",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt remote list --help` (`cmd/bd/dolt.go:1663-1667`). */
	public static function doltRemoteListHelp(globalFlags:String):String {
		return [
			"List configured Dolt remotes",
			"",
			"Usage:",
			"  bd dolt remote list [flags]",
			"",
			"Flags:",
			"  -h, --help   help for list",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt remote remove --help` (`cmd/bd/dolt.go:1725-1730`). */
	public static function doltRemoteRemoveHelp(globalFlags:String):String {
		return [
			"Remove a Dolt remote",
			"",
			"Usage:",
			"  bd dolt remote remove <name> [flags]",
			"",
			"Flags:",
			"  -h, --help   help for remove",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt remote reset-data --help` (`cmd/bd/dolt_remote_reset_data.go:190-222`, `cmd/bd/dolt.go:1808`). */
	public static function doltRemoteResetDataHelp(globalFlags:String):String {
		return [
			"Replace a Dolt remote's stored data with a fresh copy of local HEAD.",
			"",
			"After a history squash (see the History Bloat recovery runbook), a plain",
			"'bd dolt push --force' re-points the remote's refs but deletes nothing:",
			"Dolt remotes accumulate chunks monotonically, so the remote keeps the full",
			"pre-squash store. This command rebuilds the remote's data plane so it holds",
			"only live chunks:",
			"",
			"  - Git-backed remotes (issue data riding a git remote under refs/dolt/data):",
			"    deletes the Dolt data refs on the git remote, then force-pushes to",
			"    rebuild a fresh store. Code branches are untouched.",
			"  - Native file remotes (file:// paths): clears the store directory, then",
			"    force-pushes to rebuild it.",
			"  - Cloud/hosted remotes (aws://, gs://, dolthub://, ...): bd cannot clear",
			"    the stored data safely — replace the remote with a fresh URL or prefix:",
			"      bd dolt remote remove <name>",
			"      bd dolt remote add <name> <fresh-url>",
			"      bd dolt push --force",
			"",
			"This rewrites the remote's data plane. Every other clone must re-clone from",
			"the reset remote (that is already true after the squash itself). Refuses to",
			"run with uncommitted working-set changes: the rebuilt remote holds exactly",
			"HEAD, and anything uncommitted would not be part of it.",
			"",
			"Examples:",
			"  bd dolt remote reset-data origin          # prompts for confirmation",
			"  bd dolt remote reset-data origin --yes    # no prompt (scripts, agents)",
			"",
			"Usage:",
			"  bd dolt remote reset-data <name> [flags]",
			"",
			"Flags:",
			"  -h, --help   help for reset-data",
			"  -y, --yes    Skip the confirmation prompt (required in non-interactive use)",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt commit --help` (`cmd/bd/dolt.go:710-725,1804`). */
	public static function doltCommitHelp(globalFlags:String):String {
		return [
			"Create a Dolt commit from any uncommitted changes in the working set.",
			"",
			"This is the primary commit point for batch mode. When auto-commit is set to",
			"\"batch\", changes accumulate in the working set across multiple bd commands and",
			"are committed together here with a descriptive summary message.",
			"",
			"Also useful before push operations that require a clean working set, or when",
			"auto-commit was off or changes were made externally.",
			"",
			"For more options (--stdin, custom messages), see: bd vc commit",
			"",
			"Usage:",
			"  bd dolt commit [flags]",
			"",
			"Flags:",
			"  -h, --help             help for commit",
			"  -m, --message string   Commit message (default: auto-generated)",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt push --help` (`cmd/bd/dolt.go:510-528,1798-1801`). */
	public static function doltPushHelp(globalFlags:String):String {
		return [
			"Push local Dolt commits to the configured remote.",
			"",
			"Requires a Dolt remote to be configured in the database directory. With no",
			"remote configured, bd can adopt one derived from git origin — only with",
			"consent: interactively, or via --yes; --no-adopt or BD_NO_REMOTE_ADOPT=1",
			"disables adoption entirely.",
			"For Hosted Dolt, set DOLT_REMOTE_USER and DOLT_REMOTE_PASSWORD environment",
			"variables for authentication.",
			"",
			"Use --force to overwrite remote changes (e.g., when the remote has",
			"uncommitted changes in its working set).",
			"",
			"Use --remote to push to a specific named remote instead of the default.",
			"The remote must already exist (see 'bd dolt remote add').",
			"",
			"Usage:",
			"  bd dolt push [flags]",
			"",
			"Flags:",
			"      --force           Force push (overwrite remote changes)",
			"  -h, --help            help for push",
			"      --no-adopt        Never derive a Dolt remote from git origin (also BD_NO_REMOTE_ADOPT=1)",
			"      --remote string   Push to a specific named remote instead of the default",
			"  -y, --yes             Consent to adopting a Dolt remote derived from git origin when none is configured",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt pull --help` (`cmd/bd/dolt.go:609-627,1802-1803`). */
	public static function doltPullHelp(globalFlags:String):String {
		return [
			"Pull commits from the configured Dolt remote into the local database.",
			"",
			"Requires a Dolt remote to be configured in the database directory.",
			"For Hosted Dolt, set DOLT_REMOTE_USER and DOLT_REMOTE_PASSWORD environment",
			"variables for authentication.",
			"",
			"Use --remote to pull from a specific named remote instead of the default.",
			"The remote must already exist (see 'bd dolt remote add').",
			"",
			"Use --strategy ours|theirs to resolve conflicts the auto-resolver declines",
			"(e.g. both sides edited the same issue since the last sync) instead of",
			"aborting the pull for manual resolution. Embedded storage only (#4992); on",
			"server-mode/sql-server storage use 'bd conflicts resolve' after a pull that",
			"reports conflicts.",
			"",
			"Usage:",
			"  bd dolt pull [flags]",
			"",
			"Flags:",
			"  -h, --help              help for pull",
			"      --remote string     Pull from a specific named remote instead of the default",
			"      --strategy string   Conflict resolution strategy for conflicts the auto-resolver declines: 'ours' or 'theirs' (embedded storage only, #4992)",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt show --help` (`cmd/bd/dolt.go:96-104`). */
	public static function doltShowHelp(globalFlags:String):String {
		return [
			"Show current Dolt configuration with connection status",
			"",
			"Usage:",
			"  bd dolt show [flags]",
			"",
			"Flags:",
			"  -h, --help   help for show",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt status --help` (`cmd/bd/dolt.go:1051-1064`). */
	public static function doltStatusHelp(globalFlags:String):String {
		return [
			"Show the status of the Dolt engine for the current project.",
			"",
			"In embedded mode, reports that the Dolt engine runs in-process and shows",
			"the on-disk data directory. For beads-managed (local) servers, displays",
			"PID, port, and data directory from the local PID file. For externally-",
			"managed servers — a shared server (dolt.shared-server: true), a remote",
			"dolt_server_host, or a local server managed outside bd (dolt.auto-start:",
			"false, e.g. an orchestrator-shared sql-server) — pings the configured",
			"endpoint via SQL and reports reachability, server version, and database.",
			"",
			"Usage:",
			"  bd dolt status [flags]",
			"",
			"Flags:",
			"  -h, --help   help for status",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd dolt clean-databases --help` (`cmd/bd/dolt.go:1411-1438,1805-1806`). */
	public static function doltCleanDatabasesHelp(globalFlags:String):String {
		return [
			"Identify and drop leftover test and agent databases that accumulate",
			"on the shared Dolt server from interrupted test runs and terminated agents.",
			"",
			"Stale database prefixes: testdb_*, beads_test*, beads_pt*, beads_vr*, doctest_*, doctortest_*, benchdb_*",
			"",
			"These waste server memory and can degrade performance under concurrent load.",
			"Use --dry-run to see what would be dropped without actually dropping.",
			"",
			"DROP DATABASE only marks a database as dropped; Dolt keeps its directory",
			"under .dolt_dropped_databases/ so it can be restored with",
			"CALL DOLT_UNDROP(name) until an explicit purge — disk is not reclaimed",
			"until then. Pass --purge-dropped to run CALL DOLT_PURGE_DROPPED_DATABASES()",
			"after cleanup.",
			"",
			"--purge-dropped is SERVER-GLOBAL and IRREVERSIBLE. Dolt has no way to scope",
			"the purge to only the databases this run dropped: it permanently deletes",
			"every dropped-but-not-yet-purged database on the server, including ones",
			"dropped by something else entirely (e.g. an operator's accidental",
			"DROP DATABASE on an unrelated database that was still recoverable via",
			"DOLT_UNDROP). It also purges pre-existing residue from earlier",
			"clean-databases runs even if this run finds no stale databases to drop.",
			"Only pass it when nothing else on the server may be relying on DOLT_UNDROP",
			"recovery.",
			"",
			"Usage:",
			"  bd dolt clean-databases [flags]",
			"",
			"Flags:",
			"      --dry-run         Show what would be dropped without dropping",
			"  -h, --help            help for clean-databases",
			"      --purge-dropped   After dropping, also run CALL DOLT_PURGE_DROPPED_DATABASES() — server-global and irreversible, see --help",
			""
		].join("\n") + "\n" + globalFlags;
	}

	// =========================================================================
	// JSON Renderers (`cmd/bd/dolt.go` & `cmd/bd/output.go`)
	// =========================================================================

	/**
		Renders the raw JSON object emitted by `bd dolt push --json` and
		`bd dolt pull --json` when `dolt.local-only=true` (`outputJSONRaw`,
		`cmd/bd/dolt.go:536,631`).

		Note: upstream calls `outputJSONRaw` (NO `schema_version`, NO
		`BD_JSON_ENVELOPE=1` wrapper, keys sorted alphabetically).
	**/
	public static function renderDoltLocalOnlyRawJson():String {
		return '{\n  "reason": "dolt.local-only=true",\n  "status": "disabled"\n}\n';
	}

	/**
		Renders `bd dolt remote add --json` (`cmd/bd/dolt.go:1650-1653`, `outputJSON`).
		Keys follow Go map alphabetical order (`name`, `schema_version`, `url`) for
		`writeRenderedJsonStdout` compatibility with `BD_JSON_ENVELOPE=1`.
	**/
	public static function renderDoltRemoteAddJson(name:String, url:String):String {
		return '{\n  "name": ${Json.stringify(name)},\n  "schema_version": 1,\n  "url": ${Json.stringify(url)}\n}\n';
	}

	/**
		Renders `bd dolt remote list --json` (`cmd/bd/dolt.go:1686,1704-1723`, `outputJSON`).

		Because upstream passes a Go slice (`[]doltRemoteListJSON`) to `outputJSON`,
		legacy mode emits a bare JSON array with NO `schema_version` field and struct
		field order (`name`, `url`, `sql_url`, `status`); `BD_JSON_ENVELOPE=1` wraps
		the array under `{"data": ..., "schema_version": 1}`.
	**/
	public static function renderDoltRemoteListJson(remotes:Array<RemoteEntry>, envelope:Bool):String {
		final arr = if (remotes.length == 0) {
			"[]";
		} else {
			final items = new Array<String>();
			for (r in remotes) {
				final fields = ['    "name": ${Json.stringify(r.name)}', '    "url": ${Json.stringify(r.url)}'];
				if (r.url != "")
					fields.push('    "sql_url": ${Json.stringify(r.url)}');
				fields.push('    "status": "ok"');
				items.push('  {\n${fields.join(",\n")}\n  }');
			}
			'[\n${items.join(",\n")}\n]';
		};
		final escaped = escapeJsonHtml(arr);
		if (!envelope)
			return escaped + "\n";
		final indented = StringTools.replace(escaped, "\n", "\n  ");
		return '{\n  "data": ${indented},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd dolt remote remove --json` (`cmd/bd/dolt.go:1765-1768`, `outputJSON`).
		Keys follow Go map alphabetical order (`name`, `removed`, `schema_version`).
	**/
	public static function renderDoltRemoteRemoveJson(name:String):String {
		return '{\n  "name": ${Json.stringify(name)},\n  "removed": true,\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd dolt remote reset-data --json` (`cmd/bd/dolt_remote_reset_data.go:342-350`,
		`outputJSON`). Keys follow Go map alphabetical order (`cleared_store`, `deleted_refs`,
		`pushed`, `remote`, `schema_version`, `url`) for `writeRenderedJsonStdout` compatibility.
	**/
	public static function renderDoltRemoteResetDataJson(name:String, url:String, deletedRefs:Array<String>, clearedStore:Bool):String {
		final refsJson = if (deletedRefs.length == 0) {
			"null";
		} else {
			final items = [for (r in deletedRefs) '    ${Json.stringify(r)}'];
			'[\n${items.join(",\n")}\n  ]';
		};
		return formatSortedJsonObject([
			{key: "cleared_store", val: clearedStore ? "true" : "false"},
			{key: "deleted_refs", val: refsJson},
			{key: "pushed", val: "true"},
			{key: "remote", val: Json.stringify(name)},
			{key: "schema_version", val: "1"},
			{key: "url", val: Json.stringify(url)}
		]);
	}

	/**
		Renders upstream `HandleErrorWithHint` (`cmd/bd/errors.go:99-107`) JSON payload
		written to **stderr** in `--json` mode.
	**/
	public static function renderStderrErrorWithHintJson(message:String, hint:String, envelope:Bool):String {
		final raw = if (envelope) {
			final inner = ['    "error": ${Json.stringify(message)}'];
			if (hint != "")
				inner.push('    "hint": ${Json.stringify(hint)}');
			'{\n  "data": {\n${inner.join(",\n")}\n  },\n  "schema_version": 1\n}\n';
		} else {
			final fields = ['  "error": ${Json.stringify(message)}'];
			if (hint != "")
				fields.push('  "hint": ${Json.stringify(hint)}');
			fields.push('  "schema_version": 1');
			'{\n${fields.join(",\n")}\n}\n';
		};
		return escapeJsonHtml(raw);
	}

	/** Renders upstream `HandleErrorWithHint` human stderr text (`cmd/bd/errors.go:103-104`). */
	public static function renderStderrErrorWithHintHuman(message:String, hint:String):String {
		return hint == "" ? 'Error: ${message}\n' : 'Error: ${message}\nHint: ${hint}\n';
	}

	/**
		Renders `outputJSONError(err, code)` written to **stderr** by `dolt remote`
		commands on error (`cmd/bd/output.go:114-135`).
	**/
	public static function renderDoltJsonError(errMessage:String, code:String, envelope:Bool):String {
		final raw = if (envelope) {
			final inner = new Array<String>();
			if (code != "")
				inner.push('    "code": ${Json.stringify(code)}');
			inner.push('    "error": ${Json.stringify(errMessage)}');
			'{\n  "data": {\n${inner.join(",\n")}\n  },\n  "schema_version": 1\n}\n';
		} else {
			final fields = new Array<String>();
			if (code != "")
				fields.push('  "code": ${Json.stringify(code)}');
			fields.push('  "error": ${Json.stringify(errMessage)}');
			fields.push('  "schema_version": 1');
			'{\n${fields.join(",\n")}\n}\n';
		};
		return escapeJsonHtml(raw);
	}

	/**
		Renders `bd dolt show --json` (`cmd/bd/dolt.go:1930-1954`, `outputJSON`).
		Keys are sorted alphabetically with `schema_version: 1` for
		`writeRenderedJsonStdout`.
	**/
	public static function renderDoltShowJson(input:DoltShowViewInput):String {
		final entries = new Array<{key:String, val:String}>();
		entries.push({key: "backend", val: Json.stringify(input.backend)});
		if (input.backend == "dolt") {
			entries.push({key: "database", val: Json.stringify(input.database)});
			entries.push({key: "embedded", val: input.embedded ? "true" : "false"});
			if (input.embedded) {
				entries.push({key: "data_dir", val: Json.stringify(input.dataDir)});
			} else {
				entries.push({key: "host", val: Json.stringify(input.host)});
				entries.push({key: "port", val: Std.string(input.port)});
				entries.push({key: "user", val: Json.stringify(input.user)});
				entries.push({key: "tls", val: input.tls ? "true" : "false"});
				entries.push({key: "shared_server", val: input.sharedServer ? "true" : "false"});
				if (input.connectionTested)
					entries.push({key: "connection_ok", val: input.connectionOk ? "true" : "false"});
			}
		}
		entries.push({key: "schema_version", val: "1"});
		return formatSortedJsonObject(entries);
	}

	/**
		Renders `bd dolt status --json` for embedded mode (`cmd/bd/dolt.go:1313-1325`).
	**/
	public static function renderDoltStatusEmbeddedJson(input:DoltEmbeddedStatusInput):String {
		return formatSortedJsonObject([
			{key: "data_dir", val: Json.stringify(input.dataDir)},
			{key: "data_dir_exists", val: input.dataDirExists ? "true" : "false"},
			{key: "mode", val: '"embedded"'},
			{key: "schema_version", val: "1"},
			{key: "server_running", val: "false"}
		]);
	}

	/**
		Renders `bd dolt status --json` for externally-managed server mode
		(`cmd/bd/dolt.go:1241-1283`).
	**/
	public static function renderDoltStatusExternalJson(input:DoltExternalStatusInput):String {
		final entries = [
			{key: "database", val: Json.stringify(input.database)},
			{key: "host", val: Json.stringify(input.host)},
			{key: "mode", val: '"external"'},
			{key: "port", val: Std.string(input.port)},
			{key: "running", val: input.running ? "true" : "false"},
			{key: "schema_version", val: "1"},
			{key: "tls", val: input.tls ? "true" : "false"},
			{key: "user", val: Json.stringify(input.user)}
		];
		if (input.version != "")
			entries.push({key: "version", val: Json.stringify(input.version)});
		if (input.errorMessage != "")
			entries.push({key: "error", val: Json.stringify(input.errorMessage)});
		return formatSortedJsonObject(entries);
	}

	// =========================================================================
	// Human Renderers & Guidance Messages (`cmd/bd/dolt.go`, `dolt_remote_adopt.go`)
	// =========================================================================

	/** Renders `bd dolt push` human output when `no-push: true` (`cmd/bd/dolt.go:531`). */
	public static function renderNoPushSkipHuman():String {
		return "skipping push: rig is local-only (no-push: true)\n";
	}

	/** Renders `bd dolt push` human output when `dolt.local-only=true` (`cmd/bd/dolt.go:541-543`). */
	public static function renderDoltPushLocalOnlyHuman():String {
		return [
			"Remote sync is disabled for this project (dolt.local-only=true).",
			"Your issues are stored locally in .beads/.",
			"To re-enable remote sync: bd config unset dolt.local-only",
			""
		].join("\n");
	}

	/** Renders `bd dolt pull` human output when `dolt.local-only=true` (`cmd/bd/dolt.go:636-638`). */
	public static function renderDoltPullLocalOnlyHuman():String {
		return [
			"Remote sync is disabled for this project (dolt.local-only=true).",
			"Nothing to pull.",
			"To re-enable remote sync: bd config unset dolt.local-only",
			""
		].join("\n");
	}

	/** Renders `bd dolt remote add` stderr error when `dolt.local-only=true` (`cmd/bd/dolt.go:1605-1606`). */
	public static function renderRemoteAddLocalOnlyError():String {
		return "Error: cannot add Dolt remote: remote sync is disabled (dolt.local-only=true).\n"
			+ "To re-enable remote sync: bd config unset dolt.local-only\n";
	}

	/** Renders `bd dolt remote reset-data` stderr error when `dolt.local-only=true` (`cmd/bd/dolt_remote_reset_data.go:231-232`). */
	public static function renderRemoteResetDataLocalOnlyError():String {
		return "Error: cannot reset remote data: remote sync is disabled (dolt.local-only=true).\n"
			+ "To re-enable remote sync: bd config unset dolt.local-only\n";
	}

	/** Renders `bd dolt remote reset-data` interactive confirmation prompt (`cmd/bd/dolt_remote_reset_data.go:292-295`). */
	public static function renderRemoteResetDataConfirmPrompt(name:String, url:String):String {
		return 'This replaces all Dolt data stored on remote ${quoteGoString(name)}:\n'
			+ '  ${url}\n'
			+ "The remote is rebuilt from local HEAD; other clones must re-clone.\n"
			+ "Proceed? (y/N): ";
	}

	/** Renders `bd dolt remote reset-data` human completion notice (`cmd/bd/dolt_remote_reset_data.go:351-352`). */
	public static function renderRemoteResetDataCompleteHuman(name:String):String {
		return '✓ Remote ${quoteGoString(name)} data plane reset; store rebuilt from HEAD.\n'
			+ "  Other clones of this database must re-clone from the remote.\n";
	}

	/** Renders `bd dolt remote add` stderr refusal when URL matches git origin (`cmd/bd/dolt.go:1612-1614`). */
	public static function renderRemoteAddGitOriginRefusal(url:String):String {
		return 'Error: refusing to add ${quoteGoString(url)} as a Dolt remote — this URL matches the git origin.\n'
			+ "  Hint: use --allow-git-origin to proceed anyway (e.g. monorepo layout).\n"
			+ "  Hint: or set dolt.local-only=true to disable remote sync entirely.\n";
	}

	/** Renders `bd dolt remote add` stderr warning when `--allow-git-origin` overrides git-origin guard (`cmd/bd/dolt.go:1617`). */
	public static function renderRemoteAddGitOriginWarning(url:String):String {
		return 'Warning: ${quoteGoString(url)} matches the git origin — proceeding because --allow-git-origin is set.\n';
	}

	/** Renders `bd dolt remote add` human stdout success line (`cmd/bd/dolt.go:1657`). */
	public static function renderDoltRemoteAddHuman(name:String, url:String):String {
		return 'Added remote ${quoteGoString(name)} → ${url}\n';
	}

	/** Renders `bd dolt remote list` human stdout output (`cmd/bd/dolt.go:1692-1699`). */
	public static function renderDoltRemoteListHuman(remotes:Array<RemoteEntry>):String {
		if (remotes.length == 0)
			return "No remotes configured.\n";
		final lines = new Array<String>();
		for (r in remotes)
			lines.push(padRight(r.name, 20) + " " + r.url);
		return lines.join("\n") + "\n";
	}

	/** Renders `bd dolt remote remove` human stdout success line (`cmd/bd/dolt.go:1772`). */
	public static function renderDoltRemoteRemoveHuman(name:String):String {
		return 'Removed remote ${quoteGoString(name)}\n';
	}

	/** Renders the remote-overwrite confirmation prompt (`cmd/bd/dolt.go:1518-1520`). */
	public static function renderRemoteOverwritePrompt(surface:String, name:String, existingUrl:String, newUrl:String):String {
		return '  Remote ${quoteGoString(name)} already exists on ${surface}: ${existingUrl}\n' + '  Overwrite with: ${newUrl}\n' + "  Overwrite? (y/N): ";
	}

	/** Renders informational stdout guidance when no Dolt remote is configured (`cmd/bd/dolt.go:418-432`). */
	public static function renderNoRemoteGuidance():String {
		return [
			"No remote is configured — skipping.",
			"",
			"For solo use, pushing is optional — your issues are stored locally",
			"in .beads/ and versioned by Dolt automatically.",
			"",
			"To set up remote sync (for backup or team sharing):",
			"  bd dolt remote add origin <url>",
			"  bd dolt push",
			"",
			"Supported remote URLs:",
			"  • GitHub (via git):   git+ssh://git@github.com/org/repo.git",
			"  • DoltHub:            https://doltremoteapi.dolthub.com/org/repo",
			"  • Azure Blob Storage: az://account.blob.core.windows.net/container/path",
			""
		].join("\n");
	}

	/** Renders stderr hint when `--remote <name>` does not exist (`cmd/bd/dolt.go:558-560,672-674`). */
	public static function renderNamedRemoteNotFoundGuidance(remote:String):String {
		return '\nRemote ${quoteGoString(remote)} is not configured.\n' + "Use 'bd dolt remote add <name> <url>' to add it.\n"
			+ "Use 'bd dolt remote list' to see configured remotes.\n";
	}

	/** Renders stderr recovery guidance for diverged local/remote Dolt histories (`cmd/bd/dolt.go:487-508`). */
	public static function renderDivergedHistoryGuidance():String {
		return [
			"",
			"Local and remote Dolt histories have diverged.",
			"This means the local database and the remote have independent commit",
			"histories with no common merge base.",
			"",
			"Recovery options:",
			"",
			"  1. Keep remote, discard local (recommended if remote is authoritative):",
			"       bd bootstrap              # re-clone from remote",
			"",
			"  2. Keep local, overwrite remote (if local is authoritative):",
			"       bd dolt push --force       # force-push local history to remote",
			"",
			"  3. Manual recovery (re-initialize local database):",
			"       rm -rf .beads/dolt         # delete local Dolt database",
			"       bd bootstrap              # re-clone from remote",
			"",
			"Tip: This usually happens when multiple agents independently initialize",
			"databases and push to the same remote. Use 'bd bootstrap' to clone an",
			"existing remote instead of 'bd init' to avoid divergent histories.",
			""
		].join("\n");
	}

	/** Renders stderr recovery guidance for Dolt ancestor primary-key mismatch (`cmd/bd/dolt.go:383-413`). */
	public static function renderAncestorPkMismatchGuidance(table:String):String {
		final firstLine = table != "" ? 'Dolt refused to merge: table ${quoteGoString(table)} has different primary keys across' : "Dolt refused to merge: a table has different primary keys across";
		return [
			"",
			firstLine,
			"the local and remote histories (or in their common ancestor).",
			"",
			"This is a schema fork: two clones reshaped the table's primary key",
			"independently, usually by upgrading bd (and so running schema migrations)",
			"separately on each clone while un-synced changes existed on both sides.",
			"Retrying will not help — these histories can no longer be merged.",
			"",
			"Recovery (bootstrap from one canonical clone):",
			"",
			"  1. Pick ONE clone as canonical (usually the most complete/up-to-date),",
			"     upgrade bd there, and make the remote authoritative:",
			"       bd dolt push --force",
			"",
			"  2. On EVERY other clone, save local-only work, re-clone, re-apply:",
			"       bd export --all -o /tmp/beads-local.jsonl",
			"       rm -rf .beads/dolt",
			"       bd bootstrap",
			"       bd import /tmp/beads-local.jsonl",
			"",
			"Full playbook (and how to prevent this during upgrades):",
			"  https://github.com/gastownhall/beads/blob/main/docs/recovery/init-safety.md#pk-fork-refused",
			""
		].join("\n");
	}

	/** Renders the non-interactive fail-closed git-origin adoption error (`cmd/bd/dolt_remote_adopt.go:123-135`). */
	public static function renderAdoptionRefusedError(remoteUrl:String, optIn:AdoptOptIn):String {
		return [
			"no Dolt remote is configured, and bd will not adopt one without consent.",
			"",
			'  Derived from git origin: ${remoteUrl}',
			"",
			"This would publish your entire issue history to that remote. If it is what you",
			"want, opt in explicitly:",
			"",
			'  ${padRight(optIn.rerun, 38)} # adopt the derived remote and ${optIn.action}',
			"  bd dolt remote add origin <url>        # or name the remote yourself first",
			"",
			"To never adopt implicitly, pass --no-adopt or set BD_NO_REMOTE_ADOPT=1."
		].join("\n");
	}

	/** Renders the interactive git-origin adoption confirmation prompt written to stderr (`cmd/bd/dolt_remote_adopt.go:171-183`). */
	public static function renderAdoptionPrompt(remoteUrl:String, optIn:AdoptOptIn):String {
		return [
			"",
			"No Dolt remote is configured for this rig.",
			'  Derived from git origin: ${remoteUrl}',
			"",
			"Adopting it will:",
			"  • add it as Dolt remote \"origin\"",
			"  • write sync.remote into .beads/config.yaml",
			"  • commit that config change under your git identity",
			"  • upload your full issue history there",
			"",
			'Adopt this remote and ${optIn.action}? [y/N]: '
		].join("\n");
	}

	/** Renders `bd dolt show` human stdout output (`cmd/bd/dolt.go:1956-2013`). */
	public static function renderDoltShowHuman(input:DoltShowViewInput, renderPass:String->String, renderWarn:String->String):String {
		if (input.backend != "dolt")
			return 'Backend: ${input.backend}\n';

		final lines = new Array<String>();
		lines.push("Dolt Configuration");
		lines.push("==================");
		lines.push('  Database: ${input.database}');
		if (input.embedded) {
			lines.push("  Mode:     embedded (in-process Dolt engine)");
			lines.push('  Data:     ${input.dataDir}');
		} else {
			lines.push('  Host:     ${input.host}');
			lines.push('  Port:     ${input.port}');
			lines.push('  User:     ${input.user}');
			lines.push('  TLS:      ${input.tls ? "true" : "false"}');
			if (input.sharedServer) {
				lines.push("  Mode:     shared server");
				if (input.sharedServerDir != "")
					lines.push('  Server:   ${input.sharedServerDir}');
			} else {
				lines.push("  Mode:     per-project");
			}
			if (input.connectionTested) {
				lines.push("");
				if (input.connectionOk)
					lines.push('  ${renderPass("✓ Server connection OK")}');
				else
					lines.push('  ${renderWarn("✗ Server not reachable")}');
			}
		}

		lines.push("");
		lines.push("Remotes:");
		if (input.remotes.length == 0) {
			lines.push("  (none)");
		} else {
			for (r in input.remotes)
				lines.push("  " + padRight(r.name, 16) + " " + r.url);
		}

		lines.push("");
		lines.push("Config sources for server port (priority order):");
		for (i in 0...PORT_SOURCE_LABELS.length)
			lines.push('  ${i + 1}. ${PORT_SOURCE_LABELS[i]}');

		return lines.join("\n") + "\n";
	}

	/** Renders `bd dolt status` human stdout output for embedded mode (`cmd/bd/dolt.go:1328-1335`). */
	public static function renderDoltStatusEmbeddedHuman(input:DoltEmbeddedStatusInput, renderWarn:String->String):String {
		final lines = new Array<String>();
		lines.push("Dolt engine: embedded (in-process, no server)");
		lines.push('  Data: ${input.dataDir}');
		if (!input.dataDirExists)
			lines.push('  ${renderWarn("Data directory does not exist — run \'bd init\' to create it")}');
		if (input.localOnly)
			lines.push("  Remote sync: disabled (dolt.local-only=true)");
		return lines.join("\n") + "\n";
	}

	/** Renders `bd dolt status` human stdout output for non-Dolt backends (`cmd/bd/dolt.go:1084`). */
	public static function renderDoltStatusNonDoltHuman(backend:String):String {
		return 'Backend: ${backend} (no Dolt engine)\n';
	}

	/** Renders `bd dolt status` human stdout output for externally-managed server mode (`cmd/bd/dolt.go:1285-1300`). */
	public static function renderDoltStatusExternalHuman(input:DoltExternalStatusInput):String {
		final lines = new Array<String>();
		lines.push(input.running ? "Dolt server: running (external)" : "Dolt server: not reachable (external)");
		lines.push('  Host:     ${input.host}');
		lines.push('  Port:     ${input.port}');
		lines.push('  Database: ${input.database}');
		lines.push('  User:     ${input.user}');
		lines.push('  TLS:      ${input.tls ? "true" : "false"}');
		if (input.version != "")
			lines.push('  Version:  ${input.version}');
		if (input.errorMessage != "")
			lines.push('  Error:    ${input.errorMessage}');
		return lines.join("\n") + "\n";
	}

	/** Renders `bd dolt status` human stdout output for local bd-managed server mode (`cmd/bd/dolt.go:1132-1152`). */
	public static function renderDoltStatusLocalHuman(input:DoltLocalStatusInput):String {
		final lines = new Array<String>();
		if (!input.running) {
			lines.push("Dolt server: not running");
			lines.push('  Expected port: ${input.expectedPort}');
			return lines.join("\n") + "\n";
		}
		lines.push("Dolt server: running");
		lines.push('  PID:  ${input.pid}');
		lines.push('  Port: ${input.port}');
		lines.push('  Data: ${input.dataDir}');
		lines.push('  Logs: ${input.logPath}');
		if (input.sharedServer)
			lines.push("  Mode: shared server");
		if (input.debugMode) {
			lines.push("  Debug: on (loglevel=debug, --prof cpu)");
			lines.push('  Profile dir: ${input.debugProfileDir}');
		}
		if (input.localOnly)
			lines.push("  Remote sync: disabled (dolt.local-only=true)");
		return lines.join("\n") + "\n";
	}

	// =========================================================================
	// Helpers
	// =========================================================================

	static function formatSortedJsonObject(entries:Array<{key:String, val:String}>):String {
		final sorted = entries.copy();
		sorted.sort((a, b) -> a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
		final lines = [for (e in sorted) '  ${Json.stringify(e.key)}: ${e.val}'];
		return '{\n${lines.join(",\n")}\n}\n';
	}

	static function escapeJsonHtml(json:String):String {
		final ampersands = StringTools.replace(json, "&", "\\u0026");
		final lessThan = StringTools.replace(ampersands, "<", "\\u003c");
		return StringTools.replace(lessThan, ">", "\\u003e");
	}

	static function padRight(text:String, width:Int):String {
		if (text.length >= width)
			return text;
		final sb = new StringBuf();
		sb.add(text);
		for (_ in text.length...width)
			sb.add(" ");
		return sb.toString();
	}

	/** Pure Go `%q` double-quoted string formatting without native extern dependencies. */
	static function quoteGoString(value:String):String {
		final sb = new StringBuf();
		sb.add('"');
		final hex = "0123456789abcdef";
		for (i in 0...value.length) {
			final c = value.charCodeAt(i);
			switch c {
				case "\\".code:
					sb.add("\\\\");
				case "\"".code:
					sb.add('\\"');
				case "\n".code:
					sb.add("\\n");
				case "\r".code:
					sb.add("\\r");
				case "\t".code:
					sb.add("\\t");
				case _ if (c < 0x20 || c == 0x7f):
					sb.add("\\x");
					sb.add(hex.charAt((c >> 4) & 0xf));
					sb.add(hex.charAt(c & 0xf));
				case _:
					sb.addChar(c);
			}
		}
		sb.add('"');
		return sb.toString();
	}
}
