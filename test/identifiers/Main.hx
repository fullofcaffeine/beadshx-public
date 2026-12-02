import beadshx.diagnostic.Diagnostic.causeText;
import beadshx.diagnostic.DiagnosticCode.diagnosticCodeId;
import beadshx.domain.DatabaseName;
import beadshx.domain.ExternalReference;
import beadshx.domain.HierarchicalIssueId;
import beadshx.domain.HierarchicalIssueId.checkHierarchyDepth;
import beadshx.domain.IdentifierFailure;
import beadshx.domain.IdentifierFailure.IdentifierParse;
import beadshx.domain.IdentifierFailure.identifierFailureCause;
import beadshx.domain.IdentifierFailure.identifierFailureCode;
import beadshx.domain.IssueId;
import beadshx.domain.IssueId.IssueIdRoute;
import beadshx.domain.IssueId.issueIdRoute;
import beadshx.domain.IssuePrefix;
import beadshx.domain.IssuePrefix.checkIssueIdPrefix;
import beadshx.domain.NativeRevision;
import beadshx.domain.PartialIssueId;
import beadshx.domain.PartialIssueId.PartialIssueIdResolution;
import beadshx.domain.PartialIssueId.partialIdSearchPart;
import beadshx.domain.PartialIssueId.resolutionFailure;
import beadshx.domain.PartialIssueId.resolveMatches;
import beadshx.domain.RelationId;
import beadshx.domain.RelationTarget;
import beadshx.domain.RelationTarget.relationTargetOfStored;
import beadshx.domain.RelationTarget.relationTargetText;
import beadshx.domain.RemoteName;
import beadshx.domain.WorkspaceId;
import beadshx.domain.WorkspaceId.verifyWorkspaceIdentity;
import beadshx.relation.GraphExternal.externalTarget;
import beadshx.store.EmbeddedDatabaseLookup.isEmbeddedDatabaseIdentifier;
import haxe.Int64;

/**
	Pins the opaque workspace and task identifiers of BHX-M07-01.

	Why: BeadsHX passed every identifier around as a plain String, so nothing
	said which strings upstream accepts, and a refused form had no typed
	reason. What: each parser accepts exactly what upstream v1.2.1 accepts and
	keeps the input's exact bytes; each refused form (invalid, ambiguous,
	truncated, dotted, cross-workspace) gives a typed failure with its
	diagnostic code and upstream's words. How: the cases come from upstream's
	own Go tests where they exist (named at each table), and the cross-checks
	at the end compare the types with the ad-hoc BeadsHX helpers that parse
	the same values today, so the two cannot drift apart unnoticed.
**/
class Main {
	static function main():Void {
		issueIdContracts();
		issuePrefixContracts();
		crossWorkspaceContracts();
		hierarchyContracts();
		partialIdContracts();
		workspaceIdContracts();
		nativeRevisionContracts();
		databaseNameContracts();
		remoteNameContracts();
		relationContracts();
		agreementContracts();
		Sys.println("identifier Haxe contracts: PASS");
	}

	/** internal/validation/bead_test.go TestValidateIDFormat, and the exact bytes. */
	static function issueIdContracts():Void {
		for (id in [
			"bd-a3f8e9",
			"bd-42",
			"bd-a3f8e9.1",
			"foo-bar",
			"bead-me-up-3e9",
			"bead-me-up-3e9.1",
			"bead-me-up-3e9.1.2",
			"web-app-a3f8e9",
			"my-cool-project-1a2b",
			"document-intelligence-0sa",
			// Truncated and dotted forms that upstream's ValidateIDFormat still accepts: a hyphen is its only rule.
			"bd-",
			"bd-abc.",
			"-abc",
			"Bd-ÄÖ.1 "
		])
			equal(parsedIssueId(IssueId.parse(id)), id, 'IssueId.parse(${id})');
		rejects(IssueId.parse("nohyphen"), "validation.invalid-identifier",
			"invalid ID format 'nohyphen' (expected format: prefix-hash or prefix-hash.number, e.g., 'bd-a3f8e9' or 'bd-a3f8e9.1')");
		rejects(IssueId.parse(""), "validation.invalid-identifier",
			"invalid ID format '' (expected format: prefix-hash or prefix-hash.number, e.g., 'bd-a3f8e9' or 'bd-a3f8e9.1')");
		// The store is the authority for the IDs it returns: readback keeps any bytes.
		equal(IssueId.ofStored("abc123").toString(), "abc123");

		// cmd/bd/routed.go:249-260: the routes.jsonl prefix is the ID up to and with its first hyphen.
		equal(id("hr-8wn.1").routePrefix(), "hr-");
		equal(id("hq-cv-abc").routePrefix(), "hq-");
		equal(id("-abc").routePrefix(), "");
	}

	/** cmd/bd/rename_prefix_test.go TestValidatePrefix, and the exact bytes. */
	static function issuePrefixContracts():Void {
		for (prefix in ["kw-", "work1-", "my-work-", "verylongprefix-", "kw", "kw--"])
			equal(parsedPrefix(IssuePrefix.parse(prefix)), prefix, 'IssuePrefix.parse(${prefix})');
		rejects(IssuePrefix.parse(""), "validation.invalid-identifier", "prefix cannot be empty");
		rejects(IssuePrefix.parse("-"), "validation.invalid-identifier", "prefix cannot be empty");
		rejects(IssuePrefix.parse("1work-"), "validation.invalid-identifier",
			"prefix must start with a lowercase letter and contain only lowercase letters, numbers, and hyphens: 1work");
		rejects(IssuePrefix.parse("KW-"), "validation.invalid-identifier",
			"prefix must start with a lowercase letter and contain only lowercase letters, numbers, and hyphens: KW");
		rejects(IssuePrefix.parse("-work"), "validation.invalid-identifier",
			"prefix must start with a lowercase letter and contain only lowercase letters, numbers, and hyphens: -work");
		rejects(IssuePrefix.parse("kw_x"), "validation.invalid-identifier",
			"prefix must start with a lowercase letter and contain only lowercase letters, numbers, and hyphens: kw_x");

		final dashed = prefix("kw--");
		equal(dashed.bare(), "kw-");
		equal(dashed.withoutFinalHyphens(), "kw");
		equal(dashed.withHyphen(), "kw--");
		equal(prefix("kw").withHyphen(), "kw-");
		equal(prefix("kw").bare(), "kw");

		// The stored issue_prefix: upstream reads any value, and an empty one as none.
		equal(Std.string(IssuePrefix.ofConfig("") == null), "true");
		equal(IssuePrefix.ofConfig("bd-").bare(), "bd");
		equal(IssuePrefix.ofConfig("Weird.Prefix").toString(), "Weird.Prefix");
	}

	/** internal/validation/bead_test.go TestValidateIDPrefixAllowed, the cross-workspace check of an explicit ID. */
	static function crossWorkspaceContracts():Void {
		final accepted:Array<Array<String>> = [
			["bd-abc123", "bd", ""],
			["bd-abc123", "", ""],
			["hq-cv-test", "djdefi-ops", "hq,hq-cv"],
			["hq-cv-abc123", "djdefi-ops", "hq,hq-cv"],
			["djdefi-ops-test", "djdefi-ops", ""],
			["gt-abc123", "hq", "gt,hmc"],
			["hmc-abc123", "hq", "gt,hmc"],
			["hq-abc123", "hq", "gt,hmc"],
			["gt-abc123", "hq", "gt, hmc, foo"],
			["gt-abc123", "hq", "gt-, hmc-"],
			["gt-abc123", "hq", "gt"],
			["v2-abc123", "v2-", ""],
			["v2-abc123", "v2-", "v2-"],
			["abc123", "-", ""],
			["my-cool-prefix-abc123", "hq", "my-cool-prefix,other"],
			["hq-cv-extra-test", "hq", "hq-cv-extra"]
		];
		for (row in accepted)
			equal(Std.string(checkIssueIdPrefix(IssueId.ofStored(row[0]), IssuePrefix.ofConfig(row[1]), row[2], false)), "null", 'prefix check ${row}');
		equal(Std.string(checkIssueIdPrefix(id("foo-abc123"), IssuePrefix.ofConfig("bd"), "", true)), "null", "--force passes");
		failsWith(checkIssueIdPrefix(id("foo-abc123"), IssuePrefix.ofConfig("bd"), "", false), "validation.prefix-mismatch",
			"prefix mismatch: database uses 'bd-' but ID 'foo-abc123' doesn't match (use --force to override)");
		failsWith(checkIssueIdPrefix(id("foo-abc123"), IssuePrefix.ofConfig("hq"), "gt,hmc", false), "validation.prefix-mismatch",
			"prefix mismatch: database uses 'hq-' (allowed: gt,hmc) but ID 'foo-abc123' doesn't match any allowed prefix (use --force to override)");
		failsWith(checkIssueIdPrefix(id("gt-abc123"), IssuePrefix.ofConfig("hq-"), "", false), "validation.prefix-mismatch",
			"prefix mismatch: database uses 'hq-' but ID 'gt-abc123' doesn't match (use --force to override)");

		// The lookup side (cmd/bd/routed.go:162-201): the first rule for the ID's prefix decides; "." is this database.
		final routes = [
			{prefix: "hq-", path: "."},
			{prefix: "hr-", path: "herald"},
			{prefix: "hr-", path: "other"}
		];
		equal(routeText(issueIdRoute(id("hr-8wn.1"), routes)), "foreign:herald");
		equal(routeText(issueIdRoute(id("hq-abc"), routes)), "current");
		equal(routeText(issueIdRoute(id("bd-1"), routes)), "none");
		equal(routeText(issueIdRoute(id("-hr"), routes)), "none");
		equal(routeText(issueIdRoute(id("hr-1"), [])), "none");
	}

	/** internal/types/id_generator_test.go TestParseHierarchicalID and TestCheckHierarchyDepth; issueops.ParseHierarchicalID for the child number. */
	static function hierarchyContracts():Void {
		equal(Std.string(HierarchicalIssueId.parse(id("bd-af78e9a2")) == null), "true", "a root ID is not a child");
		hierarchy("bd-af78e9a2.1", "bd-af78e9a2", "bd-af78e9a2", 1, "1");
		hierarchy("bd-af78e9a2.1.2", "bd-af78e9a2", "bd-af78e9a2.1", 2, "2");
		hierarchy("bd-af78e9a2.1.2.3", "bd-af78e9a2", "bd-af78e9a2.1.2", 3, "3");
		hierarchy("bead-me-up-3e9.1.2", "bead-me-up-3e9", "bead-me-up-3e9.1", 2, "2");
		// A truncated child: types.ParseHierarchicalID still counts the dot, but issueops' Sscanf finds no number.
		hierarchy("bd-abc.", "bd-abc", "bd-abc", 1, "null");
		hierarchy("bd-abc.x", "bd-abc", "bd-abc", 1, "null");
		hierarchy(".1", "", "", 1, "1");
		// fmt.Sscanf("%d") reads a leading number and ignores the rest, as upstream's child counters do.
		for (pair in [
			["bd-a.1x", "1"],
			["bd-a. 1", "1"],
			["bd-a.+1", "1"],
			["bd-a.-1", "-1"],
			["bd-a.01", "1"],
			["bd-a.0", "0"],
			["bd-a.1 ", "1"],
			["bd-a.\t2", "2"],
			["bd-a.\r1", "1"],
			["bd-a. 1", "1"],
			["bd-a.\n2", "null"],
			["bd-a. ", "null"],
			["bd-a.+", "null"],
			["bd-a.-", "null"],
			["bd-a.0x1f", "0"],
			["bd-a.1_000", "1"],
			["bd-a.08", "8"],
			["bd-a.1e3", "1"],
			["bd-a.9223372036854775807", "9223372036854775807"],
			["bd-a.-9223372036854775808", "-9223372036854775808"],
			["bd-a.9223372036854775808", "null"],
			["bd-a.99999999999999999999", "null"]
		])
			equal(childNumberText(HierarchicalIssueId.parse(IssueId.ofStored(pair[0]))), pair[1], 'child number of ${pair[0]}');
		// GenerateChildID.
		equal(HierarchicalIssueId.child(id("bd-af78e9a2"), 42).toString(), "bd-af78e9a2.42");
		equal(HierarchicalIssueId.child(id("bd-af78e9a2.1"), 2).parent().toString(), "bd-af78e9a2.1");

		final depths:Array<Array<String>> = [
			["bd-abc123", "0", ""],
			["bd-abc123.1", "0", ""],
			["bd-abc123.1.2", "0", ""],
			[
				"bd-abc123.1.2.3",
				"0",
				"maximum hierarchy depth (3) exceeded for parent bd-abc123.1.2.3"
			],
			["bd-abc123", "1", ""],
			[
				"bd-abc123.1",
				"1",
				"maximum hierarchy depth (1) exceeded for parent bd-abc123.1"
			],
			["bd-abc123.1.2.3", "5", ""],
			["bd-abc123.1.2.3.4", "5", ""],
			[
				"bd-abc123.1.2.3.4.5",
				"5",
				"maximum hierarchy depth (5) exceeded for parent bd-abc123.1.2.3.4.5"
			],
			[
				"bd-abc123.1.2.3",
				"-1",
				"maximum hierarchy depth (3) exceeded for parent bd-abc123.1.2.3"
			]
		];
		for (row in depths) {
			final failure = checkHierarchyDepth(id(row[0]), Std.parseInt(row[1]));
			if (row[2] == "")
				equal(Std.string(failure), "null", 'depth of ${row[0]} under ${row[1]}');
			else
				failsWith(failure, "validation.hierarchy-too-deep", row[2]);
		}
	}

	/** internal/utils/id_parser_unit_test.go, and the not-found and ambiguous results of ResolvePartialID. */
	static function partialIdContracts():Void {
		equal(partialIdSearchPart("hacker-news-ko4"), "ko4");
		for (input in ["abc123", "abc123.1"])
			equal(partialIdSearchPart(input), input);
		equal(partialIdSearchPart("bd-abc123.1"), "abc123.1");
		for (input in ["", "bd abc", "bd:abc", "bd/abc", "é"])
			equal(Std.string(partialIdSearchPart(input)), "null", 'search part of ${input}');
		// A truncated reference, the prefix alone, leaves an empty hash: upstream reports no issue without a search.
		equal(Std.string(partialIdSearchPart("")), "null");
		failsWith(resolutionFailure(PartialIssueId.of("bd-"), UnmatchedIssueId), "not-found.issue", 'no issue found matching "bd-"');
		failsWith(resolutionFailure(PartialIssueId.of("a\"b\\c"), UnmatchedIssueId), "not-found.issue", 'no issue found matching "a\\"b\\\\c"');

		equal(resolutionText(resolveMatches([])), "unmatched");
		equal(resolutionText(resolveMatches([id("bd-a3f8e9")])), "resolved:bd-a3f8e9");
		// sort.Strings orders by bytes, so the ambiguity message lists the IDs alike on every store.
		final ambiguous = resolveMatches([id("bd-b1"), id("bd-a3f8e9"), id("bd-B2"), id("bd-a3f8aa")]);
		equal(resolutionText(ambiguous), "ambiguous:bd-B2,bd-a3f8aa,bd-a3f8e9,bd-b1");
		failsWith(resolutionFailure(PartialIssueId.of("bd"), ambiguous), "ambiguity.issue-id",
			'ambiguous issue ID: "bd" matches 4 issues: [bd-B2 bd-a3f8aa bd-a3f8e9 bd-b1]\nUse more characters to disambiguate');
		equal(Std.string(resolutionFailure(PartialIssueId.of("a3f8"), resolveMatches([id("bd-a3f8e9")]))), "null");
		equal(PartialIssueId.of(" a3f8 ").toString(), " a3f8 ");
	}

	/** cmd/bd/main.go validateWorkspaceIdentity: an empty project ID is none; two that differ are another workspace. */
	static function workspaceIdContracts():Void {
		equal(Std.string(WorkspaceId.parse("") == null), "true");
		final project = WorkspaceId.parse("4466a629-4cd8-49a5-b29a-28ff5c03e5b1");
		equal(project.toString(), "4466a629-4cd8-49a5-b29a-28ff5c03e5b1");
		// configfile.GenerateProjectID's fallback form, and any other bytes, are kept as upstream compares them.
		equal(WorkspaceId.parse("1700000000000000000-4242").toString(), "1700000000000000000-4242");
		equal(WorkspaceId.parse(" other-project ").toString(), " other-project ");
		equal(Std.string(verifyWorkspaceIdentity(null, project)), "null");
		equal(Std.string(verifyWorkspaceIdentity(project, null)), "null");
		equal(Std.string(verifyWorkspaceIdentity(project, WorkspaceId.parse("4466a629-4cd8-49a5-b29a-28ff5c03e5b1"))), "null");
		final mismatch = verifyWorkspaceIdentity(WorkspaceId.parse("other-project"), project);
		failsWith(mismatch, "conflict.workspace-identity-mismatch", "workspace identity mismatch detected");
		switch mismatch {
			case WorkspaceIdentityMismatch(configured, stored):
				equal(configured, "other-project");
				equal(stored, "4466a629-4cd8-49a5-b29a-28ff5c03e5b1");
			case _:
				throw "expected WorkspaceIdentityMismatch";
		}
	}

	/** internal/storage/issueops/blocked_merge.go doltCommitHashRE: 32 base32 characters. */
	static function nativeRevisionContracts():Void {
		final full = "0123456789abcdefghijklmnopqrstuv";
		equal(parsedRevision(NativeRevision.parse(full)), full);
		equal(parsedRevision(NativeRevision.parse("u2sfdmtij8ld0e4tj6u3o5bv6mfp2fnr")), "u2sfdmtij8ld0e4tj6u3o5bv6mfp2fnr");
		for (truncated in ["0123456789abcdef", "a", "u2sfdmti", "main"]) {
			rejects(NativeRevision.parse(truncated), "validation.invalid-identifier", 'invalid from-commit "${truncated}"');
			equal(failureName(NativeRevision.parse(truncated)), "RevisionTruncated", truncated);
		}
		for (malformed in [
			"",
			full + "0",
			"0123456789abcdefghijklmnopqrstuw",
			full.toUpperCase(),
			"feature/x",
			"0123456789abcdefghijklmnopqrstu "
		]) {
			rejects(NativeRevision.parse(malformed), "validation.invalid-identifier", 'invalid from-commit ${goQuote(malformed)}');
			equal(failureName(NativeRevision.parse(malformed)), "RevisionMalformed", malformed);
		}
	}

	/** internal/storage/dolt/dolt_test.go TestValidateDatabaseName, and db.ValidateIdentifier for an embedded store. */
	static function databaseNameContracts():Void {
		for (name in [
			"beads",
			"beads_test",
			"beads-test",
			"beads123",
			"_x",
			"A",
			StringTools.lpad("", "a", 64)
		])
			equal(parsedDatabase(DatabaseName.parseServer(name)), name, 'server database ${name}');
		rejects(DatabaseName.parseServer(""), "validation.invalid-identifier", "database name cannot be empty");
		rejects(DatabaseName.parseServer(StringTools.lpad("", "\x00", 100)), "validation.invalid-identifier", "database name too long");
		rejects(DatabaseName.parseServer(StringTools.lpad("", "a", 65)), "validation.invalid-identifier", "database name too long");
		for (name in [
			"123beads",
			"beads`; DROP DATABASE beads; --",
			"my database",
			"beads;evil",
			"-beads",
			"bé"
		])
			rejects(DatabaseName.parseServer(name), "validation.invalid-identifier", 'invalid database name: ${name}');

		for (name in ["beads", "beads_test", "_x", "A9", StringTools.lpad("", "a", 64)])
			equal(parsedDatabase(DatabaseName.parseEmbedded(name)), name, 'embedded database ${name}');
		rejects(DatabaseName.parseEmbedded("beads-test"), "validation.invalid-identifier", 'invalid identifier: "beads-test"');
		rejects(DatabaseName.parseEmbedded(""), "validation.invalid-identifier", 'invalid identifier: ""');
		rejects(DatabaseName.parseEmbedded("9beads"), "validation.invalid-identifier", 'invalid identifier: "9beads"');
		final long = StringTools.lpad("", "a", 65);
		rejects(DatabaseName.parseEmbedded(long), "validation.invalid-identifier", 'identifier too long: "${long}" (max 64 chars)');
		// Go's len counts bytes: 33 two-byte letters are too long before the pattern is checked.
		final wide = StringTools.lpad("", "é", 33);
		rejects(DatabaseName.parseEmbedded(wide), "validation.invalid-identifier", 'identifier too long: "${wide}" (max 64 chars)');
	}

	/** internal/remotecache/url_test.go TestValidateRemoteName. */
	static function remoteNameContracts():Void {
		for (name in [
			"origin",
			"my-remote",
			"my_remote",
			"remote1",
			"a",
			"MyRemote",
			StringTools.lpad("", "a", 64)
		])
			equal(parsedRemote(RemoteName.parse(name)), name, 'remote ${name}');
		final pattern = "remote name must start with a letter and contain only alphanumeric characters, hyphens, and underscores";
		rejects(RemoteName.parse(""), "validation.invalid-identifier", "remote name cannot be empty");
		rejects(RemoteName.parse("-remote"), "validation.invalid-identifier", "remote name must not start with a dash");
		rejects(RemoteName.parse(StringTools.lpad("", "a", 65)), "validation.invalid-identifier", "remote name too long (max 64 characters)");
		for (name in [
			"1remote",
			"_remote",
			"my.remote",
			"my remote",
			"remote;cmd",
			"remote|cmd",
			"origin\x00evil",
			"origin\nevil",
			"origin`whoami`",
			"origin$HOME",
			"orígin"
		])
			rejects(RemoteName.parse(name), "validation.invalid-identifier", pattern);
	}

	/** cmd/bd/external_ref_test.go and internal/storage/depid/depid_test.go. */
	static function relationContracts():Void {
		external("external:beads:mol-run-assignee", "beads", "mol-run-assignee");
		external("external:other-project:cross-project-deps", "other-project", "cross-project-deps");
		external("external:a:b", "a", "b");
		external("external:proj:cap:extra", "proj", "cap:extra");
		external("external:https://x/y", "https", "//x/y");
		final scheme = "external reference must start with 'external:'";
		rejects(ExternalReference.parse("beads:mol-run"), "validation.invalid-identifier", scheme);
		rejects(ExternalReference.parse("bd-xyz"), "validation.invalid-identifier", scheme);
		rejects(ExternalReference.parse("External:beads:cap"), "validation.invalid-identifier", scheme);
		rejects(ExternalReference.parse("external:beads:"), "validation.invalid-identifier", "external reference missing capability name");
		rejects(ExternalReference.parse("external::capability"), "validation.invalid-identifier", "external reference missing project name");
		rejects(ExternalReference.parse("external:"), "validation.invalid-identifier",
			"invalid external reference format: expected 'external:<project>:<capability>', got 'external:'");
		rejects(ExternalReference.parse("external:beads"), "validation.invalid-identifier",
			"invalid external reference format: expected 'external:<project>:<capability>', got 'external:beads'");
		// A stored row keeps any external target; ParseExternalRef gives no parts for a malformed one.
		final stored = ExternalReference.ofStored("external:proj");
		equal(stored.project() + "|" + stored.capability(), "|");

		for (raw in ["external:beads:cap", "external:", "bd-wisp-t3st"])
			equal(relationTargetText(relationTargetOfStored(raw)), raw, 'target text of ${raw}');
		equal(targetText(relationTargetOfStored("external:beads:cap")), "external:external:beads:cap");
		equal(targetText(relationTargetOfStored("external:")), "external:external:");
		equal(targetText(relationTargetOfStored("bd-wisp-t3st")), "issue:bd-wisp-t3st");

		// depid.New golden vectors: the UUIDv5 of "<issue>\x1f<target>" in the beads dependency namespace.
		derives("issue-1", "issue-2", "91990ee3-275c-59c5-9291-30f8a8732228");
		derives("mybd-7x76", "mybd-kd8a", "c77e0366-7f45-5f8c-9f12-2c51e0a0c5fd");
		derives("a", "external:https://x/y", "0ac7aa98-536c-5bfa-9e11-df69cc67438a");
		derives("w-1", "wisp-2", "a98c6757-0779-51f0-8fc1-8d2c8be7cb97");
		final seen = new Map<String, String>();
		for (pair in [
			["ab", "c"],
			["a", "bc"],
			["a", "b"],
			["b", "a"],
			["issue-1", "issue-2"],
			["issue-1", "issue-3"]
		]) {
			final key = RelationId.derive(IssueId.ofStored(pair[0]), relationTargetOfStored(pair[1])).toString();
			check(!seen.exists(key), 'collision: ${pair} and ${seen.get(key)}');
			seen.set(key, pair.join("|"));
		}
		final stale = RelationId.ofStored("6f1c1a51-0d6d-4b9e-9a37-5d1f0c8f3f11");
		equal(stale.toString(), "6f1c1a51-0d6d-4b9e-9a37-5d1f0c8f3f11");
		equal(Std.string(stale.isDerivedFrom(IssueId.ofStored("issue-1"), relationTargetOfStored("issue-2"))), "false");
		equal(Std.string(RelationId.ofStored("91990ee3-275c-59c5-9291-30f8a8732228")
			.isDerivedFrom(IssueId.ofStored("issue-1"), relationTargetOfStored("issue-2"))),
			"true");
	}

	/** The types agree with the BeadsHX helpers that parse the same values ad hoc today. */
	static function agreementContracts():Void {
		final names = [
			"beads",
			"beads_test",
			"_x",
			"beads-test",
			"",
			"9a",
			"a b",
			"bé",
			StringTools.lpad("", "a", 64),
			StringTools.lpad("", "a", 65)
		];
		for (name in names) {
			final embedded = switch DatabaseName.parseEmbedded(name) {
				case Parsed(_): true;
				case Rejected(_): false;
			};
			// GoWorkspace.validIdentifier and the --db check: at most 64 characters and an embedded identifier.
			equal(Std.string(embedded), Std.string(name.length <= 64 && isEmbeddedDatabaseIdentifier(name)), 'embedded database ${name}');
		}
		for (raw in [
			"external:beads:cap",
			"external:proj:cap:extra",
			"external::cap",
			"external:p:",
			"external:",
			"external:p"
		]) {
			final graphTarget = externalTarget(raw);
			if (graphTarget != null)
				equal(ExternalReference.ofStored(raw).capability(), graphTarget, 'capability agrees with GraphExternal.externalTarget for ${raw}');
		}
		// Application.resolveAbbreviatedId prints the same ambiguity text for a plain input.
		equal(failureText(resolutionFailure(PartialIssueId.of("a3f8"), resolveMatches([id("bd-a3f8e9"), id("bd-a3f8aa")]))),
			'ambiguous issue ID: "a3f8" matches 2 issues: [bd-a3f8aa bd-a3f8e9]\nUse more characters to disambiguate');
	}

	static function hierarchy(raw:String, root:String, parent:String, depth:Int, child:String):Void {
		final parsed = HierarchicalIssueId.parse(IssueId.ofStored(raw));
		check(parsed != null, '${raw} is a child');
		equal(parsed.toString(), raw);
		equal(parsed.toIssueId().toString(), raw);
		equal(parsed.root().toString(), root, 'root of ${raw}');
		equal(parsed.parent().toString(), parent, 'parent of ${raw}');
		equal(Std.string(parsed.depth()), Std.string(depth), 'depth of ${raw}');
		equal(childNumberText(parsed), child, 'child number of ${raw}');
	}

	static function external(raw:String, project:String, capability:String):Void {
		final reference = switch ExternalReference.parse(raw) {
			case Parsed(value): value;
			case Rejected(failure): throw 'ExternalReference.parse(${raw}) refused: ${failureText(failure)}';
		};
		equal(reference.toString(), raw);
		equal(reference.project(), project, 'project of ${raw}');
		equal(reference.capability(), capability, 'capability of ${raw}');
	}

	static function derives(issue:String, target:String, expected:String):Void {
		final relation = RelationId.derive(IssueId.ofStored(issue), relationTargetOfStored(target));
		equal(relation.toString(), expected, 'depid of ${issue} -> ${target}');
		check(relation.isDerivedFrom(IssueId.ofStored(issue), relationTargetOfStored(target)), '${expected} is derived from its edge');
	}

	static function childNumberText(parsed:Null<HierarchicalIssueId>):String {
		check(parsed != null, "a dotted ID parses");
		final number = parsed.childNumber();
		return number == null ? "null" : Int64.toStr(number);
	}

	static function routeText(route:IssueIdRoute):String {
		return switch route {
			case NoPrefixRoute: "none";
			case CurrentDatabaseRoute: "current";
			case ForeignRoute(path): 'foreign:${path}';
		};
	}

	static function resolutionText(resolution:PartialIssueIdResolution):String {
		return switch resolution {
			case UnmatchedIssueId: "unmatched";
			case ResolvedIssueId(found): 'resolved:${found.toString()}';
			case AmbiguousIssueId(matches): 'ambiguous:${matches.map(match -> match.toString()).join(",")}';
		};
	}

	static function targetText(target:RelationTarget):String {
		return switch target {
			case IssueTarget(issue): 'issue:${issue.toString()}';
			case ExternalTarget(reference): 'external:${reference.toString()}';
		};
	}

	static function id(raw:String):IssueId {
		return switch IssueId.parse(raw) {
			case Parsed(value): value;
			case Rejected(failure): throw 'IssueId.parse(${raw}) refused: ${failureText(failure)}';
		};
	}

	static function prefix(raw:String):IssuePrefix {
		return switch IssuePrefix.parse(raw) {
			case Parsed(value): value;
			case Rejected(failure): throw 'IssuePrefix.parse(${raw}) refused: ${failureText(failure)}';
		};
	}

	static function parsedIssueId(parse:IdentifierParse<IssueId>):String {
		return switch parse {
			case Parsed(value): value.toString();
			case Rejected(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedPrefix(parse:IdentifierParse<IssuePrefix>):String {
		return switch parse {
			case Parsed(value): value.toString();
			case Rejected(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedRevision(parse:IdentifierParse<NativeRevision>):String {
		return switch parse {
			case Parsed(value): value.toString();
			case Rejected(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedDatabase(parse:IdentifierParse<DatabaseName>):String {
		return switch parse {
			case Parsed(value): value.toString();
			case Rejected(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function parsedRemote(parse:IdentifierParse<RemoteName>):String {
		return switch parse {
			case Parsed(value): value.toString();
			case Rejected(failure): 'rejected: ${failureText(failure)}';
		};
	}

	static function failureName<T>(parse:IdentifierParse<T>):String {
		return switch parse {
			case Parsed(_): "parsed";
			case Rejected(RevisionTruncated(_)): "RevisionTruncated";
			case Rejected(RevisionMalformed(_)): "RevisionMalformed";
			case Rejected(failure): failureText(failure);
		};
	}

	static function rejects<T>(parse:IdentifierParse<T>, code:String, text:String, ?pos:haxe.PosInfos):Void {
		switch parse {
			case Parsed(_):
				throw '${pos.fileName}:${pos.lineNumber}: expected a refusal with <${text}>';
			case Rejected(failure):
				failsWith(failure, code, text, pos);
		}
	}

	static function failsWith(failure:Null<IdentifierFailure>, code:String, text:String, ?pos:haxe.PosInfos):Void {
		if (failure == null)
			throw '${pos.fileName}:${pos.lineNumber}: expected a failure with <${text}>';
		equal(diagnosticCodeId(identifierFailureCode(failure)), code, 'code of <${text}>', pos);
		equal(failureText(failure), text, null, pos);
	}

	static function failureText(failure:Null<IdentifierFailure>):String {
		return failure == null ? "null" : causeText(identifierFailureCause(failure, goQuote));
	}

	/** Go's strconv.Quote for the ASCII text of these cases, which upstream's `%q` applies. */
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
