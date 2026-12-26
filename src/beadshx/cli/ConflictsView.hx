package beadshx.cli;

import beadshx.remote.ConflictResolutionRules;
import beadshx.remote.ConflictResolutionRules.ConflictFieldValue;
import beadshx.remote.ConflictResolutionRules.ConflictTableEntry;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.SyncLoopRules.SyncConstraintViolation;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;
import haxe.Json;

/**
	Pure target-neutral Cobra help pages, JSON encoders, and human output
	renderers for `bd conflicts`, `bd conflicts list`, `bd conflicts show`, and
	`bd conflicts resolve` (`cmd/bd/conflicts.go`, `beadshx-m13-06`).

	Why: isolating every help page, JSON payload shape (both legacy
	`schema_version` mode and `BD_JSON_ENVELOPE=1`), and human conflict/blocker
	formatter in zero-I/O Haxe allows exact verification under pure `--interp`
	unit tests.
**/
final class ConflictsView {
	/** Shared resolution hint emitted by `conflicts list` and `conflicts show` (`cmd/bd/conflicts.go:31`). */
	public static inline final CONFLICTS_RESOLVE_HINT = "Resolve with: bd conflicts resolve <issue-id> --ours|--theirs";

	// =========================================================================
	// Cobra Help Pages (`cmd/bd/conflicts.go`)
	// =========================================================================

	/** Renders `bd conflicts --help` and bare `bd conflicts` (`cmd/bd/conflicts.go:33-49`). */
	public static function conflictsGroupHelp(globalFlags:String):String {
		return [
			"Inspect and resolve the merge conflicts sitting in the working set.",
			"",
			"Conflicts appear when a pull or merge brought in changes that collide with",
			"local ones and could not be settled automatically. These commands present them",
			"per issue and per field, and resolve them without the raw dolt CLI.",
			"",
			"Examples:",
			"  bd conflicts list                          # which tables and issues are conflicted",
			"  bd conflicts show                          # every conflicted row, field by field",
			"  bd conflicts show bd-1234                  # one issue",
			"  bd conflicts resolve bd-1234 --ours        # keep our side of one issue",
			"  bd conflicts resolve --all --theirs        # take their side of everything",
			"",
			"Usage:",
			"  bd conflicts [command]",
			"",
			"Available Commands:",
			"  list        List tables and issues with live merge conflicts",
			"  resolve     Resolve merge conflicts with --ours or --theirs",
			"  show        Show conflicted rows field by field (base/ours/theirs)",
			"",
			"Flags:",
			"  -h, --help   help for conflicts",
			""
		].join("\n") + "\n" + globalFlags + "\nUse \"bd conflicts [command] --help\" for more information about a command.\n";
	}

	/** Renders `bd conflicts list --help` (`cmd/bd/conflicts.go:63-68`). */
	public static function conflictsListHelp(globalFlags:String):String {
		return [
			"List tables and issues with live merge conflicts",
			"",
			"Usage:",
			"  bd conflicts list [flags]",
			"",
			"Flags:",
			"  -h, --help   help for list",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd conflicts show --help` (`cmd/bd/conflicts.go:153-163, 765-766`). */
	public static function conflictsShowHelp(globalFlags:String):String {
		return [
			"Show each conflicted row with its fields side by side.",
			"",
			"Only fields where our side and their side disagree are shown; --all-fields",
			"shows every column. Without an issue ID, every conflicted row of every",
			"conflicted table is shown.",
			"",
			"Usage:",
			"  bd conflicts show [<issue-id>] [flags]",
			"",
			"Flags:",
			"      --all-fields     Show every column, not just the fields that diverged",
			"  -h, --help           help for show",
			"      --table string   Restrict to one conflicted table (default: all)",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd conflicts resolve --help` (`cmd/bd/conflicts.go:224-245, 768-774`). */
	public static function conflictsResolveHelp(globalFlags:String):String {
		return [
			"Resolve live merge conflicts, then conclude the merge with a commit.",
			"",
			"Named issue IDs are resolved row by row, leaving every other conflicted row",
			"alone. --all resolves whole tables at once (dolt's own table-level",
			"resolution). The merge is committed only once NO conflicts remain, so a",
			"partial resolution leaves the merge open for the next pass.",
			"",
			"Row-by-row resolution requires the row to exist on both sides: when one side",
			"deleted it, resolve that table wholesale or edit the row directly.",
			"",
			"Examples:",
			"  bd conflicts resolve bd-1234 --ours              # keep our side of one issue",
			"  bd conflicts resolve bd-1234 bd-5678 --theirs    # take their side of two",
			"  bd conflicts resolve --all --ours                # every conflicted table",
			"  bd conflicts resolve --all --table config --theirs",
			"  bd conflicts resolve --conclude                  # commit an already-resolved merge",
			"",
			"Usage:",
			"  bd conflicts resolve [<issue-id>...] [flags]",
			"",
			"Flags:",
			"      --all               Resolve whole tables instead of named issues",
			"      --conclude          Commit a merge whose conflicts are already resolved",
			"  -h, --help              help for resolve",
			"      --no-commit         Resolve without committing the merge",
			"      --ours              Keep our side",
			"      --strategy string   Resolution strategy: ours|theirs",
			"      --table string      Table to resolve (default: issues)",
			"      --theirs            Take their side",
			""
		].join("\n") + "\n" + globalFlags;
	}

	// =========================================================================
	// JSON Renderers (`cmd/bd/conflicts.go`)
	// =========================================================================

	/**
		Renders `bd conflicts list --json` (`cmd/bd/conflicts.go:110-120`).

		- In legacy mode (`!enveloped`): top-level map keys and all nested objects are
		  sorted alphabetically with `"schema_version": 1` included.
		- In envelope mode (`enveloped`): nested Go structs (`MergeBlockers`,
		  `tableOut`, `ConstraintViolation`) emit fields in exact Go declaration order
		  so `Application.wrapJsonDocument` produces byte-identical output under
		  `BD_JSON_ENVELOPE=1`.
	**/
	public static function renderConflictsListJson(total:Int, tables:Array<ConflictTableEntry>, blockers:SyncMergeBlockers, blockerErr:Null<String>,
			enveloped:Bool):String {
		final fields = new Array<String>();
		fields.push('  "blockers": ${renderMergeBlockersJson(blockers, "  ", enveloped)}');
		if (blockerErr != null)
			fields.push('  "blockers_error": ${Json.stringify(blockerErr)}');
		fields.push('  "conflicts": ${total}');
		if (!enveloped)
			fields.push('  "schema_version": 1');
		fields.push('  "tables": ${renderConflictTablesJson(tables, enveloped)}');
		return '{\n${fields.join(",\n")}\n}\n';
	}

	/**
		Renders `bd conflicts show --json` (`cmd/bd/conflicts.go:202-207`).

		Preserves upstream's subtle empty-slice serialization: `var matched []ConflictRow`
		stays `null` when `--all-fields` returns it unchanged, while `filterShownFields`
		with `allFields == false` allocates an empty slice that serializes as `[]`.
	**/
	public static function renderConflictsShowJson(rows:Array<ParsedConflictRow>, allFields:Bool, enveloped:Bool):String {
		final shown = ConflictResolutionRules.filterShownFields(rows, allFields);
		final rowsJson = if (shown.length == 0) {
			allFields ? "null" : "[]";
		} else {
			final items = [for (r in shown) renderConflictRowJson(r, allFields, enveloped)];
			'[\n${items.join(",\n")}\n  ]';
		};
		final fields = new Array<String>();
		fields.push('  "conflicts": ${rows.length}');
		fields.push('  "rows": ${rowsJson}');
		if (!enveloped)
			fields.push('  "schema_version": 1');
		return '{\n${fields.join(",\n")}\n}\n';
	}

	/**
		Renders `bd conflicts resolve --json` (`cmd/bd/conflicts.go:348-357`).
		Note: unlike `conflicts list`, upstream always emits `"blockers_error"` (as `""`
		when `blockerErr == null`).
	**/
	public static function renderConflictsResolveJson(resolved:Int, strategy:String, remaining:Int, committed:Bool, blockers:SyncMergeBlockers,
			blockerErr:Null<String>, enveloped:Bool):String {
		final errText = blockerErr == null ? "" : blockerErr;
		final fields = new Array<String>();
		fields.push('  "blockers": ${renderMergeBlockersJson(blockers, "  ", enveloped)}');
		fields.push('  "blockers_error": ${Json.stringify(errText)}');
		fields.push('  "committed": ${committed ? "true" : "false"}');
		fields.push('  "remaining": ${remaining}');
		fields.push('  "resolved": ${resolved}');
		if (!enveloped)
			fields.push('  "schema_version": 1');
		fields.push('  "strategy": ${Json.stringify(strategy)}');
		return '{\n${fields.join(",\n")}\n}\n';
	}

	/**
		Renders `bd conflicts resolve --conclude --json` (`concludeJSON`,
		`cmd/bd/conflicts.go:522-533`).
	**/
	public static function renderConcludeJson(committed:Bool, blockers:SyncMergeBlockers, enveloped:Bool):String {
		final fields = new Array<String>();
		fields.push('  "blockers": ${renderMergeBlockersJson(blockers, "  ", enveloped)}');
		fields.push('  "committed": ${committed ? "true" : "false"}');
		fields.push('  "merging": ${blockers.merging ? "true" : "false"}');
		fields.push('  "remaining": 0');
		if (!enveloped)
			fields.push('  "schema_version": 1');
		return '{\n${fields.join(",\n")}\n}\n';
	}

	// =========================================================================
	// Human Renderers (`cmd/bd/conflicts.go`)
	// =========================================================================

	/**
		Renders `bd conflicts list` human stdout output (`cmd/bd/conflicts.go:121-150`).
		Any `blockerErr` warning is written separately to stderr by the command handler.
	**/
	public static function renderConflictsListHuman(total:Int, tables:Array<ConflictTableEntry>, blockers:SyncMergeBlockers,
			renderAccent:String->String):String {
		final buf = new StringBuf();
		if (total == 0) {
			if (ConflictResolutionRules.isMergeBlocked(blockers)) {
				buf.add("No conflicted rows.\n");
				buf.add(renderMergeBlockers(blockers, renderAccent));
			} else if (blockers.merging) {
				buf.add("No merge conflicts; a merge is open and resolved.\n");
				buf.add("Conclude it with: bd conflicts resolve --conclude\n");
			} else {
				buf.add("No merge conflicts.\n");
			}
			return buf.toString();
		}

		buf.add('\n${renderAccent("!!")} ${total} live merge conflict(s):\n\n');
		for (t in tables) {
			buf.add('  ${renderAccent(t.table)} (${t.count})\n');
			for (k in t.keys)
				buf.add('    ${k}\n');
		}
		buf.add(renderMergeBlockers(blockers, renderAccent));
		buf.add('\nInspect with: bd conflicts show [<issue-id>]\n${CONFLICTS_RESOLVE_HINT}\n\n');
		return buf.toString();
	}

	/**
		Renders `bd conflicts show` human stdout output (`cmd/bd/conflicts.go:208-221, 712-733`).
	**/
	public static function renderConflictsShowHuman(rows:Array<ParsedConflictRow>, wantKey:String, allFields:Bool, renderAccent:String->String):String {
		if (rows.length == 0) {
			if (wantKey != "")
				return 'No live merge conflict for ${wantKey}.\n';
			return "No merge conflicts.\n";
		}
		final buf = new StringBuf();
		for (r in rows)
			buf.add(renderConflictRowHuman(r, allFields, renderAccent));
		buf.add('${CONFLICTS_RESOLVE_HINT}\n\n');
		return buf.toString();
	}

	/** Renders one conflicted row for human inspection (`printConflictRow`, `cmd/bd/conflicts.go:712-733`). */
	public static function renderConflictRowHuman(row:ParsedConflictRow, allFields:Bool, renderAccent:String->String):String {
		final buf = new StringBuf();
		final key = row.key == "" ? "(unkeyed row)" : row.key;
		buf.add('\n${renderAccent(row.table)} ${key}  [${ConflictResolutionRules.conflictKind(row)}]\n');
		final fields = allFields ? row.fields : ConflictResolutionRules.differingFields(row.fields);
		if (fields.length == 0) {
			buf.add("  (no differing fields; the conflict is structural)\n");
			return buf.toString();
		}
		for (f in fields) {
			buf.add('  ${f.name}\n');
			buf.add('    base:   ${ConflictResolutionRules.conflictValueDisplay(f.base)}\n');
			buf.add('    ours:   ${ConflictResolutionRules.conflictValueDisplay(f.ours)}\n');
			buf.add('    theirs: ${ConflictResolutionRules.conflictValueDisplay(f.theirs)}\n');
		}
		buf.add("\n");
		return buf.toString();
	}

	/**
		Renders `bd conflicts resolve` human stdout output after resolving conflicts
		(`cmd/bd/conflicts.go:358-371`).
	**/
	public static function renderConflictsResolveHuman(resolved:Int, strategy:String, remaining:Int, committed:Bool, blockers:SyncMergeBlockers,
			renderAccent:String->String):String {
		final buf = new StringBuf();
		buf.add('Resolved ${resolved} conflict(s) using \'${strategy}\'.\n');
		if (remaining > 0) {
			buf.add('${remaining} conflict(s) remain; the merge is not committed yet.\nRun: bd conflicts list\n');
		} else if (committed) {
			buf.add("Merge committed. Push when ready: bd sync\n");
		} else if (ConflictResolutionRules.isMergeBlocked(blockers)) {
			buf.add(renderMergeBlockers(blockers, renderAccent));
		} else if (resolved == 0) {
			buf.add("Nothing was conflicted; no commit made.\n");
		} else {
			buf.add("All conflicts resolved; commit withheld. Conclude the merge with: bd conflicts resolve --conclude\n");
		}
		return buf.toString();
	}

	/**
		Renders non-row merge blockers (schema conflicts and constraint violations)
		and their manual recovery guidance (`writeMergeBlockers`, `cmd/bd/conflicts.go:614-643`).

		Returns `""` when nothing is blocking so callers can append unconditionally.
	**/
	public static function renderMergeBlockers(blockers:SyncMergeBlockers, renderAccent:String->String):String {
		if (!ConflictResolutionRules.isMergeBlocked(blockers))
			return "";
		final buf = new StringBuf();
		buf.add('\n${renderAccent("!!")} the merge cannot be committed yet:\n');
		for (t in blockers.schemaConflictTables)
			buf.add('  schema conflict: ${t}\n');
		for (v in blockers.constraintViolations)
			buf.add('  constraint violations: ${v.table} (${v.count})\n');
		buf.add("\nNeither class has an ours/theirs resolution — bd conflicts resolve cannot settle them.\n");
		if (blockers.schemaConflictTables.length > 0) {
			buf.add("  Schema conflicts:       abort the merge (dolt merge --abort), apply the peer's\n");
			buf.add("                          ALTER TABLE statements locally, then merge again\n");
		}
		if (blockers.constraintViolations.length > 0) {
			buf.add("  Constraint violations:  inspect dolt_constraint_violations_<table>, delete the offending rows,\n");
			if (blockers.schemaConflictTables.length > 0)
				buf.add("                          then re-inspect after aborting and re-merging the schema change\n");
			else
				buf.add("                          then conclude with: bd conflicts resolve --conclude\n");
		}
		return buf.toString();
	}

	/** Renders the stderr warning emitted when merge blockers could not be read. */
	public static function renderBlockerReadWarning(blockerErr:String):String {
		return 'Warning: could not read schema conflicts/constraint violations: ${blockerErr}\n';
	}

	// =========================================================================
	// Internal JSON helpers
	// =========================================================================

	static function renderMergeBlockersJson(blockers:SyncMergeBlockers, indent:String, structOrder:Bool):String {
		final inner = indent + "  ";
		final fields = new Array<String>();
		if (!structOrder) {
			if (blockers.constraintViolations.length > 0)
				fields.push('${inner}"constraint_violations": ${renderViolationsJson(blockers.constraintViolations, inner, false)}');
			fields.push('${inner}"merging": ${blockers.merging ? "true" : "false"}');
			if (blockers.schemaConflictTables.length > 0)
				fields.push('${inner}"schema_conflict_tables": ${renderStringArrayJson(blockers.schemaConflictTables, inner)}');
		} else {
			fields.push('${inner}"merging": ${blockers.merging ? "true" : "false"}');
			if (blockers.schemaConflictTables.length > 0)
				fields.push('${inner}"schema_conflict_tables": ${renderStringArrayJson(blockers.schemaConflictTables, inner)}');
			if (blockers.constraintViolations.length > 0)
				fields.push('${inner}"constraint_violations": ${renderViolationsJson(blockers.constraintViolations, inner, true)}');
		}
		return '{\n${fields.join(",\n")}\n${indent}}';
	}

	static function renderViolationsJson(items:Array<SyncConstraintViolation>, indent:String, structOrder:Bool):String {
		final itemIndent = indent + "  ";
		final fieldIndent = itemIndent + "  ";
		final objs = new Array<String>();
		for (v in items) {
			final f = if (!structOrder) {
				[
					'${fieldIndent}"count": ${v.count}',
					'${fieldIndent}"table": ${Json.stringify(v.table)}'
				];
			} else {
				[
					'${fieldIndent}"table": ${Json.stringify(v.table)}',
					'${fieldIndent}"count": ${v.count}'
				];
			};
			objs.push('${itemIndent}{\n${f.join(",\n")}\n${itemIndent}}');
		}
		return '[\n${objs.join(",\n")}\n${indent}]';
	}

	static function renderConflictTablesJson(tables:Array<ConflictTableEntry>, structOrder:Bool):String {
		if (tables.length == 0)
			return "[]";
		final objs = new Array<String>();
		for (t in tables) {
			final f = new Array<String>();
			if (!structOrder) {
				f.push('      "count": ${t.count}');
				if (t.keys.length > 0)
					f.push('      "keys": ${renderStringArrayJson(t.keys, "      ")}');
				f.push('      "table": ${Json.stringify(t.table)}');
			} else {
				f.push('      "table": ${Json.stringify(t.table)}');
				f.push('      "count": ${t.count}');
				if (t.keys.length > 0)
					f.push('      "keys": ${renderStringArrayJson(t.keys, "      ")}');
			}
			objs.push('    {\n${f.join(",\n")}\n    }');
		}
		return '[\n${objs.join(",\n")}\n  ]';
	}

	static function renderConflictRowJson(row:ParsedConflictRow, allFields:Bool, structOrder:Bool):String {
		final fieldsJson = if (row.fields.length == 0) {
			allFields ? "null" : "[]";
		} else {
			final fieldObjs = [for (f in row.fields) renderConflictFieldJson(f, structOrder)];
			'[\n${fieldObjs.join(",\n")}\n      ]';
		};
		final parts = new Array<String>();
		if (!structOrder) {
			parts.push('      "base_exists": ${row.baseExists ? "true" : "false"}');
			parts.push('      "fields": ${fieldsJson}');
			parts.push('      "key": ${Json.stringify(row.key)}');
			if (row.ourDiffType != "")
				parts.push('      "our_diff_type": ${Json.stringify(row.ourDiffType)}');
			parts.push('      "our_exists": ${row.ourExists ? "true" : "false"}');
			parts.push('      "table": ${Json.stringify(row.table)}');
			if (row.theirDiffType != "")
				parts.push('      "their_diff_type": ${Json.stringify(row.theirDiffType)}');
			parts.push('      "their_exists": ${row.theirExists ? "true" : "false"}');
		} else {
			parts.push('      "table": ${Json.stringify(row.table)}');
			parts.push('      "key": ${Json.stringify(row.key)}');
			if (row.ourDiffType != "")
				parts.push('      "our_diff_type": ${Json.stringify(row.ourDiffType)}');
			if (row.theirDiffType != "")
				parts.push('      "their_diff_type": ${Json.stringify(row.theirDiffType)}');
			parts.push('      "base_exists": ${row.baseExists ? "true" : "false"}');
			parts.push('      "our_exists": ${row.ourExists ? "true" : "false"}');
			parts.push('      "their_exists": ${row.theirExists ? "true" : "false"}');
			parts.push('      "fields": ${fieldsJson}');
		}
		return '    {\n${parts.join(",\n")}\n    }';
	}

	static function renderConflictFieldJson(field:ConflictFieldValue, structOrder:Bool):String {
		final baseVal = field.base == null ? "null" : Json.stringify(field.base);
		final oursVal = field.ours == null ? "null" : Json.stringify(field.ours);
		final theirsVal = field.theirs == null ? "null" : Json.stringify(field.theirs);
		final parts = if (!structOrder) {
			[
				'          "base": ${baseVal}',
				'          "name": ${Json.stringify(field.name)}',
				'          "ours": ${oursVal}',
				'          "theirs": ${theirsVal}'
			];
		} else {
			[
				'          "name": ${Json.stringify(field.name)}',
				'          "base": ${baseVal}',
				'          "ours": ${oursVal}',
				'          "theirs": ${theirsVal}'
			];
		};
		return '        {\n${parts.join(",\n")}\n        }';
	}

	static function renderStringArrayJson(items:Array<String>, indent:String):String {
		final elemIndent = indent + "  ";
		final rendered = [for (item in items) '${elemIndent}${Json.stringify(item)}'];
		return '[\n${rendered.join(",\n")}\n${indent}]';
	}
}
