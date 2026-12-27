package beadshx.nativeextern.database.sql;

import haxe.extern.EitherType;

/** Typed Go `(*sql.Rows).Scan` receiver mapped to Go `any` for variadic scan calls without `Dynamic`. */
abstract ScanDestination(EitherType<NullString, NullInt64>) from NullString from NullInt64 {}

/** Exact `database/sql.Rows` iteration and scan lifecycle used by Haxe storage. */
@:go.import("database/sql")
@:go.package("sql")
@:go.name("Rows")
@:go.struct
@:goNative
extern class Rows {
	public function new();

	@:go.name("Next")
	public function next():Bool;

	/** Returns the column names for the active result set (`(*sql.Rows).Columns`). */
	@:go.tupleReturn
	@:go.name("Columns")
	public function columnsNative():RowsColumnsResult;

	/** Advances to the next result set returned by a multi-statement or stored-procedure query. */
	@:go.name("NextResultSet")
	public function nextResultSet():Bool;

	@:go.name("Scan")
	public function scan(destinations:haxe.Rest<Dynamic>):go.Error;

	/** Preserve the concrete driver cause for QueryRow-style missing-table routing. */
	@:go.name("Scan")
	public function scanNative(destinations:haxe.Rest<Dynamic>):go.NativeError;

	/** Scans columns into typed `*sql.NullString` / `*sql.NullInt64` receivers without `Dynamic`. */
	@:go.name("Scan")
	public function scanTyped(destinations:haxe.Rest<ScanDestination>):go.NativeError;

	@:go.name("Err")
	public function err():go.Error;

	/** Preserve the driver's concrete error for optional-table classification. */
	@:go.name("Err")
	public function errNative():go.NativeError;

	@:go.name("Close")
	public function close():go.Error;

	/** Preserve the driver's concrete error when QueryRow.Scan would return Close. */
	@:go.name("Close")
	public function closeNative():go.NativeError;
}
