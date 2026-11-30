package beadshx.nativeextern.when.rules.en;

import beadshx.nativeextern.when.rules.Rule;

/** The English rule set of `olebedev/when`. */
@:go.import("github.com/olebedev/when/rules/en")
@:go.package("en")
@:goNative
extern class EnPkg {
	/** `en.All`: weekday, casual date and time, hour, hour and minute, deadline, past time and exact month date. */
	@:go.name("All")
	public static var all(default, never):go.NativeSlice<Rule>;
}
