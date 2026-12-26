package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.ImportStreamReader;
import beadshx.cli.ImportStreamReader.ImportFileStat;
import beadshx.cli.ImportView.IMPORT_ROUTE_UNAVAILABLE;
import beadshx.cli.ImportView.ImportResultView;
import beadshx.cli.ImportView.emptyFileImportResult;
import beadshx.cli.ImportView.renderChunkProgress;
import beadshx.cli.ImportView.renderDeferredDepProgress;
import beadshx.cli.ImportView.renderEmptyFileHuman;
import beadshx.cli.ImportView.renderImportDryRunHuman;
import beadshx.cli.ImportView.renderImportJson;
import beadshx.cli.ImportView.renderImportOutcomeHuman;
import beadshx.cli.Invocation;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.store.EmbeddedStoreAccess;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.ImportRules;
import beadshx.store.ImportRules.ImportAssembledOutcome;
import beadshx.store.ImportRules.ImportChangePlan;
import beadshx.store.ImportRules.ImportIssue;
import beadshx.store.ImportRules.LocalIssueComparable;
import beadshx.store.IssueListItem;
import beadshx.store.IssueQueryPort;
import beadshx.store.OptionalInt;
import beadshx.store.OptionalIssueInteger;
import beadshx.store.SqlImportWriter;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd import [file|-]` (`cmd/bd/import.go`,
	`cmd/bd/import_path.go`, `cmd/bd/import_shared.go`, `beadshx-m10-06`):
	- Dispatched via `DomainCommandRouter` -> `CommandGroupSpec`
	- Refuses server-mode and proxied workspaces with `IMPORT_ROUTE_UNAVAILABLE`
	- Runs `ctx.checkStoreSchema()` BEFORE input file I/O or writes
	- Supports `-i`/`--input`, positional file, `-` stdin, redirected-stdin
	  guard, default `import.path` / `issues.jsonl` / `global-issues.jsonl`,
	  0-byte empty file exit 0, `--dedup`, `--dry-run`, `--allow-stale`,
	  two-half stale guard + tie preservation, memories, chunking (`>250` rows),
	  single final Dolt commit, and YAML `issue-prefix` DB sync.
**/
final class ImportCommand implements CommandGroupSpec {
	public final name:String = "import";

	/** Creates the `import` command group handler. */
	public function new() {}

	/** Returns true when `command` is `Command.Import`. */
	public function handles(command:Command):Bool {
		return command == Import;
	}

	/** Executes `bd import` inside the standard workspace and query lifecycle. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return ctx.withIssueQuery(invocation, (query, location) -> runWithQuery(ctx, invocation, location, query));
	}

	/** Runs source resolution, JSONL parsing, dedup, dry-run or transactional writes, Dolt commit, and rendering. */
	function runWithQuery(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, query:IssueQueryPort):Int {
		if (location.proxiedServer || ctx.opensServerStore(location))
			return ctx.runFailure(invocation.output, ctx.unavailableInBuild(IMPORT_ROUTE_UNAVAILABLE));

		// Enforce deferred pre-run schema/toolchain checks BEFORE reading any
		// input files or opening writable Dolt handles (cmd/bd/main.go ordering).
		ctx.checkStoreSchema();

		final req = invocation.importReq;
		if (req.inputPath != "" && req.positionalArgs.length > 0)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("use either --input or a positional file, not both"));

		final config = LayeredConfig.forWorkspace(location.path);
		final databaseName = invocation.databaseName == "" ? location.databaseName : invocation.databaseName;
		final fromStdin = req.inputPath == "-" || (req.positionalArgs.length > 0 && req.positionalArgs[0] == "-");

		var source = "stdin";
		final parsed = if (fromStdin) {
			switch ImportStreamReader.parseStdin() {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
				case Success(records):
					records;
			}
		} else {
			final jsonlPath = if (req.inputPath != "") {
				req.inputPath;
			} else if (req.positionalArgs.length > 0) {
				req.positionalArgs[0];
			} else {
				if (ImportStreamReader.isStdinRedirected()) {
					return ctx.runFailure(invocation.output,
						ctx.untypedErrorRespectJson("stdin is redirected, but without \"-\" bd import ignores it and imports the default JSONL instead; use 'bd import -' to import what you piped, or name a file explicitly"));
				}
				if (invocation.global) {
					ImportStreamReader.joinPath(location.path, "global-issues.jsonl");
				} else {
					final configured = config.getString("import.path");
					final rel = configured != "" ? configured : "issues.jsonl";
					ImportStreamReader.joinPath(location.path, rel);
				}
			};
			source = jsonlPath;

			switch ImportStreamReader.statFile(jsonlPath) {
				case ImportFileStatError(err):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('cannot read $jsonlPath: $err'));
				case ImportFileEmpty:
					if (invocation.output == Json) {
						return ctx.writeRenderedJsonStdout(Success(renderImportJson(emptyFileImportResult(jsonlPath), ctx.output.usesJsonEnvelope())));
					}
					ctx.output.writeStderr(renderEmptyFileHuman(jsonlPath));
					return 0;
				case ImportFileReady:
			}

			switch ImportStreamReader.parseFile(jsonlPath) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
				case Success(records):
					records;
			}
		};

		var issues = parsed.issues;
		final memories = parsed.memories;

		// --dedup: skip incoming lines whose title matches an existing non-closed issue or wisp.
		var dedupHits = 0;
		if (req.dedup && issues.length > 0) {
			final existing = EmbeddedStoreAccess.queryCandidates(location.path, databaseName);
			if (existing != null) {
				switch existing {
					case Success(rows):
						final titles = [for (row in rows) {title: row.title, status: row.status}];
						final deduped = ImportRules.filterDuplicatesByTitle(issues, titles);
						issues = deduped.kept;
						dedupHits = deduped.skipped;
					case Failure(_):
						// Upstream filterDuplicatesByTitle ignores SearchIssues errors as a no-op.
				}
			}
		}

		// --dry-run: read-only classification without writing anything.
		if (req.dryRun) {
			final localById = switch loadLocalIssuesMap(query, location.path, databaseName, issues, invocation.global) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('dry-run: $message'));
				case Success(loaded):
					loaded;
			};
			final classification = ImportRules.classifyDryRunImport(issues, localById, req.allowStale);
			final dryResult:ImportResultView = {
				source: source,
				created: classification.created,
				updated: classification.updated,
				unchanged: classification.unchanged,
				skipped: dedupHits + classification.skipped,
				dedupSkipped: dedupHits,
				memories: memories.length,
				ids: classification.importedIds,
				updatedIssues: classification.updatedIssues,
				tieKeptLocalIds: classification.tieKeptLocalIds,
				staleSkippedIds: classification.staleSkippedIds,
				skippedDependencies: [],
				dryRun: true
			};
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(renderImportJson(dryResult, ctx.output.usesJsonEnvelope())));
			ctx.output.writeStderr(renderImportDryRunHuman(dryResult, memories.length, source, dedupHits));
			return 0;
		}

		final strictReadonly = ctx.strictReadonly(invocation, config);
		final dirtyTablesSet = new Map<String, Bool>();

		// Import memories into config (`kv.memory.<key>`).
		var importedMemories = 0;
		if (memories.length > 0) {
			if (strictReadonly) {
				return ctx.runFailure(invocation.output,
					ctx.untypedErrorRespectJson('failed to import memory ${goQuote(memories[0].key)}: embeddeddolt: store is read-only'));
			}
			switch EmbeddedWriteAccess.runTx(location.path, databaseName, tx -> SqlImportWriter.writeMemoriesInTx(tx, memories), "") {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(message));
				case Success(count):
					importedMemories = count;
					dirtyTablesSet.set("config", true);
			}
		}

		// Import issues (with pre-filter + in-tx stale guard unless --allow-stale).
		var outcome:ImportAssembledOutcome = {
			created: 0,
			updated: 0,
			skipped: 0,
			importedIds: [],
			staleSkippedIds: [],
			skippedDependencies: [],
			updatedIssues: [],
			tieKeptLocalIds: []
		};
		if (issues.length > 0) {
			var staleSkippedIds = new Array<String>();
			var changePlan:ImportChangePlan = {
				updates: [],
				tieKeptLocal: [],
				newIds: [],
				newCount: 0
			};
			var toImport = issues;
			if (!req.allowStale) {
				final localById = switch loadLocalIssuesMap(query, location.path, databaseName, issues, invocation.global) {
					case Failure(message):
						return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('import failed: $message'));
					case Success(loaded):
						loaded;
				};
				final preFiltered = ImportRules.filterStaleImportIssues(issues, localById);
				toImport = preFiltered.filtered;
				staleSkippedIds = preFiltered.staleSkippedIds;
				changePlan = preFiltered.plan;
			}

			if (toImport.length == 0) {
				outcome = {
					created: 0,
					updated: 0,
					skipped: staleSkippedIds.length,
					importedIds: [],
					staleSkippedIds: staleSkippedIds,
					skippedDependencies: [],
					updatedIssues: [],
					tieKeptLocalIds: []
				};
			} else {
				if (strictReadonly)
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("import failed: embeddeddolt: store is read-only"));

				final currentActor = ctx.actor.resolve(invocation.actor);
				final yamlCustomStatuses = ctx.yamlCustomStatuses(config);
				final yamlCustomTypes = ctx.yamlCustomTypes(config);

				switch writeImportIssues(ctx, location.path, databaseName, toImport, staleSkippedIds, changePlan, currentActor, req.allowStale,
					yamlCustomStatuses, yamlCustomTypes, dirtyTablesSet) {
					case Failure(message):
						return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('import failed: $message'));
					case Success(assembled):
						outcome = assembled;
				}
			}
		}

		final result:ImportResultView = {
			source: source,
			created: outcome.created,
			updated: outcome.updated,
			unchanged: 0,
			skipped: dedupHits + outcome.skipped,
			dedupSkipped: dedupHits,
			memories: importedMemories,
			ids: outcome.importedIds,
			updatedIssues: outcome.updatedIssues,
			tieKeptLocalIds: outcome.tieKeptLocalIds,
			staleSkippedIds: outcome.staleSkippedIds,
			skippedDependencies: outcome.skippedDependencies,
			dryRun: false
		};

		// Commit durable modified tables once after all chunks complete.
		if (result.created > 0 || result.memories > 0) {
			final dirtyTables = [for (table in dirtyTablesSet.keys()) table];
			dirtyTables.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
			if (dirtyTables.length > 0) {
				final commitMsg = ImportRules.formatCommitMessage(result.created, result.memories, ImportStreamReader.baseName(source));
				switch EmbeddedWriteAccess.commitPendingTables(location.path, databaseName, dirtyTables, commitMsg, "") {
					case Success(_):
					case Failure(message):
						if (message.toLowerCase().indexOf("nothing to commit") < 0)
							return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('commit: $message'));
				}
			}
		}

		// Sync YAML `issue-prefix` into DB `config.issue_prefix` if stale (best-effort, matching upstream).
		if (!strictReadonly) {
			final yamlPrefix = config.getString("issue-prefix");
			if (yamlPrefix != "") {
				switch query.configValue(location.path, databaseName, "issue_prefix", invocation.global) {
					case Success(dbPrefix) if (dbPrefix != yamlPrefix):
						switch EmbeddedWriteAccess.runTx(location.path, databaseName, tx -> SqlImportWriter.setConfigInTx(tx, "issue_prefix", yamlPrefix), "") {
							case Success(_):
								EmbeddedWriteAccess.commitPendingTables(location.path, databaseName, ["config"],
									"bd import: sync issue_prefix from config.yaml", "");
							case Failure(_):
						}
					case _:
				}
			}
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderImportJson(result, ctx.output.usesJsonEnvelope())));

		ctx.output.writeStderr(renderImportOutcomeHuman(result, source, dedupHits));
		return 0;
	}

	/**
		Writes `issues` in one transaction (`<=250` rows) or in Kahn-ordered
		bounded chunks with Phase-2 deferred dependency wiring (`>250` rows).
	**/
	function writeImportIssues(ctx:CommandContext, beadsDir:String, databaseName:String, issues:Array<ImportIssue>, staleSkippedIds:Array<String>,
			changePlan:ImportChangePlan, actor:String, allowStale:Bool, yamlCustomStatuses:Array<String>, yamlCustomTypes:Array<String>,
			dirtyTablesSet:Map<String, Bool>):StoreResult<ImportAssembledOutcome> {
		if (issues.length <= ImportRules.DEFAULT_CHUNK_SIZE) {
			return switch EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> SqlImportWriter.importBatchInTx(tx, {
				issues: issues,
				actor: actor,
				rejectStaleUpserts: !allowStale,
				conflictSkip: false,
				yamlCustomStatuses: yamlCustomStatuses,
				yamlCustomTypes: yamlCustomTypes
			}), "") {
				case Failure(message):
					Failure(message);
				case Success(batchRes):
					for (table in batchRes.dirtyTables)
						dirtyTablesSet.set(table, true);
					final staleRejectedSet = new Map<String, Bool>();
					for (id in batchRes.staleRejectedIds)
						staleRejectedSet.set(id, true);
					Success(ImportRules.assembleImportOutcome(batchRes.assignedIds, staleSkippedIds, changePlan, staleRejectedSet,
						batchRes.skippedDependencies));
			};
		}

		// Large import (>250 rows): filter cross-bucket deps across the full batch
		// up front, then run Phase 1 row chunks and Phase 2 deferred-dep chunks.
		final mixed = ImportRules.filterMixedBucketDependencies(issues);
		final skippedDependencies = new Array<String>();
		final skippedDepSet = new Map<String, Bool>();
		inline function addSkippedDep(entry:String):Void {
			if (!skippedDepSet.exists(entry)) {
				skippedDepSet.set(entry, true);
				skippedDependencies.push(entry);
			}
		}
		for (entry in mixed.skipped)
			addSkippedDep(entry);

		final chunkSize = ImportRules.DEFAULT_CHUNK_SIZE;
		final chunkPlan = ImportRules.planChunkedImport(mixed.issues, chunkSize);
		final total = chunkPlan.phase1Issues.length;
		final totalChunks = Std.int((total + chunkSize - 1) / chunkSize);
		final assignedByOrig = [for (_ in 0...mixed.issues.length) ""];
		final staleRejectedSet = new Map<String, Bool>();
		var txCount = 0;

		var start = 0;
		var chunk = 1;
		while (start < total) {
			final end = start + chunkSize < total ? start + chunkSize : total;
			if (txCount > 0)
				ImportStreamReader.sleepMs(ImportRules.INTER_CHUNK_PAUSE_MS);
			txCount++;

			final slice = chunkPlan.phase1Issues.slice(start, end);
			switch EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> SqlImportWriter.importBatchInTx(tx, {
				issues: slice,
				actor: actor,
				rejectStaleUpserts: !allowStale,
				conflictSkip: false,
				yamlCustomStatuses: yamlCustomStatuses,
				yamlCustomTypes: yamlCustomTypes
			}), "") {
				case Failure(message):
					return
						Failure('import chunk $chunk/$totalChunks failed, $start issues already committed (committed rows are durable; re-run the import to resume — it converges): $message');
				case Success(batchRes):
					for (k in 0...batchRes.assignedIds.length)
						assignedByOrig[chunkPlan.orderedIndices[start + k]] = batchRes.assignedIds[k];
					for (id in batchRes.staleRejectedIds)
						staleRejectedSet.set(id, true);
					for (entry in batchRes.skippedDependencies)
						addSkippedDep(entry);
					for (table in batchRes.dirtyTables)
						dirtyTablesSet.set(table, true);
			}
			ctx.output.writeStderr(renderChunkProgress(end, total));
			start += chunkSize;
			chunk++;
		}

		// Phase 2: wire deferred dependencies for rows that were not stale-rejected.
		final depRows = new Array<ImportIssue>();
		for (d in chunkPlan.deferred) {
			final assignedId = assignedByOrig[d.origIndex];
			if (assignedId == "" || staleRejectedSet.exists(assignedId))
				continue;
			depRows.push(ImportRules.stripForDeferredDeps(d.issue, d.deps, assignedId));
		}
		if (depRows.length > 0) {
			final depTotal = depRows.length;
			final depChunks = Std.int((depTotal + chunkSize - 1) / chunkSize);
			var depStart = 0;
			var depChunk = 1;
			while (depStart < depTotal) {
				final depEnd = depStart + chunkSize < depTotal ? depStart + chunkSize : depTotal;
				if (txCount > 0)
					ImportStreamReader.sleepMs(ImportRules.INTER_CHUNK_PAUSE_MS);
				txCount++;

				final slice = depRows.slice(depStart, depEnd);
				switch EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> SqlImportWriter.importBatchInTx(tx, {
					issues: slice,
					actor: actor,
					rejectStaleUpserts: !allowStale,
					conflictSkip: true,
					yamlCustomStatuses: yamlCustomStatuses,
					yamlCustomTypes: yamlCustomTypes
				}), "") {
					case Failure(message):
						return
							Failure('import dependency pass chunk $depChunk/$depChunks failed (all $total issue rows are committed; re-run the import to resume — it converges): $message');
					case Success(batchRes):
						for (entry in batchRes.skippedDependencies)
							addSkippedDep(entry);
						for (table in batchRes.dirtyTables)
							dirtyTablesSet.set(table, true);
				}
				ctx.output.writeStderr(renderDeferredDepProgress(depEnd, depTotal));
				depStart += chunkSize;
				depChunk++;
			}
		}

		return Success(ImportRules.assembleImportOutcome(assignedByOrig, staleSkippedIds, changePlan, staleRejectedSet, skippedDependencies));
	}

	/** Loads matching existing local rows by deduplicated non-empty issue IDs. */
	static function loadLocalIssuesMap(query:IssueQueryPort, beadsDir:String, databaseName:String, issues:Array<ImportIssue>,
			global:Bool):StoreResult<Map<String, LocalIssueComparable>> {
		final seen = new Map<String, Bool>();
		var wantedCount = 0;
		for (issue in issues) {
			if (issue.id != "" && !seen.exists(issue.id)) {
				seen.set(issue.id, true);
				wantedCount++;
			}
		}
		final result = new Map<String, LocalIssueComparable>();
		if (wantedCount == 0)
			return Success(result);

		final loaded = EmbeddedStoreAccess.queryCandidates(beadsDir, databaseName);
		if (loaded == null)
			return Failure("embedded dolt store unavailable in this build");
		return switch loaded {
			case Failure(message):
				Failure(message);
			case Success(rows):
				for (row in rows) {
					if (seen.exists(row.id))
						result.set(row.id, toLocalComparable(row));
				}
				Success(result);
		};
	}

	/** Projects one stored `IssueListItem` into the pure 13-field `LocalIssueComparable` record. */
	static function toLocalComparable(row:IssueListItem):LocalIssueComparable {
		final parsedPriority = Std.parseInt(row.priority.wireValue());
		final estimated:OptionalInt = switch row.estimatedMinutes {
			case IntegerAbsent: IntAbsent;
			case IntegerPresent(raw):
				final parsedEst = Std.parseInt(raw.wireValue());
				parsedEst != null ? IntPresent(parsedEst) : IntAbsent;
		};
		return {
			id: row.id,
			status: row.status,
			priority: parsedPriority != null ? parsedPriority : 0,
			issueType: row.issueType,
			assignee: row.assignee,
			title: row.title,
			description: row.description,
			design: row.design,
			acceptanceCriteria: row.acceptanceCriteria,
			notes: row.notes,
			closeReason: row.closeReason,
			externalRef: row.externalRef,
			estimatedMinutes: estimated,
			metadata: row.metadata.wireValue(),
			updatedAt: row.updatedAt
		};
	}
}
