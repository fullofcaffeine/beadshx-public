package beadshx.cli;

import beadshx.cli.AgentOutput.isAgentMode;
import beadshx.cli.ClaimView.UNCLAIM_EMPTY_IF_ASSIGNEE;
import beadshx.cli.ClaimView.UPDATE_NON_CLAIM_UNAVAILABLE;
import beadshx.cli.CommandRegistry.acceptsCommandName;
import beadshx.cli.DepListSelection.selectDepList;
import beadshx.cli.CreateView.resolveCreateTitle;
import beadshx.cli.Invocation.AssignInvocation;
import beadshx.cli.Invocation.BootstrapInvocation;
import beadshx.cli.Invocation.CloseWriteInvocation;
import beadshx.cli.Invocation.CommentsInvocation;
import beadshx.cli.Invocation.CreateInvocation;
import beadshx.cli.Invocation.DeferInvocation;
import beadshx.cli.Invocation.DepTreeInvocation;
import beadshx.cli.Invocation.DepWriteInvocation;
import beadshx.cli.Invocation.DoctorInvocation;
import beadshx.cli.Invocation.EventsInvocation;
import beadshx.cli.Invocation.HooksInstallInvocation;
import beadshx.cli.Invocation.HooksRunInvocation;
import beadshx.cli.Invocation.GraphInvocation;
import beadshx.cli.Invocation.HelpTopic;
import beadshx.cli.Invocation.HistoryInvocation;
import beadshx.cli.Invocation.InitInvocation;
import beadshx.cli.Invocation.NoteInvocation;
import beadshx.cli.Invocation.PrimeInvocation;
import beadshx.cli.Invocation.PriorityInvocation;
import beadshx.cli.Invocation.QuickInvocation;
import beadshx.cli.Invocation.ReclaimInvocation;
import beadshx.cli.Invocation.RulesInvocation;
import beadshx.cli.Invocation.TodoInvocation;
import beadshx.cli.Invocation.UnclaimInvocation;
import beadshx.cli.Invocation.UndeferInvocation;
import beadshx.cli.Invocation.UpdateInvocation;
import beadshx.cli.NoteView.validateNoteTargetId;
import beadshx.cli.PflagValue.DurationFlagValue;
import beadshx.cli.PflagValue.Float64FlagValue;
import beadshx.cli.PflagValue.Int64FlagValue;
import beadshx.cli.PflagValue.IntFlagValue;
import beadshx.cli.ServeRules.SERVE_DEFAULT_ADDR;
import beadshx.cli.commands.ServeCommand;
import beadshx.store.ReclaimRules;
import beadshx.config.DatabaseVariableSelection.DatabaseVariableUse;
import beadshx.config.LayeredConfig.goQuote;
import beadshx.domain.IssueType.normalizeIssueTypeAlias;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.CustomConfig.isGoSpace;
import beadshx.store.OptionalInt;
import beadshx.store.CountGroup;
import beadshx.store.IssueListMetadataFilter;
import beadshx.store.IssueListTimeFilter;
import beadshx.store.ReadySort;
import beadshx.store.UpdateRules;
import beadshx.store.StaleRequest;
import beadshx.query.QueryCommandRequest;
import beadshx.timeparsing.TimeParsing;
import beadshx.timeparsing.TimeParsing.TimeParseOutcome;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.handleError;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.diagnostic.UpstreamDiagnostics.listSkipLabelsConflict;
import haxe.Int64;

private enum ListTimeField {
	TimeCreatedAfter;
	TimeCreatedBefore;
	TimeUpdatedAfter;
	TimeUpdatedBefore;
	TimeClosedAfter;
	TimeClosedBefore;
	TimeDeferAfter;
	TimeDeferBefore;
	TimeDueAfter;
	TimeDueBefore;
}

/** The flags that are int flags on a ported command. list and search read the priority flags as strings. */
private enum IntegerFlag {
	LimitFlag;
	OffsetFlag;
	MaxRowsFlag;
	PriorityFlag;
	PriorityMinFlag;
	PriorityMaxFlag;
	DaysFlag;
	MaxDepthFlag;
	EstimateFlag;
	ServerPortFlag;
	PrimeMaxMemoriesFlag;
	PrimeMaxMemoryCharsFlag;
	OlderThanFlag;
	TierFlag;
	BatchSizeFlag;
	WorkersFlag;
	DoctorDuplicatesThresholdFlag;
	AttemptsFlag;
}

private enum ExpectedValue {
	Actor;
	ShortDirectory;
	LongDirectory;
	DatabasePath;
	DatabaseName;
	OutputFormat;
	DoltAutoCommit;
	MemProfile;
	IssueID;
	ShortS;
	ListStatus;
	ListAssignee;
	ListIssueType;
	ListSort;
	ListTitle;
	ListSpec;
	ListLabel;
	ListLabelAlias;
	ListLabelAny;
	ListExcludeLabel;
	ListLabelPattern;
	ListLabelRegex;
	ListTitleContains;
	ListDescriptionContains;
	ListNotesContains;
	ListExternalContains;
	ListExternalRef;
	ListExcludeType;
	ListParent;
	ListMoleculeType;
	ListWispType;
	ListMetadataField;
	ListHasMetadataKey;
	ListTime(field:ListTimeField);

	/** The value of an int flag, or of a priority flag, as `typed` (such as `-n` or `--limit`). */
	IntegerValue(flag:IntegerFlag, typed:String);

	ReadyMolecule;
	SearchQuery;
	DepDirection;
	DepBlockedBy;
	DepDependsOn;
	DepBlocks;
	DepFile;
	EventsSince;
	EventsBefore;
	ConfigShowSource;
	CommentFile;
	CommentAuthor;
	CreateMarkdownFile;
	CreateGraphFile;
	CreateDescription;
	CreateBody;
	CreateMessage;
	CreateBodyFile;
	CreateDescriptionFile;
	CreateDesign;
	CreateDesignFile;
	CreateAcceptance;
	CreateNotes;
	CreateAppendNotes;
	CreateSpecId;
	CreateSkills;
	CreateContext;
	CreateDeps;
	CreateWaitsFor;
	CreateWaitsForGate;
	CreateRepo;
	CreateStorageClass;
	CreateEventCategory;
	CreateEventActor;
	CreateEventTarget;
	CreateEventPayload;
	CreateDue;
	CreateDefer;
	CreateMetadata;
	CloseReason;
	CloseResolution;
	CloseMessage;
	CloseComment;
	CloseReasonFile;
	CloseSession;
	NoteFile;
	UnclaimReason;
	IfAssignee;
	IfStatus;
	UpdateDescription;
	UpdateBody;
	UpdateMessage;
	UpdateBodyFile;
	UpdateDescriptionFile;
	UpdateDesign;
	UpdateDesignFile;
	UpdateNotes;
	UpdateAppendNotes;
	UpdateAcceptance;
	UpdateAcceptanceCriteria;
	UpdateSpecId;
	UpdateAddLabel;
	UpdateRemoveLabel;
	UpdateSetLabels;
	UpdateAwaitId;
	UpdateDue;
	UpdateDefer;
	UpdateMetadata;
	UpdateSetMetadata;
	UpdateUnsetMetadata;
	UpdateIfAssignee;
	UpdateIfStatus;
	UpdateSession;
	ExportOutput;
	ExportExcludeOwner;
	TodoDescription;
	TodoReason;
	ImportInput;
	InitPrefix;
	InitAgentsTemplate;
	InitAgentsProfile;
	InitAgentsFile;
	InitRole;
	InitBackend;
	InitDestroyToken;
	InitRemote;
	InitServerHost;
	InitServerSocket;
	InitServerUser;
	InitRemovedBackendFlag(flagName:String);
	InitProxiedServerFlag(flagName:String);
	DeferUntil;
	DeferReason;
	ReclaimId;
	ReclaimAssignee(typed:String);
	ReclaimLabel(typed:String);
	ReclaimLabelAny;
	ReclaimExcludeLabel;
	RulesPath;
	RulesThreshold;
	RulesGroup;
	DeleteFromFile;
	DuplicateOf;
	SupersedeWith;
	PromoteReason;
	EpicReason;
	FindDuplicatesMethod;
	FindDuplicatesModel;
	MaintenancePattern;
	MaintenanceSummary;
	DoctorMigration;
	DoctorOutput;
	DoctorCheck;
	DoltMessage;
	DoltRemoteFlag;
	DoltStrategy;
	ConflictsTable;
	MergeSlotHolder;
	ServeAddr;
	ServeAuthTokenFile;
	ServeAllowedHost;

	/** The argument after a flag that no command has, which cobra skips when it looks for the command. */
	UnknownFlagValue;
}

/** What pflag reports for one flag once cobra has found the command. */
private enum FlagCheck {
	/** A flag that only some commands have: pflag reports it as unknown on the others. */
	CommandFlag;

	/** pflag's error for a value that the flag rejects. A command flag comes after its CommandFlag. */
	RejectedValue(message:String);

	/** An int flag's value, which pflag parses with the flag of the command found. */
	IntegerArgument(flag:IntegerFlag, raw:String);

	/** A float64 flag's value (`--threshold` on `bd rules audit`). */
	Float64Argument(raw:String);

	/** An error on every command: a flag that no command has, or a flag with no value after it. */
	FlagFailure(message:String);
}

/**
	Why: pflag parses the arguments in order once cobra has found the command,
	and stops at the first problem.

	What: one flag, in argument order, with what pflag checks for it.
**/
private typedef FlagUse = {
	/** The flag as typed, without a value: `--limit` or `-n`. */
	final typed:String;

	/** The argument that holds the flag, which pflag quotes in a shorthand error. */
	final argument:String;

	final check:FlagCheck;
}

/** What one shorthand letter is to pflag. */
private enum ShorthandKind {
	BooleanShorthand;
	ValueShorthand;
	UnknownShorthand;
}

/**
	Why: pflag reads a group of shorthands such as `-rtbug` one letter at a time.

	What: one argument as typed, or one flag or value that the parser takes out
	of such a group (see `expandShorthands`).
**/
private typedef ArgumentToken = {
	final text:String;

	/** What pflag quotes in a shorthand error: the argument, or the rest of its group from this letter on. */
	final flagArgument:String;

	/** Whether the token comes out of a group, which cobra's command search skips as a whole. */
	final grouped:Bool;
}

/** Upstream validateCommentsArgs for `bd comments` with more than one argument. */
private final COMMENTS_TAKES_ONE_ID = '"bd comments" takes a single issue id and lists its comments.\n\n'
	+ 'To list comments:\n  bd comments <issue-id>\n\nTo add a comment:\n  bd comments add <issue-id> <text>\n\nSee: bd comments --help';

/** Go's time.RFC3339Nano, the layout of the canonical time in a list time filter. */
private final RFC3339_NANO = "2006-01-02T15:04:05.999999999Z07:00";

/** Parses the bounded read-only command profile without Cobra; it reaches the process only through its ports. */
final class Parser {
	final environment:EnvironmentPort;
	final jsonSetting:JsonSettingPort;
	final stdinIsTerminal:() -> Bool;

	public function new(environment:EnvironmentPort, jsonSetting:JsonSettingPort, ?stdinIsTerminal:() -> Bool) {
		this.environment = environment;
		this.jsonSetting = jsonSetting;
		this.stdinIsTerminal = stdinIsTerminal != null ? stdinIsTerminal : () -> false;
	}

	public function parse(args:Array<String>):ParseResult {
		final positional = new Array<String>();
		return switch parseCommand(args, positional) {
			// `bd events` has no SilenceUsage, unlike its subcommands; every usage failure there is a flag error.
			case UsageFailure(diagnostic)
				if (positional.length > 0
					&& positional[0] == "events"
					&& !(positional.length > 1 && (positional[1] == "tail" || positional[1] == "export" || positional[1] == "prune"))):
				GroupUsageFailure(diagnostic, Command.Events);
			// `bd hooks` has no SilenceUsage, unlike its subcommands; every usage failure there is a flag error.
			case UsageFailure(diagnostic)
				if (positional.length > 0
					&& positional[0] == "hooks"
					&& !(positional.length > 1
						&& (positional[1] == "run" || positional[1] == "install" || positional[1] == "uninstall" || positional[1] == "list"))):
				GroupUsageFailure(diagnostic, Command.Hooks);
			// `bd admin` has no SilenceUsage, unlike its subcommands; every usage failure on `admin` is a flag error.
			case UsageFailure(diagnostic)
				if (positional.length > 0
					&& positional[0] == "admin"
					&& !(positional.length > 1 && (positional[1] == "reset" || positional[1] == "cleanup" || positional[1] == "compact"))):
				GroupUsageFailure(diagnostic, Command.Admin);
			// `bd backup` and its `init`/`sync`/`remove`/`restore` subcommands have no SilenceUsage; `status` does.
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "backup"):
				final sub = positional.length > 1 ? positional[1] : "";
				switch sub {
					case "init" | "add": GroupUsageFailure(diagnostic, Command.BackupInit);
					case "sync": GroupUsageFailure(diagnostic, Command.BackupSync);
					case "remove" | "rm": GroupUsageFailure(diagnostic, Command.BackupRemove);
					case "restore": GroupUsageFailure(diagnostic, Command.BackupRestore);
					case "status": UsageFailure(diagnostic);
					case _: GroupUsageFailure(diagnostic, Command.Backup);
				};
			// `bd rules` has no SilenceUsage, unlike `rules audit` and `rules compact`.
			case UsageFailure(diagnostic)
				if (positional.length > 0
					&& positional[0] == "rules"
					&& !(positional.length > 1 && (positional[1] == "audit" || positional[1] == "compact"))):
				GroupUsageFailure(diagnostic, Command.Rules);
			// `bd duplicate` and `bd supersede` have no SilenceUsage; every flag/arg error prints usage.
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "duplicate"):
				GroupUsageFailure(diagnostic, Command.Duplicate);
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "supersede"):
				GroupUsageFailure(diagnostic, Command.Supersede);
			// `bd epic` (group) has no SilenceUsage, unlike its `status` and `close-eligible` subcommands.
			case UsageFailure(diagnostic)
				if (positional.length > 0
					&& positional[0] == "epic"
					&& !(positional.length > 1 && (positional[1] == "status" || positional[1] == "close-eligible"))):
				GroupUsageFailure(diagnostic, Command.Epic);
			// `bd dolt` and `bd dolt remote` have no SilenceUsage; all leaf and unported subcommands do.
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "dolt"):
				final sub = positional.length > 1 ? positional[1] : "";
				if (sub == "remote") {
					final rsub = positional.length > 2 ? positional[2] : "";
					switch rsub {
						case "add" | "list" | "remove" | "reset-data": UsageFailure(diagnostic);
						case _: GroupUsageFailure(diagnostic, Command.DoltRemote);
					}
				} else {
					switch sub {
						case "commit" | "push" | "pull" | "show" | "status" | "clean-databases" | "killall" | "set" | "start" | "stop" | "test":
							UsageFailure(diagnostic);
						case _:
							GroupUsageFailure(diagnostic, Command.Dolt);
					}
				};
			// `bd vc` has no SilenceUsage; its subcommands `commit`, `merge`, and `status` all do.
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "vc"):
				final sub = positional.length > 1 ? positional[1] : "";
				switch sub {
					case "commit" | "merge" | "status": UsageFailure(diagnostic);
					case _: GroupUsageFailure(diagnostic, Command.Vc);
				};
			// `bd conflicts` has no SilenceUsage; its subcommands `list`, `show`, and `resolve` all do.
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "conflicts"):
				final sub = positional.length > 1 ? positional[1] : "";
				switch sub {
					case "list" | "show" | "resolve": UsageFailure(diagnostic);
					case _: GroupUsageFailure(diagnostic, Command.Conflicts);
				};
			// `bd merge-slot` has no SilenceUsage; its subcommands `create`, `check`, `acquire`, and `release` all do.
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "merge-slot"):
				final sub = positional.length > 1 ? positional[1] : "";
				switch sub {
					case "create" | "check" | "acquire" | "release": UsageFailure(diagnostic);
					case _: GroupUsageFailure(diagnostic, Command.MergeSlot);
				};
			// `bd upgrade` has no SilenceUsage, unlike its subcommands; every usage failure on `upgrade` is a flag error.
			case UsageFailure(diagnostic)
				if (positional.length > 0
					&& positional[0] == "upgrade"
					&& !(positional.length > 1 && (positional[1] == "status" || positional[1] == "review" || positional[1] == "ack"))):
				GroupUsageFailure(diagnostic, Command.Upgrade);
			// `bd serve` has no SilenceUsage; every flag/arg error prints usage.
			case UsageFailure(diagnostic) if (positional.length > 0 && positional[0] == "serve"):
				GroupUsageFailure(diagnostic, Command.Serve);
			case result: result;
		};
	}

	/** Parses `args`, leaving the positional arguments read so far in `positional`. */
	function parseCommand(args:Array<String>, positional:Array<String>):ParseResult {
		// The last --json value and the last --format value; outputMode() reads them after the loop.
		var jsonFlagSet = false;
		var jsonFlagValue = false;
		var formatFlagSet = false;
		var formatFlagValue = "";
		var versionFlag = false;
		var actor = "";
		// Whether --actor was given, and the last --db value: upstream's pre-run logs their overrides under --verbose.
		var actorSet = false;
		var directory = "";
		var databasePath = "";
		var databaseFlag:Null<String> = null;
		var databaseName = "";
		var global = false;
		// Null while --readonly is absent: upstream then takes the readonly setting.
		var readonly:Null<Bool> = null;
		var ignoreSchemaSkew = false;
		var quiet = false;
		var noColor = false;
		var sandbox = false;
		var verbose = false;
		var cpuProfile = false;
		var memProfilePath = "";
		var expectedValue:Null<ExpectedValue> = null;
		var showHelp = false;
		var infoSchema = false;
		var infoWhatsNew = false;
		var infoThanks = false;
		var statusSkipBlocked = false;
		var statusAssigned = false;
		// Each flag in argument order, which the pflag pass checks once the command is known.
		final flagUses = new Array<FlagUse>();
		// The argument of the flag that the loop reads now, also while it reads the flag's value.
		var flagArgument = "";
		// A flag that only some commands have, as typed: `-n` or `--limit`.
		function useCommandFlag(typed:String):Void {
			flagUses.push({typed: typed, argument: flagArgument, check: CommandFlag});
		}
		function rejectValue(typed:String, message:String):Void {
			flagUses.push({typed: typed, argument: flagArgument, check: RejectedValue(message)});
		}
		// A bool flag's value after "=", or null when pflag rejects it.
		function booleanValue(typed:String, value:String):Null<Bool> {
			if (isBooleanFlagValue(value))
				return booleanFlagValue(value);
			rejectValue(typed, PflagValue.invalidBoolean(pflagName(typed, positional), value));
			return null;
		}
		// The last --dolt-auto-commit value; upstream's pre-run checks it, or the setting, after its workspace lookups.
		var doltAutoCommit:Null<String> = null;
		// The last value of each --by-* flag; upstream's count groups by the flags that end up true.
		final countGroupFlags = new Map<String, Bool>();
		function setCountGroupFlag(flag:String, enabled:Bool):Void {
			countGroupFlags.set(flag, enabled);
		}
		var listStatus = "";
		var listAssignee = "";
		// The --type value as written. Only list expands its aliases here (see listIssueType below).
		var typeFlag = "";
		var listTitle = "";
		var listSpec = "";
		// Upstream checks these filter values in the command body, so the parser keeps the last raw value.
		var listPriority = OptionalInt.IntAbsent;
		var listPriorityRaw:Null<String> = null;
		var listPriorityMin = OptionalInt.IntAbsent;
		var listPriorityMinRaw:Null<String> = null;
		var listPriorityMax = OptionalInt.IntAbsent;
		var listPriorityMaxRaw:Null<String> = null;
		var listMoleculeTypeRaw = "";
		var listWispTypeRaw = "";
		var listHasMetadataKeyRaw = "";
		final listMetadataFieldsRaw = new Array<String>();
		// By flag name without the dashes.
		final listTimeRaw = new Map<String, String>();
		var listLimit = OptionalInt.IntAbsent;
		var listOffset = OptionalInt.IntAbsent;
		var listMaxRows = OptionalInt.IntAbsent;
		var listMaxRowsSource = "";
		var listWarning = "";
		var listFormat = "";
		var listDepsMode = "";
		var listSort = "";
		var listLabelPattern = "";
		var listLabelRegex = "";
		var listTitleContains = "";
		var listDescriptionContains = "";
		var listNotesContains = "";
		var listExternalContains = "";
		var listExternalRef = "";
		var listParent = "";
		var listMoleculeType = "";
		var listWispType = "";
		var listHasMetadataKey = "";
		var listAll = false;
		var listReady = false;
		var listNoAssignee = false;
		var listNoLabels = false;
		var listEmptyDescription = false;
		var listSkipLabels = false;
		var listBrief = false;
		var listPinned = false;
		var listNoPinned = false;
		var listIncludeTemplates = false;
		var listIncludeGates = false;
		var listIncludeInfra = false;
		var listNoParent = false;
		var listDeferred = false;
		var listOverdue = false;
		var listReverse = false;
		var listFlat = false;
		var listLong = false;
		var listTree = true;
		var listPretty = false;
		var listPrettyChanged = false;
		var listNoPager = false;
		final listLabels = new Array<String>();
		final listLabelsAny = new Array<String>();
		final listExcludeLabels = new Array<String>();
		final listExcludeTypes = new Array<String>();
		final listMetadataFields = new Array<IssueListMetadataFilter>();
		final listTimeFilters = new Array<IssueListTimeFilter>();
		var shorthandS = "";
		var readyUnassigned = false;
		var readyIncludeDeferred = false;
		var readyIncludeEphemeral = false;
		var readyPlain = false;
		var readyClaim = false;
		var readyGated = false;
		var readyMolecule = "";
		var readyExplain = false;
		var searchQueryFlag = "";
		var queryParseOnly = false;
		var staleDays = 30;
		var orphansDetails = false;
		var typesSections = false;
		var configSource = "";
		var orphansFix = false;
		var depDirection = "down";
		var depDirectionUsed = false;
		var depTreeMaxDepth = 50;
		var depBlockedBy = "";
		var depDependsOn = "";
		var depBlocks = "";
		var depFile = "";
		var depNoCycleCheck = false;
		var deferredMaxRowsWarning = "";
		final graphViews = new Map<String, Bool>();
		var commentsLocalTime = false;
		var commentFile = "";
		var commentAuthor = "";
		var createMarkdownFile = "";
		var createGraphFile = "";
		var createDescription = "";
		var createDescriptionSet = false;
		var createBody = "";
		var createBodySet = false;
		var createMessage = "";
		var createMessageSet = false;
		var createBodyFile = "";
		var createBodyFileSet = false;
		var createDescriptionFile = "";
		var createDescriptionFileSet = false;
		var createStdin = false;
		var createAllowEmptyDescription = false;
		var createSkills = "";
		var createContext = "";
		var createDesign = "";
		var createDesignSet = false;
		var createDesignFile = "";
		var createDesignFileSet = false;
		var createAcceptance = "";
		var createNotes = "";
		var createAppendNotes = "";
		var createSpecId = "";
		final createDeps = new Array<String>();
		var createWaitsFor = "";
		var createWaitsForGate = "all-children";
		var createWaitsForGateSet = false;
		var createSilent = false;
		var createDryRun = false;
		var createForce = false;
		var createForceSet = false;
		var backupRestoreForce = false;
		var resetForce = false;
		var migrateYes = false;
		var migrateDryRun = false;
		var migrateUpdateRepoId = false;
		var migrateInspect = false;
		var migrateForce = false;
		var createValidate = false;
		var createNoInheritLabels = false;
		var createEphemeral = false;
		var createNoHistory = false;
		var createStorageClass = "";
		var createEventCategory = "";
		var createEventActor = "";
		var createEventTarget = "";
		var createEventPayload = "";
		var createDue = "";
		var createDefer = "";
		var createMetadata = "";
		var createMetadataSet = false;
		var createEstimate = OptionalInt.IntAbsent;
		var createRepo = "";
		var createRepoSet = false;
		var createMolTypeSet = false;
		var createSingleIssueFlag = "";
		function markCreateSingleIssueFlag(name:String):Void {
			if (createSingleIssueFlag == "")
				createSingleIssueFlag = name;
		}
		final closeReasons = new Array<String>();
		var closeResolution = "";
		var closeMessage = "";
		var closeComment = "";
		var closeReasonFileSet = false;
		var closeReasonFilePath = "";
		var closeForce = false;
		var closeContinue = false;
		var closeNoAuto = false;
		var closeSuggestNext = false;
		var closeClaimNext = false;
		var closeSession = "";
		var reopenReason = "";
		var updateStatusSet = false;
		var updatePrioritySet = false;
		var updateTitleSet = false;
		var updateTypeSet = false;
		var updateAssigneeSet = false;
		var updateDescription = "";
		var updateDescriptionSet = false;
		var updateBody = "";
		var updateBodySet = false;
		var updateMessage = "";
		var updateMessageSet = false;
		var updateBodyFile = "";
		var updateBodyFileSet = false;
		var updateDescriptionFile = "";
		var updateDescriptionFileSet = false;
		var updateStdin = false;
		var updateStdinSet = false;
		var updateAllowEmptyDescription = false;
		var updateDesign = "";
		var updateDesignSet = false;
		var updateDesignFile = "";
		var updateDesignFileSet = false;
		var updateNotes = "";
		var updateNotesSet = false;
		var updateAppendNotes = "";
		var updateAppendNotesSet = false;
		var updateAcceptance = "";
		var updateAcceptanceSet = false;
		var updateAcceptanceCriteria = "";
		var updateAcceptanceCriteriaSet = false;
		var updateExternalRefSet = false;
		var updateSpecId = "";
		var updateSpecIdSet = false;
		var updateEstimate = OptionalInt.IntAbsent;
		final updateAddLabels = new Array<String>();
		var updateAddLabelsSet = false;
		final updateRemoveLabels = new Array<String>();
		var updateRemoveLabelsSet = false;
		final updateSetLabels = new Array<String>();
		var updateSetLabelsSet = false;
		var updateParentSet = false;
		var updateAwaitId = "";
		var updateAwaitIdSet = false;
		var updateDue = "";
		var updateDueSet = false;
		var updateDefer = "";
		var updateDeferSet = false;
		var updateEphemeral = false;
		var updatePersistent = false;
		var updateNoHistory = false;
		var updateHistory = false;
		var updateMetadataRaw = "";
		var updateMetadataSet = false;
		final updateSetMetadata = new Array<String>();
		final updateUnsetMetadata = new Array<String>();
		var updateForce = false;
		var updateForceSet = false;
		var updateIfAssignee = "";
		var updateIfAssigneeSet = false;
		var updateIfStatus = "";
		var updateIfStatusSet = false;
		var updateSession = "";
		var updateSessionSet = false;
		var historyEvents = false;
		var deleteFromFile = "";
		var deleteForce = false;
		var deleteDryRun = false;
		var deleteCascade = false;
		var relationTarget = "";
		var relationTargetSet = false;
		var linkTypeSet = false;
		var promoteReason = "";
		var epicEligibleOnly = false;
		var epicDryRun = false;
		var epicReason = "All children completed";
		var eventsSince = Int64.ofInt(0);
		var eventsLimit = Int64.ofInt(0);
		var eventsFollow = false;
		// An int64 value of `events tail`, which pflag parses as it reads the flag.
		function readInt64Value(typed:String, raw:String):Null<Int64> {
			return switch PflagValue.parseInt64(typed, raw) {
				case Int64Rejected(message):
					rejectValue(typed, message);
					null;
				case Int64Accepted(value): value;
			};
		}
		// Upstream runs these checks in the command body, after its pre-run; the first one in its order wins.
		var deferredCheck = DeferredCheck.ChecksPassed;
		function deferCheck(failure:DeferredCheck):Void {
			if (checkPassed(deferredCheck))
				deferredCheck = failure;
		}
		// ready's --brief rules, which its command body checks before anything else.
		var readyModeCheck = DeferredCheck.ChecksPassed;
		// A negative --max-rows, which list and ready report where they read BEADS_MAX_ROWS.
		var maxRowsCheck = DeferredCheck.ChecksPassed;
		// ready's metadata filter and --sort checks, which come after it reads --max-rows.
		var readyFilterCheck = DeferredCheck.ChecksPassed;
		function deferFilterCheck(failure:DeferredCheck):Void {
			if (checkPassed(readyFilterCheck))
				readyFilterCheck = failure;
		}
		var showShort = false;
		var showLong = false;
		var showCurrent = false;
		var watchMode = false;
		var showThread = false;
		var showRefs = false;
		var showChildren = false;
		var showIncludeDependents = false;
		var showIncludeComments = false;
		var showBriefDependencies = false;
		var showIds = new Array<String>();
		var claimForce = false;
		var claimForceSet = false;
		var claimIfAssignee = "";
		var claimIfAssigneeSet = false;
		var claimIfStatus = "";
		var claimIfStatusSet = false;
		var unclaimReason = "";
		var assignForce = false;
		var deferUntil = "";
		var deferReason = "";
		var deferReasonSet = false;
		var reclaimOlderThanCanonical = ReclaimRules.DEFAULT_OLDER_THAN;
		var reclaimOlderThanNegative = false;
		final reclaimIds = new Array<String>();
		var reclaimIdsSet = false;
		final reclaimAssignees = new Array<String>();
		var reclaimAssigneesSet = false;
		final reclaimLabels = new Array<String>();
		var reclaimLabelsSet = false;
		final reclaimLabelsAny = new Array<String>();
		var reclaimLabelsAnySet = false;
		final reclaimExcludeLabels = new Array<String>();
		var reclaimExcludeLabelsSet = false;
		var reclaimAnyReplica = false;
		function appendReclaimSlice(typed:String, pflagDisplay:String, target:Array<String>, raw:String):Void {
			switch ReclaimRules.parseStringSliceCsv(raw) {
				case Success(values):
					for (v in values)
						target.push(v);
				case Failure(cause):
					rejectValue(typed, PflagValue.invalidArgument(pflagDisplay, raw, cause));
			}
		}
		function applyReclaimOlderThan(raw:String):Null<String> {
			return switch PflagValue.parseDuration("--older-than", raw) {
				case DurationAccepted(canonical, negative):
					reclaimOlderThanCanonical = canonical;
					reclaimOlderThanNegative = negative;
					null;
				case DurationRejected(message):
					message;
			};
		}
		var noteStdin = false;
		var noteStdinSet = false;
		var noteFile = "";
		var noteFileSet = false;
		var updateClaim = false;
		var exportOutput = "";
		var exportScrub = false;
		var exportIncludeMemories = false;
		var exportNoMemories = false;
		final exportExcludeOwners = new Array<String>();
		var exportVerbose = false;
		var todoDescription = "";
		var todoReason = "";
		var hooksInstallForce = false;
		var hooksInstallShared = false;
		var hooksInstallChain = false;
		var hooksInstallBeads = false;
		var importInput = "";
		var importDryRun = false;
		var importDedup = false;
		var importAllowStale = false;
		var initPrefix = "";
		var initPrefixSet = false;
		var initStealth = false;
		var initSetupExclude = false;
		var initSkipHooks = false;
		var initSkipAgents = false;
		var initAgentsTemplate = "";
		var initAgentsProfile = "";
		var initAgentsFile = "";
		var initNonInteractive = false;
		var initRole = "";
		var initFromJsonl = false;
		var initBackend = "";
		var initIfMissing = false;
		var initReinitLocal = false;
		var initForce = false;
		var initDiscardRemote = false;
		var initDestroyToken = "";
		var initContributor = false;
		var initTeam = false;
		var initRemote = "";
		var initRemoteSet = false;
		var initServer = false;
		var initServerHost = "";
		var initServerPort = 0;
		var initServerPortSet = false;
		var initServerSocket = "";
		var initServerSocketSet = false;
		var initServerUser = "";
		var initServerTls = false;
		var initSharedServer = false;
		var initExternal = false;
		var initDebug = false;
		var initProxiedServer = false;
		var initTeamServer = false;
		var initProxiedServerFlagUsed = "";
		final initRemovedBackendFlags = new Map<String, String>();
		var bootstrapDryRun = false;
		var bootstrapYes = false;
		var bootstrapNonInteractive = false;
		var primeFull = false;
		var primeMcp = false;
		var primeStealth = false;
		var primeExport = false;
		var primeMemoriesOnly = false;
		var primeNoMemories = false;
		var primeHookJson = false;
		var primeMaxMemories = 0;
		var primeMaxMemoriesSet = false;
		var primeMaxMemoryChars = 0;
		var primeMaxMemoryCharsSet = false;
		var rulesPath = ".claude/rules/";
		var rulesThreshold:Float = 0.6;
		final rulesGroup = new Array<String>();
		var rulesAuto = false;
		var rulesDryRun = false;
		var renamePrefixDryRun = false;
		var renamePrefixRepair = false;
		var duplicatesAutoMerge = false;
		var duplicatesDryRun = false;
		var findDuplicatesMethod = "mechanical";
		var findDuplicatesThreshold = 0.5;
		var findDuplicatesModel = "";
		var maintenanceForce = false;
		var maintenanceDryRun = false;
		var maintenanceOlderThanText = "";
		var maintenanceOlderThanDays = IntAbsent;
		var maintenancePattern = "";
		var maintenanceIgnoreReferences = false;
		var maintenanceDays = 30;
		var maintenanceSkipDecay = false;
		var maintenanceSkipDolt = false;
		var maintenanceCascade = false;
		var maintenanceEphemeral = false;
		var maintenanceDolt = false;
		var maintenanceTier = 1;
		var maintenanceBatchSize = 10;
		var maintenanceWorkers = 5;
		var maintenanceStats = false;
		var maintenanceAnalyze = false;
		var maintenanceApply = false;
		var maintenanceAuto = false;
		var maintenanceSummary = "";
		var doctorFix = false;
		var doctorYes = false;
		var doctorInteractive = false;
		var doctorDryRun = false;
		var doctorFixChildParent = false;
		var doctorVerbose = false;
		var doctorOrchestrator = false;
		var doctorDuplicatesThreshold = 1000;
		var doctorServer = false;
		var doctorMigration = "";
		var doctorAgent = false;
		var doctorPerf = false;
		var doctorCheckHealth = false;
		var doctorOutput = "";
		var doctorCheck = "";
		var doctorClean = false;
		var doctorDeep = false;
		var doltMessage = "";
		var doltForce = false;
		var doltRemote = "";
		var doltYes = false;
		var doltNoAdopt = false;
		var doltStrategy = "";
		var doltAllowGitOrigin = false;
		var doltCleanDryRun = false;
		var doltCleanPurgeDropped = false;
		var doltUpdateConfig = false;
		var serveAddr = SERVE_DEFAULT_ADDR;
		var serveAllowNonLoopback = false;
		var serveAuthTokenFile = "";
		var serveAuthTokenFileExplicit = false;
		var serveInsecureNoAuth = false;
		final serveAllowedHosts = new Array<String>();
		var syncRemote = "";
		var syncAttempts = 3;
		var syncYes = false;
		var syncNoAdopt = false;
		var vcMessage = "";
		var vcStdin = false;
		var vcStrategy = "";
		var conflictsAllFields = false;
		var conflictsTable = "";
		var conflictsOurs = false;
		var conflictsTheirs = false;
		var conflictsStrategy = "";
		var conflictsAll = false;
		var conflictsNoCommit = false;
		var conflictsConclude = false;
		var mergeSlotHolder = "";
		var mergeSlotWait = false;
		final issueFlagIds = new Array<String>();
		var flagsEnded = false;
		// Takes a value for the command found, which has the flag: pflag parses an int flag's value.
		function applyIntegerValue(flag:IntegerFlag, typed:String, raw:String, path:Array<String>):Null<String> {
			final name = integerFlagName(flag, typed, path);
			if (name == null) {
				// A string flag of this command.
				switch flag {
					case PriorityFlag:
						if (path.length > 0 && path[0] == "init") {
							initPrefix = raw;
							initPrefixSet = true;
						} else {
							listPriorityRaw = raw;
							updatePrioritySet = true;
						}
					case PriorityMinFlag:
						listPriorityMinRaw = raw;
					case PriorityMaxFlag:
						listPriorityMaxRaw = raw;
					case OlderThanFlag:
						if (path.length > 0 && path[0] == "reclaim")
							return applyReclaimOlderThan(raw);
						maintenanceOlderThanText = raw;
					case _:
				}
				return null;
			}
			switch PflagValue.parseInt(name, raw) {
				case IntRejected(message):
					return message;
				case IntAccepted(value):
					switch flag {
						case LimitFlag:
							listLimit = IntPresent(value);
						case OffsetFlag:
							listOffset = IntPresent(value);
						case MaxRowsFlag:
							// Each command checks the sign itself, after its pre-run.
							listMaxRows = IntPresent(value);
							listMaxRowsSource = "--max-rows";
						case PriorityFlag:
							listPriority = IntPresent(value);
						case PriorityMinFlag:
							listPriorityMin = IntPresent(value);
						case PriorityMaxFlag:
							listPriorityMax = IntPresent(value);
						case DaysFlag:
							staleDays = value;
							maintenanceDays = value;
						case MaxDepthFlag:
							depTreeMaxDepth = value;
						case EstimateFlag:
							createEstimate = IntPresent(value);
							markCreateSingleIssueFlag("estimate");
							updateEstimate = IntPresent(value);
						case ServerPortFlag:
							initServerPort = value;
							initServerPortSet = true;
						case PrimeMaxMemoriesFlag:
							primeMaxMemories = value;
							primeMaxMemoriesSet = true;
						case PrimeMaxMemoryCharsFlag:
							primeMaxMemoryChars = value;
							primeMaxMemoryCharsSet = true;
						case OlderThanFlag:
							maintenanceOlderThanDays = IntPresent(value);
						case TierFlag:
							maintenanceTier = value;
						case BatchSizeFlag:
							maintenanceBatchSize = value;
						case WorkersFlag:
							maintenanceWorkers = value;
						case DoctorDuplicatesThresholdFlag:
							doctorDuplicatesThreshold = value;
						case AttemptsFlag:
							syncAttempts = value;
					}
			}
			return null;
		}
		// An int flag's value, which the pflag pass parses with the flag of the command found.
		function readIntegerValue(flag:IntegerFlag, typed:String, raw:String):Void {
			flagUses.push({typed: typed, argument: flagArgument, check: IntegerArgument(flag, raw)});
		}
		// A bool shorthand that a group sets with "=", such as -r=false.
		function setShorthandBoolean(letter:String, enabled:Bool):Void {
			switch letter {
				case "r":
					listReverse = enabled;
				case "w":
					watchMode = enabled;
				case "u":
					readyUnassigned = enabled;
				case "f":
					orphansFix = enabled;
					closeForce = enabled;
					deleteForce = enabled;
					maintenanceForce = enabled;
				case "V":
					versionFlag = enabled;
				case "q":
					quiet = enabled;
				case "v":
					if (positional.length > 0 && positional[0] == "doctor")
						doctorVerbose = enabled;
					else
						verbose = enabled;
				case "a":
					listAll = enabled;
				case "h":
					showHelp = enabled;
				case "i":
					doctorInteractive = enabled;
				case "y":
					bootstrapYes = enabled;
					doctorYes = enabled;
					doltYes = enabled;
					syncYes = enabled;
				case _:
			}
		}
		// Cobra finds the command before pflag reads a flag, and pflag then reads every other argument
		// with the flags of that command. The command is the first positional argument; without one,
		// the root runs, and it takes no positional argument.
		final commandIndex = searchCommandIndex(args);
		if (commandIndex >= 0)
			positional.push(args[commandIndex]);
		// Pre-detect `comments add` before reading flags so `-a` and `-f`
		// placed before `add` (or before `comments`) bind to CommentAuthor /
		// CommentFile, matching Cobra's command search before ParseFlags.
		final commentsAddCommand = commandIndex >= 0
			&& args[commandIndex] == "comments"
			&& searchCommentsSubcommand(args, commandIndex) == "add";
		final createCommand = commandIndex >= 0 && (args[commandIndex] == "create" || args[commandIndex] == "new");
		final closeCommand = commandIndex >= 0 && (args[commandIndex] == "close" || args[commandIndex] == "done");
		final closeOrReopenCommand = closeCommand || (commandIndex >= 0 && args[commandIndex] == "reopen");
		final updateCommand = commandIndex >= 0 && args[commandIndex] == "update";
		final noteCommand = commandIndex >= 0 && args[commandIndex] == "note";
		final exportCommand = commandIndex >= 0 && args[commandIndex] == "export";
		final todoCommand = commandIndex >= 0 && args[commandIndex] == "todo";
		final todoSubcommand = todoCommand ? searchTodoSubcommand(args, commandIndex) : "";
		final todoAddCommand = todoCommand && todoSubcommand == "add";
		final todoDoneCommand = todoCommand && todoSubcommand == "done";
		final importCommand = commandIndex >= 0 && args[commandIndex] == "import";
		final bootstrapCommand = commandIndex >= 0 && args[commandIndex] == "bootstrap";
		final deferCommand = commandIndex >= 0 && args[commandIndex] == "defer";
		final reclaimCommand = commandIndex >= 0 && args[commandIndex] == "reclaim";
		final promoteCommand = commandIndex >= 0 && args[commandIndex] == "promote";
		final epicCommand = commandIndex >= 0 && args[commandIndex] == "epic";
		final epicSubcommand = epicCommand ? searchTodoSubcommand(args, commandIndex) : "";
		final epicCloseEligibleCommand = epicCommand && epicSubcommand == "close-eligible";
		final doctorCommand = commandIndex >= 0 && args[commandIndex] == "doctor";
		final doltCommand = commandIndex >= 0 && args[commandIndex] == "dolt";
		final doltSubcommand = doltCommand ? searchTodoSubcommand(args, commandIndex) : "";
		final doltCommitCommand = doltCommand && doltSubcommand == "commit";
		final doltPushCommand = doltCommand && doltSubcommand == "push";
		final doltPullCommand = doltCommand && doltSubcommand == "pull";
		final doltRemoteResetDataCommand = doltCommand
			&& doltSubcommand == "remote"
			&& searchDoltRemoteSubcommand(args, commandIndex) == "reset-data";
		final syncCommand = commandIndex >= 0 && args[commandIndex] == "sync";
		final vcCommand = commandIndex >= 0 && args[commandIndex] == "vc";
		final vcSubcommand = vcCommand ? searchTodoSubcommand(args, commandIndex) : "";
		final vcCommitCommand = vcCommand && vcSubcommand == "commit";
		// The flags and values of the shorthand group that the loop reads now.
		final groupTokens = new Array<ArgumentToken>();
		var nextArgument = 0;
		while (groupTokens.length > 0 || nextArgument < args.length) {
			final queued = groupTokens.shift();
			// argsMinusFirstX removes the command from the arguments that pflag reads.
			if (queued == null && nextArgument == commandIndex) {
				nextArgument++;
				continue;
			}
			final next = queued == null ? args[nextArgument++] : queued.text;
			final token:ArgumentToken = queued == null ? {text: next, flagArgument: next, grouped: false} : queued;
			final argument = token.text;
			if (expectedValue != null) {
				switch expectedValue {
					case Actor:
						actor = argument;
						actorSet = true;
					case ShortDirectory | LongDirectory:
						directory = argument;
					case DatabasePath:
						databasePath = argument;
						databaseFlag = argument;
					case DatabaseName:
						databaseName = argument;
					case OutputFormat:
						formatFlagSet = true;
						formatFlagValue = argument;
					case DoltAutoCommit:
						doltAutoCommit = argument;
					case MemProfile:
						memProfilePath = argument;
					case IssueID:
						issueFlagIds.push(argument);
						markCreateSingleIssueFlag("id");
					case ShortS:
						shorthandS = argument;
						markCreateSingleIssueFlag("status");
					case ListStatus:
						listStatus = argument;
						markCreateSingleIssueFlag("status");
						updateStatusSet = true;
					case ListAssignee:
						listAssignee = argument;
						markCreateSingleIssueFlag("assignee");
						updateAssigneeSet = true;
					case ListIssueType:
						typeFlag = argument;
						markCreateSingleIssueFlag("type");
						updateTypeSet = true;
						linkTypeSet = true;
					case IntegerValue(flag, typed):
						readIntegerValue(flag, typed, argument);
						if (flag == PriorityFlag)
							markCreateSingleIssueFlag("priority");
					case ListSort:
						listSort = argument;
					case ListTitle:
						listTitle = argument;
						markCreateSingleIssueFlag("title");
						updateTitleSet = true;
					case ListSpec:
						listSpec = argument;
					case ListLabel:
						addCommaSeparated(listLabels, argument);
						markCreateSingleIssueFlag("labels");
					case ListLabelAlias:
						addCommaSeparated(listLabels, argument);
						markCreateSingleIssueFlag("label");
					case ListLabelAny:
						addCommaSeparated(listLabelsAny, argument);
					case ListExcludeLabel:
						addCommaSeparated(listExcludeLabels, argument);
					case ListLabelPattern:
						listLabelPattern = argument;
					case ListLabelRegex:
						listLabelRegex = argument;
					case ListTitleContains:
						listTitleContains = argument;
					case ListDescriptionContains:
						listDescriptionContains = argument;
					case ListNotesContains:
						listNotesContains = argument;
					case ListExternalContains:
						listExternalContains = argument;
					case ListExternalRef:
						listExternalRef = argument;
						markCreateSingleIssueFlag("external-ref");
						updateExternalRefSet = true;
					case ListExcludeType:
						addCommaSeparated(listExcludeTypes, argument);
					case ListParent:
						listParent = argument;
						markCreateSingleIssueFlag("parent");
						updateParentSet = true;
					case ListMoleculeType:
						listMoleculeTypeRaw = argument;
						createMolTypeSet = true;
					case ListWispType:
						listWispTypeRaw = argument;
						markCreateSingleIssueFlag("wisp-type");
					case ListMetadataField:
						listMetadataFieldsRaw.push(argument);
					case ListHasMetadataKey:
						listHasMetadataKeyRaw = argument;
					case ListTime(field):
						listTimeRaw.set(listTimeFlag(field), argument);
					case ReadyMolecule:
						readyMolecule = argument;
					case SearchQuery:
						searchQueryFlag = argument;
					case DepDirection:
						depDirection = argument;
					case DepBlockedBy:
						depBlockedBy = argument;
					case DepDependsOn:
						depDependsOn = argument;
					case DepBlocks:
						depBlocks = argument;
					case DepFile:
						depFile = argument;
					case EventsSince:
						final value = readInt64Value("--since", argument);
						if (value != null)
							eventsSince = value;
					case EventsBefore:
						readInt64Value("--before", argument);
					case ConfigShowSource:
						configSource = argument;
					case CommentFile:
						commentFile = argument;
					case CommentAuthor:
						commentAuthor = argument;
					case CreateMarkdownFile:
						createMarkdownFile = argument;
					case CreateGraphFile:
						createGraphFile = argument;
					case CreateDescription:
						createDescription = argument;
						createDescriptionSet = true;
						markCreateSingleIssueFlag("description");
					case CreateBody:
						createBody = argument;
						createBodySet = true;
						markCreateSingleIssueFlag("body");
					case CreateMessage:
						createMessage = argument;
						createMessageSet = true;
						markCreateSingleIssueFlag("message");
					case CreateBodyFile:
						createBodyFile = argument;
						createBodyFileSet = true;
						markCreateSingleIssueFlag("body-file");
					case CreateDescriptionFile:
						createDescriptionFile = argument;
						createDescriptionFileSet = true;
						markCreateSingleIssueFlag("description-file");
					case CreateDesign:
						createDesign = argument;
						createDesignSet = true;
						markCreateSingleIssueFlag("design");
					case CreateDesignFile:
						createDesignFile = argument;
						createDesignFileSet = true;
						markCreateSingleIssueFlag("design-file");
					case CreateAcceptance:
						createAcceptance = argument;
						markCreateSingleIssueFlag("acceptance");
					case CreateNotes:
						createNotes = argument;
						markCreateSingleIssueFlag("notes");
					case CreateAppendNotes:
						createAppendNotes = argument;
						markCreateSingleIssueFlag("append-notes");
					case CreateSpecId:
						createSpecId = argument;
						markCreateSingleIssueFlag("spec-id");
					case CreateSkills:
						createSkills = argument;
						markCreateSingleIssueFlag("skills");
					case CreateContext:
						createContext = argument;
						markCreateSingleIssueFlag("context");
					case CreateDeps:
						addCommaSeparated(createDeps, argument);
						markCreateSingleIssueFlag("deps");
					case CreateWaitsFor:
						createWaitsFor = argument;
						markCreateSingleIssueFlag("waits-for");
					case CreateWaitsForGate:
						createWaitsForGate = argument;
						createWaitsForGateSet = true;
						markCreateSingleIssueFlag("waits-for-gate");
					case CreateRepo:
						createRepo = argument;
						createRepoSet = true;
					case CreateStorageClass:
						createStorageClass = argument;
					case CreateEventCategory:
						createEventCategory = argument;
						markCreateSingleIssueFlag("event-category");
					case CreateEventActor:
						createEventActor = argument;
						markCreateSingleIssueFlag("event-actor");
					case CreateEventTarget:
						createEventTarget = argument;
						markCreateSingleIssueFlag("event-target");
					case CreateEventPayload:
						createEventPayload = argument;
						markCreateSingleIssueFlag("event-payload");
					case CreateDue:
						createDue = argument;
						markCreateSingleIssueFlag("due");
					case CreateDefer:
						createDefer = argument;
						markCreateSingleIssueFlag("defer");
					case CreateMetadata:
						createMetadata = argument;
						createMetadataSet = true;
						markCreateSingleIssueFlag("metadata");
					case CloseReason:
						if (closeCommand)
							closeReasons.push(argument);
						else
							reopenReason = argument;
					case CloseResolution:
						closeResolution = argument;
					case CloseMessage:
						closeMessage = argument;
					case CloseComment:
						closeComment = argument;
					case CloseReasonFile:
						closeReasonFileSet = true;
						closeReasonFilePath = argument;
					case CloseSession:
						closeSession = argument;
					case NoteFile:
						noteFile = argument;
						noteFileSet = true;
					case UnclaimReason:
						unclaimReason = argument;
					case IfAssignee:
						claimIfAssignee = argument;
						claimIfAssigneeSet = true;
					case IfStatus:
						claimIfStatus = argument;
						claimIfStatusSet = true;
					case UpdateDescription:
						updateDescription = argument;
						updateDescriptionSet = true;
					case UpdateBody:
						updateBody = argument;
						updateBodySet = true;
					case UpdateMessage:
						updateMessage = argument;
						updateMessageSet = true;
					case UpdateBodyFile:
						updateBodyFile = argument;
						updateBodyFileSet = true;
					case UpdateDescriptionFile:
						updateDescriptionFile = argument;
						updateDescriptionFileSet = true;
					case UpdateDesign:
						updateDesign = argument;
						updateDesignSet = true;
					case UpdateDesignFile:
						updateDesignFile = argument;
						updateDesignFileSet = true;
					case UpdateNotes:
						updateNotes = argument;
						updateNotesSet = true;
					case UpdateAppendNotes:
						updateAppendNotes = argument;
						updateAppendNotesSet = true;
					case UpdateAcceptance:
						updateAcceptance = argument;
						updateAcceptanceSet = true;
					case UpdateAcceptanceCriteria:
						updateAcceptanceCriteria = argument;
						updateAcceptanceCriteriaSet = true;
					case UpdateSpecId:
						updateSpecId = argument;
						updateSpecIdSet = true;
					case UpdateAddLabel:
						addCommaSeparated(updateAddLabels, argument);
						updateAddLabelsSet = true;
					case UpdateRemoveLabel:
						addCommaSeparated(updateRemoveLabels, argument);
						updateRemoveLabelsSet = true;
					case UpdateSetLabels:
						addCommaSeparated(updateSetLabels, argument);
						updateSetLabelsSet = true;
					case UpdateAwaitId:
						updateAwaitId = argument;
						updateAwaitIdSet = true;
					case UpdateDue:
						updateDue = argument;
						updateDueSet = true;
					case UpdateDefer:
						updateDefer = argument;
						updateDeferSet = true;
					case UpdateMetadata:
						updateMetadataRaw = argument;
						updateMetadataSet = true;
					case UpdateSetMetadata:
						updateSetMetadata.push(argument);
					case UpdateUnsetMetadata:
						updateUnsetMetadata.push(argument);
					case UpdateIfAssignee:
						updateIfAssignee = argument;
						updateIfAssigneeSet = true;
					case UpdateIfStatus:
						updateIfStatus = argument;
						updateIfStatusSet = true;
					case UpdateSession:
						updateSession = argument;
						updateSessionSet = true;
					case ExportOutput:
						exportOutput = argument;
					case ExportExcludeOwner:
						exportExcludeOwners.push(argument);
					case TodoDescription:
						todoDescription = argument;
					case TodoReason:
						todoReason = argument;
					case ImportInput:
						importInput = argument;
					case InitPrefix:
						initPrefix = argument;
						initPrefixSet = true;
					case InitAgentsTemplate:
						initAgentsTemplate = argument;
					case InitAgentsProfile:
						initAgentsProfile = argument;
					case InitAgentsFile:
						initAgentsFile = argument;
					case InitRole:
						initRole = argument;
					case InitBackend:
						initBackend = argument;
					case InitDestroyToken:
						initDestroyToken = argument;
					case InitRemote:
						initRemote = argument;
						initRemoteSet = true;
					case InitServerHost:
						initServerHost = argument;
					case InitServerSocket:
						initServerSocket = argument;
						initServerSocketSet = true;
					case InitServerUser:
						initServerUser = argument;
					case InitRemovedBackendFlag(flagName):
						initRemovedBackendFlags.set(flagName, argument);
					case InitProxiedServerFlag(flagName):
						if (initProxiedServerFlagUsed == "")
							initProxiedServerFlagUsed = flagName;
					case DeferUntil:
						deferUntil = argument;
					case DeferReason:
						deferReason = argument;
						deferReasonSet = true;
					case ReclaimId:
						reclaimIdsSet = true;
						appendReclaimSlice("--id", "--id", reclaimIds, argument);
					case ReclaimAssignee(typed):
						reclaimAssigneesSet = true;
						appendReclaimSlice(typed, "-a, --assignee", reclaimAssignees, argument);
					case ReclaimLabel(typed):
						reclaimLabelsSet = true;
						appendReclaimSlice(typed, "-l, --label", reclaimLabels, argument);
					case ReclaimLabelAny:
						reclaimLabelsAnySet = true;
						appendReclaimSlice("--label-any", "--label-any", reclaimLabelsAny, argument);
					case ReclaimExcludeLabel:
						reclaimExcludeLabelsSet = true;
						appendReclaimSlice("--exclude-label", "--exclude-label", reclaimExcludeLabels, argument);
					case RulesPath:
						rulesPath = argument;
					case RulesThreshold:
						flagUses.push({typed: "--threshold", argument: flagArgument, check: Float64Argument(argument)});
					case RulesGroup:
						addCommaSeparated(rulesGroup, argument);
					case DeleteFromFile:
						deleteFromFile = argument;
					case DuplicateOf | SupersedeWith:
						relationTarget = argument;
						relationTargetSet = true;
					case PromoteReason:
						promoteReason = argument;
					case EpicReason:
						epicReason = argument;
					case FindDuplicatesMethod:
						findDuplicatesMethod = argument;
					case FindDuplicatesModel:
						findDuplicatesModel = argument;
					case MaintenancePattern:
						maintenancePattern = argument;
					case MaintenanceSummary:
						maintenanceSummary = argument;
					case DoctorMigration:
						doctorMigration = argument;
					case DoctorOutput:
						doctorOutput = argument;
					case DoctorCheck:
						doctorCheck = argument;
					case DoltMessage:
						doltMessage = argument;
						vcMessage = argument;
					case DoltRemoteFlag:
						doltRemote = argument;
						syncRemote = argument;
					case DoltStrategy:
						doltStrategy = argument;
						vcStrategy = argument;
						conflictsStrategy = argument;
					case ConflictsTable:
						conflictsTable = argument;
					case MergeSlotHolder:
						mergeSlotHolder = argument;
					case ServeAddr:
						serveAddr = argument;
					case ServeAuthTokenFile:
						serveAuthTokenFile = argument;
						serveAuthTokenFileExplicit = true;
					case ServeAllowedHost:
						serveAllowedHosts.push(argument);
					case UnknownFlagValue:
				}
				expectedValue = null;
				continue;
			}
			flagArgument = token.flagArgument;
			final queryCommand = positional.length > 0 && positional[0] == "query";
			final unclaimCommand = positional.length > 0 && positional[0] == "unclaim";
			if (token.grouped) {
				final letter = argument.charAt(1);
				switch shorthandKind(letter, queryCommand, commentsAddCommand, createCommand, closeOrReopenCommand, closeCommand, unclaimCommand,
					updateCommand, exportCommand,
					importCommand, bootstrapCommand || doltPushCommand || doltRemoteResetDataCommand || syncCommand, promoteCommand
					|| epicCloseEligibleCommand, doctorCommand, doltCommitCommand || vcCommitCommand) {
					case UnknownShorthand:
						// pflag stops at a letter that the command does not have.
						flagUses.push({typed: "-" + letter, argument: flagArgument, check: FlagFailure(unknownFlag("-" + letter, flagArgument))});
						continue;
					case BooleanShorthand if (argument.length > 2):
						// A bool shorthand with its value after "=", such as -r=false.
						final typed = argument.substr(0, 2);
						if (!isRootShorthand(typed))
							useCommandFlag(typed);
						final value = booleanValue(typed, argument.substr(3));
						if (value != null)
							setShorthandBoolean(letter, value);
						continue;
					case BooleanShorthand | ValueShorthand:
				}
			}
			if (argument == "--") {
				flagsEnded = true;
				continue;
			}
			if (flagsEnded) {
				if (commandIndex >= 0)
					positional.push(argument);
				continue;
			}
			if (!token.grouped && isShorthandGroup(argument)) {
				for (grouped in expandShorthands(argument, queryCommand, commentsAddCommand, createCommand, closeOrReopenCommand, closeCommand,
					unclaimCommand, updateCommand, exportCommand,
					importCommand, bootstrapCommand || doltPushCommand || doltRemoteResetDataCommand || syncCommand, promoteCommand
					|| epicCloseEligibleCommand,
					doctorCommand, doltCommitCommand || vcCommitCommand))
					groupTokens.push(grouped);
				continue;
			}
			if (StringTools.startsWith(argument, "--actor=")) {
				actor = argument.substr(8);
				actorSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--directory=")) {
				directory = argument.substr(12);
				continue;
			}
			if (StringTools.startsWith(argument, "--database=")) {
				databaseName = argument.substr(11);
				continue;
			}
			if (StringTools.startsWith(argument, "--db=")) {
				databasePath = argument.substr(5);
				databaseFlag = databasePath;
				continue;
			}
			if (StringTools.startsWith(argument, "--format=")) {
				formatFlagSet = true;
				formatFlagValue = argument.substr(9);
				continue;
			}
			if (StringTools.startsWith(argument, "--json=")) {
				final value = booleanValue("--json", argument.substr(7));
				if (value != null) {
					jsonFlagSet = true;
					jsonFlagValue = value;
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--dolt-auto-commit=")) {
				doltAutoCommit = argument.substr(19);
				continue;
			}
			if (StringTools.startsWith(argument, "--mem-profile=")) {
				memProfilePath = argument.substr(14);
				continue;
			}
			if (StringTools.startsWith(argument, "--query=")) {
				useCommandFlag("--query");
				searchQueryFlag = argument.substr(8);
				continue;
			}
			if (StringTools.startsWith(argument, "--days=")) {
				useCommandFlag("--days");
				readIntegerValue(DaysFlag, "--days", argument.substr(7));
				continue;
			}
			if (StringTools.startsWith(argument, "--older-than=")) {
				useCommandFlag("--older-than");
				readIntegerValue(OlderThanFlag, "--older-than", argument.substr(13));
				continue;
			}
			if (StringTools.startsWith(argument, "--pattern=")) {
				useCommandFlag("--pattern");
				maintenancePattern = argument.substr(10);
				continue;
			}
			if (StringTools.startsWith(argument, "--tier=")) {
				useCommandFlag("--tier");
				readIntegerValue(TierFlag, "--tier", argument.substr(7));
				continue;
			}
			if (StringTools.startsWith(argument, "--batch-size=")) {
				useCommandFlag("--batch-size");
				readIntegerValue(BatchSizeFlag, "--batch-size", argument.substr(13));
				continue;
			}
			if (StringTools.startsWith(argument, "--workers=")) {
				useCommandFlag("--workers");
				readIntegerValue(WorkersFlag, "--workers", argument.substr(10));
				continue;
			}
			if (StringTools.startsWith(argument, "--summary=")) {
				useCommandFlag("--summary");
				maintenanceSummary = argument.substr(10);
				continue;
			}
			if (StringTools.startsWith(argument, "--direction=")) {
				useCommandFlag("--direction");
				depDirectionUsed = true;
				depDirection = argument.substr(12);
				continue;
			}
			if (StringTools.startsWith(argument, "--source=")) {
				useCommandFlag("--source");
				configSource = argument.substr(9);
				continue;
			}
			if (StringTools.startsWith(argument, "--details=")
				|| StringTools.startsWith(argument, "--fix=")
				|| StringTools.startsWith(argument, "--sections=")) {
				final separator = argument.indexOf("=");
				final flag = argument.substr(0, separator);
				useCommandFlag(flag);
				final value = booleanValue(flag, argument.substr(separator + 1));
				if (value == null)
					continue;
				if (flag == "--details")
					orphansDetails = value;
				else if (flag == "--sections")
					typesSections = value;
				else {
					orphansFix = value;
					doctorFix = value;
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--id=")) {
				useCommandFlag("--id");
				if (reclaimCommand) {
					reclaimIdsSet = true;
					appendReclaimSlice("--id", "--id", reclaimIds, argument.substr(5));
				} else {
					issueFlagIds.push(argument.substr(5));
					markCreateSingleIssueFlag("id");
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--status=")) {
				useCommandFlag("--status");
				listStatus = argument.substr(9);
				markCreateSingleIssueFlag("status");
				updateStatusSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--assignee=")) {
				useCommandFlag("--assignee");
				if (reclaimCommand) {
					reclaimAssigneesSet = true;
					appendReclaimSlice("--assignee", "-a, --assignee", reclaimAssignees, argument.substr(11));
				} else {
					listAssignee = argument.substr(11);
					markCreateSingleIssueFlag("assignee");
					updateAssigneeSet = true;
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--type=")) {
				useCommandFlag("--type");
				typeFlag = argument.substr(7);
				markCreateSingleIssueFlag("type");
				updateTypeSet = true;
				linkTypeSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--from-file=")) {
				useCommandFlag("--from-file");
				deleteFromFile = argument.substr(12);
				continue;
			}
			if (StringTools.startsWith(argument, "--of=")) {
				useCommandFlag("--of");
				relationTarget = argument.substr(5);
				relationTargetSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--with=")) {
				useCommandFlag("--with");
				relationTarget = argument.substr(7);
				relationTargetSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--blocked-by=")) {
				useCommandFlag("--blocked-by");
				depBlockedBy = argument.substr(13);
				continue;
			}
			if (StringTools.startsWith(argument, "--depends-on=")) {
				useCommandFlag("--depends-on");
				depDependsOn = argument.substr(13);
				continue;
			}
			if (StringTools.startsWith(argument, "--blocks=")) {
				useCommandFlag("--blocks");
				depBlocks = argument.substr(9);
				continue;
			}
			if (StringTools.startsWith(argument, "--file=")) {
				useCommandFlag("--file");
				if (commentsAddCommand)
					commentFile = argument.substr(7);
				else if (createCommand)
					createMarkdownFile = argument.substr(7);
				else if (noteCommand) {
					noteFile = argument.substr(7);
					noteFileSet = true;
				} else
					depFile = argument.substr(7);
				continue;
			}
			if (StringTools.startsWith(argument, "--graph=")) {
				useCommandFlag("--graph");
				createGraphFile = argument.substr(8);
				continue;
			}
			if (StringTools.startsWith(argument, "--description=")) {
				useCommandFlag("--description");
				final val = argument.substr(14);
				createDescription = val;
				createDescriptionSet = true;
				markCreateSingleIssueFlag("description");
				updateDescription = val;
				updateDescriptionSet = true;
				todoDescription = val;
				continue;
			}
			if (StringTools.startsWith(argument, "--body=")) {
				useCommandFlag("--body");
				final val = argument.substr(7);
				createBody = val;
				createBodySet = true;
				markCreateSingleIssueFlag("body");
				updateBody = val;
				updateBodySet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--message=")) {
				useCommandFlag("--message");
				final val = argument.substr(10);
				if (doltCommitCommand || vcCommitCommand) {
					doltMessage = val;
					vcMessage = val;
				} else if (closeCommand) {
					closeMessage = val;
				} else {
					createMessage = val;
					createMessageSet = true;
					markCreateSingleIssueFlag("message");
					updateMessage = val;
					updateMessageSet = true;
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--body-file=")) {
				useCommandFlag("--body-file");
				final val = argument.substr(12);
				createBodyFile = val;
				createBodyFileSet = true;
				markCreateSingleIssueFlag("body-file");
				updateBodyFile = val;
				updateBodyFileSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--description-file=")) {
				useCommandFlag("--description-file");
				final val = argument.substr(19);
				createDescriptionFile = val;
				createDescriptionFileSet = true;
				markCreateSingleIssueFlag("description-file");
				updateDescriptionFile = val;
				updateDescriptionFileSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--design=")) {
				useCommandFlag("--design");
				final val = argument.substr(9);
				createDesign = val;
				createDesignSet = true;
				markCreateSingleIssueFlag("design");
				updateDesign = val;
				updateDesignSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--design-file=")) {
				useCommandFlag("--design-file");
				final val = argument.substr(14);
				createDesignFile = val;
				createDesignFileSet = true;
				markCreateSingleIssueFlag("design-file");
				updateDesignFile = val;
				updateDesignFileSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--acceptance=")) {
				useCommandFlag("--acceptance");
				final val = argument.substr(13);
				createAcceptance = val;
				markCreateSingleIssueFlag("acceptance");
				updateAcceptance = val;
				updateAcceptanceSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--notes=")) {
				useCommandFlag("--notes");
				final val = argument.substr(8);
				createNotes = val;
				markCreateSingleIssueFlag("notes");
				updateNotes = val;
				updateNotesSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--append-notes=")) {
				useCommandFlag("--append-notes");
				final val = argument.substr(15);
				createAppendNotes = val;
				markCreateSingleIssueFlag("append-notes");
				updateAppendNotes = val;
				updateAppendNotesSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--spec-id=")) {
				useCommandFlag("--spec-id");
				final val = argument.substr(10);
				createSpecId = val;
				markCreateSingleIssueFlag("spec-id");
				updateSpecId = val;
				updateSpecIdSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--labels=")) {
				useCommandFlag("--labels");
				addCommaSeparated(listLabels, argument.substr(9));
				markCreateSingleIssueFlag("labels");
				continue;
			}
			if (StringTools.startsWith(argument, "--skills=")) {
				useCommandFlag("--skills");
				createSkills = argument.substr(9);
				markCreateSingleIssueFlag("skills");
				continue;
			}
			if (StringTools.startsWith(argument, "--context=")) {
				useCommandFlag("--context");
				createContext = argument.substr(10);
				markCreateSingleIssueFlag("context");
				continue;
			}
			if (StringTools.startsWith(argument, "--waits-for=")) {
				useCommandFlag("--waits-for");
				createWaitsFor = argument.substr(12);
				markCreateSingleIssueFlag("waits-for");
				continue;
			}
			if (StringTools.startsWith(argument, "--waits-for-gate=")) {
				useCommandFlag("--waits-for-gate");
				createWaitsForGate = argument.substr(17);
				createWaitsForGateSet = true;
				markCreateSingleIssueFlag("waits-for-gate");
				continue;
			}
			if (StringTools.startsWith(argument, "--repo=")) {
				useCommandFlag("--repo");
				createRepo = argument.substr(7);
				createRepoSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--estimate=")) {
				useCommandFlag("--estimate");
				readIntegerValue(EstimateFlag, "--estimate", argument.substr(11));
				continue;
			}
			if (StringTools.startsWith(argument, "--storage-class=")) {
				useCommandFlag("--storage-class");
				createStorageClass = argument.substr(16);
				continue;
			}
			if (StringTools.startsWith(argument, "--event-category=")) {
				useCommandFlag("--event-category");
				createEventCategory = argument.substr(17);
				markCreateSingleIssueFlag("event-category");
				continue;
			}
			if (StringTools.startsWith(argument, "--event-actor=")) {
				useCommandFlag("--event-actor");
				createEventActor = argument.substr(14);
				markCreateSingleIssueFlag("event-actor");
				continue;
			}
			if (StringTools.startsWith(argument, "--event-target=")) {
				useCommandFlag("--event-target");
				createEventTarget = argument.substr(15);
				markCreateSingleIssueFlag("event-target");
				continue;
			}
			if (StringTools.startsWith(argument, "--event-payload=")) {
				useCommandFlag("--event-payload");
				createEventPayload = argument.substr(16);
				markCreateSingleIssueFlag("event-payload");
				continue;
			}
			if (StringTools.startsWith(argument, "--due=")) {
				useCommandFlag("--due");
				final val = argument.substr(6);
				createDue = val;
				markCreateSingleIssueFlag("due");
				updateDue = val;
				updateDueSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--defer=")) {
				useCommandFlag("--defer");
				final val = argument.substr(8);
				createDefer = val;
				markCreateSingleIssueFlag("defer");
				updateDefer = val;
				updateDeferSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--metadata=")) {
				useCommandFlag("--metadata");
				final val = argument.substr(11);
				createMetadata = val;
				createMetadataSet = true;
				markCreateSingleIssueFlag("metadata");
				updateMetadataRaw = val;
				updateMetadataSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--prefix=")) {
				useCommandFlag("--prefix");
				initPrefix = argument.substr(9);
				initPrefixSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--agents-template=")) {
				useCommandFlag("--agents-template");
				initAgentsTemplate = argument.substr(18);
				continue;
			}
			if (StringTools.startsWith(argument, "--agents-profile=")) {
				useCommandFlag("--agents-profile");
				initAgentsProfile = argument.substr(17);
				continue;
			}
			if (StringTools.startsWith(argument, "--agents-file=")) {
				useCommandFlag("--agents-file");
				initAgentsFile = argument.substr(14);
				continue;
			}
			if (StringTools.startsWith(argument, "--role=")) {
				useCommandFlag("--role");
				initRole = argument.substr(7);
				continue;
			}
			if (StringTools.startsWith(argument, "--backend=")) {
				useCommandFlag("--backend");
				initBackend = argument.substr(10);
				continue;
			}
			if (StringTools.startsWith(argument, "--destroy-token=")) {
				useCommandFlag("--destroy-token");
				initDestroyToken = argument.substr(16);
				continue;
			}
			if (StringTools.startsWith(argument, "--remote=")) {
				useCommandFlag("--remote");
				final val = argument.substr(9);
				initRemote = val;
				initRemoteSet = true;
				doltRemote = val;
				syncRemote = val;
				continue;
			}
			if (StringTools.startsWith(argument, "--attempts=")) {
				useCommandFlag("--attempts");
				readIntegerValue(AttemptsFlag, "--attempts", argument.substr(11));
				continue;
			}
			if (StringTools.startsWith(argument, "--strategy=")) {
				useCommandFlag("--strategy");
				final val = argument.substr(11);
				doltStrategy = val;
				vcStrategy = val;
				conflictsStrategy = val;
				continue;
			}
			if (StringTools.startsWith(argument, "--table=")) {
				useCommandFlag("--table");
				conflictsTable = argument.substr(8);
				continue;
			}
			if (StringTools.startsWith(argument, "--holder=")) {
				useCommandFlag("--holder");
				mergeSlotHolder = argument.substr(9);
				continue;
			}
			if (StringTools.startsWith(argument, "--server-host=")) {
				useCommandFlag("--server-host");
				initServerHost = argument.substr(14);
				continue;
			}
			if (StringTools.startsWith(argument, "--server-port=")) {
				useCommandFlag("--server-port");
				readIntegerValue(ServerPortFlag, "--server-port", argument.substr(14));
				continue;
			}
			if (StringTools.startsWith(argument, "--orchestrator-duplicates-threshold=")) {
				useCommandFlag("--orchestrator-duplicates-threshold");
				readIntegerValue(DoctorDuplicatesThresholdFlag, "--orchestrator-duplicates-threshold", argument.substr(36));
				continue;
			}
			if (StringTools.startsWith(argument, "--migration=")) {
				useCommandFlag("--migration");
				doctorMigration = argument.substr(12);
				continue;
			}
			if (StringTools.startsWith(argument, "--check=")) {
				useCommandFlag("--check");
				doctorCheck = argument.substr(8);
				continue;
			}
			if (StringTools.startsWith(argument, "--server-socket=")) {
				useCommandFlag("--server-socket");
				initServerSocket = argument.substr(16);
				initServerSocketSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--server-user=")) {
				useCommandFlag("--server-user");
				initServerUser = argument.substr(14);
				continue;
			}
			if (StringTools.startsWith(argument, "--pg-url=")
				|| StringTools.startsWith(argument, "--pg-schema=")
				|| StringTools.startsWith(argument, "--mysql-url=")
				|| StringTools.startsWith(argument, "--mysql-database=")
				|| StringTools.startsWith(argument, "--sqlite-path=")) {
				final sep = argument.indexOf("=");
				final flag = argument.substr(0, sep);
				useCommandFlag(flag);
				initRemovedBackendFlags.set(flag.substr(2), argument.substr(sep + 1));
				continue;
			}
			if (StringTools.startsWith(argument, "--proxied-server-config-path=")
				|| StringTools.startsWith(argument, "--proxied-server-log-path=")
				|| StringTools.startsWith(argument, "--proxied-server-root-path=")
				|| StringTools.startsWith(argument, "--proxied-server-port=")
				|| StringTools.startsWith(argument, "--proxied-server-idle-timeout=")
				|| StringTools.startsWith(argument, "--proxied-server-external-host=")
				|| StringTools.startsWith(argument, "--proxied-server-external-port=")
				|| StringTools.startsWith(argument, "--proxied-server-external-socket-path=")
				|| StringTools.startsWith(argument, "--proxied-server-external-user=")
				|| StringTools.startsWith(argument, "--proxied-server-external-tls-ca-cert-path=")
				|| StringTools.startsWith(argument, "--proxied-server-external-tls-cert-path=")
				|| StringTools.startsWith(argument, "--proxied-server-external-tls-key-path=")
				|| StringTools.startsWith(argument, "--proxied-server-external-tls-server-name=")
				|| StringTools.startsWith(argument, "--proxied-server-external-keep-alive=")) {
				final sep = argument.indexOf("=");
				final flag = argument.substr(0, sep);
				useCommandFlag(flag);
				if (initProxiedServerFlagUsed == "")
					initProxiedServerFlagUsed = flag;
				continue;
			}
			if (StringTools.startsWith(argument, "--method=")) {
				useCommandFlag("--method");
				findDuplicatesMethod = argument.substr(9);
				continue;
			}
			if (StringTools.startsWith(argument, "--model=")) {
				useCommandFlag("--model");
				findDuplicatesModel = argument.substr(8);
				continue;
			}
			if (StringTools.startsWith(argument, "--silent=")
				|| StringTools.startsWith(argument, "--dry-run=")
				|| StringTools.startsWith(argument, "--repair=")
				|| StringTools.startsWith(argument, "--auto-merge=")
				|| StringTools.startsWith(argument, "--force=")
				|| StringTools.startsWith(argument, "--validate=")
				|| StringTools.startsWith(argument, "--no-inherit-labels=")
				|| StringTools.startsWith(argument, "--ephemeral=")
				|| StringTools.startsWith(argument, "--persistent=")
				|| StringTools.startsWith(argument, "--no-history=")
				|| StringTools.startsWith(argument, "--history=")
				|| StringTools.startsWith(argument, "--stdin=")
				|| StringTools.startsWith(argument, "--allow-empty-description=")
				|| StringTools.startsWith(argument, "--shared=")
				|| StringTools.startsWith(argument, "--chain=")
				|| StringTools.startsWith(argument, "--beads=")
				|| StringTools.startsWith(argument, "--stealth=")
				|| StringTools.startsWith(argument, "--setup-exclude=")
				|| StringTools.startsWith(argument, "--skip-hooks=")
				|| StringTools.startsWith(argument, "--skip-agents=")
				|| StringTools.startsWith(argument, "--non-interactive=")
				|| StringTools.startsWith(argument, "--from-jsonl=")
				|| StringTools.startsWith(argument, "--init-if-missing=")
				|| StringTools.startsWith(argument, "--reinit-local=")
				|| StringTools.startsWith(argument, "--discard-remote=")
				|| StringTools.startsWith(argument, "--contributor=")
				|| StringTools.startsWith(argument, "--team=")
				|| StringTools.startsWith(argument, "--server=")
				|| StringTools.startsWith(argument, "--server-tls=")
				|| StringTools.startsWith(argument, "--shared-server=")
				|| StringTools.startsWith(argument, "--external=")
				|| StringTools.startsWith(argument, "--debug=")
				|| StringTools.startsWith(argument, "--proxied-server=")
				|| StringTools.startsWith(argument, "--team-server=")
				|| StringTools.startsWith(argument, "--proxied-server-external-tls=")
				|| StringTools.startsWith(argument, "--proxied-server-external-tls-skip-verify=")
				|| StringTools.startsWith(argument, "--yes=")
				|| StringTools.startsWith(argument, "--any-replica=")
				|| StringTools.startsWith(argument, "--full=")
				|| StringTools.startsWith(argument, "--mcp=")
				|| StringTools.startsWith(argument, "--export=")
				|| StringTools.startsWith(argument, "--memories-only=")
				|| StringTools.startsWith(argument, "--hook-json=")
				|| StringTools.startsWith(argument, "--auto=")
				|| StringTools.startsWith(argument, "--cascade=")
				|| StringTools.startsWith(argument, "--eligible-only=")
				|| StringTools.startsWith(argument, "--ignore-references=")
				|| StringTools.startsWith(argument, "--skip-decay=")
				|| StringTools.startsWith(argument, "--skip-dolt=")
				|| StringTools.startsWith(argument, "--dolt=")
				|| StringTools.startsWith(argument, "--stats=")
				|| StringTools.startsWith(argument, "--analyze=")
				|| StringTools.startsWith(argument, "--apply=")
				|| StringTools.startsWith(argument, "--interactive=")
				|| StringTools.startsWith(argument, "--fix-child-parent=")
				|| StringTools.startsWith(argument, "--orchestrator=")
				|| StringTools.startsWith(argument, "--agent=")
				|| StringTools.startsWith(argument, "--perf=")
				|| StringTools.startsWith(argument, "--check-health=")
				|| StringTools.startsWith(argument, "--clean=")
				|| StringTools.startsWith(argument, "--deep=")
				|| StringTools.startsWith(argument, "--no-adopt=")
				|| StringTools.startsWith(argument, "--allow-git-origin=")
				|| StringTools.startsWith(argument, "--purge-dropped=")
				|| StringTools.startsWith(argument, "--all-fields=")
				|| StringTools.startsWith(argument, "--ours=")
				|| StringTools.startsWith(argument, "--theirs=")
				|| StringTools.startsWith(argument, "--no-commit=")
				|| StringTools.startsWith(argument, "--conclude=")
				|| StringTools.startsWith(argument, "--wait=")
				|| StringTools.startsWith(argument, "--update-repo-id=")
				|| StringTools.startsWith(argument, "--inspect=")
				|| StringTools.startsWith(argument, "--update-config=")
				|| StringTools.startsWith(argument, "--allow-non-loopback=")
				|| StringTools.startsWith(argument, "--insecure-no-auth=")) {
				final sep = argument.indexOf("=");
				final flag = argument.substr(0, sep);
				useCommandFlag(flag);
				if (flag == "--force") {
					claimForceSet = true;
					updateForceSet = true;
				}
				if (flag == "--stdin") {
					updateStdinSet = true;
					noteStdinSet = true;
				}
				final value = booleanValue(flag, argument.substr(sep + 1));
				if (value == null)
					continue;
				final enabled:Bool = value;
				switch flag {
					case "--silent":
						createSilent = enabled;
					case "--dry-run":
						createDryRun = enabled;
						importDryRun = enabled;
						bootstrapDryRun = enabled;
						rulesDryRun = enabled;
						deleteDryRun = enabled;
						epicDryRun = enabled;
						renamePrefixDryRun = enabled;
						duplicatesDryRun = enabled;
						maintenanceDryRun = enabled;
						doctorDryRun = enabled;
						doltCleanDryRun = enabled;
						migrateDryRun = enabled;
					case "--repair":
						renamePrefixRepair = enabled;
					case "--auto-merge":
						duplicatesAutoMerge = enabled;
					case "--force":
						createForce = enabled;
						createForceSet = true;
						closeForce = enabled;
						claimForce = enabled;
						assignForce = enabled;
						updateForce = enabled;
						updateForceSet = true;
						hooksInstallForce = enabled;
						initForce = enabled;
						backupRestoreForce = enabled;
						resetForce = enabled;
						deleteForce = enabled;
						maintenanceForce = enabled;
						doltForce = enabled;
						migrateForce = enabled;
					case "--cascade":
						deleteCascade = enabled;
						maintenanceCascade = enabled;
					case "--eligible-only":
						epicEligibleOnly = enabled;
					case "--stealth":
						initStealth = enabled;
						primeStealth = enabled;
					case "--full":
						primeFull = enabled;
					case "--mcp":
						primeMcp = enabled;
					case "--export":
						primeExport = enabled;
					case "--memories-only":
						primeMemoriesOnly = enabled;
					case "--hook-json":
						primeHookJson = enabled;
					case "--auto":
						rulesAuto = enabled;
						maintenanceAuto = enabled;
					case "--setup-exclude":
						initSetupExclude = enabled;
					case "--skip-hooks":
						initSkipHooks = enabled;
					case "--skip-agents":
						initSkipAgents = enabled;
					case "--non-interactive":
						initNonInteractive = enabled;
						bootstrapNonInteractive = enabled;
					case "--from-jsonl":
						initFromJsonl = enabled;
					case "--init-if-missing":
						initIfMissing = enabled;
					case "--reinit-local":
						initReinitLocal = enabled;
					case "--discard-remote":
						initDiscardRemote = enabled;
					case "--contributor":
						initContributor = enabled;
					case "--team":
						initTeam = enabled;
					case "--server":
						initServer = enabled;
						doctorServer = enabled;
					case "--server-tls":
						initServerTls = enabled;
					case "--shared-server":
						initSharedServer = enabled;
					case "--external":
						initExternal = enabled;
					case "--debug":
						initDebug = enabled;
					case "--proxied-server":
						initProxiedServer = enabled;
					case "--team-server":
						initTeamServer = enabled;
					case "--proxied-server-external-tls" | "--proxied-server-external-tls-skip-verify":
						if (enabled && initProxiedServerFlagUsed == "")
							initProxiedServerFlagUsed = flag;
					case "--yes":
						bootstrapYes = enabled;
						doctorYes = enabled;
						doltYes = enabled;
						syncYes = enabled;
						migrateYes = enabled;
					case "--update-repo-id":
						migrateUpdateRepoId = enabled;
					case "--inspect":
						migrateInspect = enabled;
					case "--update-config":
						doltUpdateConfig = enabled;
					case "--allow-non-loopback":
						serveAllowNonLoopback = enabled;
					case "--insecure-no-auth":
						serveInsecureNoAuth = enabled;
					case "--any-replica":
						reclaimAnyReplica = enabled;
					case "--interactive":
						doctorInteractive = enabled;
					case "--fix-child-parent":
						doctorFixChildParent = enabled;
					case "--orchestrator":
						doctorOrchestrator = enabled;
					case "--agent":
						doctorAgent = enabled;
					case "--perf":
						doctorPerf = enabled;
					case "--check-health":
						doctorCheckHealth = enabled;
					case "--clean":
						doctorClean = enabled;
					case "--deep":
						doctorDeep = enabled;
					case "--no-adopt":
						doltNoAdopt = enabled;
						syncNoAdopt = enabled;
					case "--allow-git-origin":
						doltAllowGitOrigin = enabled;
					case "--purge-dropped":
						doltCleanPurgeDropped = enabled;
					case "--all-fields":
						conflictsAllFields = enabled;
					case "--ours":
						conflictsOurs = enabled;
					case "--theirs":
						conflictsTheirs = enabled;
					case "--no-commit":
						conflictsNoCommit = enabled;
					case "--conclude":
						conflictsConclude = enabled;
					case "--wait":
						mergeSlotWait = enabled;
					case "--shared":
						hooksInstallShared = enabled;
					case "--chain":
						hooksInstallChain = enabled;
					case "--beads":
						hooksInstallBeads = enabled;
					case "--ignore-references":
						maintenanceIgnoreReferences = enabled;
					case "--skip-decay":
						maintenanceSkipDecay = enabled;
					case "--skip-dolt":
						maintenanceSkipDolt = enabled;
					case "--dolt":
						maintenanceDolt = enabled;
					case "--stats":
						maintenanceStats = enabled;
					case "--analyze":
						maintenanceAnalyze = enabled;
					case "--apply":
						maintenanceApply = enabled;
					case "--validate":
						createValidate = enabled;
					case "--no-inherit-labels":
						createNoInheritLabels = enabled;
						markCreateSingleIssueFlag("no-inherit-labels");
					case "--ephemeral":
						createEphemeral = enabled;
						updateEphemeral = enabled;
						maintenanceEphemeral = enabled;
					case "--persistent":
						updatePersistent = enabled;
					case "--no-history":
						createNoHistory = enabled;
						updateNoHistory = enabled;
					case "--history":
						updateHistory = enabled;
					case "--stdin":
						createStdin = enabled;
						markCreateSingleIssueFlag("stdin");
						updateStdin = enabled;
						updateStdinSet = true;
						noteStdin = enabled;
						noteStdinSet = true;
						vcStdin = enabled;
					case "--allow-empty-description":
						createAllowEmptyDescription = enabled;
						markCreateSingleIssueFlag("allow-empty-description");
						updateAllowEmptyDescription = enabled;
					case _:
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--no-cycle-check=")) {
				useCommandFlag("--no-cycle-check");
				final value = booleanValue("--no-cycle-check", argument.substr(17));
				if (value != null)
					depNoCycleCheck = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--reason=")) {
				useCommandFlag("--reason");
				final val = argument.substr(9);
				if (deferCommand) {
					deferReason = val;
					deferReasonSet = true;
				} else if (unclaimCommand)
					unclaimReason = val;
				else if (todoDoneCommand)
					todoReason = val;
				else if (promoteCommand)
					promoteReason = val;
				else if (epicCloseEligibleCommand)
					epicReason = val;
				else if (closeCommand)
					closeReasons.push(val);
				else
					reopenReason = val;
				continue;
			}
			if (StringTools.startsWith(argument, "--until=")) {
				useCommandFlag("--until");
				deferUntil = argument.substr(8);
				continue;
			}
			if (StringTools.startsWith(argument, "--resolution=")) {
				useCommandFlag("--resolution");
				closeResolution = argument.substr(13);
				continue;
			}
			if (StringTools.startsWith(argument, "--comment=")) {
				useCommandFlag("--comment");
				closeComment = argument.substr(10);
				continue;
			}
			if (StringTools.startsWith(argument, "--reason-file=")) {
				useCommandFlag("--reason-file");
				closeReasonFileSet = true;
				closeReasonFilePath = argument.substr(14);
				continue;
			}
			if (StringTools.startsWith(argument, "--session=")) {
				useCommandFlag("--session");
				final val = argument.substr(10);
				closeSession = val;
				updateSession = val;
				updateSessionSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--continue=")) {
				useCommandFlag("--continue");
				final value = booleanValue("--continue", argument.substr(11));
				if (value != null)
					closeContinue = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--no-auto=")) {
				useCommandFlag("--no-auto");
				final value = booleanValue("--no-auto", argument.substr(10));
				if (value != null)
					closeNoAuto = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--suggest-next=")) {
				useCommandFlag("--suggest-next");
				final value = booleanValue("--suggest-next", argument.substr(15));
				if (value != null)
					closeSuggestNext = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--claim-next=")) {
				useCommandFlag("--claim-next");
				final value = booleanValue("--claim-next", argument.substr(13));
				if (value != null)
					closeClaimNext = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--priority=")) {
				useCommandFlag("--priority");
				readIntegerValue(PriorityFlag, "--priority", argument.substr(11));
				markCreateSingleIssueFlag("priority");
				continue;
			}
			if (StringTools.startsWith(argument, "--limit=")) {
				useCommandFlag("--limit");
				readIntegerValue(LimitFlag, "--limit", argument.substr(8));
				continue;
			}
			if (StringTools.startsWith(argument, "--sort=")) {
				useCommandFlag("--sort");
				listSort = argument.substr(7);
				continue;
			}
			if (StringTools.startsWith(argument, "--title=")) {
				useCommandFlag("--title");
				listTitle = argument.substr(8);
				markCreateSingleIssueFlag("title");
				updateTitleSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--spec=")) {
				useCommandFlag("--spec");
				listSpec = argument.substr(7);
				continue;
			}
			if (StringTools.startsWith(argument, "--label=")) {
				useCommandFlag("--label");
				if (reclaimCommand) {
					reclaimLabelsSet = true;
					appendReclaimSlice("--label", "-l, --label", reclaimLabels, argument.substr(8));
				} else {
					addCommaSeparated(listLabels, argument.substr(8));
					markCreateSingleIssueFlag("label");
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--label-any=")) {
				useCommandFlag("--label-any");
				if (reclaimCommand) {
					reclaimLabelsAnySet = true;
					appendReclaimSlice("--label-any", "--label-any", reclaimLabelsAny, argument.substr(12));
				} else {
					addCommaSeparated(listLabelsAny, argument.substr(12));
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--exclude-label=")) {
				useCommandFlag("--exclude-label");
				if (reclaimCommand) {
					reclaimExcludeLabelsSet = true;
					appendReclaimSlice("--exclude-label", "--exclude-label", reclaimExcludeLabels, argument.substr(16));
				} else {
					addCommaSeparated(listExcludeLabels, argument.substr(16));
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--label-pattern=")) {
				useCommandFlag("--label-pattern");
				listLabelPattern = argument.substr(16);
				continue;
			}
			if (StringTools.startsWith(argument, "--label-regex=")) {
				useCommandFlag("--label-regex");
				listLabelRegex = argument.substr(14);
				continue;
			}
			if (StringTools.startsWith(argument, "--title-contains=")) {
				useCommandFlag("--title-contains");
				listTitleContains = argument.substr(17);
				continue;
			}
			if (StringTools.startsWith(argument, "--desc-contains=")) {
				useCommandFlag("--desc-contains");
				listDescriptionContains = argument.substr(16);
				continue;
			}
			if (StringTools.startsWith(argument, "--notes-contains=")) {
				useCommandFlag("--notes-contains");
				listNotesContains = argument.substr(17);
				continue;
			}
			if (StringTools.startsWith(argument, "--external-contains=")) {
				useCommandFlag("--external-contains");
				listExternalContains = argument.substr(20);
				continue;
			}
			if (StringTools.startsWith(argument, "--external-ref=")) {
				useCommandFlag("--external-ref");
				listExternalRef = argument.substr(15);
				markCreateSingleIssueFlag("external-ref");
				updateExternalRefSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--priority-min=")) {
				useCommandFlag("--priority-min");
				readIntegerValue(PriorityMinFlag, "--priority-min", argument.substr(15));
				continue;
			}
			if (StringTools.startsWith(argument, "--priority-max=")) {
				useCommandFlag("--priority-max");
				readIntegerValue(PriorityMaxFlag, "--priority-max", argument.substr(15));
				continue;
			}
			if (StringTools.startsWith(argument, "--exclude-type=")) {
				useCommandFlag("--exclude-type");
				addCommaSeparated(listExcludeTypes, argument.substr(15));
				continue;
			}
			if (StringTools.startsWith(argument, "--parent=")) {
				useCommandFlag("--parent");
				listParent = argument.substr(9);
				markCreateSingleIssueFlag("parent");
				updateParentSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--mol-type=")) {
				useCommandFlag("--mol-type");
				listMoleculeTypeRaw = argument.substr(11);
				createMolTypeSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--mol=")) {
				useCommandFlag("--mol");
				readyMolecule = argument.substr(6);
				continue;
			}
			if (StringTools.startsWith(argument, "--wisp-type=")) {
				useCommandFlag("--wisp-type");
				listWispTypeRaw = argument.substr(12);
				markCreateSingleIssueFlag("wisp-type");
				continue;
			}
			if (StringTools.startsWith(argument, "--metadata-field=")) {
				useCommandFlag("--metadata-field");
				listMetadataFieldsRaw.push(argument.substr(17));
				continue;
			}
			if (StringTools.startsWith(argument, "--has-metadata-key=")) {
				useCommandFlag("--has-metadata-key");
				listHasMetadataKeyRaw = argument.substr(19);
				continue;
			}
			if (StringTools.startsWith(argument, "--offset=")) {
				useCommandFlag("--offset");
				readIntegerValue(OffsetFlag, "--offset", argument.substr(9));
				continue;
			}
			if (StringTools.startsWith(argument, "--max-rows=")) {
				useCommandFlag("--max-rows");
				readIntegerValue(MaxRowsFlag, "--max-rows", argument.substr(11));
				continue;
			}
			if (StringTools.startsWith(argument, "--max-depth=")) {
				useCommandFlag("--max-depth");
				readIntegerValue(MaxDepthFlag, "--max-depth", argument.substr(12));
				continue;
			}
			if (StringTools.startsWith(argument, "--show-all-paths=")) {
				useCommandFlag("--show-all-paths");
				booleanValue("--show-all-paths", argument.substr(17));
				continue;
			}
			final graphFlag = argument.indexOf("=") > 0 ? argument.substr(0, argument.indexOf("=")) : "";
			if (isGraphViewFlag(graphFlag)) {
				useCommandFlag(graphFlag);
				final value = booleanValue(graphFlag, argument.substr(graphFlag.length + 1));
				if (value != null)
					graphViews.set(graphFlag, value);
				continue;
			}
			if (StringTools.startsWith(argument, "--deps=")) {
				useCommandFlag("--deps");
				if (createCommand) {
					addCommaSeparated(createDeps, argument.substr(7));
					markCreateSingleIssueFlag("deps");
				} else {
					listDepsMode = argument.substr(7);
				}
				continue;
			}
			final equalsIndex = argument.indexOf("=");
			if (equalsIndex > 0) {
				final flag = argument.substr(0, equalsIndex);
				if (countGroupFlag(flag) != null) {
					useCommandFlag(flag);
					final value = booleanValue(flag, argument.substr(equalsIndex + 1));
					if (value != null)
						setCountGroupFlag(flag, value);
					continue;
				}
				switch listTimeField(flag) {
					case null:
					case field:
						useCommandFlag(flag);
						listTimeRaw.set(listTimeFlag(field), argument.substr(equalsIndex + 1));
						continue;
				}
				if (isListBooleanFlag(flag)) {
					useCommandFlag(flag);
					final value = booleanValue(flag, argument.substr(equalsIndex + 1));
					if (value == null)
						continue;
					final enabled:Bool = value;
					switch flag {
						case "--all":
							listAll = enabled;
							conflictsAll = enabled;
						case "--reverse":
							listReverse = enabled;
						case "--ready":
							listReady = enabled;
						case "--no-assignee":
							listNoAssignee = enabled;
						case "--no-labels":
							listNoLabels = enabled;
						case "--empty-description":
							listEmptyDescription = enabled;
						case "--skip-labels":
							listSkipLabels = enabled;
						case "--brief":
							listBrief = enabled;
						case "--pinned":
							listPinned = enabled;
						case "--no-pinned":
							listNoPinned = enabled;
						case "--include-templates":
							listIncludeTemplates = enabled;
						case "--include-gates":
							listIncludeGates = enabled;
						case "--include-infra":
							listIncludeInfra = enabled;
						case "--no-parent":
							listNoParent = enabled;
						case "--deferred":
							listDeferred = enabled;
						case "--overdue":
							listOverdue = enabled;
						case "--flat":
							listFlat = enabled;
						case "--long":
							listLong = enabled;
							showLong = enabled;
						case "--tree":
							listTree = enabled;
						case "--pretty":
							listPretty = enabled;
							listPrettyChanged = true;
						case "--no-pager":
							listNoPager = enabled;
						case "--unassigned":
							readyUnassigned = enabled;
						case "--include-deferred":
							readyIncludeDeferred = enabled;
						case "--include-ephemeral":
							readyIncludeEphemeral = enabled;
						case "--plain":
							readyPlain = enabled;
						case "--claim":
							readyClaim = enabled;
							updateClaim = enabled;
						case "--gated":
							readyGated = enabled;
						case "--explain":
							readyExplain = enabled;
						case "--parse-only":
							queryParseOnly = enabled;
					}
					continue;
				}
			}
			if (StringTools.startsWith(argument, "--cpu-profile=")) {
				final value = booleanValue("--cpu-profile", argument.substr(14));
				if (value != null)
					cpuProfile = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--ignore-schema-skew=")) {
				final value = booleanValue("--ignore-schema-skew", argument.substr(21));
				if (value != null)
					ignoreSchemaSkew = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--global=")) {
				final value = booleanValue("--global", argument.substr(9));
				if (value != null)
					global = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--readonly=")) {
				final value = booleanValue("--readonly", argument.substr(11));
				if (value != null)
					readonly = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--schema=")
				|| StringTools.startsWith(argument, "--whats-new=")
				|| StringTools.startsWith(argument, "--thanks=")) {
				final flag = argument.substr(0, argument.indexOf("="));
				useCommandFlag(flag);
				final value = booleanValue(flag, argument.substr(argument.indexOf("=") + 1));
				if (value == null)
					continue;
				final enabled:Bool = value;
				switch flag {
					case "--schema":
						infoSchema = enabled;
					case "--whats-new":
						infoWhatsNew = enabled;
					case _:
						infoThanks = enabled;
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--no-color=")) {
				final value = booleanValue("--no-color", argument.substr(11));
				if (value != null)
					noColor = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--sandbox=")) {
				final value = booleanValue("--sandbox", argument.substr(10));
				if (value != null)
					sandbox = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--if-assignee=")) {
				useCommandFlag("--if-assignee");
				final val = argument.substr(14);
				claimIfAssignee = val;
				claimIfAssigneeSet = true;
				updateIfAssignee = val;
				updateIfAssigneeSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--if-status=")) {
				useCommandFlag("--if-status");
				final val = argument.substr(12);
				claimIfStatus = val;
				claimIfStatusSet = true;
				updateIfStatus = val;
				updateIfStatusSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--watch=")
				|| StringTools.startsWith(argument, "--thread=")
				|| StringTools.startsWith(argument, "--refs=")
				|| StringTools.startsWith(argument, "--children=")
				|| StringTools.startsWith(argument, "--include-dependents=")
				|| StringTools.startsWith(argument, "--include-comments=")
				|| StringTools.startsWith(argument, "--brief-deps=")) {
				final flag = argument.substr(0, argument.indexOf("="));
				useCommandFlag(flag);
				final value = booleanValue(flag, argument.substr(argument.indexOf("=") + 1));
				if (value == null)
					continue;
				final enabled:Bool = value;
				if (StringTools.startsWith(argument, "--watch="))
					watchMode = enabled;
				else if (StringTools.startsWith(argument, "--thread="))
					showThread = enabled;
				else if (StringTools.startsWith(argument, "--refs="))
					showRefs = enabled;
				else if (StringTools.startsWith(argument, "--children="))
					showChildren = enabled;
				else if (StringTools.startsWith(argument, "--include-dependents="))
					showIncludeDependents = enabled;
				else if (StringTools.startsWith(argument, "--include-comments="))
					showIncludeComments = enabled;
				else
					showBriefDependencies = enabled;
				continue;
			}
			if (StringTools.startsWith(argument, "--since=") || StringTools.startsWith(argument, "--before=")) {
				final separator = argument.indexOf("=");
				final flag = argument.substr(0, separator);
				useCommandFlag(flag);
				final value = readInt64Value(flag, argument.substr(separator + 1));
				if (value != null && flag == "--since")
					eventsSince = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--follow=")) {
				useCommandFlag("--follow");
				final value = booleanValue("--follow", argument.substr(9));
				if (value != null)
					eventsFollow = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--events=")) {
				useCommandFlag("--events");
				final value = booleanValue("--events", argument.substr(9));
				if (value != null)
					historyEvents = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--local-time=")) {
				useCommandFlag("--local-time");
				final value = booleanValue("--local-time", argument.substr(13));
				if (value != null)
					commentsLocalTime = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--author=")) {
				useCommandFlag("--author");
				commentAuthor = argument.substr(9);
				continue;
			}
			if (StringTools.startsWith(argument, "--acceptance-criteria=")) {
				useCommandFlag("--acceptance-criteria");
				updateAcceptanceCriteria = argument.substr(22);
				updateAcceptanceCriteriaSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--add-label=")) {
				useCommandFlag("--add-label");
				addCommaSeparated(updateAddLabels, argument.substr(12));
				updateAddLabelsSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--remove-label=")) {
				useCommandFlag("--remove-label");
				addCommaSeparated(updateRemoveLabels, argument.substr(15));
				updateRemoveLabelsSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--set-labels=")) {
				useCommandFlag("--set-labels");
				addCommaSeparated(updateSetLabels, argument.substr(13));
				updateSetLabelsSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--await-id=")) {
				useCommandFlag("--await-id");
				updateAwaitId = argument.substr(11);
				updateAwaitIdSet = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--set-metadata=")) {
				useCommandFlag("--set-metadata");
				updateSetMetadata.push(argument.substr(15));
				continue;
			}
			if (StringTools.startsWith(argument, "--unset-metadata=")) {
				useCommandFlag("--unset-metadata");
				updateUnsetMetadata.push(argument.substr(17));
				continue;
			}
			if (StringTools.startsWith(argument, "--output=")) {
				useCommandFlag("--output");
				if (doctorCommand)
					doctorOutput = argument.substr(9);
				else
					exportOutput = argument.substr(9);
				continue;
			}
			if (StringTools.startsWith(argument, "--exclude-owner=")) {
				useCommandFlag("--exclude-owner");
				exportExcludeOwners.push(argument.substr(16));
				continue;
			}
			if (StringTools.startsWith(argument, "--scrub=")) {
				useCommandFlag("--scrub");
				final value = booleanValue("--scrub", argument.substr(8));
				if (value != null)
					exportScrub = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--include-memories=")) {
				useCommandFlag("--include-memories");
				final value = booleanValue("--include-memories", argument.substr(19));
				if (value != null)
					exportIncludeMemories = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--no-memories=")) {
				useCommandFlag("--no-memories");
				final value = booleanValue("--no-memories", argument.substr(14));
				if (value != null) {
					exportNoMemories = value;
					primeNoMemories = value;
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--max-memories=")) {
				useCommandFlag("--max-memories");
				readIntegerValue(PrimeMaxMemoriesFlag, "--max-memories", argument.substr(15));
				continue;
			}
			if (StringTools.startsWith(argument, "--max-memory-chars=")) {
				useCommandFlag("--max-memory-chars");
				readIntegerValue(PrimeMaxMemoryCharsFlag, "--max-memory-chars", argument.substr(19));
				continue;
			}
			if (StringTools.startsWith(argument, "--path=")) {
				useCommandFlag("--path");
				rulesPath = argument.substr(7);
				continue;
			}
			if (StringTools.startsWith(argument, "--threshold=")) {
				useCommandFlag("--threshold");
				flagUses.push({typed: "--threshold", argument: flagArgument, check: Float64Argument(argument.substr(12))});
				continue;
			}
			if (StringTools.startsWith(argument, "--group=")) {
				useCommandFlag("--group");
				addCommaSeparated(rulesGroup, argument.substr(8));
				continue;
			}
			if (StringTools.startsWith(argument, "--addr=")) {
				useCommandFlag("--addr");
				serveAddr = argument.substr(7);
				continue;
			}
			if (StringTools.startsWith(argument, "--auth-token-file=")) {
				useCommandFlag("--auth-token-file");
				serveAuthTokenFile = argument.substr(18);
				serveAuthTokenFileExplicit = true;
				continue;
			}
			if (StringTools.startsWith(argument, "--allowed-host=")) {
				useCommandFlag("--allowed-host");
				serveAllowedHosts.push(argument.substr(15));
				continue;
			}
			if (StringTools.startsWith(argument, "--input=")) {
				useCommandFlag("--input");
				importInput = argument.substr(8);
				continue;
			}
			if (StringTools.startsWith(argument, "--dedup=")) {
				useCommandFlag("--dedup");
				final value = booleanValue("--dedup", argument.substr(8));
				if (value != null)
					importDedup = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--allow-stale=")) {
				useCommandFlag("--allow-stale");
				final value = booleanValue("--allow-stale", argument.substr(14));
				if (value != null)
					importAllowStale = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--verbose=")) {
				final value = booleanValue("--verbose", argument.substr(10));
				if (value != null) {
					if (exportCommand)
						exportVerbose = value;
					else if (doctorCommand)
						doctorVerbose = value;
					else
						verbose = value;
				}
				continue;
			}
			if (StringTools.startsWith(argument, "--quiet=")) {
				final value = booleanValue("--quiet", argument.substr(8));
				if (value != null)
					quiet = value;
				continue;
			}
			if (StringTools.startsWith(argument, "--version=")) {
				useCommandFlag("--version");
				final value = booleanValue("--version", argument.substr(10));
				if (value != null)
					versionFlag = value;
				continue;
			}
			switch argument {
				case "--help" | "-h":
					showHelp = true;
				case "--json":
					jsonFlagSet = true;
					jsonFlagValue = true;
				case "--schema":
					useCommandFlag(argument);
					infoSchema = true;
				case "--whats-new":
					useCommandFlag(argument);
					infoWhatsNew = true;
				case "--thanks":
					useCommandFlag(argument);
					infoThanks = true;
				case "--actor":
					expectedValue = Actor;
				case "-C":
					expectedValue = ShortDirectory;
				case "--directory":
					expectedValue = LongDirectory;
				case "--db":
					expectedValue = DatabasePath;
				case "--database":
					expectedValue = DatabaseName;
				case "--format":
					expectedValue = OutputFormat;
				case "--dolt-auto-commit":
					expectedValue = DoltAutoCommit;
				case "--global":
					global = true;
				case "--cpu-profile":
					cpuProfile = true;
				case "--mem-profile":
					expectedValue = MemProfile;
				case "--id":
					useCommandFlag(argument);
					expectedValue = reclaimCommand ? ReclaimId : IssueID;
				case "--by-status" | "--by-priority" | "--by-type" | "--by-assignee" | "--by-label":
					useCommandFlag(argument);
					setCountGroupFlag(argument, true);
				case "--status":
					useCommandFlag(argument);
					expectedValue = ListStatus;
				case "-s":
					useCommandFlag(argument);
					expectedValue = updateCommand ? ListStatus : ShortS;
				case "--assignee" | "-a":
					useCommandFlag(argument);
					if (argument == "-a" && queryCommand)
						listAll = true;
					else if (argument == "-a" && commentsAddCommand)
						expectedValue = CommentAuthor;
					else if (reclaimCommand)
						expectedValue = ReclaimAssignee(argument);
					else
						expectedValue = ListAssignee;
				case "--type" | "-t":
					useCommandFlag(argument);
					expectedValue = ListIssueType;
				case "--blocked-by":
					useCommandFlag(argument);
					expectedValue = DepBlockedBy;
				case "--depends-on":
					useCommandFlag(argument);
					expectedValue = DepDependsOn;
				case "--blocks" | "-b":
					useCommandFlag(argument);
					expectedValue = DepBlocks;
				case "--file":
					useCommandFlag(argument);
					expectedValue = commentsAddCommand ? CommentFile : (createCommand ? CreateMarkdownFile : (noteCommand ? NoteFile : DepFile));
				case "--graph":
					useCommandFlag(argument);
					expectedValue = CreateGraphFile;
				case "--description":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateDescription : (todoAddCommand ? TodoDescription : CreateDescription);
				case "--body":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateBody : CreateBody;
				case "--message" | "-m":
					useCommandFlag(argument);
					expectedValue = (doltCommitCommand || vcCommitCommand) ? DoltMessage : (closeCommand ? CloseMessage : (updateCommand ? UpdateMessage : CreateMessage));
				case "--body-file":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateBodyFile : CreateBodyFile;
				case "--description-file":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateDescriptionFile : CreateDescriptionFile;
				case "--design":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateDesign : CreateDesign;
				case "--design-file":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateDesignFile : CreateDesignFile;
				case "--acceptance":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateAcceptance : CreateAcceptance;
				case "--notes":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateNotes : CreateNotes;
				case "--append-notes":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateAppendNotes : CreateAppendNotes;
				case "--spec-id":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateSpecId : CreateSpecId;
				case "--labels":
					useCommandFlag(argument);
					markCreateSingleIssueFlag("labels");
					expectedValue = ListLabel;
				case "--skills":
					useCommandFlag(argument);
					expectedValue = CreateSkills;
				case "--context":
					useCommandFlag(argument);
					expectedValue = CreateContext;
				case "--waits-for":
					useCommandFlag(argument);
					expectedValue = CreateWaitsFor;
				case "--waits-for-gate":
					useCommandFlag(argument);
					expectedValue = CreateWaitsForGate;
				case "--repo":
					useCommandFlag(argument);
					expectedValue = CreateRepo;
				case "--estimate" | "-e":
					useCommandFlag(argument);
					expectedValue = IntegerValue(EstimateFlag, argument);
				case "--storage-class":
					useCommandFlag(argument);
					expectedValue = CreateStorageClass;
				case "--event-category":
					useCommandFlag(argument);
					expectedValue = CreateEventCategory;
				case "--event-actor":
					useCommandFlag(argument);
					expectedValue = CreateEventActor;
				case "--event-target":
					useCommandFlag(argument);
					expectedValue = CreateEventTarget;
				case "--event-payload":
					useCommandFlag(argument);
					expectedValue = CreateEventPayload;
				case "--due":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateDue : CreateDue;
				case "--defer":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateDefer : CreateDefer;
				case "--metadata":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateMetadata : CreateMetadata;
				case "--silent":
					useCommandFlag(argument);
					createSilent = true;
				case "--dry-run":
					useCommandFlag(argument);
					createDryRun = true;
					importDryRun = true;
					bootstrapDryRun = true;
					rulesDryRun = true;
					deleteDryRun = true;
					epicDryRun = true;
					renamePrefixDryRun = true;
					duplicatesDryRun = true;
					maintenanceDryRun = true;
					doctorDryRun = true;
					doltCleanDryRun = true;
					migrateDryRun = true;
				case "--repair":
					useCommandFlag(argument);
					renamePrefixRepair = true;
				case "--auto-merge":
					useCommandFlag(argument);
					duplicatesAutoMerge = true;
				case "--method":
					useCommandFlag(argument);
					expectedValue = FindDuplicatesMethod;
				case "--model":
					useCommandFlag(argument);
					expectedValue = FindDuplicatesModel;
				case "--force":
					useCommandFlag(argument);
					createForce = true;
					createForceSet = true;
					closeForce = true;
					claimForce = true;
					claimForceSet = true;
					assignForce = true;
					updateForce = true;
					updateForceSet = true;
					hooksInstallForce = true;
					initForce = true;
					backupRestoreForce = true;
					resetForce = true;
					deleteForce = true;
					maintenanceForce = true;
					doltForce = true;
					migrateForce = true;
				case "--update-repo-id":
					useCommandFlag(argument);
					migrateUpdateRepoId = true;
				case "--inspect":
					useCommandFlag(argument);
					migrateInspect = true;
				case "--update-config":
					useCommandFlag(argument);
					doltUpdateConfig = true;
				case "--addr":
					useCommandFlag(argument);
					expectedValue = ServeAddr;
				case "--allow-non-loopback":
					useCommandFlag(argument);
					serveAllowNonLoopback = true;
				case "--auth-token-file":
					useCommandFlag(argument);
					expectedValue = ServeAuthTokenFile;
				case "--insecure-no-auth":
					useCommandFlag(argument);
					serveInsecureNoAuth = true;
				case "--allowed-host":
					useCommandFlag(argument);
					expectedValue = ServeAllowedHost;
				case "--any-replica":
					useCommandFlag(argument);
					reclaimAnyReplica = true;
				case "--until":
					useCommandFlag(argument);
					expectedValue = DeferUntil;
				case "--older-than":
					useCommandFlag(argument);
					expectedValue = IntegerValue(OlderThanFlag, argument);
				case "--cascade":
					useCommandFlag(argument);
					deleteCascade = true;
					maintenanceCascade = true;
				case "--from-file":
					useCommandFlag(argument);
					expectedValue = DeleteFromFile;
				case "--of":
					useCommandFlag(argument);
					expectedValue = DuplicateOf;
				case "--with":
					useCommandFlag(argument);
					expectedValue = SupersedeWith;
				case "--eligible-only":
					useCommandFlag(argument);
					epicEligibleOnly = true;
				case "--shared":
					useCommandFlag(argument);
					hooksInstallShared = true;
				case "--chain":
					useCommandFlag(argument);
					hooksInstallChain = true;
				case "--beads":
					useCommandFlag(argument);
					hooksInstallBeads = true;
				case "--pattern":
					useCommandFlag(argument);
					expectedValue = MaintenancePattern;
				case "--ignore-references":
					useCommandFlag(argument);
					maintenanceIgnoreReferences = true;
				case "--skip-decay":
					useCommandFlag(argument);
					maintenanceSkipDecay = true;
				case "--skip-dolt":
					useCommandFlag(argument);
					maintenanceSkipDolt = true;
				case "--dolt":
					useCommandFlag(argument);
					maintenanceDolt = true;
				case "--tier":
					useCommandFlag(argument);
					expectedValue = IntegerValue(TierFlag, argument);
				case "--batch-size":
					useCommandFlag(argument);
					expectedValue = IntegerValue(BatchSizeFlag, argument);
				case "--workers":
					useCommandFlag(argument);
					expectedValue = IntegerValue(WorkersFlag, argument);
				case "--stats":
					useCommandFlag(argument);
					maintenanceStats = true;
				case "--analyze":
					useCommandFlag(argument);
					maintenanceAnalyze = true;
				case "--apply":
					useCommandFlag(argument);
					maintenanceApply = true;
				case "--auto":
					useCommandFlag(argument);
					rulesAuto = true;
					maintenanceAuto = true;
				case "--summary":
					useCommandFlag(argument);
					expectedValue = MaintenanceSummary;
				case "--validate":
					useCommandFlag(argument);
					createValidate = true;
				case "--no-inherit-labels":
					useCommandFlag(argument);
					createNoInheritLabels = true;
					markCreateSingleIssueFlag("no-inherit-labels");
				case "--ephemeral":
					useCommandFlag(argument);
					createEphemeral = true;
					updateEphemeral = true;
					maintenanceEphemeral = true;
				case "--persistent":
					useCommandFlag(argument);
					updatePersistent = true;
				case "--no-history":
					useCommandFlag(argument);
					createNoHistory = true;
					updateNoHistory = true;
				case "--history":
					useCommandFlag(argument);
					updateHistory = true;
				case "--stdin":
					useCommandFlag(argument);
					createStdin = true;
					updateStdin = true;
					updateStdinSet = true;
					noteStdin = true;
					noteStdinSet = true;
					vcStdin = true;
					markCreateSingleIssueFlag("stdin");
				case "--allow-empty-description":
					useCommandFlag(argument);
					createAllowEmptyDescription = true;
					updateAllowEmptyDescription = true;
					markCreateSingleIssueFlag("allow-empty-description");
				case "--no-cycle-check":
					useCommandFlag(argument);
					depNoCycleCheck = true;
				case "--priority" | "-p":
					useCommandFlag(argument);
					expectedValue = IntegerValue(PriorityFlag, argument);
				case "--limit" | "-n":
					useCommandFlag(argument);
					expectedValue = IntegerValue(LimitFlag, argument);
				case "--sort":
					useCommandFlag(argument);
					expectedValue = ListSort;
				case "--title":
					useCommandFlag(argument);
					expectedValue = ListTitle;
				case "--spec":
					useCommandFlag(argument);
					expectedValue = ListSpec;
				case "--label":
					useCommandFlag(argument);
					expectedValue = reclaimCommand ? ReclaimLabel("--label") : ListLabelAlias;
				case "-l":
					useCommandFlag(argument);
					expectedValue = reclaimCommand ? ReclaimLabel("-l") : ListLabel;
				case "--label-any":
					useCommandFlag(argument);
					expectedValue = reclaimCommand ? ReclaimLabelAny : ListLabelAny;
				case "--exclude-label":
					useCommandFlag(argument);
					expectedValue = reclaimCommand ? ReclaimExcludeLabel : ListExcludeLabel;
				case "--label-pattern":
					useCommandFlag(argument);
					expectedValue = ListLabelPattern;
				case "--label-regex":
					useCommandFlag(argument);
					expectedValue = ListLabelRegex;
				case "--title-contains":
					useCommandFlag(argument);
					expectedValue = ListTitleContains;
				case "--desc-contains":
					useCommandFlag(argument);
					expectedValue = ListDescriptionContains;
				case "--notes-contains":
					useCommandFlag(argument);
					expectedValue = ListNotesContains;
				case "--external-contains":
					useCommandFlag(argument);
					expectedValue = ListExternalContains;
				case "--external-ref":
					useCommandFlag(argument);
					expectedValue = ListExternalRef;
				case "--priority-min":
					useCommandFlag(argument);
					expectedValue = IntegerValue(PriorityMinFlag, argument);
				case "--priority-max":
					useCommandFlag(argument);
					expectedValue = IntegerValue(PriorityMaxFlag, argument);
				case "--exclude-type":
					useCommandFlag(argument);
					expectedValue = ListExcludeType;
				case "--parent":
					useCommandFlag(argument);
					expectedValue = ListParent;
				case "--mol-type":
					useCommandFlag(argument);
					expectedValue = ListMoleculeType;
				case "--mol":
					useCommandFlag(argument);
					expectedValue = ReadyMolecule;
				case "--wisp-type":
					useCommandFlag(argument);
					expectedValue = ListWispType;
				case "--metadata-field":
					useCommandFlag(argument);
					expectedValue = ListMetadataField;
				case "--query":
					useCommandFlag(argument);
					expectedValue = SearchQuery;
				case "--parse-only":
					useCommandFlag(argument);
					queryParseOnly = true;
				case "--days" | "-d":
					// -d is --description on `create`/`update`/`todo add`, --max-depth on `dep tree`, and --days on `stale`.
					useCommandFlag(argument);
					if (argument == "-d" && createCommand)
						expectedValue = CreateDescription;
					else if (argument == "-d" && updateCommand)
						expectedValue = UpdateDescription;
					else if (argument == "-d" && todoAddCommand)
						expectedValue = TodoDescription;
					else
						expectedValue = IntegerValue(DaysFlag, argument);
				case "--acceptance-criteria":
					useCommandFlag(argument);
					expectedValue = UpdateAcceptanceCriteria;
				case "--add-label":
					useCommandFlag(argument);
					expectedValue = UpdateAddLabel;
				case "--remove-label":
					useCommandFlag(argument);
					expectedValue = UpdateRemoveLabel;
				case "--set-labels":
					useCommandFlag(argument);
					expectedValue = UpdateSetLabels;
				case "--await-id":
					useCommandFlag(argument);
					expectedValue = UpdateAwaitId;
				case "--set-metadata":
					useCommandFlag(argument);
					expectedValue = UpdateSetMetadata;
				case "--unset-metadata":
					useCommandFlag(argument);
					expectedValue = UpdateUnsetMetadata;
				case "--max-depth":
					useCommandFlag(argument);
					expectedValue = IntegerValue(MaxDepthFlag, argument);
				case "--show-all-paths":
					// Deprecated upstream no-op: accepted and ignored.
					useCommandFlag(argument);
				case "--open" | "--dot" | "--html" | "--compact" | "--box":
					useCommandFlag(argument);
					graphViews.set(argument, true);
				case "--has-metadata-key":
					useCommandFlag(argument);
					expectedValue = ListHasMetadataKey;
				case "--created-after":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeCreatedAfter);
				case "--created-before":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeCreatedBefore);
				case "--updated-after":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeUpdatedAfter);
				case "--updated-before":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeUpdatedBefore);
				case "--closed-after":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeClosedAfter);
				case "--closed-before":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeClosedBefore);
				case "--defer-after":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeDeferAfter);
				case "--defer-before":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeDeferBefore);
				case "--due-after":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeDueAfter);
				case "--due-before":
					useCommandFlag(argument);
					expectedValue = ListTime(TimeDueBefore);
				case "--offset":
					useCommandFlag(argument);
					expectedValue = IntegerValue(OffsetFlag, argument);
				case "--max-rows":
					useCommandFlag(argument);
					expectedValue = IntegerValue(MaxRowsFlag, argument);
				case "--if-assignee":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateIfAssignee : IfAssignee;
				case "--if-status":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateIfStatus : IfStatus;
				case "--reverse" | "-r":
					useCommandFlag(argument);
					if (argument == "-r" && unclaimCommand)
						expectedValue = UnclaimReason;
					else if (argument == "-r" && promoteCommand)
						expectedValue = PromoteReason;
					else if (argument == "-r" && epicCloseEligibleCommand)
						expectedValue = EpicReason;
					else if (argument == "-r" && closeOrReopenCommand)
						expectedValue = CloseReason;
					else
						listReverse = true;
				case "--reason":
					useCommandFlag(argument);
					expectedValue = deferCommand ? DeferReason : (unclaimCommand ? UnclaimReason : (todoDoneCommand ? TodoReason : (promoteCommand ? PromoteReason : (epicCloseEligibleCommand ? EpicReason : CloseReason))));
				case "--resolution":
					useCommandFlag(argument);
					expectedValue = CloseResolution;
				case "--comment":
					useCommandFlag(argument);
					expectedValue = CloseComment;
				case "--reason-file":
					useCommandFlag(argument);
					expectedValue = CloseReasonFile;
				case "--session":
					useCommandFlag(argument);
					expectedValue = updateCommand ? UpdateSession : CloseSession;
				case "--continue":
					useCommandFlag(argument);
					closeContinue = true;
				case "--no-auto":
					useCommandFlag(argument);
					closeNoAuto = true;
				case "--suggest-next":
					useCommandFlag(argument);
					closeSuggestNext = true;
				case "--claim-next":
					useCommandFlag(argument);
					closeClaimNext = true;
				case "--ready":
					useCommandFlag(argument);
					listReady = true;
				case "--no-assignee":
					useCommandFlag(argument);
					listNoAssignee = true;
				case "--no-labels":
					useCommandFlag(argument);
					listNoLabels = true;
				case "--empty-description":
					useCommandFlag(argument);
					listEmptyDescription = true;
				case "--skip-labels":
					useCommandFlag(argument);
					listSkipLabels = true;
				case "--brief":
					useCommandFlag(argument);
					listBrief = true;
				case "--pinned":
					useCommandFlag(argument);
					listPinned = true;
				case "--no-pinned":
					useCommandFlag(argument);
					listNoPinned = true;
				case "--include-templates":
					useCommandFlag(argument);
					listIncludeTemplates = true;
				case "--include-gates":
					useCommandFlag(argument);
					listIncludeGates = true;
				case "--include-infra":
					useCommandFlag(argument);
					listIncludeInfra = true;
				case "--no-parent":
					useCommandFlag(argument);
					listNoParent = true;
				case "--deferred":
					useCommandFlag(argument);
					listDeferred = true;
				case "--overdue":
					useCommandFlag(argument);
					listOverdue = true;
				case "--flat":
					useCommandFlag(argument);
					listFlat = true;
				case "--long":
					useCommandFlag(argument);
					listLong = true;
					showLong = true;
				case "--tree":
					useCommandFlag(argument);
					listTree = true;
				case "--pretty":
					useCommandFlag(argument);
					listPretty = true;
					listPrettyChanged = true;
				case "--plain":
					useCommandFlag(argument);
					readyPlain = true;
				case "--unassigned" | "-u":
					useCommandFlag(argument);
					readyUnassigned = true;
				case "--include-deferred":
					useCommandFlag(argument);
					readyIncludeDeferred = true;
				case "--include-ephemeral":
					useCommandFlag(argument);
					readyIncludeEphemeral = true;
				case "--claim":
					useCommandFlag(argument);
					readyClaim = true;
					updateClaim = true;
				case "--gated":
					useCommandFlag(argument);
					readyGated = true;
				case "--explain":
					useCommandFlag(argument);
					readyExplain = true;
				case "--details":
					useCommandFlag(argument);
					orphansDetails = true;
				case "--sections":
					useCommandFlag(argument);
					typesSections = true;
				case "--fix" | "-f":
					useCommandFlag(argument);
					if (argument == "-f" && commentsAddCommand)
						expectedValue = CommentFile;
					else if (argument == "-f" && createCommand)
						expectedValue = CreateMarkdownFile;
					else {
						orphansFix = true;
						closeForce = true;
						deleteForce = true;
						maintenanceForce = true;
						if (argument == "--fix")
							doctorFix = true;
					}
				case "--author":
					useCommandFlag(argument);
					expectedValue = CommentAuthor;
				case "--no-pager":
					useCommandFlag(argument);
					listNoPager = true;
				case "--deps":
					useCommandFlag(argument);
					if (createCommand)
						expectedValue = CreateDeps;
					else
						listDepsMode = "scheduling";
				case "--direction":
					useCommandFlag(argument);
					depDirectionUsed = true;
					expectedValue = DepDirection;
				case "--source":
					useCommandFlag(argument);
					expectedValue = ConfigShowSource;
				case "--no-blocked":
					useCommandFlag(argument);
					statusSkipBlocked = true;
				case "--assigned":
					useCommandFlag(argument);
					statusAssigned = true;
				case "--short":
					useCommandFlag(argument);
					showShort = true;
				case "--current":
					useCommandFlag(argument);
					showCurrent = true;
				case "--watch" | "-w":
					useCommandFlag(argument);
					watchMode = true;
				case "--thread":
					useCommandFlag(argument);
					showThread = true;
				case "--refs":
					useCommandFlag(argument);
					showRefs = true;
				case "--children":
					useCommandFlag(argument);
					showChildren = true;
				case "--include-dependents":
					useCommandFlag(argument);
					showIncludeDependents = true;
				case "--include-comments":
					useCommandFlag(argument);
					showIncludeComments = true;
				case "--local-time":
					useCommandFlag(argument);
					commentsLocalTime = true;
				case "--events":
					useCommandFlag(argument);
					historyEvents = true;
				case "--since":
					useCommandFlag(argument);
					expectedValue = EventsSince;
				case "--before":
					useCommandFlag(argument);
					expectedValue = EventsBefore;
				case "--follow":
					useCommandFlag(argument);
					eventsFollow = true;
				case "--brief-deps":
					useCommandFlag(argument);
					showBriefDependencies = true;
				case "--all":
					useCommandFlag(argument);
					listAll = true;
					conflictsAll = true;
				case "--no-activity":
					// status's flag; recent activity is currently absent.
					useCommandFlag(argument);
				case "--readonly":
					// Strict read-only mode changes only how upstream opens a store that lacks its database.
					readonly = true;
				case "--ignore-schema-skew":
					ignoreSchemaSkew = true;
				case "--quiet" | "-q":
					quiet = true;
				case "--no-color":
					noColor = true;
				case "--sandbox":
					sandbox = true;
				case "--output" | "-o":
					useCommandFlag(argument);
					expectedValue = doctorCommand ? DoctorOutput : ExportOutput;
				case "--scrub":
					useCommandFlag(argument);
					exportScrub = true;
				case "--include-memories":
					useCommandFlag(argument);
					exportIncludeMemories = true;
				case "--no-memories":
					useCommandFlag(argument);
					exportNoMemories = true;
					primeNoMemories = true;
				case "--exclude-owner":
					useCommandFlag(argument);
					expectedValue = ExportExcludeOwner;
				case "--input":
					useCommandFlag(argument);
					expectedValue = ImportInput;
				case "-i":
					useCommandFlag(argument);
					if (doctorCommand)
						doctorInteractive = true;
					else
						expectedValue = ImportInput;
				case "--interactive":
					useCommandFlag(argument);
					doctorInteractive = true;
				case "--fix-child-parent":
					useCommandFlag(argument);
					doctorFixChildParent = true;
				case "--orchestrator":
					useCommandFlag(argument);
					doctorOrchestrator = true;
				case "--orchestrator-duplicates-threshold":
					useCommandFlag(argument);
					expectedValue = IntegerValue(DoctorDuplicatesThresholdFlag, argument);
				case "--migration":
					useCommandFlag(argument);
					expectedValue = DoctorMigration;
				case "--agent":
					useCommandFlag(argument);
					doctorAgent = true;
				case "--perf":
					useCommandFlag(argument);
					doctorPerf = true;
				case "--check-health":
					useCommandFlag(argument);
					doctorCheckHealth = true;
				case "--check":
					useCommandFlag(argument);
					expectedValue = DoctorCheck;
				case "--clean":
					useCommandFlag(argument);
					doctorClean = true;
				case "--deep":
					useCommandFlag(argument);
					doctorDeep = true;
				case "--dedup":
					useCommandFlag(argument);
					importDedup = true;
				case "--allow-stale":
					useCommandFlag(argument);
					importAllowStale = true;
				case "--prefix":
					useCommandFlag(argument);
					expectedValue = InitPrefix;
				case "--stealth":
					useCommandFlag(argument);
					initStealth = true;
					primeStealth = true;
				case "--full":
					useCommandFlag(argument);
					primeFull = true;
				case "--mcp":
					useCommandFlag(argument);
					primeMcp = true;
				case "--export":
					useCommandFlag(argument);
					primeExport = true;
				case "--memories-only":
					useCommandFlag(argument);
					primeMemoriesOnly = true;
				case "--hook-json":
					useCommandFlag(argument);
					primeHookJson = true;
				case "--max-memories":
					useCommandFlag(argument);
					expectedValue = IntegerValue(PrimeMaxMemoriesFlag, argument);
				case "--max-memory-chars":
					useCommandFlag(argument);
					expectedValue = IntegerValue(PrimeMaxMemoryCharsFlag, argument);
				case "--path":
					useCommandFlag(argument);
					expectedValue = RulesPath;
				case "--threshold":
					useCommandFlag(argument);
					expectedValue = RulesThreshold;
				case "--group":
					useCommandFlag(argument);
					expectedValue = RulesGroup;
				case "--setup-exclude":
					useCommandFlag(argument);
					initSetupExclude = true;
				case "--skip-hooks":
					useCommandFlag(argument);
					initSkipHooks = true;
				case "--skip-agents":
					useCommandFlag(argument);
					initSkipAgents = true;
				case "--agents-template":
					useCommandFlag(argument);
					expectedValue = InitAgentsTemplate;
				case "--agents-profile":
					useCommandFlag(argument);
					expectedValue = InitAgentsProfile;
				case "--agents-file":
					useCommandFlag(argument);
					expectedValue = InitAgentsFile;
				case "--non-interactive":
					useCommandFlag(argument);
					initNonInteractive = true;
					bootstrapNonInteractive = true;
				case "--role":
					useCommandFlag(argument);
					expectedValue = InitRole;
				case "--from-jsonl":
					useCommandFlag(argument);
					initFromJsonl = true;
				case "--backend":
					useCommandFlag(argument);
					expectedValue = InitBackend;
				case "--init-if-missing":
					useCommandFlag(argument);
					initIfMissing = true;
				case "--reinit-local":
					useCommandFlag(argument);
					initReinitLocal = true;
				case "--discard-remote":
					useCommandFlag(argument);
					initDiscardRemote = true;
				case "--destroy-token":
					useCommandFlag(argument);
					expectedValue = InitDestroyToken;
				case "--contributor":
					useCommandFlag(argument);
					initContributor = true;
				case "--team":
					useCommandFlag(argument);
					initTeam = true;
				case "--remote":
					useCommandFlag(argument);
					expectedValue = (doltPushCommand || doltPullCommand || syncCommand) ? DoltRemoteFlag : InitRemote;
				case "--attempts":
					useCommandFlag(argument);
					expectedValue = IntegerValue(AttemptsFlag, argument);
				case "--strategy":
					useCommandFlag(argument);
					expectedValue = DoltStrategy;
				case "--no-adopt":
					useCommandFlag(argument);
					doltNoAdopt = true;
					syncNoAdopt = true;
				case "--allow-git-origin":
					useCommandFlag(argument);
					doltAllowGitOrigin = true;
				case "--purge-dropped":
					useCommandFlag(argument);
					doltCleanPurgeDropped = true;
				case "--table":
					useCommandFlag(argument);
					expectedValue = ConflictsTable;
				case "--all-fields":
					useCommandFlag(argument);
					conflictsAllFields = true;
				case "--ours":
					useCommandFlag(argument);
					conflictsOurs = true;
				case "--theirs":
					useCommandFlag(argument);
					conflictsTheirs = true;
				case "--no-commit":
					useCommandFlag(argument);
					conflictsNoCommit = true;
				case "--conclude":
					useCommandFlag(argument);
					conflictsConclude = true;
				case "--holder":
					useCommandFlag(argument);
					expectedValue = MergeSlotHolder;
				case "--wait":
					useCommandFlag(argument);
					mergeSlotWait = true;
				case "--server":
					useCommandFlag(argument);
					initServer = true;
					doctorServer = true;
				case "--server-host":
					useCommandFlag(argument);
					expectedValue = InitServerHost;
				case "--server-port":
					useCommandFlag(argument);
					expectedValue = IntegerValue(ServerPortFlag, argument);
				case "--server-socket":
					useCommandFlag(argument);
					expectedValue = InitServerSocket;
				case "--server-user":
					useCommandFlag(argument);
					expectedValue = InitServerUser;
				case "--server-tls":
					useCommandFlag(argument);
					initServerTls = true;
				case "--shared-server":
					useCommandFlag(argument);
					initSharedServer = true;
				case "--external":
					useCommandFlag(argument);
					initExternal = true;
				case "--debug":
					useCommandFlag(argument);
					initDebug = true;
				case "--proxied-server":
					useCommandFlag(argument);
					initProxiedServer = true;
				case "--team-server":
					useCommandFlag(argument);
					initTeamServer = true;
				case "--pg-url" | "--pg-schema" | "--mysql-url" | "--mysql-database" | "--sqlite-path":
					useCommandFlag(argument);
					expectedValue = InitRemovedBackendFlag(argument.substr(2));
				case "--proxied-server-config-path" | "--proxied-server-log-path" | "--proxied-server-root-path" | "--proxied-server-port" |
					"--proxied-server-idle-timeout" | "--proxied-server-external-host" | "--proxied-server-external-port" |
					"--proxied-server-external-socket-path" | "--proxied-server-external-user" | "--proxied-server-external-tls-ca-cert-path" |
					"--proxied-server-external-tls-cert-path" | "--proxied-server-external-tls-key-path" | "--proxied-server-external-tls-server-name" |
					"--proxied-server-external-keep-alive":
					useCommandFlag(argument);
					expectedValue = InitProxiedServerFlag(argument);
				case "--proxied-server-external-tls" | "--proxied-server-external-tls-skip-verify":
					useCommandFlag(argument);
					if (initProxiedServerFlagUsed == "")
						initProxiedServerFlagUsed = argument;
				case "--yes" | "-y":
					useCommandFlag(argument);
					bootstrapYes = true;
					doctorYes = true;
					doltYes = true;
					syncYes = true;
					migrateYes = true;
				case "--verbose":
					if (exportCommand)
						exportVerbose = true;
					else if (doctorCommand)
						doctorVerbose = true;
					else
						verbose = true;
				case "-v":
					if (exportCommand)
						flagUses.push({typed: "-v", argument: flagArgument, check: FlagFailure(unknownFlag("-v", flagArgument))});
					else if (doctorCommand)
						doctorVerbose = true;
					else
						verbose = true;
				case "--version" | "-V":
					// The root's own flag; the root prints the version when it runs with it.
					useCommandFlag(argument);
					versionFlag = true;
				case value if (value != "-" && StringTools.startsWith(value, "-")):
					final long = StringTools.startsWith(value, "--");
					final typed = long ? value.split("=")[0] : value.substr(0, 2);
					flagUses.push({typed: typed, argument: value, check: FlagFailure(unknownFlag(typed, value))});
					// Cobra's command search takes the next argument as the value of a flag that it does not know.
					if (value.indexOf("=") < 0 && (long || value.length == 2))
						expectedValue = UnknownFlagValue;
				// Without a command the root runs, and its Run ignores its positional arguments.
				case _ if (commandIndex < 0):
				case value:
					positional.push(value);
			}
		}
		// The last flag has no value after it.
		if (expectedValue != null)
			flagUses.push({typed: flagArgument, argument: flagArgument, check: FlagFailure(missingArgument(flagArgument))});

		// Cobra finds the command before pflag parses a flag, so an unknown command comes first.
		if (positional.length > 0 && !acceptsCommandName(positional[0]))
			return UnknownCommand(positional[0]);
		// pflag then parses the flags with those of the command found, and stops at the first problem.
		function firstFlagFailure():Null<String> {
			final command = positional.length > 0 ? positional[0] : "";
			final flagPath = if (command == "todo" && todoCommand) {
				todoSubcommand == "" ? ["todo"] : ["todo", todoSubcommand];
			} else if (command == "epic" && epicCommand) {
				epicSubcommand == "" ? ["epic"] : ["epic", epicSubcommand];
			} else {
				positional;
			};
			final depTree = command == "dep" && positional.length > 1 && positional[1] == "tree";
			for (use in flagUses)
				switch use.check {
					case CommandFlag:
						if (lacksCommandFlag(use.typed, flagPath))
							return unknownFlag(use.typed, use.argument);
					case RejectedValue(message) | FlagFailure(message):
						return message;
					// `events tail` and `export` declare --limit as an int64 flag without -n.
					case IntegerArgument(_, raw) if (command == "events"):
						switch PflagValue.parseInt64(use.typed, raw) {
							case Int64Rejected(message):
								return message;
							case Int64Accepted(value):
								eventsLimit = value;
						}
					case IntegerArgument(flag, raw):
						// -d is --max-depth in `dep tree` and --days elsewhere.
						final failure = applyIntegerValue(use.typed == "-d" && depTree ? MaxDepthFlag : flag, use.typed, raw, flagPath);
						if (failure != null)
							return failure;
					case Float64Argument(raw):
						switch PflagValue.parseFloat64(use.typed, raw) {
							case Float64Rejected(message):
								return message;
							case Float64Accepted(value):
								rulesThreshold = value;
								findDuplicatesThreshold = value;
						}
				}
			return null;
		}
		// The root command has no SilenceUsage: it prints its usage after a flag error.
		switch firstFlagFailure() {
			case null:
			case failure:
				final diagnostic = handleError(UsageInvalidArguments, CauseMessage(failure));
				return positional.length == 0 ? GroupUsageFailure(diagnostic, Command.RootHelp) : UsageFailure(diagnostic);
		}
		// Cobra runs the root command itself without a command, also for --version.
		final rootCommand = positional.length == 0;
		// The root runs with a true --version and prints the version, unless it shows its help.
		if (positional.length == 0 && versionFlag && !showHelp)
			positional.push("version");

		// Cobra reports the flag errors above before upstream's pre-run loads the selected
		// workspace's .beads/.env, which comes before any setting or variable is read below.
		// `where`, `version`, `help`, `doctor`, `hooks`, `init`, `bootstrap` and the root skip upstream's store setup.
		final skipsStore = positional.length == 0 || positional[0] == "where" || positional[0] == "version" || positional[0] == "help"
			|| positional[0] == "doctor" || positional[0] == "hooks" || positional[0] == "init" || positional[0] == "bootstrap" || positional[0] == "prime"
			|| positional[0] == "context";
		final variableUse = skipsStore ? BeforeWorkspace : WithoutWorkspace;
		final databaseVariable = environment.selectWorkspace({directory: directory, databasePath: databasePath}, variableUse);
		// A path from BEADS_DB or BD_DB selects the workspace from here on, as if --db had named it.
		switch databaseVariable {
			case VariablePath(_, path, _):
				databasePath = path;
			case NoVariable | UnsupportedPath(_):
		}
		// Upstream reads BD_AGENT_MODE and CLAUDE_CODE only after the .env load above.
		final agentMode = isAgentMode(environment.value);

		// Upstream countGroupFlag: the --by-* flags that end up true, in its order.
		var countGroup = CountGroup.Ungrouped;
		var countGroupsSelected = 0;
		for (flag in ["--by-status", "--by-priority", "--by-type", "--by-assignee", "--by-label"])
			if (countGroupFlags.get(flag) == true) {
				countGroupsSelected++;
				switch countGroupFlag(flag) {
					case null:
					case group:
						countGroup = group;
				}
			}

		final formatJson = formatFlagSet && isJsonFormat(formatFlagValue);
		if (formatFlagSet && !formatJson)
			listFormat = formatFlagValue;
		var selectedOutput = OutputMode.Human;
		var outputSelected = false;
		// Whether a --format is the root's: the --format of list and dep tree is their own flag.
		function rootFormatSet():Bool {
			return formatFlagSet
				&& !(positional.length > 0
					&& (positional[0] == "list" || (positional[0] == "dep" && positional.length > 1 && positional[1] == "tree")));
		}
		// Whether a --json is the root's: `admin compact` (`cmd/bd/compact.go:953`) and `migrate`
		// commands (`cmd/bd/migrate.go:843-858`) register a local `--json` flag that shadows root's
		// flag, so upstream's pre-run (`cmd/bd/main.go:974`) sees
		// `!Root().PersistentFlags().Changed("json")` and falls back to config `json` unless
		// `--format json` was given.
		function rootJsonSet():Bool {
			final shadowedLocalJson = positional.length > 0
				&& (positional[0] == "migrate" || (positional.length > 1 && positional[0] == "admin" && positional[1] == "compact"));
			return jsonFlagSet && !shadowedLocalJson;
		}
		// Upstream's JSON switch, decided once the first parsed command or command check needs it.
		// --version prints text before anything reads the switch, and --format json always selects
		// JSON. Otherwise the last --json value or a root --format decides. Help prints text. Only
		// then does the `json` setting of the selected workspace's config apply.
		function outputMode():OutputMode {
			if (outputSelected)
				return selectedOutput;
			outputSelected = true;
			final helpPage = showHelp || positional.length == 0 || positional[0] == "help";
			selectedOutput = if (versionFlag) {
				OutputMode.Human;
			} else if (formatJson || (rootJsonSet() && jsonFlagValue)) {
				OutputMode.Json;
			} else if (rootJsonSet() || rootFormatSet() || helpPage) {
				OutputMode.Human;
			} else if (jsonSetting.enabled({directory: directory, databasePath: databasePath}, variableUse)) {
				OutputMode.Json;
			} else {
				OutputMode.Human;
			}
			return selectedOutput;
		}

		// Upstream's pre-run records the --json value, true after a root --format json, when either
		// flag was given (cmd/bd/main.go:966-980); null otherwise.
		function jsonFlag():Null<Bool> {
			if (!rootJsonSet() && !rootFormatSet())
				return null;
			return (rootJsonSet() && jsonFlagValue) || (rootFormatSet() && formatJson);
		}

		// Cobra checks a command's arguments before the pre-run reads the switch or --format, so an
		// argument check that prints JSON (bd comments) follows the --json flag alone.
		final argumentCheckOutput = jsonFlagSet && jsonFlagValue ? OutputMode.Json : OutputMode.Human;

		function makeListRequest(idFilter:String, issueType:String):beadshx.store.IssueListRequest {
			return {
				status: listStatus,
				issueType: issueType,
				assignee: listAssignee,
				titleSearch: listTitle,
				specPrefix: listSpec,
				idFilter: idFilter,
				labels: listLabels,
				labelsAny: listLabelsAny,
				excludeLabels: listExcludeLabels,
				labelPattern: listLabelPattern,
				labelRegex: listLabelRegex,
				titleContains: listTitleContains,
				descriptionContains: listDescriptionContains,
				notesContains: listNotesContains,
				externalContains: listExternalContains,
				externalRef: listExternalRef,
				timeFilters: listTimeFilters,
				priority: listPriority,
				priorityMin: listPriorityMin,
				priorityMax: listPriorityMax,
				all: listAll,
				ready: listReady,
				noAssignee: listNoAssignee,
				noLabels: listNoLabels,
				emptyDescription: listEmptyDescription,
				skipLabels: listSkipLabels,
				brief: listBrief,
				pinned: listPinned,
				noPinned: listNoPinned,
				includeTemplates: listIncludeTemplates,
				includeGates: listIncludeGates,
				includeInfra: listIncludeInfra,
				excludeTypes: listExcludeTypes,
				parentId: listParent,
				noParent: listNoParent,
				moleculeType: listMoleculeType,
				wispType: listWispType,
				deferred: listDeferred,
				overdue: listOverdue,
				metadataFields: listMetadataFields,
				hasMetadataKey: listHasMetadataKey,
				format: outputMode() == OutputMode.Human ? listFormat : "",
				sortBy: listSort,
				reverse: listReverse,
				limit: listLimit,
				offset: listOffset,
				maxRows: listMaxRows,
				maxRowsSource: listMaxRowsSource,
				skipCounts: outputMode() == OutputMode.Human,
				// The --long view prints no dependency note, but agent mode replaces it with one that does.
				// Upstream's --format branch renders before it reads blocking annotations.
				blockingAnnotations: outputMode() == OutputMode.Human
				&& listFormat == ""
				&& !(listPretty || watchMode || listDepsMode != "" || (listTree && !listFlat))
				&& (!listLong || agentMode),
				// Upstream's watch reads each --ready screen with the bare GetReadyWork (loadWatchedIssues).
				readyQuery: watchMode ? beadshx.store.ReadyQuery.ReadyWorkOnly : beadshx.store.ReadyQuery.ReadyWorkWithCounts
			};
		}

		function makeCountRequest(idFilter:String):beadshx.store.CountRequest {
			return {
				status: listStatus,
				// Upstream count filters by the type as written (cmd/bd/count.go:79-94).
				issueType: typeFlag,
				assignee: listAssignee,
				priority: listPriority,
				priorityMin: listPriorityMin,
				priorityMax: listPriorityMax,
				labels: listLabels,
				labelsAny: listLabelsAny,
				titleSearch: listTitle,
				idFilter: idFilter,
				titleContains: listTitleContains,
				descriptionContains: listDescriptionContains,
				notesContains: listNotesContains,
				timeFilters: listTimeFilters,
				emptyDescription: listEmptyDescription,
				noAssignee: listNoAssignee,
				noLabels: listNoLabels,
				includeInfra: listIncludeInfra
			};
		}

		function makeReadyRequest():beadshx.store.ReadyRequest {
			final sort = switch listSort {
				case "hybrid": ReadySort.Hybrid;
				case "oldest": ReadySort.Oldest;
				case _: ReadySort.Priority;
			};
			return {
				// Upstream ready expands the aliases in its filter (internal/workapi/ready.go:46), as SqlReadyWorkReader does.
				issueType: typeFlag,
				assignee: listAssignee,
				unassigned: readyUnassigned,
				labels: listLabels,
				labelsAny: listLabelsAny,
				excludeLabels: listExcludeLabels,
				labelPattern: listLabelPattern,
				labelRegex: listLabelRegex,
				priority: listPriority,
				parentId: listParent,
				moleculeType: listMoleculeType,
				includeDeferred: readyIncludeDeferred,
				includeEphemeral: readyIncludeEphemeral,
				excludeTypes: listExcludeTypes,
				metadataFields: listMetadataFields,
				hasMetadataKey: listHasMetadataKey,
				sort: sort,
				limit: listLimit,
				offset: listOffset,
				brief: listBrief,
				maxRows: listMaxRows,
				maxRowsSource: listMaxRowsSource
			};
		}

		function makeDepWriteInvocation():DepWriteInvocation {
			return {
				blockedBy: depBlockedBy,
				dependsOn: depDependsOn,
				blocks: depBlocks,
				file: depFile,
				noCycleCheck: depNoCycleCheck
			};
		}

		function makeDepTreeInvocation():DepTreeInvocation {
			// Upstream applies --reverse only when --direction is empty.
			final explicitDirection = depDirectionUsed ? depDirection : "";
			return {
				root: positional.length > 2 ? positional[2] : "",
				direction: explicitDirection != "" ? explicitDirection : (listReverse ? "up" : "down"),
				maxDepth: depTreeMaxDepth,
				status: listStatus,
				format: listFormat,
				maxRows: listMaxRows,
				maxRowsSource: listMaxRowsSource,
				maxRowsWarning: deferredMaxRowsWarning
			};
		}

		function makeHistoryInvocation():HistoryInvocation {
			return {
				issueId: positional.length > 1 && positional[0] == "history" ? positional[1] : "",
				limit: switch listLimit {
					case IntAbsent: 0;
					case IntPresent(value): value;
				},
				events: historyEvents
			};
		}

		function makeEventsInvocation():EventsInvocation {
			return {since: eventsSince, limit: eventsLimit};
		}

		function makeCommentsInvocation():CommentsInvocation {
			final misplacedList = positional.length > 1 && positional[0] == "comments" && positional[1] == "list";
			final addSubcommand = positional.length > 1 && positional[0] == "comments" && positional[1] == "add";
			return {
				issueId: addSubcommand ? (positional.length > 2 ? positional[2] : "") : (positional.length > 1 && !misplacedList ? positional[1] : ""),
				misplacedList: misplacedList,
				localTime: commentsLocalTime,
				addTextArgs: addSubcommand && positional.length > 3 ? positional.slice(3) : [],
				filePath: commentFile,
				author: commentAuthor
			};
		}

		function makeCreateInvocation():CreateInvocation {
			final isCreate = positional.length > 0 && (positional[0] == "create" || positional[0] == "new");
			final explicitId = issueFlagIds.length > 0 ? issueFlagIds[issueFlagIds.length - 1] : "";
			return {
				positionalArgs: isCreate && positional.length > 1 ? positional.slice(1) : [],
				titleFlag: listTitle,
				markdownFile: createMarkdownFile,
				graphFile: createGraphFile,
				explicitId: explicitId,
				parentId: listParent,
				noInheritLabels: createNoInheritLabels,
				issueType: typeFlag != "" ? typeFlag : "task",
				status: listStatus,
				priorityRaw: listPriorityRaw != null ? listPriorityRaw : "2",
				assignee: listAssignee,
				externalRef: listExternalRef,
				specId: createSpecId,
				description: createDescription,
				descriptionSet: createDescriptionSet,
				body: createBody,
				bodySet: createBodySet,
				message: createMessage,
				messageSet: createMessageSet,
				bodyFile: createBodyFile,
				bodyFileSet: createBodyFileSet,
				descriptionFile: createDescriptionFile,
				descriptionFileSet: createDescriptionFileSet,
				stdinFlag: createStdin,
				allowEmptyDescription: createAllowEmptyDescription,
				skills: createSkills,
				contextText: createContext,
				design: createDesign,
				designSet: createDesignSet,
				designFile: createDesignFile,
				designFileSet: createDesignFileSet,
				acceptanceCriteria: createAcceptance,
				notes: createNotes,
				appendNotes: createAppendNotes,
				labels: listLabels.copy(),
				deps: createDeps.copy(),
				waitsFor: createWaitsFor,
				waitsForGate: createWaitsForGate,
				waitsForGateSet: createWaitsForGateSet,
				silent: createSilent,
				dryRun: createDryRun,
				force: createForce,
				validate: createValidate,
				ephemeral: createEphemeral,
				noHistory: createNoHistory,
				storageClass: createStorageClass,
				molType: listMoleculeTypeRaw,
				wispType: listWispTypeRaw,
				eventCategory: createEventCategory,
				eventActor: createEventActor,
				eventTarget: createEventTarget,
				eventPayload: createEventPayload,
				dueRaw: createDue,
				deferRaw: createDefer,
				metadataRaw: createMetadata,
				metadataSet: createMetadataSet,
				estimatedMinutes: createEstimate,
				repoOverride: createRepo,
				repoOverrideSet: createRepoSet,
				singleIssueFlagUsed: createSingleIssueFlag,
				forceSet: createForceSet,
				molTypeSet: createMolTypeSet
			};
		}

		function makeUpdateInvocation():UpdateInvocation {
			return {
				issueIds: positional.length > 1 ? positional.slice(1) : [],
				status: listStatus,
				statusSet: updateStatusSet,
				priority: listPriorityRaw == null ? "" : listPriorityRaw,
				prioritySet: updatePrioritySet,
				title: listTitle,
				titleSet: updateTitleSet,
				issueType: typeFlag,
				issueTypeSet: updateTypeSet,
				assignee: listAssignee,
				assigneeSet: updateAssigneeSet,
				description: updateDescription,
				descriptionSet: updateDescriptionSet,
				body: updateBody,
				bodySet: updateBodySet,
				message: updateMessage,
				messageSet: updateMessageSet,
				bodyFile: updateBodyFile,
				bodyFileSet: updateBodyFileSet,
				descriptionFile: updateDescriptionFile,
				descriptionFileSet: updateDescriptionFileSet,
				stdinFlag: updateStdin,
				allowEmptyDescription: updateAllowEmptyDescription,
				design: updateDesign,
				designSet: updateDesignSet,
				designFile: updateDesignFile,
				designFileSet: updateDesignFileSet,
				notes: updateNotes,
				notesSet: updateNotesSet,
				appendNotes: updateAppendNotes,
				appendNotesSet: updateAppendNotesSet,
				acceptance: updateAcceptance,
				acceptanceSet: updateAcceptanceSet,
				acceptanceCriteria: updateAcceptanceCriteria,
				acceptanceCriteriaSet: updateAcceptanceCriteriaSet,
				externalRef: listExternalRef,
				externalRefSet: updateExternalRefSet,
				specId: updateSpecId,
				specIdSet: updateSpecIdSet,
				estimate: updateEstimate,
				addLabels: updateAddLabels,
				addLabelsSet: updateAddLabelsSet,
				removeLabels: updateRemoveLabels,
				removeLabelsSet: updateRemoveLabelsSet,
				setLabels: updateSetLabels,
				setLabelsSet: updateSetLabelsSet,
				parent: listParent,
				parentSet: updateParentSet,
				awaitId: updateAwaitId,
				awaitIdSet: updateAwaitIdSet,
				due: updateDue,
				dueSet: updateDueSet,
				defer: updateDefer,
				deferSet: updateDeferSet,
				ephemeralSet: updateEphemeral,
				persistentSet: updatePersistent,
				noHistorySet: updateNoHistory,
				historySet: updateHistory,
				metadataRaw: updateMetadataRaw,
				metadataSet: updateMetadataSet,
				setMetadata: updateSetMetadata,
				unsetMetadata: updateUnsetMetadata,
				claim: readyClaim,
				force: updateForce,
				ifAssignee: updateIfAssignee,
				ifAssigneeSet: updateIfAssigneeSet,
				ifStatus: updateIfStatus,
				ifStatusSet: updateIfStatusSet,
				session: updateSession,
				sessionSet: updateSessionSet
			};
		}

		function makeGraphInvocation():GraphInvocation {
			var view = "";
			// Upstream renders --all in another branch, where --html outranks --dot.
			final order = listAll ? ["--open", "--html", "--dot", "--compact", "--box"] : ["--open", "--dot", "--html", "--compact", "--box"];
			for (flag in order)
				if (view == "" && graphViews.get(flag) == true)
					view = flag;
			return {
				ids: positional.length > 1 ? positional.slice(1) : [],
				all: listAll,
				view: view,
				maxRows: listMaxRows,
				maxRowsSource: listMaxRowsSource,
				maxRowsWarning: deferredMaxRowsWarning
			};
		}

		// Cobra's help command looks its topic up without the empty arguments, and its unknown-topic line prints
		// every argument.
		final helpArguments = positional.length > 0 && positional[0] == "help" ? positional.slice(1) : [];
		if (helpArguments.length > 0)
			while (positional.remove("")) {}
		if (positional.length == 0 || (positional.length == 1 && positional[0] == "help")) {
			return Parsed({
				command: Command.RootHelp,
				output: outputMode(),
				actor: actor,
				directory: directory,
				databasePath: databasePath,
				databaseVariable: databaseVariable,
				databaseName: databaseName,
				global: global,
				readonly: readonly,
				ignoreSchemaSkew: ignoreSchemaSkew,
				quiet: quiet,
				noColor: noColor,
				sandbox: sandbox,
				verbose: verbose,
				jsonFlag: jsonFlag(),
				databaseFlag: databaseFlag,
				actorFlag: actorSet ? actor : null,
				cpuProfile: cpuProfile,
				memProfilePath: memProfilePath,
				showHelp: showHelp,
				helpCommand: false,
				helpTopic: CommandHelp,
				rootCommand: rootCommand,
				infoSchema: infoSchema,
				infoWhatsNew: infoWhatsNew,
				infoThanks: infoThanks,
				statusSkipBlocked: statusSkipBlocked,
				statusAssigned: statusAssigned,
				countRequest: makeCountRequest(""),
				countGroup: countGroup,
				readyRequest: makeReadyRequest(),
				readyPretty: listPrettyChanged ? listPretty : true,
				readyPlain: readyPlain,
				readyClaim: readyClaim,
				readyGated: readyGated,
				readyMolecule: readyMolecule,
				readyExplain: readyExplain,
				searchQuery: searchQueryFlag,
				queryRequest: {
					expression: "",
					provided: false,
					includeClosed: listAll,
					sortBy: listSort,
					reverse: listReverse,
					limit: 50,
					offset: 0,
					longFormat: listLong,
					parseOnly: queryParseOnly
				},
				staleRequest: {
					days: staleDays,
					status: listStatus,
					limit: switch listLimit {
						case IntAbsent: 50;
						case IntPresent(value): value;
					}
				},
				orphansDetails: orphansDetails,
				orphansFix: orphansFix,
				listRequest: makeListRequest("", typeFlag),
				listWarning: listWarning,
				deferredCheck: deferredCheck,
				readyModeCheck: readyModeCheck,
				maxRowsCheck: maxRowsCheck,
				readyFilterCheck: readyFilterCheck,
				doltAutoCommit: doltAutoCommit,
				listFlat: !(listPretty || watchMode || listDepsMode != "" || (listTree && !listFlat)),
				listLong: listLong,
				listNoPager: listNoPager,
				listDepsMode: listDepsMode,
				agentMode: agentMode,
				showShort: showShort,
				showLong: showLong,
				showCurrent: showCurrent,
				watchMode: watchMode,
				showThread: showThread,
				showRefs: showRefs,
				showChildren: showChildren,
				showIncludeDependents: showIncludeDependents,
				showIncludeComments: showIncludeComments,
				showBriefDependencies: showBriefDependencies,
				showIds: showIds,
				depType: typeFlag,
				depWrite: makeDepWriteInvocation(),
				closeWrite: {
					calledAsDone: positional.length > 0 && positional[0] == "done",
					reasons: closeReasons,
					resolution: closeResolution,
					message: closeMessage,
					comment: closeComment,
					reasonFileSet: closeReasonFileSet,
					reasonFilePath: closeReasonFilePath,
					force: closeForce,
					continueFlag: closeContinue,
					noAuto: closeNoAuto,
					suggestNext: closeSuggestNext,
					claimNext: closeClaimNext,
					session: closeSession
				},
				reopenReason: reopenReason,
				depListSelection: selectDepList(depDirection, showIds.length),
				depTree: makeDepTreeInvocation(),
				graph: makeGraphInvocation(),
				comments: makeCommentsInvocation(),
				create: makeCreateInvocation(),
				history: makeHistoryInvocation(),
				events: makeEventsInvocation(),
				typesSections: typesSections,
				configKey: "",
				configSource: configSource,
				note: {
					issueId: "",
					textArgs: [],
					stdinFlag: false,
					filePath: ""
				},
				unclaim: {
					issueIds: [],
					force: false,
					ifAssignee: "",
					ifAssigneeSet: false,
					reason: ""
				},
				assign: {
					issueId: "",
					assignee: "",
					force: false
				},
				priority: {
					issueId: "",
					priorityRaw: ""
				},
				deferReq: {
					issueIds: [],
					until: "",
					reason: "",
					reasonSet: false
				},
				undefer: {
					issueIds: []
				},
				reclaim: {
					olderThanCanonical: ReclaimRules.DEFAULT_OLDER_THAN,
					olderThanNegative: false,
					ids: [],
					idsSet: false,
					assignees: [],
					assigneesSet: false,
					labels: [],
					labelsSet: false,
					labelsAny: [],
					labelsAnySet: false,
					excludeLabels: [],
					excludeLabelsSet: false,
					anyReplica: false
				},
				update: makeUpdateInvocation(),
				exportReq: {
					outputPath: "",
					all: false,
					includeInfra: false,
					scrub: false,
					includeMemories: false,
					noMemories: false,
					excludeOwners: [],
					verbose: false
				},
				importReq: {
					positionalArgs: [],
					inputPath: "",
					dryRun: false,
					dedup: false,
					allowStale: false
				},
				hooksRun: {hookName: "", hookArgs: []},
				quick: {
					titleArgs: [],
					priorityRaw: "2",
					issueType: "task",
					labels: [],
					parentId: ""
				},
				todo: {
					titleArgs: [],
					priority: 2,
					description: "",
					all: false,
					doneIds: [],
					reason: ""
				},
				hooksInstall: {
					force: false,
					shared: false,
					chain: false,
					beads: false
				},
				initReq: {
					prefix: "",
					prefixSet: false,
					stealth: false,
					setupExclude: false,
					skipHooks: false,
					skipAgents: false,
					agentsTemplate: "",
					agentsProfile: "",
					agentsFile: "",
					nonInteractive: false,
					role: "",
					fromJsonl: false,
					backend: "",
					initIfMissing: false,
					reinitLocal: false,
					force: false,
					discardRemote: false,
					destroyToken: "",
					contributor: false,
					team: false,
					remote: "",
					remoteSet: false,
					server: false,
					serverHost: "",
					serverPort: 0,
					serverPortSet: false,
					serverSocket: "",
					serverSocketSet: false,
					serverUser: "",
					serverTls: false,
					sharedServer: false,
					external: false,
					debug: false,
					proxiedServer: false,
					teamServer: false,
					proxiedServerFlagUsed: "",
					removedBackendFlags: new Map<String, String>()
				},
				bootstrapReq: {
					dryRun: false,
					yes: false,
					nonInteractive: false
				},
				backupPath: "",
				backupRestoreForce: false,
				resetForce: false,
				primeReq: {
					full: false,
					mcp: false,
					stealth: false,
					exportMode: false,
					memoriesOnly: false,
					noMemories: false,
					hookJson: false,
					maxMemories: 0,
					maxMemoriesSet: false,
					maxMemoryChars: 0,
					maxMemoryCharsSet: false
				},
				rulesReq: {
					path: ".claude/rules/",
					threshold: 0.6,
					group: [],
					auto: false,
					dryRun: false
				},
				deleteReq: {
					issueIds: [],
					fromFile: "",
					force: false,
					dryRun: false,
					cascade: false
				},
				relationReq: {
					sourceId: "",
					targetId: "",
					targetSet: false,
					depType: "blocks",
					depTypeSet: false
				},
				promoteReq: {
					wispId: "",
					reason: ""
				},
				epicReq: {
					eligibleOnly: false,
					dryRun: false,
					reason: "All children completed"
				},
				rename: {oldId: "", newId: ""},
				renamePrefix: {newPrefix: "", dryRun: false, repair: false},
				duplicates: {autoMerge: false, dryRun: false},
				findDuplicates: {
					method: "mechanical",
					threshold: 0.5,
					status: "",
					limit: 50,
					model: "",
					maxRows: IntAbsent,
					maxRowsSource: "",
					maxRowsWarning: ""
				},
				maintenance: {
					force: false,
					dryRun: false,
					olderThanText: "",
					olderThanDays: 0,
					pattern: "",
					ignoreReferences: false,
					days: 30,
					skipDecay: false,
					skipDolt: false,
					cascade: false,
					ephemeral: false,
					dolt: false,
					tier: 1,
					all: false,
					id: "",
					batchSize: 10,
					workers: 5,
					stats: false,
					analyze: false,
					apply: false,
					auto: false,
					summary: "",
					limit: 0
				},
				doctorReq: {
					pathArg: "",
					fix: false,
					yes: false,
					interactive: false,
					dryRun: false,
					fixChildParent: false,
					verbose: false,
					orchestrator: false,
					orchestratorDuplicatesThreshold: 1000,
					server: false,
					migration: "",
					agent: false,
					perf: false,
					checkHealth: false,
					outputPath: "",
					checkFlag: "",
					clean: false,
					deep: false
				},
				doltReq: {
					message: "",
					force: false,
					remote: "",
					yes: false,
					noAdopt: false,
					strategy: "",
					allowGitOrigin: false,
					dryRun: false,
					purgeDropped: false,
					remoteName: "",
					remoteUrl: "",
					setKey: "",
					setValue: "",
					updateConfig: false
				},
				syncReq: {
					remote: "",
					attempts: 3,
					yes: false,
					noAdopt: false
				},
				vcReq: {
					branchName: "",
					branchNameSet: false,
					diffFromRef: "",
					diffToRef: "",
					message: "",
					stdinFlag: false,
					mergeBranch: "",
					strategy: ""
				},
				conflictsReq: {
					issueIds: [],
					allFields: false,
					table: "",
					ours: false,
					theirs: false,
					strategy: "",
					all: false,
					noCommit: false,
					conclude: false
				},
				mergeSlot: {
					holder: "",
					wait: false
				},
				migrate: MigrateRules.defaultRequest(),
				serveReq: ServeCommand.defaultInvocation()
			});
		}
		var helpCommand = false;
		var helpTopic = CommandHelp;
		if (positional[0] == "help") {
			positional.shift();
			showHelp = true;
			helpCommand = true;
		}
		final name = positional[0];
		final depSubcommand = name == "dep" && positional.length > 1 ? positional[1] : "";
		final depCycles = depSubcommand == "cycles";
		final depTree = depSubcommand == "tree";
		final depAdd = depSubcommand == "add";
		final depRemove = depSubcommand == "remove" || depSubcommand == "rm";
		final depRelate = depSubcommand == "relate";
		final depUnrelate = depSubcommand == "unrelate";
		final depBlocksMode = name == "dep" && !depCycles && !depTree && !depAdd && !depRemove && !depRelate && !depUnrelate && depSubcommand != "list";
		// Upstream `bd graph check` takes any arguments and ignores them.
		final graphCheck = name == "graph" && positional.length > 1 && positional[1] == "check";
		final graphView = name == "graph" && !graphCheck;
		if (name == "dep" && !depCycles && !depTree) {
			if (depAdd) {
				final depArgs = positional.slice(2);
				final hasFlag = depBlockedBy != "" || depDependsOn != "";
				if (!showHelp) {
					if (depFile != "") {
						if (depArgs.length != 0)
							return usageFailure("--file cannot be used with positional issue IDs");
						if (hasFlag)
							return usageFailure("--file cannot be used with --blocked-by or --depends-on");
					} else if (hasFlag) {
						if (depArgs.length < 1)
							return usageFailure('requires at least 1 arg(s), only received ${depArgs.length}');
						if (depArgs.length > 1)
							return usageFailure("cannot use both positional depends-on-id and --blocked-by/--depends-on flag");
					} else if (depArgs.length != 2) {
						return usageFailure('requires 2 arg(s), only received ${depArgs.length} (or use --blocked-by/--depends-on flag)');
					}
				}
				showIds = depArgs;
			} else if (depRemove || depRelate || depUnrelate) {
				final depArgs = positional.slice(2);
				if (!showHelp && depArgs.length != 2)
					return usageFailure('accepts 2 arg(s), received ${depArgs.length}');
				showIds = depArgs;
			} else if (depSubcommand == "list") {
				if (!showHelp && positional.length < 3)
					return usageFailure("requires at least 1 arg(s), only received 0");
				showIds = positional.length > 2 ? positional.slice(2) : [];
			} else if (depBlocks != "") {
				final depArgs = positional.slice(1);
				if (!showHelp && depArgs.length > 1)
					return usageFailure('accepts at most 1 arg(s), received ${depArgs.length}');
				showIds = depArgs;
			} else if (positional.length < 2) {
				showHelp = true;
				showIds = [];
			} else {
				return unavailableUsage('dep ${depSubcommand} is not available yet in this build');
			}
		}
		if (name == "children" && !showHelp) {
			final received = positional.length - 1;
			if (received != 1)
				return usageFailure('accepts 1 arg(s), received ${received}');
			listParent = positional[1];
			listAll = true;
		}
		if (shorthandS != "") {
			if (name == "ready")
				listSort = shorthandS;
			else
				listStatus = shorthandS;
		}
		// The filter values that upstream checks in the command body. Each command reports a failure in its own order.
		// list and search read --priority-min and --priority-max as strings; count takes them as int flags, above.
		var priorityMinFailure = "";
		if (listPriorityMinRaw != null) {
			final priority = goPriority(listPriorityMinRaw);
			if (priority < 0)
				priorityMinFailure = 'parsing --priority-min: ${invalidPriority(listPriorityMinRaw)}';
			else
				listPriorityMin = IntPresent(priority);
		}
		var priorityMaxFailure = "";
		if (listPriorityMaxRaw != null) {
			final priority = goPriority(listPriorityMaxRaw);
			if (priority < 0)
				priorityMaxFailure = 'parsing --priority-max: ${invalidPriority(listPriorityMaxRaw)}';
			else
				listPriorityMax = IntPresent(priority);
		}
		var moleculeTypeFailure = "";
		if (listMoleculeTypeRaw != "") {
			if (isMoleculeType(listMoleculeTypeRaw))
				listMoleculeType = listMoleculeTypeRaw;
			else
				moleculeTypeFailure = 'invalid mol-type ${goQuote(listMoleculeTypeRaw)} (must be swarm, patrol, or work)';
		}
		var wispTypeFailure = "";
		if (listWispTypeRaw != "") {
			if (isWispType(listWispTypeRaw))
				listWispType = listWispTypeRaw;
			else
				wispTypeFailure = 'invalid wisp-type ${goQuote(listWispTypeRaw)} (must be heartbeat, ping, patrol, gc_report, recovery, error, or escalation)';
		}
		// Upstream parses the date filters in this order and stops at the first that fails.
		var timeFailure = "";
		for (field in [
			TimeCreatedAfter,
			TimeCreatedBefore,
			TimeUpdatedAfter,
			TimeUpdatedBefore,
			TimeClosedAfter,
			TimeClosedBefore,
			TimeDeferAfter,
			TimeDeferBefore,
			TimeDueAfter,
			TimeDueBefore
		]) {
			final raw = listTimeRaw.get(listTimeFlag(field));
			if (timeFailure != "" || raw == null || raw == "")
				continue;
			final timeError = addListTimeFilter(listTimeFilters, field, raw);
			if (timeError != null)
				timeFailure = timeError;
		}
		var metadataFieldFailure = "";
		for (raw in listMetadataFieldsRaw) {
			final metadataError = addMetadataFilter(listMetadataFields, raw);
			if (metadataError != null) {
				metadataFieldFailure = metadataError;
				break;
			}
		}
		var hasMetadataKeyFailure = "";
		if (listHasMetadataKeyRaw != "") {
			final metadataError = validateMetadataKey("--has-metadata-key", listHasMetadataKeyRaw);
			if (metadataError != null)
				hasMetadataKeyFailure = metadataError;
			else
				listHasMetadataKey = listHasMetadataKeyRaw;
		}
		// Upstream resolveMaxRowsEnvOnly reads BEADS_MAX_ROWS with strconv.Atoi. Any other value, or a
		// negative one, sets no cap; the warning that it prints is returned.
		function readMaxRowsVariable():String {
			final raw = environment.value("BEADS_MAX_ROWS");
			if (raw == "")
				return "";
			final parsed = PflagValue.goAtoi(raw);
			if (parsed == null || parsed < 0)
				return 'Warning: BEADS_MAX_ROWS=${goQuote(raw)} is not a non-negative integer; ignoring.\n';
			listMaxRows = IntPresent(parsed);
			listMaxRowsSource = "BEADS_MAX_ROWS";
			return "";
		}
		// Upstream resolveMaxRows: a --max-rows value wins; otherwise a malformed BEADS_MAX_ROWS warns and sets no cap.
		function resolveMaxRows():Void {
			switch listMaxRows {
				case IntPresent(value) if (value < 0):
					maxRowsCheck = outputCheck(UsageInvalidFlagValue, '--max-rows must be non-negative; got ${value}');
				case IntPresent(_):
				case IntAbsent:
					final warning = readMaxRowsVariable();
					if (warning != "")
						listWarning = warning;
			}
		}
		final eventsSubcommand = name == "events" && positional.length > 1 ? positional[1] : "";
		if (depTree && !showHelp && positional.length != 3)
			return usageFailure('accepts 1 arg(s), received ${positional.length - 2}');
		if (graphView && !showHelp && positional.length > 2)
			return usageFailure('accepts between 0 and 1 arg(s), received ${positional.length - 1}');
		if ((depTree || graphView || name == "find-duplicates" || name == "find-dups") && !showHelp) {
			switch listMaxRows {
				case IntPresent(_):
				case IntAbsent:
					final warning = readMaxRowsVariable();
					if (warning != "")
						deferredMaxRowsWarning = warning;
			}
		}
		if (name == "list") {
			// Upstream gatherListInput, in its order.
			if (listSkipLabels) {
				final conflicts = skipLabelsConflicts(listLabels, listLabelsAny, listLabelPattern, listLabelRegex, listExcludeLabels, listNoLabels);
				if (conflicts.length > 0)
					deferCheck(CheckFailed(listSkipLabelsConflict(conflicts)));
			}
			if (listPriorityRaw != null) {
				final priority = goPriority(listPriorityRaw);
				if (priority < 0)
					deferCheck(plainCheck(UsageInvalidFlagValue, invalidPriority(listPriorityRaw)));
				else
					listPriority = IntPresent(priority);
			}
			if (priorityMinFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, priorityMinFailure));
			if (priorityMaxFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, priorityMaxFailure));
			if (listPinned && listNoPinned)
				deferCheck(plainCheck(UsageFlagConflict, "--pinned and --no-pinned are mutually exclusive"));
			if (listParent != "" && listNoParent)
				deferCheck(plainCheck(UsageFlagConflict, "--parent and --no-parent are mutually exclusive"));
			if (moleculeTypeFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, moleculeTypeFailure));
			if (wispTypeFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, wispTypeFailure));
			if (timeFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, timeFailure));
			if (metadataFieldFailure != "")
				deferCheck(outputCheck(UsageInvalidFlagValue, metadataFieldFailure));
			if (hasMetadataKeyFailure != "")
				deferCheck(outputCheck(UsageInvalidFlagValue, hasMetadataKeyFailure));
			if (listBrief) {
				// Upstream's pretty view: the tree unless --flat, outside --json and --format, and always with --watch.
				final pretty = ((listPretty || (listTree && !listFlat))
					&& outputMode() != OutputMode.Json
					&& listFormat == "")
					|| watchMode;
				if (watchMode)
					deferCheck(plainCheck(UsageFlagConflict, "--watch cannot be combined with --brief"));
				else if (listFormat != "")
					deferCheck(plainCheck(UsageFlagConflict,
						"--format cannot be combined with --brief; a template can print a field --brief omits, with nothing to mark it"));
				else if (listParent != "" && pretty)
					deferCheck(plainCheck(UsageFlagConflict,
						"--parent with --pretty cannot be combined with --brief; the hierarchical walk is a different query"));
			}
			if (listDepsMode != "") {
				if (listDepsMode != "scheduling" && listDepsMode != "all")
					deferCheck(outputCheck(UsageInvalidFlagValue, 'invalid --deps value "${listDepsMode}" (valid: scheduling, all)'));
				if (outputMode() == OutputMode.Json)
					deferCheck(outputCheck(UsageFlagConflict, "--deps is not supported with --json output"));
				if (listFormat != "")
					deferCheck(outputCheck(UsageFlagConflict, "--deps is not supported with --format output"));
				if (listFlat)
					deferCheck(outputCheck(UsageFlagConflict, "--deps requires the tree view and cannot be combined with --flat"));
				if (watchMode)
					deferCheck(outputCheck(UsageFlagConflict, "--deps is not supported with --watch"));
			}
			if (listSort != "" && !isListSort(listSort))
				deferCheck(plainCheck(UsageInvalidFlagValue, invalidListSort(listSort)));
			switch listOffset {
				case IntPresent(value) if (value < 0):
					deferCheck(plainCheck(UsageInvalidFlagValue, "--offset must be >= 0"));
				case IntPresent(value) if (value > 0 && listSort == "id"):
					deferCheck(plainCheck(UsageFlagConflict, "--offset is not supported with --sort id (sort requires fetching the full result set)"));
				case IntAbsent | IntPresent(_):
			}
			// Then upstream reads --max-rows and BEADS_MAX_ROWS (the command reports them after the checks above).
			if (!showHelp)
				resolveMaxRows();
		}
		if (name == "ready") {
			// Upstream briefModeConflict, which the command body checks before it picks a route or a view.
			if (listBrief) {
				final conflict = if (readyClaim) {
					"--claim cannot be combined with --brief";
				} else if (readyGated) {
					"--gated cannot be combined with --brief";
				} else if (readyMolecule != "") {
					"--mol cannot be combined with --brief";
				} else if (readyExplain) {
					"--explain cannot be combined with --brief";
				} else if (outputMode() != OutputMode.Json) {
					"--brief requires --json; the text renderings print none of the fields it omits";
				} else {
					"";
				}
				if (conflict != "")
					readyModeCheck = outputCheck(UsageFlagConflict, conflict);
			}
			// Upstream gatherReadyInput, in its order, up to where it reads --max-rows and BEADS_MAX_ROWS.
			if (moleculeTypeFailure != "")
				deferCheck(outputCheck(UsageInvalidFlagValue, moleculeTypeFailure));
			if (readyClaim && listAssignee != "")
				deferCheck(outputCheck(UsageFlagConflict, "--claim cannot be combined with --assignee"));
			if (readyClaim && readyGated)
				deferCheck(outputCheck(UsageFlagConflict, "--claim cannot be combined with --gated"));
			if (readyClaim && readyMolecule != "")
				deferCheck(outputCheck(UsageFlagConflict, "--claim cannot be combined with --mol"));
			if (readyClaim && readyExplain)
				deferCheck(outputCheck(UsageFlagConflict, "--claim cannot be combined with --explain"));
			final positiveOffset = switch listOffset {
				case IntPresent(value): value > 0;
				case IntAbsent: false;
			};
			if (positiveOffset && readyClaim)
				deferCheck(outputCheck(UsageFlagConflict, "--offset cannot be combined with --claim"));
			if (positiveOffset && readyGated)
				deferCheck(outputCheck(UsageFlagConflict, "--offset cannot be combined with --gated"));
			if (positiveOffset && readyMolecule != "")
				deferCheck(outputCheck(UsageFlagConflict, "--offset cannot be combined with --mol"));
			if (positiveOffset && readyExplain)
				deferCheck(outputCheck(UsageFlagConflict, "--offset cannot be combined with --explain"));
			if (!showHelp)
				resolveMaxRows();
			if (metadataFieldFailure != "")
				deferFilterCheck(outputCheck(UsageInvalidFlagValue, metadataFieldFailure));
			if (hasMetadataKeyFailure != "")
				deferFilterCheck(outputCheck(UsageInvalidFlagValue, hasMetadataKeyFailure));
			if (listSort != "" && !isReadySort(listSort))
				deferFilterCheck(outputCheck(UsageInvalidFlagValue, 'invalid sort policy \'${listSort}\'. Valid values: hybrid, priority, oldest'));
		}
		if (name == "count") {
			// Upstream parseCountRequest, in its order.
			if (countGroupsSelected > 1)
				deferCheck(outputCheck(UsageFlagConflict, "only one --by-* flag can be specified"));
			if (timeFailure != "")
				deferCheck(outputCheck(UsageInvalidFlagValue, timeFailure));
		}
		if (name == "search") {
			// Upstream search's command body, in its order, after it checks --status. It takes any --sort value.
			if (timeFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, timeFailure));
			if (priorityMinFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, priorityMinFailure));
			if (priorityMaxFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, priorityMaxFailure));
			if (metadataFieldFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, metadataFieldFailure));
			if (hasMetadataKeyFailure != "")
				deferCheck(plainCheck(UsageInvalidFlagValue, hasMetadataKeyFailure));
			switch listLimit {
				case IntAbsent:
					listLimit = IntPresent(50);
				case IntPresent(_):
			}
		}
		if (name == "query") {
			switch listLimit {
				case IntAbsent:
					listLimit = IntPresent(50);
				case IntPresent(_):
			}
			// Upstream gatherQueryInput asks for the expression first; the command checks that.
			switch listOffset {
				case IntPresent(value) if (value < 0):
					deferCheck(outputCheck(UsageInvalidFlagValue, "--offset must be non-negative"));
				case IntAbsent | IntPresent(_):
			}
		}
		if (name == "stale") {
			switch listLimit {
				case IntAbsent:
					listLimit = IntPresent(50);
				case IntPresent(_):
			}
		}
		if (name == "show" || name == "view") {
			showIds = positional.slice(1);
			for (id in issueFlagIds)
				showIds.push(id);
		}
		final listIdFilter = name == "list" && issueFlagIds.length > 0 ? issueFlagIds[issueFlagIds.length - 1] : "";
		final countIdFilter = name == "count" && issueFlagIds.length > 0 ? issueFlagIds[issueFlagIds.length - 1] : "";
		// Upstream list expands the --type aliases as it reads its flags, before it checks the type
		// (cmd/bd/list_input.go:52-53). Search filters by the type as written (cmd/bd/search.go:134-137).
		final listIssueType = name == "list" ? normalizeIssueTypeAlias(typeFlag) : typeFlag;

		function parsedCommand(command:Command):ParseResult {
			final queryLimit = switch listLimit {
				case IntPresent(value): value;
				case IntAbsent: 50;
			};
			final queryOffset = switch listOffset {
				case IntPresent(value): value;
				case IntAbsent: 0;
			};
			return Parsed({
				command: command,
				// The snapshot is JSON Lines in every mode, and its errors never reach stdout.
				output: command == Command.Snapshot ? OutputMode.Human : outputMode(),
				actor: actor,
				directory: directory,
				databasePath: databasePath,
				databaseVariable: databaseVariable,
				databaseName: databaseName,
				global: global,
				readonly: readonly,
				ignoreSchemaSkew: ignoreSchemaSkew,
				quiet: quiet,
				noColor: noColor,
				sandbox: sandbox,
				verbose: verbose,
				jsonFlag: jsonFlag(),
				databaseFlag: databaseFlag,
				actorFlag: actorSet ? actor : null,
				cpuProfile: cpuProfile,
				memProfilePath: memProfilePath,
				showHelp: showHelp,
				helpCommand: helpCommand,
				helpTopic: helpTopic,
				rootCommand: rootCommand,
				infoSchema: infoSchema,
				infoWhatsNew: infoWhatsNew,
				infoThanks: infoThanks,
				statusSkipBlocked: statusSkipBlocked,
				statusAssigned: statusAssigned,
				countRequest: makeCountRequest(countIdFilter),
				countGroup: countGroup,
				readyRequest: makeReadyRequest(),
				readyPretty: listPrettyChanged ? listPretty : true,
				readyPlain: readyPlain,
				readyClaim: readyClaim,
				readyGated: readyGated,
				readyMolecule: readyMolecule,
				readyExplain: readyExplain,
				searchQuery: positional.length > 1 ? positional.slice(1).join(" ") : searchQueryFlag,
				queryRequest: {
					expression: positional.length > 1 ? positional.slice(1).join(" ") : "",
					provided: positional.length > 1,
					includeClosed: listAll,
					sortBy: listSort,
					reverse: listReverse,
					limit: queryLimit,
					offset: queryOffset,
					longFormat: listLong,
					parseOnly: queryParseOnly
				},
				staleRequest: {
					days: staleDays,
					status: listStatus,
					limit: switch listLimit {
						case IntAbsent: 50;
						case IntPresent(value): value;
					}
				},
				orphansDetails: orphansDetails,
				orphansFix: orphansFix,
				listRequest: makeListRequest(listIdFilter, listIssueType),
				listWarning: listWarning,
				deferredCheck: deferredCheck,
				readyModeCheck: readyModeCheck,
				maxRowsCheck: maxRowsCheck,
				readyFilterCheck: readyFilterCheck,
				doltAutoCommit: doltAutoCommit,
				listFlat: !(listPretty || watchMode || listDepsMode != "" || (listTree && !listFlat)),
				listLong: listLong,
				listNoPager: listNoPager,
				listDepsMode: listDepsMode,
				agentMode: agentMode,
				showShort: showShort,
				showLong: showLong,
				showCurrent: showCurrent,
				watchMode: watchMode,
				showThread: showThread,
				showRefs: showRefs,
				showChildren: showChildren,
				showIncludeDependents: showIncludeDependents,
				showIncludeComments: showIncludeComments,
				showBriefDependencies: showBriefDependencies,
				showIds: showIds,
				depType: typeFlag,
				depWrite: makeDepWriteInvocation(),
				closeWrite: {
					calledAsDone: positional.length > 0 && positional[0] == "done",
					reasons: closeReasons,
					resolution: closeResolution,
					message: closeMessage,
					comment: closeComment,
					reasonFileSet: closeReasonFileSet,
					reasonFilePath: closeReasonFilePath,
					force: closeForce,
					continueFlag: closeContinue,
					noAuto: closeNoAuto,
					suggestNext: closeSuggestNext,
					claimNext: closeClaimNext,
					session: closeSession
				},
				reopenReason: reopenReason,
				depListSelection: selectDepList(depDirection, showIds.length),
				depTree: makeDepTreeInvocation(),
				graph: makeGraphInvocation(),
				comments: makeCommentsInvocation(),
				create: makeCreateInvocation(),
				history: makeHistoryInvocation(),
				events: makeEventsInvocation(),
				typesSections: typesSections,
				configKey: name == "config" && positional.length > 2 ? positional[2] : "",
				configSource: configSource,
				note: {
					issueId: name == "note" && positional.length > 1 ? positional[1] : "",
					textArgs: name == "note" && positional.length > 2 ? positional.slice(2) : [],
					stdinFlag: noteStdin,
					filePath: noteFile
				},
				unclaim: {
					issueIds: name == "unclaim" ? positional.slice(1) : [],
					force: claimForce,
					ifAssignee: claimIfAssignee,
					ifAssigneeSet: claimIfAssigneeSet,
					reason: unclaimReason
				},
				assign: {
					issueId: name == "assign" && positional.length > 1 ? positional[1] : "",
					assignee: name == "assign" && positional.length > 2 ? positional[2] : "",
					force: assignForce
				},
				priority: {
					issueId: name == "priority" && positional.length > 1 ? positional[1] : "",
					priorityRaw: name == "priority" && positional.length > 2 ? positional[2] : ""},
				deferReq: {
					issueIds: name == "defer" ? positional.slice(1) : [],
					until: deferUntil,
					reason: deferReason,
					reasonSet: deferReasonSet
				},
				undefer: {
					issueIds: name == "undefer" ? positional.slice(1) : []
				},
				reclaim: {
					olderThanCanonical: reclaimOlderThanCanonical,
					olderThanNegative: reclaimOlderThanNegative,
					ids: reclaimIds,
					idsSet: reclaimIdsSet,
					assignees: reclaimAssignees,
					assigneesSet: reclaimAssigneesSet,
					labels: reclaimLabels,
					labelsSet: reclaimLabelsSet,
					labelsAny: reclaimLabelsAny,
					labelsAnySet: reclaimLabelsAnySet,
					excludeLabels: reclaimExcludeLabels,
					excludeLabelsSet: reclaimExcludeLabelsSet,
					anyReplica: reclaimAnyReplica
				},
				update: makeUpdateInvocation(),
				exportReq: {
					outputPath: exportOutput,
					all: listAll,
					includeInfra: listIncludeInfra,
					scrub: exportScrub,
					includeMemories: exportIncludeMemories,
					noMemories: exportNoMemories,
					excludeOwners: exportExcludeOwners,
					verbose: exportVerbose
				},
				importReq: {
					positionalArgs: name == "import" ? positional.slice(1) : [],
					inputPath: importInput,
					dryRun: importDryRun,
					dedup: importDedup,
					allowStale: importAllowStale
				},
				hooksRun: {
					hookName: name == "hooks" && positional.length > 2 && positional[1] == "run" ? positional[2] : "",
					hookArgs: name == "hooks" && positional.length > 3 && positional[1] == "run" ? positional.slice(3) : []},
				quick: {
					titleArgs: name == "q" && positional.length > 1 ? positional.slice(1) : [],
					priorityRaw: listPriorityRaw != null ? listPriorityRaw : "2",
					issueType: typeFlag != "" ? typeFlag : "task",
					labels: listLabels,
					parentId: listParent
				},
				todo: {
					titleArgs: name == "todo" && positional.length > 2 && positional[1] == "add" ? positional.slice(2) : [],
					priority: switch listPriority {
						case IntPresent(value): value;
						case IntAbsent: 2;
					},
					description: todoDescription,
					all: listAll,
					doneIds: name == "todo" && positional.length > 2 && positional[1] == "done" ? positional.slice(2) : [],
					reason: todoReason
				},
				hooksInstall: {
					force: hooksInstallForce,
					shared: hooksInstallShared,
					chain: hooksInstallChain,
					beads: hooksInstallBeads
				},
				initReq: {
					prefix: initPrefix,
					prefixSet: initPrefixSet,
					stealth: initStealth,
					setupExclude: initSetupExclude,
					skipHooks: initSkipHooks,
					skipAgents: initSkipAgents,
					agentsTemplate: initAgentsTemplate,
					agentsProfile: initAgentsProfile,
					agentsFile: initAgentsFile,
					nonInteractive: initNonInteractive,
					role: initRole,
					fromJsonl: initFromJsonl,
					backend: initBackend,
					initIfMissing: initIfMissing,
					reinitLocal: initReinitLocal,
					force: initForce,
					discardRemote: initDiscardRemote,
					destroyToken: initDestroyToken,
					contributor: initContributor,
					team: initTeam,
					remote: initRemote,
					remoteSet: initRemoteSet,
					server: initServer,
					serverHost: initServerHost,
					serverPort: initServerPort,
					serverPortSet: initServerPortSet,
					serverSocket: initServerSocket,
					serverSocketSet: initServerSocketSet,
					serverUser: initServerUser,
					serverTls: initServerTls,
					sharedServer: initSharedServer,
					external: initExternal,
					debug: initDebug,
					proxiedServer: initProxiedServer,
					teamServer: initTeamServer,
					proxiedServerFlagUsed: initProxiedServerFlagUsed,
					removedBackendFlags: initRemovedBackendFlags
				},
				bootstrapReq: {
					dryRun: bootstrapDryRun,
					yes: bootstrapYes,
					nonInteractive: bootstrapNonInteractive
				},
				backupPath: name == "backup"
				&& positional.length > 2
				&& (positional[1] == "init" || positional[1] == "add" || positional[1] == "restore") ? positional[2] : "",
				backupRestoreForce: name == "backup" && positional.length > 1 && positional[1] == "restore" ? backupRestoreForce : false,
				resetForce: name == "admin" && positional.length > 1 && positional[1] == "reset" ? resetForce : false,
				primeReq: {
					full: primeFull,
					mcp: primeMcp,
					stealth: primeStealth,
					exportMode: primeExport,
					memoriesOnly: primeMemoriesOnly,
					noMemories: primeNoMemories,
					hookJson: primeHookJson,
					maxMemories: primeMaxMemories,
					maxMemoriesSet: primeMaxMemoriesSet,
					maxMemoryChars: primeMaxMemoryChars,
					maxMemoryCharsSet: primeMaxMemoryCharsSet
				},
				rulesReq: {
					path: rulesPath,
					threshold: rulesThreshold,
					group: rulesGroup,
					auto: rulesAuto,
					dryRun: rulesDryRun
				},
				deleteReq: {
					issueIds: name == "delete" && positional.length > 1 ? positional.slice(1) : [],
					fromFile: deleteFromFile,
					force: deleteForce,
					dryRun: deleteDryRun,
					cascade: deleteCascade
				},
				relationReq: {
					sourceId: (name == "duplicate" || name == "supersede" || name == "link") && positional.length > 1 ? positional[1] : "",
					targetId: name == "link" ? (positional.length > 2 ? positional[2] : "") : relationTarget,
					targetSet: name == "link" ? true : relationTargetSet,
					depType: linkTypeSet ? typeFlag : "blocks",
					depTypeSet: linkTypeSet
				},
				promoteReq: {
					wispId: name == "promote" && positional.length > 1 ? positional[1] : "",
					reason: promoteReason
				},
				epicReq: {
					eligibleOnly: epicEligibleOnly,
					dryRun: epicDryRun,
					reason: epicReason
				},
				rename: {
					oldId: name == "rename" && positional.length > 1 ? positional[1] : "",
					newId: name == "rename" && positional.length > 2 ? positional[2] : ""},
				renamePrefix: {
					newPrefix: name == "rename-prefix" && positional.length > 1 ? positional[1] : "",
					dryRun: renamePrefixDryRun,
					repair: renamePrefixRepair
				},
				duplicates: {
					autoMerge: duplicatesAutoMerge,
					dryRun: duplicatesDryRun
				},
				findDuplicates: {
					method: findDuplicatesMethod,
					threshold: findDuplicatesThreshold,
					status: listStatus,
					limit: switch listLimit {
						case IntAbsent: 50;
						case IntPresent(value): value;
					},
					model: findDuplicatesModel,
					maxRows: listMaxRows,
					maxRowsSource: listMaxRowsSource,
					maxRowsWarning: deferredMaxRowsWarning
				},
				maintenance: {
					force: maintenanceForce,
					dryRun: maintenanceDryRun,
					olderThanText: maintenanceOlderThanText,
					olderThanDays: switch maintenanceOlderThanDays {
						case IntPresent(value): value;
						case IntAbsent: command == Command.Gc ? 90 : 0;
					},
					pattern: maintenancePattern,
					ignoreReferences: maintenanceIgnoreReferences,
					days: maintenanceDays,
					skipDecay: maintenanceSkipDecay,
					skipDolt: maintenanceSkipDolt,
					cascade: maintenanceCascade,
					ephemeral: maintenanceEphemeral,
					dolt: maintenanceDolt,
					tier: maintenanceTier,
					all: listAll,
					id: issueFlagIds.length > 0 ? issueFlagIds[issueFlagIds.length - 1] : "",
					batchSize: maintenanceBatchSize,
					workers: maintenanceWorkers,
					stats: maintenanceStats,
					analyze: maintenanceAnalyze,
					apply: maintenanceApply,
					auto: maintenanceAuto,
					summary: maintenanceSummary,
					limit: switch listLimit {
						case IntPresent(value): value;
						case IntAbsent: 0;
					}
				},
				doctorReq: {
					pathArg: name == "doctor" && positional.length > 1 ? positional[1] : "",
					fix: doctorFix,
					yes: doctorYes,
					interactive: doctorInteractive,
					dryRun: doctorDryRun,
					fixChildParent: doctorFixChildParent,
					verbose: doctorVerbose,
					orchestrator: doctorOrchestrator,
					orchestratorDuplicatesThreshold: doctorDuplicatesThreshold,
					server: doctorServer,
					migration: doctorMigration,
					agent: doctorAgent,
					perf: doctorPerf,
					checkHealth: doctorCheckHealth,
					outputPath: doctorOutput,
					checkFlag: doctorCheck,
					clean: doctorClean,
					deep: doctorDeep
				},
				doltReq: {
					message: doltMessage,
					force: doltForce,
					remote: doltRemote,
					yes: doltYes,
					noAdopt: doltNoAdopt,
					strategy: doltStrategy,
					allowGitOrigin: doltAllowGitOrigin,
					dryRun: doltCleanDryRun,
					purgeDropped: doltCleanPurgeDropped,
					remoteName: name == "dolt"
					&& positional.length > 3
					&& positional[1] == "remote"
					&& (positional[2] == "add" || positional[2] == "remove" || positional[2] == "reset-data") ? positional[3] : "",
					remoteUrl: name == "dolt"
					&& positional.length > 4
					&& positional[1] == "remote"
					&& positional[2] == "add" ? positional[4] : "",
					setKey: name == "dolt" && positional.length > 2 && positional[1] == "set" ? positional[2] : "",
					setValue: name == "dolt" && positional.length > 3 && positional[1] == "set" ? positional[3] : "",
					updateConfig: name == "dolt" && positional.length > 1 && positional[1] == "set" ? doltUpdateConfig : false},
				syncReq: {
					remote: syncRemote,
					attempts: syncAttempts,
					yes: syncYes,
					noAdopt: syncNoAdopt
				},
				vcReq: {
					branchName: name == "branch" && positional.length > 1 ? positional[1] : "",
					branchNameSet: name == "branch" && positional.length > 1,
					diffFromRef: name == "diff" && positional.length > 1 ? positional[1] : "",
					diffToRef: name == "diff" && positional.length > 2 ? positional[2] : "",
					message: vcMessage,
					stdinFlag: vcStdin,
					mergeBranch: name == "vc" && positional.length > 2 && positional[1] == "merge" ? positional[2] : "",
					strategy: vcStrategy
				},
				conflictsReq: {
					issueIds: name == "conflicts"
					&& positional.length > 2
					&& (positional[1] == "show" || positional[1] == "resolve") ? positional.slice(2) : [],
					allFields: conflictsAllFields,
					table: conflictsTable,
					ours: conflictsOurs,
					theirs: conflictsTheirs,
					strategy: conflictsStrategy,
					all: conflictsAll,
					noCommit: conflictsNoCommit,
					conclude: conflictsConclude
				},
				mergeSlot: {
					holder: mergeSlotHolder,
					wait: mergeSlotWait
				},
				migrate: {
					yes: name == "migrate"
					&& (positional.length <= 1 || (positional[1] != "schema" && positional[1] != "sync")) ? migrateYes : false,
					dryRun: name == "migrate" && (positional.length <= 1 || positional[1] != "schema") ? migrateDryRun : false,
					updateRepoId: name == "migrate"
					&& (positional.length <= 1 || (positional[1] != "schema" && positional[1] != "sync")) ? migrateUpdateRepoId : false,
					inspect: name == "migrate"
					&& (positional.length <= 1 || (positional[1] != "schema" && positional[1] != "sync")) ? migrateInspect : false,
					force: name == "migrate" && (positional.length <= 1 || positional[1] != "sync") ? migrateForce : false,
					syncBranch: name == "migrate" && positional.length > 2 && positional[1] == "sync" ? positional[2] : ""},
				serveReq: {
					addr: serveAddr,
					allowNonLoopback: serveAllowNonLoopback,
					authTokenFile: serveAuthTokenFile,
					authTokenFileExplicit: serveAuthTokenFileExplicit,
					insecureNoAuth: serveInsecureNoAuth,
					allowedHosts: serveAllowedHosts
				}
			});
		}
		if (name == "version")
			return parsedCommand(Command.Version);
		if (name == "where")
			return parsedCommand(Command.Where);
		if (name == "info")
			return parsedCommand(Command.Info);
		if (name == "ping")
			return parsedCommand(Command.Ping);
		if (name == "status" || name == "stats")
			return parsedCommand(Command.Status);
		if (name == "count")
			return parsedCommand(Command.Count);
		if (name == "create" || name == "new") {
			if (!showHelp) {
				final createArgs = positional.slice(1);
				if (createArgs.length > 1)
					return usageFailure('accepts at most 1 arg(s), received ${createArgs.length}');
				// Cobra MarkFlagsMutuallyExclusive on create (cmd/bd/flags.go:24-31).
				if (createStdin) {
					if (createBodyFileSet)
						return usageFailure("if any flags in the group [stdin body-file] are set none of the others can be; [body-file stdin] were all set");
					if (createDescriptionFileSet)
						return
							usageFailure("if any flags in the group [stdin description-file] are set none of the others can be; [description-file stdin] were all set");
					if (createDescriptionSet)
						return
							usageFailure("if any flags in the group [stdin description] are set none of the others can be; [description stdin] were all set");
					if (createBodySet)
						return usageFailure("if any flags in the group [stdin body] are set none of the others can be; [body stdin] were all set");
					if (createMessageSet)
						return usageFailure("if any flags in the group [stdin message] are set none of the others can be; [message stdin] were all set");
				}
				if (createDesignSet && createDesignFileSet)
					return usageFailure("if any flags in the group [design design-file] are set none of the others can be; [design design-file] were all set");
				switch resolveCreateTitle(createArgs, listTitle, createMarkdownFile, createGraphFile, goQuote) {
					case Failure(message):
						return usageFailure(message);
					case Success(_):
				}
			}
			return parsedCommand(Command.Create);
		}
		if (name == "ready")
			return parsedCommand(Command.Ready);
		if (name == "search")
			return parsedCommand(Command.Search);
		if (name == "query")
			return parsedCommand(Command.Query);
		if (name == "stale")
			return parsedCommand(Command.Stale);
		if (name == "orphans")
			return parsedCommand(Command.Orphans);
		if (name == "children")
			return parsedCommand(Command.Children);
		if (name == "close" || name == "done") {
			showIds = positional.slice(1);
			return parsedCommand(Command.Close);
		}
		if (name == "reopen") {
			if (!showHelp && positional.length < 2)
				return usageFailure("requires at least 1 arg(s), only received 0");
			showIds = positional.slice(1);
			return parsedCommand(Command.Reopen);
		}
		if (name == "dep")
			return
				parsedCommand(depCycles ? Command.DepCycles : (depTree ? Command.DepTree : (depAdd ? Command.DepAdd : (depRemove ? Command.DepRemove : (depRelate ? Command.DepRelate : (depUnrelate ? Command.DepUnrelate : (depBlocksMode ? Command.DepBlocks : Command.DepList)))))));
		if (name == "blocked")
			return parsedCommand(Command.Blocked);
		if (name == "types")
			return parsedCommand(Command.Types);
		if (name == "statuses")
			return parsedCommand(Command.Statuses);
		if (graphCheck)
			return parsedCommand(Command.GraphCheck);
		if (graphView)
			return parsedCommand(Command.Graph);
		if (name == "comments") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			if (subcommand == "add") {
				if (!showHelp && positional.length < 3)
					return usageFailure("requires at least 1 arg(s), only received 0");
				return parsedCommand(Command.CommentsAdd);
			}
			// Upstream checks the arguments before it opens the store; `list` is a subcommand.
			if (!showHelp && subcommand != "list" && positional.length != 2) {
				if (positional.length < 2)
					return usageFailure("requires at least 1 arg(s), only received 0");
				return OutputFailure(argumentCheckOutput,
					handleErrorRespectJson(UsageInvalidArguments,
						CauseMessage(positional[2] == "add" ? misplacedCommentsAdd(subcommand) : COMMENTS_TAKES_ONE_ID)));
			}
			return parsedCommand(Command.Comments);
		}
		if (name == "label") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "add":
					if (!showHelp && positional.length < 4)
						return usageFailure('requires at least 2 arg(s), only received ${positional.length - 2}');
					showIds = positional.slice(2);
					return parsedCommand(Command.LabelAdd);
				case "remove":
					if (!showHelp && positional.length < 4)
						return usageFailure('requires at least 2 arg(s), only received ${positional.length - 2}');
					showIds = positional.slice(2);
					return parsedCommand(Command.LabelRemove);
				case "propagate":
					return unavailableUsage('label ${subcommand} is not available yet in this build');
				case "list":
					if (!showHelp && positional.length != 3)
						return usageFailure('accepts 1 arg(s), received ${positional.length - 2}');
					showIds = positional.slice(2);
					return parsedCommand(Command.LabelList);
				// Upstream list-all accepts and ignores extra arguments.
				case "list-all":
					return parsedCommand(Command.LabelListAll);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Label);
			}
		}
		if (name == "events") {
			switch eventsSubcommand {
				case "prune":
					return unavailableUsage("events prune is not available yet in this build");
				case "tail":
					if (eventsFollow && !showHelp)
						return unavailableUsage("events tail --follow is not available yet in this build");
					return parsedCommand(Command.EventsTail);
				// Upstream tail and export accept and ignore extra arguments.
				case "export":
					return parsedCommand(Command.EventsExport);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Events);
			}
		}
		if (name == "config") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "get":
					if (!showHelp && positional.length != 3)
						return usageFailure('accepts 1 arg(s), received ${positional.length - 2}');
					return parsedCommand(Command.ConfigGet);
				// Upstream list accepts and ignores extra arguments.
				case "list":
					return parsedCommand(Command.ConfigList);
				// Upstream show accepts and ignores extra arguments.
				case "show":
					return parsedCommand(Command.ConfigShow);
				// Upstream validate and drift accept and ignore extra arguments.
				case "validate":
					return parsedCommand(Command.ConfigValidate);
				case "drift":
					return parsedCommand(Command.ConfigDrift);
				case "set" | "set-many" | "unset" | "apply":
					return unavailableUsage('config ${subcommand} is not available yet in this build');
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Config);
			}
		}
		if (name == "history") {
			if (!showHelp && positional.length != 2)
				return usageFailure('accepts 1 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.History);
		}
		if (name == "hooks") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "install":
					return parsedCommand(Command.HooksInstall);
				case "uninstall":
					return parsedCommand(Command.HooksUninstall);
				case "list":
					return parsedCommand(Command.HooksList);
				case "run":
					if (!showHelp && positional.length < 3)
						return usageFailure("requires at least 1 arg(s), only received 0");
					return parsedCommand(Command.HooksRun);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Hooks);
			}
		}
		if (name == "admin") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "cleanup":
					return parsedCommand(Command.AdminCleanup);
				case "compact":
					return parsedCommand(Command.AdminCompact);
				case "reset":
					return parsedCommand(Command.AdminReset);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Admin);
			}
		}
		if (name == "backup") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "init" | "add":
					if (!showHelp && positional.length != 3)
						return GroupUsageFailure(handleError(UsageInvalidArguments, CauseMessage('accepts 1 arg(s), received ${positional.length - 2}')),
							Command.BackupInit);
					return parsedCommand(Command.BackupInit);
				case "sync":
					return parsedCommand(Command.BackupSync);
				case "remove" | "rm":
					return parsedCommand(Command.BackupRemove);
				case "status":
					return parsedCommand(Command.BackupStatus);
				case "restore":
					if (!showHelp && positional.length > 3)
						return GroupUsageFailure(handleError(UsageInvalidArguments,
							CauseMessage('accepts at most 1 arg(s), received ${positional.length - 2}')),
							Command.BackupRestore);
					return parsedCommand(Command.BackupRestore);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Backup);
			}
		}
		if (name == "dolt") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "commit":
					return parsedCommand(Command.DoltCommit);
				case "push":
					return parsedCommand(Command.DoltPush);
				case "pull":
					return parsedCommand(Command.DoltPull);
				case "show":
					return parsedCommand(Command.DoltShow);
				case "status":
					return parsedCommand(Command.DoltStatus);
				case "remote":
					final remoteSub = positional.length > 2 ? positional[2] : "";
					switch remoteSub {
						case "add":
							if (!showHelp && positional.length != 5)
								return usageFailure('accepts 2 arg(s), received ${positional.length - 3}');
							return parsedCommand(Command.DoltRemoteAdd);
						case "list":
							return parsedCommand(Command.DoltRemoteList);
						case "remove":
							if (!showHelp && positional.length != 4)
								return usageFailure('accepts 1 arg(s), received ${positional.length - 3}');
							return parsedCommand(Command.DoltRemoteRemove);
						case "reset-data":
							if (!showHelp && positional.length != 4)
								return usageFailure('accepts 1 arg(s), received ${positional.length - 3}');
							return parsedCommand(Command.DoltRemoteResetData);
						case _:
							return parsedCommand(Command.DoltRemote);
					}
				case "clean-databases":
					return parsedCommand(Command.DoltCleanDatabases);
				case "start":
					return parsedCommand(Command.DoltStart);
				case "stop":
					return parsedCommand(Command.DoltStop);
				case "test":
					return parsedCommand(Command.DoltTest);
				case "set":
					if (!showHelp && positional.length != 4)
						return usageFailure('accepts 2 arg(s), received ${positional.length - 2}');
					return parsedCommand(Command.DoltSet);
				case "killall":
					return parsedCommand(Command.DoltKillall);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Dolt);
			}
		}
		if (name == "serve") {
			if (!showHelp && positional.length > 1)
				return UsageFailure(handleError(UsageUnknownCommand, CauseMessage('unknown command ${goQuote(positional[1])} for "bd serve"')));
			return parsedCommand(Command.Serve);
		}
		if (name == "conflicts") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "list":
					if (!showHelp && positional.length > 2)
						return usageFailure('unknown command ${goQuote(positional[2])} for "bd conflicts list"');
					return parsedCommand(Command.ConflictsList);
				case "show":
					if (!showHelp && positional.length > 3)
						return usageFailure('accepts at most 1 arg(s), received ${positional.length - 2}');
					return parsedCommand(Command.ConflictsShow);
				case "resolve":
					return parsedCommand(Command.ConflictsResolve);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Conflicts);
			}
		}
		if (name == "merge-slot") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "create":
					if (!showHelp && positional.length > 2)
						return usageFailure('unknown command ${goQuote(positional[2])} for "bd merge-slot create"');
					return parsedCommand(Command.MergeSlotCreate);
				case "check":
					if (!showHelp && positional.length > 2)
						return usageFailure('unknown command ${goQuote(positional[2])} for "bd merge-slot check"');
					return parsedCommand(Command.MergeSlotCheck);
				case "acquire":
					if (!showHelp && positional.length > 2)
						return usageFailure('unknown command ${goQuote(positional[2])} for "bd merge-slot acquire"');
					return parsedCommand(Command.MergeSlotAcquire);
				case "release":
					if (!showHelp && positional.length > 2)
						return usageFailure('unknown command ${goQuote(positional[2])} for "bd merge-slot release"');
					return parsedCommand(Command.MergeSlotRelease);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.MergeSlot);
			}
		}
		if (name == "branch") {
			if (!showHelp && positional.length > 2)
				return usageFailure('accepts at most 1 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.Branch);
		}
		if (name == "diff") {
			if (!showHelp && positional.length != 3)
				return usageFailure('accepts 2 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.Diff);
		}
		if (name == "vc") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "status":
					return parsedCommand(Command.VcStatus);
				case "commit":
					return parsedCommand(Command.VcCommit);
				case "merge":
					if (!showHelp && positional.length != 3)
						return usageFailure('accepts 1 arg(s), received ${positional.length - 2}');
					return parsedCommand(Command.VcMerge);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Vc);
			}
		}
		if (name == "sync")
			return parsedCommand(Command.Sync);
		if (name == "list") {
			// Upstream listCmd's cobra Args, which run after flag parsing and --help but before the pre-run.
			if (!showHelp && positional.length > 1)
				return usageFailure(listArgumentsRefusal(positional.slice(1)));
			return parsedCommand(Command.List);
		}
		if (name == "update") {
			if (!showHelp) {
				if (updateStdinSet && updateBodyFileSet)
					return usageFailure("if any flags in the group [stdin body-file] are set none of the others can be; [body-file stdin] were all set");
				if (updateStdinSet && updateDescriptionFileSet)
					return
						usageFailure("if any flags in the group [stdin description-file] are set none of the others can be; [description-file stdin] were all set");
				if (updateStdinSet && updateDescriptionSet)
					return usageFailure("if any flags in the group [stdin description] are set none of the others can be; [description stdin] were all set");
				if (updateStdinSet && updateBodySet)
					return usageFailure("if any flags in the group [stdin body] are set none of the others can be; [body stdin] were all set");
				if (updateStdinSet && updateMessageSet)
					return usageFailure("if any flags in the group [stdin message] are set none of the others can be; [message stdin] were all set");
				if (updateDesignSet && updateDesignFileSet)
					return usageFailure("if any flags in the group [design design-file] are set none of the others can be; [design design-file] were all set");
				if (updateForceSet && updateIfAssigneeSet)
					return usageFailure("if any flags in the group [force if-assignee] are set none of the others can be; [force if-assignee] were all set");
				if (positional.length <= 1) {
					final allowFallback = UpdateRules.allowLastTouchedFallback(environment.value("BD_LAST_TOUCHED_FALLBACK"),
						environment.value("BD_NON_INTERACTIVE"), environment.value("CI"), stdinIsTerminal());
					if (!allowFallback)
						return OutputFailure(argumentCheckOutput,
							handleErrorRespectJson(UsageMissingArgument,
								CauseMessage("no issue ID provided (the last-touched fallback only applies in interactive sessions; pass an explicit issue ID or set BD_LAST_TOUCHED_FALLBACK=1)")));
				}
			}
			return parsedCommand(Command.Update);
		}
		if (name == "show" || name == "view")
			return parsedCommand(Command.Show);
		if (name == "note") {
			if (!showHelp && noteStdinSet && noteFileSet)
				return usageFailure("if any flags in the group [stdin file] are set none of the others can be; [file stdin] were all set");
			if (!showHelp && positional.length < 2)
				return usageFailure("requires at least 1 arg(s), only received 0");
			if (!showHelp) {
				final typoRefusal = validateNoteTargetId(positional[1]);
				if (typoRefusal != null)
					return OutputFailure(argumentCheckOutput, handleErrorRespectJson(UsageInvalidArguments, CauseMessage(typoRefusal)));
			}
			return parsedCommand(Command.Note);
		}
		if (name == "export")
			return parsedCommand(Command.Export);
		if (name == "q") {
			if (!showHelp && positional.length < 2)
				return usageFailure("requires at least 1 arg(s), only received 0");
			return parsedCommand(Command.Quick);
		}
		if (name == "todo") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "add":
					if (!showHelp && positional.length < 3)
						return usageFailure("requires at least 1 arg(s), only received 0");
					return parsedCommand(Command.TodoAdd);
				case "list":
					return parsedCommand(Command.TodoList);
				case "done":
					if (!showHelp && positional.length < 3)
						return usageFailure("requires at least 1 arg(s), only received 0");
					return parsedCommand(Command.TodoDone);
				case _:
					return parsedCommand(Command.Todo);
			}
		}
		if (name == "import")
			return parsedCommand(Command.Import);
		if (name == "init")
			return parsedCommand(Command.Init);
		if (name == "bootstrap")
			return parsedCommand(Command.Bootstrap);
		if (name == "prime")
			return parsedCommand(Command.Prime);
		if (name == "context")
			return parsedCommand(Command.Context);
		if (name == "rules") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "audit":
					return parsedCommand(Command.RulesAudit);
				case "compact":
					return parsedCommand(Command.RulesCompact);
				case _:
					return parsedCommand(Command.Rules);
			}
		}
		if (name == "delete")
			return parsedCommand(Command.Delete);
		if (name == "duplicate") {
			if (!showHelp && positional.length != 2)
				return GroupUsageFailure(handleError(UsageInvalidArguments, CauseMessage('accepts 1 arg(s), received ${positional.length - 1}')),
					Command.Duplicate);
			return parsedCommand(Command.Duplicate);
		}
		if (name == "supersede") {
			if (!showHelp && positional.length != 2)
				return GroupUsageFailure(handleError(UsageInvalidArguments, CauseMessage('accepts 1 arg(s), received ${positional.length - 1}')),
					Command.Supersede);
			return parsedCommand(Command.Supersede);
		}
		if (name == "link") {
			if (!showHelp && positional.length != 3)
				return usageFailure('accepts 2 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.Link);
		}
		if (name == "promote") {
			if (!showHelp && positional.length != 2)
				return usageFailure('accepts 1 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.Promote);
		}
		if (name == "epic") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			return switch subcommand {
				case "status": parsedCommand(Command.EpicStatus);
				case "close-eligible": parsedCommand(Command.EpicCloseEligible);
				case _: parsedCommand(Command.Epic);
			};
		}
		if (name == "rename") {
			if (!showHelp && positional.length != 3)
				return usageFailure('accepts 2 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.Rename);
		}
		if (name == "rename-prefix") {
			if (!showHelp && positional.length != 2)
				return usageFailure('accepts 1 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.RenamePrefix);
		}
		if (name == "duplicates")
			return parsedCommand(Command.Duplicates);
		if (name == "find-duplicates" || name == "find-dups")
			return parsedCommand(Command.FindDuplicates);
		if (name == "purge")
			return parsedCommand(Command.Purge);
		if (name == "prune")
			return parsedCommand(Command.Prune);
		if (name == "compact")
			return parsedCommand(Command.Compact);
		if (name == "gc")
			return parsedCommand(Command.Gc);
		if (name == "doctor")
			return parsedCommand(Command.Doctor);
		if (name == "migrate") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "schema":
					if (!showHelp && positional.length > 2)
						return UsageFailure(handleError(UsageUnknownCommand, CauseMessage('unknown command "${positional[2]}" for "bd migrate schema"')));
					return parsedCommand(Command.MigrateSchema);
				case "sync":
					if (!showHelp && positional.length != 3)
						return usageFailure('accepts 1 arg(s), received ${positional.length - 2}');
					return parsedCommand(Command.MigrateSync);
				case "hooks" | "issues" | "legacy-sqlite" | "from-server-to-proxied-server" | "from-proxied-server-to-server" |
					"from-shared-server-to-proxied-server" | "from-proxied-server-to-shared-server":
					return unavailableUsage('migrate ${subcommand} is not available yet in this build');
				case _:
					return parsedCommand(Command.Migrate);
			}
		}
		if (name == "upgrade") {
			final subcommand = positional.length > 1 ? positional[1] : "";
			switch subcommand {
				case "status":
					return parsedCommand(Command.UpgradeStatus);
				case "review":
					return parsedCommand(Command.UpgradeReview);
				case "ack":
					return parsedCommand(Command.UpgradeAck);
				// With no subcommand or an unknown one, upstream prints the group help.
				case _:
					return parsedCommand(Command.Upgrade);
			}
		}
		if (name == "unclaim") {
			if (!showHelp && claimForceSet && claimIfAssigneeSet)
				return usageFailure("if any flags in the group [force if-assignee] are set none of the others can be; [force if-assignee] were all set");
			if (!showHelp && positional.length < 2)
				return usageFailure("requires at least 1 arg(s), only received 0");
			if (!showHelp && claimIfAssigneeSet && claimIfAssignee == "")
				return OutputFailure(argumentCheckOutput, handleErrorRespectJson(UsageInvalidFlagValue, CauseMessage(UNCLAIM_EMPTY_IF_ASSIGNEE)));
			return parsedCommand(Command.Unclaim);
		}
		if (name == "assign") {
			if (!showHelp && positional.length != 3)
				return usageFailure('accepts 2 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.Assign);
		}
		if (name == "priority") {
			if (!showHelp && positional.length != 3)
				return usageFailure('accepts 2 arg(s), received ${positional.length - 1}');
			return parsedCommand(Command.Priority);
		}
		if (name == "defer") {
			if (!showHelp && positional.length < 2)
				return usageFailure("requires at least 1 arg(s), only received 0");
			return parsedCommand(Command.Defer);
		}
		if (name == "undefer") {
			if (!showHelp && positional.length < 2)
				return usageFailure("requires at least 1 arg(s), only received 0");
			return parsedCommand(Command.Undefer);
		}
		if (name == "reclaim") {
			if (!showHelp && positional.length > 1)
				return UsageFailure(handleError(UsageUnknownCommand, CauseMessage('unknown command ${goQuote(positional[1])} for "bd reclaim"')));
			return parsedCommand(Command.Reclaim);
		}
		// The hidden BeadsHX snapshot extension takes no argument (cobra.NoArgs).
		if (name == "snapshot") {
			if (!showHelp && positional.length > 1)
				return UsageFailure(handleError(UsageUnknownCommand, CauseMessage('unknown command "${positional[1]}" for "bd snapshot"')));
			return parsedCommand(Command.Snapshot);
		}
		if (!helpCommand)
			return UnknownCommand(name);
		// `bd help help` shows what `bd help --help` shows in this build: the root help.
		if (name != "help")
			helpTopic = isUpstreamCommandName(name) ? UnportedHelpTopic(name) : UnknownHelpTopic(helpArguments);
		return parsedCommand(Command.RootHelp);
	}

	/**
		Upstream listCmd's Args: the first argument that names a list flag
		(upstream knownListFlags) gets a hint, and other arguments the general
		refusal.
	**/
	static function listArgumentsRefusal(arguments:Array<String>):String {
		for (argument in arguments)
			switch argument {
				case "ready" | "tree" | "flat" | "all" | "long" | "watch" | "pretty" | "pinned" | "overdue":
					return 'unknown argument "${argument}"; did you mean "--${argument}" or \'bd ${argument}\'?';
				case _:
			}
		return "bd list does not accept positional arguments; use flags instead (see bd list --help)";
	}

	/** Upstream validateCommentsArgs for `bd comments <id> add ...`. */
	static function misplacedCommentsAdd(issueId:String):String {
		return '"bd comments <issue-id> add ..." is not valid — the subcommand must come first.\n\n'
			+ 'To add a comment, run:\n  bd comments add <issue-id> <text>\n\n'
			+ 'Example:\n  bd comments add ${issueId} "your comment"\n\nSee: bd comments --help';
	}

	static function isBooleanFlagValue(value:String):Bool {
		return switch value {
			case "1" | "t" | "T" | "true" | "TRUE" | "True" | "0" | "f" | "F" | "false" | "FALSE" | "False": true;
			case _: false;
		};
	}

	static function isListBooleanFlag(flag:String):Bool {
		return switch flag {
			case "--all" | "--reverse" | "--ready" | "--no-assignee" | "--no-labels" | "--empty-description" | "--skip-labels" | "--brief" | "--pinned" |
				"--no-pinned" | "--include-templates" | "--include-gates" | "--include-infra" | "--no-parent" | "--deferred" | "--overdue" | "--flat" |
				"--long" | "--tree" | "--pretty" | "--no-pager" | "--plain" | "--unassigned" | "--include-deferred" | "--include-ephemeral" | "--claim" |
				"--gated" | "--explain" | "--parse-only": true;
			case _: false;
		};
	}

	static function countGroupFlag(flag:String):Null<CountGroup> {
		return switch flag {
			case "--by-status": CountGroup.ByStatus;
			case "--by-priority": CountGroup.ByPriority;
			case "--by-type": CountGroup.ByType;
			case "--by-assignee": CountGroup.ByAssignee;
			case "--by-label": CountGroup.ByLabel;
			case _: null;
		};
	}

	static function isCountFilterFlag(flag:String):Bool {
		return switch flag {
			case "--status" | "-s" | "--priority" | "-p" | "--assignee" | "-a" | "--type" | "-t" | "--label" | "-l" | "--label-any" | "--title" | "--id" |
				"--title-contains" | "--desc-contains" | "--notes-contains" | "--created-after" | "--created-before" | "--updated-after" |
				"--updated-before" | "--closed-after" | "--closed-before" | "--empty-description" | "--no-assignee" | "--no-labels" | "--priority-min" |
				"--priority-max" | "--include-infra": true;
			case _: false;
		};
	}

	/** The flags of ready that list does not have. */
	static function isReadyOnlyFlag(flag:String):Bool {
		return switch flag {
			case "--mol" | "--plain" | "--unassigned" | "-u" | "--include-deferred" | "--include-ephemeral" | "--claim" | "--gated" | "--explain": true;
			case _: false;
		};
	}

	static function isReadyFilterFlag(flag:String):Bool {
		return switch flag {
			case "--assignee" | "-a" | "--priority" | "-p" | "--sort" | "-s" | "--type" | "-t" | "--label" | "-l" | "--label-any" | "--exclude-label" |
				"--label-pattern" | "--label-regex" | "--limit" | "-n" | "--parent" | "--mol-type" | "--exclude-type" | "--metadata-field" |
				"--has-metadata-key" | "--offset" | "--max-rows" | "--brief" | "--pretty" | "--plain" | "--unassigned" | "-u" | "--include-deferred" |
				"--include-ephemeral" | "--claim" | "--gated" | "--mol" | "--explain": true;
			case _: false;
		};
	}

	static function isSearchFilterFlag(flag:String):Bool {
		return switch flag {
			case "--status" | "-s" | "--assignee" | "-a" | "--type" | "-t" | "--label" | "-l" | "--label-any" | "--limit" | "-n" | "--long" | "--sort" |
				"--reverse" | "-r" | "--created-after" | "--created-before" | "--updated-after" | "--updated-before" | "--closed-after" | "--closed-before" |
				"--priority-min" | "--priority-max" | "--desc-contains" | "--notes-contains" | "--external-contains" | "--empty-description" |
				"--no-assignee" | "--no-labels" | "--metadata-field" | "--has-metadata-key": true;
			case _: false;
		};
	}

	static function isQueryFilterFlag(flag:String):Bool {
		return switch flag {
			case "--all" | "-a" | "--limit" | "-n" | "--long" | "--offset" | "--reverse" | "-r" | "--sort" | "--parse-only": true;
			case _: false;
		};
	}

	static function isStaleFilterFlag(flag:String):Bool {
		return switch flag {
			case "--status" | "-s" | "--limit" | "-n": true;
			case _: false;
		};
	}

	static function isGraphViewFlag(flag:String):Bool {
		return flag == "--open" || flag == "--dot" || flag == "--html" || flag == "--compact" || flag == "--box";
	}

	static function isDepTreeFilterFlag(flag:String):Bool {
		return flag == "--status" || flag == "--reverse" || flag == "--max-rows";
	}

	/**
		pflag's name for an int flag of the command in `path`: `-s, --name` when the
		flag has a shorthand. Null when the command has no such int flag, and when
		`typed` is a shorthand that its flag lacks.
	**/
	static function integerFlagName(flag:IntegerFlag, typed:String, path:Array<String>):Null<String> {
		final command = path.length > 0 ? path[0] : "";
		final subcommand = path.length > 1 ? path[1] : "";
		final name:Null<String> = switch [flag, command] {
			case [
				LimitFlag,
				"list" | "ready" | "search" | "query" | "stale" | "find-duplicates" | "find-dups"
			]: "-n, --limit";
			// `bd history` declares --limit without the -n shorthand.
			case [LimitFlag, "history"]: "--limit";
			case [LimitFlag, "admin"] if (subcommand == "compact"): "--limit";
			case [OffsetFlag, "list" | "ready" | "query"]: "--offset";
			case [MaxRowsFlag, "list" | "ready" | "find-duplicates" | "find-dups"]: "--max-rows";
			case [MaxRowsFlag, "graph"] if (subcommand != "check"): "--max-rows";
			case [MaxRowsFlag, "dep"] if (subcommand == "tree"): "--max-rows";
			case [PriorityFlag, "ready" | "count"]: "-p, --priority";
			case [PriorityFlag, "todo"] if (subcommand == "add"): "-p, --priority";
			case [PriorityMinFlag, "count"]: "--priority-min";
			case [PriorityMaxFlag, "count"]: "--priority-max";
			case [DaysFlag, "stale"]: "-d, --days";
			case [DaysFlag, "compact"]: "--days";
			case [MaxDepthFlag, "dep"] if (subcommand == "tree"): "-d, --max-depth";
			case [EstimateFlag, "create" | "new" | "update"]: "-e, --estimate";
			case [ServerPortFlag, "init"]: "--server-port";
			case [PrimeMaxMemoriesFlag, "prime"]: "--max-memories";
			case [PrimeMaxMemoryCharsFlag, "prime"]: "--max-memory-chars";
			case [OlderThanFlag, "gc"]: "--older-than";
			case [OlderThanFlag, "admin"] if (subcommand == "cleanup"): "--older-than";
			case [TierFlag, "admin"] if (subcommand == "compact"): "--tier";
			case [BatchSizeFlag, "admin"] if (subcommand == "compact"): "--batch-size";
			case [WorkersFlag, "admin"] if (subcommand == "compact"): "--workers";
			case [DoctorDuplicatesThresholdFlag, "doctor"]: "--orchestrator-duplicates-threshold";
			case [AttemptsFlag, "sync"]: "--attempts";
			case _: null;
		};
		if (name == null || (!StringTools.startsWith(typed, "--") && !StringTools.startsWith(name, typed + ",")))
			return null;
		return name;
	}

	/** pflag's error for a flag, as typed, that has no value after it. */
	static function missingArgument(typed:String):String {
		return StringTools.startsWith(typed, "--") ? 'flag needs an argument: ${typed}' : 'flag needs an argument: \'${typed.charAt(1)}\' in ${typed}';
	}

	/**
		pflag's error for a flag, as typed, that the command does not have. A
		shorthand error quotes the whole `argument`, such as `-n5`.
	**/
	static function unknownFlag(typed:String, argument:String):String {
		return StringTools.startsWith(typed, "--") ? 'unknown flag: ${typed}' : 'unknown shorthand flag: \'${typed.charAt(1)}\' in ${argument}';
	}

	/** A bool flag as pflag names it in a value error: with its shorthand, such as `-r, --reverse`. */
	static function pflagName(typed:String, path:Array<String>):String {
		return switch typed {
			case "--reverse" | "-r": "-r, --reverse";
			case "--watch" | "-w": "-w, --watch";
			case "--unassigned" | "-u": "-u, --unassigned";
			case "--force" | "-f"
				if (path.length > 0
					&& (path[0] == "close"
						|| path[0] == "done"
						|| path[0] == "delete"
						|| path[0] == "purge"
						|| path[0] == "prune"
						|| path[0] == "compact"
						|| path[0] == "gc"
						|| (path[0] == "admin" && path.length > 1 && path[1] == "cleanup"))):
				"-f, --force";
			case "--fix" if (path.length > 0 && path[0] == "doctor"): "--fix";
			case "--fix" | "-f": "-f, --fix";
			case "--interactive" | "-i" if (path.length > 0 && path[0] == "doctor"): "-i, --interactive";
			case "--verbose" if (path.length > 0 && path[0] == "export"): "--verbose";
			case "--verbose" | "-v": "-v, --verbose";
			case "--quiet" | "-q": "-q, --quiet";
			case "--version" | "-V": "-V, --version";
			case "--help" | "-h": "-h, --help";
			case "--yes" if (path.length > 0 && path[0] == "migrate"): "--yes";
			case "--yes" | "-y": "-y, --yes";
			// Only query's --all has a shorthand.
			case "--all" | "-a" if (path.length > 0 && path[0] == "query"): "-a, --all";
			case _: typed;
		};
	}

	/** The root's bool flags, which cobra's command search knows; it takes no value after them. */
	static function isRootBooleanFlag(flag:String):Bool {
		return switch flag {
			case "--json" | "--sandbox" | "--readonly" | "--global" | "--cpu-profile" | "--verbose" | "-v" | "--quiet" | "-q" | "--ignore-schema-skew" |
				"--no-color" | "--version" | "-V": true;
			case _: false;
		};
	}

	/** The shorthands that only the root reads: every command inherits -q, -v and -C, and has -h. */
	static function isRootShorthand(typed:String):Bool {
		return typed == "-q" || typed == "-v" || typed == "-C" || typed == "-h";
	}

	/**
		Whether cobra's command search takes the argument after `argument` as
		the flag's value. Until it finds the command, the search knows only the
		root's flags, so this holds for any other `--flag` without "=" and any
		other two-letter `-x`, also when the command has it as a bool flag.
		The help flag counts too, because cobra adds it after the search.
	**/
	static function searchTakesValue(argument:String):Bool {
		final shaped = (StringTools.startsWith(argument, "--") || (argument.length == 2 && StringTools.startsWith(argument, "-")))
			&& argument.indexOf("=") < 0;
		return shaped && !isRootBooleanFlag(argument);
	}

	/**
		Cobra's command search: stripFlags (command.go:674-713 in cobra v1.10.2)
		over the root's flags, which gives the first argument that can name the
		command. Why: cobra finds the command before pflag reads any flag, and
		the search treats flags its own way. What: the index of that argument
		in `args`, or -1 when the search finds none, so the root runs. How: it
		stops at `--`; it takes the argument after a flag that `searchTakesValue`
		accepts as that flag's value, also when that argument is a flag itself,
		and stops when at most that one argument is left; it skips any other
		argument that starts with `-`. argsMinusFirstX (command.go:718-750)
		then removes this same argument and no other.
	**/
	static function searchCommandIndex(args:Array<String>):Int {
		var index = 0;
		while (index < args.length) {
			final argument = args[index];
			index++;
			if (argument == "--")
				return -1;
			if (searchTakesValue(argument)) {
				if (args.length - index <= 1)
					return -1;
				index++;
				continue;
			}
			if (argument != "" && !StringTools.startsWith(argument, "-"))
				return index - 1;
		}
		return -1;
	}

	/**
		Cobra's second-level `stripFlags` when `args[commandIndex] == "comments"`:
		removes `args[commandIndex]` (matching `argsMinusFirstX`), skips root
		bool flags and `comments`'s own `--local-time` bool flag, skips the
		argument after any `searchTakesValue` flag, stops at `--`, and returns
		the first remaining positional token (e.g. `"add"` or `"list"`), or `""`.
	**/
	static function searchCommentsSubcommand(args:Array<String>, commandIndex:Int):String {
		final remaining = new Array<String>();
		for (i in 0...args.length)
			if (i != commandIndex)
				remaining.push(args[i]);
		var index = 0;
		while (index < remaining.length) {
			final argument = remaining[index];
			index++;
			if (argument == "--")
				return "";
			if (argument == "--local-time")
				continue;
			if (searchTakesValue(argument)) {
				if (remaining.length - index <= 1)
					return "";
				index++;
				continue;
			}
			if (argument != "" && !StringTools.startsWith(argument, "-"))
				return argument;
		}
		return "";
	}

	/**
		Cobra's second-level `stripFlags` when `args[commandIndex] == "todo"`:
		removes `args[commandIndex]`, skips root bool flags, consumes the next
		argument after any `searchTakesValue` flag (including unknown flags such
		as `--all`, matching Cobra's `todo --all list` behavior), stops at `--`,
		and returns the first remaining positional token (`"add"`, `"list"`, or
		`"done"`), or `""`.
	**/
	static function searchTodoSubcommand(args:Array<String>, commandIndex:Int):String {
		final remaining = new Array<String>();
		for (i in 0...args.length)
			if (i != commandIndex)
				remaining.push(args[i]);
		var index = 0;
		while (index < remaining.length) {
			final argument = remaining[index];
			index++;
			if (argument == "--")
				return "";
			if (searchTakesValue(argument)) {
				if (remaining.length - index <= 1)
					return "";
				index++;
				continue;
			}
			if (argument != "" && !StringTools.startsWith(argument, "-"))
				return argument;
		}
		return "";
	}

	/**
		Cobra's third-level `stripFlags` when `args[commandIndex] == "dolt"` and its
		first subcommand is `"remote"`: returns the first positional token after
		`"remote"` (e.g. `"reset-data"`), or `""`.
	**/
	static function searchDoltRemoteSubcommand(args:Array<String>, commandIndex:Int):String {
		final remaining = new Array<String>();
		for (i in 0...args.length)
			if (i != commandIndex)
				remaining.push(args[i]);
		var index = 0;
		var sawRemote = false;
		while (index < remaining.length) {
			final argument = remaining[index];
			index++;
			if (argument == "--")
				return "";
			if (searchTakesValue(argument)) {
				if (remaining.length - index <= 1)
					return "";
				index++;
				continue;
			}
			if (argument != "" && !StringTools.startsWith(argument, "-")) {
				if (!sawRemote) {
					if (argument != "remote")
						return "";
					sawRemote = true;
				} else {
					return argument;
				}
			}
		}
		return "";
	}

	/** An argument that pflag reads as a group of shorthands, such as `-tbug`, `-rn1` or `-r=false`. */
	static function isShorthandGroup(argument:String):Bool {
		return argument.length > 2 && argument.charAt(0) == "-" && argument.charAt(1) != "-";
	}

	/** What a shorthand letter is on the ported commands; -a is query's bool --all and value elsewhere, -f is comments add/create --file and orphans/close bool, -r is close/reopen/unclaim --reason and bool elsewhere, -m is create/close/update --message, -e is create/update --estimate, -o is export --output, -i is import --input, -v is unknown on export (shadowed by local --verbose). */
	static function shorthandKind(letter:String, queryCommand:Bool, commentsAddCommand:Bool, createCommand:Bool, closeOrReopenCommand:Bool, closeCommand:Bool,
			unclaimCommand:Bool, updateCommand:Bool, exportCommand:Bool, importCommand:Bool, bootstrapCommand:Bool, reasonShorthandValue:Bool,
			doctorCommand:Bool, doltCommitCommand:Bool = false):ShorthandKind {
		return switch letter {
			case "a": queryCommand ? BooleanShorthand : ValueShorthand;
			case "f": (commentsAddCommand || createCommand) ? ValueShorthand : BooleanShorthand;
			case "e": (createCommand || updateCommand) ? ValueShorthand : UnknownShorthand;
			case "r": (closeOrReopenCommand || unclaimCommand || reasonShorthandValue) ? ValueShorthand : BooleanShorthand;
			case "m": (createCommand || closeCommand || updateCommand || doltCommitCommand) ? ValueShorthand : UnknownShorthand;
			case "o": (exportCommand || doctorCommand) ? ValueShorthand : UnknownShorthand;
			case "i": importCommand ? ValueShorthand : (doctorCommand ? BooleanShorthand : UnknownShorthand);
			case "y": (bootstrapCommand || doctorCommand) ? BooleanShorthand : UnknownShorthand;
			case "v": exportCommand ? UnknownShorthand : BooleanShorthand;
			case "h" | "u" | "w" | "q" | "V": BooleanShorthand;
			case "C" | "s" | "t" | "p" | "n" | "l" | "d" | "b": ValueShorthand;
			case _: UnknownShorthand;
		};
	}

	/**
		Why: pflag reads `-abc` as the shorthands a, b and c. A shorthand that
		takes a value takes the rest of the group, after an optional "=", or
		else the next argument.

		What: the group's flags in order, each as `-x` with the rest of the
		group for pflag's messages. A bool shorthand followed by "=" keeps its
		value (`-r=false`) and ends the group. A value shorthand is followed by
		its value when the group holds one. The tokens stop at a letter that no
		ported command has, where pflag stops with an error.
	**/
	static function expandShorthands(argument:String, queryCommand:Bool, commentsAddCommand:Bool, createCommand:Bool, closeOrReopenCommand:Bool,
			closeCommand:Bool, unclaimCommand:Bool, updateCommand:Bool, exportCommand:Bool, importCommand:Bool, bootstrapCommand:Bool,
			reasonShorthandValue:Bool, doctorCommand:Bool, doltCommitCommand:Bool = false):Array<ArgumentToken> {
		final tokens = new Array<ArgumentToken>();
		var rest = argument.substr(1);
		while (rest.length > 0) {
			final flag = "-" + rest.charAt(0);
			final flagArgument = "-" + rest;
			// pflag's '-f=value' form needs a value after the "=".
			final valueAfterEquals = rest.length > 2 && rest.charAt(1) == "=";
			switch shorthandKind(rest.charAt(0), queryCommand, commentsAddCommand, createCommand, closeOrReopenCommand, closeCommand, unclaimCommand,
				updateCommand, exportCommand, importCommand, bootstrapCommand, reasonShorthandValue, doctorCommand, doltCommitCommand) {
				case UnknownShorthand:
					tokens.push({text: flag, flagArgument: flagArgument, grouped: true});
					return tokens;
				case BooleanShorthand if (valueAfterEquals):
					tokens.push({text: flag + rest.substr(1), flagArgument: flagArgument, grouped: true});
					return tokens;
				case BooleanShorthand:
					tokens.push({text: flag, flagArgument: flagArgument, grouped: true});
					rest = rest.substr(1);
				case ValueShorthand:
					tokens.push({text: flag, flagArgument: flagArgument, grouped: true});
					if (rest.length > 1)
						tokens.push({text: valueAfterEquals ? rest.substr(2) : rest.substr(1), flagArgument: flagArgument, grouped: true});
					return tokens;
			}
		}
		return tokens;
	}

	/**
		Whether cobra's help command finds an upstream command for `name`: the
		name or an alias of a command of upstream's root, hidden ones too, as
		compatibility/upstream-v1.2.1-command-inventory.json.gz lists them for
		both build profiles, with cobra's own `help` and `completion`. Cobra
		adds `__complete` only when it runs it, and it matches names exactly.
	**/
	static function isUpstreamCommandName(name:String):Bool {
		return switch name {
			case "admin" | "ado" | "assign" | "audit" | "backup" | "batch" | "blocked" | "bootstrap" | "branch" | "children" | "close" | "codex-hook" |
				"comment" | "comments" | "compact" | "completion" | "config" | "conflicts" | "context" | "cook" | "count" | "create" | "create-form" |
				"cursor-hook" | "db-proxy-child" | "defer" | "delete" | "dep" | "diff" | "doctor" | "dolt" | "done" | "duplicate" | "duplicates" | "edit" |
				"epic" | "events" | "export" | "federation" | "find-duplicates" | "find-dups" | "flatten" | "forget" | "formula" | "gate" | "gc" | "github" |
				"gitlab" | "graph" | "hb" | "heartbeat" | "help" | "history" | "hooks" | "human" | "import" | "info" | "init" | "init-safety" | "jira" |
				"kv" | "label" | "linear" | "link" | "lint" | "list" | "mail" | "memories" | "merge-slot" | "metrics" | "migrate" | "migrate-issues" |
				"migrate-personal" | "mol" | "new" | "note" | "notion" | "onboard" | "orphans" | "ping" | "preflight" | "prime" | "priority" | "promote" |
				"protomolecule" | "provenance" | "prune" | "purge" | "q" | "query" | "quickstart" | "ready" | "recall" | "reclaim" | "recompute-blocked" |
				"remember" | "rename" | "rename-prefix" | "reopen" | "repo" | "restore" | "rules" | "schema" | "search" | "send-metrics" | "serve" |
				"set-state" | "setup" | "ship" | "show" | "sql" | "stale" | "state" | "stats" | "status" | "statuses" | "supersede" | "swarm" | "sync" |
				"tag" | "todo" | "types" | "unclaim" | "undefer" | "update" | "upgrade" | "vc" | "version" | "view" | "where" | "worktree": true;
			case _: false;
		};
	}

	/**
		Whether the command in `path` lacks `typed`, a flag that only some
		commands have. The root command (an empty path) and `bd help` have none
		of them. Flags of list that other commands share are the default case.
	**/
	static function lacksCommandFlag(typed:String, path:Array<String>):Bool {
		final name = path.length > 0 ? path[0] : "";
		final subcommand = path.length > 1 ? path[1] : "";
		final depTree = name == "dep" && subcommand == "tree";
		final depAdd = name == "dep" && subcommand == "add";
		final depList = name == "dep" && subcommand == "list";
		final depRoot = name == "dep" && subcommand != "add" && subcommand != "remove" && subcommand != "rm" && subcommand != "relate"
			&& subcommand != "unrelate" && subcommand != "list" && subcommand != "cycles" && subcommand != "tree";
		final graphView = name == "graph" && subcommand != "check";
		final hooksInstall = name == "hooks" && subcommand == "install";
		final adminCleanup = name == "admin" && subcommand == "cleanup";
		final adminCompact = name == "admin" && subcommand == "compact";
		final doltCommit = name == "dolt" && subcommand == "commit";
		final doltPush = name == "dolt" && subcommand == "push";
		final doltPull = name == "dolt" && subcommand == "pull";
		final doltCleanDatabases = name == "dolt" && subcommand == "clean-databases";
		final doltStop = name == "dolt" && subcommand == "stop";
		final doltSet = name == "dolt" && subcommand == "set";
		final doltRemoteAdd = name == "dolt" && subcommand == "remote" && path.length > 2 && path[2] == "add";
		final doltRemoteResetData = name == "dolt" && subcommand == "remote" && path.length > 2 && path[2] == "reset-data";
		final conflictsShow = name == "conflicts" && subcommand == "show";
		final conflictsResolve = name == "conflicts" && subcommand == "resolve";
		final mergeSlotAcquire = name == "merge-slot" && subcommand == "acquire";
		final mergeSlotRelease = name == "merge-slot" && subcommand == "release";
		final vcCommit = name == "vc" && subcommand == "commit";
		final vcMerge = name == "vc" && subcommand == "merge";
		final migrateSchema = name == "migrate" && subcommand == "schema";
		final migrateSync = name == "migrate" && subcommand == "sync";
		final migrateRoot = name == "migrate"
			&& subcommand != "schema"
			&& subcommand != "sync"
			&& subcommand != "hooks"
			&& subcommand != "issues"
			&& subcommand != "legacy-sqlite"
			&& subcommand != "from-server-to-proxied-server"
			&& subcommand != "from-proxied-server-to-server"
			&& subcommand != "from-shared-server-to-proxied-server"
			&& subcommand != "from-proxied-server-to-shared-server";
		final isCreate = name == "create" || name == "new";
		if (countGroupFlag(typed) != null)
			return name != "count";
		return switch typed {
			case "--query": name != "search";
			case "--parse-only": name != "query";
			case "--days": name != "stale" && name != "compact";
			// -d is --description in `create`/`update`/`todo add`, --days in `stale`, and --max-depth in `dep tree`.
			case "-d": name != "stale" && !depTree && !isCreate && name != "update" && !(name == "todo" && subcommand == "add");
			case "--details": name != "orphans";
			case "--fix": name != "orphans" && name != "doctor";
			case "-f":
				name != "orphans"
				&& !(name == "comments" && subcommand == "add")
				&& !isCreate
				&& name != "close"
				&& name != "done"
				&& name != "delete"
				&& name != "purge"
				&& name != "prune"
				&& name != "compact"
				&& name != "gc"
				&& !adminCleanup;
			case "--force":
				!isCreate
				&& name != "assign"
				&& name != "close"
				&& name != "done"
				&& name != "delete"
				&& name != "unclaim"
				&& name != "update"
				&& !hooksInstall
				&& name != "init"
				&& !(name == "backup" && subcommand == "restore")
				&& !(name == "admin" && subcommand == "reset")
				&& name != "purge"
				&& name != "prune"
				&& name != "compact"
				&& name != "gc"
				&& !adminCleanup
				&& !adminCompact
				&& !doltPush
				&& !doltStop
				&& !migrateRoot
				&& !migrateSchema;
			case "--update-config": !doltSet;
			case "--addr" | "--allow-non-loopback" | "--allowed-host" | "--auth-token-file" | "--insecure-no-auth": name != "serve";
			case "--cascade": name != "delete" && !adminCleanup;
			case "--from-file": name != "delete";
			case "--of": name != "duplicate";
			case "--with": name != "supersede";
			case "--eligible-only": !(name == "epic" && subcommand == "status");
			case "--shared" | "--chain" | "--beads": !hooksInstall;
			case "--older-than": name != "purge" && name != "prune" && name != "gc" && !adminCleanup && name != "reclaim";
			case "--pattern": name != "purge" && name != "prune";
			case "--ignore-references": name != "prune";
			case "--skip-decay" | "--skip-dolt": name != "gc";
			case "--dolt" | "--tier" | "--batch-size" | "--workers" | "--stats" | "--analyze" | "--apply" | "--summary": !adminCompact;
			case "--auto": !adminCompact && !(name == "rules" && subcommand == "compact");
			case "--message" | "-m": !isCreate && name != "close" && name != "done" && name != "update" && !doltCommit && !vcCommit;
			case "--resolution" | "--comment" | "--reason-file" | "--continue" | "--no-auto" | "--suggest-next" | "--claim-next": name != "close" && name != "done";
			case "--session": name != "close" && name != "done" && name != "update";
			case "--reason":
				name != "close"
				&& name != "done"
				&& name != "reopen"
				&& name != "unclaim"
				&& name != "defer"
				&& name != "promote"
				&& !(name == "todo" && subcommand == "done")
				&& !(name == "epic" && subcommand == "close-eligible");
			case "--until": name != "defer";
			case "--any-replica": name != "reclaim";
			case "--file": !depAdd && !(name == "comments" && subcommand == "add") && !isCreate && name != "note";
			case "--author": !(name == "comments" && subcommand == "add");
			case "--stdin": !isCreate && name != "update" && name != "note" && !vcCommit;
			case "--description": !isCreate && name != "update" && !(name == "todo" && subcommand == "add");
			case "--ephemeral": !isCreate && name != "update" && !adminCleanup;
			case "--body" | "--body-file" | "--description-file" | "--allow-empty-description" | "--design" | "--design-file" | "--acceptance" | "--notes" |
				"--append-notes" | "--spec-id" | "--estimate" | "-e" | "--due" | "--defer" | "--metadata" | "--no-history": !isCreate && name != "update";
			case "--acceptance-criteria" | "--add-label" | "--remove-label" | "--set-labels" | "--await-id" | "--persistent" | "--history" |
				"--set-metadata" | "--unset-metadata": name != "update";
			case "--labels": !isCreate && name != "q";
			case "--dry-run":
				!isCreate
				&& name != "import"
				&& name != "bootstrap"
				&& name != "doctor"
				&& name != "delete"
				&& name != "rename-prefix"
				&& name != "duplicates"
				&& !(name == "rules" && subcommand == "compact")
				&& !(name == "epic" && subcommand == "close-eligible")
				&& name != "purge"
				&& name != "prune"
				&& name != "compact"
				&& name != "gc"
				&& !adminCleanup
				&& !adminCompact
				&& !doltCleanDatabases
				&& !migrateRoot
				&& !migrateSync;
			case "--update-repo-id" | "--inspect": !migrateRoot;
			case "--repair": name != "rename-prefix";
			case "--auto-merge": name != "duplicates";
			case "--method" | "--model": name != "find-duplicates" && name != "find-dups";
			case "--graph" | "--skills" | "--context" | "--waits-for" | "--waits-for-gate" | "--repo" | "--storage-class" | "--event-category" |
				"--event-actor" | "--event-target" | "--event-payload" | "--silent" | "--validate" | "--no-inherit-labels": !isCreate;
			case "--sections": name != "types";
			case "--source": !(name == "config" && subcommand == "show");
			case "--events": name != "history";
			case "--since" | "--follow": !(name == "events" && subcommand == "tail");
			case "--before": !(name == "events" && subcommand == "prune");
			case "--direction": !depList && !depTree;
			case "--blocked-by" | "--depends-on": !depAdd;
			case "--blocks" | "-b": !depRoot;
			case "--no-cycle-check": !depAdd && !depRoot;
			case "--max-depth" | "--show-all-paths": !depTree;
			case "--open" | "--dot" | "--html" | "--compact" | "--box": !graphView;
			// --local-time belongs to the listing alone, not to its `list` or `add` subcommands.
			case "--local-time": name != "comments" || subcommand == "list" || subcommand == "add";
			case "--id":
				name != "show"
				&& name != "view"
				&& name != "list"
				&& name != "count"
				&& name != "reclaim"
				&& !isCreate
				&& !adminCompact;
			case "--no-blocked" | "--assigned" | "--no-activity": name != "status" && name != "stats";
			// The root's own --version, which its commands do not inherit.
			case "--version" | "-V": name != "";
			case "--schema" | "--whats-new" | "--thanks": name != "info";
			case "--watch" | "-w": name != "show" && name != "view" && name != "list";
			case "--short" | "--current" | "--thread" | "--refs" | "--children" | "--include-dependents" | "--include-comments" | "--brief-deps":
				name != "show" && name != "view";
			case "--if-assignee": name != "unclaim" && name != "update";
			case "--if-status": name != "update";
			case "-r" if (name == "unclaim"): false;
			case "--claim": name != "ready" && name != "update";
			case "--output" | "-o": name != "export" && name != "doctor";
			case "--scrub" | "--include-memories" | "--exclude-owner": name != "export";
			case "--no-memories": name != "export" && name != "prime";
			case "-i": name != "import" && name != "doctor";
			case "--input" | "--dedup" | "--allow-stale": name != "import";
			case "--non-interactive": name != "init" && name != "bootstrap";
			case "--yes": name != "bootstrap" && name != "doctor" && !doltPush && !doltRemoteResetData && name != "sync" && !migrateRoot;
			case "-y": name != "bootstrap" && name != "doctor" && !doltPush && !doltRemoteResetData && name != "sync";
			case "--no-adopt": !doltPush && name != "sync";
			case "--attempts": name != "sync";
			case "--strategy": !doltPull && !vcMerge && !conflictsResolve;
			case "--allow-git-origin": !doltRemoteAdd;
			case "--purge-dropped": !doltCleanDatabases;
			case "--all-fields": !conflictsShow;
			case "--table": !conflictsShow && !conflictsResolve;
			case "--ours" | "--theirs" | "--no-commit" | "--conclude": !conflictsResolve;
			case "--holder": !mergeSlotAcquire && !mergeSlotRelease;
			case "--wait": !mergeSlotAcquire;
			case "--remote": name != "init" && !doltPush && !doltPull && name != "sync";
			case "--server": name != "init" && name != "doctor";
			case "--interactive" | "--fix-child-parent" | "--orchestrator" | "--orchestrator-duplicates-threshold" | "--migration" | "--agent" | "--perf" |
				"--check-health" | "--check" | "--clean" | "--deep":
				name != "doctor";
			case "--stealth": name != "init" && name != "prime";
			case "--full" | "--mcp" | "--export" | "--memories-only" | "--hook-json" | "--max-memories" | "--max-memory-chars": name != "prime";
			case "--path": !(name == "rules" && (subcommand == "audit" || subcommand == "compact"));
			case "--threshold": !(name == "rules" && subcommand == "audit") && name != "find-duplicates" && name != "find-dups";
			case "--group": !(name == "rules" && subcommand == "compact");
			case "--prefix" | "--setup-exclude" | "--skip-hooks" | "--skip-agents" | "--agents-template" | "--agents-profile" | "--agents-file" | "--role" |
				"--from-jsonl" | "--backend" | "--init-if-missing" | "--reinit-local" | "--discard-remote" | "--destroy-token" | "--contributor" | "--team" |
				"--server-host" | "--server-port" | "--server-socket" | "--server-user" | "--server-tls" | "--shared-server" | "--external" | "--debug" |
				"--proxied-server" | "--team-server" | "--pg-url" | "--pg-schema" | "--mysql-url" | "--mysql-database" | "--sqlite-path" |
				"--proxied-server-config-path" | "--proxied-server-log-path" | "--proxied-server-root-path" | "--proxied-server-port" |
				"--proxied-server-idle-timeout" | "--proxied-server-external-host" | "--proxied-server-external-port" |
				"--proxied-server-external-socket-path" | "--proxied-server-external-user" | "--proxied-server-external-tls" |
				"--proxied-server-external-tls-ca-cert-path" | "--proxied-server-external-tls-cert-path" | "--proxied-server-external-tls-key-path" |
				"--proxied-server-external-tls-server-name" | "--proxied-server-external-tls-skip-verify" | "--proxied-server-external-keep-alive":
				name != "init";
			// The other flags are list's, which some commands share, and ready's own flags.
			case _ if (name == "list"): isReadyOnlyFlag(typed);
			case _:
				!(name == "children" && typed == "--pretty")
				&& !(name == "show" && typed == "--long")
				&& !(name == "count" && isCountFilterFlag(typed))
				&& !(name == "ready" && isReadyFilterFlag(typed))
				&& !(name == "search" && isSearchFilterFlag(typed))
				&& !(name == "query" && isQueryFilterFlag(typed))
				&& !(name == "stale" && isStaleFilterFlag(typed))
				&& !(name == "orphans" && isOrphansFilterFlag(typed))
				&& !(isCreate && isCreateSharedFlag(typed))
				&& !((depList || depAdd || name == "link") && (typed == "--type" || typed == "-t"))
				&& !(depTree && isDepTreeFilterFlag(typed))
				&& !(graphView && (typed == "--all" || typed == "--max-rows"))
				&& !(name == "blocked" && typed == "--parent")
				&& !(name == "history" && typed == "--limit")
				&& !(name == "comments" && subcommand == "add" && typed == "-a")
				&& !((name == "close"
					|| name == "done"
					|| name == "reopen"
					|| name == "promote"
					|| (name == "epic" && subcommand == "close-eligible"))
					&& typed == "-r")
				&& !(name == "update" && isUpdateFlag(typed))
				&& !(name == "events" && typed == "--limit" && (subcommand == "tail" || subcommand == "export"))
				&& !(name == "export" && (typed == "--all" || typed == "--include-infra"))
				&& !(name == "q" && isQuickFlag(typed))
				&& !(name == "todo" && subcommand == "add" && (typed == "--priority" || typed == "-p"))
				&& !(name == "todo" && subcommand == "list" && typed == "--all")
				&& !(conflictsResolve && typed == "--all")
				&& !(name == "init" && typed == "-p")
				&& !(name == "reclaim" && isReclaimScopeFlag(typed))
				&& !((name == "find-duplicates" || name == "find-dups")
					&& (typed == "--status" || typed == "-s" || typed == "--limit" || typed == "-n" || typed == "--max-rows"))
				&& !(adminCompact && (typed == "--all" || typed == "--limit"));
		};
	}

	/** Reports whether `flag` is one of `bd reclaim`'s shared list scope flags. */
	static function isReclaimScopeFlag(flag:String):Bool {
		return switch flag {
			case "--assignee" | "-a" | "--label" | "-l" | "--label-any" | "--exclude-label": true;
			case _: false;
		};
	}

	/** Reports whether `flag` is one of `bd q`'s shared list/create flags (`--label` is deliberately excluded). */
	static function isQuickFlag(flag:String):Bool {
		return switch flag {
			case "--priority" | "-p" | "--type" | "-t" | "-l" | "--parent": true;
			case _: false;
		};
	}

	static function isCreateSharedFlag(flag:String):Bool {
		return switch flag {
			case "--title" | "--status" | "-s" | "--priority" | "-p" | "--type" | "-t" | "--assignee" | "-a" | "--label" | "-l" | "--external-ref" |
				"--parent" | "--deps" | "--mol-type" | "--wisp-type": true;
			case _: false;
		};
	}

	static function isUpdateFlag(flag:String):Bool {
		return switch flag {
			case "--status" | "-s" | "--priority" | "-p" | "--title" | "--type" | "-t" | "--assignee" | "-a" | "--external-ref" | "--parent" | "--claim": true;
			case _: false;
		};
	}

	/**
		Go's strings.EqualFold(value, "json"), which upstream applies to --format.
		Besides the ASCII case pairs, only ſ (U+017F) folds to one of these letters.
	**/
	static function isJsonFormat(value:String):Bool {
		return StringTools.replace(value, String.fromCharCode(0x17F), "s").toLowerCase() == "json";
	}

	static function isOrphansFilterFlag(flag:String):Bool {
		return switch flag {
			case "--label" | "-l" | "--label-any": true;
			case _: false;
		};
	}

	static function isReadySort(value:String):Bool {
		return value == "priority" || value == "hybrid" || value == "oldest";
	}

	static function skipLabelsConflicts(labels:Array<String>, labelsAny:Array<String>, labelPattern:String, labelRegex:String, excludeLabels:Array<String>,
			noLabels:Bool):Array<String> {
		final conflicts = new Array<String>();
		if (labels.length > 0)
			conflicts.push("--label");
		if (labelsAny.length > 0)
			conflicts.push("--label-any");
		if (labelPattern != "")
			conflicts.push("--label-pattern");
		if (labelRegex != "")
			conflicts.push("--label-regex");
		if (excludeLabels.length > 0)
			conflicts.push("--exclude-label");
		if (noLabels)
			conflicts.push("--no-labels");
		return conflicts;
	}

	static function listTimeField(flag:String):Null<ListTimeField> {
		return switch flag {
			case "--created-after": TimeCreatedAfter;
			case "--created-before": TimeCreatedBefore;
			case "--updated-after": TimeUpdatedAfter;
			case "--updated-before": TimeUpdatedBefore;
			case "--closed-after": TimeClosedAfter;
			case "--closed-before": TimeClosedBefore;
			case "--defer-after": TimeDeferAfter;
			case "--defer-before": TimeDeferBefore;
			case "--due-after": TimeDueAfter;
			case "--due-before": TimeDueBefore;
			case _: null;
		};
	}

	static function listTimeFlag(field:ListTimeField):String {
		return switch field {
			case TimeCreatedAfter: "created-after";
			case TimeCreatedBefore: "created-before";
			case TimeUpdatedAfter: "updated-after";
			case TimeUpdatedBefore: "updated-before";
			case TimeClosedAfter: "closed-after";
			case TimeClosedBefore: "closed-before";
			case TimeDeferAfter: "defer-after";
			case TimeDeferBefore: "defer-before";
			case TimeDueAfter: "due-after";
			case TimeDueBefore: "due-before";
		};
	}

	static function addListTimeFilter(filters:Array<IssueListTimeFilter>, field:ListTimeField, raw:String):Null<String> {
		// Upstream parseTimeFlag, then the RFC 3339 text with nanoseconds of the UTC time.
		final value = switch TimeParsing.parseTimeFlag(raw) {
			case TimeParsed(time): time.format(RFC3339_NANO);
			case TimeParseFailed(message): return 'parsing --${listTimeFlag(field)}: $message';
		};
		filters.push(switch field {
			case TimeCreatedAfter: CreatedAfter(value);
			case TimeCreatedBefore: CreatedBefore(value);
			case TimeUpdatedAfter: UpdatedAfter(value);
			case TimeUpdatedBefore: UpdatedBefore(value);
			case TimeClosedAfter: ClosedAfter(value);
			case TimeClosedBefore: ClosedBefore(value);
			case TimeDeferAfter: DeferAfter(value);
			case TimeDeferBefore: DeferBefore(value);
			case TimeDueAfter: DueAfter(value);
			case TimeDueBefore: DueBefore(value);
		});
		return null;
	}

	static function isMoleculeType(value:String):Bool {
		return value == "swarm" || value == "patrol" || value == "work";
	}

	static function isWispType(value:String):Bool {
		return switch value {
			case "heartbeat" | "ping" | "patrol" | "gc_report" | "recovery" | "error" | "escalation": true;
			case _: false;
		};
	}

	static function addMetadataFilter(filters:Array<IssueListMetadataFilter>, raw:String):Null<String> {
		final separator = raw.indexOf("=");
		if (separator <= 0)
			return 'invalid --metadata-field: expected key=value, got ${goQuote(raw)}';
		final key = raw.substr(0, separator);
		final keyError = validateMetadataKey("--metadata-field key", key);
		if (keyError != null)
			return keyError;
		filters.push({key: key, value: raw.substr(separator + 1)});
		return null;
	}

	static function validateMetadataKey(flag:String, key:String):Null<String> {
		var valid = key.length > 0 && (isAsciiLetter(key.charAt(0)) || key.charAt(0) == "_");
		for (index in 1...key.length) {
			final character = key.charAt(index);
			if (!isAsciiLetter(character) && "0123456789_./".indexOf(character) < 0) {
				valid = false;
				break;
			}
		}
		if (!valid)
			return 'invalid ${flag}: invalid metadata key ${goQuote(key)}: must match ^[a-zA-Z_][a-zA-Z0-9_./]*$$';
		return null;
	}

	static function isAsciiLetter(character:String):Bool {
		return (character >= "a" && character <= "z") || (character >= "A" && character <= "Z");
	}

	static function booleanFlagValue(value:String):Bool {
		return switch value {
			case "1" | "t" | "T" | "true" | "TRUE" | "True": true;
			case _: false;
		};
	}

	static function addCommaSeparated(target:Array<String>, value:String):Void {
		for (part in value.split(",")) {
			final normalized = StringTools.trim(part);
			if (normalized != "")
				target.push(normalized);
		}
	}

	/**
		Upstream validation.ParsePriority: Go's strings.TrimSpace, one leading
		`P` or `p` dropped, then fmt.Sscanf with `%d`. That skips spaces (a
		newline fails), reads an optional sign and at least one digit, and
		ignores the rest, so `1x` and ` P2` are valid. Returns -1 unless the
		number is 0 to 4.
	**/
	static function goPriority(value:String):Int {
		var content = goTrimSpace(value);
		if (StringTools.startsWith(content, "P") || StringTools.startsWith(content, "p"))
			content = content.substr(1);
		var index = 0;
		while (index < content.length && isGoSpace(content.charCodeAt(index))) {
			if (content.charAt(index) == "\n")
				return -1;
			index++;
		}
		var negative = false;
		if (index < content.length && (content.charAt(index) == "+" || content.charAt(index) == "-")) {
			negative = content.charAt(index) == "-";
			index++;
		}
		var digits = 0;
		var priority = 0;
		while (index < content.length && content.charAt(index) >= "0" && content.charAt(index) <= "9") {
			// A value past 4 is invalid however long it gets, so it stops growing there.
			if (priority <= 4)
				priority = priority * 10 + content.charCodeAt(index) - "0".code;
			digits++;
			index++;
		}
		if (digits == 0 || priority > 4 || (negative && priority != 0))
			return -1;
		return priority;
	}

	/** Upstream validation.ValidatePriority's error. */
	static function invalidPriority(value:String):String {
		return 'invalid priority ${goQuote(value)} (expected 0-4 or P0-P4, not words like high/medium/low)';
	}

	/** A body check that upstream reports with HandleError: `Error: <message>` on stderr, also under --json. */
	static function plainCheck(code:DiagnosticCode, message:String):DeferredCheck {
		return CheckFailed(handleError(code, CauseMessage(message)));
	}

	/** A body check that upstream reports with HandleErrorRespectJSON. */
	static function outputCheck(code:DiagnosticCode, message:String):DeferredCheck {
		return CheckFailed(handleErrorRespectJson(code, CauseMessage(message)));
	}

	/** Cobra's or pflag's refusal of the invocation before the pre-run: `Error: <message>` on stderr. */
	static function usageFailure(message:String):ParseResult {
		return UsageFailure(handleError(UsageInvalidArguments, CauseMessage(message)));
	}

	/** This build's refusal, before the pre-run, of a subcommand that upstream runs. */
	static function unavailableUsage(message:String):ParseResult {
		return UsageFailure(handleError(UnavailableInBuild, CauseMessage(message)));
	}

	static function checkPassed(check:DeferredCheck):Bool {
		return switch check {
			case ChecksPassed: true;
			case CheckFailed(_): false;
		};
	}

	static function isListSort(value:String):Bool {
		return switch value {
			case "priority" | "created" | "updated" | "closed" | "status" | "id" | "title" | "type" | "assignee": true;
			case _: false;
		};
	}

	static function invalidListSort(value:String):String {
		return 'invalid sort field "${value}" (valid: priority, created, updated, closed, status, id, title, type, assignee)';
	}
}
