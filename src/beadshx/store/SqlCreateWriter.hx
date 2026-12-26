package beadshx.store;

import beadshx.domain.HierarchicalIssueId.checkHierarchyDepth;
import beadshx.domain.IssueId;
import beadshx.domain.StorageClass;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.CreateRules.CreateBatchRequest;
import beadshx.store.CreateRules.CreateIssueInput;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.CustomConfig.backfilledStatuses;
import beadshx.store.CustomConfig.backfilledTypeNames;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.CustomConfig.parseCustomStatusConfig;
import beadshx.store.CustomConfig.parseTypesConfigValue;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.SqlDependencyWriter.DependencyEdgeInput;
import beadshx.store.SqlIssueRow.SqlIssueFields;
import beadshx.store.uow.DerivedRowId;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import haxe.Int64;
import haxe.Json;

/** Result of creating one issue inside a unit-of-work transaction. */
typedef CreateIssueTxResult = {
	final issue:StaleIssue;
	final isWisp:Bool;
}

/** Result of creating a batch of issues atomically inside a unit-of-work transaction. */
typedef CreateBatchTxResult = {
	final issues:Array<StaleIssue>;
}

private typedef CreateBatchConfig = {
	final configPrefix:String;
	final allowedPrefixes:String;
	final customStatuses:Array<String>;
	final customTypes:Array<String>;
	final infraTypes:Map<String, Bool>;
}

private typedef PreparedCreateItem = {
	final id:String;
	final input:CreateIssueInput;
	final status:String;
	final issueType:String;
	final ephemeral:Bool;
	final noHistory:Bool;
	final storageClass:String;
	final isWisp:Bool;
	final issueTable:String;
	final eventTable:String;
	final labelTable:String;
	final labels:Array<String>;
	final edges:Array<DependencyEdgeInput>;
	final allocatedViaParentCounter:Bool;
}

/**
	Haxe-owned SQL implementation of `bd create` and atomic batch create inside
	a unit-of-work transaction (`ADR 0009` / `ADR 0010`).

	Why: mirrors upstream `issueops.ExecuteCreate`, `issueops.ExecuteCreateBatch`,
	`CreateIssueInTxWithResult`, `EnsureIssueIDAvailableInTx`, `GenerateIssueIDInTable`,
	`GetNextChildIDTx`, `ReconcileChildCounters`, and `HydrateIssueOperationResult`
	so `bdhx create` produces identical `issues`/`wisps`, `labels`/`wisp_labels`,
	`events`/`wisp_events`, `dependencies`/`wisp_dependencies`, `child_counters`,
	`issue_counter`, `is_blocked`, and selective Dolt version commits as `bd-upstream`.

	What: runs purely over `UnitOfWorkTx` with no `cgo` build tag so both
	`go-sqlmock` and real embedded Dolt tests exercise the exact same SQL write body.
**/
@:goNative
final class SqlCreateWriter {
	public static inline final ALREADY_EXISTS_PREFIX = "already exists: ";

	static inline final AUX_TIME_LAYOUT = "2006-01-02 15:04:05";
	static inline final ONE_SECOND_NANOS = 1000000000;
	static inline final EVENT_CREATED = "created";
	static inline final EVENT_LABEL_ADDED = "label_added";

	static var lockSequence:Int = 0;

	/**
		Creates a single issue and all requested create-time edges (`--parent`,
		`--deps`, `--waits-for`) atomically inside `tx`.

		@param tx Active unit-of-work transaction.
		@param request Issue payload, dependencies, and config fallbacks.
		@param commitNow When `true`, records a Dolt commit message if versioned tables changed.
		@param nowOverride Optional fixed timestamp for deterministic tests.
		@param createOnly When `true` (default, matching `issueops.ExecuteCreate`),
			writes the `local_metadata` `issue-create/v1/<shard>` coordination key and
			checks cross-table ID occupancy before insert; pass `false` for
			`EmbeddedDoltStore.CreateIssue` parity (`bd q`, `bd todo add`).
		@return `TxCommit` with the hydrated created issue, or `TxAbort` on failure.
	**/
	public static function createIssueInTx(tx:UnitOfWorkTx, request:CreateIssueRequest, commitNow:Bool, ?nowOverride:Time,
			createOnly:Bool = true):UnitOfWorkBodyOutcome<CreateIssueTxResult> {
		if (request.actor == "")
			return TxAbort(ValidationFailed, "validation failed: create: actor and issue are required");
		final actorLenErr = CreateRules.checkFieldLen("actor", request.actor);
		if (actorLenErr != null)
			return TxAbort(ValidationFailed, 'validation failed: create: $actorLenErr');
		final depValidationErr = CreateRules.validateCreateDependencies(request.issue.id, request.parentId, request.dependencies, request.waitsFor);
		if (depValidationErr != null)
			return TxAbort(ValidationFailed, 'validation failed: $depValidationErr');

		final cfg = switch loadBatchConfigInTx(tx, request.yamlCustomStatuses, request.yamlCustomTypes, request.yamlInfraTypes) {
			case ConfigLoaded(value): value;
			case ConfigFailed(kind, message):
				return TxAbort(kind, message);
		};

		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final issue = request.issue;
		final status = issue.status != "" ? issue.status : "open";
		final issueType = issue.issueType != "" ? issue.issueType : "task";

		if (issue.id != "" && !request.forceIdPrefix) {
			final prefix = request.idPrefixOverride != "" ? request.idPrefixOverride : cfg.configPrefix;
			final prefixErr = CreateRules.validateIssueIdPrefix(issue.id, prefix, cfg.allowedPrefixes);
			if (prefixErr != null)
				return TxAbort(ValidationFailed, 'validation failed: $prefixErr');
		}

		final normalizedInput = withNormalizedDefaults(issue, status, issueType, issue.ephemeral);
		final issueErr = CreateRules.validateIssueForCreate(normalizedInput, status, cfg.customStatuses, cfg.customTypes);
		if (issueErr != null)
			return TxAbort(ValidationFailed, 'validation failed for issue ${issue.id}: $issueErr');

		final ephemeral = issue.ephemeral || (!issue.noHistory && cfg.infraTypes.exists(issueType));
		final isWisp = ephemeral || issue.noHistory;
		final issueTable = isWisp ? "wisps" : "issues";
		final eventTable = isWisp ? "wisp_events" : "events";
		final labelTable = isWisp ? "wisp_labels" : "labels";

		var labels = issue.labels.copy();
		if (request.inheritLabelsFromParent && request.parentId != "") {
			switch readIssueLabelsInTx(tx, request.parentId) {
				case LabelsFound(parentLabels):
					labels = CreateRules.mergeCreateLabels(labels, parentLabels);
				case LabelsError(message):
					return TxAbort(StorageError, message);
			}
		}

		var assignedId = issue.id;
		var childCounterChanged = false;
		var allocatedViaParentCounter = false;
		if (assignedId == "" && request.parentId != "") {
			final depthFailure = checkHierarchyDepth(IssueId.ofStored(request.parentId), 3);
			if (depthFailure != null)
				return TxAbort(ValidationFailed, 'validation failed: maximum hierarchy depth (3) exceeded for parent ${request.parentId}');
			switch getNextChildIdInTx(tx, request.parentId) {
				case ChildIdAllocated(childId, parentIsWisp):
					assignedId = childId;
					allocatedViaParentCounter = true;
					if (!parentIsWisp)
						childCounterChanged = true;
				case ChildIdFailed(kind, message):
					return TxAbort(kind, message);
			}
		}

		if (assignedId == "") {
			final genPrefix = resolveGenerationPrefix(cfg.configPrefix, issue, isWisp);
			switch generateIssueIdInTable(tx, issueTable, genPrefix, issue, request.actor, now, null) {
				case IdGenerated(generated):
					assignedId = generated;
				case IdGenFailed(kind, message):
					return TxAbort(kind, message);
			}
		}

		if (createOnly) {
			final availErr = ensureIssueIdAvailableInTx(tx, assignedId, now);
			if (availErr != null)
				return TxAbort(availErr.kind, availErr.message);
		}

		final effectiveInput = withNormalizedDefaults(issue, status, issueType, ephemeral, assignedId);
		final createdAtText = now.format(AUX_TIME_LAYOUT);
		final closedAtText:Null<String> = status == "closed" ? now.add(TimePkg.duration(ONE_SECOND_NANOS)).utc().format(AUX_TIME_LAYOUT) : null;
		final contentHash = CreateRules.computeContentHash(effectiveInput, status);

		final insertErr = insertIssueRowInTx(tx, issueTable, effectiveInput, status, contentHash, createdAtText, closedAtText, now);
		if (insertErr != null)
			return TxAbort(insertErr.kind, insertErr.message);
		if (!isWisp)
			tx.markDirty(issueTable);

		final createdEventErr = insertCreateEventInTx(tx, eventTable, isWisp, assignedId, EVENT_CREATED, request.actor, "", "", null, createdAtText);
		if (createdEventErr != null)
			return TxAbort(StorageError, 'failed to record event for $assignedId: $createdEventErr');
		if (!isWisp)
			tx.markDirty(eventTable);

		switch persistLabelsInTx(tx, labelTable, eventTable, isWisp, assignedId, labels, request.actor, createdAtText) {
			case LabelsPersisted(anyAdded):
				if (anyAdded && !isWisp) {
					tx.markDirty(labelTable);
					tx.markDirty(eventTable);
				}
			case LabelsPersistFailed(kind, message):
				return TxAbort(kind, message);
		}

		if (childCounterChanged)
			tx.markDirty("child_counters");
		if (!allocatedViaParentCounter) {
			switch reconcileChildCountersInTx(tx, [{id: assignedId, isWisp: isWisp}]) {
				case CountersReconciled(changedDurable):
					if (changedDurable)
						tx.markDirty("child_counters");
				case CountersFailed(message):
					return TxAbort(StorageError, message);
			}
		}

		final edges = buildCreateEdges(assignedId, request.parentId, request.dependencies, request.waitsFor);
		if (edges.length > 0) {
			final edgeErr = SqlDependencyWriter.addCreateDependenciesInTx(tx, edges, request.actor, createdAtText);
			if (edgeErr != null)
				return TxAbort(edgeErr.kind, edgeErr.message);
			switch SqlBlockedState.recomputeIsBlockedInTx(tx, {
				issueIds: isWisp ? [] : [assignedId],
				wispIds: isWisp ? [assignedId] : []
			}) {
				case BlockedUpdated(changed):
					if (changed) {
						tx.markDirty("issues");
					}
				case BlockedUpdateError(message):
					return TxAbort(StorageError, 'recompute is_blocked for created issue $assignedId: $message');
			}
		}

		final hydrated = switch hydrateCreatedIssueInTx(tx, issueTable, labelTable, assignedId) {
			case HydratedIssue(record): record;
			case HydrateFailed(message):
				return TxAbort(StorageError, message);
		};

		final commitMessage = (commitNow && tx.hasVersionedDirtyTables()) ? "bd: create issue" : "";
		return TxCommit({issue: hydrated, isWisp: isWisp}, commitMessage);
	}

	/**
		Creates multiple issues and all their dependencies atomically inside one
		unit-of-work transaction (`issueops.ExecuteCreateBatch`).
	**/
	public static function createBatchInTx(tx:UnitOfWorkTx, request:CreateBatchRequest, commitNow:Bool,
			?nowOverride:Time):UnitOfWorkBodyOutcome<CreateBatchTxResult> {
		if (request.actor == "")
			return TxAbort(ValidationFailed, "validation failed: create batch requires an actor");
		if (request.items.length == 0)
			return TxAbort(ValidationFailed, "validation failed: create batch requires at least one item");
		final actorLenErr = CreateRules.checkFieldLen("actor", request.actor);
		if (actorLenErr != null)
			return TxAbort(ValidationFailed, 'validation failed: create: $actorLenErr');

		final cfg = switch loadBatchConfigInTx(tx, request.yamlCustomStatuses, request.yamlCustomTypes, request.yamlInfraTypes) {
			case ConfigLoaded(value): value;
			case ConfigFailed(kind, message):
				return TxAbort(kind, message);
		};

		// Validate cross-plane in-batch edges before writing any row (`ValidateCreateBatchPlanes`).
		final planeErr = validateBatchCrossPlaneEdges(request, cfg.infraTypes);
		if (planeErr != null)
			return TxAbort(ValidationFailed, planeErr);

		final now = (nowOverride != null ? nowOverride : TimePkg.now()).utc();
		final createdAtText = now.format(AUX_TIME_LAYOUT);
		final batchSeenIds = new Map<String, Bool>();
		final preparedItems = new Array<PreparedCreateItem>();

		for (index in 0...request.items.length) {
			final item = request.items[index];
			final issue = item.issue;
			final depErr = CreateRules.validateCreateDependencies(issue.id, "", item.dependencies, null);
			if (depErr != null)
				return TxAbort(ValidationFailed, 'create batch item $index: $depErr');

			final status = issue.status != "" ? issue.status : "open";
			final issueType = issue.issueType != "" ? issue.issueType : "task";

			if (issue.id != "" && !request.forceIdPrefix) {
				final prefixErr = CreateRules.validateIssueIdPrefix(issue.id, cfg.configPrefix, cfg.allowedPrefixes);
				if (prefixErr != null)
					return TxAbort(ValidationFailed, 'create batch item $index: $prefixErr');
			}

			final normalizedInput = withNormalizedDefaults(issue, status, issueType, issue.ephemeral);
			final issueErr = CreateRules.validateIssueForCreate(normalizedInput, status, cfg.customStatuses, cfg.customTypes);
			if (issueErr != null)
				return TxAbort(ValidationFailed, 'create batch item $index: $issueErr');

			final ephemeral = issue.ephemeral || (!issue.noHistory && cfg.infraTypes.exists(issueType));
			final isWisp = ephemeral || issue.noHistory;
			final issueTable = isWisp ? "wisps" : "issues";
			final eventTable = isWisp ? "wisp_events" : "events";
			final labelTable = isWisp ? "wisp_labels" : "labels";

			var assignedId = issue.id;
			if (assignedId == "") {
				final genPrefix = resolveGenerationPrefix(cfg.configPrefix, issue, isWisp);
				switch generateIssueIdInTable(tx, issueTable, genPrefix, issue, request.actor, now, batchSeenIds) {
					case IdGenerated(generated):
						assignedId = generated;
					case IdGenFailed(kind, message):
						return TxAbort(kind, 'create batch item $index: $message');
				}
			} else if (batchSeenIds.exists(assignedId)) {
				return TxAbort(ValidationFailed, 'create batch item $index: $ALREADY_EXISTS_PREFIX$assignedId');
			}
			batchSeenIds.set(assignedId, true);

			final effectiveInput = withNormalizedDefaults(issue, status, issueType, ephemeral, assignedId);
			final edges = buildCreateEdges(assignedId, "", item.dependencies, null);
			preparedItems.push({
				id: assignedId,
				input: effectiveInput,
				status: status,
				issueType: issueType,
				ephemeral: ephemeral,
				noHistory: issue.noHistory,
				storageClass: StorageClass.ofStored(issue.storageClass).normalize().toString(),
				isWisp: isWisp,
				issueTable: issueTable,
				eventTable: eventTable,
				labelTable: labelTable,
				labels: issue.labels.copy(),
				edges: edges,
				allocatedViaParentCounter: false
			});
		}

		final allEdges = new Array<DependencyEdgeInput>();
		final durableIssueIds = new Array<String>();
		final wispIssueIds = new Array<String>();
		final counterCandidates = new Array<{id:String, isWisp:Bool}>();

		for (item in preparedItems) {
			final availErr = ensureIssueIdAvailableInTx(tx, item.id, now);
			if (availErr != null)
				return TxAbort(availErr.kind, availErr.message);

			final closedAtText:Null<String> = item.status == "closed" ? now.add(TimePkg.duration(ONE_SECOND_NANOS)).utc().format(AUX_TIME_LAYOUT) : null;
			final contentHash = CreateRules.computeContentHash(item.input, item.status);
			final insertErr = insertIssueRowInTx(tx, item.issueTable, item.input, item.status, contentHash, createdAtText, closedAtText, now);
			if (insertErr != null)
				return TxAbort(insertErr.kind, insertErr.message);
			if (!item.isWisp) {
				tx.markDirty(item.issueTable);
				durableIssueIds.push(item.id);
			} else {
				wispIssueIds.push(item.id);
			}

			final createdEventErr = insertCreateEventInTx(tx, item.eventTable, item.isWisp, item.id, EVENT_CREATED, request.actor, "", "", null, createdAtText);
			if (createdEventErr != null)
				return TxAbort(StorageError, 'failed to record event for ${item.id}: $createdEventErr');
			if (!item.isWisp)
				tx.markDirty(item.eventTable);

			switch persistLabelsInTx(tx, item.labelTable, item.eventTable, item.isWisp, item.id, item.labels, request.actor, createdAtText) {
				case LabelsPersisted(anyAdded):
					if (anyAdded && !item.isWisp) {
						tx.markDirty(item.labelTable);
						tx.markDirty(item.eventTable);
					}
				case LabelsPersistFailed(kind, message):
					return TxAbort(kind, message);
			}

			counterCandidates.push({id: item.id, isWisp: item.isWisp});
			for (edge in item.edges)
				allEdges.push(edge);
		}

		switch reconcileChildCountersInTx(tx, counterCandidates) {
			case CountersReconciled(changedDurable):
				if (changedDurable)
					tx.markDirty("child_counters");
			case CountersFailed(message):
				return TxAbort(StorageError, message);
		}

		if (allEdges.length > 0) {
			final edgeErr = SqlDependencyWriter.addCreateDependenciesInTx(tx, allEdges, request.actor, createdAtText);
			if (edgeErr != null)
				return TxAbort(edgeErr.kind, edgeErr.message);
			switch SqlBlockedState.recomputeIsBlockedInTx(tx, {
				issueIds: durableIssueIds,
				wispIds: wispIssueIds
			}) {
				case BlockedUpdated(changed):
					if (changed)
						tx.markDirty("issues");
				case BlockedUpdateError(message):
					return TxAbort(StorageError, 'recompute is_blocked for created batch: $message');
			}
		}

		final hydrated = new Array<StaleIssue>();
		for (item in preparedItems) {
			switch hydrateCreatedIssueInTx(tx, item.issueTable, item.labelTable, item.id) {
				case HydratedIssue(record):
					hydrated.push(record);
				case HydrateFailed(message):
					return TxAbort(StorageError, message);
			}
		}

		final durableCount = durableIssueIds.length;
		final fallbackMsg = 'bd: create $durableCount issue(s)';
		final commitMessage = if (!commitNow || !tx.hasVersionedDirtyTables()) {
			"";
		} else if (request.provenance != "") {
			request.provenance;
		} else {
			fallbackMsg;
		};
		return TxCommit({issues: hydrated}, commitMessage);
	}

	/**
		Loads prefix, allowed prefixes, custom statuses, and custom types inside
		an active import transaction, reusing `loadBatchConfigInTx`.
	**/
	public static function loadImportBatchConfigInTx(tx:UnitOfWorkTx, yamlStatuses:Array<String>, yamlTypes:Array<String>):StoreResult<{
		configPrefix:String,
		allowedPrefixes:String,
		customStatuses:Array<String>,
		customTypes:Array<String>
	}> {
		return switch loadBatchConfigInTx(tx, yamlStatuses, yamlTypes, []) {
			case ConfigLoaded(cfg):
				Success({
					configPrefix: cfg.configPrefix,
					allowedPrefixes: cfg.allowedPrefixes,
					customStatuses: cfg.customStatuses,
					customTypes: cfg.customTypes
				});
			case ConfigFailed(_, message):
				Failure(message);
		};
	}

	/**
		Generates a unique ID for an ID-less imported issue inside `tx`, reusing
		`generateIssueIdInTable` (counter mode on `issues` or adaptive SHA-256 hash),
		and reports whether `issue_counter` was modified.
	**/
	public static function generateImportIssueIdInTx(tx:UnitOfWorkTx, table:String, prefix:String, title:String, description:String, actor:String,
			createdAt:Time, batchSeen:Map<String, Bool>):StoreResult<{
			id:String,
			counterUsed:Bool
		}> {
		final counterMode = table == "issues" && switch readConfigValueInTx(tx, "issue_id_mode") {
			case ConfigValFound("counter"): true;
			case _: false;
		};
		final minimalInput:CreateIssueInput = {
			id: "",
			title: title,
			description: description,
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "open",
			priority: 0,
			issueType: "task",
			assignee: "",
			owner: "",
			estimatedMinutes: IntAbsent,
			createdBy: "",
			externalRef: null,
			sourceRepo: "",
			sourceSystem: "",
			metadata: null,
			labels: [],
			ephemeral: false,
			noHistory: false,
			storageClass: "",
			wispType: "",
			molType: "",
			eventKind: "",
			actor: "",
			target: "",
			payload: "",
			dueAt: null,
			deferUntil: null,
			idPrefix: "",
			prefixOverride: ""
		};
		return switch generateIssueIdInTable(tx, table, prefix, minimalInput, actor, createdAt, batchSeen) {
			case IdGenerated(generated): Success({id: generated, counterUsed: counterMode});
			case IdGenFailed(_, message): Failure(message);
		};
		}

	/**
		Records a `created` audit event for a newly imported issue inside `tx`,
		reusing `insertCreateEventInTx`.
	**/
	public static function recordImportCreatedEventInTx(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, actor:String,
			createdAt:String):Null<String> {
		return insertCreateEventInTx(tx, eventTable, isWisp, issueId, EVENT_CREATED, actor, "", "", null, createdAt);
	}

	/**
		Persists imported labels via `INSERT IGNORE` and records `label_added`
		derived events inside `tx`, returning whether any new label row was added.
	**/
	public static function persistImportLabelsInTx(tx:UnitOfWorkTx, labelTable:String, eventTable:String, isWisp:Bool, issueId:String, labels:Array<String>,
			actor:String, createdAt:String):StoreResult<Bool> {
		return switch persistLabelsInTx(tx, labelTable, eventTable, isWisp, issueId, labels, actor, createdAt) {
			case LabelsPersisted(anyAdded): Success(anyAdded);
			case LabelsPersistFailed(_, message): Failure(message);
		};
	}

	/**
		Reconciles `child_counters` / `wisp_child_counters` for hierarchical
		imported IDs (skipping missing parents), returning whether durable
		`child_counters` changed.
	**/
	public static function reconcileImportChildCountersInTx(tx:UnitOfWorkTx, candidates:Array<{id:String, isWisp:Bool}>):StoreResult<Bool> {
		return switch reconcileChildCountersInTx(tx, candidates) {
			case CountersReconciled(changedDurable): Success(changedDurable);
			case CountersFailed(message): Failure(message);
		};
	}

	static function withNormalizedDefaults(issue:CreateIssueInput, status:String, issueType:String, ephemeral:Bool, ?idOverride:String):CreateIssueInput {
		return {
			id: idOverride != null ? idOverride : issue.id,
			title: issue.title,
			description: issue.description,
			design: issue.design,
			acceptanceCriteria: issue.acceptanceCriteria,
			notes: issue.notes,
			specId: issue.specId,
			status: status,
			priority: issue.priority,
			issueType: issueType,
			assignee: issue.assignee,
			owner: issue.owner,
			estimatedMinutes: issue.estimatedMinutes,
			createdBy: issue.createdBy,
			externalRef: issue.externalRef,
			sourceRepo: issue.sourceRepo,
			sourceSystem: issue.sourceSystem,
			metadata: issue.metadata,
			labels: issue.labels,
			ephemeral: ephemeral,
			noHistory: issue.noHistory,
			storageClass: issue.storageClass,
			wispType: issue.wispType,
			molType: issue.molType,
			eventKind: issue.eventKind,
			actor: issue.actor,
			target: issue.target,
			payload: issue.payload,
			dueAt: issue.dueAt,
			deferUntil: issue.deferUntil,
			idPrefix: issue.idPrefix,
			prefixOverride: issue.prefixOverride
		};
	}

	static function validateBatchCrossPlaneEdges(request:CreateBatchRequest, infraTypes:Map<String, Bool>):Null<String> {
		final wispById = new Map<String, Bool>();
		var hasDurable = false;
		var hasWisp = false;
		for (item in request.items) {
			final issue = item.issue;
			final wisp = issue.ephemeral || issue.noHistory || infraTypes.exists(issue.issueType);
			if (wisp)
				hasWisp = true;
			else
				hasDurable = true;
			if (issue.id != "")
				wispById.set(issue.id, wisp);
		}
		if (!hasDurable || !hasWisp)
			return null;
		for (item in request.items) {
			final issue = item.issue;
			final source = issue.ephemeral || issue.noHistory || infraTypes.exists(issue.issueType);
			for (dep in item.dependencies) {
				if (wispById.exists(dep.targetId) && wispById.get(dep.targetId) != source)
					return
						'mixed regular/wisp CreateIssues batch cannot include cross-bucket dependency ${issue.id} -> ${dep.targetId}; create the issues first, then add the in-batch dependency after both issues exist';
			}
		}
		return null;
	}

	static function buildCreateEdges(issueId:String, parentId:String, dependencies:Array<CreateRules.CreateDependencyInput>,
			waitsFor:Null<CreateRules.CreateWaitsForInput>):Array<DependencyEdgeInput> {
		final edges = new Array<DependencyEdgeInput>();
		if (parentId != "")
			edges.push({issueId: issueId, dependsOnId: parentId, depType: "parent-child"});
		for (dep in dependencies) {
			final from = dep.reverse ? dep.targetId : issueId;
			final to = dep.reverse ? issueId : dep.targetId;
			edges.push({
				issueId: from,
				dependsOnId: to,
				depType: dep.depType,
				metadata: dep.metadata,
				threadId: dep.threadId
			});
		}
		if (waitsFor != null) {
			final gate = waitsFor.gate != "" ? waitsFor.gate : CreateRules.WAITS_FOR_ALL_CHILDREN;
			edges.push({
				issueId: issueId,
				dependsOnId: waitsFor.spawnerId,
				depType: "waits-for",
				metadata: '{"gate":${Json.stringify(gate)}}'
			});
		}
		return edges;
	}

	static function resolveGenerationPrefix(configPrefix:String, issue:CreateIssueInput, isWisp:Bool):String {
		if (issue.prefixOverride != "")
			return issue.prefixOverride;
		if (issue.idPrefix != "")
			return '$configPrefix-${issue.idPrefix}';
		if (isWisp)
			return '$configPrefix-wisp';
		return configPrefix;
	}

	static function loadBatchConfigInTx(tx:UnitOfWorkTx, yamlStatuses:Array<String>, yamlTypes:Array<String>, yamlInfraTypes:Array<String>):BatchConfigLookup {
		final prefixRaw = switch readConfigValueInTx(tx, "issue_prefix") {
			case ConfigValFound(v): v;
			case ConfigValMissing: "";
			case ConfigValError(msg):
				return ConfigFailed(StorageError, 'failed to get config: $msg');
		};
		if (prefixRaw == "")
			return ConfigFailed(ValidationFailed,
				"not initialized: issue_prefix config is missing (run 'bd init --prefix <prefix>' for a new project, or 'bd bootstrap' to clone an existing remote; if using config.yaml, use key 'issue-prefix', not 'issue_prefix')");
		final configPrefix = StringTools.endsWith(prefixRaw, "-") ? prefixRaw.substr(0, prefixRaw.length - 1) : prefixRaw;

		final allowedPrefixes = switch readConfigValueInTx(tx, "allowed_prefixes") {
			case ConfigValFound(v): v;
			case ConfigValMissing | ConfigValError(_): "";
		};

		final customStatuses = readCustomStatusNamesInTx(tx, yamlStatuses);
		final customTypes = readCustomTypeNamesInTx(tx, yamlTypes);
		final infraTypes = readInfraTypesInTx(tx, yamlInfraTypes);

		return ConfigLoaded({
			configPrefix: configPrefix,
			allowedPrefixes: allowedPrefixes,
			customStatuses: customStatuses,
			customTypes: customTypes,
			infraTypes: infraTypes
		});
	}

	static function readCustomStatusNamesInTx(tx:UnitOfWorkTx, yamlFallback:Array<String>):Array<String> {
		final queried = tx.queryNative("SELECT name FROM custom_statuses ORDER BY name");
		if (queried.error == null) {
			final rows = queried.rows;
			final names = new Array<String>();
			while (rows.next()) {
				final name = new NullString();
				if (rows.scanNative(name) == null && name.valid && name.string != "")
					names.push(name.string);
			}
			rows.closeNative();
			if (names.length > 0)
				return names;
		}
		final raw = switch readConfigValueInTx(tx, "status.custom") {
			case ConfigValFound(v): v;
			case ConfigValMissing | ConfigValError(_): "";
		};
		if (raw != "") {
			final parsed = parseCustomStatusConfig(raw);
			if (parsed != null)
				return [for (status in backfilledStatuses(parsed)) status.name];
		}
		return yamlFallback.copy();
	}

	static function readCustomTypeNamesInTx(tx:UnitOfWorkTx, yamlFallback:Array<String>):Array<String> {
		final queried = tx.queryNative("SELECT name FROM custom_types ORDER BY name");
		if (queried.error == null) {
			final rows = queried.rows;
			final names = new Array<String>();
			while (rows.next()) {
				final name = new NullString();
				if (rows.scanNative(name) == null && name.valid && name.string != "")
					names.push(name.string);
			}
			rows.closeNative();
			if (names.length > 0)
				return names;
		}
		final raw = switch readConfigValueInTx(tx, "types.custom") {
			case ConfigValFound(v): v;
			case ConfigValMissing | ConfigValError(_): "";
		};
		if (raw != "")
			return backfilledTypeNames(parseTypesConfigValue(raw));
		return yamlFallback.copy();
	}

	static function readInfraTypesInTx(tx:UnitOfWorkTx, yamlFallback:Array<String>):Map<String, Bool> {
		var list:Array<String> = [];
		final raw = switch readConfigValueInTx(tx, "types.infra") {
			case ConfigValFound(v): v;
			case ConfigValMissing | ConfigValError(_): "";
		};
		if (raw != "") {
			for (part in raw.split(",")) {
				final trimmed = goTrimSpace(part);
				if (trimmed != "")
					list.push(trimmed);
			}
		}
		if (list.length == 0 && yamlFallback.length > 0)
			list = yamlFallback.copy();
		if (list.length == 0)
			list = CreateRules.defaultInfraTypes();
		final result = new Map<String, Bool>();
		for (item in list)
			result.set(item, true);
		return result;
	}

	static function readConfigValueInTx(tx:UnitOfWorkTx, key:String):ConfigValLookup {
		final queried = tx.queryNative("SELECT value FROM config WHERE `key` = ?", key);
		if (queried.error != null)
			return ConfigValError(queried.error.text());
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return ConfigValError(rowErr.text());
			if (closeErr != null)
				return ConfigValError(closeErr.text());
			return ConfigValMissing;
		}
		final value = new NullString();
		final scanErr = rows.scanNative(value);
		final closeErr = rows.closeNative();
		if (scanErr != null)
			return ConfigValError(scanErr.text());
		if (closeErr != null)
			return ConfigValError(closeErr.text());
		return ConfigValFound(value.valid ? value.string : "");
	}

	static function getNextChildIdInTx(tx:UnitOfWorkTx, parentId:String):ChildIdLookup {
		final parentIsWisp = isActiveWispInTx(tx, parentId);
		final counterTable = parentIsWisp ? "wisp_child_counters" : "child_counters";
		final issueTable = parentIsWisp ? "wisps" : "issues";

		var lastChild = 0;
		final counterQuery = tx.queryNative('SELECT last_child FROM $counterTable WHERE parent_id = ?', parentId);
		if (counterQuery.error != null)
			return ChildIdFailed(StorageError, 'get next child ID: read counter: ${counterQuery.error.text()}');
		final counterRows = counterQuery.rows;
		if (counterRows.next()) {
			final cell = new NullInt64();
			final scanErr = counterRows.scanNative(cell);
			if (scanErr != null) {
				counterRows.closeNative();
				return ChildIdFailed(StorageError, 'get next child ID: read counter: ${scanErr.text()}');
			}
			if (cell.valid)
				lastChild = parseNativeInt64ToInt(cell.value);
		}
		final counterRowErr = counterRows.errNative();
		final counterCloseErr = counterRows.closeNative();
		if (counterRowErr != null)
			return ChildIdFailed(StorageError, 'get next child ID: read counter: ${counterRowErr.text()}');
		if (counterCloseErr != null)
			return ChildIdFailed(StorageError, 'get next child ID: read counter: ${counterCloseErr.text()}');

		final childrenQuery = tx.queryNative('SELECT id FROM $issueTable WHERE id LIKE CONCAT(?, \'.%\') AND id NOT LIKE CONCAT(?, \'.%.%\')', parentId,
			parentId);
		if (childrenQuery.error != null)
			return ChildIdFailed(StorageError, 'get next child ID: query existing children: ${childrenQuery.error.text()}');
		final childRows = childrenQuery.rows;
		while (childRows.next()) {
			final idCell = new NullString();
			final scanErr = childRows.scanNative(idCell);
			if (scanErr != null) {
				childRows.closeNative();
				return ChildIdFailed(StorageError, 'get next child ID: scan child row: ${scanErr.text()}');
			}
			if (idCell.valid) {
				final parsed = CreateRules.parseHierarchicalChildNumber(idCell.string);
				if (parsed != null && parsed.childNum > lastChild)
					lastChild = parsed.childNum;
			}
		}
		final childRowErr = childRows.errNative();
		final childCloseErr = childRows.closeNative();
		if (childRowErr != null)
			return ChildIdFailed(StorageError, 'get next child ID: iterate children: ${childRowErr.text()}');
		if (childCloseErr != null)
			return ChildIdFailed(StorageError, 'get next child ID: iterate children: ${childCloseErr.text()}');

		final nextChild = lastChild + 1;
		final updated = tx.execNative('INSERT INTO $counterTable (parent_id, last_child) VALUES (?, ?) ON DUPLICATE KEY UPDATE last_child = ?', parentId,
			nextChild, nextChild);
		if (updated.error != null)
			return ChildIdFailed(StorageError, 'get next child ID: update counter: ${updated.error.text()}');
		return ChildIdAllocated('$parentId.$nextChild', parentIsWisp);
	}

	static function generateIssueIdInTable(tx:UnitOfWorkTx, table:String, prefix:String, issue:CreateIssueInput, actor:String, now:Time,
			batchSeen:Null<Map<String, Bool>>):IdGenLookup {
		// Counter mode applies only to durable `issues` table (`helpers.go:179`).
		if (table == "issues") {
			switch readConfigValueInTx(tx, "issue_id_mode") {
				case ConfigValFound(mode) if (mode == "counter"):
					return nextCounterIdInTx(tx, prefix);
				case ConfigValError(msg):
					return IdGenFailed(StorageError, 'failed to check counter mode: $msg');
				case _:
			}
		}

		final count = switch queryCountInTx(tx, 'SELECT COUNT(*) FROM $table') {
			case CountFound(n): n;
			case CountFailed(msg):
				return IdGenFailed(StorageError, 'failed to count issues: $msg');
		};
		final minLen = readPositiveIntConfigInTx(tx, "min_hash_length", CreateRules.DEFAULT_MIN_HASH_LENGTH);
		final maxLen = readPositiveIntConfigInTx(tx, "max_hash_length", CreateRules.DEFAULT_MAX_HASH_LENGTH);
		final maxProb = readPositiveFloatConfigInTx(tx, "max_collision_prob", CreateRules.DEFAULT_MAX_COLLISION_PROB);
		final clampedMin = minLen < 3 ? 3 : minLen;
		final clampedMax = maxLen < clampedMin ? clampedMin : (maxLen > 8 ? 8 : maxLen);
		final baseLength = CreateRules.computeAdaptiveLength(count, clampedMin, clampedMax, maxProb);

		final unixSecs = Int64.parseString(NativeIntegers.fromInt64(now.unix()).wireValue());
		final timestampNanos = Int64.add(Int64.mul(unixSecs, Int64.ofInt(ONE_SECOND_NANOS)), Int64.ofInt(now.nanosecond()));

		for (length in baseLength...(clampedMax + 1)) {
			for (nonce in 0...10) {
				final candidate = CreateRules.generateHashId(prefix, issue.title, issue.description, actor, timestampNanos, length, nonce);
				if (batchSeen != null && batchSeen.exists(candidate))
					continue;
				switch queryCountInTx(tx, 'SELECT COUNT(*) FROM $table WHERE id = ?', candidate) {
					case CountFound(0):
						return IdGenerated(candidate);
					case CountFound(_):
						continue;
					case CountFailed(msg):
						return IdGenFailed(StorageError, 'failed to check ID collision: $msg');
				}
			}
		}
		return IdGenFailed(StorageError, 'failed to generate unique ID after trying lengths $baseLength to $clampedMax');
	}

	static function nextCounterIdInTx(tx:UnitOfWorkTx, prefix:String):IdGenLookup {
		var current = 0;
		var exists = false;
		final queried = tx.queryNative("SELECT last_id FROM issue_counter WHERE prefix = ?", prefix);
		if (queried.error != null)
			return IdGenFailed(StorageError, 'failed to read issue counter: ${queried.error.text()}');
		final rows = queried.rows;
		if (rows.next()) {
			exists = true;
			final cell = new NullInt64();
			final scanErr = rows.scanNative(cell);
			if (scanErr != null) {
				rows.closeNative();
				return IdGenFailed(StorageError, 'failed to read issue counter: ${scanErr.text()}');
			}
			if (cell.valid)
				current = parseNativeInt64ToInt(cell.value);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return IdGenFailed(StorageError, 'failed to read issue counter: ${rowErr.text()}');
		if (closeErr != null)
			return IdGenFailed(StorageError, 'failed to read issue counter: ${closeErr.text()}');

		if (!exists) {
			final seedQuery = tx.queryNative("SELECT id FROM issues WHERE id LIKE CONCAT(?, '-%')", prefix);
			if (seedQuery.error != null)
				return IdGenFailed(StorageError, 'failed to seed issue counter: ${seedQuery.error.text()}');
			final seedRows = seedQuery.rows;
			final dashPrefix = prefix + "-";
			while (seedRows.next()) {
				final idCell = new NullString();
				if (seedRows.scanNative(idCell) == null && idCell.valid && StringTools.startsWith(idCell.string, dashPrefix)) {
					final suffix = idCell.string.substr(dashPrefix.length);
					final dotIdx = suffix.indexOf(".");
					final topPart = dotIdx >= 0 ? suffix.substr(0, dotIdx) : suffix;
					if (isAsciiDigits(topPart)) {
						final n = Std.parseInt(topPart);
						if (n != null && n > current)
							current = n;
					}
				}
			}
			seedRows.closeNative();
		}

		final nextId = current + 1;
		final updated = tx.execNative("INSERT INTO issue_counter (prefix, last_id) VALUES (?, ?) ON DUPLICATE KEY UPDATE last_id = ?", prefix, nextId, nextId);
		if (updated.error != null)
			return IdGenFailed(StorageError, 'failed to update issue counter: ${updated.error.text()}');
		tx.markDirty("issue_counter");
		return IdGenerated('$prefix-$nextId');
	}

	static function ensureIssueIdAvailableInTx(tx:UnitOfWorkTx, id:String, now:Time):Null<{kind:UnitOfWorkFailureKind, message:String}> {
		final key = CreateRules.issueCreateCoordinationKey(id);
		lockSequence++;
		final token = '${NativeIntegers.fromInt64(now.unix()).wireValue()}${now.nanosecond()}$lockSequence';
		final coordRes = tx.execNative("REPLACE INTO local_metadata (`key`, value) VALUES (?, ?)", key, token);
		if (coordRes.error != null)
			return {kind: StorageError, message: 'coordinate issue create: ${coordRes.error.text()}'};

		for (table in ["issues", "wisps"]) {
			final queried = tx.queryNative('SELECT COUNT(*) FROM $table WHERE id = ?', id);
			if (queried.error != null) {
				if (table == "wisps" && isTableNotExist(queried.error))
					continue;
				return {kind: StorageError, message: 'check $table for issue "$id": ${queried.error.text()}'};
			}
			final rows = queried.rows;
			var count = 0;
			if (rows.next()) {
				final cell = new NullInt64();
				final scanErr = rows.scanNative(cell);
				if (scanErr != null) {
					rows.closeNative();
					return {kind: StorageError, message: 'check $table for issue "$id": ${scanErr.text()}'};
				}
				if (cell.valid)
					count = parseNativeInt64ToInt(cell.value);
			}
			final rowErr = rows.errNative();
			final closeErr = rows.closeNative();
			if (rowErr != null)
				return {kind: StorageError, message: 'check $table for issue "$id": ${rowErr.text()}'};
			if (closeErr != null)
				return {kind: StorageError, message: 'check $table for issue "$id": ${closeErr.text()}'};
			if (count > 0)
				return {kind: ValidationFailed, message: '$ALREADY_EXISTS_PREFIX$id'};
		}
		return null;
	}

	static function insertIssueRowInTx(tx:UnitOfWorkTx, table:String, issue:CreateIssueInput, status:String, contentHash:String, createdAtText:String,
			closedAtText:Null<String>, now:Time):Null<{
			kind:UnitOfWorkFailureKind,
			message:String
		}> {
		final assigneeParam:Null<String> = issue.assignee != "" ? issue.assignee : null;
		final estimatedParam:Null<Int> = switch issue.estimatedMinutes {
			case IntAbsent: null;
			case IntPresent(v): v;
		};
		final metadataParam = (issue.metadata != null && issue.metadata != "") ? issue.metadata : "{}";
		final normalizedStorageClass = StorageClass.ofStored(issue.storageClass).normalize().toString();
		final storageClassParam:Null<String> = normalizedStorageClass != "" ? normalizedStorageClass : null;
		final rowLock:go.NativeInt64 = now.unix();

		final sql = 'INSERT INTO $table ('
			+ 'id, content_hash, title, description, design, acceptance_criteria, notes, '
			+ 'status, priority, issue_type, assignee, estimated_minutes, '
			+ 'created_at, created_by, owner, updated_at, started_at, closed_at, external_ref, spec_id, '
			+ 'compaction_level, compacted_at, compacted_at_commit, original_size, '
			+ 'sender, ephemeral, no_history, wisp_type, pinned, is_template, '
			+ 'mol_type, work_type, source_system, source_repo, close_reason, closed_by_session, '
			+ 'event_kind, actor, target, payload, '
			+ 'await_type, await_id, timeout_ns, waiters, '
			+ 'due_at, defer_until, metadata, '
			+ 'row_lock, storage_class'
			+ ') VALUES ('
			+ '?, ?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, ?, ?, '
			+ '?, ?, ?, ?, '
			+ '?, ?, ?, ?, '
			+ '?, ?, ?, '
			+ '?, ?'
			+ ')';

		final res = tx.execNative(sql, issue.id, contentHash, issue.title, issue.description, issue.design, issue.acceptanceCriteria, issue.notes, status,
			issue.priority, issue.issueType, assigneeParam, estimatedParam, createdAtText, issue.createdBy, issue.owner, createdAtText, null, closedAtText,
			issue.externalRef, issue.specId, 0, null, null, null, "", issue.ephemeral ? 1 : 0, issue.noHistory ? 1 : 0, issue.wispType, 0, 0, issue.molType,
			"", issue.sourceSystem, issue.sourceRepo, "", "", issue.eventKind, issue.actor, issue.target, issue.payload, "", "", 0, "", issue.dueAt,
			issue.deferUntil, metadataParam, rowLock, storageClassParam);

		if (res.error != null) {
			final msg = res.error.text();
			final lower = msg.toLowerCase();
			if (lower.indexOf("duplicate primary key") >= 0 || lower.indexOf("duplicate entry") >= 0 || lower.indexOf("unique key") >= 0)
				return {kind: ValidationFailed, message: '$ALREADY_EXISTS_PREFIX${issue.id}'};
			return {kind: StorageError, message: 'insert issue into $table: $msg'};
		}
		return null;
		}

	static function insertCreateEventInTx(tx:UnitOfWorkTx, eventTable:String, isWisp:Bool, issueId:String, eventType:String, actor:String,
			oldValue:Null<String>, newValue:Null<String>, comment:Null<String>, createdAt:String):Null<String> {
		final effectiveOld:Null<String> = (isWisp && oldValue == null) ? "" : oldValue;
		final effectiveNew:Null<String> = (isWisp && newValue == null) ? "" : newValue;
		final effectiveComment:Null<String> = (isWisp && comment == null) ? "" : comment;

		final digest = DerivedRowId.digest([
			issueId,
			eventType,
			actor,
			effectiveOld,
			effectiveNew,
			effectiveComment,
			createdAt
		]);
		final scanQuery = 'SELECT id FROM $eventTable WHERE issue_id = ? AND event_type = ? AND actor = ? AND old_value <=> ? AND new_value <=> ? AND comment <=> ? AND created_at = ?';
		final queried = tx.queryNative(scanQuery, issueId, eventType, actor, effectiveOld, effectiveNew, effectiveComment, createdAt);
		if (queried.error != null)
			return 'scan same-content events in $eventTable: ${queried.error.text()}';
		final taken = new Map<String, Bool>();
		final rows = queried.rows;
		while (rows.next()) {
			final idCell = new NullString();
			final scanErr = rows.scanNative(idCell);
			if (scanErr != null) {
				rows.closeNative();
				return 'scan same-content events in $eventTable: ${scanErr.text()}';
			}
			if (idCell.valid)
				taken.set(idCell.string, true);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return 'scan same-content events in $eventTable: ${rowErr.text()}';
		if (closeErr != null)
			return 'scan same-content events in $eventTable: ${closeErr.text()}';

		final id = DerivedRowId.firstFree(eventTable, digest, taken);
		final inserted = tx.execNative('INSERT INTO $eventTable (id, issue_id, event_type, actor, old_value, new_value, comment, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
			id,
			issueId, eventType, actor, effectiveOld, effectiveNew, effectiveComment, createdAt);
		if (inserted.error != null)
			return 'record event in $eventTable: ${inserted.error.text()}';
		return null;
	}

	static function persistLabelsInTx(tx:UnitOfWorkTx, labelTable:String, eventTable:String, isWisp:Bool, issueId:String, labels:Array<String>, actor:String,
			createdAt:String):LabelsPersistOutcome {
		if (labels.length == 0)
			return LabelsPersisted(false);
		final seen = new Map<String, Bool>();
		var anyAdded = false;
		for (label in labels) {
			if (label == "" || seen.exists(label))
				continue;
			seen.set(label, true);
			final lenErr = CreateRules.checkFieldLen("label", label);
			if (lenErr != null)
				return LabelsPersistFailed(ValidationFailed, lenErr);
			final res = tx.execNative('INSERT IGNORE INTO $labelTable (issue_id, label) VALUES (?, ?)', issueId, label);
			if (res.error != null)
				return LabelsPersistFailed(StorageError, 'failed to insert label "$label" for $issueId: ${res.error.text()}');
			final affected = res.result.rowsAffected();
			if (affected.error != null)
				return LabelsPersistFailed(StorageError, 'failed to check label insert result for "$label" on $issueId: ${affected.error.text()}');
			if (parseNativeInt64ToInt(affected.value) == 0)
				continue;
			anyAdded = true;
			final evErr = insertCreateEventInTx(tx, eventTable, isWisp, issueId, EVENT_LABEL_ADDED, actor, null, null, 'Added label: $label', createdAt);
			if (evErr != null)
				return LabelsPersistFailed(StorageError, 'failed to record label event "$label" for $issueId: $evErr');
		}
		return LabelsPersisted(anyAdded);
	}

	static function reconcileChildCountersInTx(tx:UnitOfWorkTx, candidates:Array<{id:String, isWisp:Bool}>):CountersOutcome {
		final maxByParent = new Map<String, Int>();
		final knownWisp = new Map<String, Bool>();
		for (c in candidates)
			if (c.isWisp)
				knownWisp.set(c.id, true);

		for (c in candidates) {
			final parsed = CreateRules.parseHierarchicalChildNumber(c.id);
			if (parsed == null || parsed.childNum <= 0)
				continue;
			final prev = maxByParent.exists(parsed.parentId) ? maxByParent.get(parsed.parentId) : 0;
			if (parsed.childNum > prev)
				maxByParent.set(parsed.parentId, parsed.childNum);
		}

		final parentIds = [for (p in maxByParent.keys()) p];
		parentIds.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		var changedDurable = false;

		for (parentId in parentIds) {
			final maxChild = maxByParent.get(parentId);
			final isWisp = knownWisp.exists(parentId) ? true : isActiveWispInTx(tx, parentId);
			final counterTable = isWisp ? "wisp_child_counters" : "child_counters";
			final parentTable = isWisp ? "wisps" : "issues";

			final existsQuery = tx.queryNative('SELECT 1 FROM $parentTable WHERE id = ?', parentId);
			if (existsQuery.error != null)
				return CountersFailed('failed to check child counter parent $parentId: ${existsQuery.error.text()}');
			final existsRows = existsQuery.rows;
			final parentExists = existsRows.next();
			final existsRowErr = existsRows.errNative();
			final existsCloseErr = existsRows.closeNative();
			if (existsRowErr != null)
				return CountersFailed('failed to check child counter parent $parentId: ${existsRowErr.text()}');
			if (existsCloseErr != null)
				return CountersFailed('failed to check child counter parent $parentId: ${existsCloseErr.text()}');
			if (!parentExists)
				continue;

			var current = 0;
			final curQuery = tx.queryNative('SELECT last_child FROM $counterTable WHERE parent_id = ?', parentId);
			if (curQuery.error != null)
				return CountersFailed('failed to read child counter for $parentId: ${curQuery.error.text()}');
			final curRows = curQuery.rows;
			if (curRows.next()) {
				final cell = new NullInt64();
				final scanErr = curRows.scanNative(cell);
				if (scanErr != null) {
					curRows.closeNative();
					return CountersFailed('failed to read child counter for $parentId: ${scanErr.text()}');
				}
				if (cell.valid)
					current = parseNativeInt64ToInt(cell.value);
			}
			final curRowErr = curRows.errNative();
			final curCloseErr = curRows.closeNative();
			if (curRowErr != null)
				return CountersFailed('failed to read child counter for $parentId: ${curRowErr.text()}');
			if (curCloseErr != null)
				return CountersFailed('failed to read child counter for $parentId: ${curCloseErr.text()}');

			if (current >= maxChild)
				continue;

			final upserted = tx.execNative('INSERT INTO $counterTable (parent_id, last_child) VALUES (?, ?) ON DUPLICATE KEY UPDATE last_child = GREATEST($counterTable.last_child, ?)',
				parentId, maxChild, maxChild);
			if (upserted.error != null)
				return CountersFailed('failed to reconcile child counter for $parentId: ${upserted.error.text()}');
			if (!isWisp)
				changedDurable = true;
		}
		return CountersReconciled(changedDurable);
	}

	static function hydrateCreatedIssueInTx(tx:UnitOfWorkTx, issueTable:String, labelTable:String, issueId:String):HydrateOutcome {
		final query = issueTable == "wisps" ? SqlIssueRow.SQL_READ_WISP : SqlIssueRow.SQL_READ_ISSUE;
		final queried = tx.queryNative(query, issueId);
		if (queried.error != null)
			return HydrateFailed('hydrate created issue $issueId: ${queried.error.text()}');
		final rows = queried.rows;
		if (!rows.next()) {
			final rowErr = rows.errNative();
			rows.closeNative();
			return HydrateFailed(rowErr != null ? 'hydrate created issue $issueId: ${rowErr.text()}' : 'hydrate created issue $issueId: not found');
		}
		final fields:SqlIssueFields = switch SqlIssueRow.scanSqlIssueFieldsNative(rows, issueId) {
			case SqlIssueScanned(scanned): scanned;
			case SqlIssueScanFailure(err):
				rows.closeNative();
				return HydrateFailed('hydrate created issue $issueId: ${err.text()}');
			case SqlIssueDecodeFailure(msg):
				rows.closeNative();
				return HydrateFailed('hydrate created issue $issueId: $msg');
		};
		final closeErr = rows.closeNative();
		if (closeErr != null)
			return HydrateFailed('hydrate created issue $issueId: ${closeErr.text()}');

		final labels = switch readLabelsFromTableInTx(tx, labelTable, issueId) {
			case LabelsFound(list): list;
			case LabelsError(msg):
				return HydrateFailed('hydrate labels for $issueId: $msg');
		};

		return HydratedIssue(staleIssueFromSqlFields(fields, labels));
	}

	static function staleIssueFromSqlFields(fields:SqlIssueFields, labels:Array<String>):StaleIssue {
		return {
			id: fields.id,
			title: fields.title,
			description: fields.description,
			design: fields.design,
			acceptanceCriteria: fields.acceptanceCriteria,
			notes: fields.notes,
			specId: fields.specId,
			status: fields.status,
			priority: fields.priority,
			issueType: fields.issueType,
			assignee: fields.assignee,
			owner: fields.owner,
			estimatedMinutes: fields.estimatedMinutes,
			createdAt: fields.createdAt,
			createdBy: fields.createdBy,
			updatedAt: fields.updatedAt,
			startedAt: fields.startedAt,
			closedAt: fields.closedAt,
			closeReason: fields.closeReason,
			closedBySession: fields.closedBySession,
			dueAt: fields.dueAt,
			deferUntil: fields.deferUntil,
			externalRef: fields.externalRef,
			sourceSystem: fields.sourceSystem,
			metadata: fields.metadata,
			wispType: fields.wispType,
			moleculeType: fields.moleculeType,
			labels: labels,
			longFields: {
				contentHash: fields.contentHash,
				isBlocked: fields.isBlocked,
				leaseExpiresAt: fields.leaseExpiresAt,
				heartbeatAt: fields.heartbeatAt,
				leaseGrantedNode: fields.leaseGrantedNode,
				rowVersion: fields.revision,
				compactionLevel: fields.compactionLevel,
				compactedAt: fields.compactedAt,
				compactedAtCommit: fields.compactedAtCommit,
				originalSize: fields.originalSize,
				sourceRepo: fields.sourceRepo,
				sender: fields.sender,
				ephemeral: fields.ephemeral,
				noHistory: fields.noHistory,
				storageClass: fields.storageClass,
				pinned: fields.pinned,
				template: fields.template,
				bondedFrom: [],
				awaitType: fields.awaitType,
				awaitId: fields.awaitId,
				timeout: fields.timeout,
				timeoutNanos: fields.timeoutNanos,
				waiters: fields.waiters,
				sourceFormula: "",
				sourceLocation: "",
				workType: fields.workType,
				eventKind: fields.eventKind,
				actor: fields.actor,
				target: fields.target,
				payload: fields.payload,
				isLitePartial: false
			}
		};
	}

	static function readIssueLabelsInTx(tx:UnitOfWorkTx, issueId:String):LabelsLookup {
		final labelTable = isActiveWispInTx(tx, issueId) ? "wisp_labels" : "labels";
		return readLabelsFromTableInTx(tx, labelTable, issueId);
	}

	static function readLabelsFromTableInTx(tx:UnitOfWorkTx, labelTable:String, issueId:String):LabelsLookup {
		final queried = tx.queryNative('SELECT label FROM $labelTable WHERE issue_id = ? ORDER BY label', issueId);
		if (queried.error != null)
			return LabelsError('read labels from $labelTable for $issueId: ${queried.error.text()}');
		final rows = queried.rows;
		final result = new Array<String>();
		while (rows.next()) {
			final cell = new NullString();
			final scanErr = rows.scanNative(cell);
			if (scanErr != null) {
				rows.closeNative();
				return LabelsError('read labels from $labelTable for $issueId: ${scanErr.text()}');
			}
			if (cell.valid)
				result.push(cell.string);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return LabelsError('read labels from $labelTable for $issueId: ${rowErr.text()}');
		if (closeErr != null)
			return LabelsError('read labels from $labelTable for $issueId: ${closeErr.text()}');
		return LabelsFound(result);
	}

	static function isActiveWispInTx(tx:UnitOfWorkTx, id:String):Bool {
		final queried = tx.queryNative("SELECT 1 FROM wisps WHERE id = ? LIMIT 1", id);
		if (queried.error != null)
			return false;
		final rows = queried.rows;
		final exists = rows.next();
		rows.closeNative();
		return exists;
	}

	static function queryCountInTx(tx:UnitOfWorkTx, query:String, ?arg:String):CountLookup {
		final queried = arg != null ? tx.queryNative(query, arg) : tx.queryNative(query);
		if (queried.error != null)
			return CountFailed(queried.error.text());
		final rows = queried.rows;
		var count = 0;
		if (rows.next()) {
			final cell = new NullInt64();
			final scanErr = rows.scanNative(cell);
			if (scanErr != null) {
				rows.closeNative();
				return CountFailed(scanErr.text());
			}
			if (cell.valid)
				count = parseNativeInt64ToInt(cell.value);
		}
		final rowErr = rows.errNative();
		final closeErr = rows.closeNative();
		if (rowErr != null)
			return CountFailed(rowErr.text());
		if (closeErr != null)
			return CountFailed(closeErr.text());
		return CountFound(count);
	}

	static function readPositiveIntConfigInTx(tx:UnitOfWorkTx, key:String, fallback:Int):Int {
		return switch readConfigValueInTx(tx, key) {
			case ConfigValFound(v) if (v != ""):
				final parsed = Std.parseInt(goTrimSpace(v));
				(parsed != null && parsed > 0) ? parsed : fallback;
			case _:
				fallback;
		};
	}

	static function readPositiveFloatConfigInTx(tx:UnitOfWorkTx, key:String, fallback:Float):Float {
		return switch readConfigValueInTx(tx, key) {
			case ConfigValFound(v) if (v != ""):
				final parsed = Std.parseFloat(goTrimSpace(v));
				(!Math.isNaN(parsed) && parsed > 0.0 && parsed < 1.0) ? parsed : fallback;
			case _:
				fallback;
		};
	}

	static function parseNativeInt64ToInt(value:go.NativeInt64):Int {
		final parsed = Std.parseInt(NativeIntegers.fromInt64(value).wireValue());
		return parsed != null ? parsed : 0;
	}

	static function isAsciiDigits(value:String):Bool {
		if (value == "")
			return false;
		for (i in 0...value.length) {
			final code = value.charCodeAt(i);
			if (code < "0".code || code > "9".code)
				return false;
		}
		return true;
	}
}

private enum BatchConfigLookup {
	ConfigLoaded(config:CreateBatchConfig);
	ConfigFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum ConfigValLookup {
	ConfigValFound(value:String);
	ConfigValMissing;
	ConfigValError(message:String);
}

private enum ChildIdLookup {
	ChildIdAllocated(childId:String, parentIsWisp:Bool);
	ChildIdFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum IdGenLookup {
	IdGenerated(id:String);
	IdGenFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum LabelsLookup {
	LabelsFound(labels:Array<String>);
	LabelsError(message:String);
}

private enum LabelsPersistOutcome {
	LabelsPersisted(anyAdded:Bool);
	LabelsPersistFailed(kind:UnitOfWorkFailureKind, message:String);
}

private enum CountersOutcome {
	CountersReconciled(changedDurable:Bool);
	CountersFailed(message:String);
}

private enum HydrateOutcome {
	HydratedIssue(issue:StaleIssue);
	HydrateFailed(message:String);
}

private enum CountLookup {
	CountFound(count:Int);
	CountFailed(message:String);
}
