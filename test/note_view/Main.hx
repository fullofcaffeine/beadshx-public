import beadshx.cli.NoteView.noteHelp;
import beadshx.cli.NoteView.resolveNoteText;
import beadshx.cli.NoteView.trimRightCrLf;
import beadshx.cli.NoteView.validateNoteTargetId;
import beadshx.store.StoreResult;

class Main {
	static function fail(message:String):Void {
		throw message;
	}

	static function assertTrue(condition:Bool, message:String):Void {
		if (!condition)
			fail(message);
	}

	static function quote(s:String):String {
		return '"' + StringTools.replace(s, '"', '\\"') + '"';
	}

	static function main():Void {
		// 1. Subcommand typo denylist (`validateNoteArgs`).
		for (typo in ["list", "add", "show", "edit", "rm", "remove", "delete", "update"]) {
			final refusal = validateNoteTargetId(typo);
			assertTrue(refusal != null
				&& refusal.indexOf('"bd note ${typo} ..." is not valid') == 0, 'expected denylist refusal for $typo, got $refusal');
		}
		assertTrue(validateNoteTargetId("bd-123") == null, "real id must pass denylist");
		assertTrue(validateNoteTargetId("test-list") == null, "prefixed id containing list must pass denylist");

		// 2. Trailing CRLF trimming for --stdin only.
		assertTrue(trimRightCrLf("hello\r\n\n") == "hello", "trimRightCrLf strips trailing CR/LF");
		assertTrue(trimRightCrLf("a\nb\n") == "a\nb", "trimRightCrLf preserves internal newlines");
		assertTrue(trimRightCrLf("  hi  \n") == "  hi  ", "trimRightCrLf preserves trailing spaces");

		// 3. Text-source resolution.
		final stubRead = (path:String) -> switch path {
			case "-": Success("from stdin\r\n");
			case "blank.txt": Success("   \n\t ");
			case "notes.txt": Success("line 1\nline 2\n");
			case _: Failure('failed to open file: open $path: no such file or directory');
		};

		switch resolveNoteText(["Fixed", "the", "flaky", "test"], false, "", stubRead, quote) {
			case Success("Fixed the flaky test"):
			case other:
				fail('positional join: $other');
		}
		switch resolveNoteText([], true, "", stubRead, quote) {
			case Success("from stdin"):
			case other:
				fail('stdin trim: $other');
		}
		switch resolveNoteText([], false, "notes.txt", stubRead, quote) {
			case Success("line 1\nline 2\n"):
			case other:
				fail('file verbatim: $other');
		}
		switch resolveNoteText(["hello"], false, "notes.txt", stubRead, quote) {
			case Failure('cannot combine positional text "hello" with --file'):
			case other:
				fail('positional + file conflict: $other');
		}
		switch resolveNoteText(["hello"], true, "", stubRead, quote) {
			case Failure('cannot combine positional text "hello" with --stdin'):
			case other:
				fail('positional + stdin conflict: $other');
		}
		switch resolveNoteText([], false, "blank.txt", stubRead, quote) {
			case Failure("note text cannot be empty"):
			case other:
				fail('blank file error: $other');
		}
		switch resolveNoteText([""], false, "", stubRead, quote) {
			case Failure("note text cannot be empty"):
			case other:
				fail('blank positional error: $other');
		}
		switch resolveNoteText([], false, "", stubRead, quote) {
			case Failure("no note text provided (use positional args, --stdin, or --file)"):
			case other:
				fail('missing text hint: $other');
		}

		// 4. Help shape sanity.
		final help = noteHelp("Global Flags:\n");
		assertTrue(help.indexOf("Usage:\n  bd note <id> [text...] [flags]") >= 0, "help contains Usage");
		assertTrue(help.indexOf("--stdin         Read note text from stdin") >= 0, "help contains --stdin");

		Sys.println("note view Haxe contracts: PASS");
	}
}
