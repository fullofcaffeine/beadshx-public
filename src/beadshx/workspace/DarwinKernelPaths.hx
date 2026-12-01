package beadshx.workspace;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.syscall.Errno;
import beadshx.nativeextern.syscall.SyscallPkg;
import beadshx.nativeextern.unix.DarwinUnixPkg;
import beadshx.nativeextern.unix.UnixPkg;
import beadshx.workspace.KernelPaths;
import go.NativeUintptr;

/**
	Upstream canonicalCaseFast (internal/utils/path_case_darwin.go) and the
	switch over its error in resolveCanonicalCase (internal/utils/path.go:85-94).

	Why: darwin's `fcntl(F_GETPATH)` names the path that a descriptor was
	opened by, with each name as the file system stores it. Upstream takes
	that answer first and lists directories only when there is none.

	What: for a directory or regular file, the kernel's path. A not-exist or
	`ENOTDIR` error of the lstat, the open or the fcntl call is
	KernelPathMissing. Each other error, another file type, and a buffer
	without a path before its first NUL are KernelPathUnanswered.

	How: upstream's steps in its order. It lstats the path, because opening a
	FIFO can block and opening a device can act. It opens the path
	`O_RDONLY|O_CLOEXEC|O_NONBLOCK`, and asks for the path in a zeroed buffer
	of MAXPATHLEN bytes. The descriptor is closed before the answer returns.
**/
@:goBuildConstraint("darwin")
@:keep
@:goNative
final class DarwinKernelPaths implements KernelPathPort {
	static final installed:Bool = KernelPathAccess.install(new DarwinKernelPaths());

	public function new() {}

	public function storedPath(path:String):KernelPathAnswer {
		final link = OsPkg.lstat(path);
		final linkError = link.value2;
		if (linkError != null)
			return missing(linkError) ? KernelPathMissing : KernelPathUnanswered;
		final info = link.value1;
		if (info == null || (!info.isDir() && !info.mode().isRegular()))
			return KernelPathUnanswered;
		final opened = UnixPkg.open(path, UnixPkg.oRdonly | UnixPkg.oCloexec | UnixPkg.oNonblock, go.NativeUint32.fromInt(0));
		final openError = opened.value2;
		if (openError != null)
			return missing(openError) ? KernelPathMissing : KernelPathUnanswered;
		final descriptor = opened.value1;
		final nul = BytesPkg.newBufferString("\x00").bytes();
		final buffer = BytesPkg.repeat(nul, DarwinUnixPkg.pathMax);
		final call = DarwinUnixPkg.syscall(DarwinUnixPkg.sysFcntl, NativeUintptr.fromInt(descriptor), DarwinUnixPkg.fGetpath,
			NativeUintptr.syscallAddress(buffer));
		UnixPkg.close(descriptor);
		if (failed(call.r1))
			return errnoMissing(call.err) ? KernelPathMissing : KernelPathUnanswered;
		final length = BytesPkg.indexByte(buffer, nul[0]);
		if (length <= 0)
			return KernelPathUnanswered;
		final text = BytesPkg.newBuffer(buffer);
		text.truncate(length);
		return KernelPathFound(text.stringValue());
	}

	/**
		Upstream's `errno != 0`, which haxe.go cannot compare. Go's darwin
		`Syscall` (syscall/asm_darwin_amd64.s and asm_darwin_arm64.s, which
		`unix.Syscall` jumps to) returns `r1 = -1` exactly when the kernel
		reports an error, and then a non-zero errno. A successful F_GETPATH
		returns 0.
	**/
	static function failed(r1:NativeUintptr):Bool {
		return NativeUintptr.toInt(r1) == -1;
	}

	/** Upstream's `errors.Is(err, fs.ErrNotExist) || errors.Is(err, syscall.ENOTDIR)`. */
	static function missing(error:go.NativeError):Bool {
		return Errors.matches(error, FsPkg.errNotExist) || Errors.matches(error, SyscallPkg.enotdir);
	}

	/** The same test for the errno of the fcntl call. */
	static function errnoMissing(errno:Errno):Bool {
		return Errors.errnoMatches(errno, FsPkg.errNotExist) || Errors.errnoMatches(errno, SyscallPkg.enotdir);
	}
}
