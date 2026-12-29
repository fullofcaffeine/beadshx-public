package beadshx.cli.commands;

import beadshx.cli.ServeRules.ERR_SERVE_EMBEDDED;
import beadshx.cli.ServeRules.ERR_SERVE_READONLY;
import beadshx.cli.ServeRules.SERVE_DEFAULT_ADDR;
import beadshx.cli.ServeRules.SERVE_TOKEN_FILE_ENV;
import beadshx.cli.ServeRules.ValidatedBindAddr;
import beadshx.cli.ServeRules.renderPostureWarning;
import beadshx.cli.ServeRules.serveHelp;
import beadshx.cli.ServeRules.validateAllowedHost;
import beadshx.cli.ServeRules.validateAuthPosture;
import beadshx.cli.ServeRules.validateBindAddr;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
#if (go || go_output)
import beadshx.cli.Command;
import beadshx.cli.InfoChanges;
import beadshx.cli.Invocation;
import beadshx.cli.ServeHttpServer;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.store.SqlIssueFilter.IssueListConfigLayers;
import beadshx.workspace.WorkspaceLocation;
#end

/** Parsed CLI flags for `bd serve` (`cmd/bd/serve.go`). */
typedef ServeInvocation = {
	final addr:String;
	final allowNonLoopback:Bool;
	final authTokenFile:String;
	final authTokenFileExplicit:Bool;
	final insecureNoAuth:Bool;
	final allowedHosts:Array<String>;
}

/** Validated startup plan produced before binding any socket or opening storage. */
typedef ServeValidatedPlan = {
	final bind:ValidatedBindAddr;
	final effectiveTokenFile:String;
	final allowNonLoopback:Bool;
	final insecureNoAuth:Bool;
	final allowedHosts:Array<String>;
	final postureWarning:Null<String>;
}

/**
	Per-domain CLI handler for `bd serve` Slice 1 (`cmd/bd/serve.go`,
	`beadshx-m13-03`).

	Why: kept separate from `Command.hx` / `DomainCommandRouter.hx` during
	Wave 7 Slice 3 so it merges cleanly without conflict, while providing both
	pure flag/posture validation (`--interp` testable) and the full Go-native
	server launch entrypoint.
**/
final class ServeCommand #if (go || go_output) implements CommandGroupSpec #end {
	#if (go || go_output)
	public final name:String = "serve";

	/** Creates the `bd serve` command group handler. */
	public function new() {}

	/** Reports whether `command` is `bd serve`. */
	public function handles(command:Command):Bool {
		return command == Serve;
	}

	/** Dispatches `bd serve` using the parsed `ServeInvocation` and build version. */
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return runServe(ctx, invocation, invocation.serveReq, InfoChanges.currentVersion);
	}
	#end

	/** Default `bd version` string reported in `GET /v0/beads/context` when unset. */
	public static inline final DEFAULT_BD_VERSION = "1.2.1";

	/** Returns the default `ServeInvocation` matching Cobra flag defaults. */
	public static function defaultInvocation():ServeInvocation {
		return {
			addr: SERVE_DEFAULT_ADDR,
			allowNonLoopback: false,
			authTokenFile: "",
			authTokenFileExplicit: false,
			insecureNoAuth: false,
			allowedHosts: []
		};
	}

	/** Renders the exact `bd serve --help` page with `globalFlags`. */
	public static function renderHelp(globalFlags:String):String {
		return serveHelp(globalFlags);
	}

	/**
		Resolves the effective `--auth-token-file` path: an explicit flag takes
		precedence (even if empty), otherwise `BEADS_SERVE_TOKEN_FILE` applies.
	**/
	public static function resolveEffectiveTokenFile(flagValue:String, flagExplicit:Bool, envValue:String):String {
		if (flagExplicit)
			return goTrimSpace(flagValue);
		final trimmedFlag = goTrimSpace(flagValue);
		if (trimmedFlag != "")
			return trimmedFlag;
		return goTrimSpace(envValue);
	}

	/**
		Pure startup preflight for `bd serve` (`cmd/bd/serve.go:590-625`):
		1. Refuses `--readonly` immediately (every bound server publishes `:claim`).
		2. Validates `--addr` (numeric IP literal + `0..65535` + loopback guard).
		3. Validates auth posture (`--allow-non-loopback`, `--auth-token-file`, `--insecure-no-auth`).
		4. Validates every `--allowed-host` entry.
		5. Computes the optional non-loopback stderr posture warning.
	**/
	public static function validateServeInvocation(req:ServeInvocation, strictReadonly:Bool, envTokenFile:String):StoreResult<ServeValidatedPlan> {
		if (strictReadonly)
			return Failure(ERR_SERVE_READONLY);
		final addr = (req.addr == null || req.addr == "") ? SERVE_DEFAULT_ADDR : req.addr;
		final bind = switch validateBindAddr(addr, req.allowNonLoopback) {
			case Failure(err): return Failure(err);
			case Success(v): v;
		};
		final effectiveTokenFile = resolveEffectiveTokenFile(req.authTokenFile, req.authTokenFileExplicit, envTokenFile);
		final hasTokenFile = effectiveTokenFile != "";
		switch validateAuthPosture(req.allowNonLoopback, hasTokenFile, req.insecureNoAuth) {
			case Failure(err):
				return Failure(err);
			case Success(_):
		}
		final cleanAllowedHosts = new Array<String>();
		if (req.allowedHosts != null) {
			for (entry in req.allowedHosts) {
				switch validateAllowedHost(entry) {
					case Failure(err):
						return Failure(err);
					case Success(clean):
						cleanAllowedHosts.push(clean);
				}
			}
		}
		return Success({
			bind: bind,
			effectiveTokenFile: effectiveTokenFile,
			allowNonLoopback: req.allowNonLoopback,
			insecureNoAuth: req.insecureNoAuth,
			allowedHosts: cleanAllowedHosts,
			postureWarning: renderPostureWarning(addr, req.allowNonLoopback, hasTokenFile, req.insecureNoAuth)
		});
	}

	#if (go || go_output)
	/**
		Executes `bd serve` against a discovered workspace (invoked by
		`DomainCommandRouter` once wired in the integration pass).
	**/
	public static function runServe(ctx:CommandContext, invocation:Invocation, serveReq:ServeInvocation, bdVersion:String = DEFAULT_BD_VERSION):Int {
		final envTokenFile = environmentValue(SERVE_TOKEN_FILE_ENV);
		final initialReadonly = invocation.readonly == true;
		switch validateServeInvocation(serveReq, initialReadonly, envTokenFile) {
			case Failure(err):
				return failServe(ctx, err);
			case Success(_):
		}

		return ctx.withIssueQuery(invocation, (_, location) -> runWithWorkspace(ctx, invocation, location, serveReq, envTokenFile, bdVersion));
	}

	static function runWithWorkspace(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation, serveReq:ServeInvocation, envTokenFile:String,
			bdVersion:String):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		final strictReadonly = ctx.strictReadonly(invocation, config);
		final plan = switch validateServeInvocation(serveReq, strictReadonly, envTokenFile) {
			case Failure(err):
				return failServe(ctx, err);
			case Success(p): p;
		};

		// Embedded-mode refusal (`cmd/bd/serve.go:619`): bd serve requires a Dolt SQL server.
		if (!location.proxiedServer && !ctx.opensServerStore(location))
			return failServe(ctx, ERR_SERVE_EMBEDDED);

		if (plan.postureWarning != null)
			ctx.output.writeStderr(plan.postureWarning);

		final projectId = switch readMetadataFields(location.path) {
			case MetadataFields(fields):
				final pid = fields.get("project_id");
				pid != null ? pid : "";
			case MetadataAbsent | MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported | MetadataFieldsLegacyOnly:
				"";
		};
		final repoRoot = FilepathPkg.dir(location.path);
		final doltMode = location.proxiedServer ? "proxied" : "server";
		final layers:IssueListConfigLayers = {
			customTypes: ctx.yamlCustomTypes(config),
			customStatuses: ctx.yamlCustomStatuses(config),
			infraTypes: []
		};

		final runtimeCfg:ServeHttpServer.ServeRuntimeConfig = {
			beadsDir: location.path,
			repoRoot: repoRoot,
			database: location.databaseName != "" ? location.databaseName : "beads",
			databaseOverride: invocation.databaseName,
			projectId: projectId,
			bdVersion: bdVersion,
			doltMode: doltMode,
			proxiedServer: location.proxiedServer,
			nodeId: ctx.localNodeId(location),
			addr: plan.bind.raw,
			allowNonLoopback: plan.allowNonLoopback,
			authTokenFile: plan.effectiveTokenFile,
			insecureNoAuth: plan.insecureNoAuth,
			allowedHosts: plan.allowedHosts,
			configLayers: layers
		};

		return switch ServeHttpServer.listenAndServe(runtimeCfg, text -> ctx.output.writeStdout(text), text -> ctx.output.writeStderr(text)) {
			case Success(_): 0;
			case Failure(err): failServe(ctx, err);
		};
	}

	/**
		Reports a `bd serve` refusal or startup error matching upstream's
		unsilenced Cobra `RunE` (`HandleError` + `Error: exit code 1` + `Usage:`).
	**/
	static function failServe(ctx:CommandContext, message:String):Int {
		final help = serveHelp(ctx.upstreamGlobalFlags());
		final usageIdx = help.indexOf("Usage:\n");
		final usage = usageIdx >= 0 ? help.substr(usageIdx) : help;
		ctx.output.writeStderr('Error: $message\nError: exit code 1\n$usage\n');
		return 1;
	}
	#end
}
