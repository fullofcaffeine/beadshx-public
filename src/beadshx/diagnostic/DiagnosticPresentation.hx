package beadshx.diagnostic;

import beadshx.cli.OutputMode;
import beadshx.diagnostic.Diagnostic.diagnosticMessage;
import beadshx.diagnostic.DiagnosticCode.diagnosticContract;
import beadshx.diagnostic.ExitObservation.exitStatus;

/** One write of a rendered diagnostic, in order. */
enum DiagnosticWrite {
	/** Bytes for stderr. */
	WriteStderr(text:String);

	/**
		A JSON document for stdout. The command application writes it as every
		JSON document: Go's HTML escapes, the BD_JSON_ENVELOPE wrapper and the
		deprecation note.
	**/
	WriteStdoutJson(document:String);
}

/**
	The writes that upstream makes for `diagnostic` in output `mode`.

	`StderrText` prints `Error: <message>` and any `Hint: <hint>` line, then
	the detail as a second write. Under --json, `JsonRespectingStdout` prints
	upstream's `jsonStdoutError` object: Go's encoder with two-space indent and
	the keys in byte order, `error`, `hint` when there is one, then
	`schema_version`.
**/
function presentDiagnostic(diagnostic:Diagnostic, mode:OutputMode):Array<DiagnosticWrite> {
	return switch diagnostic.route {
		case CommandOwnedStderr(human, json): [WriteStderr(mode == Json ? json : human)];
		case JsonRespectingStdout if (mode == Json): [WriteStdoutJson(jsonError(diagnostic))];
		case StderrText | JsonRespectingStdout: stderrText(diagnostic);
	};
}

private function jsonError(diagnostic:Diagnostic):String {
	final hint = diagnostic.hint == null ? "" : '\n  "hint": ${haxe.Json.stringify(diagnostic.hint)},';
	return '{\n  "error": ${haxe.Json.stringify(diagnosticMessage(diagnostic))},${hint}\n  "schema_version": 1\n}\n';
}

private function stderrText(diagnostic:Diagnostic):Array<DiagnosticWrite> {
	final hint = diagnostic.hint == null ? "" : 'Hint: ${diagnostic.hint}\n';
	final error = WriteStderr('Error: ${diagnosticMessage(diagnostic)}\n${hint}');
	return diagnostic.detail == "" ? [error] : [error, WriteStderr(diagnostic.detail)];
}

/** The process exit status of `diagnostic`, from its code's exit observation. */
function diagnosticExitStatus(diagnostic:Diagnostic):Int {
	return exitStatus(diagnosticContract(diagnostic.code).exit);
}
