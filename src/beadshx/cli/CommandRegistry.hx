package beadshx.cli;

/** An upstream alias of an owned command: `name` replaces the last word of `command`. */
typedef CommandAlias = {
	final name:String;
	final command:String;
}

/** A BeadsHX command that upstream does not have, and the approved waiver that covers it. */
typedef CommandExtension = {
	final path:String;
	final waiver:String;
}

/**
	The command ownership registry (BHX-M06-03): the upstream command paths
	that this build owns, which the manifest marks partial or implemented.

	Why: the parser must accept exactly the commands that the compatibility
	manifest marks started, their upstream aliases, and the BeadsHX extensions
	that an approved waiver covers. A hand-written list in the parser had no
	tie to the manifest.

	What: with COMMAND_ALIASES and COMMAND_EXTENSIONS, the one declared set of
	command paths that the parser accepts; the parser takes its command names
	from it. scripts/beadshx/check-compatibility-manifest.sh prints the three
	tables as JSON (test/command_registry) and fails when they differ from
	compatibility/manifests/beads-v1.2.1.json.

	How: a path is the words of a command, such as `dep list` for the manifest
	command `cmd:bd/dep/list`. The root command runs without a name, so it has
	no path here. Keep each table in byte order.
**/
final OWNED_COMMANDS:Array<String> = [
	"admin",
	"admin cleanup",
	"admin compact",
	"admin reset",
	"assign",
	"backup",
	"backup init",
	"backup remove",
	"backup restore",
	"backup status",
	"backup sync",
	"blocked",
	"bootstrap",
	"branch",
	"children",
	"close",
	"comments",
	"comments add",
	"comments list",
	"compact",
	"config",
	"config drift",
	"config get",
	"config list",
	"config show",
	"config validate",
	"conflicts",
	"conflicts list",
	"conflicts resolve",
	"conflicts show",
	"context",
	"count",
	"create",
	"defer",
	"delete",
	"dep",
	"dep add",
	"dep cycles",
	"dep list",
	"dep relate",
	"dep remove",
	"dep tree",
	"dep unrelate",
	"diff",
	"doctor",
	"dolt",
	"dolt clean-databases",
	"dolt commit",
	"dolt killall",
	"dolt pull",
	"dolt push",
	"dolt remote",
	"dolt remote add",
	"dolt remote list",
	"dolt remote remove",
	"dolt remote reset-data",
	"dolt set",
	"dolt show",
	"dolt start",
	"dolt status",
	"dolt stop",
	"dolt test",
	"duplicate",
	"duplicates",
	"epic",
	"epic close-eligible",
	"epic status",
	"events",
	"events export",
	"events prune",
	"events tail",
	"export",
	"find-duplicates",
	"gc",
	"graph",
	"graph check",
	"help",
	"history",
	"hooks",
	"hooks install",
	"hooks list",
	"hooks run",
	"hooks uninstall",
	"import",
	"info",
	"init",
	"label",
	"label add",
	"label list",
	"label list-all",
	"label remove",
	"link",
	"list",
	"merge-slot",
	"merge-slot acquire",
	"merge-slot check",
	"merge-slot create",
	"merge-slot release",
	"migrate",
	"migrate schema",
	"migrate sync",
	"note",
	"orphans",
	"ping",
	"prime",
	"priority",
	"promote",
	"prune",
	"purge",
	"q",
	"query",
	"ready",
	"reclaim",
	"rename",
	"rename-prefix",
	"reopen",
	"rules",
	"rules audit",
	"rules compact",
	"search",
	"serve",
	"show",
	"stale",
	"status",
	"statuses",
	"supersede",
	"sync",
	"todo",
	"todo add",
	"todo done",
	"todo list",
	"types",
	"unclaim",
	"undefer",
	"update",
	"upgrade",
	"upgrade ack",
	"upgrade review",
	"upgrade status",
	"vc",
	"vc commit",
	"vc merge",
	"vc status",
	"version",
	"where"
];

/** The upstream aliases of owned commands. */
final COMMAND_ALIASES:Array<CommandAlias> = [
	{name: "add", command: "backup init"},
	{name: "done", command: "close"},
	{name: "find-dups", command: "find-duplicates"},
	{name: "new", command: "create"},
	{name: "rm", command: "backup remove"},
	{name: "rm", command: "dep remove"},
	{name: "stats", command: "status"},
	{name: "view", command: "show"}
];

/** The BeadsHX extensions. `snapshot` is hidden, so the root help stays byte-equal to upstream's. */
final COMMAND_EXTENSIONS:Array<CommandExtension> = [{path: "snapshot", waiver: "waiver:snapshot-extension"}];

/** Whether cobra finds a command of this build for the first argument `name`; any other name is an unknown command. */
function acceptsCommandName(name:String):Bool {
	// Only the first word of a path names a command: `bdhx "dep list"` is an unknown command.
	for (path in OWNED_COMMANDS)
		if (path.split(" ")[0] == name)
			return true;
	for (alias in COMMAND_ALIASES)
		if (alias.name == name && alias.command.indexOf(" ") < 0)
			return true;
	for (extension in COMMAND_EXTENSIONS)
		if (extension.path == name)
			return true;
	return false;
}
