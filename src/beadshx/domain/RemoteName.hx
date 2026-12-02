package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;
import haxe.io.Bytes;

/**
	The name of a Dolt remote, such as `origin`.

	Why: upstream passes the name to Dolt's remote procedures, so it checks it
	first. What: the exact bytes of one name. How: `parse` checks a name as
	upstream ValidateRemoteName does (internal/remotecache/url.go:54-57 and
	:189-206). Its federation peers follow the same pattern
	(internal/storage/dolt/credentials.go:36-51).
**/
abstract RemoteName(String) {
	/** The longest name, in bytes. */
	public static inline final MAX_BYTES = 64;

	private inline function new(value:String) {
		this = value;
	}

	/**
		Not empty, at most 64 bytes, not starting with a hyphen, and
		`^[a-zA-Z][a-zA-Z0-9_-]*$`; each check has its own words, in this order.
	**/
	public static function parse(raw:String):IdentifierParse<RemoteName> {
		final bytes = Bytes.ofString(raw);
		if (bytes.length == 0)
			return Rejected(RemoteNameEmpty);
		if (bytes.length > MAX_BYTES)
			return Rejected(RemoteNameTooLong(raw));
		if (bytes.get(0) == "-".code)
			return Rejected(RemoteNameStartsWithDash(raw));
		for (index in 0...bytes.length) {
			final code = bytes.get(index);
			final letter = code >= "a".code && code <= "z".code || code >= "A".code && code <= "Z".code;
			final later = code >= "0".code && code <= "9".code || code == "_".code || code == "-".code;
			if (!letter && (index == 0 || !later))
				return Rejected(RemoteNameMalformed(raw));
		}
		return Parsed(new RemoteName(raw));
	}

	public inline function toString():String {
		return this;
	}
}
