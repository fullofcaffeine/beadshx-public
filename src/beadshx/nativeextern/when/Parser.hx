package beadshx.nativeextern.when;

import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.when.rules.Rule;

/** A `*when.Parser`: an ordered rule chain that finds one date or time expression in a text. */
@:go.import("github.com/olebedev/when")
@:go.package("when")
@:go.name("Parser")
@:goNative
extern class Parser {
	/** Appends `rules` to the chain, in order. */
	@:go.name("Add")
	public function add(rules:haxe.Rest<Rule>):Void;

	/** The first expression in `text`, relative to `base`; a null result and error when nothing matches. */
	@:go.tupleReturn
	@:go.valueArgs("1")
	@:go.name("Parse")
	public function parse(text:String, base:Time):ParseResult;
}
