import beadshx.cli.BackupView.BACKUP_EXPORT_NAME;
import beadshx.cli.BackupView.DEFAULT_DOLT_BACKUP_NAME;
import beadshx.cli.BackupView.ZERO_BACKUP_TIMESTAMP;
import beadshx.cli.BackupView.backupGroupHelp;
import beadshx.cli.BackupView.backupInitHelp;
import beadshx.cli.BackupView.backupRemoveHelp;
import beadshx.cli.BackupView.backupRestoreHelp;
import beadshx.cli.BackupView.backupStatusHelp;
import beadshx.cli.BackupView.backupSyncHelp;
import beadshx.cli.BackupView.clientServerShareFilesystem;
import beadshx.cli.BackupView.encodeBackupStateJson;
import beadshx.cli.BackupView.encodeDoltBackupConfigJson;
import beadshx.cli.BackupView.encodeDoltBackupStateJson;
import beadshx.cli.BackupView.encodeMetadataConfigJson;
import beadshx.cli.BackupView.extractAddressConflictName;
import beadshx.cli.BackupView.extractUsageSection;
import beadshx.cli.BackupView.formatBackupDirNotFoundError;
import beadshx.cli.BackupView.formatBytes;
import beadshx.cli.BackupView.isBackupAlreadyExistsError;
import beadshx.cli.BackupView.isBackupAutoEnabled;
import beadshx.cli.BackupView.isBackupNotConfiguredError;
import beadshx.cli.BackupView.isLocalHostString;
import beadshx.cli.BackupView.isNothingToCommitError;
import beadshx.cli.BackupView.parseBackupStateJson;
import beadshx.cli.BackupView.parseDoltBackupConfigJson;
import beadshx.cli.BackupView.parseDoltBackupStateJson;
import beadshx.cli.BackupView.renderBackupInitHuman;
import beadshx.cli.BackupView.renderBackupInitJson;
import beadshx.cli.BackupView.renderBackupRemoveHuman;
import beadshx.cli.BackupView.renderBackupRemoveJson;
import beadshx.cli.BackupView.renderBackupRestoreHuman;
import beadshx.cli.BackupView.renderBackupStatusHuman;
import beadshx.cli.BackupView.renderBackupStatusRawJson;
import beadshx.cli.BackupView.renderBackupSyncHuman;
import beadshx.cli.BackupView.renderBackupSyncJson;
import beadshx.cli.BackupView.resolveDoltBackupUrl;
import beadshx.cli.BackupView.shouldSkipAutoBackupThrottle;
import beadshx.cli.BackupView.shouldSkipAutoBackupUnchanged;
import beadshx.cli.BackupView.truncateHash;
import haxe.Int64;

/**
	Pure target-neutral `--interp` contract suite for `BackupView.hx` (`beadshx-m12-04`).

	Pins upstream `cmd/bd/backup.go`, `cmd/bd/backup_dolt.go`,
	`cmd/bd/backup_export.go`, `cmd/bd/backup_auto.go`, `cmd/bd/compact.go`, and
	`internal/storage/versioncontrolops/backup.go` behavior without any native
	`@:goNative` imports.
**/
class Main {
	static function main():Void {
		helpPageContracts();
		formatBytesContracts();
		resolveUrlContracts();
		errorClassificationContracts();
		jsonCodecContracts();
		outputJsonVsRawStatusContracts();
		humanRenderContracts();
		restoreContracts();
		autoBackupDecisionContracts();
		Sys.println("backup_view Haxe contracts: PASS");
	}

	static function helpPageContracts():Void {
		final globals = "Global Flags:\n      --json   Output in JSON format\n";
		final group = backupGroupHelp(globals);
		assertTrue(StringTools.startsWith(group, "Back up your beads database for off-machine recovery.\n"), "group help start");
		assertTrue(group.indexOf("Available Commands:\n  init        Set up a Dolt backup destination\n") >= 0, "group init entry");
		assertTrue(group.indexOf("  remove      Remove the configured backup destination\n") >= 0, "group remove entry");
		assertTrue(group.indexOf("  restore     Restore database from a Dolt backup\n") >= 0, "group restore entry");
		assertTrue(group.indexOf("  status      Show last backup status\n") >= 0, "group status entry");
		assertTrue(group.indexOf("  sync        Push database to configured Dolt backup\n") >= 0, "group sync entry");
		assertTrue(StringTools.endsWith(group, '\nUse "bd backup [command] --help" for more information about a command.\n'), "group help footer");

		final initHelp = backupInitHelp(globals);
		assertTrue(initHelp.indexOf("Usage:\n  bd backup init <path> [flags]\n\nAliases:\n  init, add\n") >= 0, "init usage and aliases");
		assertTrue(StringTools.startsWith(extractUsageSection(initHelp), "Usage:\n  bd backup init <path> [flags]\n"), "extractUsageSection init");

		final syncHelp = backupSyncHelp(globals);
		assertTrue(syncHelp.indexOf("The backup is atomic — if the sync fails, the previous backup state is preserved.") >= 0, "sync em-dash");
		assertTrue(syncHelp.indexOf("Usage:\n  bd backup sync [flags]\n\nFlags:\n  -h, --help   help for sync\n") >= 0, "sync usage");

		final removeHelp = backupRemoveHelp(globals);
		assertTrue(removeHelp.indexOf("Usage:\n  bd backup remove [flags]\n\nAliases:\n  remove, rm\n") >= 0, "remove usage and aliases");

		final statusHelp = backupStatusHelp(globals);
		assertTrue(StringTools.startsWith(statusHelp, "Show last backup status\n\nUsage:\n  bd backup status [flags]\n"), "status help");

		final restoreHelp = backupRestoreHelp(globals);
		assertTrue(StringTools.startsWith(restoreHelp, "Restore the beads database from a Dolt-native backup.\n"), "restore help start");
		assertTrue(restoreHelp.indexOf("Usage:\n  bd backup restore [path] [flags]\n\nFlags:\n      --force   Overwrite existing database with backup contents\n  -h, --help    help for restore\n") >= 0,
			"restore usage and flags");
		assertTrue(StringTools.startsWith(extractUsageSection(restoreHelp), "Usage:\n  bd backup restore [path] [flags]\n"), "extractUsageSection restore");
	}

	static function formatBytesContracts():Void {
		equal(formatBytes(Int64.ofInt(0)), "0 B");
		equal(formatBytes(Int64.ofInt(512)), "512 B");
		equal(formatBytes(Int64.ofInt(1023)), "1023 B");
		equal(formatBytes(Int64.ofInt(1024)), "1.0 KB");
		equal(formatBytes(Int64.ofInt(1536)), "1.5 KB");
		equal(formatBytes(Int64.ofInt(1048575)), "1024.0 KB");
		equal(formatBytes(Int64.ofInt(1048576)), "1.0 MB");
		equal(formatBytes(Int64.ofInt(1073741824)), "1.0 GB");
		equal(formatBytes(Int64.parseString("1099511627776")), "1.0 TB");
		equal(formatBytes(Int64.parseString("1125899906842624")), "1.0 PB");
		equal(formatBytes(Int64.parseString("1152921504606846976")), "1.0 EB");
		equal(formatBytes(Int64.parseString("9223372036854775807")), "8.0 EB");
		// Round-half-to-even check: 1024 + 51.2 = 1075.2 -> 1075 rounds to 1.0 KB, 1076 rounds to 1.1 KB.
		equal(formatBytes(Int64.ofInt(1075)), "1.0 KB");
		equal(formatBytes(Int64.ofInt(1076)), "1.1 KB");
		equal(formatBytes(Int64.ofInt(-1)), "-1 B");
	}

	static function resolveUrlContracts():Void {
		final join = (left:String, right:String) -> left == "" ? right : '${left}/${right}';
		final abs = (path:String) -> StringTools.startsWith(path, "/") ? path : '/work/${path}';
		final homeDir = "/fixture-home";

		equal(resolveDoltBackupUrl("https://doltremoteapi.dolthub.com/user/repo", homeDir, join, abs), "https://doltremoteapi.dolthub.com/user/repo");
		equal(resolveDoltBackupUrl("http://localhost:50051/repo", homeDir, join, abs), "http://localhost:50051/repo");
		equal(resolveDoltBackupUrl("file:///tmp/backup", homeDir, join, abs), "file:///tmp/backup");
		equal(resolveDoltBackupUrl("aws://bucket/path", homeDir, join, abs), "aws://bucket/path");
		equal(resolveDoltBackupUrl("gs://bucket/path", homeDir, join, abs), "gs://bucket/path");
		equal(resolveDoltBackupUrl("/mnt/usb/beads-backup", homeDir, join, abs), "file:///mnt/usb/beads-backup");
		equal(resolveDoltBackupUrl("my-backup", homeDir, join, abs), "file:///work/my-backup");
		equal(resolveDoltBackupUrl("~/backups/beads", homeDir, join, abs), "file:///fixture-home/backups/beads");
	}

	static function errorClassificationContracts():Void {
		equal(DEFAULT_DOLT_BACKUP_NAME, "default");
		equal(BACKUP_EXPORT_NAME, "backup_export");
		equal(extractAddressConflictName("Error 1105: address conflict with a remote: 'default' -> file:///tmp/bk"), "default");
		equal(extractAddressConflictName("add backup backup_export: address conflict with a remote: 'backup_export' -> file:///x"), "backup_export");
		equal(extractAddressConflictName("unrelated error"), "");
		equal(extractAddressConflictName("address conflict with a remote: 'unterminated"), "");
		equal(extractAddressConflictName(""), "");

		equal(isBackupAlreadyExistsError("add backup default: backup 'default' already exists"), true);
		equal(isBackupAlreadyExistsError("permission denied"), false);

		equal(isBackupNotConfiguredError("sync backup default: no backup named default"), true);
		equal(isBackupNotConfiguredError("remove backup default: remote not found"), true);
		equal(isBackupNotConfiguredError("disk full"), false);

		equal(isNothingToCommitError("nothing to commit"), true);
		equal(isNothingToCommitError("Error 1105: No Changes to commit"), true);
		equal(isNothingToCommitError("lock timeout"), false);

		for (local in ["", "localhost", "LOCALHOST", " 127.0.0.1 ", "::1", "[::1]", "0.0.0.0"])
			equal(isLocalHostString(local), true);
		for (remote in ["192.0.2.10", "10.0.0.5", "dolt.example.invalid"])
			equal(isLocalHostString(remote), false);
	}

	static function jsonCodecContracts():Void {
		// backup_state.json round-trip
		final stateJson = encodeBackupStateJson({lastDoltCommit: "abc123def456", timestamp: "2026-02-26T12:00:00Z"});
		equal(stateJson, '{\n  "last_dolt_commit": "abc123def456",\n  "timestamp": "2026-02-26T12:00:00Z"\n}');
		switch parseBackupStateJson(stateJson) {
			case Success(decoded):
				equal(decoded.lastDoltCommit, "abc123def456");
				equal(decoded.timestamp, "2026-02-26T12:00:00Z");
			case Failure(msg):
				fail('parseBackupStateJson failed: $msg');
		}
		switch parseBackupStateJson("{}") {
			case Success(decoded):
				equal(decoded.lastDoltCommit, "");
				equal(decoded.timestamp, ZERO_BACKUP_TIMESTAMP);
			case Failure(msg):
				fail('parseBackupStateJson empty failed: $msg');
		}
		assertFailure(parseBackupStateJson("{broken"), "invalid backup_state.json");
		assertFailure(parseBackupStateJson("[]"), "array backup_state.json");

		// dolt-backup.json round-trip + HTML escaping
		final cfgJson = encodeDoltBackupConfigJson({
			backupUrl: "file:///tmp/a&b<c>",
			backupName: "default",
			createdAt: "2026-02-27T12:00:00Z"
		});
		assertTrue(cfgJson.indexOf("\\u0026") >= 0 && cfgJson.indexOf("\\u003c") >= 0 && cfgJson.indexOf("\\u003e") >= 0, "HTML escape in dolt-backup.json");
		switch parseDoltBackupConfigJson(cfgJson) {
			case Success(decoded):
				equal(decoded.backupUrl, "file:///tmp/a&b<c>");
				equal(decoded.backupName, "default");
				equal(decoded.createdAt, "2026-02-27T12:00:00Z");
			case Failure(msg):
				fail('parseDoltBackupConfigJson failed: $msg');
		}
		assertFailure(parseDoltBackupConfigJson("not json"), "invalid dolt-backup.json");

		// dolt-backup-state.json round-trip
		final doltStateJson = encodeDoltBackupStateJson({lastSync: "2026-02-27T14:30:00Z", duration: "2.5s"});
		equal(doltStateJson, '{\n  "last_sync": "2026-02-27T14:30:00Z",\n  "duration": "2.5s"\n}');
		switch parseDoltBackupStateJson(doltStateJson) {
			case Success(decoded):
				equal(decoded.lastSync, "2026-02-27T14:30:00Z");
				equal(decoded.duration, "2.5s");
			case Failure(msg):
				fail('parseDoltBackupStateJson failed: $msg');
		}
	}

	static function outputJsonVsRawStatusContracts():Void {
		// outputJSON commands MUST contain schema_version: 1 in Go map alphabetical order.
		equal(renderBackupInitJson("file:///tmp/bk", "default"),
			'{\n  "backup_name": "default",\n  "backup_url": "file:///tmp/bk",\n  "initialized": true,\n  "schema_version": 1\n}\n');
		equal(renderBackupSyncJson("12.5ms"), '{\n  "duration": "12.5ms",\n  "schema_version": 1,\n  "synced": true\n}\n');
		equal(renderBackupRemoveJson(), '{\n  "removed": true,\n  "schema_version": 1\n}\n');

		// backup status --json MUST NOT contain schema_version or envelope wrapper!
		final unconfiguredRaw = renderBackupStatusRawJson({
			lastDoltCommit: "",
			backupTimestampJson: ZERO_BACKUP_TIMESTAMP,
			doltConfigured: false,
			doltBackupUrl: "",
			doltBackupName: "",
			doltCreatedAtRfc3339: "",
			hasDoltSync: false,
			doltLastSyncRfc3339: "",
			doltSyncDuration: "",
			databaseSizeBytes: Int64.ofInt(1536)
		});
		assertTrue(unconfiguredRaw.indexOf("schema_version") < 0, "status raw JSON omits schema_version");
		equal(unconfiguredRaw,
			'{\n'
			+ '  "backup": {\n'
			+ '    "last_dolt_commit": "",\n'
			+ '    "timestamp": "0001-01-01T00:00:00Z"\n'
			+ '  },\n'
			+ '  "database_size": {\n'
			+ '    "bytes": 1536,\n'
			+ '    "human": "1.5 KB"\n'
			+ '  },\n'
			+ '  "dolt": {\n'
			+ '    "configured": false\n'
			+ '  }\n'
			+ '}\n');

		// Configured + synced without database_size (unsupported backend omits database_size).
		final configuredRaw = renderBackupStatusRawJson({
			lastDoltCommit: "deadbeef1234",
			backupTimestampJson: "2026-03-01T10:00:00.5Z",
			doltConfigured: true,
			doltBackupUrl: "file:///tmp/bk",
			doltBackupName: "default",
			doltCreatedAtRfc3339: "2026-03-01T09:00:00Z",
			hasDoltSync: true,
			doltLastSyncRfc3339: "2026-03-01T09:05:00Z",
			doltSyncDuration: "45ms",
			databaseSizeBytes: null
		});
		assertTrue(configuredRaw.indexOf("database_size") < 0, "omits database_size when null");
		equal(configuredRaw,
			'{\n'
			+ '  "backup": {\n'
			+ '    "last_dolt_commit": "deadbeef1234",\n'
			+ '    "timestamp": "2026-03-01T10:00:00.5Z"\n'
			+ '  },\n'
			+ '  "dolt": {\n'
			+ '    "backup_name": "default",\n'
			+ '    "backup_url": "file:///tmp/bk",\n'
			+ '    "configured": true,\n'
			+ '    "created_at": "2026-03-01T09:00:00Z",\n'
			+ '    "last_sync": "2026-03-01T09:05:00Z",\n'
			+ '    "sync_duration": "45ms"\n'
			+ '  }\n'
			+ '}\n');
	}

	static function humanRenderContracts():Void {
		equal(renderBackupInitHuman("file:///tmp/bk"), "Backup destination configured: file:///tmp/bk\nRun 'bd backup sync' to push your data.\n");
		equal(renderBackupSyncHuman("15ms"), "Backup synced in 15ms\n");
		equal(renderBackupRemoveHuman(), "Backup destination removed.\n");

		// Unconfigured human status with DB size.
		equal(renderBackupStatusHuman({
			hasBackup: false,
			lastBackupRfc3339: "",
			lastBackupAgo: "",
			lastDoltCommit: "",
			autoEnabled: false,
			autoEnabledFromDefault: true,
			intervalText: "15m0s",
			hasDolt: false,
			doltDestination: "",
			doltConfiguredRfc3339: "",
			hasDoltSync: false,
			doltLastSyncRfc3339: "",
			doltLastSyncAgo: "",
			doltSyncDuration: "",
			databaseSizeBytes: Int64.ofInt(1536)
		}),
			"No backup has been performed yet.\n\nSetup:\n"
			+ "  bd backup init <path>    Set up a backup destination\n"
			+ "  bd backup sync           Push to backup destination\n"
			+ "  Database size: 1.5 KB\n");

		// Dolt configured only (no auto-backup yet): preserves upstream leading newline before Config.
		equal(renderBackupStatusHuman({
			hasBackup: false,
			lastBackupRfc3339: "",
			lastBackupAgo: "",
			lastDoltCommit: "",
			autoEnabled: false,
			autoEnabledFromDefault: true,
			intervalText: "15m0s",
			hasDolt: true,
			doltDestination: "file:///tmp/bk",
			doltConfiguredRfc3339: "2026-03-01T09:00:00Z",
			hasDoltSync: false,
			doltLastSyncRfc3339: "",
			doltLastSyncAgo: "",
			doltSyncDuration: "",
			databaseSizeBytes: Int64.ofInt(2048)
		}),
			"\nConfig: enabled=false (auto: no git remote) interval=15m0s\n\n"
			+ "Dolt Backup:\n"
			+ "  Destination: file:///tmp/bk\n"
			+ "  Configured:  2026-03-01T09:00:00Z\n"
			+ "  Last sync:   never\n"
			+ "  Database size: 2.0 KB\n");

		// Both auto-backup and synced Dolt backup with explicit enabled=true (no auto note).
		equal(renderBackupStatusHuman({
			hasBackup: true,
			lastBackupRfc3339: "2026-03-01T10:00:00Z",
			lastBackupAgo: "12s",
			lastDoltCommit: "abcdef012345",
			autoEnabled: true,
			autoEnabledFromDefault: false,
			intervalText: "5m0s",
			hasDolt: true,
			doltDestination: "file:///tmp/bk",
			doltConfiguredRfc3339: "2026-03-01T09:00:00Z",
			hasDoltSync: true,
			doltLastSyncRfc3339: "2026-03-01T09:05:00Z",
			doltLastSyncAgo: "3m0s",
			doltSyncDuration: "45ms",
			databaseSizeBytes: Int64.ofInt(1048576)
		}),
			"Backup:\n"
			+ "  Last backup: 2026-03-01T10:00:00Z (12s ago)\n"
			+ "  Dolt commit: abcdef012345\n\n"
			+ "Config: enabled=true interval=5m0s\n\n"
			+ "Dolt Backup:\n"
			+ "  Destination: file:///tmp/bk\n"
			+ "  Configured:  2026-03-01T09:00:00Z\n"
			+ "  Last sync:   2026-03-01T09:05:00Z (3m0s ago, took 45ms)\n"
			+ "  Database size: 1.0 MB\n");
	}

	static function restoreContracts():Void {
		equal(renderBackupRestoreHuman("✓"), "✓ Restore complete\n");
		equal(formatBackupDirNotFoundError("/tmp/missing-backup"), "backup directory not found: /tmp/missing-backup\nRun 'bd backup' first to create a backup");

		// metadata.json project_id sync preserves field order, omits zeros, strips abs dolt_data_dir, escapes HTML.
		final fields:Map<String, String> = [
			"database" => "dolt",
			"backend" => "dolt",
			"deletions_retention_days" => "0",
			"dolt_mode" => "embedded",
			"dolt_server_port" => "0",
			"dolt_database" => "bk",
			"dolt_server_tls" => "false",
			"dolt_data_dir" => "/abs/should/be/stripped",
			"project_id" => "old-project-id",
			"stale_closed_issues_days" => "14"
		];
		final encoded = encodeMetadataConfigJson(fields, "restored-proj&<1>", path -> StringTools.startsWith(path, "/"));
		equal(encoded,
			'{\n'
			+ '  "database": "dolt",\n'
			+ '  "backend": "dolt",\n'
			+ '  "dolt_mode": "embedded",\n'
			+ '  "dolt_database": "bk",\n'
			+ '  "project_id": "restored-proj\\u0026\\u003c1\\u003e",\n'
			+ '  "stale_closed_issues_days": 14\n'
			+ '}');

		// Relative dolt_data_dir is preserved and empty database is still emitted (no omitempty).
		final relFields:Map<String, String> = ["dolt_data_dir" => "custom-dolt", "dolt_server_tls" => "true"];
		equal(encodeMetadataConfigJson(relFields, "proj-2", path -> StringTools.startsWith(path, "/")),
			'{\n'
			+ '  "database": "",\n'
			+ '  "dolt_server_tls": true,\n'
			+ '  "dolt_data_dir": "custom-dolt",\n'
			+ '  "project_id": "proj-2"\n'
			+ '}');
	}

	static function autoBackupDecisionContracts():Void {
		// isBackupAutoEnabled matrix matching cmd/bd/backup_auto_test.go
		equal(isBackupAutoEnabled(true, false, false, true), true);
		equal(isBackupAutoEnabled(true, false, false, false), false);
		equal(isBackupAutoEnabled(false, true, false, false), true);
		equal(isBackupAutoEnabled(false, false, false, true), false);
		equal(isBackupAutoEnabled(true, false, true, true), false);
		equal(isBackupAutoEnabled(false, true, true, false), true);

		// clientServerShareFilesystem precedence matching TestClientServerShareFilesystem_GH3523
		equal(clientServerShareFilesystem("", "", "", ""), true);
		equal(clientServerShareFilesystem("localhost", "", "", "10.0.0.5"), true);
		equal(clientServerShareFilesystem("127.0.0.1", "", "", ""), true);
		equal(clientServerShareFilesystem("192.0.2.10", "", "", ""), false);
		equal(clientServerShareFilesystem("", "", "", "10.0.0.5"), false);
		equal(clientServerShareFilesystem("", "server", "192.0.2.20", ""), false);
		// Explicit dolt_mode=embedded pins local storage even with leftover dolt_server_host.
		equal(clientServerShareFilesystem("", "embedded", "192.0.2.20", ""), true);

		// Throttle and change detection rules
		equal(shouldSkipAutoBackupThrottle(true, 10.0, 900.0), false);
		equal(shouldSkipAutoBackupThrottle(false, 100.0, 0.0), true);
		equal(shouldSkipAutoBackupThrottle(false, 900.0, 0.0), false);
		equal(shouldSkipAutoBackupThrottle(false, 29.0, 30.0), true);
		equal(shouldSkipAutoBackupThrottle(false, 30.0, 30.0), false);

		equal(shouldSkipAutoBackupUnchanged("abc", ""), false);
		equal(shouldSkipAutoBackupUnchanged("abc", "abc"), true);
		equal(shouldSkipAutoBackupUnchanged("def", "abc"), false);
		equal(truncateHash("0123456789abcdef"), "01234567");
		equal(truncateHash("short"), "short");
	}

	static function assertTrue(cond:Bool, label:String):Void {
		if (!cond)
			fail('assertion failed: $label');
	}

	static function assertFailure<T>(result:beadshx.store.StoreResult<T>, label:String):Void {
		switch result {
			case Failure(_):
			case Success(v):
				fail('expected failure for $label, got $v');
		}
	}

	static function equal<T>(actual:T, expected:T):Void {
		if (actual != expected)
			fail('mismatch:\n  expected: $expected\n  actual:   $actual');
	}

	static function fail(message:String):Void {
		Sys.stderr().writeString('FAIL: $message\n');
		Sys.exit(1);
	}
}
