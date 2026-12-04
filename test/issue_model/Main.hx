import beadshx.cli.CatalogViews.renderStatusesJson;
import beadshx.cli.CatalogViews.renderTypeSectionsText;
import beadshx.diagnostic.Diagnostic.causeText;
import beadshx.diagnostic.DiagnosticCode.diagnosticCodeId;
import beadshx.domain.BondReference;
import beadshx.domain.BondReference.BondType;
import beadshx.domain.CustomStatus;
import beadshx.domain.CustomStatus.customStatusNames;
import beadshx.domain.CustomStatus.customStatusOfStored;
import beadshx.domain.CustomStatus.customStatusesByCategory;
import beadshx.domain.CustomStatus.parseCustomStatusConfig;
import beadshx.domain.EstimatedMinutes;
import beadshx.domain.GateTimeout;
import beadshx.domain.Issue;
import beadshx.domain.Issue.IssueCoreFields;
import beadshx.domain.Issue.checkImportedIssue;
import beadshx.domain.Issue.checkIssue;
import beadshx.domain.IssueActor;
import beadshx.domain.IssueActor.actorMatches;
import beadshx.domain.IssueActor.canonicalActor;
import beadshx.domain.IssueActor.checkFieldLength;
import beadshx.domain.IssueFailure;
import beadshx.domain.IssueFailure.IssueParse;
import beadshx.domain.IssueFailure.issueFailureCause;
import beadshx.domain.IssueFailure.issueFailureCode;
import beadshx.domain.IssueId;
import beadshx.domain.IssueLifecycle.IssueGuardView;
import beadshx.domain.IssueLifecycle.checkAssigneeMatches;
import beadshx.domain.IssueLifecycle.checkAssigneeNotStolen;
import beadshx.domain.IssueLifecycle.checkCloseReason;
import beadshx.domain.IssueLifecycle.checkEpicHasNoOpenChildren;
import beadshx.domain.IssueLifecycle.checkHasStatus;
import beadshx.domain.IssueLifecycle.checkHasType;
import beadshx.domain.IssueLifecycle.checkNotClosed;
import beadshx.domain.IssueLifecycle.checkNotHooked;
import beadshx.domain.IssueLifecycle.checkNotPinned;
import beadshx.domain.IssueLifecycle.checkNotTemplate;
import beadshx.domain.IssueLifecycle.isFailureClose;
import beadshx.domain.IssueMetadata;
import beadshx.domain.IssueMetadata.MetadataKey;
import beadshx.domain.IssueMetadata.GoJsonScan;
import beadshx.domain.IssueMetadata.scanGoJson;
import beadshx.domain.IssuePersistence;
import beadshx.domain.IssuePersistence.PersistenceMode;
import beadshx.domain.IssuePersistence.checkPersistence;
import beadshx.domain.IssuePersistence.effectiveStorageClass;
import beadshx.domain.IssuePersistence.normalizePersistenceMode;
import beadshx.domain.IssuePriority;
import beadshx.domain.IssueStatus;
import beadshx.domain.IssueStatus.builtInStatusCategory;
import beadshx.domain.IssueTemplate.checkTemplate;
import beadshx.domain.IssueTemplate.lintIssue;
import beadshx.domain.IssueTime;
import beadshx.domain.IssueTitle;
import beadshx.domain.IssueType;
import beadshx.domain.IssueType.normalizeIssueTypeAlias;
import beadshx.domain.MoleculeType;
import beadshx.domain.StatusCategory;
import beadshx.domain.StorageClass;
import beadshx.domain.WispType;
import beadshx.domain.WorkType;
import beadshx.store.CustomConfig.parseCustomStatusConfig as storeParseCustomStatusConfig;
import beadshx.store.CustomConfig.parseStatusFallback;
import beadshx.store.JsonInteger;
import beadshx.store.StoredMetadata;
import haxe.Int64;

/**
	Pins the core issue domain model of BHX-M07-02.

	Why: BeadsHX read every issue field as a plain String, Int or JSON text,
	so nothing said which values upstream accepts, and a refused value had no
	typed reason. What: each field type keeps the exact value, accepts what
	upstream v1.2.1 accepts and refuses only what it refuses, with a typed
	failure, its diagnostic code and upstream's words. The issue checks run
	upstream's rules in upstream's order, so the first refusal is the same.
	How: the cases come from upstream's Go tests where they exist (named at
	each group: internal/types/types_test.go, storage_class_test.go and
	internal/validation/*_test.go). The agreement checks at the end compare the
	model with the BeadsHX helpers that read the same values ad hoc today.
**/
class Main {
	static function main():Void {
		statusContracts();
		customStatusContracts();
		typeContracts();
		priorityContracts();
		titleContracts();
		actorContracts();
		estimateContracts();
		metadataContracts();
		persistenceContracts();
		kindContracts();
		issueContracts();
		representationContracts();
		lifecycleContracts();
		templateContracts();
		agreementContracts();
		Sys.println("issue model Haxe contracts: PASS");
	}

	/** types_test.go TestStatusIsValid, TestStatusIsValidWithCustom, TestIsValidWithCustomStatuses and TestBuiltInStatusCategory. */
	static function statusContracts():Void {
		equal(IssueStatus.builtIns().map(status -> status.toString()).join(","), "open,in_progress,blocked,deferred,closed,pinned,hooked");
		for (status in ["open", "in_progress", "blocked", "closed", "deferred", "pinned", "hooked"])
			check(IssueStatus.ofStored(status).isBuiltIn(), '${status} is built in');
		for (status in ["invalid", "", "Open", "review"])
			check(!IssueStatus.ofStored(status).isBuiltIn(), '${status} is not built in');

		final customs = statuses(["awaiting_review", "awaiting_testing", "awaiting_docs"]);
		equal(parsedStatus(IssueStatus.parse("open", [])), "open");
		equal(parsedStatus(IssueStatus.parse("open", customs)), "open");
		equal(parsedStatus(IssueStatus.parse("closed", customs)), "closed");
		for (status in ["awaiting_review", "awaiting_testing", "awaiting_docs"])
			equal(parsedStatus(IssueStatus.parse(status, customs)), status);
		rejects(IssueStatus.parse("awaiting_review", []), "validation.invalid-issue-field", "invalid status: awaiting_review");
		rejects(IssueStatus.parse("not_a_status", customs), "validation.invalid-issue-field", "invalid status: not_a_status");
		rejects(IssueStatus.parse("", customs), "validation.invalid-issue-field", "invalid status: ");
		// A stored custom status row can hold a name that status.custom would refuse; it is still a valid status.
		equal(parsedStatus(IssueStatus.parse("Weird Name", [customStatusOfStored("Weird Name", "unspecified")])), "Weird Name");
		// The stored value keeps its exact bytes.
		equal(IssueStatus.ofStored(" open ").toString(), " open ");
		// SetDefaults: an empty status becomes open.
		equal(IssueStatus.ofStored("").orDefault().toString(), "open");
		equal(IssueStatus.ofStored("closed").orDefault().toString(), "closed");

		final categories = [
			["open", "active"],
			["in_progress", "wip"],
			["blocked", "wip"],
			["hooked", "wip"],
			["closed", "done"],
			["deferred", "frozen"],
			["pinned", "frozen"],
			["review", "unspecified"],
			["", "unspecified"]
		];
		for (row in categories)
			equal(builtInStatusCategory(IssueStatus.ofStored(row[0])).toString(), row[1], 'category of ${row[0]}');
		for (category in ["active", "wip", "done", "frozen"])
			check(StatusCategory.ofStored(category).isAssignable(), '${category} is assignable');
		for (category in ["unspecified", "", "weird"])
			check(!StatusCategory.ofStored(category).isAssignable(), '${category} is not assignable');
		equal(StatusCategory.ofStored("weird").toString(), "weird");
	}

	/** types_test.go TestParseCustomStatusConfig, EdgeCases, MaxLimit, TestCustomStatusNames and TestCustomStatusesByCategory. */
	static function customStatusContracts():Void {
		parsesStatuses("", "");
		parsesStatuses("   ", "");
		parsesStatuses("review", "review:unspecified");
		parsesStatuses("review,qa,on-hold", "review:unspecified,qa:unspecified,on-hold:unspecified");
		parsesStatuses("review:active", "review:active");
		parsesStatuses("review:active,testing:wip,done-review:done,on-ice:frozen", "review:active,testing:wip,done-review:done,on-ice:frozen");
		parsesStatuses("review,testing:wip,qa", "review:unspecified,testing:wip,qa:unspecified");
		parsesStatuses(" review:active , testing:wip , qa ", "review:active,testing:wip,qa:unspecified");
		parsesStatuses("review:active,", "review:active");
		parsesStatuses(",review:active", "review:active");
		parsesStatuses("in-review:active,needs_qa:wip", "in-review:active,needs_qa:wip");
		parsesStatuses("stage2:active,qa3-check:wip", "stage2:active,qa3-check:wip");
		parsesStatuses("v2-review:active", "v2-review:active");
		final long = "abcdefghijklmnopqrstuvwxyz-abcdefghijklmnopqrstuvwxyz-abcdefghijklmnopqrstuvwxyz-abcdefghijklmnop";
		parsesStatuses(long + ":active", long + ":active");
		parsesStatuses("r:active", "r:active");
		parsesStatuses(",,review:active,,testing:wip,,", "review:active,testing:wip");
		// Go's strings.TrimSpace also trims a no-break space.
		parsesStatuses("\u00a0review\u00a0", "review:unspecified");

		final code = "validation.invalid-custom-statuses";
		rejects(parseCustomStatusConfig("review:"), code, 'invalid custom status "review:": trailing colon with empty category');
		rejects(parseCustomStatusConfig("review:invalid"), code, 'invalid category "invalid" for status "review": must be one of active, wip, done, frozen');
		rejects(parseCustomStatusConfig("review:active:extra"), code,
			'invalid category "active:extra" for status "review": must be one of active, wip, done, frozen');
		rejects(parseCustomStatusConfig("review::active"), code, 'invalid category ":active" for status "review": must be one of active, wip, done, frozen');
		rejects(parseCustomStatusConfig("review:unspecified"), code,
			'invalid category "unspecified" for status "review": must be one of active, wip, done, frozen');
		// The category is checked before the name.
		rejects(parseCustomStatusConfig("Review:invalid"), code, 'invalid category "invalid" for status "Review": must be one of active, wip, done, frozen');
		for (name in [
			"Review",
			"my status",
			"1review",
			"-review",
			"2review",
			"über",
			"review🔥",
			"_review"
		])
			rejects(parseCustomStatusConfig(name + ":active"), code,
				'invalid status name ${goQuote(name)}: must match [a-z][a-z0-9_-]* (lowercase, letter-first, no spaces)');
		for (name in ["open", "closed", "in_progress", "blocked", "hooked", "deferred", "pinned"])
			rejects(parseCustomStatusConfig(name + ":wip"), code, 'custom status "${name}" collides with built-in status');
		rejects(parseCustomStatusConfig("review:active,review:wip"), code, 'duplicate custom status name "review"');
		final fifty = [for (index in 0...50) 's${index}'];
		parsesStatuses(fifty.join(","), fifty.map(name -> name + ":unspecified").join(","));
		rejects(parseCustomStatusConfig(fifty.concat(["s50"]).join(",")), code, "too many custom statuses (51): maximum is 50");
		// The first refused entry wins, before the count.
		rejects(parseCustomStatusConfig(fifty.concat(["s50", "Bad"]).join(",")), code,
			'invalid status name "Bad": must match [a-z][a-z0-9_-]* (lowercase, letter-first, no spaces)');

		final parsed = [
			customStatusOfStored("review", "active"),
			customStatusOfStored("testing", "wip"),
			customStatusOfStored("qa", "active"),
			customStatusOfStored("archived", "done")
		];
		equal(customStatusNames(parsed.slice(0, 2)).join(","), "review,testing");
		equal(Std.string(customStatusNames([]).length), "0");
		equal(statusText(customStatusesByCategory(parsed, StatusCategory.ACTIVE)), "review:active,qa:active");
		equal(statusText(customStatusesByCategory(parsed, StatusCategory.DONE)), "archived:done");
		equal(statusText(customStatusesByCategory(parsed, StatusCategory.FROZEN)), "");
	}

	/** types_test.go TestIssueTypeIsValid, TestEventTypeValidation, TestIssueTypeRequiredSections, TestValidateForImport; bead_test.go TestParseIssueType. */
	static function typeContracts():Void {
		equal(IssueType.coreTypes()
			.map(type -> type.toString())
			.join(","), "bug,feature,task,epic,chore,decision,message,molecule,gate,spike,story,milestone");
		for (type in [
			"bug",
			"feature",
			"task",
			"epic",
			"chore",
			"decision",
			"message",
			"molecule",
			"gate",
			"spike",
			"story",
			"milestone"
		])
			check(IssueType.ofStored(type).isCoreType() && IssueType.ofStored(type).isBuiltIn(), '${type} is a core type');
		for (type in [
			"merge-request",
			"agent",
			"role",
			"convoy",
			"event",
			"slot",
			"rig",
			"invalid",
			"",
			"Bug"
		])
			check(!IssueType.ofStored(type).isCoreType(), '${type} is not a core type');
		// event is a built-in internal type: valid without configuration, but not a core work type.
		check(IssueType.EVENT.isBuiltIn(), "event is built in");
		equal(parsedType(IssueType.parse("event", [])), "event");
		equal(parsedType(IssueType.parse("event", ["molecule", "gate"])), "event");
		equal(parsedType(IssueType.parse("pm", ["pm"])), "pm");
		rejects(IssueType.parse("pm", []), "validation.invalid-issue-field", "invalid issue type: pm");
		rejects(IssueType.parse("merge-request", []), "validation.invalid-issue-field", "invalid issue type: merge-request");
		rejects(IssueType.parse("", []), "validation.invalid-issue-field", "invalid issue type: ");
		equal(parsedType(IssueType.parse("merge-request", ["merge-request"])), "merge-request");
		// SetDefaults: an empty type becomes task.
		equal(IssueType.ofStored("").orDefault().toString(), "task");
		equal(IssueType.ofStored("bug").orDefault().toString(), "bug");

		// types.IssueType.Normalize: case-insensitive aliases of core types; anything else unchanged.
		final normalized = [
			["enhancement", "feature"],
			["FEAT", "feature"],
			["dec", "decision"],
			["ADR", "decision"],
			["investigation", "spike"],
			["Timebox", "spike"],
			["user-story", "story"],
			["user_story", "story"],
			["MS", "milestone"],
			["event", "event"],
			["mr", "mr"],
			["mol", "mol"],
			["BUG", "BUG"],
			// Go's strings.ToLower maps U+0130 to i and the Kelvin sign to k.
			["\u0130nvestigation", "spike"]
		];
		for (row in normalized)
			equal(IssueType.ofStored(row[0]).normalize().toString(), row[1], 'Normalize(${row[0]})');
		// utils.NormalizeIssueType: the shorthand aliases of `bd list --type` and `bd ready --type`.
		final aliases = [
			["mr", "merge-request"],
			["MR", "merge-request"],
			["feat", "feature"],
			["Enhancement", "feature"],
			["mol", "molecule"],
			["dec", "decision"],
			["adr", "decision"],
			["investigation", "investigation"],
			["ms", "ms"],
			["Bug", "Bug"],
			["", ""]
		];
		for (row in aliases)
			equal(normalizeIssueTypeAlias(row[0]), row[1], 'NormalizeIssueType(${row[0]})');

		// validation.ParseIssueType: trimmed, normalized, then a core type, or the input in the error.
		for (row in [
			["bug", "bug"],
			["feature", "feature"],
			["task", "task"],
			["epic", "epic"],
			["chore", "chore"],
			["molecule", "molecule"],
			["gate", "gate"],
			["message", "message"],
			["  bug  ", "bug"],
			["\tfeature\t", "feature"],
			["FEAT", "feature"],
			[" enhancement ", "feature"]
		])
			equal(parsedType(IssueType.parseCoreText(row[0])), row[1], 'ParseIssueType(${row[0]})');
		for (input in ["merge-request", "event", "BUG", "FeAtUrE", "invalid", "", "   ", "123", "bug!"])
			rejects(IssueType.parseCoreText(input), "validation.invalid-issue-field", 'invalid issue type: ${input}');

		final sections = [
			["bug", "## Steps to Reproduce|## Acceptance Criteria"],
			["feature", "## Acceptance Criteria"],
			["task", "## Acceptance Criteria"],
			["story", "## Acceptance Criteria"],
			["epic", "## Success Criteria"],
			["decision", "## Decision|## Rationale|## Alternatives Considered"],
			["spike", "## Goal|## Findings"],
			["chore", ""],
			["message", ""],
			["molecule", ""],
			["gate", ""],
			["event", ""],
			["milestone", ""],
			["merge-request", ""]
		];
		for (row in sections)
			equal(IssueType.ofStored(row[0]).requiredSections().map(section -> section.heading).join("|"), row[1], 'sections of ${row[0]}');
		equal(IssueType.BUG.requiredSections()[0].hint, "Describe how to reproduce the bug");
	}

	/** bead_test.go TestParsePriority and TestValidatePriority; types.ValidateIssuePriority. */
	static function priorityContracts():Void {
		final accepted = [
			"0" => "0",
			"1" => "1",
			"2" => "2",
			"3" => "3",
			"4" => "4",
			"P0" => "0",
			"P1" => "1",
			"P2" => "2",
			"P3" => "3",
			"P4" => "4",
			"p0" => "0",
			"p1" => "1",
			"p2" => "2",
			" 1 " => "1",
			" P1 " => "1",
			// fmt.Sscanf("%d") skips spaces after the P, reads a sign and digits, and ignores the rest.
			"1x" => "1",
			"4.5" => "4",
			"1e3" => "1",
			"0x1" => "0",
			"+3" => "3",
			"-0" => "0",
			"P 1" => "1",
			"P\t3" => "3",
			"\u00a02" => "2",
			"P\u00a04" => "4",
			"004" => "4"
		];
		for (text => expected in accepted)
			equal(parsedPriority(IssuePriority.parse(text)), expected, 'ParsePriority(${goQuote(text)})');
		for (text in [
			"5",
			"-1",
			"P5",
			"abc",
			"P",
			"PP1",
			"",
			"   ",
			"P\n1",
			"P\r\n1",
			"99999999999999999999",
			"high",
			"Ｐ1"
		])
			rejects(IssuePriority.parse(text), "validation.invalid-issue-field",
				'invalid priority ${goQuote(text)} (expected 0-4 or P0-P4, not words like high/medium/low)');

		for (value in 0...5)
			equal(parsedPriority(IssuePriority.ofNumber(Int64.ofInt(value))), Std.string(value));
		rejects(IssuePriority.ofNumber(Int64.ofInt(-1)), "validation.invalid-issue-field", "priority must be between 0 and 4 (got -1)");
		rejects(IssuePriority.ofNumber(Int64.ofInt(5)), "validation.invalid-issue-field", "priority must be between 0 and 4 (got 5)");
		rejects(IssuePriority.ofNumber(Int64.parseString("5000000000")), "validation.invalid-issue-field", "priority must be between 0 and 4 (got 5000000000)");
		// A stored row can hold any INT; the store is the authority for what it returns.
		equal(Std.string(IssuePriority.ofStored(7).toInt()), "7");
		check(!IssuePriority.ofStored(7).isInRange(), "7 is out of range");
		check(IssuePriority.ofStored(0).isInRange(), "0 is in range");
	}

	/** types_test.go TestIssueValidation: the title is required and at most 500 bytes. */
	static function titleContracts():Void {
		equal(parsedTitle(IssueTitle.parse("Valid issue")), "Valid issue");
		equal(Std.string(parsedTitle(IssueTitle.parse(StringTools.lpad("", "a", 500))).length), "500");
		rejects(IssueTitle.parse(""), "validation.invalid-issue-field", "title is required");
		rejects(IssueTitle.parse(StringTools.lpad("", "a", 501)), "validation.invalid-issue-field", "title must be 500 characters or less (got 501)");
		// The bound counts bytes: 250 two-byte runes fit, 251 do not.
		equal(Std.string(parsedTitle(IssueTitle.parse(repeat("é", 250))).length), "250");
		rejects(IssueTitle.parse(repeat("é", 251)), "validation.invalid-issue-field", "title must be 500 characters or less (got 502)");
		// A blank title is not empty: upstream does not trim it.
		equal(parsedTitle(IssueTitle.parse(" ")), " ");
		equal(IssueTitle.ofStored("").toString(), "");
	}

	/** types_test.go TestCheckFieldLen and validation/issue_test.go TestCanonicalActor and TestActorMatches. */
	static function actorContracts():Void {
		equal(parsedActor(IssueActor.parse(repeat("a", 255), "assignee")), repeat("a", 255));
		equal(parsedActor(IssueActor.parse(repeat("é", 255), "assignee")), repeat("é", 255));
		rejects(IssueActor.parse(repeat("é", 256), "assignee"), "validation.invalid-issue-field",
			"field exceeds maximum length: assignee is 256 characters (max 255)");
		rejects(IssueActor.parse(repeat("o", 300), "owner"), "validation.invalid-issue-field",
			"field exceeds maximum length: owner is 300 characters (max 255)");
		equal(Std.string(checkFieldLength("label", repeat("x", 255))), "null");
		failsWith(checkFieldLength("label", repeat("x", 256)), "validation.invalid-issue-field",
			"field exceeds maximum length: label is 256 characters (max 255)");
		check(IssueActor.ofStored("").isUnassigned(), "an empty assignee is unassigned");
		check(!IssueActor.ofStored(" ").isUnassigned(), "a blank assignee is assigned");

		for (row in [
			["", ""],
			["alice", "alice"],
			["gastown.mayor", "gastown_mayor"],
			["gastown__mayor", "gastown_mayor"],
			["gastown-mayor", "gastown_mayor"],
			["gastown_mayor", "gastown_mayor"],
			["gastown.dog-3", "gastown_dog_3"],
			[".mayor", "_mayor"],
			["mayor.", "mayor_"],
			["a.-_b", "a_b"],
			["é.é", "é_é"]
		])
			equal(canonicalActor(row[0]), row[1], 'CanonicalActor(${row[0]})');
		check(actorMatches("alice", "alice"), "byte-identical matches");
		check(actorMatches("gastown.mayor", "gastown__mayor"), "spellings of one identity match");
		check(!actorMatches("gastown.mayor", "gastown.dog-3"), "different identities do not match");
		check(actorMatches("", ""), "both empty match");
		check(!actorMatches("", "mayor"), "an empty assignee never matches an actor");
	}

	/** types_test.go TestIssueValidation: an estimate is at least zero; Go's int is 64 bits. */
	static function estimateContracts():Void {
		equal(parsedEstimate(EstimatedMinutes.ofNumber(Int64.ofInt(60))), "60");
		equal(parsedEstimate(EstimatedMinutes.ofNumber(Int64.ofInt(0))), "0");
		equal(parsedEstimate(EstimatedMinutes.ofNumber(Int64.parseString("9223372036854775807"))), "9223372036854775807");
		rejects(EstimatedMinutes.ofNumber(Int64.ofInt(-10)), "validation.invalid-issue-field", "estimated_minutes cannot be negative");
		equal(Int64.toStr(EstimatedMinutes.ofStored(Int64.ofInt(-3)).minutes()), "-3");
	}

	/** GH#1406 metadata checks: encoding/json.Valid, with its nesting limit, and storage.ValidateMetadataKey. */
	static function metadataContracts():Void {
		final valid = [
			"{}",
			"{\"a\":1}",
			"[1,2]",
			"\"s\"",
			"1",
			"-0.5e+3",
			"null",
			"true",
			"false",
			" {\"a\" : [ ] } ",
			"{\"a\":1,\"a\":2}",
			"\"\\u00e9\\n\"",
			"\"é\"",
			"[[],{}]",
			"\t[]\r\n",
			"0",
			"1E5",
			"{\"k\":{\"n\":[true,false,null]}}"
		];
		for (raw in valid)
			equal(parsedMetadata(IssueMetadata.parse(raw)), raw, 'metadata ${raw}');
		equal(parsedMetadata(IssueMetadata.parse("")), "");
		check(IssueMetadata.ofStored("").isAbsent(), "empty metadata is absent");
		check(!IssueMetadata.ofStored("{}").isAbsent(), "{} is present");
		final invalid = [
			"{",
			"{\"a\":}",
			"{a:1}",
			"[1,]",
			"01",
			"1.",
			"-",
			"1e",
			".5",
			"+1",
			"\"\u0001\"",
			"\"\\x\"",
			"\"\\u12\"",
			"{\"a\":1}x",
			"nul",
			"truex",
			"  ",
			"\u00a01",
			"{\"a\" 1}",
			"[1 2]",
			"{,}",
			"'s'",
			"NaN",
			"{\"a\":1,}",
			"\"unterminated"
		];
		for (raw in invalid)
			rejects(IssueMetadata.parse(raw), "validation.invalid-issue-field", "metadata must be valid JSON");
		// encoding/json refuses nesting deeper than 10000.
		equal(Std.string(isValid(IssueMetadata.parse(nested("[", "]", 10000)))), "true");
		equal(Std.string(isValid(IssueMetadata.parse(repeat("{\"a\":", 10000) + "1" + repeat("}", 10000)))), "true");
		rejects(IssueMetadata.parse(repeat("{\"a\":", 10001) + "1" + repeat("}", 10001)), "validation.invalid-issue-field", "metadata must be valid JSON");
		rejects(IssueMetadata.parse(nested("[", "]", 10001)), "validation.invalid-issue-field", "metadata must be valid JSON");
		// The same scanner reads a value inside a larger document, as json.Encoder indents a RawMessage in its output.
		equal(scanText(scanGoJson(nested("[", "]", 10000), 0)), "well-formed");
		equal(scanText(scanGoJson(nested("[", "]", 9998), 2)), "well-formed");
		equal(scanText(scanGoJson(nested("[", "]", 9999), 2)), "too deep at [");
		equal(scanText(scanGoJson(repeat("{\"a\":", 9999) + "1" + repeat("}", 9999), 2)), "too deep at {");
		equal(scanText(scanGoJson(repeat("[{\"a\":", 5000) + "1" + repeat("}]", 5000), 1)), "too deep at {");
		equal(scanText(scanGoJson(repeat("[{\"a\":", 5000) + "1" + repeat("}]", 5000), 2)), "too deep at [");
		equal(scanText(scanGoJson("{\"a\":[1,]}", 3)), "malformed");
		// Go stops at the first error in the text: a syntax error before the limit, or the limit before a syntax error.
		equal(scanText(scanGoJson("[1 " + nested("[", "]", 10001) + "]", 0)), "malformed");
		equal(scanText(scanGoJson(repeat("[", 10001) + "x", 0)), "too deep at [");
		// Stored metadata keeps any bytes, malformed or not.
		equal(IssueMetadata.ofStored("{bad").toString(), "{bad");
		check(!IssueMetadata.ofStored("{bad").isValidJson(), "{bad is not valid JSON");

		for (key in ["jira", "jira.sprint", "jira/sprint", "_x", "A9_./", "gc.routed_to"])
			equal(parsedKey(MetadataKey.parse(key)), key);
		for (key in ["", "1bad", ".x", "a-b", "a b", "é", "a\"b", "a\\b", "a:b"])
			rejects(MetadataKey.parse(key), "validation.invalid-issue-field", 'invalid metadata key ${goQuote(key)}: must match ^[a-zA-Z_][a-zA-Z0-9_./]*$');
	}

	/** storage_class_test.go: storage classes, persistence modes and their normalization. */
	static function persistenceContracts():Void {
		for (raw in ["", "versioned", "unversioned", "ephemeral"])
			check(StorageClass.ofStored(raw).isValid(), '${raw} is a valid class');
		for (raw in ["Versioned", "durable", "wisp", "none"])
			check(!StorageClass.ofStored(raw).isValid(), '${raw} is not a valid class');
		rejects(StorageClass.parse(""), "validation.invalid-issue-field", 'invalid storage class "" (must be versioned, unversioned, or ephemeral)');
		rejects(StorageClass.parse("bogus"), "validation.invalid-issue-field", 'invalid storage class "bogus" (must be versioned, unversioned, or ephemeral)');
		equal(parsedClass(StorageClass.parse("unversioned")), "unversioned");
		equal(StorageClass.VERSIONED.normalize().toString(), "");
		equal(StorageClass.UNVERSIONED.normalize().toString(), "unversioned");
		equal(StorageClass.UNSET.normalize().toString(), "");

		equal(effectiveStorageClass(plane(false, false, "")).toString(), "versioned");
		equal(effectiveStorageClass(plane(true, false, "")).toString(), "ephemeral");
		equal(effectiveStorageClass(plane(false, true, "")).toString(), "ephemeral");
		equal(effectiveStorageClass(plane(false, false, "unversioned")).toString(), "unversioned");
		equal(effectiveStorageClass(plane(true, false, "ephemeral")).toString(), "ephemeral");

		for (mode in ["persistent", "ephemeral", "no_history"])
			check(PersistenceMode.ofRequested(mode).isValid(), '${mode} is a mode');
		for (mode in ["", "durable", "wisp"])
			check(!PersistenceMode.ofRequested(mode).isValid(), '${mode} is not a mode');

		final normalized = [
			["", "", "persistent", "false,false,"],
			["", "versioned", "persistent", "false,false,versioned"],
			["", "", "ephemeral", "true,false,"],
			["", "", "no_history", "false,true,"],
			["", "versioned", "ephemeral", "true,false,"],
			["", "versioned", "no_history", "false,true,"],
			["e", "ephemeral", "ephemeral", "true,false,ephemeral"],
			["n", "ephemeral", "no_history", "false,true,ephemeral"],
			["e", "ephemeral", "no_history", "false,true,ephemeral"],
			["n", "ephemeral", "ephemeral", "true,false,ephemeral"],
			["e", "ephemeral", "persistent", "false,false,"],
			["n", "ephemeral", "persistent", "false,false,"],
			["", "unversioned", "persistent", "false,false,unversioned"],
			["e", "", "ephemeral", "true,false,"],
			["n", "", "no_history", "false,true,"],
			["e", "", "no_history", "false,true,"],
			["n", "", "ephemeral", "true,false,"]
		];
		for (row in normalized) {
			final current = plane(row[0] == "e", row[0] == "n", row[1]);
			final result = switch normalizePersistenceMode(current, PersistenceMode.ofRequested(row[2])) {
				case Valid(next): '${next.ephemeral},${next.noHistory},${next.storageClass.toString()}';
				case Invalid(failure): 'refused: ${failureText(failure)}';
			};
			equal(result, row[3], 'NormalizePersistenceMode(${row}) ');
			// Every normalized state is a valid issue state (TestNormalizePersistenceModeReturnsValidIssueStates).
			switch normalizePersistenceMode(current, PersistenceMode.ofRequested(row[2])) {
				case Valid(next):
					equal(Std.string(checkPersistence(next)), "null", 'normalized ${row} is valid');
				case Invalid(_):
			}
		}
		final code = "validation.invalid-issue-field";
		for (mode in ["persistent", "ephemeral", "no_history"])
			rejects(normalizePersistenceMode(plane(true, true, ""), PersistenceMode.ofRequested(mode)), code,
				"ephemeral and no_history are mutually exclusive");
		rejects(normalizePersistenceMode(plane(true, false, "versioned"), PersistenceMode.EPHEMERAL), code,
			'storage class "versioned" conflicts with ephemeral/no_history');
		rejects(normalizePersistenceMode(plane(false, true, "versioned"), PersistenceMode.NO_HISTORY), code,
			'storage class "versioned" conflicts with ephemeral/no_history');
		rejects(normalizePersistenceMode(plane(true, false, "unversioned"), PersistenceMode.EPHEMERAL), code,
			'storage class "unversioned" conflicts with ephemeral/no_history');
		rejects(normalizePersistenceMode(plane(false, true, "unversioned"), PersistenceMode.NO_HISTORY), code,
			'storage class "unversioned" conflicts with ephemeral/no_history');
		rejects(normalizePersistenceMode(plane(false, false, "ephemeral"), PersistenceMode.PERSISTENT), code,
			"storage class ephemeral requires ephemeral or no_history");
		for (mode in ["", "durable"])
			rejects(normalizePersistenceMode(plane(false, false, ""), PersistenceMode.ofRequested(mode)), code, 'invalid persistence mode ${goQuote(mode)}');
		rejects(normalizePersistenceMode(plane(false, false, "bogus"), PersistenceMode.PERSISTENT), code, 'invalid storage class "bogus"');
		rejects(normalizePersistenceMode(plane(false, false, "unversioned"), PersistenceMode.EPHEMERAL), code,
			'cannot move unversioned record to persistence mode "ephemeral"');
		rejects(normalizePersistenceMode(plane(false, false, "unversioned"), PersistenceMode.NO_HISTORY), code,
			'cannot move unversioned record to persistence mode "no_history"');
		// The mode is checked first.
		rejects(normalizePersistenceMode(plane(true, true, "bogus"), PersistenceMode.ofRequested("wisp")), code, 'invalid persistence mode "wisp"');

		// TestIssueValidateStorageClass, through the issue check's persistence part.
		failsWith(checkPersistence(plane(false, false, "durable")), code, 'invalid storage class "durable" (must be versioned, unversioned, or ephemeral)');
		failsWith(checkPersistence(plane(true, false, "unversioned")), code,
			'storage class "unversioned" conflicts with ephemeral/no_history (wisp-plane records are storage class ephemeral)');
		failsWith(checkPersistence(plane(false, true, "versioned")), code,
			'storage class "versioned" conflicts with ephemeral/no_history (wisp-plane records are storage class ephemeral)');
		failsWith(checkPersistence(plane(false, false, "ephemeral")), code, "storage class ephemeral requires the ephemeral flag (create with --ephemeral)");
		failsWith(checkPersistence(plane(true, true, "")), code, "ephemeral and no_history are mutually exclusive");
		for (state in [
			plane(false, false, "unversioned"),
			plane(false, false, "versioned"),
			plane(true, false, "ephemeral"),
			plane(true, false, ""),
			plane(false, true, ""),
			plane(false, true, "ephemeral")
		])
			equal(Std.string(checkPersistence(state)), "null", 'coherent ${state.ephemeral},${state.noHistory},${state.storageClass}');
	}

	/** types_test.go TestMolTypeIsValid; create.go's --mol-type and --wisp-type checks; WorkType.IsValid. */
	static function kindContracts():Void {
		for (raw in ["swarm", "patrol", "work", ""])
			equal(parsedMolType(MoleculeType.parse(raw)), raw);
		rejects(MoleculeType.parse("custom"), "validation.invalid-issue-field", 'invalid mol-type "custom" (must be swarm, patrol, or work)');
		check(!MoleculeType.ofStored("custom").isValid(), "custom is not a molecule type");
		for (raw in [
			"heartbeat",
			"ping",
			"patrol",
			"gc_report",
			"recovery",
			"error",
			"escalation",
			""
		])
			equal(parsedWispType(WispType.parse(raw)), raw);
		rejects(WispType.parse("Ping"), "validation.invalid-issue-field",
			'invalid wisp-type "Ping" (must be heartbeat, ping, patrol, gc_report, recovery, error, or escalation)');
		check(!WispType.ofStored("x").isValid(), "x is not a wisp type");
		for (raw in ["mutex", "open_competition", ""])
			check(WorkType.ofStored(raw).isValid(), '${raw} is a work type');
		check(!WorkType.ofStored("auction").isValid(), "auction is not a work type");
		equal(WorkType.ofStored("auction").toString(), "auction");
	}

	/** types_test.go TestIssueValidation, TestValidateWithCustomStatuses, TestValidateForImport*, TestValidateFieldLength and TestIssueValidateStorageClass. */
	static function issueContracts():Void {
		final code = "validation.invalid-issue-field";
		passes(candidate(_ -> {}));
		fails(candidate(c -> c.title = ""), code, "title is required");
		fails(candidate(c -> c.title = repeat("x", 501)), code, "title must be 500 characters or less (got 501)");
		fails(candidate(c -> c.priority = -1), code, "priority must be between 0 and 4 (got -1)");
		fails(candidate(c -> c.priority = 5), code, "priority must be between 0 and 4 (got 5)");
		fails(candidate(c -> c.status = "invalid"), code, "invalid status: invalid");
		fails(candidate(c -> c.issueType = "invalid"), code, "invalid issue type: invalid");
		fails(candidate(c -> c.estimate = Int64.ofInt(-10)), code, "estimated_minutes cannot be negative");
		passes(candidate(c -> c.estimate = Int64.ofInt(60)));
		fails(candidate(c -> c.status = "closed"), code, "closed issues must have closed_at timestamp");
		fails(candidate(c -> c.closedAt = "2026-01-02T03:04:05Z"), code, "non-closed issues cannot have closed_at timestamp");
		fails(candidate(c -> {
			c.status = "in_progress";
			c.closedAt = "2026-01-02T03:04:05Z";
		}), code, "non-closed issues cannot have closed_at timestamp");
		passes(candidate(c -> {
			c.status = "closed";
			c.closedAt = "2026-01-02T03:04:05Z";
		}));
		// Only the closed status needs closed_at: a custom status in the done category does not.
		final done = [customStatusOfStored("archived", "done")];
		fails(candidate(c -> {
			c.status = "archived";
			c.closedAt = "2026-01-02T03:04:05Z";
		}), code, "non-closed issues cannot have closed_at timestamp", done);
		passes(candidate(c -> c.status = "archived"), done);
		fails(candidate(c -> c.metadata = "{bad"), code, "metadata must be valid JSON");
		passes(candidate(c -> c.metadata = "[1]"));
		fails(candidate(c -> {
			c.ephemeral = true;
			c.noHistory = true;
		}), code, "ephemeral and no_history are mutually exclusive");
		passes(candidate(c -> c.ephemeral = true));
		passes(candidate(c -> c.noHistory = true));
		fails(candidate(c -> c.storageClass = "durable"), code, 'invalid storage class "durable" (must be versioned, unversioned, or ephemeral)');
		fails(candidate(c -> c.storageClass = "ephemeral"), code, "storage class ephemeral requires the ephemeral flag (create with --ephemeral)");
		passes(candidate(c -> c.storageClass = "unversioned"));
		fails(candidate(c -> c.assignee = repeat("a", 256)), code, "field exceeds maximum length: assignee is 256 characters (max 255)");
		passes(candidate(c -> c.assignee = repeat("é", 255)));
		fails(candidate(c -> c.owner = repeat("o", 256)), code, "field exceeds maximum length: owner is 256 characters (max 255)");
		passes(candidate(c -> c.owner = repeat("o", 255)));

		// Custom statuses and types (TestValidateWithCustomStatuses, TestValidateForImportVsValidateWithCustom).
		final reviews = statuses(["awaiting_review", "awaiting_testing"]);
		passes(candidate(c -> c.status = "awaiting_review"), reviews);
		fails(candidate(c -> c.status = "awaiting_review"), code, "invalid status: awaiting_review");
		fails(candidate(c -> c.status = "unknown_status"), code, "invalid status: unknown_status", reviews);
		fails(candidate(c -> c.issueType = "pm"), code, "invalid issue type: pm");
		passes(candidate(c -> c.issueType = "pm"), [], ["pm"]);
		passes(candidate(c -> c.issueType = "event"));

		// Upstream's order decides which refusal comes first.
		fails(candidate(c -> {
			c.title = "";
			c.priority = 9;
		}), code, "title is required");
		fails(candidate(c -> {
			c.priority = 9;
			c.status = "nope";
		}), code, "priority must be between 0 and 4 (got 9)");
		fails(candidate(c -> {
			c.status = "nope";
			c.issueType = "nope";
		}), code, "invalid status: nope");
		fails(candidate(c -> {
			c.issueType = "nope";
			c.estimate = Int64.ofInt(-1);
		}), code, "invalid issue type: nope");
		fails(candidate(c -> {
			c.estimate = Int64.ofInt(-1);
			c.status = "closed";
		}), code, "estimated_minutes cannot be negative");
		fails(candidate(c -> {
			c.status = "closed";
			c.metadata = "{";
		}), code, "closed issues must have closed_at timestamp");
		fails(candidate(c -> {
			c.metadata = "{";
			c.ephemeral = true;
			c.noHistory = true;
		}), code, "metadata must be valid JSON");
		fails(candidate(c -> {
			c.ephemeral = true;
			c.noHistory = true;
			c.storageClass = "bogus";
		}), code, "ephemeral and no_history are mutually exclusive");
		fails(candidate(c -> {
			c.storageClass = "bogus";
			c.assignee = repeat("a", 256);
		}), code,
			'invalid storage class "bogus" (must be versioned, unversioned, or ephemeral)');
		fails(candidate(c -> {
			c.assignee = repeat("a", 256);
			c.owner = repeat("o", 256);
		}), code, "field exceeds maximum length: assignee is 256 characters (max 255)");

		// The import check trusts any type, even an empty one, and skips the persistence checks.
		for (type in ["task", "bug", "pm", "llm", "agent", ""])
			importPasses(candidate(c -> c.issueType = type));
		importFails(candidate(c -> {
			c.title = "";
			c.issueType = "pm";
		}), code, "title is required");
		importFails(candidate(c -> {
			c.priority = 10;
			c.issueType = "pm";
		}), code, "priority must be between 0 and 4 (got 10)");
		importFails(candidate(c -> c.status = "awaiting_review"), code, "invalid status: awaiting_review");
		importPasses(candidate(c -> c.status = "awaiting_review"), reviews);
		importFails(candidate(c -> c.status = "closed"), code, "closed issues must have closed_at timestamp");
		importFails(candidate(c -> c.metadata = "nope"), code, "metadata must be valid JSON");
		importFails(candidate(c -> c.assignee = repeat("a", 256)), code, "field exceeds maximum length: assignee is 256 characters (max 255)");
		importFails(candidate(c -> c.owner = repeat("o", 256)), code, "field exceeds maximum length: owner is 256 characters (max 255)");
		importPasses(candidate(c -> c.assignee = repeat("é", 255)));
		importPasses(candidate(c -> {
			c.ephemeral = true;
			c.noHistory = true;
			c.storageClass = "bogus";
		}));
	}

	/**
		Every kind of issue that upstream stores is one value of the record, and
		passes the issue check with its configuration: a closed task, a custom
		status and type, a wisp, a no-history wisp, a pinned issue, a template,
		a molecule with its bonds, a gate and an event, each with metadata.
	**/
	static function representationContracts():Void {
		final customs = [customStatusOfStored("review", "active")];
		final customTypes = ["agent"];
		final kinds = [
			fullIssue("bd-1", "closed", "task", c -> {}),
			fullIssue("bd-2", "review", "agent", c -> {}),
			fullIssue("bd-wisp-3", "open", "task", c -> c.wisp = true),
			fullIssue("bd-wisp-4", "open", "task", c -> c.noHistoryWisp = true),
			fullIssue("bd-5", "pinned", "task", c -> c.pinned = true),
			fullIssue("bd-mol-6", "open", "molecule", c -> c.template = true),
			fullIssue("bd-mol-7", "in_progress", "molecule", c -> c.molecule = true),
			fullIssue("bd-8", "open", "gate", c -> c.gate = true),
			fullIssue("bd-9", "open", "event", c -> c.event = true),
			fullIssue("bd-10", "hooked", "task", c -> {}),
			fullIssue("bd-11", "deferred", "task", c -> {}),
			fullIssue("bd-12", "blocked", "task", c -> {})
		];
		for (issue in kinds)
			equal(Std.string(checkIssue(issue, customs, customTypes)), "null", 'record ${issue.id.toString()} is valid');
		final wisp = kinds[2];
		equal(effectiveStorageClass(wisp.persistence).toString(), "ephemeral");
		equal(wisp.wispType.toString(), "heartbeat");
		final molecule = kinds[6];
		equal(molecule.bondedFrom.map(bond -> '${bond.sourceId.toString()}/${bond.bondType.toString()}/${bond.bondPoint}').join(","),
			"bd-proto-a/root/,bd-proto-b/sequential/bd-mol-7.1");
		equal(molecule.molType.toString(), "swarm");
		final gate = kinds[7];
		equal(Int64.toStr(gate.timeout.nanoseconds()), "3600000000000");
		equal(gate.waiters.join(","), "mail:ops,mail:dev");
		check(GateTimeout.ofNanoseconds(Int64.ofInt(0)).isZero(), "a zero timeout is no timeout");
		check(IssueTime.zero().isZero(), "Go's zero time");
		equal(IssueTime.zero().toString(), "0001-01-01T00:00:00Z");
		check(!IssueTime.ofStored("2026-01-02T03:04:05.123456789Z").isZero(), "a stored time is not zero");
		equal(BondType.ofStored("custom").toString(), "custom");
		for (bond in [BondType.SEQUENTIAL, BondType.PARALLEL, BondType.CONDITIONAL, BondType.ROOT])
			check(bond.isKnown(), '${bond.toString()} is a known bond type');
		check(!BondType.ofStored("custom").isKnown(), "custom is not a known bond type");
	}

	/** validation/issue_test.go: the guards of update, close, reassign and reopen; types_test.go TestIsFailureClose; template_test.go TestValidateCloseReason. */
	static function lifecycleContracts():Void {
		final code = "conflict.issue-state";
		final id = IssueId.ofStored("bd-test");
		equal(Std.string(checkNotTemplate(id, guard(c -> {}))), "null");
		failsWith(checkNotTemplate(id, guard(c -> c.template = true)), code,
			"cannot modify template bd-test: templates are read-only; use 'bd mol pour' to create a work item");

		equal(Std.string(checkNotPinned(id, guard(c -> {}), false)), "null");
		failsWith(checkNotPinned(id, guard(c -> c.status = "pinned"), false), code, "cannot modify pinned issue bd-test (use --force to override)");
		equal(Std.string(checkNotPinned(id, guard(c -> c.status = "pinned"), true)), "null");
		failsWith(checkNotPinned(id, guard(c -> c.pinned = true), false), code, "cannot modify pinned issue bd-test (use --force to override)");
		equal(Std.string(checkNotPinned(id, guard(c -> c.pinned = true), true)), "null");
		failsWith(checkNotPinned(id, guard(c -> {
			c.status = "closed";
			c.pinned = true;
		}), false), code, "cannot modify pinned issue bd-test (use --force to override)");

		equal(Std.string(checkAssigneeMatches(id, guard(c -> {}), "alice", false)), "null");
		equal(Std.string(checkAssigneeMatches(id, guard(c -> c.assignee = "alice"), "alice", false)), "null");
		failsWith(checkAssigneeMatches(id, guard(c -> c.assignee = "bob"), "alice", false), code,
			'cannot close bd-test: assignee is "bob", actor is "alice"; reclaim or use --force to override');
		equal(Std.string(checkAssigneeMatches(id, guard(c -> c.assignee = "bob"), "alice", true)), "null");
		failsWith(checkAssigneeMatches(id, guard(c -> c.assignee = "bob"), "", false), code,
			'cannot close bd-test: assignee is "bob", actor is ""; reclaim or use --force to override');
		for (actor in ["gastown__mayor", "gastown-mayor", "gastown_mayor"])
			equal(Std.string(checkAssigneeMatches(id, guard(c -> c.assignee = "gastown.mayor"), actor, false)), "null", 'actor ${actor}');
		failsWith(checkAssigneeMatches(id, guard(c -> c.assignee = "gastown.mayor"), "gastown.dog-3", false), code,
			'cannot close bd-test: assignee is "gastown.mayor", actor is "gastown.dog-3"; reclaim or use --force to override');

		var poolsCalled = false;
		final pools = () -> {
			poolsCalled = true;
			return ["fable-crew", "night-crew"];
		};
		final held = (holder:String) -> guard(c -> {
			c.assignee = holder;
			c.status = "in_progress";
		});
		final heldText = (holder:String) ->
			'cannot reassign bd-test: held by ${goQuote(holder)} (in_progress); coordinate with the holder (bd mail ${holder}) — pass --force only if their claim is abandoned (crashed agent, expired lease), or use bd reclaim';
		equal(Std.string(checkAssigneeNotStolen(id, held(""), "alice", "bob", null, false)), "null");
		equal(Std.string(checkAssigneeNotStolen(id, held("alice"), "alice", "bob", null, false)), "null");
		equal(Std.string(checkAssigneeNotStolen(id, held("bob"), "alice", "bob", null, false)), "null");
		equal(Std.string(checkAssigneeNotStolen(id, guard(c -> c.assignee = "bob"), "alice", "carol", null, false)), "null");
		failsWith(checkAssigneeNotStolen(id, held("bob"), "alice", "carol", null, false), code, heldText("bob"));
		failsWith(checkAssigneeNotStolen(id, held("bob"), "alice", "", null, false), code, heldText("bob"));
		equal(Std.string(checkAssigneeNotStolen(id, held("bob"), "alice", "carol", null, true)), "null");
		equal(Std.string(checkAssigneeNotStolen(id, held("fable-crew"), "alice", "alice", pools, false)), "null");
		failsWith(checkAssigneeNotStolen(id, held("fable-crew"), "alice", "alice", null, false), code, heldText("fable-crew"));
		equal(Std.string(checkAssigneeNotStolen(id, held("gastown.mayor"), "gastown__mayor", "bob", null, false)), "null");
		equal(Std.string(checkAssigneeNotStolen(id, held("gastown.mayor"), "alice", "gastown__mayor", null, false)), "null");
		failsWith(checkAssigneeNotStolen(id, held("gastown.mayor"), "gastown.dog-3", "gastown.dog-3", null, false), code, heldText("gastown.mayor"));
		// The pool aliases are read only after the cheap clauses pass.
		poolsCalled = false;
		equal(Std.string(checkAssigneeNotStolen(id, guard(c -> c.assignee = "bob"), "alice", "bob", pools, false)), "null");
		check(!poolsCalled, "an open-issue reassign does not read the pool aliases");

		equal(Std.string(checkNotClosed(id, guard(c -> {}))), "null");
		failsWith(checkNotClosed(id, guard(c -> c.status = "closed")), code, "issue bd-test is already closed");
		equal(Std.string(checkNotHooked(id, guard(c -> c.status = "hooked"), true)), "null");
		failsWith(checkNotHooked(id, guard(c -> c.status = "hooked"), false), code, "cannot modify hooked issue bd-test (use --force to override)");

		equal(Std.string(checkHasStatus(id, guard(c -> {}), [IssueStatus.OPEN])), "null");
		equal(Std.string(checkHasStatus(id, guard(c -> c.status = "closed"), [IssueStatus.OPEN, IssueStatus.CLOSED])), "null");
		failsWith(checkHasStatus(id, guard(c -> c.status = "pinned"), [IssueStatus.OPEN, IssueStatus.CLOSED]), code,
			"issue bd-test has status pinned, expected one of: [open closed]");
		equal(Std.string(checkHasType(id, guard(c -> c.issueType = "bug"), [IssueType.TASK, IssueType.BUG])), "null");
		failsWith(checkHasType(id, guard(c -> c.issueType = "epic"), [IssueType.TASK, IssueType.BUG]), code,
			"issue bd-test has type epic, expected one of: [task bug]");

		equal(Std.string(checkEpicHasNoOpenChildren(id, guard(c -> {}), false, 10)), "null");
		equal(Std.string(checkEpicHasNoOpenChildren(id, guard(c -> c.issueType = "epic"), false, 0)), "null");
		failsWith(checkEpicHasNoOpenChildren(id, guard(c -> c.issueType = "epic"), false, 3), code,
			"epic bd-test has 3 open child issue(s); close children first or use --force to override");
		equal(Std.string(checkEpicHasNoOpenChildren(id, guard(c -> c.issueType = "epic"), true, 3)), "null");

		for (reason in [
			"Task failed due to timeout",
			"PR was rejected by reviewer",
			"Closed as wontfix",
			"Won't fix - by design",
			"Work cancelled",
			"Work canceled",
			"Abandoned feature",
			"Blocked by external dependency",
			"Encountered error during execution",
			"Test timeout exceeded",
			"Build aborted",
			"FAILED",
			"Failed to build",
			"prefailed",
			"failedtest"
		])
			check(isFailureClose(reason), '${reason} is a failure close');
		for (reason in [
			"Completed successfully",
			"Done",
			"Merged to main",
			"Bug fixed",
			"Feature implemented",
			""
		])
			check(!isFailureClose(reason), '${reason} is not a failure close');

		final content = "validation.issue-content";
		failsWith(checkCloseReason(""), content, "close reason is empty or default; provide a summary of what was done");
		failsWith(checkCloseReason("Closed"), content, "close reason is empty or default; provide a summary of what was done");
		failsWith(checkCloseReason("closed"), content, "close reason is empty or default; provide a summary of what was done");
		// strings.EqualFold folds the long s to s.
		failsWith(checkCloseReason("cloſed"), content, "close reason is empty or default; provide a summary of what was done");
		failsWith(checkCloseReason("fixed the bug"), content, "close reason is terse (13 chars); aim for 20+ characters describing what was done");
		failsWith(checkCloseReason("   done   "), content, "close reason is terse (4 chars); aim for 20+ characters describing what was done");
		// The length counts bytes.
		failsWith(checkCloseReason(repeat("é", 9)), content, "close reason is terse (18 chars); aim for 20+ characters describing what was done");
		equal(Std.string(checkCloseReason(repeat("é", 10))), "null");
		for (reason in [
			"Fixed the login timeout by increasing session TTL to 24h",
			"12345678901234567890",
			"   Fixed the auth flow for SSO users   "
		])
			equal(Std.string(checkCloseReason(reason)), "null", 'close reason ${reason}');
	}

	/** template_test.go TestValidateTemplate, TestTemplateErrorMessage and TestLintIssue. */
	static function templateContracts():Void {
		final code = "validation.issue-content";
		final passing = [
			[
				"bug",
				"## Steps to Reproduce\n1. Do this\n2. Do that\n## Acceptance Criteria\n- Bug is fixed"
			],
			[
				"bug",
				"## steps to reproduce\nClick the button\n## acceptance criteria\nIt works"
			],
			[
				"bug",
				"Steps to reproduce: click the button.\nAcceptance criteria: it should work."
			],
			["task", "## Acceptance Criteria\n- [ ] Task complete"],
			["feature", "Add new widget\n## Acceptance Criteria\nWidget displays correctly"],
			["epic", "Big project\n## Success Criteria\n- Project ships\n- Users happy"],
			["epic", "Big project\n## Acceptance Criteria\n- Project ships\n- Users happy"],
			["chore", "Update deps"],
			["message", "Hello"],
			["molecule", ""],
			["chore", ""],
			// strings.ToLower maps U+0130 to i, so the heading still matches.
			["spike", "## Goal\n## F\u0130ndings"]
		];
		for (row in passing)
			equal(Std.string(checkTemplate(IssueType.ofStored(row[0]), row[1])), "null", 'template of ${row[0]}: ${row[1]}');
		failsWith(checkTemplate(IssueType.BUG, "This is broken"), code,
			"missing required sections for bug:\n  - ## Steps to Reproduce (Describe how to reproduce the bug)\n  - ## Acceptance Criteria (Define criteria to verify the fix)");
		failsWith(checkTemplate(IssueType.BUG, ""), code,
			"missing required sections for bug:\n  - ## Steps to Reproduce (Describe how to reproduce the bug)\n  - ## Acceptance Criteria (Define criteria to verify the fix)");
		failsWith(checkTemplate(IssueType.BUG, "## Steps to Reproduce\n1. Click button\n2. See error"), code,
			"missing required sections for bug:\n  - ## Acceptance Criteria (Define criteria to verify the fix)");
		failsWith(checkTemplate(IssueType.TASK, "Do the thing"), code,
			"missing required sections for task:\n  - ## Acceptance Criteria (Define criteria to verify completion)");
		failsWith(checkTemplate(IssueType.FEATURE, "Add a new feature"), code,
			"missing required sections for feature:\n  - ## Acceptance Criteria (Define criteria to verify completion)");
		failsWith(checkTemplate(IssueType.EPIC, "Do everything"), code,
			"missing required sections for epic:\n  - ## Success Criteria (Define high-level success criteria)");
		failsWith(checkTemplate(IssueType.FEATURE, "Ship it\n\n## Success Criteria\n- done"), code,
			"missing required sections for feature:\n  - ## Acceptance Criteria (Define criteria to verify completion)");

		final lint = (type:String, description:String, acceptance:String) -> lintIssue({
			issueType: IssueType.ofStored(type),
			description: description,
			acceptanceCriteria: acceptance
		});
		equal(Std.string(lint("bug", "## Steps to Reproduce\nClick\n\n## Acceptance Criteria\nFixed", "")), "null");
		failsWith(lint("bug", "It's broken", ""), code,
			"missing required sections for bug:\n  - ## Steps to Reproduce (Describe how to reproduce the bug)\n  - ## Acceptance Criteria (Define criteria to verify the fix)");
		equal(Std.string(lint("bug", "## Steps to Reproduce\nClick button", "## Acceptance Criteria\nButton works")), "null");
		equal(Std.string(lint("task", "Do the thing", "Acceptance Criteria: thing is done")), "null");
		equal(Std.string(lint("task", "Do the thing", "- Criterion one\n- Criterion two")), "null");
		equal(Std.string(lint("feature", "Add new widget", "Widget displays correctly")), "null");
		equal(Std.string(lint("epic", "Big project", "Project ships and users happy")), "null");
		failsWith(lint("bug", "Something is broken", "It should work"), code,
			"missing required sections for bug:\n  - ## Steps to Reproduce (Describe how to reproduce the bug)");
		equal(Std.string(lint("chore", "", "")), "null");
		// The acceptance text joins the description for the heading search.
		equal(Std.string(lint("decision", "## Decision\n## Rationale", "## Alternatives Considered")), "null");
	}

	/** The model agrees with the BeadsHX helpers that read the same values ad hoc today. */
	static function agreementContracts():Void {
		// CustomConfig.parseCustomStatusConfig (the bd statuses reader) accepts and refuses the same status.custom values.
		final configs = [
			"",
			"   ",
			"review",
			"review,qa,on-hold",
			"review:active,testing:wip,done-review:done,on-ice:frozen",
			" review:active , testing:wip , qa ",
			"review:",
			"review:invalid",
			"Review:active",
			"my status:active",
			"open:active",
			"review:active,review:wip",
			"review:active:extra",
			"review::active",
			"review:unspecified",
			"über:active",
			"\u00a0review\u00a0",
			[for (index in 0...51) 's${index}'].join(","),
			[for (index in 0...50) 's${index}'].join(",")
		];
		for (config in configs) {
			final stored = storeParseCustomStatusConfig(config);
			final domain = switch parseCustomStatusConfig(config) {
				case Valid(parsed): statusText(parsed);
				case Invalid(_): "refused";
			};
			equal(domain, stored == null ? "refused" : stored.map(status -> '${status.name}:${status.category}').join(","), 'status.custom ${config}');
		}
		// ParseStatusFallback can keep names that status.custom refuses; each is still a valid status.
		final fallback = parseStatusFallback(["Review", "open", "qa:wip"]);
		final fallbackStatuses = [for (status in fallback) customStatusOfStored(status.name, status.category)];
		for (status in fallback)
			equal(parsedStatus(IssueStatus.parse(status.name, fallbackStatuses)), status.name, 'fallback status ${status.name}');

		// QueryPlanner's status filter accepts exactly the built-in statuses.
		for (status in [
			"open",
			"in_progress",
			"blocked",
			"deferred",
			"closed",
			"pinned",
			"hooked",
			"",
			"Open",
			"review",
			"all",
			"unknown"
		])
			equal(Std.string(@:privateAccess beadshx.query.QueryPlanner.isValidStatus(status)), Std.string(IssueStatus.ofStored(status).isBuiltIn()),
				'query status ${status}');

		// CatalogViews (bd types --sections) lists core types with the required sections of the model.
		final sectionLine = ~/^  (\S+)\s+(.*)$/;
		var typeCount = 0;
		for (line in renderTypeSectionsText().split("\n"))
			if (sectionLine.match(line)) {
				final type = IssueType.ofStored(sectionLine.matched(1));
				check(type.isCoreType(), '${type.toString()} in bd types is a core type');
				final headings = type.requiredSections().map(section -> section.heading).join(", ");
				equal(sectionLine.matched(2), headings == "" ? "(none)" : headings, 'sections of ${type.toString()}');
				typeCount++;
			}
		equal(Std.string(typeCount), "9");
		// CatalogViews (bd statuses) lists the built-in statuses in the model's order, with its categories.
		final statusEntry = ~/"name": "([a-z_]+)",\s*"category": "([a-z]+)"/;
		var rendered = renderStatusesJson([], true);
		final seen = new Array<String>();
		while (statusEntry.match(rendered)) {
			final status = IssueStatus.ofStored(statusEntry.matched(1));
			equal(statusEntry.matched(2), builtInStatusCategory(status).toString(), 'category of ${status.toString()} in bd statuses');
			seen.push(status.toString());
			rendered = statusEntry.matchedRight();
		}
		equal(seen.join(","), IssueStatus.builtIns().map(status -> status.toString()).join(","));

		// StoredMetadata's JSON check (the show and list output path) agrees on shallow metadata.
		for (raw in [
			"{}",
			"{\"a\":1}",
			"[1,2]",
			"\"s\"",
			"1",
			"null",
			" {\"a\" : [ ] } ",
			"{\"a\":1,\"a\":2}",
			"{",
			"{\"a\":}",
			"{a:1}",
			"[1,]",
			"01",
			"1.",
			"-",
			"\"\u0001\"",
			"\"\\x\"",
			"\"\\u12\"",
			"{\"a\":1}x",
			"nul",
			"  ",
			"\u00a01",
			"-0.5e+3",
			"1E5",
			"[[],{}]"
		]) {
			final stored = switch StoredMetadata.fromSql(raw).toJsonValue("metadata") {
				case Success(_): true;
				case Failure(_): false;
			};
			equal(Std.string(isValid(IssueMetadata.parse(raw))), Std.string(stored), 'metadata ${raw}');
		}

		// The store's JSON integers print the same decimal as the model's priority and estimate.
		for (value in [0, 2, 4, 7, -1, 2147483647])
			equal(Std.string(IssuePriority.ofStored(value).toInt()), JsonInteger.fromInt(value).wireValue());
		for (text in ["0", "60", "-3", "9223372036854775807"])
			switch JsonInteger.parse(text) {
				case Success(integer):
					equal(Int64.toStr(EstimatedMinutes.ofStored(Int64.parseString(integer.wireValue())).minutes()), text);
				case Failure(message):
					throw message;
			}
	}

	static function parsesStatuses(config:String, expected:String, ?pos:haxe.PosInfos):Void {
		switch parseCustomStatusConfig(config) {
			case Valid(parsed):
				equal(statusText(parsed), expected, 'status.custom ${goQuote(config)}', pos);
			case Invalid(failure):
				throw '${pos.fileName}:${pos.lineNumber}: status.custom ${goQuote(config)} refused: ${failureText(failure)}';
		}
	}

	static function statusText(statuses:Array<CustomStatus>):String {
		return statuses.map(status -> '${status.name.toString()}:${status.category.toString()}').join(",");
	}

	static function statuses(names:Array<String>):Array<CustomStatus> {
		return [for (name in names) customStatusOfStored(name, "unspecified")];
	}

	static function plane(ephemeral:Bool, noHistory:Bool, storageClass:String):IssuePersistence {
		return {ephemeral: ephemeral, noHistory: noHistory, storageClass: StorageClass.ofStored(storageClass)};
	}

	static function candidate(change:Candidate->Void):IssueCoreFields {
		final value = new Candidate();
		change(value);
		return value.fields();
	}

	static function guard(change:Candidate->Void):IssueGuardView {
		final value = new Candidate();
		change(value);
		return value.guardView();
	}

	static function fullIssue(id:String, status:String, type:String, change:Candidate->Void):Issue {
		final value = new Candidate();
		value.status = status;
		value.issueType = type;
		if (status == "closed")
			value.closedAt = "2026-01-02T03:04:05.5Z";
		change(value);
		return value.issue(id);
	}

	static function passes(fields:IssueCoreFields, ?customs:Array<CustomStatus>, ?customTypes:Array<String>, ?pos:haxe.PosInfos):Void {
		final failure = checkIssue(fields, customs == null ? [] : customs, customTypes == null ? [] : customTypes);
		equal(failure == null ? "null" : failureText(failure), "null", "issue check", pos);
	}

	static function fails(fields:IssueCoreFields, code:String, text:String, ?customs:Array<CustomStatus>, ?pos:haxe.PosInfos):Void {
		failsWith(checkIssue(fields, customs == null ? [] : customs, []), code, text, pos);
	}

	static function importPasses(fields:IssueCoreFields, ?customs:Array<CustomStatus>, ?pos:haxe.PosInfos):Void {
		final failure = checkImportedIssue(fields, customs == null ? [] : customs);
		equal(failure == null ? "null" : failureText(failure), "null", "import check", pos);
	}

	static function importFails(fields:IssueCoreFields, code:String, text:String, ?pos:haxe.PosInfos):Void {
		failsWith(checkImportedIssue(fields, []), code, text, pos);
	}

	static function parsedStatus(parse:IssueParse<IssueStatus>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedType(parse:IssueParse<IssueType>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedPriority(parse:IssueParse<IssuePriority>):String {
		return switch parse {
			case Valid(value): Std.string(value.toInt());
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedTitle(parse:IssueParse<IssueTitle>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedActor(parse:IssueParse<IssueActor>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedEstimate(parse:IssueParse<EstimatedMinutes>):String {
		return switch parse {
			case Valid(value): Int64.toStr(value.minutes());
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedMetadata(parse:IssueParse<IssueMetadata>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedKey(parse:IssueParse<MetadataKey>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedClass(parse:IssueParse<StorageClass>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedMolType(parse:IssueParse<MoleculeType>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedWispType(parse:IssueParse<WispType>):String {
		return switch parse {
			case Valid(value): value.toString();
			case Invalid(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function isValid<T>(parse:IssueParse<T>):Bool {
		return switch parse {
			case Valid(_): true;
			case Invalid(_): false;
		};
	}

	static function rejects<T>(parse:IssueParse<T>, code:String, text:String, ?pos:haxe.PosInfos):Void {
		switch parse {
			case Valid(_):
				throw '${pos.fileName}:${pos.lineNumber}: expected a refusal with <${text}>';
			case Invalid(failure):
				failsWith(failure, code, text, pos);
		}
	}

	static function failsWith(failure:Null<IssueFailure>, code:String, text:String, ?pos:haxe.PosInfos):Void {
		if (failure == null)
			throw '${pos.fileName}:${pos.lineNumber}: expected a failure with <${text}>';
		equal(diagnosticCodeId(issueFailureCode(failure)), code, 'code of <${text}>', pos);
		equal(failureText(failure), text, null, pos);
	}

	static function failureText(failure:Null<IssueFailure>):String {
		return failure == null ? "null" : causeText(issueFailureCause(failure, goQuote));
	}

	static function repeat(text:String, count:Int):String {
		final repeated = new StringBuf();
		for (_ in 0...count)
			repeated.add(text);
		return repeated.toString();
	}

	static function nested(open:String, close:String, depth:Int):String {
		return repeat(open, depth) + repeat(close, depth);
	}

	static function scanText(scan:GoJsonScan):String {
		return switch scan {
			case GoJsonWellFormed: "well-formed";
			case GoJsonMalformed: "malformed";
			case GoJsonTooDeep(opener): 'too deep at ${String.fromCharCode(opener)}';
		};
	}

	/** Go's strconv.Quote for the text of these cases, which upstream's `%q` applies; printable non-ASCII stays as it is. */
	static function goQuote(value:String):String {
		final quoted = new StringBuf();
		quoted.add('"');
		for (index in 0...value.length) {
			final code = value.charCodeAt(index);
			switch code {
				case '"'.code:
					quoted.add('\\"');
				case '\\'.code:
					quoted.add('\\\\');
				case 7:
					quoted.add("\\a");
				case 8:
					quoted.add("\\b");
				case 9:
					quoted.add("\\t");
				case 10:
					quoted.add("\\n");
				case 11:
					quoted.add("\\v");
				case 12:
					quoted.add("\\f");
				case 13:
					quoted.add("\\r");
				case 0xa0:
					quoted.add("\\u00a0");
				case _ if (code < 0x20 || code == 0x7f):
					quoted.add('\\x${StringTools.hex(code, 2).toLowerCase()}');
				case _:
					quoted.addChar(code);
			}
		}
		quoted.add('"');
		return quoted.toString();
	}

	static function equal(actual:String, expected:String, ?label:String, ?pos:haxe.PosInfos):Void {
		if (actual != expected)
			throw '${pos.fileName}:${pos.lineNumber}: ${label == null ? "" : label + ": "}expected <${expected}> but got <${actual}>';
	}

	static function check(condition:Bool, message:String, ?pos:haxe.PosInfos):Void {
		if (!condition)
			throw '${pos.fileName}:${pos.lineNumber}: ${message}';
	}
}

/**
	A mutable draft of one issue for these cases, like upstream's test structs:
	each case changes a few fields of a valid issue and reads the typed record.
**/
private class Candidate {
	public var title = "Valid issue";
	public var priority = 2;
	public var status = "open";
	public var issueType = "feature";
	public var estimate:Null<Int64> = null;
	public var closedAt:Null<String> = null;
	public var metadata = "";
	public var ephemeral = false;
	public var noHistory = false;
	public var storageClass = "";
	public var assignee = "";
	public var owner = "";
	public var pinned = false;
	public var template = false;
	public var wisp = false;
	public var noHistoryWisp = false;
	public var molecule = false;
	public var gate = false;
	public var event = false;

	public function new() {}

	public function fields():IssueCoreFields {
		return {
			title: IssueTitle.ofStored(title),
			priority: IssuePriority.ofStored(priority),
			status: IssueStatus.ofStored(status),
			issueType: IssueType.ofStored(issueType),
			estimatedMinutes: estimate == null ? null : EstimatedMinutes.ofStored(estimate),
			closedAt: closedAt == null ? null : IssueTime.ofStored(closedAt),
			metadata: IssueMetadata.ofStored(metadata),
			persistence: {
				ephemeral: ephemeral,
				noHistory: noHistory,
				storageClass: StorageClass.ofStored(storageClass)
			},
			assignee: IssueActor.ofStored(assignee),
			owner: IssueActor.ofStored(owner)
		};
	}

	public function guardView():IssueGuardView {
		return {
			status: IssueStatus.ofStored(status),
			issueType: IssueType.ofStored(issueType),
			assignee: IssueActor.ofStored(assignee),
			pinned: pinned,
			isTemplate: template
		};
	}

	/** A complete record: every field that upstream's Issue serializes or validates has a typed value. */
	public function issue(id:String):Issue {
		final core = fields();
		return {
			id: IssueId.ofStored(id),
			title: core.title,
			description: "## Acceptance Criteria\nDone",
			design: "",
			acceptanceCriteria: "It works",
			notes: "",
			specId: "",
			status: core.status,
			priority: core.priority,
			issueType: core.issueType,
			assignee: IssueActor.ofStored("alice"),
			owner: IssueActor.ofStored("alice@example.com"),
			estimatedMinutes: EstimatedMinutes.ofStored(Int64.ofInt(30)),
			createdAt: IssueTime.ofStored("2026-01-01T00:00:00Z"),
			createdBy: "alice",
			updatedAt: IssueTime.ofStored("2026-01-02T00:00:00Z"),
			startedAt: status == "in_progress" ? IssueTime.ofStored("2026-01-01T12:00:00Z") : null,
			closedAt: core.closedAt,
			closeReason: status == "closed" ? "Completed the work and verified it" : "",
			closedBySession: "",
			leaseExpiresAt: status == "in_progress" ? IssueTime.ofStored("2026-01-03T00:00:00Z") : null,
			heartbeatAt: null,
			leaseGrantedNode: "",
			dueAt: null,
			deferUntil: status == "deferred" ? IssueTime.ofStored("2026-02-01T00:00:00Z") : null,
			externalRef: "gh-9",
			sourceSystem: "",
			metadata: IssueMetadata.ofStored("{\"files\":[\"a.hx\"]}"),
			compactionLevel: 0,
			compactedAt: null,
			compactedAtCommit: null,
			originalSize: 0,
			sender: event ? "agent:mayor" : "",
			persistence: {
				ephemeral: wisp,
				noHistory: noHistoryWisp,
				storageClass: wisp ? StorageClass.EPHEMERAL : StorageClass.UNSET
			},
			wispType: wisp ? WispType.HEARTBEAT : WispType.UNSET,
			pinned: pinned,
			isTemplate: template,
			bondedFrom: molecule ? [
				{sourceId: IssueId.ofStored("bd-proto-a"), bondType: BondType.ROOT, bondPoint: ""},
				{sourceId: IssueId.ofStored("bd-proto-b"), bondType: BondType.SEQUENTIAL, bondPoint: "bd-mol-7.1"}
			] : [],
			awaitType: gate ? "timer" : "",
			awaitId: gate ? "1h" : "",
			timeout: GateTimeout.ofNanoseconds(gate ? Int64.parseString("3600000000000") : Int64.ofInt(0)),
			waiters: gate ? ["mail:ops", "mail:dev"] : [],
			sourceFormula: molecule ? "release" : "",
			sourceLocation: molecule ? "steps[0]" : "",
			molType: molecule ? MoleculeType.SWARM : MoleculeType.UNSET,
			workType: WorkType.MUTEX,
			eventKind: event ? "patrol.muted" : "",
			actor: event ? "agent:mayor" : "",
			target: event ? "bd-1" : "",
			payload: event ? "{\"reason\":\"quiet\"}" : ""
		};
	}
}
