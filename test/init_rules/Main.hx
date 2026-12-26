import beadshx.cli.InitRules;
import beadshx.cli.InitRules.AgentsReplaceOutcome;
import beadshx.cli.InitRules.BootstrapPlan;
import beadshx.cli.InitRules.InitFlagValidationInput;
import beadshx.cli.InitRules.InitFlagValidationResult;
import beadshx.cli.InitRules.RemoteSafetyAction;
import beadshx.cli.InitView;
import beadshx.store.uow.SchemaMigrationEmbed;

/** Typed optional field overrides for concise flag-validation test cases. */
typedef InitFlagValidationOverrides = {
	?backend:String,
	?database:String,
	?role:String,
	?agentsProfile:String,
	?agentsFile:String,
	?contributor:Bool,
	?team:Bool,
	?remote:String,
	?remoteChanged:Bool,
	?server:Bool,
	?serverHost:String,
	?serverPort:Int,
	?serverPortChanged:Bool,
	?serverSocket:String,
	?serverSocketChanged:Bool,
	?serverUser:String,
	?serverTls:Bool,
	?sharedServer:Bool,
	?external:Bool,
	?debug:Bool,
	?proxiedServer:Bool,
	?teamServer:Bool,
	?proxiedServerFlagUsed:String,
	?removedFlagValues:Map<String, String>,
	?nonInteractive:Bool,
	?envServerMode:String,
	?envSharedServer:String,
	?envProxiedServer:String,
	?configDoltHost:String,
	?envDoltHost:String,
	?configDoltPort:String,
	?envDoltPort:String,
	?userConfigDisplayPath:String
}

/**
	Target-neutral `--interp` unit test suite for `InitRules`, `InitView`, and
	compile-time `SchemaMigrationEmbed` embedding (`beadshx-m11-01` Slice 1).
**/
class Main {
	static var passed = 0;

	/** Runs all pure `bd init` / `bd bootstrap` rule, view, and migration-embed assertions. */
	static function main():Void {
		testPrefixNormalizationAndDbDerivation();
		testDatabaseNameValidation();
		testInitIfMissingMismatchChecks();
		testFlagAndTombstoneValidation();
		testAdr0002RemoteAndLocalSafety();
		testInsideBeadsDirCheck();
		testGitignoreAndExcludeMergers();
		testConfigYamlAndMetadataRendering();
		testAgentsSectionRenderingAndPreservation();
		testBootstrapPlanRulesAndJson();
		testEmbeddedSchemaMigrationsMacro();
		Sys.println('init_rules: $passed checks passed');
	}

	/** Verifies prefix normalization and DB derivation match upstream `normalizeIssuePrefix` / `dbNameFromPrefix`. */
	static function testPrefixNormalizationAndDbDerivation():Void {
		assertEqual("claude", InitRules.normalizeIssuePrefix(".claude"), "leading dot stripped");
		assertEqual("my-app", InitRules.normalizeIssuePrefix("my-app-"), "trailing hyphen stripped");
		assertEqual("foo_bar", InitRules.normalizeIssuePrefix("foo.bar"), "inner dot replaced with underscore");
		assertEqual("bd_001", InitRules.normalizeIssuePrefix("001"), "leading digit prefixed with bd_");
		assertEqual("bd_123_abc", InitRules.normalizeIssuePrefix("..123.abc--"), "combined leading dot, trailing hyphen, digit");
		assertEqual("_internal", InitRules.normalizeIssuePrefix("_internal"), "leading underscore preserved");
		assertEqual("my_app", InitRules.dbNameFromPrefix("my-app"), "dbNameFromPrefix replaces hyphen");
		assertEqual("my_app_v2", InitRules.sanitizeDbName("my-app.v2"), "sanitizeDbName replaces hyphen and dot");
		assertEqual("demo", InitRules.inferBootstrapPrefix("", "demo"), "inferBootstrapPrefix uses dir name");
		assertEqual("custom_proj", InitRules.inferBootstrapPrefix("custom.proj-", "demo"), "inferBootstrapPrefix prefers config");
		assertEqual("bd", InitRules.inferBootstrapPrefix("", "..."), "inferBootstrapPrefix falls back to bd");
	}

	/** Verifies generic and embedded database name rules including hyphen rejection. */
	static function testDatabaseNameValidation():Void {
		assertEqual(null, InitRules.validateDatabaseName("beads"), "valid simple name");
		assertEqual(null, InitRules.validateDatabaseName("my_project-2"), "valid hyphen in generic name");
		assertTrue(InitRules.validateDatabaseName("") != null, "empty name rejected");
		assertTrue(InitRules.validateDatabaseName("123abc") != null, "leading digit rejected");
		assertTrue(InitRules.validateDatabaseName("bad.name") != null, "dot rejected");
		assertTrue(InitRules.validateDatabaseName("a" + [for (_ in 0...64) "x"].join("")) != null, "65-char name rejected");

		assertEqual(null, InitRules.validateEmbeddedDatabaseName("my_project_2"), "embedded accepts underscore");
		final hyphenErr = InitRules.validateEmbeddedDatabaseName("my-project");
		assertTrue(hyphenErr != null
			&& hyphenErr.indexOf("hyphens are not allowed in embedded mode") >= 0, "embedded rejects hyphen with guidance");
	}

	/** Verifies `--init-if-missing` mismatch checks for explicit `--prefix` and `--database`. */
	static function testInitIfMissingMismatchChecks():Void {
		assertFalse(InitRules.initIfMissingPrefixMismatch("my_app", "my-app"), "matching normalized prefix allowed");
		assertFalse(InitRules.initIfMissingPrefixMismatch("MY_APP", "my-app"), "case-insensitive prefix match allowed");
		assertTrue(InitRules.initIfMissingPrefixMismatch("alpha", "beta"), "mismatched prefix detected");
		assertFalse(InitRules.initIfMissingPrefixMismatch("", "beta"), "unknown existing DB does not falsely mismatch");

		assertFalse(InitRules.initIfMissingDatabaseMismatch("demo", "DEMO"), "case-insensitive db match allowed");
		assertTrue(InitRules.initIfMissingDatabaseMismatch("demo", "other"), "mismatched db detected");
		assertFalse(InitRules.initIfMissingDatabaseMismatch("demo", ""), "empty requested db does not mismatch");
	}

	/** Creates a clean default `InitFlagValidationInput` baseline for flag tests. */
	static function baseFlags():InitFlagValidationInput {
		return {
			backend: "",
			database: "",
			role: "",
			agentsProfile: "",
			agentsFile: "",
			contributor: false,
			team: false,
			remote: "",
			remoteChanged: false,
			server: false,
			serverHost: "",
			serverPort: 0,
			serverPortChanged: false,
			serverSocket: "",
			serverSocketChanged: false,
			serverUser: "",
			serverTls: false,
			sharedServer: false,
			external: false,
			debug: false,
			proxiedServer: false,
			teamServer: false,
			proxiedServerFlagUsed: "",
			removedFlagValues: new Map<String, String>(),
			nonInteractive: true,
			envServerMode: "",
			envSharedServer: "",
			envProxiedServer: "",
			configDoltHost: "",
			envDoltHost: "",
			configDoltPort: "",
			envDoltPort: "",
			userConfigDisplayPath: "~/.config/bd/config.yaml"
		};
	}

	/** Verifies flag mutual exclusions, 5 removed-backend tombstones, backends, roles, Slice 2 refusals, and dolt.host conflict. */
	static function testFlagAndTombstoneValidation():Void {
		assertValid(InitRules.validateInitFlags(baseFlags()), "default embedded flags valid");

		final doltBackend = cloneFlags(baseFlags(), {backend: "dolt"});
		assertValid(InitRules.validateInitFlags(doltBackend), "--backend dolt valid");

		// Removed and unknown backends.
		for (removed in ["postgres", "mysql", "sqlite"]) {
			final msg = expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {backend: removed})), 'backend $removed rejected');
			assertTrue(msg.indexOf("no longer supported") >= 0, '$removed mentions no longer supported');
		}
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {backend: "cockroach"})),
			"unknown backend rejected").indexOf("unsupported backend") >= 0,
			"unknown backend mentions unsupported");

		// All 5 removed-backend tombstones.
		for (tombstone in ["pg-url", "pg-schema", "mysql-url", "mysql-database", "sqlite-path"]) {
			final map = new Map<String, String>();
			map.set(tombstone, "legacy-val");
			final msg = expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {removedFlagValues: map})), 'tombstone --$tombstone rejected');
			assertTrue(msg.indexOf('--$tombstone is no longer supported') >= 0, 'tombstone --$tombstone gives rollback guidance');
		}

		// Mutual exclusions.
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {server: true, proxiedServer: true})),
			"server+proxied rejected").indexOf("mutually exclusive") >= 0,
			"mutual exclusion wording");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {proxiedServer: true, sharedServer: true})),
			"proxied+shared rejected").indexOf("cannot be combined") >= 0,
			"proxied+shared wording");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {teamServer: true})),
			"team-server without proxied rejected").indexOf("requires --proxied-server") >= 0,
			"team-server requires proxied-server");

		// Role validation.
		assertValid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {role: "maintainer"})), "--role maintainer valid");
		assertValid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {role: "contributor"})), "--role contributor valid");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {role: "admin"})), "invalid role rejected").indexOf("invalid --role") >= 0,
			"invalid role message");

		// Agents profile & filename validation.
		assertValid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {agentsProfile: "minimal", agentsFile: "BEADS.md"})), "valid agents flags");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {agentsProfile: "verbose"})),
			"invalid profile rejected").indexOf("invalid --agents-profile") >= 0,
			"invalid profile message");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {agentsFile: "sub/AGENTS.md"})),
			"slash in agents-file rejected").indexOf("path separators") >= 0,
			"slash rejected");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {agentsFile: "AGENTS.txt"})),
			"non-md agents-file rejected").indexOf(".md extension") >= 0,
			"non-md rejected");

		// Non-interactive rejects --contributor / --team.
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {contributor: true, nonInteractive: true})),
			"non-interactive contributor rejected").indexOf("requires interactive mode") >= 0,
			"contributor non-interactive message");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {team: true, nonInteractive: true})),
			"non-interactive team rejected").indexOf("requires interactive mode") >= 0,
			"team non-interactive message");

		// Slice 2 fail-closed routes.
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {remote: "dolthub://org/db", remoteChanged: true})),
			"--remote fail-closed").indexOf("Slice 2") >= 0,
			"--remote Slice 2 message");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {server: true})), "--server fail-closed").indexOf("Slice 2") >= 0,
			"--server Slice 2 message");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {sharedServer: true})),
			"--shared-server fail-closed").indexOf("Slice 2") >= 0,
			"--shared-server Slice 2 message");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {proxiedServer: true})),
			"--proxied-server fail-closed").indexOf("Slice 2") >= 0,
			"--proxied-server Slice 2 message");

		// Embedded `--database` hyphen check.
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {database: "my-db"})),
			"embedded hyphen database rejected").indexOf("hyphens are not allowed") >= 0,
			"embedded hyphen guidance");

		// Remote dolt.host conflict (non-loopback rejected, loopback allowed).
		assertValid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {configDoltHost: "127.0.0.1"})), "loopback dolt.host allowed");
		assertTrue(expectInvalid(InitRules.validateInitFlags(cloneFlags(baseFlags(), {configDoltHost: "db.example.com", configDoltPort: "3307"})),
			"remote dolt.host rejected").indexOf("server mode is not enabled") >= 0,
			"remote dolt.host message");

		// Non-interactive resolution precedence.
		assertTrue(InitRules.isNonInteractiveInit(true, "", "", true), "explicit flag forces non-interactive");
		assertTrue(InitRules.isNonInteractiveInit(false, "1", "", true), "BD_NON_INTERACTIVE=1 forces non-interactive");
		assertTrue(InitRules.isNonInteractiveInit(false, "", "true", true), "CI=true forces non-interactive");
		assertTrue(InitRules.isNonInteractiveInit(false, "", "", false), "non-TTY forces non-interactive");
		assertFalse(InitRules.isNonInteractiveInit(false, "", "", true), "TTY with no env is interactive");
	}

	/** Verifies ADR-0002 CheckRemoteSafety matrix, exit codes 10/11/12, destroy tokens, and no-echo invariant. */
	static function testAdr0002RemoteAndLocalSafety():Void {
		assertEqual(10, InitRules.EXIT_REMOTE_DIVERGENCE_REFUSED, "exit code 10");
		assertEqual(11, InitRules.EXIT_LOCAL_EXISTS_REFUSED, "exit code 11");
		assertEqual(12, InitRules.EXIT_DESTROY_TOKEN_MISSING, "exit code 12");
		assertEqual("DESTROY-demo", InitRules.formatDestroyToken("demo"), "destroy token format");

		// Fail-closed remote probe error -> remoteHasDoltData = true.
		final probeErr = InitRules.resolveRemoteHasDoltDataProbe("origin", false, "connection refused");
		assertTrue(probeErr.remoteHasDoltData, "probe error treated as remote has data");
		assertTrue(probeErr.note.indexOf("treating remote as having Dolt history") >= 0, "probe error note populated");
		final probeClean = InitRules.resolveRemoteHasDoltDataProbe("origin", false, null);
		assertFalse(probeClean.remoteHasDoltData, "clean empty probe reports no data");

		// Matrix: no remote data -> ActionNoRemoteData.
		final d0 = InitRules.checkRemoteSafety({
			force: true,
			reinitLocal: false,
			fromJsonl: false,
			discardRemote: false,
			destroyToken: "",
			expectedToken: "DESTROY-demo",
			remoteHasDoltData: false,
			isInteractive: false
		});
		assertEqual(ActionNoRemoteData, d0.action, "no remote data allows init");

		// Matrix: remote data + no override -> ActionBootstrap.
		final d1 = InitRules.checkRemoteSafety({
			force: false,
			reinitLocal: false,
			fromJsonl: false,
			discardRemote: false,
			destroyToken: "",
			expectedToken: "DESTROY-demo",
			remoteHasDoltData: true,
			isInteractive: false
		});
		assertEqual(ActionBootstrap, d1.action, "remote data without override routes to bootstrap");

		// Matrix: remote data + --reinit-local / --from-jsonl without --discard-remote -> exit 10 + no token echo.
		for (fromJsonl in [false, true]) {
			final d2 = InitRules.checkRemoteSafety({
				force: false,
				reinitLocal: !fromJsonl,
				fromJsonl: fromJsonl,
				discardRemote: false,
				destroyToken: "",
				expectedToken: "DESTROY-demo",
				remoteHasDoltData: true,
				isInteractive: false
			});
			assertEqual(ActionRefuseDivergence, d2.action, "override without discard-remote refuses divergence");
			assertEqual(10, d2.exitCode, "divergence exit code 10");
			assertTrue(d2.userMessage.indexOf("DESTROY-") < 0, "divergence refusal NEVER echoes DESTROY-");
			assertTrue(d2.userMessage.indexOf("bd help init-safety") >= 0, "divergence refusal points to init-safety");
		}

		// Matrix: remote data + --discard-remote in non-TTY with wrong/missing token -> exit 12 + no token echo.
		final d3 = InitRules.checkRemoteSafety({
			force: false,
			reinitLocal: true,
			fromJsonl: false,
			discardRemote: true,
			destroyToken: "DESTROY-wrong",
			expectedToken: "DESTROY-demo",
			remoteHasDoltData: true,
			isInteractive: false
		});
		assertEqual(ActionRequireDestroyToken, d3.action, "wrong token rejected");
		assertEqual(12, d3.exitCode, "missing/wrong token exit code 12");
		assertTrue(d3.userMessage.indexOf("DESTROY-") < 0, "token refusal NEVER echoes DESTROY-");

		// Matrix: remote data + --discard-remote in non-TTY with exact token -> ActionProceedWithDivergence.
		final d4 = InitRules.checkRemoteSafety({
			force: false,
			reinitLocal: true,
			fromJsonl: false,
			discardRemote: true,
			destroyToken: "DESTROY-demo",
			expectedToken: "DESTROY-demo",
			remoteHasDoltData: true,
			isInteractive: false
		});
		assertEqual(ActionProceedWithDivergence, d4.action, "matching token authorizes divergence");

		// Local reinit token check + no-echo message check.
		assertTrue(InitRules.isLocalReinitTokenAuthorized(0, "demo", ""), "0 existing issues needs no token");
		assertFalse(InitRules.isLocalReinitTokenAuthorized(3, "demo", ""), "3 existing issues rejects empty token");
		assertFalse(InitRules.isLocalReinitTokenAuthorized(3, "demo", "DESTROY-other"), "wrong prefix rejected");
		assertTrue(InitRules.isLocalReinitTokenAuthorized(3, "demo", "DESTROY-demo"), "exact token accepted");
		final localRefusal = InitRules.refusalMessageLocalReinitTokenMissing(5);
		assertTrue(localRefusal.indexOf("DESTROY-") < 0, "local reinit refusal NEVER echoes DESTROY-");
		assertTrue(localRefusal.indexOf("bd help init-safety") >= 0, "local reinit refusal points to init-safety");
	}

	/** Verifies `.beads` CWD path segment rejection. */
	static function testInsideBeadsDirCheck():Void {
		assertTrue(InitRules.isInsideBeadsDir("/tmp/repo/.beads"), "direct .beads rejected");
		assertTrue(InitRules.isInsideBeadsDir("/tmp/repo/.beads/embeddeddolt"), "nested inside .beads rejected");
		assertFalse(InitRules.isInsideBeadsDir("/tmp/repo"), "normal repo root allowed");
		assertFalse(InitRules.isInsideBeadsDir("/tmp/my.beads-project"), "similar name without .beads segment allowed");
	}

	/** Verifies `.beads/.gitignore`, project `.gitignore`, `.git/info/exclude`, and stealth stripping. */
	static function testGitignoreAndExcludeMergers():Void {
		final created = InitRules.mergeBeadsGitignore(null);
		assertTrue(created != null && created.indexOf("embeddeddolt/") >= 0 && created.indexOf("*.gate.lock*") >= 0,
			"fresh .beads/.gitignore includes canonical patterns");
		assertEqual(null, InitRules.mergeBeadsGitignore(created), "complete .beads/.gitignore is idempotent");

		final appended = InitRules.mergeBeadsGitignore("# custom\nmy-file\n");
		assertTrue(appended != null && appended.indexOf("my-file") >= 0 && appended.indexOf("embeddeddolt/") >= 0,
			"existing .beads/.gitignore preserves custom lines and appends missing");

		final projGi = InitRules.mergeProjectGitignore("node_modules/\n");
		assertTrue(projGi != null && projGi.indexOf(InitRules.PROJECT_GITIGNORE_HEADER) >= 0 && projGi.indexOf("*.gate.lock*") >= 0,
			"project .gitignore adds managed section");
		assertEqual(null, InitRules.mergeProjectGitignore(projGi), "project .gitignore merge is idempotent");

		final stripped = InitRules.stripBeadsProjectGitignoreSection(projGi);
		assertTrue(stripped.changed && !stripped.removeFile, "strip removes managed section and preserves user lines");
		assertTrue(stripped.content.indexOf("node_modules/") >= 0 && stripped.content.indexOf(InitRules.PROJECT_GITIGNORE_HEADER) < 0,
			"user content intact, managed header gone");

		final onlyBeadsGi = InitRules.mergeProjectGitignore(null);
		final strippedEmpty = InitRules.stripBeadsProjectGitignoreSection(onlyBeadsGi);
		assertTrue(strippedEmpty.changed && strippedEmpty.removeFile, "strip removes file when only beads section existed");

		final excl = InitRules.mergeExcludePatterns("", InitRules.STEALTH_EXCLUDE_HEADER, InitRules.STEALTH_EXCLUDE_PATTERNS);
		assertEqual(2, excl.added.length, "stealth exclude adds both patterns");
		final excl2 = InitRules.mergeExcludePatterns(excl.content, InitRules.STEALTH_EXCLUDE_HEADER, InitRules.STEALTH_EXCLUDE_PATTERNS);
		assertEqual(0, excl2.added.length, "stealth exclude is idempotent");
	}

	/** Verifies `config.yaml` rendering, YAML key upsert, and `metadata.json` rendering. */
	static function testConfigYamlAndMetadataRendering():Void {
		final yaml = InitRules.renderInitConfigYaml("demo", false);
		assertTrue(yaml.indexOf("# no-db: false") >= 0 && yaml.indexOf("# issue-prefix:") >= 0, "default config.yaml keeps keys commented");

		final stealthYaml = InitRules.upsertYamlKey(yaml, "no-git-ops", "true");
		assertTrue(stealthYaml.indexOf("\nno-git-ops: true\n") >= 0, "upsert top-level no-git-ops");
		final stealthYaml2 = InitRules.upsertYamlKey(stealthYaml, "no-git-ops", "false");
		assertTrue(stealthYaml2.indexOf("\nno-git-ops: false\n") >= 0 && stealthYaml2.indexOf("no-git-ops: true") < 0,
			"upsert replaces existing top-level key");

		final agentsYaml = InitRules.upsertYamlKey(stealthYaml, "agents.file", '"BEADS.md"');
		assertTrue(agentsYaml.indexOf("agents:\n  file: \"BEADS.md\"\n") >= 0, "upsert dotted agents.file");

		final existing = new Map<String, String>();
		existing.set("deletions_retention_days", "30");
		final meta = InitRules.renderEmbeddedMetadataJson("demo", "11111111-2222-4333-8444-555555555555", existing);
		assertTrue(meta.indexOf('"database": "dolt"') >= 0, "metadata database field");
		assertTrue(meta.indexOf('"backend": "dolt"') >= 0, "metadata backend field");
		assertTrue(meta.indexOf('"dolt_mode": "embedded"') >= 0, "metadata dolt_mode embedded");
		assertTrue(meta.indexOf('"dolt_database": "demo"') >= 0, "metadata dolt_database");
		assertTrue(meta.indexOf('"project_id": "11111111-2222-4333-8444-555555555555"') >= 0, "metadata project_id");
		assertTrue(meta.indexOf('"deletions_retention_days": 30') >= 0, "metadata preserves existing retention days");
	}

	/** Verifies `AGENTS.md` section rendering, SHA-256 marker parsing, no-remote push stripping, and full-profile preservation. */
	static function testAgentsSectionRenderingAndPreservation():Void {
		final secWithRemote = InitRules.renderAgentsSection("minimal", {hasRemote: true, noPush: false});
		assertTrue(secWithRemote.indexOf("<!-- BEGIN BEADS INTEGRATION v:1 profile:minimal hash:") == 0, "minimal marker header");
		assertTrue(secWithRemote.indexOf("   bd dolt push\n") >= 0, "remote mode keeps bd dolt push");

		final secLocalOnly = InitRules.renderAgentsSection("minimal", {hasRemote: false, noPush: false});
		assertTrue(secLocalOnly.indexOf("   bd dolt push\n") < 0, "local-only strips bd dolt push");

		final meta = InitRules.parseAgentsMarker(secLocalOnly);
		assertTrue(meta != null && meta.version == 1 && meta.profile == "minimal" && meta.hash.length == 8, "parsed marker metadata");

		// Creating fresh AGENTS.md defaults to minimal profile.
		final fresh = InitRules.applyAgentsUpdate(null, null, "", {hasRemote: false, noPush: false});
		assertTrue(fresh.ok && fresh.created && fresh.changed, "fresh AGENTS.md created");
		assertTrue(fresh.content.indexOf("profile:minimal") >= 0, "fresh AGENTS.md uses minimal profile");

		// Existing full profile is preserved when minimal is requested.
		final fullFile = "# Notes\n\n" + InitRules.renderAgentsSection("full", {hasRemote: false, noPush: false});
		final preserved = InitRules.applyAgentsUpdate(fullFile, null, "minimal", {hasRemote: false, noPush: false});
		assertTrue(preserved.ok && preserved.preservedFull && !preserved.changed, "full profile preserved and idempotent");

		// Malformed markers fail cleanly.
		switch InitRules.replaceAgentsSection("<!-- BEGIN BEADS INTEGRATION -->\nno end", "minimal", {hasRemote: false, noPush: false}) {
			case AgentsMalformed(_):
				passed++;
			case _:
				fail("expected AgentsMalformed on missing END marker");
		}
	}

	/** Verifies `BootstrapPlan` JSON serialization (`omitempty`), git code-repo URL detection, and help output. */
	static function testBootstrapPlanRulesAndJson():Void {
		assertTrue(InitRules.isGitCodeRepoUrl("https://github.com/org/repo.git"), "github .git is code repo");
		assertTrue(InitRules.isGitCodeRepoUrl("git@gitlab.com:org/repo"), "gitlab scp is code repo");
		assertFalse(InitRules.isGitCodeRepoUrl("dolthub://org/db"), "dolthub is not code repo");
		assertFalse(InitRules.isGitCodeRepoUrl("file:///tmp/remote"), "file:// is not code repo");
		assertEqual("github.com", InitRules.urlHostname("git@github.com:org/repo"), "scp hostname extraction");

		final plan:BootstrapPlan = {
			action: "jsonl-import",
			reason: "Git-tracked issues.jsonl found",
			beadsDir: "/repo/.beads",
			database: "demo",
			syncRemote: "",
			backupDir: "",
			jsonlFile: "/repo/.beads/issues.jsonl",
			hasExisting: false
		};
		final json = InitView.renderBootstrapPlanJson(plan, false);
		assertTrue(json.indexOf('"action": "jsonl-import"') >= 0, "plan JSON action");
		assertTrue(json.indexOf('"jsonl_file": "/repo/.beads/issues.jsonl"') >= 0, "plan JSON includes non-empty jsonl_file");
		assertTrue(json.indexOf('"sync_remote"') < 0, "plan JSON omits empty sync_remote");
		assertTrue(json.indexOf('"backup_dir"') < 0, "plan JSON omits empty backup_dir");
		assertTrue(json.indexOf('"has_existing": false') >= 0, "plan JSON has_existing boolean");

		final envJson = InitView.renderBootstrapPlanJson(plan, true);
		assertTrue(envJson.indexOf('"schema_version": 1') >= 0, "envelope JSON includes schema_version");

		final noWs = InitView.renderNoWorkspaceBootstrapJson("no workspace", "run bd init", false);
		assertTrue(noWs.indexOf('"action": "none"') >= 0 && noWs.indexOf('"suggestion": "run bd init"') >= 0, "no-workspace JSON");

		assertTrue(InitView.initHelp("Global Flags:\n").indexOf("--reinit-local") >= 0, "initHelp lists --reinit-local");
		assertTrue(InitView.bootstrapHelp("Global Flags:\n").indexOf("--dry-run") >= 0, "bootstrapHelp lists --dry-run");
	}

	/** Verifies the compile-time macro embeds all 65 main + 24 ignored upstream migrations with valid SHA-256 hashes. */
	static function testEmbeddedSchemaMigrationsMacro():Void {
		final main = SchemaMigrationEmbed.loadMainMigrations();
		final ignored = SchemaMigrationEmbed.loadIgnoredMigrations();
		assertEqual(65, main.length, "65 main schema migrations embedded (v1..v65)");
		assertEqual(24, ignored.length, "24 ignored schema migrations embedded (v1..v24)");
		assertEqual(1, main[0].version, "first main migration is v1");
		assertEqual(65, main[main.length - 1].version, "last main migration is v65");
		assertEqual(1, ignored[0].version, "first ignored migration is v1");
		assertEqual(24, ignored[ignored.length - 1].version, "last ignored migration is v24");
		for (i in 0...main.length) {
			assertEqual(i + 1, main[i].version, 'main migration index $i has contiguous version');
			assertTrue(main[i].sql.length > 0, 'main migration ${main[i].name} has SQL');
			assertEqual(64, main[i].contentHash.length, 'main migration ${main[i].name} has 64-hex SHA-256');
		}
		for (i in 0...ignored.length) {
			assertEqual(i + 1, ignored[i].version, 'ignored migration index $i has contiguous version');
			assertTrue(ignored[i].sql.length > 0, 'ignored migration ${ignored[i].name} has SQL');
			assertEqual(64, ignored[i].contentHash.length, 'ignored migration ${ignored[i].name} has 64-hex SHA-256');
		}
		// Migration 0062 invokes CALL DOLT_COMMIT and must be flagged hasCall=true.
		assertTrue(main[61].hasCall, "migration 0062 flagged hasCall=true");
	}

	/** Clones `base` overriding selected typed fields for concise flag-validation test cases. */
	static function cloneFlags(base:InitFlagValidationInput, overrides:InitFlagValidationOverrides):InitFlagValidationInput {
		return {
			backend: overrides.backend != null ? overrides.backend : base.backend,
			database: overrides.database != null ? overrides.database : base.database,
			role: overrides.role != null ? overrides.role : base.role,
			agentsProfile: overrides.agentsProfile != null ? overrides.agentsProfile : base.agentsProfile,
			agentsFile: overrides.agentsFile != null ? overrides.agentsFile : base.agentsFile,
			contributor: overrides.contributor != null ? overrides.contributor : base.contributor,
			team: overrides.team != null ? overrides.team : base.team,
			remote: overrides.remote != null ? overrides.remote : base.remote,
			remoteChanged: overrides.remoteChanged != null ? overrides.remoteChanged : base.remoteChanged,
			server: overrides.server != null ? overrides.server : base.server,
			serverHost: overrides.serverHost != null ? overrides.serverHost : base.serverHost,
			serverPort: overrides.serverPort != null ? overrides.serverPort : base.serverPort,
			serverPortChanged: overrides.serverPortChanged != null ? overrides.serverPortChanged : base.serverPortChanged,
			serverSocket: overrides.serverSocket != null ? overrides.serverSocket : base.serverSocket,
			serverSocketChanged: overrides.serverSocketChanged != null ? overrides.serverSocketChanged : base.serverSocketChanged,
			serverUser: overrides.serverUser != null ? overrides.serverUser : base.serverUser,
			serverTls: overrides.serverTls != null ? overrides.serverTls : base.serverTls,
			sharedServer: overrides.sharedServer != null ? overrides.sharedServer : base.sharedServer,
			external: overrides.external != null ? overrides.external : base.external,
			debug: overrides.debug != null ? overrides.debug : base.debug,
			proxiedServer: overrides.proxiedServer != null ? overrides.proxiedServer : base.proxiedServer,
			teamServer: overrides.teamServer != null ? overrides.teamServer : base.teamServer,
			proxiedServerFlagUsed: overrides.proxiedServerFlagUsed != null ? overrides.proxiedServerFlagUsed : base.proxiedServerFlagUsed,
			removedFlagValues: overrides.removedFlagValues != null ? overrides.removedFlagValues : base.removedFlagValues,
			nonInteractive: overrides.nonInteractive != null ? overrides.nonInteractive : base.nonInteractive,
			envServerMode: overrides.envServerMode != null ? overrides.envServerMode : base.envServerMode,
			envSharedServer: overrides.envSharedServer != null ? overrides.envSharedServer : base.envSharedServer,
			envProxiedServer: overrides.envProxiedServer != null ? overrides.envProxiedServer : base.envProxiedServer,
			configDoltHost: overrides.configDoltHost != null ? overrides.configDoltHost : base.configDoltHost,
			envDoltHost: overrides.envDoltHost != null ? overrides.envDoltHost : base.envDoltHost,
			configDoltPort: overrides.configDoltPort != null ? overrides.configDoltPort : base.configDoltPort,
			envDoltPort: overrides.envDoltPort != null ? overrides.envDoltPort : base.envDoltPort,
			userConfigDisplayPath: overrides.userConfigDisplayPath != null ? overrides.userConfigDisplayPath : base.userConfigDisplayPath
		};
	}

	/** Asserts that `validateInitFlags` returned `InitFlagsValid`. */
	static function assertValid(result:InitFlagValidationResult, label:String):Void {
		switch result {
			case InitFlagsValid:
				passed++;
			case InitFlagsInvalid(message):
				fail('$label: expected valid, got invalid: $message');
		}
	}

	/** Asserts that `validateInitFlags` returned `InitFlagsInvalid` and returns its error text. */
	static function expectInvalid(result:InitFlagValidationResult, label:String):String {
		return switch result {
			case InitFlagsInvalid(message):
				passed++;
				message;
			case InitFlagsValid:
				fail('$label: expected invalid, got valid');
				"";
		};
	}

	/** Asserts strict equality between `expected` and `actual`. */
	static function assertEqual<T>(expected:T, actual:T, label:String):Void {
		if (expected != actual)
			fail('$label: expected $expected, got $actual');
		passed++;
	}

	/** Asserts that `cond` is true. */
	static function assertTrue(cond:Bool, label:String):Void {
		if (!cond)
			fail('$label: expected true');
		passed++;
	}

	/** Asserts that `cond` is false. */
	static function assertFalse(cond:Bool, label:String):Void {
		if (cond)
			fail('$label: expected false');
		passed++;
	}

	/** Prints a failure diagnostic to stderr and exits with code 1. */
	static function fail(message:String):Void {
		Sys.stderr().writeString('FAIL: $message\n');
		Sys.exit(1);
	}
}
