package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.relation.DependencySnapshot;
import beadshx.relation.RawDependencyEdge;
import beadshx.store.DatabaseErrors.isTableNotExist;

/**
	Direct Dolt SQL server raw dependency-edge snapshot read (`bd dep list`),
	owned by authored Haxe without calling `internal/beadshx/readonlyfacade`
	(`beadshx-93q9.6.11`).

	Mirrors `EmbeddedDependencyReader` and upstream `ExecuteEdgeRead` over
	`ServerSession`: checks anchor existence across `issues` and `wisps` in
	batches of 200, partitions wisp IDs, and scans raw dependency rows from
	`wisp_dependencies` and `dependencies`.
**/
@:goNative
final class ServerDependencyReader {
	static inline final BATCH_SIZE = 200;

	public static function read(beadsDir:String, anchors:Array<String>):StoreResult<DependencySnapshot> {
		if (anchors.length == 0)
			return Success({presentIds: [], edges: []});
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readAnchors(context, transaction, anchors), true));
	}

	public static function readFromSession(session:ServerSession, ctx:Context, anchors:Array<String>):StoreResult<DependencySnapshot> {
		if (anchors.length == 0)
			return Success({presentIds: [], edges: []});
		return ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readAnchors(context, transaction, anchors)));
	}

	static function readAnchors(context:Context, transaction:Tx, anchors:Array<String>):StoreResult<DependencySnapshot> {
		final present = switch presentIds(context, transaction, anchors) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		final wisps = switch SqlExportReader.partitionWispIds(context, transaction, anchors) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		final edges = new Array<RawDependencyEdge>();
		for (plane in [
			{table: "wisp_dependencies", ids: [for (anchor in anchors) if (wisps.exists(anchor)) anchor]},
			{table: "dependencies", ids: [for (anchor in anchors) if (!wisps.exists(anchor)) anchor]}
		]) {
			var start = 0;
			while (start < plane.ids.length) {
				final batch = plane.ids.slice(start, start + BATCH_SIZE);
				start += BATCH_SIZE;
				switch SqlGraphReader.readDependencyBatch(context, transaction, plane.table, batch) {
					case Failure(message):
						return Failure(message);
					case Success(rows):
						for (row in rows)
							edges.push({
								id: "",
								issueId: row.issueId,
								dependsOnId: row.dependsOnId,
								dependencyType: row.type,
								createdAt: row.createdAt,
								createdBy: row.createdBy,
								metadata: row.metadata,
								threadId: row.threadId
							});
				}
			}
		}
		return Success({presentIds: [for (anchor in anchors) if (present.exists(anchor)) anchor], edges: edges});
	}

	static function presentIds(context:Context, transaction:Tx, ids:Array<String>):StoreResult<Map<String, Bool>> {
		final present = new Map<String, Bool>();
		for (table in ["issues", "wisps"]) {
			var start = 0;
			while (start < ids.length) {
				final batch = ids.slice(start, start + BATCH_SIZE);
				start += BATCH_SIZE;
				final arguments:Array<Dynamic> = [for (id in batch) id];
				final queried = transaction.queryNativeContext(context, 'SELECT id FROM $table WHERE id IN (${[for (_ in batch) "?"].join(",")})',
					...arguments);
				if (queried.error != null) {
					if (isTableNotExist(queried.error))
						break;
					return Failure('check issue existence in $table: ${queried.error.text()}');
				}
				final rows = queried.rows;
				while (rows.next()) {
					final id = go.NativePointer.of("");
					final scanError = rows.scanNative(id);
					if (scanError != null) {
						rows.closeNative();
						return Failure('check issue existence in $table: scan: ${scanError.text()}');
					}
					present.set(id.get(), true);
				}
				rows.closeNative();
				final rowError = rows.errNative();
				if (rowError != null)
					return Failure('check issue existence in $table: rows: ${rowError.text()}');
			}
		}
		return Success(present);
	}
}
