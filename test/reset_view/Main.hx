import beadshx.cli.ResetView.HOOK_SECTION_BEGIN_PREFIX;
import beadshx.cli.ResetView.HOOK_SECTION_END_PREFIX;
import beadshx.cli.ResetView.RESET_HOOK_NAMES;
import beadshx.cli.ResetView.ResetHookOwnership;
import beadshx.cli.ResetView.ResetItem;
import beadshx.cli.ResetView.adminGroupHelp;
import beadshx.cli.ResetView.adminResetHelp;
import beadshx.cli.ResetView.classifyResetHookContent;
import beadshx.cli.ResetView.isOnlyShebangOrBlank;
import beadshx.cli.ResetView.normalizePathForComparisonPure;
import beadshx.cli.ResetView.refuseGlobalBeadsDir;
import beadshx.cli.ResetView.removeHookSection;
import beadshx.cli.ResetView.renderResetNotGitRepoJson;
import beadshx.cli.ResetView.renderResetNotInitializedHuman;
import beadshx.cli.ResetView.renderResetNotInitializedJson;
import beadshx.cli.ResetView.renderResetPreviewHuman;
import beadshx.cli.ResetView.renderResetPreviewJson;
import beadshx.cli.ResetView.renderResetResultHuman;
import beadshx.cli.ResetView.renderResetResultJson;
import beadshx.cli.ResetView.resetBeadsDirItem;
import beadshx.cli.ResetView.resetItemForHook;
import beadshx.cli.ResetView.resetWorktreesItem;

/**
	Pure target-neutral `--interp` contract suite for `ResetView.hx` (`beadshx-m12-05`).

	Pins upstream `cmd/bd/admin.go`, `cmd/bd/reset.go`,
	`cmd/bd/reset_global_guard_test.go`, `cmd/bd/reset_hook_ownership_test.go`,
	and `cmd/bd/hooks.go` (`removeHookSection`) rules without any `@:goNative`
	imports.
**/
class Main {
	static function main():Void {
		helpPageContracts();
		globalGuardContracts();
		hookOwnershipContracts();
		emptinessPredicateContracts();
		removeHookSectionContracts();
		previewAndResultRenderContracts();
		Sys.println("reset_view Haxe contracts: PASS");
	}

	static function helpPageContracts():Void {
		final globals = "Global Flags:\n      --json   Output in JSON format\n";
		final adminHelp = adminGroupHelp(globals);
		assertTrue(StringTools.startsWith(adminHelp, "Administrative commands for beads database maintenance.\n"), "admin help start");
		assertTrue(adminHelp.indexOf("Available Commands:\n  cleanup     Delete closed issues to reduce database size\n  compact     Compact old closed issues to save space\n  reset       Remove all beads data and configuration\n") >= 0,
			"admin help available commands");
		assertTrue(StringTools.endsWith(adminHelp, '\nUse "bd admin [command] --help" for more information about a command.\n'), "admin help footer");

		final resetHelp = adminResetHelp(globals);
		assertTrue(StringTools.startsWith(resetHelp, "Reset beads to an uninitialized state, removing all local data.\n"), "reset help start");
		assertTrue(resetHelp.indexOf("Usage:\n  bd admin reset [flags]\n\nFlags:\n      --force   Actually perform the reset (required)\n  -h, --help    help for reset\n") >= 0,
			"reset help usage and flags");
		assertTrue(resetHelp.indexOf("Use \"bd admin") < 0, "reset leaf has no group footer");

		equal(RESET_HOOK_NAMES.join(","), "pre-commit,post-merge,pre-push,post-checkout");
	}

	static function globalGuardContracts():Void {
		final join = (left:String, right:String) -> left == "" ? right : '${left}/${right}';
		final eqPosix = (a:String, b:String) -> normalizePathForComparisonPure(a, false) == normalizePathForComparisonPure(b, false);
		final eqCaseFold = (a:String, b:String) -> normalizePathForComparisonPure(a, true) == normalizePathForComparisonPure(b, true);

		final home = "/fixture-home";
		final globalBeads = "/fixture-home/.beads";
		final project = "/fixture-home/dev/project";

		// 1. Incident shape: project reset resolved to ~/.beads -> REFUSE and name both paths.
		final refused = refuseGlobalBeadsDir(globalBeads, project, home, join, eqPosix);
		assertTrue(refused != null, "must refuse global ~/.beads from project");
		assertTrue(refused.indexOf(project) >= 0, "refusal must name repository root");
		assertTrue(refused.indexOf(globalBeads) >= 0, "refusal must name global beadsDir");
		assertTrue(refused.indexOf("Removing global beads state is not part of resetting a repository.") >= 0, "refusal wording");

		// 2. Home directory itself IS the repository -> ALLOWED.
		equal(refuseGlobalBeadsDir(globalBeads, home, home, join, eqPosix), null);

		// 3. Ordinary repo-local .beads -> ALLOWED.
		equal(refuseGlobalBeadsDir(project + "/.beads", project, home, join, eqPosix), null);

		// 4. Directory under $HOME that is not ~/.beads -> ALLOWED.
		equal(refuseGlobalBeadsDir(home + "/.beads-backup", project, home, join, eqPosix), null);

		// 5. Empty home directory -> nothing global to protect -> ALLOWED.
		equal(refuseGlobalBeadsDir(globalBeads, project, "", join, eqPosix), null);

		// 6. Unclean path with .. and trailing separator MUST still be refused.
		final unclean = "/fixture-home/dev/../.beads/";
		assertTrue(refuseGlobalBeadsDir(unclean, project, home, join, eqPosix) != null, "unclean path normalized and refused");

		// 7. Case-folding filesystem (macOS/Windows) still refuses /Fixture-Home/.BEADS.
		assertTrue(refuseGlobalBeadsDir("/Fixture-Home/.BEADS", project, home, join, eqCaseFold) != null, "case-folded global path refused");
	}

	static function hookOwnershipContracts():Void {
		final section = '${HOOK_SECTION_BEGIN_PREFIX} v1.2.1 ---\nbd hooks run pre-commit "$@"\n${HOOK_SECTION_END_PREFIX} ---\n';
		final composedForeignHook = [
			"#!/usr/bin/env bash",
			"# pre-commit — repo guard.",
			"# Composition: runs config guard, then beads hook, then worktree check.",
			"set -euo pipefail",
			"./scripts/check-config",
			'bd hooks run pre-commit "$@"',
			"./scripts/worktree-guard",
			""
		].join("\n");

		// Inline hook written by bd init -> HookBdOwned.
		equal(classifyResetHookContent("#!/bin/sh\n# bd-hooks-version: 0.40.0\n# bd (beads) pre-commit hook\nbd sync --flush-only\n"), HookBdOwned);
		// Legacy shim written by bd -> HookBdOwned.
		equal(classifyResetHookContent("#!/usr/bin/env sh\n# bd-shim v2\n# bd-hooks-version: 0.56.1\nexec bd hooks run pre-commit \"$@\"\n"), HookBdOwned);
		// Section-only file (shebang + bd section only) -> HookBdOwned.
		equal(classifyResetHookContent("#!/bin/sh\n" + section), HookBdOwned);
		// User hook with bd section injected -> HookUserOwnedWithBdSection.
		equal(classifyResetHookContent("#!/bin/sh\nset -e\n./scripts/lint\n\n" + section), HookUserOwnedWithBdSection);
		// User hook whose own content is only comments (above bd section) -> HookUserOwnedWithBdSection!
		equal(classifyResetHookContent("#!/bin/sh\n# team hook.\n# TODO: re-enable lint\n\n" + section), HookUserOwnedWithBdSection);
		// User comment below bd section -> HookUserOwnedWithBdSection!
		equal(classifyResetHookContent("#!/bin/sh\n" + section + "\n# leave this hook alone\n"), HookUserOwnedWithBdSection);
		// Hand-composed hook mentioning beads without bd markers -> HookNotOurs!
		equal(classifyResetHookContent(composedForeignHook), HookNotOurs);
		// Unrelated husky hook -> HookNotOurs!
		equal(classifyResetHookContent("#!/bin/sh\n. \"$(dirname -- \"$0\")/_/husky.sh\"\nnpm test\n"), HookNotOurs);
		// Mentions beads far down file -> HookNotOurs!
		equal(classifyResetHookContent("#!/bin/sh\n#\n#\n#\n#\n#\n#\n#\n#\n#\n#\n# runs beads later\nexit 0\n"), HookNotOurs);

		// Disposition mapping matches collectResetItems descriptions.
		final owned = resetItemForHook("post-merge", "/repo/.git/hooks/post-merge", HookBdOwned);
		assertTrue(owned.remove != null && owned.preserve == null, "owned hook maps to remove");
		equal(owned.remove.type, "hook");
		equal(owned.remove.description, "Remove git hook: post-merge");

		final preserved = resetItemForHook("pre-commit", "/repo/.git/hooks/pre-commit", HookUserOwnedWithBdSection);
		assertTrue(preserved.remove == null && preserved.preserve != null, "sectioned user hook maps to preserve");
		equal(preserved.preserve.description,
			"Keep git hook pre-commit: it is your file with a beads section in it (remove the section with 'bd hooks uninstall')");

		final foreign = resetItemForHook("pre-push", "/repo/.git/hooks/pre-push", HookNotOurs);
		assertTrue(foreign.remove == null && foreign.preserve == null, "foreign hook ignored");
	}

	static function emptinessPredicateContracts():Void {
		// Exact table from TestResetEmptinessPredicateIsStricterThanPreservation (cmd/bd/reset_hook_ownership_test.go:173-205).
		equal(isOnlyShebangOrBlank(""), true);
		equal(isOnlyShebangOrBlank("#!/bin/sh\n"), true);
		equal(isOnlyShebangOrBlank("#!/bin/sh\n\n\n"), true);
		equal(isOnlyShebangOrBlank("#!/bin/sh\n# team hook, see docs/hooks.md\n"), false);
		equal(isOnlyShebangOrBlank("# nothing here yet\n"), false);
		equal(isOnlyShebangOrBlank("#!/bin/sh\n# ./scripts/lint\n"), false);
		equal(isOnlyShebangOrBlank("#!/bin/sh\n./scripts/lint\n"), false);
		equal(isOnlyShebangOrBlank("\n#!/bin/sh\n"), true);
		equal(isOnlyShebangOrBlank("#!/bin/sh\n#!/bin/false\n"), false);
	}

	static function removeHookSectionContracts():Void {
		final section = '${HOOK_SECTION_BEGIN_PREFIX} v1.2.1 ---\nbd hooks run pre-commit\n${HOOK_SECTION_END_PREFIX} ---\n';
		final withUser = '#!/bin/sh\necho user\n\n${section}';
		final stripped = removeHookSection(withUser);
		equal(stripped.found, true);
		equal(stripped.content, "#!/bin/sh\necho user\n");

		final noMarkers = removeHookSection("#!/bin/sh\necho hi\n");
		equal(noMarkers.found, false);
		equal(noMarkers.content, "#!/bin/sh\necho hi\n");

		// Orphaned BEGIN block stops at blank line and preserves following user lines.
		final orphanedBegin = '#!/bin/sh\n${HOOK_SECTION_BEGIN_PREFIX} v1.0.0 ---\nbd hooks run pre-commit\n\necho keep\n';
		final strippedOrphan = removeHookSection(orphanedBegin);
		equal(strippedOrphan.found, true);
		equal(strippedOrphan.content, "#!/bin/sh\necho keep\n");

		// Orphaned END marker removes only the END line.
		final orphanedEnd = '#!/bin/sh\necho keep\n${HOOK_SECTION_END_PREFIX} ---\n';
		final strippedEnd = removeHookSection(orphanedEnd);
		equal(strippedEnd.found, true);
		equal(strippedEnd.content, "#!/bin/sh\necho keep\n");
	}

	static function previewAndResultRenderContracts():Void {
		equal(renderResetNotInitializedHuman(), "Beads is not initialized in this repository.\nNothing to reset.\n");
		equal(renderResetNotInitializedJson(), '{\n  "message": "beads not initialized",\n  "reset": false,\n  "schema_version": 1\n}\n');
		equal(renderResetNotGitRepoJson(), '{\n  "error": "not a git repository",\n  "schema_version": 1\n}\n');

		final items:Array<ResetItem> = [
			{type: "hook", path: "/repo/.git/hooks/post-merge", description: "Remove git hook: post-merge"},
			resetWorktreesItem("/repo/.git/beads-worktrees"),
			resetBeadsDirItem("/repo/.beads")
		];
		final preserved:Array<ResetItem> = [
			{
				type: "hook",
				path: "/repo/.git/hooks/pre-commit",
				description: "Keep git hook pre-commit: it is your file with a beads section in it (remove the section with 'bd hooks uninstall')"
			}
		];

		final id = (s:String) -> s;
		final previewHuman = renderResetPreviewHuman(items, preserved, id, id, id);
		equal(previewHuman,
			"Reset preview (dry-run mode)\n\n"
			+ "The following will be removed:\n\n"
			+ "  • Remove git hook: post-merge\n"
			+ "    /repo/.git/hooks/post-merge\n"
			+ "  • Remove sync branch worktrees\n"
			+ "    /repo/.git/beads-worktrees\n"
			+ "  • Remove .beads directory (database, JSONL, config)\n"
			+ "    /repo/.beads\n\n"
			+ "Left in place (not installed by bd):\n\n"
			+ "  • Keep git hook pre-commit: it is your file with a beads section in it (remove the section with 'bd hooks uninstall')\n"
			+ "    /repo/.git/hooks/pre-commit\n\n"
			+ "⚠ This operation cannot be undone!\n\n"
			+ "To proceed, run: bd reset --force\n");

		final previewJsonNoPreserved = renderResetPreviewJson([resetBeadsDirItem("/repo/.beads")], []);
		equal(previewJsonNoPreserved,
			'{\n'
			+ '  "dry_run": true,\n'
			+ '  "items": [\n'
			+ '    {\n'
			+ '      "type": "directory",\n'
			+ '      "path": "/repo/.beads",\n'
			+ '      "description": "Remove .beads directory (database, JSONL, config)"\n'
			+ '    }\n'
			+ '  ],\n'
			+ '  "schema_version": 1\n'
			+ '}\n');
		assertTrue(previewJsonNoPreserved.indexOf('"preserved"') < 0, "omits preserved key when empty");

		final previewJsonWithPreserved = renderResetPreviewJson([resetBeadsDirItem("/repo/.beads")], preserved);
		assertTrue(previewJsonWithPreserved.indexOf('"preserved": [') >= 0, "includes preserved key when non-empty");

		final resultOkHuman = renderResetResultHuman(["✓ Removed .beads directory\n"], preserved, [], id);
		equal(resultOkHuman,
			"✓ Removed .beads directory\n\n"
			+ "Left in place (not installed by bd):\n\n"
			+ "  • Keep git hook pre-commit: it is your file with a beads section in it (remove the section with 'bd hooks uninstall')\n"
			+ "    /repo/.git/hooks/pre-commit\n\n"
			+ "✓ Reset complete\n\n"
			+ "To reinitialize beads, run: bd init\n");

		final resultErrHuman = renderResetResultHuman([], [], ["failed to remove .beads: permission denied"], id);
		equal(resultErrHuman, "\nCompleted with errors:\n  • failed to remove .beads: permission denied\n");

		equal(renderResetResultJson([], []), '{\n  "reset": true,\n  "schema_version": 1,\n  "success": true\n}\n');
		equal(renderResetResultJson([], ["boom & <fail>"]),
			'{\n  "errors": [\n    "boom \\u0026 \\u003cfail\\u003e"\n  ],\n  "reset": true,\n  "schema_version": 1,\n  "success": false\n}\n');
	}

	static function assertTrue(cond:Bool, label:String):Void {
		if (!cond)
			fail('assertion failed: $label');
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
