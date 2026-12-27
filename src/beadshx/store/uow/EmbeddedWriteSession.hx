package beadshx.store.uow;

import beadshx.nativeextern.backoff.BackoffPkg;
import beadshx.nativeextern.backoff.ExponentialBackOff;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.doltdriver.Config;
import beadshx.nativeextern.doltdriver.DoltDriverPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedDatabaseName.resolveEmbeddedDatabaseName;
import beadshx.store.EmbeddedSession;
import beadshx.store.InvalidDatabaseName;
import beadshx.store.InvalidDatabaseName.InvalidDatabaseNameStep;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.checkToolchainPinBeforeOpen;
import beadshx.store.uow.SqlUnitOfWorkRunner.AttemptOpenResult;
import beadshx.store.uow.SqlUnitOfWorkRunner.UnitOfWorkRunOptions;
import beadshx.store.uow.SqlWriteBoundary.WriteDB;
import beadshx.store.uow.SqlWriteBoundary.WriteSqlPkg;
import beadshx.store.uow.UnitOfWorkTypes.RetryPolicy;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailure;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkRetry;
import haxe.io.Path;

/** Configuration for opening an embedded Dolt write session. */
typedef EmbeddedWriteConfig = {
	final beadsDir:String;
	final selectedDatabase:String;
	final ?branch:String;
	final ?readOnly:Bool;
	final ?closed:Bool;
	final ?context:Context;
	final ?skipSchemaCheck:Bool;
	final ?captureHeadRevisionOnNoOp:Bool;
	final ?retryPolicy:RetryPolicy;
	final ?commitAuthor:String;
}

/**
	CGO-backed embedded Dolt write session over `SqlUnitOfWorkRunner`.

	Why: ports upstream `embeddeddolt.OpenSQL` (identity, exponential backoff,
	ping, identifier check, `USE <db>`, optional `SET @@<db>_head_ref = '<branch>'`,
	and cleanup filtering spurious `context.Canceled`) together with the schema
	skew guard (`ADR 0009` steps 2–3) before any write runs.

	What: opens a fresh embedded Dolt handle per transaction attempt and delegates
	transaction lifecycle, rollback, panic containment, selective `DOLT_ADD`/
	`DOLT_COMMIT`, and indeterminate-commit classification to `SqlUnitOfWorkRunner`.
**/
@:goBuildConstraint("cgo")
@:goNative
final class EmbeddedWriteSession {
	static inline final COMMIT_NAME = "beads";
	static inline final COMMIT_EMAIL = "beads@local";
	static inline final MAX_CONNECTIONS = 2;

	/**
		Runs `body` inside an embedded Dolt write transaction, honoring schema
		skew checks, read-only / closed guards, selective Dolt commit, and
		bounded pre-commit retries.
	**/
	public static function run<T>(config:EmbeddedWriteConfig, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>, ?validate:() -> Null<String>):UnitOfWorkResult<T> {
		final context = config.context != null ? config.context : ContextPkg.background();
		final readOnly = config.readOnly == true;
		final closed = config.closed == true;

		if (closed)
			return UoWFailed(new UnitOfWorkFailure(StoreClosed, SqlUnitOfWorkRunner.ERR_CLOSED, false));
		if (readOnly)
			return UoWFailed(new UnitOfWorkFailure(ReadOnly, SqlUnitOfWorkRunner.ERR_READ_ONLY, false));
		final ctxErr = context.errNative();
		if (ctxErr != null)
			return UoWFailed(new UnitOfWorkFailure(Cancelled, ctxErr.text(), false));
		if (validate != null) {
			final validationError = validate();
			if (validationError != null)
				return UoWFailed(new UnitOfWorkFailure(ValidationFailed, validationError, false));
		}

		// Enforce .beads-toolchain schema= pin BEFORE opening or auto-migrating embeddeddolt (BHX-M12-11).
		final pinRefusal = checkToolchainPinBeforeOpen(config.beadsDir);
		if (pinRefusal != null)
			throw new SchemaSkewAbort(pinRefusal);

		// Enforce schema skew & remote-migrate gate before opening a writable handle (ADR 0009 step 3).
		if (config.skipSchemaCheck != true && !SchemaSkewChecks.isChecked(config.beadsDir)) {
			EmbeddedSession.openForCommand(config.beadsDir, config.selectedDatabase);
		}
		// Release any command-scoped cached read-only session before opening a writable Dolt handle.
		EmbeddedSession.closeCached();

		final policy = config.retryPolicy != null ? config.retryPolicy : UnitOfWorkRetry.NO_RETRY_POLICY;
		final runOptions:UnitOfWorkRunOptions = {
			context: context,
			readOnly: false,
			closed: false,
			validate: null,
			captureHeadRevisionOnNoOp: config.captureHeadRevisionOnNoOp,
			commitAuthor: config.commitAuthor
		};

		return SqlUnitOfWorkRunner.runWithRetry(policy, () -> openWriteDatabase(config, context), runOptions, body, delayMs -> Sys.sleep(delayMs / 1000.0));
	}

	/**
		Port of upstream `EmbeddedDoltStore.Commit` (`internal/storage/embeddeddolt/version_control.go:113-154`):
		stages and commits any remaining working-set changes via `CALL DOLT_COMMIT('-Am', ?)`,
		tolerating Dolt's "nothing to commit" response as a clean no-op.
	**/
	public static function commitPending(config:EmbeddedWriteConfig, message:String):UnitOfWorkResult<Bool> {
		return run(config, tx -> {
			final res = tx.execNative("CALL DOLT_COMMIT('-Am', ?)", message);
			if (res.error != null) {
				final text = res.error.text();
				if (UnitOfWorkRetry.isNothingToCommitError(text))
					return TxCommit(false, "");
				return TxAbort(CommitIndeterminate(DoltVersionCommit), 'dolt commit: $text');
			}
			return TxCommit(true, "");
		});
	}

	/**
		Port of upstream `embeddeddolt.OpenSQL` (`internal/storage/embeddeddolt/open.go`):
		opens connector with backoff, pings, validates database identifier, runs
		`USE <db>`, and optionally sets `@@<db>_head_ref`.
	**/
	@:allow(beadshx.store.uow)
	static function openWriteDatabase(config:EmbeddedWriteConfig, context:Context):AttemptOpenResult {
		final driverConfig = new Config();
		driverConfig.directory = Path.join([config.beadsDir, "embeddeddolt"]);
		driverConfig.database = resolveEmbeddedDatabaseName(config.beadsDir, config.selectedDatabase);
		driverConfig.commitName = COMMIT_NAME;
		driverConfig.commitEmail = COMMIT_EMAIL;
		driverConfig.multiStatements = true;
		driverConfig.backOff = openRetryPolicy();

		final created = DoltDriverPkg.newConnector(driverConfig);
		if (created.value2 != null) {
			final msg = 'embeddeddolt: open db: ${created.value2.toString()}';
			return AttemptOpenFailed(new UnitOfWorkFailure(StorageError, msg, UnitOfWorkRetry.isRetryableErrorText(msg)));
		}

		final connector = created.value1;
		final database = WriteSqlPkg.openWriteDoltDB(connector);
		final noLimit = constantDuration("0s");
		database.setMaxOpenConns(MAX_CONNECTIONS);
		database.setMaxIdleConns(MAX_CONNECTIONS);
		database.setConnMaxIdleTime(noLimit);
		database.setConnMaxLifetime(noLimit);

		final closeAll = () -> {
			final failures = new Array<String>();
			final dbErr = database.closeNative();
			if (dbErr != null && !Errors.matches(dbErr, ContextPkg.canceled))
				failures.push(dbErr.text());
			final connErr = connector.closeNative();
			if (connErr != null && !Errors.matches(connErr, ContextPkg.canceled))
				failures.push(connErr.text());
			return failures;
		};

		final pingErr = database.pingNativeContext(context);
		if (pingErr != null) {
			final cleanup = closeAll();
			final msg = 'embeddeddolt: open db: ${pingErr.text()}';
			final cancelled = Errors.matches(pingErr, ContextPkg.canceled)
				|| Errors.matches(pingErr, ContextPkg.deadlineExceeded)
				|| context.errNative() != null;
			return AttemptOpenFailed(new UnitOfWorkFailure(cancelled ? Cancelled : StorageError, msg, !cancelled
				&& UnitOfWorkRetry.isRetryableErrorText(msg),
				cleanup));
		}

		final trimmedDatabase = goTrimSpace(driverConfig.database);
		if (trimmedDatabase != "") {
			if (!isEmbeddedDatabaseIdentifier(trimmedDatabase)) {
				final cleanup = closeAll();
				return AttemptOpenFailed(new UnitOfWorkFailure(ValidationFailed, InvalidDatabaseName.error(driverConfig.database, OpenSqlName), false,
					cleanup));
			}
			final used = database.execNativeContext(context, 'USE `$trimmedDatabase`');
			if (used.error != null) {
				final cleanup = closeAll();
				final msg = 'embeddeddolt: open db: ${used.error.text()}';
				return AttemptOpenFailed(new UnitOfWorkFailure(StorageError, msg, UnitOfWorkRetry.isRetryableErrorText(msg), cleanup));
			}
			final branch = config.branch != null ? goTrimSpace(config.branch) : "";
			if (branch != "") {
				final literal = "'" + StringTools.replace(branch, "'", "''") + "'";
				final setHead = database.execNativeContext(context, 'SET @@${trimmedDatabase}_head_ref = $literal');
				if (setHead.error != null) {
					final cleanup = closeAll();
					final msg = 'embeddeddolt: open db: ${setHead.error.text()}';
					return AttemptOpenFailed(new UnitOfWorkFailure(StorageError, msg, UnitOfWorkRetry.isRetryableErrorText(msg), cleanup));
				}
			}
		}

		return AttemptOpened(database, () -> connector.closeNative());
	}

	static function openRetryPolicy():ExponentialBackOff {
		final policy = BackoffPkg.newExponentialBackOff();
		policy.maxElapsedTime = constantDuration("0s");
		policy.maxInterval = constantDuration("5s");
		return policy;
	}

	static function constantDuration(text:String):Duration {
		return TimePkg.parseDuration(text).value1;
	}
}
