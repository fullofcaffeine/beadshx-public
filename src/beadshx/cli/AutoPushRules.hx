package beadshx.cli;

import beadshx.remote.DoltRemoteRules;
import beadshx.remote.DoltRemoteRules.RemoteEntry;
import beadshx.store.JsonValue;
import beadshx.store.JsonValue.ParsedJsonValue;
import beadshx.store.StoreResult;
import haxe.Json;

/**
	Local file-based auto-push watermark stored at `<beadsDir>/push-state.json`
	(`pushState`, `cmd/bd/dolt_autopush.go:20-23`, GH#2466).
**/
typedef PushStateRecord = {
	final lastPush:String;
	final lastCommit:String;
}

/**
	Outcome of evaluating the opt-in and safety guards before touching storage
	or reading `push-state.json` (`cmd/bd/dolt_autopush.go:106-116`).
**/
enum AutoPushGuardDecision {
	/** All guards passed; proceed to debounce, change check, and push. */
	GuardProceed;

	/** `--sandbox` mode active; log debug skip and do not push. */
	GuardSkipSandbox;

	/** `dolt.local-only=true`; log debug skip and do not push. */
	GuardSkipLocalOnly;

	/** `no-push=true` (`BD_NO_PUSH`); log debug skip and do not push. */
	GuardSkipNoPush;

	/** `dolt.auto-push` not opted in (default false); silent skip. */
	GuardSkipDisabled;
}

/**
	Minimal target-neutral flag slice used to classify whether a parsed CLI
	invocation is read-only or a non-mutating `--dry-run` preview.
**/
typedef InvocationClassification = {
	final command:Command;
	final branchNameSet:Bool;
	final orphansFix:Bool;
	final readyClaim:Bool;
	final duplicatesAutoMerge:Bool;
	final duplicatesDryRun:Bool;
	final doctorFix:Bool;
	final doctorClean:Bool;
	final doctorOutputPath:String;
	final doctorDryRun:Bool;
	final maintenanceDolt:Bool;
	final maintenanceStats:Bool;
	final maintenanceAnalyze:Bool;
	final maintenanceDryRun:Bool;
	final resetForce:Bool;
	final bootstrapDryRun:Bool;
	final createDryRun:Bool;
	final importDryRun:Bool;
	final deleteDryRun:Bool;
	final epicDryRun:Bool;
	final renamePrefixDryRun:Bool;
	final rulesDryRun:Bool;
	final doltDryRun:Bool;
	final ?migrateDryRun:Bool;
	final ?migrateInspect:Bool;
}

/**
	Pure, target-neutral policy, codec, duration parsing, debounce, change-check,
	failure-throttle, and warning-formatting rules for post-write
	`dolt.auto-push` (`cmd/bd/dolt_autopush.go`, `beadshx-m13-05`).

	Why: isolates all opt-in guards, `push-state.json` serialization, duration
	parsing (`5m` default interval, `30s` default timeout), failure retry
	throttling, and diverged/PK-mismatch stderr guidance in zero-I/O Haxe that
	runs identically under `--interp` unit tests and compiled Go binaries.
**/
final class AutoPushRules {
	/** State filename written atomically inside `.beads/` (`cmd/bd/dolt_autopush.go:35`). */
	public static inline final PUSH_STATE_FILENAME = "push-state.json";

	/** Default debounce interval when `dolt.auto-push-interval` is unset or zero (`5m`). */
	public static inline final DEFAULT_INTERVAL_SECONDS = 300.0;

	/** Default bounded push timeout when `dolt.auto-push-timeout` is unset or zero (`30s`). */
	public static inline final DEFAULT_TIMEOUT_SECONDS = 30.0;

	/** Default remote name pushed by auto-push (`cmd/bd/dolt_autopush.go:170`). */
	public static inline final DEFAULT_REMOTE = "origin";

	/**
		Evaluates the opt-in and safety guard order (`cmd/bd/dolt_autopush.go:106-116`):
		1. `--sandbox` skips first with a debug message.
		2. `dolt.local-only=true` skips second with a debug message.
		3. `no-push=true` (`BD_NO_PUSH`) skips third with a debug message.
		4. Explicit opt-in `dolt.auto-push=true` (`BD_DOLT_AUTO_PUSH`) is required.

		@param sandboxMode Whether `--sandbox` is active for this store command.
		@param localOnly Value of `dolt.local-only`.
		@param autoPushEnabled Value of `dolt.auto-push` (`BD_DOLT_AUTO_PUSH`).
		@param noPush Value of `no-push` (`BD_NO_PUSH`, default `false`).
		@return Guard decision governing whether auto-push proceeds.
	**/
	public static function evaluateGuard(sandboxMode:Bool, localOnly:Bool, autoPushEnabled:Bool, noPush:Bool = false):AutoPushGuardDecision {
		if (sandboxMode)
			return GuardSkipSandbox;
		if (localOnly)
			return GuardSkipLocalOnly;
		if (noPush)
			return GuardSkipNoPush;
		if (!autoPushEnabled)
			return GuardSkipDisabled;
		return GuardProceed;
	}

	/**
		Returns the exact `BD_DEBUG` line emitted for a skipped guard decision,
		or `null` when no debug line is printed.

		@param decision Evaluated guard decision.
		@return Debug line ending with `\n`, or `null`.
	**/
	public static function guardDebugMessage(decision:AutoPushGuardDecision):Null<String> {
		return switch decision {
			case GuardSkipSandbox: "dolt auto-push: skipped (sandbox mode)\n";
			case GuardSkipLocalOnly: "dolt auto-push: skipped (dolt.local-only=true)\n";
			case GuardSkipNoPush: "dolt auto-push: skipped (no-push=true)\n";
			case GuardSkipDisabled | GuardProceed: null;
		};
	}

	/**
		Reports whether `remotes` contains an entry matching `remoteName`.

		@param remotes Configured Dolt remotes queried from `dolt_remotes`.
		@param remoteName Expected remote name (e.g. `"origin"`).
		@return `true` when a remote named `remoteName` is configured.
	**/
	public static function hasNamedRemote(remotes:Array<RemoteEntry>, remoteName:String):Bool {
		for (entry in remotes) {
			if (entry.name == remoteName)
				return true;
		}
		return false;
	}

	/**
		Extracts the minimal pure flag slice needed for mutability and preview
		classification from a parsed `Invocation`.

		@param invocation Parsed CLI invocation.
		@return Pure `InvocationClassification` record.
	**/
	public static function classifyInvocation(invocation:Invocation):InvocationClassification {
		return {
			command: invocation.command,
			branchNameSet: invocation.vcReq.branchNameSet,
			orphansFix: invocation.orphansFix,
			readyClaim: invocation.readyClaim,
			duplicatesAutoMerge: invocation.duplicates.autoMerge,
			duplicatesDryRun: invocation.duplicates.dryRun,
			doctorFix: invocation.doctorReq.fix,
			doctorClean: invocation.doctorReq.clean,
			doctorOutputPath: invocation.doctorReq.outputPath,
			doctorDryRun: invocation.doctorReq.dryRun,
			maintenanceDolt: invocation.maintenance.dolt,
			maintenanceStats: invocation.maintenance.stats,
			maintenanceAnalyze: invocation.maintenance.analyze,
			maintenanceDryRun: invocation.maintenance.dryRun,
			resetForce: invocation.resetForce,
			bootstrapDryRun: invocation.bootstrapReq.dryRun,
			createDryRun: invocation.create.dryRun,
			importDryRun: invocation.importReq.dryRun,
			deleteDryRun: invocation.deleteReq.dryRun,
			epicDryRun: invocation.epicReq.dryRun,
			renamePrefixDryRun: invocation.renamePrefix.dryRun,
			rulesDryRun: invocation.rulesReq.dryRun,
			doltDryRun: invocation.doltReq.dryRun,
			migrateDryRun: invocation.migrate.dryRun,
			migrateInspect: invocation.migrate.inspect
		};
	}

	/**
		Reports whether `c` is a non-mutating preview invocation (`--dry-run`,
		`--inspect`, `admin reset` without `--force`, or `admin compact --stats`/`--analyze`
		without `--dolt`) that must never trigger post-run auto-backup,
		auto-push, or events-journal pruning.

		@param c Extracted invocation classification flags.
		@return `true` for preview/read-only-mode flags on mutating commands.
	**/
	public static function isPreviewCommandInvocation(c:InvocationClassification):Bool {
		return switch c.command {
			case Create: c.createDryRun;
			case Import: c.importDryRun;
			case AdminReset: !c.resetForce;
			case Migrate: c.migrateDryRun == true || c.migrateInspect == true;
			case MigrateSync: c.migrateDryRun == true;
			case RulesCompact: c.rulesDryRun;
			case Delete: c.deleteDryRun;
			case EpicCloseEligible: c.epicDryRun;
			case RenamePrefix: c.renamePrefixDryRun;
			case Duplicates: c.duplicatesDryRun;
			case Purge | Prune | Compact | Gc | AdminCleanup: c.maintenanceDryRun;
			case AdminCompact: c.maintenanceDryRun || (!c.maintenanceDolt && (c.maintenanceStats || c.maintenanceAnalyze));
			case Doctor: c.doctorDryRun;
			case DoltCleanDatabases: c.doltDryRun;
			case Bootstrap: c.bootstrapDryRun;
			case _: false;
		};
	}

	/**
		Exhaustively classifies whether a parsed CLI invocation is read-only /
		non-mutating so post-run `AutoPushRunner` never executes network
		`DOLT_PUSH` or writes `.beads/push-state.json` after read-only commands.

		@param c Extracted invocation classification flags.
		@return `true` when the invocation performs no database mutation.
	**/
	public static function isReadOnlyCommandInvocation(c:InvocationClassification):Bool {
		return switch c.command {
			// Always read-only queries, status views, server lifecycle/daemon, and help groups:
			case RootHelp | Admin | Version | Where | Info | Ping | Status | Count | FindDuplicates | Search | Serve | Query | Stale | Children | Epic |
				EpicStatus | DepList | DepCycles | DepTree | Diff | GraphCheck | Graph | Blocked | Comments | History | Hooks | HooksList | Backup |
				BackupStatus | Dolt | DoltRemote | DoltRemoteList | DoltShow | DoltStatus | DoltStart | DoltStop | DoltKillall | DoltTest | DoltSet | Events |
				EventsTail | EventsExport | Export | Types | Statuses | Config | ConfigGet | ConfigList | ConfigShow | ConfigValidate | ConfigDrift |
				Conflicts | ConflictsList | ConflictsShow | Context | Label | LabelList | LabelListAll | List | MergeSlot | MergeSlotCheck | Prime | Rules |
				RulesAudit | Show | Todo | TodoList | Upgrade | UpgradeStatus | UpgradeReview | UpgradeAck | Vc | VcStatus | Snapshot: true;
			// Flag-dependent read-only / preview commands:
			case Branch: !c.branchNameSet;
			case Orphans: !c.orphansFix;
			case Ready: !c.readyClaim;
			case Duplicates: !c.duplicatesAutoMerge || c.duplicatesDryRun;
			case Doctor: c.doctorDryRun || (!c.doctorFix && !c.doctorClean && c.doctorOutputPath == "");
			case AdminCompact: c.maintenanceDryRun || (!c.maintenanceDolt && (c.maintenanceStats || c.maintenanceAnalyze));
			case AdminCleanup | Purge | Prune | Compact | Gc: c.maintenanceDryRun;
			case AdminReset: !c.resetForce;
			case Bootstrap: c.bootstrapDryRun;
			case Create: c.createDryRun;
			case Import: c.importDryRun;
			case Delete: c.deleteDryRun;
			case EpicCloseEligible: c.epicDryRun;
			case RenamePrefix: c.renamePrefixDryRun;
			case RulesCompact: c.rulesDryRun;
			case DoltCleanDatabases: c.doltDryRun;
			case Migrate: c.migrateDryRun == true || c.migrateInspect == true;
			case MigrateSync: c.migrateDryRun == true;
			// Always mutating or remote-effect commands:
			case Assign | Defer | Priority | Reclaim | Rename | Reopen | Close | Duplicate | Supersede | Link | Promote | DepAdd | DepRemove | DepRelate |
				DepUnrelate | DepBlocks | CommentsAdd | HooksInstall | HooksUninstall | HooksRun | Init | BackupInit | BackupSync | BackupRemove |
				BackupRestore | DoltRemoteAdd | DoltRemoteRemove | DoltRemoteResetData | DoltCommit | DoltPush | DoltPull | Sync | ConflictsResolve |
				LabelAdd | LabelRemove | MergeSlotCreate | MergeSlotAcquire | MergeSlotRelease | MigrateSchema | Note | Quick | TodoAdd | TodoDone | Unclaim |
				Undefer | Update | VcCommit | VcMerge: false;
		};
	}

	/**
		Parses `<beadsDir>/push-state.json` matching Go's
		`json.Unmarshal(data, &pushState)` (`cmd/bd/dolt_autopush.go:50-54`).

		Rejects malformed JSON or non-object roots; missing string fields default
		to `""`.

		@param rawJson File contents read from `push-state.json`.
		@return Parsed push state, or a parse error message.
	**/
	public static function parsePushStateJson(rawJson:String):StoreResult<PushStateRecord> {
		final parsed = JsonValue.parseTyped(rawJson);
		if (parsed == null)
			return Failure("push state contains invalid JSON");
		final fields = switch parsed {
			case ObjectValue(members): members;
			case _: return Failure("push state JSON root is not an object");
		};

		final lastPush = switch JsonValue.objectField(fields, "last_push") {
			case null | NullValue: "";
			case StringValue(v): v;
			case _: return Failure("push state field last_push is not a string");
		};
		final lastCommit = switch JsonValue.objectField(fields, "last_commit") {
			case null | NullValue: "";
			case StringValue(v): v;
			case _: return Failure("push state field last_commit is not a string");
		};

		return Success({
			lastPush: lastPush,
			lastCommit: lastCommit
		});
	}

	/**
		Encodes `state` to indented JSON matching Go's
		`json.MarshalIndent(ps, "", "  ")` (`cmd/bd/dolt_autopush.go:62`).

		@param state Watermark state record to serialize.
		@return Two-space indented JSON string without trailing newline.
	**/
	public static function encodePushStateJson(state:PushStateRecord):String {
		return '{\n  "last_push": ${Json.stringify(state.lastPush)},\n  "last_commit": ${Json.stringify(state.lastCommit)}\n}';
	}

	/**
		Parses a Go duration string (matching `time.ParseDuration` plus Viper's
		bare integer nanosecond fallback) into seconds.

		Supports signed/unsigned compound units (`ns`, `us`, `µs`, `μs`, `ms`,
		`s`, `m`, `h`), decimals (e.g. `"1.5s"`, `".5m"`), and bare `"0"`.
		Returns `null` for empty or invalid duration strings.

		@param raw Raw config string (e.g. `"5m"`, `"30s"`, `"1m30s"`, `"500ms"`).
		@return Duration in seconds, or `null` if invalid or empty.
	**/
	public static function parseGoDurationSeconds(raw:Null<String>):Null<Float> {
		if (raw == null)
			return null;
		final s = StringTools.trim(raw);
		if (s == "")
			return null;

		var idx = 0;
		var sign = 1.0;
		if (s.charAt(idx) == "-" || s.charAt(idx) == "+") {
			if (s.charAt(idx) == "-")
				sign = -1.0;
			idx++;
		}
		if (idx >= s.length)
			return null;

		if (s.substr(idx) == "0")
			return 0.0;

		// Viper's cast.ToDuration accepts bare integer nanoseconds.
		if (isAllAsciiDigits(s.substr(idx))) {
			final nanos = Std.parseFloat(s.substr(idx));
			if (Math.isNaN(nanos))
				return null;
			return sign * (nanos / 1e9);
		}

		var total = 0.0;
		var parsedAny = false;
		while (idx < s.length) {
			final numStart = idx;
			var sawDigit = false;
			while (idx < s.length && isAsciiDigit(s.charCodeAt(idx))) {
				sawDigit = true;
				idx++;
			}
			if (idx < s.length && s.charAt(idx) == ".") {
				idx++;
				while (idx < s.length && isAsciiDigit(s.charCodeAt(idx))) {
					sawDigit = true;
					idx++;
				}
			}
			if (!sawDigit)
				return null;
			final num = Std.parseFloat(s.substr(numStart, idx - numStart));
			if (Math.isNaN(num))
				return null;

			final unitStart = idx;
			while (idx < s.length && !isAsciiDigit(s.charCodeAt(idx)) && s.charAt(idx) != ".")
				idx++;
			final unit = s.substr(unitStart, idx - unitStart);
			final multiplier = unitMultiplierSeconds(unit);
			if (multiplier == null)
				return null;
			total += num * multiplier;
			parsedAny = true;
		}
		return parsedAny ? sign * total : null;
	}

	/**
		Resolves the effective debounce interval in seconds from
		`dolt.auto-push-interval`, falling back to `5m` (`300s`) when unset,
		invalid, or zero (`cmd/bd/dolt_autopush.go:135-138`).

		@param rawConfig Raw value of `dolt.auto-push-interval`.
		@return Effective debounce interval in seconds.
	**/
	public static function effectiveIntervalSeconds(rawConfig:Null<String>):Float {
		final parsed = parseGoDurationSeconds(rawConfig);
		if (parsed == null || parsed == 0.0)
			return DEFAULT_INTERVAL_SECONDS;
		return parsed;
	}

	/**
		Resolves the effective push timeout in seconds from
		`dolt.auto-push-timeout`, falling back to `30s` when unset, invalid, or
		non-positive (`cmd/bd/dolt_autopush.go:163-166`).

		@param rawConfig Raw value of `dolt.auto-push-timeout`.
		@return Effective timeout in seconds (always positive).
	**/
	public static function effectiveTimeoutSeconds(rawConfig:Null<String>):Float {
		final parsed = parseGoDurationSeconds(rawConfig);
		if (parsed == null || parsed <= 0.0)
			return DEFAULT_TIMEOUT_SECONDS;
		return parsed;
	}

	/**
		Formats a duration in seconds cleanly in Go's `time.Duration.String()`
		style (e.g. `300 -> "5m0s"`, `30 -> "30s"`, `90 -> "1m30s"`,
		`0.5 -> "500ms"`).

		@param seconds Duration in seconds.
		@return Canonical Go duration string.
	**/
	public static function formatGoDuration(seconds:Float):String {
		if (seconds == 0.0)
			return "0s";
		final neg = seconds < 0.0;
		final absSec = neg ? -seconds : seconds;
		final prefix = neg ? "-" : "";

		if (absSec < 1.0) {
			final ms = absSec * 1000.0;
			if (ms >= 1.0)
				return prefix + formatTrimmedNumber(ms) + "ms";
			final us = ms * 1000.0;
			if (us >= 1.0)
				return prefix + formatTrimmedNumber(us) + "µs";
			return prefix + formatTrimmedNumber(us * 1000.0) + "ns";
		}

		final totalMs = Math.round(absSec * 1000.0);
		final hours = Std.int(Math.floor(totalMs / 3600000.0));
		final remAfterHours = totalMs - hours * 3600000;
		final minutes = Std.int(Math.floor(remAfterHours / 60000.0));
		final remMs = remAfterHours - minutes * 60000;
		final wholeSecs = Std.int(Math.floor(remMs / 1000.0));
		final fracMs = remMs - wholeSecs * 1000;

		final secStr = fracMs == 0 ? '${wholeSecs}s' : '${formatTrimmedNumber(remMs / 1000.0)}s';
		if (hours > 0)
			return '${prefix}${hours}h${minutes}m${secStr}';
		if (minutes > 0)
			return '${prefix}${minutes}m${secStr}';
		return '${prefix}${secStr}';
	}

	/**
		Reports whether auto-push should be debounced because a push attempt
		occurred more recently than `intervalSeconds`
		(`cmd/bd/dolt_autopush.go:140-147`).

		@param hasValidLastPush Whether `push-state.json` contained a parseable `last_push`.
		@param elapsedSeconds Seconds elapsed since `last_push`.
		@param intervalSeconds Effective debounce interval in seconds.
		@return `true` when the push should be skipped for throttling.
	**/
	public static function shouldThrottle(hasValidLastPush:Bool, elapsedSeconds:Float, intervalSeconds:Float):Bool {
		return hasValidLastPush && elapsedSeconds < intervalSeconds;
	}

	/**
		Reports whether HEAD has not changed since the last successful auto-push
		(`cmd/bd/dolt_autopush.go:155-158`).

		@param previousCommit `last_commit` from `push-state.json` (empty if none).
		@param currentCommit Current `HASHOF('HEAD')` commit hash.
		@return `true` when no push is needed because the commit is unchanged.
	**/
	public static function hasUnchangedCommit(previousCommit:String, currentCommit:String):Bool {
		return previousCommit != "" && currentCommit == previousCommit;
	}

	/**
		Produces the persisted throttle state after a failed auto-push attempt:
		records `nowUtcRfc3339` in `last_push` while keeping the prior
		`last_commit` intact so recovery still detects unpushed commits
		(`cmd/bd/dolt_autopush.go:185-196`).

		@param existing Previously loaded push state, or `null` if none existed.
		@param nowUtcRfc3339 Current UTC RFC3339 timestamp.
		@return Updated `PushStateRecord` to save atomically.
	**/
	public static function nextStateOnFailure(existing:Null<PushStateRecord>, nowUtcRfc3339:String):PushStateRecord {
		return {
			lastPush: nowUtcRfc3339,
			lastCommit: existing != null ? existing.lastCommit : ""
		};
	}

	/**
		Produces the persisted watermark state after a successful auto-push
		(`cmd/bd/dolt_autopush.go:200-201`).

		@param nowUtcRfc3339 Current UTC RFC3339 timestamp.
		@param currentCommit Newly pushed `HASHOF('HEAD')` commit hash.
		@return Updated `PushStateRecord` to save atomically.
	**/
	public static function nextStateOnSuccess(nowUtcRfc3339:String, currentCommit:String):PushStateRecord {
		return {
			lastPush: nowUtcRfc3339,
			lastCommit: currentCommit
		};
	}

	/**
		Reports whether a push error indicates context deadline expiration
		(`cmd/bd/dolt_autopush.go:173`).

		@param errMsg Error message returned by `pushWithTimeout`.
		@return `true` when the push timed out.
	**/
	public static function isTimeoutError(errMsg:String):Bool {
		final lower = errMsg.toLowerCase();
		return lower.indexOf("context deadline exceeded") >= 0 || lower.indexOf("deadline exceeded") >= 0;
	}

	/**
		Formats the stderr warning emitted on a failed auto-push when neither
		`--quiet` nor `--json` is active, appending ancestor PK-mismatch or
		diverged-history guidance via `DoltRemoteRules` and `DoltView`
		(`cmd/bd/dolt_autopush.go:172-183`).

		@param errMsg Push error message returned by the storage driver.
		@param timeoutDisplay Formatted timeout string (e.g. `"30s"`).
		@return Complete stderr warning text ending with `\n`.
	**/
	public static function formatFailureWarning(errMsg:String, timeoutDisplay:String):String {
		final header = if (isTimeoutError(errMsg)) {
			'Warning: dolt auto-push timed out after ${timeoutDisplay} (remote may be unreachable)\n';
		} else {
			'Warning: dolt auto-push failed: ${errMsg}\n';
		};

		if (DoltRemoteRules.isAncestorPkMismatchError(errMsg))
			return header + DoltView.renderAncestorPkMismatchGuidance(DoltRemoteRules.ancestorPkMismatchTable(errMsg));
		if (DoltRemoteRules.isDivergedHistoryError(errMsg))
			return header + DoltView.renderDivergedHistoryGuidance();
		return header;
	}

	/**
		Formats the `BD_DEBUG` line emitted when auto-push is debounced
		(`cmd/bd/dolt_autopush.go:143-144`).

		@param elapsedRounded Rounded elapsed duration string (e.g. `"12s"`).
		@param intervalText Formatted debounce interval (e.g. `"5m0s"`).
		@return Debug log line ending with `\n`.
	**/
	public static function formatThrottledDebug(elapsedRounded:String, intervalText:String):String {
		return 'dolt auto-push: throttled (last push ${elapsedRounded} ago, interval ${intervalText})\n';
	}

	// =========================================================================
	// Helpers
	// =========================================================================

	static function unitMultiplierSeconds(unit:String):Null<Float> {
		return switch unit {
			case "ns": 1e-9;
			case "us" | "µs" | "μs": 1e-6;
			case "ms": 1e-3;
			case "s": 1.0;
			case "m": 60.0;
			case "h": 3600.0;
			case _: null;
		};
	}

	static function isAsciiDigit(c:Int):Bool {
		return c >= "0".code && c <= "9".code;
	}

	static function isAllAsciiDigits(s:String):Bool {
		if (s == "")
			return false;
		for (i in 0...s.length) {
			if (!isAsciiDigit(s.charCodeAt(i)))
				return false;
		}
		return true;
	}

	static function formatTrimmedNumber(value:Float):String {
		final rounded = Math.round(value * 1000.0) / 1000.0;
		var s = Std.string(rounded);
		if (s.indexOf(".") >= 0) {
			while (StringTools.endsWith(s, "0"))
				s = s.substr(0, s.length - 1);
			if (StringTools.endsWith(s, "."))
				s = s.substr(0, s.length - 1);
		}
		return s;
	}
}
