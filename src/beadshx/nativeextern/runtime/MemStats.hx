package beadshx.nativeextern.runtime;

/**
	A standard-library `runtime.MemStats`, which `runtime.ReadMemStats` fills.
	Its byte and object counts are Go `uint64` values, which no Haxe carrier
	holds yet (haxe_go-ff1y), so text/template reads them from the struct.
**/
@:go.import("runtime")
@:go.package("runtime")
@:go.name("MemStats")
@:go.struct
@:goNative
extern class MemStats {
	/** Allocate an addressable zero `MemStats` for `runtime.ReadMemStats` to fill. */
	public function new();

	/** `MemStats.NumGC`: the number of completed garbage collection cycles. */
	@:go.name("NumGC") public var numGc:go.NativeUint32;
}
