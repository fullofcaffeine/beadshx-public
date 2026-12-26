package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.ReclaimRules.ReclaimedLease;
import beadshx.store.StoreResult;
import haxe.Json;

/** Server and proxied writes stay refused in this build (ADR 0009). */
final ASSIGN_ROUTE_UNAVAILABLE = "assign is not available yet for server-mode or proxied workspaces in this build";

final PRIORITY_ROUTE_UNAVAILABLE = "priority is not available yet for server-mode or proxied workspaces in this build";
final DEFER_ROUTE_UNAVAILABLE = "defer is not available yet for server-mode or proxied workspaces in this build";
final UNDEFER_ROUTE_UNAVAILABLE = "undefer is not available yet for server-mode or proxied workspaces in this build";
final RECLAIM_ROUTE_UNAVAILABLE = "reclaim is not available yet for server-mode or proxied workspaces in this build";

/**
	Upstream `bd assign --help` text, matching `bd-upstream assign --help`
	byte-for-byte (`cmd/bd/assign.go:12-28,119`).
**/
function assignHelp(globalFlags:String):String {
	return [
		"Assign an issue to someone.",
		"",
		"Shorthand for 'bd update <id> --assignee <name>'.",
		"",
		"Refuses to overwrite another actor's live in_progress claim without --force",
		"(bd-98s5c); issues assigned to a claim.pools alias are exempt, matching",
		"--claim. For a holder-aware transfer prefer",
		"'bd update <id> --if-assignee <holder> -a <new>'.",
		"",
		"Examples:",
		"  bd assign bd-123 alice",
		"  bd assign bd-123 \"\"      # unassign",
		"",
		"Usage:",
		"  bd assign <id> <name> [flags]",
		"",
		"Flags:",
		"      --force   Allow overwriting another actor's live in_progress claim (use only for abandoned claims — crashed agent, expired lease; prefer bd reclaim)",
		"  -h, --help    help for assign",
		"",
		globalFlags
	].join("\n");
}

/**
	Upstream `bd priority --help` text, matching `bd-upstream priority --help`
	byte-for-byte (`cmd/bd/priority.go:12-30`).
**/
function priorityHelp(globalFlags:String):String {
	return [
		"Set the priority of an issue.",
		"",
		"Shorthand for 'bd update <id> --priority <n>'.",
		"",
		"Priority levels:",
		"  0 - Critical (security, data loss, broken builds)",
		"  1 - High (major features, important bugs)",
		"  2 - Medium (default)",
		"  3 - Low (polish, optimization)",
		"  4 - Backlog (future ideas)",
		"",
		"Examples:",
		"  bd priority bd-123 0    # Critical",
		"  bd priority bd-123 2    # Medium",
		"",
		"Usage:",
		"  bd priority <id> <n> [flags]",
		"",
		"Flags:",
		"  -h, --help   help for priority",
		"",
		globalFlags
	].join("\n");
}

/**
	Upstream `bd defer --help` text, matching `bd-upstream defer --help`
	byte-for-byte (`cmd/bd/defer.go:17-39,149-150`).
**/
function deferHelp(globalFlags:String):String {
	return [
		"Defer issues to put them on ice for later.",
		"",
		"Deferred issues are deliberately set aside - not blocked by anything specific,",
		"just postponed for future consideration. Unlike blocked issues, there's no",
		"dependency keeping them from being worked. Unlike closed issues, they will",
		"be revisited.",
		"",
		"Deferred issues don't show in 'bd ready' but remain visible in 'bd list'.",
		"",
		"A defer WITH a date is a snooze: once --until passes, the next ready-front",
		"read returns the issue to open automatically (same shape as 'bd undefer').",
		"A defer WITHOUT a date is the indefinite icebox: it stays deferred until",
		"someone runs 'bd undefer'.",
		"",
		"Examples:",
		"  bd defer bd-abc                  # Icebox indefinitely (until bd undefer)",
		"  bd defer bd-abc --until=tomorrow # Snooze: auto-wakes once the date passes",
		"  bd defer bd-abc --reason=\"waiting on API access\"",
		"  bd defer bd-abc bd-def           # Defer multiple issues",
		"",
		"Usage:",
		"  bd defer [id...] [flags]",
		"",
		"Flags:",
		"  -h, --help            help for defer",
		"      --reason string   Record why this issue is being deferred (appended to notes)",
		"      --until string    Defer until specific time (e.g., +1h, tomorrow, next monday)",
		"",
		globalFlags
	].join("\n");
}

/**
	Upstream `bd undefer --help` text, matching `bd-upstream undefer --help`
	byte-for-byte (`cmd/bd/undefer.go:14-25`).
**/
function undeferHelp(globalFlags:String):String {
	return [
		"Undefer issues to restore them to open status.",
		"",
		"This brings issues back from the icebox so they can be worked on again.",
		"Issues will appear in 'bd ready' if they have no blockers.",
		"",
		"Examples:",
		"  bd undefer bd-abc        # Undefer a single issue",
		"  bd undefer bd-abc bd-def # Undefer multiple issues",
		"",
		"Usage:",
		"  bd undefer [id...] [flags]",
		"",
		"Flags:",
		"  -h, --help   help for undefer",
		"",
		globalFlags
	].join("\n");
}

/**
	Upstream `bd reclaim --help` text, matching `bd-upstream reclaim --help`
	byte-for-byte (`cmd/bd/reclaim.go:16-75,156-164,223-225`).
**/
function reclaimHelp(globalFlags:String):String {
	return [
		"Revert in_progress issues whose lease has gone stale back to ready.",
		"",
		"When a worker claims an issue it takes a lease that expires after a TTL, kept",
		"alive by 'bd heartbeat'. A worker that dies stops heartbeating, so its lease",
		"expires and its issue would otherwise stay in_progress forever. reclaim is the",
		"reaper: it finds in_progress issues whose lease expired more than --older-than",
		"ago, clears the assignee, and sets them back to open so another worker can",
		"claim them. The previous owner's stale lease is recorded as a recovery event.",
		"",
		"--older-than is a grace window past lease expiry: only leases that expired at",
		"least this long ago are reclaimed, so a worker briefly paused (GC, clock skew)",
		"is not robbed of live work. Run it from a supervisor on a timer with a window",
		"of roughly 2× the claim TTL.",
		"",
		"By default reclaim covers every stale lease THIS replica granted. The scope",
		"filters below narrow it further, using the same label surface claiming is",
		"scoped by (--label / --label-any / --exclude-label), plus --assignee and --id.",
		"Filters AND-combine and never widen the set: a reclaimed lease must still be",
		"stale.",
		"",
		"Replicas and leases (federated deployments)",
		"-------------------------------------------",
		"A lease is only meaningful on the replica that granted it. Every other",
		"replica's view of the holder's liveness is stale by up to one sync interval,",
		"so a reaper elsewhere can revert a unit that is very much alive over there.",
		"reclaim therefore records the granting replica on each lease and SKIPS a lease",
		"another replica granted, naming it on stderr. Reap it where it was granted; use",
		"--any-replica only when that replica is permanently gone (or when this node was",
		"renamed and its own old leases now look foreign).",
		"",
		"Two invariants the guard cannot enforce for you:",
		"",
		"  grace window > sync interval, and lease TTL > sync interval.",
		"",
		"A TTL or grace shorter than the cadence at which replicas exchange state is",
		"meaningless across the bridge — the remote view is a full interval old by",
		"construction. Raise the TTL/grace above the sync interval, never the reverse.",
		"The guard is opt-in: set BEADS_NODE_ID, or run 'bd config set node_id <name>'",
		"(which writes the per-machine ~/.config/bd/config.yaml — never commit a node_id",
		"to the git-tracked .beads/config.yaml, or every clone reads the same name and",
		"the guard goes armed-but-inert). One id per STORE, not per host: machines that",
		"are clients of the same dolt sql-server are ONE replica and must share one value",
		"or leave it unset. There is no hostname fallback — the hostname names the client",
		"process's machine, not the store — so an unnamed deployment keeps the old,",
		"unguarded behavior instead of stranding its own work.",
		"",
		"Examples:",
		"  bd reclaim                       # default grace window (2× the lease TTL)",
		"  bd reclaim --older-than 10m      # reclaim leases expired >10m ago",
		"  bd reclaim --older-than 0s       # reclaim every currently-expired lease",
		"  bd reclaim --label lane-a        # only this machine's claim partition",
		"  bd reclaim --label-any lane-a,lane-b --exclude-label pinned",
		"  bd reclaim --assignee zelda --assignee epona   # only these workers' leases",
		"  bd reclaim --id wy-abc --id wy-def             # exactly these issues",
		"  bd reclaim --any-replica         # also reap leases granted by a departed replica",
		"",
		"Usage:",
		"  bd reclaim [flags]",
		"",
		"Flags:",
		"      --any-replica             Also reclaim leases granted by ANOTHER replica (unsafe unless that replica is gone; see 'Replicas and leases')",
		"  -a, --assignee strings        Only reclaim leases held by these assignees (repeatable)",
		"      --exclude-label strings   Never reclaim issues carrying ANY of these labels",
		"  -h, --help                    help for reclaim",
		"      --id strings              Only reclaim these issue IDs (repeatable)",
		"  -l, --label strings           Only reclaim issues with ALL these labels (AND). Can combine with --label-any",
		"      --label-any strings       Only reclaim issues with AT LEAST ONE of these labels (OR). Can combine with --label",
		"      --older-than duration     Only reclaim leases that expired at least this long ago (grace window) (default 10m0s)",
		"",
		globalFlags
	].join("\n");
}

/** Upstream `bd assign` human confirmation line (`cmd/bd/assign.go:108-112`). */
function renderAssignHuman(feedbackId:String, assignee:String, styles:TerminalStyles):String {
	final check = styles.renderPass("✓");
	if (assignee == "")
		return '${check} Unassigned ${feedbackId}\n';
	return '${check} Assigned ${feedbackId} to ${assignee}\n';
}

/** Upstream `bd priority` human confirmation line (`cmd/bd/priority.go:104`). */
function renderPriorityHuman(feedbackId:String, priority:Int, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Set priority of ${feedbackId} to P${priority}\n';
}

/** Upstream `validation.ValidatePriority` error message (`internal/validation/bead.go:50`). */
function invalidPriorityMessage(rawPriority:String, quote:String->String):String {
	return 'invalid priority ${quote(rawPriority)} (expected 0-4 or P0-P4, not words like high/medium/low)';
}

/** Upstream `bd defer --until` parse error message (`cmd/bd/defer.go:55`). */
function invalidDeferUntilMessage(rawUntil:String, quote:String->String):String {
	return 'invalid --until format ${quote(rawUntil)}. Examples: +1h, tomorrow, next monday, 2025-01-15';
}

/**
	Upstream `bd defer --reason` validation (`cmd/bd/defer.go:64-68`):
	trims whitespace and rejects an explicitly supplied empty or blank reason.
**/
function validateDeferReason(reasonSet:Bool, rawReason:String):StoreResult<String> {
	final trimmed = goTrimSpace(rawReason);
	if (reasonSet && trimmed == "")
		return Failure("reason cannot be empty");
	return Success(trimmed);
}

/** Upstream `bd defer` past-date stderr warning (`cmd/bd/defer.go:58-60`). */
function renderDeferPastWarning(localDisplay:String, styles:TerminalStyles, quote:String->String):String {
	return '${styles.renderWarn("!")} Defer date ${quote(localDisplay)} is in the past. Issue will appear in bd ready immediately.\n'
		+ '  Did you mean a future date? Use --until=+1h or --until=tomorrow\n';
}

/** Upstream `bd defer` human confirmation line (`cmd/bd/defer.go:130`). */
function renderDeferHuman(issueId:String, styles:TerminalStyles):String {
	return '${styles.renderAccent("*")} Deferred ${issueId}\n';
}

/** Upstream `bd undefer` non-deferred stderr notice (`cmd/bd/undefer.go:68`). */
function renderUndeferNotDeferredStderr(issueId:String, status:String):String {
	return '${issueId} is not deferred (status: ${status})\n';
}

/** Upstream `bd undefer` human confirmation line (`cmd/bd/undefer.go:88`). */
function renderUndeferHuman(issueId:String, styles:TerminalStyles):String {
	return '${styles.renderPass("*")} Undeferred ${issueId} (now open)\n';
}

/** Upstream `renderReclaim` human output (`cmd/bd/reclaim.go:133-149`). */
function renderReclaimHuman(reclaimed:Array<ReclaimedLease>, scoped:Bool, styles:TerminalStyles):String {
	final check = styles.renderPass("✓");
	if (reclaimed.length == 0) {
		if (scoped)
			return '${check} No stale leases to reclaim in the filtered scope\n';
		return '${check} No stale leases to reclaim\n';
	}
	final buf = new StringBuf();
	buf.add('${check} Reclaimed ${reclaimed.length} stale-lease issue(s):\n');
	for (entry in reclaimed) {
		final owner = entry.previousOwner == "" ? "(unassigned)" : entry.previousOwner;
		buf.add('  ${entry.id} (was held by ${owner})\n');
	}
	return buf.toString();
}

/**
	Upstream `renderReclaim` JSON payload (`cmd/bd/reclaim.go:124-131`):
	renders `count`, `reclaimed` (`null` when empty, matching Go's nil slice
	return from `ReclaimExpiredLeasesInTx`, or an indented array of
	`{"id", "previous_owner"}`), `schema_version`, and `scoped` in Go map key
	order so `Application.writeRenderedJsonStdout` produces byte-exact bare and
	`BD_JSON_ENVELOPE=1` output.
**/
function renderReclaimJson(reclaimed:Array<ReclaimedLease>, scoped:Bool):String {
	final lines = new Array<String>();
	lines.push("{");
	lines.push('  "count": ${reclaimed.length},');
	if (reclaimed.length == 0) {
		lines.push('  "reclaimed": null,');
	} else {
		lines.push('  "reclaimed": [');
		for (index in 0...reclaimed.length) {
			final entry = reclaimed[index];
			lines.push('    {');
			lines.push('      "id": ${Json.stringify(entry.id)},');
			lines.push('      "previous_owner": ${Json.stringify(entry.previousOwner)}');
			lines.push(index == reclaimed.length - 1 ? '    }' : '    },');
		}
		lines.push('  ],');
	}
	lines.push('  "schema_version": 1,');
	lines.push('  "scoped": ${scoped ? "true" : "false"}');
	lines.push("}");
	return lines.join("\n") + "\n";
}
