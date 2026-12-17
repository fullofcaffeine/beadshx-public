package beadshx.cli;

import beadshx.cli.PartialIdPrefix.PartialIdPrefixes;
import beadshx.cli.PartialIdPrefix.candidateHash;
import beadshx.cli.PartialIdPrefix.normalizePartialId;
import beadshx.cli.PartialIdPrefix.partialIdHash;
import beadshx.diagnostic.Diagnostic;
import beadshx.diagnostic.Diagnostic.DiagnosticCause;
import beadshx.diagnostic.Diagnostic.causeText;
import beadshx.diagnostic.Diagnostic.handleErrorRespectJson;
import beadshx.diagnostic.DiagnosticCode;
import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.identifierFailureCause;
import beadshx.domain.PartialIssueId.partialIdSearchPart;
import beadshx.relation.DependencyRead.compareUtf8;
import beadshx.store.IssueLookup;
import beadshx.store.IssueSummary;
import beadshx.store.StoreResult;

/**
	Narrow store lookup seam used by `IssueIdResolver`.

	Why: keeping the resolver parameterized by these four read operations lets
	both read commands (`show`, `list`, `label list`, `history`, `graph`) and
	all M09 mutation commands (`label add`, future `update`, `close`, `claim`,
	`human respond`) execute the exact same resolution logic, and lets contract
	tests verify every ID shape without opening a database.
**/
typedef IssueIdLookupPort = {
	final findExact:(id:String) -> StoreResult<IssueLookup>;
	final prefixes:() -> PartialIdPrefixes;
	final searchIssueIds:(query:String) -> StoreResult<Array<String>>;
	final wispIssueIds:(query:String) -> StoreResult<Array<String>>;
}

/** Exact outcome of resolving one issue ID input (simple, hierarchical, partial, or wisp). */
enum IssueIdResolution {
	/** Found directly by exact or prefix-normalized summary lookup. */
	ResolvedExact(summary:IssueSummary);

	/** Found uniquely via abbreviated ID search or wisp fallback. */
	ResolvedPartial(id:String);

	/** No issue matched `input`. */
	ResolutionMissing(input:String);

	/** Multiple issues matched `input`; `matches` is sorted in deterministic byte order. */
	ResolutionAmbiguous(input:String, matches:Array<String>);

	/** Underlying issue-ID search failed with a storage error. */
	ResolutionStorageError(message:String);
}

/** Result of resolving every target ID before a mutation runs. */
enum BatchMutationResolution {
	/** Every input resolved uniquely to its canonical full ID, in input order. */
	BatchResolved(ids:Array<String>);

	/** Resolution stopped at `input` before any write ran. */
	BatchFailed(input:String, resolution:IssueIdResolution);
}

/**
	Single shared issue-ID resolver for both reads and mutations (BHX-M09-03).

	Why: mutation commands MUST NOT target a different issue than `show`/`list`
	resolution — including hierarchical dotted IDs (`bd-4vzs.71.1`, the
	`human respond` regression case), parent/child prefix overlap (`bd-4vzs.71`
	vs `bd-4vzs.71.1`), multi-hyphen prefixes, wisps, and ambiguous partial IDs.

	What: exact port of upstream `utils.ResolvePartialID` and
	`utils.ResolvePartialIDs` (`internal/utils/id_parser.go:52-268`), using
	`PartialIdPrefix` and `beadshx.domain.PartialIssueId.partialIdSearchPart`.
**/
final class IssueIdResolver {
	/**
		Resolves one input to an exact issue ID using upstream's exact order:
		1. Exact lookup on `input` (failures treated as miss, matching upstream GH#942).
		2. Prefix-normalized lookup (`normalizePartialId`), if distinct from `input`.
		3. Abbreviated ID search on `partialIdSearchPart(hashPart)`:
		   exact full ID match -> exact hash match (excluding hierarchical children)
		   -> leading-prefix hash matches (rejecting interior substrings, GH#4234).
		4. Wisp fallback when durable matches are empty (stripping `wisp-` infix).
		5. Deterministic byte sort; 0 -> missing, 1 -> resolved, >1 -> ambiguous.
	**/
	public static function resolveOne(lookup:IssueIdLookupPort, input:String):IssueIdResolution {
		switch lookup.findExact(input) {
			case Success(IssueFound(summary)):
				return ResolvedExact(summary);
			case Success(IssueMissing) | Failure(_):
		}

		final prefixes = lookup.prefixes();
		final normalized = normalizePartialId(input, prefixes);
		if (normalized != input) {
			switch lookup.findExact(normalized) {
				case Success(IssueFound(summary)):
					return ResolvedExact(summary);
				case Success(IssueMissing) | Failure(_):
			}
		}

		final hashPart = partialIdHash(normalized, prefixes);
		final searchPart = partialIdSearchPart(hashPart);
		if (searchPart == null)
			return ResolutionMissing(input);

		final ids = switch lookup.searchIssueIds(searchPart) {
			case Failure(message):
				return ResolutionStorageError('failed to search issues: ${message}');
			case Success(value):
				value;
		};

		final matches = new Array<String>();
		var exactMatch = "";
		for (candidate in ids) {
			if (candidate == input) {
				exactMatch = candidate;
				break;
			}
			final hash = candidateHash(candidate, prefixes.known);
			if (hash == hashPart)
				exactMatch = candidate;
			else if (StringTools.startsWith(hash, hashPart))
				matches.push(candidate);
		}
		if (exactMatch != "")
			return ResolvedPartial(exactMatch);

		if (matches.length == 0) {
			switch lookup.wispIssueIds(searchPart) {
				case Failure(_):
				case Success(wispIds):
					for (candidate in wispIds) {
						if (candidate == input)
							return ResolvedPartial(candidate);
						final wispHash = candidateHash(candidate, prefixes.known);
						final bareHash = StringTools.startsWith(wispHash, "wisp-") ? wispHash.substr("wisp-".length) : wispHash;
						if (wispHash == hashPart || bareHash == hashPart)
							exactMatch = candidate;
						else if (StringTools.startsWith(bareHash, hashPart))
							matches.push(candidate);
					}
					if (exactMatch != "")
						return ResolvedPartial(exactMatch);
			}
		}

		if (matches.length == 0)
			return ResolutionMissing(input);

		matches.sort(compareUtf8);
		if (matches.length > 1)
			return ResolutionAmbiguous(input, matches);
		return ResolvedPartial(matches[0]);
	}

	/**
		Resolves every target ID in `inputs` before a mutation starts, failing
		hard on the first missing, ambiguous, or unreadable ID so no partial
		batch begins with an unresolved target.
	**/
	public static function resolveAllForMutation(lookup:IssueIdLookupPort, inputs:Array<String>):BatchMutationResolution {
		final resolved = new Array<String>();
		for (input in inputs) {
			switch resolveOne(lookup, input) {
				case ResolvedExact(summary):
					resolved.push(summary.id);
				case ResolvedPartial(id):
					resolved.push(id);
				case failure:
					return BatchFailed(input, failure);
			}
		}
		return BatchResolved(resolved);
	}

	/** Returns the resolved canonical ID, or null when `resolution` did not resolve. */
	public static function resolvedId(resolution:IssueIdResolution):Null<String> {
		return switch resolution {
			case ResolvedExact(summary): summary.id;
			case ResolvedPartial(id): id;
			case ResolutionMissing(_) | ResolutionAmbiguous(_, _) | ResolutionStorageError(_): null;
		};
	}

	/** Upstream error cause text for a non-resolved `IssueIdResolution`. */
	public static function failureCause(resolution:IssueIdResolution, quote:String->String):DiagnosticCause {
		return switch resolution {
			case ResolutionMissing(input):
				identifierFailureCause(IssueNotFound(input), quote);
			case ResolutionAmbiguous(input, matches):
				identifierFailureCause(IssueIdAmbiguous(input, matches), quote);
			case ResolutionStorageError(message):
				CauseMessage(message);
			case ResolvedExact(_) | ResolvedPartial(_):
				CauseMessage("");
		};
	}

	/** Typed `DiagnosticCode` matching `show` / `label list` classification. */
	public static function failureCode(resolution:IssueIdResolution):DiagnosticCode {
		return switch resolution {
			case ResolutionMissing(_): NotFoundIssue;
			case ResolutionAmbiguous(_, _): AmbiguityIssueId;
			case ResolutionStorageError(_): StorageReadFailed;
			case ResolvedExact(_) | ResolvedPartial(_): StorageReadFailed;
		};
	}

	/** Builds a `Diagnostic` preserving exact ambiguity vs not-found vs storage classification. */
	public static function mutationDiagnostic(context:String, resolution:IssueIdResolution, quote:String->String, hint:String = ""):Diagnostic {
		final detail = causeText(failureCause(resolution, quote));
		return handleErrorRespectJson(failureCode(resolution), CauseMessage('${context}: ${detail}${hint}'));
	}
}
