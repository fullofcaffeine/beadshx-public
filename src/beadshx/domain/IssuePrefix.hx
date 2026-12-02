package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;
import beadshx.store.CustomConfig.goTrimSpace;
import haxe.io.Bytes;

/**
	The prefix of a workspace's issue IDs, such as `bd` or `bd-`.

	Why: upstream keeps the prefix with or without its final hyphen and trims
	it differently in different places; a plain string hid which form a value
	had. What: the exact bytes of the prefix as configured or typed, with the
	two forms that upstream derives from it (`bare` and `withHyphen`).
	How: `parse` checks a new prefix as `bd rename-prefix` does; `ofConfig`
	takes the stored issue_prefix, which upstream never checks.
**/
abstract IssuePrefix(String) {
	private inline function new(value:String) {
		this = value;
	}

	/**
		Upstream validatePrefix (cmd/bd/rename_prefix.go:223-239), its only check
		of a new prefix: after its final hyphens go, the prefix is not empty and
		matches `^[a-z][a-z0-9-]*$`. The value keeps its final hyphens; upstream's
		other hyphen check can never fail after that trim.
	**/
	public static function parse(raw:String):IdentifierParse<IssuePrefix> {
		final trimmed = trimFinalHyphens(raw);
		if (trimmed == "")
			return Rejected(PrefixEmpty(raw));
		final bytes = Bytes.ofString(trimmed);
		for (index in 0...bytes.length) {
			final code = bytes.get(index);
			final lower = code >= "a".code && code <= "z".code;
			if (!lower && (index == 0 || !(code >= "0".code && code <= "9".code || code == "-".code)))
				return Rejected(PrefixMalformed(raw, trimmed));
		}
		return Parsed(new IssuePrefix(raw));
	}

	/**
		The stored issue_prefix (or config.yaml's issue-prefix) as upstream reads
		it: any value, and none for an empty one, where upstream's lookups take
		`bd` (internal/utils/id_parser.go:66-70).
	**/
	public static function ofConfig(raw:String):Null<IssuePrefix> {
		return raw == "" ? null : new IssuePrefix(raw);
	}

	/** The prefix without one final hyphen, as upstream's lookups and ID checks trim it (strings.TrimSuffix, internal/utils/id_parser.go:81). */
	public function bare():String {
		return StringTools.endsWith(this, "-") ? this.substr(0, this.length - 1) : this;
	}

	/** The prefix that starts an ID: the prefix with a final hyphen added when it has none (internal/utils/id_parser.go:72-76). */
	public function withHyphen():String {
		return StringTools.endsWith(this, "-") ? this : this + "-";
	}

	/** The prefix without any final hyphen, as `bd rename-prefix` stores it (strings.TrimRight, cmd/bd/rename_prefix.go:92). */
	public inline function withoutFinalHyphens():String {
		return trimFinalHyphens(this);
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream ValidateIDPrefixAllowed (internal/validation/bead.go:139-168), the
	cross-workspace check of an explicit issue ID: null when `force` is set,
	when there is no database prefix (or it is only a hyphen), or when the ID
	starts with the database prefix or an allowed prefix and a hyphen. Each
	entry of the comma-separated `allowedPrefixes` is trimmed of Go's spaces
	and one final hyphen first. Otherwise the ID belongs to another workspace.
**/
function checkIssueIdPrefix(id:IssueId, databasePrefix:Null<IssuePrefix>, allowedPrefixes:String, force:Bool):Null<IdentifierFailure> {
	final database = databasePrefix == null ? "" : databasePrefix.bare();
	if (force || database == "")
		return null;
	final raw = id.toString();
	if (StringTools.startsWith(raw, database + "-"))
		return null;
	if (allowedPrefixes != "")
		for (entry in allowedPrefixes.split(",")) {
			final trimmed = goTrimSpace(entry);
			final allowed = StringTools.endsWith(trimmed, "-") ? trimmed.substr(0, trimmed.length - 1) : trimmed;
			if (allowed != "" && StringTools.startsWith(raw, allowed + "-"))
				return null;
		}
	return PrefixMismatch(raw, database, allowedPrefixes);
}

/** Go's strings.TrimRight with `-`: every final hyphen goes. */
private function trimFinalHyphens(value:String):String {
	var end = value.length;
	while (end > 0 && value.charAt(end - 1) == "-")
		end--;
	return value.substr(0, end);
}
