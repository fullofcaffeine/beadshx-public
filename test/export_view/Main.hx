import beadshx.cli.ExportView.EXPORT_ROUTE_UNAVAILABLE;
import beadshx.cli.ExportView.buildOwnerExcludeSet;
import beadshx.cli.ExportView.escapeJsonHtml;
import beadshx.cli.ExportView.exportHelp;
import beadshx.cli.ExportView.isPollutionTitle;
import beadshx.cli.ExportView.renderExportSummaryStderr;
import beadshx.cli.ExportView.renderMemoryJsonLine;

/** Pure target-neutral unit tests for `beadshx.cli.ExportView` (`--interp`). */
class Main {
	static function main():Void {
		checkPollutionTitles();
		checkOwnerExcludeSet();
		checkMemoryJsonLine();
		checkSummaryStderr();
		checkHelpText();
		checkRouteUnavailableMessage();
		Sys.println("export_view: PASS");
	}

	static function checkPollutionTitles():Void {
		// Positive matches: all 7 prefixes with '-', '_', and RE2 ASCII \s (space, tab, LF, FF, CR), case-insensitive.
		final polluted = [
			"test-pollution",
			"TEST_case",
			"Test with spaces",
			"benchmark-perf",
			"Benchmark_01",
			"sample item",
			"SAMPLE-data",
			"tmp-throwaway",
			"TMP\tindented",
			"temp\nmultiline",
			"Temp" + String.fromCharCode(12) + "formfeed",
			"debug\rcarriage",
			"DEBUG_trace",
			"dummy-record",
			"Dummy item"
		];
		for (title in polluted)
			expectTrue(isPollutionTitle(title), 'expected pollution match for: $title');

		// Negative matches: bare prefix, word continuation, leading space, non-RE2-whitespace, normal titles.
		final clean = [
			"",
			"test",
			"testing feature",
			"benchmarking suite",
			"samples collection",
			"temporary fix",
			"debugger improvement",
			" test-leading-space",
			"my-test-issue",
			"Real feature request",
			"test:colon",
			"test" + String.fromCharCode(11) + "vtab"
		];
		for (title in clean)
			expectFalse(isPollutionTitle(title), 'expected non-pollution for: $title');
	}

	static function checkOwnerExcludeSet():Void {
		// CLI --exclude-owner values stay verbatim (no comma split, no trim); empty strings skipped.
		final cliOnly = buildOwnerExcludeSet(["alice,bob", " spaced ", "", "carol"], "", "", "", "");
		expectTrue(cliOnly.exists("alice,bob"), "CLI flag must keep comma-containing value verbatim");
		expectFalse(cliOnly.exists("alice"), "CLI flag must NOT split on comma");
		expectFalse(cliOnly.exists("bob"), "CLI flag must NOT split on comma");
		expectTrue(cliOnly.exists(" spaced "), "CLI flag must preserve leading/trailing spaces verbatim");
		expectTrue(cliOnly.exists("carol"), "CLI flag must include plain value");
		expectFalse(cliOnly.exists(""), "CLI flag must skip empty string");

		// YAML & DB export.exclude_owners comma-split + trim; export.exclude_owner trims without comma split.
		final nbsp = String.fromCharCode(0xA0);
		final combined = buildOwnerExcludeSet(["cli-owner"], ' yaml-a , ${nbsp}yaml-b${nbsp}, , ', "  yaml-single  ", "db-a,db-b, ", "  db-single\t");
		for (expected in ["cli-owner", "yaml-a", "yaml-b", "yaml-single", "db-a", "db-b", "db-single"])
			expectTrue(combined.exists(expected), 'expected owner in union: $expected');
		expectEqualInt(countKeys(combined), 7, "exact union size");

		// Whitespace-only config values produce an empty set.
		final blank = buildOwnerExcludeSet([""], " ,  , ", "   ", "", "\t\n");
		expectEqualInt(countKeys(blank), 0, "blank config entries produce empty set");
	}

	static function checkMemoryJsonLine():Void {
		final basic = renderMemoryJsonLine("alpha-note", "plain value");
		expectEqualString(basic, '{"_type":"memory","key":"alpha-note","value":"plain value"}', "compact key order");

		final html = renderMemoryJsonLine("k<1>&2", "a < b && c > d");
		expectEqualString(html, '{"_type":"memory","key":"k\\u003c1\\u003e\\u00262","value":"a \\u003c b \\u0026\\u0026 c \\u003e d"}', "HTML escaping");

		final lineSep = String.fromCharCode(0x2028);
		final paraSep = String.fromCharCode(0x2029);
		final unicode = renderMemoryJsonLine("uni", 'café 日本${lineSep}mid${paraSep}end "q"\\s\n');
		expectEqualString(unicode, '{"_type":"memory","key":"uni","value":"café 日本\\u2028mid\\u2029end \\"q\\"\\\\s\\n"}', "Unicode and JSON escaping");

		expectEqualString(escapeJsonHtml("<>&"), "\\u003c\\u003e\\u0026", "escapeJsonHtml helper");
	}

	static function checkSummaryStderr():Void {
		// Stdout export (outputPath == "") emits nothing even when verbose && filtered > 0.
		expectEqualString(renderExportSummaryStderr(5, 2, "", true, 3), "", "stdout export produces empty stderr summary");

		// File export without memories.
		expectEqualString(renderExportSummaryStderr(4, 0, "issues.jsonl", false, 0), "Exported 4 issues to issues.jsonl\n", "issues only summary");

		// File export with memories.
		expectEqualString(renderExportSummaryStderr(4, 2, "full.jsonl", false, 0), "Exported 4 issues and 2 memories to full.jsonl\n",
			"issues and memories summary");

		// File export with verbose + filtered owners > 0.
		expectEqualString(renderExportSummaryStderr(3, 0, "out.jsonl", true, 2),
			"Exported 3 issues to out.jsonl\n  (2 filtered as personal by owner exclusion)\n", "verbose filtered summary");

		// File export with verbose + memories + filtered owners > 0.
		expectEqualString(renderExportSummaryStderr(3, 1, "out.jsonl", true, 1),
			"Exported 3 issues and 1 memories to out.jsonl\n  (1 filtered as personal by owner exclusion)\n", "verbose memories + filtered summary");

		// Non-verbose omits filtered line even when filteredOwnerCount > 0.
		expectEqualString(renderExportSummaryStderr(3, 0, "out.jsonl", false, 2), "Exported 3 issues to out.jsonl\n", "non-verbose omits owner filter line");

		// Verbose with 0 filtered omits filtered line.
		expectEqualString(renderExportSummaryStderr(3, 0, "out.jsonl", true, 0), "Exported 3 issues to out.jsonl\n",
			"verbose with zero filtered omits owner filter line");
	}

	static function checkHelpText():Void {
		final globals = [
			"Global Flags:",
			"      --actor string              Actor name for audit trail (default: $BEADS_ACTOR, git user.name, $USER)",
			"      --cpu-profile               Generate CPU profile for performance analysis",
			"      --database string           Run against a different server database for this invocation, without changing the project's configured database (proxied-server mode only)",
			"      --db string                 Database path (default: auto-discover .beads/*.db). In proxied-server mode, a value that isn't an existing path is treated as a database name override (see --database)",
			"  -C, --directory string          Change to this directory before running the command (like git -C)",
			"      --dolt-auto-commit string   Dolt auto-commit policy (off|on|batch). 'on': commit after each write. 'batch': defer commits to bd dolt commit; uncommitted changes persist in the working set until then (a live batch-mode bd process also flushes on SIGTERM/SIGHUP). Applies to embedded and direct SQL-server modes; proxied-server routes are unaffected. Default: on. Override via config key dolt.auto-commit",
			"      --global                    Use the global shared-server database (beads_global)",
			"      --ignore-schema-skew        Proceed despite forward schema drift (some queries may fail)",
			"      --json                      Output in JSON format",
			"      --mem-profile string        Write heap profile to FILE on exit (also respects BEADS_MEM_PROFILE)",
			"      --no-color                  Disable color output (also: NO_COLOR=1 or CLICOLOR=0)",
			"  -q, --quiet                     Suppress non-essential output (errors only)",
			"      --readonly                  Read-only mode: block write operations (for worker sandboxes)",
			"      --sandbox                   Sandbox mode: disables Dolt auto-push",
			"  -v, --verbose                   Enable verbose/debug output"
		].join("\n") + "\n";

		final help = exportHelp(globals);
		expectTrue(StringTools.startsWith(help, "Export all issues to JSONL (newline-delimited JSON) format.\n"), "help header");
		expectTrue(help.indexOf("  bd export [flags]\n") >= 0, "help usage line");
		expectTrue(help.indexOf("  -o, --output string               Output file path (default: stdout)\n") >= 0, "output flag line");
		expectTrue(help.indexOf("      --verbose                     Print filtered issue count when owners are excluded\n") >= 0, "local verbose flag");
		expectTrue(help.indexOf("--no-memories") < 0, "hidden --no-memories must not appear in help");
		expectTrue(help.indexOf("-v, --verbose") < 0, "shadowed global -v, --verbose must be omitted from Global Flags");
		expectTrue(StringTools.endsWith(help, "      --sandbox                   Sandbox mode: disables Dolt auto-push\n"), "help ends after --sandbox");
		expectFalse(StringTools.endsWith(help, "\n\n"), "help must end with a single newline");
		expectEqualInt(help.length, 3667, "exact upstream byte length (3667)");
	}

	static function checkRouteUnavailableMessage():Void {
		expectEqualString(EXPORT_ROUTE_UNAVAILABLE, "export is not available yet for server-mode or proxied workspaces in this build",
			"route unavailable wording");
	}

	static function countKeys(map:Map<String, Bool>):Int {
		var count = 0;
		for (_ in map.keys())
			count++;
		return count;
	}

	static function expectTrue(condition:Bool, label:String):Void {
		if (!condition)
			throw 'FAIL ($label): expected true';
	}

	static function expectFalse(condition:Bool, label:String):Void {
		if (condition)
			throw 'FAIL ($label): expected false';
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
