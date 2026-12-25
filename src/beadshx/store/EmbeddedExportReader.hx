package beadshx.store;

import beadshx.store.EmbeddedSession.EmbeddedReadWording;
import beadshx.store.SqlExportReader.ExportReadOptions;
import beadshx.store.SqlExportReader.ExportReadResult;

/**
	Reads the filtered `bd export` snapshot of an embedded workspace in one
	rolled-back read transaction of the shared `EmbeddedSession`, whose open
	also runs upstream's schema skew check.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedExportReader {
	/**
		Opens a read transaction on the embedded store at `beadsDir` and reads
		filtered issues, optional memories, and DB owner-exclusion keys.
	**/
	public static function read(beadsDir:String, databaseName:String, options:ExportReadOptions):StoreResult<ExportReadResult> {
		return EmbeddedReadWording.forNoun("export", true)
			.joinedResult(EmbeddedSession.withRead(beadsDir, databaseName,
				(context, transaction) -> SqlExportReader.readExportSnapshot(context, transaction, options)));
	}
}
