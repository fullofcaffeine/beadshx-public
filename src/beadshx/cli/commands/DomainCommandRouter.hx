package beadshx.cli.commands;

import beadshx.cli.Invocation;

/**
	Dispatches registered per-domain `CommandGroupSpec` handlers before falling
	back to legacy `Application` command switches (Wave 0 Cut 1 / `beadshx-m10.2`).

	Invariant: every `Command` variant MUST be handled by at most one entry in
	`GROUPS` (for example, `MaintenanceCommand` owns `Command.Admin` /
	`AdminCleanup` / `AdminCompact`, while `ResetCommand` owns `AdminReset`).

	Future domain lanes (M10 workflow, M11 setup/hooks, M12 schema/doctor) add
	their own `src/beadshx/cli/commands/<Group>Command.hx` file and register one
	entry in `GROUPS` without editing `Application.hx` command bodies.
**/
final class DomainCommandRouter {
	static final GROUPS:Array<CommandGroupSpec> = [
		new BackupCommand(),
		new BootstrapCommand(),
		new ConflictsCommand(),
		new ContextCommand(),
		new DeleteCommand(),
		new DoctorCommand(),
		new DoltCommand(),
		new DuplicatesCommand(),
		new ExportCommand(),
		new HierarchyOpsCommand(),
		new HooksCommand(),
		new ImportCommand(),
		new InitCommand(),
		new LifecycleOpsCommand(),
		new MaintenanceCommand(),
		new MergeSlotCommand(),
		new MigrateCommand(),
		new NoteCommand(),
		new PrimeCommand(),
		new QuickCommand(),
		new RelationOpsCommand(),
		new RenameCommand(),
		new ResetCommand(),
		new RulesCommand(),
		new ServeCommand(),
		new SyncCommand(),
		new TodoCommand(),
		new UnclaimCommand(),
		new UpgradeCommand(),
		new VcCommand()
	];

	/** Dispatches `invocation` to its registered group, or returns `null` when unhandled. */
	public static function dispatch(ctx:CommandContext, invocation:Invocation):Null<Int> {
		for (group in GROUPS) {
			if (group.handles(invocation.command))
				return group.run(ctx, invocation);
		}
		return null;
	}
}
