package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.ExportView.EXPORT_ROUTE_UNAVAILABLE;
import beadshx.cli.ExportView.buildOwnerExcludeSet;
import beadshx.cli.ExportView.isPollutionTitle;
import beadshx.cli.ExportView.renderExportSummaryStderr;
import beadshx.cli.ExportView.renderMemoryJsonLine;
import beadshx.cli.Invocation;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic.untypedErrorRespectJson;
import beadshx.store.AtomicFileWriter;
import beadshx.store.AtomicFileWriter.AtomicFileOpenOutcome;
import beadshx.store.AtomicFileWriter.AtomicWriteOutcome;
import beadshx.store.EmbeddedStoreAccess;
import beadshx.store.ExportIssueLine;
import beadshx.store.IssueQueryPort;
import beadshx.store.SqlExportReader.ExportReadOptions;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd export` (`cmd/bd/export.go`, `beadshx-m10-06`
	Slice 1):
	- Dispatched via `DomainCommandRouter` -> `CommandGroupSpec`
	- Runs read-only inside one `EmbeddedSession.withRead` transaction via
	  `EmbeddedStoreAccess.exportSnapshot` (preserving `nocgo` builds)
	- Refuses server-mode and proxied workspaces with `EXPORT_ROUTE_UNAVAILABLE`
	- Applies `--scrub` and `created_by` owner exclusions, renders upstream
	  JSONL issue + memory lines, and writes atomically to `-o`/`--output` or
	  stdout.
**/
final class ExportCommand implements CommandGroupSpec {
	public final name:String = "export";

	/** Creates the `export` command group handler. */
	public function new() {}

	/** Returns true when `command` is `Command.Export`. */
	public function handles(command:Command):Bool {
		return command == Export;
	}

	/** Executes `bd export` inside the standard workspace and query lifecycle. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> runWithQuery(ctx, invocation, location, query));
	}

	/** Runs the embedded export read, filters, JSONL rendering, and atomic output write. */
	function runWithQuery(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(EXPORT_ROUTE_UNAVAILABLE));

		final req = invocation.exportReq;
		// Enforce deferred pre-run schema/toolchain checks BEFORE opening any
		// output temp file, matching upstream PersistentPreRunE ordering.
		ctx.checkStoreSchema();

		// Mirror upstream cmd/bd/export.go:117-127: create the atomic temp file
		// up front so unwritable/missing parent directories fail immediately with
		// exit 1 even when 0 issues would be exported under --no-memories.
		var atomicWriter:Null<AtomicFileWriter> = null;
		if (req.outputPath != "") {
			switch AtomicFileWriter.open(req.outputPath) {
				case AtomicOpenFailed(message):
					return ctx.runFailure(invocation.output, untypedErrorRespectJson('failed to create output file: $message'));
				case AtomicOpened(writer):
					atomicWriter = writer;
			}
		}

		return try {
			final config = LayeredConfig.forWorkspace(location.path);
			final databaseName = invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
			final options:ExportReadOptions = {
				all: req.all,
				includeInfra: req.includeInfra,
				includeMemories: req.includeMemories,
				noMemories: req.noMemories,
				yamlInfraTypes: config.list("types.infra")
			};

			final embedded = EmbeddedStoreAccess.exportSnapshot(location.path, databaseName, options);
			if (embedded == null) {
				if (atomicWriter != null)
					atomicWriter.abort();
				return ctx.runFailure(invocation.output, ctx.unavailableInBuild(EXPORT_ROUTE_UNAVAILABLE));
			}
			final snapshot = switch embedded {
				case Failure(message):
					if (atomicWriter != null)
						atomicWriter.abort();
					return ctx.runFailure(invocation.output, untypedErrorRespectJson(message));
				case Success(value):
					value;
			};

			var issues = snapshot.issues;
			if (req.scrub)
				issues = [for (issue in issues) if (!isPollutionTitle(issue.fields.title)) issue];

			final ownerExcludes = buildOwnerExcludeSet(req.excludeOwners, config.getString("export.exclude_owners"), config.getString("export.exclude_owner"),
				snapshot.dbExcludeOwners, snapshot.dbExcludeOwner);
			var filteredOwnerCount = 0;
			if (ownerExcludes.keys().hasNext()) {
				final before = issues.length;
				issues = [for (issue in issues) if (!ownerExcludes.exists(issue.fields.createdBy)) issue];
				filteredOwnerCount = before - issues.length;
			}

			// Upstream exits early without creating/overwriting outputPath ONLY when
			// no issues remain AND --no-memories was requested (cmd/bd/export.go:192-197).
			if (issues.length == 0 && req.noMemories) {
				if (atomicWriter != null)
					atomicWriter.abort();
				if (req.outputPath != "")
					ctx.output.writeStderr("No issues to export.\n");
				return 0;
			}

			final buffer = new StringBuf();
			for (issue in issues) {
				switch ExportIssueLine.render(issue) {
					case Failure(message):
						if (atomicWriter != null)
							atomicWriter.abort();
						return ctx.runFailure(invocation.output, untypedErrorRespectJson(message));
					case Success(line):
						buffer.add(line);
						buffer.add("\n");
				}
			}
			for (memory in snapshot.memories) {
				buffer.add(renderMemoryJsonLine(memory.key, memory.value));
				buffer.add("\n");
			}
			final rendered = buffer.toString();

			if (atomicWriter != null) {
				switch atomicWriter.writeAndCommit(rendered) {
					case AtomicWritten:
					case AtomicCreateFailed(message):
						return ctx.runFailure(invocation.output, untypedErrorRespectJson('failed to create output file: $message'));
					case AtomicWriteFailed(message):
						return ctx.runFailure(invocation.output, untypedErrorRespectJson('failed to write: $message'));
					case AtomicFinalizeFailed(message):
						return ctx.runFailure(invocation.output, untypedErrorRespectJson('failed to finalize export file: $message'));
				}
				final summary = renderExportSummaryStderr(issues.length, snapshot.memories.length, req.outputPath, req.verbose, filteredOwnerCount);
				if (summary != "")
					ctx.output.writeStderr(summary);
			} else if (rendered != "") {
				ctx.output.writeStdout(rendered);
			}

			0;
		} catch (err:haxe.Exception) {
			if (atomicWriter != null)
				atomicWriter.abort();
			throw err;
		};
	}
}
