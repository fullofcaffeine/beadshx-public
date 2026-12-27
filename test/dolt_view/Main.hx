import beadshx.cli.DoltView;
import beadshx.remote.DoltRemoteRules;

/** Pure target-neutral unit test suite for `beadshx.cli.DoltView` (`beadshx-m13-04`). */
class Main {
	static var passed:Int = 0;

	static function assertTrue(cond:Bool, label:String):Void {
		if (!cond)
			throw 'FAIL: $label';
		passed++;
	}

	static function assertEq<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw 'FAIL ($label): expected <$expected>, got <$actual>';
		passed++;
	}

	static function main():Void {
		testHelpPages();
		testJsonRenderers();
		testHumanRenderers();
		Sys.println('dolt_view: PASS ($passed assertions)');
	}

	static function testHelpPages():Void {
		final gflags = "Global Flags:\n      --json   Output in JSON format\n";

		final group = DoltView.doltGroupHelp(gflags);
		assertTrue(group.indexOf("Usage:\n  bd dolt [command]") >= 0, "dolt group usage");
		assertTrue(group.indexOf("clean-databases Drop stale test databases") >= 0, "dolt available commands");
		assertTrue(group.indexOf("Use \"bd dolt [command] --help\"") >= 0, "dolt footer");

		final remoteGroup = DoltView.doltRemoteGroupHelp(gflags);
		assertTrue(remoteGroup.indexOf("Usage:\n  bd dolt remote [command]") >= 0, "dolt remote usage");
		assertTrue(remoteGroup.indexOf("reset-data  Replace a remote's data plane") >= 0, "dolt remote subcommands");

		final remoteAdd = DoltView.doltRemoteAddHelp(gflags);
		assertTrue(remoteAdd.indexOf("bd dolt remote add <name> <url> [flags]") >= 0, "remote add usage");
		assertTrue(remoteAdd.indexOf("--allow-git-origin") >= 0, "remote add flag");

		final remoteList = DoltView.doltRemoteListHelp(gflags);
		assertTrue(remoteList.indexOf("bd dolt remote list [flags]") >= 0, "remote list usage");

		final remoteRemove = DoltView.doltRemoteRemoveHelp(gflags);
		assertTrue(remoteRemove.indexOf("bd dolt remote remove <name> [flags]") >= 0, "remote remove usage");

		final commit = DoltView.doltCommitHelp(gflags);
		assertTrue(commit.indexOf("-m, --message string") >= 0, "commit -m flag");

		final push = DoltView.doltPushHelp(gflags);
		assertTrue(push.indexOf("--force") >= 0 && push.indexOf("--no-adopt") >= 0 && push.indexOf("-y, --yes") >= 0 && push.indexOf("--remote string") >= 0,
			"push flags");

		final pull = DoltView.doltPullHelp(gflags);
		assertTrue(pull.indexOf("--remote string") >= 0 && pull.indexOf("--strategy string") >= 0, "pull flags");

		final show = DoltView.doltShowHelp(gflags);
		assertTrue(show.indexOf("bd dolt show [flags]") >= 0, "show usage");

		final status = DoltView.doltStatusHelp(gflags);
		assertTrue(status.indexOf("bd dolt status [flags]") >= 0, "status usage");
	}

	static function testJsonRenderers():Void {
		// dolt.local-only raw JSON has NO schema_version.
		final localOnly = DoltView.renderDoltLocalOnlyRawJson();
		assertEq(localOnly, '{\n  "reason": "dolt.local-only=true",\n  "status": "disabled"\n}\n', "local-only raw json");
		assertTrue(localOnly.indexOf("schema_version") < 0, "local-only omits schema_version");

		// remote add JSON.
		assertEq(DoltView.renderDoltRemoteAddJson("origin", "file:///tmp/rem"),
			'{\n  "name": "origin",\n  "schema_version": 1,\n  "url": "file:///tmp/rem"\n}\n', "remote add json");

		// remote list JSON (bare slice in legacy mode, wrapped under BD_JSON_ENVELOPE=1).
		assertEq(DoltView.renderDoltRemoteListJson([], false), "[]\n", "remote list empty legacy");
		assertEq(DoltView.renderDoltRemoteListJson([], true), '{\n  "data": [],\n  "schema_version": 1\n}\n', "remote list empty envelope");
		final listLegacy = DoltView.renderDoltRemoteListJson([{name: "origin", url: "file:///a&b"}], false);
		assertTrue(listLegacy.indexOf('"sql_url": "file:///a\\u0026b"') >= 0, "remote list escapes & and emits sql_url");
		assertTrue(listLegacy.indexOf('"status": "ok"') >= 0, "remote list status ok");
		assertTrue(listLegacy.indexOf("schema_version") < 0, "remote list legacy omits schema_version");
		final listEnv = DoltView.renderDoltRemoteListJson([{name: "origin", url: "file:///a"}], true);
		assertTrue(listEnv.indexOf('"data": [') >= 0 && listEnv.indexOf('"schema_version": 1') >= 0, "remote list envelope");

		// remote remove JSON.
		assertEq(DoltView.renderDoltRemoteRemoveJson("origin"), '{\n  "name": "origin",\n  "removed": true,\n  "schema_version": 1\n}\n', "remote remove json");

		// outputJSONError codes.
		final errLegacy = DoltView.renderDoltJsonError("boom <1>", "remote_add_failed", false);
		assertEq(errLegacy, '{\n  "code": "remote_add_failed",\n  "error": "boom \\u003c1\\u003e",\n  "schema_version": 1\n}\n', "json error legacy");
		final errEnv = DoltView.renderDoltJsonError("boom", "remote_remove_failed", true);
		assertEq(errEnv, '{\n  "data": {\n    "code": "remote_remove_failed",\n    "error": "boom"\n  },\n  "schema_version": 1\n}\n', "json error envelope");

		// dolt show JSON (embedded).
		final showJson = DoltView.renderDoltShowJson({
			backend: "dolt",
			database: "beads",
			embedded: true,
			dataDir: "/tmp/ws/.beads/embeddeddolt",
			host: "127.0.0.1",
			port: 0,
			user: "root",
			tls: false,
			sharedServer: false,
			sharedServerDir: "",
			connectionTested: false,
			connectionOk: false,
			remotes: []
		});
		assertEq(showJson,
			'{\n  "backend": "dolt",\n  "data_dir": "/tmp/ws/.beads/embeddeddolt",\n  "database": "beads",\n  "embedded": true,\n  "schema_version": 1\n}\n',
			"dolt show embedded json");

		// dolt status JSON (embedded).
		final statusJson = DoltView.renderDoltStatusEmbeddedJson({
			dataDir: "/tmp/ws/.beads/embeddeddolt",
			dataDirExists: true,
			localOnly: false
		});
		assertEq(statusJson,
			'{\n  "data_dir": "/tmp/ws/.beads/embeddeddolt",\n  "data_dir_exists": true,\n  "mode": "embedded",\n  "schema_version": 1,\n  "server_running": false\n}\n',
			"dolt status embedded json");
	}

	static function testHumanRenderers():Void {
		assertEq(DoltView.renderNoPushSkipHuman(), "skipping push: rig is local-only (no-push: true)\n", "no-push human");
		assertTrue(DoltView.renderDoltPushLocalOnlyHuman().indexOf("Your issues are stored locally") >= 0, "push local-only human");
		assertTrue(DoltView.renderDoltPullLocalOnlyHuman().indexOf("Nothing to pull.") >= 0, "pull local-only human");
		assertEq(DoltView.renderDoltRemoteAddHuman("origin", "file:///tmp/r"), 'Added remote "origin" → file:///tmp/r\n', "remote add arrow");
		assertEq(DoltView.renderDoltRemoteListHuman([]), "No remotes configured.\n", "remote list empty");
		assertEq(DoltView.renderDoltRemoteListHuman([{name: "origin", url: "file:///tmp/r"}]), "origin               file:///tmp/r\n", "remote list padded");
		assertEq(DoltView.renderDoltRemoteRemoveHuman("origin"), 'Removed remote "origin"\n', "remote remove human");
		assertTrue(DoltView.renderRemoteAddGitOriginRefusal("https://example.invalid/o/r").indexOf("--allow-git-origin") >= 0, "git origin refusal");
		assertTrue(DoltView.renderAdoptionRefusedError("git+https://example.invalid/o/r", DoltRemoteRules.PUSH_ADOPT_OPT_IN)
			.indexOf("bd dolt push --yes") >= 0,
			"adoption refusal rerun hint");
		assertTrue(DoltView.renderAdoptionPrompt("git+https://example.invalid/o/r", DoltRemoteRules.PUSH_ADOPT_OPT_IN)
			.indexOf("Adopt this remote and push? [y/N]: ") >= 0,
			"adoption prompt");
		assertTrue(DoltView.renderNoRemoteGuidance().indexOf("No remote is configured — skipping.") >= 0, "no remote guidance");
		assertTrue(DoltView.renderDivergedHistoryGuidance().indexOf("bd dolt push --force") >= 0, "diverged guidance");
		assertTrue(DoltView.renderAncestorPkMismatchGuidance("issues").indexOf('table "issues"') >= 0, "pk mismatch table guidance");

		final showHuman = DoltView.renderDoltShowHuman({
			backend: "dolt",
			database: "beads",
			embedded: true,
			dataDir: "/tmp/ws/.beads/embeddeddolt",
			host: "127.0.0.1",
			port: 0,
			user: "root",
			tls: false,
			sharedServer: false,
			sharedServerDir: "",
			connectionTested: false,
			connectionOk: false,
			remotes: [
				{
					name: "origin",
					url: "file:///tmp/rem"
				}
			]
		}, s -> s, s -> s);
		assertTrue(showHuman.indexOf("Dolt Configuration\n==================") == 0, "show header");
		assertTrue(showHuman.indexOf("Mode:     embedded (in-process Dolt engine)") >= 0, "show mode");
		assertTrue(showHuman.indexOf("  origin           file:///tmp/rem") >= 0, "show remote");
		assertTrue(showHuman.indexOf("1. Environment variable (BEADS_DOLT_SERVER_PORT)") >= 0, "show port sources");

		final statusHuman = DoltView.renderDoltStatusEmbeddedHuman({
			dataDir: "/tmp/ws/.beads/embeddeddolt",
			dataDirExists: false,
			localOnly: true
		}, s -> s);
		assertTrue(statusHuman.indexOf("Dolt engine: embedded (in-process, no server)") >= 0, "status header");
		assertTrue(statusHuman.indexOf("Data directory does not exist") >= 0, "status missing dir warning");
		assertTrue(statusHuman.indexOf("Remote sync: disabled (dolt.local-only=true)") >= 0, "status local-only line");
	}
}
