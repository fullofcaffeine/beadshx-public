package beadshx.store;

import beadshx.store.CustomConfig.CustomStatus;
import beadshx.store.CustomConfig.goTrimSpace;
import haxe.Int64;

/**
	Which storage plane a bulk closed-bead sweep targets (`issueops.SweepTier`).
	The two planes are disjoint: `bd purge` sweeps ephemeral wisps, while
	`bd prune` sweeps durable non-ephemeral issues.
**/
enum SweepTier {
	/** Closed ephemeral wisps (`bd purge`). */
	SweepEphemeral;

	/** Closed durable non-ephemeral issues (`bd prune`). */
	SweepDurable;
}

/** Result of parsing a human duration flag (`--older-than` on `purge`/`prune`). */
enum DurationParseOutcome {
	/** Parsed positive duration expressed in whole days. */
	DurationDays(days:Int);

	/** Rejected duration input with upstream's exact reason text. */
	DurationError(message:String);
}

/** Result of matching an ID against a `filepath.Match`-style glob pattern. */
enum GlobMatchOutcome {
	/** Pattern was valid and `matched` reports whether the subject matched. */
	GlobResult(matched:Bool);

	/** Pattern syntax was invalid (`filepath.ErrBadPattern`). */
	GlobSyntaxError(message:String);
}

/**
	Minimal candidate row inspected by sweep and GC decay filtering.

	Pure target-neutral representation using `haxe.Int64` UTC epoch
	milliseconds so every filtering rule can run identically under `--interp`
	and compiled Go binaries.
**/
typedef SweepCandidate = {
	final id:String;
	final status:String;
	final pinned:Bool;
	final hasClosedAt:Bool;
	final closedAtMs:Int64;
	final priority:Int;
	final createdAtMs:Int64;
}

/** Counters of candidates skipped during sweep filtering and reference scans (`issueops.SweepSkips`). */
typedef SweepSkips = {
	final pinned:Int;
	final referenced:Int;
	final unreadable:Int;
	final notClosed:Int;
	final unknownClosedAt:Int;
	final closedAtOrAfterCutoff:Int;
}

/** Surviving candidates and skip counts produced by `filterSweepCandidates`. */
typedef SweepFilterResult = {
	final kept:Array<SweepCandidate>;
	final skips:SweepSkips;
}

/** Surviving candidates and bounded referenced-ID sample produced by `partitionSweepReferenced`. */
typedef SweepReferencedPartition = {
	final kept:Array<SweepCandidate>;
	final referencedCount:Int;
	final sample:Array<String>;
}

/** Result of running a single-transaction sweep (`issueops.SweepResult`). */
typedef SweepResultData = {
	final dryRun:Bool;
	final swept:Int;
	final dependencies:Int;
	final labels:Int;
	final events:Int;
	final skips:SweepSkips;
	final referencedIds:Array<String>;
}

/** One entry read from `dolt_log` (`storage.CommitInfo`). */
typedef DoltCommitLogEntry = {
	final hash:String;
	final author:String;
	final email:String;
	final dateMs:Int64;
	final message:String;
}

/** Pure commit-split plan computed for `bd compact` (`cmd/bd/compact_dolt.go:73-114`). */
typedef CompactPlan = {
	final totalCommits:Int;
	final oldCommits:Int;
	final recentCommits:Int;
	final initialHash:String;
	final boundaryHash:String;
	final recentHashes:Array<String>;
}

/** Summary of one phase executed by `bd gc` (`cmd/bd/gc.go:65-69`). */
typedef GcPhaseSummary = {
	final name:String;
	final skipped:Bool;
	final detail:String;
}

/** Size and ref-anchoring summary emitted under `dolt_gc` in `bd gc --json`. */
typedef GcDoltInfo = {
	final remoteRefs:Int;
	final tags:Int;
	final sizeBeforeBytes:Int64;
	final sizeAfterBytes:Int64;
}

/**
	Pure, target-neutral business rules for deterministic maintenance and GC
	commands (`bd purge`, `bd prune`, `bd compact`, `bd gc`, `bd admin`).

	Why: keeps duration parsing, glob matching, candidate filtering, ASCII
	word-boundary reference scanning, commit-window partitioning, byte
	formatting, and dirty-table enumeration 100% testable under `--interp`
	with zero `@:goNative` or `go.Error` transitive imports.
**/
final class MaintenanceRules {
	/** Maximum number of referenced candidate IDs retained in `SweepResultData.referencedIds` (`issueops.SweepReferencedSampleLimit`). */
	public static inline final SWEEP_REFERENCED_SAMPLE_LIMIT:Int = 100;

	/** Built-in statuses that are not `"closed"` (`workapi.NotDoneStatusesForSweep`). */
	static final BUILT_IN_NOT_DONE_STATUSES:Array<String> = ["open", "in_progress", "blocked", "deferred", "pinned", "hooked"];

	/**
		Returns the lowercase wire name of a `SweepTier` (`"ephemeral"` or `"durable"`).

		@param tier Sweep tier variant.
		@return Wire tier name used in commit messages and validation diagnostics.
	**/
	public static function sweepTierName(tier:SweepTier):String {
		return switch tier {
			case SweepEphemeral: "ephemeral";
			case SweepDurable: "durable";
		};
	}

	/**
		Formats the single Dolt commit message created by a non-empty sweep
		(`internal/storage/embeddeddolt/sweeper.go:77`).

		@param sweptCount Number of deleted beads.
		@param tier Plane swept (`SweepEphemeral` or `SweepDurable`).
		@return Commit message string, e.g. `"bd: sweep 3 durable bead(s)"`.
	**/
	public static function formatSweepCommitMessage(sweptCount:Int, tier:SweepTier):String {
		return 'bd: sweep ${sweptCount} ${sweepTierName(tier)} bead(s)';
	}

	/**
		Formats the squashed base commit message created by `bd compact`
		(`internal/storage/versioncontrolops/compact.go:55`).

		@param oldCommits Count of old commits squashed into the base snapshot.
		@return Commit message string, e.g. `"compact: squash 12 commits into base snapshot"`.
	**/
	public static function formatCompactCommitMessage(oldCommits:Int):String {
		return 'compact: squash ${oldCommits} commits into base snapshot';
	}

	/**
		Parses a human-friendly `--older-than` duration string into whole days
		(`parseHumanDuration`, `cmd/bd/purge.go:334-373`).

		Accepts plain positive integers (`"7"`, `"30"`), day suffixes (`"7d"`,
		`"7D"`), week suffixes (`"2w"`, `"2W"`, multiplied by 7), and hour
		suffixes (`"48h"`, `"12H"`, integer divided by 24 with a 1-day minimum).

		@param raw Raw flag value typed by the caller.
		@return `DurationDays(days)` on success or `DurationError(reason)` on failure.
	**/
	public static function parseHumanDuration(raw:String):DurationParseOutcome {
		final trimmed = goTrimSpace(raw);
		if (trimmed == "")
			return DurationError("empty duration");

		final plain = parseStrictSignedInt(trimmed);
		if (plain != null) {
			if (plain <= 0)
				return DurationError("duration must be positive");
			return DurationDays(plain);
		}

		final unit = trimmed.charAt(trimmed.length - 1);
		final numStr = trimmed.substr(0, trimmed.length - 1);
		final num = parseStrictSignedInt(numStr);
		if (num == null)
			return DurationError('invalid number ${quoteGoString(numStr)}');
		if (num <= 0)
			return DurationError("duration must be positive");

		return switch unit {
			case "h" | "H":
				final days = Std.int(num / 24);
				DurationDays(days == 0 ? 1 : days);
			case "d" | "D":
				DurationDays(num);
			case "w" | "W":
				DurationDays(num * 7);
			case _:
				DurationError('unknown unit ${quoteGoString(unit)} (use h, d, or w)');
		};
	}

	/**
		Validates a `--pattern` glob expression using Go `filepath.Match` rules
		(`workapi.ValidateSweepRequest`, `internal/workapi/sweep.go:40-49`).

		@param pattern Glob pattern to validate; empty string is always valid.
		@return `null` when valid, or `"syntax error in pattern"` when malformed.
	**/
	public static function validateGlobPattern(pattern:String):Null<String> {
		if (pattern == "")
			return null;
		return switch matchGlob(pattern, "") {
			case GlobResult(_): null;
			case GlobSyntaxError(message): message;
		};
	}

	/**
		Reports whether `id` matches `pattern` under `filepath.Match` semantics
		(`workapi.MatchesSweepPattern`, `internal/workapi/sweep.go:87-93`).

		An empty pattern matches every ID; a malformed pattern returns `false`.

		@param pattern Glob pattern (may be empty).
		@param id Candidate issue ID.
		@return `true` if `pattern` is empty or matches `id`.
	**/
	public static function matchesSweepPattern(pattern:String, id:String):Bool {
		if (pattern == "")
			return true;
		return switch matchGlob(pattern, id) {
			case GlobResult(matched): matched;
			case GlobSyntaxError(_): false;
		};
	}

	/**
		Matches `name` against `pattern` using Unix `path/filepath.Match` rules:
		`*` matches any sequence of non-`/` characters, `?` matches one non-`/`
		character, `[...]` matches character ranges (optional `^` negation), and
		`\` escapes the next character. Always validates the entire pattern syntax
		even if an early prefix fails to match.

		@param pattern Glob pattern string.
		@param name Subject string to test.
		@return `GlobResult(matched)` or `GlobSyntaxError("syntax error in pattern")`.
	**/
	public static function matchGlob(pattern:String, name:String):GlobMatchOutcome {
		final syntaxError = checkGlobSyntax(pattern);
		if (syntaxError != null)
			return GlobSyntaxError(syntaxError);
		return GlobResult(matchGlobValidated(pattern, 0, name, 0));
	}

	/**
		Filters sweep candidates in upstream's fixed order
		(`workapi.FilterSweepCandidates`, `internal/workapi/sweep.go:108-134`):
		1. `IDPattern` glob exclusion (dropped silently, not counted as a skip)
		2. `Pinned` skip
		3. `Status != "closed"` defense skip
		4. Missing `closed_at` defense skip
		5. `closed_at >= cutoff` defense skip (when `cutoffMs != null`)

		@param candidates Raw candidate rows returned by storage.
		@param pattern Optional glob pattern narrowing candidate IDs.
		@param cutoffMs Optional UTC epoch-millisecond cutoff (`closed_at < cutoffMs`).
		@return Surviving candidates and exact skip counters.
	**/
	public static function filterSweepCandidates(candidates:Array<SweepCandidate>, pattern:String, cutoffMs:Null<Int64>):SweepFilterResult {
		final kept = new Array<SweepCandidate>();
		var pinned = 0;
		var unreadable = 0;
		var notClosed = 0;
		var unknownClosedAt = 0;
		var closedAtOrAfterCutoff = 0;

		for (candidate in candidates) {
			if (candidate == null) {
				unreadable++;
				continue;
			}
			if (!matchesSweepPattern(pattern, candidate.id))
				continue;
			if (candidate.pinned) {
				pinned++;
			} else if (candidate.status != "closed") {
				notClosed++;
			} else if (!candidate.hasClosedAt) {
				unknownClosedAt++;
			} else if (cutoffMs != null && Int64.compare(candidate.closedAtMs, cutoffMs) >= 0) {
				closedAtOrAfterCutoff++;
			} else {
				kept.push(candidate);
			}
		}

		return {
			kept: kept,
			skips: {
				pinned: pinned,
				referenced: 0,
				unreadable: unreadable,
				notClosed: notClosed,
				unknownClosedAt: unknownClosedAt,
				closedAtOrAfterCutoff: closedAtOrAfterCutoff
			}
		};
	}

	/**
		Counts candidates rejected by the self-consistency safety recheck
		(`workapi.SweepDefenseSkips`, `internal/workapi/sweep.go:141-143`).

		@param skips Skip counters from `filterSweepCandidates`.
		@return Sum of unreadable, non-closed, missing-closed-at, and too-recent skips.
	**/
	public static function sweepDefenseSkips(skips:SweepSkips):Int {
		return skips.unreadable + skips.notClosed + skips.unknownClosedAt + skips.closedAtOrAfterCutoff;
	}

	/**
		Returns every status whose beads must be scanned for references during
		`bd prune`: all built-in non-closed statuses plus every custom status
		whose category is not `"done"` (`workapi.NotDoneStatusesForSweep`).

		@param custom Custom statuses configured in the workspace.
		@return Ordered list of status names to include in the reference scan.
	**/
	public static function notDoneStatusesForSweep(custom:Array<CustomStatus>):Array<String> {
		final statuses = BUILT_IN_NOT_DONE_STATUSES.copy();
		for (entry in custom) {
			if (entry.category != "done")
				statuses.push(entry.name);
		}
		return statuses;
	}

	/**
		Finds every candidate ID appearing in any of `texts` at ASCII word
		boundaries (`workapi.CandidateIDMatcher`, `internal/workapi/sweep.go:186-247`).

		Candidates are bucketed by first byte and sorted longest-first (with
		lexical tie-breaking) so `be-1.1` matches before `be-1` at the same offset.

		@param candidateIds Set of closed candidate IDs to look for.
		@param texts Descriptions, notes, and comments from not-done beads.
		@return Map of referenced candidate ID -> `true`.
	**/
	public static function findReferencedCandidateIds(candidateIds:Array<String>, texts:Array<String>):Map<String, Bool> {
		final found = new Map<String, Bool>();
		if (candidateIds.length == 0 || texts.length == 0)
			return found;

		final byFirstByte = new Map<Int, Array<String>>();
		final seen = new Map<String, Bool>();
		for (id in candidateIds) {
			if (id == "" || seen.exists(id))
				continue;
			seen.set(id, true);
			final first = id.charCodeAt(0);
			var bucket = byFirstByte.get(first);
			if (bucket == null) {
				bucket = [];
				byFirstByte.set(first, bucket);
			}
			bucket.push(id);
		}

		for (first in byFirstByte.keys()) {
			final bucket = byFirstByte.get(first);
			if (bucket == null)
				continue;
			bucket.sort((a, b) -> {
				if (a.length == b.length)
					return a < b ? -1 : (a == b ? 0 : 1);
				return b.length - a.length;
			});
		}

		for (text in texts) {
			if (text == null || text == "")
				continue;
			scanTextForCandidates(text, byFirstByte, found);
		}

		return found;
	}

	/**
		Splits `candidates` into unreferenced rows to delete and a count plus
		bounded sample (up to 100 IDs, preserving candidate order) of referenced
		rows (`workapi.PartitionSweepReferenced`, `internal/workapi/sweep.go:254-267`).

		@param candidates Candidates that passed pattern/pinned/closed_at filters.
		@param referenced Map of candidate ID -> `true` from `findReferencedCandidateIds`.
		@return Surviving candidates, total referenced skip count, and bounded sample.
	**/
	public static function partitionSweepReferenced(candidates:Array<SweepCandidate>, referenced:Map<String, Bool>):SweepReferencedPartition {
		final kept = new Array<SweepCandidate>();
		final sample = new Array<String>();
		var referencedCount = 0;

		for (candidate in candidates) {
			if (referenced.exists(candidate.id)) {
				referencedCount++;
				if (sample.length < SWEEP_REFERENCED_SAMPLE_LIMIT)
					sample.push(candidate.id);
				continue;
			}
			kept.push(candidate);
		}

		return {
			kept: kept,
			referencedCount: referencedCount,
			sample: sample
		};
	}

	/**
		Splits `dolt_log` entries (ordered newest-first) around `cutoffMs` for
		`bd compact` (`cmd/bd/compact_dolt.go:73-114`).

		Commits strictly older than `cutoffMs` are counted as `oldCommits`, with
		`boundaryHash` naming the newest old commit and `initialHash` naming the
		oldest commit in history. Commits at or after `cutoffMs` are returned in
		chronological (oldest-first) order in `recentHashes` for cherry-picking.

		@param entries Commit log entries ordered newest-first (`ORDER BY date DESC`).
		@param cutoffMs Cutoff instant in UTC epoch milliseconds (`date < cutoffMs`).
		@return Partitioned compaction plan.
	**/
	public static function planCompact(entries:Array<DoltCommitLogEntry>, cutoffMs:Int64):CompactPlan {
		final totalCommits = entries.length;
		if (totalCommits == 0) {
			return {
				totalCommits: 0,
				oldCommits: 0,
				recentCommits: 0,
				initialHash: "",
				boundaryHash: "",
				recentHashes: []
			};
		}

		var oldCommits = 0;
		final recentHashes = new Array<String>();
		var boundaryHash = "";

		for (entry in entries) {
			if (Int64.compare(entry.dateMs, cutoffMs) < 0) {
				oldCommits++;
				if (boundaryHash == "")
					boundaryHash = entry.hash;
			} else {
				recentHashes.push(entry.hash);
			}
		}

		// Reverse recent hashes so cherry-pick replays oldest-to-newest.
		var i = 0;
		var j = recentHashes.length - 1;
		while (i < j) {
			final tmp = recentHashes[i];
			recentHashes[i] = recentHashes[j];
			recentHashes[j] = tmp;
			i++;
			j--;
		}

		return {
			totalCommits: totalCommits,
			oldCommits: oldCommits,
			recentCommits: recentHashes.length,
			initialHash: entries[totalCommits - 1].hash,
			boundaryHash: boundaryHash,
			recentHashes: recentHashes
		};
	}

	/**
		Formats a byte count in upstream's human-readable binary units
		(`formatBytes`, `cmd/bd/compact.go:913-924`): `<1024` as `"<N> B"`,
		larger values as `"%.1f KB"`, `"%.1f MB"`, `"%.1f GB"`, etc.

		@param bytes Non-negative byte count.
		@return Formatted byte string.
	**/
	public static function formatBytes(bytes:Int64):String {
		final unit = Int64.ofInt(1024);
		if (Int64.compare(bytes, unit) < 0)
			return '${Int64.toStr(bytes)} B';

		var div = unit;
		var exp = 0;
		var n = Int64.div(bytes, unit);
		final units = "KMGTPE";
		while (Int64.compare(n, unit) >= 0 && exp < units.length - 1) {
			div = Int64.mul(div, unit);
			n = Int64.div(n, unit);
			exp++;
		}

		// Compute ratio with exact tenths rounding (round-half-to-even matching Go %.1f).
		final whole = Int64.div(bytes, div);
		final rem = Int64.mod(bytes, div);
		final scaledTen = Int64.mul(rem, Int64.ofInt(10));
		final tenths = Int64.div(scaledTen, div);
		final remAfterTenths = Int64.mod(scaledTen, div);
		final twiceRem = Int64.mul(remAfterTenths, Int64.ofInt(2));
		final cmpHalf = Int64.compare(twiceRem, div);

		var roundedWhole = whole;
		var roundedTenths = tenths;
		final roundUp = if (cmpHalf > 0) {
			true;
		} else if (cmpHalf == 0) {
			// Tie: round half to even.
			Int64.compare(Int64.mod(tenths, Int64.ofInt(2)), Int64.ofInt(0)) != 0;
		} else {
			false;
		};
		if (roundUp) {
			roundedTenths = Int64.add(roundedTenths, Int64.ofInt(1));
			if (Int64.compare(roundedTenths, Int64.ofInt(10)) >= 0) {
				roundedTenths = Int64.ofInt(0);
				roundedWhole = Int64.add(roundedWhole, Int64.ofInt(1));
			}
		}

		return '${Int64.toStr(roundedWhole)}.${Int64.toStr(roundedTenths)} ${units.charAt(exp)}B';
	}

	/**
		Formats a before/after store size pair as `"X → Y (freed Z)"`, or `""`
		when either measurement is unavailable (`< 0`) (`gcSizeLine`, `cmd/bd/gc_prune.go:79-88`).

		@param before Size in bytes before GC, or `-1` if unavailable.
		@param after Size in bytes after GC, or `-1` if unavailable.
		@return Formatted size delta string or empty string.
	**/
	public static function gcSizeLine(before:Int64, after:Int64):String {
		final zero = Int64.ofInt(0);
		if (Int64.compare(before, zero) < 0 || Int64.compare(after, zero) < 0)
			return "";
		var freed = Int64.sub(before, after);
		if (Int64.compare(freed, zero) < 0)
			freed = zero;
		return '${formatBytes(before)} → ${formatBytes(after)} (freed ${formatBytes(freed)})';
	}

	/**
		Reports whether external `dolt gc --archive-level 0` failed specifically
		because the installed `dolt` binary predates `--archive-level`
		(`isUnknownArchiveLevelFlagError`, `cmd/bd/compact.go:887-895`).

		@param output Combined stdout+stderr from `dolt gc --archive-level 0`.
		@return `true` only when output names `archive-level`/`archive_level` alongside an unknown-flag error.
	**/
	public static function isUnknownArchiveLevelFlagError(output:String):Bool {
		final lower = output.toLowerCase();
		if (lower.indexOf("archive-level") < 0 && lower.indexOf("archive_level") < 0)
			return false;
		return lower.indexOf("unknown option") >= 0
			|| lower.indexOf("unknown flag") >= 0
			|| lower.indexOf("flag provided but not defined") >= 0;
	}

	/**
		Returns every table touched by deleting an issue or wisp row, matching
		`issueops.DeleteCascadeTables` (`internal/storage/issueops/wisp_routing.go:221-252`).

		@param isWisp `true` for wisp plane, `false` for durable issue plane.
		@return List of affected table names (Dolt-ignored tables are filtered by `DirtyTableTracker`).
	**/
	public static function deleteCascadeTables(isWisp:Bool):Array<String> {
		if (isWisp) {
			return [
				"wisps",
				"wisp_labels",
				"wisp_events",
				"wisp_comments",
				"wisp_child_counters",
				"wisp_dependencies",
				"dependencies"
			];
		}
		return [
			"issues",
			"dependencies",
			"labels",
			"comments",
			"events",
			"provenance_events",
			"child_counters",
			"issue_snapshots",
			"compaction_snapshots",
			"wisp_dependencies"
		];
	}

	/**
		Returns the union of both planes' delete-cascade tables for staging after
		a sweep (`sweptTables`, `internal/storage/embeddeddolt/sweeper.go:94-99`).

		@return Deduplicated list of table names across both planes.
	**/
	public static function allSweepDirtyTables():Array<String> {
		final seen = new Map<String, Bool>();
		final tables = new Array<String>();
		for (plane in [false, true]) {
			for (table in deleteCascadeTables(plane)) {
				if (!seen.exists(table)) {
					seen.set(table, true);
					tables.push(table);
				}
			}
		}
		return tables;
	}

	/**
		Formats `value` as a Go double-quoted string literal (`%q`) for pure
		target-neutral error messages.

		@param value Arbitrary string to quote.
		@return Double-quoted string with Go escape sequences.
	**/
	public static function quoteGoString(value:String):String {
		final out = new StringBuf();
		out.addChar('"'.code);
		for (i in 0...value.length) {
			final code = value.charCodeAt(i);
			switch code {
				case '"'.code:
					out.add('\\"');
				case '\\'.code:
					out.add('\\\\');
				case '\n'.code:
					out.add('\\n');
				case '\r'.code:
					out.add('\\r');
				case '\t'.code:
					out.add('\\t');
				case c if (c < 0x20 || c == 0x7f):
					out.add('\\x');
					out.add(StringTools.hex(c, 2).toLowerCase());
				case c:
					out.addChar(c);
			}
		}
		out.addChar('"'.code);
		return out.toString();
	}

	/**
		Compares two `SweepCandidate` rows using upstream's default sort order
		(`priority ASC, created_at DESC, id ASC`) when merging durable and wisp legs.

		@param a First candidate.
		@param b Second candidate.
		@return Negative if `a < b`, positive if `a > b`, `0` if equal.
	**/
	public static function compareCandidatesDefaultOrder(a:SweepCandidate, b:SweepCandidate):Int {
		if (a.priority != b.priority)
			return a.priority - b.priority;
		final createdCmp = Int64.compare(b.createdAtMs, a.createdAtMs);
		if (createdCmp != 0)
			return createdCmp;
		return a.id < b.id ? -1 : (a.id == b.id ? 0 : 1);
	}

	static function scanTextForCandidates(text:String, byFirstByte:Map<Int, Array<String>>, found:Map<String, Bool>):Void {
		final len = text.length;
		for (i in 0...len) {
			final ids = byFirstByte.get(text.charCodeAt(i));
			if (ids == null || ids.length == 0 || !isWordBoundaryAt(text, i))
				continue;
			for (id in ids) {
				final end = i + id.length;
				if (end <= len && text.substr(i, id.length) == id && isWordBoundaryAt(text, end)) {
					found.set(id, true);
					break;
				}
			}
		}
	}

	static function isWordBoundaryAt(s:String, idx:Int):Bool {
		final before = idx > 0 ? s.charCodeAt(idx - 1) : 0;
		final after = idx < s.length ? s.charCodeAt(idx) : 0;
		return isAsciiWordByte(before) != isAsciiWordByte(after);
	}

	static function isAsciiWordByte(b:Int):Bool {
		return b == '_'.code
			|| (b >= '0'.code && b <= '9'.code)
			|| (b >= 'A'.code && b <= 'Z'.code)
			|| (b >= 'a'.code && b <= 'z'.code);
	}

	static function parseStrictSignedInt(s:String):Null<Int> {
		if (s == "")
			return null;
		var i = 0;
		var negative = false;
		final first = s.charCodeAt(0);
		if (first == '-'.code) {
			negative = true;
			i = 1;
		} else if (first == '+'.code) {
			i = 1;
		}
		if (i >= s.length)
			return null;
		var value = 0;
		while (i < s.length) {
			final c = s.charCodeAt(i);
			if (c < '0'.code || c > '9'.code)
				return null;
			final digit = c - '0'.code;
			if (value > 214748364 || (value == 214748364 && digit > (negative ? 8 : 7)))
				return null;
			value = value * 10 + digit;
			i++;
		}
		return negative ? -value : value;
	}

	static function checkGlobSyntax(pattern:String):Null<String> {
		var i = 0;
		final len = pattern.length;
		while (i < len) {
			final c = pattern.charCodeAt(i);
			if (c == '\\'.code) {
				if (i + 1 >= len)
					return "syntax error in pattern";
				i += 2;
			} else if (c == '['.code) {
				final nextIdx = parseGlobBracketEnd(pattern, i + 1);
				if (nextIdx < 0)
					return "syntax error in pattern";
				i = nextIdx;
			} else {
				i++;
			}
		}
		return null;
	}

	/** Validates a `[...]` class starting at `start` (right after `[`); returns index after `]` or `-1` on syntax error. */
	static function parseGlobBracketEnd(pattern:String, start:Int):Int {
		final len = pattern.length;
		var i = start;
		if (i < len && pattern.charCodeAt(i) == '^'.code)
			i++;
		var nrange = 0;
		while (i < len) {
			final c = pattern.charCodeAt(i);
			if (c == ']'.code && nrange > 0)
				return i + 1;
			final lo = readGlobClassChar(pattern, i);
			if (lo == null)
				return -1;
			i = lo.next;
			if (i < len && pattern.charCodeAt(i) == '-'.code) {
				final hi = readGlobClassChar(pattern, i + 1);
				if (hi == null)
					return -1;
				if (hi.code < lo.code)
					return -1;
				i = hi.next;
			}
			nrange++;
		}
		return -1;
	}

	static function readGlobClassChar(pattern:String, idx:Int):Null<{code:Int, next:Int}> {
		if (idx >= pattern.length)
			return null;
		final c = pattern.charCodeAt(idx);
		if (c == '-'.code || c == ']'.code)
			return null;
		if (c == '\\'.code) {
			if (idx + 1 >= pattern.length)
				return null;
			return {code: pattern.charCodeAt(idx + 1), next: idx + 2};
		}
		return {code: c, next: idx + 1};
	}

	static function matchGlobValidated(pattern:String, pi:Int, name:String, ni:Int):Bool {
		final plen = pattern.length;
		final nlen = name.length;
		var p = pi;
		var n = ni;

		while (p < plen) {
			final pc = pattern.charCodeAt(p);
			if (pc == '*'.code) {
				while (p < plen && pattern.charCodeAt(p) == '*'.code)
					p++;
				if (p == plen) {
					// Trailing '*' matches rest of name iff no '/' remains.
					return name.indexOf("/", n) < 0;
				}
				var k = n;
				while (true) {
					if (matchGlobValidated(pattern, p, name, k))
						return true;
					if (k >= nlen || name.charCodeAt(k) == '/'.code)
						return false;
					k++;
				}
			} else if (pc == '?'.code) {
				if (n >= nlen || name.charCodeAt(n) == '/'.code)
					return false;
				p++;
				n++;
			} else if (pc == '['.code) {
				if (n >= nlen || name.charCodeAt(n) == '/'.code)
					return false;
				final res = matchGlobBracket(pattern, p + 1, name.charCodeAt(n));
				if (!res.matched)
					return false;
				p = res.next;
				n++;
			} else if (pc == '\\'.code) {
				if (n >= nlen || pattern.charCodeAt(p + 1) != name.charCodeAt(n))
					return false;
				p += 2;
				n++;
			} else {
				if (n >= nlen || pc != name.charCodeAt(n))
					return false;
				p++;
				n++;
			}
		}

		return n == nlen;
	}

	static function matchGlobBracket(pattern:String, start:Int, target:Int):{matched:Bool, next:Int} {
		final len = pattern.length;
		var i = start;
		var negated = false;
		if (i < len && pattern.charCodeAt(i) == '^'.code) {
			negated = true;
			i++;
		}
		var matched = false;
		var nrange = 0;
		while (i < len) {
			final c = pattern.charCodeAt(i);
			if (c == ']'.code && nrange > 0)
				return {matched: matched != negated, next: i + 1};
			final lo = readGlobClassChar(pattern, i);
			if (lo == null)
				return {matched: false, next: len};
			i = lo.next;
			var hiCode = lo.code;
			if (i < len && pattern.charCodeAt(i) == '-'.code) {
				final hi = readGlobClassChar(pattern, i + 1);
				if (hi == null)
					return {matched: false, next: len};
				hiCode = hi.code;
				i = hi.next;
			}
			if (lo.code <= target && target <= hiCode)
				matched = true;
			nrange++;
		}
		return {matched: false, next: len};
	}
}
