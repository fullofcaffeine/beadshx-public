package beadshx.store;

/** One filtered setting returned by the read-only native boundary. */
typedef ConfigEntry = {
	final key:String;
	final value:String;
}

/** Database information with no native storage types. */
typedef InfoSnapshot = {
	final databasePath:String;
	final mode:String;

	/** Absent when upstream's search of every issue failed, so `bd info` prints no count. */
	final issueCount:OptionalInt;

	final config:Array<ConfigEntry>;
	final schemaVersion:String;
	final issuePrefix:String;
	final sampleIssueIds:Array<String>;
}
