package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.TodoView.QUICK_ROUTE_UNAVAILABLE;
import beadshx.cli.TodoView.parseYamlCustomStatusNames;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.domain.IssuePriority;
import beadshx.domain.IssueType;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.CreateRules.CreateIssueInput;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueDetailsRequest;
import beadshx.store.IssueQueryPort;
import beadshx.store.OptionalInt;
import beadshx.store.SqlCreateWriter;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd q [title]` (`cmd/bd/quick.go`, `beadshx-m10-03`).

	Why: provides script-friendly quick issue capture that prints only the new
	issue ID to stdout (even under `--json` or `--quiet`) while reusing
	`SqlCreateWriter.createIssueInTx` inside `EmbeddedWriteAccess.runTx` without
	adding any method to `EmbeddedWritePort`.

	How:
	- Enforces `CheckReadonly("q")` (always stderr text, exit 1) before writes.
	- Refuses server-mode and proxied workspaces cleanly via `ctx.unavailableInBuild`.
	- Joins positional title args with spaces, validates `-p`/`--priority` (`0-4` or
	  `P0-P4`), normalizes `-t`/`--type`, checks exact `--parent` existence (no
	  partial-ID resolution), creates the issue (plus inherited parent labels and
	  hierarchical child ID/edge atomically in `SqlCreateWriter.createIssueInTx`),
	  flushes pending Dolt auto-commit, and prints `<id>\n`.
**/
final class QuickCommand implements CommandGroupSpec {
	public final name:String = "q";

	/** Creates the `q` quick-capture command group handler. */
	public function new() {}

	/**
		Reports whether this command group handles `command`.

		@param command Parsed CLI command.
		@return `true` only for `Command.Quick`.
	**/
	public function handles(command:Command):Bool {
		return command == Quick;
	}

	/**
		Executes `bd q [title]` inside the standard workspace and query lifecycle.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit code (`0` on success, `1` on validation or write failure).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> runWithQuery(ctx, invocation, location, query));
	}

	/**
		Validates flags and optional parent, creates the quick issue transactionally,
		flushes Dolt auto-commit, and prints only the newly minted issue ID.

		@param ctx Confined command runtime services.
		@param invocation Parsed CLI invocation.
		@param location Resolved workspace location.
		@param query Active read query port for exact parent verification.
		@return Process exit code (`0` or `1`).
	**/
	function runWithQuery(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("q", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(QUICK_ROUTE_UNAVAILABLE));

		final req = invocation.quick;
		final title = req.titleArgs.join(" ");

		final priority = switch IssuePriority.parse(req.priorityRaw) {
			case Valid(value):
				value.toInt();
			case Invalid(_):
				return ctx.runFailure(Human,
					handleError(UsageInvalidFlagValue,
						CauseMessage('invalid priority ${goQuote(req.priorityRaw)} (expected 0-4 or P0-P4, not words like high/medium/low)')));
		};

		if (req.parentId != "") {
			final detailsReq:IssueDetailsRequest = {
				includeDependents: false,
				includeComments: false,
				briefDependencies: false
			};
			switch query.issueDetails(location.path, req.parentId, detailsReq, invocation.global) {
				case Success(DetailsFound(_)):
				case Success(DetailsMissing):
					return ctx.runFailure(Human, handleError(NotFoundIssue, CauseMessage('parent issue ${req.parentId} not found')));
				case Failure(message):
					return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to check parent issue: ${message}')));
			}
		}

		final issueType = IssueType.ofStored(req.issueType).normalize().toString();
		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);

		final issueInput:CreateIssueInput = {
			id: "",
			title: title,
			description: "",
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "open",
			priority: priority,
			issueType: issueType,
			assignee: "",
			owner: "",
			estimatedMinutes: IntAbsent,
			createdBy: "",
			externalRef: null,
			sourceRepo: "",
			sourceSystem: "",
			metadata: null,
			labels: req.labels.copy(),
			ephemeral: false,
			noHistory: false,
			storageClass: "",
			wispType: "",
			molType: "",
			eventKind: "",
			actor: "",
			target: "",
			payload: "",
			dueAt: null,
			deferUntil: null,
			idPrefix: "",
			prefixOverride: ""
		};

		final createRequest:CreateIssueRequest = {
			actor: currentActor,
			issue: issueInput,
			parentId: req.parentId,
			inheritLabelsFromParent: req.parentId != "",
			dependencies: [],
			waitsFor: null,
			forceIdPrefix: false,
			idPrefixOverride: invocation.global ? "" : goTrimSpace(config.getString("issue-prefix")),
			yamlCustomStatuses: parseYamlCustomStatusNames(ctx.yamlCustomStatuses(config)),
			yamlCustomTypes: ctx.yamlCustomTypes(config),
			yamlInfraTypes: config.list("types.infra")
		};

		final created = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> switch SqlCreateWriter.createIssueInTx(tx, createRequest, false, null, false) {
				case TxCommit(txResult, _):
					// Mirrors upstream createIssueWithDeps (cmd/bd/create_atomic.go:60-65):
					// with --parent, commit atomically inside RunInTransaction as "bd: create <id>"
					// (default beads <beads@local> author via null commitAuthor);
					// without --parent, leave the working set for post-run auto-commit ("bd: q (auto-commit) by <actor>").
					final txCommitMsg = (commitNow && req.parentId != "" && tx.hasVersionedDirtyTables()) ? 'bd: create ${txResult.issue.id}' : "";
					TxCommit(txResult, txCommitMsg);
				case TxAbort(kind, message):
					TxAbort(kind, message);
			}, null) {
			case Failure(message):
				return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage(message)));
			case Success(txResult):
				txResult.issue;
			};

		if (req.parentId == "") {
			final autoCommitMsg = formatAutoCommitMessage("q", currentActor, []);
			switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
				case Success(_):
				case Failure(message):
					final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage(detail)));
			}
		}

		ctx.output.writeStdout('${created.id}\n');
		return 0;
	}
}
