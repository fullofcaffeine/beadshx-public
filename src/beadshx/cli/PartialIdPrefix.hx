package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;

/**
	The prefixes that one partial-ID lookup works with, as upstream
	ResolvePartialID builds them (internal/utils/id_parser.go:65-87).
**/
typedef PartialIdPrefixes = {
	/** The issue prefix with a final hyphen: the lookup adds it to an ID and strips it from the hash. */
	final withHyphen:String;

	/** The issue prefix without its final hyphen, then each allowed prefix; they name a candidate's prefix before the heuristic does. */
	final known:Array<String>;
}

/**
	Upstream's prefixes for one lookup: `issuePrefix`, or `bd` when it is
	empty, and the comma-separated `allowedPrefixes`, each trimmed, without
	its final hyphen, and left out when that leaves nothing.
**/
function partialIdPrefixes(issuePrefix:String, allowedPrefixes:String):PartialIdPrefixes {
	final prefix = issuePrefix == "" ? "bd" : issuePrefix;
	final known = [trimFinalHyphen(prefix)];
	if (allowedPrefixes != "")
		for (part in allowedPrefixes.split(",")) {
			final allowed = trimFinalHyphen(goTrimSpace(part));
			if (allowed != "")
				known.push(allowed);
		}
	return {withHyphen: StringTools.endsWith(prefix, "-") ? prefix : prefix + "-", known: known};
}

/**
	Upstream's normalized input (internal/utils/id_parser.go:96-113): the input
	as it is when it starts with the issue prefix and its hyphen, with a known
	prefix and a hyphen, or looks prefixed (looksLikePrefixedId); otherwise
	the input after the issue prefix and its hyphen.
**/
function normalizePartialId(input:String, prefixes:PartialIdPrefixes):String {
	if (StringTools.startsWith(input, prefixes.withHyphen) || hasKnownPrefix(input, prefixes.known) || looksLikePrefixedId(input))
		return input;
	return prefixes.withHyphen + input;
}

/** The hash that the lookup searches for: the normalized input without the issue prefix and its hyphen. */
function partialIdHash(normalized:String, prefixes:PartialIdPrefixes):String {
	return StringTools.startsWith(normalized, prefixes.withHyphen) ? normalized.substr(prefixes.withHyphen.length) : normalized;
}

/**
	The hash of one candidate ID (internal/utils/id_parser.go:151-158 and
	:183-188): the ID after the prefix that extractIssuePrefixKnown names and
	its hyphen, or the whole ID when there is no such prefix.
**/
function candidateHash(id:String, known:Array<String>):String {
	final prefix = extractIssuePrefixKnown(id, known);
	return prefix != "" && StringTools.startsWith(id, prefix + "-") ? id.substr(prefix.length + 1) : id;
}

/**
	Upstream ExtractIssuePrefixKnown (internal/utils/issue_id.go:111-135): the
	longest known prefix that the ID starts with, followed by a hyphen, after
	each is trimmed and loses its final hyphen; otherwise extractIssuePrefix.
**/
function extractIssuePrefixKnown(issueId:String, knownPrefixes:Array<String>):String {
	var longest = "";
	for (prefix in knownPrefixes) {
		final cleaned = trimFinalHyphen(goTrimSpace(prefix));
		if (cleaned != "" && cleaned.length > longest.length && StringTools.startsWith(issueId, cleaned + "-"))
			longest = cleaned;
	}
	return longest != "" ? longest : extractIssuePrefix(issueId);
}

/**
	Upstream ExtractIssuePrefix (internal/utils/issue_id.go:23-56): the part
	before the last hyphen when the part after it (up to its first dot) is
	numeric or looks like a hash, or is empty; otherwise the part before the
	first hyphen. Empty without a hyphen after the first character.
**/
function extractIssuePrefix(issueId:String):String {
	final lastHyphen = issueId.lastIndexOf("-");
	if (lastHyphen <= 0)
		return "";
	final suffix = issueId.substr(lastHyphen + 1);
	if (suffix == "")
		return issueId.substr(0, lastHyphen);
	final dot = suffix.indexOf(".");
	final basePart = dot > 0 ? suffix.substr(0, dot) : suffix;
	if (isNumeric(basePart) || isLikelyHash(basePart))
		return issueId.substr(0, lastHyphen);
	return issueId.substr(0, issueId.indexOf("-"));
}

/**
	Upstream looksLikePrefixedID (internal/utils/id_parser.go:274-301): a
	prefix of one to eight lowercase letters and digits, a hyphen, and a
	suffix that starts with a lowercase letter or a digit.
**/
function looksLikePrefixedId(input:String):Bool {
	final hyphen = input.indexOf("-");
	if (hyphen <= 0 || hyphen > 8)
		return false;
	for (index in 0...hyphen)
		if (!isLowerAlphanumeric(input.charCodeAt(index)))
			return false;
	return hyphen + 1 < input.length && isLowerAlphanumeric(input.charCodeAt(hyphen + 1));
}

/** Upstream hasKnownPrefix (internal/utils/id_parser.go:306-313). */
function hasKnownPrefix(input:String, knownPrefixes:Array<String>):Bool {
	for (prefix in knownPrefixes)
		if (prefix != "" && StringTools.startsWith(input, prefix + "-"))
			return true;
	return false;
}

/** Upstream isNumeric (internal/utils/issue_id.go:59-69). */
private function isNumeric(value:String):Bool {
	if (value == "")
		return false;
	for (index in 0...value.length) {
		final code = value.charCodeAt(index);
		if (code == null || code < "0".code || code > "9".code)
			return false;
	}
	return true;
}

/**
	Upstream isLikelyHash (internal/utils/issue_id.go:71-95): three to eight
	letters and digits, with a digit when there are four or more.
**/
private function isLikelyHash(value:String):Bool {
	if (value.length < 3 || value.length > 8)
		return false;
	var hasDigit = value.length == 3;
	for (index in 0...value.length) {
		final code = value.charCodeAt(index);
		if (code == null)
			return false;
		if (code >= "0".code && code <= "9".code)
			hasDigit = true;
		else if (!(code >= "a".code && code <= "z".code || code >= "A".code && code <= "Z".code))
			return false;
	}
	return hasDigit;
}

private function isLowerAlphanumeric(code:Null<Int>):Bool {
	return code != null && (code >= "a".code && code <= "z".code || code >= "0".code && code <= "9".code);
}

/** Go's strings.TrimSuffix with `-`: one final hyphen goes. */
private function trimFinalHyphen(value:String):String {
	return StringTools.endsWith(value, "-") ? value.substr(0, value.length - 1) : value;
}
