package beadshx.diagnostic;

/**
	How upstream routes a diagnostic to stdout and stderr, one per
	`diagnosticRoutes` record of compatibility/error-contracts/plan.json.
**/
enum RouteId {
	/** HandleError and FatalError: `Error: <message>` on stderr, also under --json. */
	StderrTextRoute;

	/** HandleErrorRespectJSON: a JSON error object on stdout under --json, else stderr text. */
	JsonRespectingStdoutRoute;

	/** HandleErrorWithHint: the error and its hint on stderr, as JSON under --json. */
	HintOnStderrRoute;

	/** A JSON error document on stderr under --json, such as the schema-skew error. */
	StructuredStderrRoute;

	/** SilentExit: the exit status alone. */
	SilentExitRoute;

	/** The command prints its own text, such as the stale-binary block. */
	CommandOwnedRoute;
}

/** The id of the plan.json `diagnosticRoutes` record. */
function routeIdText(route:RouteId):String {
	return switch route {
		case StderrTextRoute: "stderr-text";
		case JsonRespectingStdoutRoute: "json-respecting-stdout";
		case HintOnStderrRoute: "hint-on-stderr";
		case StructuredStderrRoute: "structured-stderr";
		case SilentExitRoute: "silent-exit";
		case CommandOwnedRoute: "command-owned";
	};
}
