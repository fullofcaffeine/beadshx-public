package beadshx.store;

/** Behavior-oriented read-only store boundary for the first command family. */
interface ReadonlyStorePort extends IssueQueryPort {
	/**
		`serverStore`: upstream opens a SQL server for the workspace, even when it holds an
		embeddeddolt directory. The query session of such a workspace never reads that directory.
	**/
	function openIssueQuery(beadsDir:String, serverStore:Bool, databaseName:String, proxiedServer:Bool, global:Bool):StoreResult<IssueQueryPort>;

	/**
		The error of upstream's pre-run when this build cannot open an
		embedded store at all, as a build without CGO cannot, or null. The
		caller asks before it opens a workspace's embedded store, and prints
		it after `failed to open database: `.
	**/
	function embeddedOpenRefusal():Null<String>;

	/**
		Upstream's pre-run store open, for a command whose body makes no store
		call. `embeddedStore`: upstream opens the workspace's embedded store,
		which then opens with authored Haxe.
	**/
	function validate(beadsDir:String, databaseName:String, embeddedStore:Bool, global:Bool):StoreResult<Bool>;

	/**
		The information of `bd info`. `embeddedStore`: upstream opens the
		workspace's embedded store, which then reads with authored Haxe. A
		failure is a store that did not open; upstream ignores a failed read.
	**/
	function info(beadsDir:String, databaseName:String, embeddedStore:Bool, includeSchema:Bool, global:Bool):StoreResult<InfoSnapshot>;

	/**
		The timings of `bd ping`. `embeddedStore`: upstream opens the
		workspace's embedded store (no SQL server, not proxied), which an
		embedded workspace then pings with authored Haxe.
	**/
	function ping(beadsDir:String, databaseName:String, embeddedStore:Bool, global:Bool):StoreResult<PingOutcome>;

	/**
		The statistics of `bd status`: of the workspace, or of the actor
		`assignee` (--assigned) when it is not null. `embeddedStore`: upstream
		opens the workspace's embedded store, which then reads with authored
		Haxe. A failure is a store that did not open; a failed read of the
		embedded command body is a StatusOutcome.
	**/
	function status(beadsDir:String, databaseName:String, embeddedStore:Bool, skipBlocked:Bool, assignee:Null<String>, global:Bool):StoreResult<StatusOutcome>;

	function lastTouchedId(beadsDir:String):String;

	/**
		The `TaskSnapshot` artifact of an embedded workspace, read in one read
		transaction. The caller refuses other workspaces before it asks.
	**/
	function taskSnapshot(beadsDir:String, databaseName:String):StoreResult<String>;

	/**
		Upstream GetMetadata(`key`) on the workspace's embedded store, as the
		pre-run's workspace identity check reads `_project_id`: one store call,
		which opens the store again (`withConn`). The value, or "" for a missing
		key. A workspace without an embedded database, or a build without
		embedded access, fails with METADATA_ROUTE_UNAVAILABLE.
	**/
	function embeddedMetadata(beadsDir:String, databaseName:String, key:String):StoreResult<String>;

	/**
		Upstream checks the schema when its pre-run opens the store, before the
		command body. Embedded reads here check in the first read of the command;
		this runs that check for a command that has not read yet. A refusal
		throws `SchemaSkewAbort`. A store that does not open is left to the
		command's own read to report.
	**/
	function checkSchema(beadsDir:String, databaseName:String):Void;

	/**
		Upstream's remote-migrate gate for the embedded database of `beadsDir`
		at `currentVersion`, behind the binary, as the command's schema check
		recorded it or, when no check ran it, from a session of its own. A store
		that does not open migrates without the gate.
	**/
	function remoteMigrateGate(beadsDir:String, databaseName:String, currentVersion:Int):RemoteMigrateGate.RemoteGateOutcome;
}
