package beadshx.store;

/**
	Pure, target-neutral rules for the Haxe Dolt SQL server session
	(`internal/storage/dolt/store.go`, `errors.go`, `history.go`,
	`internal/storage/doltutil/dsn.go`).

	Why: database name validation, missing-database diagnostics, pool defaults,
	and transient retry classification have exact upstream wording and edge cases
	that can be verified directly under `--interp` without a live server.
**/
final class ServerSessionRules {
	public static inline final DEFAULT_MAX_OPEN_CONNS = 10;
	public static inline final DEFAULT_MAX_IDLE_CONNS = 5;
	public static inline final DEFAULT_CONN_MAX_LIFETIME = "1h";
	public static inline final DEFAULT_CONN_MAX_IDLE_TIME = "20s";
	public static inline final DEFAULT_CONNECT_TIMEOUT = "5s";
	public static inline final DEFAULT_POOL_READ_TIMEOUT = "10s";
	public static inline final DEFAULT_POOL_WRITE_TIMEOUT = "10s";
	public static inline final PING_RETRY_INITIAL_SECONDS = 0.1;
	public static inline final PING_RETRY_MAX_SECONDS = 10.0;

	/**
		Upstream `ValidateDatabaseName` (`internal/storage/dolt/history.go:29`):
		matches `^[a-zA-Z_][a-zA-Z0-9_-]*$` with length 1..64.
	**/
	public static function validateDatabaseName(name:String):Null<String> {
		if (name == "")
			return "database name cannot be empty";
		if (name.length > 64)
			return "database name too long";
		final first = name.charCodeAt(0);
		if (!isDatabaseFirstChar(first))
			return 'invalid database name: $name';
		for (index in 1...name.length) {
			final code = name.charCodeAt(index);
			if (!isDatabaseBodyChar(code))
				return 'invalid database name: $name';
		}
		return null;
	}

	/** Upstream `doltutil.ServerDSN.String` network selection. */
	public static inline function mysqlNetwork(socket:String):String {
		return socket != "" ? "unix" : "tcp";
	}

	/**
		Upstream `doltutil.ServerDSN.String` TLS option: `"true"` when TLS is
		enabled, `"false"` otherwise (never empty, because go-sql-driver/mysql
		v1.8+ defaults empty to `preferred` which non-TLS Dolt servers reject).
	**/
	public static inline function mysqlTlsConfig(tls:Bool):String {
		return tls ? "true" : "false";
	}

	/**
		Upstream `databaseNotFoundError` (`internal/storage/dolt/errors.go:165`):
		config-aware diagnostic when `SHOW DATABASES` does not list `database`
		on a read-only open (`CreateIfMissing == false`).
	**/
	public static function databaseNotFoundError(host:String, port:Int, database:String, hasBackupFiles:Bool, syncRemote:String):String {
		final out = new StringBuf();
		out.add('database "$database" not found on Dolt server at $host:$port\n\n');
		if (hasBackupFiles) {
			out.add("Backup files found in .beads/backup/ — this may be a branch-switch\n");
			out.add("or fresh-clone scenario where the Dolt database doesn't exist yet.\n\n");
			out.add("Use the safe entry point for existing-project recovery:\n");
			out.add("  bd bootstrap                 # Auto-detect remote/backup/JSONL recovery or initialization\n");
			out.add("  bd backup restore            # If backup recovery still needs manual restore\n\n");
			out.add("If this is NOT a branch switch, see common causes below.\n\n");
		}
		out.add("Common causes:\n");
		out.add("  - Switched git branches (the Dolt database is runtime state, not in git)\n");
		out.add("  - The server is serving a different data directory than expected\n");
		out.add("  - The server was restarted and is using a different port\n");
		out.add("  - Another project's Dolt server is running on this port\n\n");
		out.add("To diagnose:\n");
		out.add("  bd doctor                  # Check server and database health\n");
		out.add("  bd dolt status             # Show which data directory the server is using");
		if (syncRemote != "") {
			out.add('\n\nTip: sync.remote is configured ($syncRemote).\n');
			out.add("Run bd bootstrap to recover from the remote or confirm what bootstrap will do with --dry-run.");
		} else {
			out.add("\n\nTip: If this is an existing project, fresh clone, or shared-server recovery, run bd bootstrap first.\n");
			out.add("If bootstrap cannot find the expected remote automatically, set sync.remote\nin .beads/config.yaml and re-run bd bootstrap.\n");
			out.add("Use bd bootstrap --dry-run if you need to confirm the plan before it initializes anything.\n");
			out.add("Use bd init only when creating a brand-new project with no existing .beads data.");
		}
		return out.toString();
	}

	/**
		Upstream `isRetryableError` (`internal/storage/dolt/store.go:603`) text
		classification. When `isMysql1105` is true, only the two explicit
		server-startup recoveries (`no root value found`, `database is read only`)
		are retryable; any other MySQL 1105 is permanent even if its text
		contains connection-like wording.
	**/
	public static function isRetryableServerErrorText(lowerMessage:String, isMysql1105:Bool):Bool {
		if (lowerMessage == "")
			return false;
		if (isMysql1105) {
			return lowerMessage.indexOf("no root value found") >= 0 || lowerMessage.indexOf("database is read only") >= 0;
		}
		return lowerMessage.indexOf("driver: bad connection") >= 0
			|| lowerMessage.indexOf("invalid connection") >= 0
			|| lowerMessage.indexOf("broken pipe") >= 0
			|| lowerMessage.indexOf("connection reset") >= 0
			|| lowerMessage.indexOf("connection refused") >= 0
			|| lowerMessage.indexOf("database is read only") >= 0
			|| lowerMessage.indexOf("lost connection") >= 0
			|| lowerMessage.indexOf("gone away") >= 0
			|| lowerMessage.indexOf("i/o timeout") >= 0
			|| lowerMessage.indexOf("unknown database") >= 0
			|| lowerMessage.indexOf("no root value found") >= 0;
	}

	/**
		Upstream `applyPoolLimits` clamping rule: `maxIdle` never exceeds
		`maxOpen` so `database/sql` never silently reshapes the pool.
	**/
	public static inline function clampedMaxIdle(maxOpen:Int, maxIdle:Int):Int {
		return maxIdle > maxOpen ? maxOpen : maxIdle;
	}

	static inline function isDatabaseFirstChar(code:Int):Bool {
		return (code >= "a".code && code <= "z".code) || (code >= "A".code && code <= "Z".code) || code == "_".code;
	}

	static inline function isDatabaseBodyChar(code:Int):Bool {
		return isDatabaseFirstChar(code) || (code >= "0".code && code <= "9".code) || code == "-".code;
	}
}
