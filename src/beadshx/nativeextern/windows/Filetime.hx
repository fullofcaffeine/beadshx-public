package beadshx.nativeextern.windows;

/** Windows `windows.Filetime` (`LowDateTime`, `HighDateTime`) for process creation timestamps. */
@:go.import("golang.org/x/sys/windows")
@:go.package("windows")
@:go.name("Filetime")
@:go.struct
@:goNative
extern class Filetime {
	public function new();

	@:go.name("LowDateTime") public var lowDateTime(default, never):go.NativeUint32;
	@:go.name("HighDateTime") public var highDateTime(default, never):go.NativeUint32;
}
