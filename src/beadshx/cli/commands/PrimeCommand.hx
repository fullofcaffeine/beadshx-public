package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.Invocation;
import beadshx.cli.PrimeRenderer.AgentProfile;
import beadshx.cli.PrimeRenderer.PrimeRenderInputs;
import beadshx.cli.PrimeRenderer.renderPrimeCliContext;
import beadshx.cli.PrimeRenderer.renderPrimeHookJson;
import beadshx.cli.PrimeRenderer.renderPrimeMcpContext;
import beadshx.cli.PrimeRenderer.renderPrimeMemoriesOnly;
import beadshx.cli.PrimeRenderer.resolveAgentProfile;
import beadshx.cli.PrimeRenderer.resolvePrimeMemoryCaps;
import beadshx.cli.PrimeRunner;
import beadshx.config.LayeredConfig;

/**
	Per-domain handler for `bd prime` (`cmd/bd/prime.go`,
	`cmd/bd/prime_divergence.go`), dispatched via `DomainCommandRouter`.

	Why: `bd prime` is a `noDbCommands` session-start hook command that ALWAYS
	exits `0` (emitting silent output or an empty `--hook-json` envelope when no
	`.beads` workspace is resolved) and lazily opens storage only when injecting
	persistent memories (`kv.memory.*`).
**/
final class PrimeCommand implements CommandGroupSpec {
	public final name:String = "prime";

	/** Creates the `prime` command handler. */
	public function new() {}

	/**
		Reports whether this group owns execution of `command`.

		@param command Parsed CLI command variant.
		@return `true` only for `Command.Prime`.
	**/
	public function handles(command:Command):Bool {
		return command == Prime;
	}

	/**
		Executes `bd prime`, enforcing upstream precedence:
		1. No workspace -> exit `0` silently (or empty `--hook-json` envelope).
		2. `--memories-only` -> only truncation directive + memories (bypasses custom `PRIME.md` and `--no-memories`).
		3. Custom `PRIME.md` (unless `--export`) -> custom markdown + optional memories (no divergence reminder).
		4. Default MCP vs CLI markdown + optional memories + `primeDivergenceReminder`.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Always `0`.
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		final req = invocation.primeReq;

		function emit(content:String):Void {
			if (req.hookJson)
				ctx.output.writeStdout(renderPrimeHookJson(content));
			else
				ctx.output.writeStdout(content);
		}

		final beadsDir = PrimeRunner.resolveBeadsDir(invocation.directory, invocation.databasePath);
		if (beadsDir == "") {
			if (req.hookJson)
				ctx.output.writeStdout(renderPrimeHookJson(""));
			return 0;
		}

		final config = LayeredConfig.forWorkspace(beadsDir);
		final caps = resolvePrimeMemoryCaps(req.maxMemories, req.maxMemoriesSet, config.getInt("prime.max-memories"), req.maxMemoryChars,
			req.maxMemoryCharsSet, config.getInt("prime.max-memory-chars"));

		var mcpMode = PrimeRunner.isMcpActive();
		if (req.full)
			mcpMode = false;
		if (req.mcp)
			mcpMode = true;

		final stealthMode = req.stealth || config.getBool("no-git-ops");

		// --memories-only takes precedence over custom PRIME.md, --export, and --no-memories.
		if (req.memoriesOnly) {
			final mem = PrimeRunner.loadMemories(beadsDir, invocation.databaseName, false, caps.maxCount, caps.maxChars);
			emit(renderPrimeMemoriesOnly(mem));
			return 0;
		}

		// Custom PRIME.md override (bypassed by --export); appends memories unless --no-memories.
		if (!req.exportMode) {
			final custom = PrimeRunner.readCustomPrimeContent(beadsDir, invocation.directory);
			if (custom != null) {
				var content = custom;
				if (!req.noMemories) {
					final mem = PrimeRunner.loadMemories(beadsDir, invocation.databaseName, false, caps.maxCount, caps.maxChars);
					if (mem != "")
						content += mem;
				}
				emit(content);
				return 0;
			}
		}

		final ephemeral = PrimeRunner.isEphemeralBranch(invocation.directory);
		final noPush = config.getBool("no-push");
		final localOnly = !PrimeRunner.hasGitRemote(invocation.directory);
		final syncRemote = config.getString("sync.remote") != "" ? config.getString("sync.remote") : config.getString("sync.git-remote");
		final doltSync = syncRemote != "";

		// Lazily resolve agent.profile only in branches that consult it, matching upstream warning behavior.
		var profile:AgentProfile = ProfileConservative;
		if (!stealthMode && (localOnly || (!ephemeral && !noPush))) {
			final resolvedProfile = resolveAgentProfile(config.getString("agent.profile"));
			if (resolvedProfile.warning != null)
				ctx.output.writeStderr(resolvedProfile.warning);
			profile = resolvedProfile.profile;
		}

		final redirect = PrimeRunner.redirectInfo(invocation.directory);
		final memories = req.noMemories ? "" : PrimeRunner.loadMemories(beadsDir, invocation.databaseName, mcpMode, caps.maxCount, caps.maxChars);

		final renderInputs:PrimeRenderInputs = {
			stealthMode: stealthMode,
			ephemeral: ephemeral,
			noPush: noPush,
			localOnly: localOnly,
			doltSync: doltSync,
			profile: profile,
			isRedirected: redirect.isRedirected,
			redirectTargetDir: redirect.targetDir,
			memories: memories
		};

		final body = mcpMode ? renderPrimeMcpContext(renderInputs) : renderPrimeCliContext(renderInputs);
		final reminder = PrimeRunner.primeDivergenceReminder(invocation.directory);
		emit(body + reminder);
		return 0;
	}
}
