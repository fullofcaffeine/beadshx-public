package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;
import haxe.io.Bytes;

/**
	A Dolt commit hash: the native revision of a Beads database, as
	`DOLT_HASHOF('HEAD')` and `dolt_log.commit_hash` give it.

	Why: a revision names the exact database state that a read saw or that a
	guard expects; a shortened or mistyped one names another state or none.
	What: the exact bytes of one full hash, 32 base32 characters (`0-9`, `a-v`).
	How: `parse` checks a value as upstream's doltCommitHashRE does
	(internal/storage/issueops/blocked_merge.go:12-15). A branch name or an
	abbreviated hash is a Dolt ref, not a revision: upstream checks a ref with
	ValidateRef (internal/storage/issueops/as_of.go:13-30), which this type
	does not model yet.
**/
abstract NativeRevision(String) {
	/** The length of a Dolt commit hash. */
	public static inline final LENGTH = 32;

	private inline function new(value:String) {
		this = value;
	}

	/**
		The hash, or a refusal. A value shorter than 32 characters that has only
		base32 characters is `RevisionTruncated`: it has the form of an
		abbreviation, such as the 8 characters that `bd history` shows. A
		branch name made of those letters, such as `main`, has the same form.
		Every other value is `RevisionMalformed`.
	**/
	public static function parse(raw:String):IdentifierParse<NativeRevision> {
		final bytes = Bytes.ofString(raw);
		for (index in 0...bytes.length) {
			final code = bytes.get(index);
			if (!(code >= "0".code && code <= "9".code || code >= "a".code && code <= "v".code))
				return Rejected(RevisionMalformed(raw));
		}
		if (bytes.length == LENGTH)
			return Parsed(new NativeRevision(raw));
		return bytes.length > 0 && bytes.length < LENGTH ? Rejected(RevisionTruncated(raw)) : Rejected(RevisionMalformed(raw));
	}

	public inline function toString():String {
		return this;
	}
}
