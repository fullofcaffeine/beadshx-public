package beadshx.cli;

import beadshx.remote.VcRules;
import beadshx.remote.VcRules.DiffEntry;
import beadshx.remote.VcRules.DiffIssueSnapshot;
import beadshx.store.DoltRemoteStorePort.DoltMergeConflictSummary;
import haxe.Json;

/**
	Pure target-neutral Cobra help pages and human/JSON renderers for `bd branch`,
	`bd diff`, `bd vc`, `bd vc status`, `bd vc commit`, and `bd vc merge`
	(`cmd/bd/branch.go`, `cmd/bd/diff.go`, `cmd/bd/vc.go`, `beadshx-m13-05` Slice 1).

	Why: isolating every help page, Go PascalCase `DiffEntry` JSON encoder,
	`outputJSON` map renderer, and styled human printer in a zero-I/O class
	allows exact verification under pure Haxe `--interp` unit tests.
**/
final class VcView {
	/** Zero Go `time.Time` JSON encoding emitted for unset `CreatedAt` / `UpdatedAt` on `types.Issue`. */
	static inline final ZERO_GO_TIME_JSON = "0001-01-01T00:00:00Z";

	// =========================================================================
	// Cobra Help Pages (`cmd/bd/branch.go`, `cmd/bd/diff.go`, `cmd/bd/vc.go`)
	// =========================================================================

	/** Renders `bd branch --help` (`cmd/bd/branch.go:11-23`). */
	public static function branchHelp(globalFlags:String):String {
		return [
			"List all branches or create a new branch.",
			"",
			"This command requires the Dolt storage backend. Without arguments,",
			"it lists all branches. With an argument, it creates a new branch.",
			"",
			"Examples:",
			"  bd branch                    # List all branches",
			"  bd branch feature-xyz        # Create a new branch named feature-xyz",
			"",
			"Usage:",
			"  bd branch [name] [flags]",
			"",
			"Flags:",
			"  -h, --help   help for branch",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd diff --help` (`cmd/bd/diff.go:12-27`). */
	public static function diffHelp(globalFlags:String):String {
		return [
			"Show the differences in issues between two commits or branches.",
			"",
			"The refs can be:",
			"- Commit hashes (e.g., abc123def)",
			"- Branch names (e.g., main, feature-branch)",
			"- Special refs like HEAD, HEAD~1",
			"",
			"Examples:",
			"  bd diff main feature-branch   # Compare main to feature branch",
			"  bd diff HEAD~5 HEAD           # Show changes in last 5 commits",
			"  bd diff abc123 def456         # Compare two specific commits",
			"",
			"Usage:",
			"  bd diff <from-ref> <to-ref> [flags]",
			"",
			"Flags:",
			"  -h, --help   help for diff",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd vc --help` and bare `bd vc` (`cmd/bd/vc.go:16-27,308-310`). */
	public static function vcGroupHelp(globalFlags:String):String {
		return [
			"Version control operations for the beads database.",
			"",
			"These commands provide git-like version control for your issue data, including branching, merging, and",
			"viewing history.",
			"",
			"Note: 'bd history', 'bd diff', and 'bd branch' also work for quick access.",
			"This subcommand provides additional operations like merge and commit.",
			"",
			"Usage:",
			"  bd vc [command]",
			"",
			"Available Commands:",
			"  commit      Create a commit with all staged changes",
			"  merge       Merge a branch into the current branch",
			"  status      Show current branch and uncommitted changes",
			"",
			"Flags:",
			"  -h, --help   help for vc",
			""
		].join("\n") + "\n" + globalFlags + "\nUse \"bd vc [command] --help\" for more information about a command.\n";
	}

	/** Renders `bd vc status --help` (`cmd/bd/vc.go:256-265`). */
	public static function vcStatusHelp(globalFlags:String):String {
		return [
			"Show the current branch, commit hash, and any uncommitted changes.",
			"",
			"Examples:",
			"  bd vc status",
			"",
			"Usage:",
			"  bd vc status [flags]",
			"",
			"Flags:",
			"  -h, --help   help for status",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd vc commit --help` (`cmd/bd/vc.go:169-179,305-306`). */
	public static function vcCommitHelp(globalFlags:String):String {
		return [
			"Create a new Dolt commit with all current changes.",
			"",
			"Examples:",
			"  bd vc commit -m \"Added new feature issues\"",
			"  bd vc commit --message \"Fixed priority on several issues\"",
			"  echo \"Multi-line message\" | bd vc commit --stdin",
			"",
			"Usage:",
			"  bd vc commit [flags]",
			"",
			"Flags:",
			"  -h, --help             help for commit",
			"  -m, --message string   Commit message",
			"      --stdin            Read commit message from stdin",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/** Renders `bd vc merge --help` (`cmd/bd/vc.go:61-75,304`). */
	public static function vcMergeHelp(globalFlags:String):String {
		return [
			"Merge the specified branch into the current branch.",
			"",
			"If there are merge conflicts, they will be reported. You can resolve",
			"conflicts with --strategy.",
			"",
			"Examples:",
			"  bd vc merge feature-xyz                    # Merge feature-xyz into current branch",
			"  bd vc merge feature-xyz --strategy ours    # Merge, preferring our changes on conflict",
			"  bd vc merge feature-xyz --strategy theirs  # Merge, preferring their changes on conflict",
			"",
			"Usage:",
			"  bd vc merge <branch> [flags]",
			"",
			"Flags:",
			"  -h, --help              help for merge",
			"      --strategy string   Conflict resolution strategy: 'ours' or 'theirs'",
			""
		].join("\n") + "\n" + globalFlags;
	}

	// =========================================================================
	// JSON Renderers (`cmd/bd/branch.go`, `cmd/bd/diff.go`, `cmd/bd/vc.go`)
	// =========================================================================

	/**
		Renders `bd branch --json` (`cmd/bd/branch.go:50-55`).
		Keys follow Go map alphabetical order (`branches`, `current`, `schema_version`)
		for `writeRenderedJsonStdout` compatibility with `BD_JSON_ENVELOPE=1`.
	**/
	public static function renderBranchListJson(current:String, branches:Array<String>):String {
		final branchesJson = if (branches.length == 0) {
			"null";
		} else {
			final items = [for (b in branches) '    ${Json.stringify(b)}'];
			'[\n${items.join(",\n")}\n  ]';
		};
		return '{\n  "branches": ${branchesJson},\n  "current": ${Json.stringify(current)},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd branch <name> --json` (`cmd/bd/branch.go:74-78`).
		Keys follow Go map alphabetical order (`created`, `schema_version`).
	**/
	public static function renderBranchCreatedJson(branchName:String):String {
		return '{\n  "created": ${Json.stringify(branchName)},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders non-empty `bd diff <from> <to> --json` (`cmd/bd/diff.go:55-57`).

		Because upstream passes a Go slice (`[]*storage.DiffEntry`) to `outputJSON`,
		legacy mode emits a bare JSON array with NO `schema_version` field and exact
		Go PascalCase keys (`IssueID`, `DiffType`, `OldValue`, `NewValue`), while
		`BD_JSON_ENVELOPE=1` wraps the array under `{"data": ..., "schema_version": 1}`.
	**/
	public static function renderDiffJson(entries:Array<DiffEntry>, envelope:Bool):String {
		final arr = if (entries.length == 0) {
			"[]";
		} else {
			final items = new Array<String>();
			for (entry in entries) {
				final oldJson = entry.oldValue != null ? renderDiffIssueJson(entry.oldValue, "    ") : "null";
				final newJson = entry.newValue != null ? renderDiffIssueJson(entry.newValue, "    ") : "null";
				final fields = [
					'    "IssueID": ${Json.stringify(entry.issueId)}',
					'    "DiffType": ${Json.stringify(entry.diffType)}',
					'    "OldValue": ${oldJson}',
					'    "NewValue": ${newJson}'
				];
				items.push('  {\n${fields.join(",\n")}\n  }');
			}
			'[\n${items.join(",\n")}\n]';
		};
		final escaped = escapeJsonHtml(arr);
		if (!envelope)
			return escaped + "\n";
		final indented = StringTools.replace(escaped, "\n", "\n  ");
		return '{\n  "data": ${indented},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd vc status --json` (`cmd/bd/vc.go:288-293`).
		Keys follow Go map alphabetical order (`branch`, `commit`, `schema_version`).
	**/
	public static function renderVcStatusJson(branch:String, commit:String):String {
		return '{\n  "branch": ${Json.stringify(branch)},\n  "commit": ${Json.stringify(commit)},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd vc commit --json` when nothing was committed (`cmd/bd/vc.go:214,237`).
	**/
	public static function renderVcCommitNothingJson():String {
		return '{\n  "committed": false,\n  "message": "nothing to commit",\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd vc commit --json` after creating a new commit (`cmd/bd/vc.go:244-248`).
	**/
	public static function renderVcCommitCreatedJson(hash:String, message:String):String {
		return '{\n  "committed": true,\n  "hash": ${Json.stringify(hash)},\n  "message": ${Json.stringify(message)},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd vc merge <branch> --json` for a conflict-free merge
		(`cmd/bd/vc.go:118-123,154-159`).
	**/
	public static function renderVcMergeCleanJson(branch:String):String {
		return '{\n  "conflicts": 0,\n  "merged": ${Json.stringify(branch)},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd vc merge <branch> --strategy <ours|theirs> --json` when one or
		more conflicts were resolved (`cmd/bd/vc.go:106-112`).
	**/
	public static function renderVcMergeResolvedJson(branch:String, conflictCount:Int, strategy:String):String {
		return
			'{\n  "conflicts": ${conflictCount},\n  "merged": ${Json.stringify(branch)},\n  "resolved_with": ${Json.stringify(strategy)},\n  "schema_version": 1\n}\n';
	}

	/**
		Renders `bd vc merge <branch> --json` when unresolved conflicts remain
		(`cmd/bd/vc.go:139-144`).

		In legacy mode (`!enveloped`), Go's `wrapWithSchemaVersion` round-trips the
		map through `map[string]interface{}`, sorting every nested `storage.Conflict`
		object alphabetically (`Count`, `Field`, `IssueID`, `OursValue`, `TheirsValue`).
		Under `BD_JSON_ENVELOPE=1`, `storage.Conflict` marshals in struct declaration
		order (`IssueID`, `Field`, `OursValue`, `TheirsValue`, `Count`).
	**/
	public static function renderVcMergeConflictsJson(branch:String, conflicts:Array<DoltMergeConflictSummary>, enveloped:Bool):String {
		final items = new Array<String>();
		for (c in conflicts) {
			final fields = if (enveloped) {
				[
					'      "IssueID": ""',
					'      "Field": ${Json.stringify(c.table)}',
					'      "OursValue": null',
					'      "TheirsValue": null',
					'      "Count": ${c.count}'
				];
			} else {
				[
					'      "Count": ${c.count}',
					'      "Field": ${Json.stringify(c.table)}',
					'      "IssueID": ""',
					'      "OursValue": null',
					'      "TheirsValue": null'
				];
			};
			items.push('    {\n${fields.join(",\n")}\n    }');
		}
		final arr = items.length == 0 ? "[]" : '[\n${items.join(",\n")}\n  ]';
		return '{\n  "conflicts": ${arr},\n  "merged": ${Json.stringify(branch)},\n  "schema_version": 1\n}\n';
	}

	// =========================================================================
	// Human Renderers (`cmd/bd/branch.go`, `cmd/bd/diff.go`, `cmd/bd/vc.go`)
	// =========================================================================

	/** Renders `bd branch` human branch listing (`cmd/bd/branch.go:57-65`). */
	public static function renderBranchListHuman(current:String, branches:Array<String>, renderAccent:String->String, renderInProgress:String->String):String {
		final buf = new StringBuf();
		buf.add('\n${renderAccent("🌿")} Branches:\n\n');
		for (branch in branches) {
			if (branch == current)
				buf.add('  * ${renderInProgress(branch)}\n');
			else
				buf.add('    ${branch}\n');
		}
		buf.add("\n");
		return buf.toString();
	}

	/** Renders `bd branch <name>` human creation confirmation (`cmd/bd/branch.go:80`). */
	public static function renderBranchCreatedHuman(branchName:String, renderAccent:String->String):String {
		return 'Created branch: ${renderAccent(branchName)}\n';
	}

	/** Renders `bd diff` empty-diff notice (emitted even under `--json`, `cmd/bd/diff.go:50-53`). */
	public static function renderDiffEmptyHuman(fromRef:String, toRef:String):String {
		return 'No changes between ${fromRef} and ${toRef}\n';
	}

	/** Renders non-empty `bd diff` human output (`cmd/bd/diff.go:60-137`). */
	public static function renderDiffHuman(fromRef:String, toRef:String, entries:Array<DiffEntry>, renderAccent:String->String, renderMuted:String->String,
			renderStatusOpen:String->String, renderStatusInProgress:String->String):String {
		final buf = new StringBuf();
		buf.add('\n${renderAccent("📊")} Changes from ${renderMuted(fromRef)} to ${renderMuted(toRef)} (${entries.length} issues affected)\n\n');

		final added = new Array<DiffEntry>();
		final modified = new Array<DiffEntry>();
		final removed = new Array<DiffEntry>();
		for (entry in entries) {
			switch entry.diffType {
				case "added":
					added.push(entry);
				case "modified":
					modified.push(entry);
				case "removed":
					removed.push(entry);
				case _:
			}
		}

		if (added.length > 0) {
			buf.add('${renderAccent("+")} Added (${added.length}):\n');
			for (entry in added) {
				if (entry.newValue != null)
					buf.add('  + ${renderStatusOpen(entry.issueId)}: ${entry.newValue.title}\n');
				else
					buf.add('  + ${renderStatusOpen(entry.issueId)}\n');
			}
			buf.add("\n");
		}

		if (modified.length > 0) {
			buf.add('${renderAccent("~")} Modified (${modified.length}):\n');
			for (entry in modified) {
				buf.add('  ~ ${renderStatusInProgress(entry.issueId)}');
				if (entry.oldValue != null && entry.newValue != null) {
					final changes = VcRules.diffModifiedChanges(entry.oldValue, entry.newValue);
					if (changes.length > 0)
						buf.add(' (${renderMuted(changes.join(", "))})');
				}
				buf.add("\n");
			}
			buf.add("\n");
		}

		if (removed.length > 0) {
			buf.add('${renderAccent("-")} Removed (${removed.length}):\n');
			for (entry in removed) {
				if (entry.oldValue != null)
					buf.add('  - ${renderMuted(entry.issueId)}: ${renderMuted(entry.oldValue.title)}\n');
				else
					buf.add('  - ${renderMuted(entry.issueId)}\n');
			}
			buf.add("\n");
		}

		return buf.toString();
	}

	/** Renders `bd vc status` human output (`cmd/bd/vc.go:295-298`). */
	public static function renderVcStatusHuman(branch:String, commit:String, renderAccent:String->String, renderInProgress:String->String,
			renderMuted:String->String):String {
		return '\n${renderAccent("📊")} Version Control Status\n\n'
			+ '  Branch: ${renderInProgress(branch)}\n'
			+ '  Commit: ${renderMuted(VcRules.shortCommitHash(commit))}\n\n';
	}

	/** Renders `bd vc commit` human nothing-to-commit notice (`cmd/bd/vc.go:216,239`). */
	public static function renderVcCommitNothingHuman():String {
		return "Nothing to commit\n";
	}

	/** Renders `bd vc commit` human success confirmation (`cmd/bd/vc.go:251`). */
	public static function renderVcCommitCreatedHuman(hash:String, renderMuted:String->String):String {
		return 'Created commit ${renderMuted(VcRules.shortCommitHash(hash))}\n';
	}

	/** Renders `bd vc merge <branch>` human clean-merge confirmation (`cmd/bd/vc.go:124,161`). */
	public static function renderVcMergeCleanHuman(branch:String, renderAccent:String->String):String {
		return 'Successfully merged ${renderAccent(branch)}\n';
	}

	/** Renders `bd vc merge <branch> --strategy <ours|theirs>` human resolved-merge confirmation (`cmd/bd/vc.go:113-114`). */
	public static function renderVcMergeResolvedHuman(branch:String, conflictCount:Int, strategy:String, renderAccent:String->String):String {
		return 'Merged ${renderAccent(branch)} with ${conflictCount} conflicts resolved using \'${strategy}\' strategy\n';
	}

	/** Renders `bd vc merge <branch>` human unresolved-conflicts summary (`cmd/bd/vc.go:146-150`). */
	public static function renderVcMergeConflictsHuman(branch:String, conflicts:Array<DoltMergeConflictSummary>, renderAccent:String->String):String {
		final buf = new StringBuf();
		buf.add('\n${renderAccent("!!")} Merge completed with conflicts:\n\n');
		for (c in conflicts)
			buf.add('  - ${c.table}\n');
		buf.add('\nResolve conflicts with: bd vc merge ${branch} --strategy [ours|theirs]\n\n');
		return buf.toString();
	}

	// =========================================================================
	// Internal JSON helpers
	// =========================================================================

	static function renderDiffIssueJson(issue:DiffIssueSnapshot, indent:String):String {
		final inner = indent + "  ";
		final fields = new Array<String>();
		fields.push('${inner}"id": ${Json.stringify(issue.id)}');
		fields.push('${inner}"title": ${Json.stringify(issue.title)}');
		if (issue.description != "")
			fields.push('${inner}"description": ${Json.stringify(issue.description)}');
		if (issue.status != "")
			fields.push('${inner}"status": ${Json.stringify(issue.status)}');
		fields.push('${inner}"priority": ${issue.priority}');
		fields.push('${inner}"created_at": "${ZERO_GO_TIME_JSON}"');
		fields.push('${inner}"updated_at": "${ZERO_GO_TIME_JSON}"');
		return '{\n${fields.join(",\n")}\n${indent}}';
	}

	static function escapeJsonHtml(json:String):String {
		final ampersands = StringTools.replace(json, "&", "\\u0026");
		final lessThan = StringTools.replace(ampersands, "<", "\\u003c");
		return StringTools.replace(lessThan, ">", "\\u003e");
	}
}
