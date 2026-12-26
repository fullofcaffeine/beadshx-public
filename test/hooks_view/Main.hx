import beadshx.cli.HooksView.GIT_HOOK_SCRUB_VARS;
import beadshx.cli.HooksView.SUPPORTED_HOOK_NAMES;
import beadshx.cli.HooksView.appendExecutedByTrailer;
import beadshx.cli.HooksView.expandLeadingTilde;
import beadshx.cli.HooksView.filterHookSubprocessEnv;
import beadshx.cli.HooksView.hasAnyExecuteBit;
import beadshx.cli.HooksView.hooksGroupHelp;
import beadshx.cli.HooksView.hooksRunHelp;
import beadshx.cli.HooksView.isBdManagedHookContent;
import beadshx.cli.HooksView.isSupportedHookName;
import beadshx.cli.HooksView.normalizeRemoteUrl;

/**
	Pure target-neutral `--interp` contract suite for `HooksView.hx` (`beadshx-m11-03` Slice 1).

	Pins upstream `cmd/bd/hooks.go` (v1.2.1) and `internal/git/gitdir.go` rules:
	managed-hook detection, `Executed-By:` trailer formatting, leading-tilde
	expansion, hook subprocess environment filtering, execute-bit probing,
	remote URL normalization, and byte-exact help pages.
**/
class Main {
	static function main():Void {
		supportedHookNameContracts();
		managedHookContentContracts();
		executedByTrailerContracts();
		leadingTildeContracts();
		subprocessEnvFilterContracts();
		executeBitContracts();
		remoteUrlContracts();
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
		// Standard append with single trailing newline.
		equal(appendExecutedByTrailer("feat: add hooks\n", "agent-worker"), "feat: add hooks\n\nExecuted-By: agent-worker\n");
		// Trims trailing \n, \r, \t, and space before adding blank line + trailer.
		equal(appendExecutedByTrailer("feat: add hooks  \t\r\n\n  \n", "agent-worker"), "feat: add hooks\n\nExecuted-By: agent-worker\n");
		// Preserves multi-line body text before trailing whitespace.
		equal(appendExecutedByTrailer("feat: title\n\nBody line 1\nBody line 2\n", "ci-bot"),
			"feat: title\n\nBody line 1\nBody line 2\n\nExecuted-By: ci-bot\n");
		// Empty message still produces the blank-line-prefixed trailer, matching upstream TrimRight + "\n\n".
		equal(appendExecutedByTrailer("", "agent-worker"), "\n\nExecuted-By: agent-worker\n");
		// Skips when actor is empty.
		equal(appendExecutedByTrailer("feat: add hooks\n", ""), null);
		// Skips when Executed-By: trailer is already present on any line (LF or CRLF).
		equal(appendExecutedByTrailer("feat: add hooks\n\nExecuted-By: earlier-agent\n", "agent-worker"), null);
		equal(appendExecutedByTrailer("Executed-By: top-line\r\n", "agent-worker"), null);
		// Mid-line mention is not a trailer header, so trailer is appended.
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
		// Strip only BD_GIT_HOOK (preserving GIT_* and BD_GIT_HOOK_EXTRA).
		final noHook = filterHookSubprocessEnv(baseEnv, ["BD_GIT_HOOK"]);
		equal(noHook.contains("BD_GIT_HOOK=1"), false);
		equal(noHook.contains("BD_GIT_HOOK_EXTRA=keep"), true);
		equal(noHook.contains("GIT_DIR=/repo/.git"), true);
		equal(noHook.length, baseEnv.length - 1);

		// Upstream scrubGitHookEnv: drops all discovery/index/config GIT_* vars, keeps GIT_AUTHOR_NAME and BD_*.
		final scrubbed = filterHookSubprocessEnv(baseEnv, GIT_HOOK_SCRUB_VARS);
		equal(scrubbed.join("|"), "PATH=/usr/bin|BD_GIT_HOOK=1|BD_GIT_HOOK_EXTRA=keep|BD_ACTOR=agent-worker|GIT_AUTHOR_NAME=Fixture");

		// Broad wildcard GIT_* strips GIT_AUTHOR_NAME as well.
		final noGit = filterHookSubprocessEnv(baseEnv, ["BD_GIT_HOOK", "GIT_*"]);
		equal(noGit.join("|"), "PATH=/usr/bin|BD_GIT_HOOK_EXTRA=keep|BD_ACTOR=agent-worker");

		// Explicit '=' pattern and empty strip list.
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

	static function helpTextContracts():Void {
		final sampleGlobalFlags = "Global Flags:\n  -v, --verbose                   Enable verbose/debug output\n";
		final group = hooksGroupHelp(sampleGlobalFlags);
		equal(StringTools.startsWith(group, "Install, uninstall, or list git hooks for beads integration.\n\nThe hooks provide:\n"), true);
		equal(group.indexOf("\nUsage:\n  bd hooks [command]\n\nAvailable Commands:\n  install     Install bd git hooks\n  list        List installed git hooks status\n  run         Execute a git hook (called by thin shims)\n  uninstall   Uninstall bd git hooks\n\nFlags:\n  -h, --help   help for hooks\n\nGlobal Flags:\n") > 0,
			true);
		equal(StringTools.endsWith(group, "\nUse \"bd hooks [command] --help\" for more information about a command.\n"), true);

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
