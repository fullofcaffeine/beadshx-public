package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.DoctorFixRules;
import beadshx.cli.DoctorFixRunner;
import beadshx.cli.DoctorRules;
import beadshx.cli.DoctorRules.ConventionsLintInput;
import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.DoctorRules.DoctorOrphanCandidate;
import beadshx.cli.DoctorRules.PollutionIssueInput;
import beadshx.cli.DoctorRunner;
import beadshx.cli.DoctorServerChecks;
import beadshx.cli.DoctorServerView;
import beadshx.cli.DoctorServerView.DoctorDiagnosticResult;
import beadshx.cli.DoctorView;
import beadshx.cli.EventsView.goJsonFloat64;
import beadshx.cli.InfoChanges;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.IssueListItem;
import beadshx.store.IssueListRequest;
import beadshx.store.IssueQueryPort;
import beadshx.store.IssueSearchResult.SearchFollowUps;
import beadshx.store.OptionalInt;
import beadshx.store.ReadyQuery;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd doctor` Slice 1 (`beadshx-m12-07`, `cmd/bd/doctor.go`,
	`doctor_health.go`, `doctor_artifacts.go`, `doctor_conventions.go`,
	`doctor_pollution.go`).

	Why: runs with `usesStore = false` (`skip_store`), validating legacy upgrade
	and `metadata.json` backend guards read-only before dispatching `--check-health`,
	read-only `--check=artifacts`, lazy-store `--check=conventions` and
	`--check=pollution`, or the exact v1.2.1 embedded-mode unsupported gate.
**/
final class DoctorCommand implements CommandGroupSpec {
	public final name:String = "doctor";

	/** Creates the `doctor` command group handler. */
	public function new() {}

	/**
		Reports whether this group owns execution of `command`.

		@param command Parsed CLI command variant.
		@return `true` only for `Command.Doctor`.
	**/
	public function handles(command:Command):Bool {
		return command == Doctor;
	}

	/**
		Executes `bd doctor` following upstream's exact pre-flight guard and
		embedded-mode dispatch order (`cmd/bd/doctor.go:202-296`).

		@param ctx Confined runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Exact process exit code (`0`, `1`, or `2` on `BEADS_MAX_ROWS` exceeded).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		final req = invocation.doctorReq;
		final jsonMode = invocation.output == Json;
		final envelope = ctx.output.usesJsonEnvelope();

		// 1. Resolve target path (`[path]` > `-C` > `BEADS_DIR` > `.`).
		final absPath = switch DoctorRunner.resolveTargetPath(req.pathArg, invocation.directory) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(UsageInvalidSelection, CauseMessage(message)));
			case Success(resolved):
				resolved;
		};

		// 2. Read-only legacy upgrade & metadata/backend validation (`doctor.go:215-219`).
		switch DoctorRunner.validateWorkspaceBackend(absPath) {
			case WorkspaceValid:
			case WorkspaceLegacyUpgrade(message):
				if (jsonMode || req.agent)
					return ctx.writeRenderedJsonStdout(Success(DoctorView.renderLegacyUpgradeJson(message)));
				ctx.output.writeStdout(DoctorView.renderLegacyUpgradeHuman(message));
				return 0;
			case WorkspaceError(message):
				return ctx.runFailure(Human, handleError(StorageConfigUnreadable, CauseMessage(message)));
		}

		// 3. Scope Invocation to explicit positional `[path]` when no explicit `--db` overrides it (`[P0-2]`),
		//    then detect storage mode & route (`doctor.go:221-298`).
		final effectiveInvocation = DoctorRules.shouldScopeInvocationToTargetPath(req.pathArg, invocation.databasePath,
			invocation.databaseFlag) ? scopeInvocationToDirectory(invocation, absPath) : invocation;
		final workspaceConfig = DoctorRunner.loadWorkspaceConfig(absPath, effectiveInvocation.directory);
		final readonlyMode = ctx.strictReadonly(effectiveInvocation, workspaceConfig);
		final storageMode = DoctorRunner.detectStorageMode(effectiveInvocation.directory, effectiveInvocation.databasePath, absPath);
		final orchestratorRoot = req.fix && DoctorRunner.isOrchestratorRoot(absPath);
		final route = DoctorRules.resolveExecutionRoute({
			proxiedServer: storageMode.proxiedServer,
			embeddedMode: storageMode.embeddedMode,
			orchestratorRoot: orchestratorRoot,
			fix: req.fix,
			checkHealth: req.checkHealth,
			perf: req.perf,
			checkFlag: req.checkFlag,
			clean: req.clean,
			yes: req.yes,
			deep: req.deep,
			server: req.server,
			migration: req.migration
		});

		return switch route {
			case ExecProxiedUnsupported:
				ctx.output.writeStderr(DoctorView.renderProxiedServerUnsupportedNote());
				0;
			case ExecOrchestratorFixRefusal:
				ctx.output.writeStderr(DoctorView.renderErrorWithHintStderr("refusing to run 'bd doctor --fix' at orchestrator workspace root",
					"Run the orchestrator's doctor command from workspace root, or run 'bd doctor --fix' inside a specific project clone", jsonMode, envelope));
				1;
			case ExecCheckHealth:
				runCheckHealth(ctx, effectiveInvocation, absPath, storageMode.embeddedMode);
			case ExecEmbeddedUnsupported(commandLabel):
				emitEmbeddedUnsupported(ctx, commandLabel, jsonMode || req.agent, envelope);
				0;
			case ExecUnknownCheck(raw):
				ctx.output.writeStderr(DoctorView.renderErrorWithHintStderr('unknown check ${DoctorRules.goQuotePure(raw)}',
					"Available checks: artifacts, conventions, pollution, validate", jsonMode, envelope));
				1;
			case ExecInvalidMigration(phase):
				ctx.runFailure(Human,
					handleError(UsageInvalidFlagValue, CauseMessage('invalid migration phase ${DoctorRules.goQuotePure(phase)} (use \'pre\' or \'post\')')));
			case ExecServerUnavailable(featureLabel):
				ctx.runFailure(effectiveInvocation.output,
					ctx.unavailableInBuild('${featureLabel} is not available yet for server-mode workspaces in this build'));
			case ExecArtifacts(clean, yes):
				runArtifactsCheck(ctx, effectiveInvocation, absPath, clean, yes, readonlyMode);
			case ExecConventions:
				runConventionsCheck(ctx, effectiveInvocation, absPath);
			case ExecPollution(clean, yes):
				runPollutionCheck(ctx, effectiveInvocation, absPath, clean, yes, readonlyMode);
			case ExecValidate:
				runValidateCheck(ctx, effectiveInvocation, absPath, readonlyMode);
			case ExecDeep:
				runDeepValidation(ctx, effectiveInvocation, absPath);
			case ExecServerHealth:
				runServerHealth(ctx, effectiveInvocation, absPath);
			case ExecFullDiagnostics:
				runFullDiagnostics(ctx, effectiveInvocation, absPath, readonlyMode);
		};
	}

	/** Emits `printEmbeddedUnsupported` to stderr (JSON when `--json` or `--agent`, prose otherwise). */
	function emitEmbeddedUnsupported(ctx:CommandContext, commandLabel:String, structured:Bool, envelope:Bool):Void {
		if (structured)
			ctx.output.writeStderr(DoctorView.renderEmbeddedUnsupportedJson(commandLabel, envelope));
		else
			ctx.output.writeStderr(DoctorView.renderEmbeddedUnsupportedHuman(commandLabel));
	}

	/**
		Executes `bd doctor --check-health` using the hook-only fallback in
		embedded mode and adding server-mode version/hint lookup when configured
		(`cmd/bd/doctor_health.go:21-78`, `cmd/bd/doctor/quick.go:15-74`).
	**/
	function runCheckHealth(ctx:CommandContext, invocation:Invocation, absPath:String, embeddedMode:Bool):Int {
		if (!DoctorRunner.hasBeadsDirForRepo(absPath))
			return 0;
		final issues = new Array<String>();
		if (!embeddedMode) {
			final extras = DoctorServerChecks.checkHealthServerExtras(DoctorRunner.resolveBeadsDirForRepo(absPath), InfoChanges.currentVersion);
			if (extras.suppressed)
				return 0;
			if (extras.versionIssue != "")
				issues.push(extras.versionIssue);
		}
		final hookIssue = DoctorRunner.checkHooksQuick(absPath, InfoChanges.currentVersion);
		if (hookIssue != "")
			issues.push(hookIssue);
		if (issues.length == 0)
			return 0;
		ctx.output.writeStderr(DoctorView.renderCheckHealthHint(issues));
		return 1;
	}

	/**
		Executes `bd doctor --check=artifacts [--clean] [--yes]`
		(`cmd/bd/doctor_artifacts.go:14-130`, `cmd/bd/doctor/fix/artifacts.go`).

		Enforces `--readonly` before mutating when `clean` is requested without `--dry-run`,
		and skips all cleanup mutations when `--dry-run` is active.
	**/
	function runArtifactsCheck(ctx:CommandContext, invocation:Invocation, absPath:String, clean:Bool, yes:Bool, readonlyMode:Bool):Int {
		final shouldClean = clean && !invocation.doctorReq.dryRun;
		if (shouldClean && readonlyMode)
			return ctx.runFailure(Human, ctx.readOnlyRefusal("doctor", true));

		var report = switch DoctorRunner.scanForArtifacts(absPath) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('scanning artifacts: ${message}')));
			case Success(value):
				value;
		};

		if (report.totalCount == 0) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(DoctorView.renderArtifactsJson(report, false)));
			ctx.output.writeStdout(DoctorView.renderArtifactsHuman(report, ctx.terminalStyles()));
			return 0;
		}

		if (invocation.output == Json) {
			// GH#2438: --json + --clean skips interactive prompt, cleans safe artifacts, then re-scans.
			if (shouldClean && report.safeDeleteCount > 0) {
				switch DoctorFixRunner.cleanClassicArtifacts(absPath, ctx.output.writeStdout) {
					case Failure(message):
						return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('during cleanup: ${message}')));
					case Success(_):
				}
				report = switch DoctorRunner.scanForArtifacts(absPath) {
					case Failure(message):
						return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('re-scanning artifacts: ${message}')));
					case Success(value):
						value;
				};
			}
			return ctx.writeRenderedJsonStdout(Success(DoctorView.renderArtifactsJson(report, true)));
		}

		ctx.output.writeStdout(DoctorView.renderArtifactsHuman(report, ctx.terminalStyles(), shouldClean));
		if (!shouldClean || report.safeDeleteCount == 0)
			return 0;

		if (!yes) {
			ctx.output.writeStdout(DoctorServerView.renderArtifactsCleanPrompt(report.safeDeleteCount));
			final response = DoctorFixRunner.readLineFromStdin();
			if (response == null || !DoctorFixRules.isConfirmCleanAccepted(response)) {
				ctx.output.writeStdout("Canceled.\n");
				return 0;
			}
		}

		return switch DoctorFixRunner.cleanClassicArtifacts(absPath, ctx.output.writeStdout) {
			case Failure(message):
				ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('during cleanup: ${message}')));
			case Success(_):
				0;
		};
	}

	/**
		Executes advisory `bd doctor --check=conventions` (`lint`, `stale`, `orphans`)
		by lazily opening the read-only issue query session (`cmd/bd/doctor_conventions.go`).
	**/
	function runConventionsCheck(ctx:CommandContext, invocation:Invocation, absPath:String):Int {
		if (invocation.databasePath == "" && DoctorRunner.findDirectBeadsDir(invocation.directory) == "") {
			return ctx.runFailure(Human,
				handleError(NotFoundWorkspace, CauseMessage("no beads database found.\nHint: run 'bd init' to create a database in the current directory")));
		}

		return ctx.withIssueQuery(invocation, (query, location) -> {
			final checks = new Array<DoctorCheck>();

			// 1. conventions.lint (honors BEADS_MAX_ROWS env-only cap -> exit 2).
			final maxRowsEnv = DoctorRules.parseMaxRowsEnvOnly(DoctorRunner.envValue("BEADS_MAX_ROWS"));
			if (maxRowsEnv.warning != "")
				ctx.output.writeStderr(maxRowsEnv.warning);
			final lintReq = doctorSearchRequest("open", maxRowsEnv.maxRows);
			switch query.issueSearch(location.path, location.databaseName, "", lintReq, NoFollowUps, invocation.global) {
				case SearchRowLimit(found, source, cap):
					ctx.output.writeStderr(DoctorView.renderMaxRowsExceededStderr(found, source, cap));
					return 2;
				case SearchError(message):
					checks.push({
						name: "conventions.lint",
						status: DoctorRules.STATUS_WARNING,
						message: 'error reading issues: ${message}',
						detail: "",
						fix: "",
						category: DoctorRules.CATEGORY_CONVENTIONS
					});
				case SearchPage(page, _):
					if (maxRowsEnv.maxRows > 0 && page.items.length > maxRowsEnv.maxRows) {
						ctx.output.writeStderr(DoctorView.renderMaxRowsExceededStderr(page.items.length, maxRowsEnv.source, maxRowsEnv.maxRows));
						return 2;
					}
					final inputs:Array<ConventionsLintInput> = [
						for (item in page.items)
							{
								issueType: item.issueType,
								description: item.description,
								acceptanceCriteria: item.acceptanceCriteria
							}
					];
					checks.push(DoctorRules.evaluateConventionsLint(inputs));
			}

			// 2. conventions.stale (14 days, limit 100).
			switch query.issueStale(location.path, location.databaseName, {
				days: DoctorRules.CONVENTIONS_STALE_DAYS,
				status: "",
				limit: DoctorRules.CONVENTIONS_STALE_LIMIT
			}, invocation.global) {
				case Failure(message):
					checks.push({
						name: "conventions.stale",
						status: DoctorRules.STATUS_WARNING,
						message: 'error checking stale issues: ${message}',
						detail: "",
						fix: "",
						category: DoctorRules.CATEGORY_CONVENTIONS
					});
				case Success(staleIssues):
					checks.push(DoctorRules.evaluateConventionsStale(staleIssues.length));
			}

			// 3. conventions.orphans (open/in_progress issues referenced in git commits).
			checks.push(runConventionsOrphans(invocation, absPath, location, query));

			if (invocation.output == Json) {
				return ctx.writeRenderedJsonStdout(Success(DoctorView.renderConventionsJson(absPath, checks, ctx.output.usesJsonEnvelope())));
			}
			ctx.output.writeStdout(DoctorView.renderConventionsHuman(checks, ctx.terminalStyles()));
			return 0;
		});
	}

	/** Evaluates `conventions.orphans` against git history at `absPath` (`cmd/bd/doctor_conventions.go:199-227`). */
	function runConventionsOrphans(invocation:Invocation, absPath:String, location:WorkspaceLocation, query:IssueQueryPort):DoctorCheck {
		final repo = DoctorRunner.openGitHistoryForPath(absPath);
		if (repo == null)
			return DoctorRules.evaluateConventionsOrphans(0, false);

		final configuredPrefix = LayeredConfig.forWorkspace(location.path).getString("issue-prefix");
		final readsStoredPrefix = configuredPrefix == "";
		final check = switch query.issueOrphanCandidates(location.path, location.databaseName, doctorSearchRequest("", 0), readsStoredPrefix,
			invocation.global, repo.deadline()) {
			case Failure(_):
				DoctorRules.evaluateConventionsOrphans(0, true);
			case Success(scan):
				if (scan.candidates.length == 0) {
					DoctorRules.evaluateConventionsOrphans(0, false);
				} else {
					switch repo.log() {
						case Failure(_):
							DoctorRules.evaluateConventionsOrphans(0, true);
						case Success(log):
							final prefix = configuredPrefix != "" ? configuredPrefix : (scan.prefix != "" ? scan.prefix : "bd");
							final candidates:Array<DoctorOrphanCandidate> = [
								for (c in scan.candidates)
									{id: c.id, title: c.title, status: c.status}
							];
							final matched = DoctorRules.matchOrphanCommits(candidates, prefix, log);
							DoctorRules.evaluateConventionsOrphans(matched.length, false);
					}
				}
		};
		repo.close();
		return check;
	}

	/**
		Executes `bd doctor --check=pollution [--clean] [--yes]`
		(`cmd/bd/doctor_pollution.go:16-142`, `cmd/bd/detect_pollution.go`).

		Enforces `--readonly` before mutating when `clean` is requested without
		`--dry-run`, scopes workspace discovery to `invocation` (already bound to
		`absPath` when positional `[path]` was provided), writes the backup file
		inside `location.path`, and delegates deletion to `SqlDeleteWriter.deleteInTx`.
	**/
	function runPollutionCheck(ctx:CommandContext, invocation:Invocation, absPath:String, clean:Bool, yes:Bool, readonlyMode:Bool):Int {
		final shouldClean = clean && !invocation.doctorReq.dryRun;
		if (shouldClean && readonlyMode)
			return ctx.runFailure(Human, ctx.readOnlyRefusal("doctor", true));

		if (invocation.databasePath == "" && DoctorRunner.findDirectBeadsDir(invocation.directory) == "") {
			return ctx.runFailure(Human,
				handleError(NotFoundWorkspace, CauseMessage("no beads database found.\nHint: run 'bd init' to create a database in the current directory")));
		}

		return ctx.withIssueQuery(invocation, (query, location) -> {
			final maxRowsEnv = DoctorRules.parseMaxRowsEnvOnly(DoctorRunner.envValue("BEADS_MAX_ROWS"));
			if (maxRowsEnv.warning != "")
				ctx.output.writeStderr(maxRowsEnv.warning);
			final req = doctorSearchRequest("", maxRowsEnv.maxRows);
			final allIssues = switch query.issueSearch(location.path, location.databaseName, "", req, NoFollowUps, invocation.global) {
				case SearchRowLimit(found, source, cap):
					ctx.output.writeStderr(DoctorView.renderMaxRowsExceededStderr(found, source, cap));
					return 2;
				case SearchError(message):
					return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('fetching issues: ${message}')));
				case SearchPage(page, _):
					if (maxRowsEnv.maxRows > 0 && page.items.length > maxRowsEnv.maxRows) {
						ctx.output.writeStderr(DoctorView.renderMaxRowsExceededStderr(page.items.length, maxRowsEnv.source, maxRowsEnv.maxRows));
						return 2;
					}
					page.items;
			};

			final byId = new Map<String, IssueListItem>();
			final inputs = new Array<PollutionIssueInput>();
			for (item in allIssues) {
				byId.set(item.id, item);
				inputs.push({
					id: item.id,
					title: item.title,
					description: item.description,
					createdAt: item.createdAt
				});
			}
			final polluted = DoctorRules.detectTestPollution(inputs);

			// Upstream quirk (`cmd/bd/doctor_pollution.go:62-81`): --json returns without cleaning.
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(DoctorView.renderPollutionJson(polluted, goJsonFloat64)));

			if (polluted.length == 0) {
				ctx.output.writeStdout(DoctorView.renderPollutionHuman(polluted));
				return 0;
			}

			ctx.output.writeStdout(DoctorView.renderPollutionHuman(polluted, !shouldClean));
			if (!shouldClean)
				return 0;

			if (!yes) {
				ctx.output.writeStdout(DoctorServerView.renderPollutionCleanPrompt(polluted.length));
				final response = DoctorFixRunner.readLineFromStdin();
				if (response == null || !DoctorFixRules.isConfirmCleanAccepted(response)) {
					ctx.output.writeStdout("Canceled.\n");
					return 0;
				}
			}

			final cfg = LayeredConfig.forWorkspace(location.path);
			if (ctx.strictReadonly(invocation, cfg))
				return ctx.runFailure(Human, ctx.readOnlyRefusal("doctor", true));

			final backupDisplayPath = ".beads/pollution-backup.jsonl";
			final backupDiskPath = DoctorRunner.joinPath(location.path, "pollution-backup.jsonl");
			final pollutedItems = new Array<IssueListItem>();
			final pollutedIds = new Array<String>();
			for (entry in polluted) {
				pollutedIds.push(entry.id);
				final item = byId.get(entry.id);
				if (item != null)
					pollutedItems.push(item);
			}

			switch DoctorFixRunner.backupPollutedIssues(backupDiskPath, pollutedItems) {
				case Failure(message):
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('backing up issues: ${message}')));
				case Success(_):
			}
			ctx.output.writeStdout('Backed up ${polluted.length} issues to ${backupDisplayPath}\n');
			ctx.output.writeStdout('\nDeleting ${polluted.length} issues...\n');

			if (location.proxiedServer || ctx.opensServerStore(location)) {
				return ctx.runFailure(Human,
					ctx.unavailableInBuild("doctor --check=pollution --clean deletion requires embedded Dolt or writable server transport"));
			}
			final commitNow = ctx.shouldAutoCommitEmbedded(invocation, cfg);
			final currentActor = ctx.actor.resolve(invocation.actor);
			final deleted = DoctorFixRunner.deletePollutedIssuesEmbedded(location.path, location.databaseName, pollutedIds, currentActor, commitNow,
				ctx.output.writeStderr);
			ctx.output.writeStdout(DoctorServerView.renderPollutionCleanSummary(deleted, backupDisplayPath, ctx.terminalStyles()));
			return 0;
		});
	}

	/** Executes server-mode `bd doctor --server` (`cmd/bd/doctor_health.go:104-123`). */
	function runServerHealth(ctx:CommandContext, invocation:Invocation, absPath:String):Int {
		final result = DoctorServerChecks.runServerHealthChecks(absPath);
		if (invocation.output == Json)
			ctx.output.writeStdout(DoctorServerView.renderServerHealthJson(result));
		else
			ctx.output.writeStdout(DoctorServerView.renderServerHealthHuman(result, ctx.terminalStyles()));
		return result.overallOk ? 0 : 1;
	}

	/**
		Executes server-mode `bd doctor --check=validate [--fix]` (`cmd/bd/doctor_validate.go`).

		Enforces `--readonly` before mutating when `--fix` is active without `--dry-run`.
	**/
	function runValidateCheck(ctx:CommandContext, invocation:Invocation, absPath:String, readonlyMode:Bool):Int {
		final req = invocation.doctorReq;
		final shouldFix = req.fix && !req.dryRun;
		if (shouldFix && readonlyMode)
			return ctx.runFailure(Human, ctx.readOnlyRefusal("doctor", true));
		var entries = DoctorServerChecks.collectValidateChecks(absPath, req.orchestrator, req.orchestratorDuplicatesThreshold);
		if (shouldFix) {
			DoctorFixRunner.applyValidateFixes(absPath, entries, req.yes, req.verbose, ctx.output, ctx.terminalStyles());
			entries = DoctorServerChecks.collectValidateChecks(absPath, req.orchestrator, req.orchestratorDuplicatesThreshold);
		}
		final overallOk = DoctorServerView.validateOverallOk(entries);
		if (invocation.output == Json) {
			final writeRc = ctx.writeRenderedJsonStdout(Success(DoctorServerView.renderValidateJson(absPath, entries, ctx.output.usesJsonEnvelope())));
			if (writeRc != 0)
				return writeRc;
			return overallOk ? 0 : 1;
		}
		ctx.output.writeStdout(DoctorServerView.renderValidateHuman(entries, ctx.terminalStyles(), shouldFix));
		return overallOk ? 0 : 1;
	}

	/** Executes server-mode `bd doctor --deep` (`cmd/bd/doctor_health.go:81-101`). */
	function runDeepValidation(ctx:CommandContext, invocation:Invocation, absPath:String):Int {
		ctx.output.writeStdout(DoctorServerView.renderDeepValidationBanner());
		final result = DoctorServerChecks.runDeepValidation(absPath);
		if (invocation.output == Json)
			ctx.output.writeStdout(DoctorServerView.renderDeepValidationJson(result));
		else
			ctx.output.writeStdout(DoctorServerView.renderDeepValidationHuman(result));
		return result.overallOk ? 0 : 1;
	}

	/**
		Executes full server-mode `bd doctor [--dry-run] [--fix] [--output <file>] [--agent]`
		(`cmd/bd/doctor.go:297-339`).

		Enforces `--readonly` before any non-`--dry-run` `--fix` or `--output` file
		export, and forwards `readonlyMode` to `DoctorServerChecks.runFullDiagnostics`
		so permission checks avoid disk write probes under `--readonly` / `--dry-run`.
	**/
	function runFullDiagnostics(ctx:CommandContext, invocation:Invocation, absPath:String, readonlyMode:Bool):Int {
		final req = invocation.doctorReq;
		if (readonlyMode && ((req.fix && !req.dryRun) || req.outputPath != ""))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("doctor", true));
		final jsonMode = invocation.output == Json;
		final skipNetwork = jsonMode || !ctx.output.isStdoutTerminal();
		var result:DoctorDiagnosticResult = DoctorServerChecks.runFullDiagnostics(absPath, req, skipNetwork, readonlyMode);

		if (req.dryRun) {
			ctx.output.writeStdout(DoctorFixRules.renderDryRunPlan(result.checks, ctx.terminalStyles()));
		} else if (req.fix) {
			DoctorFixRunner.applyFixes(absPath, result.checks, {
				yes: req.yes,
				interactive: req.interactive,
				verbose: req.verbose,
				fixChildParent: req.fixChildParent
			}, ctx.output, ctx.terminalStyles());
			ctx.output.writeStdout("\nVerifying fixes...\n");
			result = DoctorServerChecks.runFullDiagnostics(absPath, req, skipNetwork, readonlyMode);
		}

		if (req.outputPath != "" || jsonMode) {
			result = {
				path: result.path,
				checks: result.checks,
				overallOk: result.overallOk,
				cliVersion: result.cliVersion,
				timestamp: DoctorRunner.nowUtcRfc3339(),
				platform: DoctorServerChecks.collectPlatformInfo(absPath),
				suppressedCount: result.suppressedCount
			};
		}

		if (req.outputPath != "" && !req.dryRun) {
			switch DoctorServerChecks.exportDiagnosticsFile(req.outputPath, DoctorServerView.renderDoctorExportJson(result)) {
				case Failure(message):
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('failed to export diagnostics: ${message}')));
				case Success(_):
					ctx.output.writeStdout('✓ Diagnostics exported to ${req.outputPath}\n');
			}
		}

		if (req.agent) {
			final agentResult = DoctorServerView.buildAgentResult(result);
			if (jsonMode) {
				final rc = ctx.writeRenderedJsonStdout(Success(DoctorServerView.renderAgentResultJson(agentResult, ctx.output.usesJsonEnvelope())));
				if (rc != 0)
					return rc;
			} else {
				ctx.output.writeStdout(DoctorServerView.renderAgentDiagnosticsHuman(agentResult));
			}
		} else if (jsonMode) {
			final rc = ctx.writeRenderedJsonStdout(Success(DoctorServerView.renderDoctorResultJson(result, ctx.output.usesJsonEnvelope())));
			if (rc != 0)
				return rc;
		} else if (req.outputPath == "") {
			ctx.output.writeStdout(DoctorServerView.renderDoctorHuman(result, req.verbose, ctx.terminalStyles()));
		}

		return result.overallOk ? 0 : 1;
	}

	/**
		Returns a shallow copy of `invocation` whose `directory` is bound to
		`directory`, scoping workspace discovery and store queries to a positional
		`bd doctor <path>` target without mutating the original invocation.

		@param invocation Original parsed CLI invocation.
		@param directory Resolved absolute target directory path.
		@return Target-scoped `Invocation` copy.
	**/
	static function scopeInvocationToDirectory(invocation:Invocation, directory:String):Invocation {
		return {
			command: invocation.command,
			output: invocation.output,
			actor: invocation.actor,
			directory: directory,
			databasePath: invocation.databasePath,
			databaseVariable: invocation.databaseVariable,
			databaseName: invocation.databaseName,
			global: invocation.global,
			readonly: invocation.readonly,
			ignoreSchemaSkew: invocation.ignoreSchemaSkew,
			quiet: invocation.quiet,
			noColor: invocation.noColor,
			sandbox: invocation.sandbox,
			verbose: invocation.verbose,
			jsonFlag: invocation.jsonFlag,
			databaseFlag: invocation.databaseFlag,
			actorFlag: invocation.actorFlag,
			cpuProfile: invocation.cpuProfile,
			memProfilePath: invocation.memProfilePath,
			showHelp: invocation.showHelp,
			helpCommand: invocation.helpCommand,
			helpTopic: invocation.helpTopic,
			rootCommand: invocation.rootCommand,
			infoSchema: invocation.infoSchema,
			infoWhatsNew: invocation.infoWhatsNew,
			infoThanks: invocation.infoThanks,
			statusSkipBlocked: invocation.statusSkipBlocked,
			statusAssigned: invocation.statusAssigned,
			countRequest: invocation.countRequest,
			countGroup: invocation.countGroup,
			readyRequest: invocation.readyRequest,
			readyPretty: invocation.readyPretty,
			readyPlain: invocation.readyPlain,
			readyClaim: invocation.readyClaim,
			readyGated: invocation.readyGated,
			readyMolecule: invocation.readyMolecule,
			readyExplain: invocation.readyExplain,
			searchQuery: invocation.searchQuery,
			queryRequest: invocation.queryRequest,
			staleRequest: invocation.staleRequest,
			orphansDetails: invocation.orphansDetails,
			orphansFix: invocation.orphansFix,
			listRequest: invocation.listRequest,
			listWarning: invocation.listWarning,
			deferredCheck: invocation.deferredCheck,
			readyModeCheck: invocation.readyModeCheck,
			maxRowsCheck: invocation.maxRowsCheck,
			readyFilterCheck: invocation.readyFilterCheck,
			doltAutoCommit: invocation.doltAutoCommit,
			listFlat: invocation.listFlat,
			listLong: invocation.listLong,
			listNoPager: invocation.listNoPager,
			listDepsMode: invocation.listDepsMode,
			agentMode: invocation.agentMode,
			showShort: invocation.showShort,
			showLong: invocation.showLong,
			showCurrent: invocation.showCurrent,
			watchMode: invocation.watchMode,
			showThread: invocation.showThread,
			showRefs: invocation.showRefs,
			showChildren: invocation.showChildren,
			showIncludeDependents: invocation.showIncludeDependents,
			showIncludeComments: invocation.showIncludeComments,
			showBriefDependencies: invocation.showBriefDependencies,
			showIds: invocation.showIds,
			depType: invocation.depType,
			depWrite: invocation.depWrite,
			closeWrite: invocation.closeWrite,
			reopenReason: invocation.reopenReason,
			depListSelection: invocation.depListSelection,
			depTree: invocation.depTree,
			graph: invocation.graph,
			comments: invocation.comments,
			create: invocation.create,
			history: invocation.history,
			events: invocation.events,
			typesSections: invocation.typesSections,
			configKey: invocation.configKey,
			configSource: invocation.configSource,
			note: invocation.note,
			unclaim: invocation.unclaim,
			assign: invocation.assign,
			priority: invocation.priority,
			deferReq: invocation.deferReq,
			undefer: invocation.undefer,
			reclaim: invocation.reclaim,
			update: invocation.update,
			exportReq: invocation.exportReq,
			importReq: invocation.importReq,
			hooksRun: invocation.hooksRun,
			quick: invocation.quick,
			todo: invocation.todo,
			hooksInstall: invocation.hooksInstall,
			initReq: invocation.initReq,
			bootstrapReq: invocation.bootstrapReq,
			backupPath: invocation.backupPath,
			backupRestoreForce: invocation.backupRestoreForce,
			resetForce: invocation.resetForce,
			primeReq: invocation.primeReq,
			rulesReq: invocation.rulesReq,
			deleteReq: invocation.deleteReq,
			relationReq: invocation.relationReq,
			promoteReq: invocation.promoteReq,
			epicReq: invocation.epicReq,
			rename: invocation.rename,
			renamePrefix: invocation.renamePrefix,
			duplicates: invocation.duplicates,
			findDuplicates: invocation.findDuplicates,
			maintenance: invocation.maintenance,
			doctorReq: invocation.doctorReq,
			doltReq: invocation.doltReq,
			syncReq: invocation.syncReq,
			vcReq: invocation.vcReq,
			conflictsReq: invocation.conflictsReq,
			mergeSlot: invocation.mergeSlot,
			migrate: invocation.migrate,
			serveReq: invocation.serveReq
		};
	}

	/** Builds a clean `IssueListRequest` for doctor's unfiltered / status-only `SearchIssues` reads. */
	static function doctorSearchRequest(status:String, maxRows:Int):IssueListRequest {
		final effectiveLimit = maxRows > 0 && maxRows < 2147483647 ? maxRows + 1 : 0;
		return {
			status: status,
			issueType: "",
			assignee: "",
			titleSearch: "",
			specPrefix: "",
			idFilter: "",
			labels: [],
			labelsAny: [],
			excludeLabels: [],
			labelPattern: "",
			labelRegex: "",
			titleContains: "",
			descriptionContains: "",
			notesContains: "",
			externalContains: "",
			externalRef: "",
			timeFilters: [],
			priority: OptionalInt.IntAbsent,
			priorityMin: OptionalInt.IntAbsent,
			priorityMax: OptionalInt.IntAbsent,
			all: true,
			ready: false,
			noAssignee: false,
			noLabels: false,
			emptyDescription: false,
			skipLabels: false,
			brief: false,
			pinned: false,
			noPinned: false,
			includeTemplates: true,
			includeGates: true,
			includeInfra: true,
			excludeTypes: [],
			parentId: "",
			noParent: false,
			moleculeType: "",
			wispType: "",
			deferred: false,
			overdue: false,
			metadataFields: [],
			hasMetadataKey: "",
			format: "",
			sortBy: "",
			reverse: false,
			limit: OptionalInt.IntPresent(effectiveLimit),
			offset: OptionalInt.IntAbsent,
			maxRows: maxRows > 0 ? OptionalInt.IntPresent(maxRows) : OptionalInt.IntAbsent,
			maxRowsSource: maxRows > 0 ? "BEADS_MAX_ROWS" : "",
			skipCounts: true,
			blockingAnnotations: false,
			readyQuery: ReadyQuery.ReadyWork
		};
	}
}
