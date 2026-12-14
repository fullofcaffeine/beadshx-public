package beadshx.store;

import beadshx.config.ConfigKeys.CONFIG_ROUTE_UNAVAILABLE;
import beadshx.config.ConfigProbes;
import beadshx.config.LayeredConfig;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.query.QueryFilter;
import beadshx.query.QueryPage;
import beadshx.query.QueryTimePort.QueryTimeInput;
import beadshx.query.QueryTimePort.QueryTimeOutcome;
import beadshx.relation.DependencyRead;
import beadshx.relation.RelatedIssue;
import beadshx.relation.RelationRead.RelationReadPlan;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.store.EmbeddedDatabaseName.resolveEmbeddedDatabaseName;
import beadshx.store.EventsJournal.EventsJournalRead;
import beadshx.store.IssueHistory.HISTORY_ROUTE_UNAVAILABLE;
import beadshx.store.IssueListFormat.selectIssueListFormat;
import beadshx.store.RemoteMigrateGate.RemoteGateOutcome;
import beadshx.store.SchemaSkew.SchemaSkewAbort;
import beadshx.store.SchemaSkew.SchemaSkewBoundary;
import beadshx.store.SchemaSkew.SchemaSkewChecks;
import beadshx.store.SchemaSkew.SchemaSkewWarning;
import beadshx.store.SchemaSkew.facadeSchemaRefusal;
import beadshx.store.SchemaSkew.ignoresSchemaSkew;
import beadshx.store.ServerSession.ServerSessionOpen;
import beadshx.store.WorkspaceState.readLastTouchedId;
import beadshx.timeparsing.TimeParsing;
import beadshx.workspace.WorkspaceConfigFile.doltProxiedServerMode;
import beadshx.workspace.WorkspaceConfigFile.readConfigFile;

/** `bd comments` has an embedded-only Haxe SQL route today. */
final COMMENTS_ROUTE_UNAVAILABLE = "comments is not available yet for server-mode or proxied workspaces in this build";

/**
	`bd blocked` now runs in Haxe for embedded, direct-server, and proxied workspaces;
	this constant remains for non-SQL refusal paths.
**/
final BLOCKED_ROUTE_UNAVAILABLE = "blocked is not available yet for server-mode or proxied workspaces in this build";

/**
	`ready --mol` reads the molecule's subgraph with upstream's store calls in an
	embedded workspace only. Elsewhere it reads the molecule's candidates as one list.
**/
final MOLECULE_ROUTE_UNAVAILABLE = "the molecule read is not available yet for server-mode or proxied workspaces in this build";

/** `bd types` has an embedded-only Haxe SQL route today. */
final TYPES_ROUTE_UNAVAILABLE = "types is not available yet for server-mode or proxied workspaces in this build";

/** `bd statuses` has an embedded-only Haxe SQL route today. */
final STATUSES_ROUTE_UNAVAILABLE = "statuses is not available yet for server-mode or proxied workspaces in this build";

/**
	The issue count of the auto-routing note has an embedded-only Haxe SQL route;
	the application refuses a server-mode note before it asks.
**/
final ISSUE_TOTAL_ROUTE_UNAVAILABLE = "issue statistics are not available yet for server-mode or proxied workspaces in this build";

/**
	The metadata read of the workspace identity check has an embedded-only Haxe SQL route;
	the application does not ask outside an embedded workspace.
**/
final METADATA_ROUTE_UNAVAILABLE = "the metadata read is not available yet for server-mode or proxied workspaces in this build";

/**
	Typed Haxe store router over embedded (`EmbeddedStoreAccess`), direct
	Dolt SQL server (`ServerSession` + `Server*Reader`), and proxied Dolt SQL
	server (`ProxiedSession` + `HaxeProxiedQuerySession`).

	Only Go-type-dependent `list --format` templates still cross into the
	shrinking `readonlyfacade` island (`beadshx-m08.59` / `beadshx-93q9.6.13`).
**/
@:goNative
final class GoReadonlyStore implements ReadonlyStorePort {
	static inline final GLOBAL_MODE_ERROR = "--global requires shared-server mode (set BEADS_DOLT_SHARED_SERVER=1 or dolt.shared-server: true in config.yaml)";

	static inline final GO_RFC3339_NANO = "2006-01-02T15:04:05.999999999Z07:00";

	/**
		Whether reads may take the Haxe-owned SQL route into `.beads/embeddeddolt`.
		The query session of a server-mode workspace may not: upstream reads that
		workspace through its server, and the directory can be left from before.
	**/
	final embeddedReads:Bool;

	public function new(embeddedReads = true) {
		this.embeddedReads = embeddedReads;
	}

	/** Whether this read goes to the workspace's embedded database. */
	function embeddedRoute(beadsDir:String, global:Bool):Bool {
		return embeddedReads && !global && sys.FileSystem.exists(haxe.io.Path.join([beadsDir, "embeddeddolt"]));
	}

	/**
		Opens the store for one command, as upstream's root pre-run does before any command body
		runs. Upstream reports a store that cannot open as plain `Error: failed to open database: ...`
		in every output mode, without command context. Direct reads open their own store later, so a
		server workspace proves its server open here first: a closed server then fails with the
		plain message before the command resolves an ID or reads. A proxied-server workspace attaches
		to its running proxy via `ProxiedSession.open` and runs all reads through
		`HaxeProxiedQuerySession` with zero `readonlyfacade` involvement (`beadshx-93q9.6.12`).
	**/
	public function openIssueQuery(beadsDir:String, serverStore:Bool, databaseName:String, proxiedServer:Bool, global:Bool):StoreResult<IssueQueryPort> {
		if (global)
			return Failure(GLOBAL_MODE_ERROR);
		if (!proxiedServer && !serverStore) {
			final failure = embeddedOpenFailure(beadsDir, databaseName);
			return failure == null ? Success(this) : Failure(failure);
		}
		if (!proxiedServer) {
			return switch validate(beadsDir, databaseName, false, false) {
				case Failure(message): Failure(message);
				case Success(_): Success(new GoReadonlyStore(false));
			};
		}
		return switch ProxiedSession.open(beadsDir, databaseName) {
			case ServerSessionUnavailable(message, _): Failure(message);
			case ServerSessionOpened(session, _): Success(new HaxeProxiedQuerySession(session, beadsDir));
		};
	}

	/** Whether `beadsDir`'s metadata.json (or legacy config.json) selects `proxied-server` mode. */
	static function isProxiedWorkspace(beadsDir:String):Bool {
		return switch readConfigFile(beadsDir) {
			case ConfigFileFields(fields): doltProxiedServerMode(fields);
			case ConfigFileAbsent | ConfigFileUnreadable: false;
		};
	}

	public function close():StoreResult<Bool> {
		return Success(true);
	}

	public function embeddedOpenRefusal():Null<String> {
		return EmbeddedStoreAccess.openRefusal();
	}

	/**
		The failure of upstream's pre-run store open for an embedded workspace
		that this build cannot open, or null when its store opens with
		authored Haxe.
	**/
	function embeddedOpenFailure(beadsDir:String, databaseName:String):Null<String> {
		final refusal = EmbeddedStoreAccess.openRefusal();
		if (refusal != null)
			return 'failed to open database: ${refusal}';
		if (sys.FileSystem.exists(haxe.io.Path.join([beadsDir, "embeddeddolt"])))
			return null;
		final name = resolveEmbeddedDatabaseName(beadsDir, databaseName);
		if (!isEmbeddedDatabaseIdentifier(name))
			return 'failed to open database: ${InvalidDatabaseName.error(name, ReadOnlyOpenName)}';
		final storeError = ConfigProbes.embeddedStoreOpenError(beadsDir);
		return storeError == null ? null : 'failed to open database: ${storeError}';
	}

	public function embeddedMetadata(beadsDir:String, databaseName:String, key:String):StoreResult<String> {
		final embedded = embeddedRoute(beadsDir, false) ? EmbeddedStoreAccess.metadataValue(beadsDir, databaseName, key) : null;
		return embedded == null ? Failure(METADATA_ROUTE_UNAVAILABLE) : embedded;
	}

	/** Only the Haxe embedded session reads a snapshot; a build without it has no route. */
	public function taskSnapshot(beadsDir:String, databaseName:String):StoreResult<String> {
		final embedded = EmbeddedStoreAccess.taskSnapshot(beadsDir, databaseName);
		return embedded == null ? Failure(TaskSnapshot.ROUTE_UNAVAILABLE) : embedded;
	}

	public function relatedIssues(beadsDir:String, databaseName:String, plan:RelationReadPlan, global:Bool):StoreResult<Array<RelatedIssue>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.relatedIssues(beadsDir, databaseName, plan);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerRelationReader.read(beadsDir, plan);
	}

	public function issueComments(beadsDir:String, databaseName:String, issueId:String, global:Bool):StoreResult<Array<IssueComment>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueComments(beadsDir, databaseName, issueId);
			if (embedded != null)
				return embedded;
		}
		return Failure(COMMENTS_ROUTE_UNAVAILABLE);
	}

	public function issueHistory(beadsDir:String, databaseName:String, issueId:String, global:Bool):StoreResult<Array<IssueHistory.IssueHistoryEntry>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueHistory(beadsDir, databaseName, issueId);
			if (embedded != null)
				return embedded;
		}
		return Failure(HISTORY_ROUTE_UNAVAILABLE);
	}

	public function issueEvents(beadsDir:String, databaseName:String, issueId:String, limit:Int, global:Bool):StoreResult<Array<IssueHistory.IssueEvent>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueEvents(beadsDir, databaseName, issueId, limit);
			if (embedded != null)
				return embedded;
		}
		return Failure(HISTORY_ROUTE_UNAVAILABLE);
	}

	public function eventsJournal(beadsDir:String, databaseName:String, since:haxe.Int64, limit:haxe.Int64,
			global:Bool):StoreResult<EventsJournal.EventsJournalRead> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.eventsJournal(beadsDir, databaseName, since, limit);
			if (embedded != null)
				return embedded;
		}
		return Success(JournalRouteUnavailable);
	}

	public function blockedIssues(beadsDir:String, databaseName:String, parentId:String, global:Bool):StoreResult<Array<SqlBlockedReader.BlockedIssue>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.blockedIssues(beadsDir, databaseName, parentId);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerBlockedReader.read(beadsDir, parentId);
	}

	public function dependencyCycles(beadsDir:String, databaseName:String, global:Bool):StoreResult<Array<beadshx.relation.DependencyCycle<RelatedIssue>>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.dependencyCycles(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerCycleReader.read(beadsDir);
	}

	public function dependencyTree(beadsDir:String, databaseName:String, request:beadshx.relation.DependencyTree.DependencyTreeRequest,
			global:Bool):StoreResult<Array<beadshx.relation.DependencyTree.TreeNode<RelatedIssue>>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.dependencyTree(beadsDir, databaseName, request);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerTreeReader.read(beadsDir, request);
	}

	public function graphCycles(beadsDir:String, databaseName:String, global:Bool):StoreResult<Array<Array<String>>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.graphCycles(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerGraphReader.readCycles(beadsDir);
	}

	public function graphSubgraph(beadsDir:String, databaseName:String, rootId:String, global:Bool):StoreResult<SqlGraphReader.GraphLoad> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.graphSubgraph(beadsDir, databaseName, rootId);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerGraphReader.readSubgraph(beadsDir, rootId);
	}

	public function graphIssues(beadsDir:String, databaseName:String, ids:Array<String>, global:Bool):StoreResult<Array<RelatedIssue>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.graphIssues(beadsDir, databaseName, ids);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerGraphReader.readIssues(beadsDir, ids);
	}

	public function graphAll(beadsDir:String, databaseName:String, maxRows:Int, global:Bool):StoreResult<SqlGraphReader.AllGraphLoad> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.graphAll(beadsDir, databaseName, maxRows);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerGraphReader.readAll(beadsDir, maxRows);
	}

	public function customTypes(beadsDir:String, databaseName:String, global:Bool):StoreResult<CustomConfig.DatabaseCustomTypes> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.customTypes(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		return Failure(TYPES_ROUTE_UNAVAILABLE);
	}

	public function customStatuses(beadsDir:String, databaseName:String, global:Bool):StoreResult<CustomConfig.DatabaseCustomStatuses> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.customStatuses(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		return Failure(STATUSES_ROUTE_UNAVAILABLE);
	}

	public function configValue(beadsDir:String, databaseName:String, key:String, global:Bool):StoreResult<String> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.configValue(beadsDir, databaseName, key);
			if (embedded != null)
				return embedded;
		}
		return Failure(CONFIG_ROUTE_UNAVAILABLE);
	}

	public function configSettings(beadsDir:String, databaseName:String, global:Bool):StoreResult<Array<beadshx.config.ConfigKeys.ConfigSetting>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.configSettings(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		return Failure(CONFIG_ROUTE_UNAVAILABLE);
	}

	public function issueTotal(beadsDir:String, databaseName:String, global:Bool):StoreResult<Int> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueTotal(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		return Failure(ISSUE_TOTAL_ROUTE_UNAVAILABLE);
	}

	/**
		The failure before running a direct-server Haxe SQL reader when the
		workspace is `--global` or an embedded workspace that cannot open in
		this build; null when the direct-server Haxe route should run.
	**/
	function directServerRefusal(beadsDir:String, databaseName:String, global:Bool):Null<String> {
		if (global)
			return GLOBAL_MODE_ERROR;
		if (embeddedReads) {
			final failure = embeddedOpenFailure(beadsDir, databaseName);
			if (failure != null)
				return failure;
		}
		return null;
	}

	/** An embedded workspace counts with Haxe-owned SQL (EmbeddedCountReader); direct server-mode uses ServerCountReader. */
	public function issueCount(beadsDir:String, databaseName:String, request:CountRequest, group:CountGroup, global:Bool):StoreResult<CountResult> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueCount(beadsDir, databaseName, request, group, listConfigLayers(beadsDir));
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerCountReader.read(beadsDir, request, group, listConfigLayers(beadsDir));
	}

	/**
		An embedded workspace reads ready work with Haxe-owned SQL
		(EmbeddedReadyReader), with the read that `query` names; direct
		server-mode uses ServerReadyReader with the same query choice.
	**/
	public function issueReady(beadsDir:String, databaseName:String, request:ReadyRequest, query:ReadyQuery, global:Bool):ReadyLoadResult {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueReady(beadsDir, databaseName, request, query);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return ReadyFailure(refusal);
		return ServerReadyReader.read(beadsDir, request, query);
	}

	/** Only an embedded workspace opens its store for an upstream store call that the command does not read from. */
	public function openForStoreCalls(beadsDir:String, databaseName:String, count:Int, global:Bool):Void {
		if (embeddedRoute(beadsDir, global))
			EmbeddedStoreAccess.openForStoreCalls(beadsDir, databaseName, count);
	}

	/**
		Both embedded (EmbeddedIssueListReader.queryCandidates) and direct
		server-mode (ServerIssueListReader.queryCandidates) read every query
		candidate with Haxe-owned SQL; Haxe filters and pages the candidates.
	**/
	public function issueQuery(beadsDir:String, databaseName:String, request:QueryStorageRequest, global:Bool):QueryRowResult {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.queryCandidates(beadsDir, databaseName);
			if (embedded != null)
				return switch embedded {
					case Failure(message): QueryRowsFailure(message);
					case Success(items): queryRowsOfItems(items, request);
				};
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return QueryRowsFailure(refusal);
		return switch ServerIssueListReader.queryCandidates(beadsDir) {
			case Failure(message): QueryRowsFailure(message);
			case Success(items): queryRowsOfItems(items, request);
		};
	}

	public function dependencyEdges(beadsDir:String, databaseName:String, ids:Array<String>, dependencyTypes:Array<String>, global:Bool):DependencyEdgeResult {
		final plan = switch DependencyRead.prepare(ids, dependencyTypes) {
			case DependencyPlanInvalid(message): return DependencyEdgeFailure(message);
			case DependencyPlanReady(value): value;
		};
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.dependencyEdges(beadsDir, databaseName, plan);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return DependencyEdgeFailure(refusal);
		return switch ServerDependencyReader.read(beadsDir, plan.anchors) {
			case Failure(message): DependencyEdgeFailure(message);
			case Success(snapshot):
				switch DependencyRead.finish(plan, snapshot) {
					case DependencyFinishInvalid(message): DependencyEdgeFailure(message);
					case DependencyFinishReady(anchors): DependencyEdges(anchors);
				};
		};
	}

	/** The query candidates of list rows, filtered and paged by finishQueryRows. */
	public static function queryRowsOfItems(items:Array<IssueListItem>, request:QueryStorageRequest):QueryRowResult {
		final candidates = new Array<IssueQueryRow>();
		for (item in items)
			switch queryRowOfItem(item) {
				case Failure(message):
					return QueryRowsFailure(message);
				case Success(row):
					candidates.push(row);
			}
		return finishQueryRows(candidates, request);
	}

	/**
		The query candidate of one list row, with the facts that the native
		copier took from upstream's issue (ProjectQueryPage): the pinned,
		ephemeral and template flags, and each time as an instant. A list row
		holds each time as Go's RFC3339Nano text in its own offset, which reads
		back as the same instant, date and offset.
	**/
	static function queryRowOfItem(item:IssueListItem):StoreResult<IssueQueryRow> {
		final created = instantOfText(item.createdAt);
		final updated = instantOfText(item.updatedAt);
		if (created == null || updated == null)
			return Failure('issue ${item.id} has a time that does not read as RFC3339: ${item.createdAt}, ${item.updatedAt}');
		final started = optionalInstantOfText(item.startedAt);
		final closed = optionalInstantOfText(item.closedAt);
		if (started == null || closed == null)
			return Failure('issue ${item.id} has a time that does not read as RFC3339: ${item.startedAt}, ${item.closedAt}');
		return Success({
			item: item,
			pinned: item.longFields.pinned,
			ephemeral: item.longFields.ephemeral,
			template: item.longFields.template,
			created: created,
			updated: updated,
			started: started,
			closed: closed
		});
	}

	static function instantOfText(value:String):Null<QueryInstant> {
		final parsed = TimePkg.parse(GO_RFC3339_NANO, value);
		return parsed.value2 != null ? null : projectNativeTime(parsed.value1);
	}

	/** An empty text is no time; null when the text is not RFC3339. */
	static function optionalInstantOfText(value:String):Null<OptionalQueryInstant> {
		if (value == "")
			return InstantAbsent;
		final instant = instantOfText(value);
		return instant == null ? null : InstantPresent(instant);
	}

	/** Haxe-owned query filtering and paging over every candidate row. */
	public static function finishQueryRows(candidates:Array<IssueQueryRow>, request:QueryStorageRequest):QueryRowResult {
		final matches = [for (row in candidates) if (QueryFilter.matches(request.filter, row)) row];
		return switch request.fetch {
			case CompleteCandidates: QueryRows({rows: matches, sourceHasMore: false, complete: true});
			case OrderedPage(limit, offset, sortBy, reverse):
				final page = QueryPage.orderedPage(matches, {
					limit: limit,
					offset: offset,
					sortBy: sortBy,
					reverse: reverse
				});
				QueryRows({rows: page.rows, sourceHasMore: page.hasMore, complete: true});
		};
	}

	public function normalize(inputs:Array<QueryTimeInput>):Array<QueryTimeOutcome> {
		return normalizeQueryTimes(inputs);
	}

	public static function normalizeQueryTimes(inputs:Array<QueryTimeInput>):Array<QueryTimeOutcome> {
		final outcomes = new Array<QueryTimeOutcome>();
		if (inputs.length == 0)
			return outcomes;
		final now = TimePkg.now();
		final dayDuration = TimePkg.parseDuration("24h");
		if (dayDuration.value2 != null) {
			outcomes.push(TimeInvalid(dayDuration.value2.toString()));
			return outcomes;
		}
		for (input in inputs) {
			final parsed = if (input.durationAgo) {
				final value = input.value.charAt(0) == "+" ? input.value.substr(1) : input.value;
				TimeParsing.parseCompactDuration("-" + value, now);
			} else TimeParsing.parseRelativeTime(input.value, now);
			outcomes.push(switch parsed {
				case TimeParsed(time): normalizeParsedTime(time, dayDuration.value1);
				case TimeParseFailed(message): TimeInvalid(message);
			});
		}
		return outcomes;
	}

	static function normalizeParsedTime(target:Time, dayDuration:beadshx.nativeextern.time.Duration):QueryTimeOutcome {
		final dayStart = TimePkg.date(target.year(), target.month(), target.day(), 0, 0, 0, 0, target.location());
		final nextDay = dayStart.add(dayDuration);
		final endOfDay = TimePkg.date(target.year(), target.month(), target.day(), 23, 59, 59, 999999999, target.location());
		final projectedTarget = projectNativeTime(target);
		final projectedDayStart = projectNativeTime(dayStart);
		final projectedNextDay = projectNativeTime(nextDay);
		final projectedEndOfDay = projectNativeTime(endOfDay);
		if (projectedTarget == null || projectedDayStart == null || projectedNextDay == null || projectedEndOfDay == null)
			return TimeInvalid("native time package returned an invalid month");
		return TimeNormalized({
			target: projectedTarget,
			dayStart: projectedDayStart,
			nextDay: projectedNextDay,
			endOfDay: projectedEndOfDay
		});
	}

	static function projectNativeTime(native:Time):Null<QueryInstant> {
		final month = Std.parseInt(native.format("1"));
		if (month == null || month < 1 || month > 12)
			return null;
		return {
			canonical: native.format(GO_RFC3339_NANO),
			epochSeconds: StrconvPkg.formatInt(native.unix(), 10),
			nanosecond: native.nanosecond(),
			year: native.year(),
			month: month,
			day: native.day()
		};
	}

	/**
		Proves a workspace store can open: embedded through `EmbeddedStoreAccess`,
		proxied-server through `ProxiedSession.validateOpen`, direct server-mode
		through `ServerSession.validateOpen`.
	**/
	public function validate(beadsDir:String, databaseName:String, embeddedStore:Bool, global:Bool):StoreResult<Bool> {
		if (global)
			return Failure(GLOBAL_MODE_ERROR);
		final failure = embeddedStore ? embeddedOpenFailure(beadsDir, databaseName) : null;
		if (failure != null)
			return Failure(failure);
		if (embeddedStore && embeddedRoute(beadsDir, false)) {
			final embedded = EmbeddedStoreAccess.validateOpen(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		if (!embeddedStore) {
			if (isProxiedWorkspace(beadsDir))
				return ProxiedSession.validateOpen(beadsDir, databaseName);
			return ServerSession.validateOpen(beadsDir, false);
		}
		return Failure("read-only store route unavailable");
	}

	/**
		Reads `bd info`: embedded through `EmbeddedStoreAccess`, proxied-server
		through `ServerInfoReader.readProxied`, direct server-mode through
		`ServerInfoReader.read`.
	**/
	public function info(beadsDir:String, databaseName:String, embeddedStore:Bool, includeSchema:Bool, global:Bool):StoreResult<InfoSnapshot> {
		if (global)
			return Failure(GLOBAL_MODE_ERROR);
		final failure = embeddedStore ? embeddedOpenFailure(beadsDir, databaseName) : null;
		if (failure != null)
			return Failure(failure);
		if (embeddedStore && embeddedRoute(beadsDir, false)) {
			final embedded = EmbeddedStoreAccess.info(beadsDir, databaseName, includeSchema);
			if (embedded != null)
				return Success(embedded);
		}
		if (!embeddedStore) {
			if (isProxiedWorkspace(beadsDir))
				return ServerInfoReader.readProxied(beadsDir, databaseName, includeSchema);
			return ServerInfoReader.read(beadsDir, includeSchema);
		}
		return Failure("read-only store route unavailable");
	}

	/**
		Runs `bd ping`: embedded through `EmbeddedStoreAccess`, proxied-server
		through `ServerPing.checkProxied`, direct server-mode through
		`ServerPing.check`.
	**/
	public function ping(beadsDir:String, databaseName:String, embeddedStore:Bool, global:Bool):StoreResult<PingOutcome> {
		if (global)
			return Failure(GLOBAL_MODE_ERROR);
		final failure = embeddedStore ? embeddedOpenFailure(beadsDir, databaseName) : null;
		if (failure != null)
			return Failure(failure);
		if (embeddedStore && embeddedRoute(beadsDir, false)) {
			final embedded = EmbeddedStoreAccess.ping(beadsDir, databaseName);
			if (embedded != null)
				return embedded;
		}
		if (!embeddedStore) {
			if (isProxiedWorkspace(beadsDir))
				return ServerPing.checkProxied(beadsDir, databaseName);
			return ServerPing.check(beadsDir);
		}
		return Failure("read-only store route unavailable");
	}

	/**
		Reads `bd status`: embedded through `EmbeddedStoreAccess`, proxied-server
		through `ServerStatusReader.readProxied`, direct server-mode through
		`ServerStatusReader.read`.
	**/
	public function status(beadsDir:String, databaseName:String, embeddedStore:Bool, skipBlocked:Bool, assignee:Null<String>,
			global:Bool):StoreResult<StatusOutcome> {
		if (global)
			return Failure(GLOBAL_MODE_ERROR);
		final failure = embeddedStore ? embeddedOpenFailure(beadsDir, databaseName) : null;
		if (failure != null)
			return Failure(failure);
		if (embeddedStore && embeddedRoute(beadsDir, false)) {
			final embedded = EmbeddedStoreAccess.status(beadsDir, databaseName, skipBlocked, assignee);
			if (embedded != null)
				return Success(embedded);
		}
		if (!embeddedStore) {
			if (isProxiedWorkspace(beadsDir))
				return ServerStatusReader.readProxied(beadsDir, databaseName, assignee);
			return ServerStatusReader.read(beadsDir, skipBlocked, assignee);
		}
		return Failure("read-only store route unavailable");
	}

	/**
		Both embedded (EmbeddedIssueListReader) and direct server-mode
		(ServerIssueListReader) read list pages and blocking annotations with
		Haxe-owned SQL and the workspace's layered config.yaml files. Only a Go
		template that needs upstream's Go types still reads through the native
		format facade.
	**/
	public function issueList(beadsDir:String, databaseName:String, request:IssueListRequest, effectiveLimit:Int, global:Bool):IssueListResult {
		return switch selectIssueListFormat(request.format) {
			case NativeTemplate(source):
				projectIssueListFormatOutcome(facadeOpened(beadsDir, global,
					() -> NativeReadonlyFacade.readIssueListFormatOutcome(beadsDir, issueListOptions(request, effectiveLimit), source)));
			case NoListFormat | GraphvizDot | DependencyDigraph | PageTemplate(_):
				if (embeddedRoute(beadsDir, global)) {
					final embedded = EmbeddedStoreAccess.issueList(beadsDir, databaseName, request, effectiveLimit, listConfigLayers(beadsDir));
					if (embedded != null)
						return embedded;
				}
				final refusal = directServerRefusal(beadsDir, databaseName, global);
				if (refusal != null)
					return ListFailure(refusal);
				ServerIssueListReader.read(beadsDir, request, effectiveLimit, listConfigLayers(beadsDir));
		};
	}

	/**
		A natively rendered Go template carries no page, so the result has no rows and no
		truncation signal (see the README limit).
	**/
	public static function projectIssueListFormatOutcome(outcome:NativeIssueListFormatOutcome):IssueListResult {
		if (outcome.rowLimitExceeded())
			return ListRowLimitExceeded(outcome.found(), outcome.source(), outcome.cap());
		if (outcome.failed())
			return ListFailure(facadeMessage(outcome.message()));
		return ListSuccess({items: [], hasMore: false, formatted: outcome.value()});
	}

	/** The list settings of the workspace's layered config.yaml files and BD_ variables. */
	public static function listConfigLayers(beadsDir:String):SqlIssueFilter.IssueListConfigLayers {
		final config = LayeredConfig.forWorkspace(beadsDir);
		return {
			customTypes: config.list("types.custom"),
			customStatuses: config.list("status.custom"),
			infraTypes: config.list("types.infra")
		};
	}

	/**
		Both embedded (EmbeddedIssueListReader.search) and direct server-mode
		(ServerIssueListReader.search) search with Haxe-owned SQL and upstream's
		follow-up calls.
	**/
	public function issueSearch(beadsDir:String, databaseName:String, query:String, request:IssueListRequest, followUps:IssueSearchResult.SearchFollowUps,
			global:Bool):IssueSearchResult {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueSearch(beadsDir, databaseName, query, request, listConfigLayers(beadsDir), followUps);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return SearchError(refusal);
		return ServerIssueListReader.search(beadsDir, query, request, listConfigLayers(beadsDir), followUps);
	}

	/**
		Both embedded (EmbeddedStaleReader) and direct server-mode
		(ServerStaleReader) read stale issues, with their labels, using
		Haxe-owned SQL.
	**/
	public function issueStale(beadsDir:String, databaseName:String, request:StaleRequest, global:Bool):StoreResult<Array<StaleIssue>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.staleIssues(beadsDir, databaseName, request);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerStaleReader.read(beadsDir, request);
	}

	/**
		Both embedded (EmbeddedOrphanReader) and direct server-mode
		(ServerOrphanReader) read orphan candidates with Haxe-owned SQL under
		`deadline`.
	**/
	public function issueOrphanCandidates(beadsDir:String, databaseName:String, request:IssueListRequest, readsStoredPrefix:Bool, global:Bool,
			deadline:Context):StoreResult<OrphanCandidateScan> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.orphanCandidates(beadsDir, databaseName, request, readsStoredPrefix, deadline);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerOrphanReader.read(beadsDir, request, readsStoredPrefix, deadline);
	}

	public static function issueListOptions(request:IssueListRequest, effectiveLimit:Int):NativeIssueListOptions {
		final options = NativeIssueListOptions.create();
		applyIssueListRequest(options, request);
		options.setLimit(effectiveLimit);
		return options;
	}

	static function applyIssueListRequest(options:NativeIssueListOptions, request:IssueListRequest):Void {
		if (request.status != "")
			options.setStatus(request.status);
		if (request.issueType != "")
			options.setIssueType(request.issueType);
		if (request.assignee != "")
			options.setAssignee(request.assignee);
		if (request.titleSearch != "")
			options.setTitleSearch(request.titleSearch);
		if (request.specPrefix != "")
			options.setSpecPrefix(request.specPrefix);
		if (request.idFilter != "")
			options.setIDFilter(request.idFilter);
		for (label in request.labels)
			options.addLabel(label);
		for (label in request.labelsAny)
			options.addLabelAny(label);
		for (label in request.excludeLabels)
			options.addExcludeLabel(label);
		if (request.labelPattern != "")
			options.setLabelPattern(request.labelPattern);
		if (request.labelRegex != "")
			options.setLabelRegex(request.labelRegex);
		if (request.titleContains != "")
			options.setTitleContains(request.titleContains);
		if (request.descriptionContains != "")
			options.setDescriptionContains(request.descriptionContains);
		if (request.notesContains != "")
			options.setNotesContains(request.notesContains);
		if (request.externalContains != "")
			options.setExternalContains(request.externalContains);
		if (request.externalRef != "")
			options.setExternalRef(request.externalRef);
		for (filter in request.timeFilters)
			switch filter {
				case CreatedAfter(value):
					options.setCreatedAfter(value);
				case CreatedBefore(value):
					options.setCreatedBefore(value);
				case UpdatedAfter(value):
					options.setUpdatedAfter(value);
				case UpdatedBefore(value):
					options.setUpdatedBefore(value);
				case ClosedAfter(value):
					options.setClosedAfter(value);
				case ClosedBefore(value):
					options.setClosedBefore(value);
				case DeferAfter(value):
					options.setDeferAfter(value);
				case DeferBefore(value):
					options.setDeferBefore(value);
				case DueAfter(value):
					options.setDueAfter(value);
				case DueBefore(value):
					options.setDueBefore(value);
			}
		switch request.priority {
			case IntAbsent:
			case IntPresent(value):
				options.setPriority(value);
		}
		switch request.priorityMin {
			case IntAbsent:
			case IntPresent(value):
				options.setPriorityMin(value);
		}
		switch request.priorityMax {
			case IntAbsent:
			case IntPresent(value):
				options.setPriorityMax(value);
		}
		if (request.all)
			options.enableAll();
		if (request.ready)
			options.enableReady();
		if (request.noAssignee)
			options.enableNoAssignee();
		if (request.noLabels)
			options.enableNoLabels();
		if (request.emptyDescription)
			options.enableEmptyDescription();
		if (request.skipLabels)
			options.enableSkipLabels();
		if (request.brief)
			options.enableBrief();
		if (request.pinned)
			options.enablePinned();
		if (request.noPinned)
			options.enableNoPinned();
		if (request.includeTemplates)
			options.enableTemplates();
		if (request.includeGates)
			options.enableGates();
		if (request.includeInfra)
			options.enableInfra();
		for (issueType in request.excludeTypes)
			options.addExcludeType(issueType);
		if (request.parentId != "")
			options.setParentID(request.parentId);
		if (request.noParent)
			options.enableNoParent();
		if (request.moleculeType != "")
			options.setMoleculeType(request.moleculeType);
		if (request.wispType != "")
			options.setWispType(request.wispType);
		if (request.deferred)
			options.enableDeferred();
		if (request.overdue)
			options.enableOverdue();
		for (filter in request.metadataFields)
			options.addMetadataField(filter.key, filter.value);
		if (request.hasMetadataKey != "")
			options.setHasMetadataKey(request.hasMetadataKey);
		if (request.sortBy != "")
			options.setSortBy(request.sortBy);
		if (request.reverse)
			options.enableReverse();
		switch request.limit {
			case IntAbsent:
			case IntPresent(value):
				options.setLimit(value);
		}
		switch request.offset {
			case IntAbsent:
			case IntPresent(value):
				options.setOffset(value);
		}
		switch request.maxRows {
			case IntAbsent:
			case IntPresent(value):
				options.setMaxRows(value, request.maxRowsSource);
		}
		if (request.skipCounts)
			options.enableSkipCounts();
		if (request.blockingAnnotations)
			options.enableBlockingAnnotations();
	}

	public function issueSummary(beadsDir:String, databaseName:String, id:String, global:Bool):StoreResult<IssueLookup> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueSummary(beadsDir, databaseName, id);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerIssueSummaryReader.read(beadsDir, id);
	}

	public function issueDetails(beadsDir:String, id:String, request:IssueDetailsRequest, global:Bool):StoreResult<IssueDetailsLookup> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueDetails(beadsDir, id, request);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, "", global);
		if (refusal != null)
			return Failure(refusal);
		return ServerIssueDetailsReader.read(beadsDir, id, request);
	}

	public function issueDependents(beadsDir:String, id:String, global:Bool):StoreResult<Array<IssueDependency>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.issueDependents(beadsDir, id);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, "", global);
		if (refusal != null)
			return Failure(refusal);
		return ServerIssueDetailsReader.readDependents(beadsDir, id);
	}

	public function assignedIssueId(beadsDir:String, databaseName:String, actor:String, status:IssueStatus, global:Bool):StoreResult<String> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.assignedIssueId(beadsDir, databaseName, actor, issueStatusWireValue(status));
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerAssignedIssueReader.read(beadsDir, actor, issueStatusWireValue(status));
	}

	public function lastTouchedId(beadsDir:String):String {
		return readLastTouchedId(beadsDir);
	}

	/**
		Both embedded (EmbeddedIssueListReader.typedIssueIds) and direct
		server-mode (ServerIssueListReader.typedIssueIds) run upstream's
		SearchIssues directly.
	**/
	public function typedIssueIds(beadsDir:String, databaseName:String, issueType:String, status:String, global:Bool):StoreResult<Array<String>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.typedIssueIds(beadsDir, databaseName, issueType, status);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerIssueListReader.typedIssueIds(beadsDir, issueType, status);
	}

	/**
		Both embedded (EmbeddedIssueListReader.searchStatusRefusal) and direct
		server-mode (ServerIssueListReader.searchStatusRefusal) check the
		selector as upstream does before other flag checks.
	**/
	public function searchStatusRefusal(beadsDir:String, databaseName:String, query:String, request:IssueListRequest, global:Bool):Null<String> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.searchStatusCheck(beadsDir, databaseName, request.status, listConfigLayers(beadsDir));
			if (embedded != null)
				return switch embedded {
					case Failure(message): message;
					case Success(_): null;
				};
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return refusal;
		return ServerIssueListReader.searchStatusRefusal(beadsDir, request.status, listConfigLayers(beadsDir));
	}

	public function searchIssueIds(beadsDir:String, databaseName:String, query:String, global:Bool):StoreResult<Array<String>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.searchIssueIds(beadsDir, databaseName, query);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerIssueIdSearch.read(beadsDir, query);
	}

	/** Embedded (EmbeddedReadyReader.explainReads) and direct server-mode (ServerReadyReader.explainReads) run Haxe-owned SQL. */
	public function readyExplainReads(beadsDir:String, databaseName:String, readyIds:Array<String>, blockerIds:Array<String>, global:Bool):ReadyExplainReads {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.readyExplainReads(beadsDir, databaseName, readyIds, blockerIds);
			if (embedded != null)
				return embedded;
		}
		if (directServerRefusal(beadsDir, databaseName, global) != null)
			return noReadyExplainReads();
		return ServerReadyReader.explainReads(beadsDir, readyIds, blockerIds);
	}

	/** The reads of a route that has none of them: every part empty. */
	public static function noReadyExplainReads():ReadyExplainReads {
		return {
			counts: new Map(),
			dependencies: new Map(),
			cycles: [],
			blockers: [],
			failures: [null, null, null, null]
		};
	}

	/** An embedded workspace makes `ready --gated`'s store calls with Haxe-owned SQL (EmbeddedGatedReads); the other routes have none. */
	public function gatedReads(beadsDir:String, databaseName:String, global:Bool):Null<GatedMoleculeReads> {
		return embeddedRoute(beadsDir, global) ? EmbeddedStoreAccess.gatedReads(beadsDir, databaseName) : null;
	}

	/** An embedded workspace loads the molecule with Haxe-owned SQL (EmbeddedMoleculeReader); the other routes have no such read. */
	public function moleculeSubgraph(beadsDir:String, databaseName:String, rootId:String, global:Bool):MoleculeSubgraphLoad {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.moleculeSubgraph(beadsDir, databaseName, rootId);
			if (embedded != null)
				return embedded;
		}
		return MoleculeSubgraphFailed(MOLECULE_ROUTE_UNAVAILABLE);
	}

	/** Embedded (EmbeddedIssueIdSearch.readWisps) and direct server-mode (ServerIssueIdSearch.readWisps) search wisps in Haxe. */
	public function wispIssueIds(beadsDir:String, databaseName:String, query:String, global:Bool):StoreResult<Array<String>> {
		if (embeddedRoute(beadsDir, global)) {
			final embedded = EmbeddedStoreAccess.wispIssueIds(beadsDir, databaseName, query);
			if (embedded != null)
				return embedded;
		}
		final refusal = directServerRefusal(beadsDir, databaseName, global);
		if (refusal != null)
			return Failure(refusal);
		return ServerIssueIdSearch.readWisps(beadsDir, query);
	}

	public static function issueStatusWireValue(status:IssueStatus):String {
		return switch status {
			case Open: "open";
			case InProgress: "in_progress";
			case Blocked: "blocked";
			case Closed: "closed";
			case Deferred: "deferred";
			case Pinned: "pinned";
			case OtherStatus(value): value;
		};
	}

	public static function parseIssueStatus(value:String):IssueStatus {
		return switch value {
			case "open": Open;
			case "in_progress": InProgress;
			case "blocked": Blocked;
			case "closed": Closed;
			case "deferred": Deferred;
			case "pinned": Pinned;
			case other: OtherStatus(other);
		};
	}

	public static function parseIssueType(value:String):IssueType {
		return switch value {
			case "epic": Epic;
			case "bug": Bug;
			case other: OtherType(other);
		};
	}

	/**
		Runs `open`, which opens the store of `beadsDir` in the native facade
		with upstream `OpenReadOnly`. That open runs the schema skew check
		itself and warns by itself under the escape hatch.
	**/
	static function facadeOpened<T>(beadsDir:String, global:Bool, open:() -> T):T {
		if (!global)
			gateBeforeFacade(beadsDir);
		final outcome = open();
		SchemaSkewChecks.markChecked(beadsDir);
		SchemaSkewWarning.drop();
		return outcome;
	}

	static function gateBeforeFacade(beadsDir:String):Void {
		if (!ignoresSchemaSkew())
			return;
		switch SchemaSkewBoundary.openIntent() {
			case ReadOnlyCommandOpen | PlainOpen:
			case NoEmbeddedOpen | StrictReadOnlyOpen:
				return;
		}
		if (!SchemaSkewChecks.isChecked(beadsDir) && sys.FileSystem.exists(haxe.io.Path.join([beadsDir, "embeddeddolt"])))
			EmbeddedStoreAccess.checkSchema(beadsDir, "");
		switch SchemaSkewChecks.recordedGate(beadsDir) {
			case GateStops(stop):
				throw new SchemaSkewAbort(DatabaseBehind(stop.currentVersion, stop.latestVersion));
			case null | MigratesWithoutGate | GateWrites(_) | GateReadFailed(_):
		}
	}

	/**
		Upstream's store-open schema check for an embedded workspace that no
		read of this command checked yet; a refusal throws `SchemaSkewAbort`.
	**/
	public function checkSchema(beadsDir:String, databaseName:String):Void {
		if (!SchemaSkewChecks.isChecked(beadsDir) && sys.FileSystem.exists(haxe.io.Path.join([beadsDir, "embeddeddolt"])))
			EmbeddedStoreAccess.checkSchema(beadsDir, databaseName);
	}

	public function remoteMigrateGate(beadsDir:String, databaseName:String, currentVersion:Int):RemoteMigrateGate.RemoteGateOutcome {
		final recorded = SchemaSkewChecks.recordedGate(beadsDir);
		if (recorded != null)
			return recorded;
		final outcome = EmbeddedStoreAccess.remoteMigrateGate(beadsDir, databaseName, currentVersion);
		return outcome == null ? MigratesWithoutGate : outcome;
	}

	/**
		A native facade error, unless it is upstream's schema skew refusal from
		the facade's own store open (upstream `OpenReadOnly`).
	**/
	public static function facadeMessage(message:String):String {
		final refusal = facadeSchemaRefusal(message);
		if (refusal != null)
			throw new SchemaSkewAbort(refusal);
		return message;
	}
}

/**
	Haxe-owned read-only query session for an already-running proxied Dolt
	server (`beadshx-93q9.6.12`).

	Wraps one live `ServerSession` opened by `ProxiedSession.open` and serves
	every proxied read through the route-neutral `Sql*` readers without calling
	`internal/beadshx/readonlyfacade`.
**/
@:goNative
private final class HaxeProxiedQuerySession implements IssueQueryPort {
	final session:ServerSession;
	final workspaceDir:String;
	var closed = false;

	public function new(session:ServerSession, workspaceDir:String) {
		this.session = session;
		this.workspaceDir = workspaceDir;
	}

	function activeContext():StoreResult<Context> {
		return closed ? Failure("query session is closed") : Success(ContextPkg.background());
	}

	public function relatedIssues(beadsDir:String, databaseName:String, plan:RelationReadPlan, global:Bool):StoreResult<Array<RelatedIssue>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerRelationReader.readFromSession(session, ctx, plan);
		};
	}

	public function issueComments(beadsDir:String, databaseName:String, issueId:String, global:Bool):StoreResult<Array<IssueComment>> {
		return Failure(COMMENTS_ROUTE_UNAVAILABLE);
	}

	public function issueHistory(beadsDir:String, databaseName:String, issueId:String, global:Bool):StoreResult<Array<IssueHistory.IssueHistoryEntry>> {
		return Failure(HISTORY_ROUTE_UNAVAILABLE);
	}

	public function issueEvents(beadsDir:String, databaseName:String, issueId:String, limit:Int, global:Bool):StoreResult<Array<IssueHistory.IssueEvent>> {
		return Failure(HISTORY_ROUTE_UNAVAILABLE);
	}

	public function eventsJournal(beadsDir:String, databaseName:String, since:haxe.Int64, limit:haxe.Int64,
			global:Bool):StoreResult<EventsJournal.EventsJournalRead> {
		return Success(JournalRouteUnavailable);
	}

	public function blockedIssues(beadsDir:String, databaseName:String, parentId:String, global:Bool):StoreResult<Array<SqlBlockedReader.BlockedIssue>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerBlockedReader.readFromSession(session, ctx, parentId);
		};
	}

	public function dependencyCycles(beadsDir:String, databaseName:String, global:Bool):StoreResult<Array<beadshx.relation.DependencyCycle<RelatedIssue>>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerCycleReader.readFromSession(session, ctx);
		};
	}

	public function dependencyTree(beadsDir:String, databaseName:String, request:beadshx.relation.DependencyTree.DependencyTreeRequest,
			global:Bool):StoreResult<Array<beadshx.relation.DependencyTree.TreeNode<RelatedIssue>>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerTreeReader.readFromSession(session, ctx, request);
		};
	}

	public function graphCycles(beadsDir:String, databaseName:String, global:Bool):StoreResult<Array<Array<String>>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerGraphReader.readCyclesFromSession(session, ctx);
		};
	}

	public function graphSubgraph(beadsDir:String, databaseName:String, rootId:String, global:Bool):StoreResult<SqlGraphReader.GraphLoad> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerGraphReader.readSubgraphFromSession(session, ctx, rootId);
		};
	}

	public function graphIssues(beadsDir:String, databaseName:String, ids:Array<String>, global:Bool):StoreResult<Array<RelatedIssue>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerGraphReader.readIssuesFromSession(session, ctx, ids);
		};
	}

	public function graphAll(beadsDir:String, databaseName:String, maxRows:Int, global:Bool):StoreResult<SqlGraphReader.AllGraphLoad> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerGraphReader.readAllFromSession(session, ctx, maxRows);
		};
	}

	public function customTypes(beadsDir:String, databaseName:String, global:Bool):StoreResult<CustomConfig.DatabaseCustomTypes> {
		return Failure(TYPES_ROUTE_UNAVAILABLE);
	}

	public function customStatuses(beadsDir:String, databaseName:String, global:Bool):StoreResult<CustomConfig.DatabaseCustomStatuses> {
		return Failure(STATUSES_ROUTE_UNAVAILABLE);
	}

	public function configValue(beadsDir:String, databaseName:String, key:String, global:Bool):StoreResult<String> {
		return Failure(CONFIG_ROUTE_UNAVAILABLE);
	}

	public function configSettings(beadsDir:String, databaseName:String, global:Bool):StoreResult<Array<beadshx.config.ConfigKeys.ConfigSetting>> {
		return Failure(CONFIG_ROUTE_UNAVAILABLE);
	}

	public function issueTotal(beadsDir:String, databaseName:String, global:Bool):StoreResult<Int> {
		return Failure(ISSUE_TOTAL_ROUTE_UNAVAILABLE);
	}

	public function issueList(beadsDir:String, databaseName:String, request:IssueListRequest, effectiveLimit:Int, global:Bool):IssueListResult {
		return switch selectIssueListFormat(request.format) {
			case NativeTemplate(_):
				ListFailure("list --format Go-type templates are not available yet for proxied workspaces in this build");
			case NoListFormat | GraphvizDot | DependencyDigraph | PageTemplate(_):
				switch activeContext() {
					case Failure(message): ListFailure(message);
					case Success(ctx): ServerIssueListReader.readListFromSession(session, ctx, request, effectiveLimit,
							GoReadonlyStore.listConfigLayers(beadsDir != "" ? beadsDir : workspaceDir));
				};
		};
	}

	public function issueCount(beadsDir:String, databaseName:String, request:CountRequest, group:CountGroup, global:Bool):StoreResult<CountResult> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerCountReader.readFromSession(session, ctx, request, group,
					GoReadonlyStore.listConfigLayers(beadsDir != "" ? beadsDir : workspaceDir));
		};
	}

	public function issueReady(beadsDir:String, databaseName:String, request:ReadyRequest, query:ReadyQuery, global:Bool):ReadyLoadResult {
		switch request.maxRows {
			case IntPresent(value) if (value > 0):
				return ReadyFailure("--max-rows is not supported under --proxied-server");
			case IntPresent(_) | IntAbsent:
		}
		switch request.offset {
			case IntPresent(value) if (value < 0):
				return ReadyFailure("--offset must be >= 0");
			case IntPresent(_) | IntAbsent:
		}
		return switch activeContext() {
			case Failure(message): ReadyFailure(message);
			case Success(ctx): ServerReadyReader.readFromSession(session, ctx, request, query);
		};
	}

	/** A proxied server opens no embedded store. */
	public function openForStoreCalls(beadsDir:String, databaseName:String, count:Int, global:Bool):Void {}

	public function issueQuery(beadsDir:String, databaseName:String, request:QueryStorageRequest, global:Bool):QueryRowResult {
		return switch activeContext() {
			case Failure(message): QueryRowsFailure(message);
			case Success(ctx):
				switch ServerIssueListReader.queryCandidatesFromSession(session, ctx) {
					case Failure(message): QueryRowsFailure(message);
					case Success(items): GoReadonlyStore.queryRowsOfItems(items, request);
				};
		};
	}

	public function dependencyEdges(beadsDir:String, databaseName:String, ids:Array<String>, dependencyTypes:Array<String>, global:Bool):DependencyEdgeResult {
		final plan = switch DependencyRead.prepare(ids, dependencyTypes) {
			case DependencyPlanInvalid(message): return DependencyEdgeFailure(message);
			case DependencyPlanReady(value): value;
		};
		return switch activeContext() {
			case Failure(message): DependencyEdgeFailure(message);
			case Success(ctx):
				switch ServerDependencyReader.readFromSession(session, ctx, plan.anchors) {
					case Failure(message): DependencyEdgeFailure(message);
					case Success(snapshot):
						switch DependencyRead.finish(plan, snapshot) {
							case DependencyFinishInvalid(message): DependencyEdgeFailure(message);
							case DependencyFinishReady(anchors): DependencyEdges(anchors);
						};
				};
		};
	}

	public function normalize(inputs:Array<QueryTimeInput>):Array<QueryTimeOutcome> {
		return GoReadonlyStore.normalizeQueryTimes(inputs);
	}

	public function issueSearch(beadsDir:String, databaseName:String, query:String, request:IssueListRequest, followUps:IssueSearchResult.SearchFollowUps,
			global:Bool):IssueSearchResult {
		return switch activeContext() {
			case Failure(message): SearchError(message);
			case Success(ctx): ServerIssueListReader.searchFromSession(session, ctx, query, request,
					GoReadonlyStore.listConfigLayers(beadsDir != "" ? beadsDir : workspaceDir), followUps);
		};
	}

	public function issueStale(beadsDir:String, databaseName:String, request:StaleRequest, global:Bool):StoreResult<Array<StaleIssue>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerStaleReader.readFromSession(session, ctx, request);
		};
	}

	public function issueOrphanCandidates(beadsDir:String, databaseName:String, request:IssueListRequest, readsStoredPrefix:Bool, global:Bool,
			deadline:Context):StoreResult<OrphanCandidateScan> {
		return closed ? Failure("query session is closed") : ServerOrphanReader.readFromSession(session, request, readsStoredPrefix, deadline);
	}

	public function issueSummary(beadsDir:String, databaseName:String, id:String, global:Bool):StoreResult<IssueLookup> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerIssueSummaryReader.readFromSession(session, ctx, id);
		};
	}

	public function issueDetails(beadsDir:String, id:String, request:IssueDetailsRequest, global:Bool):StoreResult<IssueDetailsLookup> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerIssueDetailsReader.readFromSession(session, ctx, id, request);
		};
	}

	public function issueDependents(beadsDir:String, id:String, global:Bool):StoreResult<Array<IssueDependency>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerIssueDetailsReader.readDependentsFromSession(session, ctx, id);
		};
	}

	public function assignedIssueId(beadsDir:String, databaseName:String, actor:String, status:IssueStatus, global:Bool):StoreResult<String> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerAssignedIssueReader.readFromSession(session, ctx, actor, GoReadonlyStore.issueStatusWireValue(status));
		};
	}

	public function typedIssueIds(beadsDir:String, databaseName:String, issueType:String, status:String, global:Bool):StoreResult<Array<String>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerIssueListReader.typedIssueIdsFromSession(session, ctx, issueType, status);
		};
	}

	public function searchStatusRefusal(beadsDir:String, databaseName:String, query:String, request:IssueListRequest, global:Bool):Null<String> {
		return switch activeContext() {
			case Failure(message): message;
			case Success(ctx): ServerIssueListReader.searchStatusRefusalFromSession(session, ctx, request.status,
					GoReadonlyStore.listConfigLayers(beadsDir != "" ? beadsDir : workspaceDir));
		};
	}

	public function searchIssueIds(beadsDir:String, databaseName:String, query:String, global:Bool):StoreResult<Array<String>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerIssueIdSearch.readFromSession(session, ctx, query);
		};
	}

	public function wispIssueIds(beadsDir:String, databaseName:String, query:String, global:Bool):StoreResult<Array<String>> {
		return switch activeContext() {
			case Failure(message): Failure(message);
			case Success(ctx): ServerIssueIdSearch.readWispsFromSession(session, ctx, query);
		};
	}

	public function readyExplainReads(beadsDir:String, databaseName:String, readyIds:Array<String>, blockerIds:Array<String>, global:Bool):ReadyExplainReads {
		return switch activeContext() {
			case Failure(_): GoReadonlyStore.noReadyExplainReads();
			case Success(ctx): ServerReadyReader.explainReadsFromSession(session, ctx, readyIds, blockerIds);
		};
	}

	public function moleculeSubgraph(beadsDir:String, databaseName:String, rootId:String, global:Bool):MoleculeSubgraphLoad {
		return MoleculeSubgraphFailed(MOLECULE_ROUTE_UNAVAILABLE);
	}

	public function gatedReads(beadsDir:String, databaseName:String, global:Bool):Null<GatedMoleculeReads> {
		return null;
	}

	public function close():StoreResult<Bool> {
		if (closed)
			return Success(true);
		closed = true;
		final cleanup = session.close();
		final message = ServerSession.joinReadErrors(null, cleanup);
		return message != null ? Failure(message) : Success(true);
	}
}

@:go.import("github.com/steveyegge/beads/internal/beadshx/readonlyfacade")
@:go.name("IssueListFormatOutcome")
extern class NativeIssueListFormatOutcome {
	@:go.name("Failed") function failed():Bool;
	@:go.name("Message") function message():String;
	@:go.name("RowLimitExceeded") function rowLimitExceeded():Bool;
	@:go.name("Found") function found():Int;
	@:go.name("Source") function source():String;
	@:go.name("Cap") function cap():Int;
	@:go.name("Value") function value():String;
}

@:go.import("github.com/steveyegge/beads/internal/beadshx/readonlyfacade")
@:go.name("IssueListOptions")
extern class NativeIssueListOptions {
	@:go.name("NewIssueListOptions") static function create():NativeIssueListOptions;
	@:go.name("SetStatus") function setStatus(value:String):Void;
	@:go.name("SetIssueType") function setIssueType(value:String):Void;
	@:go.name("SetAssignee") function setAssignee(value:String):Void;
	@:go.name("SetTitleSearch") function setTitleSearch(value:String):Void;
	@:go.name("SetSpecPrefix") function setSpecPrefix(value:String):Void;
	@:go.name("SetIDFilter") function setIDFilter(value:String):Void;
	@:go.name("AddLabel") function addLabel(value:String):Void;
	@:go.name("AddLabelAny") function addLabelAny(value:String):Void;
	@:go.name("AddExcludeLabel") function addExcludeLabel(value:String):Void;
	@:go.name("SetLabelPattern") function setLabelPattern(value:String):Void;
	@:go.name("SetLabelRegex") function setLabelRegex(value:String):Void;
	@:go.name("SetTitleContains") function setTitleContains(value:String):Void;
	@:go.name("SetDescriptionContains") function setDescriptionContains(value:String):Void;
	@:go.name("SetNotesContains") function setNotesContains(value:String):Void;
	@:go.name("SetExternalContains") function setExternalContains(value:String):Void;
	@:go.name("SetExternalRef") function setExternalRef(value:String):Void;
	@:go.name("SetCreatedAfter") function setCreatedAfter(value:String):Void;
	@:go.name("SetCreatedBefore") function setCreatedBefore(value:String):Void;
	@:go.name("SetUpdatedAfter") function setUpdatedAfter(value:String):Void;
	@:go.name("SetUpdatedBefore") function setUpdatedBefore(value:String):Void;
	@:go.name("SetClosedAfter") function setClosedAfter(value:String):Void;
	@:go.name("SetClosedBefore") function setClosedBefore(value:String):Void;
	@:go.name("SetDeferAfter") function setDeferAfter(value:String):Void;
	@:go.name("SetDeferBefore") function setDeferBefore(value:String):Void;
	@:go.name("SetDueAfter") function setDueAfter(value:String):Void;
	@:go.name("SetDueBefore") function setDueBefore(value:String):Void;
	@:go.name("SetPriority") function setPriority(value:Int):Void;
	@:go.name("SetPriorityMin") function setPriorityMin(value:Int):Void;
	@:go.name("SetPriorityMax") function setPriorityMax(value:Int):Void;
	@:go.name("EnableAll") function enableAll():Void;
	@:go.name("EnableReady") function enableReady():Void;
	@:go.name("EnableNoAssignee") function enableNoAssignee():Void;
	@:go.name("EnableNoLabels") function enableNoLabels():Void;
	@:go.name("EnableEmptyDescription") function enableEmptyDescription():Void;
	@:go.name("EnableSkipLabels") function enableSkipLabels():Void;
	@:go.name("EnableBrief") function enableBrief():Void;
	@:go.name("EnablePinned") function enablePinned():Void;
	@:go.name("EnableNoPinned") function enableNoPinned():Void;
	@:go.name("EnableTemplates") function enableTemplates():Void;
	@:go.name("EnableGates") function enableGates():Void;
	@:go.name("EnableInfra") function enableInfra():Void;
	@:go.name("AddExcludeType") function addExcludeType(value:String):Void;
	@:go.name("SetParentID") function setParentID(value:String):Void;
	@:go.name("EnableNoParent") function enableNoParent():Void;
	@:go.name("SetMoleculeType") function setMoleculeType(value:String):Void;
	@:go.name("SetWispType") function setWispType(value:String):Void;
	@:go.name("EnableDeferred") function enableDeferred():Void;
	@:go.name("EnableOverdue") function enableOverdue():Void;
	@:go.name("AddMetadataField") function addMetadataField(key:String, value:String):Void;
	@:go.name("SetHasMetadataKey") function setHasMetadataKey(value:String):Void;
	@:go.name("SetSortBy") function setSortBy(value:String):Void;
	@:go.name("EnableReverse") function enableReverse():Void;
	@:go.name("SetLimit") function setLimit(value:Int):Void;
	@:go.name("SetOffset") function setOffset(value:Int):Void;
	@:go.name("SetMaxRows") function setMaxRows(value:Int, source:String):Void;
	@:go.name("EnableSkipCounts") function enableSkipCounts():Void;
	@:go.name("EnableBlockingAnnotations") function enableBlockingAnnotations():Void;
}

@:go.import("github.com/steveyegge/beads/internal/beadshx/readonlyfacade")
extern class NativeReadonlyFacade {
	@:go.name("ReadIssueListFormatOutcome")
	static function readIssueListFormatOutcome(beadsDir:String, options:NativeIssueListOptions, format:String):NativeIssueListFormatOutcome;
}
