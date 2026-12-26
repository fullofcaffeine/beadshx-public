package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.TodoView.TODO_ADD_ROUTE_UNAVAILABLE;
import beadshx.cli.TodoView.TODO_DONE_ROUTE_UNAVAILABLE;
import beadshx.cli.TodoView.parseYamlCustomStatusNames;
import beadshx.cli.TodoView.renderTodoAddedHuman;
import beadshx.cli.TodoView.renderTodoDoneHuman;
import beadshx.cli.TodoView.renderTodoDoneJson;
import beadshx.cli.TodoView.renderTodoIssueJson;
import beadshx.cli.TodoView.renderTodoIssuesJson;
import beadshx.cli.TodoView.renderTodoListHuman;
import beadshx.cli.TodoView.todoListSearchRequest;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.ClaimRules.formatAutoCommitMessage;
import beadshx.store.CreateRules.CreateIssueInput;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueListItem;
import beadshx.store.IssueQueryPort;
import beadshx.store.IssueSearchResult.SearchFollowUps;
import beadshx.store.OptionalInt;
import beadshx.store.SqlCloseReopenWriter;
import beadshx.store.SqlCreateWriter;
import beadshx.store.StaleIssue;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd todo`, `bd todo add`, `bd todo list`, and
	`bd todo done` (`cmd/bd/todo.go`, `beadshx-m10-03`).

	Why: provides lightweight task-issue shortcuts without adding any new
	`EmbeddedWritePort` method or editing `Application.hx` command bodies.

	How:
	- `bd todo` and `bd todo list` search `issue_type="task"` (status `"open"`
	  unless `--all` on `todo list`) via `IssueQueryPort.issueSearch` with
	  `NoFollowUps`, printing raw `json.MarshalIndent` output (`null` when empty)
	  or priority+natural-ID sorted human rows.
	- `bd todo add` enforces `CheckReadonly("todo add")`, creates an open task
	  attributed to the active actor/owner via `EmbeddedWriteAccess.runTx` +
	  `SqlCreateWriter.createIssueInTx`, and prints raw JSON or `Created <id>: <title>`.
	- `bd todo done` enforces `CheckReadonly("todo done")`, performs exact
	  lookups and unchecked closes (`force = true`) via `SqlCloseReopenWriter.closeBatchInTx`,
	  logs per-ID errors to stderr while continuing, flushes Dolt auto-commit
	  once when any ID closed, and always exits `0`.
**/
final class TodoCommand implements CommandGroupSpec {
	public final name:String = "todo";

	/** Creates the `todo` command group handler. */
	public function new() {}

	/**
		Reports whether this command group handles `command`.

		@param command Parsed CLI command.
		@return `true` for `Todo`, `TodoAdd`, `TodoList`, and `TodoDone`.
	**/
	public function handles(command:Command):Bool {
		return switch command {
			case Todo | TodoAdd | TodoList | TodoDone: true;
			case _: false;
		};
	}

	/**
		Executes `bd todo` and its subcommands inside the standard workspace and
		query lifecycle.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Exact process exit code.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> runWithQuery(ctx, invocation, location, query));
	}

	/**
		Dispatches `Todo`, `TodoList`, `TodoAdd`, and `TodoDone` once the workspace
		and query port are ready.

		@param ctx Confined command runtime services.
		@param invocation Parsed CLI invocation.
		@param location Resolved workspace location.
		@param query Active issue query port.
		@return Process exit code.
	**/
	function runWithQuery(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		return switch invocation.command {
			case Todo:
				runTodoList(ctx, invocation, location, query, false);
			case TodoList:
				runTodoList(ctx, invocation, location, query, invocation.todo.all);
			case TodoAdd:
				runTodoAdd(ctx, invocation, location);
			case TodoDone:
				runTodoDone(ctx, invocation, location, query);
			case _:
				1;
		};
	}

	/**
		Lists task issues for bare `bd todo` (`showAll = false`) or `bd todo list`
		(`showAll = invocation.todo.all`).

		@param ctx Confined command runtime services.
		@param invocation Parsed CLI invocation.
		@param location Resolved workspace location.
		@param query Active issue query port.
		@param showAll When `true`, includes tasks of all statuses.
		@return `0` on success, `1` on storage or JSON encoding failure.
	**/
	function runTodoList(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort, showAll:Bool):Int {
		final searchReq = todoListSearchRequest(showAll);
		final items = switch query.issueSearch(location.path, location.databaseName, "", searchReq, NoFollowUps, invocation.global) {
			case SearchError(message):
				return ctx.runFailure(Human, handleError(StorageReadFailed, CauseMessage('failed to list TODOs: ${message}')));
			case SearchRowLimit(found, source, cap):
				return ctx.runFailure(Human,
					handleError(StorageReadFailed, CauseMessage('failed to list TODOs: search returned ${found} rows, exceeding ${source} cap of ${cap}')));
			case SearchPage(page, _):
				page.items;
		};

		final records:Array<StaleIssue> = [for (item in items) staleIssueFromListItem(item)];
		if (invocation.output == Json) {
			return switch renderTodoIssuesJson(records) {
				case Failure(message):
					ctx.runFailure(Human, handleError(InternalEncodeFailed, CauseMessage('failed to marshal JSON: ${message}')));
				case Success(rendered):
					ctx.output.writeStdout(rendered);
					0;
			};
		}

		ctx.output.writeStdout(renderTodoListHuman(records, ctx.terminalStyles()));
		return 0;
	}

	/**
		Creates a new open task issue for `bd todo add <title>` with actor/owner
		attribution and raw JSON or human confirmation output.

		@param ctx Confined command runtime services.
		@param invocation Parsed CLI invocation.
		@param location Resolved workspace location.
		@return `0` on success, `1` on refusal, validation, write, or encode failure.
	**/
	function runTodoAdd(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("todo add", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(TODO_ADD_ROUTE_UNAVAILABLE));

		final req = invocation.todo;
		final title = req.titleArgs.join(" ");
		final currentActor = ctx.actor.resolve(invocation.actor);
		final currentOwner = ctx.actor.resolveOwner();
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);

		final issueInput:CreateIssueInput = {
			id: "",
			title: title,
			description: req.description,
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "open",
			priority: req.priority,
			issueType: "task",
			assignee: currentActor,
			owner: currentOwner,
			estimatedMinutes: IntAbsent,
			createdBy: currentActor,
			externalRef: null,
			sourceRepo: "",
			sourceSystem: "",
			metadata: null,
			labels: [],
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
			parentId: "",
			inheritLabelsFromParent: false,
			dependencies: [],
			waitsFor: null,
			forceIdPrefix: false,
			idPrefixOverride: invocation.global ? "" : goTrimSpace(config.getString("issue-prefix")),
			yamlCustomStatuses: parseYamlCustomStatusNames(ctx.yamlCustomStatuses(config)),
			yamlCustomTypes: ctx.yamlCustomTypes(config),
			yamlInfraTypes: config.list("types.infra")
		};

		final created = switch EmbeddedWriteAccess.runTx(location.path, location.databaseName,
			tx -> SqlCreateWriter.createIssueInTx(tx, createRequest, false), "") {
			case Failure(message):
				return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage('failed to create TODO: ${message}')));
			case Success(txResult):
				txResult.issue;
		};

		final autoCommitMsg = formatAutoCommitMessage("add", currentActor, []);
		switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
			case Success(_):
			case Failure(message):
				final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
				return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage(detail)));
		}

		if (invocation.output == Json) {
			return switch renderTodoIssueJson(created) {
				case Failure(message):
					ctx.runFailure(Human, handleError(InternalEncodeFailed, CauseMessage('failed to marshal JSON: ${message}')));
				case Success(rendered):
					ctx.output.writeStdout(rendered);
					0;
			};
		}

		ctx.output.writeStdout(renderTodoAddedHuman(created.id, created.title, ctx.terminalStyles()));
		return 0;
	}

	/**
		Marks one or more exact issue IDs closed for `bd todo done <id> [<id>...]`.

		Per-ID lookup and close errors print to stderr and continue to the next ID;
		matches upstream `cmd/bd/todo.go:188-247` by always exiting `0` after
		processing all requested IDs.

		@param ctx Confined command runtime services.
		@param invocation Parsed CLI invocation.
		@param location Resolved workspace location.
		@param query Active issue query port for exact existence checks.
		@return `0` after processing IDs, or `1` on read-only / route / commit refusal.
	**/
	function runTodoDone(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("todo done", true));

		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(TODO_DONE_ROUTE_UNAVAILABLE));

		final req = invocation.todo;
		final reason = req.reason != "" ? req.reason : "Completed";
		final currentActor = ctx.actor.resolve(invocation.actor);
		final commitNow = ctx.shouldAutoCommitEmbedded(invocation, config);
		final closedIds = new Array<String>();

		for (issueId in req.doneIds) {
			switch query.issueSummary(location.path, location.databaseName, issueId, invocation.global) {
				case Failure(message):
					ctx.output.writeStderr('Error: failed to get issue ${issueId}: ${message}\n');
					continue;
				case Success(IssueMissing):
					// Upstream embeddeddolt.GetIssue returns wrapped ErrNotFound ("not found: issue <id>").
					ctx.output.writeStderr('Error: failed to get issue ${issueId}: not found: issue ${issueId}\n');
					continue;
				case Success(IssueFound(_)):
			}

			final closeResult = EmbeddedWriteAccess.runTx(location.path, location.databaseName,
				tx -> SqlCloseReopenWriter.closeBatchInTx(tx, [{issueId: issueId, reason: reason}], currentActor, "", true, false, false), "");
			switch closeResult {
				case Failure(message):
					ctx.output.writeStderr('Error: failed to close ${issueId}: ${message}\n');
					continue;
				case Success(batchResult):
					if (batchResult.outcomes.length > 0 && batchResult.outcomes[0].refusalKind != null) {
						ctx.output.writeStderr('Error: failed to close ${issueId}: ${batchResult.outcomes[0].refusalMessage}\n');
						continue;
					}
					closedIds.push(issueId);
			}
		}

		if (closedIds.length > 0) {
			final autoCommitMsg = formatAutoCommitMessage("done", currentActor, []);
			switch EmbeddedWriteAccess.finishAutoCommitPending(location.path, location.databaseName, commitNow, autoCommitMsg) {
				case Success(_):
				case Failure(message):
					final detail = StringTools.startsWith(message, "failed to commit:") ? message : 'failed to commit: ${message}';
					return ctx.runFailure(Human, handleError(UnclassifiedUntypedMessage, CauseMessage(detail)));
			}
		}

		if (invocation.output == Json) {
			ctx.output.writeStdout(renderTodoDoneJson(closedIds, reason));
			return 0;
		}

		final human = renderTodoDoneHuman(closedIds, ctx.terminalStyles());
		if (human != "")
			ctx.output.writeStdout(human);
		return 0;
	}

	/**
		Projects one `IssueListItem` returned by `IssueQueryPort.issueSearch` into
		the `StaleIssue` record shape expected by `TodoView` renderers.

		@param item Search result row with issue fields, labels, and long fields.
		@return `StaleIssue` copy with identical field values.
	**/
	static function staleIssueFromListItem(item:IssueListItem):StaleIssue {
		return {
			id: item.id,
			title: item.title,
			description: item.description,
			design: item.design,
			acceptanceCriteria: item.acceptanceCriteria,
			notes: item.notes,
			specId: item.specId,
			status: item.status,
			priority: item.priority,
			issueType: item.issueType,
			assignee: item.assignee,
			owner: item.owner,
			estimatedMinutes: item.estimatedMinutes,
			createdAt: item.createdAt,
			createdBy: item.createdBy,
			updatedAt: item.updatedAt,
			startedAt: item.startedAt,
			closedAt: item.closedAt,
			closeReason: item.closeReason,
			closedBySession: item.closedBySession,
			dueAt: item.dueAt,
			deferUntil: item.deferUntil,
			externalRef: item.externalRef,
			sourceSystem: item.sourceSystem,
			metadata: item.metadata,
			wispType: item.wispType,
			moleculeType: item.moleculeType,
			labels: item.labels,
			longFields: item.longFields
		};
	}
}
