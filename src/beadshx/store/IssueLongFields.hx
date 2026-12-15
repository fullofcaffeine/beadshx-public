package beadshx.store;

/** The issue fields beyond `IssueRecord` that a full issue read fills, which JSON and the long human view print. */
typedef IssueLongFields = {
	final contentHash:String;
	final isBlocked:Bool;
	final leaseExpiresAt:String;
	final heartbeatAt:String;
	final leaseGrantedNode:String;
	final rowVersion:JsonInteger;
	final compactionLevel:JsonInteger;
	final compactedAt:String;

	/** A present empty commit differs from SQL NULL in JSON and long human output. */
	final compactedAtCommit:Null<String>;

	final originalSize:JsonInteger;
	final sourceRepo:String;
	final sender:String;
	final ephemeral:Bool;
	final noHistory:Bool;
	final storageClass:String;
	final pinned:Bool;
	final template:Bool;
	final bondedFrom:Array<IssueBondReference>;
	final awaitType:String;
	final awaitId:String;
	final timeout:String;
	final timeoutNanos:JsonInteger;
	final waiters:Array<String>;
	final sourceFormula:String;
	final sourceLocation:String;
	final workType:String;
	final eventKind:String;
	final actor:String;
	final target:String;
	final payload:String;
	final isLitePartial:Bool;
}
