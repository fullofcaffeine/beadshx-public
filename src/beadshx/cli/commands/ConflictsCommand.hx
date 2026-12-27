package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.ConflictsView;
import beadshx.cli.DoltView;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.LayeredConfig;
import beadshx.remote.ConflictResolutionRules;
import beadshx.remote.ConflictResolutionRules.ConcludeAction;
import beadshx.remote.ConflictResolutionRules.MergeBlockersReadResult;
import beadshx.remote.ConflictResolutionRules.ParsedConflictRow;
import beadshx.remote.ConflictResolutionRules.RowResolveOutcome;
import beadshx.remote.ConflictResolutionRules.StrategyResolution;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.DoltRemoteStorePort.DoltMergeConflictSummary;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd conflicts`, `bd conflicts list`, `bd conflicts show`,
	and `bd conflicts resolve` (`cmd/bd/conflicts.go`, `beadshx-m13-06`).

	Why: wires live merge conflict discovery, field-level diff inspection,
	whole-table and modify/modify-only per-issue resolution, commit gating, and
	`--conclude` through `DoltRemoteStoreAccess`, `ConflictResolutionRules`, and
	`ConflictsView` without modifying `EmbeddedWritePort.hx`,
	`EmbeddedStorePort.hx`, or `CommandContext.hx`.
**/
final class ConflictsCommand implements CommandGroupSpec {
	public final name:String = "conflicts";

	/** Creates the `conflicts` command group handler. */
	public function new() {}

	/** Reports whether `command` belongs to the `conflicts` command group. */
	public function handles(command:Command):Bool {
		return switch command {
			case Conflicts | ConflictsList | ConflictsShow | ConflictsResolve: true;
			case _: false;
		};
	}

	/**
		Dispatches bare `bd conflicts` group help without opening a store, or
		opens the workspace store for `list`, `show`, and `resolve`.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case Conflicts:
				ctx.output.writeStdout(ConflictsView.conflictsGroupHelp(ctx.upstreamGlobalFlags()));
				0;
			case ConflictsList | ConflictsShow | ConflictsResolve:
				ctx.withIssueQuery(invocation, (_, location) -> switch invocation.command {
					case ConflictsList: runList(ctx, invocation, location);
					case ConflictsShow: runShow(ctx, invocation, location);
					case ConflictsResolve: runResolve(ctx, invocation, location);
					case _: 1;
				});
			case _:
				1;
		};
	}

	// =========================================================================
	// `bd conflicts list` (`cmd/bd/conflicts.go:63-151`)
	// =========================================================================

	function runList(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final supportErr = checkConflictSupport(ctx, invocation, location);
		if (supportErr != null)
			return supportErr;

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);

		final tables = switch DoltRemoteStoreAccess.listConflictTableKeys(location.path, databaseName) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(list):
				list;
		};

		var total = 0;
		for (t in tables)
			total += t.count;

		final blockerRead = readMergeBlockersSoft(location.path, databaseName);

		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(ConflictsView.renderConflictsListJson(total, tables, blockerRead.blockers, blockerRead.error,
				ctx.output.usesJsonEnvelope())));
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(ConflictsView.renderConflictsListHuman(total, tables, blockerRead.blockers, s -> styles.renderAccent(s)));
		if (blockerRead.error != null)
			ctx.output.writeStderr(ConflictsView.renderBlockerReadWarning(blockerRead.error));
		return 0;
	}

	// =========================================================================
	// `bd conflicts show [<issue-id>]` (`cmd/bd/conflicts.go:153-222`)
	// =========================================================================

	function runShow(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final supportErr = checkConflictSupport(ctx, invocation, location);
		if (supportErr != null)
			return supportErr;

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final req = invocation.conflictsReq;
		final wantKey = req.issueIds.length > 0 ? req.issueIds[0] : "";

		final tables = new Array<String>();
		if (req.table != "") {
			tables.push(req.table);
		} else {
			switch listSortedConflictedTables(location.path, databaseName) {
				case Failure(err):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to read conflicts: ${err}'));
				case Success(list):
					for (t in list)
						tables.push(t.table);
			}
		}

		final matched = new Array<ParsedConflictRow>();
		for (table in tables) {
			final rows = switch DoltRemoteStoreAccess.getConflictRows(location.path, databaseName, table) {
				case Failure(err):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to read conflicts for ${table}: ${err}'));
				case Success(list):
					list;
			};
			for (r in rows) {
				if (wantKey != "" && r.key != wantKey)
					continue;
				matched.push(r);
			}
		}

		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(ConflictsView.renderConflictsShowJson(matched, req.allFields, ctx.output.usesJsonEnvelope())));
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(ConflictsView.renderConflictsShowHuman(matched, wantKey, req.allFields, s -> styles.renderAccent(s)));
		return 0;
	}

	// =========================================================================
	// `bd conflicts resolve [<issue-id>...]` (`cmd/bd/conflicts.go:224-534`)
	// =========================================================================

	/**
		Executes `bd conflicts resolve [<issue-id>...]`, validating flag
		combinations before enforcing `--readonly` so invalid flags fail
		consistently, no-op `--conclude` / zero-conflict `--all` complete
		without mutating, and mutating refusals respect `--json`.
	**/
	function runResolve(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final supportErr = checkConflictSupport(ctx, invocation, location);
		if (supportErr != null)
			return supportErr;

		final config = LayeredConfig.forWorkspace(location.path);
		final databaseName = selectedDatabaseName(invocation, location);
		final req = invocation.conflictsReq;

		if (req.conclude) {
			final flagErr = ConflictResolutionRules.concludeFlagConflict(req.issueIds, req.all, req.ours, req.theirs, req.strategy, req.table, req.noCommit);
			if (flagErr != null)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(flagErr));
			ctx.checkStoreSchema();
			return runConclude(ctx, invocation, location, databaseName, config);
		}

		final strategy = switch ConflictResolutionRules.resolveStrategy(req.ours, req.theirs, req.strategy) {
			case StrategyError(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case StrategyResolved(s):
				s;
		};

		final targetErr = ConflictResolutionRules.validateResolveTarget(req.issueIds, req.all);
		if (targetErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(targetErr));

		ctx.checkStoreSchema();

		final preHead = switch DoltRemoteStoreAccess.currentCommit(location.path, databaseName, false) {
			case Success(h): h;
			case Failure(_): "";
		};

		var resolved = 0;
		if (req.all) {
			final tables = new Array<String>();
			if (req.table != "") {
				tables.push(req.table);
			} else {
				switch listSortedConflictedTables(location.path, databaseName) {
					case Failure(err):
						return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to read conflicts: ${err}'));
					case Success(list):
						for (t in list)
							tables.push(t.table);
				}
			}
			if (tables.length == 0) {
				ctx.output.writeStdout("No merge conflicts.\n");
				return 0;
			}
			if (ctx.strictReadonly(invocation, config))
				return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("conflicts resolve", false));
			for (table in tables) {
				final rows = switch DoltRemoteStoreAccess.getConflictRows(location.path, databaseName, table) {
					case Failure(err):
						return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to read conflicts for ${table}: ${err}'));
					case Success(list):
						list;
				};
				switch DoltRemoteStoreAccess.resolveConflictsTable(location.path, databaseName, table, strategy, false) {
					case Failure(err):
						return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to resolve conflicts in ${table}: ${err}'));
					case Success(_):
				}
				resolved += rows.length;
			}
		} else {
			final table = req.table == "" ? "issues" : req.table;
			if (!ConflictResolutionRules.supportsRowResolve(table)) {
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson('per-issue resolution is not supported for table ${table}; use --all --table ${table}'));
			}
			if (ctx.strictReadonly(invocation, config))
				return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("conflicts resolve", false));
			switch DoltRemoteStoreAccess.resolveConflictRows(location.path, databaseName, table, req.issueIds, strategy, false) {
				case RowResolveSucceeded(n):
					resolved = n;
				case RowResolveFailed(n, err):
					if (n > 0) {
						return ctx.runFailure(invocation.output,
							ctx.untypedErrorRespectJson('resolved ${n} of ${req.issueIds.length} conflict(s) before failing: ${err}'));
					}
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to resolve conflicts: ${err}'));
			}
		}

		final remaining = switch countTotalConflicts(location.path, databaseName) {
			case Failure(err):
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson('resolved ${resolved} conflict(s) but failed to re-check conflicts: ${err}'));
			case Success(n):
				n;
		};

		final blockerRead = readMergeBlockersSoft(location.path, databaseName);
		if (blockerRead.error != null && invocation.output != Json)
			ctx.output.writeStderr(ConflictsView.renderBlockerReadWarning(blockerRead.error));

		var committed = false;
		if (ConflictResolutionRules.shouldCommitResolution(resolved, remaining, req.noCommit, blockerRead.blockers)) {
			final msg = 'Resolve ${resolved} merge conflict(s) using ${strategy} strategy';
			switch DoltRemoteStoreAccess.commitMergeResolution(location.path, databaseName, msg, preHead, false) {
				case Failure(err):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('conflicts resolved but ${err}'));
				case Success(_):
					committed = true;
			}
		}

		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(ConflictsView.renderConflictsResolveJson(resolved, strategy, remaining, committed,
				blockerRead.blockers, blockerRead.error, ctx.output.usesJsonEnvelope())));
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(ConflictsView.renderConflictsResolveHuman(resolved, strategy, remaining, committed, blockerRead.blockers,
			s -> styles.renderAccent(s)));
		return 0;
	}

	/**
		Concludes a resolved merge (`bd conflicts resolve --conclude`), allowing
		read-only no-op checks when no merge is open and refusing mutation under
		`--readonly` while respecting `--json`.
	**/
	function runConclude(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, databaseName:String, config:LayeredConfig):Int {
		final remaining = switch countTotalConflicts(location.path, databaseName) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to read conflicts: ${err}'));
			case Success(n):
				n;
		};

		final blockerRead = readMergeBlockersSoft(location.path, databaseName);
		if (blockerRead.error != null)
			ctx.output.writeStderr(ConflictsView.renderBlockerReadWarning(blockerRead.error));

		switch ConflictResolutionRules.planConclude(remaining, blockerRead.blockers, blockerRead.error, true) {
			case ConcludeConflictsLive:
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson('${remaining} conflict(s) are still live; resolve them first (bd conflicts list)'));
			case ConcludeBlocked:
				if (invocation.output != Json) {
					final styles = ctx.terminalStyles();
					ctx.output.writeStdout(ConflictsView.renderMergeBlockers(blockerRead.blockers, s -> styles.renderAccent(s)));
				}
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson("merge not concluded: schema conflicts or constraint violations are outstanding"));
			case ConcludeNothingToConclude:
				if (invocation.output == Json) {
					return ctx.writeRenderedJsonStdout(Success(ConflictsView.renderConcludeJson(false, blockerRead.blockers, ctx.output.usesJsonEnvelope())));
				}
				ctx.output.writeStdout("No merge is in progress; nothing to conclude.\n");
				return 0;
			case ConcludeCommit:
				if (ctx.strictReadonly(invocation, config))
					return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("conflicts resolve", false));
		}

		final preHead = switch DoltRemoteStoreAccess.currentCommit(location.path, databaseName, false) {
			case Success(h): h;
			case Failure(_): "";
		};

		switch DoltRemoteStoreAccess.commitMergeResolution(location.path, databaseName, "Conclude resolved merge", preHead, false) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(_):
		}

		final afterRead = readMergeBlockersSoft(location.path, databaseName);
		if (invocation.output == Json) {
			return ctx.writeRenderedJsonStdout(Success(ConflictsView.renderConcludeJson(true, afterRead.blockers, ctx.output.usesJsonEnvelope())));
		}
		ctx.output.writeStdout("Merge committed. Push when ready: bd sync\n");
		return 0;
	}

	// =========================================================================
	// Helpers
	// =========================================================================

	function checkConflictSupport(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Null<Int> {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("bd conflicts is not supported in proxied-server mode"));
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));
		return null;
	}

	static function listSortedConflictedTables(beadsDir:String, databaseName:String):StoreResult<Array<DoltMergeConflictSummary>> {
		return switch DoltRemoteStoreAccess.listConflicts(beadsDir, databaseName) {
			case Failure(err): Failure(err);
			case Success(list):
				final copy = list.copy();
				copy.sort((a, b) -> a.table < b.table ? -1 : a.table > b.table ? 1 : 0);
				Success(copy);
		};
	}

	static function countTotalConflicts(beadsDir:String, databaseName:String):StoreResult<Int> {
		return switch listSortedConflictedTables(beadsDir, databaseName) {
			case Failure(err): Failure(err);
			case Success(tables):
				var total = 0;
				for (t in tables)
					total += t.count;
				Success(total);
		};
	}

	static function readMergeBlockersSoft(beadsDir:String, databaseName:String):MergeBlockersReadResult {
		return switch DoltRemoteStoreAccess.readMergeBlockers(beadsDir, databaseName) {
			case Success(res): res;
			case Failure(err): {blockers: ConflictResolutionRules.emptyMergeBlockers(), error: err};
		};
	}

	static function selectedDatabaseName(invocation:Invocation, location:WorkspaceLocation):String {
		return invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
	}
}
