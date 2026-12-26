import beadshx.cli.CommandRegistry.OWNED_COMMANDS;
import beadshx.cli.CommandRegistry.acceptsCommandName;
import beadshx.cli.ContextView.ContextInfoData;
import beadshx.cli.ContextView.applyContextBackendIdentity;
import beadshx.cli.ContextView.contextHelp;
import beadshx.cli.ContextView.renderContextErrorJson;
import beadshx.cli.ContextView.renderContextHuman;
import beadshx.cli.ContextView.renderContextJson;
import beadshx.cli.PrimeRenderer.AgentProfile;
import beadshx.cli.PrimeRenderer.BEADS_INTEGRATION_MARKER;
import beadshx.cli.PrimeRenderer.PRIME_DIVERGENCE_NOTE;
import beadshx.cli.PrimeRenderer.PRIME_TRUNCATION_DIRECTIVE;
import beadshx.cli.PrimeRenderer.PrimeRenderInputs;
import beadshx.cli.PrimeRenderer.evaluatePrimeDivergence;
import beadshx.cli.PrimeRenderer.extractMemoriesFromConfig;
import beadshx.cli.PrimeRenderer.formatPrimeMemoryTimeout;
import beadshx.cli.PrimeRenderer.isMcpActiveFromSettingsJson;
import beadshx.cli.PrimeRenderer.parsePrimeTimeoutMillis;
import beadshx.cli.PrimeRenderer.primeHelp;
import beadshx.cli.PrimeRenderer.primeMemoryCapNote;
import beadshx.cli.PrimeRenderer.renderPrimeCliContext;
import beadshx.cli.PrimeRenderer.renderPrimeDoltSyncBullets;
import beadshx.cli.PrimeRenderer.renderPrimeHookJson;
import beadshx.cli.PrimeRenderer.renderPrimeMcpContext;
import beadshx.cli.PrimeRenderer.renderPrimeMemories;
import beadshx.cli.PrimeRenderer.renderPrimeMemoriesOnly;
import beadshx.cli.PrimeRenderer.renderRedirectNotice;
import beadshx.cli.PrimeRenderer.resolveAgentProfile;
import beadshx.cli.PrimeRenderer.resolvePrimeMemoryCaps;
import beadshx.cli.PrimeRenderer.truncateUtf8Bytes;
import beadshx.cli.RulesAnalyzer.auditParsedRules;
import beadshx.cli.RulesAnalyzer.compactRules;
import beadshx.cli.RulesAnalyzer.detectContradictions;
import beadshx.cli.RulesAnalyzer.emptyMissingDirAuditResult;
import beadshx.cli.RulesAnalyzer.extractKeywords;
import beadshx.cli.RulesAnalyzer.findGroupLabel;
import beadshx.cli.RulesAnalyzer.findMergeCandidates;
import beadshx.cli.RulesAnalyzer.formatFloat2;
import beadshx.cli.RulesAnalyzer.formatJsonFloat;
import beadshx.cli.RulesAnalyzer.jaccardSimilarity;
import beadshx.cli.RulesAnalyzer.parseRuleContent;
import beadshx.cli.RulesAnalyzer.quoteGoString;
import beadshx.cli.RulesAnalyzer.roundTo2;
import beadshx.cli.RulesAnalyzer.titleCase;
import beadshx.cli.RulesView.renderRulesAuditHuman;
import beadshx.cli.RulesView.renderRulesAuditJson;
import beadshx.cli.RulesView.renderRulesCompactAutoBlockHuman;
import beadshx.cli.RulesView.renderRulesCompactAutoJson;
import beadshx.cli.RulesView.renderRulesCompactGroupHuman;
import beadshx.cli.RulesView.renderRulesCompactGroupJson;
import beadshx.cli.RulesView.renderRulesCompactNoCandidatesJson;
import beadshx.cli.RulesView.renderTabwriterTable;
import beadshx.cli.RulesView.rulesAuditHelp;
import beadshx.cli.RulesView.rulesCompactHelp;
import beadshx.cli.RulesView.rulesGroupHelp;
import beadshx.store.PrimeMemoryAccess;
import beadshx.store.PrimeMemoryAccess.PrimeMemoryReadOutcome;
import beadshx.store.JsonValue;
import haxe.Json;
import haxe.io.Bytes;

/**
	Pure target-neutral `--interp` contract suite for `PrimeRenderer`, `ContextView`,
	`RulesAnalyzer`, `RulesView`, and `PrimeMemoryAccess` (`beadshx-m10-07`).

	Pins upstream `cmd/bd/prime.go`, `cmd/bd/prime_divergence.go`,
	`cmd/bd/context_cmd.go`, `cmd/bd/rules.go`, `internal/config/agent_profile.go`,
	and `internal/storage/memoryops/memories.go` rules without invoking Go builds
	or touching disk state.
**/
class Main {
	static var passed:Int = 0;

	static function main():Void {
		testCommandRegistryMembership();
		testPrimeAgentProfiles();
		testPrimeMemoryExtractionAndCaps();
		testPrimeMemoryRenderingAndTruncation();
		testPrimeTimeoutParsingAndBanner();
		testPrimeModesAndRedirects();
		testPrimeHookJsonAndMcpDetection();
		testPrimeDivergenceDecision();
		testPrimeMemoryAccessDefault();
		testContextIdentityAndRendering();
		testRulesParsing();
		testRulesKeywordsAndJaccard();
		testRulesContradictions();
		testRulesMergeClustering();
		testRulesCompaction();
		testRulesAuditAndViews();
		testHelpPages();
		Sys.println('prime_context_rules: ${passed} assertions passed');
	}

	static function assertTrue(condition:Bool, label:String):Void {
		if (!condition)
			throw 'FAIL: ${label}';
		passed++;
	}

	static function assertEqual<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw 'FAIL: ${label}\n  expected: ${Std.string(expected)}\n  actual:   ${Std.string(actual)}';
		passed++;
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		if (haystack.indexOf(needle) < 0)
			throw 'FAIL: ${label}\n  missing substring: ${needle}\n  in:\n${haystack}';
		passed++;
	}

	static function assertNotContains(haystack:String, needle:String, label:String):Void {
		if (haystack.indexOf(needle) >= 0)
			throw 'FAIL: ${label}\n  unexpected substring: ${needle}';
		passed++;
	}

	static function assertNear(actual:Float, expected:Float, eps:Float, label:String):Void {
		if (Math.abs(actual - expected) > eps)
			throw 'FAIL: ${label}\n  expected: ${expected} (±${eps})\n  actual:   ${actual}';
		passed++;
	}

	static function testCommandRegistryMembership():Void {
		for (path in ["context", "prime", "rules", "rules audit", "rules compact"])
			assertTrue(OWNED_COMMANDS.contains(path), 'OWNED_COMMANDS contains ${path}');
		assertTrue(acceptsCommandName("prime"), "accepts prime");
		assertTrue(acceptsCommandName("context"), "accepts context");
		assertTrue(acceptsCommandName("rules"), "accepts rules");
	}

	static function testPrimeAgentProfiles():Void {
		final empty = resolveAgentProfile("");
		assertEqual(empty.profile, ProfileConservative, "empty profile defaults to conservative");
		assertEqual(empty.warning, null, "empty profile emits no warning");

		final min = resolveAgentProfile("  Minimal ");
		assertEqual(min.profile, ProfileMinimal, "case-insensitive minimal profile");
		assertEqual(min.warning, null, "minimal emits no warning");

		final tm = resolveAgentProfile("TEAM-MAINTAINER");
		assertEqual(tm.profile, ProfileTeamMaintainer, "case-insensitive team-maintainer profile");
		assertEqual(tm.warning, null, "team-maintainer emits no warning");

		final bad = resolveAgentProfile("autonomous");
		assertEqual(bad.profile, ProfileConservative, "invalid profile falls back to conservative");
		assertContains(bad.warning, 'Warning: invalid agent.profile "autonomous" in config', "invalid profile emits upstream warning");
	}

	static function testPrimeMemoryExtractionAndCaps():Void {
		final memories = extractMemoriesFromConfig([
			{key: "issue_prefix", value: "bd"},
			{key: "kv.memory.alpha", value: "First insight"},
			{key: "kv.memory.beta", value: "Second insight"},
			{key: "kv.other.key", value: "ignored"}
		]);
		assertEqual(memories.get("alpha"), "First insight", "extracts kv.memory.alpha");
		assertEqual(memories.get("beta"), "Second insight", "extracts kv.memory.beta");
		assertEqual(memories.get("issue_prefix"), null, "ignores non-memory keys");
		assertEqual(memories.get("key"), null, "ignores kv.other.* keys");

		final fromConfig = resolvePrimeMemoryCaps(0, false, 5, 0, false, 1200);
		assertEqual(fromConfig.maxCount, 5, "uses config max-memories when flag unset");
		assertEqual(fromConfig.maxChars, 1200, "uses config max-memory-chars when flag unset");

		final explicitZero = resolvePrimeMemoryCaps(0, true, 5, 0, true, 1200);
		assertEqual(explicitZero.maxCount, 0, "explicit --max-memories=0 overrides config to unlimited");
		assertEqual(explicitZero.maxChars, 0, "explicit --max-memory-chars=0 overrides config to unlimited");

		final clamped = resolvePrimeMemoryCaps(-3, true, 5, -10, true, 1200);
		assertEqual(clamped.maxCount, 0, "negative max-memories clamps to 0");
		assertEqual(clamped.maxChars, 0, "negative max-memory-chars clamps to 0");
	}

	static function testPrimeMemoryRenderingAndTruncation():Void {
		// UTF-8 safe byte truncation (`truncate`, cmd/bd/worktree_cmd.go:2320-2342).
		assertEqual(truncateUtf8Bytes("hello", 10), "hello", "no truncation when within budget");
		assertEqual(truncateUtf8Bytes("hello world", 8), "hello...", "ASCII truncation appends ellipsis");
		assertEqual(truncateUtf8Bytes("abcdef", 3), "abc", "maxLen <= 3 truncates without ellipsis");
		assertEqual(truncateUtf8Bytes("abcdef", 0), "", "maxLen 0 returns empty");
		final multiByte = "aé🚀b"; // 1 + 2 + 4 + 1 = 8 bytes
		final cut = truncateUtf8Bytes(multiByte, 6); // budget 3 bytes + "..." -> "aé..." (3 bytes + 3 = 6)
		assertEqual(cut, "aé...", "UTF-8 truncation does not split 4-byte emoji");
		assertTrue(Bytes.ofString(cut).length <= 6, "UTF-8 truncated byte count stays within maxLen");

		final empty = new Map<String, String>();
		assertEqual(renderPrimeMemories(empty, false, 0, 0), "", "empty map renders empty string");
		assertContains(renderPrimeMemoriesOnly(""), "No memories stored.", "empty memories-only shows helper text");

		final mems = new Map<String, String>();
		mems.set("z-last", "Last value");
		mems.set("a-first", "First value\nline two");
		mems.set("m-middle", "Middle value");

		final uncappedCli = renderPrimeMemories(mems, false, 0, 0);
		assertContains(uncappedCli, "## Persistent Memories (3)", "CLI uncapped header shows count");
		assertTrue(uncappedCli.indexOf("### a-first") < uncappedCli.indexOf("### m-middle"), "alphabetical ordering a < m");
		assertTrue(uncappedCli.indexOf("### m-middle") < uncappedCli.indexOf("### z-last"), "alphabetical ordering m < z");
		assertNotContains(uncappedCli, "not shown", "uncapped omits elision banner");

		final countCapped = renderPrimeMemories(mems, false, 2, 0);
		assertContains(countCapped, "## Persistent Memories (showing 2 of 3, alphabetical)", "CLI count-capped header");
		assertContains(countCapped, "> 1 more memories are not shown here (capped by max-memories=2).", "CLI count-cap banner names binding cap");
		assertNotContains(countCapped, "### z-last", "elided entry absent");

		final charCappedAlwaysOne = renderPrimeMemories(mems, false, 0, 1);
		assertContains(charCappedAlwaysOne, "## Persistent Memories (showing 1 of 3, alphabetical)",
			"always emits at least 1 memory even if first exceeds budget");
		assertContains(charCappedAlwaysOne, "(capped by max-memory-chars=1)", "char-cap banner names only char cap");
		assertContains(charCappedAlwaysOne, "### a-first", "first memory emitted");
		assertNotContains(charCappedAlwaysOne, "### m-middle", "second memory elided");

		final compactCapped = renderPrimeMemories(mems, true, 1, 5000);
		assertContains(compactCapped, "## Memories (showing 1 of 3)\n", "MCP compact capped header");
		assertContains(compactCapped, "- 2 more not shown (capped by max-memories=1)", "MCP banner only names firing cap");
		assertContains(compactCapped, "- **a-first**: First value line two\n", "MCP flattens newlines to spaces");

		assertEqual(primeMemoryCapNote(3, 500), "capped by max-memories=3, max-memory-chars=500", "dual cap note formatting");
		assertContains(renderPrimeMemoriesOnly(uncappedCli), PRIME_TRUNCATION_DIRECTIVE, "memories-only prepends truncation directive");
	}

	static function testPrimeTimeoutParsingAndBanner():Void {
		assertEqual(parsePrimeTimeoutMillis(""), 10000, "empty timeout defaults to 10s");
		assertEqual(parsePrimeTimeoutMillis("5"), 5000, "bare seconds parse as seconds");
		assertEqual(parsePrimeTimeoutMillis("250ms"), 250, "ms duration parses");
		assertEqual(parsePrimeTimeoutMillis("1m30s"), 90000, "compound Go duration parses");
		assertEqual(parsePrimeTimeoutMillis("0s"), 10000, "zero duration falls back to 10s");
		assertEqual(parsePrimeTimeoutMillis("-5s"), 10000, "negative duration falls back to 10s");
		assertEqual(parsePrimeTimeoutMillis("nonsense"), 10000, "invalid duration falls back to 10s");

		final cliTimeout = formatPrimeMemoryTimeout(false, "5s");
		assertContains(cliTimeout, "## Persistent Memories\n\nSkipped: timed out after 5s opening beads storage.", "CLI timeout banner");
		final mcpTimeout = formatPrimeMemoryTimeout(true, "250ms");
		assertContains(mcpTimeout, "## Memories\n- Skipped: timed out after 250ms opening beads storage.", "MCP timeout banner");
	}

	static function testPrimeModesAndRedirects():Void {
		assertEqual(renderRedirectNotice(false, "/target", true), "", "non-redirected renders empty");
		assertContains(renderRedirectNotice(true, "/shared/.beads", true), "> ⚠️ **Redirected**: Local .beads → /shared/.beads", "CLI redirect notice");
		assertContains(renderRedirectNotice(true, "/shared/.beads", false), "**Note**: Beads redirected to /shared/.beads", "MCP redirect notice");

		assertEqual(renderPrimeDoltSyncBullets(false, true), "", "no dolt sync bullets when unconfigured");
		assertTrue(renderPrimeDoltSyncBullets(true, true).indexOf("bd dolt push") < renderPrimeDoltSyncBullets(true, true).indexOf("bd dolt pull"),
			"pushFirst orders push before pull");
		assertTrue(renderPrimeDoltSyncBullets(true, false).indexOf("bd dolt pull") < renderPrimeDoltSyncBullets(true, false).indexOf("bd dolt push"),
			"pull-first orders pull before push");

		final base:PrimeRenderInputs = {
			stealthMode: false,
			ephemeral: false,
			noPush: false,
			localOnly: false,
			doltSync: false,
			profile: ProfileConservative,
			isRedirected: false,
			redirectTargetDir: "",
			memories: ""
		};

		final cliDefault = renderPrimeCliContext(base);
		assertTrue(StringTools.startsWith(cliDefault, PRIME_TRUNCATION_DIRECTIVE), "CLI output begins with truncation directive");
		assertContains(cliDefault, "# Beads Workflow Context", "CLI title");
		assertContains(cliDefault, "**Policy:** Conservative is the default.", "default conservative policy");
		assertNotContains(cliDefault, "bd dolt push", "no dolt push bullet without sync remote");

		final cliDoltSync = renderPrimeCliContext({
			stealthMode: false,
			ephemeral: false,
			noPush: false,
			localOnly: false,
			doltSync: true,
			profile: ProfileTeamMaintainer,
			isRedirected: false,
			redirectTargetDir: "",
			memories: ""
		});
		assertContains(cliDoltSync, "agent.profile=team-maintainer is active", "team-maintainer close note");
		assertContains(cliDoltSync, "bd dolt push\ngit push", "team-maintainer completing workflow includes dolt push");

		final cliStealth = renderPrimeCliContext({
			stealthMode: true,
			ephemeral: false,
			noPush: false,
			localOnly: false,
			doltSync: true,
			profile: ProfileTeamMaintainer,
			isRedirected: false,
			redirectTargetDir: "",
			memories: ""
		});
		assertContains(cliStealth, "Git workflow: stealth mode (no git ops)", "stealth overrides profile");
		assertNotContains(cliStealth, "git push", "stealth omits git push");

		final cliLocalMaint = renderPrimeCliContext({
			stealthMode: false,
			ephemeral: false,
			noPush: false,
			localOnly: true,
			doltSync: false,
			profile: ProfileTeamMaintainer,
			isRedirected: false,
			redirectTargetDir: "",
			memories: ""
		});
		assertContains(cliLocalMaint, "team-maintainer: commit local changes; do not push or run remote sync", "local-only team-maintainer");

		final cliEphemeral = renderPrimeCliContext({
			stealthMode: false,
			ephemeral: true,
			noPush: false,
			localOnly: false,
			doltSync: true,
			profile: ProfileConservative,
			isRedirected: false,
			redirectTargetDir: "",
			memories: ""
		});
		assertContains(cliEphemeral, "This is an ephemeral branch (no upstream).", "ephemeral branch note");
		assertContains(cliEphemeral, "bd dolt pull                # Pull latest beads from main", "ephemeral dolt pull step");

		final cliNoPush = renderPrimeCliContext({
			stealthMode: false,
			ephemeral: false,
			noPush: true,
			localOnly: false,
			doltSync: false,
			profile: ProfileConservative,
			isRedirected: false,
			redirectTargetDir: "",
			memories: ""
		});
		assertContains(cliNoPush, "Push disabled via config.", "no-push note");

		final mcpMaint = renderPrimeMcpContext({
			stealthMode: false,
			ephemeral: false,
			noPush: false,
			localOnly: false,
			doltSync: true,
			profile: ProfileTeamMaintainer,
			isRedirected: true,
			redirectTargetDir: "/tmp/shared/.beads",
			memories: "\n## Memories\n- **k**: v\n"
		});
		assertContains(mcpMaint, "# Beads Issue Tracker Active", "MCP header");
		assertContains(mcpMaint, "**Note**: Beads redirected to /tmp/shared/.beads", "MCP redirect notice");
		assertContains(mcpMaint, "commit, bd dolt push, and git push as part of routine work", "MCP team-maintainer with doltSync");
		assertContains(mcpMaint, "Start: Check `ready` tool for available work.", "MCP footer");
	}

	static function testPrimeHookJsonAndMcpDetection():Void {
		final hook = renderPrimeHookJson("hello <world> & friends");
		assertTrue(StringTools.endsWith(hook, "\n"), "hook JSON ends with newline");
		assertEqual(hook.split("\n").length, 2, "hook JSON is single-line compact");
		assertContains(hook, '"hookEventName":"SessionStart"', "hookEventName is SessionStart");
		assertContains(hook, '\\u003cworld\\u003e \\u0026 friends', "hook JSON escapes HTML chars like Go encoding/json");
		assertNotContains(hook, "schema_version", "hook JSON omits schema_version");
		assertTrue(JsonValue.parse(hook, "hook").match(Success(_)), "hook JSON is valid JSON");
		assertContains(hook, '"additionalContext":"hello \\u003cworld\\u003e \\u0026 friends"', "hook JSON encodes additionalContext");

		assertTrue(isMcpActiveFromSettingsJson('{"mcpServers":{"beads":{"command":"bd"}}}'), "detects exact beads key");
		assertTrue(isMcpActiveFromSettingsJson('{"mcpServers":{"My-Beads-Server":{}}}'), "detects case-insensitive substring");
		assertTrue(!isMcpActiveFromSettingsJson('{"mcpServers":{"other":{}}}'), "ignores unrelated MCP servers");
		assertTrue(!isMcpActiveFromSettingsJson('{"mcpServers":[]}'), "ignores non-object mcpServers");
		assertTrue(!isMcpActiveFromSettingsJson("not json"), "ignores corrupt settings JSON");
	}

	static function testPrimeDivergenceDecision():Void {
		final managed = '# Guide\n<!-- ${BEADS_INTEGRATION_MARKER} -->\n';
		final unmanaged = '# Plain doc\n';
		assertEqual(evaluatePrimeDivergence(true, true, true, true, false, false, false, managed, managed), PRIME_DIVERGENCE_NOTE,
			"independent regular managed files emit divergence note");
		assertEqual(evaluatePrimeDivergence(true, false, true, true, false, false, false, managed, managed), "", "missing CLAUDE.md emits empty");
		assertEqual(evaluatePrimeDivergence(true, true, true, true, true, false, false, managed, managed), "", "symlink AGENTS.md emits empty");
		assertEqual(evaluatePrimeDivergence(true, true, true, true, false, true, false, managed, managed), "", "symlink CLAUDE.md emits empty");
		assertEqual(evaluatePrimeDivergence(true, true, true, true, false, false, true, managed, managed), "", "hardlinked same-inode files emit empty");
		assertEqual(evaluatePrimeDivergence(true, true, false, true, false, false, false, managed, managed), "", "non-regular file emits empty");
		assertEqual(evaluatePrimeDivergence(true, true, true, true, false, false, false, managed, unmanaged), "", "missing marker in CLAUDE.md emits empty");
		assertEqual(evaluatePrimeDivergence(true, true, true, true, false, false, false, unmanaged, managed), "", "missing marker in AGENTS.md emits empty");
	}

	static function testPrimeMemoryAccessDefault():Void {
		final outcome = PrimeMemoryAccess.readMemories("/nonexistent", "", "");
		assertTrue(outcome.match(PrimeMemoriesUnavailable), "default portable PrimeMemoryAccess returns PrimeMemoriesUnavailable");
	}

	static function testContextIdentityAndRendering():Void {
		final doltId = applyContextBackendIdentity("dolt", "embedded", "beads");
		assertEqual(doltId.backend, "dolt", "dolt backend preserved");
		assertEqual(doltId.doltMode, "embedded", "dolt mode preserved");
		assertEqual(doltId.database, "beads", "dolt database preserved");

		final pgId = applyContextBackendIdentity("postgres", "embedded", "beads");
		assertEqual(pgId.backend, "postgres", "non-dolt backend preserved");
		assertEqual(pgId.doltMode, "", "non-dolt clears doltMode");
		assertEqual(pgId.database, "", "non-dolt clears database");

		final info:ContextInfoData = {
			beadsDir: "/repo/.beads",
			repoRoot: "/repo",
			cwdRepoRoot: "/worktree",
			isRedirected: true,
			isWorktree: true,
			backend: "dolt",
			doltMode: "server",
			serverHost: "127.0.0.1",
			serverPort: 3307,
			proxiedDir: "",
			database: "beads_test",
			dataDir: "/data/dolt",
			projectId: "proj-123",
			syncRemote: "https://example.invalid/dolt",
			syncGitRemote: "https://example.invalid/dolt",
			role: "maintainer",
			bdVersion: "1.2.1"
		};

		final human = renderContextHuman(info);
		assertContains(human, "bd version:     1.2.1\n\nRepository:\n", "human version header");
		assertContains(human, "  beads dir:    /repo/.beads\n", "human beads dir");
		assertContains(human, "  cwd repo:     /worktree\n", "human prints cwd repo when distinct from repo root");
		assertContains(human, "  redirected:   yes\n", "human redirected");
		assertContains(human, "  worktree:     yes\n", "human worktree");
		assertContains(human, "  role:         maintainer\n", "human role");
		assertContains(human, "  server:       127.0.0.1:3307\n", "human server host:port");
		assertContains(human, "  data dir:     /data/dolt\n", "human data dir");
		assertContains(human, "  project id:   proj-123\n", "human project id");
		assertContains(human, "\nSync:\n  remote:       https://example.invalid/dolt\n", "human sync section");

		final legacyJson = renderContextJson(info, false);
		assertTrue(legacyJson.indexOf('"backend"') < legacyJson.indexOf('"bd_version"'), "legacy context JSON sorts keys alphabetically");
		assertContains(legacyJson, '"schema_version": 1', "legacy context JSON includes schema_version");
		assertNotContains(legacyJson, '"proxied_dir"', "empty proxied_dir omitted");

		final envelopeJson = renderContextJson(info, true);
		assertTrue(envelopeJson.indexOf('"beads_dir"') < envelopeJson.indexOf('"repo_root"'), "envelope context JSON keeps struct order");
		assertTrue(envelopeJson.indexOf('"bd_version"') < envelopeJson.indexOf('"schema_version"'), "envelope places schema_version last");

		final errJson = renderContextErrorJson("cannot resolve repo context: no .beads directory found");
		assertEqual(JsonValue.rawTopLevelString(errJson, "error"), "cannot resolve repo context: no .beads directory found", "context error JSON message");
		assertContains(errJson, '"schema_version": 1', "context error JSON schema_version");
	}

	static function testRulesParsing():Void {
		final basic = parseRuleContent(".claude/rules/agent-commit.md", "agent-commit.md",
			"# Agent Commit Discipline\n\n**Do:** Always run unit tests before committing code.\n- Check git status carefully.\n\n**Don't:** Never push directly to main.\n");
		assertEqual(basic.title, "Agent Commit Discipline", "extracts H1 heading title");
		assertEqual(basic.doLines.length, 2, "extracts inline Do + continuation bullet");
		assertEqual(basic.doLines[0], "Always run unit tests before committing code.", "first Do directive");
		assertEqual(basic.doLines[1], "Check git status carefully.", "continuation bullet in Do");
		assertEqual(basic.dontLines.length, 1, "extracts Don't directive");
		assertEqual(basic.dontLines[0], "Never push directly to main.", "Don't text");
		assertTrue(basic.tokens > 0, "positive token estimate");

		// Fallback to filename when no H1 heading, and body fallback when no **Do:** / **Don't:**
		final fallback = parseRuleContent("rules/plain-rule.md", "plain-rule.md", "Plain body text without directives.\r\nSecond line.");
		assertEqual(fallback.title, "plain-rule", "missing heading falls back to filename stem");
		assertEqual(fallback.doLines.length, 0, "no Do lines");
		assertEqual(fallback.dontLines.length, 0, "no Don't lines");
		assertContains(fallback.body, "Plain body text", "populates body fallback");

		// Don't-before-Do ordering check (**Don't:** must not be misclassified as **Do:**)
		final dontOnly = parseRuleContent("rules/dont.md", "dont.md", "# Avoid Force\n**Don't:** Never skip hooks.\n");
		assertEqual(dontOnly.doLines.length, 0, "Don't marker not matched as Do");
		assertEqual(dontOnly.dontLines.length, 1, "Don't marker parsed into dontLines");
	}

	static function testRulesKeywordsAndJaccard():Void {
		final kw = extractKeywords(["Always run unit-tests x before committing in the repository"]);
		assertTrue(kw.contains("unit") && kw.contains("tests"), "splits hyphenated words into alphanumeric tokens");
		assertTrue(kw.contains("committing"), "keeps content word");
		assertTrue(!kw.contains("the"), "drops stop word 'the'");
		assertTrue(!kw.contains("in"), "drops stop word 'in'");
		assertTrue(!kw.contains("x"), "drops single-char token");
		assertTrue(!kw.contains("always"), "drops stop word 'always'");

		assertNear(jaccardSimilarity([], []), 0.0, 0.0001, "empty Jaccard is 0");
		assertNear(jaccardSimilarity(["a", "b"], ["a", "b"]), 1.0, 0.0001, "identical Jaccard is 1");
		assertNear(jaccardSimilarity(["a", "b", "c"], ["b", "c", "d"]), 0.5, 0.0001, "2/4 Jaccard is 0.5");
		assertEqual(roundTo2(0.6666), 0.67, "roundTo2 rounds half-up cleanly");
		assertEqual(formatFloat2(0.6), "0.60", "formatFloat2 formats two decimals");
		assertEqual(formatJsonFloat(0.60), "0.6", "formatJsonFloat trims trailing zero");
		assertEqual(formatJsonFloat(1.0), "1", "formatJsonFloat renders whole float cleanly");
		assertEqual(titleCase("agent commit workflow"), "Agent Commit Workflow", "titleCase capitalizes each word");
		assertEqual(quoteGoString('a "b"'), '"a \\"b\\""', "quoteGoString escapes quotes");
	}

	static function testRulesContradictions():Void {
		final r1 = parseRuleContent("a.md", "a.md", "# Commit Tests\n**Do:** Run pytest coverage suite before commit\n");
		final r2 = parseRuleContent("b.md", "b.md", "# Skip Tests\n**Don't:** Never skip pytest coverage suite before commit\n");
		final direct = detectContradictions([r1, r2], 0.3);
		assertEqual(direct.length, 1, "detects direct Do vs Don't contradiction");
		assertEqual(direct[0].ruleA, "a.md", "ruleA preserved");
		assertEqual(direct[0].ruleB, "b.md", "ruleB preserved");
		assertTrue(direct[0].scopeScore >= 0.3, "scopeScore meets >= 0.3 threshold");

		final r3 = parseRuleContent("c.md", "c.md", "# Verbose Output\n**Do:** Emit verbose diagnostic trace logs\n");
		final r4 = parseRuleContent("d.md", "d.md", "# Concise Output\n**Do:** Keep concise diagnostic trace logs\n");
		final antonyms = detectContradictions([r3, r4], 0.3);
		assertEqual(antonyms.length, 1, "detects Do vs Do antonym pair (verbose/concise)");
		assertContains(antonyms[0].tension, "verbose", "antonym tension mentions pair");

		final unrelated1 = parseRuleContent("u1.md", "u1.md", "# Gardening\n**Do:** Water tomatoes daily\n");
		final unrelated2 = parseRuleContent("u2.md", "u2.md", "# Astronomy\n**Don't:** Stare at solar eclipse\n");
		assertEqual(detectContradictions([unrelated1, unrelated2], 0.3).length, 0, "unrelated rules produce zero contradictions");
	}

	static function testRulesMergeClustering():Void {
		final r1 = parseRuleContent("a.md", "a.md", "# Dolt Server Config\n**Do:** Configure dolt server port timeout backup\n");
		final r2 = parseRuleContent("b.md", "b.md", "# Dolt Server Port\n**Do:** Configure dolt server port timeout recovery\n");
		final r3 = parseRuleContent("c.md", "c.md", "# UI Theme\n**Do:** Pick accessible color contrast palette\n");
		final candidates = findMergeCandidates([r1, r2, r3], 0.6);
		assertEqual(candidates.length, 1, "clusters similar rules into 1 group");
		assertEqual(candidates[0].rules.length, 2, "cluster has 2 similar rules");
		assertEqual(candidates[0].rules[0], "a.md", "cluster preserves rule order");
		assertEqual(candidates[0].rules[1], "b.md", "cluster includes second rule");
		assertTrue(candidates[0].score >= 0.6, "cluster score >= threshold");

		final label = findGroupLabel([r1, r2], [0, 1]);
		assertTrue(label != "", "group label derived from shared keywords");
	}

	static function testRulesCompaction():Void {
		switch compactRules([], "empty") {
			case Failure(msg):
				assertEqual(msg, "no rules to compact", "empty compactRules fails with upstream message");
			case Success(_):
				throw "FAIL: empty compactRules must fail";
		}

		final r1 = parseRuleContent("a.md", "a.md", "# First\n**Do:** Check status\n- Run tests\n**Don't:** Force push\n");
		final r2 = parseRuleContent("b.md", "b.md", "# Second\n**Do:** Check status\n- Format code\n**Don't:** Skip review\n");
		switch compactRules([r1, r2], "git hygiene") {
			case Failure(msg):
				throw 'FAIL: unexpected compactRules failure: ${msg}';
			case Success(merged):
				assertContains(merged, "# Git Hygiene\n", "merged title uses titleCase");
				assertContains(merged, "**Do:** Check status. Run tests. Format code\n", "deduplicates exact Do lines and joins with '. '");
				assertContains(merged, "**Don't:** Force push. Skip review\n", "merges Don't section joined with '. '");
				assertContains(merged, "\nSource rules: a.md, b.md\n", "lists source rules footer");
		}
	}

	static function testRulesAuditAndViews():Void {
		final missing = emptyMissingDirAuditResult();
		final missingJson = renderRulesAuditJson(missing, false);
		assertContains(missingJson, '"contradictions": null', "missing dir JSON encodes null contradictions");
		assertContains(missingJson, '"merge_candidates": null', "missing dir JSON encodes null merge_candidates");
		assertNotContains(missingJson, '"rules"', "missing dir JSON omits empty rules");

		final r1 = parseRuleContent("rules/a.md", "a.md", "# One\n**Do:** Run tests before commit\n");
		final r2 = parseRuleContent("rules/b.md", "b.md", "# Two\n**Don't:** Never skip tests before commit\n");
		final audit = auditParsedRules([r1, r2], 0.5);
		assertEqual(audit.totalRules, 2, "audit totalRules");
		assertTrue(audit.contradictions.length == 1, "audit finds contradiction");

		final human = renderRulesAuditHuman(".claude/rules/", 0.5, audit);
		assertContains(human, "Rules Audit — .claude/rules/\n", "audit human header");
		assertContains(human, "  Total rules:        2\n", "audit human total");
		assertContains(human, "Contradictions:\n", "audit human contradictions section");

		final auditJson = renderRulesAuditJson(audit, false);
		assertTrue(JsonValue.parse(auditJson, "audit").match(Success(_)), "audit JSON is valid JSON");
		assertContains(auditJson, '"total_rules": 2', "audit JSON total_rules");
		assertContains(auditJson, '"schema_version": 1', "audit JSON schema_version");

		final table = renderTabwriterTable([["  Rule A", "Rule B", "Tension"], ["  a.md", "b.md", "conflict"]], 2, 2);
		assertContains(table, "  Rule A  Rule B  Tension\n", "tabwriter pads columns with 2 spaces");
		assertContains(table, "  a.md    b.md    conflict\n", "tabwriter aligns shorter cells");

		assertContains(renderRulesCompactNoCandidatesJson(), '"status": "no merge candidates found"', "no-candidates JSON");
		assertEqual(renderRulesCompactAutoJson([]), "null\n", "empty auto compact JSON matches Go nil slice");
		final autoJson = renderRulesCompactAutoJson([
			{
				group: "git",
				output: "# Git\n",
				rulesMerged: 2,
				applied: true
			}
		]);
		assertContains(autoJson, '"rules_merged": 2', "auto compact JSON rules_merged");
		assertNotContains(autoJson, "schema_version", "auto compact slice JSON omits schema_version");

		final autoBlock = renderRulesCompactAutoBlockHuman("git", "# Git\n", true);
		assertContains(autoBlock, "Preview merge → git.md:\n", "auto dry-run header");
		final groupHuman = renderRulesCompactGroupHuman("git.md", "# Git\n", 2, false);
		assertContains(groupHuman, "Merged → git.md:\n", "group live header");
		assertContains(groupHuman, "Created git.md, deleted 2 source files.\n", "group live footer");

		final groupJson = renderRulesCompactGroupJson("git", "# Git\n", 2, true, false);
		assertEqual(JsonValue.rawTopLevelString(groupJson, "group"), "git", "group JSON label");
		assertContains(groupJson, '"dry_run": true', "group JSON dry_run");
		assertContains(groupJson, '"rules": 2', "group JSON rules count");
		assertContains(groupJson, '"schema_version": 1', "group JSON schema_version");
	}

	static function testHelpPages():Void {
		final gf = "Global Flags:\n      --json   Output in JSON format\n";
		assertContains(primeHelp(gf), "bd prime [flags]", "primeHelp usage");
		assertContains(primeHelp(gf), "--max-memory-chars int", "primeHelp max-memory-chars flag");
		assertContains(primeHelp(gf), "--hook-json", "primeHelp hook-json flag");

		assertContains(contextHelp(gf), "bd context [flags]", "contextHelp usage");
		assertContains(contextHelp(gf), "Show the effective backend identity", "contextHelp summary");

		assertContains(rulesGroupHelp(gf), "bd rules [command]", "rulesGroupHelp usage");
		assertContains(rulesGroupHelp(gf), "Use \"bd rules [command] --help\"", "rulesGroupHelp footer");
		assertContains(rulesAuditHelp(gf), "--threshold float", "rulesAuditHelp threshold flag");
		assertContains(rulesCompactHelp(gf), "--group strings", "rulesCompactHelp group flag");
	}
}
