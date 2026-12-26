package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;

/** Server and proxied writes stay refused in this build (ADR 0009). */
final NOTE_ROUTE_UNAVAILABLE = "note is not available yet for server-mode or proxied workspaces in this build";

/**
	Upstream `bd note --help` text, matching `bd-upstream note --help`
	byte-for-byte (`cmd/bd/note.go:99-115`).
**/
function noteHelp(globalFlags:String):String {
	return [
		"Append a note to an issue's notes field.",
		"",
		"Shorthand for 'bd update <id> --append-notes \"text\"'.",
		"",
		"Examples:",
		"  bd note gt-abc \"Fixed the flaky test\"",
		"  bd note gt-abc Fixed the flaky test",
		"  echo \"note from pipe\" | bd note gt-abc --stdin",
		"  bd note gt-abc --file notes.txt",
		"",
		"Note: \"note\" has NO subcommands — it only appends.",
		"To read notes on an issue, use: bd show <id>",
		"",
		"Usage:",
		"  bd note <id> [text...] [flags]",
		"",
		"Flags:",
		"      --file string   Read note text from file",
		"  -h, --help          help for note",
		"      --stdin         Read note text from stdin",
		"",
		globalFlags
	].join("\n");
}

/**
	Upstream `validateNoteArgs` (`cmd/bd/note.go:30-97`): rejects common
	subcommand-shaped typos as `<id>` before opening any store or running
	fuzzy partial-ID matching. Returns `null` when `id` is allowed.
**/
function validateNoteTargetId(id:String):Null<String> {
	return switch id {
		case "list":
			'"bd note list ..." is not valid — "note" takes an issue id first and has no "list" subcommand.\n\n'
			+ 'To append a note:\n  bd note <issue-id> "text"\n\n'
			+ 'To read notes on an issue:\n  bd show <issue-id>\n\n'
			+ 'See: bd note --help';
		case "add":
			'"bd note add ..." is not valid — "note" already means "append a note" and takes an issue id first, not the word "add".\n\n'
			+ 'To append a note:\n  bd note <issue-id> "text"\n\n'
			+ '(Equivalent long form: bd update <issue-id> --append-notes "text".)\n\n'
			+ 'See: bd note --help';
		case "show":
			'"bd note show ..." is not valid — "note" takes an issue id first and has no "show" subcommand.\n\n'
			+ 'To read notes on an issue:\n  bd show <issue-id>\n\n'
			+ 'To append a note:\n  bd note <issue-id> "text"\n\n'
			+ 'See: bd note --help';
		case "edit":
			'"bd note edit ..." is not valid — "note" only appends and has no "edit" subcommand.\n\n'
			+ 'To append a note:\n  bd note <issue-id> "text"\n\n'
			+ 'To change an issue field:\n  bd update <issue-id> --notes "text"\n\n'
			+ 'See: bd note --help';
		case "rm" | "remove" | "delete":
			'"bd note ${id} ..." is not valid — "note" only appends and has no "${id}" subcommand.\n\n'
			+ 'To append a note:\n  bd note <issue-id> "text"\n\n'
			+ 'To change or clear notes:\n  bd update <issue-id> --notes "text"\n\n'
			+ 'See: bd note --help';
		case "update":
			'"bd note update ..." is not valid — "note" takes an issue id first and has no "update" subcommand.\n\n'
			+ 'To append a note:\n  bd note <issue-id> "text"\n\n'
			+ 'To set or append notes via the long form:\n  bd update <issue-id> --notes "text"\n  bd update <issue-id> --append-notes "text"\n\n'
			+ 'See: bd note --help';
		case _:
			null;
	};
}

/**
	Trims trailing `\r` and `\n` bytes from `--stdin` note payloads, matching
	upstream `strings.TrimRight(string(content), "\r\n")` (`cmd/bd/flags.go:257`).
**/
function trimRightCrLf(text:String):String {
	var end = text.length;
	while (end > 0) {
		final code = text.charCodeAt(end - 1);
		if (code == 10 || code == 13)
			end--;
		else
			break;
	}
	return end == text.length ? text : text.substr(0, end);
}

/**
	Upstream `requireTextFromSources("note text", "use positional args, --stdin, or --file", ...)`
	(`cmd/bd/flags.go:240-330`).

	Resolves note body text from positional args joined with spaces, `--stdin`
	(trailing `\r\n` stripped), or `--file` (verbatim). Rejects multiple active
	sources with `cannot combine ...`, blank explicit text with
	`note text cannot be empty`, and missing input with the upstream hint.
**/
function resolveNoteText(positional:Array<String>, useStdin:Bool, filePath:String, readFile:String->StoreResult<String>,
		quote:String->String):StoreResult<String> {
	final joined = positional.join(" ");
	final hasPositional = goTrimSpace(joined) != "";
	final hasFile = filePath != "";
	final sourceNames = new Array<String>();
	if (hasPositional)
		sourceNames.push('positional text ${quote(joined)}');
	if (useStdin)
		sourceNames.push("--stdin");
	if (hasFile)
		sourceNames.push("--file");
	final provided = sourceNames.length > 0 || positional.length > 0;
	if (sourceNames.length > 1)
		return Failure('cannot combine ${sourceNames.join(" with ")}');

	final resolved = if (hasPositional) {
		joined;
	} else if (useStdin) {
		switch readFile("-") {
			case Failure(message):
				final readPrefix = "failed to read file: ";
				final cause = StringTools.startsWith(message, readPrefix) ? message.substr(readPrefix.length) : message;
				return Failure('reading from stdin: ${cause}');
			case Success(content):
				trimRightCrLf(content);
		}
	} else if (hasFile) {
		switch readFile(filePath) {
			case Failure(message):
				return Failure(message);
			case Success(content):
				content;
		}
	} else {
		"";
	};

	if (goTrimSpace(resolved) != "")
		return Success(resolved);
	if (provided)
		return Failure("note text cannot be empty");
	return Failure("no note text provided (use positional args, --stdin, or --file)");
}

/** Upstream `bd note` human confirmation line (`cmd/bd/note.go:196`). */
function renderNoteHuman(feedbackId:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Note added to ${feedbackId}\n';
}
