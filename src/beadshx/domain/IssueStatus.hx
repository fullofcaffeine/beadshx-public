package beadshx.domain;

import beadshx.domain.CustomStatus.customStatusNames;
import beadshx.domain.IssueFailure.IssueParse;

/**
	The status of an issue, such as `open`, `closed` or a custom status.

	Why: a plain string could hold any text, and nothing said whether it was a
	built-in status, a configured custom status or a stored value that the
	configuration no longer names. What: the exact bytes of one status, with
	upstream's seven built-in statuses as constants (types.Status,
	internal/types/types.go:504-529). How: `parse` checks a status as
	upstream's issue check does, against the built-in and the configured
	custom statuses; `ofStored` takes a status that the store returned, which
	upstream never checks again.
**/
abstract IssueStatus(String) {
	public static final OPEN = new IssueStatus("open");
	public static final IN_PROGRESS = new IssueStatus("in_progress");
	public static final BLOCKED = new IssueStatus("blocked");

	/** Deliberately put on ice for later. */
	public static final DEFERRED = new IssueStatus("deferred");

	public static final CLOSED = new IssueStatus("closed");

	/** A persistent issue that stays open indefinitely. */
	public static final PINNED = new IssueStatus("pinned");

	/** Work that a worker has claimed on its hook. */
	public static final HOOKED = new IssueStatus("hooked");

	private inline function new(value:String) {
		this = value;
	}

	/** Upstream AllStatuses, in its order (internal/types/types.go:518-524). */
	public static function builtIns():Array<IssueStatus> {
		return [OPEN, IN_PROGRESS, BLOCKED, DEFERRED, CLOSED, PINNED, HOOKED];
	}

	/**
		Upstream Status.IsValidWithCustom (internal/types/types.go:531-545), as
		the issue check applies it (:384-386): a built-in status, or exactly the
		name of a configured custom status. A stored custom status can have a name
		that status.custom would refuse; it still names a valid status.
	**/
	public static function parse(raw:String, customStatuses:Array<CustomStatus>):IssueParse<IssueStatus> {
		final status = new IssueStatus(raw);
		return status.isValidWith(customStatuses) ? Valid(status) : Invalid(StatusInvalid(raw));
	}

	/** A status that the store returned. The store is the authority for its own rows, so any bytes are kept. */
	public static inline function ofStored(raw:String):IssueStatus {
		return new IssueStatus(raw);
	}

	/** Upstream Status.IsValid: one of the seven built-in statuses. */
	public function isBuiltIn():Bool {
		return switch this {
			case "open" | "in_progress" | "blocked" | "deferred" | "closed" | "pinned" | "hooked": true;
			case _: false;
		};
	}

	/** Upstream IsValidWithCustomStatuses (internal/types/types.go:547-558): built in, or a configured custom status. */
	public function isValidWith(customStatuses:Array<CustomStatus>):Bool {
		return isBuiltIn() || customStatusNames(customStatuses).indexOf(this) >= 0;
	}

	/** Upstream SetDefaults (internal/types/types.go:491-494): an empty status reads as `open`. */
	public function orDefault():IssueStatus {
		return this == "" ? OPEN : new IssueStatus(this);
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream BuiltInStatusCategory (internal/types/types.go:688-702): the
	category of a built-in status, and `unspecified` for any other status. A
	custom status takes the category of its configuration instead.
**/
function builtInStatusCategory(status:IssueStatus):StatusCategory {
	return switch status.toString() {
		case "open": StatusCategory.ACTIVE;
		case "in_progress" | "blocked" | "hooked": StatusCategory.WIP;
		case "closed": StatusCategory.DONE;
		case "deferred" | "pinned": StatusCategory.FROZEN;
		case _: StatusCategory.UNSPECIFIED;
	};
}
