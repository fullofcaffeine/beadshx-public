package beadshx.nativeextern.filepath;

import beadshx.nativeextern.os.PathResult;

/** Exact standard-library path algebra, so config paths compare like upstream's. */
@:go.import("path/filepath")
@:go.package("filepath")
@:goNative
extern class FilepathPkg {
	@:go.name("Clean") public static function clean(path:String):String;
	@:go.name("Join") public static function join(elements:haxe.Rest<String>):String;
	@:go.name("Dir") public static function dir(path:String):String;
	@:go.name("Base") public static function base(path:String):String;
	@:go.name("IsAbs") public static function isAbs(path:String):Bool;

	@:go.tupleReturn
	@:go.name("EvalSymlinks") public static function evalSymlinks(path:String):PathResult;

	/** `filepath.Split`: the path up to and including its last separator, and the rest. */
	@:go.tupleReturn
	@:go.name("Split") public static function split(path:String):SplitResult;

	/**
		`filepath.Glob`: the names that match `pattern`, in lexical order. Upstream
		builds its patterns by joining a directory to `*.db`, so the directory's
		own `*`, `?`, `[` and `\\` characters match as pattern syntax too. The
		error is only `filepath.ErrBadPattern`.
	**/
	@:go.tupleReturn
	@:go.name("Glob") public static function glob(pattern:String):GlobResult;

	/** `filepath.Abs`: the path joined to the working directory that `os.Getwd` reports, then cleaned. */
	@:go.tupleReturn
	@:go.name("Abs") public static function abs(path:String):PathResult;

	/** `filepath.Rel`: returns a relative path that is lexically equivalent to `targpath` when joined to `basepath`. */
	@:go.tupleReturn
	@:go.name("Rel") public static function rel(basepath:String, targpath:String):PathResult;
}
