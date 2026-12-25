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
import beadshx.store.uow.EmbeddedWriteSession;
import beadshx.store.uow.EmbeddedWriteSession.EmbeddedWriteConfig;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;

/** CGO-backed embedded Dolt implementation of M09 Haxe-owned writes (ADR 0009 clause 5). */
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedLabelWriter implements EmbeddedWritePort {
	public function new() {}

	public function addLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		}, tx -> SqlLabelWriter.addLabelsInTx(tx, issueId, labels, actor, commitNow));
		return switch result {
			case UoWCommitted(_, _, _):
				Success(true);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function removeLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		}, tx -> SqlLabelWriter.removeLabelsInTx(tx, issueId, labels, actor, commitNow));
		return switch result {
			case UoWCommitted(_, _, _):
				Success(true);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function addDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyEdgeInput>, actor:String, skipPerEdgeCycleCheck:Bool,
			commitNow:Bool, ?autoCommitMessage:String):StoreResult<Bool> {
		final cfg:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		final result = EmbeddedWriteSession.run(cfg, tx -> SqlDependencyWriter.addDependenciesInTx(tx, edges, actor, skipPerEdgeCycleCheck, commitNow));
		switch result {
			case UoWCommitted(_, _, _):
			case UoWFailed(failure):
				return Failure(failure.formattedMessage());
		}
		return finishPendingCommit(cfg, commitNow, autoCommitMessage);
	}

	public function removeDependency(beadsDir:String, databaseName:String, issueId:String, dependsOnId:String, actor:String, commitNow:Bool,
			?autoCommitMessage:String):StoreResult<Bool> {
		final cfg:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		final result = EmbeddedWriteSession.run(cfg, tx -> SqlDependencyWriter.removeDependencyInTx(tx, issueId, dependsOnId, actor, commitNow));
		switch result {
			case UoWCommitted(_, _, _):
			case UoWFailed(failure):
				return Failure(failure.formattedMessage());
		}
		return finishPendingCommit(cfg, commitNow, autoCommitMessage);
	}

	static function finishPendingCommit(cfg:EmbeddedWriteConfig, commitNow:Bool, autoCommitMessage:Null<String>):StoreResult<Bool> {
		if (!commitNow || autoCommitMessage == null || autoCommitMessage == "")
			return Success(true);
		return switch EmbeddedWriteSession.commitPending(cfg, autoCommitMessage) {
			case UoWCommitted(_, _, _):
				Success(true);
			case UoWFailed(failure):
				Failure('failed to commit: ${failure.formattedMessage()}');
		};
	}

	public function removeDependencies(beadsDir:String, databaseName:String, edges:Array<DependencyRemoveInput>, actor:String,
			commitNow:Bool):StoreResult<Bool> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		}, tx -> SqlDependencyWriter.removeDependenciesInTx(tx, edges, actor, commitNow));
		return switch result {
			case UoWCommitted(_, _, _):
				Success(true);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function addComment(beadsDir:String, databaseName:String, issueId:String, author:String, text:String, commitNow:Bool):StoreResult<IssueComment> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		}, tx -> SqlCommentWriter.addCommentInTx(tx, issueId, author, text, commitNow));
		return switch result {
			case UoWCommitted(outcome, _, _):
				Success(outcome.comment);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function createIssue(beadsDir:String, databaseName:String, request:CreateIssueRequest, commitNow:Bool):StoreResult<StaleIssue> {
		final cfg:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		final result = EmbeddedWriteSession.run(cfg, tx -> SqlCreateWriter.createIssueInTx(tx, request, commitNow));
		final created = switch result {
			case UoWCommitted(outcome, _, _):
				outcome.issue;
			case UoWFailed(failure):
				return Failure(failure.formattedMessage());
		};
		final hasEdges = request.parentId != "" || request.dependencies.length > 0 || request.waitsFor != null;
		final autoCommitMessage = hasEdges ? SqlDependencyWriter.formatDoltAutoCommitMessage("create", request.actor, []) : 'bd: create ${created.id}';
		return switch finishPendingCommit(cfg, commitNow, autoCommitMessage) {
			case Success(_):
				Success(created);
			case Failure(message):
				Failure(message);
		};
	}

	public function createBatch(beadsDir:String, databaseName:String, request:CreateBatchRequest, commitNow:Bool):StoreResult<Array<StaleIssue>> {
		final cfg:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		final result = EmbeddedWriteSession.run(cfg, tx -> SqlCreateWriter.createBatchInTx(tx, request, commitNow));
		final created = switch result {
			case UoWCommitted(outcome, _, _):
				outcome.issues;
			case UoWFailed(failure):
				return Failure(failure.formattedMessage());
		};
		final autoCommitMessage = SqlDependencyWriter.formatDoltAutoCommitMessage("create", request.actor, []);
		return switch finishPendingCommit(cfg, commitNow, autoCommitMessage) {
			case Success(_):
				Success(created);
			case Failure(message):
				Failure(message);
		};
	}

	public function closeBatch(beadsDir:String, databaseName:String, items:Array<CloseBatchItem>, actor:String, session:String, force:Bool, commitNow:Bool,
			suggestNext:Bool):StoreResult<CloseBatchTxResult> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		},
			tx -> SqlCloseReopenWriter.closeBatchInTx(tx, items, actor, session, force, commitNow, suggestNext));
		return switch result {
			case UoWCommitted(outcome, _, _):
				Success(outcome);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function reopenIssue(beadsDir:String, databaseName:String, issueId:String, reason:String, actor:String, commitNow:Bool,
			yamlCustomStatuses:Array<String>):StoreResult<ReopenTxResult> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		},
			tx -> SqlCloseReopenWriter.reopenIssueInTx(tx, issueId, reason, actor, commitNow, yamlCustomStatuses));
		return switch result {
			case UoWCommitted(outcome, _, _):
				Success(outcome);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function commitPending(beadsDir:String, databaseName:String, message:String):StoreResult<Bool> {
		final cfg:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		return switch EmbeddedWriteSession.commitPending(cfg, message) {
			case UoWCommitted(_, _, _):
				Success(true);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function claimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, nodeId:String, commitNow:Bool):StoreResult<IssueListItem> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		}, tx -> SqlClaimWriter.claimIssueInTx(tx, issueId, actor, nodeId, commitNow));
		return switch result {
			case UoWCommitted(outcome, _, _):
				Success(outcome.issue);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function claimReady(beadsDir:String, databaseName:String, request:ReadyRequest, actor:String, nodeId:String,
			commitNow:Bool):StoreResult<Null<IssueListItem>> {
		final filter = switch SqlReadyWorkReader.buildReadyFilter(request) {
			case Failure(message):
				return Failure(message);
			case Success(built):
				built;
		};
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		}, tx -> SqlClaimWriter.claimReadyIssueInTx(tx, filter, actor, nodeId, commitNow));
		return switch result {
			case UoWCommitted(outcome, _, _):
				Success(outcome.claimed);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function unclaimIssue(beadsDir:String, databaseName:String, issueId:String, actor:String, force:Bool, expectedAssignee:Null<String>, reason:String,
			commitNow:Bool):StoreResult<IssueListItem> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY,
			commitAuthor: ""
		},
			tx -> SqlClaimWriter.unclaimIssueInTx(tx, issueId, actor, force, expectedAssignee, reason, commitNow));
		return switch result {
			case UoWCommitted(outcome, _, _):
				Success(outcome.issue);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function commitPendingTables(beadsDir:String, databaseName:String, tables:Array<String>, commitMessage:String,
			commitAuthor:String):StoreResult<Bool> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY,
			commitAuthor: commitAuthor
		}, tx -> {
			for (table in tables)
				tx.markDirty(table);
			TxCommit(true, commitMessage);
		});
		return switch result {
			case UoWCommitted(_, _, committed):
				Success(committed);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function updateIssue(beadsDir:String, databaseName:String, request:UpdateIssueRequest, commitNow:Bool):StoreResult<UpdateTxResult> {
		final result = EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		}, tx -> SqlUpdateWriter.updateIssueInTx(tx, request, commitNow));
		return switch result {
			case UoWCommitted(outcome, _, _):
				Success(outcome);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function commitPendingUpdate(beadsDir:String, databaseName:String, actor:String, issueIds:Array<String>, commitNow:Bool):StoreResult<Bool> {
		final cfg:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		final message = SqlDependencyWriter.formatDoltAutoCommitMessage("update", actor, issueIds);
		return finishPendingCommit(cfg, commitNow, message);
	}

	public function runUnitOfWork(beadsDir:String, databaseName:String, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<Bool>,
			?commitAuthor:String):StoreResult<Bool> {
		final cfg:EmbeddedWriteConfig = commitAuthor != null ? {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY,
			commitAuthor: commitAuthor
		} : {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
			};
		return switch EmbeddedWriteSession.run(cfg, body) {
			case UoWCommitted(value, _, _):
				Success(value);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}

	public function finishAutoCommitPending(beadsDir:String, databaseName:String, commitNow:Bool, autoCommitMessage:Null<String>):StoreResult<Bool> {
		final cfg:EmbeddedWriteConfig = {
			beadsDir: beadsDir,
			selectedDatabase: databaseName,
			retryPolicy: UnitOfWorkRetry.DEFAULT_POLICY
		};
		return finishPendingCommit(cfg, commitNow, autoCommitMessage);
	}
}
