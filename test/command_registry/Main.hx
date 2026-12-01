import beadshx.cli.CommandRegistry.COMMAND_ALIASES;
import beadshx.cli.CommandRegistry.COMMAND_EXTENSIONS;
import beadshx.cli.CommandRegistry.OWNED_COMMANDS;

/**
	Prints the command ownership registry (BHX-M06-03) as JSON.

	Why: the compatibility manifest gate compares the command paths that the
	parser accepts with the manifest's started commands. It must read the
	parser's own tables, not a copy and not the Haxe text.
	What: one JSON object with the three tables of
	src/beadshx/cli/CommandRegistry.hx, as they are declared:
	`{"commands": [...], "aliases": [{"name", "command"}], "extensions": [{"path", "waiver"}]}`.
	How: scripts/beadshx/check-compatibility-manifest.sh runs this program
	with `--interp` and passes its output to the gate's -command-registry.
**/
class Main {
	static function main():Void {
		final aliases = [
			for (alias in COMMAND_ALIASES)
				'{"name": ${quote(alias.name)}, "command": ${quote(alias.command)}}'
		];
		final extensions = [
			for (extension in COMMAND_EXTENSIONS)
				'{"path": ${quote(extension.path)}, "waiver": ${quote(extension.waiver)}}'
		];
		Sys.println('{\n  "commands": [${OWNED_COMMANDS.map(quote).join(", ")}],\n'
			+ '  "aliases": [${aliases.join(", ")}],\n'
			+ '  "extensions": [${extensions.join(", ")}]\n}');
	}

	static function quote(text:String):String {
		return haxe.Json.stringify(text);
	}
}
