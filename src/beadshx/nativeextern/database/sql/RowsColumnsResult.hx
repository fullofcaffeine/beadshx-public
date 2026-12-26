package beadshx.nativeextern.database.sql;

/** Typed `([]string, error)` carrier for `(*sql.Rows).Columns()`. */
@:goNative
class RowsColumnsResult {
	public final columns:go.NativeStringSlice;
	public final error:go.NativeError;

	/** Wraps the column names and error returned by `(*sql.Rows).Columns()`. */
	public function new(columns:go.NativeStringSlice, error:go.NativeError) {
		this.columns = columns;
		this.error = error;
	}
}
