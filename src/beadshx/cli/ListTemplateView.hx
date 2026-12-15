package beadshx.cli;

import beadshx.cli.ListFormatView.visibleEdges;
import beadshx.nativeextern.bytes.Buffer;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.encoding.json.JsonPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.template.TemplatePkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.IssueBondReference;
import beadshx.store.IssueListDependency;
import beadshx.store.IssueListItem;
import beadshx.store.IssueLongFields;
import beadshx.store.JsonInteger;
import go.NativeAny;
import go.NativeAnyMap;
import go.NativeInt64;
import go.NativeSlice;
import go.NativeStringSlice;

/** The text that a `list --format` template printed, and the error that stopped it, if any. */
typedef ListTemplateText = {
	final text:String;
	final error:Null<String>;
}

/** The native Go time, duration, and 64-bit integer values that one edge's template data holds. */
private typedef EdgeNativeValues = {
	final issueCreatedAt:Time;
	final issueUpdatedAt:Time;
	final dependencyCreatedAt:Time;
	final timeout:Duration;
	final rowVersion:NativeInt64;
	final issueDependencyCreatedAts:Array<Time>;
}

/**
	A Go template of `list --format`, rendered from the page as upstream's
	outputFormattedList does (cmd/bd/list_output.go:116-155).

	Why: upstream parses the template, then executes it once for each visible edge
	and prints each result with a newline as soon as it renders. A template that
	fails on a later edge leaves the lines before it, and `list` prints the --limit
	hint after the lines (cmd/bd/list.go:333-339).
	What: the printed text, and `invalid format template: <error>` or
	`template execution error: <error>` when Go's text/template stops.
	How: Go's text/template runs on a native `map[string]any` with upstream's five
	keys (`IssueID`, `DependsOnID`, `Type`, `Issue`, `Dependency`). Real Go
	`time.Time`, `time.Duration`, `json.RawMessage`, and `int64` values are stored
	so time methods, formatting, slices, and comparisons match upstream (`beadshx-m08.59`).
**/
@:goNative
function renderListTemplate(items:Array<IssueListItem>, source:String):ListTemplateText {
	final parsed = TemplatePkg.create("format").parse(source);
	if (parsed.value2 != null)
		return {text: "", error: 'invalid format template: ${parsed.value2.text()}'};
	final template = parsed.value1;
	final text = new StringBuf();
	for (edge in visibleEdges(items)) {
		final nativeValues = edgeNativeValues(edge.issue, edge.dependency);
		if (nativeValues == null)
			return {text: text.toString(), error: "native store returned an invalid issue time"};
		final rendered = new Buffer();
		final error = template.execute(rendered, ListTemplateData.root(edge.issue, edge.dependency, nativeValues));
		if (error != null)
			return {text: text.toString(), error: 'template execution error: ${error.text()}'};
		text.add(rendered.stringValue());
		text.add("\n");
	}
	return {text: text.toString(), error: null};
}

/**
	The native Go data of one edge. Its functions take and return go.NativeAny values, so they
	stay inside this class: a module-level function's signature would reach every caller of the
	module's functions.
**/
@:goNative
private final class ListTemplateData {
	/** Upstream's data root: IssueID, DependsOnID, Type, Issue and Dependency. */
	public static function root(issue:IssueListItem, dependency:IssueListDependency, nativeValues:EdgeNativeValues):NativeAnyMap {
		final data = new NativeAnyMap();
		data.set("IssueID", NativeAny.ofString(issue.id));
		data.set("DependsOnID", NativeAny.ofString(dependency.dependsOnId));
		data.set("Type", NativeAny.ofString(dependency.dependencyType));
		data.set("Issue", NativeAny.ofMap(issueMap(issue, nativeValues)));
		data.set("Dependency", NativeAny.ofMap(dependencyMap(dependency, nativeValues.dependencyCreatedAt)));
		return data;
	}

	/** All hydrated fields and zero-arg helper methods of upstream's `*types.Issue`. */
	static function issueMap(issue:IssueListItem, nativeValues:EdgeNativeValues):NativeAnyMap {
		final long = issue.longFields;
		final issueData = new NativeAnyMap();
		issueData.set("ID", NativeAny.ofString(issue.id));
		issueData.set("ContentHash", NativeAny.ofString(long.contentHash));
		issueData.set("Title", NativeAny.ofString(issue.title));
		issueData.set("Description", NativeAny.ofString(issue.description));
		issueData.set("Design", NativeAny.ofString(issue.design));
		issueData.set("AcceptanceCriteria", NativeAny.ofString(issue.acceptanceCriteria));
		issueData.set("Notes", NativeAny.ofString(issue.notes));
		issueData.set("SpecID", NativeAny.ofString(issue.specId));
		issueData.set("Status", NativeAny.ofString(issue.status));
		issueData.set("Priority", NativeAny.ofInt(goInt(issue.priority)));
		issueData.set("IssueType", NativeAny.ofString(issue.issueType));
		issueData.set("IsBlocked", NativeAny.ofBool(long.isBlocked));
		issueData.set("Assignee", NativeAny.ofString(issue.assignee));
		issueData.set("Owner", NativeAny.ofString(issue.owner));
		issueData.set("EstimatedMinutes", optionalInt(issue.estimatedMinutes));
		issueData.set("CreatedAt", NativeAny.ofValue(nativeValues.issueCreatedAt));
		issueData.set("CreatedBy", NativeAny.ofString(issue.createdBy));
		issueData.set("UpdatedAt", NativeAny.ofValue(nativeValues.issueUpdatedAt));
		issueData.set("StartedAt", optionalTime(issue.startedAt));
		issueData.set("ClosedAt", optionalTime(issue.closedAt));
		issueData.set("CloseReason", NativeAny.ofString(issue.closeReason));
		issueData.set("ClosedBySession", NativeAny.ofString(issue.closedBySession));
		issueData.set("LeaseExpiresAt", optionalTime(long.leaseExpiresAt));
		issueData.set("HeartbeatAt", optionalTime(long.heartbeatAt));
		issueData.set("LeaseGrantedNode", NativeAny.ofString(long.leaseGrantedNode));
		issueData.set("RowVersion", ofInt64(nativeValues.rowVersion));
		issueData.set("DueAt", optionalTime(issue.dueAt));
		issueData.set("DeferUntil", optionalTime(issue.deferUntil));
		issueData.set("ExternalRef", optionalString(issue.externalRef));
		issueData.set("SourceSystem", NativeAny.ofString(issue.sourceSystem));
		issueData.set("Metadata",
			issue.metadata.isAbsent() ? NativeAny.nil() : NativeAny.ofValue(JsonPkg.rawMessage(BytesPkg.newBufferString(issue.metadata.wireValue()).bytes())));
		issueData.set("CompactionLevel", NativeAny.ofInt(goInt(long.compactionLevel)));
		issueData.set("CompactedAt", optionalTime(long.compactedAt));
		issueData.set("CompactedAtCommit", optionalString(long.compactedAtCommit));
		issueData.set("OriginalSize", NativeAny.ofInt(goInt(long.originalSize)));
		issueData.set("SourceRepo", NativeAny.ofString(long.sourceRepo));
		issueData.set("IDPrefix", NativeAny.ofString(""));
		issueData.set("PrefixOverride", NativeAny.ofString(""));
		issueData.set("Labels", NativeAny.ofStrings(NativeStringSlice.fromArray(issue.labels)));
		issueData.set("Dependencies", NativeAny.ofSlice(NativeSlice.fromArray([
			for (i in 0...issue.dependencies.length)
				NativeAny.ofMap(dependencyMap(issue.dependencies[i], nativeValues.issueDependencyCreatedAts[i]))
		])));
		issueData.set("Comments", NativeAny.ofSlice(NativeSlice.fromArray([])));
		issueData.set("Sender", NativeAny.ofString(long.sender));
		issueData.set("Ephemeral", NativeAny.ofBool(long.ephemeral));
		issueData.set("NoHistory", NativeAny.ofBool(long.noHistory));
		issueData.set("WispType", NativeAny.ofString(issue.wispType));
		issueData.set("StorageClass", NativeAny.ofString(long.storageClass));
		issueData.set("EffectiveStorageClass", NativeAny.ofString(effectiveStorageClass(long)));
		issueData.set("WispPlaneOverride", NativeAny.nil());
		issueData.set("Pinned", NativeAny.ofBool(long.pinned));
		issueData.set("IsTemplate", NativeAny.ofBool(long.template));
		issueData.set("BondedFrom", NativeAny.ofSlice(NativeSlice.fromArray([for (bond in long.bondedFrom) NativeAny.ofMap(bondMap(bond))])));
		issueData.set("AwaitType", NativeAny.ofString(long.awaitType));
		issueData.set("AwaitID", NativeAny.ofString(long.awaitId));
		issueData.set("Timeout", NativeAny.ofValue(nativeValues.timeout));
		issueData.set("Waiters", NativeAny.ofStrings(NativeStringSlice.fromArray(long.waiters)));
		issueData.set("SourceFormula", NativeAny.ofString(long.sourceFormula));
		issueData.set("SourceLocation", NativeAny.ofString(long.sourceLocation));
		issueData.set("MolType", NativeAny.ofString(issue.moleculeType));
		issueData.set("WorkType", NativeAny.ofString(long.workType));
		issueData.set("EventKind", NativeAny.ofString(long.eventKind));
		issueData.set("Actor", NativeAny.ofString(long.actor));
		issueData.set("Target", NativeAny.ofString(long.target));
		issueData.set("Payload", NativeAny.ofString(long.payload));
		issueData.set("IsLitePartial", NativeAny.ofBool(long.isLitePartial));
		issueData.set("IsCompound", NativeAny.ofBool(long.bondedFrom.length > 0));
		return issueData;
	}

	/** All fields of upstream's `*types.Dependency`. */
	static function dependencyMap(dependency:IssueListDependency, createdAt:Time):NativeAnyMap {
		final dependencyData = new NativeAnyMap();
		dependencyData.set("ID", NativeAny.ofString(dependency.id));
		dependencyData.set("IssueID", NativeAny.ofString(dependency.issueId));
		dependencyData.set("DependsOnID", NativeAny.ofString(dependency.dependsOnId));
		dependencyData.set("Type", NativeAny.ofString(dependency.dependencyType));
		dependencyData.set("CreatedAt", NativeAny.ofValue(createdAt));
		dependencyData.set("CreatedBy", NativeAny.ofString(dependency.createdBy));
		dependencyData.set("Metadata", NativeAny.ofString(dependency.metadata));
		dependencyData.set("ThreadID", NativeAny.ofString(dependency.threadId));
		return dependencyData;
	}

	/** All fields of upstream's `types.BondRef`. */
	static function bondMap(bond:IssueBondReference):NativeAnyMap {
		final bondData = new NativeAnyMap();
		bondData.set("SourceID", NativeAny.ofString(bond.sourceId));
		bondData.set("BondType", NativeAny.ofString(bond.bondType));
		bondData.set("BondPoint", NativeAny.ofString(bond.bondPoint));
		return bondData;
	}

	static function optionalInt(value:beadshx.store.OptionalIssueInteger):NativeAny {
		return switch value {
			case IntegerPresent(number): NativeAny.ofInt(goInt(number));
			case IntegerAbsent: NativeAny.nil();
		};
	}

	static function optionalString(value:Null<String>):NativeAny {
		return value != null ? NativeAny.ofString(value) : NativeAny.nil();
	}

	static function optionalTime(instant:String):NativeAny {
		if (instant == "")
			return NativeAny.nil();
		final parsed = TimePkg.parse("2006-01-02T15:04:05.999999999Z07:00", instant);
		if (parsed.value2 != null)
			return NativeAny.nil();
		final value:Time = parsed.value1;
		return NativeAny.ofValue(value);
	}

	/** Stores a Go `int64` directly into `any` without a Haxe carrier. */
	static inline function ofInt64(value:NativeInt64):NativeAny {
		return cast value;
	}

	/** Matches upstream `(*types.Issue).EffectiveStorageClass()` (internal/types/types.go:1051-1059). */
	static function effectiveStorageClass(long:IssueLongFields):String {
		if (long.storageClass != "")
			return long.storageClass;
		return (long.ephemeral || long.noHistory) ? "ephemeral" : "versioned";
	}
}

/** Go's int for a stored integer, which the native read formatted from a Go int. */
@:goNative
private function goInt(value:JsonInteger):Int {
	return StrconvPkg.atoi(value.wireValue()).value1;
}

/** Parses the required times, timeout duration, and row version of one edge as native Go values. */
@:goNative
private function edgeNativeValues(issue:IssueListItem, dependency:IssueListDependency):Null<EdgeNativeValues> {
	final issueCreated = TimePkg.parse("2006-01-02T15:04:05.999999999Z07:00", issue.createdAt);
	final issueUpdated = TimePkg.parse("2006-01-02T15:04:05.999999999Z07:00", issue.updatedAt);
	final depCreated = TimePkg.parse("2006-01-02T15:04:05.999999999Z07:00", dependency.createdAt);
	final parsedTimeout = TimePkg.parseDuration(issue.longFields.timeoutNanos.wireValue() + "ns");
	final parsedRowVersion = StrconvPkg.parseInt(issue.longFields.rowVersion.wireValue(), 10, 64);
	if (issueCreated.value2 != null || issueUpdated.value2 != null || depCreated.value2 != null || parsedTimeout.value2 != null
		|| parsedRowVersion.value2 != null)
		return null;
	final issueDependencyCreatedAts = new Array<Time>();
	for (itemDep in issue.dependencies) {
		final parsedDepCreated = TimePkg.parse("2006-01-02T15:04:05.999999999Z07:00", itemDep.createdAt);
		if (parsedDepCreated.value2 != null)
			return null;
		issueDependencyCreatedAts.push(parsedDepCreated.value1);
	}
	return {
		issueCreatedAt: issueCreated.value1,
		issueUpdatedAt: issueUpdated.value1,
		dependencyCreatedAt: depCreated.value1,
		timeout: parsedTimeout.value1,
		rowVersion: parsedRowVersion.value1,
		issueDependencyCreatedAts: issueDependencyCreatedAts
	};
}
