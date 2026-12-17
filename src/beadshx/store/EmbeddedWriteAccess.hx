package beadshx.store;

import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;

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
}

private final class UnavailableEmbeddedWriter implements EmbeddedWritePort {
	public function new() {}

	public function addLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool> {
		return Failure(NO_CGO_EMBEDDED_ERROR);
	}
}
