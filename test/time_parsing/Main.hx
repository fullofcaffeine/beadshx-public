import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.timeparsing.TimeParsing;
import beadshx.timeparsing.TimeParsing.TimeParseOutcome;
import sys.io.File;

/**
	Prints BeadsHX's time parsing outcome for every pair of a fixed now and a
	corpus case, in the format of the pinned upstream observer
	(oracle_test.go). A case is a function name, a tab and a Go-quoted input.
	The contract runner compares both outputs byte for byte.
**/
@:goNative
class Main {
	static inline final RFC3339_NANO = "2006-01-02T15:04:05.999999999Z07:00";

	static function main():Void {
		final dir = sys.FileSystem.exists("test/time_parsing/cases.txt") ? "test/time_parsing" : "../../test/time_parsing";
		final cases = lines(dir + "/cases.txt");
		final nows = lines(dir + "/nows.txt");
		final output = new StringBuf();
		for (index in 0...nows.length) {
			final parsedNow = TimePkg.parse(RFC3339_NANO, nows[index]);
			if (parsedNow.value2 != null)
				throw 'now ${nows[index]}: ${parsedNow.value2.text()}';
			final now = parsedNow.value1;
			for (line in cases) {
				final tab = line.indexOf("\t");
				if (tab < 0)
					throw 'case without a tab: $line';
				final name = line.substr(0, tab);
				final quoted = line.substr(tab + 1);
				final unquoted = StrconvTestPkg.unquote(quoted);
				if (unquoted.value2 != null)
					throw 'case $line: ${unquoted.value2.text()}';
				final input = unquoted.value1;
				final outcome = switch name {
					case "compact": TimeParsing.parseCompactDuration(input, now);
					case "relative": TimeParsing.parseRelativeTime(input, now);
					case _: throw 'unknown function $name';
				};
				output.add('$index\t$name\t$quoted\t${observe(outcome)}\n');
			}
		}
		Sys.print(output.toString());
	}

	static function observe(outcome:TimeParseOutcome):String {
		return switch outcome {
			case TimeParsed(time): 'ok\t${time.format(RFC3339_NANO)}\t${time.location().name()}';
			case TimeParseFailed(message): 'err\t$message';
		};
	}

	static function lines(path:String):Array<String> {
		var text = File.getContent(path);
		if (StringTools.endsWith(text, "\n"))
			text = text.substr(0, text.length - 1);
		return text.split("\n");
	}
}

/** Go's `strconv.Unquote`, which reads one Go-quoted corpus input. */
@:go.import("strconv")
@:go.package("strconv")
@:goNative
extern class StrconvTestPkg {
	@:go.tupleReturn
	@:go.name("Unquote") public static function unquote(value:String):UnquoteResult;
}

/** Typed carrier for `strconv.Unquote`'s `(string, error)`. */
@:goNative
final class UnquoteResult {
	public var value1(default, null):String;
	public var value2(default, null):Null<go.NativeError>;

	public function new(value1:String, value2:Null<go.NativeError>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
