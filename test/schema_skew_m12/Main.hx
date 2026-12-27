import beadshx.store.RemoteMigrateGate.MigrationContentHash;
import beadshx.store.RemoteMigrateGate.RemoteGateDecision;
import beadshx.store.RemoteMigrateGate.RemoteGateOutcome;
import beadshx.store.RemoteMigrateGate.RemoteGateRead;
import beadshx.store.RemoteMigrateGate.RemoteGateReads;
import beadshx.store.RemoteMigrateGate.RemoteGateStop;
import beadshx.store.RemoteMigrateGate.RemoteGateWrite;
import beadshx.store.RemoteMigrateGate.evaluateRemoteGate;
import beadshx.store.RemoteMigrateGate.evaluateRemoteGateWithEnv;
import beadshx.store.RemoteMigrateGate.isValidRef;
import beadshx.store.RemoteMigrateGate.remoteGateError;
import beadshx.store.RemoteMigrateGate.remoteGateReadOnlyWarning;
import beadshx.store.RemoteMigrateGate.remoteGateWorkingSetReconcileWarning;
import beadshx.store.SchemaSkew.BINARY_SCHEMA_VERSION;
import beadshx.store.SchemaSkew.EmbeddedOpenIntent;
import beadshx.store.SchemaSkew.SchemaCursorRead;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewBoundary;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.SchemaSkewRefusal;
import beadshx.store.SchemaSkew.SchemaSkewWarning;
import beadshx.store.SchemaSkew.checkForwardDriftCursor;
import beadshx.store.SchemaSkew.checkSchemaCursor;
import beadshx.store.SchemaSkew.checkSchemaCursorForIntent;
import beadshx.store.SchemaSkew.checkTeamServerCursor;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.SchemaSkew.forcedMigratePreviewConflict;
import beadshx.store.SchemaSkew.openIntentPolicy;
import beadshx.store.SchemaSkew.resolveEmbeddedOpenIntent;
import beadshx.store.SchemaSkew.schemaSkewOpenError;
import beadshx.store.SchemaSkew.schemaSkewRefusalError;
import beadshx.store.SchemaSkew.schemaSkewUserMessage;
import beadshx.store.SchemaSkewRules;
import beadshx.store.SchemaSkewRules.DirtyTablesAction;
import beadshx.store.SchemaSkewRules.OpenIntentMode;
import beadshx.store.SchemaSkewRules.RemoteGateStopAction;
import beadshx.store.ToolchainSchemaPin;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

/** Stub implementation of `RemoteGateReads` for deterministic `--interp` gate tests. */
private final class StubRemoteGateReads implements RemoteGateReads {
	final remotes:RemoteGateRead<Int>;
	final localHashes:RemoteGateRead<Array<MigrationContentHash>>;
	final remoteHashes:RemoteGateRead<Array<MigrationContentHash>>;
	final branch:String;

	public var refReadsAttempted:Int = 0;

	/** Creates a stub reader with configurable remote count, content hashes, and active branch. */
	public function new(remotes:RemoteGateRead<Int>, ?localHashes:RemoteGateRead<Array<MigrationContentHash>>,
			?remoteHashes:RemoteGateRead<Array<MigrationContentHash>>, branch:String = "main") {
		this.remotes = remotes;
		this.localHashes = localHashes != null ? localHashes : GateValue([]);
		this.remoteHashes = remoteHashes != null ? remoteHashes : GateValue([]);
		this.branch = branch;
	}

	/** Returns the stubbed remote count. */
	public function remoteCount():RemoteGateRead<Int> {
		return remotes;
	}

	/** Returns the stubbed local content hashes. */
	public function contentHashes():RemoteGateRead<Array<MigrationContentHash>> {
		return localHashes;
	}

	/** Returns the configured active branch. */
	public function activeBranch():Null<String> {
		return branch;
	}

	/** Reports whether the remote ref has `schema_migrations`. */
	public function hasMigrationTableAt(ref:String):RemoteGateRead<Bool> {
		refReadsAttempted++;
		return GateValue(true);
	}

	/** Reports whether the remote ref has the `content_hash` column. */
	public function hasContentHashColumnAt(ref:String):RemoteGateRead<Bool> {
		refReadsAttempted++;
		return GateValue(true);
	}

	/** Returns the stubbed remote content hashes. */
	public function contentHashesAt(ref:String):RemoteGateRead<Array<MigrationContentHash>> {
		refReadsAttempted++;
		return remoteHashes;
	}

	/** Returns zero ahead/behind counts. */
	public function aheadBehind(ref:String):RemoteGateRead<{ahead:Int, behind:Int}> {
		refReadsAttempted++;
		return GateValue({ahead: 0, behind: 0});
	}

	/** Returns an empty dirty-table list. */
	public function changedTables():RemoteGateRead<Array<String>> {
		return GateValue([]);
	}
}

/**
	Comprehensive `--interp` unit test suite for Wave 6 Slice A (`beadshx-m12-01`):
	forward/behind drift, `PreviewOpen`, `WorkingSetReconcileOpen`, dirty-table
	refusals & lenient warnings, programmatic `--force` remote-gate override,
	`--force` + `--dry-run`/`--inspect` conflict, direct-server forward check,
	proxied/team-server exact v65 enforcement, and `.beads-toolchain` fail-closed
	precedence.
**/
final class Main {
	static var assertionCount = 0;

	static function main():Void {
		testForwardDrift();
		testBehindDriftStrictReadOnly();
		testPreviewOpenPolicyAndCursor();
		testWorkingSetReconcileOpenPolicyAndWarnings();
		testDirtyTablesErrorAndLenientWarnings();
		testProgrammaticForceRemoteGateOverride();
		testRemoteGateRefValidation();
		testForcedMigratePreviewConflict();
		testDirectServerForwardCheckAndCaching();
		testProxiedTeamServerExactV65();
		testToolchainPinFailClosedPrecedence();
		Sys.println('schema_skew_m12: PASS (${assertionCount} assertions)');
	}

	static function testForwardDrift():Void {
		withEnv(["BD_IGNORE_SCHEMA_SKEW" => null], () -> {
			SchemaSkewWarning.take();

			assertNullRefusal(checkForwardDriftCursor(CursorVersion(BINARY_SCHEMA_VERSION)), "v65 passes forward check");
			assertNullRefusal(checkForwardDriftCursor(CursorVersion(64)), "v64 passes forward check");
			assertNullRefusal(checkForwardDriftCursor(CursorVersion(0)), "v0 passes forward check");
			assertNullRefusal(checkForwardDriftCursor(CursorTableMissing("Error 1146: Table 'beads.schema_migrations' doesn't exist")),
				"missing table treated as v0 in forward check");
			assertNullRefusal(checkForwardDriftCursor(CursorNoRow), "no row treated as v0 in forward check");
			assertNullRefusal(checkForwardDriftCursor(CursorDatabaseMissing), "missing database passes forward check");

			final oneAhead = checkForwardDriftCursor(CursorVersion(66));
			switch oneAhead {
				case DatabaseAhead(66, 65):
					assertEqual(schemaSkewRefusalError(oneAhead), "schema version mismatch: database is at v66, binary knows up to v65 (1 migration ahead)",
						"singular forward drift text");
				case other:
					fail('expected DatabaseAhead(66, 65), got $other');
			}

			final threeAhead = checkForwardDriftCursor(CursorVersion(68));
			switch threeAhead {
				case DatabaseAhead(68, 65):
					assertEqual(schemaSkewRefusalError(threeAhead),
						"schema version mismatch: database is at v68, binary knows up to v65 (3 migrations ahead)", "plural forward drift text");
					final userMsg = schemaSkewUserMessage(68, 65);
					assertContains(userMsg, "Your bd binary is stale.", "stale binary message");
					assertContains(userMsg, "BD_IGNORE_SCHEMA_SKEW=1 bd <command>", "escape env hint");
					assertContains(userMsg, "bd --ignore-schema-skew <command>", "escape flag hint");
				case other:
					fail('expected DatabaseAhead(68, 65), got $other');
			}

			final failed = checkForwardDriftCursor(CursorReadFailed("connection reset"));
			switch failed {
				case ForwardCheckFailed(detail):
					assertEqual(detail, "reading schema_migrations version: connection reset", "forward failure detail");
					assertEqual(schemaSkewRefusalError(failed), "schema skew check: reading schema_migrations version: connection reset",
						"forward failure error");
					assertEqual(schemaSkewOpenError(failed, false),
						"embeddeddolt: init schema: schema skew check: reading schema_migrations version: connection reset",
						"plain open wraps forward failure");
					assertEqual(schemaSkewOpenError(failed, true), "schema skew check: reading schema_migrations version: connection reset",
						"strict open leaves forward failure unwrapped");
				case other:
					fail('expected ForwardCheckFailed, got $other');
			}

			assertNullString(SchemaSkewWarning.take(), "no warning held without escape hatch");
		});

		withEnv(["BD_IGNORE_SCHEMA_SKEW" => "1"], () -> {
			SchemaSkewWarning.take();
			assertNullRefusal(checkForwardDriftCursor(CursorVersion(68)), "BD_IGNORE_SCHEMA_SKEW=1 allows forward drift");
			assertEqual(SchemaSkewWarning.take(), "Warning: schema skew ignored — database (v68) is ahead of binary (v65); some queries may fail\n",
				"forward escape warning exact copy");
		});
	}

	static function testBehindDriftStrictReadOnly():Void {
		withEnv(["BD_IGNORE_SCHEMA_SKEW" => null], () -> {
			SchemaSkewWarning.take();
			assertNullRefusal(checkSchemaCursor(CursorVersion(65)), "v65 passes strict read-only");
			assertNullRefusal(checkSchemaCursor(CursorDatabaseMissing), "missing database passes strict read-only");

			final behind64 = checkSchemaCursor(CursorVersion(64));
			switch behind64 {
				case DatabaseBehind(64, 65):
					assertEqual(schemaSkewRefusalError(behind64),
						"schema version mismatch: database is at v64, binary expects v65, and the read-only open cannot migrate it; " +
						"run any bd write command in that workspace to migrate, or set BD_IGNORE_SCHEMA_SKEW=1 to read anyway (queries touching newer schema may fail)",
						"behind drift exact message");
				case other:
					fail('expected DatabaseBehind(64, 65), got $other');
			}

			final behind0 = checkSchemaCursor(CursorVersion(0));
			assertTrue(behind0 != null && behind0.match(DatabaseBehind(0, 65)), "v0 refused as behind in strict read-only");

			final missingTbl = checkSchemaCursor(CursorTableMissing("Error 1146: Table 'beads.schema_migrations' doesn't exist"));
			switch missingTbl {
				case BehindCheckFailed(msg):
					assertEqual(schemaSkewRefusalError(missingTbl), "schema behind-drift check: Error 1146: Table 'beads.schema_migrations' doesn't exist",
						"missing table behind-check error");
					assertEqual(msg, "Error 1146: Table 'beads.schema_migrations' doesn't exist", "missing table detail");
				case other:
					fail('expected BehindCheckFailed, got $other');
			}

			final noRow = checkSchemaCursor(CursorNoRow);
			switch noRow {
				case BehindCheckFailed(msg):
					assertEqual(msg, "sql: no rows in result set", "no-row behind-check detail");
				case other:
					fail('expected BehindCheckFailed(no rows), got $other');
			}

			final readErr = checkSchemaCursor(CursorReadFailed("disk read error"));
			assertTrue(readErr != null && readErr.match(ForwardCheckFailed(_)), "SQL error surfaces on forward check first");
		});

		withEnv(["BD_IGNORE_SCHEMA_SKEW" => "1"], () -> {
			SchemaSkewWarning.take();
			assertNullRefusal(checkSchemaCursor(CursorVersion(64)), "BD_IGNORE_SCHEMA_SKEW=1 allows behind drift");
			assertEqual(SchemaSkewWarning.take(),
				"Warning: schema skew ignored — database (v64) is behind binary (v65) and was opened read-only; some queries may fail\n",
				"behind escape warning exact copy");
		});
	}

	static function testPreviewOpenPolicyAndCursor():Void {
		final previewPolicy = openIntentPolicy(PreviewOpen);
		assertTrue(previewPolicy.opensEmbedded, "PreviewOpen opens embedded");
		assertTrue(previewPolicy.readOnlyStore, "PreviewOpen refuses writes");
		assertTrue(previewPolicy.checksForwardDrift, "PreviewOpen checks forward drift");
		assertFalse(previewPolicy.checksBehindDrift, "PreviewOpen skips behind-drift refusal");
		assertFalse(previewPolicy.runsRemoteGate, "PreviewOpen skips remote gate");
		assertFalse(previewPolicy.runsMigrateUp, "PreviewOpen never migrates");
		assertFalse(previewPolicy.lenientOnRemoteGate, "PreviewOpen not lenient remote gate");
		assertFalse(previewPolicy.lenientOnDirtyTables, "PreviewOpen not lenient dirty tables");
		assertFalse(previewPolicy.wrapsInitSchemaPrefix, "PreviewOpen does not wrap init schema prefix");

		final strictPolicy = openIntentPolicy(StrictReadOnlyOpen);
		assertTrue(strictPolicy.readOnlyStore, "StrictReadOnlyOpen refuses writes");
		assertTrue(strictPolicy.checksBehindDrift, "StrictReadOnlyOpen checks behind drift");
		assertFalse(strictPolicy.runsRemoteGate, "StrictReadOnlyOpen skips remote gate");

		// Precedence matching cmd/bd/store_factory.go:72-111.
		assertTrue(resolveEmbeddedOpenIntent(true, true, true, true, true) == NoEmbeddedOpen, "server/global wins over all");
		assertTrue(resolveEmbeddedOpenIntent(false, true, true, true, true) == PreviewOpen, "preview wins over strict/ro/reconcile");
		assertTrue(resolveEmbeddedOpenIntent(false, true, false, true, true) == StrictReadOnlyOpen, "strict readonly wins over ro/reconcile");
		assertTrue(resolveEmbeddedOpenIntent(false, false, false, true, true) == ReadOnlyCommandOpen, "read-only command wins over reconcile");
		assertTrue(resolveEmbeddedOpenIntent(false, false, false, false, true) == WorkingSetReconcileOpen, "working-set reconcile selected");
		assertTrue(resolveEmbeddedOpenIntent(false, false, false, false, false) == PlainOpen, "default plain open");

		withEnv(["BD_IGNORE_SCHEMA_SKEW" => null], () -> {
			assertNullRefusal(checkSchemaCursorForIntent(CursorVersion(64), PreviewOpen), "PreviewOpen permits behind v64");
			assertNullRefusal(checkSchemaCursorForIntent(CursorVersion(0), PreviewOpen), "PreviewOpen permits v0");
			assertNullRefusal(checkSchemaCursorForIntent(CursorTableMissing("Error 1146: missing"), PreviewOpen), "PreviewOpen permits missing table");
			final ahead = checkSchemaCursorForIntent(CursorVersion(66), PreviewOpen);
			assertTrue(ahead != null && ahead.match(DatabaseAhead(66, 65)), "PreviewOpen still refuses forward drift v66");
			final failed = checkSchemaCursorForIntent(CursorReadFailed("io timeout"), PreviewOpen);
			assertTrue(failed != null && failed.match(ForwardCheckFailed(_)), "PreviewOpen surfaces forward SQL error");
			assertNullRefusal(checkSchemaCursorForIntent(CursorVersion(66), NoEmbeddedOpen), "NoEmbeddedOpen skips embedded check");
			final strictBehind = checkSchemaCursorForIntent(CursorVersion(64), StrictReadOnlyOpen);
			assertTrue(strictBehind != null && strictBehind.match(DatabaseBehind(64, 65)), "StrictReadOnlyOpen refuses behind v64");
		});
	}

	static function testWorkingSetReconcileOpenPolicyAndWarnings():Void {
		final reconcilePolicy = openIntentPolicy(WorkingSetReconcileOpen);
		assertTrue(reconcilePolicy.opensEmbedded, "WorkingSetReconcileOpen opens embedded");
		assertFalse(reconcilePolicy.readOnlyStore, "WorkingSetReconcileOpen allows commit write");
		assertTrue(reconcilePolicy.checksForwardDrift, "WorkingSetReconcileOpen checks forward drift");
		assertFalse(reconcilePolicy.checksBehindDrift, "WorkingSetReconcileOpen does not strict-refuse behind");
		assertTrue(reconcilePolicy.runsRemoteGate, "WorkingSetReconcileOpen runs remote gate");
		assertTrue(reconcilePolicy.runsMigrateUp, "WorkingSetReconcileOpen runs MigrateUp");
		assertTrue(reconcilePolicy.lenientOnRemoteGate, "WorkingSetReconcileOpen warns on remote gate");
		assertTrue(reconcilePolicy.lenientOnDirtyTables, "WorkingSetReconcileOpen warns on dirty tables");
		assertTrue(reconcilePolicy.wrapsInitSchemaPrefix, "WorkingSetReconcileOpen wraps init schema prefix");

		final plainPolicy = openIntentPolicy(PlainOpen);
		assertFalse(plainPolicy.lenientOnRemoteGate, "PlainOpen fails closed on remote gate");
		assertFalse(plainPolicy.lenientOnDirtyTables, "PlainOpen fails closed on dirty tables");

		withEnv(["BD_IGNORE_SCHEMA_SKEW" => null], () -> {
			assertNullRefusal(checkSchemaCursorForIntent(CursorVersion(64), WorkingSetReconcileOpen),
				"WorkingSetReconcileOpen allows behind cursor to reach gate/migrate");
			final ahead = checkSchemaCursorForIntent(CursorVersion(66), WorkingSetReconcileOpen);
			assertTrue(ahead != null && ahead.match(DatabaseAhead(66, 65)), "WorkingSetReconcileOpen refuses forward drift");
		});

		final stop:RemoteGateStop = {
			currentVersion: 60,
			latestVersion: 65,
			pending: 5,
			unrecognizedEnv: "",
			decision: BluntStop(UnreadableRemoteState)
		};
		final gateErrText = remoteGateError(stop);
		final reconcileWarning = remoteGateWorkingSetReconcileWarning(stop);
		assertContains(reconcileWarning, 'Warning: ${gateErrText}\n', "reconcile remote-gate warning header");
		assertContains(reconcileWarning,
			"  Working-set reconcile command: continuing on schema v60 without\n" + "  migrating; the commit applies to the working set at the current\n" +
			"  schema.  This is a\n",
			"reconcile remote-gate warning body");
		assertContains(reconcileWarning, "bd migrate --force && bd dolt push", "reconcile remote-gate shared guidance");

		final roWarning = remoteGateReadOnlyWarning(stop);
		assertContains(roWarning,
			"  Read-only command: continuing on schema v60 without migrating.\n" + "  Writes are blocked until the schema is reconciled.  This is a\n",
			"read-only remote-gate warning body");

		switch SchemaSkewRules.resolveRemoteGateStopAction(IntentWorkingSetReconcile, gateErrText, 60) {
			case RemoteGateWarnAndContinue(warn):
				assertEqual(warn, reconcileWarning, "resolveRemoteGateStopAction matches reconcile warning");
			case RemoteGateRefuse:
				fail("expected RemoteGateWarnAndContinue for IntentWorkingSetReconcile");
		}
		switch SchemaSkewRules.resolveRemoteGateStopAction(IntentReadOnlyCommand, gateErrText, 60) {
			case RemoteGateWarnAndContinue(warn):
				assertEqual(warn, roWarning, "resolveRemoteGateStopAction matches read-only warning");
			case RemoteGateRefuse:
				fail("expected RemoteGateWarnAndContinue for IntentReadOnlyCommand");
		}
		assertTrue(SchemaSkewRules.resolveRemoteGateStopAction(IntentPlain, gateErrText, 60) == RemoteGateRefuse, "PlainOpen refuses remote gate stop");
	}

	static function testDirtyTablesErrorAndLenientWarnings():Void {
		final tables = ["events", "issues"];
		final expectedErr = "pending schema migrations alter pre-existing dirty tables: events, issues; "
			+ "run 'bd dolt commit' to commit the working set at the current schema, then re-run the migration (gastownhall/beads#4566)";
		assertEqual(SchemaSkewRules.formatDirtyTablesError(tables), expectedErr, "DirtyTablesError exact format");

		final refusal = DirtyTablesRefusal(tables);
		assertEqual(schemaSkewRefusalError(refusal), expectedErr, "DirtyTablesRefusal error string");
		assertEqual(schemaSkewOpenError(refusal, false), 'embeddeddolt: init schema: embeddeddolt: migrate: ${expectedErr}',
			"DirtyTablesRefusal plain open wrapping");
		assertEqual(schemaSkewOpenError(refusal, true), expectedErr, "DirtyTablesRefusal strict open unwrapped");

		final expectedRoWarning = 'Warning: ${expectedErr}\n'
			+ "  Continuing without migrating. Run 'bd dolt commit' to commit the\n"
			+ "  working set at the current schema, then re-run 'bd migrate'.\n";
		assertEqual(SchemaSkewRules.formatDirtyTablesReadOnlyWarning(tables), expectedRoWarning, "ReadOnlyCommandOpen dirty-table warning exact copy");

		final expectedReconcileWarning = 'Warning: ${expectedErr}\n'
			+ "  Committing the working set at the current schema; when it completes,\n"
			+ "  re-run 'bd migrate'.\n";
		assertEqual(SchemaSkewRules.formatDirtyTablesWorkingSetReconcileWarning(tables), expectedReconcileWarning,
			"WorkingSetReconcileOpen dirty-table warning exact copy");

		switch SchemaSkewRules.resolveDirtyTablesAction(IntentReadOnlyCommand, tables) {
			case DirtyTablesWarnAndContinue(w):
				assertEqual(w, expectedRoWarning, "resolveDirtyTablesAction ReadOnlyCommand warns");
			case DirtyTablesRefuse(_):
				fail("expected DirtyTablesWarnAndContinue for IntentReadOnlyCommand");
		}
		switch SchemaSkewRules.resolveDirtyTablesAction(IntentWorkingSetReconcile, tables) {
			case DirtyTablesWarnAndContinue(w):
				assertEqual(w, expectedReconcileWarning, "resolveDirtyTablesAction WorkingSetReconcile warns");
			case DirtyTablesRefuse(_):
				fail("expected DirtyTablesWarnAndContinue for IntentWorkingSetReconcile");
		}
		switch SchemaSkewRules.resolveDirtyTablesAction(IntentPlain, tables) {
			case DirtyTablesRefuse(msg):
				assertEqual(msg, expectedErr, "resolveDirtyTablesAction Plain refuses");
			case DirtyTablesWarnAndContinue(_):
				fail("expected DirtyTablesRefuse for IntentPlain");
		}
		switch SchemaSkewRules.resolveDirtyTablesAction(IntentPreview, tables) {
			case DirtyTablesRefuse(msg):
				assertEqual(msg, expectedErr, "resolveDirtyTablesAction Preview refuses");
			case DirtyTablesWarnAndContinue(_):
				fail("expected DirtyTablesRefuse for IntentPreview");
		}
	}

	static function testProgrammaticForceRemoteGateOverride():Void {
		final withRemote = new StubRemoteGateReads(GateValue(1));
		final noRemote = new StubRemoteGateReads(GateValue(0));

		assertFalse(SchemaSkewBoundary.isForceAllowRemoteMigrate(), "force override defaults to false");

		// Programmatic --force bypasses gate even when BD_ALLOW_REMOTE_MIGRATE=0 or bogus, without mutating process env.
		withEnv(["BD_ALLOW_REMOTE_MIGRATE" => "0", "BD_SMART_GATE" => null], () -> {
			SchemaSkewBoundary.setForceAllowRemoteMigrate(false);
			switch evaluateRemoteGate(60, withRemote) {
				case GateStops(_):
					assertTrue(true, "gate stops when force=false and env=0");
				case other:
					fail('expected GateStops, got $other');
			}

			SchemaSkewBoundary.setForceAllowRemoteMigrate(true);
			try {
				assertTrue(SchemaSkewBoundary.isForceAllowRemoteMigrate(), "force override active");
				assertEqual(Sys.getEnv("BD_ALLOW_REMOTE_MIGRATE"), "0", "programmatic force never mutates BD_ALLOW_REMOTE_MIGRATE env");
				switch evaluateRemoteGate(60, withRemote) {
					case GateWrites(EscapeHatchMigration):
						assertTrue(true, "force override wins ahead of BD_ALLOW_REMOTE_MIGRATE=0");
					case other:
						fail('expected GateWrites(EscapeHatchMigration), got $other');
				}
				// Fresh DB, already-current DB, and no-remote DB still return MigratesWithoutGate.
				assertTrue(evaluateRemoteGate(0, withRemote) == MigratesWithoutGate, "v0 bypasses gate before force");
				assertTrue(evaluateRemoteGate(65, withRemote) == MigratesWithoutGate, "v65 bypasses gate before force");
				assertTrue(evaluateRemoteGate(60, noRemote) == MigratesWithoutGate, "no remote bypasses gate before force");
			} catch (e:haxe.Exception) {
				SchemaSkewBoundary.setForceAllowRemoteMigrate(false);
				throw e;
			}
			SchemaSkewBoundary.setForceAllowRemoteMigrate(false);
			assertFalse(SchemaSkewBoundary.isForceAllowRemoteMigrate(), "force override clears cleanly");
		});

		// Unrecognized BD_ALLOW_REMOTE_MIGRATE value is bypassed when programmatic force is true, surfaced when false.
		switch evaluateRemoteGateWithEnv(60, withRemote, true, "maybe", "") {
			case GateWrites(EscapeHatchMigration):
				assertTrue(true, "force overrides unrecognized BD_ALLOW_REMOTE_MIGRATE");
			case other:
				fail('expected GateWrites(EscapeHatchMigration), got $other');
		}
		switch evaluateRemoteGateWithEnv(60, withRemote, false, "maybe", "") {
			case GateStops(stop):
				assertEqual(stop.unrecognizedEnv, "maybe", "unrecognized env surfaced when force=false");
			case other:
				fail('expected GateStops with unrecognizedEnv, got $other');
		}
		switch evaluateRemoteGateWithEnv(60, withRemote, false, "true", "") {
			case GateWrites(EscapeHatchMigration):
				assertTrue(true, "BD_ALLOW_REMOTE_MIGRATE=true still unlocks when force=false");
			case other:
				fail('expected GateWrites(EscapeHatchMigration), got $other');
		}

		// Exact warning copy for programmatic --force vs env escape hatch.
		assertEqual(SchemaSkewRules.formatForceAllowRemoteMigrateWarning(5),
			"Warning: applying 5 pending schema migration(s) to a remote-backed database (bd migrate --force); only one clone should migrate, then `bd dolt push`\n",
			"force migrate warning exact copy");
		assertEqual(SchemaSkewRules.formatEnvAllowRemoteMigrateWarning(5, "1"),
			"Warning: applying 5 pending schema migration(s) to a remote-backed database (BD_ALLOW_REMOTE_MIGRATE=1); only one clone should migrate, then `bd dolt push`\n",
			"env migrate warning exact copy");
	}

	static function testRemoteGateRefValidation():Void {
		assertTrue(isValidRef("main"), "simple branch ref valid");
		assertTrue(isValidRef("remotes/origin/main"), "remote tracking ref valid");
		assertTrue(isValidRef("remotes/origin/release/v1.2.1"), "slash and single dot ref valid");
		assertTrue(isValidRef("feature_a-b.2"), "underscore, non-leading hyphen, single dot valid");
		assertTrue(isValidRef(StringTools.lpad("", "a", 128)), "128-byte ref valid");

		assertFalse(isValidRef(""), "empty ref rejected");
		assertFalse(isValidRef("-"), "single leading hyphen rejected");
		assertFalse(isValidRef("-f"), "short flag ref rejected");
		assertFalse(isValidRef("--ff-only"), "long flag ref rejected");
		assertFalse(isValidRef("-remotes/origin/main"), "leading hyphen before path rejected");
		assertFalse(isValidRef(".."), "bare double-dot rejected");
		assertFalse(isValidRef("a..b"), "range double-dot rejected");
		assertFalse(isValidRef("remotes/origin/main..HEAD"), "remote ref with range double-dot rejected");
		assertFalse(isValidRef("remotes/origin/../../etc"), "path traversal double-dot rejected");
		assertFalse(isValidRef("remotes/origin/main'; DROP TABLE issues; --"), "SQL injection ref rejected");
		assertFalse(isValidRef("remotes/origin/bad branch"), "whitespace in ref rejected");
		assertFalse(isValidRef(StringTools.lpad("", "a", 129)), "129-byte ref rejected");

		// Gate must stop before issuing any ref-interpolated SQL read when activeBranch yields an invalid ref.
		final sampleHashes:Array<MigrationContentHash> = [
			{version: 60, hash: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
		];
		for (badBranch in ["main..HEAD", "../../evil", "main'; DROP TABLE issues; --"]) {
			final stub = new StubRemoteGateReads(GateValue(1), GateValue(sampleHashes), GateValue(sampleHashes), badBranch);
			switch evaluateRemoteGateWithEnv(60, stub, false, "", "") {
				case GateStops(stop):
					assertTrue(stop.decision.match(BluntStop(UnreadableRemoteState)), 'bad branch "$badBranch" falls back to UnreadableRemoteState');
					assertEqual(stub.refReadsAttempted, 0, 'bad branch "$badBranch" never reaches ref SQL reads');
				case other:
					fail('expected GateStops for bad branch "$badBranch", got $other');
			}
		}
	}

	static function testForcedMigratePreviewConflict():Void {
		assertNullString(forcedMigratePreviewConflict(false, false, false), "no flags -> no conflict");
		assertNullString(forcedMigratePreviewConflict(false, true, false), "dry-run alone -> no conflict");
		assertNullString(forcedMigratePreviewConflict(false, false, true), "inspect alone -> no conflict");
		assertNullString(forcedMigratePreviewConflict(false, true, true), "preview flags without force -> no conflict");
		assertNullString(forcedMigratePreviewConflict(true, false, false), "force alone -> no conflict");

		final dryRunConflict = forcedMigratePreviewConflict(true, true, false);
		assertEqual(dryRunConflict,
			"--force cannot be combined with --dry-run: opening the store with the gate overridden applies pending migrations before the preview runs",
			"force + dry-run exact refusal");
		assertEqual(SchemaSkewRules.formatForcedMigratePreviewStderr(true, true, false),
			"Error: --force cannot be combined with --dry-run: opening the store with the gate overridden applies pending migrations before the preview runs\n",
			"force + dry-run rendered stderr line");

		final inspectConflict = forcedMigratePreviewConflict(true, false, true);
		assertEqual(inspectConflict,
			"--force cannot be combined with --inspect: opening the store with the gate overridden applies pending migrations before the preview runs",
			"force + inspect exact refusal");
		assertEqual(SchemaSkewRules.formatForcedMigratePreviewStderr(true, false, true),
			"Error: --force cannot be combined with --inspect: opening the store with the gate overridden applies pending migrations before the preview runs\n",
			"force + inspect rendered stderr line");

		// When both --dry-run and --inspect are passed with --force, --dry-run takes precedence (main.go:328).
		assertEqual(forcedMigratePreviewConflict(true, true, true), dryRunConflict, "dry-run precedence over inspect");
	}

	static function testDirectServerForwardCheckAndCaching():Void {
		SchemaSkewChecks.reset();
		assertFalse(SchemaSkewChecks.isChecked("ws_a"), "ws_a unchecked initially");
		assertFalse(SchemaSkewChecks.isChecked("ws_b"), "ws_b unchecked initially");

		withEnv(["BD_IGNORE_SCHEMA_SKEW" => null], () -> {
			// Direct server allows behind/fresh/current and only refuses ahead (> 65) or SQL read error.
			assertNullRefusal(checkForwardDriftCursor(CursorVersion(0)), "direct server v0 passes");
			assertNullRefusal(checkForwardDriftCursor(CursorVersion(64)), "direct server v64 passes");
			assertNullRefusal(checkForwardDriftCursor(CursorVersion(65)), "direct server v65 passes");
			SchemaSkewChecks.markChecked("ws_a");
			assertTrue(SchemaSkewChecks.isChecked("ws_a"), "ws_a cached after passing check");
			assertFalse(SchemaSkewChecks.isChecked("ws_b"), "ws_b remains unchecked");

			// Boundary catches SchemaSkewAbort(DatabaseAhead) cleanly.
			final exitCode = SchemaSkewBoundary.runCommand(() -> {
				final refusal = checkForwardDriftCursor(CursorVersion(67));
				if (refusal != null)
					throw new SchemaSkewAbort(refusal);
				return 0;
			}, refusal -> switch refusal {
				case DatabaseAhead(67, 65): 1;
				case _: 99;
			});
			assertEqual(exitCode, 1, "SchemaSkewBoundary catches direct-server DatabaseAhead abort");

			final fallbackValue = SchemaSkewBoundary.orElse(() -> {
				throw new SchemaSkewAbort(DatabaseAhead(67, 65));
				return "ok";
			}, "fallback");
			assertEqual(fallbackValue, "fallback", "SchemaSkewBoundary.orElse catches SchemaSkewAbort");

			SchemaSkewChecks.clear("ws_a");
			assertFalse(SchemaSkewChecks.isChecked("ws_a"), "clear removes ws_a cache entry");
			SchemaSkewChecks.markChecked("ws_b");
			SchemaSkewChecks.reset();
			assertFalse(SchemaSkewChecks.isChecked("ws_b"), "reset clears all cache entries");
		});
	}

	static function testProxiedTeamServerExactV65():Void {
		final db = "beads_team";
		final expectedNoSchema = 'uow: database "beads_team" has no beads schema — the schema is managed by beads-team-server; ask your operator to run \'bts init\' first';
		final expectedBehind64 = 'uow: database "beads_team" is at schema v64, this bd expects v65; '
			+ "the schema is managed by beads-team-server — ask your operator to run 'bts migrate', or use a bd built against schema v64";

		withEnv(["BD_IGNORE_SCHEMA_SKEW" => null], () -> {
			SchemaSkewWarning.take();

			// current == 0 -> TeamServerNoSchema (bts init)
			final v0 = checkTeamServerCursor(CursorVersion(0), db);
			switch v0 {
				case TeamServerNoSchema("beads_team"):
					assertEqual(schemaSkewRefusalError(v0), expectedNoSchema, "team-server v0 exact message");
					assertEqual(schemaSkewOpenError(v0, false), expectedNoSchema, "team-server v0 never adds embeddeddolt prefix");
				case other:
					fail('expected TeamServerNoSchema for v0, got $other');
			}

			// Missing schema_migrations table or no row -> treated as v0 -> bts init
			final missingTbl = checkTeamServerCursor(CursorTableMissing("Error 1146: Table 'beads_team.schema_migrations' doesn't exist"), db);
			assertTrue(missingTbl != null
				&& missingTbl.match(TeamServerNoSchema("beads_team")), "team-server missing table -> TeamServerNoSchema");
			final noRow = checkTeamServerCursor(CursorNoRow, db);
			assertTrue(noRow != null && noRow.match(TeamServerNoSchema("beads_team")), "team-server no row -> TeamServerNoSchema");

			// current < 65 -> TeamServerBehind (bts migrate)
			final v64 = checkTeamServerCursor(CursorVersion(64), db);
			switch v64 {
				case TeamServerBehind("beads_team", 64, 65):
					assertEqual(schemaSkewRefusalError(v64), expectedBehind64, "team-server v64 exact message");
					assertEqual(schemaSkewOpenError(v64, false), expectedBehind64, "team-server v64 never adds embeddeddolt prefix");
					assertTrue(schemaSkewRefusalError(v64).indexOf("run any bd write command") < 0, "team-server behind never suggests bd write");
				case other:
					fail('expected TeamServerBehind(64, 65), got $other');
			}

			// current == 65 -> exact match passes
			assertNullRefusal(checkTeamServerCursor(CursorVersion(65), db), "team-server exact v65 passes");

			// current > 65 -> DatabaseAhead
			final v67 = checkTeamServerCursor(CursorVersion(67), db);
			assertTrue(v67 != null && v67.match(DatabaseAhead(67, 65)), "team-server v67 -> DatabaseAhead(67, 65)");

			// SQL read failure -> ForwardCheckFailed + team-server prefix formatter
			final readErr = checkTeamServerCursor(CursorReadFailed("connection reset"), db);
			switch readErr {
				case ForwardCheckFailed(detail):
					assertEqual(SchemaSkewRules.formatTeamServerCheckFailedError(detail),
						"uow: team-server schema check: reading schema_migrations version: connection reset", "team-server SQL error exact wrap");
				case other:
					fail('expected ForwardCheckFailed for team-server read error, got $other');
			}
		});

		// BD_IGNORE_SCHEMA_SKEW=1 MUST NOT bypass team-server v0 or v<65, MUST bypass v>65 with warning!
		withEnv(["BD_IGNORE_SCHEMA_SKEW" => "1"], () -> {
			SchemaSkewWarning.take();
			final v0 = checkTeamServerCursor(CursorVersion(0), db);
			assertTrue(v0 != null && v0.match(TeamServerNoSchema("beads_team")), "BD_IGNORE_SCHEMA_SKEW=1 does NOT bypass team-server v0");
			final v64 = checkTeamServerCursor(CursorVersion(64), db);
			assertTrue(v64 != null
				&& v64.match(TeamServerBehind("beads_team", 64, 65)), "BD_IGNORE_SCHEMA_SKEW=1 does NOT bypass team-server v64");
			assertNullString(SchemaSkewWarning.take(), "no warning held for refused team-server behind");

			assertNullRefusal(checkTeamServerCursor(CursorVersion(66), db), "BD_IGNORE_SCHEMA_SKEW=1 allows team-server v66");
			assertEqual(SchemaSkewWarning.take(), "Warning: schema skew ignored — database (v66) is ahead of binary (v65); some queries may fail\n",
				"team-server ahead escape warning exact copy");
		});
	}

	static function testToolchainPinFailClosedPrecedence():Void {
		final tmpBase = Sys.getEnv("TMPDIR");
		final baseDir = (tmpBase != null && tmpBase != "") ? Path.removeTrailingSlashes(tmpBase) : "/tmp";
		final rootDir = Path.join([baseDir, 'beadshx-m12-01-test-${Std.int(haxe.Timer.stamp() * 1000000)}']);
		final repoA = Path.join([rootDir, "repo_a"]);
		final beadsA = Path.join([repoA, ".beads"]);
		final pinA = Path.join([repoA, ToolchainSchemaPin.PIN_FILENAME]);
		final repoB = Path.join([rootDir, "repo_b"]);
		final beadsB = Path.join([repoB, ".beads"]);
		final pinB = Path.join([repoB, ToolchainSchemaPin.PIN_FILENAME]);

		FileSystem.createDirectory(beadsA);
		FileSystem.createDirectory(beadsB);

		try {
			SchemaSkewBoundary.usePinSearchDirs(() -> []);

			// 1. Absent pin allows open.
			withEnv(["BD_IGNORE_SCHEMA_SKEW" => null, ToolchainSchemaPin.OVERRIDE_ENV => null], () -> {
				assertNullRefusal(checkToolchainPinBeforeOpen(beadsA), "absent .beads-toolchain allows open");
			});

			// 2. Matching schema=65 allows open.
			File.saveContent(pinA, "format=1\nschema=65\n");
			withEnv(["BD_IGNORE_SCHEMA_SKEW" => null, ToolchainSchemaPin.OVERRIDE_ENV => null], () -> {
				assertNullRefusal(checkToolchainPinBeforeOpen(beadsA), "matching schema=65 allows open");
			});

			// 3. Mismatched schema=53 refuses EVEN WITH BD_IGNORE_SCHEMA_SKEW=1.
			File.saveContent(pinA, "format=1\nschema=53\n");
			withEnv(["BD_IGNORE_SCHEMA_SKEW" => "1", ToolchainSchemaPin.OVERRIDE_ENV => null], () -> {
				final refusal = checkToolchainPinBeforeOpen(beadsA);
				switch refusal {
					case ToolchainPinMismatch(53, 65, ".beads-toolchain"):
						assertContains(schemaSkewRefusalError(refusal), "schema=53", "pin mismatch mentions schema=53");
						assertContains(schemaSkewRefusalError(refusal), "BD_ALLOW_SCHEMA_PIN_OVERRIDE=1", "pin mismatch mentions override env");
					case other:
						fail('expected ToolchainPinMismatch(53, 65) even under BD_IGNORE_SCHEMA_SKEW=1, got $other');
				}
			});

			// 4. BD_ALLOW_SCHEMA_PIN_OVERRIDE=1 allows mismatched pin with warning.
			withEnv(["BD_IGNORE_SCHEMA_SKEW" => null, ToolchainSchemaPin.OVERRIDE_ENV => "1"], () -> {
				SchemaSkewWarning.take();
				assertNullRefusal(checkToolchainPinBeforeOpen(beadsA), "BD_ALLOW_SCHEMA_PIN_OVERRIDE=1 allows pin mismatch");
				final warn = SchemaSkewWarning.take();
				assertTrue(warn != null && warn.indexOf("schema=53") >= 0, "pin override holds warning");
			});

			// 5. Malformed or missing schema= ALWAYS fails closed, even with BD_ALLOW_SCHEMA_PIN_OVERRIDE=1.
			File.saveContent(pinA, "format=1\nclient=bdhx\n");
			withEnv([ToolchainSchemaPin.OVERRIDE_ENV => "1"], () -> {
				final refusal = checkToolchainPinBeforeOpen(beadsA);
				assertTrue(refusal != null
					&& refusal.match(ToolchainPinInvalid(_, ".beads-toolchain")), "missing schema= fails closed even under override");
			});
			File.saveContent(pinA, "schema=not-a-number\n");
			withEnv([ToolchainSchemaPin.OVERRIDE_ENV => "1"], () -> {
				final refusal = checkToolchainPinBeforeOpen(beadsA);
				assertTrue(refusal != null
					&& refusal.match(ToolchainPinInvalid(_, ".beads-toolchain")), "malformed schema= fails closed even under override");
			});

			// 6. Directory-shaped .beads-toolchain fails closed.
			FileSystem.deleteFile(pinA);
			FileSystem.createDirectory(pinA);
			withEnv([ToolchainSchemaPin.OVERRIDE_ENV => "1"], () -> {
				final refusal = checkToolchainPinBeforeOpen(beadsA);
				switch refusal {
					case ToolchainPinInvalid(reason, ".beads-toolchain"):
						assertContains(reason, "directory", "directory-shaped pin reports directory error");
					case other:
						fail('expected ToolchainPinInvalid for directory pin, got $other');
				}
			});
			FileSystem.deleteDirectory(pinA);

			// 7. Redirect checkout root registered via SchemaSkewBoundary.usePinSearchDirs is enforced.
			File.saveContent(pinB, "format=1\nschema=53\n");
			SchemaSkewBoundary.usePinSearchDirs(() -> [beadsB]);
			withEnv(["BD_IGNORE_SCHEMA_SKEW" => "1", ToolchainSchemaPin.OVERRIDE_ENV => null], () -> {
				final refusal = checkToolchainPinBeforeOpen(beadsA);
				assertTrue(refusal != null && refusal.match(ToolchainPinMismatch(53, 65, ".beads-toolchain")),
					"extra pin search dir mismatch enforced fail-closed");
			});
		} catch (e:haxe.Exception) {
			SchemaSkewBoundary.usePinSearchDirs(() -> []);
			deleteRecursive(rootDir);
			throw e;
		}
		SchemaSkewBoundary.usePinSearchDirs(() -> []);
		deleteRecursive(rootDir);
	}

	static function withEnv(overrides:Map<String, Null<String>>, body:() -> Void):Void {
		final saved = new Map<String, Null<String>>();
		for (key => val in overrides) {
			saved.set(key, Sys.getEnv(key));
			Sys.putEnv(key, val == null ? "" : val);
		}
		try {
			body();
		} catch (e:haxe.Exception) {
			for (key => prev in saved)
				Sys.putEnv(key, prev == null ? "" : prev);
			throw e;
		}
		for (key => prev in saved)
			Sys.putEnv(key, prev == null ? "" : prev);
	}

	static function deleteRecursive(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				deleteRecursive(Path.join([path, entry]));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function fail(message:String):Void {
		throw message;
	}

	static function assertTrue(condition:Bool, label:String):Void {
		assertionCount++;
		if (!condition)
			fail('$label: expected true');
	}

	static function assertFalse(condition:Bool, label:String):Void {
		assertionCount++;
		if (condition)
			fail('$label: expected false');
	}

	static function assertEqual<T>(actual:T, expected:T, label:String):Void {
		assertionCount++;
		if (actual != expected)
			fail('$label: got "$actual", expected "$expected"');
	}

	static function assertNullString(actual:Null<String>, label:String):Void {
		assertionCount++;
		if (actual != null)
			fail('$label: expected null, got "$actual"');
	}

	static function assertNullRefusal(actual:Null<SchemaSkewRefusal>, label:String):Void {
		assertionCount++;
		if (actual != null)
			fail('$label: expected null refusal, got "$actual"');
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		assertionCount++;
		if (haystack.indexOf(needle) < 0)
			fail('$label: missing "$needle" in:\n$haystack');
	}
}
