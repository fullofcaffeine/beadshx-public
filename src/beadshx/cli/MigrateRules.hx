package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
import beadshx.workspace.VersionTrackingRules.escapeVersionJsonHtml;
import haxe.Json;

/** Which `bd migrate` subcommand is being dispatched. */
enum MigrateCommandKind {
	/** Bare `bd migrate` (`--yes`, `--dry-run`, `--update-repo-id`, `--inspect`, `--force`, `--json`). */
	MigrateRoot;

	/** `bd migrate schema` (`--force`, `--json`). */
	MigrateSchema;

	/** `bd migrate sync <branch>` (`--dry-run`, `--json`). */
	MigrateSync;
}

/**
	Typed CLI flag and argument carrier for `bd migrate`, `bd migrate schema`,
	and `bd migrate sync <branch>` (`cmd/bd/migrate.go`).
**/
typedef MigrateCommandRequest = {
	final yes:Bool;
	final dryRun:Bool;
	final updateRepoId:Bool;
	final inspect:Bool;
	final force:Bool;
	final syncBranch:String;
}

/** Minimal migration descriptor used by dirty-table scanning rules. */
typedef MigrationSqlEntry = {
	final version:Int;
	final sql:String;
}

/** Inputs for building the `bd migrate --inspect` plan and warnings. */
typedef MigrateInspectInput = {
	final dbExists:Bool;
	final schemaVersion:String;
	final issueCount:Int;
	final issuePrefix:String;
	final detectedPrefix:String;
	final diagHint:String;
}

/** Pure `bd migrate --inspect` state shared by JSON and human renderers. */
typedef MigrateInspectPlan = {
	final dbExists:Bool;
	final schemaVersion:String;
	final issueCount:Int;
	final issuePrefix:String;
	final missingConfig:Array<String>;
	final warnings:Array<String>;
}

/** Ordered JSON AST used to emit Go `json.Encoder` alphabetical-key documents. */
enum MigrateJsonValue {
	MJStr(value:String);
	MJInt(value:Int);
	MJBool(value:Bool);
	MJNull;
	MJArr(items:Array<MigrateJsonValue>);
	MJObj(entries:Array<{key:String, value:MigrateJsonValue}>);
}

/**
	Pure, target-neutral rules, SQL table-touch regexes, dirty-table guards,
	validation logic, inspect-plan builders, and Go-ordered JSON formatters for
	`SchemaMigrationEngine` and `bd migrate` (`beadshx-m12-02`).

	Why: isolating every deterministic rule and JSON serializer from native Dolt
	handles lets the entire contract run under Haxe `--interp` without builds.
**/
final class MigrateRules {
	/** Pinned Beads CLI version stamped into `local_metadata.bd_version`. */
	public static inline final CURRENT_BD_VERSION = "1.2.1";

	/** Latest main-lane schema migration version (`schema.LatestVersion()`). */
	public static inline final LATEST_SCHEMA_VERSION = 65;

	/** Latest ignored-lane schema migration version (`schema.LatestIgnoredVersion()`). */
	public static inline final LATEST_IGNORED_SCHEMA_VERSION = 24;

	/** Repo ID derivation source when hashed from `remote.origin.url`. */
	public static inline final REPO_ID_SOURCE_REMOTE = "remote";

	/** Repo ID derivation source when hashed from the local main repo root path. */
	public static inline final REPO_ID_SOURCE_PATH = "path";

	/** Refusal text when `bd migrate` runs against direct SQL-server mode in this build. */
	public static inline final MIGRATE_SERVER_ROUTE_UNAVAILABLE = "migrate is not available yet for server-mode workspaces in this build";

	/** Refusal text when `bd migrate schema` runs against direct SQL-server mode in this build. */
	public static inline final MIGRATE_SCHEMA_SERVER_ROUTE_UNAVAILABLE = "migrate schema is not available yet for server-mode workspaces in this build";

	/** Refusal text when `bd migrate sync` runs against direct SQL-server mode in this build. */
	public static inline final MIGRATE_SYNC_SERVER_ROUTE_UNAVAILABLE = "migrate sync is not available yet for server-mode workspaces in this build";

	/** JSON warning text emitted when replacing an existing repo_id with a path-derived ID. */
	public static inline final PATH_HASH_JSON_WARNING = "new repository ID is a path hash (no origin remote); it will propagate to every clone on the next sync";

	static final DOLT_STATUS_TABLE_RE = ~/^[A-Za-z_][A-Za-z0-9_]*$/;

	/** Returns an empty default `MigrateCommandRequest`. */
	public static function defaultRequest():MigrateCommandRequest {
		return {
			yes: false,
			dryRun: false,
			updateRepoId: false,
			inspect: false,
			force: false,
			syncBranch: ""
		};
	}

	/**
		Reports whether `table` is a safe Dolt table identifier accepted by
		`dirtyTableSignature` (`schema.go:216`, `^[A-Za-z_][A-Za-z0-9_]*$`).

		@param table Candidate table name from `dolt_status`.
		@return `true` when safe to embed as a SQL literal in `dolt_diff`.
	**/
	public static function isValidDoltStatusTableName(table:String):Bool {
		return table != "" && DOLT_STATUS_TABLE_RE.match(table);
	}

	/**
		Formats `value` as a single-quoted SQL string literal, escaping backslashes
		and single quotes (`schema.go:827-831`).

		@param value Raw string value.
		@return Single-quoted SQL string literal.
	**/
	public static function sqlStringLiteral(value:String):String {
		var escaped = StringTools.replace(value, "\\", "\\\\");
		escaped = StringTools.replace(escaped, "'", "''");
		return "'" + escaped + "'";
	}

	/**
		Reports whether `column` is one of Dolt's four commit-metadata columns
		excluded from `dolt_diff` row signatures (`schema.go:818-825`).

		@param column Result column name from `dolt_diff`.
		@return `true` for `from_commit`, `to_commit`, `from_commit_date`, `to_commit_date`.
	**/
	public static function isDiffMetadataColumn(column:String):Bool {
		return switch column.toLowerCase() {
			case "from_commit" | "to_commit" | "from_commit_date" | "to_commit_date": true;
			case _: false;
		};
	}

	/**
		Extracts the human-readable migration name from a migration filename,
		e.g. `"0033_add_date_indexes.up.sql"` -> `"add_date_indexes"` (`schema.go:65-72`).

		@param filename Migration `.up.sql` filename.
		@return Human-readable suffix without version prefix or `.up.sql`.
	**/
	public static function humanMigrationName(filename:String):String {
		final trimmed = StringTools.endsWith(filename, ".up.sql") ? filename.substr(0, filename.length - ".up.sql".length) : filename;
		final underscore = trimmed.indexOf("_");
		return underscore >= 0 ? trimmed.substr(underscore + 1) : trimmed;
	}

	/**
		Escapes regex metacharacters identically to Go's `regexp.QuoteMeta`.

		@param text Literal text to escape.
		@return Regex-safe pattern matching `text` literally.
	**/
	public static function quoteRegexMeta(text:String):String {
		final buf = new StringBuf();
		for (i in 0...text.length) {
			final ch = text.charAt(i);
			switch ch {
				case "\\" | "." | "+" | "*" | "?" | "(" | ")" | "|" | "[" | "]" | "{" | "}" | "^" | "$":
					buf.add("\\");
					buf.add(ch);
				case _:
					buf.add(ch);
			}
		}
		return buf.toString();
	}

	/**
		Reports whether raw migration SQL text mutates `table` via DDL, DML,
		`RENAME TABLE ... TO`, `CREATE INDEX ... ON`, or `CREATE/ALTER VIEW`
		(`internal/storage/schema/schema.go:1233-1249`).

		@param sqlText Raw `.up.sql` file text (including `PREPARE` strings).
		@param table Dirty table name from `dolt_status`.
		@return `true` when any of upstream's four table-touch regexes matches.
	**/
	public static function migrationSqlTouchesTable(sqlText:String, table:String):Bool {
		if (sqlText == "" || table == "")
			return false;
		final tableRef = "`?" + quoteRegexMeta(table) + "`?";
		final patterns = [
			new EReg("\\b(?:alter\\s+table|update|delete\\s+from|insert(?:\\s+ignore)?\\s+into|replace\\s+into|truncate\\s+table|drop\\s+table|create\\s+table(?:\\s+if\\s+not\\s+exists)?|rename\\s+table)\\s+"
				+ tableRef
				+ "\\b",
				"i"),
			new EReg("\\brename\\s+table\\b[^;]*\\bto\\s+" + tableRef + "\\b", "i"),
			new EReg("\\bcreate\\s+(?:unique\\s+)?index\\b[^;]*\\bon\\s+" + tableRef + "\\b", "i"),
			new EReg("\\b(?:create\\s+(?:or\\s+replace\\s+)?view|alter\\s+view)\\s+" + tableRef + "\\b", "i")
		];
		for (pattern in patterns) {
			if (pattern.match(sqlText))
				return true;
		}
		return false;
	}

	/**
		Returns the sorted list of pre-existing dirty tables touched by any
		pending migration (`version > currentVersion`) (`schema.go:1198-1231`).

		@param migrations Ordered migration SQL entries for one lane.
		@param currentVersion Current cursor version for that lane.
		@param dirtyTables Pre-existing dirty table names.
		@return Sorted unique list of touched dirty table names.
	**/
	public static function pendingDirtyTablesForMigrations(migrations:Array<MigrationSqlEntry>, currentVersion:Int, dirtyTables:Array<String>):Array<String> {
		if (dirtyTables.length == 0)
			return [];
		final sortedDirty = dirtyTables.copy();
		sortedDirty.sort(compareUtf8);
		final touched = new Map<String, Bool>();
		for (mf in migrations) {
			if (mf.version <= currentVersion)
				continue;
			for (table in sortedDirty) {
				if (!touched.exists(table) && migrationSqlTouchesTable(mf.sql, table))
					touched.set(table, true);
			}
		}
		final result = [for (table in touched.keys()) table];
		result.sort(compareUtf8);
		return result;
	}

	/**
		Formats upstream `*schema.DirtyTablesError.Error()` (`dirty_tables_error.go:25-27`).

		@param tables Sorted list of dirty tables altered by pending migrations.
		@return Exact upstream error text.
	**/
	public static function formatDirtyTablesError(tables:Array<String>):String {
		return "pending schema migrations alter pre-existing dirty tables: "
			+ tables.join(", ")
			+ "; run 'bd dolt commit' to commit the working set at the current schema, then re-run the migration (gastownhall/beads#4566)";
	}

	/**
		Formats the non-strict open warning when `DirtyTablesError` is encountered
		on a read-only or working-set-reconcile open (`embeddeddolt/store.go:436-449`).

		@param dirtyErrorText Output of `formatDirtyTablesError`.
		@param isReconcile `true` for `openWorkingSetReconcile`, `false` for `openReadOnlyCommand`.
		@return Exact multi-line stderr warning text.
	**/
	public static function formatDirtyTablesReadOnlyWarning(dirtyErrorText:String, isReconcile:Bool):String {
		if (isReconcile) {
			return 'Warning: $dirtyErrorText\n' + "  Committing the working set at the current schema; when it completes,\n" + "  re-run 'bd migrate'.\n";
		}
		return 'Warning: $dirtyErrorText\n'
			+ "  Continuing without migrating. Run 'bd dolt commit' to commit the\n"
			+ "  working set at the current schema, then re-run 'bd migrate'.\n";
	}

	/**
		Validates the branch argument for `bd migrate sync <branch>`
		(`cmd/bd/migrate.go:663-675`): trims whitespace, rejects empty strings
		and any embedded space, tab, or newline.

		@param branch Raw CLI branch argument.
		@return `Success(trimmedBranch)` or `Failure("Branch name cannot be empty or contain whitespace")`.
	**/
	public static function validateSyncBranch(branch:String):StoreResult<String> {
		final trimmed = goTrimSpace(branch);
		if (trimmed == "" || trimmed.indexOf(" ") >= 0 || trimmed.indexOf("\t") >= 0 || trimmed.indexOf("\n") >= 0)
			return Failure("Branch name cannot be empty or contain whitespace");
		return Success(trimmed);
	}

	/**
		Safely truncates an identifier to at most `maxLen` characters (`cmd/bd/migrate.go:281-286`).

		@param id Identifier string.
		@param maxLen Maximum prefix length.
		@return Truncated identifier.
	**/
	public static function truncateId(id:String, maxLen:Int):String {
		if (id.length <= maxLen)
			return id;
		return id.substr(0, maxLen);
	}

	/**
		Formats the stored `repo_id` for display in `bd migrate --update-repo-id`
		(`cmd/bd/migrate.go:368-371`): returns the first 8 characters only when
		`oldRepoId.length >= 8`, otherwise `"none"`.

		@param oldRepoId Previously stored `metadata.repo_id` value.
		@return 8-character prefix or `"none"`.
	**/
	public static function displayOldRepoId(oldRepoId:String):String {
		return oldRepoId.length >= 8 ? oldRepoId.substr(0, 8) : "none";
	}

	/**
		Returns the stderr propagation warning when `bd migrate --update-repo-id`
		replaces an existing repository ID with a different path-derived ID, or
		`""` when no warning applies (`cmd/bd/migrate.go:306-313`).

		@param oldRepoId Existing stored `repo_id` (`""` on bootstrap).
		@param newRepoId Newly computed `repo_id`.
		@param source Derivation source (`"remote"` or `"path"`).
		@return Multi-line warning string ending in `\n`, or `""`.
	**/
	public static function pathHashRepoIdStampNotice(oldRepoId:String, newRepoId:String, source:String):String {
		if (oldRepoId == "" || oldRepoId == newRepoId || source != REPO_ID_SOURCE_PATH)
			return "";
		return "Warning: stamping a path-hash repository ID (this checkout has no origin remote).\n"
			+ "It is local to this host but will propagate to every clone on the next sync.\n"
			+ "On a synced clone, keep the stored ID instead (see 'bd doctor').\n";
	}

	/**
		Detects the disallowed `--force` + preview flag (`--dry-run` or `--inspect`)
		combination on `bd migrate` / `bd migrate schema` (`cmd/bd/main.go:1395-1404`).

		@param isMigrateOrSchema `true` for `bd migrate` or `bd migrate schema`.
		@param force Whether `--force` was set.
		@param dryRun Whether `--dry-run` was set.
		@param inspect Whether `--inspect` was set.
		@return Conflicting flag name (`"dry-run"` or `"inspect"`), or `null`.
	**/
	public static function forcedMigratePreviewConflict(isMigrateOrSchema:Bool, force:Bool, dryRun:Bool, inspect:Bool):Null<String> {
		if (!isMigrateOrSchema || !force)
			return null;
		if (dryRun)
			return "dry-run";
		if (inspect)
			return "inspect";
		return null;
	}

	/**
		Formats the exact error message when `--force` is combined with
		`--dry-run` or `--inspect` (`cmd/bd/main.go:1402`).

		@param previewFlag Conflicting flag name (`"dry-run"` or `"inspect"`).
		@return Exact error text (without leading `"Error: "`).
	**/
	public static function forcedMigratePreviewError(previewFlag:String):String {
		return '--force cannot be combined with --$previewFlag: opening the store with the gate overridden applies pending migrations before the preview runs';
	}

	/**
		Builds the pure `bd migrate --inspect` state and warnings list
		(`cmd/bd/migrate.go:470-555`).

		@param input Database presence, version, counts, prefix, and diagnostic hint.
		@return Normalized `MigrateInspectPlan`.
	**/
	public static function buildInspectPlan(input:MigrateInspectInput):MigrateInspectPlan {
		if (!input.dbExists) {
			return {
				dbExists: false,
				schemaVersion: "missing",
				issueCount: 0,
				issuePrefix: "",
				missingConfig: [],
				warnings: ['Database does not exist - ${input.diagHint}']
			};
		}
		final missingConfig = new Array<String>();
		final warnings = new Array<String>();
		if (input.issueCount > 0 && input.issuePrefix == "") {
			missingConfig.push("issue_prefix");
			warnings.push('issue_prefix config not set - may break commands after migration (detected: ${input.detectedPrefix})');
		}
		if (input.schemaVersion != CURRENT_BD_VERSION)
			warnings.push('schema version mismatch (current: ${input.schemaVersion}, expected: $CURRENT_BD_VERSION)');
		return {
			dbExists: true,
			schemaVersion: input.schemaVersion,
			issueCount: input.issueCount,
			issuePrefix: input.issuePrefix,
			missingConfig: missingConfig,
			warnings: warnings
		};
	}

	/** Renders `bd migrate --json` when no Dolt database exists (`migrate.go:115-118`). */
	public static function renderMigrateNoDatabasesJson():String {
		return renderSortedRootObject([
			{key: "message", value: MJStr("No Dolt database found in .beads/")},
			{key: "status", value: MJStr("no_databases")}
		]);
	}

	/** Renders `bd migrate --json` when metadata is already current (`migrate.go:134-137`). */
	public static function renderMigrateCurrentJson(version:String = CURRENT_BD_VERSION):String {
		return renderSortedRootObject([
			{key: "message", value: MJStr('Dolt database already at version $version')},
			{key: "status", value: MJStr("current")}
		]);
	}

	/** Renders `bd migrate --dry-run --json` (`migrate.go:146-157`). */
	public static function renderMigrateDryRunJson(needsVersionUpdate:Bool, currentVersion:String, targetVersion:String, needsRepoId:Bool,
			needsCloneId:Bool):String {
		final entries:Array<{key:String, value:MigrateJsonValue}> = [
			{key: "dry_run", value: MJBool(true)},
			{key: "needs_clone_id", value: MJBool(needsCloneId)},
			{key: "needs_repo_id", value: MJBool(needsRepoId)},
			{key: "needs_version_update", value: MJBool(needsVersionUpdate)}
		];
		if (needsVersionUpdate) {
			entries.push({key: "current_version", value: MJStr(currentVersion)});
			entries.push({key: "target_version", value: MJStr(targetVersion)});
		}
		return renderSortedRootObject(entries);
	}

	/** Renders `bd migrate --json` after updating Dolt metadata (`migrate.go:266-274`). */
	public static function renderMigrateSuccessJson(database:String, version:String, versionUpdated:Bool, repoIdSet:Bool, cloneIdSet:Bool):String {
		return renderSortedRootObject([
			{key: "backend", value: MJStr("dolt")},
			{key: "clone_id_set", value: MJBool(cloneIdSet)},
			{key: "current_database", value: MJStr(database)},
			{key: "repo_id_set", value: MJBool(repoIdSet)},
			{key: "status", value: MJStr("success")},
			{key: "version", value: MJStr(version)},
			{key: "version_updated", value: MJBool(versionUpdated)}
		]);
	}

	/** Renders `bd migrate --inspect --json` (`migrate.go:471-485, 543-558`). */
	public static function renderMigrateInspectJson(plan:MigrateInspectPlan):String {
		final configEntries = new Array<{key:String, value:MigrateJsonValue}>();
		if (plan.issuePrefix != "")
			configEntries.push({key: "issue_prefix", value: MJStr(plan.issuePrefix)});
		final currentState = MJObj([
			{key: "config", value: MJObj(configEntries)},
			{key: "db_exists", value: MJBool(plan.dbExists)},
			{key: "issue_count", value: MJInt(plan.issueCount)},
			{key: "missing_config", value: MJArr([for (k in plan.missingConfig) MJStr(k)])},
			{key: "schema_version", value: MJStr(plan.schemaVersion)}
		]);
		return renderSortedRootObject([
			{key: "current_state", value: currentState},
			{key: "invariants_to_check", value: MJArr([])},
			{key: "registered_migrations", value: MJNull},
			{key: "warnings", value: MJArr([for (w in plan.warnings) MJStr(w)])}
		]);
	}

	/** Renders `bd migrate --update-repo-id --dry-run --json` (`migrate.go:375-379`). */
	public static function renderMigrateUpdateRepoIdDryRunJson(oldDisplay:String, newDisplay:String):String {
		return renderSortedRootObject([
			{key: "dry_run", value: MJBool(true)},
			{key: "new_repo_id", value: MJStr(newDisplay)},
			{key: "old_repo_id", value: MJStr(oldDisplay)}
		]);
	}

	/** Renders `bd migrate --update-repo-id --json` (`migrate.go:436-445`). */
	public static function renderMigrateUpdateRepoIdSuccessJson(oldDisplay:String, newDisplay:String, source:String, includePathHashWarning:Bool):String {
		final entries:Array<{key:String, value:MigrateJsonValue}> = [
			{key: "new_repo_id", value: MJStr(newDisplay)},
			{key: "old_repo_id", value: MJStr(oldDisplay)},
			{key: "repo_id_source", value: MJStr(source)},
			{key: "status", value: MJStr("success")}
		];
		if (includePathHashWarning)
			entries.push({key: "warning", value: MJStr(PATH_HASH_JSON_WARNING)});
		return renderSortedRootObject(entries);
	}

	/** Renders `bd migrate schema --json` (`migrate.go:647-651`). */
	public static function renderMigrateSchemaJson(applied:Int, latestVersion:Int = LATEST_SCHEMA_VERSION):String {
		final status = applied > 0 ? "applied" : "current";
		return renderSortedRootObject([
			{key: "applied", value: MJInt(applied)},
			{key: "latest_version", value: MJInt(latestVersion)},
			{key: "status", value: MJStr(status)}
		]);
	}

	/** Renders `bd migrate sync <branch> --dry-run --json` (`migrate.go:701-706`). */
	public static function renderMigrateSyncDryRunJson(previous:String, branch:String):String {
		return renderSortedRootObject([
			{key: "branch", value: MJStr(branch)},
			{key: "changed", value: MJBool(previous != branch)},
			{key: "dry_run", value: MJBool(true)},
			{key: "previous", value: MJStr(previous)}
		]);
	}

	/** Renders `bd migrate sync <branch> --json` when unchanged (`migrate.go:719-723`). */
	public static function renderMigrateSyncNoopJson(branch:String):String {
		return renderSortedRootObject([
			{key: "branch", value: MJStr(branch)},
			{key: "message", value: MJStr("sync.branch already set to this value")},
			{key: "status", value: MJStr("noop")}
		]);
	}

	/** Renders `bd migrate sync <branch> --json` on update (`migrate.go:746-751`). */
	public static function renderMigrateSyncSuccessJson(previous:String, branch:String):String {
		return renderSortedRootObject([
			{key: "branch", value: MJStr(branch)},
			{key: "message", value: MJStr("Enabled separate branch workflow")},
			{key: "previous", value: MJStr(previous)},
			{key: "status", value: MJStr("success")}
		]);
	}

	/**
		Renders a structured `bd migrate` error JSON object printed to stdout
		followed by `SilentExit` (exit 1) (`migrate.go:77-83, 628-634, 666-672`).

		@param code Machine error code (e.g. `"invalid_branch"`, `"schema_migration_failed"`).
		@param message Human error detail.
		@return Pretty JSON with alphabetically sorted keys and `"schema_version": 1`.
	**/
	public static function renderMigrateErrorJson(code:String, message:String):String {
		return renderSortedRootObject([{key: "error", value: MJStr(code)}, {key: "message", value: MJStr(message)}]);
	}

	/** Adds `"schema_version": 1`, sorts all object keys alphabetically, and encodes pretty JSON. */
	static function renderSortedRootObject(entries:Array<{key:String, value:MigrateJsonValue}>):String {
		final all = entries.copy();
		all.push({key: "schema_version", value: MJInt(1)});
		return encodeJson(MJObj(all), "") + "\n";
	}

	/**
		Encodes one `MigrateJsonValue` with 2-space indent, sorted object keys,
		and Go `encoding/json` HTML escaping (`<`, `>`, `&`, `U+2028`, `U+2029`)
		for both JSON string values and object keys.

		@param value JSON AST value to serialize.
		@param indent Current indentation prefix (defaults to `""`).
		@return Pretty-printed Go-compatible JSON text.
	**/
	public static function encodeJson(value:MigrateJsonValue, indent:String = ""):String {
		final inner = indent + "  ";
		return switch value {
			case MJStr(text):
				escapeVersionJsonHtml(Json.stringify(text));
			case MJInt(num):
				Std.string(num);
			case MJBool(flag):
				flag ? "true" : "false";
			case MJNull:
				"null";
			case MJArr(items):
				items.length == 0 ? "[]" : "[\n" + [for (item in items) inner + encodeJson(item, inner)].join(",\n")
					+ "\n"
					+ indent
					+ "]";
			case MJObj(entries):
				if (entries.length == 0) {
					"{}";
				} else {
					final sorted = entries.copy();
					sorted.sort((left, right) -> compareUtf8(left.key, right.key));
					"{\n" + [
						for (entry in sorted)
							inner + escapeVersionJsonHtml(Json.stringify(entry.key)) + ": " + encodeJson(entry.value, inner)
					].join(",\n") + "\n" + indent + "}";
				}
		};
	}

	/** Deterministic byte/lexicographic comparator matching Go `sort.Strings`. */
	static function compareUtf8(left:String, right:String):Int {
		return left < right ? -1 : left > right ? 1 : 0;
	}
}
