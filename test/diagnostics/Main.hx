import beadshx.cli.OutputMode;
import beadshx.diagnostic.Diagnostic;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.causeText;
import beadshx.diagnostic.Diagnostic.commandOwnedError;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.Diagnostic.handleErrorWithHintRespectJson;
import beadshx.diagnostic.Diagnostic.routeIds;
import beadshx.diagnostic.DiagnosticCategory;
import beadshx.diagnostic.DiagnosticCategory.categoryClass;
import beadshx.diagnostic.DiagnosticCategory.categoryId;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.diagnostic.DiagnosticCode.diagnosticCodeId;
import beadshx.diagnostic.DiagnosticCode.diagnosticContract;
import beadshx.diagnostic.DiagnosticPresentation.DiagnosticWrite;
import beadshx.diagnostic.DiagnosticPresentation.diagnosticExitStatus;
import beadshx.diagnostic.DiagnosticPresentation.presentDiagnostic;
import beadshx.diagnostic.ExitObservation.exitObservationId;
import beadshx.diagnostic.ExitObservation.exitStatus;
import beadshx.diagnostic.RouteId.routeIdText;
import beadshx.diagnostic.UpstreamDiagnostics.databaseNotFound;
import beadshx.diagnostic.UpstreamDiagnostics.listSkipLabelsConflict;
import beadshx.diagnostic.UpstreamDiagnostics.readOnlyRefusal;
import beadshx.diagnostic.UpstreamDiagnostics.rowCapExceeded;
import beadshx.diagnostic.UpstreamDiagnostics.unknownCommand;
import beadshx.diagnostic.UpstreamDiagnostics.workspaceIdentityMismatch;
import beadshx.store.EmbeddedBuildRefusal.NO_CGO_EMBEDDED_ERROR;
import sys.io.File;

/** One `diagnosticCodes` record of compatibility/error-contracts/plan.json. */
private typedef PlanCode = {
	final id:String;
	final category:String;
	final exitObservation:String;
	final routes:Array<String>;
	final emitted:Bool;
}

/** One `diagnosticCategories` record; `semanticClass` is null only for unclassified failures. */
private typedef PlanCategory = {
	final id:String;
	final semanticClass:Null<String>;
}

private typedef PlanExit = {
	final id:String;
	final code:Int;
	final classes:Array<String>;
}

private typedef PlanRoute = {
	final id:String;
}

private typedef ErrorPlan = {
	final status:String;
	final diagnosticCategories:Array<PlanCategory>;
	final diagnosticCodes:Array<PlanCode>;
	final exitObservations:Array<PlanExit>;
	final diagnosticRoutes:Array<PlanRoute>;
}

/**
	Pins the typed diagnostic taxonomy (BHX-M07-06).

	Why: a failure used to be a bare message string, so nothing said which
	failure it was, which exit status it maps to, or how upstream presents it.
	What: every code has a unique stable id, a category, at least one upstream
	presentation route and an exit observation; the catalog equals the
	`diagnosticCodes` of compatibility/error-contracts/plan.json; and a sample
	of presentations equals the bytes that the command application printed
	before it rendered diagnostics. Parity runs prove the real binary.
	How: the test enumerates the closed enum with `Type.allEnums` and reads
	plan.json with `haxe.Json.parse` into typed records. Both stay in this test;
	product code never enumerates or parses dynamically.
**/
class Main {
	static function main():Void {
		codeContracts();
		planContracts();
		causeContracts();
		presentationContracts();
		noCgoOpenContracts();
		Sys.println('diagnostic taxonomy Haxe contracts: PASS (${Type.allEnums(DiagnosticCode).length} codes)');
	}

	static function codeContracts():Void {
		final seen = new Map<String, Bool>();
		final categories = new Map<String, Bool>();
		final idPattern = ~/^[a-z]+(-[a-z]+)*\.[a-z0-9]+(-[a-z0-9]+)*$/;
		for (code in Type.allEnums(DiagnosticCode)) {
			final id = diagnosticCodeId(code);
			check(idPattern.match(id), 'code id ${id} is not <category>.<name> in lower kebab case');
			check(!seen.exists(id), 'code id ${id} is not unique');
			seen.set(id, true);
			final contract = diagnosticContract(code);
			check(id.split(".")[0] == categoryId(contract.category), 'code ${id} is not in its category ${categoryId(contract.category)}');
			categories.set(categoryId(contract.category), true);
			check(contract.routes.length > 0, 'code ${id} has no presentation route');
			final routes = contract.routes.map(routeIdText);
			for (index in 0...routes.length)
				check(routes.indexOf(routes[index]) == index, 'code ${id} lists the route ${routes[index]} twice');
			final status = exitStatus(contract.exit);
			check(status > 0 && status < 256, 'code ${id} maps to the exit status ${status}');
			check(categoryClass(contract.category) != null || contract.category == Unclassified, 'code ${id} has no semantic class');
		}
		// Every failure family that BHX-M07-06 names has a category with at least one code.
		for (category in Type.allEnums(DiagnosticCategory))
			check(categories.exists(categoryId(category)), 'category ${categoryId(category)} has no code');
	}

	static function planContracts():Void {
		final plan:ErrorPlan = haxe.Json.parse(File.getContent("compatibility/error-contracts/plan.json"));
		equal(plan.status, "implemented");
		final codes = Type.allEnums(DiagnosticCode);
		equal(plan.diagnosticCodes.map(record -> record.id).join(","), codes.map(diagnosticCodeId).join(","));
		final exits = new Map<String, PlanExit>();
		for (record in plan.exitObservations)
			exits.set(record.id, record);
		final categoryClasses = new Map<String, Null<String>>();
		for (record in plan.diagnosticCategories)
			categoryClasses.set(record.id, record.semanticClass);
		equal(plan.diagnosticCategories.map(record -> record.id).join(","), Type.allEnums(DiagnosticCategory).map(categoryId).join(","));
		final planRoutes = plan.diagnosticRoutes.map(route -> route.id);
		for (index in 0...codes.length) {
			final record = plan.diagnosticCodes[index];
			final contract = diagnosticContract(codes[index]);
			final id = record.id;
			equal(record.category, categoryId(contract.category), '${id} category');
			equal(record.exitObservation, exitObservationId(contract.exit), '${id} exit observation');
			equal(record.routes.join(","), contract.routes.map(routeIdText).join(","), '${id} routes');
			equal(Std.string(record.emitted), Std.string(contract.emitted), '${id} emitted');
			final exit = exits.get(record.exitObservation);
			check(exit != null, '${id} names the unknown exit observation ${record.exitObservation}');
			equal(Std.string(exit.code), Std.string(exitStatus(contract.exit)), '${id} exit status');
			final semanticClass = categoryClasses.get(record.category);
			equal(Std.string(semanticClass), Std.string(categoryClass(contract.category)), '${id} semantic class');
			if (semanticClass != null)
				check(exit.classes.indexOf(semanticClass) >= 0, '${id}: ${record.exitObservation} does not allow the class ${semanticClass}');
			for (route in record.routes)
				check(planRoutes.indexOf(route) >= 0, '${id} names the unknown route ${route}');
		}
	}

	/** A cause chain renders as Go's `%w` wraps and `errors.Join` print it, so upstream's joined texts survive. */
	static function causeContracts():Void {
		equal(causeText(CauseMessage("database is locked")), "database is locked");
		equal(causeText(CauseWrapped("failed to open database", CauseMessage("database is locked"))), "failed to open database: database is locked");
		// beadshx-1emw and beadshx-8prp: the body error, then each failed release step, one per line.
		final released = CauseJoined([
			CauseMessage("get issue: boom"),
			CauseMessage("rollback: driver: bad connection"),
			CauseMessage("close connector: busy")
		]);
		equal(causeText(released), "get issue: boom\nrollback: driver: bad connection\nclose connector: busy");
		equal(causeText(CauseWrapped("loading graph", released)), "loading graph: get issue: boom\nrollback: driver: bad connection\nclose connector: busy");
		equal(causeText(CauseJoined([])), "");
	}

	static function presentationContracts():Void {
		// Upstream FatalError for a store that does not open: the same stderr line in both modes.
		final open = handleError(StorageOpenFailed,
			CauseWrapped("failed to open database",
				CauseMessage("embeddeddolt: init schema: embeddeddolt: switching to database: Error 1049: database not found: beads")));
		final openLine = "Error: failed to open database: embeddeddolt: init schema: embeddeddolt: switching to database: Error 1049: database not found: beads\n";
		presents(open, Human, [WriteStderr(openLine)], 1);
		presents(open, Json, [WriteStderr(openLine)], 1);
		equal(routeIds(open.route).map(routeIdText).join(","), "stderr-text");

		// Upstream FatalErrorRespectJSON for a missing issue: stderr text, or a JSON object on stdout.
		final missing = handleErrorRespectJson(NotFoundIssue, CauseMessage("issue 'bd-1' not found"));
		presents(missing, Human, [WriteStderr("Error: issue 'bd-1' not found\n")], 1);
		presents(missing, Json, [
			WriteStdoutJson('{\n  "error": "issue \'bd-1\' not found",\n  "schema_version": 1\n}\n')
		], 1);
		equal(routeIds(missing.route).map(routeIdText).join(","), "json-respecting-stdout");

		final ambiguous = handleErrorRespectJson(AmbiguityIssueId, CauseWrapped("resolving bd", CauseMessage("ambiguous issue ID: bd matches 2 issues")));
		presents(ambiguous, Json, [
			WriteStdoutJson('{\n  "error": "resolving bd: ambiguous issue ID: bd matches 2 issues",\n  "schema_version": 1\n}\n')
		], 1);

		// Upstream HandleErrorWithHintRespectJSON, as graph without an ID prints it.
		final hinted = handleErrorWithHintRespectJson(UsageMissingArgument, CauseMessage("issue ID required"), "Use --all for all open issues");
		presents(hinted, Human, [WriteStderr("Error: issue ID required\nHint: Use --all for all open issues\n")], 1);
		presents(hinted, Json, [
			WriteStdoutJson('{\n  "error": "issue ID required",\n  "hint": "Use --all for all open issues",\n  "schema_version": 1\n}\n')
		], 1);

		final unavailable = handleErrorRespectJson(UnavailableInBuild,
			CauseMessage("config show is not available yet when a user config.yaml exists in this build"));
		presents(unavailable, Human, [
			WriteStderr("Error: config show is not available yet when a user config.yaml exists in this build\n")
		], 1);

		// A joined read error keeps its lines after the one "Error: " prefix.
		final joined = handleError(StorageReadFailed, CauseJoined([CauseMessage("get issue: boom"), CauseMessage("rollback failed")]));
		presents(joined, Json, [WriteStderr("Error: get issue: boom\nrollback failed\n")], 1);

		presents(unknownCommand("frob"), Json, [
			WriteStderr('Error: unknown command "frob" for "bd"\n'),
			WriteStderr("Run 'bd --help' for usage.\n")
		], 1);

		presents(rowCapExceeded(120, "", 100), Human, [
			WriteStderr("Error: too many rows: 120 found, BEADS_MAX_ROWS=100 exceeded.\n"),
			WriteStderr("       Refine the query (add filters, set --limit), or raise the cap with\n       --max-rows N or BEADS_MAX_ROWS=N.\n")
		], 2);
		presents(rowCapExceeded(7, "--max-rows", 3), Json, [
			WriteStderr("Error: too many rows: 7 found, --max-rows=3 exceeded.\n"),
			WriteStderr("       Refine the query (add filters, set --limit), or raise the cap with\n       --max-rows N or BEADS_MAX_ROWS=N.\n")
		], 2);

		final hint = "run 'bd where' to inspect the resolved workspace, or 'bd init' to create a new database";
		presents(databaseNotFound(hint), Json, [
			WriteStderr("Error: no beads database found\n"),
			WriteStderr("Hint: run 'bd where' to inspect the resolved workspace, or 'bd init' to create a new database\n"
				+ "      or set BEADS_DIR to point to your .beads directory\n")
		], 1);

		final skipLabels = "error: --skip-labels cannot be combined with --label,\n"
			+ "       --label-any, --label-pattern, --label-regex,\n"
			+ "       --exclude-label, or --no-labels (the filter).\n"
			+ "       (got: --skip-labels --label --no-labels)\n"
			+ "reason: --skip-labels suppresses the labels JOIN that those\n"
			+ "        filters depend on.\n\n"
			+ "To filter by labels: drop --skip-labels.\n"
			+ "To get a label-free result fast: drop --label flags.\n";
		presents(listSkipLabelsConflict(["--label", "--no-labels"]), Human, [WriteStderr(skipLabels)], 2);
		presents(listSkipLabelsConflict(["--label", "--no-labels"]), Json, [WriteStderr(skipLabels)], 2);

		presents(readOnlyRefusal("orphans --fix", false), Json, [
			WriteStdoutJson('{\n  "error": "operation \'orphans --fix\' is not allowed in read-only mode",\n  "schema_version": 1\n}\n')
		], 1);
		presents(readOnlyRefusal("ready --claim", true), Json, [
			WriteStderr("Error: operation 'ready --claim' is not allowed in read-only mode\n")
		], 1);

		// Upstream validateWorkspaceIdentity: the same stderr block in both modes, then SilentExit's exit status 1.
		final identityBlock = "Error: workspace identity mismatch detected\n\n"
			+ "  metadata.json project_id: other-project\n"
			+ "  database _project_id:     4466a629-4cd8-49a5-b29a-28ff5c03e5b1\n\n"
			+ "This means the CLI config and database belong to different projects.\n"
			+ "Possible causes:\n"
			+ "  • BEADS_DIR points to a different project's .beads/\n"
			+ "  • Dolt server endpoint changed and now serves a different database\n"
			+ "  • metadata.json was copied from another project\n\n"
			+ "Recovery: run 'bd doctor --fix' or 'bd bootstrap' to reconcile workspace metadata "
			+ "with the authoritative database when shared-server metadata drifted.\n"
			+ "To diagnose: bd context --json\n"
			+ "To override: set BEADS_SKIP_IDENTITY_CHECK=1\n";
		final identity = workspaceIdentityMismatch("other-project", "4466a629-4cd8-49a5-b29a-28ff5c03e5b1");
		presents(identity, Human, [WriteStderr(identityBlock)], 1);
		presents(identity, Json, [WriteStderr(identityBlock)], 1);
		equal(routeIds(identity.route).map(routeIdText).join(","), "command-owned");
		equal(causeText(identity.cause), "workspace identity mismatch detected");

		// Upstream's schema-skew block: its own text, or its JSON on stderr under --json.
		final skew = commandOwnedError(SchemaDatabaseAhead, CauseMessage("database schema is ahead of this binary"), "stale binary block\n",
			"{\"error\": \"x\"}\n");
		presents(skew, Human, [WriteStderr("stale binary block\n")], 1);
		presents(skew, Json, [WriteStderr("{\"error\": \"x\"}\n")], 1);
		equal(routeIds(skew.route).map(routeIdText).join(","), "command-owned,structured-stderr");
		equal(routeIds(listSkipLabelsConflict(["--label"]).route).map(routeIdText).join(","), "command-owned");

		// A detail line follows the error line in text only; the JSON route has no place for it.
		final detailed = handleError(UsageInvalidArguments, CauseMessage("unknown flag: --frob"), "Usage:\n  bd [flags]\n\n");
		presents(detailed, Human, [
			WriteStderr("Error: unknown flag: --frob\n"),
			WriteStderr("Usage:\n  bd [flags]\n\n")
		], 1);
	}

	/**
		A build without CGO refuses every embedded store open with upstream's
		nocgoEmbeddedErrMsg word for word, as the pinned upstream source
		declares it, and upstream's pre-run prints it after
		`failed to open database: ` on stderr in every output mode
		(cmd/bd/main.go:1640). No lane runs a no-CGO bdhx yet
		(beadshx-93q9.10), so this checks its words.
	**/
	static function noCgoOpenContracts():Void {
		final source = File.getContent("cmd/bd/store_factory_nocgo.go");
		final declaration = "const nocgoEmbeddedErrMsg = `";
		final start = source.indexOf(declaration);
		check(start >= 0, "cmd/bd/store_factory_nocgo.go declares no nocgoEmbeddedErrMsg");
		final body = start + declaration.length;
		final end = source.indexOf("`", body);
		check(end > body, "nocgoEmbeddedErrMsg is not one raw string");
		final upstream = source.substring(body, end);
		equal(NO_CGO_EMBEDDED_ERROR, upstream, "no-CGO embedded open refusal");
		final open = handleError(StorageOpenFailed, CauseWrapped("failed to open database", CauseMessage(NO_CGO_EMBEDDED_ERROR)));
		presents(open, Human, [WriteStderr('Error: failed to open database: ${upstream}\n')], 1);
		presents(open, Json, [WriteStderr('Error: failed to open database: ${upstream}\n')], 1);
	}

	static function presents(diagnostic:Diagnostic, mode:OutputMode, expected:Array<DiagnosticWrite>, exit:Int):Void {
		final label = '${diagnosticCodeId(diagnostic.code)} in ${mode}';
		equal(presentDiagnostic(diagnostic, mode).map(describe).join("|"), expected.map(describe).join("|"), label);
		equal(Std.string(diagnosticExitStatus(diagnostic)), Std.string(exit), '${label} exit status');
		check(diagnosticContract(diagnostic.code).routes.map(routeIdText).join(",").indexOf(routeIds(diagnostic.route).map(routeIdText)[0]) >= 0,
			'${label}: the code does not list its route');
	}

	static function describe(write:DiagnosticWrite):String {
		return switch write {
			case WriteStderr(text): 'stderr:${text}';
			case WriteStdoutJson(document): 'stdout-json:${document}';
		};
	}

	static function equal(actual:String, expected:String, ?label:String):Void {
		if (actual != expected)
			throw '${label == null ? "" : label + ": "}expected <${expected}> but got <${actual}>';
	}

	static function check(condition:Bool, message:String):Void {
		if (!condition)
			throw message;
	}
}
