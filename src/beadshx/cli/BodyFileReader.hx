package beadshx.cli;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.io.IoPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.term.TermPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.StoreResult;

/**
	Confined `@:goNative` file and stdin reader matching upstream `readBodyFile`
	(`cmd/bd/flags.go:189-210`) plus best-effort `.beads/last-touched` writer.

	Why: keeps `Application.hx` free of direct `os`/`io`/`bytes` native calls so
	`NativeAuthorityGate` stays clean while preserving Go's verbatim byte reads
	and exact `failed to open file` / `failed to read file` error prefixes.
**/
@:goNative
final class BodyFileReader {
	/** Reports whether standard input is attached to a terminal (`term.IsTerminal(int(os.Stdin.Fd()))`). */
	public static function isStdinTerminal():Bool {
		return OsPkg.stdin != null && TermPkg.isTerminal(go.NativeUintptr.toInt(OsPkg.stdin.fd()));
	}

	/** Reads `filePath` verbatim, or drains `os.Stdin` when `filePath == "-"`. */
	public static function read(filePath:String):StoreResult<String> {
		if (filePath == "-") {
			final drained = IoPkg.readAll(OsPkg.stdin);
			if (drained.value2 != null)
				return Failure('failed to read file: ${drained.value2.text()}');
			return Success(BytesPkg.newBuffer(drained.value1).stringValue());
		}
		final opened = OsPkg.open(filePath);
		if (opened.value2 != null || opened.value1 == null)
			return Failure('failed to open file: ${opened.value2 != null ? opened.value2.text() : filePath}');
		final file = opened.value1;
		final drained = IoPkg.readAll(file);
		file.close();
		if (drained.value2 != null)
			return Failure('failed to read file: ${drained.value2.text()}');
		return Success(BytesPkg.newBuffer(drained.value1).stringValue());
	}

	/** Best-effort upstream `SetLastTouchedID` (`cmd/bd/last_touched.go:64-84`, `0600` + `Chtimes`). */
	public static function writeLastTouched(beadsDir:String, issueId:String):Void {
		if (beadsDir == "" || issueId == "")
			return;
		final path = FilepathPkg.join(beadsDir, "last-touched");
		final payload = BytesPkg.newBufferString(issueId + "\n").bytes();
		if (OsPkg.writeFile(path, payload, FsPkg.fileMode(384)) != null)
			return;
		final now = TimePkg.now();
		OsPkg.chtimes(path, now, now);
	}
}
