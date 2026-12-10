import beadshx.store.ServerSessionRules;

final class Main {
	static function main():Void {
		testValidateDatabaseName();
		testNetworkAndTls();
		testPoolLimits();
		testDatabaseNotFoundError();
		testRetryableServerErrors();
		Sys.println("server session rules: PASS");
	}

	static function testValidateDatabaseName():Void {
		assertNull(ServerSessionRules.validateDatabaseName("beads"), "simple name");
		assertNull(ServerSessionRules.validateDatabaseName("_beads_123-prod"), "underscore and hyphen");
		assertEqual(ServerSessionRules.validateDatabaseName(""), "database name cannot be empty", "empty name");
		final longName = StringTools.rpad("a", "b", 65);
		assertEqual(ServerSessionRules.validateDatabaseName(longName), "database name too long", "over 64 chars");
		assertEqual(ServerSessionRules.validateDatabaseName("1beads"), "invalid database name: 1beads", "leading digit");
		assertEqual(ServerSessionRules.validateDatabaseName("-beads"), "invalid database name: -beads", "leading hyphen");
		assertEqual(ServerSessionRules.validateDatabaseName("beads;drop"), "invalid database name: beads;drop", "semicolon");
		assertEqual(ServerSessionRules.validateDatabaseName("beads`x"), "invalid database name: beads`x", "backtick");
	}

	static function testNetworkAndTls():Void {
		assertEqual(ServerSessionRules.mysqlNetwork(""), "tcp", "empty socket uses tcp");
		assertEqual(ServerSessionRules.mysqlNetwork("/tmp/dolt.sock"), "unix", "socket uses unix");
		assertEqual(ServerSessionRules.mysqlTlsConfig(false), "false", "explicit tls=false");
		assertEqual(ServerSessionRules.mysqlTlsConfig(true), "true", "explicit tls=true");
	}

	static function testPoolLimits():Void {
		assertEqual(ServerSessionRules.DEFAULT_MAX_OPEN_CONNS, 10, "default max open");
		assertEqual(ServerSessionRules.DEFAULT_MAX_IDLE_CONNS, 5, "default max idle");
		assertEqual(ServerSessionRules.clampedMaxIdle(10, 5), 5, "idle below open");
		assertEqual(ServerSessionRules.clampedMaxIdle(3, 5), 3, "idle clamped to open");
	}

	static function testDatabaseNotFoundError():Void {
		final plain = ServerSessionRules.databaseNotFoundError("127.0.0.1", 3307, "beads_demo", false, "");
		assertContains(plain, 'database "beads_demo" not found on Dolt server at 127.0.0.1:3307', "header");
		assertNotContains(plain, "Backup files found in .beads/backup/", "no backup block");
		assertContains(plain, "Use bd init only when creating a brand-new project", "no sync.remote tip");

		final withBackupAndRemote = ServerSessionRules.databaseNotFoundError("127.0.0.1", 13307, "beads_demo", true, "git+https://example.invalid/repo.git");
		assertContains(withBackupAndRemote, "Backup files found in .beads/backup/", "backup block");
		assertContains(withBackupAndRemote, "bd backup restore", "backup restore hint");
		assertContains(withBackupAndRemote, "Tip: sync.remote is configured (git+https://example.invalid/repo.git).", "sync.remote tip");
		assertNotContains(withBackupAndRemote, "Use bd init only when creating", "no generic tip when sync.remote set");
	}

	static function testRetryableServerErrors():Void {
		assertTrue(ServerSessionRules.isRetryableServerErrorText("driver: bad connection", false), "bad connection");
		assertTrue(ServerSessionRules.isRetryableServerErrorText("error 1049: unknown database 'beads'", false), "unknown database");
		assertTrue(ServerSessionRules.isRetryableServerErrorText("no root value found in session", false), "no root value");
		assertTrue(ServerSessionRules.isRetryableServerErrorText("read tcp: i/o timeout", false), "io timeout");
		assertFalse(ServerSessionRules.isRetryableServerErrorText("access denied for user", false), "access denied permanent");

		// MySQL 1105 filtering: only explicit startup recoveries retry
		assertTrue(ServerSessionRules.isRetryableServerErrorText("no root value found in session", true), "1105 no root value");
		assertTrue(ServerSessionRules.isRetryableServerErrorText("cannot update manifest: database is read only", true), "1105 read only");
		assertFalse(ServerSessionRules.isRetryableServerErrorText("broken pipe inside query eval", true), "1105 other wording stays permanent");
	}

	static function assertEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw '$label: got "$actual", expected "$expected"';
	}

	static function assertNull(actual:Null<String>, label:String):Void {
		if (actual != null)
			throw '$label: expected null, got "$actual"';
	}

	static function assertTrue(condition:Bool, label:String):Void {
		if (!condition)
			throw '$label: expected true';
	}

	static function assertFalse(condition:Bool, label:String):Void {
		if (condition)
			throw '$label: expected false';
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		if (haystack.indexOf(needle) < 0)
			throw '$label: missing "$needle" in:\n$haystack';
	}

	static function assertNotContains(haystack:String, needle:String, label:String):Void {
		if (haystack.indexOf(needle) >= 0)
			throw '$label: unexpected "$needle" in:\n$haystack';
	}
}
