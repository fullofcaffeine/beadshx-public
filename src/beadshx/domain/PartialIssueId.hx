package beadshx.domain;

import beadshx.domain.IdentifierFailure;
import beadshx.relation.DependencyRead.compareUtf8;

/** What a lookup by a partial issue ID found, after upstream's exact lookups missed. */
enum PartialIssueIdResolution {
	/** Exactly one issue: the lookup resolves to it. */
	ResolvedIssueId(id:IssueId);

	/** More than one issue, sorted by their bytes: the lookup fails as ambiguous. */
	AmbiguousIssueId(matches:Array<IssueId>);

	/** No issue: the lookup fails as not found. */
	UnmatchedIssueId;
}

/**
	What a user typed to name an issue: a full ID, an ID without its prefix, or
	the start of a hash, such as `bd-a3f8e9`, `a3f8e9` or `a3f8`.

	Why: a partial ID is not an issue ID until the store resolves it, and it
	can match no issue or several. A plain string could not say so.
	What: the exact bytes typed, which upstream's messages quote. Upstream's
	ResolvePartialID accepts any input (internal/utils/id_parser.go:52-228),
	so `of` refuses nothing.
	How: the store lookup that resolves the ID stays with its caller until the
	typed application ports exist (BHX-M07-08); today that is
	Application.resolvePartialId. `partialIdSearchPart` is the text that the
	lookup searches for, `resolveMatches` turns its candidates into a result,
	and `resolutionFailure` gives the typed failure of a result that fails.
**/
abstract PartialIssueId(String) {
	private inline function new(value:String) {
		this = value;
	}

	public static inline function of(raw:String):PartialIssueId {
		return new PartialIssueId(raw);
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream partialIDSearchPart and looksLikePartialIDHash
	(internal/utils/id_parser.go:230-254): the text that the ID search looks
	for in `hashPart`, the input after the configured prefix and its hyphen.
	That is the part after the last hyphen when it is not empty and is
	searchable too, or else the whole hash. Null when the hash is empty or
	has a space or a character other than an ASCII letter, a digit, a hyphen
	or a dot: upstream then reports no issue without a search, as it does for
	a truncated input such as `bd-`, whose hash is empty.
**/
function partialIdSearchPart(hashPart:String):Null<String> {
	if (!isSearchable(hashPart))
		return null;
	final hyphen = hashPart.lastIndexOf("-");
	if (hyphen >= 0 && hyphen < hashPart.length - 1) {
		final suffix = hashPart.substr(hyphen + 1);
		if (isSearchable(suffix))
			return suffix;
	}
	return hashPart;
}

/**
	The result of the abbreviation matches of upstream ResolvePartialID
	(internal/utils/id_parser.go:214-227): none is not found, one resolves, and
	more than one is ambiguous. Upstream sorts them with sort.Strings, by
	their bytes, so that its message lists them alike on every store.
**/
function resolveMatches(matches:Array<IssueId>):PartialIssueIdResolution {
	final sorted = matches.copy();
	sorted.sort((left, right) -> compareUtf8(left.toString(), right.toString()));
	return switch sorted.length {
		case 0: UnmatchedIssueId;
		case 1: ResolvedIssueId(sorted[0]);
		case _: AmbiguousIssueId(sorted);
	};
}

/** The typed failure of a lookup of `input` that ended in `resolution`, or null when it resolved. */
function resolutionFailure(input:PartialIssueId, resolution:PartialIssueIdResolution):Null<IdentifierFailure> {
	return switch resolution {
		case ResolvedIssueId(_): null;
		case UnmatchedIssueId: IssueNotFound(input.toString());
		case AmbiguousIssueId(matches): IssueIdAmbiguous(input.toString(), matches.map(match -> match.toString()));
	};
}

/** Upstream looksLikePartialIDHash: not empty, and only ASCII letters, digits, hyphens and dots. */
private function isSearchable(value:String):Bool {
	if (value == "")
		return false;
	for (index in 0...value.length) {
		final code = value.charCodeAt(index);
		final accepted = code >= "0".code && code <= "9".code || code >= "a".code && code <= "z".code || code >= "A".code && code <= "Z".code
			|| code == "-".code || code == ".".code;
		if (!accepted)
			return false;
	}
	return true;
}
