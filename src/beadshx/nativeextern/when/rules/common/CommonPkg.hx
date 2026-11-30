package beadshx.nativeextern.when.rules.common;

import beadshx.nativeextern.when.rules.Rule;

/** The language-neutral rule set of `olebedev/when`. */
@:go.import("github.com/olebedev/when/rules/common")
@:go.package("common")
@:goNative
extern class CommonPkg {
	/** `common.All`: the slash date (day/month/year). */
	@:go.name("All")
	public static var all(default, never):go.NativeSlice<Rule>;
}
