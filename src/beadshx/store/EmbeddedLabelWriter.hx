package beadshx.store;

import beadshx.store.uow.EmbeddedWriteSession;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;

/** CGO-backed embedded Dolt implementation of the `label add` tracer write (ADR 0009 clause 5). */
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
}
