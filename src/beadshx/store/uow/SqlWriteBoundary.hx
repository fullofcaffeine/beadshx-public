package beadshx.store.uow;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.NativeTxQueryResult;
import beadshx.nativeextern.database.sql.Row;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.database.sql.driver.Connector as DriverConnector;
import beadshx.nativeextern.doltdriver.Connector;
import beadshx.nativeextern.time.Duration;

/**
	Confined SQL write externs (ADR 0009, clause 5).

	Why: read-only paths (`beadshx.nativeextern.database.sql.DB` and `Tx`) must
	stay structurally incapable of committing or executing write statements.
	ADR 0009 places `Tx` `ExecContext` and `Commit` (plus the non-transactional
	`DB` `ExecContext` used for `USE`, `SET @@<db>_head_ref`, `DOLT_ADD`, and
	`DOLT_COMMIT`) in one module reachable only from the unit of work.

	What: private-method externs over Go's `database/sql` package, opened only
	to `beadshx.store.uow` via `@:allow(beadshx.store.uow)`. No code outside
	the unit-of-work package can compile a call to `Commit` or `ExecContext`.
**/
@:go.import("database/sql")
@:go.package("sql")
@:go.name("Result")
@:goNative
extern interface SqlResult {
	@:go.tupleReturn
	@:go.name("LastInsertId")
	public function lastInsertId():SqlInt64Result;

	@:go.tupleReturn
	@:go.name("RowsAffected")
	public function rowsAffected():SqlInt64Result;
}

/** Typed `(int64, error)` carrier for `sql.Result` methods. */
@:goNative
final class SqlInt64Result {
	public final value:go.NativeInt64;
	public final error:go.NativeError;

	public function new(value:go.NativeInt64, error:go.NativeError) {
		this.value = value;
		this.error = error;
	}
}

/** Typed `(sql.Result, error)` carrier for `ExecContext`. */
@:goNative
final class WriteExecResult {
	public final result:SqlResult;
	public final error:go.NativeError;

	public function new(result:SqlResult, error:go.NativeError) {
		this.result = result;
		this.error = error;
	}
}

/** Typed `(*sql.Tx, error)` carrier for `(*sql.DB).BeginTx` inside the unit of work. */
@:goNative
final class WriteBeginTxResult {
	public final tx:WriteTx;
	public final error:go.NativeError;

	public function new(tx:WriteTx, error:go.NativeError) {
		this.tx = tx;
		this.error = error;
	}
}

/**
	Write-capable `database/sql.Tx` handle, reachable only inside `beadshx.store.uow`.
	Read-only callers continue to use `beadshx.nativeextern.database.sql.Tx`,
	which omits both `Commit` and `ExecContext`.
**/
@:go.import("database/sql")
@:go.package("sql")
@:go.name("Tx")
@:go.struct
@:goNative
@:allow(beadshx.store.uow)
extern class WriteTx extends Tx {
	@:go.name("Commit")
	private function commitNative():go.NativeError;

	@:go.name("Rollback")
	private function rollbackNative():go.NativeError;

	@:go.tupleReturn
	@:go.name("ExecContext")
	private function execNativeContext(context:Context, query:String, arguments:haxe.Rest<Dynamic>):WriteExecResult;

	@:go.tupleReturn
	@:go.name("QueryContext")
	private function queryAnyContext(context:Context, query:String, arguments:haxe.Rest<go.NativeAny>):NativeTxQueryResult;

	@:go.tupleReturn
	@:go.name("ExecContext")
	private function execAnyContext(context:Context, query:String, arguments:haxe.Rest<go.NativeAny>):WriteExecResult;
}

/** Typed `(*sql.Conn, error)` carrier for `(*sql.DB).Conn` inside the unit of work. */
@:goNative
final class WriteConnResult {
	public final conn:WriteConn;
	public final error:go.NativeError;

	public function new(conn:WriteConn, error:go.NativeError) {
		this.conn = conn;
		this.error = error;
	}
}

/**
	Pinned write-capable `database/sql.Conn` handle, reachable only inside
	`beadshx.store.uow`. Used by `EmbeddedInitDriver` to keep `USE`, session
	variables, and multi-statement schema migrations on one physical connection,
	and by maintenance/Dolt drivers for session-scoped Dolt stored procedures
	(`DOLT_BRANCH`, `DOLT_CHECKOUT`, `DOLT_RESET`, `DOLT_CHERRY_PICK`, etc.).
**/
@:go.import("database/sql")
@:go.package("sql")
@:go.name("Conn")
@:go.struct
@:goNative
@:allow(beadshx.store.uow)
extern class WriteConn {
	public function new();

	@:go.tupleReturn
	@:go.name("BeginTx")
	private function beginWriteTx(context:Context, options:TxOptions):WriteBeginTxResult;

	@:go.tupleReturn
	@:go.name("ExecContext")
	private function execNativeContext(context:Context, query:String, arguments:haxe.Rest<Dynamic>):WriteExecResult;

	@:go.tupleReturn
	@:go.name("QueryContext")
	private function queryNativeContext(context:Context, query:String, arguments:haxe.Rest<Dynamic>):NativeTxQueryResult;

	@:go.tupleReturn
	@:go.name("ExecContext")
	private function execAnyContext(context:Context, query:String, arguments:haxe.Rest<go.NativeAny>):WriteExecResult;

	@:go.tupleReturn
	@:go.name("QueryContext")
	private function queryAnyContext(context:Context, query:String, arguments:haxe.Rest<go.NativeAny>):NativeTxQueryResult;

	@:go.name("Raw")
	private function rawNative(callback:go.NativeAny->go.NativeError):go.NativeError;

	@:go.name("Close")
	private function closeNative():go.NativeError;

	/**
		Poisons this pinned `*sql.Conn` with `driver.ErrBadConn` via `Conn.Raw`
		and closes it so `database/sql` discards the session from the pool
		instead of reusing a connection whose transaction state is unknown
		(`bd-6dnrw.44`, `internal/storage/uow/doltserver_tx.go:180-188`).
	**/
	private inline function poisonBadConn():go.NativeError {
		this.rawNative(_ -> WriteDriverPkg.errBadConn);
		return this.closeNative();
	}
}

/**
	Write-capable `database/sql.DB` handle, reachable only inside `beadshx.store.uow`.
	Used by `EmbeddedWriteSession` (`USE`, `SET @@<db>_head_ref`, `BeginTx`) and
	`SqlUnitOfWorkRunner` (`DOLT_ADD`, `DOLT_COMMIT`, `dolt_status`, `Close`).
**/
@:go.import("database/sql")
@:go.package("sql")
@:go.name("DB")
@:go.struct
@:goNative
@:allow(beadshx.store.uow)
extern class WriteDB {
	public function new();

	@:go.name("SetMaxOpenConns")
	private function setMaxOpenConns(count:Int):Void;

	@:go.name("SetMaxIdleConns")
	private function setMaxIdleConns(count:Int):Void;

	@:go.valueArgs("0")
	@:go.name("SetConnMaxIdleTime")
	private function setConnMaxIdleTime(duration:Duration):Void;

	@:go.valueArgs("0")
	@:go.name("SetConnMaxLifetime")
	private function setConnMaxLifetime(duration:Duration):Void;

	@:go.name("PingContext")
	private function pingNativeContext(context:Context):go.NativeError;

	@:go.tupleReturn
	@:go.name("BeginTx")
	private function beginWriteTx(context:Context, options:TxOptions):WriteBeginTxResult;

	@:go.tupleReturn
	@:go.name("Conn")
	private function connNativeContext(context:Context):WriteConnResult;

	@:go.tupleReturn
	@:go.name("ExecContext")
	private function execNativeContext(context:Context, query:String, arguments:haxe.Rest<Dynamic>):WriteExecResult;

	@:go.tupleReturn
	@:go.name("QueryContext")
	private function queryNativeContext(context:Context, query:String, arguments:haxe.Rest<Dynamic>):NativeTxQueryResult;

	@:go.tupleReturn
	@:go.name("ExecContext")
	private function execAnyContext(context:Context, query:String, arguments:haxe.Rest<go.NativeAny>):WriteExecResult;

	@:go.tupleReturn
	@:go.name("QueryContext")
	private function queryAnyContext(context:Context, query:String, arguments:haxe.Rest<go.NativeAny>):NativeTxQueryResult;

	@:go.name("Close")
	private function closeNative():go.NativeError;
}

/** Confined `database/sql/driver` sentinel for poisoning pinned write sessions (`doltserver_tx.go:185`). */
@:go.import("database/sql/driver")
@:go.package("driver")
@:goNative
@:allow(beadshx.store.uow)
extern class WriteDriverPkg {
	@:go.name("ErrBadConn")
	private static var errBadConn(default, never):go.NativeError;
}

/** Opens write-capable `*sql.DB` handles over Dolt or MySQL connectors inside `beadshx.store.uow`. */
@:go.import("database/sql")
@:go.package("sql")
@:goNative
@:allow(beadshx.store.uow)
extern class WriteSqlPkg {
	/** `sql.ErrTxDone`: returned when a transaction has already been committed or rolled back. */
	@:go.name("ErrTxDone")
	private static var errTxDone(default, never):go.NativeError;

	@:go.name("OpenDB")
	private static function openWriteDoltDB(connector:Connector):WriteDB;

	/** Opens a CGO-free write-capable `*sql.DB` pool over a `go-sql-driver/mysql` `driver.Connector`. */
	@:go.name("OpenDB")
	private static function openWriteMysqlDB(connector:DriverConnector):WriteDB;
}
