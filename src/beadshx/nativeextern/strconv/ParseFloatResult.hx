package beadshx.nativeextern.strconv;

/** Typed carrier for `strconv.ParseFloat` value and error results. */
@:goNative
class ParseFloatResult {
	public var value1(default, null):Float;
	public var value2(default, null):Null<go.Error>;

	public function new(value1:Float, value2:Null<go.Error>) {
		this.value1 = value1;
		this.value2 = value2;
	}
}
