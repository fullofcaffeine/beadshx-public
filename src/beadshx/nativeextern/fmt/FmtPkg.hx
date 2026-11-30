package beadshx.nativeextern.fmt;

/** Go's fmt formatting of one native Go value. */
@:go.import("fmt")
@:go.package("fmt")
@:goNative
extern class FmtPkg {
	/**
		`fmt.Sprint(value)`: one operand prints with `%v`, as Go code's
		`fmt.Sprintf("%v", value)` does. Go nil prints `<nil>`.
	**/
	@:go.name("Sprint") public static function sprint(value:go.NativeAny):String;
}
