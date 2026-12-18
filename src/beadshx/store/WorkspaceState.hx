package beadshx.store;

import haxe.io.Path;

/** Reads optional local runtime state without treating absence as failure. */
function readLastTouchedId(beadsDir:String):String {
	final path = Path.join([beadsDir, "last-touched"]);
	if (!sys.FileSystem.exists(path))
		return "";
	try {
		return StringTools.trim(sys.io.File.getContent(path));
	} catch (_:haxe.Exception) {
		return "";
	}
}

/**
	Best-effort writer for `.beads/last-touched` matching upstream `SetLastTouchedID`
	(`cmd/bd/last_touched.go:64-84`). Silently ignores write errors.
**/
function writeLastTouchedId(beadsDir:String, issueId:String):Void {
	if (beadsDir == "" || issueId == "")
		return;
	final path = Path.join([beadsDir, "last-touched"]);
	try {
		sys.io.File.saveContent(path, issueId + "\n");
	} catch (_:haxe.Exception) {}
}
