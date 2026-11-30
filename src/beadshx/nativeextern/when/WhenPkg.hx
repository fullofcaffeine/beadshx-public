package beadshx.nativeextern.when;

import beadshx.nativeextern.when.rules.Options;

/** Constructor of the independent `olebedev/when` natural-language date parser. */
@:go.import("github.com/olebedev/when")
@:go.package("when")
@:goNative
extern class WhenPkg {
	/** `when.New(options)`; null selects the library's default options (distance 5, match by order). */
	@:go.name("New")
	public static function create(options:Null<Options>):Parser;
}
