package beadshx.nativeextern.errors;

/** Standard-library matching retains wrapped causes and custom Go error matching. */
@:go.import("errors")
extern class Errors {
	@:go.name("AsType")
	@:go.tupleReturn
	public static function asType<T>(error:go.NativeError):ErrorMatch<T>;

	/** `errors.Is`: whether `error` or an error it wraps matches `target`. */
	@:go.name("Is")
	public static function matches(error:go.NativeError, target:go.NativeError):Bool;

	/**
		`errors.Is` for the `syscall.Errno` of a raw system call, which Go passes
		as an `error` holding the number. Errno 0 matches no error target.
	**/
	@:go.name("Is")
	@:go.valueArgs("0")
	public static function errnoMatches(errno:beadshx.nativeextern.syscall.Errno, target:go.NativeError):Bool;
}

/** The bool distinguishes a matched typed nil from an unmatched error. */
@:goNative
class ErrorMatch<T> {
	public final value:T;
	public final matched:Bool;

	public function new(value:T, matched:Bool) {
		this.value = value;
		this.matched = matched;
	}
}
