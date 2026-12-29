package beadshx.store;

import beadshx.store.RemoteMigrateGate.RemoteGateOutcome;
import beadshx.store.RemoteMigrateGate.RemoteGateStop;
import beadshx.store.RemoteMigrateGate.RemoteGateWrite;
import beadshx.store.RemoteMigrateGate.remoteGateError;
import beadshx.store.SchemaSkewRules;
import beadshx.store.SchemaSkewRules.OpenIntentMode;
import beadshx.store.SchemaSkewRules.OpenIntentPolicy;
import beadshx.store.ToolchainSchemaPin;
import sys.FileSystem;
import sys.io.File;

/**
	Upstream `schema.LatestVersion()` in the pinned v1.2.1 binary: the highest
	main-lane migration, `0065_widen_wisp_comments_text`. The main lane of
	`compatibility/schema-migrations/plan.json` records the same number, and its
	check proves that number against the pinned upstream tree.
**/
final BINARY_SCHEMA_VERSION = SchemaSkewRules.LATEST_SCHEMA_VERSION;

/** Upstream `SchemaSkewError.EscapeHint`. */
final SCHEMA_SKEW_ESCAPE_HINT = "BD_IGNORE_SCHEMA_SKEW=1 bd <command>  or  bd --ignore-schema-skew <command>";

/** Why upstream's read-only store open stops a command before its body runs. */
enum SchemaSkewRefusal {
	/** Upstream `*schema.SchemaSkewError`: the database is ahead of the binary. */
	DatabaseAhead(databaseVersion:Int, binaryVersion:Int);

	/** Upstream `*schema.SchemaBehindError`: the database is behind, and the open cannot migrate it. */
	DatabaseBehind(databaseVersion:Int, binaryVersion:Int);

	/** Upstream `checkSchemaSkew` could not read the version: `schema skew check: <error>`. */
	ForwardCheckFailed(error:String);

	/** Upstream `CheckBehindDrift` could not read the version: `schema behind-drift check: <error>`. */
	BehindCheckFailed(error:String);

	/** Upstream's plain open stopped at its remote-migrate gate (`*schema.RemoteMigrateGateError`). */
	RemoteGateStopped(stop:RemoteGateStop);

	/** Upstream's plain open would migrate or fast-forward a database that has a Dolt remote; this build never writes. */
	RemoteGateWouldWrite(write:RemoteGateWrite);

	/** A read of upstream's remote-migrate gate failed: `remote-migrate gate: ...`. */
	RemoteGateFailed(error:String);

	/** Upstream `*schema.DirtyTablesError`: pending migrations would alter pre-existing dirty tables (gastownhall/beads#4566). */
	DirtyTablesRefusal(tables:Array<String>);

	/** Upstream `uow.checkTeamServerSchema` when `current == 0`: bts-managed database has no beads schema yet. */
	TeamServerNoSchema(database:String);

	/** Upstream `uow.checkTeamServerSchema` when `0 < current < required`: bts-managed database is behind binary (no escape hatch). */
	TeamServerBehind(database:String, current:Int, required:Int);

	/** Workspace `.beads-toolchain` pins a different `schema=<N>` than this binary (BHX-M12-11). */
	ToolchainPinMismatch(pinnedVersion:Int, binaryVersion:Int, pinPath:String);

	/** Workspace `.beads-toolchain` could not be read or contained a malformed `schema=` pin (BHX-M12-11). */
	ToolchainPinInvalid(error:String, pinPath:String);
}

/** How upstream's pre-run opens the embedded store for the command (cmd/bd/store_factory.go). */
enum EmbeddedOpenIntent {
	/** The command opens a SQL server (server mode, proxied, --global): no embedded open runs the gate. */
	NoEmbeddedOpen;

	/** Strict read-only mode: upstream `OpenReadOnly`, which refuses a database behind the binary. */
	StrictReadOnlyOpen;

	/** Preview flag (`--dry-run` or `--inspect`): upstream `OpenForPreviewCommand`, forward-drift only, refuses writes, permits behind cursor. */
	PreviewOpen;

	/** A command in upstream's `readOnlyCommands`: `OpenForReadOnlyCommand`, which warns at gate/dirty-table stops and reads on. */
	ReadOnlyCommandOpen;

	/** Working-set reconcile command (`bd dolt commit` / `bd vc commit`): upstream `OpenForWorkingSetReconcile`, lenient on gate and dirty tables (#4566). */
	WorkingSetReconcileOpen;

	/** Every other command: upstream `Open`, which stops at the gate and on dirty tables. */
	PlainOpen;
}

private final FORWARD_CHECK_PREFIX = "schema skew check: ";
private final BEHIND_CHECK_PREFIX = "schema behind-drift check: ";

/**
	A command stopped at its store open because of schema skew.

	Why: upstream checks the schema once, when the root pre-run opens the
	store, and a refusal there ends the command before its body runs. This
	build opens the embedded store lazily, inside the first read, and the
	readers below that read wrap their own failures in command words.
	What: the refusal, raised past those readers to the command boundary,
	which prints it as upstream's pre-run does (`Application.run`).
	How: `EmbeddedSession.open` raises it from the version check, and
	`GoReadonlyStore` raises it for the same refusal from the native facade.
	Only `SchemaSkewBoundary` catches it.
**/
@:goNative
class SchemaSkewAbort extends haxe.Exception {
	public final refusal:SchemaSkewRefusal;

	public function new(refusal:SchemaSkewRefusal) {
		super(schemaSkewRefusalError(refusal));
		this.refusal = refusal;
	}
}

/** The places where a command meets a schema skew refusal, as upstream's pre-run does. */
@:goNative
final class SchemaSkewBoundary {
	/**
		Runs `body`, the whole command. A refusal from any store open below it
		ends the command with `refused`, which prints it and gives the exit code.
	**/
	public static function runCommand(body:() -> Int, refused:SchemaSkewRefusal->Int):Int {
		return try body() catch (abort:SchemaSkewAbort) refused(abort.refusal);
	}

	/** Runs `body`, or gives `fallback` when a store open below it refuses: upstream's `where` ignores a store that does not open. */
	public static function orElse<T>(body:() -> T, fallback:T):T {
		return try body() catch (_:SchemaSkewAbort) fallback;
	}

	/** Upstream's pre-run for `--ignore-schema-skew`: `os.Setenv("BD_IGNORE_SCHEMA_SKEW", "1")`, which every later store open reads. */
	public static function ignoreForProcess():Void {
		Sys.putEnv("BD_IGNORE_SCHEMA_SKEW", "1");
	}

	/** Until a command sets its own, every open checks as the strict read-only open does. */
	static var intent:() -> EmbeddedOpenIntent = () -> StrictReadOnlyOpen;

	static var pinSearchDirs:() -> Array<String> = () -> [];

	/**
		Programmatic in-process twin of `BD_ALLOW_REMOTE_MIGRATE` (upstream
		`schema.forceAllowRemoteMigrate`). Never written to process env so it
		cannot leak into child processes (git hooks, dolt subprocesses).
	**/
	static var forceAllowRemoteMigrate = false;

	/**
		Sets how the command's store opens. Upstream decides it in the pre-run,
		from strict read-only mode and the command name; the workspace that
		decides strict mode is known only once the command has found it, so the
		check asks `decide` when it runs.
	**/
	public static function useOpenIntent(decide:() -> EmbeddedOpenIntent):Void {
		intent = decide;
	}

	/** Returns the active embedded store open intent for this command. */
	public static function openIntent():EmbeddedOpenIntent {
		return intent();
	}

	/**
		Sets or clears the programmatic in-process override that allows pending
		schema migrations on a remote-backed database (`bd migrate --force` /
		`bd migrate schema --force`), mirroring upstream `schema.SetForceAllowRemoteMigrate`.
		Never calls `Sys.putEnv`.
	**/
	public static function setForceAllowRemoteMigrate(v:Bool):Void {
		forceAllowRemoteMigrate = v;
	}

	/** Reports whether the in-process programmatic `--force` remote-migrate override is active. */
	public static function isForceAllowRemoteMigrate():Bool {
		return forceAllowRemoteMigrate;
	}

	/**
		Registers additional `.beads` directories (such as a `.beads/redirect`
		checkout root `WorkspaceLocation.foundPath`) whose parent `.beads-toolchain`
		must also be enforced before any embedded Dolt handle opens.
	**/
	public static function usePinSearchDirs(resolve:() -> Array<String>):Void {
		pinSearchDirs = resolve;
	}

	/** Returns any additional `.beads` directories whose parent `.beads-toolchain` must be checked. */
	public static function extraPinSearchDirs():Array<String> {
		return pinSearchDirs();
	}
}

/**
	Checks `.beads-toolchain` adjacent to `beadsDir` and any registered checkout
	redirect roots (`SchemaSkewBoundary.extraPinSearchDirs()`) before opening Dolt.
	Fails closed on stat/read errors, directory-shaped `.beads-toolchain`,
	corrupt syntax, missing `schema=`, unsupported `format=`, or schema mismatch.
**/
function checkToolchainPinBeforeOpen(beadsDir:String):Null<SchemaSkewRefusal> {
	final dirs = [beadsDir];
	for (extra in SchemaSkewBoundary.extraPinSearchDirs()) {
		if (extra != null && extra != "" && !dirs.contains(extra))
			dirs.push(extra);
	}
	final seenCandidates = new Map<String, Bool>();
	final allowOverride = Sys.getEnv(ToolchainSchemaPin.OVERRIDE_ENV) == "1";
	for (dir in dirs) {
		final candidate = ToolchainSchemaPin.pinFileCandidateForBeadsDir(dir);
		if (candidate == null || seenCandidates.exists(candidate))
			continue;
		seenCandidates.set(candidate, true);
		final exists = try FileSystem.exists(candidate) catch (e:haxe.Exception) {
			return ToolchainPinInvalid('could not inspect ${ToolchainSchemaPin.PIN_FILENAME}: ${e.message}', ToolchainSchemaPin.PIN_FILENAME);
		};
		if (!exists)
			continue;
		final isDir = try FileSystem.isDirectory(candidate) catch (e:haxe.Exception) {
			return ToolchainPinInvalid('could not inspect ${ToolchainSchemaPin.PIN_FILENAME}: ${e.message}', ToolchainSchemaPin.PIN_FILENAME);
		};
		if (isDir)
			return ToolchainPinInvalid('${ToolchainSchemaPin.PIN_FILENAME} is a directory, not a regular file', ToolchainSchemaPin.PIN_FILENAME);
		final text = try File.getContent(candidate) catch (e:haxe.Exception) {
			return ToolchainPinInvalid('could not read ${ToolchainSchemaPin.PIN_FILENAME}: ${e.message}', ToolchainSchemaPin.PIN_FILENAME);
		};
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(ToolchainSchemaPin.parseToolchainSchemaPin(text), BINARY_SCHEMA_VERSION, allowOverride,
			ToolchainSchemaPin.PIN_FILENAME) {
			case PinAllowed:
			case PinAllowedWithWarning(warning):
				SchemaSkewWarning.hold(warning);
			case PinMismatch(pinned, binary, label):
				return ToolchainPinMismatch(pinned, binary, label);
			case PinInvalid(reason, label):
				return ToolchainPinInvalid(reason, label);
		}
	}
	return null;
}

/** Upstream's `Error()` text of each refusal. */
function schemaSkewRefusalError(refusal:SchemaSkewRefusal):String {
	return switch refusal {
		case DatabaseAhead(database, binary):
			final delta = database - binary;
			'schema version mismatch: database is at v${database}, binary knows up to v${binary} (${delta} ${delta == 1 ? "migration" : "migrations"} ahead)';
		case DatabaseBehind(database, binary):
			'schema version mismatch: database is at v${database}, binary expects v${binary}, and the read-only open cannot migrate it; ' +
			"run any bd write command in that workspace to migrate, or set BD_IGNORE_SCHEMA_SKEW=1 to read anyway (queries touching newer schema may fail)";
		case ForwardCheckFailed(error):
			FORWARD_CHECK_PREFIX + error;
		case BehindCheckFailed(error):
			BEHIND_CHECK_PREFIX + error;
		case RemoteGateStopped(stop):
			remoteGateError(stop);
		case RemoteGateWouldWrite(_):
			"the remote-migrate gate would let upstream write";
		case RemoteGateFailed(error):
			error;
		case DirtyTablesRefusal(tables):
			SchemaSkewRules.formatDirtyTablesError(tables);
		case TeamServerNoSchema(database):
			SchemaSkewRules.formatTeamServerNoSchemaError(database);
		case TeamServerBehind(database, current, required):
			SchemaSkewRules.formatTeamServerBehindError(database, current, required);
		case ToolchainPinMismatch(pinned, binary, _):
			ToolchainSchemaPin.formatPinMismatchMessage(pinned, binary);
		case ToolchainPinInvalid(error, _):
			ToolchainSchemaPin.formatPinInvalidMessage(error);
	};
}

/**
	Returns the exact `cmd/bd/main.go:1400-1404` refusal message when `--force`
	is combined with `--dry-run` or `--inspect`, or `null` when allowed.
**/
function forcedMigratePreviewConflict(hasForce:Bool, dryRun:Bool, inspect:Bool):Null<String> {
	return SchemaSkewRules.forcedMigratePreviewConflict(hasForce, dryRun, inspect);
}

/** Maps an `EmbeddedOpenIntent` to its target-neutral `OpenIntentMode`. */
function openIntentMode(intent:EmbeddedOpenIntent):OpenIntentMode {
	return switch intent {
		case NoEmbeddedOpen: IntentNoEmbedded;
		case StrictReadOnlyOpen: IntentStrictReadOnly;
		case PreviewOpen: IntentPreview;
		case ReadOnlyCommandOpen: IntentReadOnlyCommand;
		case WorkingSetReconcileOpen: IntentWorkingSetReconcile;
		case PlainOpen: IntentPlain;
	};
}

/** Returns the open-time schema, gate, and write-refusal policy for `intent`. */
function openIntentPolicy(intent:EmbeddedOpenIntent):OpenIntentPolicy {
	return SchemaSkewRules.openIntentPolicy(openIntentMode(intent));
}

/**
	Resolves the `EmbeddedOpenIntent` for an invocation using upstream
	`cmd/bd/store_factory.go:72-111` precedence.
**/
function resolveEmbeddedOpenIntent(isServerOrGlobal:Bool, strictReadonly:Bool, isPreview:Bool, isReadOnlyCommand:Bool,
		isWorkingSetReconcile:Bool):EmbeddedOpenIntent {
	return switch SchemaSkewRules.classifyOpenIntent(isServerOrGlobal, strictReadonly, isPreview, isReadOnlyCommand, isWorkingSetReconcile) {
		case IntentNoEmbedded: NoEmbeddedOpen;
		case IntentStrictReadOnly: StrictReadOnlyOpen;
		case IntentPreview: PreviewOpen;
		case IntentReadOnlyCommand: ReadOnlyCommandOpen;
		case IntentWorkingSetReconcile: WorkingSetReconcileOpen;
		case IntentPlain: PlainOpen;
	};
}

/**
	The error after `failed to open database: ` that upstream's pre-run prints
	for a refusal other than a database ahead of the binary.

	Why: upstream's two embedded opens wrap the same check failure
	differently. The plain open (`newStore`, for every command without strict
	read-only mode) runs the forward check in its schema initialization and
	wraps its error in `embeddeddolt: init schema: `. The strict read-only
	open (`openReadOnly`) returns the error as it is.
	What: `strictOpen` is true in strict read-only mode. A database behind the
	binary, and a failed behind check, have no plain-open form: there upstream
	migrates, and this build, which never migrates, refuses with the strict
	open's words.
**/
function schemaSkewOpenError(refusal:SchemaSkewRefusal, strictOpen:Bool):String {
	return switch refusal {
		case ForwardCheckFailed(_) if (!strictOpen):
			'embeddeddolt: init schema: ${schemaSkewRefusalError(refusal)}';
		// Only the plain open runs the gate.
		case RemoteGateFailed(_):
			'embeddeddolt: init schema: ${schemaSkewRefusalError(refusal)}';
		// Plain open wraps MigrateUp's DirtyTablesError through initSchema + migrate.
		case DirtyTablesRefusal(_) if (!strictOpen):
			'embeddeddolt: init schema: embeddeddolt: migrate: ${schemaSkewRefusalError(refusal)}';
		case DatabaseAhead(_, _) | DatabaseBehind(_, _) | ForwardCheckFailed(_) | BehindCheckFailed(_) | RemoteGateStopped(_) | RemoteGateWouldWrite(_) |
			DirtyTablesRefusal(_) | TeamServerNoSchema(_) | TeamServerBehind(_, _, _) | ToolchainPinMismatch(_, _, _) | ToolchainPinInvalid(_, _):
			schemaSkewRefusalError(refusal);
	};
}

/** Upstream `SchemaSkewError.UserMessage`, which the pre-run prints on stderr for a database ahead of the binary. */
function schemaSkewUserMessage(databaseVersion:Int, binaryVersion:Int):String {
	return schemaSkewRefusalError(DatabaseAhead(databaseVersion, binaryVersion))
		+ "\n"
		+ "\n"
		+ "  Your bd binary is stale. Queries for dropped or renamed columns will fail\n"
		+ "  with cryptic SQL errors (e.g. \"column X could not be found in any table in scope\").\n"
		+ "\n"
		+ "  Rebuild from main:\n"
		+ "    CGO_ENABLED=0 go build -tags gms_pure_go ./cmd/bd\n"
		+ "\n"
		+ "  Or install the latest release:\n"
		+ "    CGO_ENABLED=0 go install -tags gms_pure_go github.com/steveyegge/beads/cmd/bd@latest\n"
		+ "\n"
		+ "  To proceed despite the risk (some read commands may still work):\n"
		+ "    BD_IGNORE_SCHEMA_SKEW=1 bd <command>\n"
		+ "    bd --ignore-schema-skew <command>\n";
}

/**
	Whether upstream's escape hatch is on: `BD_IGNORE_SCHEMA_SKEW` is exactly
	`1`. The `--ignore-schema-skew` flag sets it, as upstream's pre-run does.
**/
function ignoresSchemaSkew():Bool {
	return Sys.getEnv("BD_IGNORE_SCHEMA_SKEW") == "1";
}

/**
	Upstream `schema.CheckForwardDrift` over one read of `schema_migrations`:
	a missing table, missing row, missing database, or version `<= BINARY_SCHEMA_VERSION`
	passes; version `> BINARY_SCHEMA_VERSION` refuses with `DatabaseAhead` unless
	`BD_IGNORE_SCHEMA_SKEW=1` (in which case it holds the warning and passes).
**/
function checkForwardDriftCursor(cursor:SchemaCursorRead):Null<SchemaSkewRefusal> {
	final forwardVersion = switch cursor {
		case CursorVersion(version): version;
		case CursorTableMissing(_) | CursorNoRow: 0;
		case CursorReadFailed(error): return ForwardCheckFailed('reading schema_migrations version: ${error}');
		case CursorDatabaseMissing: return null;
	};
	if (forwardVersion != 0 && forwardVersion > BINARY_SCHEMA_VERSION) {
		if (!ignoresSchemaSkew())
			return DatabaseAhead(forwardVersion, BINARY_SCHEMA_VERSION);
		SchemaSkewWarning.hold(SchemaSkewRules.formatForwardDriftEscapeWarning(forwardVersion, BINARY_SCHEMA_VERSION));
	}
	return null;
}

/**
	Upstream `checkSchemaSkew` and `CheckBehindDrift` over one read of the
	schema_migrations cursor, as upstream's `openReadOnly` runs them, one after
	the other.

	Why: upstream reads the cursor twice with the same query. The two reads see
	the same database, so one read gives both answers. The forward check takes
	a missing table or no row as version 0 and passes; the behind check fails
	with that read error.
	What: null when the command may go on; with the escape hatch on, a drift
	only gives upstream's warning (`SchemaSkewWarning`). Otherwise the refusal.
**/
function checkSchemaCursor(cursor:SchemaCursorRead):Null<SchemaSkewRefusal> {
	final forwardRefusal = checkForwardDriftCursor(cursor);
	if (forwardRefusal != null)
		return forwardRefusal;
	final behindVersion = switch cursor {
		case CursorVersion(version): version;
		case CursorNoRow: return BehindCheckFailed("sql: no rows in result set");
		case CursorTableMissing(error) | CursorReadFailed(error): return BehindCheckFailed(error);
		case CursorDatabaseMissing: return null;
	};
	if (behindVersion >= BINARY_SCHEMA_VERSION)
		return null;
	if (!ignoresSchemaSkew())
		return DatabaseBehind(behindVersion, BINARY_SCHEMA_VERSION);
	SchemaSkewWarning.hold(SchemaSkewRules.formatBehindDriftEscapeWarning(behindVersion, BINARY_SCHEMA_VERSION));
	return null;
}

/**
	Evaluates `cursor` under `intent`: `StrictReadOnlyOpen` checks both forward
	and behind drift, `PreviewOpen` and writable intents check forward drift
	only (so `--dry-run`/`--inspect` permit behind cursors without mutating),
	and `NoEmbeddedOpen` performs no embedded check.
**/
function checkSchemaCursorForIntent(cursor:SchemaCursorRead, intent:EmbeddedOpenIntent):Null<SchemaSkewRefusal> {
	final policy = openIntentPolicy(intent);
	if (!policy.checksForwardDrift && !policy.checksBehindDrift)
		return null;
	if (policy.checksBehindDrift)
		return checkSchemaCursor(cursor);
	return checkForwardDriftCursor(cursor);
}

/**
	Evaluates `cursor` under upstream `uow.checkTeamServerSchema`
	(`internal/storage/uow/team_server_schema.go:13-35`):
	- `current == 0` (including missing table or no row) -> `TeamServerNoSchema(database)`;
	- `current < BINARY_SCHEMA_VERSION` -> `TeamServerBehind(database, current, BINARY_SCHEMA_VERSION)`
	  with NO `BD_IGNORE_SCHEMA_SKEW=1` escape hatch;
	- `current > BINARY_SCHEMA_VERSION` -> `DatabaseAhead` (honors `BD_IGNORE_SCHEMA_SKEW=1`);
	- `current == BINARY_SCHEMA_VERSION` -> `null`.
**/
function checkTeamServerCursor(cursor:SchemaCursorRead, database:String):Null<SchemaSkewRefusal> {
	final current = switch cursor {
		case CursorVersion(version): version;
		case CursorTableMissing(_) | CursorNoRow: 0;
		case CursorReadFailed(error): return ForwardCheckFailed('reading schema_migrations version: ${error}');
		case CursorDatabaseMissing: return null;
	};
	if (current == 0)
		return TeamServerNoSchema(database);
	if (current > BINARY_SCHEMA_VERSION)
		return checkForwardDriftCursor(CursorVersion(current));
	if (current < BINARY_SCHEMA_VERSION)
		return TeamServerBehind(database, current, BINARY_SCHEMA_VERSION);
	return null;
}

/** One read of `SELECT COALESCE(MAX(version), 0) FROM schema_migrations`. */
enum SchemaCursorRead {
	CursorVersion(version:Int);

	/** The query returned no row; Go's `database/sql` reports `sql.ErrNoRows` for it. */
	CursorNoRow;

	/** The table does not exist (upstream `dberrors.IsTableNotExist`). `error` is the driver's text. */
	CursorTableMissing(error:String);

	CursorReadFailed(error:String);

	/**
		The session's database does not exist. Upstream's open fails at its
		``USE `db` `` before the check, so there is no check to make; the
		command's own first query reports the missing database.
	**/
	CursorDatabaseMissing;
}

/**
	The same refusal that the native read-only facade reports in upstream's own
	error text, or null for any other message.

	Why: the facade opens the store with upstream `OpenReadOnly`, which runs
	the same check and returns only the error text here. The pre-run would stop
	the command at that error, so this build must stop it the same way.
	What: the facade returns upstream's errors unwrapped, so a refusal is the
	whole message. A message is a drift only when this module prints it again
	exactly from the versions that it names.
**/
function facadeSchemaRefusal(message:String):Null<SchemaSkewRefusal> {
	if (StringTools.startsWith(message, FORWARD_CHECK_PREFIX))
		return ForwardCheckFailed(message.substr(FORWARD_CHECK_PREFIX.length));
	if (StringTools.startsWith(message, BEHIND_CHECK_PREFIX))
		return BehindCheckFailed(message.substr(BEHIND_CHECK_PREFIX.length));
	final prefix = "schema version mismatch: database is at v";
	if (!StringTools.startsWith(message, prefix))
		return null;
	final database = leadingVersion(message, prefix.length);
	if (database == null)
		return null;
	for (marker in [", binary knows up to v", ", binary expects v"]) {
		final at = message.indexOf(marker);
		if (at < 0)
			continue;
		final binary = leadingVersion(message, at + marker.length);
		if (binary == null)
			return null;
		for (refusal in [DatabaseAhead(database, binary), DatabaseBehind(database, binary)])
			if (schemaSkewRefusalError(refusal) == message)
				return refusal;
		return null;
	}
	return null;
}

/** The integer that Go's `%d` printed at `start`, or null; the caller compares the whole message again. */
private function leadingVersion(text:String, start:Int):Null<Int> {
	var end = start < text.length && text.charAt(start) == "-" ? start + 1 : start;
	final digits = end;
	while (end < text.length && text.charCodeAt(end) >= "0".code && text.charCodeAt(end) <= "9".code)
		end++;
	if (end == digits || end - digits > 9)
		return null;
	return Std.parseInt(text.substring(start, end));
}

/**
	Whether this process has already checked the schema of the workspace at
	`beadsDir`.

	Why: upstream checks once, when the pre-run opens the command's store, and
	its later connections do not check again. Each read here opens its own
	session, so the first one checks, and the rest skip the check: they cost no
	query, and the escape hatch warns once. A refusal is not recorded: it stops
	the command, and `where`, which goes on without the stored prefix, reads no
	more.
**/
@:goNative
final class SchemaSkewChecks {
	static final checked = new Map<String, Bool>();
	static final gates = new Map<String, RemoteGateOutcome>();

	/** Whether `beadsDir` has already passed its schema check in this process. */
	public static function isChecked(beadsDir:String):Bool {
		return checked.exists(beadsDir);
	}

	/** Records a check of `beadsDir` that let the command go on. */
	public static function markChecked(beadsDir:String):Void {
		checked.set(beadsDir, true);
	}

	/** Clears cached check and gate records for `beadsDir` (e.g. after in-process schema migration). */
	public static function clear(beadsDir:String):Void {
		checked.remove(beadsDir);
		gates.remove(beadsDir);
	}

	/** Clears all cached check and gate records for this process (for isolated tests). */
	public static function reset():Void {
		checked.clear();
		gates.clear();
	}

	/** Records the remote-migrate gate outcome of the check of `beadsDir`. */
	public static function recordGate(beadsDir:String, outcome:RemoteGateOutcome):Void {
		gates.set(beadsDir, outcome);
	}

	/** The gate outcome that a check of `beadsDir` recorded, or null when no check ran the gate. */
	public static function recordedGate(beadsDir:String):Null<RemoteGateOutcome> {
		return gates.get(beadsDir);
	}
}

/**
	Upstream's escape-hatch warning from the embedded schema check, held until
	the command writes its next output.

	Why: upstream warns once, at the store open of the pre-run. Here the first
	embedded read checks, and the native facade, which opens the store with
	upstream `OpenReadOnly`, warns again by itself. `show` reads through both.
	What: the check holds the warning; the next output of the command writes it
	first (`SchemaSkewWarningOutput`), unless a facade store open printed the
	same warning in the meantime.
**/
@:goNative
final class SchemaSkewWarning {
	static var held:Null<String> = null;
	static var gateHeld:Null<String> = null;
	static var gateWarned = false;

	public static function hold(warning:String):Void {
		held = warning;
	}

	/**
		Holds the warning of upstream's remote-migrate gate for a read-only
		command, once per process: upstream prints it once, at its store open.
		The native facade never prints it, so `drop` keeps it.
	**/
	public static function holdGateWarning(warning:String):Void {
		if (gateWarned)
			return;
		gateWarned = true;
		gateHeld = warning;
	}

	/** The native facade's store open printed the same warning itself. */
	public static function drop():Void {
		held = null;
	}

	/** The held warnings, which the caller now writes, or null. */
	public static function take():Null<String> {
		final gate = gateHeld;
		final warning = held;
		gateHeld = null;
		held = null;
		return gate == null ? warning : warning == null ? gate : gate + warning;
	}
}
