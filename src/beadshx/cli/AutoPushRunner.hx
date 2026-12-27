package beadshx.cli;

import beadshx.cli.AutoPushRules.PushStateRecord;
import beadshx.config.LayeredConfig;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.ParseTimeResult;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.AtomicFileWriter;
import beadshx.store.BackupFiles;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.StoreResult;
import haxe.Int64;

/**
	Post-run automatic Dolt remote push pipeline (`maybeAutoPush`,
	`cmd/bd/dolt_autopush.go:105-206`, `beadshx-m13-05`).

	Why: after any successful non-read-only store command in an embedded
	workspace, upstream pushes to `"origin"` when explicitly opted in via
	`dolt.auto-push=true` (`BD_DOLT_AUTO_PUSH`), debounced by
	`dolt.auto-push-interval` (default `5m`), skipped when `HASHOF('HEAD')`
	is unchanged, bounded by `dolt.auto-push-timeout` (default `30s`), and
	tracked locally in `<beadsDir>/push-state.json` to avoid Dolt merge
	conflicts on multi-machine setups (GH#2466).

	How: persists `<beadsDir>/push-state.json` atomically via `AtomicFileWriter`
	(mode `0600`), throttles retry storms on failure by updating `last_push`
	while keeping `last_commit` unchanged, warns on stderr unless `--quiet` or
	`--json`, and never alters the command's exit code.
**/
@:goNative
final class AutoPushRunner {
	/** Mode `0o600` for `.beads/push-state.json`. */
	static inline final STATE_FILE_MODE = 384;

	/** Go `time.RFC3339` layout (`cmd/bd/dolt_autopush.go:141,192,200`). */
	static inline final RFC3339_LAYOUT = "2006-01-02T15:04:05Z07:00";

	/** Go `time.RFC3339Nano` fallback layout for timestamps with sub-second precision. */
	static inline final RFC3339_NANO_LAYOUT = "2006-01-02T15:04:05.999999999Z07:00";

	/**
		Runs the post-run Dolt auto-push pipeline for a command that is not
		classified as read-only (`!isReadOnlyCommand(cmd)`), honoring
		`--sandbox`, `dolt.local-only`, `no-push` (`BD_NO_PUSH`),
		`dolt.auto-push`, and configured `"origin"` presence in `dolt_remotes`.

		Never throws or alters the CLI exit code.

		@param beadsDir Active `.beads` workspace directory (may be `""` when no store opened).
		@param databaseName Selected database name (empty uses workspace default).
		@param hasOpenStore Whether a mutating embedded store invocation ran for this command.
		@param sandboxActive Whether `--sandbox` mode is active in command context.
		@param config Workspace-bound (or startup) `LayeredConfig`.
		@param quiet Whether `--quiet` is active.
		@param jsonOutput Whether `--json` output mode is active.
		@param writeStderr Writer for non-fatal push warnings.
		@param debugLog Writer for `BD_DEBUG` diagnostic lines.
	**/
	public static function maybeRun(beadsDir:String, databaseName:String, hasOpenStore:Bool, sandboxActive:Bool, config:LayeredConfig, quiet:Bool,
			jsonOutput:Bool, writeStderr:String->Void, debugLog:String->Void):Void {
		// Step 1: Opt-in and safety guards (`sandbox`, `dolt.local-only`, `no-push`, `dolt.auto-push`).
		final guard = AutoPushRules.evaluateGuard(sandboxActive, config.getBool("dolt.local-only"), config.getBool("dolt.auto-push"),
			config.getBool("no-push"));
		switch guard {
			case GuardSkipSandbox | GuardSkipLocalOnly | GuardSkipNoPush:
				final msg = AutoPushRules.guardDebugMessage(guard);
				if (msg != null)
					debugLog(msg);
				return;
			case GuardSkipDisabled:
				return;
			case GuardProceed:
		}

		// Step 2: Require an active embedded store and linked CGO Dolt remote driver.
		if (!hasOpenStore || beadsDir == "" || !DoltRemoteStoreAccess.isAvailable())
			return;

		try {
			// Step 3: Load local push state from `<beadsDir>/push-state.json`.
			final state = switch loadPushState(beadsDir) {
				case Failure(err):
					debugLog('dolt auto-push: failed to load push state: ${err}\n');
					return;
				case Success(loaded):
					loaded;
			};

			// Step 4: Debounce via `dolt.auto-push-interval` (default `5m`).
			final intervalRaw = config.getString("dolt.auto-push-interval");
			final intervalSecs = AutoPushRules.effectiveIntervalSeconds(intervalRaw);
			final intervalDisplay = formatDurationConfig(intervalRaw, intervalSecs);
			if (state != null && state.lastPush != "") {
				final parsed = parseTimestamp(state.lastPush);
				if (parsed.value2 == null) {
					final elapsedSecs = TimePkg.since(parsed.value1).seconds();
					if (AutoPushRules.shouldThrottle(true, elapsedSecs, intervalSecs)) {
						final oneSecond = TimePkg.parseDuration("1s").value1;
						final rounded = TimePkg.since(parsed.value1).round(oneSecond).toString();
						debugLog(AutoPushRules.formatThrottledDebug(rounded, intervalDisplay));
						return;
					}
				}
			}

			// Step 5: Skip cleanly when "origin" is absent from `dolt_remotes` (no warning, no state write).
			final hasOrigin = switch DoltRemoteStoreAccess.listRemotes(beadsDir, databaseName) {
				case Failure(err):
					debugLog('dolt auto-push: failed to list remotes: ${err}\n');
					return;
				case Success(remotes):
					AutoPushRules.hasNamedRemote(remotes, AutoPushRules.DEFAULT_REMOTE);
			};
			if (!hasOrigin) {
				debugLog('dolt auto-push: skipped (no ${AutoPushRules.DEFAULT_REMOTE} remote configured)\n');
				return;
			}

			// Step 6: Change detection via `SELECT HASHOF('HEAD')`.
			final currentCommit = switch DoltRemoteStoreAccess.currentCommit(beadsDir, databaseName, false) {
				case Failure(err):
					debugLog('dolt auto-push: failed to get current commit: ${err}\n');
					return;
				case Success(hash):
					hash;
			};
			if (state != null && AutoPushRules.hasUnchangedCommit(state.lastCommit, currentCommit)) {
				debugLog("dolt auto-push: no changes since last push\n");
				return;
			}

			// Step 6: Push with bounded timeout (`dolt.auto-push-timeout`, default `30s`).
			final timeoutRaw = config.getString("dolt.auto-push-timeout");
			final timeoutSecs = AutoPushRules.effectiveTimeoutSeconds(timeoutRaw);
			final timeoutDisplay = formatDurationConfig(timeoutRaw, timeoutSecs);

			debugLog('dolt auto-push: pushing to origin (timeout ${timeoutDisplay})...\n');
			switch DoltRemoteStoreAccess.pushWithTimeout(beadsDir, databaseName, AutoPushRules.DEFAULT_REMOTE, timeoutSecs) {
				case Failure(err):
					if (!quiet && !jsonOutput)
						writeStderr(AutoPushRules.formatFailureWarning(err, timeoutDisplay));
					debugLog('dolt auto-push: push error: ${err}\n');
					// Throttle retries after failure: update `last_push`, keep `last_commit`.
					final failedState = AutoPushRules.nextStateOnFailure(state, nowUtcRfc3339());
					switch savePushState(beadsDir, failedState) {
						case Failure(saveErr):
							debugLog('dolt auto-push: failed to save push state after error: ${saveErr}\n');
						case Success(_):
					}
					return;
				case Success(_):
			}

			// Step 7: Persist new push timestamp and HEAD commit hash.
			final nextState = AutoPushRules.nextStateOnSuccess(nowUtcRfc3339(), currentCommit);
			switch savePushState(beadsDir, nextState) {
				case Failure(saveErr):
					debugLog('dolt auto-push: failed to save push state: ${saveErr}\n');
				case Success(_):
			}

			debugLog("dolt auto-push: pushed successfully\n");
		} catch (error:haxe.Exception) {
			// Auto-push must never alter a successful command's exit code.
			debugLog('dolt auto-push: error: ${error.message}\n');
		}
	}

	/**
		Loads `<beadsDir>/push-state.json`, returning `Success(null)` when the
		file does not exist (`loadPushState`, `cmd/bd/dolt_autopush.go:38-55`).

		@param beadsDir Active `.beads` directory path.
		@return Parsed state, `null` when absent, or an I/O / JSON error.
	**/
	/** Upper bound for `.beads/push-state.json` reads (1 MiB). */
	static inline final MAX_PUSH_STATE_BYTES = 1024 * 1024;

	public static function loadPushState(beadsDir:String):StoreResult<Null<PushStateRecord>> {
		final dirRefusal = InitRunner.refuseSymlink(beadsDir);
		if (dirRefusal != null)
			return Failure(dirRefusal);
		final path = FilepathPkg.join(beadsDir, AutoPushRules.PUSH_STATE_FILENAME);
		final lstat = OsPkg.lstat(path);
		if (lstat.value2 != null) {
			if (OsPkg.isNotExist(lstat.value2))
				return Success(null);
			return Failure(lstat.value2.text());
		}
		final info = lstat.value1;
		if (info == null)
			return Failure('missing file metadata for ${path}');
		final mode = info.mode();
		if (mode.isSymlink() || !mode.isRegular())
			return Failure('refusing non-regular or symlinked push state file: ${path}');
		final size = Int64.parseString(StrconvPkg.formatInt(info.size(), 10));
		if (Int64.compare(size, Int64.ofInt(0)) < 0 || Int64.compare(size, Int64.ofInt(MAX_PUSH_STATE_BYTES)) > 0)
			return Failure('push state file exceeds ${MAX_PUSH_STATE_BYTES} bytes: ${path}');
		final read = OsPkg.readFile(path);
		final readErr = read.value2;
		if (readErr != null) {
			if (OsPkg.isNotExist(readErr))
				return Success(null);
			return Failure(readErr.text());
		}
		final raw = BytesPkg.newBuffer(read.value1).stringValue();
		return switch AutoPushRules.parsePushStateJson(raw) {
			case Failure(err): Failure(err);
			case Success(state): Success(state);
		};
	}

	/**
		Atomically writes `<beadsDir>/push-state.json` with mode `0600`
		(`savePushState`, `cmd/bd/dolt_autopush.go:57-67`).

		@param beadsDir Active `.beads` directory path.
		@param state Watermark state to write.
		@return `Success(true)` on commit, or an atomic-write error.
	**/
	public static function savePushState(beadsDir:String, state:PushStateRecord):StoreResult<Bool> {
		final dirRefusal = InitRunner.refuseSymlink(beadsDir);
		if (dirRefusal != null)
			return Failure(dirRefusal);
		final path = FilepathPkg.join(beadsDir, AutoPushRules.PUSH_STATE_FILENAME);
		final targetRefusal = InitRunner.refuseSymlink(path);
		if (targetRefusal != null)
			return Failure(targetRefusal);
		final content = AutoPushRules.encodePushStateJson(state);
		return switch AtomicFileWriter.writeString(path, content, STATE_FILE_MODE) {
			case AtomicWritten: Success(true);
			case AtomicCreateFailed(message): Failure(message);
			case AtomicWriteFailed(message): Failure(message);
			case AtomicFinalizeFailed(message): Failure(message);
		};
	}

	static function nowUtcRfc3339():String {
		return TimePkg.now().utc().format(RFC3339_LAYOUT);
	}

	static function parseTimestamp(raw:String):ParseTimeResult {
		final exact = TimePkg.parse(RFC3339_LAYOUT, raw);
		if (exact.value2 == null)
			return exact;
		return TimePkg.parse(RFC3339_NANO_LAYOUT, raw);
	}

	static function formatDurationConfig(raw:String, effectiveSecs:Float):String {
		if (raw != "") {
			final dur = BackupFiles.parseViperDuration(raw);
			if (dur.seconds() != 0.0)
				return dur.toString();
		}
		return AutoPushRules.formatGoDuration(effectiveSecs);
	}
}
