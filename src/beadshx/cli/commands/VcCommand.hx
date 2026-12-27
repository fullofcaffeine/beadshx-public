package beadshx.cli.commands;

import beadshx.cli.BodyFileReader;
import beadshx.cli.Command;
import beadshx.cli.DoltView;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.VcView;
import beadshx.config.LayeredConfig;
import beadshx.remote.DoltRemoteRules;
import beadshx.remote.VcRules;
import beadshx.store.DoltRemoteStoreAccess;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for version-control commands: `bd branch`, `bd diff`,
	`bd vc`, `bd vc status`, `bd vc commit`, and `bd vc merge`
	(`cmd/bd/branch.go`, `cmd/bd/diff.go`, `cmd/bd/vc.go`, `beadshx-m13-05` Slice 1).

	Why: routes all 6 VC commands through `DoltRemoteStoreAccess`, `VcRules`,
	and `VcView` without modifying `EmbeddedWritePort.hx`, `EmbeddedStorePort.hx`,
	or `CommandContext.hx`.
**/
final class VcCommand implements CommandGroupSpec {
	public final name:String = "vc";

	/** Creates the version-control command group handler. */
	public function new() {}

	/** Reports whether `command` belongs to the Slice 1 version-control command set. */
	public function handles(command:Command):Bool {
		return switch command {
			case Branch | Diff | Vc | VcStatus | VcCommit | VcMerge: true;
			case _: false;
		};
	}

	/**
		Dispatches bare `bd vc` group help without opening a store, or opens the
		workspace store for `branch`, `diff`, `vc status`, `vc commit`, and
		`vc merge`.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case Vc:
				ctx.output.writeStdout(VcView.vcGroupHelp(ctx.upstreamGlobalFlags()));
				0;
			case Branch | Diff | VcStatus | VcCommit | VcMerge:
				ctx.withIssueQuery(invocation, (_, location) -> switch invocation.command {
					case Branch: runBranch(ctx, invocation, location);
					case Diff: runDiff(ctx, invocation, location);
					case VcStatus: runVcStatus(ctx, invocation, location);
					case VcCommit: runVcCommit(ctx, invocation, location);
					case VcMerge: runVcMerge(ctx, invocation, location);
					case _: 1;
				});
			case _:
				1;
		};
	}

	// =========================================================================
	// `bd branch [name]` (`cmd/bd/branch.go`)
	// =========================================================================

	/** Executes `bd branch` (list) or `bd branch <name>` (create). */
	function runBranch(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("branch is not supported in proxied-server mode"));
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		final databaseName = selectedDatabaseName(invocation, location);
		if (!invocation.vcReq.branchNameSet) {
			ctx.checkStoreSchema();
			final branches = switch DoltRemoteStoreAccess.listBranches(location.path, databaseName) {
				case Failure(err):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to list branches: ${err}'));
				case Success(list):
					list;
			};
			final current = switch DoltRemoteStoreAccess.currentBranch(location.path, databaseName) {
				case Success(branch): branch;
				case Failure(_): "";
			};
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(VcView.renderBranchListJson(current, branches)));
			final styles = ctx.terminalStyles();
			ctx.output.writeStdout(VcView.renderBranchListHuman(current, branches, s -> styles.renderAccent(s), s -> styles.statusInProgress.render(s)));
			return 0;
		}

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("branch", false));

		ctx.checkStoreSchema();
		final branchName = invocation.vcReq.branchName;
		final branchErr = VcRules.validateBranchName(branchName);
		if (branchErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to create branch: ${branchErr}'));
		return switch DoltRemoteStoreAccess.createBranch(location.path, databaseName, branchName, false) {
			case Failure(err):
				ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to create branch: ${err}'));
			case Success(_):
				if (invocation.output == Json)
					return ctx.writeRenderedJsonStdout(Success(VcView.renderBranchCreatedJson(branchName)));
				final styles = ctx.terminalStyles();
				ctx.output.writeStdout(VcView.renderBranchCreatedHuman(branchName, s -> styles.renderAccent(s)));
				0;
		};
	}

	// =========================================================================
	// `bd diff <from-ref> <to-ref>` (`cmd/bd/diff.go`)
	// =========================================================================

	/** Executes `bd diff <from-ref> <to-ref>`. */
	function runDiff(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("diff is not supported in proxied-server mode"));
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final fromRef = invocation.vcReq.diffFromRef;
		final toRef = invocation.vcReq.diffToRef;

		final entries = switch DoltRemoteStoreAccess.diffIssues(location.path, databaseName, fromRef, toRef) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to get diff: ${err}'));
			case Success(list):
				list;
		};

		// Upstream prints the plain-text empty notice even when --json is set (`cmd/bd/diff.go:50-53`).
		if (entries.length == 0) {
			ctx.output.writeStdout(VcView.renderDiffEmptyHuman(fromRef, toRef));
			return 0;
		}

		if (invocation.output == Json) {
			ctx.output.writeStdout(VcView.renderDiffJson(entries, ctx.output.usesJsonEnvelope()));
			return 0;
		}

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(VcView.renderDiffHuman(fromRef, toRef, entries, s -> styles.renderAccent(s), s -> styles.renderMuted(s),
			s -> styles.statusOpen.render(s), s -> styles.statusInProgress.render(s)));
		return 0;
	}

	// =========================================================================
	// `bd vc status` (`cmd/bd/vc.go:256-301`)
	// =========================================================================

	/** Executes `bd vc status`. */
	function runVcStatus(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("vc status is not supported in proxied-server mode"));
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final currentBranch = switch DoltRemoteStoreAccess.currentBranch(location.path, databaseName) {
			case Failure(err):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to get current branch: ${err}'));
			case Success(branch):
				branch;
		};
		final currentCommit = switch DoltRemoteStoreAccess.currentCommit(location.path, databaseName, false) {
			case Success(hash): hash;
			case Failure(_): "(unknown)";
		};

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(VcView.renderVcStatusJson(currentBranch, currentCommit)));

		final styles = ctx.terminalStyles();
		ctx.output.writeStdout(VcView.renderVcStatusHuman(currentBranch, currentCommit, s -> styles.renderAccent(s), s -> styles.statusInProgress.render(s),
			s -> styles.renderMuted(s)));
		return 0;
	}

	// =========================================================================
	// `bd vc commit` (`cmd/bd/vc.go:169-254`)
	// =========================================================================

	/** Executes `bd vc commit [-m <msg> | --stdin]` with lenient working-set open. */
	function runVcCommit(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("vc commit is not supported in proxied-server mode"));
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("vc commit", false));

		var message = invocation.vcReq.message;
		if (invocation.vcReq.stdinFlag) {
			final comboErr = VcRules.validateCommitFlagCombination(message, true);
			if (comboErr != null)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(comboErr));
			message = switch BodyFileReader.read("-") {
				case Failure(err):
					final detail = StringTools.startsWith(err, "failed to read file: ") ? err.substr(21) : err;
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to read commit message from stdin: ${detail}'));
				case Success(raw):
					VcRules.trimTrailingNewlines(raw);
			};
		}

		if (message == "")
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("commit message is required (use -m, --message, or --stdin)"));

		final databaseName = selectedDatabaseName(invocation, location);

		// Lenient open matches upstream `isWorkingSetReconcileCommand` (`cmd/bd/main.go:296-305`).
		return switch DoltRemoteStoreAccess.commitAll(location.path, databaseName, message, false, true) {
			case Failure(err):
				if (DoltRemoteRules.isNothingToCommitError(err)) {
					emitVcCommitNothing(ctx, invocation);
				} else {
					ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to commit: ${err}'));
				}
			case Success(outcome):
				if (!outcome.committed) {
					emitVcCommitNothing(ctx, invocation);
				} else {
					final hash = outcome.afterHash != "" ? outcome.afterHash : "(unknown)";
					if (invocation.output == Json)
						return ctx.writeRenderedJsonStdout(Success(VcView.renderVcCommitCreatedJson(hash, message)));
					final styles = ctx.terminalStyles();
					ctx.output.writeStdout(VcView.renderVcCommitCreatedHuman(hash, s -> styles.renderMuted(s)));
					0;
				}
		};
	}

	function emitVcCommitNothing(ctx:CommandContext, invocation:Invocation):Int {
		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(VcView.renderVcCommitNothingJson()));
		ctx.output.writeStdout(VcView.renderVcCommitNothingHuman());
		return 0;
	}

	// =========================================================================
	// `bd vc merge <branch> [--strategy ours|theirs]` (`cmd/bd/vc.go:61-164`)
	// =========================================================================

	/** Executes `bd vc merge <branch> [--strategy ours|theirs]`. */
	function runVcMerge(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		if (location.proxiedServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("vc merge is not supported in proxied-server mode"));
		if (ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(DoltView.DOLT_SERVER_ROUTE_UNAVAILABLE));

		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("vc merge", false));

		ctx.checkStoreSchema();
		final databaseName = selectedDatabaseName(invocation, location);
		final branchName = invocation.vcReq.mergeBranch;
		final branchErr = VcRules.validateBranchName(branchName);
		if (branchErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to merge branch: ${branchErr}'));
		final strategy = invocation.vcReq.strategy;

		if (strategy != "") {
			return switch DoltRemoteStoreAccess.mergeBranchWithStrategy(location.path, databaseName, branchName, strategy, false) {
				case Failure(err):
					ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to merge branch: ${err}'));
				case Success(conflicts):
					if (conflicts.length > 0) {
						if (invocation.output == Json)
							return ctx.writeRenderedJsonStdout(Success(VcView.renderVcMergeResolvedJson(branchName, conflicts.length, strategy)));
						final styles = ctx.terminalStyles();
						ctx.output.writeStdout(VcView.renderVcMergeResolvedHuman(branchName, conflicts.length, strategy, s -> styles.renderAccent(s)));
						return 0;
					}
					if (invocation.output == Json)
						return ctx.writeRenderedJsonStdout(Success(VcView.renderVcMergeCleanJson(branchName)));
					final styles = ctx.terminalStyles();
					ctx.output.writeStdout(VcView.renderVcMergeCleanHuman(branchName, s -> styles.renderAccent(s)));
					0;
			};
		}

		return switch DoltRemoteStoreAccess.mergeBranch(location.path, databaseName, branchName, false) {
			case Failure(err):
				ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('failed to merge branch: ${err}'));
			case Success(conflicts):
				if (conflicts.length > 0) {
					if (invocation.output == Json)
						return ctx.writeRenderedJsonStdout(Success(VcView.renderVcMergeConflictsJson(branchName, conflicts, ctx.output.usesJsonEnvelope())));
					final styles = ctx.terminalStyles();
					ctx.output.writeStdout(VcView.renderVcMergeConflictsHuman(branchName, conflicts, s -> styles.renderAccent(s)));
					return 0;
				}
				if (invocation.output == Json)
					return ctx.writeRenderedJsonStdout(Success(VcView.renderVcMergeCleanJson(branchName)));
				final styles = ctx.terminalStyles();
				ctx.output.writeStdout(VcView.renderVcMergeCleanHuman(branchName, s -> styles.renderAccent(s)));
				0;
		};
	}

	static function selectedDatabaseName(invocation:Invocation, location:WorkspaceLocation):String {
		return invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
	}
}
