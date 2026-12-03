package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;

/**
	Where an issue is stored and what history it keeps: the wisp-plane flags
	and the storage class marker (upstream Issue.Ephemeral, Issue.NoHistory and
	Issue.StorageClass, internal/types/types.go:140-150).

	An ephemeral issue (a wisp) and a no-history issue live on the wisp plane,
	the wisps table. A no-history issue is not garbage collected. The record
	keeps the three values as stored, so it can hold a combination that the
	issue check refuses; `checkPersistence` says which.
**/
typedef IssuePersistence = {
	final ephemeral:Bool;
	final noHistory:Bool;
	final storageClass:StorageClass;
}

/**
	The persistence that a caller asks an issue to move to (upstream
	types.PersistenceMode, internal/types/types.go:924-949). Unlike the
	storage class, it has no unset value: the empty mode is invalid.
**/
abstract PersistenceMode(String) {
	/** The issues table. An unversioned issue stays unversioned. */
	public static final PERSISTENT = new PersistenceMode("persistent");

	/** The wisp plane. */
	public static final EPHEMERAL = new PersistenceMode("ephemeral");

	/** The wisp plane, without history and exempt from garbage collection. */
	public static final NO_HISTORY = new PersistenceMode("no_history");

	private inline function new(value:String) {
		this = value;
	}

	/** A requested mode, with its exact bytes; `normalizePersistenceMode` refuses an unknown one. */
	public static inline function ofRequested(raw:String):PersistenceMode {
		return new PersistenceMode(raw);
	}

	/** Upstream PersistenceMode.IsValid (internal/types/types.go:945-949). */
	public function isValid():Bool {
		return switch this {
			case "persistent" | "ephemeral" | "no_history": true;
			case _: false;
		};
	}

	public inline function toString():String {
		return this;
	}
}

/** Whether the issue lives on the wisp plane: ephemeral or no-history. */
function isWispPlane(persistence:IssuePersistence):Bool {
	return persistence.ephemeral || persistence.noHistory;
}

/**
	Upstream EffectiveStorageClass (internal/types/types.go:1048-1059): the
	marker when it is set, otherwise ephemeral on the wisp plane and versioned
	elsewhere.
**/
function effectiveStorageClass(persistence:IssuePersistence):StorageClass {
	if (persistence.storageClass.toString() != "")
		return persistence.storageClass;
	return isWispPlane(persistence) ? StorageClass.EPHEMERAL : StorageClass.VERSIONED;
}

/** Upstream persistenceMode (internal/types/types.go:1061-1069): no_history first, then ephemeral. */
function persistenceMode(persistence:IssuePersistence):PersistenceMode {
	if (persistence.noHistory)
		return PersistenceMode.NO_HISTORY;
	return persistence.ephemeral ? PersistenceMode.EPHEMERAL : PersistenceMode.PERSISTENT;
}

/**
	The persistence part of upstream's issue check (internal/types/types.go:406-425):
	ephemeral and no_history are exclusive; the marker must be valid; and a
	set marker must agree with the plane: ephemeral on the wisp plane, never
	ephemeral elsewhere. Null when the persistence is coherent.
**/
function checkPersistence(persistence:IssuePersistence):Null<IssueFailure> {
	if (persistence.ephemeral && persistence.noHistory)
		return EphemeralWithNoHistory;
	final storageClass = persistence.storageClass.toString();
	if (!persistence.storageClass.isValid())
		return StorageClassInvalid(storageClass);
	if (storageClass != "") {
		if (isWispPlane(persistence) && storageClass != "ephemeral")
			return StorageClassConflictsWithWispPlane(storageClass);
		if (!isWispPlane(persistence) && storageClass == "ephemeral")
			return StorageClassEphemeralOffWispPlane;
	}
	return null;
}

/**
	Upstream NormalizePersistenceMode (internal/types/types.go:951-1003): the
	persistence that `mode` gives the issue, without changing it. The marker is
	kept, except that promotion to persistent clears an ephemeral marker and a
	move to the wisp plane clears a versioned one. An unversioned issue stays
	persistent. The checks run in upstream's order and use its own words,
	which differ from the issue check's.
**/
function normalizePersistenceMode(current:IssuePersistence, mode:PersistenceMode):IssueParse<IssuePersistence> {
	if (!mode.isValid())
		return Invalid(PersistenceModeInvalid(mode.toString()));
	if (current.ephemeral && current.noHistory)
		return Invalid(EphemeralWithNoHistory);
	final storageClass = current.storageClass.toString();
	if (!current.storageClass.isValid())
		return Invalid(PersistenceStorageClassInvalid(storageClass));
	final wispPlane = isWispPlane(current);
	if (wispPlane && storageClass != "" && storageClass != "ephemeral")
		return Invalid(PersistenceStorageClassConflict(storageClass));
	if (!wispPlane && storageClass == "ephemeral")
		return Invalid(PersistenceEphemeralClassOffPlane);
	if (storageClass == "unversioned" && mode.toString() != "persistent")
		return Invalid(PersistenceUnversionedDemotion(mode.toString()));
	if (persistenceMode(current).toString() == mode.toString())
		return Valid(current);
	return Valid(switch mode.toString() {
		case "persistent": {
				ephemeral: false,
				noHistory: false,
				storageClass: storageClass == "ephemeral" ? StorageClass.UNSET : current.storageClass
			};
		case "ephemeral": {
				ephemeral: true,
				noHistory: false,
				storageClass: storageClass == "versioned" ? StorageClass.UNSET : current.storageClass
			};
		case _: {
				ephemeral: false,
				noHistory: true,
				storageClass: storageClass == "versioned" ? StorageClass.UNSET : current.storageClass
			};
	});
}
