package beadshx.nativeextern.uuid;

/** Independent `github.com/google/uuid` CSPRNG UUIDv4 generator (backed by `crypto/rand`). */
@:go.import("github.com/google/uuid")
@:go.package("uuid")
@:goNative
extern class UuidPkg {
	@:go.name("NewString") public static function newString():String;
}
