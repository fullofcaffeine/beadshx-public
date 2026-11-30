package beadshx.nativeextern.when;

/** Typed carrier for `(*when.Parser).Parse`'s `(*when.Result, error)`. */
@:goNative
final class ParseResult {
	public var value1(default, null):Null<Result>;
	public var value2(default, null):Null<go.Error>;

	public function new(value1:Null<Result>, value2:Null<go.Error>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
