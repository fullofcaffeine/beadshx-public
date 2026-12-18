package beadshx.timeparsing;

import beadshx.nativeextern.regexp.Regexp;
import beadshx.nativeextern.regexp.Regexp.RegexpPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.when.Parser;
import beadshx.nativeextern.when.WhenPkg;
import beadshx.nativeextern.when.rules.common.CommonPkg;
import beadshx.nativeextern.when.rules.en.EnPkg;
import beadshx.store.GoInt;
import haxe.Int64;

/** Parsed `--due` / `--defer` timestamp ready for SQL persistence and CLI checks. */
typedef CreateDateTime = {
	final utcSql:String;
	final rfc3339:String;
	final inFuture:Bool;
	final inPast:Bool;
	final localDisplay:String;
}

/** Result of parsing a `--due` or `--defer` flag value. */
enum CreateDateTimeOutcome {
	CreateDateTimeParsed(value:CreateDateTime);
	CreateDateTimeFailed(message:String);
}

/** A parsed time, or the error text that upstream's parser returns. */
enum TimeParseOutcome {
	TimeParsed(time:Time);
	TimeParseFailed(message:String);
}

/**
	The layered time parser of upstream Beads v1.2.1 (internal/timeparsing/parser.go).

	Why: `list`, `count` and `search` read their date flags, and `query` its
	time comparisons, through this parser. Upstream's errors reach the user
	after a command's own prefix.
	What: a compact duration (`+6h`, `-1d`, `2w`, `3m`, `1y`) moves `now`. A
	relative time tries that grammar, then a date-only text and three datetime
	layouts, then natural language, and returns UTC.
	How: Go's regexp, strconv and time APIs through precise externs, and the
	independent olebedev/when parser with upstream's English and common rules.
	Go `int` arithmetic, which wraps at 64 bits, goes through `haxe.Int64`.
**/
@:goNative
final class TimeParsing {
	static inline final RFC3339 = "2006-01-02T15:04:05Z07:00";
	static inline final NANOSECONDS_PER_HOUR = "3600000000000";

	static var compactDurationPattern:Null<Regexp> = null;
	static var dateOnlyPattern:Null<Regexp> = null;
	static var naturalLanguageParser:Null<Parser> = null;

	/**
		Upstream ParseCompactDuration: `[+-]?(\d+)([hdwmy])`, no sign meaning
		later. The time stays in now's location.
	**/
	public static function parseCompactDuration(text:String, now:Time):TimeParseOutcome {
		final matches = compactDuration().findStringSubmatch(text);
		if (matches.length == 0)
			return TimeParseFailed('not a compact duration: ${StrconvPkg.quote(text)}');
		final sign = matches[1];
		final digits = matches[2];
		final unit = matches[3];
		final parsed = StrconvPkg.atoi(digits);
		if (parsed.value2 != null)
			return TimeParseFailed('invalid duration amount: ${StrconvPkg.quote(digits)}');
		final amount = sign == "-" ? GoInt.multiply(parsed.value1, -1) : parsed.value1;
		return TimeParsed(applyDuration(now, amount, unit));
	}

	/**
		Upstream ParseRelativeTime: the compact grammar, then `2006-01-02` in
		now's location, RFC 3339, `2006-01-02T15:04:05` and
		`2006-01-02 15:04:05` in now's location, then natural language. The
		date-only layer comes before natural language, which would misread it.
	**/
	public static function parseRelativeTime(text:String, now:Time):TimeParseOutcome {
		final location = now.location();
		switch parseCompactDuration(text, now) {
			case TimeParsed(time):
				return TimeParsed(time.utc());
			case TimeParseFailed(_):
		}
		if (dateOnly().matchString(text)) {
			final date = TimePkg.parseInLocation("2006-01-02", text, location);
			if (date.value2 == null)
				return TimeParsed(date.value1.utc());
		}
		final stamped = TimePkg.parse(RFC3339, text);
		if (stamped.value2 == null)
			return TimeParsed(stamped.value1.utc());
		final local = TimePkg.parseInLocation("2006-01-02T15:04:05", text, location);
		if (local.value2 == null)
			return TimeParsed(local.value1.utc());
		final spaced = TimePkg.parseInLocation("2006-01-02 15:04:05", text, location);
		if (spaced.value2 == null)
			return TimeParsed(spaced.value1.utc());
		switch parseNaturalLanguage(text, now) {
			case TimeParsed(time):
				return TimeParsed(time.utc());
			case TimeParseFailed(_):
		}
		return TimeParseFailed('cannot parse time expression: ${StrconvPkg.quote(text)} (examples: +6h, tomorrow, 2025-01-15)');
	}

	/** Upstream parseTimeFlag (cmd/bd/list_format.go:19): a relative time against the current time. */
	public static function parseTimeFlag(text:String):TimeParseOutcome {
		return parseRelativeTime(text, TimePkg.now());
	}

	/**
		Parses `--due` or `--defer` for `bd create` / `bd update` against `TimePkg.now()`,
		returning the UTC MySQL `DATETIME` string, RFC3339Nano JSON text,
		future/past predicates, and local wall-clock display (`t.Local().Format(...)`)
		so portable CLI code never touches native `time.Time` values directly.
	**/
	public static function parseCreateDateTime(text:String):CreateDateTimeOutcome {
		return parseCreateDateTimeAt(text, TimePkg.now());
	}

	/** Deterministic variant of `parseCreateDateTime` anchored at `now` for unit tests. */
	public static function parseCreateDateTimeAt(text:String, now:Time):CreateDateTimeOutcome {
		return switch parseRelativeTime(text, now) {
			case TimeParseFailed(message):
				CreateDateTimeFailed(message);
			case TimeParsed(parsed):
				final nowUtc = now.utc();
				final parsedUtc = parsed.utc();
				CreateDateTimeParsed({
					utcSql: parsedUtc.format("2006-01-02 15:04:05"),
					rfc3339: parsedUtc.format("2006-01-02T15:04:05.999999999Z07:00"),
					inFuture: nowUtc.before(parsedUtc),
					inPast: parsedUtc.before(nowUtc),
					localDisplay: parsed.local().format("2006-01-02 15:04")
				});
		};
	}

	/** Upstream applyDuration; the regexp admits no other unit. */
	static function applyDuration(base:Time, amount:Int, unit:String):Time {
		return switch unit {
			case "h": base.add(hours(amount));
			case "d": base.addDate(0, 0, amount);
			case "w": base.addDate(0, 0, GoInt.multiply(amount, 7));
			case "m": base.addDate(0, amount, 0);
			case "y": base.addDate(amount, 0, 0);
			case _: base;
		};
	}

	/** Go's `time.Duration(amount) * time.Hour`, which wraps at 64 bits like any int64 product. */
	static function hours(amount:Int):beadshx.nativeextern.time.Duration {
		final nanoseconds = Int64.parseString(StrconvPkg.itoa(amount)) * Int64.parseString(NANOSECONDS_PER_HOUR);
		return TimePkg.parseDuration(Int64.toStr(nanoseconds) + "ns").value1;
	}

	/**
		Upstream parseNaturalLanguage. Its errors never reach the user:
		parseRelativeTime reports its own error when this layer fails too.
	**/
	static function parseNaturalLanguage(text:String, now:Time):TimeParseOutcome {
		final parsed = naturalLanguage().parse(text, now);
		final failure = parsed.value2;
		if (failure != null)
			return TimeParseFailed('NLP parse error: ${failure.message}');
		final result = parsed.value1;
		if (result == null)
			return TimeParseFailed('not a natural language time expression: ${StrconvPkg.quote(text)}');
		return TimeParsed(result.time);
	}

	static function compactDuration():Regexp {
		var pattern = compactDurationPattern;
		if (pattern == null) {
			pattern = RegexpPkg.mustCompile("^([+-]?)(\\d+)([hdwmy])$");
			compactDurationPattern = pattern;
		}
		return pattern;
	}

	static function dateOnly():Regexp {
		var pattern = dateOnlyPattern;
		if (pattern == null) {
			pattern = RegexpPkg.mustCompile("^\\d{4}-\\d{2}-\\d{2}$");
			dateOnlyPattern = pattern;
		}
		return pattern;
	}

	/** Upstream getNLPParser: one parser for the process, with the English rules and then the common rules. */
	static function naturalLanguage():Parser {
		var parser = naturalLanguageParser;
		if (parser == null) {
			parser = WhenPkg.create(null);
			parser.add(...EnPkg.all.toArray());
			parser.add(...CommonPkg.all.toArray());
			naturalLanguageParser = parser;
		}
		return parser;
	}
}
