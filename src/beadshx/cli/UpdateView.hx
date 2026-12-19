package beadshx.cli;

import beadshx.store.JsonValue;
import beadshx.store.StoreResult;
import beadshx.store.UpdateRules;
import haxe.Json;
import haxe.io.Bytes;

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final UPDATE_ROUTE_UNAVAILABLE = "update is not available yet for server-mode or proxied workspaces in this build";

/** Exit code when every `bd update` failure is a stale `--if-assignee`/`--if-status` guard (`cmd/bd/update.go:819`). */
final EXIT_GUARD_MISMATCH = 13;

/** One failed issue in `bd update [id...]`. */
typedef UpdateIdFailure = {
	final id:String;
	final error:String;
	final guardMismatch:Bool;
}

/** Outcome of resolving `--description`/`--body`/`--message`/`--body-file`/`--stdin`. */
typedef ResolvedUpdateText = {
	final value:String;
	final changed:Bool;
}

/**
	Upstream `bd update --help` text, matching `bd-upstream update --help`
	byte-for-byte.
**/
function updateHelp(globalFlags:String):String {
	return [
		"Update one or more issues.",
		"",
		"If no issue ID is provided, updates the last touched issue (from most recent",
		"create, update, show, or close operation). This fallback only applies in",
		"interactive sessions (stdin is a terminal); in scripts and agent sessions a",
		"missing ID is an error, so a command built from an empty variable cannot",
		"silently mutate an unrelated issue. Set BD_LAST_TOUCHED_FALLBACK=1 to allow",
		"the fallback anywhere, or =0 to disable it entirely.",
		"",
		"Updates are applied per issue ID, not atomically across IDs: when some IDs",
		"fail, the remaining issues are still updated, every failed ID is reported on",
		"stderr, and the command exits nonzero.",
		"",
		"Exit codes: 1 for general failures; 13 when every failure is a stale",
		"--if-assignee/--if-status guard (the precondition no longer held, nothing was",
		"written — another actor won the race, so retrying the same guard is",
		"pointless).",
		"",
		"Usage:",
		"  bd update [id...] [flags]",
		"",
		"Flags:",
		"      --acceptance string            Acceptance criteria",
		"      --add-label strings            Add labels (repeatable)",
		"      --allow-empty-description      Allow empty description replacement when reading from stdin or file",
		"      --append-notes string          Append to existing notes (with newline separator)",
		"  -a, --assignee string              Assignee",
		"      --await-id string              Set gate await_id (e.g., GitHub run ID for gh:run gates)",
		"      --body-file string             Read description from file (use - for stdin)",
		"      --claim                        Atomically claim the issue (sets assignee to you, status to in_progress; idempotent if already claimed by you; issues assigned to a pool alias listed in the claim.pools config are claimable too)",
		"      --defer string                 Defer until date (empty to clear). Issue hidden from bd ready until then, then auto-wakes to open",
		"  -d, --description string           Issue description",
		"      --design string                Design notes",
		"      --design-file string           Read design from file (use - for stdin)",
		"      --due string                   Due date/time (empty to clear). Formats: +6h, +1d, +2w, tomorrow, next monday, 2025-01-15",
		"      --ephemeral                    Mark issue as ephemeral (wisp) - not exported to JSONL",
		"  -e, --estimate int                 Time estimate in minutes (e.g., 60 for 1 hour)",
		"      --external-ref string          External reference (e.g., 'gh-9', 'jira-ABC', Linear URL)",
		"      --force                        Override two refusals: let -a/--assignee overwrite another actor's live in_progress claim (use only for abandoned claims — crashed agent, expired lease; prefer bd reclaim), and let -s/--status move the issue into closed (or a configured done status) despite open children or a live blocker (same as bd close --force)",
		"  -h, --help                         help for update",
		"      --history                      Clear no-history flag (re-enable Dolt commit history)",
		"      --if-assignee string           Apply the update only if the current assignee equals this value (--if-assignee '' requires unassigned); a mismatch writes nothing and exits 13 (vs 1 for other failures). Requires a field update; cannot combine with --claim",
		"      --if-status string             Apply the update only if the current status equals this value; a mismatch writes nothing and exits 13 (vs 1 for other failures). Requires a field update; cannot combine with --claim",
		"      --metadata string              Set custom metadata (JSON string or @file.json to read from file)",
		"      --no-history                   Mark issue as no-history (skip Dolt commits, not GC-eligible)",
		"      --notes string                 Additional notes (replaces existing notes; use --append-notes to append)",
		"      --parent string                New parent issue ID (reparents the issue, use empty string to remove parent)",
		"      --persistent                   Mark issue as persistent (promote wisp to regular issue)",
		"  -p, --priority string              Priority (0-4 or P0-P4, 0=highest)",
		"      --remove-label strings         Remove labels (repeatable)",
		"      --session string               Claude Code session ID for status=closed (or set CLAUDE_SESSION_ID env var)",
		"      --set-labels strings           Set labels, replacing all existing (repeatable)",
		"      --set-metadata stringArray     Set metadata key=value (repeatable, e.g., --set-metadata team=platform)",
		"      --spec-id string               Link to specification document",
		"  -s, --status string                New status",
		"      --stdin                        Read description from stdin (alias for --body-file -)",
		"      --title string                 New title",
		"  -t, --type string                  New type (bug|feature|task|epic|chore|decision|spike|story|milestone); custom types require types.custom config; aliases: enhancement/feat→feature, dec/adr→decision",
		"      --unset-metadata stringArray   Remove metadata key (repeatable, e.g., --unset-metadata team)",
		"",
		globalFlags
	].join("\n");
}

/** Upstream `formatFeedbackID` (`cmd/bd/feedback.go:9-39`) honoring `output.title-length`. */
function formatUpdateFeedbackId(id:String, title:String, maxTitleLen:Int):String {
	if (title == "" || maxTitleLen <= 0)
		return id;
	final display = truncateUpdateTitle(title, maxTitleLen);
	return display == "" ? id : '$id — $display';
}

function truncateUpdateTitle(title:String, maxLen:Int):String {
	if (maxLen <= 0)
		return "";
	if (UpdateRules.utf8RuneCount(title) <= maxLen)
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

/** Upstream `bd update` human confirmation line (`cmd/bd/update.go:590`). */
function renderUpdateHuman(issueId:String, title:String, styles:TerminalStyles, maxTitleLen:Int):String {
	return '${styles.renderPass("✓")} Updated issue: ${formatUpdateFeedbackId(issueId, title, maxTitleLen)}\n';
}

/** Upstream `warnNotesReplacement` (`cmd/bd/update.go:807-809`). */
function renderNotesReplacementWarning(id:String):String {
	return 'warning: $id: --notes replaced existing notes (use --append-notes to preserve history)\n';
}

/** Upstream `bd update` partial/total failure summary in human mode (`cmd/bd/update.go:885-888`). */
function renderUpdateFailuresHuman(failures:Array<UpdateIdFailure>, total:Int):String {
	final rendered = new StringBuf();
	rendered.add('Error: ${failures.length} of ${total} issues failed to update\n');
	for (entry in failures)
		rendered.add('  ${entry.id}: ${entry.error}\n');
	return rendered.toString();
}

/**
	Upstream `bd update --json` failure payload written to stderr
	(`cmd/bd/update.go:861-883`), including `"guard_mismatch":true` when set.
**/
function renderUpdateFailuresJson(failures:Array<UpdateIdFailure>, total:Int, envelope:Bool = false):String {
	final summary = '${failures.length} of ${total} issues failed to update';
	final items = new Array<String>();
	for (entry in failures) {
		final gm = entry.guardMismatch ? ',"guard_mismatch":true' : "";
		items.push('{"id":${Json.stringify(entry.id)},"error":${Json.stringify(entry.error)}$gm}');
	}
	final core = '"error":${Json.stringify(summary)},"failed":[${items.join(",")}]';
	return envelope ? '{"data":{$core},"schema_version":1}\n' : '{$core,"schema_version":1}\n';
}

/**
	Upstream `getDescriptionFlag` + `validateDescriptionUpdate`
	(`cmd/bd/flags.go:43-165`, `cmd/bd/update_description_guard.go:37-48`).
**/
function resolveUpdateDescription(req:Invocation.UpdateInvocation, readFile:String->StoreResult<String>, quote:String->String):StoreResult<ResolvedUpdateText> {
	var usedExternal = false;
	var desc = "";
	var changed = false;

	if (req.stdinFlag) {
		if (req.bodyFileSet)
			return Failure("if any flags in the group [stdin body-file] are set none of the others can be; [body-file stdin] were all set");
		if (req.descriptionFileSet)
			return Failure("if any flags in the group [stdin description-file] are set none of the others can be; [description-file stdin] were all set");
		if (req.descriptionSet)
			return Failure("if any flags in the group [stdin description] are set none of the others can be; [description stdin] were all set");
		if (req.bodySet)
			return Failure("if any flags in the group [stdin body] are set none of the others can be; [body stdin] were all set");
		if (req.messageSet)
			return Failure("if any flags in the group [stdin message] are set none of the others can be; [message stdin] were all set");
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

	if (changed && desc == "" && usedExternal && !req.allowEmptyDescription) {
		return Failure('empty description from stdin/file requires --allow-empty-description (or use an explicit inline empty value like --description "")');
	}
	return Success({value: desc, changed: changed});
}

/** Upstream `getDesignFlag` (`cmd/bd/flags.go:167-197`). */
function resolveUpdateDesign(req:Invocation.UpdateInvocation, readFile:String->StoreResult<String>):StoreResult<ResolvedUpdateText> {
	if (req.designFileSet) {
		if (req.designSet)
			return Failure("cannot specify both --design and --design-file");
		return switch readFile(req.designFile) {
			case Failure(message):
				Failure('reading design file: $message');
			case Success(content):
				Success({value: content, changed: true});
		};
	}
	if (req.designSet && req.design == "-") {
		return switch readFile("-") {
			case Failure(message):
				Failure('reading from stdin: $message');
			case Success(content):
				Success({value: content, changed: true});
		};
	}
	return Success({value: req.design, changed: req.designSet});
}

/** Resolves `--metadata` (inline JSON or `@file.json`) and validates JSON syntax. */
function resolveUpdateMetadata(req:Invocation.UpdateInvocation, readFile:String->StoreResult<String>):StoreResult<Null<String>> {
	if (!req.metadataSet)
		return Success(null);
	final raw = if (StringTools.startsWith(req.metadataRaw, "@")) {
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
	return switch JsonValue.parse(raw, "metadata") {
		case Failure(_):
			Failure("invalid JSON in --metadata: must be valid JSON");
		case Success(_):
			Success(raw);
	};
}
