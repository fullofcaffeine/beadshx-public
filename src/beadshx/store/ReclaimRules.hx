package beadshx.store;

import beadshx.store.CustomConfig.goTrimSpace;
import haxe.Int64;
import haxe.io.Bytes;

/** Scope and replica filter for `bd reclaim` (`types.ReclaimFilter`). */
typedef ReclaimFilter = {
	final ids:Array<String>;
	final assignees:Array<String>;
	final labels:Array<String>;
	final labelsAny:Array<String>;
	final excludeLabels:Array<String>;
	final anyReplica:Bool;
}

/** One stale-lease issue recovered by `bd reclaim` (`types.ReclaimedLease`). */
typedef ReclaimedLease = {
	final id:String;
	final previousOwner:String;
}

/** Parameterized SQL WHERE suffix and positional arguments for reclaim queries. */
typedef ReclaimSqlFragment = {
	final sql:String;
	final args:Array<String>;
}

/** Result of parsing a Go duration string (`time.ParseDuration`). */
enum ReclaimDurationParseResult {
	DurationParsed(nanos:Int64, canonical:String);
	DurationInvalid(cause:String);
}

/**
	Target-neutral `bd reclaim` scope, replica-guard, duration, CSV slice,
	warning, and events-journal activation rules (`beadshx-m10-01`).

	Why: mirrors upstream `cmd/bd/reclaim.go`, `internal/storage/sqlbuild/reclaim.go`,
	`internal/storage/issueops/lease.go`, and `internal/eventsjournal/activation.go`
	so every pure rule can be verified under `--interp` without Go or SQL.
**/
final class ReclaimRules {
	/** Default claim lease TTL (`issueops.DefaultLeaseTTL = 5 * time.Minute`). */
	public static inline final DEFAULT_LEASE_TTL_SECONDS = 300;

	/** Default `--older-than` grace window (`2 * issueops.DefaultLeaseTTL = 10m0s`). */
	public static inline final DEFAULT_OLDER_THAN = "10m0s";

	/** Empty/global `ReclaimFilter` matching every stale lease on this replica. */
	public static function emptyFilter(anyReplica:Bool = false):ReclaimFilter {
		return {
			ids: [],
			assignees: [],
			labels: [],
			labelsAny: [],
			excludeLabels: [],
			anyReplica: anyReplica
		};
	}

	/**
		Upstream `types.ReclaimFilter.IsEmpty()` (`internal/types/types.go:2092-2095`):
		reports whether the filter constrains nothing. `anyReplica` is deliberately
		excluded because it is a guard override rather than a narrowing scope.
	**/
	public static function isFilterEmpty(filter:ReclaimFilter):Bool {
		return filter.ids.length == 0 && filter.assignees.length == 0 && filter.labels.length == 0 && filter.labelsAny.length == 0
			&& filter.excludeLabels.length == 0;
	}

	/**
		Upstream `pflag.StringSlice` CSV parser (`readAsCSV`):
		empty input returns an empty slice; otherwise parses one RFC 4180 CSV line
		preserving field whitespace and quoted commas.
	**/
	public static function parseStringSliceCsv(raw:String):StoreResult<Array<String>> {
		if (raw == "")
			return Success([]);
		final out = new Array<String>();
		var index = 0;
		final len = raw.length;
		while (true) {
			if (index < len && raw.charAt(index) == '"') {
				index++;
				final buf = new StringBuf();
				var closed = false;
				while (index < len) {
					final ch = raw.charAt(index);
					if (ch == '"') {
						if (index + 1 < len && raw.charAt(index + 1) == '"') {
							buf.addChar('"'.code);
							index += 2;
						} else {
							index++;
							closed = true;
							break;
						}
					} else {
						buf.add(ch);
						index++;
					}
				}
				if (!closed)
					return Failure('parse error on line 1, column ${index + 1}: extraneous or missing " in quoted-field');
				out.push(buf.toString());
				if (index >= len)
					break;
				if (raw.charAt(index) != ",")
					return Failure('parse error on line 1, column ${index + 1}: extraneous or missing " in quoted-field');
				index++;
				if (index == len) {
					out.push("");
					break;
				}
			} else {
				final buf = new StringBuf();
				while (index < len && raw.charAt(index) != ",") {
					final ch = raw.charAt(index);
					if (ch == '"')
						return Failure('parse error on line 1, column ${index + 1}: bare " in non-quoted-field');
					buf.add(ch);
					index++;
				}
				out.push(buf.toString());
				if (index >= len)
					break;
				index++;
				if (index == len) {
					out.push("");
					break;
				}
			}
		}
		return Success(out);
	}

	/**
		Upstream `reclaimFilterFromFlags` per-flag validator (`cmd/bd/reclaim.go:175-193`):
		when `set` is true, drops whitespace-only elements and refuses an empty
		result so a broken shell variable never degrades a scoped sweep to global.
	**/
	public static function validateScopeFlag(flagName:String, set:Bool, values:Array<String>):StoreResult<Array<String>> {
		if (!set)
			return Success([]);
		final kept = new Array<String>();
		for (v in values) {
			if (goTrimSpace(v) != "")
				kept.push(v);
		}
		if (kept.length == 0)
			return Failure('--${flagName} was given no usable value (an empty scope flag would reclaim everything; drop the flag to sweep globally)');
		return Success(kept);
	}

	/**
		Builds a validated `ReclaimFilter` from CLI scope flags in upstream's exact
		validation order (`id`, `assignee`, `label`, `label-any`, `exclude-label`).
	**/
	public static function buildReclaimFilter(idSet:Bool, ids:Array<String>, assigneeSet:Bool, assignees:Array<String>, labelSet:Bool, labels:Array<String>,
			labelAnySet:Bool, labelsAny:Array<String>, excludeLabelSet:Bool, excludeLabels:Array<String>, anyReplica:Bool):StoreResult<ReclaimFilter> {
		final validIds = switch validateScopeFlag("id", idSet, ids) {
			case Failure(message): return Failure(message);
			case Success(v): v;
		};
		final validAssignees = switch validateScopeFlag("assignee", assigneeSet, assignees) {
			case Failure(message): return Failure(message);
			case Success(v): v;
		};
		final validLabels = switch validateScopeFlag("label", labelSet, labels) {
			case Failure(message): return Failure(message);
			case Success(v): v;
		};
		final validLabelsAny = switch validateScopeFlag("label-any", labelAnySet, labelsAny) {
			case Failure(message): return Failure(message);
			case Success(v): v;
		};
		final validExcludeLabels = switch validateScopeFlag("exclude-label", excludeLabelSet, excludeLabels) {
			case Failure(message): return Failure(message);
			case Success(v): v;
		};
		return Success({
			ids: validIds,
			assignees: validAssignees,
			labels: validLabels,
			labelsAny: validLabelsAny,
			excludeLabels: validExcludeLabels,
			anyReplica: anyReplica
		});
	}

	/**
		Upstream `sqlbuild.ReclaimScopeSQL` (`internal/storage/sqlbuild/reclaim.go:33-111`):
		renders the leading `" AND ..."` scope suffix and positional arguments for
		durable `issues` + `labels`. Fails closed (`1=0`) if any populated slice
		contains only empty strings.
	**/
	public static function buildReclaimScopeSql(filter:ReclaimFilter, alias:String = "i", labelTable:String = "labels"):ReclaimSqlFragment {
		final clauses = new Array<String>();
		final args = new Array<String>();

		inline function col(name:String):String {
			return alias == "" ? name : '${alias}.${name}';
		}

		final ids = compactNonEmpty(filter.ids);
		if (filter.ids.length > 0 && ids.length == 0) {
			clauses.push("1=0");
		} else if (ids.length > 0) {
			clauses.push('${col("id")} IN (${placeholders(ids.length)})');
			for (v in ids)
				args.push(v);
		}

		final assignees = compactNonEmpty(filter.assignees);
		if (filter.assignees.length > 0 && assignees.length == 0) {
			clauses.push("1=0");
		} else if (assignees.length > 0) {
			clauses.push('${col("assignee")} IN (${placeholders(assignees.length)})');
			for (v in assignees)
				args.push(v);
		}

		final labels = compactNonEmpty(filter.labels);
		if (filter.labels.length > 0 && labels.length == 0) {
			clauses.push("1=0");
		}
		for (label in labels) {
			clauses.push('${col("id")} IN (SELECT issue_id FROM ${labelTable} WHERE label = ?)');
			args.push(label);
		}

		final any = compactNonEmpty(filter.labelsAny);
		if (filter.labelsAny.length > 0 && any.length == 0) {
			clauses.push("1=0");
		} else if (any.length > 0) {
			clauses.push('${col("id")} IN (SELECT issue_id FROM ${labelTable} WHERE label IN (${placeholders(any.length)}))');
			for (v in any)
				args.push(v);
		}

		final excl = compactNonEmpty(filter.excludeLabels);
		if (filter.excludeLabels.length > 0 && excl.length == 0) {
			clauses.push("1=0");
		} else if (excl.length > 0) {
			clauses.push('${col("id")} NOT IN (SELECT issue_id FROM ${labelTable} WHERE label IN (${placeholders(excl.length)}))');
			for (v in excl)
				args.push(v);
		}

		if (clauses.length == 0)
			return {sql: "", args: []};
		return {sql: " AND " + clauses.join(" AND "), args: args};
	}

	/**
		Upstream `issueops.reclaimReplicaSQL` (`internal/storage/issueops/lease.go:422-436`):
		arms the granting-replica guard only when `localNode != ""` and
		`!filter.anyReplica`. Empty `granted_node` (unknown provenance) stays eligible.
	**/
	public static function buildReplicaSql(filter:ReclaimFilter, localNode:String):ReclaimSqlFragment {
		if (filter.anyReplica || localNode == "")
			return {sql: "", args: []};
		return {
			sql: " AND (COALESCE(granted_node, '') = '' OR granted_node = ?)",
			args: [localNode]
		};
	}

	/** Upstream foreign-replica skip stderr warning (`internal/storage/issueops/lease.go:407-409`). */
	public static function formatForeignSkipWarning(id:String, holder:String, grantedNode:String, localNode:String, quote:String->String):String {
		return 'reclaim: skipping ${id} (held by ${holder}) — lease granted by replica ${quote(grantedNode)}, not this node (${quote(localNode)}). '
			+ 'Reap it on that replica, or pass --any-replica if that replica is gone.\n';
	}

	/** Upstream `--any-replica` foreign-replica revert stderr warning (`internal/storage/issueops/lease.go:605-606`). */
	public static function formatForeignOverrideWarning(id:String, previousOwner:String, grantedNode:String, localNode:String, quote:String->String):String {
		return
			'reclaim: --any-replica reverted ${id} (held by ${previousOwner}) — lease was granted by replica ${quote(grantedNode)}, not this node (${quote(localNode)})\n';
	}

	/**
		Upstream `eventsjournal.parseBool` (`internal/eventsjournal/activation.go:95-110`):
		accepts Go `strconv.ParseBool` values plus YAML 1.1 `yes`/`no`/`on`/`off`
		(case-insensitive). Returns `null` when absent or unparseable so callers
		can fall through to the next precedence layer.
	**/
	public static function parseEventsJournalBool(raw:Null<String>):Null<Bool> {
		if (raw == null)
			return null;
		final value = goTrimSpace(raw);
		return switch value {
			case "1" | "t" | "T" | "true" | "TRUE" | "True": true;
			case "0" | "f" | "F" | "false" | "FALSE" | "False": false;
			case _:
				switch value.toLowerCase() {
					case "yes" | "on": true;
					case "no" | "off": false;
					case _: null;
				}
		};
	}

	/**
		Target-neutral Go `time.ParseDuration` parser matching Go stdlib semantics
		for units `ns`, `us`, `µs`, `μs`, `ms`, `s`, `m`, `h`, optional leading sign,
		fractional values, `"0"`, and 64-bit signed overflow checks.
	**/
	public static function parseGoDuration(raw:String, quote:String->String):ReclaimDurationParseResult {
		final bytes = Bytes.ofString(raw);
		final len = bytes.length;
		var index = 0;
		var neg = false;
		if (index < len) {
			final c = bytes.get(index);
			if (c == "-".code || c == "+".code) {
				neg = c == "-".code;
				index++;
			}
		}
		if (index == len)
			return DurationInvalid('time: invalid duration ${quote(raw)}');
		if (index == len - 1 && bytes.get(index) == "0".code)
			return DurationParsed(Int64.ofInt(0), "0s");

		final maxUnsigned = Int64.make(0x7FFFFFFF, 0xFFFFFFFF); // 2^63 - 1
		final maxPreMul = Int64.divMod(maxUnsigned, Int64.ofInt(10)).quotient;
		var total = Int64.ofInt(0);

		while (index < len) {
			var whole = Int64.ofInt(0);
			var hasInt = false;
			while (index < len && isDigitByte(bytes.get(index))) {
				hasInt = true;
				final digit = bytes.get(index) - "0".code;
				if (whole > maxPreMul)
					return DurationInvalid('time: invalid duration ${quote(raw)}');
				whole = whole * Int64.ofInt(10);
				if (whole > maxUnsigned - Int64.ofInt(digit))
					return DurationInvalid('time: invalid duration ${quote(raw)}');
				whole = whole + Int64.ofInt(digit);
				index++;
			}

			var frac = Int64.ofInt(0);
			var fracScale:Float = 1.0;
			var hasFrac = false;
			if (index < len && bytes.get(index) == ".".code) {
				index++;
				var overflowFrac = false;
				while (index < len && isDigitByte(bytes.get(index))) {
					hasFrac = true;
					final digit = bytes.get(index) - "0".code;
					if (!overflowFrac) {
						if (frac > maxPreMul) {
							overflowFrac = true;
						} else {
							final next = frac * Int64.ofInt(10) + Int64.ofInt(digit);
							if (next < Int64.ofInt(0)) {
								overflowFrac = true;
							} else {
								frac = next;
								fracScale *= 10.0;
							}
						}
					}
					index++;
				}
			}

			if (!hasInt && !hasFrac)
				return DurationInvalid('time: invalid duration ${quote(raw)}');

			final unitStart = index;
			while (index < len && !isDigitByte(bytes.get(index)) && bytes.get(index) != ".".code)
				index++;
			if (unitStart == index)
				return DurationInvalid('time: missing unit in duration ${quote(raw)}');

			final unit = bytes.getString(unitStart, index - unitStart);
			final unitNanos = durationUnitNanos(unit);
			if (unitNanos == null)
				return DurationInvalid('time: unknown unit ${quote(unit)} in duration ${quote(raw)}');

			final maxWhole = Int64.divMod(maxUnsigned, unitNanos).quotient;
			if (whole > maxWhole)
				return DurationInvalid('time: invalid duration ${quote(raw)}');
			var part = whole * unitNanos;

			if (frac > Int64.ofInt(0)) {
				final fracFloat = (Int64.toInt(Int64.divMod(frac, Int64.ofInt(1000000000)).quotient) * 1e9
					+ Int64.toInt(Int64.divMod(frac, Int64.ofInt(1000000000))
						.modulus)) * (Int64.toInt(Int64.divMod(unitNanos, Int64.ofInt(1000000000)).quotient) * 1e9
						+ Int64.toInt(Int64.divMod(unitNanos, Int64.ofInt(1000000000)).modulus)) / fracScale;
				final fracNanos = floatToNonNegativeInt64(fracFloat);
				if (part > maxUnsigned - fracNanos)
					return DurationInvalid('time: invalid duration ${quote(raw)}');
				part = part + fracNanos;
			}

			if (total > maxUnsigned - part)
				return DurationInvalid('time: invalid duration ${quote(raw)}');
			total = total + part;
		}

		final signed = neg ? -total : total;
		return DurationParsed(signed, formatGoDuration(signed));
	}

	/** Formats an `Int64` nanosecond duration matching Go `time.Duration.String()`. */
	public static function formatGoDuration(nanos:Int64):String {
		if (nanos == Int64.ofInt(0))
			return "0s";
		final neg = nanos < Int64.ofInt(0);
		final abs = neg ? -nanos : nanos;
		final prefix = neg ? "-" : "";
		final secNanos = Int64.ofInt(1000000000);
		final msNanos = Int64.ofInt(1000000);
		final usNanos = Int64.ofInt(1000);
		if (abs < secNanos) {
			if (abs < usNanos)
				return '${prefix}${Int64.toStr(abs)}ns';
			if (abs < msNanos)
				return '${prefix}${formatScaled(abs, 3)}µs';
			return '${prefix}${formatScaled(abs, 6)}ms';
		}
		final totalSeconds = Int64.divMod(abs, secNanos);
		final remNanos = totalSeconds.modulus;
		final secs = totalSeconds.quotient;
		final minDiv = Int64.divMod(secs, Int64.ofInt(60));
		final secPart = Int64.toInt(minDiv.modulus);
		final totalMins = minDiv.quotient;
		final hourDiv = Int64.divMod(totalMins, Int64.ofInt(60));
		final minPart = Int64.toInt(hourDiv.modulus);
		final hourPart = hourDiv.quotient;

		final buf = new StringBuf();
		buf.add(prefix);
		if (hourPart > Int64.ofInt(0)) {
			buf.add(Int64.toStr(hourPart));
			buf.add("h");
			buf.add(Std.string(minPart));
			buf.add("m");
		} else if (minPart > 0) {
			buf.add(Std.string(minPart));
			buf.add("m");
		}
		buf.add(Std.string(secPart));
		if (remNanos > Int64.ofInt(0)) {
			final fracStr = padLeftZero(Int64.toStr(remNanos), 9);
			buf.add(".");
			buf.add(trimTrailingZeros(fracStr));
		}
		buf.add("s");
		return buf.toString();
	}

	static function formatScaled(value:Int64, decimals:Int):String {
		final scale = decimals == 3 ? Int64.ofInt(1000) : Int64.ofInt(1000000);
		final dm = Int64.divMod(value, scale);
		if (dm.modulus == Int64.ofInt(0))
			return Int64.toStr(dm.quotient);
		return '${Int64.toStr(dm.quotient)}.${trimTrailingZeros(padLeftZero(Int64.toStr(dm.modulus), decimals))}';
	}

	static function padLeftZero(s:String, width:Int):String {
		var out = s;
		while (out.length < width)
			out = "0" + out;
		return out;
	}

	static function trimTrailingZeros(s:String):String {
		var end = s.length;
		while (end > 0 && s.charAt(end - 1) == "0")
			end--;
		return s.substr(0, end);
	}

	static function floatToNonNegativeInt64(value:Float):Int64 {
		if (value <= 0)
			return Int64.ofInt(0);
		final billion = 1000000000.0;
		final hi = Math.floor(value / billion);
		final lo = Math.floor(value - hi * billion);
		return Int64.ofInt(Std.int(hi)) * Int64.ofInt(1000000000) + Int64.ofInt(Std.int(lo));
	}

	static function durationUnitNanos(unit:String):Null<Int64> {
		return switch unit {
			case "ns": Int64.ofInt(1);
			case "us" | "µs" | "μs": Int64.ofInt(1000);
			case "ms": Int64.ofInt(1000000);
			case "s": Int64.ofInt(1000000000);
			case "m": Int64.ofInt(60) * Int64.ofInt(1000000000);
			case "h": Int64.ofInt(3600) * Int64.ofInt(1000000000);
			case _: null;
		};
	}

	static inline function isDigitByte(b:Int):Bool {
		return b >= "0".code && b <= "9".code;
	}

	static function compactNonEmpty(values:Array<String>):Array<String> {
		final out = new Array<String>();
		for (v in values)
			if (v != "")
				out.push(v);
		return out;
	}

	static function placeholders(count:Int):String {
		return [for (_ in 0...count) "?"].join(",");
	}
}
