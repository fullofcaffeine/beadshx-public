package beadshx.cli;

/** Commands admitted by the first read-only BeadsHX profile. */
enum Command {
	RootHelp;
	Version;
	Where;
	Info;
	Ping;
	Status;
	Count;
	Create;
	Ready;
	Reopen;
	Search;
	Query;
	Stale;
	Orphans;
	Children;
	Close;
	DepAdd;
	DepRemove;
	DepRelate;
	DepUnrelate;
	DepBlocks;
	DepList;
	DepCycles;
	DepTree;
	GraphCheck;
	Graph;
	Blocked;
	Comments;
	CommentsAdd;
	History;
	Hooks;
	HooksRun;
	Events;
	EventsTail;
	EventsExport;
	Export;
	Types;
	Statuses;
	Config;
	ConfigGet;
	ConfigList;
	ConfigShow;
	ConfigValidate;
	ConfigDrift;
	Label;
	LabelAdd;
	LabelRemove;
	LabelList;
	LabelListAll;
	List;
	Note;
	Quick;
	Show;
	Todo;
	TodoAdd;
	TodoList;
	TodoDone;
	Unclaim;
	Update;

	/** The hidden BeadsHX snapshot extension (BHX-M08-09); upstream has no such command. */
	Snapshot;
}
