package beadshx.nativeextern.exec;

import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.os.PathResult;

/** Exact standard-library process construction; the process runs in the current directory unless `Cmd.dir` is set. */
@:go.import("os/exec")
@:go.package("exec")
@:goNative
extern class ExecPkg {
	@:go.name("Command") public static function command(name:String, arguments:haxe.Rest<String>):Cmd;

	/** A process that Go kills when `context` ends before it exits. */
	@:go.name("CommandContext") public static function commandContext(context:Context, name:String, arguments:haxe.Rest<String>):Cmd;

	/** `exec.LookPath`: searches for an executable named `file` in the directories named by `PATH`. */
	@:go.tupleReturn
	@:go.name("LookPath") public static function lookPath(file:String):PathResult;
}
