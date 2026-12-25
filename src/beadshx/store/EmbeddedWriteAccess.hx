package beadshx.store;

import beadshx.store.CreateRules.CreateBatchRequest;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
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
	Owns platform selection for Haxe-authored embedded Dolt writes (M09).

	In no-CGO builds (`prof:portable-nocgo`), no Dolt driver is linked and every
	embedded write fails with upstream's `NO_CGO_EMBEDDED_ERROR`. In CGO builds,
	`EmbeddedCgoStore` installs the real `EmbeddedLabelWriter`-backed writer.
**/
final class EmbeddedWriteAccess {
	static var implementation:EmbeddedWritePort = new UnavailableEmbeddedWriter();

	public static function install(value:EmbeddedWritePort):Bool {
		implementation = value;
		return true;
	}

	public static function addLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String,
			commitNow:Bool):StoreResult<Bool> {
		return implementation.addLabels(beadsDir, databaseName, issueId, labels, actor, commitNow);
	}

	public static function removeLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String,
			commitNow:Bool):StoreResult<Bool> {
		return implementation.removeLabels(beadsDir, databaseName, issueId, labels, actor, commitNow);
	}

	public static function addDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyEdgeInput>, actor:String, skipPerEdgeCycleCheck:Bool,
			commitNow:Bool, ?autoCommitMessage:String):StoreResult<Bool> {
		return implementation.addDependencies(beadsDir, databaseName, edges, actor, skipPerEdgeCycleCheck, commitNow, autoCommitMessage);
	}

	public static function removeDependency(beadsDir:String, databaseName:String, issueId:String, dependsOnId:String, actor:String, commitNow:Bool,
			?autoCommitMessage:String):StoreResult<Bool> {
		return implementation.removeDependency(beadsDir, databaseName, issueId, dependsOnId, actor, commitNow, autoCommitMessage);
	}

	public static function removeDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyRemoveInput>, actor:String,
			commitNow:Bool):StoreResult<Bool> {
		return implementation.removeDependencies(beadsDir, databaseName, edges, actor, commitNow);
	}

	public static function addComment(beadsDir:String, databaseName:String, issueId:String, author:String, text:String,
			commitNow:Bool):StoreResult<IssueComment> {
		return implementation.addComment(beadsDir, databaseName, issueId, author, text, commitNow);
	}

	public static function createIssue(beadsDir:String, databaseName:String, request:CreateIssueRequest, commitNow:Bool):StoreResult<StaleIssue> {
		return implementation.createIssue(beadsDir, databaseName, request, commitNow);
	}

	public static function createBatch(beadsDir:String, databaseName:String, request:CreateBatchRequest, commitNow:Bool):StoreResult<Array<StaleIssue>> {
		return implementation.createBatch(beadsDir, databaseName, request, commitNow);
	}

	public static function closeBatch(beadsDir:String, databaseName:String, items:Array<CloseBatchItem>, actor:String, session:String, force:Bool,
			commitNow:Bool, suggestNext:Bool):StoreResult<CloseBatchTxResult> {
		return implementation.closeBatch(beadsDir, databaseName, items, actor, session, force, commitNow, suggestNext);
	}

	public static function reopenIssue(beadsDir:String, databaseName:String, issueId:String, reason:String, actor:String, commitNow:Bool,
			yamlCustomStatuses:Array<String>):StoreResult<ReopenTxResult> {
		return implementation.reopenIssue(beadsDir, databaseName, issueId, reason, actor, commitNow, yamlCustomStatuses);
	}

	public static function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return implementation.commitPending(beadsDir, databaseName, message);
	}

	public static function claimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, nodeId:String,
			commitNow:Bool):StoreResult<IssueListItem> {
		return implementation.claimIssue(beadsDir, databaseName, issueId, actor, nodeId, commitNow);
	}

	public static function claimReady(beadsDir:String, databaseName:String, request:ReadyRequest, actor:String, nodeId:String,
			commitNow:Bool):StoreResult<Null<IssueListItem>> {
		return implementation.claimReady(beadsDir, databaseName, request, actor, nodeId, commitNow);
	}

	public static function unclaimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, force:Bool, expectedAssignee:Null<String>,
			reason:String, commitNow:Bool):StoreResult<IssueListItem> {
		return implementation.unclaimIssue(beadsDir, databaseName, issueId, actor, force, expectedAssignee, reason, commitNow);
	}

	public static function commitPendingTables(beadsDir:String, databaseName:String, tables:Array<String>, commitMessage:String,
			commitAuthor:String):StoreResult<Bool> {
		return implementation.commitPendingTables(beadsDir, databaseName, tables, commitMessage, commitAuthor);
	}

	public static function updateIssue(beadsDir:String, databaseName:String, request:UpdateIssueRequest, commitNow:Bool):StoreResult<UpdateTxResult> {
		return implementation.updateIssue(beadsDir, databaseName, request, commitNow);
	}

	public static function commitPendingUpdate(beadsDir:String, databaseName:String, actor:String, issueIds:Array<String>, commitNow:Bool):StoreResult<Bool> {
		return implementation.commitPendingUpdate(beadsDir, databaseName, actor, issueIds, commitNow);
	}

	/**
		Runs a typed domain write callback inside one embedded Dolt unit-of-work
		transaction without adding a new method to `EmbeddedWritePort` (Wave 0 Cut 1 / `beadshx-m10.2`).
		Fails cleanly with `NO_CGO_EMBEDDED_ERROR` in `nocgo` builds.
	**/
	public static function runTx<T>(beadsDir:String, databaseName:String, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>, ?commitAuthor:String):StoreResult<T> {
		var captured:Null<T> = null;
		return switch implementation.runUnitOfWork(beadsDir, databaseName, tx -> switch body(tx) {
			case TxCommit(value, commitMessage):
				captured = value;
				TxCommit(true, commitMessage);
			case TxAbort(kind, message):
				TxAbort(kind, message);
		}, commitAuthor) {
			case Success(_):
				Success(captured);
			case Failure(message):
				Failure(message);
		};
	}

	/**
		Sweeps any remaining uncommitted embedded Dolt working-set tables when
		`commitNow` is true and `autoCommitMessage` is non-empty.
	**/
	public static function finishAutoCommitPending(beadsDir:String, databaseName:String, commitNow:Bool, autoCommitMessage:Null<String>):StoreResult<Bool> {
		return implementation.finishAutoCommitPending(beadsDir, databaseName, commitNow, autoCommitMessage);
	}
}

private final class UnavailableEmbeddedWriter implements EmbeddedWritePort {
	public function new() {}

	public function addLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function removeLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function addDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyEdgeInput>, actor:String, skipPerEdgeCycleCheck:Bool,
			commitNow:Bool, ?autoCommitMessage:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function removeDependency(beadsDir:String, databaseName:String, issueId:String, dependsOnId:String, actor:String, commitNow:Bool,
			?autoCommitMessage:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function removeDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyRemoveInput>, actor:String,
			commitNow:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function addComment(beadsDir:String, databaseName:String, issueId:String, author:String, text:String, commitNow:Bool):StoreResult<IssueComment> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function createIssue(beadsDir:String, databaseName:String, request:CreateIssueRequest, commitNow:Bool):StoreResult<StaleIssue> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function createBatch(beadsDir:String, databaseName:String, request:CreateBatchRequest, commitNow:Bool):StoreResult<Array<StaleIssue>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function closeBatch(beadsDir:String, databaseName:String, items:Array<CloseBatchItem>, actor:String, session:String, force:Bool, commitNow:Bool,
			suggestNext:Bool):StoreResult<CloseBatchTxResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function reopenIssue(beadsDir:String, databaseName:String, issueId:String, reason:String, actor:String, commitNow:Bool,
			yamlCustomStatuses:Array<String>):StoreResult<ReopenTxResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function claimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, nodeId:String, commitNow:Bool):StoreResult<IssueListItem> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function claimReady(beadsDir:String, databaseName:String, request:ReadyRequest, actor:String, nodeId:String,
			commitNow:Bool):StoreResult<Null<IssueListItem>> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function unclaimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, force:Bool, expectedAssignee:Null<String>, reason:String,
			commitNow:Bool):StoreResult<IssueListItem> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function commitPendingTables(beadsDir:String, databaseName:String, tables:Array<String>, commitMessage:String,
			commitAuthor:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function updateIssue(beadsDir:String, databaseName:String, request:UpdateIssueRequest, commitNow:Bool):StoreResult<UpdateTxResult> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function commitPendingUpdate(beadsDir:String, databaseName:String, actor:String, issueIds:Array<String>, commitNow:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function runUnitOfWork(beadsDir:String, databaseName:String, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<Bool>,
			?commitAuthor:String):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}

	public function finishAutoCommitPending(beadsDir:String, databaseName:String, commitNow:Bool, autoCommitMessage:Null<String>):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}
}
