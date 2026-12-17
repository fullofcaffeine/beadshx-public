package beadshx.store;

/**
	Platform-selected embedded Dolt write boundary (M09).

	Why: keeps `ReadonlyStorePort` and `EmbeddedStorePort` strictly read-only
	while allowing CGO builds to install Haxe-owned unit-of-work writes and
	no-CGO builds to refuse embedded writes with `NO_CGO_EMBEDDED_ERROR`.
**/
interface EmbeddedWritePort {
	/**
		Adds `labels` to `issueId` inside one embedded Dolt unit-of-work
		transaction, recording `label_added` events and creating a Dolt version
		commit (`bd: update <issueId>`) when `commitNow` is true.
	**/
	function addLabels(beadsDir:String, databaseName:String, issueId:String, labels:Array<String>, actor:String, commitNow:Bool):StoreResult<Bool>;
}
