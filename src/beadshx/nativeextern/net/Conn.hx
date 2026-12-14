package beadshx.nativeextern.net;

import beadshx.nativeextern.time.Time;

/** The standard-library `net.Conn` interface for server probes that drain the handshake before closing. */
@:go.import("net")
@:go.package("net")
@:go.name("Conn")
@:goNative
extern interface Conn {
	@:go.tupleReturn
	@:go.name("Read") public function read(buffer:go.NativeSlice<go.NativeByte>):ReadResult;

	@:go.tupleReturn
	@:go.name("Write") public function write(buffer:go.NativeSlice<go.NativeByte>):ReadResult;

	@:go.valueArgs("0")
	@:go.name("SetDeadline") public function setDeadline(deadline:Time):Null<go.NativeError>;

	@:go.valueArgs("0")
	@:go.name("SetReadDeadline") public function setReadDeadline(deadline:Time):Null<go.NativeError>;

	@:go.name("Close") public function close():go.Error;
}
