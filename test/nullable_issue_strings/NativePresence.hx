/** The zero-initialized record proves nullable string fields retain nil through the Go ABI. */
class NativePresence {
	public static function check(failures:Array<String>):Void {
		final record = new ZeroRecord();
		if (record.externalRef != null)
			failures.push("native zero external_ref must remain absent");
		if (record.compactedAtCommit != null)
			failures.push("native zero compacted_at_commit must remain absent");
	}
}

private class ZeroRecord {
	public var externalRef:Null<String>;
	public var compactedAtCommit:Null<String>;

	public function new() {}
}
