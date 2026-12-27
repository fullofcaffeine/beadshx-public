package beadshx.cli.commands;

import beadshx.cli.Command;
import beadshx.cli.EventsView.goJsonFloat64;
import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.RulesAnalyzer.RuleFile;
import beadshx.cli.RulesAnalyzer.compactRules;
import beadshx.cli.RulesAnalyzer.findGroupLabel;
import beadshx.cli.RulesAnalyzer.quoteGoString;
import beadshx.cli.RulesRunner;
import beadshx.cli.RulesView.CompactAutoItem;
import beadshx.cli.RulesView.renderRulesAuditHuman;
import beadshx.cli.RulesView.renderRulesAuditJson;
import beadshx.cli.RulesView.renderRulesCompactAutoBlockHuman;
import beadshx.cli.RulesView.renderRulesCompactAutoJson;
import beadshx.cli.RulesView.renderRulesCompactGroupHuman;
import beadshx.cli.RulesView.renderRulesCompactGroupJson;
import beadshx.cli.RulesView.renderRulesCompactNoCandidatesJson;
import beadshx.cli.RulesView.rulesGroupHelp;
import beadshx.config.LayeredConfig;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceLocation;

/**
	Per-domain handler for `bd rules`, `bd rules audit`, and `bd rules compact`
	(`cmd/bd/rules.go`), dispatched via `DomainCommandRouter`.

	Why: keeps bare `bd rules` as a no-DB parent help group while routing
	`rules audit` and `rules compact` through `ctx.withIssueQuery` to preserve
	exact upstream store pre-run, `--readonly` refusal (`CheckReadonly("rules compact")`),
	and `--dry-run` preview open-intent semantics.
**/
final class RulesCommand implements CommandGroupSpec {
	public final name:String = "rules";

	/** Creates the `rules` command group handler. */
	public function new() {}

	/**
		Reports whether this group owns execution of `command`.

		@param command Parsed CLI command variant.
		@return `true` for `Rules`, `RulesAudit`, and `RulesCompact`.
	**/
	public function handles(command:Command):Bool {
		return command == Rules || command == RulesAudit || command == RulesCompact;
	}

	/**
		Executes `bd rules`, `bd rules audit`, or `bd rules compact`.

		@param ctx Confined command runtime services from `Application`.
		@param invocation Parsed CLI invocation.
		@return Process exit code (`0` on success, `1` on error or readonly refusal).
	**/
	public function run(ctx:CommandContext, invocation:Invocation):Int {
		return switch invocation.command {
			case Rules:
				ctx.output.writeStdout(rulesGroupHelp(ctx.upstreamGlobalFlags()));
				0;
			case RulesAudit:
				ctx.withIssueQuery(invocation, (_, _) -> runAudit(ctx, invocation));
			case RulesCompact:
				ctx.withIssueQuery(invocation, (_, location) -> runCompact(ctx, invocation, location));
			case _:
				1;
		};
	}

	/** Executes `bd rules audit` (`runRulesAudit`, `cmd/bd/rules.go:670-738`). */
	function runAudit(ctx:CommandContext, invocation:Invocation):Int {
		final req = invocation.rulesReq;
		final result = switch RulesRunner.runAudit(req.path, invocation.directory, req.threshold, msg -> ctx.output.writeStderr(msg)) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('rules audit failed: ${message}'));
			case Success(value):
				value;
		};
		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderRulesAuditJson(result, ctx.output.usesJsonEnvelope(), goJsonFloat64)));
		ctx.output.writeStdout(renderRulesAuditHuman(req.path, req.threshold, result));
		return 0;
	}

	/** Executes `bd rules compact` (`runRulesCompact`, `cmd/bd/rules.go:740-895`). */
	function runCompact(ctx:CommandContext, invocation:Invocation, location:WorkspaceLocation):Int {
		final config = LayeredConfig.forWorkspace(location.path);
		if (ctx.strictReadonly(invocation, config))
			return ctx.runFailure(Human, ctx.readOnlyRefusal("rules compact", true));

		final req = invocation.rulesReq;
		if (!req.auto && req.group.length == 0)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("specify --group <rule1,rule2,...> or --auto"));

		if (req.auto)
			return runCompactAuto(ctx, invocation);
		return runCompactGroup(ctx, invocation);
	}

	/** Executes `bd rules compact --auto` (`cmd/bd/rules.go:759-840`). */
	function runCompactAuto(ctx:CommandContext, invocation:Invocation):Int {
		final req = invocation.rulesReq;
		final result = switch RulesRunner.runAudit(req.path, invocation.directory, 0.6, msg -> ctx.output.writeStderr(msg)) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('audit for auto-compact failed: ${message}'));
			case Success(value):
				value;
		};

		final candidates = result.mergeCandidates == null ? [] : result.mergeCandidates;
		if (candidates.length == 0) {
			if (invocation.output == Json)
				return ctx.writeRenderedJsonStdout(Success(renderRulesCompactNoCandidatesJson()));
			ctx.output.writeStdout("No merge candidates found.\n");
			return 0;
		}

		final items = new Array<CompactAutoItem>();
		for (mc in candidates) {
			final groupRules = new Array<RuleFile>();
			for (ruleName in mc.rules) {
				switch RulesRunner.readRuleFile(req.path, invocation.directory, ruleName) {
					case Failure(message):
						ctx.output.writeStderr('Warning: skipping ${ruleName}: ${message}\n');
					case Success(rf):
						groupRules.push(rf);
				}
			}

			final merged = switch compactRules(groupRules, mc.groupLabel) {
				case Failure(message):
					ctx.output.writeStderr('Warning: compact group ${quoteGoString(mc.groupLabel)} failed: ${message}\n');
					continue;
				case Success(text):
					text;
			};

			var applied = false;
			if (!req.dryRun) {
				final outName = StringTools.replace(mc.groupLabel, " ", "-") + ".md";
				final writeErr = RulesRunner.writeMergedRule(req.path, invocation.directory, outName, merged);
				if (writeErr != null) {
					final outDisplay = RulesRunner.joinDisplayPath(req.path, outName);
					ctx.output.writeStderr('Error writing ${outDisplay}: ${writeErr}\n');
					continue;
				}
				for (ruleName in mc.rules) {
					if (ruleName != outName)
						RulesRunner.removeRuleFile(req.path, invocation.directory, ruleName, outName);
				}
				applied = true;
			}

			items.push({
				group: mc.groupLabel,
				output: merged,
				rulesMerged: groupRules.length,
				applied: applied
			});

			if (invocation.output != Json)
				ctx.output.writeStdout(renderRulesCompactAutoBlockHuman(mc.groupLabel, merged, req.dryRun));
		}

		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderRulesCompactAutoJson(items)));
		return 0;
	}

	/** Executes `bd rules compact --group ...` (`cmd/bd/rules.go:842-894`). */
	function runCompactGroup(ctx:CommandContext, invocation:Invocation):Int {
		final req = invocation.rulesReq;
		final groupRules = new Array<RuleFile>();
		final sourceNames = new Array<String>();
		for (rawName in req.group) {
			final name = StringTools.endsWith(rawName, ".md") ? rawName : rawName + ".md";
			switch RulesRunner.readRuleFile(req.path, invocation.directory, name) {
				case Failure(message):
					return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('cannot read rule ${name}: ${message}'));
				case Success(rf):
					groupRules.push(rf);
					sourceNames.push(name);
			}
		}

		if (groupRules.length < 2)
			return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson("need at least 2 rules to merge"));

		final indices = [for (i in 0...groupRules.length) i];
		final label = findGroupLabel(groupRules, indices);
		final merged = switch compactRules(groupRules, label) {
			case Failure(message):
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('compact failed: ${message}'));
			case Success(text):
				text;
		};

		// Upstream returns JSON early before writing or removing files (`cmd/bd/rules.go:865-872`).
		if (invocation.output == Json)
			return ctx.writeRenderedJsonStdout(Success(renderRulesCompactGroupJson(label, merged, groupRules.length, req.dryRun,
				ctx.output.usesJsonEnvelope())));

		final outName = StringTools.replace(label, " ", "-") + ".md";
		ctx.output.writeStdout(renderRulesCompactGroupHuman(outName, merged, groupRules.length, req.dryRun, false));
		if (!req.dryRun) {
			final writeErr = RulesRunner.writeMergedRule(req.path, invocation.directory, outName, merged);
			if (writeErr != null)
				return ctx.runFailure(invocation.output, ctx.untypedErrorRespectJson('write merged file: ${writeErr}'));
			var deletedCount = 0;
			for (name in sourceNames) {
				if (name != outName && RulesRunner.removeRuleFile(req.path, invocation.directory, name, outName))
					deletedCount++;
			}
			ctx.output.writeStdout('\nCreated ${outName}, deleted ${deletedCount} source files.\n');
		}
		return 0;
	}
}
