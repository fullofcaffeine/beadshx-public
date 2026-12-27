package beadshx.cli;

import beadshx.remote.DoltRemoteRules;
import beadshx.remote.SyncLoopRules;
import beadshx.remote.SyncLoopRules.SyncConstraintViolation;
import beadshx.remote.SyncLoopRules.SyncOutcome;
import beadshx.remote.SyncLoopRules.SyncTransient;
import haxe.Json;

/** Rendered stdout and stderr streams for human `bd sync` output. */
typedef SyncHumanOutput = {
	final stdout:String;
	final stderr:String;
}

/**
	Pure target-neutral Cobra help page, JSON renderer, and human output
	formatters for `bd sync` (`cmd/bd/sync.go`, `cmd/bd/conflicts.go`,
	`beadshx-m13-04`).

	Why: isolating every help string, JSON `omitempty` / key-order rule (both
	legacy `schema_version` mode and `BD_JSON_ENVELOPE=1`), quiet suppression,
	and operator halt guidance in a pure module allows exhaustive verification
	under `--interp` unit tests with zero Go/OS dependencies.
**/
final class SyncView {
	/** Resolution hint shared with `bd conflicts` (`cmd/bd/conflicts.go:31`). */
	public static inline final CONFLICTS_RESOLVE_HINT = "Resolve with: bd conflicts resolve <issue-id> --ours|--theirs";

	/** Renders `bd sync --help` (`cmd/bd/sync.go:617-688`). */
	public static function syncHelp(globalFlags:String):String {
		return [
			"Run one full synchronization cycle against the Dolt remote.",
			"",
			"This is the loop every multi-machine beads deployment otherwise hand-rolls in",
			"shell:",
			"",
			"  1. pull from the remote",
			"  2. check for merge conflicts POSITIVELY, from the merge's own conflict rows",
			"     and from Dolt's conflict tables — never inferred from the pull's exit",
			"     status, which is not a trustworthy conflict signal in either direction",
			"  3. recompute the denormalized is_blocked flag, so dependency edges merged in",
			"     from another replica do not leave 'bd ready' stale",
			"  4. push, retrying a bounded number of times when another replica wins the",
			"     push race",
			"",
			"The repair in step 3 refuses to run while another writer has uncommitted changes",
			"to issues/dependencies. That is transient and not this sync's doing, so it is",
			"retried on the same budget as a push race rather than failing the run. A working",
			"set that is NOT transient exits 4 instead, because no amount of retrying will",
			"ever publish and only an operator can clear it. Two kinds of evidence say so:",
			"constraint violations on the dirty tables are detected positively and escalate",
			"on the very attempt that finds them; an abandoned uncommitted edit has no such",
			"positive signal, so it is only inferred once the same pending graph edits have",
			"blocked every attempt of several consecutive runs.",
			"",
			"Conflicts sync cannot resolve safely are NEVER auto-resolved: it halts before",
			"recomputing or pushing and exits 2, and repeated runs keep halting the same way",
			"until an operator resolves the divergence. (The pull underneath does auto-settle",
			"the conflict classes it can settle convergently — machine-local metadata,",
			"audit-only dependency rows, and last-write-wins on issue cells. Anything beyond",
			"those halts here.) Whether the halted merge was aborted or left live in the",
			"working set depends on the pull route, so the halt message reports which.",
			"",
			"Exit codes (a sync timer can branch on these without parsing output):",
			"",
			"  0  synced, or nothing to do",
			"  1  error (transport, auth, storage)",
			"  2  merge conflict — halted, nothing pushed, resolve it by hand",
			"  3  retries exhausted (push race, or a concurrent writer's dirty working set)",
			"     — transient, nothing pushed, retry on the next tick",
			"  4  the dirty working set is stuck, not busy: identical pending graph edits",
			"     blocked every attempt of several consecutive runs — nothing pushed, and no",
			"     later tick will publish until an operator clears it",
			"",
			"On the default-remote path, a rig with no Dolt remote yet but a git origin",
			"configured adopts that origin as its Dolt remote first, exactly as 'bd dolt push'",
			"does — so 'bd sync' works as a first-time federation bring-up step instead of",
			"reporting 'no remote' and doing nothing. Passing --remote never adopts anything.",
			"",
			"This is not 'bd federation sync', which syncs with named peer towns and takes a",
			"--strategy ours|theirs to resolve whatever conflicts it meets. 'bd sync' targets",
			"the configured remote and has no such switch: what it cannot settle, it halts on.",
			"",
			"Examples:",
			"  bd sync                        # sync with the default remote",
			"  bd sync --remote mini          # sync with a specific remote",
			"  bd sync --attempts 5           # allow more push-race retries",
			"  bd sync --json                 # machine-parseable outcome",
			"",
			"Usage:",
			"  bd sync [flags]",
			"",
			"Flags:",
			"      --attempts int    Maximum pull/push attempts before reporting a transient retry exhaustion (exit 3) (default 3)",
			"  -h, --help            help for sync",
			"      --no-adopt        Never derive a Dolt remote from git origin (also BD_NO_REMOTE_ADOPT=1)",
			"      --remote string   Sync with a specific named remote instead of the default",
			"  -y, --yes             Consent to adopting a Dolt remote derived from git origin when none is configured",
			""
		].join("\n") + "\n" + globalFlags;
	}

	/**
		Renders `SyncOutcome` as pretty JSON matching upstream `outputJSON(&syncOutcome)`
		(`cmd/bd/sync.go:69-136`, `cmd/bd/output.go:68-99`), ready for
		`ctx.writeRenderedJsonStdout`.

		- When `enveloped == false` (legacy mode): top-level and nested object keys
		  are sorted alphabetically with `"schema_version": 1` inserted.
		- When `enveloped == true` (`BD_JSON_ENVELOPE=1`): emits the inner payload in
		  exact Go struct field declaration order without `"schema_version"`, so
		  `Application.wrapJsonDocument` wraps it under `{"data": ..., "schema_version": 1}`.
	**/
	public static function renderSyncOutcomeJson(outcome:SyncOutcome, enveloped:Bool):String {
		final fields = new Array<String>();
		if (!enveloped) {
			fields.push('  "attempts": ${outcome.attempts}');
			if (outcome.conflicts.length > 0)
				fields.push('  "conflicts": ${renderStringArray(outcome.conflicts)}');
			if (outcome.conflictsLive)
				fields.push('  "conflicts_live": true');
			if (outcome.conflictsPreexisting)
				fields.push('  "conflicts_preexisting": true');
			if (outcome.constraintViolations.length > 0)
				fields.push('  "constraint_violations": ${renderViolationsArray(outcome.constraintViolations, false)}');
			if (outcome.dirtyGraphFingerprint != "")
				fields.push('  "dirty_graph_fingerprint": ${Json.stringify(outcome.dirtyGraphFingerprint)}');
			if (outcome.dirtyGraphStuckTicks != 0)
				fields.push('  "dirty_graph_stuck_ticks": ${outcome.dirtyGraphStuckTicks}');
			if (outcome.discardedPullError != "")
				fields.push('  "discarded_pull_error": ${Json.stringify(outcome.discardedPullError)}');
			if (outcome.lastPushError != "")
				fields.push('  "last_push_error": ${Json.stringify(outcome.lastPushError)}');
			if (outcome.lastRecomputeError != "")
				fields.push('  "last_recompute_error": ${Json.stringify(outcome.lastRecomputeError)}');
			if (outcome.pulled)
				fields.push('  "pulled": true');
			if (outcome.pushSkipped)
				fields.push('  "push_skipped": true');
			fields.push('  "pushed": ${outcome.pushed ? "true" : "false"}');
			fields.push('  "rows_corrected": ${outcome.rowsCorrected}');
			fields.push('  "schema_version": 1');
			fields.push('  "status": ${Json.stringify(outcome.status)}');
			if (outcome.transients.length > 0)
				fields.push('  "transients": ${renderTransientsArray(outcome.transients, false)}');
		} else {
			// Exact Go struct declaration order of `syncOutcome` for `BD_JSON_ENVELOPE=1`.
			fields.push('  "status": ${Json.stringify(outcome.status)}');
			fields.push('  "attempts": ${outcome.attempts}');
			if (outcome.conflicts.length > 0)
				fields.push('  "conflicts": ${renderStringArray(outcome.conflicts)}');
			if (outcome.conflictsPreexisting)
				fields.push('  "conflicts_preexisting": true');
			if (outcome.conflictsLive)
				fields.push('  "conflicts_live": true');
			fields.push('  "rows_corrected": ${outcome.rowsCorrected}');
			if (outcome.pulled)
				fields.push('  "pulled": true');
			fields.push('  "pushed": ${outcome.pushed ? "true" : "false"}');
			if (outcome.pushSkipped)
				fields.push('  "push_skipped": true');
			if (outcome.lastPushError != "")
				fields.push('  "last_push_error": ${Json.stringify(outcome.lastPushError)}');
			if (outcome.lastRecomputeError != "")
				fields.push('  "last_recompute_error": ${Json.stringify(outcome.lastRecomputeError)}');
			if (outcome.discardedPullError != "")
				fields.push('  "discarded_pull_error": ${Json.stringify(outcome.discardedPullError)}');
			if (outcome.transients.length > 0)
				fields.push('  "transients": ${renderTransientsArray(outcome.transients, true)}');
			if (outcome.dirtyGraphFingerprint != "")
				fields.push('  "dirty_graph_fingerprint": ${Json.stringify(outcome.dirtyGraphFingerprint)}');
			if (outcome.dirtyGraphStuckTicks != 0)
				fields.push('  "dirty_graph_stuck_ticks": ${outcome.dirtyGraphStuckTicks}');
			if (outcome.constraintViolations.length > 0)
				fields.push('  "constraint_violations": ${renderViolationsArray(outcome.constraintViolations, true)}');
		}
		return '{\n${fields.join(",\n")}\n}\n';
	}

	/** Renders the human stdout output when `dolt.local-only=true` (`cmd/bd/sync.go:717-718`). */
	public static function renderLocalOnlyHuman():String {
		return "Remote sync is disabled for this project (dolt.local-only=true).\n" + "To re-enable remote sync: bd config unset dolt.local-only\n";
	}

	/** Renders the stdout notice when git origin was adopted as Dolt remote `origin` (`cmd/bd/sync.go:767`). */
	public static function renderAdoptedNoticeHuman():String {
		return "sync: configured Dolt remote origin from git origin.\n";
	}

	/** Renders one per-step human progress line (`cmd/bd/sync.go:815`). */
	public static function renderProgressLine(step:String):String {
		return 'sync: ${step}\n';
	}

	/**
		Renders human stdout/stderr for a completed `runSyncLoop` outcome
		(`printSyncOutcome`, `cmd/bd/sync.go:1202-1233`).

		Note: `-q/--quiet` suppresses ONLY the success path (`ok`), never error
		outcomes (`conflict`, `retries-exhausted`, `dirty-stuck`).
	**/
	public static function renderSyncOutcomeHuman(outcome:SyncOutcome, noPush:Bool, quiet:Bool):SyncHumanOutput {
		return switch outcome.status {
			case SyncLoopRules.STATUS_CONFLICT:
				{stdout: "", stderr: syncConflictMessage(outcome).join("\n") + "\n"};
			case SyncLoopRules.STATUS_RETRIES_EXHAUSTED:
				{stdout: "", stderr: syncRetriesExhaustedMessage(outcome).join("\n") + "\n"};
			case SyncLoopRules.STATUS_DIRTY_STUCK:
				{stdout: "", stderr: syncStuckMessage(outcome).join("\n") + "\n"};
			case _:
				if (quiet) {
					{stdout: "", stderr: ""};
				} else {
					final lines = new Array<String>();
					if (outcome.rowsCorrected > 0)
						lines.push('Recomputed is_blocked: ${outcome.rowsCorrected} row(s) corrected.');
					if (noPush)
						lines.push("Sync complete (push skipped: rig is local-only, no-push: true).");
					else
						lines.push("Sync complete.");
					{stdout: lines.join("\n") + "\n", stderr: ""};
				}
		};
	}

	/**
		Renders operator-facing halt lines for exit 2 (`syncConflictMessage`,
		`cmd/bd/sync.go:926-991`).
	**/
	public static function syncConflictMessage(out:SyncOutcome):Array<String> {
		final lines = ["Error: merge conflict — sync halted, nothing pushed."];
		for (table in out.conflicts)
			lines.push('  conflicted table: ${table}');
		lines.push("Conflicts sync cannot resolve safely are never auto-resolved.");

		if (out.conflictsPreexisting) {
			lines.push("This replica was ALREADY in a conflicted state before this run: the conflict rows");
			lines.push("above are live in the working set, left by an earlier halted sync or a hand-run");
			lines.push("merge. Nothing was pulled, merged, or pushed this run. Resolve the live conflict");
			lines.push("before sync can make progress — Dolt refuses to merge over an unresolved one.");
			lines.push("Inspect with: bd conflicts list / bd conflicts show");
			lines.push(CONFLICTS_RESOLVE_HINT);
		} else if (out.conflictsLive) {
			lines.push("The conflict rows above are LIVE in the working set — this pull route leaves them");
			lines.push("in place for you rather than aborting. The database is conflicted right now, and");
			lines.push("Dolt will refuse to merge over it, so every later sync halts here until you resolve");
			lines.push("it. Nothing was pushed.");
			lines.push("Inspect with: bd conflicts list / bd conflicts show");
			lines.push(CONFLICTS_RESOLVE_HINT);
		} else {
			lines.push("The conflicted merge was aborted and the working set restored, so no local work was");
			lines.push("lost — and sync will keep halting here, unchanged, until an operator resolves the");
			lines.push("divergence between this replica and the remote. Nothing is lost by waiting.");
			lines.push("'bd conflicts list' will show nothing right now — this pull route restores the working");
			lines.push("set instead of leaving conflicts live for it. The same conflict recurs on every retry");
			lines.push("until the two histories are reconciled by hand (see 'bd vc merge --help' for a route");
			lines.push("that leaves conflicts live and resolvable instead of aborting).");
		}

		if (out.pulled) {
			lines.push("Note: an earlier attempt in this run completed its pull and is_blocked repair before");
			lines.push("losing the push race; the retry is what conflicted. That earlier work remains in the");
			lines.push("local database and has NOT been published.");
		}
		if (out.lastRecomputeError != "") {
			lines.push("Note: an earlier attempt in this run completed its pull but its is_blocked repair was");
			lines.push("blocked by a dirty working set, so it retried. Anything that pull merged is in the local");
			lines.push("database, is NOT repaired, and has NOT been published.");
		}
		if (out.discardedPullError != "") {
			lines.push("Note: this run's pull also failed with an error unrelated to the conflict above:");
			lines.push('  pull error: ${out.discardedPullError}');
			lines.push("That failure is reported here only — resolving the conflict will not fix it.");
		}
		return lines;
	}

	/**
		Renders operator-facing lines for exit 3 (`syncRetriesExhaustedMessage`,
		`cmd/bd/sync.go:1001-1022`).
	**/
	public static function syncRetriesExhaustedMessage(out:SyncOutcome):Array<String> {
		if (out.lastRecomputeError != "") {
			final lines = [
				'Error: is_blocked repair kept finding a dirty working set after ${out.attempts} attempt(s).',
				'  last recompute error: ${out.lastRecomputeError}',
				"Another writer has uncommitted changes to issues/dependencies on this replica, and the",
				"repair refuses to derive is_blocked from a graph it cannot commit. Nothing was pushed.",
				"This is transient — retry on the next tick, or commit/discard the pending changes.",
				"If it is NOT transient (a table left dirty by constraint violations never clears), the",
				"next few runs will see the identical pending edits and escalate to exit 4 rather than",
				"reporting this forever."
			];
			return lines.concat(syncMixedTransientNote(out));
		}
		final lines = ['Error: push-race retries exhausted after ${out.attempts} attempt(s).'];
		if (out.lastPushError != "")
			lines.push('  last push error: ${out.lastPushError}');
		lines.push("This is transient — another replica kept winning the race. Retry on the next tick, or raise --attempts.");
		return lines.concat(syncMixedTransientNote(out));
	}

	/**
		Renders the mixed-transient note appended when a run hit both push-race
		and dirty-graph transients (`syncMixedTransientNote`, `cmd/bd/sync.go:1030-1039`).
	**/
	public static function syncMixedTransientNote(out:SyncOutcome):Array<String> {
		if (!SyncLoopRules.sawTransient(out, SyncLoopRules.TRANSIENT_PUSH_RACE)
			|| !SyncLoopRules.sawTransient(out, SyncLoopRules.TRANSIENT_DIRTY_GRAPH)) {
			return [];
		}
		return [
			"Note: this run hit BOTH transient conditions — a lost push race and a dirty working set.",
			"The report above names what the final attempt failed on; --json lists every attempt under",
			"\"transients\"."
		];
	}

	/**
		Renders operator-facing lines for exit 4 (`syncStuckMessage`,
		`cmd/bd/sync.go:1054-1094`).
	**/
	public static function syncStuckMessage(out:SyncOutcome):Array<String> {
		if (out.constraintViolations.length > 0) {
			final lines = [
				"Error: the is_blocked repair is blocked by constraint violations no writer will ever commit."
			];
			for (v in out.constraintViolations)
				lines.push('  constraint violation: ${v.table} (${v.count} row(s))');
			if (out.lastRecomputeError != "")
				lines.push('  last recompute error: ${out.lastRecomputeError}');
			lines.push("A constraint violation is not something any commit resolves — the auto-repair path already");
			lines.push("declined it, so retrying can never publish. Resolve it by hand, then the next tick syncs");
			lines.push("normally:");
			lines.push("  bd vc status                 # what is dirty");
			lines.push("  bd conflicts list            # constraint violations / conflicts holding it dirty");
			lines.push("  bd vc commit -m '...'        # commit the pending changes, if they are wanted");
			lines.push("Nothing was pushed. This exit is deliberately distinct from exit 3 so a sync timer can page");
			lines.push("instead of retrying forever.");
			return lines.concat(syncMixedTransientNote(out));
		}
		final lines = [
			'Error: the is_blocked repair has been blocked by the SAME pending graph edits for ${out.dirtyGraphStuckTicks} consecutive sync run(s).'
		];
		if (out.lastRecomputeError != "")
			lines.push('  last recompute error: ${out.lastRecomputeError}');
		lines.push("Nothing is advancing: every attempt saw an identical set of uncommitted changes to");
		lines.push("issues/dependencies, so this is not a concurrent writer that is about to commit. Retrying");
		lines.push("cannot publish — the repair refuses to derive is_blocked from a graph it cannot commit, so");
		lines.push("local commits stay unpublished until an operator clears the working set.");
		lines.push("Resolve it by hand, then the next tick syncs normally:");
		lines.push("  bd vc status                 # what is dirty");
		lines.push("  bd conflicts list            # constraint violations / conflicts holding it dirty");
		lines.push("  bd vc commit -m '...'        # commit the pending changes, if they are wanted");
		lines.push("Nothing was pushed. This exit is deliberately distinct from exit 3 so a sync timer can page");
		lines.push("instead of retrying forever.");
		return lines.concat(syncMixedTransientNote(out));
	}

	/**
		Renders stderr recovery guidance after a hard sync error in human mode
		(`printSyncErrorGuidance`, `cmd/bd/sync.go:906-917`).
	**/
	public static function renderSyncErrorGuidance(remote:String, errMsg:String):String {
		if (DoltRemoteRules.isAncestorPkMismatchError(errMsg))
			return DoltView.renderAncestorPkMismatchGuidance(DoltRemoteRules.ancestorPkMismatchTable(errMsg));
		if (SyncLoopRules.isSyncDivergedHistoryErr(errMsg))
			return DoltView.renderDivergedHistoryGuidance();
		if (remote != "" && SyncLoopRules.isSyncRemoteNotFoundErr(errMsg))
			return DoltView.renderNamedRemoteNotFoundGuidance(remote);
		return "";
	}

	static function renderStringArray(items:Array<String>):String {
		final rendered = [for (item in items) '    ${Json.stringify(item)}'];
		return '[\n${rendered.join(",\n")}\n  ]';
	}

	static function renderTransientsArray(items:Array<SyncTransient>, structOrder:Bool):String {
		final objs = new Array<String>();
		for (t in items) {
			final f = new Array<String>();
			if (!structOrder) {
				f.push('      "attempt": ${t.attempt}');
				if (t.error != "")
					f.push('      "error": ${Json.stringify(t.error)}');
				f.push('      "kind": ${Json.stringify(t.kind)}');
			} else {
				f.push('      "attempt": ${t.attempt}');
				f.push('      "kind": ${Json.stringify(t.kind)}');
				if (t.error != "")
					f.push('      "error": ${Json.stringify(t.error)}');
			}
			objs.push('    {\n${f.join(",\n")}\n    }');
		}
		return '[\n${objs.join(",\n")}\n  ]';
	}

	static function renderViolationsArray(items:Array<SyncConstraintViolation>, structOrder:Bool):String {
		final objs = new Array<String>();
		for (v in items) {
			final f = if (!structOrder) {
				['      "count": ${v.count}', '      "table": ${Json.stringify(v.table)}'];
			} else {
				['      "table": ${Json.stringify(v.table)}', '      "count": ${v.count}'];
			};
			objs.push('    {\n${f.join(",\n")}\n    }');
		}
		return '[\n${objs.join(",\n")}\n  ]';
	}
}
