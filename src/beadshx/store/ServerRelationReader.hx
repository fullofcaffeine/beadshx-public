package beadshx.store;

import beadshx.nativeextern.context.Context;
import beadshx.relation.RelatedIssue;
import beadshx.relation.RelationRead.RelationReadPlan;
import beadshx.relation.RelationRead.finishRelationRead;
import beadshx.store.SqlRelationReader.readSqlRelations;
import beadshx.store.SqlRelationReader.relatedIssueFromSql;

/**
	Direct and proxied Dolt SQL server relation read over `SqlRelationReader`
	instead of `TransitionalRelationReader`, owned by authored Haxe
	(`beadshx-93q9.6.10`, `beadshx-93q9.6.12`, `beadshx-m08-07.5`).
**/
@:goNative
final class ServerRelationReader {
	public static function read(beadsDir:String, plan:RelationReadPlan):StoreResult<Array<RelatedIssue>> {
		return projectOutcome(plan,
			ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlRelations(context, transaction, plan), true)));
	}

	public static function readFromSession(session:ServerSession, ctx:Context, plan:RelationReadPlan):StoreResult<Array<RelatedIssue>> {
		return projectOutcome(plan, ServerSession.unwrapRead(session.read(ctx, (context, transaction) -> readSqlRelations(context, transaction, plan))));
	}

	static function projectOutcome(plan:RelationReadPlan,
			outcome:StoreResult<Array<beadshx.store.SqlRelationReader.SqlRelatedIssue>>):StoreResult<Array<RelatedIssue>> {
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
