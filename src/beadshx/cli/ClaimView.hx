package beadshx.cli;

import haxe.Json;

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final UNCLAIM_ROUTE_UNAVAILABLE = "unclaim is not available yet for server-mode or proxied workspaces in this build";

/** Upstream `cmd/bd/unclaim.go:59` refusal for an explicitly empty `--if-assignee ""`. */
final UNCLAIM_EMPTY_IF_ASSIGNEE = "--if-assignee requires a non-empty assignee; it releases the issue only while that assignee still holds it";

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final UPDATE_CLAIM_ROUTE_UNAVAILABLE = "update is not available yet for server-mode or proxied workspaces in this build";

/** Server and proxied writes stay refused in M09 (ADR 0009). */
final READY_CLAIM_ROUTE_UNAVAILABLE = "ready --claim is not available yet for server-mode or proxied workspaces in this build";

/** General field updates are tracked by beadshx-m09-05; M09-04 ports `update --claim`. */
final UPDATE_NON_CLAIM_UNAVAILABLE = "update without --claim is not available yet in this build";

/** One failed issue in `bd update [id...] --claim`. */
typedef UpdateClaimFailure = {
	final id:String;
	final action:String;
	final message:String;
}

/** Upstream `bd unclaim --help` text. */
function unclaimHelp(globalFlags:String):String {
	return [
		"Release a claimed issue by clearing the assignee and resetting status to 'open'.",
		"",
		"Use this when an agent crashes mid-work or you need to abandon a claimed task.",
		"The issue becomes available for re-claiming by other agents.",
		"",
		"Only the current assignee can release its own claim. Releasing another",
		"actor's claim requires --force and should be coordinated with the holder",
		"first — their claim may be live even if the issue looks idle. Prefer",
		"letting lease expiry reclaim genuinely abandoned work.",
		"",
		"With --if-assignee, the release is an atomic compare-and-swap (the inverse of",
		"claim): the issue is released only while it is still assigned to the given",
		"assignee. If the holder differs — e.g. the claim was already reclaimed and",
		"re-taken by another worker — nothing is changed and bd exits nonzero with an",
		"error naming the current holder. Use this from supervisors that must return a",
		"specific worker's issue without ever clobbering someone else's live claim.",
		"--if-assignee requires a non-empty assignee and cannot be combined with --force",
		"(they encode contradictory intent).",
		"",
		"Exit status: 0 when every issue was released; 1 when any release failed",
		"(including an --if-assignee mismatch).",
		"",
		"Examples:",
		"  bd unclaim bd-123",
		"  bd unclaim bd-123 --reason \"Agent crashed\"",
		"  bd unclaim bd-123 bd-456",
		"  bd unclaim bd-123 --if-assignee worker-7   # only if still held by worker-7",
		"",
		"Usage:",
		"  bd unclaim [id...] [flags]",
		"",
		"Flags:",
		"      --force                Release the claim even if held by a different actor (admin/reaper use)",
		"  -h, --help                 help for unclaim",
		"      --if-assignee string   Only release if still assigned to this assignee (atomic compare-and-swap; exits nonzero without changing the issue when the holder differs)",
		"  -r, --reason string        Reason for unclaiming",
		"",
		globalFlags
	].join("\n");
}

/** Upstream `bd update --help` text. */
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

/** Upstream `bd unclaim` human confirmation line (`cmd/bd/unclaim.go`). */
function renderUnclaimHuman(issueId:String, reason:String, styles:TerminalStyles):String {
	final check = styles.renderPass("✓");
	return reason != "" ? '${check} Unclaimed ${issueId}: ${reason}\n' : '${check} Unclaimed ${issueId}\n';
}

/** Upstream `bd update --claim` human confirmation line (`cmd/bd/update.go`). */
function renderUpdateClaimHuman(issueId:String, title:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Updated issue: ${issueId} — ${title}\n';
}

/** Upstream `bd ready --claim` human confirmation line (`cmd/bd/ready.go`). */
function renderReadyClaimHuman(issueId:String, title:String, styles:TerminalStyles):String {
	return '${styles.renderPass("✓")} Claimed issue: ${issueId} — ${title}\n';
}

/** Upstream `bd ready --claim` empty-front message (`cmd/bd/ready.go`). */
function renderReadyClaimEmptyHuman(styles:TerminalStyles):String {
	return '\n${styles.renderWarn("○")} No ready work to claim\n\n';
}

/** Upstream `bd update` partial/total failure summary in human mode (`cmd/bd/update.go`). */
function renderUpdateFailuresHuman(failures:Array<UpdateClaimFailure>, total:Int):String {
	final rendered = new StringBuf();
	rendered.add('Error: ${failures.length} of ${total} issues failed to update\n');
	for (entry in failures)
		rendered.add('  ${entry.id}: ${entry.action}: ${entry.message}\n');
	return rendered.toString();
}

/** Upstream `bd update --json` failure payload written to stderr (`cmd/bd/update.go:867-875`). */
function renderUpdateFailuresJson(failures:Array<UpdateClaimFailure>, total:Int, envelope:Bool = false):String {
	final summary = '${failures.length} of ${total} issues failed to update';
	final items = new Array<String>();
	for (entry in failures)
		items.push('{"id":${Json.stringify(entry.id)},"error":${Json.stringify('${entry.action}: ${entry.message}')}}');
	final core = '"error":${Json.stringify(summary)},"failed":[${items.join(",")}]';
	return envelope ? '{"data":{$core},"schema_version":1}\n' : '{$core,"schema_version":1}\n';
}
