package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;

/**
	The kind of a molecule for swarm coordination (upstream types.MolType,
	internal/types/types.go:838-863): swarm, patrol or work. Empty means work.

	How: `parse` reads `bd create --mol-type` as upstream does; `ofStored`
	takes the stored mol_type cell, which can hold any text.
**/
abstract MoleculeType(String) {
	/** No molecule type: a work molecule. */
	public static final UNSET = new MoleculeType("");

	/** Coordinated work of several workers. */
	public static final SWARM = new MoleculeType("swarm");

	/** Recurring operational work. */
	public static final PATROL = new MoleculeType("patrol");

	/** Regular assigned work. */
	public static final WORK = new MoleculeType("work");

	private inline function new(value:String) {
		this = value;
	}

	/** cmd/bd/create.go:211-219: empty, or a valid molecule type. */
	public static function parse(raw:String):IssueParse<MoleculeType> {
		final molType = new MoleculeType(raw);
		return molType.isValid() ? Valid(molType) : Invalid(MoleculeTypeInvalid(raw));
	}

	/** A molecule type that the store returned, with its exact bytes. */
	public static inline function ofStored(raw:String):MoleculeType {
		return new MoleculeType(raw);
	}

	/** Upstream MolType.IsValid (internal/types/types.go:852-858): empty, swarm, patrol or work. */
	public function isValid():Bool {
		return switch this {
			case "" | "swarm" | "patrol" | "work": true;
			case _: false;
		};
	}

	public inline function toString():String {
		return this;
	}
}
