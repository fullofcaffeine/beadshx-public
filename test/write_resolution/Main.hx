import beadshx.cli.IssueIdResolver;
import beadshx.cli.IssueIdResolver.BatchMutationResolution;
import beadshx.cli.IssueIdResolver.IssueIdLookupPort;
import beadshx.cli.IssueIdResolver.IssueIdResolution;
import beadshx.cli.PartialIdPrefix.partialIdPrefixes;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.store.IssueLookup;
import beadshx.store.IssueStatus;
import beadshx.store.IssueSummary;
import beadshx.store.IssueType;
import beadshx.store.StoreResult;

/**
	Contract suite for `IssueIdResolver` (BHX-M09-03).

	Proves that read resolution (`resolveOne`, used by `show`/`list`/`label list`)
	and mutation resolution (`resolveAllForMutation`, used by `label add` and all
	M09 mutations) agree identically across simple, hierarchical (including the
	`cafetera-o0sg` `human respond` dotted-ID regression case), partial, ambiguous,
	missing, cross-prefix, multi-hyphen, and wisp IDs.
**/
class Main {
	static final failures = new Array<String>();

	static function main():Void {
		record("simpleAndBareIds", checkSimpleAndBareIds);
		record("hierarchicalAndHumanRespondRegression", checkHierarchicalAndHumanRespondRegression);
		record("partialAndInteriorSubstringRejection", checkPartialAndInteriorSubstringRejection);
		record("ambiguousIdsAndDiagnosticCodes", checkAmbiguousIdsAndDiagnosticCodes);
		record("missingAndInvalidIds", checkMissingAndInvalidIds);
		record("multiHyphenAndCrossPrefixIds", checkMultiHyphenAndCrossPrefixIds);
		record("wispResolution", checkWispResolution);
		record("batchMutationAtomicityAndStorageErrors", checkBatchMutationAtomicityAndStorageErrors);

		if (failures.length > 0) {
			for (failure in failures)
				Sys.stderr().writeString('FAIL: $failure\n');
			Sys.stderr().writeString('Write-resolution Haxe contracts: ${failures.length} failed\n');
			Sys.exit(1);
		}
		Sys.println("Write-resolution Haxe contracts: PASS");
	}

	static function record(name:String, fn:() -> Void):Void {
		try {
			fn();
		} catch (error:haxe.Exception) {
			failures.push('$name: ${error.message}');
		}
	}

	static function summaryFor(id:String):IssueSummary {
		return {
			id: id,
			title: 'Title for $id',
			status: IssueStatus.Open,
			priority: 2,
			issueType: IssueType.OtherType("task")
		};
	}

	static function makePort(issuePrefix:String, allowedPrefixes:String, durableIds:Array<String>, wispIds:Array<String>,
			?searchFailure:String):IssueIdLookupPort {
		final durableSet = new Map<String, Bool>();
		for (id in durableIds)
			durableSet.set(id, true);
		final wispSet = new Map<String, Bool>();
		for (id in wispIds)
			wispSet.set(id, true);
		final prefixes = partialIdPrefixes(issuePrefix, allowedPrefixes);
		return {
			findExact: target -> {
				if (durableSet.exists(target) || wispSet.exists(target))
					Success(IssueFound(summaryFor(target)));
				else
					Success(IssueMissing);
			},
			prefixes: () -> prefixes,
			searchIssueIds: query -> {
				if (searchFailure != null)
					return Failure(searchFailure);
				return Success([for (id in durableIds) if (id.indexOf(query) >= 0) id]);
			},
			wispIssueIds: query -> Success([for (id in wispIds) if (id.indexOf(query) >= 0) id])
		};
	}

	/** Asserts that read resolution (`resolveOne`) and mutation resolution (`resolveAllForMutation`) yield the EXACT same target ID. */
	static function assertResolvesSame(port:IssueIdLookupPort, input:String, expectedId:String):Void {
		final readRes = IssueIdResolver.resolveOne(port, input);
		final readId = IssueIdResolver.resolvedId(readRes);
		if (readId != expectedId)
			throw 'read resolveOne("$input") = $readId (from $readRes), want $expectedId';

		switch IssueIdResolver.resolveAllForMutation(port, [input]) {
			case BatchResolved([mutId]) if (mutId == expectedId):
			case other:
				throw 'mutation resolveAllForMutation(["$input"]) = $other, want BatchResolved(["$expectedId"])';
		}
	}

	static function checkSimpleAndBareIds():Void {
		final port = makePort("bd", "", ["bd-a3f8e9", "bd-123"], []);
		assertResolvesSame(port, "bd-a3f8e9", "bd-a3f8e9");
		assertResolvesSame(port, "a3f8e9", "bd-a3f8e9");
		assertResolvesSame(port, "123", "bd-123");
	}

	static function checkHierarchicalAndHumanRespondRegression():Void {
		// Exact cafetera-o0sg regression: grandparent, parent, dotted grandchild, and sibling.
		final port = makePort("cafetera", "", [
			"cafetera-4vzs",
			"cafetera-4vzs.71",
			"cafetera-4vzs.71.1",
			"cafetera-4vzs.72",
			"cafetera-o0sg"
		], []);
		// Full dotted hierarchical IDs must resolve cleanly without colliding with parent or children.
		assertResolvesSame(port, "cafetera-4vzs", "cafetera-4vzs");
		assertResolvesSame(port, "cafetera-4vzs.71", "cafetera-4vzs.71");
		assertResolvesSame(port, "cafetera-4vzs.71.1", "cafetera-4vzs.71.1");
		assertResolvesSame(port, "cafetera-4vzs.72", "cafetera-4vzs.72");
		// Unprefixed dotted IDs resolve identically for show and mutations.
		assertResolvesSame(port, "4vzs", "cafetera-4vzs");
		assertResolvesSame(port, "4vzs.71", "cafetera-4vzs.71");
		assertResolvesSame(port, "4vzs.71.1", "cafetera-4vzs.71.1");
		assertResolvesSame(port, "4vzs.71.", "cafetera-4vzs.71.1");
		assertResolvesSame(port, "o0sg", "cafetera-o0sg");

		// Ambiguous hierarchical prefix ("4vzs.7" matches .71, .71.1, .72) MUST fail ambiguously on both read & mutation.
		switch IssueIdResolver.resolveOne(port, "4vzs.7") {
			case ResolutionAmbiguous("4vzs.7", matches):
				final joined = matches.join(",");
				final expected = "cafetera-4vzs.71,cafetera-4vzs.71.1,cafetera-4vzs.72";
				if (joined != expected)
					throw 'expected sorted hierarchical ambiguity "$expected", got "$joined"';
			case other:
				throw 'expected ResolutionAmbiguous for "4vzs.7", got $other';
		}
		switch IssueIdResolver.resolveAllForMutation(port, ["4vzs.7"]) {
			case BatchFailed("4vzs.7", res) if (IssueIdResolver.failureCode(res) == DiagnosticCode.AmbiguityIssueId):
			case other:
				throw 'expected mutation AmbiguityIssueId for "4vzs.7", got $other';
		}
	}

	static function checkPartialAndInteriorSubstringRejection():Void {
		final port = makePort("bd", "", ["bd-a3f8e9", "bd-j0kt8"], []);
		assertResolvesSame(port, "a3f8", "bd-a3f8e9");
		// Interior substring ("kt8" inside "j0kt8") must NOT match (upstream GH#4234).
		switch IssueIdResolver.resolveOne(port, "kt8") {
			case ResolutionMissing("kt8"):
			case other:
				throw 'expected ResolutionMissing for interior substring "kt8", got $other';
		}
		switch IssueIdResolver.resolveAllForMutation(port, ["kt8"]) {
			case BatchFailed("kt8", ResolutionMissing("kt8")):
			case other:
				throw 'expected mutation missing for interior substring "kt8", got $other';
		}
	}

	static function quoteText(value:String):String {
		return haxe.Json.stringify(value);
	}

	static function checkAmbiguousIdsAndDiagnosticCodes():Void {
		// Unsorted input order from store must still yield deterministically byte-sorted matches.
		final port = makePort("test", "", ["test-amb2", "test-amb1", "test-amb10"], []);
		final res = IssueIdResolver.resolveOne(port, "amb");
		switch res {
			case ResolutionAmbiguous("amb", matches):
				if (matches.join(",") != "test-amb1,test-amb10,test-amb2")
					throw 'expected byte-sorted matches, got ${matches.join(",")}';
			case other:
				throw 'expected ResolutionAmbiguous, got $other';
		}
		if (IssueIdResolver.failureCode(res) != DiagnosticCode.AmbiguityIssueId)
			throw 'expected AmbiguityIssueId, got ${IssueIdResolver.failureCode(res)}';
		final diag = IssueIdResolver.mutationDiagnostic('resolving issue ID "amb"', res, quoteText);
		if (diag.code != DiagnosticCode.AmbiguityIssueId)
			throw 'mutationDiagnostic must preserve AmbiguityIssueId, got ${diag.code}';
	}

	static function checkMissingAndInvalidIds():Void {
		final port = makePort("bd", "", ["bd-a3f8e9"], []);
		for (bad in ["bd-nope", "", "bd-", "has space", "bad/slash"]) {
			final res = IssueIdResolver.resolveOne(port, bad);
			switch res {
				case ResolutionMissing(got) if (got == bad):
				case other:
					throw 'expected ResolutionMissing("$bad"), got $other';
			}
			if (IssueIdResolver.failureCode(res) != DiagnosticCode.NotFoundIssue)
				throw 'expected NotFoundIssue for "$bad", got ${IssueIdResolver.failureCode(res)}';
		}
	}

	static function checkMultiHyphenAndCrossPrefixIds():Void {
		final port = makePort("hq", "hacker-news,me-py-toolkit", ["hacker-news-ko4", "me-py-toolkit-abcd", "me-py-toolkit-abcd.1", "other-q4x9"], []);
		assertResolvesSame(port, "hacker-news-ko4", "hacker-news-ko4");
		assertResolvesSame(port, "ko4", "hacker-news-ko4");
		assertResolvesSame(port, "me-py-toolkit-abcd.1", "me-py-toolkit-abcd.1");
		assertResolvesSame(port, "abcd.1", "me-py-toolkit-abcd.1");
		assertResolvesSame(port, "other-q4x9", "other-q4x9");
	}

	static function checkWispResolution():Void {
		final port = makePort("test", "", ["test-a1b2"], ["test-wisp-q7za", "test-wisp-q7za.1"]);
		assertResolvesSame(port, "test-wisp-q7za", "test-wisp-q7za");
		assertResolvesSame(port, "test-wisp-q7za.1", "test-wisp-q7za.1");
		assertResolvesSame(port, "q7za", "test-wisp-q7za");
		assertResolvesSame(port, "q7za.1", "test-wisp-q7za.1");
		assertResolvesSame(port, "wisp-q7za", "test-wisp-q7za");
		// Partial "q7z" matches both wisp parent and wisp child -> ambiguous!
		switch IssueIdResolver.resolveOne(port, "q7z") {
			case ResolutionAmbiguous("q7z", matches) if (matches.join(",") == "test-wisp-q7za,test-wisp-q7za.1"):
			case other:
				throw 'expected ambiguous wisp partial "q7z", got $other';
		}
	}

	static function checkBatchMutationAtomicityAndStorageErrors():Void {
		final port = makePort("test", "", ["test-ok1", "test-amb1", "test-amb2"], []);
		switch IssueIdResolver.resolveAllForMutation(port, ["ok1", "amb"]) {
			case BatchFailed("amb", ResolutionAmbiguous("amb", _)):
			case other:
				throw 'expected batch to stop on ambiguous second ID, got $other';
		}

		final failingPort = makePort("test", "", [], [], "disk read failed");
		switch IssueIdResolver.resolveAllForMutation(failingPort, ["abc"]) {
			case BatchFailed("abc", ResolutionStorageError(msg)) if (msg == "failed to search issues: disk read failed"):
				final diag = IssueIdResolver.mutationDiagnostic('resolving issue ID "abc"', ResolutionStorageError(msg), quoteText);
				if (diag.code != DiagnosticCode.StorageReadFailed)
					throw 'expected StorageReadFailed, got ${diag.code}';
			case other:
				throw 'expected ResolutionStorageError, got $other';
		}
	}
}
