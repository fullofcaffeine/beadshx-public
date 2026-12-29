package beadshx.store;

/**
	Target-neutral classification of how an embedded store opens
	(`cmd/bd/store_factory.go`, `internal/storage/embeddeddolt/store.go`).
**/
enum OpenIntentMode {
	/** SQL server, proxied server, or `--global`: no embedded store open. */
	IntentNoEmbedded;

	/** Strict `--readonly` / `readonly: true` (`embeddeddolt.OpenReadOnly`). */
	IntentStrictReadOnly;

	/** Preview flag `--dry-run` or `--inspect` (`embeddeddolt.OpenForPreviewCommand`). */
	IntentPreview;

	/** Classified read-only command (`embeddeddolt.OpenForReadOnlyCommand`). */
	IntentReadOnlyCommand;

	/** Working-set reconcile command `bd dolt commit` / `bd vc commit` (`embeddeddolt.OpenForWorkingSetReconcile`). */
	IntentWorkingSetReconcile;

	/** Ordinary read/write command (`embeddeddolt.Open`). */
	IntentPlain;
}

/**
	Open-time schema, remote-gate, dirty-table, and write-refusal policy for an
	`OpenIntentMode` (`internal/storage/embeddeddolt/store.go:67-88,139-208,309-456`).
**/
typedef OpenIntentPolicy = {
	/** Whether this intent opens an embedded Dolt store. */
	final opensEmbedded:Bool;

	/** Whether writes are refused at open (`ErrReadOnly`, no `CREATE DATABASE` or `initSchema`). */
	final readOnlyStore:Bool;

	/** Whether `CheckForwardDrift` (`db > latest`) runs at open. */
	final checksForwardDrift:Bool;

	/** Whether strict `CheckBehindDrift` (`db < latest` refuses open) runs at open. */
	final checksBehindDrift:Bool;

	/** Whether the `#4259` remote-migrate gate runs before migrations. */
	final runsRemoteGate:Bool;

	/** Whether `MigrateUp` runs when the database is behind the binary. */
	final runsMigrateUp:Bool;

	/** Whether a `RemoteMigrateGateError` warns and continues instead of failing open. */
	final lenientOnRemoteGate:Bool;

	/** Whether a `DirtyTablesError` warns and continues instead of failing open. */
	final lenientOnDirtyTables:Bool;

	/** Whether open-time schema errors wrap with `embeddeddolt: init schema: `. */
	final wrapsInitSchemaPrefix:Bool;
}

/** How an open intent handles a `DirtyTablesError` (`embeddeddolt/store.go:426-453`). */
enum DirtyTablesAction {
	/** Fail the store open with the exact `DirtyTablesError` message. */
	DirtyTablesRefuse(errorMessage:String);

	/** Emit the intent-specific warning to stderr and continue without migrating. */
	DirtyTablesWarnAndContinue(warningText:String);
}

/** How an open intent handles a `RemoteMigrateGateError` (`embeddeddolt/store.go:388-422`). */
enum RemoteGateStopAction {
	/** Fail the store open with the full remote-migrate gate error. */
	RemoteGateRefuse;

	/** Emit the intent-specific warning to stderr and continue without migrating. */
	RemoteGateWarnAndContinue(warningText:String);
}

/**
	Pure, target-neutral rules and exact diagnostic formatters for Wave 6 schema
	skew guards, open-intent policies, dirty-table refusals, remote-gate warnings,
	`--force` preview conflicts, and team-server schema enforcement.

	Why: zero `go.*` and zero `sys.*` imports so every policy matrix and error
	contract can be verified directly under Haxe `--interp` and shared cleanly
	across targets.
**/
final class SchemaSkewRules {
	/** Pinned Beads v1.2.1 main-lane schema version (`0065_widen_wisp_comments_text`). */
	public static inline final LATEST_SCHEMA_VERSION = 65;

	static inline final SHARED_REMOTE_GATE_GUIDANCE = "  This is a\n"
		+ "  coordination decision, not an auto-fix - do NOT run a migration unless\n"
		+ "  you are the single designated migrator (only ONE clone may migrate a\n"
		+ "  shared remote, else the schema forks; #4259):\n"
		+ "    • designated migrator (only ONE machine): bd migrate --force && bd dolt push\n"
		+ "    • every other clone (another already migrated): bd bootstrap\n"
		+ "    • several machines: only ONE migrates; sync each other clone and run\n"
		+ "      bd dolt pull after the migrator pushes, before upgrading it\n";

	/**
		Returns the exact open-time policy for `mode`, matching upstream
		`embeddeddolt.Open`, `OpenReadOnly`, `OpenForPreviewCommand`,
		`OpenForReadOnlyCommand`, and `OpenForWorkingSetReconcile`.
	**/
	public static function openIntentPolicy(mode:OpenIntentMode):OpenIntentPolicy {
		return switch mode {
			case IntentNoEmbedded:
				{
					opensEmbedded: false,
					readOnlyStore: false,
					checksForwardDrift: false,
					checksBehindDrift: false,
					runsRemoteGate: false,
					runsMigrateUp: false,
					lenientOnRemoteGate: false,
					lenientOnDirtyTables: false,
					wrapsInitSchemaPrefix: false
				};
			case IntentStrictReadOnly:
				{
					opensEmbedded: true,
					readOnlyStore: true,
					checksForwardDrift: true,
					checksBehindDrift: true,
					runsRemoteGate: false,
					runsMigrateUp: false,
					lenientOnRemoteGate: false,
					lenientOnDirtyTables: false,
					wrapsInitSchemaPrefix: false
				};
			case IntentPreview:
				{
					opensEmbedded: true,
					readOnlyStore: true,
					checksForwardDrift: true,
					checksBehindDrift: false,
					runsRemoteGate: false,
					runsMigrateUp: false,
					lenientOnRemoteGate: false,
					lenientOnDirtyTables: false,
					wrapsInitSchemaPrefix: false
				};
			case IntentReadOnlyCommand:
				{
					opensEmbedded: true,
					readOnlyStore: false,
					checksForwardDrift: true,
					checksBehindDrift: false,
					runsRemoteGate: true,
					runsMigrateUp: true,
					lenientOnRemoteGate: true,
					lenientOnDirtyTables: true,
					wrapsInitSchemaPrefix: true
				};
			case IntentWorkingSetReconcile:
				{
					opensEmbedded: true,
					readOnlyStore: false,
					checksForwardDrift: true,
					checksBehindDrift: false,
					runsRemoteGate: true,
					runsMigrateUp: true,
					lenientOnRemoteGate: true,
					lenientOnDirtyTables: true,
					wrapsInitSchemaPrefix: true
				};
			case IntentPlain:
				{
					opensEmbedded: true,
					readOnlyStore: false,
					checksForwardDrift: true,
					checksBehindDrift: false,
					runsRemoteGate: true,
					runsMigrateUp: true,
					lenientOnRemoteGate: false,
					lenientOnDirtyTables: false,
					wrapsInitSchemaPrefix: true
				};
		};
	}

	/**
		Classifies a command invocation into its upstream embedded open mode
		following the exact precedence of `cmd/bd/store_factory.go:72-111`:
		server/global -> preview (`--dry-run`/`--inspect`) -> strict readonly ->
		classified read-only command -> working-set reconcile (`dolt commit` /
		`vc commit`) -> plain open.
	**/
	public static function classifyOpenIntent(isServerOrGlobal:Bool, strictReadonly:Bool, isPreview:Bool, isReadOnlyCommand:Bool,
			isWorkingSetReconcile:Bool):OpenIntentMode {
		if (isServerOrGlobal)
			return IntentNoEmbedded;
		if (isPreview)
			return IntentPreview;
		if (strictReadonly)
			return IntentStrictReadOnly;
		if (isReadOnlyCommand)
			return IntentReadOnlyCommand;
		if (isWorkingSetReconcile)
			return IntentWorkingSetReconcile;
		return IntentPlain;
	}

	/**
		Formats upstream `(*schema.DirtyTablesError).Error()`
		(`internal/storage/schema/dirty_tables_error.go:25-27`).
	**/
	public static function formatDirtyTablesError(tables:Array<String>):String {
		return 'pending schema migrations alter pre-existing dirty tables: ${tables.join(", ")}; '
			+ "run 'bd dolt commit' to commit the working set at the current schema, then re-run the migration (gastownhall/beads#4566)";
	}

	/**
		Formats the lenient stderr warning printed for `ReadOnlyCommandOpen` when
		pending migrations touch dirty tables (`internal/storage/embeddeddolt/store.go:444-448`).
	**/
	public static function formatDirtyTablesReadOnlyWarning(tables:Array<String>):String {
		return 'Warning: ${formatDirtyTablesError(tables)}\n'
			+ "  Continuing without migrating. Run 'bd dolt commit' to commit the\n"
			+ "  working set at the current schema, then re-run 'bd migrate'.\n";
	}

	/**
		Formats the lenient stderr warning printed for `WorkingSetReconcileOpen`
		when pending migrations touch dirty tables (`internal/storage/embeddeddolt/store.go:438-442`).
	**/
	public static function formatDirtyTablesWorkingSetReconcileWarning(tables:Array<String>):String {
		return 'Warning: ${formatDirtyTablesError(tables)}\n'
			+ "  Committing the working set at the current schema; when it completes,\n"
			+ "  re-run 'bd migrate'.\n";
	}

	/**
		Decides whether `mode` fails closed or warns and continues on a
		`DirtyTablesError` (`internal/storage/embeddeddolt/store.go:427-452`).
	**/
	public static function resolveDirtyTablesAction(mode:OpenIntentMode, tables:Array<String>):DirtyTablesAction {
		return switch mode {
			case IntentReadOnlyCommand:
				DirtyTablesWarnAndContinue(formatDirtyTablesReadOnlyWarning(tables));
			case IntentWorkingSetReconcile:
				DirtyTablesWarnAndContinue(formatDirtyTablesWorkingSetReconcileWarning(tables));
			case IntentNoEmbedded | IntentStrictReadOnly | IntentPreview | IntentPlain:
				DirtyTablesRefuse(formatDirtyTablesError(tables));
		};
	}

	/**
		Formats the lenient stderr warning printed for `ReadOnlyCommandOpen` at a
		remote-migrate gate stop (`internal/storage/embeddeddolt/store.go:413-417`).
	**/
	public static function formatRemoteGateReadOnlyWarning(gateErrorText:String, currentVersion:Int):String {
		return 'Warning: ${gateErrorText}\n'
			+ '  Read-only command: continuing on schema v${currentVersion} without migrating.\n'
			+ "  Writes are blocked until the schema is reconciled."
			+ SHARED_REMOTE_GATE_GUIDANCE;
	}

	/**
		Formats the lenient stderr warning printed for `WorkingSetReconcileOpen`
		at a remote-migrate gate stop (`internal/storage/embeddeddolt/store.go:405-411`).
	**/
	public static function formatRemoteGateWorkingSetReconcileWarning(gateErrorText:String, currentVersion:Int):String {
		return 'Warning: ${gateErrorText}\n'
			+ '  Working-set reconcile command: continuing on schema v${currentVersion} without\n'
			+ "  migrating; the commit applies to the working set at the current\n"
			+ "  schema."
			+ SHARED_REMOTE_GATE_GUIDANCE;
	}

	/**
		Decides whether `mode` fails closed or warns and continues at a
		`RemoteMigrateGateError` stop (`internal/storage/embeddeddolt/store.go:388-421`).
	**/
	public static function resolveRemoteGateStopAction(mode:OpenIntentMode, gateErrorText:String, currentVersion:Int):RemoteGateStopAction {
		return switch mode {
			case IntentReadOnlyCommand:
				RemoteGateWarnAndContinue(formatRemoteGateReadOnlyWarning(gateErrorText, currentVersion));
			case IntentWorkingSetReconcile:
				RemoteGateWarnAndContinue(formatRemoteGateWorkingSetReconcileWarning(gateErrorText, currentVersion));
			case IntentNoEmbedded | IntentStrictReadOnly | IntentPreview | IntentPlain:
				RemoteGateRefuse;
		};
	}

	/**
		Formats the stderr warning emitted when programmatic `--force` unlocks the
		remote-migrate gate (`internal/storage/schema/remote_migrate_gate.go:439-441`).
	**/
	public static function formatForceAllowRemoteMigrateWarning(pending:Int):String {
		return
			'Warning: applying ${pending} pending schema migration(s) to a remote-backed database (bd migrate --force); only one clone should migrate, then `bd dolt push`\n';
	}

	/**
		Formats the stderr warning emitted when `BD_ALLOW_REMOTE_MIGRATE` unlocks
		the remote-migrate gate (`internal/storage/schema/remote_migrate_gate.go:454-456`).
	**/
	public static function formatEnvAllowRemoteMigrateWarning(pending:Int, envValue:String):String {
		return
			'Warning: applying ${pending} pending schema migration(s) to a remote-backed database (BD_ALLOW_REMOTE_MIGRATE=${envValue}); only one clone should migrate, then `bd dolt push`\n';
	}

	/**
		Formats upstream `uow.checkTeamServerSchema` when `current == 0`
		(`internal/storage/uow/team_server_schema.go:20-23`).
	**/
	public static function formatTeamServerNoSchemaError(database:String):String {
		return
			'uow: database ${goQuote(database)} has no beads schema — the schema is managed by beads-team-server; ask your operator to run \'bts init\' first';
	}

	/**
		Formats upstream `uow.checkTeamServerSchema` when `0 < current < required`
		(`internal/storage/uow/team_server_schema.go:26-32`). Never bypassed by
		`BD_IGNORE_SCHEMA_SKEW=1`.
	**/
	public static function formatTeamServerBehindError(database:String, current:Int, required:Int):String {
		return 'uow: database ${goQuote(database)} is at schema v${current}, this bd expects v${required}; '
			+ 'the schema is managed by beads-team-server — ask your operator to run \'bts migrate\', or use a bd built against schema v${current}';
	}

	/**
		Formats upstream `uow.checkTeamServerSchema` when reading `schema_migrations`
		fails (`internal/storage/uow/team_server_schema.go:15-17`).
	**/
	public static function formatTeamServerCheckFailedError(error:String):String {
		return 'uow: team-server schema check: ${error}';
	}

	/**
		Returns the exact `cmd/bd/main.go:1400-1404` `HandleError` message body
		when `--force` is combined with `--dry-run` or `--inspect`, or `null` when
		there is no conflict. When both preview flags are set, `--dry-run` takes
		precedence, matching `forcedMigratePreviewFlag` (`cmd/bd/main.go:327-334`).
		Callers pass a non-null result to `handleError(UsageFlagConflict, CauseMessage(msg))`,
		which prints `Error: <msg>\n` on stderr with exit code 1.
	**/
	public static function forcedMigratePreviewConflict(hasForce:Bool, dryRun:Bool, inspect:Bool):Null<String> {
		if (!hasForce)
			return null;
		var flagName:Null<String> = null;
		if (dryRun)
			flagName = "dry-run";
		else if (inspect)
			flagName = "inspect";
		if (flagName == null)
			return null;
		return '--force cannot be combined with --${flagName}: opening the store with the gate overridden applies pending migrations before the preview runs';
	}

	/**
		Returns the full rendered stderr error line (`Error: ...\n`) for a
		`--force` + preview flag conflict, or `null` when there is no conflict.
	**/
	public static function formatForcedMigratePreviewStderr(hasForce:Bool, dryRun:Bool, inspect:Bool):Null<String> {
		final body = forcedMigratePreviewConflict(hasForce, dryRun, inspect);
		if (body == null)
			return null;
		return 'Error: ${body}\n';
	}

	/**
		Formats upstream's forward-drift escape-hatch warning printed on stderr
		when `BD_IGNORE_SCHEMA_SKEW=1` (`internal/storage/schema/schema.go:147-149`).
	**/
	public static function formatForwardDriftEscapeWarning(databaseVersion:Int, binaryVersion:Int):String {
		return 'Warning: schema skew ignored — database (v${databaseVersion}) is ahead of binary (v${binaryVersion}); some queries may fail\n';
	}

	/**
		Formats upstream's behind-drift escape-hatch warning printed on stderr
		when `BD_IGNORE_SCHEMA_SKEW=1` (`internal/storage/schema/schema.go:204-206`).
	**/
	public static function formatBehindDriftEscapeWarning(databaseVersion:Int, binaryVersion:Int):String {
		return
			'Warning: schema skew ignored — database (v${databaseVersion}) is behind binary (v${binaryVersion}) and was opened read-only; some queries may fail\n';
	}

	/**
		Target-neutral Go `%q` double-quoted string formatter matching
		`strconv.Quote` for database names and ASCII/printable strings.
	**/
	public static function goQuote(value:String):String {
		final out = new StringBuf();
		out.addChar('"'.code);
		for (index in 0...value.length) {
			final code = value.charCodeAt(index);
			switch code {
				case '"'.code:
					out.add('\\"');
				case '\\'.code:
					out.add('\\\\');
				case '\n'.code:
					out.add('\\n');
				case '\r'.code:
					out.add('\\r');
				case '\t'.code:
					out.add('\\t');
				case _ if (code < 0x20 || code == 0x7f):
					final digits = "0123456789abcdef";
					out.add('\\x');
					out.addChar(digits.charCodeAt((code >> 4) & 0xF));
					out.addChar(digits.charCodeAt(code & 0xF));
				case _:
					out.add(value.charAt(index));
			}
		}
		out.addChar('"'.code);
		return out.toString();
	}
}
