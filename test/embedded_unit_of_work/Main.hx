import beadshx.nativeextern.database.sql.NullString;
import beadshx.store.EmbeddedSession;
import beadshx.store.SqlLabelWriter;
import beadshx.store.uow.EmbeddedWriteSession;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;

/**
	Real embedded Dolt fault-injection and unit-of-work proof (BHX-M09-01).

	Runs ONLY against a disposable marked fixture directory passed on argv[0]
	with an existing issue ID on argv[1], proving zero partial state on a real
	Dolt database after:
	  1. Read-only refusal
	  2. Callback abort after an INSERT (SQL rollback -> 0 leaked rows, unchanged HEAD)
	  3. Callback exception / panic containment after an INSERT (SQL rollback -> 0 leaked rows, unchanged HEAD)
	  4. Deferred auto-commit (`commitNow=false` -> label persisted in working set, HEAD unchanged)
	  5. Committed write (`commitNow=true` -> label + deterministic event persisted, HEAD advances with valid NativeRevision)
**/
@:goNative
class Main {
	static function main():Void {
		final args = Sys.args();
		if (args.length != 3) {
			Sys.stderr().writeString("usage: embedded-unit-of-work <beads-dir> <database> <issue-id>\n");
			Sys.exit(2);
		}
		final beadsDir = args[0];
		final database = args[1];
		final issueId = args[2];

		final initialHead = readHeadHash(beadsDir, database);
		if (initialHead == "")
			throw "could not read initial HEAD hash";

		// 1. Read-only refusal leaves DB untouched.
		switch EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: database,
			readOnly: true
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, issueId, ["never-written-ro"], "tester", true)) {
			case UoWFailed(f) if (f.kind == ReadOnly):
			case other:
				throw 'read-only refusal failed: $other';
		}
		assertNoLabel(beadsDir, database, issueId, "never-written-ro");
		assertHeadEquals(beadsDir, database, initialHead, "after read-only refusal");

		// 2. Callback abort after INSERT rolls back cleanly (zero partial state).
		switch EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: database
		}, tx -> {
			final res = tx.execNative("INSERT IGNORE INTO labels (issue_id, label) VALUES (?, ?)", issueId, "rolled-back-abort");
			if (res.error != null)
				return TxAbort(StorageError, res.error.text());
			tx.markDirty("labels");
			return TxAbort(CallbackFailed, "injected post-insert abort");
		}) {
			case UoWFailed(f) if (f.kind == CallbackFailed && !f.isCommitIndeterminate()):
			case other:
				throw 'callback abort failed: $other';
		}
		assertNoLabel(beadsDir, database, issueId, "rolled-back-abort");
		assertHeadEquals(beadsDir, database, initialHead, "after callback abort");

		// 3. Callback exception (panic containment) after INSERT rolls back cleanly.
		switch EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: database
		}, tx -> {
			final res = tx.execNative("INSERT IGNORE INTO labels (issue_id, label) VALUES (?, ?)", issueId, "rolled-back-panic");
			if (res.error != null)
				return TxAbort(StorageError, res.error.text());
			tx.markDirty("labels");
			throw new haxe.Exception("injected panic after insert");
		}) {
			case UoWFailed(f) if (f.kind == PanicContained && !f.isCommitIndeterminate()):
			case other:
				throw 'panic containment failed: $other';
		}
		assertNoLabel(beadsDir, database, issueId, "rolled-back-panic");
		assertHeadEquals(beadsDir, database, initialHead, "after panic containment");

		// 4. Deferred auto-commit (commitNow=false) persists SQL working set without advancing HEAD.
		switch EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: database
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, issueId, ["uow-deferred"], "tester", false)) {
			case UoWCommitted(res, null, false) if (res.changed):
			case other:
				throw 'deferred commit failed: $other';
		}
		assertHasLabel(beadsDir, database, issueId, "uow-deferred");
		assertHeadEquals(beadsDir, database, initialHead, "after deferred auto-commit");

		// 5. Full commit (commitNow=true) stages selectively, commits Dolt version, and captures NativeRevision.
		var committedHash = "";
		switch EmbeddedWriteSession.run({
			beadsDir: beadsDir,
			selectedDatabase: database
		},
			tx -> SqlLabelWriter.addLabelsInTx(tx, issueId, ["uow-committed"], "tester", true)) {
			case UoWCommitted(res, rev, true) if (res.changed && rev != null):
				committedHash = rev.toString();
			case other:
				throw 'committed write failed: $other';
		}
		if (committedHash == "" || committedHash == initialHead)
			throw 'expected HEAD to advance beyond $initialHead, got "$committedHash"';
		assertHasLabel(beadsDir, database, issueId, "uow-committed");
		assertHeadEquals(beadsDir, database, committedHash, "after committed write");

		Sys.println("Embedded unit-of-work real Dolt fault-injection: PASS");
	}

	static function readHeadHash(beadsDir:String, database:String):String {
		return switch EmbeddedSession.withRead(beadsDir, database, (ctx, tx) -> {
			final queried = tx.queryNativeContext(ctx, "SELECT DOLT_HASHOF('HEAD')");
			if (queried.error != null)
				throw queried.error.text();
			final rows = queried.rows;
			final hash = new NullString();
			final ok = rows.next() && rows.scanNative(hash) == null;
			rows.close();
			ok
			&& hash.valid ? hash.string : "";
		}) {
			case EmbeddedReadFinished(hash, _): hash;
			case EmbeddedReadNotStarted(_, err, _): throw err.toString();
		};
	}

	static function hasLabel(beadsDir:String, database:String, issueId:String, label:String):Bool {
		return switch EmbeddedSession.withRead(beadsDir, database, (ctx, tx) -> {
			final queried = tx.queryNativeContext(ctx, "SELECT 1 FROM labels WHERE issue_id = ? AND label = ? LIMIT 1", issueId, label);
			if (queried.error != null)
				throw queried.error.text();
			final rows = queried.rows;
			final found = rows.next();
			rows.close();
			found;
		}) {
			case EmbeddedReadFinished(found, _): found;
			case EmbeddedReadNotStarted(_, err, _): throw err.toString();
		};
	}

	static function assertNoLabel(beadsDir:String, database:String, issueId:String, label:String):Void {
		if (hasLabel(beadsDir, database, issueId, label))
			throw 'partial state leak: label "$label" survived rollback on $issueId';
	}

	static function assertHasLabel(beadsDir:String, database:String, issueId:String, label:String):Void {
		if (!hasLabel(beadsDir, database, issueId, label))
			throw 'expected label "$label" to persist on $issueId';
	}

	static function assertHeadEquals(beadsDir:String, database:String, expected:String, context:String):Void {
		final actual = readHeadHash(beadsDir, database);
		if (actual != expected)
			throw 'HEAD mismatch $context: expected $expected, got $actual';
	}
}
