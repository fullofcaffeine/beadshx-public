import beadshx.config.DirectoryConfigValue;
import beadshx.diagnostic.Diagnostic.diagnosticMessage;
import beadshx.diagnostic.DiagnosticCode.diagnosticCodeId;
import beadshx.workspace.GoWorkspace;
import beadshx.workspace.RedirectSource;
import beadshx.workspace.WorkspaceDiscovery;
import sys.FileSystem;
import sys.io.File;
import sys.io.Process;

/** One discovery, run in a fresh process with its own current directory and variables. */
private typedef LocationCase = {
	final name:String;
	final cwd:String;

	/** `NAME=value` entries added to the probe's otherwise empty environment. */
	final environment:Array<String>;

	final directory:String;
	final database:String;
	final expected:String;
}

/** One `DirectoryConfigValue.read` of a dotted key, run in this process. */
private typedef DottedKeyCase = {
	final name:String;
	final beadsDir:String;
	final key:String;
	final expected:String;
}

/**
	Pins the workspace that `GoWorkspace.discover` finds for a -C directory and
	a --db value, as the native workspacefacade's DiscoverFrom found it.

	Why: every command asks for the workspace before it runs, and the native
	Go tests of that discovery (internal/beadshx/workspacefacade/facade_test.go)
	go away with the facade. This contract keeps each of their checks and adds
	the layouts they did not pin: Git worktrees, jj workspaces, the Git root
	that bounds the walk from the current directory, redirects, the --db forms,
	the metadata.json storage modes, the config.yaml prefix and list.limit.
	It also pins the dotted keys of `DirectoryConfigValue`, which reads the
	prefix: no discovery reads a dotted key, so those cases call it directly.

	How: each case runs this program again as a probe, with the case's current
	directory and only the variables it names, because upstream reads the Git
	context once per process. The probe prints the discovery, and the case
	must print nothing on stderr: discovery prints no warning. The fixtures
	live below the working directory, which the contract runner makes
	disposable, and no discovery may change them.
**/
class Main {
	static var root = "";
	static var checks = 0;
	static final failures = new Array<String>();

	static function main():Void {
		final arguments = Sys.args();
		if (arguments.length == 3 && arguments[0] == "--probe") {
			probe(arguments[1], arguments[2]);
			return;
		}
		try {
			contract();
		} catch (error:haxe.Exception) {
			Sys.stderr().writeString('workspace location contract failed: ${error.message}\n');
			Sys.exit(1);
		}
	}

	static function contract():Void {
		final created = Sys.getCwd() + "/workspace-location-contract";
		if (FileSystem.exists(created))
			throw '$created exists; the contract needs a fresh directory';
		FileSystem.createDirectory(created);
		root = RedirectSource.canonicalizePath(created);
		FileSystem.createDirectory('$root/user-home');
		final cases = fixtures();
		final dottedKeys = dottedKeyFixtures();
		final before = fingerprint(root);
		for (entry in cases)
			check(entry);
		for (entry in dottedKeys)
			checkDottedKey(entry);
		final after = fingerprint(root);
		if (after != before)
			failures.push('discovery changed the fixtures:\nbefore:\n$before\nafter:\n$after');
		checks++;
		if (failures.length > 0)
			throw '${failures.length} of $checks checks failed:\n${failures.join("\n")}';
		Sys.println('workspace location contracts: PASS ($checks checks)');
	}

	/** Prints one discovery, then whether it left BEADS_DIR and the current directory as they were. */
	static function probe(directory:String, database:String):Void {
		final beadsDir = Sys.getEnv("BEADS_DIR");
		final cwd = Sys.getCwd();
		final discovery = new GoWorkspace().discover(directory, database);
		Sys.println(describe(discovery));
		if (Sys.getEnv("BEADS_DIR") != beadsDir)
			Sys.println('BEADS_DIR changed from $beadsDir to ${Sys.getEnv("BEADS_DIR")}');
		if (Sys.getCwd() != cwd)
			Sys.println('current directory changed from $cwd to ${Sys.getCwd()}');
	}

	static function describe(discovery:WorkspaceDiscovery):String {
		return switch discovery {
			case Found(location):
				'found path=${location.path} prefix=${location.yamlPrefix} databasePath=${location.databasePath}' +
				' databaseName=${location.databaseName} missing=${location.databaseMissing} proxied=${location.proxiedServer}' +
				' limitConfigured=${location.listLimitConfigured} limit=${location.listLimit}';
			case NotFound: "not found";
			case InvalidSelection(diagnostic): 'invalid ${diagnosticCodeId(diagnostic.code)} ${diagnosticMessage(diagnostic)}';
		};
	}

	static function check(entry:LocationCase):Void {
		final environment = [
			'PATH=${Sys.getEnv("PATH")}',
			'HOME=$root/user-home',
			'XDG_CONFIG_HOME=$root/user-home/.config',
			"GIT_CONFIG_NOSYSTEM=1",
			"GIT_CONFIG_GLOBAL=/dev/null",
			'GIT_CEILING_DIRECTORIES=$root'
		].concat(entry.environment);
		final script = 'cd "$$1" || exit 97; shift; exec "$$@"';
		final arguments = ["-c", script, "sh", entry.cwd, "/usr/bin/env", "-i"].concat(environment)
			.concat([Sys.programPath(), "--probe", entry.directory, entry.database]);
		final process = new Process("/bin/sh", arguments);
		final stdout = process.stdout.readAll().toString();
		final stderr = process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		checks++;
		final actual = StringTools.rtrim(stdout);
		if (code != 0)
			failures.push('${entry.name}: the probe exited with $code\n$stdout$stderr');
		else if (stderr != "")
			failures.push('${entry.name}: discovery printed on stderr: ${haxe.Json.stringify(stderr)}');
		else if (actual != entry.expected)
			failures.push('${entry.name}:\nexpected: ${entry.expected}\nreceived: $actual');
	}

	static function fixtures():Array<LocationCase> {
		final cases = new Array<LocationCase>();
		function add(name:String, cwd:String, environment:Array<String>, directory:String, database:String, expected:String):Void {
			cases.push({
				name: name,
				cwd: cwd,
				environment: environment,
				directory: directory,
				database: database,
				expected: expected
			});
		}

		// -C selects the project of a nested directory without changing the caller's BEADS_DIR or directory.
		final nested = project("nested");
		mkdir('$nested/nested/deeper');
		add("nested -C directory", root, ['BEADS_DIR=$root/original-selection'], '$nested/nested/deeper', "", found('$nested/.beads', {missing: true}));
		add("relative -C directory", nested, [], "nested/deeper", "", found('$nested/.beads', {missing: true}));

		// config.yaml's list.limit reaches the location, and so does a BD_ or BEADS_ variable.
		final limited = project("limited");
		write('$limited/.beads/config.yaml', "list:\n  limit: 2\n");
		add("configured list limit", root, [], limited, "", found('$limited/.beads', {missing: true, limitConfigured: true, limit: 2}));
		add("BD_LIST_LIMIT", root, ["BD_LIST_LIMIT=7"], nested, "", found('$nested/.beads', {missing: true, limitConfigured: true, limit: 7}));
		// Viper binds only BD_LIST_LIMIT, but upstream's GetValueSource also counts BEADS_LIST_LIMIT.
		add("BEADS_LIST_LIMIT", root, ["BEADS_LIST_LIMIT=7"], nested, "", found('$nested/.beads', {missing: true, limitConfigured: true}));
		add("empty BD_LIST_LIMIT", root, ["BD_LIST_LIMIT="], nested, "", found('$nested/.beads', {missing: true, limitConfigured: true}));
		// Upstream's test-only BEADS_TEST_IGNORE_REPO_CONFIG drops the config.yaml of the Go module around the current directory.
		final module = project("module");
		write('$module/go.mod', "module fixture\n");
		write('$module/.beads/config.yaml', "list:\n  limit: 3\n");
		add("module config.yaml", module, [], "", "", found('$module/.beads', {missing: true, limitConfigured: true, limit: 3}));
		add("BEADS_TEST_IGNORE_REPO_CONFIG", module, ["BEADS_TEST_IGNORE_REPO_CONFIG=1"], "", "", found('$module/.beads', {missing: true}));
		add("BEADS_TEST_IGNORE_REPO_CONFIG outside the module", root, ["BEADS_TEST_IGNORE_REPO_CONFIG=1"], module, "",
			found('$module/.beads', {missing: true, limitConfigured: true, limit: 3}));

		// A -C directory that is missing, a file, or holds no project.
		final file = '$root/not-a-directory';
		write(file, "x");
		final empty = mkdir('$root/no-project');
		add("missing -C directory", root, [], '$root/missing', "",
			invalid("usage.invalid-selection", 'cannot use -C directory "$root/missing": stat $root/missing: no such file or directory'));
		add("-C file", root, [], file, "", invalid("usage.invalid-selection", 'cannot use -C directory "$file": not a directory'));
		add("-C directory without a project", root, [], empty, "", invalid("not-found.workspace", 'cannot use -C directory "$empty": no beads project found'));

		// Without -C, BEADS_DIR selects the workspace; a blank -C is no selection.
		final ambient = project("ambient");
		add("BEADS_DIR", root, ['BEADS_DIR=$ambient/.beads'], "", "", found('$ambient/.beads', {missing: true}));
		add("blank -C", root, ['BEADS_DIR=$ambient/.beads'], "   ", "", found('$ambient/.beads', {missing: true}));
		add("relative BEADS_DIR", ambient, ["BEADS_DIR=.beads"], "", "", found('$ambient/.beads', {missing: true}));
		// A BEADS_DIR without project files gives way to the walk from the current directory.
		final bare = mkdir('$root/bare/.beads');
		add("BEADS_DIR without project files", '$nested/nested', ['BEADS_DIR=$bare'], "", "", found('$nested/.beads', {missing: true}));
		add("no workspace", empty, [], "", "", "not found");

		// --db forms: the owning workspace of a database path, a database name, a missing path, an ancestor .beads.
		final owner = project("owner");
		mkdir('$owner/.beads/embeddeddolt');
		add("--db embedded database", root, [], "", '$owner/.beads/embeddeddolt', found('$owner/.beads', {databasePath: '$owner/.beads/embeddeddolt'}));
		add("--db workspace directory", root, [], "", '$owner/.beads', found('$owner/.beads', {databasePath: '$owner/.beads/embeddeddolt'}));
		final named = project("named");
		add("--db database name", root, [], named, "alternate_db", found('$named/.beads', {databaseName: "alternate_db", missing: true}));
		final longName = [for (_ in 0...65) "a"].join("");
		// A longer name is no identifier, so it is a path whose directory is the current one.
		add("--db name over 64 characters", root, [], named, longName, found(".", {}));
		add("--db missing path", root, [], "", '$root/missing/database', found('$root/missing', {}));
		mkdir('$root/sub/.beads');
		mkdir('$root/sub/data');
		add("--db below an ancestor .beads", root, [], "", '$root/sub/data/x', found('$root/sub/.beads', {}));
		// A name that names a file is a path: its directory is the current one.
		final local = project("local");
		write('$local/alternate_db', "");
		add("--db name of a file", local, [], "", "alternate_db", found(".", {}));
		// Upstream stats only an identifier, so a path that os.Stat fails for selects its directory too.
		add("--db below a file", root, [], "", '$file/x', found(file, {}));
		// A workspace directory of any name claims a database path inside it before an ancestor's .beads does.
		mkdir('$root/claimed/.beads');
		final claiming = mkdir('$root/claimed/workspace');
		write('$claiming/metadata.json', '{"backend":"dolt"}');
		add("--db inside a workspace directory", root, [], "", '$claiming/beads.db', found(claiming, {missing: true}));
		// metadata.json's dolt_data_dir names the database of the workspace that the current directory finds.
		final custom = project("custom", '{"backend":"dolt","dolt_data_dir":"$root/custom-data"}');
		mkdir('$root/custom-data');
		add("--db custom data directory", custom, [], "", '$root/custom-data', found('$custom/.beads', {databasePath: '$root/custom-data'}));

		// Storage modes from metadata.json and the environment.
		final shared = project("shared");
		add("shared server", root, ["BEADS_DOLT_SHARED_SERVER=1", "BEADS_DOLT_AUTO_START=0"], shared, "",
			found('$shared/.beads', {databasePath: '$shared/.beads/dolt'}));
		final server = project("server", '{"backend":"dolt","dolt_mode":"server"}');
		add("server mode", root, [], server, "", found('$server/.beads', {databasePath: '$server/.beads/dolt'}));
		final remote = project("remote", '{"backend":"dolt","dolt_server_host":"db.example.invalid"}');
		add("remote host", root, [], remote, "", found('$remote/.beads', {databasePath: '$remote/.beads/dolt'}));
		final proxied = project("proxied", '{"backend":"dolt","dolt_mode":"proxied-server"}');
		add("proxied server", root, [], proxied, "", found('$proxied/.beads', {proxied: true}));
		final sqlite = project("sqlite", '{"backend":"sqlite"}');
		mkdir('$sqlite/.beads/embeddeddolt');
		add("removed backend", root, [], sqlite, "", found('$sqlite/.beads', {missing: true}));
		final broken = project("broken", "{");
		mkdir('$broken/.beads/embeddeddolt');
		add("undecodable metadata.json", root, [], broken, "", found('$broken/.beads', {}));
		final noMetadata = mkdir('$root/no-metadata/.beads');
		write('$noMetadata/config.yaml', "issue-prefix: nm\n");
		mkdir('$noMetadata/dolt');
		add("no metadata.json", root, [], '$root/no-metadata', "", found(noMetadata, {prefix: "nm", databasePath: '$noMetadata/dolt'}));
		final dataDir = project("data-dir");
		mkdir('$root/data-dir-store');
		add("BEADS_DOLT_DATA_DIR", root, ['BEADS_DOLT_DATA_DIR=$root/data-dir-store'], dataDir, "",
			found('$dataDir/.beads', {databasePath: '$root/data-dir-store'}));

		// The config.yaml prefix: issue-prefix, else issue_prefix, as fmt prints the YAML value.
		for (prefix in [
			{name: "string", yaml: "issue-prefix: abc\n", expected: "abc"},
			{name: "underscore", yaml: "issue_prefix: under\n", expected: "under"},
			{name: "empty dash", yaml: "issue-prefix: \"\"\nissue_prefix: z\n", expected: "z"},
			{name: "integer", yaml: "issue-prefix: 0x1F\n", expected: "31"},
			{name: "float", yaml: "issue-prefix: 1e6\n", expected: "1e+06"},
			{name: "boolean", yaml: "issue-prefix: True\n", expected: "true"},
			{name: "null", yaml: "issue-prefix: ~\n", expected: "<nil>"},
			{name: "list", yaml: "issue-prefix: [a, 2]\n", expected: "[a 2]"},
			{name: "map", yaml: "issue-prefix: {b: 1, a: x}\n", expected: "map[a:x b:1]"},
			{name: "date", yaml: "issue-prefix: 2001-12-14\n", expected: "2001-12-14 00:00:00 +0000 UTC"},
			{name: "quoted date", yaml: "issue-prefix: \"2001-12-14\"\n", expected: "2001-12-14"},
			{name: "timestamp", yaml: "issue-prefix: 2001-12-14T21:59:43.10-05:00\n", expected: "2001-12-14 21:59:43.1 -0500 -0500"},
			{name: "leading zero", yaml: "issue-prefix: 010\n", expected: "8"},
			{name: "absent key", yaml: "other: x\n", expected: ""},
			{name: "empty file", yaml: "", expected: ""},
			{name: "null document", yaml: "~\n", expected: ""},
			{name: "other case", yaml: "Issue-Prefix: up\n", expected: ""},
			{name: "duplicate key", yaml: "issue-prefix: a\nissue-prefix: b\n", expected: ""},
			{name: "not a mapping", yaml: "- issue-prefix\n", expected: ""}
		]) {
			final workspace = project('prefix-${StringTools.replace(prefix.name, " ", "-")}');
			write('$workspace/.beads/config.yaml', prefix.yaml);
			add('config.yaml prefix: ${prefix.name}', root, [], workspace, "", found('$workspace/.beads', {prefix: prefix.expected, missing: true}));
		}

		// A legacy config.json stays in place: discovery reads it without the metadata.json rewrite.
		final legacy = legacyProject("legacy");
		add("legacy -C directory", root, [], legacy, "", found('$legacy/.beads', {missing: true, limitConfigured: true, limit: 2}));
		add("legacy --db path", root, [], "", '$legacy/.beads', found('$legacy/.beads', {missing: true, limitConfigured: true, limit: 2}));
		final legacyTarget = legacyProject("legacy-target");
		final legacySource = mkdir('$root/legacy-source/.beads');
		write('$legacySource/redirect', '$legacyTarget/.beads\n');
		add("redirect to a legacy workspace", root, [], '$root/legacy-source', "",
			found('$legacyTarget/.beads', {missing: true, limitConfigured: true, limit: 2}));

		// A workspace whose redirect names a legacy workspace has no database path either.
		final legacyStore = legacyProject("legacy-store");
		mkdir('$legacyStore/.beads/embeddeddolt');
		final legacyPointer = project("legacy-pointer");
		write('$legacyPointer/.beads/redirect', '$legacyStore/.beads\n');
		add("--db workspace that redirects to a legacy workspace", root, [], "", '$legacyPointer/.beads', found('$legacyPointer/.beads', {missing: true}));

		// Redirects: a relative target, a target without project files, and a chain.
		final target = project("target");
		final source = mkdir('$root/source/.beads');
		write('$source/redirect', "# comment\n\n../target/.beads\n");
		add("redirect", root, [], '$root/source', "", found('$target/.beads', {missing: true}));
		add("BEADS_DIR with a redirect", root, ['BEADS_DIR=$source'], "", "", found('$target/.beads', {missing: true}));
		final ignored = project("ignored");
		mkdir('$root/no-project-target/.beads');
		write('$ignored/.beads/redirect', '$root/no-project-target/.beads\n');
		add("redirect to a target without project files", root, [], ignored, "", found('$ignored/.beads', {missing: true}));
		// A chain stops at its first target, whose own redirect still names the database.
		final middle = project("middle");
		write('$middle/.beads/redirect', '$target/.beads\n');
		final chained = project("chained");
		write('$chained/.beads/redirect', '$middle/.beads\n');
		add("redirect chain", root, [], chained, "", found('$middle/.beads', {missing: true}));

		// Upstream finds database files with filepath.Glob, which reads the directory's own brackets as a pattern:
		// `lone[1]/.beads/*.db` matches only below `lone1`, and `pair[1]` finds the database file of `pair1`.
		write('$root/lone[1]/.beads/beads.db', "");
		add("database file below a bracketed directory", root, [], '$root/lone[1]', "",
			invalid("not-found.workspace", 'cannot use -C directory "$root/lone[1]": no beads project found'));
		write('$root/pair[1]/.beads/beads.db', "");
		write('$root/pair1/.beads/beads.db', "");
		add("bracketed directory beside a database file", root, [], '$root/pair[1]', "", found('$root/pair[1]/.beads', {}));
		add("database file", root, [], '$root/pair1', "", found('$root/pair1/.beads', {}));
		final backups = mkdir('$root/backups/.beads');
		write('$backups/vc.db', "");
		write('$backups/beads.backup.db', "");
		add("backup and vc.db files", root, [], '$root/backups', "",
			invalid("not-found.workspace", 'cannot use -C directory "$root/backups": no beads project found'));

		// Symbolic links and letter case: discovery names the stored path.
		final link = '$root/link-to-nested';
		run("ln", ["-s", nested, link]);
		add("-C through a symbolic link", root, [], link, "", found('$nested/.beads', {missing: true}));
		add("BEADS_DIR through a symbolic link", root, ['BEADS_DIR=$link/.beads'], "", "", found('$nested/.beads', {missing: true}));
		final upper = '$root/NESTED';
		if (Sys.systemName() == "Mac" && FileSystem.exists(upper)) {
			add("-C in another letter case", root, [], upper, "", found('$nested/.beads', {missing: true}));
			add("BEADS_DIR in another letter case", root, ['BEADS_DIR=$upper/.beads'], "", "", found('$nested/.beads', {missing: true}));
		}

		// The walk from the current directory stops at the Git root; the walk from -C does not.
		final repository = project("repository");
		git(repository, ["init", "-q"]);
		mkdir('$repository/a/b');
		add("walk to the repository root", '$repository/a/b', [], "", "", found('$repository/.beads', {missing: true}));
		final outer = project("outer");
		final inner = mkdir('$outer/inner');
		git(inner, ["init", "-q"]);
		add("walk stops at a nested repository", inner, [], "", "", "not found");
		add("-C walks past a nested repository", root, [], inner, "", found('$outer/.beads', {missing: true}));
		add("walk outside a repository", '$nested/nested/deeper', [], "", "", found('$nested/.beads', {missing: true}));

		// A linked Git worktree without its own database uses the main checkout's.
		final main = mkdir('$root/main');
		git(main, ["init", "-q"]);
		write('$main/.beads/metadata.json', '{"backend":"dolt"}');
		git(main, ["add", ".beads/metadata.json"]);
		git(main, ["commit", "-q", "-m", "tracked metadata"]);
		mkdir('$main/.beads/embeddeddolt');
		git(main, ["worktree", "add", "-q", "-b", "feature", '$root/main-worktree']);
		final worktree = '$root/main-worktree';
		final mainFound = found('$main/.beads', {databasePath: '$main/.beads/embeddeddolt'});
		add("worktree", worktree, [], "", "", mainFound);
		add("worktree subdirectory", mkdir('$worktree/sub'), [], "", "", mainFound);
		add("-C worktree", root, [], worktree, "", mainFound);
		// A worktree whose redirect names another workspace uses that one.
		final redirected = mkdir('$root/redirected');
		git(redirected, ["init", "-q"]);
		git(redirected, ["commit", "-q", "--allow-empty", "-m", "initial"]);
		git(redirected, ["worktree", "add", "-q", "-b", "redirected", '$root/redirected-worktree']);
		write('$root/redirected-worktree/.beads/redirect', '$target/.beads\n');
		add("worktree redirect", '$root/redirected-worktree', [], "", "", found('$target/.beads', {missing: true}));
		// A worktree with a database of its own keeps it.
		final separate = mkdir('$root/separate');
		git(separate, ["init", "-q"]);
		git(separate, ["commit", "-q", "--allow-empty", "-m", "initial"]);
		mkdir('$separate/.beads/embeddeddolt');
		write('$separate/.beads/metadata.json', '{"backend":"dolt"}');
		git(separate, ["worktree", "add", "-q", "-b", "separate", '$root/separate-worktree']);
		mkdir('$root/separate-worktree/.beads/embeddeddolt');
		write('$root/separate-worktree/.beads/metadata.json', '{"backend":"dolt"}');
		add("worktree with its own database", '$root/separate-worktree', [], "", "",
			found('$root/separate-worktree/.beads', {databasePath: '$root/separate-worktree/.beads/embeddeddolt'}));

		// A jj secondary workspace with inherited metadata uses the primary workspace's database.
		final primary = project("jj-primary");
		mkdir('$primary/.jj/repo');
		mkdir('$primary/.beads/embeddeddolt');
		final secondary = project("jj-secondary");
		mkdir('$secondary/.jj');
		write('$secondary/.jj/repo', "../../jj-primary/.jj/repo\n");
		final primaryFound = found('$primary/.beads', {databasePath: '$primary/.beads/embeddeddolt'});
		add("jj secondary workspace", secondary, [], "", "", primaryFound);
		add("-C jj secondary workspace", root, [], secondary, "", primaryFound);
		return cases;
	}

	/**
		Workspaces whose config.yaml `DirectoryConfigValue.read` reads with a
		dotted key. It walks the nested mappings as upstream
		config.GetStringFromDir does; the expected values are upstream's.
	**/
	static function dottedKeyFixtures():Array<DottedKeyCase> {
		final cases = new Array<DottedKeyCase>();
		function add(name:String, yaml:String, key:String, expected:String):Void {
			final beadsDir = mkdir('$root/dotted-${StringTools.replace(name, " ", "-")}');
			write('$beadsDir/config.yaml', yaml);
			cases.push({
				name: name,
				beadsDir: beadsDir,
				key: key,
				expected: expected
			});
		}
		add("nested scalar", "dolt:\n  auto-start: false\n", "dolt.auto-start", "false");
		add("three levels", "a:\n  b:\n    c: deep\n", "a.b.c", "deep");
		add("nested mapping", "a:\n  b: {d: 1, c: x}\n", "a.b", "map[c:x d:1]");
		add("nested null", "dolt:\n  port: ~\n", "dolt.port", "<nil>");
		add("absent parent", "other: x\n", "dolt.port", "");
		add("scalar parent", "dolt: x\n", "dolt.port", "");
		add("null parent", "dolt: ~\n", "dolt.port", "");
		add("list parent", "dolt: [port]\n", "dolt.port", "");
		add("absent child", "dolt:\n  host: h\n", "dolt.port", "");
		// Upstream walks the parts, so it never reads a top-level key that contains a dot.
		add("literal dotted key", "dolt.port: 1\n", "dolt.port", "");
		return cases;
	}

	static function checkDottedKey(entry:DottedKeyCase):Void {
		checks++;
		final actual = DirectoryConfigValue.read(entry.beadsDir, entry.key);
		if (actual != entry.expected)
			failures.push('config.yaml dotted key ${entry.name}:\nexpected: ${entry.expected}\nreceived: $actual');
	}

	/** The expected probe line for a found workspace; unnamed fields hold the facade's defaults. */
	static function found(path:String, fields:{
		?prefix:String,
		?databasePath:String,
		?databaseName:String,
		?missing:Bool,
		?proxied:Bool,
		?limitConfigured:Bool,
		?limit:Int
	}):String {
		final prefix = fields.prefix == null ? "" : fields.prefix;
		final databasePath = fields.databasePath == null ? "" : fields.databasePath;
		final databaseName = fields.databaseName == null ? "" : fields.databaseName;
		final missing = fields.missing == true;
		final proxied = fields.proxied == true;
		final limitConfigured = fields.limitConfigured == true;
		final limit = fields.limit == null ? 50 : fields.limit;
		return 'found path=$path prefix=$prefix databasePath=$databasePath databaseName=$databaseName missing=$missing proxied=$proxied'
			+ ' limitConfigured=$limitConfigured limit=$limit';
	}

	static function invalid(code:String, message:String):String {
		return 'invalid $code $message';
	}

	/** A project directory whose `.beads` holds `metadata` as metadata.json. */
	static function project(name:String, metadata = '{"backend":"dolt"}'):String {
		final directory = '$root/$name';
		mkdir('$directory/.beads');
		write('$directory/.beads/metadata.json', metadata);
		return directory;
	}

	/** A project with a legacy config.json and no metadata.json; its config.yaml lets a redirect select it. */
	static function legacyProject(name:String):String {
		final directory = '$root/$name';
		mkdir('$directory/.beads');
		write('$directory/.beads/config.json', '{"backend":"dolt","dolt_mode":"embedded","dolt_database":"legacy"}');
		write('$directory/.beads/config.yaml', "list:\n  limit: 2\n");
		return directory;
	}

	static function mkdir(path:String):String {
		FileSystem.createDirectory(path);
		return path;
	}

	static function write(path:String, content:String):Void {
		FileSystem.createDirectory(haxe.io.Path.directory(path));
		File.saveContent(path, content);
	}

	static function git(directory:String, arguments:Array<String>):Void {
		run("git", [
			"-C",
			directory,
			"-c",
			"user.name=fixture",
			"-c",
			"user.email=fixture@example.invalid",
			"-c",
			"commit.gpgsign=false",
			"-c",
			"init.defaultBranch=main"
		].concat(arguments));
	}

	static function run(command:String, arguments:Array<String>):Void {
		final process = new Process(command, arguments);
		final output = process.stdout.readAll().toString() + process.stderr.readAll().toString();
		final code = process.exitCode();
		process.close();
		if (code != 0)
			throw '$command ${arguments.join(" ")} exited with $code: $output';
	}

	/** Each path below `directory` outside Git's own data, with its size for a file. */
	static function fingerprint(directory:String):String {
		final entries = new Array<String>();
		function visit(path:String):Void {
			final names = FileSystem.readDirectory(path);
			names.sort((first, second) -> first < second ? -1 : (first > second ? 1 : 0));
			for (name in names) {
				final child = '$path/$name';
				if (name == ".git")
					continue;
				if (FileSystem.isDirectory(child)) {
					entries.push('$child/');
					visit(child);
				} else {
					entries.push('$child ${FileSystem.stat(child).size}');
				}
			}
		}
		visit(directory);
		return entries.join("\n");
	}
}
