package beadshx.store;

import beadshx.store.CreateRules.CreateBatchRequest;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.SqlCloseReopenWriter.CloseBatchItem;
import beadshx.store.SqlCloseReopenWriter.CloseBatchTxResult;
import beadshx.store.SqlCloseReopenWriter.ReopenTxResult;
import beadshx.store.SqlDependencyWriter.DependencyEdgeInput;
import beadshx.store.SqlDependencyWriter.DependencyRemoveInput;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.UpdateRules.UpdateTxResult;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;

/**
	Platform-selected embedded Dolt write boundary (M09).

	Why: keeps `ReadonlyStorePort` and `EmbeddedStorePort` strictly read-only
	while allowing CGO builds to install Haxe-owned unit-of-work writes and
	no-CGO builds to refuse embedded writes with `NO_CGO_EMBEDDED_ERROR`.
**/
interface EmbeddedWritePort {
	/**
		Adds `labels` to `issueId` inside one embedded Dolt unit-of-work
		transaction, recording `label_added` events and creating a Dolt version
		commit (`bd: update <issueId>`) when `commitNow` is true.
	**/
	function addLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool>;

	/**
		Removes `labels` from `issueId` inside one embedded Dolt unit-of-work
		transaction, recording `label_removed` events and creating a Dolt version
		commit (`bd: update <issueId>`) when `commitNow` is true.
	**/
	function removeLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool>;

	/**
		Adds `edges` atomically inside one embedded Dolt unit-of-work transaction,
		validating endpoints, hierarchy deadlocks, and cycles, updating `is_blocked`,
		and committing when `commitNow` is true.
	**/
	function addDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyEdgeInput>, actor:String, skipPerEdgeCycleCheck:Bool, commitNow:Bool,
		?autoCommitMessage:String):StoreResult<Bool>;

	/**
		Removes `(issueId -> dependsOnId)` inside one embedded Dolt unit-of-work
		transaction, recording `dependency_removed`, recomputing `is_blocked`,
		and committing when `commitNow` is true.
	**/
	function removeDependency(beadsDir:String, databaseName:String, issueId:String, dependsOnId:String, actor:String, commitNow:Bool,
		?autoCommitMessage:String):StoreResult<Bool>;

	/**
		Removes one or more dependency edges atomically inside one embedded Dolt
		unit-of-work transaction (used by bidirectional `dep unrelate`).
	**/
	function removeDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyRemoveInput>, actor:String, commitNow:Bool):StoreResult<Bool>;

	/**
		Appends one comment to `issueId` inside one embedded Dolt unit-of-work
		transaction, preserving monotonic whole-second UTC timestamps and
		creating a Dolt version commit (`bd: comment <issueId>`) when
		`commitNow` is true (skipped for wisps).
	**/
	function addComment(beadsDir:String, databaseName:String, issueId:String, author:String, text:String, commitNow:Bool):StoreResult<IssueComment>;

	/**
		Creates one issue and all create-time edges (`--parent`, `--deps`,
		`--waits-for`) atomically inside one embedded Dolt unit-of-work
		transaction, creating a Dolt version commit (`bd: create <id>`) when
		`commitNow` is true (skipped for wisp-only creates).
	**/
	function createIssue(beadsDir:String, databaseName:String, request:CreateIssueRequest, commitNow:Bool):StoreResult<StaleIssue>;

	/**
		Creates multiple issues and all their dependencies atomically inside
		one embedded Dolt unit-of-work transaction (`bd create -f <file>`).
	**/
	function createBatch(beadsDir:String, databaseName:String, request:CreateBatchRequest, commitNow:Bool):StoreResult<Array<StaleIssue>>;

	/**
		Closes `items` inside one embedded Dolt unit-of-work transaction,
		enforcing open-child and live-direct-blocker guards unless `force` is
		set, recomputing `is_blocked`, and creating one Dolt version commit
		(`bd: close <ids>`) when `commitNow` is true.
	**/
	function closeBatch(beadsDir:String, databaseName:String, items:Array<CloseBatchItem>, actor:String, session:String, force:Bool, commitNow:Bool,
		suggestNext:Bool):StoreResult<CloseBatchTxResult>;

	/**
		Reopens `issueId` inside one embedded Dolt unit-of-work transaction
		when its status is in the `done` category, clearing closed/defer fields,
		recording `reopened` (and optional `commented`) audit events,
		recomputing `is_blocked`, and creating `bd: reopen <issueId>` when
		`commitNow` is true.
	**/
	function reopenIssue(beadsDir:String, databaseName:String, issueId:String, reason:String, actor:String, commitNow:Bool,
		yamlCustomStatuses:Array<String>):StoreResult<ReopenTxResult>;

	/**
		Flushes any remaining uncommitted embedded Dolt working-set changes
		(such as tables left dirty by an earlier `--dolt-auto-commit batch`
		command) with `CALL DOLT_COMMIT('-Am', message)`, matching upstream's
		`commitPendingIfEmbedded`.
	**/
	function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool>;

	/**
		Atomically claims `issueId` for `actor` inside one embedded Dolt
		unit-of-work transaction using `row_lock` CAS, granting a 5m lease on
		durable issues and recording a `claimed` event.
	**/
	function claimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, nodeId:String, commitNow:Bool):StoreResult<IssueListItem>;

	/**
		Atomically claims the first ready issue matching `request` for `actor`
		inside one embedded Dolt unit-of-work transaction (`bd ready --claim`),
		returning `Success(null)` when no matching ready issue is claimable.
	**/
	function claimReady(beadsDir:String, databaseName:String, request:ReadyRequest, actor:String, nodeId:String,
		commitNow:Bool):StoreResult<Null<IssueListItem>>;

	/**
		Atomically releases `issueId` inside one embedded Dolt unit-of-work
		transaction (`bd unclaim`), supporting owner check / `--force` /
		`--if-assignee` CAS and optional `--reason` comment append.
	**/
	function unclaimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, force:Bool, expectedAssignee:Null<String>, reason:String,
		commitNow:Bool):StoreResult<IssueListItem>;

	/**
		Stages `tables` and creates a single Dolt version commit for pending
		working-set mutations (matching upstream `CommitPending` for multi-ID
		commands like `bd unclaim id1 id2`). Clean no-op when nothing is pending.
	**/
	function commitPendingTables(beadsDir:String, databaseName:String, tables:Array<String>, commitMessage:String, commitAuthor:String):StoreResult<Bool>;

	/**
		Applies one guarded `bd update` mutation atomically inside one embedded
		Dolt unit-of-work transaction (`SqlUpdateWriter.updateIssueInTx`).
	**/
	function updateIssue(beadsDir:String, databaseName:String, request:UpdateIssueRequest, commitNow:Bool):StoreResult<UpdateTxResult>;

	/**
		Commits any remaining dirty working-set tables after a `bd update` loop
		when `commitNow` is true (`cmd/bd/update.go:605`).
	**/
	function commitPendingUpdate(beadsDir:String, databaseName:String, actor:String, issueIds:Array<String>, commitNow:Bool):StoreResult<Bool>;

	/**
		Runs a caller-supplied unit-of-work transaction callback inside an
		embedded Dolt write session (Wave 0 Cut 1 / `beadshx-m10.2`).
		Non-generic at the interface boundary for Go compatibility; domain
		callers use `EmbeddedWriteAccess.runTx<T>`.
	**/
	function runUnitOfWork(beadsDir:String, databaseName:String, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<Bool>, ?commitAuthor:String):StoreResult<Bool>;

	/**
		Flushes any remaining uncommitted embedded Dolt working-set tables with
		`autoCommitMessage` when `commitNow` is true (Wave 0 Cut 1 / `beadshx-m10.2`).
	**/
	function finishAutoCommitPending(beadsDir:String, databaseName:String, commitNow:Bool, autoCommitMessage:Null<String>):StoreResult<Bool>;
}
