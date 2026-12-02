package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;

/**
	A dependency target in another project: `external:<project>:<capability>`.

	Why: such a target names no issue of this workspace, so it must never be
	resolved or routed as an issue ID. What: the exact bytes of the reference.
	How: `parse` checks a new reference as `bd dep add` does; `ofStored` takes
	a stored target, which upstream never checks again. `project` and
	`capability` split it as upstream ParseExternalRef does.
**/
abstract ExternalReference(String) {
	/** The scheme that marks an external target (upstream IsExternalRef, cmd/bd/dep.go:1382-1385). */
	public static inline final SCHEME = "external:";

	private inline function new(value:String) {
		this = value;
	}

	/**
		Upstream validateExternalRef (cmd/bd/dep.go:1357-1380): the reference
		starts with `external:`, has a second colon, and names a project and a
		capability that are not empty. The capability keeps any later colon.
	**/
	public static function parse(raw:String):IdentifierParse<ExternalReference> {
		if (!StringTools.startsWith(raw, SCHEME))
			return Rejected(ExternalReferenceWithoutScheme(raw));
		final separator = raw.indexOf(":", SCHEME.length);
		if (separator < 0)
			return Rejected(ExternalReferenceMalformed(raw));
		if (separator == SCHEME.length)
			return Rejected(ExternalReferenceWithoutProject(raw));
		if (separator == raw.length - 1)
			return Rejected(ExternalReferenceWithoutCapability(raw));
		return Parsed(new ExternalReference(raw));
	}

	/** A stored dependency target that starts with `external:`, kept as it is. */
	public static inline function ofStored(raw:String):ExternalReference {
		return new ExternalReference(raw);
	}

	/** Upstream ParseExternalRef's project (cmd/bd/dep.go:1387-1398): empty when the reference has no second colon. */
	public function project():String {
		final separator = secondColon();
		return separator < 0 ? "" : this.substring(SCHEME.length, separator);
	}

	/** Upstream ParseExternalRef's capability: everything after the second colon, or empty when there is none. */
	public function capability():String {
		final separator = secondColon();
		return separator < 0 ? "" : this.substr(separator + 1);
	}

	public inline function toString():String {
		return this;
	}

	/** strings.SplitN(ref, ":", 3)'s second cut, or -1 when the reference does not split into three parts. */
	function secondColon():Int {
		return StringTools.startsWith(this, SCHEME) ? this.indexOf(":", SCHEME.length) : -1;
	}
}
