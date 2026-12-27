package beadshx.store;

import beadshx.relation.DependencyRead.compareUtf8;
import haxe.Json;

/** Minimal issue projection used by exact duplicate grouping and mechanical similarity. */
typedef DuplicateCandidate = {
	final id:String;
	final title:String;
	final description:String;
	final design:String;
	final acceptanceCriteria:String;
	final notes:String;
	final status:String;
	final priority:Int;
	final dependencyCount:Int;
	final dependentCount:Int;
}

/** One detected pair of similar issues returned by `bd find-duplicates`. */
typedef SimilarPair = {
	final issueA:DuplicateCandidate;
	final issueB:DuplicateCandidate;
	final similarity:Float;
	final method:String;
	final reason:String;
}

/** Parsed float64 CLI flag value, or pflag-matching diagnostic message. */
enum FloatFlagValue {
	FloatAccepted(value:Float);
	FloatRejected(message:String);
}

/**
	Pure, target-neutral duplicate detection and similarity engine for
	`bd duplicates` (`cmd/bd/duplicates.go`) and `bd find-duplicates` /
	`bd find-dups` (`cmd/bd/find_duplicates.go`).

	Why: keeping grouping, text-reference counting, anti-orphan winner scoring,
	tokenization, multiset Jaccard + term-frequency cosine similarity, and
	float64 flag parsing target-neutral lets both `--interp` unit tests and Go
	binaries execute the exact same rules.
**/
final class DuplicatesRules {
	/** Filters out closed issues (`openIssuesOf`, `cmd/bd/duplicates.go:71-79`). */
	public static function openIssuesOf(allIssues:Array<DuplicateCandidate>):Array<DuplicateCandidate> {
		return [for (issue in allIssues) if (issue.status != "closed") issue];
	}

	/**
		Filters out closed issues only when `--status` was not specified
		(`filterClosedIfNoStatus`, `cmd/bd/find_duplicates.go:147-158`).
	**/
	public static function filterClosedIfNoStatus(issues:Array<DuplicateCandidate>, status:String):Array<DuplicateCandidate> {
		if (status != "")
			return issues;
		return openIssuesOf(issues);
	}

	/**
		Groups issues by exact `(title, description, design, acceptanceCriteria, status)`
		and returns every group with at least 2 issues, in deterministic first-seen
		order (`findDuplicateGroups`, `cmd/bd/duplicates.go:204-224`).
	**/
	public static function findDuplicateGroups(issues:Array<DuplicateCandidate>):Array<Array<DuplicateCandidate>> {
		final buckets = new Map<String, Array<DuplicateCandidate>>();
		final order = new Array<String>();
		for (issue in issues) {
			final key = contentKey(issue);
			var group = buckets.get(key);
			if (group == null) {
				group = [];
				buckets.set(key, group);
				order.push(key);
			}
			group.push(issue);
		}
		final result = new Array<Array<DuplicateCandidate>>();
		for (key in order) {
			final group = buckets.get(key);
			if (group != null && group.length > 1)
				result.push(group);
		}
		return result;
	}

	/**
		Counts text references matching Go's `\b[a-zA-Z][-a-zA-Z0-9]*-\d+\b`
		across `description`, `design`, `acceptanceCriteria`, and `notes` of all
		issues (`countReferences`, `cmd/bd/duplicates.go:234-253`).
	**/
	public static function countTextReferences(issues:Array<DuplicateCandidate>):Map<String, Int> {
		final counts = new Map<String, Int>();
		for (issue in issues) {
			for (text in [issue.description, issue.design, issue.acceptanceCriteria, issue.notes]) {
				if (text == "")
					continue;
				scanTextReferences(text, counts);
			}
		}
		return counts;
	}

	/**
		Anti-orphan structural weight (`dependentCount * 3 + dependsOnCount`,
		`cmd/bd/duplicates.go:291`).
	**/
	public static inline function structuralWeight(dependentCount:Int, dependsOnCount:Int):Int {
		return dependentCount * 3 + dependsOnCount;
	}

	/**
		Chooses the merge winner for one duplicate group (`chooseMergeTarget`,
		`cmd/bd/duplicates.go:281-330`):
		1. Highest structural weight (`dependentCount * 3 + dependencyCount`)
		2. Highest text reference count (`refCounts[id]`)
		3. Lexicographically smallest ID (UTF-8 byte order).
	**/
	public static function chooseMergeTarget(group:Array<DuplicateCandidate>, refCounts:Map<String, Int>):Null<DuplicateCandidate> {
		if (group.length == 0)
			return null;
		var target = group[0];
		var targetWeight = structuralWeight(target.dependentCount, target.dependencyCount);
		var targetRefs = refCountOf(refCounts, target.id);
		for (i in 1...group.length) {
			final issue = group[i];
			final issueWeight = structuralWeight(issue.dependentCount, issue.dependencyCount);
			final issueRefs = refCountOf(refCounts, issue.id);
			if (issueWeight > targetWeight) {
				target = issue;
				targetWeight = issueWeight;
				targetRefs = issueRefs;
				continue;
			}
			if (issueWeight < targetWeight)
				continue;
			if (issueRefs > targetRefs) {
				target = issue;
				targetWeight = issueWeight;
				targetRefs = issueRefs;
				continue;
			}
			if (issueRefs < targetRefs)
				continue;
			if (compareUtf8(issue.id, target.id) < 0) {
				target = issue;
				targetWeight = issueWeight;
				targetRefs = issueRefs;
			}
		}
		return target;
	}

	/** Returns the non-target IDs of `group` in group order. */
	public static function mergeSourcesOf(group:Array<DuplicateCandidate>, targetId:String):Array<String> {
		return [for (issue in group) if (issue.id != targetId) issue.id];
	}

	/** Returns the combined text compared by `find-duplicates` (`issueText`, `cmd/bd/find_duplicates.go:258-264`). */
	public static function issueSimilarityText(title:String, description:String):String {
		return description != "" ? '$title $description' : title;
	}

	/**
		Splits `text` into lowercase word frequency counts, preserving hyphens
		within tokens and skipping single-character tokens (`tokenize`,
		`cmd/bd/find_duplicates.go:244-255`).
	**/
	public static function tokenize(text:String):Map<String, Int> {
		final tokens = new Map<String, Int>();
		final lower = text.toLowerCase();
		var buf = new StringBuf();
		var len = 0;
		for (i in 0...lower.length) {
			final code = lower.charCodeAt(i);
			if (isTokenChar(code)) {
				buf.addChar(code);
				len++;
			} else if (len > 0) {
				if (len > 1) {
					final word = buf.toString();
					final cur = tokens.get(word);
					tokens.set(word, cur == null ? 1 : cur + 1);
				}
				buf = new StringBuf();
				len = 0;
			}
		}
		if (len > 1) {
			final word = buf.toString();
			final cur = tokens.get(word);
			tokens.set(word, cur == null ? 1 : cur + 1);
		}
		return tokens;
	}

	/**
		Multiset Jaccard similarity between two token frequency maps
		(`jaccardSimilarity`, `cmd/bd/find_duplicates.go:267-303`).
	**/
	public static function jaccardSimilarity(a:Map<String, Int>, b:Map<String, Int>):Float {
		var intersection = 0;
		var union = 0;
		for (token in a.keys()) {
			final countA = a.get(token);
			final countB = b.get(token);
			if (countB != null) {
				intersection += countA < countB ? countA : countB;
				union += countA > countB ? countA : countB;
			} else {
				union += countA;
			}
		}
		for (token in b.keys()) {
			if (!a.exists(token)) {
				final countB = b.get(token);
				union += countB;
			}
		}
		if (union == 0)
			return 0.0;
		return intersection / union;
	}

	/**
		Term-frequency cosine similarity between two token frequency maps
		(`cosineSimilarity`, `cmd/bd/find_duplicates.go:306-331`).
	**/
	public static function cosineSimilarity(a:Map<String, Int>, b:Map<String, Int>):Float {
		var dotProduct = 0.0;
		var magA = 0.0;
		var magB = 0.0;
		for (token in a.keys()) {
			final fa:Float = a.get(token);
			magA += fa * fa;
			final countB = b.get(token);
			if (countB != null)
				dotProduct += fa * countB;
		}
		for (token in b.keys()) {
			final fb:Float = b.get(token);
			magB += fb * fb;
		}
		if (magA == 0.0 || magB == 0.0)
			return 0.0;
		return dotProduct / (Math.sqrt(magA) * Math.sqrt(magB));
	}

	/**
		Computes all mechanically similar issue pairs above `threshold`, sorted
		by descending similarity and capped at `limit` when `limit > 0`
		(`findMechanicalDuplicates` + `reportFindDuplicates`,
		`cmd/bd/find_duplicates.go:173-189,334-370`).
	**/
	public static function findMechanicalDuplicates(issues:Array<DuplicateCandidate>, threshold:Float, limit:Int = 0):Array<SimilarPair> {
		final tokenized = [
			for (issue in issues)
				tokenize(issueSimilarityText(issue.title, issue.description))
		];
		final indexed = new Array<{pair:SimilarPair, order:Int}>();
		var order = 0;
		for (i in 0...issues.length) {
			for (j in (i + 1)...issues.length) {
				final jaccard = jaccardSimilarity(tokenized[i], tokenized[j]);
				final cosine = cosineSimilarity(tokenized[i], tokenized[j]);
				final similarity = (jaccard + cosine) / 2.0;
				if (similarity >= threshold) {
					indexed.push({
						pair: {
							issueA: issues[i],
							issueB: issues[j],
							similarity: similarity,
							method: "mechanical",
							reason: ""
						},
						order: order++
					});
				}
			}
		}
		indexed.sort((a, b) -> {
			if (a.pair.similarity > b.pair.similarity)
				return -1;
			if (a.pair.similarity < b.pair.similarity)
				return 1;
			return a.order - b.order;
		});
		final pairs = [for (entry in indexed) entry.pair];
		if (limit > 0 && pairs.length > limit)
			return pairs.slice(0, limit);
		return pairs;
	}

	/**
		Parses a float64 CLI flag value matching Go `pflag` (`strconv.ParseFloat(raw, 64)`),
		rejecting whitespace, trailing garbage, and empty strings with pflag's
		exact error phrasing.
	**/
	public static function parseFloat64Flag(flagName:String, raw:String, ?quote:String->String):FloatFlagValue {
		final q = quote != null ? quote : (s:String) -> Json.stringify(s);
		if (!isValidGoFloat64Syntax(raw)) {
			final quoted = q(raw);
			return FloatRejected('invalid argument $quoted for "$flagName" flag: strconv.ParseFloat: parsing $quoted: invalid syntax');
		}
		final lower = raw.toLowerCase();
		if (lower == "nan" || lower == "+nan" || lower == "-nan")
			return FloatAccepted(Math.NaN);
		if (lower == "inf" || lower == "+inf" || lower == "infinity" || lower == "+infinity")
			return FloatAccepted(Math.POSITIVE_INFINITY);
		if (lower == "-inf" || lower == "-infinity")
			return FloatAccepted(Math.NEGATIVE_INFINITY);
		final parsed = Std.parseFloat(raw);
		if (Math.isNaN(parsed)) {
			final quoted = q(raw);
			return FloatRejected('invalid argument $quoted for "$flagName" flag: strconv.ParseFloat: parsing $quoted: invalid syntax');
		}
		if (!Math.isFinite(parsed)) {
			final quoted = q(raw);
			return FloatRejected('invalid argument $quoted for "$flagName" flag: strconv.ParseFloat: parsing $quoted: value out of range');
		}
		return FloatAccepted(parsed);
	}

	static function refCountOf(refCounts:Map<String, Int>, id:String):Int {
		final value = refCounts.get(id);
		return value != null ? value : 0;
	}

	static function contentKey(issue:DuplicateCandidate):String {
		// Length-prefixed tuple key prevents any delimiter collision across fields.
		return '${issue.title.length}:${issue.title}|${issue.description.length}:${issue.description}|'
			+ '${issue.design.length}:${issue.design}|${issue.acceptanceCriteria.length}:${issue.acceptanceCriteria}|'
			+ '${issue.status.length}:${issue.status}';
	}

	/**
		Scans `text` for non-overlapping matches of Go's
		`\b[a-zA-Z][-a-zA-Z0-9]*-\d+\b` and increments `counts` for each match.
	**/
	static function scanTextReferences(text:String, counts:Map<String, Int>):Void {
		var pos = 0;
		while (pos < text.length) {
			final c = text.charCodeAt(pos);
			final prevIsWord = pos > 0 && isWordChar(text.charCodeAt(pos - 1));
			if (!prevIsWord && isAsciiLetter(c)) {
				// Consume longest run of [-a-zA-Z0-9] starting at pos, then find
				// the longest prefix ending in -[0-9]+ followed by a word boundary.
				var end = pos + 1;
				while (end < text.length && isRefBodyChar(text.charCodeAt(end)))
					end++;
				var matchedEnd = -1;
				var probe = end;
				while (probe > pos + 2) {
					final lastChar = text.charCodeAt(probe - 1);
					final nextIsWord = probe < text.length && isWordChar(text.charCodeAt(probe));
					if (isAsciiDigit(lastChar) && !nextIsWord) {
						var digitsStart = probe - 1;
						while (digitsStart > pos && isAsciiDigit(text.charCodeAt(digitsStart - 1)))
							digitsStart--;
						if (digitsStart > pos + 1 && text.charCodeAt(digitsStart - 1) == "-".code) {
							matchedEnd = probe;
							break;
						}
					}
					probe--;
				}
				if (matchedEnd > pos) {
					final token = text.substr(pos, matchedEnd - pos);
					final cur = counts.get(token);
					counts.set(token, cur == null ? 1 : cur + 1);
					pos = matchedEnd;
					continue;
				}
			}
			pos++;
		}
	}

	static function isValidGoFloat64Syntax(raw:String):Bool {
		if (raw.length == 0)
			return false;
		final lower = raw.toLowerCase();
		if (lower == "nan" || lower == "+nan" || lower == "-nan" || lower == "inf" || lower == "+inf" || lower == "-inf" || lower == "infinity"
			|| lower == "+infinity" || lower == "-infinity")
			return true;
		var i = 0;
		if (raw.charCodeAt(i) == "+".code || raw.charCodeAt(i) == "-".code)
			i++;
		var intDigits = 0;
		while (i < raw.length && isAsciiDigit(raw.charCodeAt(i))) {
			intDigits++;
			i++;
		}
		var fracDigits = 0;
		if (i < raw.length && raw.charCodeAt(i) == ".".code) {
			i++;
			while (i < raw.length && isAsciiDigit(raw.charCodeAt(i))) {
				fracDigits++;
				i++;
			}
		}
		if (intDigits == 0 && fracDigits == 0)
			return false;
		if (i < raw.length && (raw.charCodeAt(i) == "e".code || raw.charCodeAt(i) == "E".code)) {
			i++;
			if (i < raw.length && (raw.charCodeAt(i) == "+".code || raw.charCodeAt(i) == "-".code))
				i++;
			var expDigits = 0;
			while (i < raw.length && isAsciiDigit(raw.charCodeAt(i))) {
				expDigits++;
				i++;
			}
			if (expDigits == 0)
				return false;
		}
		return i == raw.length;
	}

	static function isAsciiLetter(code:Int):Bool {
		return (code >= "a".code && code <= "z".code) || (code >= "A".code && code <= "Z".code);
	}

	static function isAsciiDigit(code:Int):Bool {
		return code >= "0".code && code <= "9".code;
	}

	static function isWordChar(code:Int):Bool {
		return isAsciiLetter(code) || isAsciiDigit(code) || code == "_".code;
	}

	static function isRefBodyChar(code:Int):Bool {
		return isAsciiLetter(code) || isAsciiDigit(code) || code == "-".code;
	}

	static function isTokenChar(code:Int):Bool {
		if (isAsciiLetter(code) || isAsciiDigit(code) || code == "-".code)
			return true;
		// Preserve non-ASCII Unicode letters/digits (e.g., Latin-1/UTF-8 words) while splitting ASCII punctuation/whitespace.
		return code >= 0xC0 && code != 0xD7 && code != 0xF7;
	}
}
