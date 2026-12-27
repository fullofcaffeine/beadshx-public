package beadshx.store.uow;

#if macro
import haxe.crypto.Sha256;
import haxe.io.Path;
import haxe.macro.Context;
import haxe.macro.Expr;
import sys.FileSystem;
import sys.io.File;
#end

/** One frozen SQL schema migration file embedded at compile time with its SHA-256 content hash. */
typedef EmbeddedSchemaMigration = {
	final version:Int;
	final name:String;
	final sql:String;
	final contentHash:String;
	final hasCall:Bool;
}

/**
	Compile-time loader for the frozen Dolt SQL schema migrations of the pinned
	Beads v1.2.1 target (`internal/storage/schema/migrations/*.up.sql` and
	`migrations/ignored/*.up.sql`).

	Why: `bdhx init` and `bdhx bootstrap` must materialize the exact v1.2.1
	schema (main v1..v65 + ignored v1..v24) with exact SHA-256 `content_hash`
	cursor rows so databases created by `bdhx` are byte-for-byte compatible
	with upstream `bd` and have zero Go islands or upstream Go imports.
**/
final class SchemaMigrationEmbed {
	/**
		Embeds all main-lane `.up.sql` migrations sorted by version number.
		Runs at Haxe compile time and expands into a plain Haxe array literal.
	**/
	public static macro function loadMainMigrations():ExprOf<Array<EmbeddedSchemaMigration>> {
		return loadFromRelativeDir("internal/storage/schema/migrations");
	}

	/**
		Embeds all ignored-lane (clone-local) `.up.sql` migrations sorted by version number.
		Runs at Haxe compile time and expands into a plain Haxe array literal.
	**/
	public static macro function loadIgnoredMigrations():ExprOf<Array<EmbeddedSchemaMigration>> {
		return loadFromRelativeDir("internal/storage/schema/migrations/ignored");
	}

	#if macro
	/** Resolves the repository root from this source file's path regardless of caller CWD. */
	static function repoRoot():String {
		final selfPath = Path.normalize(Context.resolvePath("beadshx/store/uow/SchemaMigrationEmbed.hx"));
		// <repo>/src/beadshx/store/uow/SchemaMigrationEmbed.hx -> walk up 5 directories.
		var dir = Path.directory(selfPath);
		for (_ in 0...4)
			dir = Path.directory(dir);
		return dir;
	}

	/** Reads every `NNNN_*.up.sql` file in `relDir`, sorts by version, and emits typed literals. */
	static function loadFromRelativeDir(relDir:String):ExprOf<Array<EmbeddedSchemaMigration>> {
		final absDir = Path.join([repoRoot(), relDir]);
		if (!FileSystem.exists(absDir) || !FileSystem.isDirectory(absDir))
			Context.error('schema migration directory not found: $relDir', Context.currentPos());

		final callRegex = ~/(?:^|;|\n)[ \t]*CALL[ \t]/i;
		final items = new Array<EmbeddedSchemaMigration>();
		for (entry in FileSystem.readDirectory(absDir)) {
			if (!StringTools.endsWith(entry, ".up.sql"))
				continue;
			final fullPath = Path.join([absDir, entry]);
			if (FileSystem.isDirectory(fullPath))
				continue;
			final underscore = entry.indexOf("_");
			final version = underscore > 0 ? Std.parseInt(entry.substr(0, underscore)) : null;
			if (version == null || version <= 0)
				Context.error('invalid schema migration filename: $entry', Context.currentPos());
			final rawBytes = File.getBytes(fullPath);
			final sql = rawBytes.toString();
			final hash = Sha256.make(rawBytes).toHex();
			Context.registerModuleDependency(Context.getLocalModule(), fullPath);
			items.push({
				version: version,
				name: entry,
				sql: sql,
				contentHash: hash,
				hasCall: callRegex.match(sql)
			});
		}

		items.sort((a, b) -> a.version - b.version);
		final pos = Context.currentPos();
		final exprs:Array<Expr> = [
			for (item in items)
				{
					expr: EObjectDecl([
						{field: "version", expr: macro $v{item.version}},
						{field: "name", expr: macro $v{item.name}},
						{field: "sql", expr: macro $v{item.sql}},
						{field: "contentHash", expr: macro $v{item.contentHash}},
						{field: "hasCall", expr: macro $v{item.hasCall}}
					]),
					pos: pos
				}
		];
		return {expr: EArrayDecl(exprs), pos: pos};
	}
	#end
}
