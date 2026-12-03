package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;

/**
	The class of a wisp for TTL-based compaction (upstream types.WispType,
	internal/types/types.go:865-902). Empty means the default TTL.

	How: `parse` reads `bd create --wisp-type` as upstream does; `ofStored`
	takes the stored wisp_type cell, which can hold any text.
**/
abstract WispType(String) {
	/** No wisp type: the default TTL. */
	public static final UNSET = new WispType("");

	/** A liveness ping (TTL 6h). */
	public static final HEARTBEAT = new WispType("heartbeat");

	/** A health check acknowledgement (TTL 6h). */
	public static final PING = new WispType("ping");

	/** A patrol cycle report (TTL 24h). */
	public static final PATROL = new WispType("patrol");

	/** A garbage collection report (TTL 24h). */
	public static final GC_REPORT = new WispType("gc_report");

	/** A force-kill or recovery action (TTL 7d). */
	public static final RECOVERY = new WispType("recovery");

	/** An error report (TTL 7d). */
	public static final ERROR = new WispType("error");

	/** A human escalation (TTL 7d). */
	public static final ESCALATION = new WispType("escalation");

	private inline function new(value:String) {
		this = value;
	}

	/** cmd/bd/create.go:221-228: empty, or a valid wisp type. */
	public static function parse(raw:String):IssueParse<WispType> {
		final wispType = new WispType(raw);
		return wispType.isValid() ? Valid(wispType) : Invalid(WispTypeInvalid(raw));
	}

	/** A wisp type that the store returned, with its exact bytes. */
	public static inline function ofStored(raw:String):WispType {
		return new WispType(raw);
	}

	/** Upstream WispType.IsValid (internal/types/types.go:891-897). */
	public function isValid():Bool {
		return switch this {
			case "" | "heartbeat" | "ping" | "patrol" | "gc_report" | "recovery" | "error" | "escalation": true;
			case _: false;
		};
	}

	public inline function toString():String {
		return this;
	}
}
