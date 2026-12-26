package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.DoctorRules;
import beadshx.cli.DoctorRules.ConventionsLintInput;
import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.DoctorRules.DoctorOrphanCandidate;
import beadshx.cli.DoctorRules.PollutionIssueInput;
import beadshx.cli.DoctorRunner;
import beadshx.cli.DoctorView;
import beadshx.cli.InfoChanges;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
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

		// 3. Detect storage mode & route (`doctor.go:221-295`).
		final storageMode = DoctorRunner.detectStorageMode(invocation.directory, invocation.databasePath);
		final orchestratorRoot = req.fix && DoctorRunner.isOrchestratorRoot(absPath);
		final route = DoctorRules.resolveRoute({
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
			case RouteProxiedUnsupported:
				ctx.output.writeStderr(DoctorView.renderProxiedServerUnsupportedNote());
				0;
			case RouteOrchestratorFixRefusal:
				ctx.output.writeStderr(DoctorView.renderErrorWithHintStderr("refusing to run 'bd doctor --fix' at orchestrator workspace root",
					"Run the orchestrator's doctor command from workspace root, or run 'bd doctor --fix' inside a specific project clone", jsonMode, envelope));
				1;
			case RouteCheckHealth:
				runCheckHealth(ctx, invocation, absPath);
			case RouteEmbeddedUnsupported(commandLabel):
				emitEmbeddedUnsupported(ctx, commandLabel, jsonMode || req.agent, envelope);
				0;
			case RouteUnknownCheck(raw):
				ctx.output.writeStderr(DoctorView.renderErrorWithHintStderr('unknown check ${DoctorRules.goQuotePure(raw)}',
					"Available checks: artifacts, conventions, pollution, validate", jsonMode, envelope));
				1;
			case RouteInvalidMigration(phase):
				ctx.runFailure(Human,
					handleError(UsageInvalidFlagValue, CauseMessage('invalid migration phase ${DoctorRules.goQuotePure(phase)} (use \'pre\' or \'post\')')));
			case RouteServerSlice2Unavailable(featureLabel):
				ctx.runFailure(invocation.output, ctx.unavailableInBuild('${featureLabel} is not available yet for server-mode workspaces in this build'));
			case RouteArtifacts(clean, _):
				runArtifactsCheck(ctx, invocation, absPath, clean);
			case RouteConventions:
				runConventionsCheck(ctx, invocation, absPath);
			case RoutePollution(clean, _):
				runPollutionCheck(ctx, invocation, clean);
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
		Executes `bd doctor --check-health` using the hook-only fallback
		(`cmd/bd/doctor_health.go:21-78`, `cmd/bd/doctor/quick.go:15-74`).
	**/
	function runCheckHealth(ctx:CommandContext, invocation:Invocation, absPath:String):Int {
		if (!DoctorRunner.hasBeadsDirForRepo(absPath))
			return 0;
		final issue = DoctorRunner.checkHooksQuick(invocation.directory, InfoChanges.currentVersion);
		if (issue == "")
			return 0;
		ctx.output.writeStderr(DoctorView.renderCheckHealthHint([issue]));
		return 1;
	}

	/**
		Executes read-only `bd doctor --check=artifacts` (`cmd/bd/doctor_artifacts.go`).
		Fails closed honestly if `--clean` is requested when deletable artifacts exist.
	**/
	function runArtifactsCheck(ctx:CommandContext, invocation:Invocation, absPath:String, clean:Bool):Int {
		final report = switch DoctorRunner.scanForArtifacts(absPath) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('scanning artifacts: ${message}')));
			case Success(value):
				value;
		};

		if (report.totalCount == 0) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(DoctorView.renderArtifactsJson(report)));
			ctx.output.writeStdout(DoctorView.renderArtifactsHuman(report, ctx.terminalStyles()));
			return 0;
		}

		if (clean && report.safeDeleteCount > 0)
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild("doctor --check=artifacts --clean is not available yet in this build"));

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(DoctorView.renderArtifactsJson(report)));
		ctx.output.writeStdout(DoctorView.renderArtifactsHuman(report, ctx.terminalStyles(), clean));
		return 0;
	}

	/**
		Executes advisory `bd doctor --check=conventions` (`lint`, `stale`, `orphans`)
		by lazily opening the read-only issue query session (`cmd/bd/doctor_conventions.go`).
	**/
	function runConventionsCheck(ctx:CommandContext, invocation:Invocation, absPath:String):Int {
		if (DoctorRunner.findDirectBeadsDir(invocation.directory) == "") {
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
		Executes read-only `bd doctor --check=pollution` (`cmd/bd/doctor_pollution.go`,
		`cmd/bd/detect_pollution.go`). Fails closed honestly if `--clean` is requested
		when polluted issues are found.
	**/
	function runPollutionCheck(ctx:CommandContext, invocation:Invocation, clean:Bool):Int {
		if (DoctorRunner.findDirectBeadsDir(invocation.directory) == "") {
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

			final inputs:Array<PollutionIssueInput> = [
				for (item in allIssues)
					{
						id: item.id,
						title: item.title,
						description: item.description,
						createdAt: item.createdAt
					}
			];
			final polluted = DoctorRules.detectTestPollution(inputs);

			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(DoctorView.renderPollutionJson(polluted)));

			if (polluted.length == 0) {
				ctx.output.writeStdout(DoctorView.renderPollutionHuman(polluted));
				return 0;
			}

			if (clean)
				return ctx.runFailure(invocation.output, ctx.unavailableInBuild("doctor --check=pollution --clean is not available yet in this build"));

			ctx.output.writeStdout(DoctorView.renderPollutionHuman(polluted));
			return 0;
		});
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
