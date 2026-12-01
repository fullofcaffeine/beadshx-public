package beadshx.config;

import beadshx.config.ConfigKeys.ConfigSource;

/** A root flag's value as upstream's pre-run records it: --json and --readonly are bools, the others strings. */
enum FlagOverrideValue {
	BoolFlagValue(value:Bool);
	StringFlagValue(value:String);
}

/** One root flag that the command line set, with the setting that it stands for. */
typedef FlagOverride = {
	final key:String;
	final value:FlagOverrideValue;
}

/**
	Upstream config.CheckOverrides and LogOverride (internal/config/config.go:
	535-627): the lines that upstream's pre-run prints on stderr under
	--verbose (cmd/bd/main.go:1034-1040), for the config that `config` loaded.

	Why: with --verbose, upstream tells which settings a flag or a variable
	overrides, for every command whose pre-run runs. What: first a line for
	each flag of `flags` whose setting a config file or a BD_ or BEADS_
	variable sets, with that setting's value; then a line for each key that a
	config file sets and a variable overrides, with the value that the
	variable gives, which upstream does not know the file's value for. How:
	upstream ranges over a Go map for each list, so its lines come in an order
	that changes from run to run. Here they come in one of those orders: the
	flags in `flags`' order, and the keys sorted.
**/
function overrideLines(config:LayeredConfig, flags:Array<FlagOverride>):String {
	final lines = new StringBuf();
	for (flag in flags) {
		final source = config.source(flag.key);
		if (source == DefaultSource)
			continue;
		final values = switch flag.value {
			case BoolFlagValue(value): {original: boolText(config.getBool(flag.key)), effective: boolText(value)};
			case StringFlagValue(value): {original: config.getString(flag.key), effective: value};
		};
		lines.add(overrideLine(flag.key, "command-line flag", values.original, source, values.effective));
	}
	final keys = config.allKeys();
	keys.sort((left, right) -> left < right ? -1 : (left > right ? 1 : 0));
	for (key in keys)
		if (config.source(key) == EnvironmentSource && config.inConfig(key))
			lines.add(overrideLine(key, "environment variable", "<nil>", ConfigFileSource, config.valueText(key)));
	return lines.toString();
}

/** Upstream LogOverride's line, with each value as Go's `%v` prints it. */
private function overrideLine(key:String, overriddenBy:String, original:String, source:ConfigSource, effective:String):String {
	final sourceText = switch source {
		case ConfigFileSource: "config file";
		case EnvironmentSource: "environment variable";
		case DefaultSource: "default";
	};
	return 'Config: ${key} overridden by ${overriddenBy} (was: ${original} from ${sourceText}, now: ${effective})\n';
}

private function boolText(value:Bool):String {
	return value ? "true" : "false";
}
