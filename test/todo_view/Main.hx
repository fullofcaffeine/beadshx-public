import beadshx.cli.TerminalStyles;
import beadshx.cli.TerminalStyles.StyleSpec;
import beadshx.cli.TerminalStyles.TextStyle;
import beadshx.cli.TodoView.QUICK_ROUTE_UNAVAILABLE;
import beadshx.cli.TodoView.TODO_ADD_ROUTE_UNAVAILABLE;
import beadshx.cli.TodoView.TODO_DONE_ROUTE_UNAVAILABLE;
import beadshx.cli.TodoView.escapeJsonHtml;
import beadshx.cli.TodoView.naturalCompareIds;
import beadshx.cli.TodoView.padRightRunes;
import beadshx.cli.TodoView.parseYamlCustomStatusNames;
import beadshx.cli.TodoView.quickHelp;
import beadshx.cli.TodoView.renderTodoAddedHuman;
import beadshx.cli.TodoView.renderTodoDoneHuman;
import beadshx.cli.TodoView.renderTodoDoneJson;
import beadshx.cli.TodoView.renderTodoIssueJson;
import beadshx.cli.TodoView.renderTodoIssuesJson;
import beadshx.cli.TodoView.renderTodoListHuman;
import beadshx.cli.TodoView.sortTodoIssues;
import beadshx.cli.TodoView.todoAddHelp;
import beadshx.cli.TodoView.todoDoneHelp;
import beadshx.cli.TodoView.todoHelp;
import beadshx.cli.TodoView.todoListHelp;
import beadshx.cli.TodoView.todoListSearchRequest;
import beadshx.cli.TodoView.truncateTodoTitle;
import beadshx.store.JsonInteger;
import beadshx.store.OptionalInt;
import beadshx.store.OptionalIssueInteger;
import beadshx.store.StaleIssue;
import beadshx.store.StoredMetadata;

private final class PlainTextStyle implements TextStyle {
	public function new() {}

	public function render(text:String):String {
		return text;
	}
}

/** Pure target-neutral `--interp` contract suite for `beadshx.cli.TodoView` (`beadshx-m10-03`). */
class Main {
	static function main():Void {
		checkHelpStrings();
		checkNaturalCompareIds();
		checkTruncateAndPad();
		checkSortTodoIssues();
		checkJsonFormatting();
		checkHumanFormatting();
		checkSearchRequestAndHelpers();
		Sys.println("todo_view Haxe contracts: PASS");
	}

	static function plainStyles():TerminalStyles {
		final passthrough = new PlainTextStyle();
		return TerminalStyles.plain((_:StyleSpec) -> passthrough);
	}

	static function sampleIssue(id:String, title:String, priority:Int, status:String = "open", description:String = "", assignee:String = "",
			owner:String = "", createdBy:String = "", labels:Array<String> = null):StaleIssue {
		return {
			id: id,
			title: title,
			description: description,
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: status,
			priority: JsonInteger.fromInt(priority),
			issueType: "task",
			assignee: assignee,
			owner: owner,
			estimatedMinutes: IntegerAbsent,
			createdAt: "2026-01-01T00:00:00Z",
			createdBy: createdBy,
			updatedAt: "2026-01-01T00:00:00Z",
			startedAt: "",
			closedAt: "",
			closeReason: "",
			closedBySession: "",
			dueAt: "",
			deferUntil: "",
			externalRef: null,
			sourceSystem: "",
			metadata: StoredMetadata.fromSql(""),
			wispType: "",
			moleculeType: "",
			labels: labels != null ? labels : [],
			longFields: {
				contentHash: "",
				isBlocked: false,
				leaseExpiresAt: "",
				heartbeatAt: "",
				leaseGrantedNode: "",
				rowVersion: JsonInteger.fromInt(0),
				compactionLevel: JsonInteger.fromInt(0),
				compactedAt: "",
				compactedAtCommit: null,
				originalSize: JsonInteger.fromInt(0),
				sourceRepo: "",
				sender: "",
				ephemeral: false,
				noHistory: false,
				storageClass: "",
				pinned: false,
				template: false,
				bondedFrom: [],
				awaitType: "",
				awaitId: "",
				timeout: "",
				timeoutNanos: JsonInteger.fromInt(0),
				waiters: [],
				sourceFormula: "",
				sourceLocation: "",
				workType: "",
				eventKind: "",
				actor: "",
				target: "",
				payload: "",
				isLitePartial: false
			}
		};
	}

	static function checkHelpStrings():Void {
		final globals = "Global Flags:\n  -v, --verbose   Enable verbose/debug output\n";

		final qh = quickHelp(globals);
		expectTrue(StringTools.startsWith(qh, "Quick capture creates an issue and outputs only the issue ID.\n"), "quickHelp header");
		expectTrue(qh.indexOf("Usage:\n  bd q [title] [flags]\n") >= 0, "quickHelp usage");
		expectTrue(qh.indexOf("  -h, --help              help for q\n") >= 0, "quickHelp -h");
		expectTrue(qh.indexOf("  -l, --labels strings    Labels\n") >= 0, "quickHelp -l");
		expectTrue(qh.indexOf("      --parent string     Parent issue ID for hierarchical child (e.g., 'bd-a3f8e9')\n") >= 0, "quickHelp --parent");
		expectTrue(qh.indexOf("  -p, --priority string   Priority (0-4 or P0-P4) (default \"2\")\n") >= 0, "quickHelp -p");
		expectTrue(qh.indexOf("  -t, --type string       Issue type (default \"task\")\n") >= 0, "quickHelp -t");
		expectTrue(StringTools.endsWith(qh, "\n" + globals), "quickHelp globals");

		final th = todoHelp(globals);
		expectTrue(StringTools.startsWith(th, "Manage TODO items as lightweight task issues.\n"), "todoHelp header");
		expectTrue(th.indexOf("Usage:\n  bd todo [flags]\n  bd todo [command]\n") >= 0, "todoHelp usage");
		expectTrue(th.indexOf("Available Commands:\n  add         Add a new TODO item\n  done        Mark TODO(s) as done\n  list        List TODO items\n") >= 0,
			"todoHelp subcommands");
		expectTrue(StringTools.endsWith(th, "\nUse \"bd todo [command] --help\" for more information about a command.\n"), "todoHelp footer");

		final tah = todoAddHelp(globals);
		expectTrue(StringTools.startsWith(tah, "Add a new TODO item\n\nUsage:\n  bd todo add <title> [flags]\n"), "todoAddHelp header");
		expectTrue(tah.indexOf("  -d, --description string   Description\n") >= 0, "todoAddHelp -d");
		expectTrue(tah.indexOf("  -h, --help                 help for add\n") >= 0, "todoAddHelp -h");
		expectTrue(tah.indexOf("  -p, --priority int         Priority (0-4, default 2) (default 2)\n") >= 0, "todoAddHelp -p");
		expectTrue(StringTools.endsWith(tah, "\n" + globals), "todoAddHelp globals");

		final tlh = todoListHelp(globals);
		expectTrue(StringTools.startsWith(tlh, "List TODO items\n\nUsage:\n  bd todo list [flags]\n"), "todoListHelp header");
		expectTrue(tlh.indexOf("      --all    Show all TODOs including completed\n") >= 0, "todoListHelp --all");
		expectTrue(tlh.indexOf("  -h, --help   help for list\n") >= 0, "todoListHelp -h");
		expectTrue(StringTools.endsWith(tlh, "\n" + globals), "todoListHelp globals");

		final tdh = todoDoneHelp(globals);
		expectTrue(StringTools.startsWith(tdh, "Mark TODO(s) as done\n\nUsage:\n  bd todo done <id> [<id>...] [flags]\n"), "todoDoneHelp header");
		expectTrue(tdh.indexOf("  -h, --help            help for done\n") >= 0, "todoDoneHelp -h");
		expectTrue(tdh.indexOf("      --reason string   Reason for closing (default: Completed)\n") >= 0, "todoDoneHelp --reason");
		expectTrue(StringTools.endsWith(tdh, "\n" + globals), "todoDoneHelp globals");
	}

	static function checkNaturalCompareIds():Void {
		expectTrue(naturalCompareIds("bd-e.4", "bd-e.10") < 0, "bd-e.4 < bd-e.10");
		expectTrue(naturalCompareIds("bd-e.10", "bd-e.4") > 0, "bd-e.10 > bd-e.4");
		expectTrue(naturalCompareIds("td-2", "td-10") < 0, "td-2 < td-10");
		expectTrue(naturalCompareIds("td-1.2", "td-1.10") < 0, "td-1.2 < td-1.10");
		expectEqualInt(naturalCompareIds("td-01", "td-1"), 0, "leading zeros numeric equality");
		expectTrue(naturalCompareIds("td-a", "td-b") < 0, "lexicographic fallback");
		expectTrue(naturalCompareIds("td-1", "td-1.1") < 0, "fewer segments first");
		expectEqualInt(naturalCompareIds("td-abc", "td-abc"), 0, "identical ids");
	}

	static function checkTruncateAndPad():Void {
		expectEqualString(truncateTodoTitle("anything", 0), "", "maxLen 0");
		expectEqualString(truncateTodoTitle("anything", -5), "", "negative maxLen");
		expectEqualString(truncateTodoTitle("short", 40), "short", "short fits");

		final exact40 = "1234567890123456789012345678901234567890";
		expectEqualString(truncateTodoTitle(exact40, 40), exact40, "exact 40 bytes unchanged");
		expectEqualString(truncateTodoTitle(exact40 + "X", 40), "1234567890123456789012345678901234567...", "41 bytes truncated to 37 + ...");

		// maxLen <= 3 trims without ellipsis and never splits multi-byte UTF-8.
		expectEqualString(truncateTodoTitle("abcdef", 3), "abc", "maxLen 3 ascii");
		expectEqualString(truncateTodoTitle("éabc", 1), "", "maxLen 1 cannot fit 2-byte UTF-8 rune");
		expectEqualString(truncateTodoTitle("éabc", 2), "é", "maxLen 2 fits 2-byte UTF-8 rune");
		expectEqualString(truncateTodoTitle("日本語", 3), "日", "maxLen 3 fits 3-byte UTF-8 rune");

		// UTF-8 byte boundary backoff when maxLen > 3: 36 ASCII + 'é' (2 bytes) + "bcd" (3 bytes) = 41 bytes.
		final utf8Boundary = "123456789012345678901234567890123456ébcd";
		expectEqualString(truncateTodoTitle(utf8Boundary, 40), "123456789012345678901234567890123456...", "mid-rune cut backs off cleanly");

		// padRightRunes counts Unicode code points (matching Go %-40s), not UTF-8 bytes.
		final paddedAscii = padRightRunes("hello", 10);
		expectEqualString(paddedAscii, "hello     ", "ascii pad to 10");
		final paddedUtf8 = padRightRunes("café", 6);
		expectEqualString(paddedUtf8, "café  ", "4-rune 5-byte utf8 pads by 2 spaces to width 6");
		expectEqualString(padRightRunes("already-long", 5), "already-long", "wider than target unchanged");
	}

	static function checkSortTodoIssues():Void {
		final a = sampleIssue("td-e.10", "Later child", 2);
		final b = sampleIssue("td-e.4", "Earlier child", 2);
		final c = sampleIssue("td-z9", "Urgent item", 0);
		final original = [a, b, c];
		final sorted = sortTodoIssues(original);

		expectEqualString(sorted[0].id, "td-z9", "priority 0 first");
		expectEqualString(sorted[1].id, "td-e.4", "natural ID order within same priority");
		expectEqualString(sorted[2].id, "td-e.10", "td-e.10 after td-e.4");
		// Original slice must stay untouched for pre-sort JSON serialization.
		expectEqualString(original[0].id, "td-e.10", "sortTodoIssues does not mutate input");
	}

	static function checkJsonFormatting():Void {
		// Empty list MUST serialize as Go nil slice -> "null\n" (NOT "[]\n").
		switch renderTodoIssuesJson([]) {
			case Success(out):
				expectEqualString(out, "null\n", "empty todo list JSON is null");
			case Failure(err):
				throw 'unexpected error: $err';
		}

		// Single issue JSON (bd todo add --json): raw 2-space indent, struct order, HTML escaped, no schema_version.
		final created = sampleIssue("td-abc", "Buy <milk> & eggs", 1, "open", "A < B && C > D", "alice", "alice@example.invalid", "alice");
		switch renderTodoIssueJson(created) {
			case Success(out):
				final expected = [
					"{",
					'  "id": "td-abc",',
					'  "title": "Buy \\u003cmilk\\u003e \\u0026 eggs",',
					'  "description": "A \\u003c B \\u0026\\u0026 C \\u003e D",',
					'  "status": "open",',
					'  "priority": 1,',
					'  "issue_type": "task",',
					'  "assignee": "alice",',
					'  "owner": "alice@example.invalid",',
					'  "created_at": "2026-01-01T00:00:00Z",',
					'  "created_by": "alice",',
					'  "updated_at": "2026-01-01T00:00:00Z"',
					"}",
					""
				].join("\n");
				expectEqualString(out, expected, "renderTodoIssueJson exact format");
				expectTrue(out.indexOf("schema_version") < 0, "no schema_version in todo add JSON");
			case Failure(err):
				throw 'unexpected error: $err';
		}

		// Non-empty list JSON preserves caller order (before human sorting) and includes labels.
		final first = sampleIssue("td-2", "Second priority", 3, "open", "", "", "", "", ["alpha"]);
		final second = sampleIssue("td-1", "First priority", 1);
		switch renderTodoIssuesJson([first, second]) {
			case Success(out):
				expectTrue(out.indexOf('"id": "td-2"') < out.indexOf('"id": "td-1"'), "list JSON preserves pre-sort order");
				expectTrue(out.indexOf('"labels": [\n      "alpha"\n    ]') >= 0, "list JSON renders labels");
				expectTrue(out.indexOf("schema_version") < 0, "no schema_version in todo list JSON");
			case Failure(err):
				throw 'unexpected error: $err';
		}

		// todo done JSON: empty closedIds -> "closed": null; non-empty -> 2-space array; HTML escaped.
		expectEqualString(renderTodoDoneJson([], "Completed"), '{\n  "closed": null,\n  "reason": "Completed"\n}\n', "todo done JSON empty closed is null");
		expectEqualString(renderTodoDoneJson(["td-1", "td-2"], "Fixed <a&b>"),
			'{\n  "closed": [\n    "td-1",\n    "td-2"\n  ],\n  "reason": "Fixed \\u003ca\\u0026b\\u003e"\n}\n', "todo done JSON populated + HTML escaped");

		final lineSep = String.fromCharCode(0x2028);
		final paraSep = String.fromCharCode(0x2029);
		expectEqualString(escapeJsonHtml('<>&${lineSep}${paraSep}'), "\\u003c\\u003e\\u0026\\u2028\\u2029", "escapeJsonHtml all 5 chars");
	}

	static function checkHumanFormatting():Void {
		final styles = plainStyles();

		expectEqualString(renderTodoAddedHuman("td-1", "Buy groceries", styles), "Created td-1: Buy groceries\n", "todo add human");
		expectEqualString(renderTodoListHuman([], styles), "No TODOs found\n", "todo list empty human");

		final items = [
			sampleIssue("td-10", "This title is deliberately longer than forty bytes to test truncation", 2, "open"),
			sampleIssue("td-2", "Short task", 2, "open"),
			sampleIssue("td-1", "Critical fix", 0, "in_progress"),
			sampleIssue("td-3", "Finished work", 3, "closed")
		];
		final rendered = renderTodoListHuman(items, styles);
		final expected = [
			"  ◐ td-1  Critical fix                              P0  in_progress",
			"  ○ td-2  Short task                                P2  open",
			"  ○ td-10  This title is deliberately longer tha...  P2  open",
			"  ✓ td-3  Finished work                             P3  closed",
			"",
			"Total: 4 TODOs",
			""
		].join("\n");
		expectEqualString(rendered, expected, "todo list human sorted and aligned");

		expectEqualString(renderTodoDoneHuman([], styles), "", "todo done empty human");
		expectEqualString(renderTodoDoneHuman(["td-1", "td-2"], styles), "Closed td-1\nClosed td-2\n", "todo done human");
	}

	static function checkSearchRequestAndHelpers():Void {
		final openReq = todoListSearchRequest(false);
		expectEqualString(openReq.issueType, "task", "open req issueType");
		expectEqualString(openReq.status, "open", "open req status");
		expectEqualString(openReq.sortBy, "", "open req preserves storage sort");
		expectTrue(openReq.all && openReq.includeTemplates && openReq.includeGates && openReq.includeInfra, "open req disables list exclusions");
		switch openReq.limit {
			case IntPresent(0):
			case other:
				throw 'expected IntPresent(0), got $other';
		}

		final allReq = todoListSearchRequest(true);
		expectEqualString(allReq.issueType, "task", "all req issueType");
		expectEqualString(allReq.status, "", "all req status empty");

		final statuses = parseYamlCustomStatusNames(["review:wip", " qa ", "", "shipped:done"]);
		expectEqualString(statuses.join(","), "review,qa,shipped", "parseYamlCustomStatusNames");

		expectEqualString(QUICK_ROUTE_UNAVAILABLE, "q is not available yet for server-mode or proxied workspaces in this build", "quick route message");
		expectEqualString(TODO_ADD_ROUTE_UNAVAILABLE, "todo add is not available yet for server-mode or proxied workspaces in this build",
			"todo add route message");
		expectEqualString(TODO_DONE_ROUTE_UNAVAILABLE, "todo done is not available yet for server-mode or proxied workspaces in this build",
			"todo done route message");
	}

	static function expectTrue(condition:Bool, label:String):Void {
		if (!condition)
			throw 'FAIL ($label): expected true';
	}

	static function expectEqualInt(actual:Int, expected:Int, label:String):Void {
		if (actual != expected)
			throw 'FAIL ($label): got $actual, want $expected';
	}

	static function expectEqualString(actual:String, expected:String, label:String):Void {
		if (actual != expected)
			throw 'FAIL ($label):\n  got:  $actual\n  want: $expected';
	}
}
