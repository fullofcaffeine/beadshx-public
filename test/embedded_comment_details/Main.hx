import beadshx.store.EmbeddedCgoStore;
import beadshx.store.EmbeddedStoreAccess;
import beadshx.store.EmbeddedIssueDetailsReader;
import beadshx.store.GoReadonlyStore;
import beadshx.store.IssueDetails;
import beadshx.store.IssueDetailsRequest;

/** The native test owns a disposable database; these calls exercise real authored readers. */
@:goNative
class Main {
	public static function observeEmbeddedComments(beadsDir:String, id:String, include:Bool, viaStore:Bool):String {
		final request:IssueDetailsRequest = {includeDependents: false, includeComments: include, briefDependencies: false};
		EmbeddedStoreAccess.install(new EmbeddedCgoStore());
		if (viaStore)
			return switch new GoReadonlyStore().issueDetails(beadsDir, id, request, false) {
				case Failure(message): failure(message);
				case Success(DetailsMissing): failure("missing");
				case Success(DetailsFound(details)): encode(details);
			};
		return switch new EmbeddedIssueDetailsReader(beadsDir).read(id, request) {
			case Failure(message): failure(message);
			case Success(DetailsMissing): failure("missing");
			case Success(DetailsFound(details)): encode(details);
		};
	}

	static function encode(details:IssueDetails):String {
		final comments = [
			for (c in details.comments)
				{
					id: c.id,
					author: c.author,
					text: c.text,
					createdAt: c.createdAt
				}
		];
		return '{"error":"","count":${details.commentCount.wireValue()},"omitted":${details.commentsOmitted},"comments":${haxe.Json.stringify(comments)}}';
	}

	static function failure(message:String):String {
		return haxe.Json.stringify({
			error: message,
			count: 0,
			omitted: false,
			comments: []
		});
	}

	static function main():Void {
		final args = Sys.args();
		if (args.length != 1 || args[0] == "")
			throw "usage: embedded_comment_details <beads-dir>";
		final beadsDir = args[0];
		for (viaStore in [false, true]) {
			for (id in ["durable-id", "wisp-id"]) {
				for (include in [false, true]) {
					final label = (viaStore ? "store/" : "scalar/") + id + (include ? "/include" : "/omit");
					final result = observeEmbeddedComments(beadsDir, id, include, viaStore);
					Sys.println('{"label":${haxe.Json.stringify(label)},"result":$result}');
				}
			}
		}
	}
}
