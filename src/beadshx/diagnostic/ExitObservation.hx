package beadshx.diagnostic;

/**
	A process exit status that pinned Beads gives a failure, one per
	`exitObservations` record of compatibility/error-contracts/plan.json.

	Why: Beads reuses exit numbers (2 is a list flag conflict, the row cap or a
	sync conflict), so a code maps to the observation, which names the meaning,
	and the observation gives the number.
**/
enum ExitObservation {
	GeneralFailure;
	ListFlagConflict;
	RowCapRefusal;
	SyncConflict;
	SyncRetriesExhausted;
	SyncDirtyStuck;
	InitRemoteDivergence;
	InitLocalExists;
	InitDestroyTokenMissing;
	UpdateStaleGuard;
	ProxyChildLockHeld;
	PromptCanceled;
}

/** The id of the plan.json `exitObservations` record. */
function exitObservationId(observation:ExitObservation):String {
	return switch observation {
		case GeneralFailure: "general-failure";
		case ListFlagConflict: "list-flag-conflict";
		case RowCapRefusal: "row-cap-refusal";
		case SyncConflict: "sync-conflict";
		case SyncRetriesExhausted: "sync-retries-exhausted";
		case SyncDirtyStuck: "sync-dirty-stuck";
		case InitRemoteDivergence: "init-remote-divergence";
		case InitLocalExists: "init-local-exists";
		case InitDestroyTokenMissing: "init-destroy-token-missing";
		case UpdateStaleGuard: "update-stale-guard";
		case ProxyChildLockHeld: "proxy-child-lock-held";
		case PromptCanceled: "prompt-canceled";
	};
}

/** The process exit status of `observation`. */
function exitStatus(observation:ExitObservation):Int {
	return switch observation {
		case GeneralFailure: 1;
		case ListFlagConflict | RowCapRefusal | SyncConflict: 2;
		case SyncRetriesExhausted: 3;
		case SyncDirtyStuck: 4;
		case InitRemoteDivergence: 10;
		case InitLocalExists: 11;
		case InitDestroyTokenMissing: 12;
		case UpdateStaleGuard: 13;
		case ProxyChildLockHeld: 75;
		case PromptCanceled: 130;
	};
}
