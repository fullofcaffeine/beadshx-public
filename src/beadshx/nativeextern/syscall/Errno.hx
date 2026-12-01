package beadshx.nativeextern.syscall;

/** Opaque native `syscall.Errno` value (Go `type Errno uintptr`), the error number of a raw system call. */
@:go.import("syscall")
@:go.package("syscall")
@:go.name("Errno")
@:go.valueType
extern class Errno {}
