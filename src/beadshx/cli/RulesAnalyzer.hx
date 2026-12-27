package beadshx.cli;

import beadshx.relation.DependencyRead.compareUtf8;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.StoreResult;
import haxe.io.Bytes;

/** Parsed `.claude/rules/*.md` file (`RuleFile`, `cmd/bd/rules.go:21-30`). */
typedef RuleFile = {
	final path:String;
	final name:String;
	final title:String;
	final doLines:Array<String>;
	final dontLines:Array<String>;
	final body:String;
	final keywords:Array<String>;
	final tokens:Int;
}

/** Tension between two rules (`ContradictionReport`, `cmd/bd/rules.go:33-40`). */
typedef ContradictionReport = {
	final ruleA:String;
	final ruleB:String;
	final tension:String;
	final doLineA:String;
	final dontLineB:String;
	final scopeScore:Float;
}

/** Cluster of rules that could be combined (`MergeCandidate`, `cmd/bd/rules.go:43-47`). */
typedef MergeCandidate = {
	final groupLabel:String;
	final rules:Array<String>;
	final score:Float;
}

/** Full output of `bd rules audit` (`AuditResult`, `cmd/bd/rules.go:50-56`). */
typedef AuditResult = {
	final totalRules:Int;
	final tokenEstimate:Int;
	final contradictions:Null<Array<ContradictionReport>>;
	final mergeCandidates:Null<Array<MergeCandidate>>;
	final rules:Null<Array<RuleFile>>;
}

/** Extracted `Do` and `Don't` directive lists from one rule file. */
typedef ExtractedDirectives = {
	final doLines:Array<String>;
	final dontLines:Array<String>;
}

/** Ordered action-word entry preserving first-seen source line. */
private typedef ActionWordEntry = {
	final word:String;
	final line:String;
}

/** Stop words excluded from keyword extraction and contradiction action matching (`cmd/bd/rules.go:60-69`). */
final RULES_STOP_WORDS:Map<String, Bool> = [
	"the" => true,
	"a" => true,
	"is" => true,
	"to" => true,
	"for" => true,
	"and" => true,
	"or" => true,
	"in" => true,
	"of" => true,
	"it" => true,
	"that" => true,
	"this" => true,
	"with" => true,
	"be" => true,
	"not" => true,
	"do" => true,
	"don't" => true,
	"use" => true,
	"when" => true,
	"before" => true,
	"after" => true,
	"should" => true,
	"must" => true,
	"always" => true,
	"never" => true,
	"an" => true,
	"are" => true,
	"as" => true,
	"at" => true,
	"by" => true,
	"from" => true,
	"has" => true,
	"have" => true,
	"if" => true,
	"on" => true,
	"was" => true,
	"were" => true,
	"will" => true,
	"you" => true,
	"your" => true
];

/** Antonym map used for Do-vs-Do contradiction detection (`cmd/bd/rules.go:74-87`). */
final RULES_ANTONYM_PAIRS:Map<String, Array<String>> = [
	"block" => ["proceed", "parallel"],
	"proceed" => ["block"],
	"parallel" => ["block"],
	"verbose" => ["minimize", "concise"],
	"minimize" => ["verbose"],
	"concise" => ["verbose"],
	"spawn" => ["reuse"],
	"reuse" => ["spawn"],
	"wait" => ["skip"],
	"skip" => ["wait"],
	"log" => ["suppress"],
	"suppress" => ["log"]
];

/** Default rules directory path (`cmd/bd/rules.go:655, 659`). */
inline final DEFAULT_RULES_PATH:String = ".claude/rules/";

/** Default Jaccard similarity threshold (`cmd/bd/rules.go:656`). */
inline final DEFAULT_RULES_THRESHOLD:Float = 0.6;

/** Scope overlap threshold for contradiction detection (`cmd/bd/rules.go:615`). */
inline final CONTRADICTION_SCOPE_THRESHOLD:Float = 0.3;

/**
	Parses markdown content from one rule file into a `RuleFile`
	(`ParseRuleFile`, `cmd/bd/rules.go:100-137`).

	@param displayPath Path stored in `RuleFile.path` (e.g. `".claude/rules/foo.md"`).
	@param baseName Basename of the file (e.g. `"foo.md"`).
	@param content Full UTF-8 contents of the file.
	@return Parsed `RuleFile`.
**/
function parseRuleContent(displayPath:String, baseName:String, content:String):RuleFile {
	final name = StringTools.endsWith(baseName, ".md") ? baseName.substr(0, baseName.length - 3) : baseName;
	final byteLen = Bytes.ofString(content).length;
	final tokens = Std.int(byteLen / 4);
	final title = extractHeadingTitle(content, name);
	final directives = extractAllDirectives(content);
	final allDirectives = directives.doLines.concat(directives.dontLines);
	final keywords = allDirectives.length > 0 ? extractKeywords(allDirectives) : extractKeywords([content]);
	return {
		path: displayPath,
		name: name,
		title: title,
		doLines: directives.doLines,
		dontLines: directives.dontLines,
		body: content,
		keywords: keywords,
		tokens: tokens
	};
}

/**
	Extracts the first level-1 markdown heading (`^#\s+(.+)`) or falls back to
	`fallbackName` (`cmd/bd/rules.go:118-123`).
**/
function extractHeadingTitle(content:String, fallbackName:String):String {
	for (line in content.split("\n")) {
		if (line.length >= 2 && line.charAt(0) == "#") {
			var idx = 1;
			while (idx < line.length && isRegexWhitespace(line.charCodeAt(idx)))
				idx++;
			if (idx > 1 && idx < line.length) {
				final rest = goTrimSpace(line.substr(idx));
				if (rest != "")
					return rest;
			}
		}
	}
	return fallbackName;
}

/**
	Extracts `**Do:**` and `**Don't:**` blocks (both inline and multiline bullet
	or plain continuation lines), checking `Don't` before `Do` (`extractAllDirectives`,
	`cmd/bd/rules.go:141-195`).

	@param content Markdown text of one rule file.
	@return `{doLines, dontLines}` in source order.
**/
function extractAllDirectives(content:String):ExtractedDirectives {
	final doLines = new Array<String>();
	final dontLines = new Array<String>();
	final lines = content.split("\n");
	// 0 = none, 1 = do, 2 = dont
	var blockType = 0;

	for (line in lines) {
		final trimmed = goTrimSpace(line);

		final dontRest = matchDontDirective(line);
		if (dontRest != null) {
			blockType = 2;
			final text = goTrimSpace(dontRest);
			if (text != "")
				dontLines.push(text);
			continue;
		}

		final doRest = matchDoDirective(line);
		if (doRest != null) {
			blockType = 1;
			final text = goTrimSpace(doRest);
			if (text != "")
				doLines.push(text);
			continue;
		}

		if (blockType != 0) {
			if (StringTools.startsWith(trimmed, "-") || (StringTools.startsWith(trimmed, "*") && !StringTools.startsWith(trimmed, "**"))) {
				final text = trimLeftBulletChars(trimmed);
				if (text != "") {
					if (blockType == 1)
						doLines.push(text);
					else
						dontLines.push(text);
				}
			} else if (trimmed == "" || StringTools.startsWith(trimmed, "#") || StringTools.startsWith(trimmed, "**")) {
				blockType = 0;
			} else {
				if (blockType == 1)
					doLines.push(trimmed);
				else
					dontLines.push(trimmed);
			}
		}
	}
	return {doLines: doLines, dontLines: dontLines};
}

/** Matches Go `(?i)^\*\*Don'?t:?\*\*:?\s*(.*)` and returns capture group 1, or `null`. */
private function matchDontDirective(line:String):Null<String> {
	if (!StringTools.startsWith(line, "**"))
		return null;
	final lower = line.toLowerCase();
	var pos = 2;
	if (StringTools.startsWith(lower.substr(pos), "don't"))
		pos += 5;
	else if (StringTools.startsWith(lower.substr(pos), "dont"))
		pos += 4;
	else
		return null;
	if (pos < line.length && line.charAt(pos) == ":")
		pos++;
	if (pos + 2 > line.length || line.substr(pos, 2) != "**")
		return null;
	pos += 2;
	if (pos < line.length && line.charAt(pos) == ":")
		pos++;
	while (pos < line.length && isRegexWhitespace(line.charCodeAt(pos)))
		pos++;
	return line.substr(pos);
}

/** Matches Go `(?i)^\*\*Do:?\*\*:?\s*(.*)` and returns capture group 1, or `null`. */
private function matchDoDirective(line:String):Null<String> {
	if (!StringTools.startsWith(line, "**"))
		return null;
	final lower = line.toLowerCase();
	if (!StringTools.startsWith(lower.substr(2), "do"))
		return null;
	var pos = 4;
	if (pos < line.length && line.charAt(pos) == ":")
		pos++;
	if (pos + 2 > line.length || line.substr(pos, 2) != "**")
		return null;
	pos += 2;
	if (pos < line.length && line.charAt(pos) == ":")
		pos++;
	while (pos < line.length && isRegexWhitespace(line.charCodeAt(pos)))
		pos++;
	return line.substr(pos);
}

/** Strips leading `-`, `*`, and space characters (`strings.TrimLeft(s, "-* ")`). */
private function trimLeftBulletChars(s:String):String {
	var pos = 0;
	while (pos < s.length) {
		final ch = s.charAt(pos);
		if (ch == "-" || ch == "*" || ch == " ")
			pos++;
		else
			break;
	}
	return s.substr(pos);
}

private function isRegexWhitespace(code:Int):Bool {
	return code == " ".code || code == "\t".code || code == "\r".code || code == 12 || code == "\n".code;
}

/**
	Tokenizes `lines`, lowercases, strips stop words and `<2`-byte tokens,
	deduplicates, and sorts in UTF-8 byte order (`ExtractKeywords`,
	`cmd/bd/rules.go:198-221`).

	@param lines Input directive or body lines.
	@return Sorted unique keyword list.
**/
function extractKeywords(lines:Array<String>):Array<String> {
	final seen = new Map<String, Bool>();
	final keywords = new Array<String>();
	for (line in lines) {
		for (word in tokenizeWords(line)) {
			final lower = word.toLowerCase();
			if (Bytes.ofString(lower).length < 2)
				continue;
			if (RULES_STOP_WORDS.exists(lower))
				continue;
			if (!seen.exists(lower)) {
				seen.set(lower, true);
				keywords.push(lower);
			}
		}
	}
	keywords.sort(compareUtf8);
	return keywords;
}

/**
	Splits text on characters that are neither letters, digits, nor apostrophe
	(`tokenizeWords`, `cmd/bd/rules.go:224-228`).

	@param s Input string.
	@return Array of non-empty word tokens.
**/
function tokenizeWords(s:String):Array<String> {
	final words = new Array<String>();
	var start = -1;
	var idx = 0;
	while (idx < s.length) {
		final code = StringTools.fastCodeAt(s, idx);
		if (isWordChar(code)) {
			if (start < 0)
				start = idx;
		} else {
			if (start >= 0) {
				words.push(s.substr(start, idx - start));
				start = -1;
			}
		}
		idx++;
	}
	if (start >= 0)
		words.push(s.substr(start));
	return words;
}

private function isWordChar(code:Int):Bool {
	if ((code >= "a".code && code <= "z".code) || (code >= "A".code && code <= "Z".code))
		return true;
	if (code >= "0".code && code <= "9".code)
		return true;
	if (code == "'".code)
		return true;
	// Treat common Latin-1 / Unicode alphabetic ranges outside ASCII punctuation as word characters.
	if (code >= 0xC0
		&& code != 0xD7
		&& code != 0xF7
		&& !(code >= 0x2000 && code <= 0x206F)
		&& !(code >= 0x2500 && code <= 0x257F))
		return true;
	return false;
}

/**
	Computes Jaccard similarity `|A ∩ B| / |A ∪ B|` between two keyword sets
	(`JaccardSimilarity`, `cmd/bd/rules.go:231-263`).

	@param a First keyword list.
	@param b Second keyword list.
	@return Similarity in `[0.0, 1.0]` (`0.0` when both sets are empty).
**/
function jaccardSimilarity(a:Array<String>, b:Array<String>):Float {
	if (a.length == 0 && b.length == 0)
		return 0.0;
	final setA = new Map<String, Bool>();
	var countA = 0;
	for (w in a) {
		if (!setA.exists(w)) {
			setA.set(w, true);
			countA++;
		}
	}
	final setB = new Map<String, Bool>();
	var countB = 0;
	for (w in b) {
		if (!setB.exists(w)) {
			setB.set(w, true);
			countB++;
		}
	}
	var intersection = 0;
	for (w in setA.keys()) {
		if (setB.exists(w))
			intersection++;
	}
	var union = countA;
	for (w in setB.keys()) {
		if (!setA.exists(w))
			union++;
	}
	if (union == 0)
		return 0.0;
	return intersection / union;
}

/**
	Detects opposing directives across rule pairs whose keyword Jaccard similarity
	is `>= scopeThreshold` (`DetectContradictions`, `cmd/bd/rules.go:268-300`).

	Checks direct `Do(A)` vs `Don't(B)`, reverse `Do(B)` vs `Don't(A)` (swapping
	`ruleA`/`ruleB` labels to keep `(a, b)` order), and `RULES_ANTONYM_PAIRS`
	in `Do(A)` vs `Do(B)`.

	@param rules Parsed rule list.
	@param scopeThreshold Minimum Jaccard overlap (upstream default `0.3`).
	@return Detected contradiction reports.
**/
function detectContradictions(rules:Array<RuleFile>, scopeThreshold:Float):Array<ContradictionReport> {
	final reports = new Array<ContradictionReport>();
	for (i in 0...rules.length) {
		for (j in (i + 1)...rules.length) {
			final a = rules[i];
			final b = rules[j];
			final score = jaccardSimilarity(a.keywords, b.keywords);
			if (score < scopeThreshold)
				continue;

			final direct = findDirectContradiction(a, b, score);
			if (direct != null) {
				reports.push(direct);
				continue;
			}
			final reverse = findDirectContradiction(b, a, score);
			if (reverse != null) {
				reports.push({
					ruleA: a.name + ".md",
					ruleB: b.name + ".md",
					tension: reverse.tension,
					doLineA: reverse.doLineA,
					dontLineB: reverse.dontLineB,
					scopeScore: reverse.scopeScore
				});
				continue;
			}
			final antonym = findAntonymContradiction(a, b, score);
			if (antonym != null)
				reports.push(antonym);
		}
	}
	return reports;
}

private function findDirectContradiction(a:RuleFile, b:RuleFile, scopeScore:Float):Null<ContradictionReport> {
	final aDoEntries = extractActionWordsOrdered(a.doLines);
	final bDontMap = extractActionWordsMap(b.dontLines);
	for (entry in aDoEntries) {
		final dontLine = bDontMap.get(entry.word);
		if (dontLine != null) {
			final tension = truncateTension('${quoteGoString(summarizeLine(entry.line))} vs ${quoteGoString(summarizeLine(dontLine))}');
			return {
				ruleA: a.name + ".md",
				ruleB: b.name + ".md",
				tension: tension,
				doLineA: entry.line,
				dontLineB: dontLine,
				scopeScore: scopeScore
			};
		}
	}
	return null;
}

private function findAntonymContradiction(a:RuleFile, b:RuleFile, scopeScore:Float):Null<ContradictionReport> {
	final aDoEntries = extractActionWordsOrdered(a.doLines);
	final bDoMap = extractActionWordsMap(b.doLines);
	for (entry in aDoEntries) {
		final antonyms = RULES_ANTONYM_PAIRS.get(entry.word);
		if (antonyms == null)
			continue;
		for (ant in antonyms) {
			final lineB = bDoMap.get(ant);
			if (lineB != null) {
				final tension = truncateTension('${quoteGoString(summarizeLine(entry.line))} vs ${quoteGoString(summarizeLine(lineB))}');
				return {
					ruleA: a.name + ".md",
					ruleB: b.name + ".md",
					tension: tension,
					doLineA: entry.line,
					dontLineB: lineB,
					scopeScore: scopeScore
				};
			}
		}
	}
	return null;
}

private function extractActionWordsOrdered(lines:Array<String>):Array<ActionWordEntry> {
	final seen = new Map<String, Bool>();
	final result = new Array<ActionWordEntry>();
	for (line in lines) {
		for (w in tokenizeWords(line)) {
			final lower = w.toLowerCase();
			if (Bytes.ofString(lower).length >= 2 && !RULES_STOP_WORDS.exists(lower) && !seen.exists(lower)) {
				seen.set(lower, true);
				result.push({word: lower, line: line});
			}
		}
	}
	return result;
}

private function extractActionWordsMap(lines:Array<String>):Map<String, String> {
	final result = new Map<String, String>();
	for (entry in extractActionWordsOrdered(lines))
		result.set(entry.word, entry.line);
	return result;
}

/** Truncates a line to 40 bytes (`summarizeLine`, `cmd/bd/rules.go:372-377`). */
function summarizeLine(line:String):String {
	final bytes = Bytes.ofString(line);
	if (bytes.length > 40)
		return bytes.sub(0, 37).toString() + "...";
	return line;
}

/** Truncates a tension description to 60 bytes (`truncateTension`, `cmd/bd/rules.go:380-385`). */
function truncateTension(s:String):String {
	final bytes = Bytes.ofString(s);
	if (bytes.length > 60)
		return bytes.sub(0, 57).toString() + "...";
	return s;
}

/**
	Groups rules into merge candidates using union-find single-linkage clustering
	at `JaccardSimilarity >= threshold` (`FindMergeCandidates`, `cmd/bd/rules.go:388-487`).

	@param rules Parsed rule list.
	@param threshold Minimum pairwise Jaccard similarity to link two rules.
	@return Merge candidates sorted by average pairwise score descending.
**/
function findMergeCandidates(rules:Array<RuleFile>, threshold:Float):Array<MergeCandidate> {
	final n = rules.length;
	if (n < 2)
		return [];

	final edges = new Array<{i:Int, j:Int}>();
	for (i in 0...n) {
		for (j in (i + 1)...n) {
			if (jaccardSimilarity(rules[i].keywords, rules[j].keywords) >= threshold)
				edges.push({i: i, j: j});
		}
	}
	if (edges.length == 0)
		return [];

	final parent = [for (i in 0...n) i];
	function find(x:Int):Int {
		if (parent[x] != x)
			parent[x] = find(parent[x]);
		return parent[x];
	}
	for (edge in edges) {
		final px = find(edge.i);
		final py = find(edge.j);
		if (px != py)
			parent[px] = py;
	}

	final groupOrder = new Array<Int>();
	final groups = new Map<Int, Array<Int>>();
	for (i in 0...n) {
		final root = find(i);
		var members = groups.get(root);
		if (members == null) {
			members = [];
			groups.set(root, members);
			groupOrder.push(root);
		}
		members.push(i);
	}

	final candidates = new Array<MergeCandidate>();
	for (root in groupOrder) {
		final members = groups.get(root);
		if (members == null || members.length < 2)
			continue;
		var totalScore = 0.0;
		var pairCount = 0;
		for (mi in 0...members.length) {
			for (mj in (mi + 1)...members.length) {
				totalScore += jaccardSimilarity(rules[members[mi]].keywords, rules[members[mj]].keywords);
				pairCount++;
			}
		}
		final avgScore = pairCount > 0 ? totalScore / pairCount : 0.0;
		final ruleNames = [for (idx in members) rules[idx].name + ".md"];
		ruleNames.sort(compareUtf8);
		final label = findGroupLabel(rules, members);
		candidates.push({
			groupLabel: label,
			rules: ruleNames,
			score: roundTo2(avgScore)
		});
	}

	candidates.sort((left, right) -> {
		if (left.score > right.score)
			return -1;
		if (left.score < right.score)
			return 1;
		return compareUtf8(left.groupLabel, right.groupLabel);
	});
	return candidates;
}

/**
	Selects the most frequent keyword across `indices` (tie-breaking
	lexicographically smallest; default `"rules"`) (`findGroupLabel`,
	`cmd/bd/rules.go:490-507`).
**/
function findGroupLabel(rules:Array<RuleFile>, indices:Array<Int>):String {
	final freq = new Map<String, Int>();
	for (idx in indices) {
		for (kw in rules[idx].keywords) {
			final cur = freq.get(kw);
			freq.set(kw, cur == null ? 1 : cur + 1);
		}
	}
	var bestWord = "rules";
	var bestCount = 0;
	for (w in freq.keys()) {
		final c = freq.get(w);
		if (c > bestCount || (c == bestCount && compareUtf8(w, bestWord) < 0)) {
			bestWord = w;
			bestCount = c;
		}
	}
	return bestWord;
}

/** Rounds a non-negative float to 2 decimal places (`roundTo2`, `cmd/bd/rules.go:510-512`). */
function roundTo2(f:Float):Float {
	return Std.int(f * 100.0 + 0.5) / 100.0;
}

/**
	Merges a group of rules into one composite markdown document
	(`CompactRules`, `cmd/bd/rules.go:515-569`).

	@param rules Non-empty list of rules to merge.
	@param groupLabel Group label used for the `# <Title>` heading.
	@return Merged markdown text or an error when `rules` is empty.
**/
function compactRules(rules:Array<RuleFile>, groupLabel:String):StoreResult<String> {
	if (rules.length == 0)
		return Failure("no rules to compact");

	final seenDo = new Map<String, Bool>();
	final seenDont = new Map<String, Bool>();
	final doLines = new Array<String>();
	final dontLines = new Array<String>();

	for (r in rules) {
		for (line in r.doLines) {
			final trimmed = goTrimSpace(line);
			if (trimmed != "" && !seenDo.exists(trimmed)) {
				seenDo.set(trimmed, true);
				doLines.push(trimmed);
			}
		}
		for (line in r.dontLines) {
			final trimmed = goTrimSpace(line);
			if (trimmed != "" && !seenDont.exists(trimmed)) {
				seenDont.set(trimmed, true);
				dontLines.push(trimmed);
			}
		}
	}

	final sb = new StringBuf();
	sb.add("# ");
	sb.add(titleCase(groupLabel));
	sb.add("\n");
	if (doLines.length > 0) {
		sb.add("**Do:** ");
		sb.add(doLines.join(". "));
		sb.add("\n");
	}
	if (dontLines.length > 0) {
		sb.add("**Don't:** ");
		sb.add(dontLines.join(". "));
		sb.add("\n");
	}
	final sourceNames = [for (r in rules) r.name + ".md"];
	sb.add("\nSource rules: ");
	sb.add(sourceNames.join(", "));
	sb.add("\n");
	return Success(sb.toString());
}

/**
	Runs pure audit analysis over an already-read list of `RuleFile` records
	(`RunAudit`, `cmd/bd/rules.go:603-627`).

	@param rules Parsed rule files (in directory-sorted order).
	@param threshold Jaccard merge threshold.
	@return Populated `AuditResult`.
**/
function auditParsedRules(rules:Array<RuleFile>, threshold:Float):AuditResult {
	var totalTokens = 0;
	for (r in rules)
		totalTokens += r.tokens;

	if (rules.length < 2) {
		return {
			totalRules: rules.length,
			tokenEstimate: totalTokens,
			contradictions: [],
			mergeCandidates: [],
			rules: rules.length > 0 ? rules : null
		};
	}

	return {
		totalRules: rules.length,
		tokenEstimate: totalTokens,
		contradictions: detectContradictions(rules, CONTRADICTION_SCOPE_THRESHOLD),
		mergeCandidates: findMergeCandidates(rules, threshold),
		rules: rules
	};
}

/** Empty `AuditResult` returned when the rules directory does not exist (`cmd/bd/rules.go:575-577`). */
function emptyMissingDirAuditResult():AuditResult {
	return {
		totalRules: 0,
		tokenEstimate: 0,
		contradictions: null,
		mergeCandidates: null,
		rules: null
	};
}

/** Capitalizes the first byte of each whitespace-separated word (`titleCase`, `cmd/bd/rules.go:898-906`). */
function titleCase(s:String):String {
	final words = splitFields(s);
	for (i in 0...words.length) {
		final w = words[i];
		if (w.length > 0)
			words[i] = w.substr(0, 1).toUpperCase() + w.substr(1);
	}
	return words.join(" ");
}

private function splitFields(s:String):Array<String> {
	final words = new Array<String>();
	var start = -1;
	for (i in 0...s.length) {
		final code = StringTools.fastCodeAt(s, i);
		if (isRegexWhitespace(code)) {
			if (start >= 0) {
				words.push(s.substr(start, i - start));
				start = -1;
			}
		} else if (start < 0) {
			start = i;
		}
	}
	if (start >= 0)
		words.push(s.substr(start));
	return words;
}

/**
	Pure Go-style `%q` double-quoted string escaping for ASCII and UTF-8 text.
**/
function quoteGoString(s:String):String {
	final sb = new StringBuf();
	sb.add("\"");
	for (i in 0...s.length) {
		final ch = s.charAt(i);
		final code = StringTools.fastCodeAt(s, i);
		switch ch {
			case "\\":
				sb.add("\\\\");
			case "\"":
				sb.add("\\\"");
			case "\n":
				sb.add("\\n");
			case "\r":
				sb.add("\\r");
			case "\t":
				sb.add("\\t");
			case _ if (code < 0x20 || code == 0x7f):
				sb.add("\\x" + StringTools.hex(code, 2).toLowerCase());
			case _:
				sb.add(ch);
		}
	}
	sb.add("\"");
	return sb.toString();
}

/** Formats a float with exactly two decimal digits (`fmt.Sprintf("%.2f", f)`). */
function formatFloat2(value:Float):String {
	final negative = value < 0;
	final absVal = negative ? -value : value;
	final scaled = Math.round(absVal * 100.0);
	final whole = Std.int(scaled / 100);
	final frac = scaled % 100;
	final fracStr = frac < 10 ? '0${frac}' : '${frac}';
	return (negative ? "-" : "") + '${whole}.${fracStr}';
}

/** Formats a finite float cleanly for JSON (matching Go `encoding/json` for integers and decimals). */
function formatJsonFloat(value:Float):String {
	if (value == 0.0)
		return "0";
	final roundedInt = Math.round(value);
	if (Math.abs(value - roundedInt) < 1e-12 && Math.abs(value) < 1e15)
		return Std.string(roundedInt);
	return Std.string(value);
}
