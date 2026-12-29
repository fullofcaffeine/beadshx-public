package beadshx.cli.commands;

import beadshx.cli.Invocation;
import beadshx.cli.OutputMode;
import beadshx.cli.OutputPort;
import beadshx.cli.TerminalStyles;
import beadshx.config.LayeredConfig;
import beadshx.diagnostic.Diagnostic;
import beadshx.identity.ActorPort;
import beadshx.store.IssueListItem;
import beadshx.store.IssueLookup;
import beadshx.store.IssueQueryPort;
import beadshx.store.StoreResult;
import beadshx.workspace.VersionTrackingRules.UpgradeSessionState;
import beadshx.workspace.WorkspaceLocation;

/**
	Public routed lookup outcome passed from `Application` to per-domain command
	handlers (`src/beadshx/cli/commands/`).
**/
enum RoutedIssueLookup {
	/** Resolved inside the current workspace store. */
	LookupHere(result:StoreResult<IssueLookup>);

	/** Upstream would route this ID to a different repository; refuse in this build. */
	LookupElsewhere;
}

/**
	Confined runtime services provided by `Application` to per-domain command
	groups (`CommandGroupSpec`).

	Why: allows parallel domain lanes (`WorkflowCommands`, `SetupCommands`,
	`SchemaCommands`, etc.) to implement complete CLI handlers in disjoint files
	without importing or editing `Application.hx` (Wave 0 Cut 1 / `beadshx-m10.2`).
**/
typedef CommandContext = {
	final output:OutputPort;
	final actor:ActorPort;
	final terminalStyles:() -> TerminalStyles;
	final upstreamGlobalFlags:() -> String;
	final writeRenderedJsonStdout:StoreResult<String>->Int;
	final renderSingleIssueJson:IssueListItem->StoreResult<String>;
	final renderBareIssuesJsonArray:Array<IssueListItem>->StoreResult<String>;
	final runFailure:(OutputMode, Diagnostic) -> Int;
	final untypedErrorRespectJson:String->Diagnostic;
	final resolutionFailure:(String, String) -> Diagnostic;
	final issueNotFound:(String, String) -> Diagnostic;
	final strictReadonly:(Invocation, LayeredConfig) -> Bool;
	final shouldAutoCommitEmbedded:(Invocation, LayeredConfig) -> Bool;
	final localNodeId:WorkspaceLocation->String;
	final yamlCustomStatuses:LayeredConfig->Array<String>;
	final yamlCustomTypes:LayeredConfig->Array<String>;
	final opensServerStore:WorkspaceLocation->Bool;
	final readOnlyRefusal:(String, Bool) -> Diagnostic;
	final unavailableInBuild:String->Diagnostic;
	final withIssueQuery:(Invocation, (IssueQueryPort, WorkspaceLocation) -> Int) -> Int;
	final checkStoreSchema:() -> Void;
	final lookupIssueWithRouting:(WorkspaceLocation, String, Bool, IssueQueryPort) -> RoutedIssueLookup;
	final runRoutedLookupRefusal:Invocation->Int;
	final upgradeState:UpgradeSessionState;
}
