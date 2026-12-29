package beadshx.cli;

import beadshx.cli.MigrateRules.MigrateCommandRequest;
import beadshx.cli.commands.ServeCommand.ServeInvocation;
import beadshx.config.DatabaseVariableSelection;
import beadshx.store.IssueListRequest;
import beadshx.store.OptionalInt;
import beadshx.store.CountGroup;
import beadshx.store.CountRequest;
import beadshx.store.ReadyRequest;
import beadshx.store.StaleRequest;
import beadshx.query.QueryCommandRequest;

/** A parsed invocation with no process-global or native storage types. */
typedef Invocation = {
	final command:Command;
	final output:OutputMode;
	final actor:String;
	final directory:String;

	/** The --db value, or the BEADS_DB or BD_DB path that `databaseVariable` selects instead; it can be empty. */
	final databasePath:String;

	/** What BEADS_DB or BD_DB selects: a path is then `databasePath`, as if --db had named it. */
	final databaseVariable:DatabaseVariableSelection;

	final databaseName:String;
	final global:Bool;

	/**
		The --readonly value, which pflag reads as a bool (`--readonly=false`
		and the other strconv.ParseBool forms too), or null when the flag is
		absent. Upstream's strict read-only mode is this value, or the
		`readonly` setting when the flag is absent.
	**/
	final readonly:Null<Bool>;

	/** --ignore-schema-skew: upstream's pre-run then sets BD_IGNORE_SCHEMA_SKEW=1 for every store open. */
	final ignoreSchemaSkew:Bool;

	/** --quiet (-q): upstream then drops its workspace gate warnings, not its errors. */
	final quiet:Bool;

	/**
		The --no-color value, which pflag reads as a bool: upstream's pre-run
		then turns colors off (DisableColors) whatever the environment says.
	**/
	final noColor:Bool;

	/**
		The --sandbox value, which pflag reads as a bool. Upstream's sandbox
		mode only skips the Dolt auto-push after a command, which this build
		never runs; its post-run logs that skip under BD_DEBUG.
	**/
	final sandbox:Bool;

	/**
		The --verbose (-v) value, which pflag reads as a bool. Upstream's pre-run
		then turns on the debug lines that BD_DEBUG turns on, after the config
		load at the start, and logs the config overrides (see ConfigOverrides).
	**/
	final verbose:Bool;

	/**
		The `json` value of the root flags that upstream's pre-run records when
		the command line sets them: the --json value, or true after a root
		--format json; null when neither flag was given.
	**/
	final jsonFlag:Null<Bool>;

	/** The last --db value as typed, or null without the flag; `databasePath` can come from BEADS_DB instead. */
	final databaseFlag:Null<String>;

	/** The last --actor value, or null when the flag was not given. */
	final actorFlag:Null<String>;

	final cpuProfile:Bool;
	final memProfilePath:String;
	final showHelp:Bool;

	/** `bd help <command>`: cobra's help command, which runs upstream's root pre-run; a --help flag does not. */
	final helpCommand:Bool;

	/** What `bd help` shows when its arguments name no command of this build (see HelpTopic). */
	final helpTopic:HelpTopic;

	/**
		Whether cobra runs the root command itself: no command was given, also
		with --version. A pre-run error there ends with cobra's `Error: exit
		code 1` and the root usage; `bd help` runs the help command.
	**/
	final rootCommand:Bool;

	final infoSchema:Bool;
	final infoWhatsNew:Bool;

	/** info --thanks, which upstream checks before --whats-new. */
	final infoThanks:Bool;

	final statusSkipBlocked:Bool;
	final statusAssigned:Bool;
	final countRequest:CountRequest;
	final countGroup:CountGroup;
	final readyRequest:ReadyRequest;
	final readyPretty:Bool;
	final readyPlain:Bool;
	final readyClaim:Bool;
	final readyGated:Bool;
	final readyMolecule:String;
	final readyExplain:Bool;
	final searchQuery:String;
	final queryRequest:QueryCommandRequest;
	final staleRequest:StaleRequest;
	final orphansDetails:Bool;
	final orphansFix:Bool;
	final listRequest:IssueListRequest;

	/** The BEADS_MAX_ROWS warning of `list` and `ready`, which prints where the command reads BEADS_MAX_ROWS. */
	final listWarning:String;

	/**
		The first argument check that upstream runs in the command body, after
		its pre-run. For `list` and `ready`, the checks before the command reads
		--max-rows and BEADS_MAX_ROWS.
	**/
	final deferredCheck:DeferredCheck;

	/** `ready`'s --brief rules, which its command body checks before it picks a route or a view. */
	final readyModeCheck:DeferredCheck;

	/** A negative --max-rows of `list` or `ready`; when it is set, the command reads no BEADS_MAX_ROWS. */
	final maxRowsCheck:DeferredCheck;

	/** `ready`'s metadata filter and --sort checks, which come after it reads --max-rows and BEADS_MAX_ROWS. */
	final readyFilterCheck:DeferredCheck;

	/**
		The last --dolt-auto-commit value, or null when the flag was not given:
		then upstream's pre-run takes the `dolt.auto-commit` setting of the
		config that it loaded last (see Application.checkDoltAutoCommit).
	**/
	final doltAutoCommit:Null<String>;

	final listFlat:Bool;
	final listLong:Bool;
	final listNoPager:Bool;
	final listDepsMode:String;

	/**
		Upstream's agent mode (see `AgentOutput.isAgentMode`), read after the
		`.beads/.env` load. It changes the flat list, list's default limit on a
		terminal, and show's Markdown width.
	**/
	final agentMode:Bool;

	final showShort:Bool;
	final showLong:Bool;
	final showCurrent:Bool;
	final watchMode:Bool;
	final showThread:Bool;
	final showRefs:Bool;
	final showChildren:Bool;
	final showIncludeDependents:Bool;
	final showIncludeComments:Bool;
	final showBriefDependencies:Bool;
	final showIds:Array<String>;
	final depType:String;
	final depWrite:DepWriteInvocation;
	final closeWrite:CloseWriteInvocation;
	final reopenReason:String;
	final depListSelection:DepListSelection;
	final depTree:DepTreeInvocation;
	final graph:GraphInvocation;
	final comments:CommentsInvocation;
	final create:CreateInvocation;
	final history:HistoryInvocation;
	final events:EventsInvocation;

	/** `bd types --sections`. */
	final typesSections:Bool;

	/** The `bd config get` key as typed; it can be empty. */
	final configKey:String;

	/** The `bd config show --source` prefix; empty keeps every row. */
	final configSource:String;

	/** The `bd note` arguments and flags as typed (BHX-M10-03). */
	final note:NoteInvocation;

	/** The `bd unclaim` arguments and flags as typed. */
	final unclaim:UnclaimInvocation;

	/** The `bd assign <id> <name>` arguments and flags as typed (beadshx-m10-01). */
	final assign:AssignInvocation;

	/** The `bd priority <id> <n>` arguments as typed (beadshx-m10-01). */
	final priority:PriorityInvocation;

	/** The `bd defer [id...]` arguments and flags as typed (beadshx-m10-01). */
	final deferReq:DeferInvocation;

	/** The `bd undefer [id...]` arguments as typed (beadshx-m10-01). */
	final undefer:UndeferInvocation;

	/** The `bd reclaim` flags as typed (beadshx-m10-01). */
	final reclaim:ReclaimInvocation;

	/** The `bd update` arguments and flags as typed. */
	final update:UpdateInvocation;

	/** The `bd export` flags as typed. */
	final exportReq:ExportInvocation;

	/** The `bd import` arguments and flags as typed. */
	final importReq:ImportInvocation;

	/** The `bd hooks run <hook-name> [args...]` arguments as typed. */
	final hooksRun:HooksRunInvocation;

	/** The `bd q [title]` arguments and flags as typed. */
	final quick:QuickInvocation;

	/** The `bd todo` / `todo add` / `todo list` / `todo done` arguments and flags as typed. */
	final todo:TodoInvocation;

	/** The `bd hooks install` flags as typed. */
	final hooksInstall:HooksInstallInvocation;

	/** The `bd init` flags as typed. */
	final initReq:InitInvocation;

	/** The `bd bootstrap` flags as typed. */
	final bootstrapReq:BootstrapInvocation;

	/** The `bd backup init <path>` or `bd backup restore [path]` target argument as typed; empty for other commands. */
	final backupPath:String;

	/** The `bd backup restore --force` flag as typed. */
	final backupRestoreForce:Bool;

	/** The `bd admin reset --force` flag as typed. */
	final resetForce:Bool;

	/** The `bd prime` flags as typed (`cmd/bd/prime.go`). */
	final primeReq:PrimeInvocation;

	/** The `bd rules audit` and `bd rules compact` flags as typed (`cmd/bd/rules.go`). */
	final rulesReq:RulesInvocation;

	/** The `bd delete` arguments and flags as typed. */
	final deleteReq:DeleteInvocation;

	/** The `bd duplicate`, `bd supersede`, and `bd link` arguments and flags as typed. */
	final relationReq:RelationOpsInvocation;

	/** The `bd promote` arguments and flags as typed. */
	final promoteReq:PromoteInvocation;

	/** The `bd epic status` and `bd epic close-eligible` flags as typed. */
	final epicReq:EpicInvocation;

	/** The `bd rename <old-id> <new-id>` arguments as typed. */
	final rename:RenameInvocation;

	/** The `bd rename-prefix <new-prefix>` arguments and flags as typed. */
	final renamePrefix:RenamePrefixInvocation;

	/** The `bd duplicates` flags as typed. */
	final duplicates:DuplicatesInvocation;

	/** The `bd find-duplicates` (alias `find-dups`) flags as typed. */
	final findDuplicates:FindDuplicatesInvocation;

	/** The `bd purge` / `prune` / `compact` / `gc` / `admin cleanup` / `admin compact` flags as typed. */
	final maintenance:MaintenanceInvocation;

	/** The `bd doctor` argument and flags as typed (`cmd/bd/doctor.go`). */
	final doctorReq:DoctorInvocation;

	/** The `bd dolt` subcommand arguments and flags as typed. */
	final doltReq:DoltInvocation;

	/** The `bd sync` flags as typed. */
	final syncReq:SyncInvocation;

	/** The `bd branch`, `bd diff`, and `bd vc` arguments and flags as typed. */
	final vcReq:VcInvocation;

	/** The `bd conflicts show` and `bd conflicts resolve` arguments and flags as typed. */
	final conflictsReq:ConflictsInvocation;

	/** The `bd merge-slot acquire` and `bd merge-slot release` flags as typed. */
	final mergeSlot:MergeSlotInvocation;

	/** The `bd migrate`, `bd migrate schema`, and `bd migrate sync <branch>` arguments and flags as typed. */
	final migrate:MigrateCommandRequest;

	/** The `bd serve` flags as typed (`cmd/bd/serve.go`). */
	final serveReq:ServeInvocation;
}

/** The `bd merge-slot acquire` and `bd merge-slot release` flags (`cmd/bd/merge_slot.go:104-107`). */
typedef MergeSlotInvocation = {
	final holder:String;
	final wait:Bool;
}

/** The `bd conflicts show` and `bd conflicts resolve` arguments and flags (`cmd/bd/conflicts.go`). */
typedef ConflictsInvocation = {
	final issueIds:Array<String>;
	final allFields:Bool;
	final table:String;
	final ours:Bool;
	final theirs:Bool;
	final strategy:String;
	final all:Bool;
	final noCommit:Bool;
	final conclude:Bool;
}

/** The `bd branch`, `bd diff`, and `bd vc` subcommand arguments and flags (`cmd/bd/{branch,diff,vc}.go`). */
typedef VcInvocation = {
	final branchName:String;
	final branchNameSet:Bool;
	final diffFromRef:String;
	final diffToRef:String;
	final message:String;
	final stdinFlag:Bool;
	final mergeBranch:String;
	final strategy:String;
}

/** The `bd sync` flags (`cmd/bd/sync.go:683-688`). */
typedef SyncInvocation = {
	final remote:String;
	final attempts:Int;
	final yes:Bool;
	final noAdopt:Bool;
}

/** The `bd dolt` subcommand arguments and flags (`cmd/bd/dolt.go`). */
typedef DoltInvocation = {
	final message:String;
	final force:Bool;
	final remote:String;
	final yes:Bool;
	final noAdopt:Bool;
	final strategy:String;
	final allowGitOrigin:Bool;
	final dryRun:Bool;
	final purgeDropped:Bool;
	final remoteName:String;
	final remoteUrl:String;
	final setKey:String;
	final setValue:String;
	final updateConfig:Bool;
}

/** The `bd doctor` argument and flags as typed (`cmd/bd/doctor.go`, `cmd/bd/doctor_pollution.go`). */
typedef DoctorInvocation = {
	final pathArg:String;
	final fix:Bool;
	final yes:Bool;
	final interactive:Bool;
	final dryRun:Bool;
	final fixChildParent:Bool;
	final verbose:Bool;
	final orchestrator:Bool;
	final orchestratorDuplicatesThreshold:Int;
	final server:Bool;
	final migration:String;
	final agent:Bool;
	final perf:Bool;
	final checkHealth:Bool;
	final outputPath:String;
	final checkFlag:String;
	final clean:Bool;
	final deep:Bool;
}

/** The `bd delete` arguments and flags as typed (`cmd/bd/delete.go`). */
typedef DeleteInvocation = {
	final issueIds:Array<String>;
	final fromFile:String;
	final force:Bool;
	final dryRun:Bool;
	final cascade:Bool;
}

/** The `bd duplicate`, `bd supersede`, and `bd link` arguments and flags as typed (`cmd/bd/duplicate.go`, `cmd/bd/link.go`). */
typedef RelationOpsInvocation = {
	final sourceId:String;
	final targetId:String;
	final targetSet:Bool;
	final depType:String;
	final depTypeSet:Bool;
}

/** The `bd promote` arguments and flags as typed (`cmd/bd/promote.go`). */
typedef PromoteInvocation = {
	final wispId:String;
	final reason:String;
}

/** The `bd epic status` and `bd epic close-eligible` flags as typed (`cmd/bd/epic.go`). */
typedef EpicInvocation = {
	final eligibleOnly:Bool;
	final dryRun:Bool;
	final reason:String;
}

/** The `bd rename <old-id> <new-id>` arguments as typed (`cmd/bd/rename.go`). */
typedef RenameInvocation = {
	final oldId:String;
	final newId:String;
}

/** The `bd rename-prefix <new-prefix>` arguments and flags as typed (`cmd/bd/rename_prefix.go`). */
typedef RenamePrefixInvocation = {
	final newPrefix:String;
	final dryRun:Bool;
	final repair:Bool;
}

/** The `bd duplicates` flags as typed (`cmd/bd/duplicates.go`). */
typedef DuplicatesInvocation = {
	final autoMerge:Bool;
	final dryRun:Bool;
}

/** The `bd find-duplicates` flags as typed (`cmd/bd/find_duplicates.go`). */
typedef FindDuplicatesInvocation = {
	final method:String;
	final threshold:Float;
	final status:String;
	final limit:Int;
	final model:String;
	final maxRows:OptionalInt;
	final maxRowsSource:String;
	final maxRowsWarning:String;
}

/** The `bd init` flags as typed (`cmd/bd/init.go`). */
typedef InitInvocation = {
	final prefix:String;
	final prefixSet:Bool;
	final stealth:Bool;
	final setupExclude:Bool;
	final skipHooks:Bool;
	final skipAgents:Bool;
	final agentsTemplate:String;
	final agentsProfile:String;
	final agentsFile:String;
	final nonInteractive:Bool;
	final role:String;
	final fromJsonl:Bool;
	final backend:String;
	final initIfMissing:Bool;
	final reinitLocal:Bool;
	final force:Bool;
	final discardRemote:Bool;
	final destroyToken:String;
	final contributor:Bool;
	final team:Bool;
	final remote:String;
	final remoteSet:Bool;
	final server:Bool;
	final serverHost:String;
	final serverPort:Int;
	final serverPortSet:Bool;
	final serverSocket:String;
	final serverSocketSet:Bool;
	final serverUser:String;
	final serverTls:Bool;
	final sharedServer:Bool;
	final external:Bool;
	final debug:Bool;
	final proxiedServer:Bool;
	final teamServer:Bool;
	final proxiedServerFlagUsed:String;
	final removedBackendFlags:Map<String, String>;
}

/** The `bd bootstrap` flags as typed (`cmd/bd/bootstrap.go`). */
typedef BootstrapInvocation = {
	final dryRun:Bool;
	final yes:Bool;
	final nonInteractive:Bool;
}

/** The `bd prime` flags as typed (`cmd/bd/prime.go:218-228`). */
typedef PrimeInvocation = {
	final full:Bool;
	final mcp:Bool;
	final stealth:Bool;
	final exportMode:Bool;
	final memoriesOnly:Bool;
	final noMemories:Bool;
	final hookJson:Bool;
	final maxMemories:Int;
	final maxMemoriesSet:Bool;
	final maxMemoryChars:Int;
	final maxMemoryCharsSet:Bool;
}

/** The `bd rules audit` and `bd rules compact` flags as typed (`cmd/bd/rules.go:654-663`). */
typedef RulesInvocation = {
	final path:String;
	final threshold:Float;
	final group:Array<String>;
	final auto:Bool;
	final dryRun:Bool;
}

/** Parsed options for deterministic maintenance and GC commands (`cmd/bd/purge.go`, `prune.go`, `compact_dolt.go`, `gc.go`, `cleanup.go`, `compact.go`). */
typedef MaintenanceInvocation = {
	final force:Bool;
	final dryRun:Bool;
	final olderThanText:String;
	final olderThanDays:Int;
	final pattern:String;
	final ignoreReferences:Bool;
	final days:Int;
	final skipDecay:Bool;
	final skipDolt:Bool;
	final cascade:Bool;
	final ephemeral:Bool;
	final dolt:Bool;
	final tier:Int;
	final all:Bool;
	final id:String;
	final batchSize:Int;
	final workers:Int;
	final stats:Bool;
	final analyze:Bool;
	final apply:Bool;
	final auto:Bool;
	final summary:String;
	final limit:Int;
}

/** The `bd import` arguments and flags as typed (`cmd/bd/import.go`). */
typedef ImportInvocation = {
	final positionalArgs:Array<String>;
	final inputPath:String;
	final dryRun:Bool;
	final dedup:Bool;
	final allowStale:Bool;
}

/** The `bd export` flags as typed (`cmd/bd/export.go`). */
typedef ExportInvocation = {
	final outputPath:String;
	final all:Bool;
	final includeInfra:Bool;
	final scrub:Bool;
	final includeMemories:Bool;
	final noMemories:Bool;
	final excludeOwners:Array<String>;
	final verbose:Bool;
}

/** The `bd hooks run <hook-name> [args...]` arguments as typed. */
typedef HooksRunInvocation = {
	final hookName:String;
	final hookArgs:Array<String>;
}

/** The `bd q [title]` arguments and flags as typed (`cmd/bd/quick.go`). */
typedef QuickInvocation = {
	final titleArgs:Array<String>;
	final priorityRaw:String;
	final issueType:String;
	final labels:Array<String>;
	final parentId:String;
}

/** The `bd todo` / `todo add` / `todo list` / `todo done` arguments and flags as typed (`cmd/bd/todo.go`). */
typedef TodoInvocation = {
	final titleArgs:Array<String>;
	final priority:Int;
	final description:String;
	final all:Bool;
	final doneIds:Array<String>;
	final reason:String;
}

/** The `bd hooks install` flags as typed (`cmd/bd/hooks.go:1897-1900`). */
typedef HooksInstallInvocation = {
	final force:Bool;
	final shared:Bool;
	final chain:Bool;
	final beads:Bool;
}

/** The `bd note` arguments and flags as typed (BHX-M10-03). */
typedef NoteInvocation = {
	final issueId:String;
	final textArgs:Array<String>;
	final stdinFlag:Bool;
	final filePath:String;
}

/** The `bd unclaim` arguments and flags as typed. */
typedef UnclaimInvocation = {
	final issueIds:Array<String>;
	final force:Bool;
	final ifAssignee:String;
	final ifAssigneeSet:Bool;
	final reason:String;
}

/** The `bd assign <id> <name>` arguments and flags as typed (`cmd/bd/assign.go`). */
typedef AssignInvocation = {
	final issueId:String;
	final assignee:String;
	final force:Bool;
}

/** The `bd priority <id> <n>` arguments as typed (`cmd/bd/priority.go`). */
typedef PriorityInvocation = {
	final issueId:String;
	final priorityRaw:String;
}

/** The `bd defer [id...]` arguments and flags as typed (`cmd/bd/defer.go`). */
typedef DeferInvocation = {
	final issueIds:Array<String>;
	final until:String;
	final reason:String;
	final reasonSet:Bool;
}

/** The `bd undefer [id...]` arguments as typed (`cmd/bd/undefer.go`). */
typedef UndeferInvocation = {
	final issueIds:Array<String>;
}

/** The `bd reclaim` flags as typed (`cmd/bd/reclaim.go`). */
typedef ReclaimInvocation = {
	final olderThanCanonical:String;
	final olderThanNegative:Bool;
	final ids:Array<String>;
	final idsSet:Bool;
	final assignees:Array<String>;
	final assigneesSet:Bool;
	final labels:Array<String>;
	final labelsSet:Bool;
	final labelsAny:Array<String>;
	final labelsAnySet:Bool;
	final excludeLabels:Array<String>;
	final excludeLabelsSet:Bool;
	final anyReplica:Bool;
}

/** The `bd update` arguments and flags as typed (BHX-M09-05). */
typedef UpdateInvocation = {
	final issueIds:Array<String>;
	final status:String;
	final statusSet:Bool;
	final priority:String;
	final prioritySet:Bool;
	final title:String;
	final titleSet:Bool;
	final issueType:String;
	final issueTypeSet:Bool;
	final assignee:String;
	final assigneeSet:Bool;
	final description:String;
	final descriptionSet:Bool;
	final body:String;
	final bodySet:Bool;
	final message:String;
	final messageSet:Bool;
	final bodyFile:String;
	final bodyFileSet:Bool;
	final descriptionFile:String;
	final descriptionFileSet:Bool;
	final stdinFlag:Bool;
	final allowEmptyDescription:Bool;
	final design:String;
	final designSet:Bool;
	final designFile:String;
	final designFileSet:Bool;
	final notes:String;
	final notesSet:Bool;
	final appendNotes:String;
	final appendNotesSet:Bool;
	final acceptance:String;
	final acceptanceSet:Bool;
	final acceptanceCriteria:String;
	final acceptanceCriteriaSet:Bool;
	final externalRef:String;
	final externalRefSet:Bool;
	final specId:String;
	final specIdSet:Bool;
	final estimate:OptionalInt;
	final addLabels:Array<String>;
	final addLabelsSet:Bool;
	final removeLabels:Array<String>;
	final removeLabelsSet:Bool;
	final setLabels:Array<String>;
	final setLabelsSet:Bool;
	final parent:String;
	final parentSet:Bool;
	final awaitId:String;
	final awaitIdSet:Bool;
	final due:String;
	final dueSet:Bool;
	final defer:String;
	final deferSet:Bool;
	final ephemeralSet:Bool;
	final persistentSet:Bool;
	final noHistorySet:Bool;
	final historySet:Bool;
	final metadataRaw:String;
	final metadataSet:Bool;
	final setMetadata:Array<String>;
	final unsetMetadata:Array<String>;
	final claim:Bool;
	final force:Bool;
	final ifAssignee:String;
	final ifAssigneeSet:Bool;
	final ifStatus:String;
	final ifStatusSet:Bool;
	final session:String;
	final sessionSet:Bool;
}

/** The `bd events tail` and `bd events export` arguments; export has no --since and reads from 0. */
typedef EventsInvocation = {
	final since:haxe.Int64;

	/** `--limit`; zero or a negative value reads every row. */
	final limit:haxe.Int64;
}

/** The `bd history` arguments as typed. */
typedef HistoryInvocation = {
	/** The issue ID argument as typed; it can be a partial ID. */
	final issueId:String;

	/** `--limit`; zero or a negative value keeps every entry. */
	final limit:Int;

	final events:Bool;
}

/** The `bd comments` listing and `bd comments add` arguments as typed. */
typedef CommentsInvocation = {
	/** The issue ID argument as typed; it can be a partial ID. */
	final issueId:String;

	/** `bd comments list`, which upstream rejects only after it opens the store. */
	final misplacedList:Bool;

	final localTime:Bool;

	/** Positional text arguments after `bd comments add <issue-id>`. */
	final addTextArgs:Array<String>;

	/** `-f` / `--file` path for `bd comments add` (`"-"` reads stdin). */
	final filePath:String;

	/** `-a` / `--author` override for `bd comments add`. */
	final author:String;
}

/** The `bd create` (alias `new`) arguments and flags as typed. */
typedef CreateInvocation = {
	final positionalArgs:Array<String>;
	final titleFlag:String;
	final markdownFile:String;
	final graphFile:String;
	final explicitId:String;
	final parentId:String;
	final noInheritLabels:Bool;
	final issueType:String;
	final status:String;
	final priorityRaw:String;
	final assignee:String;
	final externalRef:String;
	final specId:String;
	final description:String;
	final descriptionSet:Bool;
	final body:String;
	final bodySet:Bool;
	final message:String;
	final messageSet:Bool;
	final bodyFile:String;
	final bodyFileSet:Bool;
	final descriptionFile:String;
	final descriptionFileSet:Bool;
	final stdinFlag:Bool;
	final allowEmptyDescription:Bool;
	final skills:String;
	final contextText:String;
	final design:String;
	final designSet:Bool;
	final designFile:String;
	final designFileSet:Bool;
	final acceptanceCriteria:String;
	final notes:String;
	final appendNotes:String;
	final labels:Array<String>;
	final deps:Array<String>;
	final waitsFor:String;
	final waitsForGate:String;
	final waitsForGateSet:Bool;
	final silent:Bool;
	final dryRun:Bool;
	final force:Bool;
	final validate:Bool;
	final ephemeral:Bool;
	final noHistory:Bool;
	final storageClass:String;
	final molType:String;
	final wispType:String;
	final eventCategory:String;
	final eventActor:String;
	final eventTarget:String;
	final eventPayload:String;
	final dueRaw:String;
	final deferRaw:String;
	final metadataRaw:String;
	final metadataSet:Bool;
	final estimatedMinutes:OptionalInt;
	final repoOverride:String;
	final repoOverrideSet:Bool;
	final singleIssueFlagUsed:String;
	final forceSet:Bool;
	final molTypeSet:Bool;
}

/**
	The `bd graph` arguments and flags as typed. The command checks them after the
	store opens, in upstream's order, and reads the row cap only after the load.
**/
typedef GraphInvocation = {
	/** The arguments after `graph`; upstream accepts at most one. */
	final ids:Array<String>;

	final all:Bool;

	/**
		The first of `--open`, `--dot`, `--html`, `--compact` and `--box` that is set, in
		upstream's order, or "". With `--all`, `--html` comes before `--dot`.
	**/
	final view:String;

	final maxRows:OptionalInt;
	final maxRowsSource:String;

	/** The warning for a malformed BEADS_MAX_ROWS, printed when upstream reads the cap. */
	final maxRowsWarning:String;
}

/** The `bd dep add`, `bd dep remove`, and `bd dep --blocks` flags as typed. */
typedef DepWriteInvocation = {
	final blockedBy:String;
	final dependsOn:String;
	final blocks:String;
	final file:String;
	final noCycleCheck:Bool;
}

/** The `bd close` / `bd done` flags as typed. */
typedef CloseWriteInvocation = {
	final calledAsDone:Bool;
	final reasons:Array<String>;
	final resolution:String;
	final message:String;
	final comment:String;
	final reasonFileSet:Bool;
	final reasonFilePath:String;
	final force:Bool;
	final continueFlag:Bool;
	final noAuto:Bool;
	final suggestNext:Bool;
	final claimNext:Bool;
	final session:String;
}

/**
	The `bd dep tree` flags as typed. The direction, depth and row cap are checked by the
	command itself, after the store opens, in upstream's order.
**/
typedef DepTreeInvocation = {
	/** The issue ID argument as typed; it can be a partial ID. */
	final root:String;

	/** `--direction`, or `up` for `--reverse` without it, or `down`. */
	final direction:String;

	final maxDepth:Int;
	final status:String;

	/** A `--format` value other than `json`; only `mermaid` changes the output. */
	final format:String;

	final maxRows:OptionalInt;
	final maxRowsSource:String;

	/** The warning for a malformed BEADS_MAX_ROWS, printed when upstream reads the cap. */
	final maxRowsWarning:String;
}

/**
	What cobra's help command, `bd help <arguments>`, shows after upstream's
	pre-run, which it runs as for any other command.
**/
enum HelpTopic {
	/** The help page of the command that the invocation names, or no help command. */
	CommandHelp;

	/**
		Arguments that name no upstream command: cobra prints `Unknown help
		topic` with all the arguments and the root usage on stderr, and
		succeeds.
	**/
	UnknownHelpTopic(arguments:Array<String>);

	/**
		An upstream command, by its name or an alias, that this build does not
		port. Upstream prints its help page, which this build does not have,
		so it answers as for `bd <name> --help`: with cobra's unknown-command
		error.
	**/
	UnportedHelpTopic(name:String);
}
