package beadshx.cli;

import beadshx.query.QueryPage;
import beadshx.store.CreateRules.utf8RuneCount;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.IssueBondReference;
import beadshx.store.IssueListRequest;
import beadshx.store.OptionalInt;
import beadshx.store.OptionalIssueInteger;
import beadshx.store.StaleIssue;
import beadshx.store.StoreResult;
import haxe.Json;
import haxe.io.Bytes;

/** Server and proxied writes for `bd q` stay refused in this build (ADR 0009). */
final QUICK_ROUTE_UNAVAILABLE = "q is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied writes for `bd todo add` stay refused in this build (ADR 0009). */
final TODO_ADD_ROUTE_UNAVAILABLE = "todo add is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied writes for `bd todo done` stay refused in this build (ADR 0009). */
final TODO_DONE_ROUTE_UNAVAILABLE = "todo done is not available yet for server-mode or proxied workspaces in this build";

/**
	Renders the `bd q --help` page, matching `bd-upstream q --help`
	byte-for-byte (`cmd/bd/quick.go:15-26`, `:106-109`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function quickHelp(globalFlags:String):String {
	return [
		"Quick capture creates an issue and outputs only the issue ID.",
		"Designed for scripting and AI agent integration.",
		"",
		"Example:",
		"  bd q \"Fix login bug\"           # Outputs: bd-a1b2",
		"  ISSUE=$(bd q \"New feature\")    # Capture ID in variable",
		"  bd q \"Task\" | xargs bd show    # Pipe to other commands",
		"  bd q \"Subtask\" --parent=bd-a1b2  # Hierarchical child (outputs: bd-a1b2.1)",
		"",
		"Usage:",
		"  bd q [title] [flags]",
		"",
		"Flags:",
		"  -h, --help              help for q",
		"  -l, --labels strings    Labels",
		"      --parent string     Parent issue ID for hierarchical child (e.g., 'bd-a3f8e9')",
		"  -p, --priority string   Priority (0-4 or P0-P4) (default \"2\")",
		"  -t, --type string       Issue type (default \"task\")",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd todo --help` page, matching `bd-upstream todo --help`
	byte-for-byte (`cmd/bd/todo.go:17-31`, `:252-254`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function todoHelp(globalFlags:String):String {
	return [
		"Manage TODO items as lightweight task issues.",
		"",
		"TODOs are regular task-type issues with convenient shortcuts:",
		"  bd todo add \"Title\"    -> bd create \"Title\" -t task -p 2",
		"  bd todo                -> bd list --type task --status open",
		"  bd todo done <id>      -> bd close <id>",
		"",
		"TODOs can be promoted to full issues by changing type or priority:",
		"  bd update todo-123 --type bug --priority 0",
		"",
		"Usage:",
		"  bd todo [flags]",
		"  bd todo [command]",
		"",
		"Available Commands:",
		"  add         Add a new TODO item",
		"  done        Mark TODO(s) as done",
		"  list        List TODO items",
		"",
		"Flags:",
		"  -h, --help   help for todo",
		""
	].join("\n") + "\n" + globalFlags + "\nUse \"bd todo [command] --help\" for more information about a command.\n";
}

/**
	Renders the `bd todo add --help` page, matching `bd-upstream todo add --help`
	byte-for-byte (`cmd/bd/todo.go:46-51`, `:257-258`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function todoAddHelp(globalFlags:String):String {
	return [
		"Add a new TODO item",
		"",
		"Usage:",
		"  bd todo add <title> [flags]",
		"",
		"Flags:",
		"  -d, --description string   Description",
		"  -h, --help                 help for add",
		"  -p, --priority int         Priority (0-4, default 2) (default 2)",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd todo list --help` page, matching `bd-upstream todo list --help`
	byte-for-byte (`cmd/bd/todo.go:104-108`, `:260`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function todoListHelp(globalFlags:String):String {
	return [
		"List TODO items",
		"",
		"Usage:",
		"  bd todo list [flags]",
		"",
		"Flags:",
		"      --all    Show all TODOs including completed",
		"  -h, --help   help for list",
		"",
		globalFlags
	].join("\n");
}

/**
	Renders the `bd todo done --help` page, matching `bd-upstream todo done --help`
	byte-for-byte (`cmd/bd/todo.go:182-187`, `:262`).

	@param globalFlags Pre-rendered Global Flags section ending with a newline.
	@return Complete help text ready for standard output.
**/
function todoDoneHelp(globalFlags:String):String {
	return [
		"Mark TODO(s) as done",
		"",
		"Usage:",
		"  bd todo done <id> [<id>...] [flags]",
		"",
		"Flags:",
		"  -h, --help            help for done",
		"      --reason string   Reason for closing (default: Completed)",
		"",
		globalFlags
	].join("\n");
}

/**
	Builds the `IssueListRequest` used by `bd todo` and `bd todo list` when
	querying `IssueQueryPort.issueSearch`.

	Mirrors upstream `SearchIssues(ctx, "", types.IssueFilter{IssueType: &"task", Status: !showAll ? &"open" : nil})`
	(`cmd/bd/todo.go:129-147`): no limit, no default exclusions, and `sortBy: ""`
	so the storage search order (`priority ASC, created_at DESC, id ASC`) stays
	intact for raw `--json` output.

	@param showAll When `true` (`--all`), returns tasks in every status; otherwise only `"open"`.
	@return Typed `IssueListRequest` ready for `query.issueSearch`.
**/
function todoListSearchRequest(showAll:Bool):IssueListRequest {
	return {
		status: showAll ? "" : "open",
		issueType: "task",
		assignee: "",
		titleSearch: "",
		specPrefix: "",
		idFilter: "",
		labels: [],
		labelsAny: [],
		excludeLabels: [],
		labelPattern: "",
		labelRegex: "",
		titleContains: "",
		descriptionContains: "",
		notesContains: "",
		externalContains: "",
		externalRef: "",
		timeFilters: [],
		priority: IntAbsent,
		priorityMin: IntAbsent,
		priorityMax: IntAbsent,
		all: true,
		ready: false,
		noAssignee: false,
		noLabels: false,
		emptyDescription: false,
		skipLabels: false,
		brief: false,
		pinned: false,
		noPinned: false,
		includeTemplates: true,
		includeGates: true,
		includeInfra: true,
		excludeTypes: [],
		parentId: "",
		noParent: false,
		moleculeType: "",
		wispType: "",
		deferred: false,
		overdue: false,
		metadataFields: [],
		hasMetadataKey: "",
		format: "",
		sortBy: "",
		reverse: false,
		limit: IntPresent(0),
		offset: IntAbsent,
		maxRows: IntAbsent,
		maxRowsSource: "",
		skipCounts: false,
		blockingAnnotations: false,
		readyQuery: ReadyWorkWithCounts
	};
}

/**
	Extracts plain custom status names from `status.custom` YAML entries, stripping
	any optional `:category` suffix (`name:category` -> `name`).

	@param entries Raw `status.custom` config list entries.
	@return Trimmed non-empty custom status names.
**/
function parseYamlCustomStatusNames(entries:Array<String>):Array<String> {
	final names = new Array<String>();
	for (entry in entries) {
		final colon = entry.indexOf(":");
		final name = goTrimSpace(colon >= 0 ? entry.substr(0, colon) : entry);
		if (name != "")
			names.push(name);
	}
	return names;
}

/**
	Compares two issue IDs numerically across `.` and `-` segments, matching
	upstream `utils.NaturalCompareIDs` (`internal/utils/issue_id.go:141-180`).

	Numeric segments compare by integer value so `bd-e.4` sorts before `bd-e.10`,
	while non-numeric segments compare lexicographically.

	@param left First issue ID.
	@param right Second issue ID.
	@return Negative when `left < right`, `0` when equal, positive when `left > right`.
**/
function naturalCompareIds(left:String, right:String):Int {
	return QueryPage.naturalCompareIds(left, right);
}

/**
	Returns a new array of TODO issues sorted by priority ascending and then by
	`naturalCompareIds(a.id, b.id)` (`cmd/bd/todo.go:274-281`).

	Does not mutate the caller's array.

	@param issues Unsorted task issues returned by `SearchIssues`.
	@return Newly allocated array in human-display order.
**/
function sortTodoIssues(issues:Array<StaleIssue>):Array<StaleIssue> {
	final sorted = issues.copy();
	sorted.sort((left, right) -> {
		final priorityOrder = left.priority.compare(right.priority);
		if (priorityOrder != 0)
			return priorityOrder;
		return naturalCompareIds(left.id, right.id);
	});
	return sorted;
}

/**
	Truncates `text` to a UTF-8 byte budget of `maxLen` bytes without splitting
	a multi-byte UTF-8 code point, matching upstream `truncate`
	(`cmd/bd/worktree_cmd.go:2320-2342`, called by `todoTruncate`).

	When `maxLen <= 0`, returns `""`. When `text` fits in `maxLen` bytes, returns
	`text` unchanged. When `maxLen <= 3`, trims to at most `maxLen` valid UTF-8
	bytes with no ellipsis. Otherwise trims to at most `maxLen - 3` valid UTF-8
	bytes and appends `"..."`.

	@param text Input string to truncate.
	@param maxLen Maximum byte length of the returned string.
	@return Truncated valid UTF-8 string.
**/
function truncateTodoTitle(text:String, maxLen:Int):String {
	if (maxLen <= 0)
		return "";
	final bytes = Bytes.ofString(text);
	if (bytes.length <= maxLen)
		return text;
	if (maxLen <= 3) {
		var cut = maxLen;
		while (cut > 0 && !isValidUtf8Prefix(bytes, cut))
			cut--;
		return cut == 0 ? "" : bytes.sub(0, cut).toString();
	}
	var cut = maxLen - 3;
	while (cut > 0 && !isValidUtf8Prefix(bytes, cut))
		cut--;
	return (cut == 0 ? "" : bytes.sub(0, cut).toString()) + "...";
}

/**
	Right-pads `text` with ASCII spaces to at least `width` Unicode code points,
	matching Go `fmt.Printf("%-40s", text)`.

	@param text Already-truncated display string.
	@param width Minimum column width in UTF-8 runes.
	@return Right-padded string (or `text` unchanged when already at least `width` runes).
**/
function padRightRunes(text:String, width:Int):String {
	final count = utf8RuneCount(text);
	if (count >= width)
		return text;
	final buf = new StringBuf();
	buf.add(text);
	for (_ in count...width)
		buf.addChar(" ".code);
	return buf.toString();
}

/**
	Escapes HTML-sensitive characters (`&`, `<`, `>`) and Unicode line/paragraph
	separators (U+2028, U+2029) in a JSON document identically to Go's
	`encoding/json.MarshalIndent`.

	@param text Rendered JSON document.
	@return JSON document with Go-compatible HTML escapes.
**/
function escapeJsonHtml(text:String):String {
	var escaped = StringTools.replace(text, "&", "\\u0026");
	escaped = StringTools.replace(escaped, "<", "\\u003c");
	escaped = StringTools.replace(escaped, ">", "\\u003e");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2028), "\\u2028");
	escaped = StringTools.replace(escaped, String.fromCharCode(0x2029), "\\u2029");
	return escaped;
}

/**
	Renders the human confirmation line printed by `bd todo add`
	(`cmd/bd/todo.go:99`).

	@param issueId Newly created issue ID.
	@param title Newly created issue title.
	@param styles Active terminal style set.
	@return Formatted confirmation line ending with a newline.
**/
function renderTodoAddedHuman(issueId:String, title:String, styles:TerminalStyles):String {
	return 'Created ${styles.renderId(issueId)}: ${title}\n';
}

/**
	Renders the human output of `bd todo` and `bd todo list`
	(`cmd/bd/todo.go:161-178`).

	Returns `"No TODOs found\n"` when empty; otherwise sorts by priority then
	`naturalCompareIds`, prints one aligned line per item, and finishes with
	`\nTotal: <N> TODOs\n`.

	@param issues Task issues returned by the store search.
	@param styles Active terminal style set.
	@return Complete human output ending with a newline.
**/
function renderTodoListHuman(issues:Array<StaleIssue>, styles:TerminalStyles):String {
	if (issues.length == 0)
		return "No TODOs found\n";
	final sorted = sortTodoIssues(issues);
	final buf = new StringBuf();
	for (issue in sorted) {
		final statusIcon = styles.renderStatusIcon(issue.status);
		final idText = styles.renderId(issue.id);
		final titleCol = padRightRunes(truncateTodoTitle(issue.title, 40), 40);
		final priorityText = styles.renderPriority(issue.priority);
		buf.add('  ${statusIcon} ${idText}  ${titleCol}  ${priorityText}  ${issue.status}\n');
	}
	buf.add('\nTotal: ${sorted.length} TODOs\n');
	return buf.toString();
}

/**
	Renders the human output of `bd todo done` (`cmd/bd/todo.go:243-245`).

	Prints one `Closed <id>\n` line per successfully closed ID, or `""` when no
	ID was closed.

	@param closedIds Issue IDs closed during the command.
	@param styles Active terminal style set.
	@return Concatenated confirmation lines (empty when `closedIds` is empty).
**/
function renderTodoDoneHuman(closedIds:Array<String>, styles:TerminalStyles):String {
	final buf = new StringBuf();
	for (id in closedIds)
		buf.add('Closed ${styles.renderId(id)}\n');
	return buf.toString();
}

/**
	Renders one `types.Issue` as raw 2-space indented JSON matching upstream
	`bd todo add --json` (`json.MarshalIndent(issue, "", "  ")`, `cmd/bd/todo.go:92-96`).

	Emits exact `types.Issue` struct field order with Go's `omitempty` rules,
	HTML-escaped `<>&`, and NO `schema_version` or envelope wrapper.

	@param issue Created task issue to serialize.
	@return Indented JSON object ending with a newline, or an encoding failure.
**/
function renderTodoIssueJson(issue:StaleIssue):StoreResult<String> {
	final fields = switch renderTodoIssueFields(issue, "  ") {
		case Failure(message): return Failure(message);
		case Success(value): value;
	};
	final lines = ["{"];
	for (index in 0...fields.length) {
		final suffix = index == fields.length - 1 ? "" : ",";
		lines.push('  ${fields[index]}${suffix}');
	}
	lines.push("}");
	return Success(escapeJsonHtml(lines.join("\n") + "\n"));
}

/**
	Renders a slice of `types.Issue` records as raw 2-space indented JSON matching
	upstream `bd todo --json` / `bd todo list --json` (`cmd/bd/todo.go:154-158`).

	Preserves the incoming order (upstream marshals before sorting), prints
	`"null\n"` when empty (Go `nil` slice), escapes `<>&`, and emits NO
	`schema_version` or envelope wrapper.

	@param issues Task issues in storage search order.
	@return Indented JSON array (or `"null\n"`) ending with a newline, or an encoding failure.
**/
function renderTodoIssuesJson(issues:Array<StaleIssue>):StoreResult<String> {
	if (issues.length == 0)
		return Success("null\n");
	final lines = ["["];
	for (index in 0...issues.length) {
		final issue = issues[index];
		final fields = switch renderTodoIssueFields(issue, "    ") {
			case Failure(message): return Failure(message);
			case Success(value): value;
		};
		lines.push("  {");
		for (fieldIndex in 0...fields.length) {
			final suffix = fieldIndex == fields.length - 1 ? "" : ",";
			lines.push('    ${fields[fieldIndex]}${suffix}');
		}
		lines.push(index == issues.length - 1 ? "  }" : "  },");
	}
	lines.push("]");
	return Success(escapeJsonHtml(lines.join("\n") + "\n"));
}

/**
	Renders the raw JSON response for `bd todo done --json`
	(`cmd/bd/todo.go:233-240`).

	Emits `{"closed": ..., "reason": ...}` with 2-space indentation, `"closed": null`
	when `closedIds` is empty, HTML-escaped `<>&`, and NO `schema_version` or
	envelope wrapper.

	@param closedIds Issue IDs closed during the command.
	@param reason Effective close reason (`"Completed"` by default).
	@return Indented JSON object ending with a newline.
**/
function renderTodoDoneJson(closedIds:Array<String>, reason:String):String {
	final lines = ["{"];
	if (closedIds.length == 0) {
		lines.push('  "closed": null,');
	} else {
		lines.push('  "closed": [');
		for (index in 0...closedIds.length) {
			final suffix = index == closedIds.length - 1 ? "" : ",";
			lines.push('    ${Json.stringify(closedIds[index])}${suffix}');
		}
		lines.push("  ],");
	}
	lines.push('  "reason": ${Json.stringify(reason)}');
	lines.push("}");
	return escapeJsonHtml(lines.join("\n") + "\n");
}

/**
	Serializes one `types.Issue`'s fields in exact upstream Go struct order
	(`internal/types/types.go:19-190`) with Go `omitempty` rules.

	@param issue Issue record to format.
	@param fieldIndent Indentation prefix of each member line.
	@return Array of `"key": value` lines, or a metadata encoding failure.
**/
private function renderTodoIssueFields(issue:StaleIssue, fieldIndent:String):StoreResult<Array<String>> {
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
		fields.push('"metadata": ${metadata}');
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
		fields.push(renderStringArrayField("labels", issue.labels, fieldIndent));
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
		fields.push(renderBondedFromField(rare.bondedFrom, fieldIndent));
	if (rare.awaitType != "")
		fields.push('"await_type": ${Json.stringify(rare.awaitType)}');
	if (rare.awaitId != "")
		fields.push('"await_id": ${Json.stringify(rare.awaitId)}');
	if (rare.timeoutNanos.wireValue() != "0")
		fields.push('"timeout": ${rare.timeoutNanos.wireValue()}');
	if (rare.waiters.length > 0)
		fields.push(renderStringArrayField("waiters", rare.waiters, fieldIndent));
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

/** Formats an indented JSON string array member (`"name": [...]`). */
private function renderStringArrayField(name:String, values:Array<String>, fieldIndent:String):String {
	final lines = ['${Json.stringify(name)}: ['];
	for (index in 0...values.length) {
		final suffix = index == values.length - 1 ? "" : ",";
		lines.push('${fieldIndent}  ${Json.stringify(values[index])}${suffix}');
	}
	lines.push('${fieldIndent}]');
	return lines.join("\n");
}

/** Formats the `bonded_from` array member matching `types.BondRef`. */
private function renderBondedFromField(references:Array<IssueBondReference>, fieldIndent:String):String {
	final nestedIndent = fieldIndent + "  ";
	final valueIndent = nestedIndent + "  ";
	final lines = ['"bonded_from": ['];
	for (index in 0...references.length) {
		final reference = references[index];
		lines.push('${nestedIndent}{');
		lines.push('${valueIndent}"source_id": ${Json.stringify(reference.sourceId)},');
		final bondTypeSuffix = reference.bondPoint == "" ? "" : ",";
		lines.push('${valueIndent}"bond_type": ${Json.stringify(reference.bondType)}${bondTypeSuffix}');
		if (reference.bondPoint != "")
			lines.push('${valueIndent}"bond_point": ${Json.stringify(reference.bondPoint)}');
		lines.push(index == references.length - 1 ? '${nestedIndent}}' : '${nestedIndent}},');
	}
	lines.push('${fieldIndent}]');
	return lines.join("\n");
}

/** Reports whether the first `length` bytes of `bytes` form valid UTF-8 (Go `utf8.ValidString`). */
private function isValidUtf8Prefix(bytes:Bytes, length:Int):Bool {
	var index = 0;
	while (index < length) {
		final b0 = bytes.get(index);
		if (b0 < 0x80) {
			index += 1;
		} else if ((b0 & 0xe0) == 0xc0) {
			if (index + 1 >= length)
				return false;
			final b1 = bytes.get(index + 1);
			if ((b1 & 0xc0) != 0x80)
				return false;
			final cp = ((b0 & 0x1f) << 6) | (b1 & 0x3f);
			if (cp < 0x80)
				return false;
			index += 2;
		} else if ((b0 & 0xf0) == 0xe0) {
			if (index + 2 >= length)
				return false;
			final b1 = bytes.get(index + 1);
			final b2 = bytes.get(index + 2);
			if ((b1 & 0xc0) != 0x80 || (b2 & 0xc0) != 0x80)
				return false;
			final cp = ((b0 & 0x0f) << 12) | ((b1 & 0x3f) << 6) | (b2 & 0x3f);
			if (cp < 0x800 || (cp >= 0xd800 && cp <= 0xdfff))
				return false;
			index += 3;
		} else if ((b0 & 0xf8) == 0xf0) {
			if (index + 3 >= length)
				return false;
			final b1 = bytes.get(index + 1);
			final b2 = bytes.get(index + 2);
			final b3 = bytes.get(index + 3);
			if ((b1 & 0xc0) != 0x80 || (b2 & 0xc0) != 0x80 || (b3 & 0xc0) != 0x80)
				return false;
			final cp = ((b0 & 0x07) << 18) | ((b1 & 0x3f) << 12) | ((b2 & 0x3f) << 6) | (b3 & 0x3f);
			if (cp < 0x10000 || cp > 0x10ffff)
				return false;
			index += 4;
		} else {
			return false;
		}
	}
	return true;
}
