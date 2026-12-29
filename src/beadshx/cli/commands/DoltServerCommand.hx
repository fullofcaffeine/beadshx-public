package beadshx.cli.commands;

import beadshx.cli.ServeRules.ERR_DOLT_KILLALL_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_SET_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_START_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_STOP_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_TEST_EMBEDDED;
import beadshx.cli.ServeRules.doltKillallHelp;
import beadshx.cli.ServeRules.doltSetHelp;
import beadshx.cli.ServeRules.doltStartHelp;
import beadshx.cli.ServeRules.doltStopHelp;
import beadshx.cli.ServeRules.doltTestHelp;
import beadshx.cli.TerminalStyles;
import beadshx.store.DoltServerLifecycle;
import beadshx.store.DoltServerLifecycle.DoltServerState;
import beadshx.store.DoltServerLifecycle.DoltSetApplyResult;
import beadshx.store.ProxiedControlClient;
import beadshx.store.ProxiedControlClient.ProxiedForceStopReport;
import beadshx.workspace.VersionTrackingRules.escapeVersionJsonHtml;
import haxe.Json as HaxeJson;
#if (go || go_output)
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.DoltRemoteRuntime;
import beadshx.store.DoltServerLifecycle.DoltSetApplyOutcome;
import beadshx.store.ProxiedControlClient.ProxiedShutdownOutcome;
import beadshx.store.ServerOpen;
import beadshx.store.ServerOpenRules;
#end

/** Server-lifecycle `bd dolt` subcommands owned by Wave 7 Slice 3 (`beadshx-m13-03`). */
enum DoltServerSubcommand {
	DoltStart;
	DoltStop;
	DoltTest;
	DoltSet;
	DoltKillall;
}

/** Parsed invocation payload for `bd dolt start|stop|test|set|killall`. */
typedef DoltServerInvocation = {
	final subcommand:DoltServerSubcommand;
	final force:Bool;
	final setKey:String;
	final setValue:String;
	final updateConfig:Bool;
}

/** Backend record sub-object inside `bd dolt stop --force --json` (`cmd/bd/dolt.go:913-922`). */
typedef DoltStopBackendJsonResult = {
	final recordFound:Bool;
	final recordPath:String;
	final lockWasHeld:Bool;
	final pid:Int;
	final executable:String;
	final processWasGone:Bool;
	final signalSent:Bool;
	final quarantinedPath:String;
}

/** Shared JSON + human carrier for `bd dolt stop [--force]` (`cmd/bd/dolt.go:890-909`). */
typedef DoltStopJsonResult = {
	final stopped:Bool;
	final force:Bool;
	final forcedRecovery:Bool;
	final verified:Null<Bool>;
	final verifiedShutdownError:String;
	final recordFound:Bool;
	final recordPath:String;
	final recordLeftAlone:Bool;
	final lockWasHeld:Bool;
	final pid:Int;
	final executable:String;
	final executableVerified:Null<Bool>;
	final processWasGone:Bool;
	final signalSent:Bool;
	final processLeftAlone:Bool;
	final quarantinedPath:String;
	final backend:Null<DoltStopBackendJsonResult>;
	final error:String;
}

/**
	Per-domain CLI handler for `bd dolt start`, `bd dolt stop [--force]`,
	`bd dolt test`, `bd dolt set <key> <value> [--update-config]`, and
	`bd dolt killall` (`cmd/bd/dolt.go`, `beadshx-m13-03`).

	Why: intentionally kept separate from `DoltCommand.hx` so Wave 7 Slice 3
	has zero merge conflict with Wave 4/5 Dolt commands. Pure renderers and
	refusals compile under `--interp`; Go-native runtime entrypoints dispatch
	through `DoltServerLifecycle` and `ProxiedControlClient`.
**/
final class DoltServerCommand {
	/** Returns the exact upstream embedded-mode refusal string for `subcommand`. */
	public static function embeddedRefusal(subcommand:DoltServerSubcommand):String {
		return switch subcommand {
			case DoltStart: ERR_DOLT_START_EMBEDDED;
			case DoltStop: ERR_DOLT_STOP_EMBEDDED;
			case DoltTest: ERR_DOLT_TEST_EMBEDDED;
			case DoltSet: ERR_DOLT_SET_EMBEDDED;
			case DoltKillall: ERR_DOLT_KILLALL_EMBEDDED;
		};
	}

	/** Renders the exact upstream `--help` text for `subcommand`. */
	public static function renderHelp(subcommand:DoltServerSubcommand, globalFlags:String):String {
		return switch subcommand {
			case DoltStart: doltStartHelp(globalFlags);
			case DoltStop: doltStopHelp(globalFlags);
			case DoltTest: doltTestHelp(globalFlags);
			case DoltSet: doltSetHelp(globalFlags);
			case DoltKillall: doltKillallHelp(globalFlags);
		};
	}

	/** Renders human stdout for a newly started local Dolt SQL server (`cmd/bd/dolt.go:801-811`). */
	public static function renderDoltStartHuman(state:DoltServerState):String {
		final lines = [
			'Dolt server started (PID ${state.pid}, port ${state.port})',
			'  Data: ${state.dataDir}',
			'  Logs: ${state.logPath}'
		];
		if (state.sharedServer)
			lines.push("  Mode: shared server");
		if (state.debugMode) {
			lines.push("  Debug: on (loglevel=debug, --prof cpu)");
			lines.push('  Profile dir: ${state.profileDir}');
			lines.push("  Note: cpu.pprof is written when the server exits cleanly (bd dolt stop).");
		}
		return lines.join("\n") + "\n";
	}

	/** Constructs a simple non-forced stop result for direct or verified proxied shutdown. */
	public static function buildNormalStopResult(force:Bool, verified:Null<Bool> = null):DoltStopJsonResult {
		return {
			stopped: true,
			force: force,
			forcedRecovery: false,
			verified: verified,
			verifiedShutdownError: "",
			recordFound: false,
			recordPath: "",
			recordLeftAlone: false,
			lockWasHeld: false,
			pid: 0,
			executable: "",
			executableVerified: null,
			processWasGone: false,
			signalSent: false,
			processLeftAlone: false,
			quarantinedPath: "",
			backend: null,
			error: ""
		};
	}

	/**
		Builds the structured `DoltStopJsonResult` from a proxied `--force`
		recovery report (`cmd/bd/dolt.go:924-969`).
	**/
	public static function buildForcedStopResult(shutdownError:String, report:ProxiedForceStopReport, forceError:Null<String>):DoltStopJsonResult {
		var exeVerified:Null<Bool> = null;
		if (report.executable != "")
			exeVerified = ProxiedControlClient.isAllowedForceStopExecutable(report.executable);
		final processLeftAlone = report.recordFound && !report.processWasGone && !report.signalSent;
		final recordLeftAlone = report.recordFound && report.quarantinedPath == "";
		var backend:Null<DoltStopBackendJsonResult> = null;
		if (report.backend != null) {
			backend = {
				recordFound: report.backend.recordFound,
				recordPath: report.backend.recordPath,
				lockWasHeld: report.backend.lockWasHeld,
				pid: report.backend.pid,
				executable: report.backend.executable,
				processWasGone: report.backend.processWasGone,
				signalSent: report.backend.signalSent,
				quarantinedPath: report.backend.quarantinedPath
			};
		}
		return {
			stopped: forceError == null,
			force: true,
			forcedRecovery: true,
			verified: false,
			verifiedShutdownError: shutdownError,
			recordFound: report.recordFound,
			recordPath: report.recordPath,
			recordLeftAlone: recordLeftAlone,
			lockWasHeld: report.lockWasHeld,
			pid: report.pid,
			executable: report.executable,
			executableVerified: exeVerified,
			processWasGone: report.processWasGone,
			signalSent: report.signalSent,
			processLeftAlone: processLeftAlone,
			quarantinedPath: report.quarantinedPath,
			backend: backend,
			error: forceError != null ? forceError : ""
		};
	}

	/** Renders human stdout for `bd dolt stop [--force]` (`cmd/bd/dolt.go:986-1044`). */
	public static function renderDoltStopHuman(result:DoltStopJsonResult):String {
		if (!result.forcedRecovery)
			return "Dolt server stopped.\n";
		final lines = ['Verified shutdown refused: ${result.verifiedShutdownError}'];
		if (result.error == "") {
			lines.push("Dolt server stopped with --force.");
		} else if (result.processLeftAlone) {
			lines.push("Force stop refused; the recorded process was left alone.");
		} else {
			lines.push("Force stop incomplete; completed actions are reported below.");
		}
		if (result.recordFound)
			lines.push('  Record: ${result.recordPath}');
		if (result.pid != 0)
			lines.push('  PID: ${result.pid}');
		if (result.executable != "") {
			if (result.executableVerified == true) {
				lines.push('  Executable: ${result.executable} (matched bd/dolt)');
			} else {
				lines.push('  Executable: ${result.executable} (not bd/dolt)');
			}
		}
		if (result.signalSent) {
			lines.push("  Process: signal sent");
		} else if (result.processWasGone) {
			lines.push("  Process: already gone; no signal sent");
		} else if (result.processLeftAlone) {
			lines.push("  Process: left alone; no signal sent");
		}
		if (result.quarantinedPath != "") {
			lines.push('  Record quarantined: ${result.quarantinedPath}');
		} else if (result.recordLeftAlone) {
			lines.push("  Record: left unchanged");
		}
		if (result.backend != null) {
			final b = result.backend;
			lines.push('  Backend record: ${b.recordPath}');
			if (b.pid != 0)
				lines.push('  Backend PID: ${b.pid}');
			if (b.signalSent) {
				lines.push("  Backend process: signal sent");
			} else if (b.processWasGone) {
				lines.push("  Backend process: already gone; no signal sent");
			} else {
				lines.push("  Backend process: left alone; no signal sent");
			}
			if (b.quarantinedPath != "") {
				lines.push('  Backend record quarantined: ${b.quarantinedPath}');
			} else {
				lines.push("  Backend record: left unchanged");
			}
		}
		return lines.join("\n") + "\n";
	}

	/** Renders JSON stdout for `bd dolt stop [--force] --json` matching Go `outputJSON` (`cmd/bd/dolt.go:975-979`). */
	public static function renderDoltStopJson(result:DoltStopJsonResult, envelope:Bool = false):String {
		final entries = new Array<{final key:String; final rendered:String;}>();
		entries.push({key: "stopped", rendered: result.stopped ? "true" : "false"});
		entries.push({key: "force", rendered: result.force ? "true" : "false"});
		if (result.forcedRecovery)
			entries.push({key: "forced_recovery", rendered: "true"});
		if (result.verified != null)
			entries.push({key: "verified", rendered: result.verified ? "true" : "false"});
		if (result.verifiedShutdownError != "")
			entries.push({key: "verified_shutdown_error", rendered: escapeJsonString(result.verifiedShutdownError)});
		if (result.recordFound)
			entries.push({key: "record_found", rendered: "true"});
		if (result.recordPath != "")
			entries.push({key: "record_path", rendered: escapeJsonString(result.recordPath)});
		if (result.recordLeftAlone)
			entries.push({key: "record_left_alone", rendered: "true"});
		if (result.lockWasHeld)
			entries.push({key: "lock_was_held", rendered: "true"});
		if (result.pid != 0)
			entries.push({key: "pid", rendered: Std.string(result.pid)});
		if (result.executable != "")
			entries.push({key: "executable", rendered: escapeJsonString(result.executable)});
		if (result.executableVerified != null)
			entries.push({key: "executable_verified", rendered: result.executableVerified ? "true" : "false"});
		if (result.processWasGone)
			entries.push({key: "process_was_gone", rendered: "true"});
		if (result.signalSent)
			entries.push({key: "signal_sent", rendered: "true"});
		if (result.processLeftAlone)
			entries.push({key: "process_left_alone", rendered: "true"});
		if (result.quarantinedPath != "")
			entries.push({key: "quarantined_path", rendered: escapeJsonString(result.quarantinedPath)});
		if (result.backend != null)
			entries.push({key: "backend", rendered: renderStopBackendJson(result.backend, envelope ? "    " : "  ")});
		if (result.error != "")
			entries.push({key: "error", rendered: escapeJsonString(result.error)});
		return formatOutputJsonObject(entries, envelope);
	}

	/** Renders human stdout for `bd dolt test` (`cmd/bd/dolt.go:2199-2207`). */
	public static function renderDoltTestHuman(host:String, port:Int, ok:Bool, styles:TerminalStyles):String {
		final buf = new StringBuf();
		buf.add('Testing connection to $host:$port...\n');
		if (ok) {
			buf.add('${styles.renderPass("✓ Connection successful")}\n');
		} else {
			buf.add('${styles.renderWarn("✗ Connection failed")}\n');
			buf.add("\nStart the server with: bd dolt start\n");
		}
		return buf.toString();
	}

	/** Renders JSON stdout for `bd dolt test --json` matching Go `outputJSON` (`cmd/bd/dolt.go:2186-2190`). */
	public static function renderDoltTestJson(host:String, port:Int, ok:Bool, envelope:Bool = false):String {
		final entries = [
			{key: "connection_ok", rendered: ok ? "true" : "false"},
			{key: "host", rendered: escapeJsonString(host)},
			{key: "port", rendered: Std.string(port)}
		];
		return formatOutputJsonObject(entries, envelope);
	}

	/** Renders human stdout for `bd dolt set <key> <value> [--update-config]` (`cmd/bd/dolt.go:2118-2165`). */
	public static function renderDoltSetHuman(applied:DoltSetApplyResult, styles:TerminalStyles):String {
		if (applied.key == "shared-server") {
			if (applied.value == "true") {
				return [
					"Shared server mode enabled.",
					"All projects will use a single Dolt server at ~/.beads/shared-server/.",
					"Each project's data remains isolated in its own database."
				].join("\n") + "\n";
			}
			return "Shared server mode disabled. Each project will use its own Dolt server.\n";
		}
		final lines = ['Set ${applied.key} = ${applied.value} (in ${applied.location})'];
		final yamlWarning = applied.yamlWarning;
		if (yamlWarning != null && yamlWarning != "") {
			final prefix = "Warning: failed to update config.yaml: ";
			var warnLine = '${prefix}${yamlWarning}';
			if (StringTools.startsWith(yamlWarning, prefix))
				warnLine = yamlWarning;
			lines.push(styles.renderWarn(warnLine));
		} else if (applied.yamlUpdated && applied.yamlKey != "") {
			lines.push('Set ${applied.yamlKey} = ${applied.value} (in config.yaml)');
		}
		return lines.join("\n") + "\n";
	}

	/** Renders JSON stdout for `bd dolt set <key> <value> --json` matching Go `outputJSON` (`cmd/bd/dolt.go:2109-2150`). */
	public static function renderDoltSetJson(applied:DoltSetApplyResult, envelope:Bool = false):String {
		final entries = new Array<{final key:String; final rendered:String;}>();
		if (applied.yamlUpdated && applied.location == "metadata.json")
			entries.push({key: "config_yaml_updated", rendered: "true"});
		entries.push({key: "key", rendered: escapeJsonString(applied.key)});
		entries.push({key: "location", rendered: escapeJsonString(applied.location)});
		entries.push({key: "value", rendered: escapeJsonString(applied.value)});
		return formatOutputJsonObject(entries, envelope);
	}

	/** Renders human stdout for `bd dolt killall` (`cmd/bd/dolt.go:1372-1376`). */
	public static function renderDoltKillallHuman(killed:Array<Int>):String {
		if (killed == null || killed.length == 0)
			return "No orphan dolt servers found.\n";
		final pidText = [for (p in killed) Std.string(p)].join(" ");
		return 'Killed ${killed.length} orphan dolt server(s): [$pidText]\n';
	}

	static function escapeJsonString(value:String):String {
		return escapeVersionJsonHtml(HaxeJson.stringify(value));
	}

	static function formatOutputJsonObject(entries:Array<{final key:String; final rendered:String;}>, envelope:Bool):String {
		final sorted = entries.copy();
		if (!envelope)
			sorted.push({key: "schema_version", rendered: "1"});
		sorted.sort((a, b) -> a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
		if (envelope) {
			final innerLines = [for (e in sorted) '    ${escapeJsonString(e.key)}: ${e.rendered}'];
			return '{\n  "data": {\n${innerLines.join(",\n")}\n  },\n  "schema_version": 1\n}\n';
		}
		final lines = [for (e in sorted) '  ${escapeJsonString(e.key)}: ${e.rendered}'];
		return '{\n${lines.join(",\n")}\n}\n';
	}

	static function renderStopBackendJson(b:DoltStopBackendJsonResult, indent:String):String {
		final entries = new Array<{final key:String; final rendered:String;}>();
		if (b.recordFound)
			entries.push({key: "record_found", rendered: "true"});
		if (b.recordPath != "")
			entries.push({key: "record_path", rendered: escapeJsonString(b.recordPath)});
		if (b.lockWasHeld)
			entries.push({key: "lock_was_held", rendered: "true"});
		if (b.pid != 0)
			entries.push({key: "pid", rendered: Std.string(b.pid)});
		if (b.executable != "")
			entries.push({key: "executable", rendered: escapeJsonString(b.executable)});
		if (b.processWasGone)
			entries.push({key: "process_was_gone", rendered: "true"});
		if (b.signalSent)
			entries.push({key: "signal_sent", rendered: "true"});
		if (b.quarantinedPath != "")
			entries.push({key: "quarantined_path", rendered: escapeJsonString(b.quarantinedPath)});
		entries.sort((a, b) -> a.key < b.key ? -1 : a.key > b.key ? 1 : 0);
		if (entries.length == 0)
			return "{}";
		final childIndent = indent + "  ";
		final lines = [for (e in entries) '${childIndent}${escapeJsonString(e.key)}: ${e.rendered}'];
		return '{\n${lines.join(",\n")}\n${indent}}';
	}

	#if (go || go_output)
	/**
		Executes `bd dolt start|stop|test|set|killall` without opening a Dolt
		SQL store (`cmd/bd/main.go` `noDbCommands`, `cmd/bd/dolt.go`), so
		`start`, `stop`, `test`, `set`, and `killall` work even when the server
		is not running yet.
	**/
	public static function runDoltServer(ctx:CommandContext, invocation:Invocation, req:DoltServerInvocation):Int {
		final beadsDir = DoltRemoteRuntime.resolveDoltBeadsDir(invocation.directory);
		if (req.subcommand == DoltKillall) {
			final killallConfig = beadsDir != "" ? LayeredConfig.forWorkspace(beadsDir) : LayeredConfig.atStartup();
			var usesSqlServer = false;
			if (beadsDir != "") {
				final meta = switch DoltRemoteRuntime.loadWorkspaceMetadata(beadsDir) {
					case Failure(err):
						return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(err)));
					case Success(m): m;
				};
				usesSqlServer = meta.doltMode == "server" || meta.proxiedServer || killallConfig.sharedServerMode();
			} else {
				usesSqlServer = killallConfig.sharedServerMode();
			}
			if (!usesSqlServer)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(embeddedRefusal(DoltKillall)));
			if (ctx.strictReadonly(invocation, killallConfig))
				return ctx.runFailure(invocation.output, ctx.readOnlyRefusal("dolt killall", false));
			return runKillall(ctx, invocation, beadsDir);
		}

		if (beadsDir == "")
			return ctx.runFailure(invocation.output, handleError(NotFoundWorkspace, CauseMessage("no beads database found")));

		final meta = switch DoltRemoteRuntime.loadWorkspaceMetadata(beadsDir) {
			case Failure(err):
				return ctx.runFailure(invocation.output, handleError(UsageInvalidArguments, CauseMessage(err)));
			case Success(m): m;
		};
		final config = LayeredConfig.forWorkspace(beadsDir);
		final usesSqlServer = meta.doltMode == "server" || meta.proxiedServer || config.sharedServerMode();
		if (!usesSqlServer)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(embeddedRefusal(req.subcommand)));

		if (req.subcommand != DoltTest && ctx.strictReadonly(invocation, config)) {
			final op = switch req.subcommand {
				case DoltStart: "dolt start";
				case DoltStop: "dolt stop";
				case DoltSet: "dolt set";
				case DoltKillall: "dolt killall";
				case DoltTest: "dolt test";
			};
			return ctx.runFailure(invocation.output, ctx.readOnlyRefusal(op, false));
		}

		return switch req.subcommand {
			case DoltStart: runStart(ctx, invocation, beadsDir, config, meta.proxiedServer);
			case DoltStop: runStop(ctx, invocation, beadsDir, config, meta.proxiedServer, req.force);
			case DoltTest: runTest(ctx, invocation, beadsDir, config);
			case DoltSet: runSet(ctx, invocation, beadsDir, req.setKey, req.setValue, req.updateConfig);
			case DoltKillall: runKillall(ctx, invocation, beadsDir);
		};
	}

	static function loadMetadataQuiet(beadsDir:String):Map<String, String> {
		return switch readMetadataFields(beadsDir) {
			case MetadataFields(fields): fields;
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				legacy != null ? legacy : new Map<String, String>();
			case MetadataAbsent | MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported:
				new Map<String, String>();
		};
	}

	static function resolveConfiguredHost(beadsDir:String, config:LayeredConfig):String {
		final fields = loadMetadataQuiet(beadsDir);
		final metaHost = fields.get("dolt_server_host");
		return ServerOpenRules.resolveServerHost(environmentValue("BEADS_DOLT_SERVER_HOST"), metaHost != null ? metaHost : "", config.getString("dolt.host"));
	}

	static function resolveConfiguredPort(beadsDir:String, config:LayeredConfig):Int {
		final fields = loadMetadataQuiet(beadsDir);
		final resolved = ServerOpen.resolveDefaultPort(beadsDir, fields, config, []);
		if (resolved.port > 0)
			return resolved.port;
		final legacyEnvPort = environmentValue("BEADS_DOLT_PORT");
		if (legacyEnvPort != "") {
			final parsed = ServerOpenRules.parseStrictDecimalInt(legacyEnvPort);
			if (parsed != null && parsed > 0 && parsed <= 65535)
				return parsed;
		}
		return ServerOpenRules.DEFAULT_SERVER_PORT;
	}

	static function runStart(ctx:CommandContext, invocation:Invocation, beadsDir:String, config:LayeredConfig, proxiedServer:Bool):Int {
		final modeErr = DoltServerLifecycle.validateStartMode(proxiedServer);
		if (modeErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(modeErr));

		final host = resolveConfiguredHost(beadsDir, config);
		final hostErr = DoltServerLifecycle.validateStartHostOwnership(host, proxiedServer);
		if (hostErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(hostErr));

		return switch DoltServerLifecycle.startServer(beadsDir) {
			case Failure(err):
				if (err.indexOf("already running") >= 0) {
					ctx.output.writeStdout('$err\n');
					return 0;
				}
				ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(state):
				ctx.output.writeStdout(renderDoltStartHuman(state));
				0;
		};
	}

	static function runStop(ctx:CommandContext, invocation:Invocation, beadsDir:String, config:LayeredConfig, proxiedServer:Bool, force:Bool):Int {
		final host = resolveConfiguredHost(beadsDir, config);
		final hostErr = DoltServerLifecycle.validateStopHostOwnership(host, proxiedServer);
		if (hostErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(hostErr));

		final jsonMode = invocation.output == Json;
		final envelope = ctx.output.usesJsonEnvelope();

		if (proxiedServer) {
			final rootDir = switch ProxiedControlClient.resolveRootPath(beadsDir) {
				case Failure(err):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
				case Success(v): v;
			};
			final outcome = ProxiedControlClient.shutdown(rootDir);
			return switch outcome {
				case ProxiedStopped:
					emitStopResult(ctx, buildNormalStopResult(force, true), jsonMode, envelope);
				case ProxiedFailed(err):
					ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
				case ProxiedUnverifiable(err):
					if (!force || !ProxiedControlClient.canForceStopUnverified(outcome))
						return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
					final forced = ProxiedControlClient.forceStopUnverified(rootDir);
					emitStopResult(ctx, buildForcedStopResult(err, forced.report, forced.error), jsonMode, envelope);
			};
		}

		final stopErr = DoltServerLifecycle.stopServer(beadsDir, force, warn -> ctx.output.writeStderr(warn));
		if (stopErr != null)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(stopErr));
		return emitStopResult(ctx, buildNormalStopResult(force, null), jsonMode, envelope);
	}

	static function emitStopResult(ctx:CommandContext, result:DoltStopJsonResult, jsonMode:Bool, envelope:Bool):Int {
		if (jsonMode) {
			ctx.writeRenderedJsonStdout(Success(renderDoltStopJson(result, false)));
			return result.error != "" ? 1 : 0;
		}
		ctx.output.writeStdout(renderDoltStopHuman(result));
		if (result.error != "")
			return ctx.runFailure(Human, ctx.untypedErrorRespectJson(result.error));
		return 0;
	}

	static function runTest(ctx:CommandContext, invocation:Invocation, beadsDir:String, config:LayeredConfig):Int {
		final host = resolveConfiguredHost(beadsDir, config);
		final port = switch ServerOpen.checkWorkspace(beadsDir, {readOnly: true, disableAutoStart: true, emitWarningsOnReachable: false}) {
			case ServerOpenReachable(resolved): resolved.port;
			case ServerOpenFailed(_): resolveConfiguredPort(beadsDir, config);
		};
		final ok = DoltServerLifecycle.testConnection(host, port);
		if (invocation.output == Json) {
			ctx.writeRenderedJsonStdout(Success(renderDoltTestJson(host, port, ok, false)));
			return ok ? 0 : 1;
		}
		ctx.output.writeStdout(renderDoltTestHuman(host, port, ok, ctx.terminalStyles()));
		return ok ? 0 : 1;
	}

	static function runSet(ctx:CommandContext, invocation:Invocation, beadsDir:String, key:String, value:String, updateConfig:Bool):Int {
		final currentActor = ctx.actor.resolve(invocation.actor);
		return switch DoltServerLifecycle.applySetConfig(beadsDir, key, value, updateConfig, currentActor) {
			case DoltSetFailed(err):
				ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case DoltSetFailedSilent(stderrText):
				ctx.output.writeStderr(stderrText);
				1;
			case DoltSetApplied(applied):
				if (applied.noteStderr != null && applied.noteStderr != "")
					ctx.output.writeStderr(applied.noteStderr);
				if (invocation.output == Json) {
					ctx.writeRenderedJsonStdout(Success(renderDoltSetJson(applied, false)));
					return 0;
				}
				ctx.output.writeStdout(renderDoltSetHuman(applied, ctx.terminalStyles()));
				0;
		};
	}

	static function runKillall(ctx:CommandContext, invocation:Invocation, beadsDir:String):Int {
		return switch DoltServerLifecycle.killStaleServers(beadsDir) {
			case Failure(err):
				ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson(err));
			case Success(killed):
				ctx.output.writeStdout(renderDoltKillallHuman(killed));
				0;
		};
	}
	#end
}
