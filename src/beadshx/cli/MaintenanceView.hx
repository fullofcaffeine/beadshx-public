package beadshx.cli;

import beadshx.cli.TerminalStyles;
import beadshx.diagnostic.Diagnostic;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.commandOwnedError;
import beadshx.diagnostic.Diagnostic.handleErrorWithHintRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.MaintenanceRules;
import beadshx.store.MaintenanceRules.CompactPlan;
import beadshx.store.MaintenanceRules.GcDoltInfo;
import beadshx.store.MaintenanceRules.GcPhaseSummary;
import beadshx.store.MaintenanceRules.SweepResultData;
import beadshx.store.MaintenanceRules.SweepSkips;
import beadshx.store.MaintenanceRules.SweepTier;
import haxe.Int64;
import haxe.Json;

/** Server and proxied sweep routes stay refused until proxied maintenance RPCs land. */
final PURGE_ROUTE_UNAVAILABLE = "purge is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied prune routes stay refused until proxied maintenance RPCs land. */
final PRUNE_ROUTE_UNAVAILABLE = "prune is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied compact routes stay refused until proxied maintenance RPCs land. */
final COMPACT_ROUTE_UNAVAILABLE = "compact is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied gc routes stay refused until proxied maintenance RPCs land. */
final GC_ROUTE_UNAVAILABLE = "gc is not available yet for server-mode or proxied workspaces in this build";

/** Server-mode `bd admin cleanup` stays refused until server maintenance RPCs land. */
final ADMIN_CLEANUP_ROUTE_UNAVAILABLE = "admin cleanup is not available yet for server-mode workspaces in this build";

/** Proxied-server `bd admin compact --dolt` stays refused until proxied GC RPCs land. */
final ADMIN_COMPACT_DOLT_PROXIED_UNAVAILABLE = "admin compact --dolt is not available yet for proxied-server workspaces in this build";

/** Semantic LLM compaction modes (`--stats`, `--analyze`, `--apply`, `--auto`) belong to Slice 2. */
final ADMIN_COMPACT_SEMANTIC_UNAVAILABLE = "admin compact semantic modes (--stats, --analyze, --apply, --auto) are not available yet in this build";

/**
	Presentation parameters shared between `bd purge` and `bd prune`
	(`purgeScope`, `cmd/bd/purge.go:18-43`).
**/
typedef SweepScope = {
	final cmdName:String;
	final pastTense:String;
	final countKey:String;
	final dryRunCountKey:String;
	final subjectNoun:String;
	final tier:SweepTier;
	final reportsReferences:Bool;
}

/**
	Pure target-neutral views, JSON formatters, error-stream formatters, and
	help pages for `bd purge`, `bd prune`, `bd compact`, `bd gc`, `bd admin`,
	`bd admin cleanup`, and `bd admin compact`.
**/
final class MaintenanceView {
	/** Presentation scope for `bd purge` (ephemeral wisps, omits reference keys). */
	public static final PURGE_SCOPE:SweepScope = {
		cmdName: "purge",
		pastTense: "purged",
		countKey: "purged_count",
		dryRunCountKey: "purge_count",
		subjectNoun: "closed ephemeral bead",
		tier: SweepEphemeral,
		reportsReferences: false
	};

	/** Presentation scope for `bd prune` (durable issues, always reports reference keys). */
	public static final PRUNE_SCOPE:SweepScope = {
		cmdName: "prune",
		pastTense: "pruned",
		countKey: "pruned_count",
		dryRunCountKey: "prune_count",
		subjectNoun: "closed bead",
		tier: SweepDurable,
		reportsReferences: true
	};

	/**
		Escapes `<`, `>`, and `&` identically to Go's `encoding/json` HTML escaping
		so stderr JSON errors match `jsonStderrError` byte-for-byte.

		@param json Serialized JSON string.
		@return JSON string with Go-compatible Unicode escapes for `<`, `>`, and `&`.
	**/
	public static function escapeJsonHtml(json:String):String {
		final ampersands = StringTools.replace(json, "&", "\\u0026");
		final lessThan = StringTools.replace(ampersands, "<", "\\u003c");
		return StringTools.replace(lessThan, ">", "\\u003e");
	}

	/**
		Renders upstream `HandleErrorWithHint` text output for human mode
		(`cmd/bd/errors.go:103-104`).

		@param message Primary error message.
		@param hint Actionable hint text.
		@return Two-part `Error:` + `Hint:` stderr block ending with `\n`.
	**/
	public static function renderHintErrorHuman(message:String, hint:String):String {
		return 'Error: ${message}\nHint: ${hint}\n';
	}

	/**
		Renders upstream `jsonStderrError` (`cmd/bd/errors.go:57-78`) for
		`HandleErrorWithHint` under `--json`, honoring `BD_JSON_ENVELOPE=1` and
		Go HTML escaping.

		@param message Primary error message.
		@param hint Actionable hint text (omitted if empty).
		@param enveloped Whether `BD_JSON_ENVELOPE=1` is active.
		@return Pretty-printed JSON object ending with `\n` for stderr.
	**/
	public static function renderStderrJsonError(message:String, hint:String, enveloped:Bool):String {
		final raw = if (enveloped) {
			final hintLine = hint == "" ? "" : ',\n    "hint": ${Json.stringify(hint)}';
			'{\n  "data": {\n    "error": ${Json.stringify(message)}${hintLine}\n  },\n  "schema_version": 1\n}\n';
		} else {
			final hintLine = hint == "" ? "" : '\n  "hint": ${Json.stringify(hint)},';
			'{\n  "error": ${Json.stringify(message)},${hintLine}\n  "schema_version": 1\n}\n';
		};
		return escapeJsonHtml(raw);
	}

	/**
		Builds a `Diagnostic` matching upstream `HandleErrorWithHint`
		(`cmd/bd/errors.go:99-107`): writes JSON to **stderr** under `--json`
		and `Error: ...\nHint: ...\n` to **stderr** in human mode.

		@param code Stable diagnostic code.
		@param message Error message text.
		@param hint Hint text.
		@param enveloped Whether `BD_JSON_ENVELOPE=1` is active.
		@return Command-owned stderr diagnostic with exit status 1.
	**/
	public static function handleErrorWithHintDiagnostic(code:DiagnosticCode, message:String, hint:String, enveloped:Bool):Diagnostic {
		return commandOwnedError(code, CauseMessage(message), renderHintErrorHuman(message, hint), renderStderrJsonError(message, hint, enveloped));
	}

	/**
		Builds a `Diagnostic` matching upstream `HandleErrorWithHintRespectJSON`
		(`cmd/bd/errors.go:109-117`): writes JSON to **stdout** under `--json`
		and `Error: ...\nHint: ...\n` to **stderr** in human mode.

		@param code Stable diagnostic code.
		@param message Error message text.
		@param hint Hint text.
		@return Stdout-JSON-respecting diagnostic with exit status 1.
	**/
	public static function handleErrorWithHintRespectJsonDiagnostic(code:DiagnosticCode, message:String, hint:String):Diagnostic {
		return handleErrorWithHintRespectJson(code, CauseMessage(message), hint);
	}

	/**
		Formats upstream `warnSweepDefenseSkips` / `warnClosedDeletionSafetySkips`
		stderr warning line (`cmd/bd/purge.go:183-195`, `cmd/bd/closed_delete_candidates.go:26-37`).

		@param skips Skip counters from candidate filtering.
		@return Complete stderr warning line ending with `\n`, or `""` when no defense skip fired.
	**/
	public static function formatSweepDefenseWarning(skips:SweepSkips):String {
		final total = MaintenanceRules.sweepDefenseSkips(skips);
		if (total == 0)
			return "";
		return 'Warning: skipped ${total} deletion candidate(s) after closed_at safety recheck '
			+
			'(nil=${skips.unreadable}, non_closed=${skips.notClosed}, missing_closed_at=${skips.unknownClosedAt}, too_recent=${skips.closedAtOrAfterCutoff})\n';
	}

	/**
		Renders the empty-sweep `--json` payload (`emitSweepEmpty`, `cmd/bd/purge.go:211-219`).

		Uses `purged_count` / `pruned_count` (never `purge_count` / `prune_count`)
		and includes `referenced_count` / `referenced_skipped` only for `prune`.

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param result Sweep result with `swept == 0`.
		@return Pretty-printed JSON object with sorted keys and `schema_version: 1`.
	**/
	public static function renderSweepEmptyJson(scope:SweepScope, result:SweepResultData):String {
		final entries = new Array<{key:String, value:String}>();
		entries.push({key: scope.countKey, value: "0"});
		entries.push({key: "message", value: Json.stringify('No ${scope.subjectNoun}s to ${scope.cmdName}')});
		appendReferenceJsonEntries(scope, entries, result);
		entries.push({key: "schema_version", value: "1"});
		return renderSortedJsonObject(entries);
	}

	/**
		Renders the empty-sweep human output (`emitSweepEmpty`, `cmd/bd/purge.go:220-233`).

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param olderThan Raw `--older-than` value typed by the caller.
		@param pattern Raw `--pattern` value typed by the caller.
		@param result Sweep result with `swept == 0`.
		@param styles Terminal styles for muted reference notice.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderSweepEmptyHuman(scope:SweepScope, olderThan:String, pattern:String, result:SweepResultData, styles:TerminalStyles):String {
		var msg = 'No ${scope.subjectNoun}s to ${scope.cmdName}';
		if (olderThan != "")
			msg += ' (older than ${olderThan})';
		if (pattern != "")
			msg += ' (matching ${MaintenanceRules.quoteGoString(pattern)})';
		final lines = [msg];
		if (result.skips.referenced > 0) {
			lines.push(styles.renderMuted('  (${result.skips.referenced} closed bead(s) protected by open-bead references — use --ignore-references to override)'));
		}
		return lines.join("\n") + "\n";
	}

	/**
		Renders the `--dry-run --json` payload (`emitSweepDryRun`, `cmd/bd/purge.go:236-250`).

		Uses `purge_count` / `prune_count` (dry-run count key asymmetry), includes
		`pinned_skipped` only when `> 0`, and includes reference keys only for `prune`.

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param result Dry-run sweep result with `swept > 0`.
		@return Pretty-printed JSON object with sorted keys and `schema_version: 1`.
	**/
	public static function renderSweepDryRunJson(scope:SweepScope, result:SweepResultData):String {
		final entries = new Array<{key:String, value:String}>();
		entries.push({key: "dependencies", value: Std.string(result.dependencies)});
		entries.push({key: "dry_run", value: "true"});
		entries.push({key: "events", value: Std.string(result.events)});
		entries.push({key: "labels", value: Std.string(result.labels)});
		if (result.skips.pinned > 0)
			entries.push({key: "pinned_skipped", value: Std.string(result.skips.pinned)});
		entries.push({key: scope.dryRunCountKey, value: Std.string(result.swept)});
		appendReferenceJsonEntries(scope, entries, result);
		entries.push({key: "schema_version", value: "1"});
		return renderSortedJsonObject(entries);
	}

	/**
		Renders the `--dry-run` human preview (`emitSweepDryRun`, `cmd/bd/purge.go:251-275`).

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param result Dry-run sweep result with `swept > 0`.
		@param styles Terminal styles for muted labels and sample IDs.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderSweepDryRunHuman(scope:SweepScope, result:SweepResultData, styles:TerminalStyles):String {
		final lines = [
			'Would ${scope.cmdName} ${result.swept} ${scope.subjectNoun}(s)',
			'  Dependencies: ${result.dependencies}',
			'  Labels:       ${result.labels}',
			'  Events:       ${result.events}'
		];
		if (result.skips.pinned > 0)
			lines.push('  Pinned (skipped): ${result.skips.pinned}');
		if (result.skips.referenced > 0) {
			lines.push('  ${styles.renderMuted("Referenced (skipped):")}   ${result.skips.referenced}');
			final sampleLimit = result.referencedIds.length > 5 ? 5 : result.referencedIds.length;
			final renderedIds = [for (i in 0...sampleLimit) styles.renderId(result.referencedIds[i])];
			final suffix = result.skips.referenced > 5 ? styles.renderMuted(", ...") : "";
			lines.push('  ${styles.renderMuted("Referenced IDs (sample):")} ${renderedIds.join(", ")}${suffix}');
		}
		lines.push("");
		lines.push("(Dry-run mode — no changes made)");
		return lines.join("\n") + "\n";
	}

	/**
		Renders the stdout lines printed before `HandleErrorWithHint` when `purge`
		or `prune` runs without `--force` or `--dry-run` (`emitSweepConfirm`, `cmd/bd/purge.go:278-285`).

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param result Preview sweep result with `swept > 0`.
		@param styles Terminal styles.
		@return Complete stdout preview summary ending with `\n`.
	**/
	public static function renderSweepConfirmStdout(scope:SweepScope, result:SweepResultData, styles:TerminalStyles):String {
		final lines = ['Found ${result.swept} ${scope.subjectNoun}(s) to ${scope.cmdName}'];
		if (result.skips.pinned > 0)
			lines.push('Skipping ${result.skips.pinned} pinned bead(s)');
		if (result.skips.referenced > 0)
			lines.push(styles.renderMuted('Skipping ${result.skips.referenced} referenced bead(s)'));
		return lines.join("\n") + "\n";
	}

	/**
		Builds the `--force` confirmation hint text for unconfirmed `purge`/`prune`
		(`emitSweepConfirm`, `cmd/bd/purge.go:286-295`).

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param olderThan Raw `--older-than` value typed by the caller.
		@param pattern Raw `--pattern` value typed by the caller.
		@return Multi-line hint text passed to `HandleErrorWithHint`.
	**/
	public static function sweepConfirmHint(scope:SweepScope, olderThan:String, pattern:String):String {
		var cmd = 'bd ${scope.cmdName} --force';
		if (olderThan != "")
			cmd += ' --older-than ${olderThan}';
		if (pattern != "")
			cmd += ' --pattern ${pattern}';
		return 'Use --force to confirm or --dry-run to preview.\n  ${cmd}';
	}

	/**
		Renders the executed `--force --json` payload (`emitSweepResult`, `cmd/bd/purge.go:298-311`).

		Uses `purged_count` / `pruned_count`, includes `pinned_skipped` only when
		`> 0`, and includes reference keys only for `prune`.

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param result Executed sweep result with `swept > 0`.
		@return Pretty-printed JSON object with sorted keys and `schema_version: 1`.
	**/
	public static function renderSweepResultJson(scope:SweepScope, result:SweepResultData):String {
		final entries = new Array<{key:String, value:String}>();
		entries.push({key: "dependencies", value: Std.string(result.dependencies)});
		entries.push({key: "events", value: Std.string(result.events)});
		entries.push({key: "labels", value: Std.string(result.labels)});
		if (result.skips.pinned > 0)
			entries.push({key: "pinned_skipped", value: Std.string(result.skips.pinned)});
		entries.push({key: scope.countKey, value: Std.string(result.swept)});
		appendReferenceJsonEntries(scope, entries, result);
		entries.push({key: "schema_version", value: "1"});
		return renderSortedJsonObject(entries);
	}

	/**
		Renders the executed `--force` human summary (`emitSweepResult`, `cmd/bd/purge.go:312-322`).

		@param scope `PURGE_SCOPE` or `PRUNE_SCOPE`.
		@param result Executed sweep result with `swept > 0`.
		@param styles Terminal styles for checkmark and muted reference notice.
		@return Complete stdout summary ending with `\n`.
	**/
	public static function renderSweepResultHuman(scope:SweepScope, result:SweepResultData, styles:TerminalStyles):String {
		final lines = [
			'${styles.renderPass("✓")} ${capitalize(scope.pastTense)} ${result.swept} ${scope.subjectNoun}(s)',
			'  Dependencies removed: ${result.dependencies}',
			'  Labels removed:       ${result.labels}',
			'  Events removed:       ${result.events}'
		];
		if (result.skips.pinned > 0)
			lines.push('  Pinned (skipped):     ${result.skips.pinned}');
		if (result.skips.referenced > 0)
			lines.push('  ${styles.renderMuted("Referenced (skipped):")} ${result.skips.referenced}');
		return lines.join("\n") + "\n";
	}

	/**
		Renders `bd compact --json` when `totalCommits <= 1` (`cmd/bd/compact_dolt.go:75-80`).

		@param totalCommits Total commits in `dolt_log`.
		@return Pretty-printed JSON object with `schema_version: 1`.
	**/
	public static function renderCompactNothingTotalJson(totalCommits:Int):String {
		return renderSortedJsonObject([
			{key: "message", value: Json.stringify("nothing to compact")},
			{key: "schema_version", value: "1"},
			{key: "success", value: "true"},
			{key: "total_commits", value: Std.string(totalCommits)}
		]);
	}

	/**
		Renders `bd compact --json` when `oldCommits <= 1` (`cmd/bd/compact_dolt.go:143-149`).

		@param totalCommits Total commits in `dolt_log`.
		@param oldCommits Commits older than the retention window (0 or 1).
		@return Pretty-printed JSON object with `schema_version: 1`.
	**/
	public static function renderCompactNothingOldJson(totalCommits:Int, oldCommits:Int):String {
		return renderSortedJsonObject([
			{key: "message", value: Json.stringify("nothing to compact")},
			{key: "old_commits", value: Std.string(oldCommits)},
			{key: "schema_version", value: "1"},
			{key: "success", value: "true"},
			{key: "total_commits", value: Std.string(totalCommits)}
		]);
	}

	/**
		Renders `bd compact --dry-run --json` (`cmd/bd/compact_dolt.go:116-126`).

		@param plan Partitioned commit plan.
		@param cutoffDays Retention window in days (`--days`).
		@param cutoffDate Formatted `YYYY-MM-DD` cutoff date string.
		@return Pretty-printed JSON object with `schema_version: 1`.
	**/
	public static function renderCompactDryRunJson(plan:CompactPlan, cutoffDays:Int, cutoffDate:String):String {
		return renderSortedJsonObject([
			{key: "boundary_hash", value: Json.stringify(plan.boundaryHash)},
			{key: "cutoff_date", value: Json.stringify(cutoffDate)},
			{key: "cutoff_days", value: Std.string(cutoffDays)},
			{key: "dry_run", value: "true"},
			{key: "initial_hash", value: Json.stringify(plan.initialHash)},
			{key: "old_commits", value: Std.string(plan.oldCommits)},
			{key: "recent_commits", value: Std.string(plan.recentCommits)},
			{key: "schema_version", value: "1"},
			{key: "total_commits", value: Std.string(plan.totalCommits)}
		]);
	}

	/**
		Renders `bd compact --dry-run` human preview (`cmd/bd/compact_dolt.go:128-139`).

		@param plan Partitioned commit plan.
		@param cutoffDays Retention window in days (`--days`).
		@param cutoffDate Formatted `YYYY-MM-DD` cutoff date string.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderCompactDryRunHuman(plan:CompactPlan, cutoffDays:Int, cutoffDate:String):String {
		final lines = [
			"DRY RUN — Compact preview",
			"",
			'  Total commits:  ${plan.totalCommits}',
			'  Old (>${cutoffDays} days): ${plan.oldCommits} (would be squashed into 1)',
			'  Recent:         ${plan.recentCommits} (preserved)',
			'  Cutoff date:    ${cutoffDate}',
			""
		];
		if (plan.oldCommits <= 1) {
			lines.push("  Nothing to compact (0-1 old commits).");
		} else {
			lines.push('  Result: ${plan.totalCommits} commits → ${plan.recentCommits + 1} commits');
			lines.push("  Run with --force to proceed.");
		}
		return lines.join("\n") + "\n";
	}

	/**
		Renders the human report printed when remote-tracking refs were pruned or
		tags remain anchoring history (`printPruneReport`, `cmd/bd/gc_prune.go:66-75`).

		@param pruned Deleted remote-tracking ref names.
		@param tags User tags still anchoring history.
		@return Stdout lines (empty string if both lists are empty).
	**/
	public static function renderPruneRemoteRefsHuman(pruned:Array<String>, tags:Array<String>):String {
		final lines = new Array<String>();
		if (pruned.length > 0) {
			lines.push('  Pruned ${pruned.length} remote-tracking ref(s): ${pruned.join(", ")}');
			lines.push("  (local cache only — the next push/fetch re-creates them at the new tip)");
		}
		if (tags.length > 0) {
			lines.push('  Warning: ${tags.length} tag(s) still anchor old history: ${tags.join(", ")}');
			lines.push("  GC cannot reclaim commits reachable from tags; delete unwanted tags and re-run GC.");
		}
		return lines.length == 0 ? "" : lines.join("\n") + "\n";
	}

	/**
		Renders `bd compact --force --json` (`cmd/bd/compact_dolt.go:200-213`).

		Note: Go encodes empty `var pruned, tags []string` slices as JSON `null`,
		and `addGCSizeJSON` omits size fields whenever a measurement is `< 0`.

		@param totalCommits Total commits before compaction.
		@param resultCommits Total commits after compaction (`recentKept + 1`).
		@param oldSquashed Count of old commits squashed into 1.
		@param recentKept Count of recent commits preserved.
		@param pruned Pruned remote-tracking refs (empty -> JSON `null`).
		@param tags Anchoring tags (empty -> JSON `null`).
		@param elapsedMs Elapsed wall time in milliseconds.
		@param sizeBefore Store size before GC (`-1` if unavailable).
		@param sizeAfter Store size after GC (`-1` if unavailable).
		@return Pretty-printed JSON object with sorted keys and `schema_version: 1`.
	**/
	public static function renderCompactResultJson(totalCommits:Int, resultCommits:Int, oldSquashed:Int, recentKept:Int, pruned:Array<String>,
			tags:Array<String>, elapsedMs:Int64, sizeBefore:Int64, sizeAfter:Int64):String {
		final entries = new Array<{key:String, value:String}>();
		entries.push({key: "commits_after", value: Std.string(resultCommits)});
		entries.push({key: "commits_before", value: Std.string(totalCommits)});
		entries.push({key: "elapsed_ms", value: Int64.toStr(elapsedMs)});
		appendGcSizeJsonEntries(entries, sizeBefore, sizeAfter);
		entries.push({key: "old_squashed", value: Std.string(oldSquashed)});
		entries.push({key: "recent_kept", value: Std.string(recentKept)});
		entries.push({key: "remote_refs_pruned", value: renderNullableStringArray(pruned, "  ")});
		entries.push({key: "schema_version", value: "1"});
		entries.push({key: "success", value: "true"});
		entries.push({key: "tags_anchoring", value: renderNullableStringArray(tags, "  ")});
		return renderSortedJsonObject(entries);
	}

	/**
		Renders `bd compact --force` human summary (`cmd/bd/compact_dolt.go:214-221`).

		@param totalCommits Total commits before compaction.
		@param resultCommits Total commits after compaction.
		@param oldSquashed Count of old commits squashed.
		@param recentKept Count of recent commits preserved.
		@param sizeBefore Store size before GC (`-1` if unavailable).
		@param sizeAfter Store size after GC (`-1` if unavailable).
		@param elapsedText Rounded Go duration text (`elapsed.Round(time.Millisecond)`).
		@return Complete stdout summary ending with `\n`.
	**/
	public static function renderCompactResultHuman(totalCommits:Int, resultCommits:Int, oldSquashed:Int, recentKept:Int, sizeBefore:Int64, sizeAfter:Int64,
			elapsedText:String):String {
		final lines = [
			'✓ Compacted ${totalCommits} commits → ${resultCommits}',
			'  Squashed: ${oldSquashed} old commits → 1 base',
			'  Preserved: ${recentKept} recent commits'
		];
		final sizeLine = MaintenanceRules.gcSizeLine(sizeBefore, sizeAfter);
		if (sizeLine != "")
			lines.push('  Store: ${sizeLine}');
		lines.push('  Time: ${elapsedText}');
		return lines.join("\n") + "\n";
	}

	/**
		Renders `bd gc --json` direct JSON output (`cmd/bd/gc.go:234-254`).

		Emits `{dolt_gc?, dry_run, elapsed_ms, phases, schema_version}` with
		sorted keys and omits `"detail"` on skipped phases when empty.

		@param dryRun Whether `--dry-run` was set.
		@param elapsedMs Elapsed wall time in milliseconds.
		@param phases Ordered list of GC phase summaries.
		@param doltGc Optional Phase 3 Dolt GC size and ref-count info (`null` when skipped/dry-run/failed).
		@return Pretty-printed JSON object with `schema_version: 1`.
	**/
	public static function renderGcJson(dryRun:Bool, elapsedMs:Int64, phases:Array<GcPhaseSummary>, doltGc:Null<GcDoltInfo>):String {
		final entries = new Array<{key:String, value:String}>();
		if (doltGc != null)
			entries.push({key: "dolt_gc", value: renderGcDoltInfoJson(doltGc)});
		entries.push({key: "dry_run", value: dryRun ? "true" : "false"});
		entries.push({key: "elapsed_ms", value: Int64.toStr(elapsedMs)});
		entries.push({key: "phases", value: renderGcPhasesJson(phases)});
		entries.push({key: "schema_version", value: "1"});
		return renderSortedJsonObject(entries);
	}

	/**
		Renders `bd gc` final human summary footer (`cmd/bd/gc.go:256-268`).

		@param dryRun Whether `--dry-run` was set.
		@param elapsedText Rounded Go duration text (`elapsed.Round(time.Millisecond)`).
		@param phases Ordered list of GC phase summaries.
		@return Complete footer block ending with `\n`.
	**/
	public static function renderGcSummaryHuman(dryRun:Bool, elapsedText:String, phases:Array<GcPhaseSummary>):String {
		final mode = dryRun ? "DRY RUN complete" : "✓ GC complete";
		final lines = ['${mode} (${elapsedText})'];
		for (phase in phases) {
			if (phase.skipped)
				lines.push('  ${phase.name}: skipped');
			else
				lines.push('  ${phase.name}: ${phase.detail}');
		}
		return lines.join("\n") + "\n";
	}

	/**
		Renders `bd admin compact --dolt --dry-run --json` when `.beads/dolt`
		does not exist (`cmd/bd/compact.go:757-766`).

		@param doltPath Expected `.beads/dolt` directory path.
		@return Pretty-printed JSON object with `schema_version: 1`.
	**/
	public static function renderAdminCompactDoltMissingDryRunJson(doltPath:String):String {
		return renderSortedJsonObject([
			{key: "available", value: "false"},
			{key: "dolt_path", value: Json.stringify(doltPath)},
			{key: "dry_run", value: "true"},
			{key: "schema_version", value: "1"}
		]);
	}

	/**
		Renders `bd admin compact --dolt --dry-run` human output when `.beads/dolt`
		does not exist (`cmd/bd/compact.go:768-771`).

		@param doltPath Expected `.beads/dolt` directory path.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderAdminCompactDoltMissingDryRunHuman(doltPath:String):String {
		return [
			"DRY RUN - Dolt garbage collection",
			"",
			'Dolt directory: ${doltPath}',
			"No local Dolt directory found; nothing to collect."
		].join("\n") + "\n";
	}

	/**
		Renders `bd admin compact --dolt --dry-run --json` when `.beads/dolt`
		exists (`cmd/bd/compact.go:784-794`).

		@param doltPath Local `.beads/dolt` directory path.
		@param sizeBefore Directory size in bytes.
		@return Pretty-printed JSON object with `schema_version: 1`.
	**/
	public static function renderAdminCompactDoltDryRunJson(doltPath:String, sizeBefore:Int64):String {
		return renderSortedJsonObject([
			{key: "dolt_path", value: Json.stringify(doltPath)},
			{key: "dry_run", value: "true"},
			{key: "schema_version", value: "1"},
			{key: "size_before", value: Int64.toStr(sizeBefore)},
			{key: "size_display", value: Json.stringify(MaintenanceRules.formatBytes(sizeBefore))}
		]);
	}

	/**
		Renders `bd admin compact --dolt --dry-run` human output when `.beads/dolt`
		exists (`cmd/bd/compact.go:796-799`).

		@param doltPath Local `.beads/dolt` directory path.
		@param sizeBefore Directory size in bytes.
		@return Complete stdout text ending with `\n`.
	**/
	public static function renderAdminCompactDoltDryRunHuman(doltPath:String, sizeBefore:Int64):String {
		return [
			"DRY RUN - Dolt garbage collection",
			"",
			'Dolt directory: ${doltPath}',
			'Current size: ${MaintenanceRules.formatBytes(sizeBefore)}',
			"",
			"Run without --dry-run to perform garbage collection."
		].join("\n") + "\n";
	}

	/**
		Renders `bd admin compact --dolt --json` execution summary
		(`cmd/bd/compact.go:852-865`).

		@param doltPath Local `.beads/dolt` directory path.
		@param sizeBefore Size in bytes before external `dolt gc`.
		@param sizeAfter Size in bytes after external `dolt gc`.
		@param elapsedMs Elapsed wall time in milliseconds.
		@return Pretty-printed JSON object with `schema_version: 1`.
	**/
	public static function renderAdminCompactDoltResultJson(doltPath:String, sizeBefore:Int64, sizeAfter:Int64, elapsedMs:Int64):String {
		var freed = Int64.sub(sizeBefore, sizeAfter);
		if (Int64.compare(freed, Int64.ofInt(0)) < 0)
			freed = Int64.ofInt(0);
		return renderSortedJsonObject([
			{key: "dolt_path", value: Json.stringify(doltPath)},
			{key: "elapsed_ms", value: Int64.toStr(elapsedMs)},
			{key: "freed_bytes", value: Int64.toStr(freed)},
			{key: "freed_display", value: Json.stringify(MaintenanceRules.formatBytes(freed))},
			{key: "schema_version", value: "1"},
			{key: "size_after", value: Int64.toStr(sizeAfter)},
			{key: "size_before", value: Int64.toStr(sizeBefore)},
			{key: "success", value: "true"}
		]);
	}

	/**
		Renders `bd admin compact --dolt` human execution summary
		(`cmd/bd/compact.go:868-871`).

		@param sizeBefore Size in bytes before external `dolt gc`.
		@param sizeAfter Size in bytes after external `dolt gc`.
		@param elapsedText Raw Go duration string (`elapsed`).
		@return Complete stdout summary ending with `\n`.
	**/
	public static function renderAdminCompactDoltResultHuman(sizeBefore:Int64, sizeAfter:Int64, elapsedText:String):String {
		var freed = Int64.sub(sizeBefore, sizeAfter);
		if (Int64.compare(freed, Int64.ofInt(0)) < 0)
			freed = Int64.ofInt(0);
		return [
			"✓ Dolt garbage collection complete",
			'  ${MaintenanceRules.formatBytes(sizeBefore)} → ${MaintenanceRules.formatBytes(sizeAfter)} (freed ${MaintenanceRules.formatBytes(freed)})',
			'  Time: ${elapsedText}'
		].join("\n") + "\n";
	}

	/**
		Renders `bd purge --help`, matching `bd-upstream purge --help` byte-for-byte
		(`cmd/bd/purge.go:45-68, 375-380`).

		@param globalFlags Pre-rendered Global Flags section ending with `\n`.
		@return Complete help page ready for stdout.
	**/
	public static function purgeHelp(globalFlags:String):String {
		return [
			"Permanently delete closed ephemeral beads and their associated data.",
			"",
			"Closed ephemeral beads (wisps, transient molecules) accumulate rapidly and",
			"have no value once closed. This command removes them to reclaim storage.",
			"",
			"Deletes: issues, dependencies, labels, events, and comments for matching beads.",
			"Skips: pinned beads (protected).",
			"",
			"To delete closed non-ephemeral beads (regular tasks, features, bugs, etc.)",
			"use `bd prune` instead.",
			"",
			"For full Dolt storage reclaim after deleting many rows, follow with `bd flatten`",
			"so history can be collapsed and old chunks can be garbage-collected.",
			"",
			"EXAMPLES:",
			"  bd purge                           # Preview what would be purged",
			"  bd purge --force                   # Delete all closed ephemeral beads",
			"  bd purge --older-than 7d --force   # Only purge items closed 7+ days ago",
			"  bd purge --pattern \"*-wisp-*\"      # Only purge matching ID pattern",
			"  bd purge --dry-run                 # Detailed preview with stats",
			"",
			"Usage:",
			"  bd purge [flags]",
			"",
			"Flags:",
			"      --dry-run             Preview what would be purged with stats",
			"  -f, --force               Actually purge (without this, shows preview)",
			"  -h, --help                help for purge",
			"      --older-than string   Only purge beads closed more than N ago (e.g., 7d, 2w, 30)",
			"      --pattern string      Only purge beads matching ID glob pattern (e.g., *-wisp-*)",
			"",
			globalFlags
		].join("\n");
	}

	/**
		Renders `bd prune --help`, matching `bd-upstream prune --help` byte-for-byte
		(`cmd/bd/prune.go:10-44, 72-78`).

		@param globalFlags Pre-rendered Global Flags section ending with `\n`.
		@return Complete help page ready for stdout.
	**/
	public static function pruneHelp(globalFlags:String):String {
		return [
			"Permanently delete closed non-ephemeral beads and their associated data.",
			"",
			"Use this to trim closed regular beads (tasks, features, bugs, chores, etc.)",
			"that are no longer useful. The common case is a long-lived repo where",
			"closed work has piled up and is bloating auto-export or slowing queries.",
			"",
			"Requires --older-than or --pattern. The flag is a safety gate — without",
			"it, a muscle-memory `--force` could wipe every closed bead in the repo.",
			"Use `--pattern '*'` if you really do want to sweep everything closed.",
			"",
			"Deletes: issues, dependencies, labels, events, and comments for matching beads.",
			"Skips: pinned beads (protected), open/in-progress beads, and ephemeral beads.",
			"",
			"Also skips closed beads whose ID appears in the description, notes, or",
			"comments of any open / in-progress bead. This protects ADR / decision /",
			"verification trails that downstream beads still cite. Use",
			"--ignore-references to override (e.g., when bulk-decommissioning a",
			"retired label across the rig).",
			"",
			"To delete closed ephemeral beads (wisps, transient molecules) use",
			"`bd purge` instead.",
			"",
			"For full Dolt storage reclaim after deleting many rows, follow with `bd flatten`",
			"so history can be collapsed and old chunks can be garbage-collected.",
			"",
			"EXAMPLES:",
			"  bd prune --older-than 30d              # Preview closed beads >30d old",
			"  bd prune --older-than 30d --force      # Delete them",
			"  bd prune --older-than 90d --dry-run    # Detailed preview with stats",
			"  bd prune --pattern \"*\" --force         # Delete all closed regular beads",
			"  bd prune --pattern \"gm-temp-*\" --force # Scope to a pattern",
			"",
			"Usage:",
			"  bd prune [flags]",
			"",
			"Flags:",
			"      --dry-run             Preview what would be pruned with stats",
			"  -f, --force               Actually prune (without this, shows preview)",
			"  -h, --help                help for prune",
			"      --ignore-references   Delete closed beads even when referenced by open beads (use with care; see --help for details)",
			"      --older-than string   Only prune beads closed more than N ago (e.g., 30d, 2w, 60)",
			"      --pattern string      Only prune beads matching ID glob pattern (e.g., 'gm-old-*')",
			"",
			globalFlags
		].join("\n");
	}

	/**
		Renders `bd compact --help`, matching `bd-upstream compact --help` byte-for-byte
		(`cmd/bd/compact_dolt.go:18-45, 225-230`).

		@param globalFlags Pre-rendered Global Flags section ending with `\n`.
		@return Complete help page ready for stdout.
	**/
	public static function compactHelp(globalFlags:String):String {
		return [
			"Squash Dolt commits older than N days into a single commit.",
			"",
			"Recent commits (within the retention window) are preserved via cherry-pick.",
			"This reduces Dolt storage overhead from auto-commit history while keeping",
			"recent change tracking intact.",
			"",
			"For semantic issue compaction (summarizing closed issues), use 'bd admin compact'.",
			"For full history squash, use 'bd flatten'.",
			"",
			"How it works:",
			"  1. Identifies commits older than --days threshold",
			"  2. Creates a squashed base commit from all old history",
			"  3. Cherry-picks recent commits on top",
			"  4. Swaps main branch to the compacted version",
			"  5. Prunes remote-tracking refs (they would keep the old history alive;",
			"     the next push or fetch re-creates them at the new tip)",
			"  6. Runs Dolt GC to reclaim space",
			"",
			"Examples:",
			"  bd compact --dry-run               # Preview: show commit breakdown",
			"  bd compact --force                 # Squash commits older than 30 days",
			"  bd compact --days 7 --force        # Keep only last 7 days of history",
			"  bd compact --days 90 --force       # Conservative: squash 90+ day old commits",
			"",
			"Usage:",
			"  bd compact [flags]",
			"",
			"Flags:",
			"      --days int   Keep commits newer than N days (default 30)",
			"      --dry-run    Preview without making changes",
			"  -f, --force      Confirm commit squash",
			"  -h, --help       help for compact",
			"",
			globalFlags
		].join("\n");
	}

	/**
		Renders `bd gc --help`, matching `bd-upstream gc --help` byte-for-byte
		(`cmd/bd/gc.go:21-42, 272-278`).

		@param globalFlags Pre-rendered Global Flags section ending with `\n`.
		@return Complete help page ready for stdout.
	**/
	public static function gcHelp(globalFlags:String):String {
		return [
			"Full lifecycle garbage collection for standalone Beads databases.",
			"",
			"Runs three phases in sequence:",
			"  1. DECAY   — Delete closed issues older than N days (default 90)",
			"  2. COMPACT — Squash old Dolt commits into fewer commits (bd compact)",
			"  3. GC      — Run Dolt garbage collection to reclaim disk space",
			"",
			"Each phase can be skipped individually. Use --dry-run to preview all phases",
			"without making changes.",
			"",
			"Examples:",
			"  bd gc                              # Full GC with defaults (90 day decay)",
			"  bd gc --dry-run                    # Preview what would happen",
			"  bd gc --older-than 30              # Decay issues closed 30+ days ago",
			"  bd gc --skip-decay                 # Skip issue deletion, just compact+GC",
			"  bd gc --skip-dolt                  # Skip Dolt GC, just decay+compact",
			"  bd gc --force                      # Skip confirmation prompt",
			"",
			"Usage:",
			"  bd gc [flags]",
			"",
			"Flags:",
			"      --dry-run          Preview without making changes",
			"  -f, --force            Skip confirmation prompts",
			"  -h, --help             help for gc",
			"      --older-than int   Delete closed issues older than N days (default 90)",
			"      --skip-decay       Skip issue deletion phase",
			"      --skip-dolt        Skip Dolt garbage collection phase",
			"",
			globalFlags
		].join("\n");
	}

	/**
		Renders `bd admin --help` (and bare `bd admin`), matching `bd-upstream admin --help`
		byte-for-byte (`cmd/bd/admin.go:22-41`).

		@param globalFlags Pre-rendered Global Flags section ending with `\n`.
		@return Complete help page ready for stdout.
	**/
	public static function adminHelp(globalFlags:String):String {
		return [
			"Administrative commands for beads database maintenance.",
			"",
			"These commands are for advanced users and should be used carefully:",
			"  cleanup   Delete closed issues (issue lifecycle)",
			"  compact   Compact old closed issues to save space (storage optimization)",
			"  reset     Remove all beads data and configuration (full reset)",
			"",
			"For routine maintenance, prefer 'bd doctor --fix' which handles common repairs",
			"automatically. Use these admin commands for targeted database operations.",
			"",
			"Usage:",
			"  bd admin [command]",
			"",
			"Available Commands:",
			"  cleanup     Delete closed issues to reduce database size",
			"  compact     Compact old closed issues to save space",
			"  reset       Remove all beads data and configuration",
			"",
			"Flags:",
			"  -h, --help   help for admin",
			""
		].join("\n") + "\n" + globalFlags + "\nUse \"bd admin [command] --help\" for more information about a command.\n";
	}

	/**
		Renders `bd admin cleanup --help`, matching `bd-upstream admin cleanup --help`
		byte-for-byte (`cmd/bd/cleanup.go:21-48, 186-191`).

		@param globalFlags Pre-rendered Global Flags section ending with `\n`.
		@return Complete help page ready for stdout.
	**/
	public static function adminCleanupHelp(globalFlags:String):String {
		return [
			"Delete closed issues to reduce database size.",
			"",
			"This command permanently removes closed issues from the database.",
			"",
			"NOTE: This command only manages issue lifecycle (closed -> deleted). For general",
			"health checks and automatic repairs, use 'bd doctor --fix' instead.",
			"",
			"By default, deletes ALL closed issues. Use --older-than to only delete",
			"issues closed before a certain date.",
			"",
			"EXAMPLES:",
			"  bd admin cleanup --force                          # Delete all closed issues",
			"  bd admin cleanup --older-than 30 --force          # Only issues closed 30+ days ago",
			"  bd admin cleanup --ephemeral --force              # Only closed wisps (transient molecules)",
			"  bd admin cleanup --dry-run                        # Preview what would be deleted",
			"",
			"SAFETY:",
			"- Requires --force flag to actually delete (unless --dry-run)",
			"- Supports --cascade to delete dependents",
			"- Shows preview of what will be deleted",
			"- Use --json for programmatic output",
			"",
			"SEE ALSO:",
			"  bd doctor --fix    Automatic health checks and repairs (recommended for routine maintenance)",
			"  bd admin compact   Compact old closed issues to save space",
			"",
			"Usage:",
			"  bd admin cleanup [flags]",
			"",
			"Flags:",
			"      --cascade          Recursively delete all dependent issues",
			"      --dry-run          Preview what would be deleted without making changes",
			"      --ephemeral        Only delete closed wisps (transient molecules)",
			"  -f, --force            Actually delete (without this flag, shows error)",
			"  -h, --help             help for cleanup",
			"      --older-than int   Only delete issues closed more than N days ago (0 = all closed issues)",
			"",
			globalFlags
		].join("\n");
	}

	/**
		Renders `bd admin compact --help`, matching `bd-upstream admin compact --help`
		byte-for-byte (`cmd/bd/compact.go:39-84, 944-964`).

		Because `admin compact` declares its own local `--actor` and `--json`
		flags, Cobra omits those shadowed flags from `Global Flags:`.

		@param globalFlags Pre-rendered Global Flags section ending with `\n`.
		@return Complete help page ready for stdout.
	**/
	public static function adminCompactHelp(globalFlags:String):String {
		final filteredGlobals = stripShadowedCompactGlobalFlags(globalFlags);
		return [
			"Compact old closed issues using semantic summarization.",
			"",
			"Compaction reduces database size by summarizing closed issues that are no longer",
			"actively referenced. This is permanent graceful decay - original content is discarded.",
			"",
			"Modes:",
			"  - Analyze: Export candidates for agent review (no API key needed)",
			"  - Apply: Accept agent-provided summary (no API key needed)",
			"  - Auto: AI-powered compaction (requires ANTHROPIC_API_KEY, MINIMAX_API_KEY, or ai.api_key)",
			"  - Dolt: Run Dolt garbage collection (for Dolt-backend repositories)",
			"",
			"Tiers:",
			"  - Tier 1: Semantic compression (30 days closed, 70% reduction)",
			"  - Tier 2: Ultra compression (90 days closed) - planned, not yet implemented",
			"",
			"Dolt Garbage Collection:",
			"  With auto-commit per mutation, Dolt commit history grows over time. Use",
			"  --dolt to run Dolt garbage collection and reclaim disk space.",
			"",
			"  --dolt: Run Dolt GC on .beads/dolt directory to free disk space.",
			"          This removes unreachable commits and compacts storage.",
			"",
			"Examples:",
			"  # Dolt garbage collection",
			"  bd compact --dolt                        # Run Dolt GC",
			"  bd compact --dolt --dry-run              # Preview without running GC",
			"",
			"  # Agent-driven workflow (recommended)",
			"  bd compact --analyze --json              # Get candidates with full content",
			"  bd compact --apply --id bd-42 --summary summary.txt",
			"  bd compact --apply --id bd-42 --summary - < summary.txt",
			"",
			"  # AI-powered workflow",
			"  bd compact --auto --dry-run              # Preview candidates",
			"  bd compact --auto --all                  # Compact all eligible issues",
			"  bd compact --auto --id bd-42             # Compact specific issue",
			"  MINIMAX_API_KEY=... bd compact --auto --all",
			"",
			"  # Statistics",
			"  bd compact --stats                       # Show statistics",
			"",
			"",
			"Usage:",
			"  bd admin compact [flags]",
			"",
			"Flags:",
			"      --actor string     Actor name for audit trail (default \"agent\")",
			"      --all              Process all candidates",
			"      --analyze          Analyze mode: export candidates for agent review",
			"      --apply            Apply mode: accept agent-provided summary",
			"      --auto             Auto mode: AI-powered compaction",
			"      --batch-size int   Issues per batch (default 10)",
			"      --dolt             Dolt mode: run Dolt garbage collection on .beads/dolt",
			"      --dry-run          Preview without compacting",
			"      --force            Force compact (bypass checks, requires --id)",
			"  -h, --help             help for compact",
			"      --id string        Compact specific issue",
			"      --json             Output JSON format",
			"      --limit int        Limit number of candidates (0 = no limit)",
			"      --stats            Show compaction statistics",
			"      --summary string   Path to summary file (use '-' for stdin)",
			"      --tier int         Compaction tier (only tier 1 is implemented) (default 1)",
			"      --workers int      Parallel workers (default 5)",
			"",
			filteredGlobals
		].join("\n");
	}

	static function appendReferenceJsonEntries(scope:SweepScope, entries:Array<{key:String, value:String}>, result:SweepResultData):Void {
		if (!scope.reportsReferences)
			return;
		entries.push({key: "referenced_count", value: Std.string(result.skips.referenced)});
		if (result.referencedIds.length > 0)
			entries.push({key: "referenced_ids_sample", value: renderStringArrayPretty(result.referencedIds, "  ")});
		entries.push({key: "referenced_skipped", value: Std.string(result.skips.referenced)});
	}

	static function appendGcSizeJsonEntries(entries:Array<{key:String, value:String}>, before:Int64, after:Int64):Void {
		final zero = Int64.ofInt(0);
		final hasBefore = Int64.compare(before, zero) >= 0;
		final hasAfter = Int64.compare(after, zero) >= 0;
		if (hasBefore && hasAfter) {
			var freed = Int64.sub(before, after);
			if (Int64.compare(freed, zero) < 0)
				freed = zero;
			entries.push({key: "freed_bytes", value: Int64.toStr(freed)});
		}
		if (hasAfter)
			entries.push({key: "size_after_bytes", value: Int64.toStr(after)});
		if (hasBefore)
			entries.push({key: "size_before_bytes", value: Int64.toStr(before)});
	}

	static function renderGcDoltInfoJson(info:GcDoltInfo):String {
		final entries = new Array<{key:String, value:String}>();
		appendGcSizeJsonEntries(entries, info.sizeBeforeBytes, info.sizeAfterBytes);
		entries.push({key: "remote_refs", value: Std.string(info.remoteRefs)});
		entries.push({key: "tags", value: Std.string(info.tags)});
		return renderSortedJsonObjectIndented(entries, "  ");
	}

	static function renderGcPhasesJson(phases:Array<GcPhaseSummary>):String {
		if (phases.length == 0)
			return "[]";
		final rendered = new Array<String>();
		for (phase in phases) {
			final entries = new Array<{key:String, value:String}>();
			if (phase.detail != "")
				entries.push({key: "detail", value: Json.stringify(phase.detail)});
			entries.push({key: "name", value: Json.stringify(phase.name)});
			entries.push({key: "skipped", value: phase.skipped ? "true" : "false"});
			rendered.push('    ${renderSortedJsonObjectIndented(entries, "    ")}');
		}
		return '[\n${rendered.join(",\n")}\n  ]';
	}

	static function renderSortedJsonObject(entries:Array<{key:String, value:String}>):String {
		return renderSortedJsonObjectIndented(entries, "") + "\n";
	}

	static function renderSortedJsonObjectIndented(entries:Array<{key:String, value:String}>, indent:String):String {
		final sorted = entries.copy();
		sorted.sort((a, b) -> a.key < b.key ? -1 : (a.key == b.key ? 0 : 1));
		final inner = indent + "  ";
		final lines = [for (e in sorted) '${inner}${Json.stringify(e.key)}: ${e.value}'];
		return '{\n${lines.join(",\n")}\n${indent}}';
	}

	static function renderStringArrayPretty(values:Array<String>, indent:String):String {
		if (values.length == 0)
			return "[]";
		final inner = indent + "  ";
		final lines = [for (v in values) '${inner}${Json.stringify(v)}'];
		return '[\n${lines.join(",\n")}\n${indent}]';
	}

	static function renderNullableStringArray(values:Array<String>, indent:String):String {
		if (values == null || values.length == 0)
			return "null";
		return renderStringArrayPretty(values, indent);
	}

	static function capitalize(s:String):String {
		if (s == "")
			return s;
		return s.charAt(0).toUpperCase() + s.substr(1);
	}

	static function stripShadowedCompactGlobalFlags(globalFlags:String):String {
		final kept = new Array<String>();
		for (line in globalFlags.split("\n")) {
			if (StringTools.startsWith(line, "      --actor ") || StringTools.startsWith(line, "      --json "))
				continue;
			kept.push(line);
		}
		return kept.join("\n");
	}
}
