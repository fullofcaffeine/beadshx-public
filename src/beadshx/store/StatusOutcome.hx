package beadshx.store;

/**
	How status's own body ended, after the store opened. Upstream reports both
	failures with HandleErrorRespectJSON (cmd/bd/status.go:79-104): a JSON
	object on stdout under --json.
**/
enum StatusOutcome {
	/** The statistics that `bd status` prints. */
	StatusAnswered(snapshot:StatusSnapshot);

	/** A store call of the command body failed. */
	StatusReadFailed(message:String);

	/** Upstream workapi.ValidateStatsAssignee refused the actor of --assigned before any store call. */
	StatusAssigneeRefused(message:String);
}
