package beadshx.store;

import beadshx.store.CreateRules.CreateBatchRequest;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import beadshx.store.SqlDependencyWriter.DependencyEdgeInput;
import beadshx.store.SqlDependencyWriter.DependencyRemoveInput;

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
}
