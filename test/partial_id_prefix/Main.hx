import beadshx.cli.PartialIdPrefix.candidateHash;
import beadshx.cli.PartialIdPrefix.extractIssuePrefix;
import beadshx.cli.PartialIdPrefix.extractIssuePrefixKnown;
import beadshx.cli.PartialIdPrefix.looksLikePrefixedId;
import beadshx.cli.PartialIdPrefix.normalizePartialId;
import beadshx.cli.PartialIdPrefix.partialIdHash;
import beadshx.cli.PartialIdPrefix.partialIdPrefixes;

/**
	Pins the prefix rules of upstream ResolvePartialID with the cases of
	upstream's own tables (internal/utils/id_parser_test.go,
	id_parser_prefix_test.go and issue_446_test.go). Parity covers the lookups
	against a real database.
**/
class Main {
	static function main():Void {
		extractContracts();
		knownContracts();
		prefixedContracts();
		lookupContracts();
		Sys.println("partial-ID prefix Haxe contracts: PASS");
	}

	static function extractContracts():Void {
		for (pair in [
			["bd-a3f8e9", "bd"],
			["ticket-123", "ticket"],
			["bd-a3f8e9.1.2", "bd"],
			["invalid", ""],
			["", ""],
			["bd-", "bd"],
			["alpha-beta-1", "alpha-beta"],
			["vc-baseline-test", "vc"],
			["beads-vscode-1", "beads-vscode"],
			["web-app-123", "web-app"],
			["my-cool-app-a3f8e9", "my-cool-app"],
			["super-long-project-name-1a2b", "super-long-project-name"],
			["my-app-1a2b3", "my-app"],
			["web-app-a1b2c3", "web-app"],
			["my-app-A3F8E9", "my-app"],
			["proj-AbCd12", "proj"],
			["document-intelligence-0sa", "document-intelligence"],
			["my-cool-app-1x7", "my-cool-app"],
			["test-proj-abc", "test-proj"],
			["hacker-news-ko4", "hacker-news"],
			["hacker-news-42", "hacker-news"],
			["me-py-toolkit-a1b", "me-py-toolkit"],
			["me-py-toolkit-1a2b", "me-py-toolkit"],
			["me-py-toolkit-7", "me-py-toolkit"],
			["my-cool-web-app-bat", "my-cool-web-app"],
			["xa-adt-bat", "xa-adt"],
			["xa-adt-0lj", "xa-adt"],
			["vc-some-feature", "vc"],
			["hacker-news-", "hacker-news"],
			["a-b-c-d-1", "a-b-c-d"],
			["one-two-three-four-a9z", "one-two-three-four"],
			// A word suffix (four or more letters, no digit) falls back to the first hyphen; so does a long or odd one.
			["me-py-toolkit-wxyzq", "me"],
			["x-y-abcdefghi1", "x"],
			["x-y-a_b", "x"],
			["-lead-1", "-lead"],
			["-lead-word", ""]
		])
			equal(extractIssuePrefix(pair[0]), pair[1]);
	}

	static function knownContracts():Void {
		equal(extractIssuePrefixKnown("me-py-toolkit-abcd", ["me-py-toolkit"]), "me-py-toolkit");
		equal(extractIssuePrefixKnown("hq-cv-test", ["hq", "hq-cv"]), "hq-cv");
		equal(extractIssuePrefixKnown("hq-cv-test", ["hq-cv", "hq"]), "hq-cv");
		equal(extractIssuePrefixKnown("vc-baseline-test", ["bd"]), "vc");
		equal(extractIssuePrefixKnown("hacker-news-ko4", ["hacker-news-"]), "hacker-news");
		equal(extractIssuePrefixKnown("hacker-news-ko4", [" hacker-news "]), "hacker-news");
		equal(extractIssuePrefixKnown("bd-a3f8e9", []), "bd");
		equal(extractIssuePrefixKnown("bd-a3f8e9", ["bd"]), "bd");
		equal(extractIssuePrefixKnown("hacker-news-ko4", ["bd", "gt", "hacker-news"]), "hacker-news");
		equal(candidateHash("me-py-toolkit-wxyzq", ["test"]), "py-toolkit-wxyzq");
		equal(candidateHash("me-py-toolkit-wxyzq", ["test", "me-py-toolkit", "me"]), "wxyzq");
		equal(candidateHash("other-q4x9z", ["test"]), "q4x9z");
		equal(candidateHash("invalid", ["test"]), "invalid");
		equal(candidateHash("test-wisp-q7za", ["test"]), "wisp-q7za");
	}

	static function prefixedContracts():Void {
		for (id in ["aap-4ar", "bd-abc123", "hq-xyz", "cr-99", "myproj-task1", "a-b", "abc12345-x"])
			equal(looksLikePrefixedId(id), true);
		for (id in ["abc", "", "-abc", "ABC-123", "abcdefghi-x", "abc-", "abc--def"])
			equal(looksLikePrefixedId(id), false);
	}

	static function lookupContracts():Void {
		final bd = partialIdPrefixes("", "");
		equal(bd.withHyphen, "bd-");
		equal(bd.known.join(","), "bd");
		final allowed = partialIdPrefixes("test-", " me-py-toolkit- ,,me");
		equal(allowed.withHyphen, "test-");
		equal(allowed.known.join(","), "test,me-py-toolkit,me");
		equal(normalizePartialId("abcd1", bd), "bd-abcd1");
		equal(normalizePartialId("bd-abcd1", bd), "bd-abcd1");
		equal(normalizePartialId("bdabcd1", bd), "bd-bdabcd1");
		equal(normalizePartialId("other-q4x9", bd), "other-q4x9");
		equal(normalizePartialId("ABC-123", bd), "bd-ABC-123");
		equal(normalizePartialId("me-py-toolkit-wx", allowed), "me-py-toolkit-wx");
		equal(normalizePartialId("Me-x", partialIdPrefixes("test", "Me")), "Me-x");
		equal(partialIdHash("bd-abcd1", bd), "abcd1");
		equal(partialIdHash("other-q4x9", bd), "other-q4x9");
	}

	static function equal<T>(actual:T, expected:T, ?pos:haxe.PosInfos):Void {
		if (actual != expected)
			throw '${pos.fileName}:${pos.lineNumber}: expected ${expected}, got ${actual}';
	}
}
