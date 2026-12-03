package beadshx.domain;

/**
	One source of a compound molecule (upstream types.BondRef,
	internal/types/types.go:2215-2240): when protos or molecules are bonded,
	each reference says which source was combined and how it was attached.

	Reading the pre-v0.63 `proto_id` spelling belongs to the codecs
	(BHX-M07-05). A reference without either key has the empty source.
**/
typedef BondReference = {
	/** The source proto or molecule. */
	final sourceId:IssueId;

	final bondType:BondType;

	/** The attachment site: an issue ID, or empty for the root. */
	final bondPoint:String;
}

/**
	How a source was attached to a compound (upstream's bond type constants,
	internal/types/types.go:2242-2248). Upstream never checks the value, so
	any text is valid; `isKnown` says whether it is one of the four constants.
**/
abstract BondType(String) {
	/** The source runs after the one before it completes. */
	public static final SEQUENTIAL = new BondType("sequential");

	/** The source runs alongside the one before it. */
	public static final PARALLEL = new BondType("parallel");

	/** The source runs only if the one before it fails. */
	public static final CONDITIONAL = new BondType("conditional");

	/** The primary component. */
	public static final ROOT = new BondType("root");

	private inline function new(value:String) {
		this = value;
	}

	/** A bond type as stored, with its exact bytes. */
	public static inline function ofStored(raw:String):BondType {
		return new BondType(raw);
	}

	public function isKnown():Bool {
		return switch this {
			case "sequential" | "parallel" | "conditional" | "root": true;
			case _: false;
		};
	}

	public inline function toString():String {
		return this;
	}
}
