package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;
import haxe.io.Bytes;

/**
	The name of the Dolt database that holds a workspace's issues, such as
	`beads` or `my_project`.

	Why: upstream puts the name into SQL statements, so it checks the name
	before it uses it, and an embedded store allows fewer names than a server.
	What: the exact bytes of one name. How: `parseServer` checks a name as
	upstream's server store does, and `parseEmbedded` as its embedded store
	does. Both count bytes, as Go's `len` does.
**/
abstract DatabaseName(String) {
	/** The longest name, in bytes, that either store accepts. */
	public static inline final MAX_BYTES = 64;

	private inline function new(value:String) {
		this = value;
	}

	/**
		Upstream ValidateDatabaseName (internal/storage/dolt/history.go:18-40):
		not empty, at most 64 bytes, and `^[a-zA-Z_][a-zA-Z0-9_\-]*$`, so a
		hyphen is allowed after the first character.
	**/
	public static function parseServer(raw:String):IdentifierParse<DatabaseName> {
		final bytes = Bytes.ofString(raw);
		if (bytes.length == 0)
			return Rejected(DatabaseNameEmpty);
		if (bytes.length > MAX_BYTES)
			return Rejected(DatabaseNameTooLong(raw));
		return isIdentifier(bytes, true) ? Parsed(new DatabaseName(raw)) : Rejected(DatabaseNameMalformed(raw));
	}

	/**
		Upstream db.ValidateIdentifier (internal/storage/domain/db/ddl.go:9-23),
		the shared check of an embedded database name: at most 64 bytes, then
		`^[a-zA-Z_][a-zA-Z0-9_]*$`, so an empty name or a hyphen is refused.
		The embedded store's own opens refuse the same names in their own
		words, which InvalidDatabaseName gives.
	**/
	public static function parseEmbedded(raw:String):IdentifierParse<DatabaseName> {
		final bytes = Bytes.ofString(raw);
		if (bytes.length > MAX_BYTES)
			return Rejected(EmbeddedDatabaseNameTooLong(raw));
		return bytes.length > 0
			&& isIdentifier(bytes, false) ? Parsed(new DatabaseName(raw)) : Rejected(EmbeddedDatabaseNameMalformed(raw));
	}

	public inline function toString():String {
		return this;
	}
}

/** A letter or an underscore first, then letters, digits, underscores and, when `hyphens` is set, hyphens; all ASCII. */
private function isIdentifier(bytes:Bytes, hyphens:Bool):Bool {
	for (index in 0...bytes.length) {
		final code = bytes.get(index);
		final start = code >= "a".code && code <= "z".code || code >= "A".code && code <= "Z".code || code == "_".code;
		final later = code >= "0".code && code <= "9".code || hyphens && code == "-".code;
		if (!start && (index == 0 || !later))
			return false;
	}
	return true;
}
