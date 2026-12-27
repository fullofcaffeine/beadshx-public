package beadshx.remote;

import beadshx.remote.DoltRemoteRules.ConflictRow;
import beadshx.remote.SyncLoopRules.SyncMergeBlockers;

/**
	One column of a conflicted table row presented across base, ours, and theirs
	sides (`storage.ConflictFieldValue`, `internal/storage/version_control.go:32-37`).

	A `null` value means that side has no value for the field: either the side
	deleted (or never had) the row, or the SQL column itself is `NULL` there.
**/
typedef ConflictFieldValue = {
	final name:String;
	final base:Null<String>;
	final ours:Null<String>;
	final theirs:Null<String>;
}

/**
	One live conflicted row of one Dolt table presented as structured per-field
	entries rather than raw `base_`/`our_`/`their_` columns (`storage.ConflictRow`,
	`internal/storage/version_control.go:41-58`).
**/
typedef ParsedConflictRow = {
	final table:String;
	final key:String;
	final ourDiffType:String;
	final theirDiffType:String;
	final baseExists:Bool;
	final ourExists:Bool;
	final theirExists:Bool;
	final fields:Array<ConflictFieldValue>;
}

/**
	One conflicted table summary returned by `bd conflicts list`, carrying its
	authoritative conflicted row count and best-effort row keys (`cmd/bd/conflicts.go:79-83`).
**/
typedef ConflictTableEntry = {
	final table:String;
	final count:Int;
	final keys:Array<String>;
}

/**
	Result of reading non-row merge blockers (`dolt_merge_status`,
	`dolt_schema_conflicts`, `dolt_constraint_violations`), preserving partial
	results alongside any diagnostic read error (`versioncontrolops.GetMergeBlockers`).
**/
typedef MergeBlockersReadResult = {
	final blockers:SyncMergeBlockers;
	final error:Null<String>;
}

/**
	Outcome of resolving the conflict resolution strategy from `--ours`,
	`--theirs`, and `--strategy` (`cmd/bd/conflicts.go:660-683`).
**/
enum StrategyResolution {
	/** Validated resolution strategy (`"ours"` or `"theirs"`). */
	StrategyResolved(strategy:String);

	/** Conflicting, missing, or unknown strategy flags. */
	StrategyError(message:String);
}

/**
	Decision returned by `ConflictResolutionRules.planConclude` for
	`bd conflicts resolve --conclude` (`cmd/bd/conflicts.go:417-450`).
**/
enum ConcludeAction {
	/** No live conflicts or blockers remain and a merge may be committed. */
	ConcludeCommit;

	/** `dolt_conflicts` still has unresolved rows; refuse to conclude. */
	ConcludeConflictsLive;

	/** Schema conflicts or constraint violations block the merge commit. */
	ConcludeBlocked;

	/** Merge status was readable and reports no open merge; report no-op. */
	ConcludeNothingToConclude;
}

/**
	Pure validation outcome for one row in per-issue conflict resolution
	(`versioncontrolops.resolveOneConflictRow`, `internal/storage/versioncontrolops/conflicts.go:373-405`).

	Why: per-row resolution MUST refuse delete/modify or missing-side rows so
	neither side is silently destroyed or resurrected without operator inspection.
**/
enum RowResolveValidation {
	/** Row exists on both sides and (for `theirs`) carries validated column names to update. */
	RowResolveValid(ourKey:String, theirColumns:Array<String>, theirValues:Array<Null<String>>);

	/** Row is not a safe modify/modify conflict or has invalid columns; refuse by name. */
	RowResolveRefused(message:String);
}

/**
	Outcome of executing per-row conflict resolution over a list of issue keys
	(`versioncontrolops.ResolveConflictRows`). Preserves how many rows resolved
	before an error so the CLI can report real partial state accurately.
**/
enum RowResolveOutcome {
	/** All requested rows resolved cleanly. */
	RowResolveSucceeded(resolved:Int);

	/** Resolution stopped after resolving `resolvedBeforeFailure` row(s). */
	RowResolveFailed(resolvedBeforeFailure:Int, message:String);
}

/**
	Pure target-neutral rules for live merge conflict discovery, field-level
	inspection, modify/modify-only row validation, commit gating, and merge
	conclusion (`cmd/bd/conflicts.go`, `internal/storage/versioncontrolops/conflicts.go`,
	`beadshx-m13-06`).

	Why: isolating every strategy check, flag validation rule, conflict-column
	parser, modify/modify guard, and commit/conclude decision in zero-I/O Haxe
	ensures exact parity with upstream and deterministic verification under
	pure Haxe `--interp` unit tests.
**/
final class ConflictResolutionRules {
	/** Strategy keeping our local side of conflicted rows (`dolt conflicts resolve --ours`). */
	public static inline final STRATEGY_OURS = "ours";

	/** Strategy taking their incoming side of conflicted rows (`dolt conflicts resolve --theirs`). */
	public static inline final STRATEGY_THEIRS = "theirs";

	/**
		Reports whether `table` supports row-by-row resolution (`versioncontrolops.SupportsRowResolve`,
		`internal/storage/versioncontrolops/conflicts.go:50-52, 74-78`). Only `issues` is supported.
	**/
	public static function supportsRowResolve(table:String):Bool {
		return rowKeyColumn(table) != null;
	}

	/**
		Returns the identifying key column for `table` when per-row resolution is
		supported (`"id"` for `"issues"`), or `null` for table-wide-only tables.
	**/
	public static function rowKeyColumn(table:String):Null<String> {
		return table == "issues" ? "id" : null;
	}

	/**
		Validates a Dolt conflict table or column SQL identifier before interpolating
		it into backticked SQL (`versioncontrolops.ValidateConflictTable`,
		`internal/storage/versioncontrolops/version_control.go:183-194`). Returns `null` when valid.
	**/
	public static function validateConflictTable(table:String):Null<String> {
		if (table == "")
			return "table name cannot be empty";
		if (table.length > 64)
			return "table name too long";
		if (!DoltRemoteRules.isValidSqlIdentifier(table))
			return 'invalid table name: ${table}';
		return null;
	}

	/**
		Validates a conflict resolution strategy strictly (`"ours"` or `"theirs"` only;
		`versioncontrolops.ValidateConflictStrategy`, `internal/storage/versioncontrolops/conflicts.go:65-72`).
		Returns `null` when valid.
	**/
	public static function validateConflictStrategyStrict(strategy:String):Null<String> {
		if (strategy == STRATEGY_OURS || strategy == STRATEGY_THEIRS)
			return null;
		return 'invalid strategy "${strategy}" (want "${STRATEGY_OURS}" or "${STRATEGY_THEIRS}")';
	}

	/**
		Resolves the effective resolution strategy from `--ours`, `--theirs`, and
		`--strategy` (`resolveStrategy`, `cmd/bd/conflicts.go:660-683`).
	**/
	public static function resolveStrategy(ours:Bool, theirs:Bool, strategyFlag:String):StrategyResolution {
		var picked = "";
		if (ours && theirs) {
			return StrategyError("pass --ours or --theirs, not both");
		} else if (ours) {
			picked = STRATEGY_OURS;
		} else if (theirs) {
			picked = STRATEGY_THEIRS;
		}
		if (strategyFlag != "") {
			if (picked != "" && picked != strategyFlag)
				return StrategyError('--strategy ${strategyFlag} contradicts --${picked}');
			picked = strategyFlag;
		}
		if (picked == "")
			return StrategyError("a resolution strategy is required: --ours or --theirs");
		final err = validateConflictStrategyStrict(picked);
		if (err != null)
			return StrategyError(err);
		return StrategyResolved(picked);
	}

	/**
		Rejects any flag or positional argument incompatible with `--conclude`
		(`concludeFlagConflict`, `cmd/bd/conflicts.go:465-474`). Returns `null` when valid.
	**/
	public static function concludeFlagConflict(ids:Array<String>, all:Bool, ours:Bool, theirs:Bool, strategy:String, table:String,
			noCommit:Bool):Null<String> {
		if (ids.length > 0 || all || ours || theirs || strategy != "" || table != "")
			return "--conclude takes no issue IDs, table or strategy: it commits an already-resolved merge";
		if (noCommit)
			return "--conclude and --no-commit are opposites";
		return null;
	}

	/**
		Validates the XOR target requirement for non-`--conclude` `bd conflicts resolve`:
		either named issue IDs or `--all`, never both and never neither (`cmd/bd/conflicts.go:267-269`).
	**/
	public static function validateResolveTarget(ids:Array<String>, all:Bool):Null<String> {
		if (all == (ids.length > 0))
			return "name the issue IDs to resolve, or pass --all (not both)";
		return null;
	}

	/**
		Reports whether `blockers` contains any schema conflicts or constraint
		violations that would make Dolt refuse a merge commit (`MergeBlockers.Blocked`,
		`internal/storage/version_control.go:103-105`).
	**/
	public static function isMergeBlocked(blockers:SyncMergeBlockers):Bool {
		return blockers.schemaConflictTables.length > 0 || blockers.constraintViolations.length > 0;
	}

	/**
		Returns an empty `SyncMergeBlockers` value representing no open merge and
		no schema conflicts or constraint violations.
	**/
	public static function emptyMergeBlockers():SyncMergeBlockers {
		return {
			merging: false,
			schemaConflictTables: [],
			constraintViolations: []
		};
	}

	/**
		Evaluates the resolve path's commit gate (`shouldCommitResolution`,
		`cmd/bd/conflicts.go:457-459`): commit only when this pass resolved at least
		one conflict, zero conflicts remain, `--no-commit` was not set, and no
		non-row merge blockers are outstanding.
	**/
	public static function shouldCommitResolution(resolved:Int, remaining:Int, noCommit:Bool, blockers:SyncMergeBlockers):Bool {
		return resolved > 0 && remaining == 0 && !noCommit && !isMergeBlocked(blockers);
	}

	/**
		Decides what `bd conflicts resolve --conclude` should do from the observed
		merge state (`planConclude`, `cmd/bd/conflicts.go:439-450`).

		Precedence is load-bearing: live row conflicts outrank non-row blockers,
		and blockers outrank "nothing to conclude" so a wedged merge is never
		reported as a no-op. "Nothing to conclude" requires readable merge status.
	**/
	public static function planConclude(remaining:Int, blockers:SyncMergeBlockers, blockerErr:Null<String>, haveStatus:Bool):ConcludeAction {
		if (remaining > 0)
			return ConcludeConflictsLive;
		if (isMergeBlocked(blockers))
			return ConcludeBlocked;
		if (haveStatus && blockerErr == null && !blockers.merging)
			return ConcludeNothingToConclude;
		return ConcludeCommit;
	}

	/**
		Reports whether `ours` and `theirs` disagree on a single field (`ConflictFieldValue.Differs`,
		`internal/storage/version_control.go:61-66`). SQL `NULL` (`null`) differs from
		any non-null string including `""`.
	**/
	public static function fieldDiffers(field:ConflictFieldValue):Bool {
		if (field.ours == null || field.theirs == null)
			return field.ours != field.theirs;
		return field.ours != field.theirs;
	}

	/**
		Returns a fresh array containing only the fields where `ours` and `theirs`
		disagree (`differingFields`, `cmd/bd/conflicts.go:701-709`).
	**/
	public static function differingFields(fields:Array<ConflictFieldValue>):Array<ConflictFieldValue> {
		final out = new Array<ConflictFieldValue>();
		for (f in fields) {
			if (fieldDiffers(f))
				out.push(f);
		}
		return out;
	}

	/**
		Returns rows with agreeing fields stripped unless `allFields` is true, without
		mutating `rows` or its entries (`filterShownFields`, `cmd/bd/conflicts.go:688-699`).
	**/
	public static function filterShownFields(rows:Array<ParsedConflictRow>, allFields:Bool):Array<ParsedConflictRow> {
		if (allFields)
			return rows;
		final out = new Array<ParsedConflictRow>();
		for (r in rows) {
			out.push({
				table: r.table,
				key: r.key,
				ourDiffType: r.ourDiffType,
				theirDiffType: r.theirDiffType,
				baseExists: r.baseExists,
				ourExists: r.ourExists,
				theirExists: r.theirExists,
				fields: differingFields(r.fields)
			});
		}
		return out;
	}

	/**
		Folds raw `dolt_conflicts_<table>` column names and scanned nullable string
		values into a structured `ParsedConflictRow` (`buildConflictRow`,
		`internal/storage/versioncontrolops/conflicts.go:151-198`).

		Splits `base_`, `our_`, and `their_` prefixes, filters out `diff_type` and
		`cardinality` metadata columns (capturing `ourDiffType`/`theirDiffType`),
		tracks side existence, and derives the best-effort row key (`issues.id` else
		first field carrying any non-null value).
	**/
	public static function buildConflictRow(table:String, cols:Array<String>, vals:Array<Null<String>>):ParsedConflictRow {
		var ourDiffType = "";
		var theirDiffType = "";
		var baseExists = false;
		var ourExists = false;
		var theirExists = false;

		final fieldNames = new Array<String>();
		final baseVals = new Array<Null<String>>();
		final ourVals = new Array<Null<String>>();
		final theirVals = new Array<Null<String>>();
		final index = new Map<String, Int>();

		for (i in 0...cols.length) {
			final split = DoltRemoteRules.splitConflictColumn(cols[i]);
			if (split == null)
				continue;
			var v:Null<String> = null;
			if (i < vals.length) {
				final cell = vals[i];
				if (cell != null)
					v = cell;
			}
			if (DoltRemoteRules.isConflictMetaSuffix(split.field)) {
				if (split.field == "diff_type" && v != null) {
					if (split.side == "our")
						ourDiffType = v;
					else if (split.side == "their")
						theirDiffType = v;
				}
				continue;
			}
			var pos:Int;
			if (index.exists(split.field)) {
				pos = index.get(split.field);
			} else {
				pos = fieldNames.length;
				index.set(split.field, pos);
				fieldNames.push(split.field);
				baseVals.push(null);
				ourVals.push(null);
				theirVals.push(null);
			}
			switch split.side {
				case "base":
					baseVals[pos] = v;
					if (v != null)
						baseExists = true;
				case "our":
					ourVals[pos] = v;
					if (v != null)
						ourExists = true;
				case "their":
					theirVals[pos] = v;
					if (v != null)
						theirExists = true;
				case _:
			}
		}

		final frozenFields:Array<ConflictFieldValue> = [
			for (i in 0...fieldNames.length)
				{
					name: fieldNames[i],
					base: baseVals[i],
					ours: ourVals[i],
					theirs: theirVals[i]
				}
		];
		final key = conflictRowKey(table, frozenFields);

		return {
			table: table,
			key: key,
			ourDiffType: ourDiffType,
			theirDiffType: theirDiffType,
			baseExists: baseExists,
			ourExists: ourExists,
			theirExists: theirExists,
			fields: frozenFields
		};
	}

	/**
		Picks the display key identifying one conflicted row (`conflictRowKey`,
		`internal/storage/versioncontrolops/conflicts.go:203-219`): the table's
		registered key column (`issues.id`) when present, else the first field
		carrying any non-null value across `[ours, theirs, base]`.
	**/
	public static function conflictRowKey(table:String, fields:Array<ConflictFieldValue>):String {
		final keyCol = rowKeyColumn(table);
		for (f in fields) {
			if (keyCol != null && f.name != keyCol)
				continue;
			if (f.ours != null)
				return f.ours;
			if (f.theirs != null)
				return f.theirs;
			if (f.base != null)
				return f.base;
			if (keyCol != null)
				return "";
		}
		return "";
	}

	/**
		Names the conflict class for human display (`conflictKind`,
		`cmd/bd/conflicts.go:737-750`).
	**/
	public static function conflictKind(row:ParsedConflictRow):String {
		if (!row.ourExists && !row.theirExists)
			return "both sides deleted";
		if (!row.ourExists)
			return "we deleted / they modified";
		if (!row.theirExists)
			return "we modified / they deleted";
		if (!row.baseExists)
			return "both sides added";
		return "both sides modified";
	}

	/**
		Renders one field value for human output, distinguishing SQL `NULL`
		(`"(null)"`) from an empty string (`"\"\""`) and escaping embedded newlines
		(`conflictValue`, `cmd/bd/conflicts.go:753-762`).
	**/
	public static function conflictValueDisplay(value:Null<String>):String {
		if (value == null)
			return "(null)";
		final escaped = StringTools.replace(value, "\n", "\\n");
		if (escaped == "")
			return '""';
		return escaped;
	}

	/**
		Validates a raw conflict row before applying per-row `--ours` or `--theirs`
		resolution (`resolveOneConflictRow`, `internal/storage/versioncontrolops/conflicts.go:373-405`).

		Enforces the modify/modify-only safety invariant: refuses rows where either
		`our_<keyCol>` or `their_<keyCol>` is absent or SQL `NULL` (delete/modify or
		missing-side conflicts) so row-level resolution can never silently destroy or
		resurrect issue history. For `--theirs`, also extracts and SQL-validates all
		`their_*` data columns (excluding metadata and `keyCol`).
	**/
	public static function validateRowResolveModifyModify(table:String, keyCol:String, key:String, strategy:String, raw:ConflictRow):RowResolveValidation {
		final ourKeyCell = DoltRemoteRules.conflictRowValue(raw, "our", keyCol);
		final theirKeyCell = DoltRemoteRules.conflictRowValue(raw, "their", keyCol);
		if (!ourKeyCell.has || !theirKeyCell.has)
			return RowResolveRefused('conflict table dolt_conflicts_${table} has no our_${keyCol}/their_${keyCol} column');

		if (ourKeyCell.value == null || theirKeyCell.value == null) {
			return RowResolveRefused('conflict for ${table} ${key} is not a modify/modify conflict (one side has no row); '
				+ 'resolve it with a whole-table strategy or edit the row directly');
		}

		final theirCols = new Array<String>();
		final theirVals = new Array<Null<String>>();
		if (strategy == STRATEGY_THEIRS) {
			for (i in 0...raw.cols.length) {
				final split = DoltRemoteRules.splitConflictColumn(raw.cols[i]);
				if (split == null || split.side != "their" || DoltRemoteRules.isConflictMetaSuffix(split.field) || split.field == keyCol)
					continue;
				final colErr = validateConflictTable(split.field);
				if (colErr != null)
					return RowResolveRefused('refusing to write unexpected column "${split.field}" of ${table}: ${colErr}');
				theirCols.push(split.field);
				var theirVal:Null<String> = null;
				if (i < raw.vals.length) {
					final cell = raw.vals[i];
					if (cell != null)
						theirVal = cell;
				}
				theirVals.push(theirVal);
			}
			if (theirCols.length == 0)
				return RowResolveRefused('conflict for ${table} ${key} carries no their_* data columns');
		}

		return RowResolveValid(ourKeyCell.value, theirCols, theirVals);
	}
}
