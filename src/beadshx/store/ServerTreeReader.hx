package beadshx.store;

import beadshx.relation.DependencyTree.DependencyTreeRequest;
import beadshx.relation.DependencyTree.TreeNode;
import beadshx.relation.RelatedIssue;
import beadshx.store.SqlTreeReader.readSqlTree;

/** Direct Dolt SQL server `bd dep tree` read, owned by authored Haxe (`beadshx-93q9.6.10`). */
@:goNative
final class ServerTreeReader {
	public static function read(beadsDir:String, request:DependencyTreeRequest):StoreResult<Array<TreeNode<RelatedIssue>>> {
		return ServerSession.unwrapRead(ServerSession.withRead(beadsDir, (context, transaction) -> readSqlTree(context, transaction, request), true));
	}
}
