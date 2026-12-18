package beadshx.cli;

import beadshx.store.CreateRules;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue;
import beadshx.store.StaleIssue;
import beadshx.store.StoreResult;
import haxe.io.Bytes;

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final CREATE_ROUTE_UNAVAILABLE = "create is not available yet for server-mode or proxied workspaces in this build";

/** `--graph` JSON plan creation is deferred past M09-02. */
final CREATE_GRAPH_UNAVAILABLE = "create --graph is not available yet in this build";

/** Cross-repo `--repo` creation is deferred past M09-02. */
final CREATE_REPO_UNAVAILABLE = "create --repo is not available yet in this build";

/** Outcome of resolving `--description`/`--body`/`--message`/`--body-file`/`--stdin`. */
typedef ResolvedDescription = {
	final value:String;
	final changed:Bool;
}

/**
	Upstream `bd create --help` text, matching `bd-upstream create --help`
	byte-for-byte.
**/
function createHelp(globalFlags:String):String {
	return [
		"Create a new issue (or batch from markdown/graph JSON)",
		"",
		"Usage:",
		"  bd create [title] [flags]",
		"",
		"Aliases:",
		"  create, new",
		"",
		"Flags:",
		"      --acceptance string         Acceptance criteria",
		"      --allow-empty-description   Allow empty description input from stdin or file",
		"      --append-notes string       Append to existing notes (with newline separator)",
		"  -a, --assignee string           Assignee",
		"      --body-file string          Read description from file (use - for stdin)",
		"      --context string            Additional context for the issue",
		"      --defer string              Defer until date (issue hidden from bd ready until then). Same formats as --due",
		"      --deps strings              Dependencies as 'type:id' or bare 'id'. Bare 'id', 'depends-on:id', and 'blocked-by:id' all make THIS issue depend on id; 'blocks:id' reverses direction (id depends on this issue). E.g. 'blocked-by:bd-20,discovered-from:bd-15'",
		"  -d, --description string        Issue description",
		"      --design string             Design notes",
		"      --design-file string        Read design from file (use - for stdin)",
		"      --dry-run                   Preview what would be created without actually creating",
		"      --due string                Due date/time. Formats: +6h, +1d, +2w, tomorrow, next monday, 2025-01-15",
		"      --ephemeral                 Create as ephemeral (short-lived, subject to TTL compaction)",
		"  -e, --estimate int              Time estimate in minutes (e.g., 60 for 1 hour)",
		"      --event-actor string        Entity URI who caused this event (requires --type=event)",
		"      --event-category string     Event category (e.g., patrol.muted, agent.started) (requires --type=event)",
		"      --event-payload string      Event-specific JSON data (requires --type=event)",
		"      --event-target string       Entity URI or bead ID affected (requires --type=event)",
		"      --external-ref string       External reference (e.g., 'gh-9', 'jira-ABC', Linear URL)",
		"  -f, --file string               Create multiple issues from markdown file",
		"      --force                     Force creation even if prefix doesn't match database prefix",
		"      --graph string              Create a graph of issues with dependencies from JSON plan file",
		"  -h, --help                      help for create",
		"      --id string                 Explicit issue ID (e.g., 'bd-42' for partitioning)",
		"  -l, --labels strings            Labels (comma-separated)",
		"      --metadata string           Set custom metadata (JSON string or @file.json to read from file)",
		"      --mol-type string           Molecule type: swarm (multi-agent), patrol (recurring ops), work (default)",
		"      --no-history                Skip Dolt commit history without making GC-eligible (for permanent agent beads)",
		"      --no-inherit-labels         Don't inherit labels from parent issue",
		"      --notes string              Additional notes",
		"      --parent string             Parent issue ID for hierarchical child (e.g., 'bd-a3f8e9')",
		"  -p, --priority string           Priority (0-4 or P0-P4, 0=highest) (default \"2\")",
		"      --repo string               Target repository for issue (overrides auto-routing)",
		"      --silent                    Output only the issue ID (for scripting)",
		"      --skills string             Required skills for this issue",
		"      --spec-id string            Link to specification document",
		"  -s, --status string             Initial status",
		"      --stdin                     Read description from stdin (alias for --body-file -)",
		"      --storage-class string      Storage class: versioned, unversioned, or ephemeral (default: storage-class.<type> config, else versioned)",
		"      --title string              Issue title (alternative to positional argument)",
		"  -t, --type string               Issue type (bug|feature|task|epic|chore|decision|spike|story|milestone); custom types require types.custom config; aliases: enhancement/feat→feature, dec/adr→decision (default \"task\")",
		"      --validate                  Validate description contains required sections for issue type",
		"      --waits-for string          Spawner issue ID to wait for (creates waits-for dependency for fanout gate)",
		"      --waits-for-gate string     Gate type: all-children (wait for all) or any-children (wait for first) (default \"all-children\")",
		"      --wisp-type string          Wisp type for TTL-based compaction: heartbeat, ping, patrol, gc_report, recovery, error, escalation",
		"",
		globalFlags
	].join("\n");
}

/**
	Upstream `formatFeedbackID` (`cmd/bd/feedback.go:9-39`) honoring
	`output.title-length`.
**/
function formatCreateFeedbackId(id:String, title:String, maxTitleLen:Int):String {
	if (title == "" || maxTitleLen <= 0)
		return id;
	final display = truncateCreateTitle(title, maxTitleLen);
	return display == "" ? id : '$id — $display';
}

function truncateCreateTitle(title:String, maxLen:Int):String {
	if (maxLen <= 0)
		return "";
	if (CreateRules.utf8RuneCount(title) <= maxLen)
		return title;
	if (maxLen <= 1)
		return "…";
	final bytes = Bytes.ofString(title);
	final limit = maxLen - 1;
	var index = 0;
	var runes = 0;
	while (index < bytes.length && runes < limit) {
		final b0 = bytes.get(index);
		if (b0 < 0x80)
			index += 1;
		else if ((b0 & 0xe0) == 0xc0)
			index += 2;
		else if ((b0 & 0xf0) == 0xe0)
			index += 3;
		else if ((b0 & 0xf8) == 0xf0)
			index += 4;
		else
			index += 1;
		runes++;
	}
	if (index > bytes.length)
		index = bytes.length;
	return bytes.sub(0, index).toString() + "…";
}

/** Upstream human output for single `bd create` (`cmd/bd/create.go:647-649`). */
function renderCreateHuman(issue:StaleIssue, styles:TerminalStyles, maxTitleLen:Int):String {
	return '${styles.renderPass("✓")} Created issue: ${formatCreateFeedbackId(issue.id, issue.title, maxTitleLen)}\n'
		+ '  Priority: P${issue.priority}\n'
		+ '  Status: ${issue.status}\n';
}

/** Upstream `renderCreateDryRunPreview` (`cmd/bd/create.go:812-838`). */
function renderCreateDryRun(id:String, title:String, issueType:String, priority:Int, status:String, assignee:String, description:String, labels:Array<String>,
		deps:Array<String>, eventKind:String, styles:TerminalStyles):String {
	final idDisplay = id != "" ? id : "(will be generated)";
	final lines = [
		'${styles.renderWarn("⚠")} [DRY RUN] Would create issue:',
		'  ID: $idDisplay',
		'  Title: $title',
		'  Type: $issueType',
		'  Priority: P$priority',
		'  Status: $status'
	];
	if (assignee != "")
		lines.push('  Assignee: $assignee');
	if (description != "")
		lines.push('  Description: $description');
	if (labels.length > 0)
		lines.push('  Labels: ${labels.join(", ")}');
	if (deps.length > 0)
		lines.push('  Dependencies: ${deps.join(", ")}');
	if (eventKind != "")
		lines.push('  Event category: $eventKind');
	return lines.join("\n") + "\n";
}

/** Upstream `reportMarkdownBatch` human output (`cmd/bd/markdown.go:474-478`). */
function renderMarkdownBatchHuman(issues:Array<StaleIssue>, markdownFile:String, styles:TerminalStyles):String {
	final lines = ['${styles.renderPass("✓")} Created ${issues.length} issues from $markdownFile:'];
	for (issue in issues)
		lines.push('  ${issue.id}: ${issue.title} [P${issue.priority}, ${issue.issueType}]');
	return lines.join("\n") + "\n";
}

/**
	Upstream `getDescriptionFlag` + `validateDescriptionUpdate`
	(`cmd/bd/flags.go:43-165`, `cmd/bd/update_description_guard.go:37-48`).
**/
function resolveCreateDescription(req:Invocation.CreateInvocation, readFile:String->StoreResult<String>,
		quote:String->String):StoreResult<ResolvedDescription> {
	var usedExternal = false;
	var desc = "";
	var changed = false;

	if (req.stdinFlag) {
		usedExternal = true;
		changed = true;
		switch readFile("-") {
			case Failure(message):
				return Failure('reading from stdin: $message');
			case Success(content):
				desc = content;
		}
	} else if (req.bodyFileSet || req.descriptionFileSet) {
		if (req.bodyFileSet && req.descriptionFileSet && req.bodyFile != req.descriptionFile)
			return Failure("cannot specify both --body-file and --description-file with different values");
		if (req.descriptionSet || req.bodySet || req.messageSet)
			return Failure("cannot specify both --body-file and --description/--body/--message");
		final path = req.bodyFileSet ? req.bodyFile : req.descriptionFile;
		usedExternal = true;
		changed = true;
		switch readFile(path) {
			case Failure(message):
				return Failure('reading body file: $message');
			case Success(content):
				desc = content;
		}
	} else if (req.description == "-" || req.body == "-" || req.message == "-") {
		final entries = new Array<{flag:String, value:String}>();
		if (req.descriptionSet)
			entries.push({flag: "--description", value: req.description});
		if (req.bodySet)
			entries.push({flag: "--body", value: req.body});
		if (req.messageSet)
			entries.push({flag: "--message", value: req.message});
		if (entries.length > 1) {
			final first = entries[0].value;
			for (i in 1...entries.length)
				if (entries[i].value != first)
					return Failure("cannot specify multiple description flags with different values");
		}
		usedExternal = true;
		changed = true;
		switch readFile("-") {
			case Failure(message):
				return Failure('reading from stdin: $message');
			case Success(content):
				desc = content;
		}
	} else {
		var firstVal:Null<String> = null;
		var firstFlag = "";
		if (req.descriptionSet) {
			firstVal = req.description;
			firstFlag = "--description";
			changed = true;
		}
		if (req.bodySet) {
			if (firstVal == null) {
				firstVal = req.body;
				firstFlag = "--body";
			} else if (req.body != firstVal) {
				return
					Failure('cannot specify both $firstFlag and --body with different values\n  $firstFlag: ${quote(firstVal)}\n  --body:        ${quote(req.body)}');
			}
			changed = true;
		}
		if (req.messageSet) {
			if (firstVal == null) {
				firstVal = req.message;
				firstFlag = "--message";
			} else if (req.message != firstVal) {
				return
					Failure('cannot specify both $firstFlag and --message with different values\n  $firstFlag: ${quote(firstVal)}\n  --message:     ${quote(req.message)}');
			}
			changed = true;
		}
		if (firstVal != null)
			desc = firstVal;
	}

	if (changed && desc == "" && usedExternal && !req.allowEmptyDescription)
		return Failure('empty description from stdin/file requires --allow-empty-description (or use an explicit inline empty value like --description "")');

	return Success({value: desc, changed: changed});
}

/** Upstream `getDesignFlag` (`cmd/bd/flags.go:169-185`). */
function resolveCreateDesign(req:Invocation.CreateInvocation, readFile:String->StoreResult<String>):StoreResult<String> {
	if (req.designFileSet) {
		return switch readFile(req.designFile) {
			case Failure(message): Failure('reading from stdin: $message');
			case Success(content): Success(content);
		};
	}
	return Success(req.design);
}

/** Upstream `--metadata` resolution (`cmd/bd/create_input.go:249-268`), supporting `@file.json`. */
function resolveCreateMetadata(req:Invocation.CreateInvocation, readFile:String->StoreResult<String>):StoreResult<Null<String>> {
	if (!req.metadataSet)
		return Success(null);
	final rawJson = if (StringTools.startsWith(req.metadataRaw, "@")) {
		final filePath = req.metadataRaw.substr(1);
		switch readFile(filePath) {
			case Failure(message):
				return Failure('failed to read metadata file $filePath: $message');
			case Success(content):
				content;
		}
	} else {
		req.metadataRaw;
	};
	return switch JsonValue.parse(rawJson, "metadata") {
		case Failure(_):
			Failure("invalid JSON in --metadata: must be valid JSON");
		case Success(_):
			Success(rawJson);
	};
}

/** Upstream `resolveTitle` (`cmd/bd/create_input.go:333-360`). */
function resolveCreateTitle(positionalArgs:Array<String>, titleFlag:String, markdownFile:String, graphFile:String, quote:String->String):StoreResult<String> {
	if (markdownFile != "" || graphFile != "")
		return Success("");
	var title = "";
	if (positionalArgs.length > 0 && titleFlag != "") {
		if (positionalArgs[0] != titleFlag)
			return
				Failure('cannot specify different titles as both positional argument and --title flag\n  Positional: ${quote(positionalArgs[0])}\n  --title:    ${quote(titleFlag)}');
		title = positionalArgs[0];
	} else if (positionalArgs.length > 0) {
		if (StringTools.startsWith(positionalArgs[0], "-"))
			return
				Failure('title ${quote(positionalArgs[0])} looks like a flag (starts with \'-\').\n  Run \'bd create --help\' for available options.\n  To use this title anyway, pass it explicitly: bd create --title=${quote(positionalArgs[0])}');
		title = positionalArgs[0];
	} else if (titleFlag != "") {
		title = titleFlag;
	} else {
		return Failure("title required (or use --file to create from markdown)");
	}
	if (goTrimSpace(title) == "")
		return Failure("title cannot be empty or whitespace-only");
	return Success(title);
}
