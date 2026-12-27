package beadshx.store.uow;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.database.sql.NativeTxQueryResult;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.store.uow.SqlWriteBoundary.WriteExecResult;
import beadshx.store.uow.SqlWriteBoundary.WriteTx;
import beadshx.store.uow.UnitOfWorkTypes.DirtyTableTracker;

/**
	Confined transaction handle passed to unit-of-work callbacks.

	Why: callbacks must read, write, and declare dirty tables inside an active
	transaction without ever reaching `Commit` or `Rollback` directly. Transaction
	termination, panic containment, and selective Dolt staging belong solely to
	`SqlUnitOfWorkRunner`.
**/
@:goNative
final class UnitOfWorkTx {
	public final context:Context;

	final tx:WriteTx;
	final dirty:DirtyTableTracker;

	@:allow(beadshx.store.uow)
	function new(context:Context, tx:WriteTx, dirty:DirtyTableTracker) {
		this.context = context;
		this.tx = tx;
		this.dirty = dirty;
	}

	/** Executes a parameterized SQL query inside the active transaction. */
	public function queryNative(query:String, arguments:haxe.Rest<Dynamic>):NativeTxQueryResult {
		return tx.queryNativeContext(context, query, ...arguments);
	}

	/** Executes a parameterized SQL statement inside the active transaction. */
	public function execNative(query:String, arguments:haxe.Rest<Dynamic>):WriteExecResult {
		return tx.execNativeContext(context, query, ...arguments);
	}

	/** Executes a parameterized SQL query inside the active transaction with typed string arguments. */
	public function queryStrings(query:String, args:Array<String>):NativeTxQueryResult {
		final boxed = [for (a in args) go.NativeAny.ofString(a)];
		return tx.queryAnyContext(context, query, ...boxed);
	}

	/** Executes a parameterized SQL statement inside the active transaction with typed string arguments. */
	public function execStrings(query:String, args:Array<String>):WriteExecResult {
		final boxed = [for (a in args) go.NativeAny.ofString(a)];
		return tx.execAnyContext(context, query, ...boxed);
	}

	/** Executes a parameterized SQL query inside the active transaction with typed `go.NativeAny` arguments. */
	public function queryAny(query:String, args:Array<go.NativeAny>):NativeTxQueryResult {
		return tx.queryAnyContext(context, query, ...args);
	}

	/** Executes a parameterized SQL statement inside the active transaction with typed `go.NativeAny` arguments. */
	public function execAny(query:String, args:Array<go.NativeAny>):WriteExecResult {
		return tx.execAnyContext(context, query, ...args);
	}

	/** Records `table` for selective `DOLT_ADD` staging after SQL commit (`wisps`/`wisp_*` skipped). */
	public function markDirty(table:String):Void {
		dirty.markDirty(table);
	}

	/** Whether any Dolt-versioned table has been marked dirty inside this transaction. */
	public function hasVersionedDirtyTables():Bool {
		return dirty.hasVersionedTables();
	}

	/** Whether the transaction context has already been cancelled or timed out. */
	public function isCancelled():Bool {
		return context.errNative() != null;
	}

	/**
		Confined read-only transaction view for reusing existing SQL readers
		(such as `SqlReadyWorkReader` and `SqlCustomConfigReader`) inside the
		active unit-of-work transaction without exposing `Commit` or `ExecContext`.
	**/
	@:allow(beadshx.store)
	function readTxForQuery():Tx {
		return tx;
	}
}
