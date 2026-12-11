package beadshx.store;

import beadshx.relation.RelatedIssue;
import beadshx.relation.RelationRead.RelationReadPlan;
import beadshx.relation.RelationRead.finishRelationRead;
import beadshx.store.SqlRelationReader.readSqlRelations;
import beadshx.store.SqlRelationReader.relatedIssueFromSql;

/**
	Direct Dolt SQL server relation read over `SqlRelationReader` instead of
	`TransitionalRelationReader`, owned by authored Haxe (`beadshx-93q9.6.10`,
	server half of `beadshx-m08-07.5`).
**/
@:goNative
final class ServerRelationReader {
	public static function read(beadsDir:String, plan:RelationReadPlan):StoreResult<Array<RelatedIssue>> {
		final outcome = ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlRelations(context, transaction, plan),
			true));
		return switch outcome {
			case Failure(message): Failure(message);
			case Success(rows):
				final neighbors = new Array<RelatedIssue>();
				for (row in rows)
					neighbors.push(relatedIssueFromSql(row.fields, row.labels, row.dependencyType));
				Success(finishRelationRead(plan, neighbors));
		};
	}
}
