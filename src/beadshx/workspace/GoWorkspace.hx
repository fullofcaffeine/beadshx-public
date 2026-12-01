package beadshx.workspace;

import beadshx.config.ConfigKeys.ConfigSource;
import beadshx.config.ConfigProbes;
import beadshx.config.DirectoryConfigValue;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import beadshx.workspace.WorkspaceConfigFile.databasePath;
import beadshx.workspace.WorkspaceConfigFile.doltProxiedServerMode;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;
import beadshx.workspace.WorkspaceConfigFile.readConfigFile;

/** A -C directory as discovery resolves it. */
private enum DirectorySelection {
	/** The `.beads` directory that FindBeadsDirFrom found, or "" when -C is blank. */
	SelectedBeadsDir(beadsDir:String);

	/** The error that upstream's pre-run prints as `Error: <message>`. */
	SelectionFailed(message:String);
}

/**
	Workspace discovery for a -C directory and a --db value.

	Why: every command first finds the workspace, its database and the
	settings that discovery reads, before it opens a store. Upstream's
	pre-run does this through BEADS_DIR, which it sets to the selected
	workspace.
	What: a port of the former native workspacefacade's DiscoverFrom over
	upstream's FindBeadsDirFrom, FindBeadsDir and FindDatabasePath (see
	BeadsDirSearch), configfile.LoadForDiscovery (WorkspaceConfigFile),
	config.Initialize (LayeredConfig) and config.GetStringFromDir
	(DirectoryConfigValue). A --db value that names no file and is a database
	identifier selects a database by name, and an identifier that os.Stat
	fails for another reason refuses the selection. Any other value is a path
	whose owning workspace discovery finds: upstream's pre-run does not stat
	it, so also a path that os.Stat fails for, such as `/dev/null/x`, selects
	the directory that the path gives. A legacy config.json stays in place.
	How: the selected `.beads` directory is passed as a value where upstream
	reads BEADS_DIR, so discovery neither changes the environment nor prints:
	RedirectLookups prints the redirect warnings where upstream's own lookups
	run. Discovery opens no database; the commands that need the stored issue
	prefix read it themselves.
**/
@:goNative
final class GoWorkspace implements WorkspacePort {
	public function new() {}

	public function discover(directory:String, databasePath:String):WorkspaceDiscovery {
		final selected = switch resolveDirectory(directory) {
			case SelectedBeadsDir(beadsDir): beadsDir;
			case SelectionFailed(message): return InvalidSelection(selectionFailure(message));
		};
		if (databasePath == "")
			return discoverSelected(selected, "");
		// Upstream stats only a database identifier (cmd/bd/main.go:991-996).
		final error = validIdentifier(databasePath) ? OsPkg.stat(databasePath).value2 : null;
		if (error != null) {
			if (!OsPkg.isNotExist(error))
				return InvalidSelection(selectionFailure('--db ${StrconvPkg.quote(databasePath)}: ${error.text()}'));
			return discoverSelected(selected, databasePath);
		}
		var beadsDir = databaseBeadsDir(databasePath, selected);
		// Else upstream resolveCommandBeadsDir: the first .beads beside the path's directory or an ancestor.
		var parent = FilepathPkg.dir(databasePath);
		while (beadsDir == "" && parent != "" && parent != FilepathPkg.dir(parent)) {
			final candidate = FilepathPkg.join(parent, ".beads");
			if (RedirectSource.isDirectory(candidate))
				beadsDir = candidate;
			parent = FilepathPkg.dir(parent);
		}
		return discoverAt(beadsDir == "" ? FilepathPkg.dir(databasePath) : beadsDir, "");
	}
}

/**
	The `.beads` directory of a -C directory: its absolute form must be a
	directory, and FindBeadsDirFrom must find a project from it. Blank is no
	selection.
**/
private function resolveDirectory(directory:String):DirectorySelection {
	if (goTrimSpace(directory) == "")
		return SelectedBeadsDir("");
	final quoted = StrconvPkg.quote(directory);
	final absolute = FilepathPkg.abs(directory);
	final absoluteError = absolute.value2;
	if (absoluteError != null)
		return SelectionFailed('cannot resolve -C directory $quoted: ${absoluteError.message}');
	final information = OsPkg.stat(absolute.value1);
	final statError = information.value2;
	if (statError != null)
		return SelectionFailed('cannot use -C directory $quoted: ${statError.text()}');
	final found = information.value1;
	if (found == null || !found.isDir())
		return SelectionFailed('cannot use -C directory $quoted: not a directory');
	final beadsDir = BeadsDirSearch.findBeadsDirFrom(absolute.value1);
	return beadsDir == "" ? SelectionFailed('cannot use -C directory $quoted: no beads project found') : SelectedBeadsDir(beadsDir);
}

/**
	The selected workspace, or else the one that FindBeadsDir finds from
	BEADS_DIR and the current directory. `databaseName` is a --db database name.
**/
private function discoverSelected(beadsDir:String, databaseName:String):WorkspaceDiscovery {
	final found = beadsDir != "" ? beadsDir : BeadsDirSearch.findBeadsDir();
	return found == "" ? NotFound : discoverAt(found, databaseName);
}

/**
	The location of the workspace `beadsDir`, with what upstream reads while
	BEADS_DIR names it: config.Initialize's layers, the workspace's
	config.yaml prefix, the database that FindDatabasePath finds and the
	storage mode of its metadata.json.
**/
private function discoverAt(beadsDir:String, databaseName:String):WorkspaceDiscovery {
	final config = LayeredConfig.forWorkspace(beadsDir);
	var prefix = DirectoryConfigValue.read(beadsDir, "issue-prefix");
	if (prefix == "")
		prefix = DirectoryConfigValue.read(beadsDir, "issue_prefix");
	// FindDatabasePath reads metadata with a call that rewrites a legacy config.json as metadata.json.
	// The commands refuse a legacy-only workspace, so discovery leaves the database path empty there.
	final legacy = hasOnlyLegacyConfig(beadsDir) || hasOnlyLegacyConfig(redirectTarget(beadsDir));
	final databasePath = legacy ? "" : BeadsDirSearch.findDatabasePath(beadsDir, config);
	final fields = switch readConfigFile(beadsDir) {
		case ConfigFileFields(fields): fields;
		case ConfigFileAbsent | ConfigFileUnreadable: null;
	};
	final proxiedServer = fields != null && doltProxiedServerMode(fields);
	return Found({
		path: beadsDir,
		yamlPrefix: prefix,
		databasePath: databasePath,
		databaseName: databaseName,
		databaseMissing: databasePath == "" && fields != null && !doltServerMode(fields, config) && !proxiedServer,
		proxiedServer: proxiedServer,
		listLimitConfigured: config.source("list.limit") != DefaultSource,
		listLimit: config.getInt("list.limit")
	});
}

/**
	The workspace that owns the --db path `database`, as upstream's
	path-to-workspace mapping finds it, including a custom data directory:
	the first candidate with a configuration when the candidate, or its
	database path, is the path, or is the path's directory; each compared as
	given and made canonical. The candidates are the path when it is a
	directory, its directory, the `.beads` of each ancestor and each ancestor
	named `.beads`, the selected workspace, and FindBeadsDir's; each counts
	once by upstream's path comparison. "" for none.
**/
private function databaseBeadsDir(database:String, selectedBeadsDir:String):String {
	final actual = RedirectSource.canonicalizePath(database);
	final seen = new Map<String, Bool>();
	final candidates = new Array<String>();
	function add(candidate:String):Void {
		final key = RedirectSource.comparablePath(candidate);
		if (key == "" || seen.exists(key))
			return;
		seen.set(key, true);
		candidates.push(candidate);
	}
	function addAncestors(start:String):Void {
		var current = start;
		while (current != "" && current != FilepathPkg.dir(current)) {
			add(FilepathPkg.join(current, ".beads"));
			if (FilepathPkg.base(current) == ".beads")
				add(current);
			current = FilepathPkg.dir(current);
		}
	}
	if (RedirectSource.isDirectory(database))
		add(database);
	if (RedirectSource.isDirectory(actual))
		add(actual);
	add(FilepathPkg.dir(database));
	add(FilepathPkg.dir(actual));
	addAncestors(FilepathPkg.dir(database));
	addAncestors(FilepathPkg.dir(actual));
	add(selectedBeadsDir);
	add(BeadsDirSearch.findBeadsDir());

	for (candidate in candidates) {
		final fields = switch readConfigFile(candidate) {
			case ConfigFileFields(fields): fields;
			case ConfigFileAbsent | ConfigFileUnreadable: continue;
		};
		final configured = databasePath(fields, candidate);
		if (RedirectSource.samePath(candidate, database)
			|| RedirectSource.samePath(candidate, actual)
			|| RedirectSource.samePath(FilepathPkg.dir(database), candidate)
			|| RedirectSource.samePath(FilepathPkg.dir(actual), candidate)
			|| RedirectSource.samePath(configured, database)
			|| RedirectSource.samePath(configured, actual))
			return candidate;
	}
	return "";
}

/** Upstream dbidentifier.ValidateIdentifier: at most 64 letters, digits and underscores, not starting with a digit. */
private function validIdentifier(name:String):Bool {
	return name.length <= 64 && isEmbeddedDatabaseIdentifier(name);
}

/** What FindDatabasePath's redirect lookup reads for `beadsDir`: its redirect target, or "" without a redirect file. */
private function redirectTarget(beadsDir:String):String {
	return ConfigProbes.statSucceeds(FilepathPkg.join(beadsDir, "redirect")) ? RedirectSource.followRedirect(beadsDir) : "";
}

/** A config.json without metadata.json, which upstream's store open would rewrite. */
private function hasOnlyLegacyConfig(beadsDir:String):Bool {
	return beadsDir != ""
		&& ConfigProbes.statMissing(FilepathPkg.join(beadsDir, "metadata.json"))
		&& ConfigProbes.statSucceeds(FilepathPkg.join(beadsDir, "config.json"));
}

/**
	The diagnostic of a -C directory or --db path that selects no workspace,
	which upstream's pre-run prints as `Error: <error>` on stderr in every
	mode: a -C directory without a beads project is a missing workspace, and
	every other error refuses the selection itself.
**/
private function selectionFailure(message:String):Diagnostic {
	final code = StringTools.endsWith(message, ": no beads project found") ? NotFoundWorkspace : UsageInvalidSelection;
	return handleError(code, CauseMessage(message));
}
