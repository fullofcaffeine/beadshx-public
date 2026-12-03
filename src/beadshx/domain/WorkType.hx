package beadshx.domain;

/**
	How work on an issue is assigned (upstream types.WorkType, Decision 006,
	internal/types/types.go:1083-1099): mutex or open_competition. Empty means
	mutex, and new rows store `mutex` (the column default).

	Upstream has no command that refuses a work type with a message, so there
	is no parser: `ofStored` keeps the stored cell and `isValid` is upstream's
	IsValid.
**/
abstract WorkType(String) {
	/** No work type: mutex. */
	public static final UNSET = new WorkType("");

	/** One worker, with exclusive assignment. */
	public static final MUTEX = new WorkType("mutex");

	/** Many workers submit, and the buyer picks one. */
	public static final OPEN_COMPETITION = new WorkType("open_competition");

	private inline function new(value:String) {
		this = value;
	}

	/** A work type that the store returned, with its exact bytes. */
	public static inline function ofStored(raw:String):WorkType {
		return new WorkType(raw);
	}

	/** Upstream WorkType.IsValid: mutex, open_competition or empty. */
	public function isValid():Bool {
		return switch this {
			case "" | "mutex" | "open_competition": true;
			case _: false;
		};
	}

	public inline function toString():String {
		return this;
	}
}
