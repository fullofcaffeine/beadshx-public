import beadshx.cli.HooksView.GIT_HOOK_SCRUB_VARS;
import beadshx.cli.HooksView.HOOK_SECTION_BEGIN_PREFIX;
import beadshx.cli.HooksView.HOOK_SECTION_END_PREFIX;
import beadshx.cli.HooksView.HOOK_SECTION_VERSION;
import beadshx.cli.HooksView.SUPPORTED_HOOK_NAMES;
import beadshx.cli.HooksView.appendExecutedByTrailer;
import beadshx.cli.HooksView.expandLeadingTilde;
import beadshx.cli.HooksView.filterHookSubprocessEnv;
import beadshx.cli.HooksView.findExecBlockInjectionPoint;
import beadshx.cli.HooksView.generateHookSection;
import beadshx.cli.HooksView.hasAnyExecuteBit;
import beadshx.cli.HooksView.hookSectionBeginLine;
import beadshx.cli.HooksView.hookSectionEndLine;
import beadshx.cli.HooksView.hooksGroupHelp;
import beadshx.cli.HooksView.hooksInstallHelp;
import beadshx.cli.HooksView.hooksListHelp;
import beadshx.cli.HooksView.hooksRunHelp;
import beadshx.cli.HooksView.hooksUninstallHelp;
import beadshx.cli.HooksView.injectHookSection;
import beadshx.cli.HooksView.isBdManagedHookContent;
import beadshx.cli.HooksView.isBeadsManagedHooksPath;
import beadshx.cli.HooksView.isHuskyDir;
import beadshx.cli.HooksView.isHuskyDirNames;
import beadshx.cli.HooksView.isHuskyHelperSourceLine;
import beadshx.cli.HooksView.isOnlyShebangOrEmpty;
import beadshx.cli.HooksView.isSupportedHookName;
import beadshx.cli.HooksView.normalizeRemoteUrl;
import beadshx.cli.HooksView.removeHookSection;
import beadshx.cli.HooksView.renderHooksInstallHuman;
import beadshx.cli.HooksView.renderHooksInstallJson;
import beadshx.cli.HooksView.renderHooksListHuman;
import beadshx.cli.HooksView.renderHooksListJson;
import beadshx.cli.HooksView.renderHooksUninstallHuman;
import beadshx.cli.HooksView.renderHooksUninstallJson;
import beadshx.cli.HooksView.sanitizeHuskyHook;
import beadshx.cli.HooksView.shouldPreserveHookContent;
import beadshx.config.ConfigDrift.hookStatus;

/**
	Pure target-neutral `--interp` contract suite for `HooksView.hx` (`beadshx-m11-03`).

	Pins upstream `cmd/bd/hooks.go` (v1.2.1), `cmd/bd/doctor/git.go`, and
	`internal/git/gitdir.go` rules: section template generation, section injection
	and removal (fresh, upgrade, orphan/reversed markers, tail `exec` &
	`if ... exec ... fi` ladders), Husky sanitization and preservation,
	Beads-managed `core.hooksPath` matching, managed-hook detection, `Executed-By:`
	trailer formatting, tilde expansion, subprocess environment filtering,
	execute-bit probing, remote URL normalization, JSON/human renderers, and
	byte-exact help pages.
**/
class Main {
	static function main():Void {
		supportedHookNameContracts();
		generateHookSectionContracts();
		injectHookSectionContracts();
		removeHookSectionContracts();
		preservationAndHuskyContracts();
		beadsManagedHooksPathContracts();
		managedHookContentContracts();
		executedByTrailerContracts();
		leadingTildeContracts();
		subprocessEnvFilterContracts();
		executeBitContracts();
		remoteUrlContracts();
		rendererContracts();
		helpTextContracts();
		Sys.println("hooks_view Haxe contracts: PASS");
	}

	static function supportedHookNameContracts():Void {
		equal(SUPPORTED_HOOK_NAMES.join(","), "pre-commit,post-merge,pre-push,post-checkout,prepare-commit-msg");
		for (name in SUPPORTED_HOOK_NAMES)
			equal(isSupportedHookName(name), true);
		for (bad in ["", "bogus", "commit-msg", "PRE-COMMIT", "pre-commit.old"])
			equal(isSupportedHookName(bad), false);
	}

	static function generateHookSectionContracts():Void {
		equal(HOOK_SECTION_VERSION, "1.2.1");
		equal(hookSectionBeginLine(), "# --- BEGIN BEADS INTEGRATION v1.2.1 ---");
		equal(hookSectionEndLine(), "# --- END BEADS INTEGRATION v1.2.1 ---");

		final section = generateHookSection("pre-commit");
		equal(StringTools.startsWith(section, "# --- BEGIN BEADS INTEGRATION v1.2.1 ---\n# This section is managed by beads. Do not remove these markers.\n"),
			true);
		equal(StringTools.endsWith(section, "fi\n# --- END BEADS INTEGRATION v1.2.1 ---\n"), true);

		// Verify exact line count (58 lines + trailing newline -> 59 elements when split on "\n" with final "").
		final splitLines = section.split("\n");
		equal(splitLines.length, 59);
		equal(splitLines[58], "");
		equal(splitLines[0], "# --- BEGIN BEADS INTEGRATION v1.2.1 ---");
		equal(splitLines[4], "  _bd_timeout=${BEADS_HOOK_TIMEOUT:-300}");
		equal(splitLines[27], "    if \"$_bd_timeout_command\" -- \"$_bd_timeout\" bd hooks run pre-commit \"$@\"; then");
		equal(splitLines[34], "    if perl -e 'alarm shift; exec @ARGV' -- \"$_bd_timeout\" bd hooks run pre-commit \"$@\"; then");
		equal(splitLines[40], "    echo >&2 \"beads: hook 'pre-commit' running without timeout; install coreutils or perl to enable BEADS_HOOK_TIMEOUT\"");
		equal(splitLines[41], "    if bd hooks run pre-commit \"$@\"; then");
		equal(splitLines[48], "    echo >&2 \"beads: hook 'pre-commit' timed out after ${_bd_timeout}s — continuing without beads\"");
		equal(splitLines[52], "    echo >&2 \"beads: database not initialized — skipping hook 'pre-commit'\"");
		equal(splitLines[55], "  if [ \"$_bd_exit\" -ne 0 ]; then exit \"$_bd_exit\"; fi");
		equal(splitLines[57], "# --- END BEADS INTEGRATION v1.2.1 ---");

		// Each of the 5 managed hooks interpolates its exact name in all 5 places.
		for (name in SUPPORTED_HOOK_NAMES) {
			final generated = generateHookSection(name);
			equal(generated.indexOf("bd hooks run " + name + " \"$@\"") >= 0, true);
			equal(generated.indexOf("hook '" + name + "' timed out") >= 0, true);
			equal(generated.indexOf("skipping hook '" + name + "'") >= 0, true);
		}
	}

	static function injectHookSectionContracts():Void {
		final sec = "# --- BEGIN BEADS INTEGRATION v1.2.1 ---\nBODY\n# --- END BEADS INTEGRATION v1.2.1 ---\n";

		// 1. Existing valid BEGIN...END pair: idempotent in-place upgrade preserving before and after.
		final oldHook = "#!/usr/bin/env sh\necho before\n# --- BEGIN BEADS INTEGRATION v0.56.1 ---\nOLD\n# --- END BEADS INTEGRATION v0.56.1 ---\necho after\n";
		final upgraded = injectHookSection(oldHook, sec);
		equal(upgraded, "#!/usr/bin/env sh\necho before\n" + sec + "echo after\n");
		// Second injection is a byte-for-byte no-op.
		equal(injectHookSection(upgraded, sec), upgraded);

		// 2. Existing user hook without markers and with trailing newline -> appended after blank line.
		final userHook = "#!/bin/sh\necho user\n";
		equal(injectHookSection(userHook, sec), "#!/bin/sh\necho user\n\n" + sec);

		// 3. Existing user hook without trailing newline -> newline added before blank line + section.
		equal(injectHookSection("#!/bin/sh\necho user", sec), "#!/bin/sh\necho user\n\n" + sec);

		// 4. Orphaned BEGIN without END -> orphaned block up to blank line removed, then injected.
		final orphanBegin = "#!/bin/sh\necho top\n# --- BEGIN BEADS INTEGRATION v0.50.0 ---\nstale line\n\necho bottom\n";
		equal(injectHookSection(orphanBegin, sec), "#!/bin/sh\necho top\necho bottom\n\n" + sec);

		// 5. Orphaned END without BEGIN -> stale END line removed, then injected.
		final orphanEnd = "#!/bin/sh\necho top\n# --- END BEADS INTEGRATION v0.50.0 ---\necho bottom\n";
		equal(injectHookSection(orphanEnd, sec), "#!/bin/sh\necho top\necho bottom\n\n" + sec);

		// 6. Reversed END before BEGIN -> both cleaned up, then injected.
		final reversed = "#!/bin/sh\necho top\n# --- END BEADS INTEGRATION v0.50.0 ---\n# --- BEGIN BEADS INTEGRATION v0.50.0 ---\nstale\n\necho bottom\n";
		equal(injectHookSection(reversed, sec), "#!/bin/sh\necho top\necho bottom\n\n" + sec);

		// 7. Bounded recursion guard when > MAX_INJECT_DEPTH broken markers exist.
		final manyOrphans = "#!/bin/sh\n" + "# --- END BEADS INTEGRATION v1 ---\n" + "# --- END BEADS INTEGRATION v2 ---\n"
			+ "# --- END BEADS INTEGRATION v3 ---\n" + "# --- END BEADS INTEGRATION v4 ---\n" + "# --- END BEADS INTEGRATION v5 ---\n"
			+ "# --- END BEADS INTEGRATION v6 ---\n" + "# --- END BEADS INTEGRATION v7 ---\n";
		final bounded = injectHookSection(manyOrphans, sec);
		equal(StringTools.endsWith(bounded, "\n\n" + sec), true);
		equal(bounded.indexOf("v6") < 0, true);
		equal(bounded.indexOf("v7") >= 0, true);

		// 8. Tail bare `exec` line -> injected ABOVE exec (GH#3537).
		final bareExec = "#!/bin/sh\nARGS=\"--hook-type=pre-commit\"\nexec /usr/bin/pre-commit $ARGS\n";
		final bareInjected = injectHookSection(bareExec, sec);
		equal(bareInjected, "#!/bin/sh\nARGS=\"--hook-type=pre-commit\"\n" + sec + "\nexec /usr/bin/pre-commit $ARGS\n");

		// 9. Tail `if/elif/else/fi` ladder containing `exec` with `echo`/`exit` filler (pre-commit template).
		final preCommitHook = [
			"#!/usr/bin/env bash",
			"INSTALL_PYTHON=/usr/bin/python3",
			"ARGS=(hook-impl --config=.pre-commit-config.yaml)",
			"",
			"if [ -x \"$INSTALL_PYTHON\" ]; then",
			"    exec \"$INSTALL_PYTHON\" -mpre_commit \"${ARGS[@]}\"",
			"elif command -v pre-commit > /dev/null; then",
			"    exec pre-commit \"${ARGS[@]}\"",
			"else",
			"    echo '`pre-commit` not found.  Did you forget to activate your virtualenv?' 1>&2",
			"    exit 1",
			"fi",
			""
		].join("\n");
		final expectedOffset = preCommitHook.indexOf("if [ -x");
		equal(findExecBlockInjectionPoint(preCommitHook), expectedOffset);
		final preCommitInjected = injectHookSection(preCommitHook, sec);
		equal(preCommitInjected, preCommitHook.substr(0, expectedOffset) + sec + "\n" + preCommitHook.substr(expectedOffset));

		// 10. Non-filler code after `exec` -> returns -1 and falls back to append.
		final nonTailExec = "#!/bin/sh\nif false; then\n    exec /bin/true\nfi\nrun_linter\n";
		equal(findExecBlockInjectionPoint(nonTailExec), -1);
		equal(injectHookSection(nonTailExec, sec), nonTailExec + "\n" + sec);
	}

	static function removeHookSectionContracts():Void {
		final sec = "# --- BEGIN BEADS INTEGRATION v1.2.1 ---\nBODY\n# --- END BEADS INTEGRATION v1.2.1 ---\n";

		// No markers -> untouched, found = false.
		final plain = removeHookSection("#!/bin/sh\necho user\n");
		equal(plain.found, false);
		equal(plain.content, "#!/bin/sh\necho user\n");

		// Pure bd hook (shebang + section) -> only shebang remains.
		final pureRemoved = removeHookSection("#!/usr/bin/env sh\n" + sec);
		equal(pureRemoved.found, true);
		equal(pureRemoved.content, "#!/usr/bin/env sh\n");

		// User hook + blank line + section -> consumes preceding blank line.
		final userWithBlank = removeHookSection("#!/bin/sh\necho user\n\n" + sec);
		equal(userWithBlank.found, true);
		equal(userWithBlank.content, "#!/bin/sh\necho user\n");

		// Section injected above tail exec -> removes section cleanly.
		final aboveExec = removeHookSection("#!/bin/sh\n" + sec + "\nexec /bin/tool\n");
		equal(aboveExec.found, true);
		equal(aboveExec.content, "#!/bin/sh\n\nexec /bin/tool\n");

		// Orphaned BEGIN -> removed and found = true.
		final orphanBegin = removeHookSection("#!/bin/sh\necho keep\n# --- BEGIN BEADS INTEGRATION v1.0.0 ---\nstale\n\necho end\n");
		equal(orphanBegin.found, true);
		equal(orphanBegin.content, "#!/bin/sh\necho keep\necho end\n");

		// Orphaned END -> removed and found = true.
		final orphanEnd = removeHookSection("#!/bin/sh\necho keep\n# --- END BEADS INTEGRATION v1.0.0 ---\n");
		equal(orphanEnd.found, true);
		equal(orphanEnd.content, "#!/bin/sh\necho keep\n");

		// Reversed markers -> both removed.
		final rev = removeHookSection("#!/bin/sh\n# --- END BEADS INTEGRATION v1 ---\necho keep\n# --- BEGIN BEADS INTEGRATION v1 ---\nstale\n");
		equal(rev.found, true);
		equal(rev.content, "#!/bin/sh\necho keep\n");
	}

	static function preservationAndHuskyContracts():Void {
		// isOnlyShebangOrEmpty
		equal(isOnlyShebangOrEmpty(""), true);
		equal(isOnlyShebangOrEmpty("#!/usr/bin/env sh\n# comment\n   \n"), true);
		equal(isOnlyShebangOrEmpty("#!/bin/sh\necho real\n"), false);

		// shouldPreserveHookContent: inline hook skipped.
		equal(shouldPreserveHookContent("#!/bin/sh\n# bd (beads)\nbd hooks run pre-commit\n", false), null);

		// Wholly bd section hook skipped.
		final pureBd = "#!/usr/bin/env sh\n" + generateHookSection("pre-commit");
		equal(shouldPreserveHookContent(pureBd, false), null);

		// User hook with bd section + CRLF -> section stripped, CRLF normalized to LF (exact Go ordering).
		final crlfSection = StringTools.replace(generateHookSection("pre-commit"), "\n", "\r\n");
		equal(shouldPreserveHookContent("#!/bin/sh\r\necho user\r\n" + crlfSection, false), "#!/bin/sh\necho user\n");
		equal(shouldPreserveHookContent("#!/bin/sh\r\necho user\r\n\r\n" + crlfSection, false), "#!/bin/sh\necho user\n\n");
		equal(shouldPreserveHookContent("#!/bin/sh\necho user\n\n" + generateHookSection("pre-commit"), false), "#!/bin/sh\necho user\n");

		// Pure user hook preserved verbatim.
		equal(shouldPreserveHookContent("#!/bin/sh\necho hi\n", false), "#!/bin/sh\necho hi\n");

		// isHuskyDir & isHuskyDirNames.
		equal(isHuskyDir("/repo/.husky"), true);
		equal(isHuskyDir("/repo/.husky/"), true);
		equal(isHuskyDir("/repo/.husky/_"), true);
		equal(isHuskyDir(".husky/_"), true);
		equal(isHuskyDir("/repo/.git/hooks"), false);
		equal(isHuskyDir("/repo/_"), false);
		equal(isHuskyDir(""), false);
		equal(isHuskyDirNames(".husky", "repo"), true);
		equal(isHuskyDirNames("_", ".husky"), true);
		equal(isHuskyDirNames("hooks", ".git"), false);

		// isHuskyHelperSourceLine.
		equal(isHuskyHelperSourceLine(". \"$(dirname -- \"$0\")/_/husky.sh\""), true);
		equal(isHuskyHelperSourceLine("source '$(dirname \"$0\")/_/husky.sh'"), true);
		equal(isHuskyHelperSourceLine(". \"$(dirname \"$0\")/h\""), true);
		equal(isHuskyHelperSourceLine(". \"$(dirname \"$0\")/other.sh\""), false);
		equal(isHuskyHelperSourceLine("# . \"$(dirname \"$0\")/_/husky.sh\""), false);
		equal(isHuskyHelperSourceLine(""), false);

		// sanitizeHuskyHook: v8 with shebang.
		final huskyV8 = "#!/usr/bin/env sh\n. \"$(dirname -- \"$0\")/_/husky.sh\"\n\nnpx lint-staged\n";
		final expectedV8 = "#!/usr/bin/env sh\n# Injected by beads (GH#3132): husky helper layout not mirrored into this dir.\nexport PATH=\"$PWD/node_modules/.bin:$PATH\"\n\nnpx lint-staged\n";
		equal(sanitizeHuskyHook(huskyV8), expectedV8);

		// sanitizeHuskyHook: v9 without shebang -> PATH export injected at top without comment.
		final huskyV9NoShebang = ". \"$(dirname \"$0\")/h\"\nnpm test\n";
		equal(sanitizeHuskyHook(huskyV9NoShebang), "export PATH=\"$PWD/node_modules/.bin:$PATH\"\nnpm test\n");

		// sanitizeHuskyHook: non-husky hook returned unchanged (including CRLF).
		final nonHuskyCrlf = "#!/bin/sh\r\necho plain\r\n";
		equal(sanitizeHuskyHook(nonHuskyCrlf), nonHuskyCrlf);

		// shouldPreserveHookContent with fromHusky=true sanitizes Husky v8 hook.
		equal(shouldPreserveHookContent(huskyV8, true), expectedV8);
	}

	static function beadsManagedHooksPathContracts():Void {
		equal(isBeadsManagedHooksPath("/repo", ".beads/hooks"), true);
		equal(isBeadsManagedHooksPath("/repo", ".beads-hooks"), true);
		equal(isBeadsManagedHooksPath("/repo", ".husky"), false);
		equal(isBeadsManagedHooksPath("/repo", ".githooks"), false);
		equal(isBeadsManagedHooksPath("/repo", "/repo/.beads/hooks"), true);
		equal(isBeadsManagedHooksPath("/repo", "/repo/.beads-hooks"), true);
		equal(isBeadsManagedHooksPath("/repo", "/other/.beads/hooks"), false);
		// Symlink-resolved prefix match (e.g. /var -> /private/var).
		equal(isBeadsManagedHooksPath("/private/tmp/repo", "/tmp/repo/.beads/hooks", "/private/tmp/repo/.beads/hooks"), true);
		equal(isBeadsManagedHooksPath("/private/tmp/repo", "/tmp/repo/.beads-hooks", "/private/tmp/repo/.beads-hooks"), true);
		equal(isBeadsManagedHooksPath("/private/tmp/repo", "/tmp/repo/.custom", "/private/tmp/repo/.custom"), false);
	}

	static function managedHookContentContracts():Void {
		equal(isBdManagedHookContent("#!/bin/sh\n# --- BEGIN BEADS INTEGRATION v1.2.1 ---\nbd hooks run pre-commit\n"), true);
		equal(isBdManagedHookContent("#!/bin/sh\r\n# --- BEGIN BEADS INTEGRATION v0.56.1 ---\r\n"), true);
		equal(isBdManagedHookContent("#!/bin/sh\n# bd-shim v2\nexec bd hooks run pre-push \"$@\"\n"), true);
		equal(isBdManagedHookContent("#!/bin/sh\n# bd-hooks-version: 0.9.0\n"), true);
		equal(isBdManagedHookContent("#!/bin/sh\necho hi\n# bd (beads)\n"), true);
		equal(isBdManagedHookContent("#!/bin/sh\necho '# bd (beads)'\n"), true);
		equal(isBdManagedHookContent("#!/bin/sh\necho 'user hook'\nexit 0\n"), false);
		equal(isBdManagedHookContent(""), false);
		// Line-prefixed markers must start at column 0 (matching upstream strings.HasPrefix).
		equal(isBdManagedHookContent("#!/bin/sh\n  # bd-shim v2\n"), false);
		equal(isBdManagedHookContent("#!/bin/sh\necho '# bd-hooks-version: 1.0.0'\n"), false);
	}

	static function executedByTrailerContracts():Void {
		equal(appendExecutedByTrailer("feat: add hooks\n", "agent-worker"), "feat: add hooks\n\nExecuted-By: agent-worker\n");
		equal(appendExecutedByTrailer("feat: add hooks  \t\r\n\n  \n", "agent-worker"), "feat: add hooks\n\nExecuted-By: agent-worker\n");
		equal(appendExecutedByTrailer("feat: title\n\nBody line 1\nBody line 2\n", "ci-bot"),
			"feat: title\n\nBody line 1\nBody line 2\n\nExecuted-By: ci-bot\n");
		equal(appendExecutedByTrailer("", "agent-worker"), "\n\nExecuted-By: agent-worker\n");
		equal(appendExecutedByTrailer("feat: add hooks\n", ""), null);
		equal(appendExecutedByTrailer("feat: add hooks\n\nExecuted-By: earlier-agent\n", "agent-worker"), null);
		equal(appendExecutedByTrailer("Executed-By: top-line\r\n", "agent-worker"), null);
		equal(appendExecutedByTrailer("docs: mention Executed-By: header\n", "agent-worker"),
			"docs: mention Executed-By: header\n\nExecuted-By: agent-worker\n");
	}

	static function leadingTildeContracts():Void {
		equal(expandLeadingTilde("~", "/fixture-home"), "/fixture-home");
		equal(expandLeadingTilde("~/", "/fixture-home"), "/fixture-home");
		equal(expandLeadingTilde("~/.githooks", "/fixture-home"), "/fixture-home/.githooks");
		equal(expandLeadingTilde("~/.githooks", "/fixture-home/"), "/fixture-home/.githooks");
		equal(expandLeadingTilde("~/.githooks", "/"), "/.githooks");
		equal(expandLeadingTilde("~\\.githooks", "D:\\fixture-home"), "D:\\fixture-home\\.githooks");
		equal(expandLeadingTilde("~\\.githooks", "/fixture-home"), "/fixture-home/.githooks");
		equal(expandLeadingTilde("~other/hooks", "/fixture-home"), "~other/hooks");
		equal(expandLeadingTilde(".beads/hooks", "/fixture-home"), ".beads/hooks");
		equal(expandLeadingTilde("/etc/githooks", "/fixture-home"), "/etc/githooks");
		equal(expandLeadingTilde("~/.githooks", ""), "~/.githooks");
	}

	static function subprocessEnvFilterContracts():Void {
		final baseEnv = [
			"PATH=/usr/bin",
			"BD_GIT_HOOK=1",
			"BD_GIT_HOOK_EXTRA=keep",
			"BD_ACTOR=agent-worker",
			"GIT_DIR=/repo/.git",
			"GIT_WORK_TREE=/repo",
			"GIT_INDEX_FILE=/repo/.git/index.lock",
			"GIT_COMMON_DIR=/repo/.git",
			"GIT_PREFIX=sub/",
			"GIT_OBJECT_DIRECTORY=/repo/.git/objects",
			"GIT_ALTERNATE_OBJECT_DIRECTORIES=/alt",
			"GIT_CEILING_DIRECTORIES=/tmp",
			"GIT_DISCOVERY_ACROSS_FILESYSTEM=1",
			"GIT_CONFIG=/tmp/cfg",
			"GIT_CONFIG_GLOBAL=/dev/null",
			"GIT_CONFIG_NOSYSTEM=1",
			"GIT_CONFIG_PARAMETERS='core.autocrlf=false'",
			"GIT_AUTHOR_NAME=Fixture"
		];
		final noHook = filterHookSubprocessEnv(baseEnv, ["BD_GIT_HOOK"]);
		equal(noHook.contains("BD_GIT_HOOK=1"), false);
		equal(noHook.contains("BD_GIT_HOOK_EXTRA=keep"), true);
		equal(noHook.contains("GIT_DIR=/repo/.git"), true);
		equal(noHook.length, baseEnv.length - 1);

		final scrubbed = filterHookSubprocessEnv(baseEnv, GIT_HOOK_SCRUB_VARS);
		equal(scrubbed.join("|"), "PATH=/usr/bin|BD_GIT_HOOK=1|BD_GIT_HOOK_EXTRA=keep|BD_ACTOR=agent-worker|GIT_AUTHOR_NAME=Fixture");

		final noGit = filterHookSubprocessEnv(baseEnv, ["BD_GIT_HOOK", "GIT_*"]);
		equal(noGit.join("|"), "PATH=/usr/bin|BD_GIT_HOOK_EXTRA=keep|BD_ACTOR=agent-worker");

		equal(filterHookSubprocessEnv(["A=1", "AB=2"], ["A="]).join("|"), "AB=2");
		equal(filterHookSubprocessEnv(["A=1", "B=2"], []).join("|"), "A=1|B=2");
	}

	static function executeBitContracts():Void {
		equal(hasAnyExecuteBit("-rwxr-xr-x"), true);
		equal(hasAnyExecuteBit("-rwx------"), true);
		equal(hasAnyExecuteBit("----r-x---"), true);
		equal(hasAnyExecuteBit("---------x"), true);
		equal(hasAnyExecuteBit("-rw-r--r--"), false);
		equal(hasAnyExecuteBit("-rw-------"), false);
		equal(hasAnyExecuteBit("----------"), false);
		equal(hasAnyExecuteBit(""), false);
	}

	static function remoteUrlContracts():Void {
		equal(normalizeRemoteUrl("https://example.invalid/org/repo.git"), "git+https://example.invalid/org/repo.git");
		equal(normalizeRemoteUrl("http://example.invalid/org/repo.git"), "git+http://example.invalid/org/repo.git");
		equal(normalizeRemoteUrl("ssh://git@example.invalid/org/repo.git"), "git+ssh://git@example.invalid/org/repo.git");
		equal(normalizeRemoteUrl("git@example.invalid:org/repo.git"), "git+ssh://git@example.invalid/org/repo.git");
		equal(normalizeRemoteUrl("dolthub://org/repo"), "dolthub://org/repo");
		equal(normalizeRemoteUrl("file:///srv/repo"), "file:///srv/repo");
		equal(normalizeRemoteUrl("git+https://example.invalid/org/repo.git"), "git+https://example.invalid/org/repo.git");
	}

	static function rendererContracts():Void {
		// Install JSON: exact sorted keys, no schema_version.
		final installJson = renderHooksInstallJson(false, true, true);
		equal(installJson,
			"{\n  \"beadsHooks\": true,\n  \"chained\": true,\n  \"message\": \"Git hooks installed successfully\",\n  \"shared\": false,\n  \"success\": true\n}\n");
		equal(installJson.indexOf("schema_version") < 0, true);

		// Install human: default, --beads, --shared, and --beads > --shared precedence.
		final installDefault = renderHooksInstallHuman(false, false);
		equal(installDefault, [
			"✓ Git hooks installed successfully",
			"",
			"Installed hooks:",
			"  - pre-commit",
			"  - post-merge",
			"  - pre-push",
			"  - post-checkout",
			"  - prepare-commit-msg",
			""
		].join("\n"));

		final installBeads = renderHooksInstallHuman(true, true);
		equal(installBeads, [
			"✓ Git hooks installed successfully",
			"",
			"Hooks installed to: .beads/hooks/",
			"Git config set: core.hooksPath=.beads/hooks",
			"",
			"Installed hooks:",
			"  - pre-commit",
			"  - post-merge",
			"  - pre-push",
			"  - post-checkout",
			"  - prepare-commit-msg",
			""
		].join("\n"));

		final installShared = renderHooksInstallHuman(true, false);
		equal(installShared, [
			"✓ Git hooks installed successfully",
			"",
			"Hooks installed to: .beads-hooks/",
			"Git config set: core.hooksPath=.beads-hooks",
			"",
			"⚠️  Remember to commit .beads-hooks/ to share with your team!",
			"",
			"Installed hooks:",
			"  - pre-commit",
			"  - post-merge",
			"  - pre-push",
			"  - post-checkout",
			"  - prepare-commit-msg",
			""
		].join("\n"));

		// Uninstall JSON & human.
		equal(renderHooksUninstallJson(), "{\n  \"message\": \"Git hooks uninstalled successfully\",\n  \"success\": true\n}\n");
		equal(renderHooksUninstallHuman(), "✓ Git hooks uninstalled successfully\n");

		// List JSON & human across all 5 hook states.
		final statuses = [
			hookStatus("pre-commit", null, "1.2.1"),
			hookStatus("post-merge", "#!/usr/bin/env sh\n# --- BEGIN BEADS INTEGRATION v1.2.1 ---\n", "1.2.1"),
			hookStatus("pre-push", "#!/bin/sh\n# bd-hooks-version: 0.9.0\n", "1.2.1"),
			hookStatus("post-checkout", "#!/bin/sh\n# bd-hooks-version: 1.2.1\n", "1.2.1"),
			hookStatus("prepare-commit-msg", "#!/bin/sh\n# bd-shim v<2>&1\n", "1.2.1")
		];
		equal(statuses[1].isShim, true);
		equal(statuses[2].isShim, false);
		equal(statuses[2].outdated, true);
		equal(statuses[3].outdated, false);
		equal(statuses[4].isShim, true);

		final listHuman = renderHooksListHuman(statuses, "1.2.1");
		equal(listHuman, [
			"Git hooks status:",
			"  ✗ pre-commit: not installed",
			"  ✓ post-merge: installed (shim 1.2.1)",
			"  ⚠ pre-push: installed (version 0.9.0, current: 1.2.1) - outdated",
			"  ✓ post-checkout: installed (version 1.2.1)",
			"  ✓ prepare-commit-msg: installed (shim v<2>&1)",
			""
		].join("\n"));

		final listJson = renderHooksListJson(statuses);
		equal(listJson.indexOf("schema_version") < 0, true);
		equal(listJson.indexOf("\"Name\": \"pre-commit\"") > 0, true);
		equal(listJson.indexOf("\"Installed\": false") > 0, true);
		equal(listJson.indexOf("\"IsShim\": true") > 0, true);
		equal(listJson.indexOf("\"Outdated\": true") > 0, true);
		// Go json.MarshalIndent HTML-escapes <, >, & in JSON strings.
		equal(listJson.indexOf("\"Version\": \"v\\u003c2\\u003e\\u00261\"") > 0, true);
	}

	static function helpTextContracts():Void {
		final sampleGlobalFlags = "Global Flags:\n  -v, --verbose                   Enable verbose/debug output\n";
		final group = hooksGroupHelp(sampleGlobalFlags);
		equal(StringTools.startsWith(group, "Install, uninstall, or list git hooks for beads integration.\n\nThe hooks provide:\n"), true);
		equal(group.indexOf("\nUsage:\n  bd hooks [command]\n\nAvailable Commands:\n  install     Install bd git hooks\n  list        List installed git hooks status\n  run         Execute a git hook (called by thin shims)\n  uninstall   Uninstall bd git hooks\n\nFlags:\n  -h, --help   help for hooks\n\nGlobal Flags:\n") > 0,
			true);
		equal(StringTools.endsWith(group, "\nUse \"bd hooks [command] --help\" for more information about a command.\n"), true);

		final install = hooksInstallHelp(sampleGlobalFlags);
		equal(StringTools.startsWith(install, "Install git hooks for beads integration.\n\nBy default, hooks are installed to .git/hooks/"), true);
		equal(install.indexOf("\nUsage:\n  bd hooks install [flags]\n\nFlags:\n"
			+ "      --beads    Install hooks to .beads/hooks/ (recommended for Dolt backend)\n"
			+ "      --chain    No-op, kept for compatibility (existing hook content always runs alongside the bd section)\n"
			+ "      --force    No-op, kept for compatibility (section markers always preserve non-bd content)\n"
			+ "  -h, --help     help for install\n"
			+ "      --shared   Install hooks to .beads-hooks/ (versioned) instead of .git/hooks/\n\nGlobal Flags:\n") > 0,
			true);
		equal(StringTools.endsWith(install, "  -v, --verbose                   Enable verbose/debug output\n"), true);

		final uninstall = hooksUninstallHelp(sampleGlobalFlags);
		equal(uninstall,
			"Remove bd git hooks from .git/hooks/ directory.\n\nUsage:\n  bd hooks uninstall [flags]\n\nFlags:\n  -h, --help   help for uninstall\n\n" +
			sampleGlobalFlags);

		final list = hooksListHelp(sampleGlobalFlags);
		equal(list,
			"Show the status of bd git hooks (installed, outdated, missing).\n\nUsage:\n  bd hooks list [flags]\n\nFlags:\n  -h, --help   help for list\n\n" +
			sampleGlobalFlags);

		final run = hooksRunHelp(sampleGlobalFlags);
		equal(StringTools.startsWith(run,
			"Execute the logic for a git hook. This command is typically called by\nthin shim scripts installed in .git/hooks/.\n"),
			true);
		equal(run.indexOf("\nUsage:\n  bd hooks run <hook-name> [args...] [flags]\n\nFlags:\n  -h, --help   help for run\n\nGlobal Flags:\n") > 0, true);
		equal(StringTools.endsWith(run, "  -v, --verbose                   Enable verbose/debug output\n"), true);
		equal(run.indexOf("Use \"bd hooks") < 0, true);
	}

	static function equal<T>(actual:T, expected:T, ?pos:haxe.PosInfos):Void {
		if (actual != expected)
			throw '${pos.fileName}:${pos.lineNumber}: expected <${expected}>, got <${actual}>';
	}
}
