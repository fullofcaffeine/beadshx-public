package beadshx.diagnostic;

import beadshx.diagnostic.DiagnosticCode;
import beadshx.diagnostic.RouteId;

/**
	The error chain of a diagnostic, in the shape that upstream's Go errors
	have, so that its text is upstream's text.
**/
enum DiagnosticCause {
	/** One error's own words: upstream's, or the text of a native error. */
	CauseMessage(text:String);

	/** `fmt.Errorf("<context>: %w", cause)`. */
	CauseWrapped(context:String, cause:DiagnosticCause);

	/** `errors.Join(causes...)`: each cause on its own line, as the session's read errors join (beadshx-1emw, beadshx-8prp). */
	CauseJoined(causes:Array<DiagnosticCause>);
}

/** How a diagnostic reaches stdout and stderr; `routeIds` names the upstream routes. */
enum DiagnosticRoute {
	/** Upstream HandleError and FatalError: `Error: <message>`, then the detail, on stderr in every output mode. */
	StderrText;

	/** Upstream HandleErrorRespectJSON: a JSON error object on stdout under --json, else as `StderrText`. */
	JsonRespectingStdout;

	/** The command's own complete stderr text: `human` in text output, `json` under --json. */
	CommandOwnedStderr(human:String, json:String);
}

/**
	One expected failure, as the command application reports it (BHX-M07-06).

	Why: a bare message could not say which failure it was or how to present
	it, so each reporting helper chose a stream and an exit status by itself.
	What: a stable code (and through it the category and exit status), the
	error chain, the upstream route, upstream's hint, and any text that
	follows on stderr, such as a usage block.
	How: build one with `handleError`, `handleErrorRespectJson`,
	`handleErrorWithHintRespectJson` or `commandOwnedError`, named after the
	upstream helpers whose output they reproduce. DiagnosticPresentation
	renders it.
**/
final class Diagnostic {
	public final code:DiagnosticCode;
	public final cause:DiagnosticCause;
	public final route:DiagnosticRoute;

	/** Upstream's hint: a `Hint: ` line after the error line, or the `hint` field of the JSON error object; null for none. */
	public final hint:Null<String>;

	/** Text that a stderr presentation prints after the error and hint lines, such as a usage block; empty for none. */
	public final detail:String;

	public function new(code:DiagnosticCode, cause:DiagnosticCause, route:DiagnosticRoute, hint:Null<String>, detail:String) {
		this.code = code;
		this.cause = cause;
		this.route = route;
		this.hint = hint;
		this.detail = detail;
	}
}

/** The text of `cause`, as Go's `Error()` prints the chain. */
function causeText(cause:DiagnosticCause):String {
	return switch cause {
		case CauseMessage(text): text;
		case CauseWrapped(context, inner): '${context}: ${causeText(inner)}';
		case CauseJoined(causes): causes.map(causeText).join("\n");
	};
}

/** The message of `diagnostic`: the text of its cause chain. */
function diagnosticMessage(diagnostic:Diagnostic):String {
	return causeText(diagnostic.cause);
}

/** Upstream HandleError: `Error: <message>` on stderr in every output mode, then `detail`. */
function handleError(code:DiagnosticCode, cause:DiagnosticCause, detail:String = ""):Diagnostic {
	return new Diagnostic(code, cause, StderrText, null, detail);
}

/** Upstream HandleErrorRespectJSON: a JSON error object on stdout under --json, else `Error: <message>` on stderr. */
function handleErrorRespectJson(code:DiagnosticCode, cause:DiagnosticCause):Diagnostic {
	return new Diagnostic(code, cause, JsonRespectingStdout, null, "");
}

/** Upstream HandleErrorWithHintRespectJSON: `handleErrorRespectJson` with a `Hint: ` line, or a `hint` field under --json. */
function handleErrorWithHintRespectJson(code:DiagnosticCode, cause:DiagnosticCause, hint:String):Diagnostic {
	return new Diagnostic(code, cause, JsonRespectingStdout, hint, "");
}

/** A command's own stderr text, `human`, or `json` under --json when that differs. */
function commandOwnedError(code:DiagnosticCode, cause:DiagnosticCause, human:String, ?json:String):Diagnostic {
	return new Diagnostic(code, cause, CommandOwnedStderr(human, json == null ? human : json), null, "");
}

/** `diagnostic` presented as upstream's HandleErrorRespectJSON presents it, for a route that reports a check in its own way. */
function respectingJson(diagnostic:Diagnostic):Diagnostic {
	return new Diagnostic(diagnostic.code, diagnostic.cause, JsonRespectingStdout, diagnostic.hint, "");
}

/** `diagnostic` with `detail` after its error line, such as the usage block that cobra prints after a flag error. */
function withDetail(diagnostic:Diagnostic, detail:String):Diagnostic {
	return new Diagnostic(diagnostic.code, diagnostic.cause, diagnostic.route, diagnostic.hint, detail);
}

/** This build's refusal of a request that upstream serves ("... is not available yet ... in this build"), respecting --json. */
function unavailableInBuild(message:String):Diagnostic {
	return handleErrorRespectJson(UnavailableInBuild, CauseMessage(message));
}

/** `handleError` with a bare message, for a failure whose source is not typed yet (UnclassifiedUntypedMessage). */
function untypedError(message:String):Diagnostic {
	return handleError(UnclassifiedUntypedMessage, CauseMessage(message));
}

/** `handleErrorRespectJson` with a bare message, for a failure whose source is not typed yet. */
function untypedErrorRespectJson(message:String):Diagnostic {
	return handleErrorRespectJson(UnclassifiedUntypedMessage, CauseMessage(message));
}

/** The upstream routes, in plan.json's terms, that `route` uses across both output modes. */
function routeIds(route:DiagnosticRoute):Array<RouteId> {
	return switch route {
		case StderrText: [StderrTextRoute];
		case JsonRespectingStdout: [JsonRespectingStdoutRoute];
		case CommandOwnedStderr(human, json): human == json ? [CommandOwnedRoute] : [CommandOwnedRoute, StructuredStderrRoute];
	};
}
