package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.IssueBondReference;
import beadshx.store.OptionalIssueInteger;
import beadshx.store.StaleIssue;
import beadshx.store.StoreResult;
import haxe.Json;

/** Default close reason for `bd epic close-eligible` (`cmd/bd/epic.go:16`). */
final DEFAULT_CLOSE_ELIGIBLE_REASON = "All children completed";

/** Server and proxied writes for `bd promote` stay refused in this build (ADR 0009). */
final PROMOTE_ROUTE_UNAVAILABLE = "promote is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied reads for `bd epic status` stay refused in this build (ADR 0009). */
final EPIC_STATUS_ROUTE_UNAVAILABLE = "epic status is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied writes for `bd epic close-eligible` stay refused in this build (ADR 0009). */
final EPIC_CLOSE_ELIGIBLE_ROUTE_UNAVAILABLE = "epic close-eligible is not available yet for server-mode or proxied workspaces in this build";

/** Typed projection of upstream `types.EpicStatus` (`internal/types/types.go:2208-2213`). */
typedef EpicStatusItem = {
	final epic:StaleIssue;
	final totalChildren:Int;
	final closedChildren:Int;
	final eligibleForClose:Bool;
}

/**
	Renders the `bd promote --help` page, matching `bd-upstream promote --help`
	byte-for-byte (`cmd/bd/promote.go:43-60`, `:120-123`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function promoteHelp(globalFlags:String):String {
	return [
		"Promote a wisp (ephemeral issue) to a permanent bead.",
		"",
		"This copies the issue from the wisps table (dolt_ignored) to the permanent",
		"issues table (Dolt-versioned), preserving labels, dependencies, events, and",
		"comments. The original ID is preserved so all links keep working.",
		"",
		"A comment is added recording the promotion and optional reason.",
		"",
		"Examples:",
		"  bd promote bd-wisp-abc123",
		"  bd promote bd-wisp-abc123 --reason \"Worth tracking long-term\"",
		"",
		"Usage:",
		"  bd promote <wisp-id> [flags]",
		"",
		"Flags:",
		"  -h, --help            help for promote",
		"  -r, --reason string   Reason for promotion",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd epic --help` group page, matching `bd-upstream epic --help`
	byte-for-byte (`cmd/bd/epic.go:18-22`, `:200-205`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete group help text ready for standard output.
**/
function epicGroupHelp(globalFlags:String):String {
	return [
		"Epic management commands",
		"",
		"Usage:",
		"  bd epic [command]",
		"",
		"Available Commands:",
		"  close-eligible Close epics where all children are complete",
		"  status         Show epic completion status",
		"",
		"Flags:",
		"  -h, --help   help for epic",
		""
	].join("\n") + "\n" + globalFlags + "\nUse \"bd epic [command] --help\" for more information about a command.\n";
}

/**
	Renders the `bd epic status --help` page, matching `bd-upstream epic status --help`
	byte-for-byte (`cmd/bd/epic.go:23-27`, `:202`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function epicStatusHelp(globalFlags:String):String {
	return [
		"Show epic completion status",
		"",
		"Usage:",
		"  bd epic status [flags]",
		"",
		"Flags:",
		"      --eligible-only   Show only epics eligible for closure",
		"  -h, --help            help for status",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd epic close-eligible --help` page, matching
	`bd-upstream epic close-eligible --help` byte-for-byte
	(`cmd/bd/epic.go:107-111`, `:203-204`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function epicCloseEligibleHelp(globalFlags:String):String {
	return [
		"Close epics where all children are complete",
		"",
		"Usage:",
		"  bd epic close-eligible [flags]",
		"",
		"Flags:",
		"      --dry-run         Preview what would be closed without making changes",
		"  -h, --help            help for close-eligible",
		"  -r, --reason string   Close reason applied to every epic closed (default \"All children completed\")",
		"",
		globalFlags
	].join("\n");
}

/**
	Formats the promotion audit comment (`cmd/bd/promote.go:promotionComment`).

	@param reason Optional `--reason` value.
	@return `"Promoted from Level 0"` or `"Promoted from Level 0: <reason>"`.
**/
function promotionComment(reason:String):String {
	return reason != "" ? 'Promoted from Level 0: $reason' : "Promoted from Level 0";
}

/**
	Renders human output for `bd promote <wisp-id>` (`cmd/bd/promote.go:39`).

	@param fullId Resolved permanent issue ID.
	@param styles Active terminal style set.
	@return Confirmation line ending with a newline.
**/
function renderPromoteHuman(fullId:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Promoted $fullId to permanent bead\n';
}

/**
	Resolves the effective close reason for `bd epic close-eligible`, falling
	back to `"All children completed"` when blank (`cmd/bd/epic.go:resolveCloseEligibleReason`).

	@param rawReason Raw `--reason` flag value.
	@return Effective non-blank close reason.
**/
function resolveCloseEligibleReason(rawReason:String):String {
	return goTrimSpace(rawReason) == "" ? DEFAULT_CLOSE_ELIGIBLE_REASON : rawReason;
}

/**
	Filters `epics` to those eligible for closure (`cmd/bd/epic.go:filterEligibleEpics`).

	@param epics All open epics with children.
	@return Subset whose `eligibleForClose` flag is `true`, preserving order.
**/
function filterEligibleEpics(epics:Array<EpicStatusItem>):Array<EpicStatusItem> {
	final filtered = new Array<EpicStatusItem>();
	for (epic in epics) {
		if (epic.eligibleForClose)
			filtered.push(epic);
	}
	return filtered;
}

/**
	Builds `Array<EpicStatusItem>` from pre-queried open epic rows, parent-child
	adjacency, and child statuses, mirroring `issueops.GetEpicsEligibleForClosureInTx`
	Step 5 (`internal/storage/issueops/epic_closure.go:123-152`).

	Epics with zero children are omitted; an epic is eligible when
	`totalChildren > 0 && totalChildren == closedChildren`.

	@param epicIds Ordered open epic IDs returned by Step 1.
	@param epicsById Hydrated epic rows keyed by ID.
	@param childrenByEpic Child ID lists keyed by parent epic ID.
	@param childStatusById Child status strings keyed by child ID.
	@return Ordered `EpicStatusItem` list for epics that have at least one child.
**/
function computeEpicStatuses(epicIds:Array<String>, epicsById:Map<String, StaleIssue>, childrenByEpic:Map<String, Array<String>>,
		childStatusById:Map<String, String>):Array<EpicStatusItem> {
	final results = new Array<EpicStatusItem>();
	for (epicId in epicIds) {
		final children = childrenByEpic.get(epicId);
		if (children == null || children.length == 0)
			continue;
		final issue = epicsById.get(epicId);
		if (issue == null)
			continue;
		final totalChildren = children.length;
		var closedChildren = 0;
		for (childId in children) {
			if (childStatusById.get(childId) == "closed")
				closedChildren++;
		}
		results.push({
			epic: issue,
			totalChildren: totalChildren,
			closedChildren: closedChildren,
			eligibleForClose: totalChildren > 0 && totalChildren == closedChildren});
	}
	return results;
}

/**
	Renders human output for `bd epic status` (`cmd/bd/epic.go:renderEpicStatus`).

	@param epics All open epics with children.
	@param eligibleOnly When `true`, filters to closure-eligible epics first.
	@param styles Active terminal style set.
	@return Complete human status listing ending with a newline.
**/
function renderEpicStatusHuman(epics:Array<EpicStatusItem>, eligibleOnly:Bool, styles:TerminalStyles):String {
	final list = eligibleOnly ? filterEligibleEpics(epics) : epics;
	if (list.length == 0)
		return "No open epics found\n";
	final buf = new StringBuf();
	for (item in list) {
		final percentage = item.totalChildren > 0 ? Std.int((item.closedChildren * 100) / item.totalChildren) : 0;
		final statusIcon = if (item.eligibleForClose) {
			styles.renderPass("✓");
		} else if (percentage > 0) {
			styles.renderWarn("○");
		} else {
			"○";
		};
		buf.add('$statusIcon ${styles.renderAccent(item.epic.id)} ${styles.renderBold(item.epic.title)}\n');
		buf.add('   Progress: ${item.closedChildren}/${item.totalChildren} children closed (${percentage}%)\n');
		if (item.eligibleForClose)
			buf.add('   ${styles.renderPass("Eligible for closure")}\n');
		buf.add("\n");
	}
	return buf.toString();
}

/**
	Renders `outputJSON([]*types.EpicStatus)` for `bd epic status --json` and
	`bd epic close-eligible --dry-run --json` (`cmd/bd/epic.go:54-59`, `:174-175`).

	Produces `[]\n` when empty and exact Go struct field order (`epic`,
	`total_children`, `closed_children`, `eligible_for_close`) compatible with
	`writeRenderedJsonStdout` (which adds HTML escapes and optional
	`BD_JSON_ENVELOPE=1` wrapping).

	@param epics Epic status items.
	@param eligibleOnly When `true`, filters to eligible epics first.
	@return Indented JSON array ending with a newline, or encoding error.
**/
function renderEpicStatusJson(epics:Array<EpicStatusItem>, eligibleOnly:Bool):StoreResult<String> {
	final list = eligibleOnly ? filterEligibleEpics(epics) : epics;
	if (list.length == 0)
		return Success("[]\n");
	final lines = ["["];
	for (index in 0...list.length) {
		final item = list[index];
		final issueFields = switch renderEpicIssueFields(item.epic, "      ") {
			case Failure(message): return Failure(message);
			case Success(fields): fields;
		};
		lines.push("  {");
		lines.push('    "epic": {');
		for (fIdx in 0...issueFields.length) {
			final fSuffix = fIdx == issueFields.length - 1 ? "" : ",";
			lines.push('      ${issueFields[fIdx]}$fSuffix');
		}
		lines.push("    },");
		lines.push('    "total_children": ${item.totalChildren},');
		lines.push('    "closed_children": ${item.closedChildren},');
		lines.push('    "eligible_for_close": ${item.eligibleForClose ? "true" : "false"}');
		lines.push(index == list.length - 1 ? "  }" : "  },");
	}
	lines.push("]");
	return Success(lines.join("\n") + "\n");
}

/**
	Renders human output for `bd epic close-eligible` when zero epics qualify
	(`cmd/bd/epic.go:169`).

	@return `"No epics eligible for closure\n"`.
**/
function renderEpicCloseEligibleNoneHuman():String {
	return "No epics eligible for closure\n";
}

/**
	Renders human output for `bd epic close-eligible --dry-run`
	(`cmd/bd/epic.go:outputCloseEligibleDryRun`).

	@param eligibleEpics Epics that would be closed.
	@param reason Effective close reason.
	@return Dry-run listing ending with a newline.
**/
function renderEpicCloseEligibleDryRunHuman(eligibleEpics:Array<EpicStatusItem>, reason:String, quote:String->String):String {
	final buf = new StringBuf();
	buf.add('Would close ${eligibleEpics.length} epic(s) with reason ${quote(reason)}:\n');
	for (item in eligibleEpics)
		buf.add('  - ${item.epic.id}: ${item.epic.title}\n');
	return buf.toString();
}

/**
	Renders human output for a live `bd epic close-eligible` run
	(`cmd/bd/epic.go:outputCloseEligibleResult`).

	@param closedIds Epic IDs successfully closed.
	@param reason Effective close reason.
	@param quote String quoting function matching Go `%q`.
	@return Summary listing ending with a newline.
**/
function renderEpicCloseEligibleResultHuman(closedIds:Array<String>, reason:String, quote:String->String):String {
	final buf = new StringBuf();
	for (id in closedIds)
		buf.add('  - $id\n');
	buf.add('✓ Closed ${closedIds.length} epic(s) with reason ${quote(reason)}\n');
	return buf.toString();
}

/**
	Renders `outputJSON` for `bd epic close-eligible --json` (both empty and
	live runs, `cmd/bd/epic.go:163-167`, `:186-190`).

	Keys follow Go map alphabetical order (`closed`, `count`, `reason`,
	`schema_version`) and are compatible with `writeRenderedJsonStdout` /
	`BD_JSON_ENVELOPE=1`.

	@param closedIds Epic IDs successfully closed (empty renders `[]`).
	@param reason Effective close reason.
	@return Indented JSON object ending with a newline.
**/
function renderEpicCloseEligibleResultJson(closedIds:Array<String>, reason:String):String {
	final lines = ["{"];
	if (closedIds.length == 0) {
		lines.push('  "closed": [],');
	} else {
		lines.push('  "closed": [');
		for (i in 0...closedIds.length) {
			final suffix = i == closedIds.length - 1 ? "" : ",";
			lines.push('    ${Json.stringify(closedIds[i])}$suffix');
		}
		lines.push("  ],");
	}
	lines.push('  "count": ${closedIds.length},');
	lines.push('  "reason": ${Json.stringify(reason)},');
	lines.push('  "schema_version": 1');
	lines.push("}");
	return lines.join("\n") + "\n";
}

/** Serializes one `types.Issue` inside `EpicStatus` in exact Go struct field order (`internal/types/types.go:19-190`). */
private function renderEpicIssueFields(issue:StaleIssue, fieldIndent:String):StoreResult<Array<String>> {
	final rare = issue.longFields;
	final fields = new Array<String>();
	fields.push('"id": ${Json.stringify(issue.id)}');
	fields.push('"title": ${Json.stringify(issue.title)}');
	if (issue.description != "")
		fields.push('"description": ${Json.stringify(issue.description)}');
	if (issue.design != "")
		fields.push('"design": ${Json.stringify(issue.design)}');
	if (issue.acceptanceCriteria != "")
		fields.push('"acceptance_criteria": ${Json.stringify(issue.acceptanceCriteria)}');
	if (issue.notes != "")
		fields.push('"notes": ${Json.stringify(issue.notes)}');
	if (issue.specId != "")
		fields.push('"spec_id": ${Json.stringify(issue.specId)}');
	if (issue.status != "")
		fields.push('"status": ${Json.stringify(issue.status)}');
	fields.push('"priority": ${issue.priority.wireValue()}');
	if (issue.issueType != "")
		fields.push('"issue_type": ${Json.stringify(issue.issueType)}');
	if (rare.isBlocked)
		fields.push('"is_blocked": true');
	if (issue.assignee != "")
		fields.push('"assignee": ${Json.stringify(issue.assignee)}');
	if (issue.owner != "")
		fields.push('"owner": ${Json.stringify(issue.owner)}');
	switch issue.estimatedMinutes {
		case IntegerAbsent:
		case IntegerPresent(value):
			fields.push('"estimated_minutes": ${value.wireValue()}');
	}
	fields.push('"created_at": ${Json.stringify(issue.createdAt)}');
	if (issue.createdBy != "")
		fields.push('"created_by": ${Json.stringify(issue.createdBy)}');
	fields.push('"updated_at": ${Json.stringify(issue.updatedAt)}');
	if (issue.startedAt != "")
		fields.push('"started_at": ${Json.stringify(issue.startedAt)}');
	if (issue.closedAt != "")
		fields.push('"closed_at": ${Json.stringify(issue.closedAt)}');
	if (issue.closeReason != "")
		fields.push('"close_reason": ${Json.stringify(issue.closeReason)}');
	if (issue.closedBySession != "")
		fields.push('"closed_by_session": ${Json.stringify(issue.closedBySession)}');
	if (rare.leaseExpiresAt != "")
		fields.push('"lease_expires_at": ${Json.stringify(rare.leaseExpiresAt)}');
	if (rare.heartbeatAt != "")
		fields.push('"heartbeat_at": ${Json.stringify(rare.heartbeatAt)}');
	if (rare.leaseGrantedNode != "")
		fields.push('"lease_granted_node": ${Json.stringify(rare.leaseGrantedNode)}');
	if (issue.dueAt != "")
		fields.push('"due_at": ${Json.stringify(issue.dueAt)}');
	if (issue.deferUntil != "")
		fields.push('"defer_until": ${Json.stringify(issue.deferUntil)}');
	if (issue.externalRef != null)
		fields.push('"external_ref": ${Json.stringify(issue.externalRef)}');
	if (issue.sourceSystem != "")
		fields.push('"source_system": ${Json.stringify(issue.sourceSystem)}');
	if (!issue.metadata.isAbsent()) {
		final metadata = switch issue.metadata.renderIndented(fieldIndent, "  ", 0) {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		fields.push('"metadata": $metadata');
	}
	if (rare.compactionLevel.compare(0) != 0)
		fields.push('"compaction_level": ${rare.compactionLevel.wireValue()}');
	if (rare.compactedAt != "")
		fields.push('"compacted_at": ${Json.stringify(rare.compactedAt)}');
	if (rare.compactedAtCommit != null)
		fields.push('"compacted_at_commit": ${Json.stringify(rare.compactedAtCommit)}');
	if (rare.originalSize.compare(0) != 0)
		fields.push('"original_size": ${rare.originalSize.wireValue()}');
	if (issue.labels.length > 0)
		fields.push(renderEpicStringArrayField("labels", issue.labels, fieldIndent));
	if (rare.sender != "")
		fields.push('"sender": ${Json.stringify(rare.sender)}');
	if (rare.ephemeral)
		fields.push('"ephemeral": true');
	if (rare.noHistory)
		fields.push('"no_history": true');
	if (issue.wispType != "")
		fields.push('"wisp_type": ${Json.stringify(issue.wispType)}');
	if (rare.storageClass != "")
		fields.push('"storage_class": ${Json.stringify(rare.storageClass)}');
	if (rare.pinned)
		fields.push('"pinned": true');
	if (rare.template)
		fields.push('"is_template": true');
	if (rare.bondedFrom.length > 0)
		fields.push(renderEpicBondedFromField(rare.bondedFrom, fieldIndent));
	if (rare.awaitType != "")
		fields.push('"await_type": ${Json.stringify(rare.awaitType)}');
	if (rare.awaitId != "")
		fields.push('"await_id": ${Json.stringify(rare.awaitId)}');
	if (rare.timeoutNanos.wireValue() != "0")
		fields.push('"timeout": ${rare.timeoutNanos.wireValue()}');
	if (rare.waiters.length > 0)
		fields.push(renderEpicStringArrayField("waiters", rare.waiters, fieldIndent));
	if (rare.sourceFormula != "")
		fields.push('"source_formula": ${Json.stringify(rare.sourceFormula)}');
	if (rare.sourceLocation != "")
		fields.push('"source_location": ${Json.stringify(rare.sourceLocation)}');
	if (issue.moleculeType != "")
		fields.push('"mol_type": ${Json.stringify(issue.moleculeType)}');
	if (rare.workType != "")
		fields.push('"work_type": ${Json.stringify(rare.workType)}');
	if (rare.eventKind != "")
		fields.push('"event_kind": ${Json.stringify(rare.eventKind)}');
	if (rare.actor != "")
		fields.push('"actor": ${Json.stringify(rare.actor)}');
	if (rare.target != "")
		fields.push('"target": ${Json.stringify(rare.target)}');
	if (rare.payload != "")
		fields.push('"payload": ${Json.stringify(rare.payload)}');
	return Success(fields);
}

private function renderEpicStringArrayField(name:String, values:Array<String>, fieldIndent:String):String {
	final lines = ['${Json.stringify(name)}: ['];
	for (index in 0...values.length) {
		final suffix = index == values.length - 1 ? "" : ",";
		lines.push('${fieldIndent}  ${Json.stringify(values[index])}$suffix');
	}
	lines.push('${fieldIndent}]');
	return lines.join("\n");
}

private function renderEpicBondedFromField(references:Array<IssueBondReference>, fieldIndent:String):String {
	final nestedIndent = fieldIndent + "  ";
	final valueIndent = nestedIndent + "  ";
	final lines = ['"bonded_from": ['];
	for (index in 0...references.length) {
		final reference = references[index];
		lines.push('${nestedIndent}{');
		lines.push('${valueIndent}"source_id": ${Json.stringify(reference.sourceId)},');
		final bondTypeSuffix = reference.bondPoint == "" ? "" : ",";
		lines.push('${valueIndent}"bond_type": ${Json.stringify(reference.bondType)}$bondTypeSuffix');
		if (reference.bondPoint != "")
			lines.push('${valueIndent}"bond_point": ${Json.stringify(reference.bondPoint)}');
		lines.push(index == references.length - 1 ? '${nestedIndent}}' : '${nestedIndent}},');
	}
	lines.push('${fieldIndent}]');
	return lines.join("\n");
}
