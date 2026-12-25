package beadshx.store;

import beadshx.relation.DependencyRead;
import beadshx.relation.DependencyRead.DependencyFinishResult;
import beadshx.relation.DependencyRead.DependencyReadPlan;
import beadshx.relation.RelationRead.RelationReadPlan;
import beadshx.relation.RelatedIssue;

/** Installs the Haxe-authored embedded Dolt implementation in CGO builds. */
@:goBuildConstraint("cgo")
@:keep
@:goNative
final class EmbeddedCgoStore implements EmbeddedStorePort {
	static final installed:Bool = EmbeddedStoreAccess.install(new EmbeddedCgoStore());
	static final writerInstalled:Bool = EmbeddedWriteAccess.install(new EmbeddedLabelWriter());

	public function new() {}

	public function openRefusal():Null<String> {
		return null;
	}

	public function checkSchema(beadsDir:String, databaseName:String):Void {
		// The command's own read reports a store that does not open.
		EmbeddedSession.openForCommand(beadsDir, databaseName);
	}

	public function remoteMigrateGate(beadsDir:String, databaseName:String, currentVersion:Int):Null<RemoteMigrateGate.RemoteGateOutcome> {
		return switch EmbeddedSession.openWithoutCheck(beadsDir, databaseName) {
			case EmbeddedSessionOpened(session):
				final outcome = session.remoteGate(currentVersion);
				session.close();
				outcome;
			case EmbeddedSessionUnavailable(_, _, _):
				null;
		};
	}

	public function relatedIssues(beadsDir:String, databaseName:String, plan:RelationReadPlan):Null<StoreResult<Array<RelatedIssue>>> {
		return EmbeddedRelationReader.read(beadsDir, databaseName, plan);
	}

	public function issueComments(beadsDir:String, databaseName:String, issueId:String):Null<StoreResult<Array<IssueComment>>> {
		return EmbeddedCommentReader.read(beadsDir, databaseName, issueId);
	}

	public function issueHistory(beadsDir:String, databaseName:String, issueId:String):Null<StoreResult<Array<IssueHistory.IssueHistoryEntry>>> {
		return EmbeddedHistoryReader.readHistory(beadsDir, databaseName, issueId);
	}

	public function eventsJournal(beadsDir:String, databaseName:String, since:haxe.Int64, limit:haxe.Int64):Null<StoreResult<EventsJournal.EventsJournalRead>> {
		return EmbeddedEventsJournalReader.read(beadsDir, databaseName, since, limit);
	}

	public function issueEvents(beadsDir:String, databaseName:String, issueId:String, limit:Int):Null<StoreResult<Array<IssueHistory.IssueEvent>>> {
		return EmbeddedHistoryReader.readEvents(beadsDir, databaseName, issueId, limit);
	}

	public function blockedIssues(beadsDir:String, databaseName:String, parentId:String):Null<StoreResult<Array<SqlBlockedReader.BlockedIssue>>> {
		return EmbeddedBlockedReader.read(beadsDir, databaseName, parentId);
	}

	public function staleIssues(beadsDir:String, databaseName:String, request:StaleRequest):Null<StoreResult<Array<StaleIssue>>> {
		return EmbeddedStaleReader.read(beadsDir, databaseName, request);
	}

	public function issueList(beadsDir:String, databaseName:String, request:IssueListRequest, limit:Int,
			layers:SqlIssueFilter.IssueListConfigLayers):Null<IssueListResult> {
		return EmbeddedIssueListReader.read(beadsDir, databaseName, request, limit, layers);
	}

	public function issueReady(beadsDir:String, databaseName:String, request:ReadyRequest, query:ReadyQuery):Null<ReadyLoadResult> {
		return EmbeddedReadyReader.read(beadsDir, databaseName, request, query);
	}

	public function openForStoreCalls(beadsDir:String, databaseName:String, count:Int):Void {
		for (_ in 0...count)
			EmbeddedSession.openForStoreCall(beadsDir, databaseName);
	}

	public function beginCommandScope():Void {
		EmbeddedSession.beginCommandScope();
	}

	public function endCommandScope():Void {
		EmbeddedSession.endCommandScope();
	}

	public function closeCached():Void {
		EmbeddedSession.closeCached();
	}

	public function metadataValue(beadsDir:String, databaseName:String, key:String):Null<StoreResult<String>> {
		return EmbeddedCustomConfigReader.readMetadata(beadsDir, databaseName, key);
	}

	public function issueCount(beadsDir:String, databaseName:String, request:CountRequest, group:CountGroup,
			layers:SqlIssueFilter.IssueListConfigLayers):Null<StoreResult<CountResult>> {
		return EmbeddedCountReader.read(beadsDir, databaseName, request, group, layers);
	}

	public function issueSearch(beadsDir:String, databaseName:String, query:String, request:IssueListRequest, layers:SqlIssueFilter.IssueListConfigLayers,
			followUps:IssueSearchResult.SearchFollowUps):Null<IssueSearchResult> {
		return EmbeddedIssueListReader.search(beadsDir, databaseName, query, request, layers, followUps);
	}

	public function queryCandidates(beadsDir:String, databaseName:String):Null<StoreResult<Array<IssueListItem>>> {
		return EmbeddedIssueListReader.queryCandidates(beadsDir, databaseName);
	}

	public function ping(beadsDir:String, databaseName:String):Null<StoreResult<PingOutcome>> {
		return EmbeddedPing.check(beadsDir, databaseName);
	}

	public function validateOpen(beadsDir:String, databaseName:String):Null<StoreResult<Bool>> {
		return EmbeddedSession.openForPreRun(beadsDir, databaseName);
	}

	public function info(beadsDir:String, databaseName:String, includeSchema:Bool):Null<InfoSnapshot> {
		return EmbeddedInfoReader.read(beadsDir, databaseName, includeSchema);
	}

	public function orphanCandidates(beadsDir:String, databaseName:String, request:IssueListRequest, readsStoredPrefix:Bool,
			deadline:beadshx.nativeextern.context.Context):Null<StoreResult<OrphanCandidateScan>> {
		return EmbeddedOrphanReader.read(beadsDir, databaseName, request, readsStoredPrefix, deadline);
	}

	public function status(beadsDir:String, databaseName:String, skipBlocked:Bool, assignee:Null<String>):Null<StatusOutcome> {
		return EmbeddedStatusReader.read(beadsDir, databaseName, skipBlocked, assignee);
	}

	public function dependencyCycles(beadsDir:String, databaseName:String):Null<StoreResult<Array<beadshx.relation.DependencyCycle<RelatedIssue>>>> {
		return EmbeddedCycleReader.read(beadsDir, databaseName);
	}

	public function dependencyTree(beadsDir:String, databaseName:String,
			request:beadshx.relation.DependencyTree.DependencyTreeRequest):Null<StoreResult<Array<beadshx.relation.DependencyTree.TreeNode<RelatedIssue>>>> {
		return EmbeddedTreeReader.read(beadsDir, databaseName, request);
	}

	public function graphCycles(beadsDir:String, databaseName:String):Null<StoreResult<Array<Array<String>>>> {
		return EmbeddedGraphReader.readCycles(beadsDir, databaseName);
	}

	public function graphSubgraph(beadsDir:String, databaseName:String, rootId:String):Null<StoreResult<SqlGraphReader.GraphLoad>> {
		return EmbeddedGraphReader.readSubgraph(beadsDir, databaseName, rootId);
	}

	public function graphIssues(beadsDir:String, databaseName:String, ids:Array<String>):Null<StoreResult<Array<RelatedIssue>>> {
		return EmbeddedGraphReader.readIssues(beadsDir, databaseName, ids);
	}

	public function graphAll(beadsDir:String, databaseName:String, maxRows:Int):Null<StoreResult<SqlGraphReader.AllGraphLoad>> {
		return EmbeddedGraphReader.readAll(beadsDir, databaseName, maxRows);
	}

	public function customTypes(beadsDir:String, databaseName:String):Null<StoreResult<CustomConfig.DatabaseCustomTypes>> {
		return EmbeddedCustomConfigReader.readTypes(beadsDir, databaseName);
	}

	public function customStatuses(beadsDir:String, databaseName:String):Null<StoreResult<CustomConfig.DatabaseCustomStatuses>> {
		return EmbeddedCustomConfigReader.readStatuses(beadsDir, databaseName);
	}

	public function configValue(beadsDir:String, databaseName:String, key:String):Null<StoreResult<String>> {
		return EmbeddedCustomConfigReader.readSetting(beadsDir, databaseName, key);
	}

	public function configSettings(beadsDir:String, databaseName:String):Null<StoreResult<Array<beadshx.config.ConfigKeys.ConfigSetting>>> {
		return EmbeddedCustomConfigReader.readSettings(beadsDir, databaseName);
	}

	public function issueTotal(beadsDir:String, databaseName:String):Null<StoreResult<Int>> {
		return EmbeddedCustomConfigReader.readIssueTotal(beadsDir, databaseName);
	}

	public function taskSnapshot(beadsDir:String, databaseName:String):Null<StoreResult<String>> {
		return EmbeddedTaskSnapshotReader.read(beadsDir, databaseName);
	}

	public function exportSnapshot(beadsDir:String, databaseName:String,
			options:SqlExportReader.ExportReadOptions):Null<StoreResult<SqlExportReader.ExportReadResult>> {
		return EmbeddedExportReader.read(beadsDir, databaseName, options);
	}

	public function dependencyEdges(beadsDir:String, databaseName:String, plan:DependencyReadPlan):Null<DependencyEdgeResult> {
		return switch new EmbeddedDependencyReader(beadsDir, databaseName).read(plan.anchors) {
			case EmbeddedDependencyFailure(message): DependencyEdgeFailure(message);
			case EmbeddedDependencySnapshot(snapshot):
				switch DependencyRead.finish(plan, snapshot) {
					case DependencyFinishInvalid(message): DependencyEdgeFailure(message);
					case DependencyFinishReady(anchors): DependencyEdges(anchors);
				}
		};
	}

	public function issueSummary(beadsDir:String, databaseName:String, id:String):Null<StoreResult<IssueLookup>> {
		return switch new EmbeddedIssueSummaryReader(beadsDir, databaseName).read(id) {
			case EmbeddedIssueSummaryFailure(message): Failure(message);
			case EmbeddedIssueSummaryMissing: Success(IssueMissing);
			case EmbeddedIssueSummaryFound(summary): Success(IssueFound(summary));
		};
	}

	public function issueDetails(beadsDir:String, id:String, request:IssueDetailsRequest):Null<StoreResult<IssueDetailsLookup>> {
		return new EmbeddedIssueDetailsReader(beadsDir).read(id, request);
	}

	public function issueDependents(beadsDir:String, id:String):Null<StoreResult<Array<RelatedIssue>>> {
		return new EmbeddedIssueDetailsReader(beadsDir).readDependents(id);
	}

	public function assignedIssueId(beadsDir:String, databaseName:String, actor:String, status:String):Null<StoreResult<String>> {
		return switch new EmbeddedAssignedIssueReader(beadsDir, databaseName).read(actor, status) {
			case EmbeddedAssignedIssueFailure(message): Failure(message);
			case EmbeddedAssignedIssueMissing: Success("");
			case EmbeddedAssignedIssueFound(id): Success(id);
		};
	}

	public function searchIssueIds(beadsDir:String, databaseName:String, query:String):Null<StoreResult<Array<String>>> {
		return switch new EmbeddedIssueIdSearch(beadsDir, databaseName).read(query) {
			case EmbeddedIssueIdSearchFailure(message): Failure(message);
			case EmbeddedIssueIds(ids): Success(ids);
		};
	}

	public function readyExplainReads(beadsDir:String, databaseName:String, readyIds:Array<String>, blockerIds:Array<String>):Null<ReadyExplainReads> {
		return EmbeddedReadyReader.explainReads(beadsDir, databaseName, readyIds, blockerIds);
	}

	public function gatedReads(beadsDir:String, databaseName:String):Null<GatedMoleculeReads> {
		return new EmbeddedGatedReads(beadsDir, databaseName);
	}

	public function moleculeSubgraph(beadsDir:String, databaseName:String, rootId:String):Null<MoleculeSubgraphLoad> {
		return EmbeddedMoleculeReader.load(beadsDir, databaseName, rootId);
	}

	public function wispIssueIds(beadsDir:String, databaseName:String, query:String):Null<StoreResult<Array<String>>> {
		return switch new EmbeddedIssueIdSearch(beadsDir, databaseName).readWisps(query) {
			case EmbeddedIssueIdSearchFailure(message): Failure(message);
			case EmbeddedIssueIds(ids): Success(ids);
		};
	}

	public function typedIssueIds(beadsDir:String, databaseName:String, issueType:String, status:String):Null<StoreResult<Array<String>>> {
		return EmbeddedIssueListReader.typedIssueIds(beadsDir, databaseName, issueType, status);
	}

	public function searchStatusCheck(beadsDir:String, databaseName:String, status:String,
			layers:SqlIssueFilter.IssueListConfigLayers):Null<StoreResult<Bool>> {
		final refused = EmbeddedIssueListReader.searchStatusRefusal(beadsDir, databaseName, status, layers);
		return refused == null ? Success(true) : Failure(refused);
	}
}
