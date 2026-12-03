package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;

/**
	The history and replication contract that an issue was created with
	(upstream types.StorageClass, internal/types/types.go:904-922 and
	:1005-1046).

	Why: the marker is easy to confuse with the wisp-plane flags, and upstream
	treats the empty marker and `versioned` alike. What: the exact marker;
	empty is unset, whose effective class follows the plane
	(IssuePersistence.effectiveStorageClass). How: `parse` reads a flag or a
	configuration value as ParseStorageClass does, which refuses empty;
	`ofStored` takes the stored cell, which can hold any text.
**/
abstract StorageClass(String) {
	/** No marker: versioned on the issues table, ephemeral on the wisp plane. */
	public static final UNSET = new StorageClass("");

	/** Durable and replicated with history; stored as the empty marker. */
	public static final VERSIONED = new StorageClass("versioned");

	/** Durable, with only the current state replicated. */
	public static final UNVERSIONED = new StorageClass("unversioned");

	/** Operational state that is never exported or replicated: the wisp plane. */
	public static final EPHEMERAL = new StorageClass("ephemeral");

	private inline function new(value:String) {
		this = value;
	}

	/** Upstream ParseStorageClass (internal/types/types.go:1026-1035): one of the three classes; empty is refused. */
	public static function parse(raw:String):IssueParse<StorageClass> {
		final storageClass = new StorageClass(raw);
		return raw != "" && storageClass.isValid() ? Valid(storageClass) : Invalid(StorageClassInvalid(raw));
	}

	/** A marker that the store returned, with its exact bytes. */
	public static inline function ofStored(raw:String):StorageClass {
		return new StorageClass(raw);
	}

	/** Upstream StorageClass.IsValid (internal/types/types.go:1011-1019): unset or one of the three classes. */
	public function isValid():Bool {
		return switch this {
			case "" | "versioned" | "unversioned" | "ephemeral": true;
			case _: false;
		};
	}

	/** Upstream StorageClass.Normalize (internal/types/types.go:1037-1046): `versioned` is stored as unset. */
	public function normalize():StorageClass {
		return this == "versioned" ? UNSET : new StorageClass(this);
	}

	public inline function toString():String {
		return this;
	}
}
