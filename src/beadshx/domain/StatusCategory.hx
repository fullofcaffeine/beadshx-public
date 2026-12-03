package beadshx.domain;

/**
	How a status behaves in views and commands (upstream types.StatusCategory,
	internal/types/types.go:560-583).

	Why: `bd ready` and the default `bd list` select statuses by category, and
	a custom status names its category in status.custom. What: the exact
	category text. A stored custom_statuses row can hold any text, so
	`ofStored` keeps any value; only the four assignable categories pass
	ParseCustomStatusConfig. How: compare with the constants, or ask
	`isAssignable`.
**/
abstract StatusCategory(String) {
	/** Shown by `bd ready` and the default `bd list`. */
	public static final ACTIVE = new StatusCategory("active");

	/** Hidden from `bd ready`, shown by the default `bd list`. */
	public static final WIP = new StatusCategory("wip");

	/** Hidden from `bd ready` and the default `bd list`. */
	public static final DONE = new StatusCategory("done");

	/** Hidden from `bd ready` and the default `bd list`. */
	public static final FROZEN = new StatusCategory("frozen");

	/** The category of a custom status without one, and of a status that is not built in (backward compatible). */
	public static final UNSPECIFIED = new StatusCategory("unspecified");

	private inline function new(value:String) {
		this = value;
	}

	/** A category as stored or configured, with its exact bytes. */
	public static inline function ofStored(raw:String):StatusCategory {
		return new StatusCategory(raw);
	}

	/** Upstream validCategories: one of active, wip, done or frozen; `unspecified` is not assignable. */
	public function isAssignable():Bool {
		return switch this {
			case "active" | "wip" | "done" | "frozen": true;
			case _: false;
		};
	}

	public inline function toString():String {
		return this;
	}
}
