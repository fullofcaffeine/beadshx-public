import beadshx.cli.ServeRules.ERR_DOLT_KILLALL_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_SET_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_START_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_STOP_EMBEDDED;
import beadshx.cli.ServeRules.ERR_DOLT_TEST_EMBEDDED;
import beadshx.cli.ServeRules.ERR_SERVE_EMBEDDED;
import beadshx.cli.ServeRules.ERR_SERVE_READONLY;
import beadshx.cli.ServeRules.buildHostPolicy;
import beadshx.cli.ServeRules.checkProjectStamp;
import beadshx.cli.ServeRules.constantTimeEqualStrings;
import beadshx.cli.ServeRules.decodeCursorToken;
import beadshx.cli.ServeRules.doltKillallHelp;
import beadshx.cli.ServeRules.doltSetHelp;
import beadshx.cli.ServeRules.doltStartHelp;
import beadshx.cli.ServeRules.classifyServeStorageFailure;
import beadshx.cli.ServeRules.doltStopHelp;
import beadshx.cli.ServeRules.doltTestHelp;
import beadshx.cli.ServeRules.encodeCursorToken;
import beadshx.cli.ServeRules.extractBearerCredential;
import beadshx.cli.ServeRules.firstUnknownQueryParam;
import beadshx.cli.ServeRules.hashTokenLinesSha256;
import beadshx.cli.ServeRules.hostOnly;
import beadshx.cli.ServeRules.hostPolicyAllows;
import beadshx.cli.ServeRules.ipEquals;
import beadshx.cli.ServeRules.isJsonContentType;
import beadshx.cli.ServeRules.parseCustomMethodSegment;
import beadshx.cli.ServeRules.parseNumericIp;
import beadshx.cli.ServeRules.parseRawQueryString;
import beadshx.cli.ServeRules.parseTokenLines;
import beadshx.cli.ServeRules.problemAlreadyClaimed;
import beadshx.cli.ServeRules.problemBusy;
import beadshx.cli.ServeRules.problemDbUnavailable;
import beadshx.cli.ServeRules.problemInvalidArgument;
import beadshx.cli.ServeRules.problemNotClaimable;
import beadshx.cli.ServeRules.problemUnauthenticated;
import beadshx.cli.ServeRules.renderContextJson;
import beadshx.cli.ServeRules.renderHealthJson;
import beadshx.cli.ServeRules.renderPostureWarning;
import beadshx.cli.ServeRules.renderServeProblemJson;
import beadshx.cli.ServeRules.serveHelp;
import beadshx.cli.ServeRules.slice1Capabilities;
import beadshx.cli.ServeRules.splitHostPortPure;
import beadshx.cli.ServeRules.validateAllowedHost;
import beadshx.cli.ServeRules.validateAuthPosture;
import beadshx.cli.ServeRules.validateBindAddr;
import beadshx.cli.ServeRules.validateClaimActorProblem;
import beadshx.cli.ServeRules.validateIssuePathId;
import beadshx.cli.ServeRules.verifyBearerTokenAgainstDigests;
import beadshx.cli.TerminalStyles;
import beadshx.cli.commands.DoltServerCommand;
import beadshx.cli.commands.ServeCommand;
import beadshx.store.DoltServerLifecycle;
import beadshx.store.JsonValue;
import beadshx.store.JsonValue.JsonField;
import beadshx.store.JsonValue.ParsedJsonValue;
import beadshx.store.Procid.ProcidVerifyResult;
import beadshx.store.ProxiedControlClient;
import beadshx.store.ProxiedControlClient.ForceStopRecordDecision;
import beadshx.store.ProxiedServerRules.ProxyPidFile;
import beadshx.store.WriteTransportAccess;

private final class PlainTextStyle implements TextStyle {
	public function new() {}

	public function render(text:String):String {
		return text;
	}
}

/**
	Target-neutral `--interp` verification suite for Wave 7 Slice 3
	(`beadshx-m13-03`): `ServeRules`, `ServeCommand`, `DoltServerLifecycle`,
	`ProxiedControlClient`, `WriteTransportAccess`, and `DoltServerCommand`.
**/
final class Main {
	static var assertions = 0;

	/** Runs all Wave 7 Slice 3 pure unit assertions and reports the exact count. */
	public static function main():Void {
		testSplitHostPortAndNumericIp();
		testValidateBindAddr();
		testValidateAuthPosture();
		testValidateAllowedHost();
		testBearerTokensAndTimingSafeCheck();
		testHostPolicyAndDnsRebinding();
		testProjectStampAndCapabilities();
		testClaimActorAndPathAndContentType();
		testCursorAndQueryParsing();
		testServeJsonAndProblemRendering();
		testHelpPagesAndRefusalConstants();
		testDoltServerLifecyclePureRules();
		testProxiedControlClientPureRules();
		testWriteTransportClassification();
		testServeAndDoltServerCommands();
		Sys.println('serve_and_dolt_server --interp tests: PASS ($assertions assertions)');
	}

	static function assertTrue(cond:Bool, label:String):Void {
		assertions++;
		if (!cond)
			throw 'ASSERTION FAILED: $label';
	}

	static function assertEq<T>(actual:T, expected:T, label:String):Void {
		assertions++;
		if (actual != expected)
			throw 'ASSERTION FAILED ($label): expected <$expected>, got <$actual>';
	}

	static function assertContains(haystack:String, needle:String, label:String):Void {
		assertions++;
		if (haystack == null || haystack.indexOf(needle) < 0)
			throw 'ASSERTION FAILED ($label): expected "$haystack" to contain "$needle"';
	}

	static function testSplitHostPortAndNumericIp():Void {
		switch splitHostPortPure("127.0.0.1:8080") {
			case Success(pair):
				assertEq(pair.host, "127.0.0.1", "split ipv4 host");
				assertEq(pair.portStr, "8080", "split ipv4 port");
			case Failure(err):
				throw 'unexpected failure: $err';
		}
		switch splitHostPortPure("[::1]:0") {
			case Success(pair):
				assertEq(pair.host, "::1", "split ipv6 host");
				assertEq(pair.portStr, "0", "split ipv6 port");
			case Failure(err):
				throw 'unexpected failure: $err';
		}
		assertTrue(splitHostPortPure("/tmp/beads.sock").match(Failure(_)), "unix socket rejected");
		assertTrue(splitHostPortPure("127.0.0.1").match(Failure(_)), "missing port rejected");
		assertTrue(splitHostPortPure("::1:8080").match(Failure(_)), "unbracketed ipv6 rejected");
		assertTrue(splitHostPortPure("[::1:8080").match(Failure(_)), "unclosed bracket rejected");

		final v4Loop = parseNumericIp("127.0.0.1");
		assertTrue(v4Loop != null && !v4Loop.isV6 && v4Loop.isLoopback && !v4Loop.isUnspecified, "127.0.0.1");
		final v4AltLoop = parseNumericIp("127.10.20.30");
		assertTrue(v4AltLoop != null && v4AltLoop.isLoopback, "127.10.20.30 loopback");
		final v4Any = parseNumericIp("0.0.0.0");
		assertTrue(v4Any != null && v4Any.isUnspecified && !v4Any.isLoopback, "0.0.0.0 unspecified");
		assertTrue(parseNumericIp("0127.0.0.1") == null, "leading zero ipv4 rejected");
		assertTrue(parseNumericIp("256.0.0.1") == null, "octet >255 rejected");
		assertTrue(parseNumericIp("localhost") == null, "localhost not numeric ip");

		final v6Loop = parseNumericIp("::1");
		final v6LoopFull = parseNumericIp("0:0:0:0:0:0:0:1");
		assertTrue(v6Loop != null && v6Loop.isV6 && v6Loop.isLoopback && !v6Loop.isUnspecified, "::1");
		assertTrue(v6LoopFull != null && ipEquals(v6Loop, v6LoopFull), "::1 canonical equality");
		assertEq(v6LoopFull.canonical, "::1", "::1 RFC5952 formatting");

		final v6Any = parseNumericIp("::");
		assertTrue(v6Any != null && v6Any.isUnspecified && !v6Any.isLoopback, ":: unspecified");
		final v4Mapped = parseNumericIp("::ffff:127.0.0.1");
		assertTrue(v4Mapped != null && v4Mapped.isV6 && !v4Mapped.isLoopback, "::ffff:127.0.0.1 matches Go netip IsLoopback=false");
		assertTrue(parseNumericIp("fe80::1%eth0") == null, "zone id rejected");
	}

	static function testValidateBindAddr():Void {
		switch validateBindAddr("127.0.0.1:0", false) {
			case Success(v):
				assertEq(v.port, 0, "ephemeral port 0 allowed");
				assertEq(v.ip.canonical, "127.0.0.1", "bind canonical ip");
			case Failure(err):
				throw 'unexpected failure: $err';
		}
		assertTrue(validateBindAddr("[::1]:65535", false).match(Success(_)), "ipv6 loopback port 65535 allowed");
		switch validateBindAddr("localhost:8080", false) {
			case Failure(err):
				assertContains(err, "host must be a numeric IP literal, not a name — use 127.0.0.1 rather than localhost", "localhost error wording");
			case Success(_):
				throw "expected localhost refusal";
		}
		switch validateBindAddr("/var/run/bd.sock", false) {
			case Failure(err):
				assertContains(err, "unix sockets are not supported", "unix socket refusal wording");
			case Success(_):
				throw "expected unix socket refusal";
		}
		switch validateBindAddr("127.0.0.1:65536", false) {
			case Failure(err):
				assertContains(err, "port must be a number from 0 to 65535", "port overflow refusal");
			case Success(_):
				throw "expected port overflow refusal";
		}
		switch validateBindAddr("127.0.0.1:-1", false) {
			case Failure(err):
				assertContains(err, "port must be a number from 0 to 65535", "negative port refusal");
			case Success(_):
				throw "expected negative port refusal";
		}
		switch validateBindAddr("0.0.0.0:8080", false) {
			case Failure(err):
				assertContains(err, "binds beyond loopback, which requires --allow-non-loopback", "non-loopback refusal");
			case Success(_):
				throw "expected non-loopback refusal";
		}
		assertTrue(validateBindAddr("0.0.0.0:8080", true).match(Success(_)), "0.0.0.0 allowed with allowNonLoopback");
		assertTrue(validateBindAddr("192.168.1.25:9090", true).match(Success(_)), "LAN ipv4 allowed with allowNonLoopback");
	}

	static function testValidateAuthPosture():Void {
		// All 8 boolean combinations of (allowNonLoopback, hasTokenFile, insecureNoAuth)
		assertTrue(validateAuthPosture(false, false, false).match(Success(_)), "loopback no-auth ok");
		assertTrue(validateAuthPosture(false, true, false).match(Success(_)), "loopback with token file ok");
		switch validateAuthPosture(false, false, true) {
			case Failure(err):
				assertContains(err, "applies only to a bind beyond loopback", "insecure on loopback refused");
			case Success(_):
				throw "expected failure";
		}
		switch validateAuthPosture(false, true, true) {
			case Failure(err):
				assertContains(err, "contradicts --auth-token-file", "contradictory flags refused");
			case Success(_):
				throw "expected failure";
		}
		switch validateAuthPosture(true, false, false) {
			case Failure(err):
				assertContains(err, "--allow-non-loopback requires --auth-token-file", "non-loopback without auth refused");
			case Success(_):
				throw "expected failure";
		}
		assertTrue(validateAuthPosture(true, true, false).match(Success(_)), "non-loopback with token file ok");
		assertTrue(validateAuthPosture(true, false, true).match(Success(_)), "non-loopback with insecure-no-auth ok");
		switch validateAuthPosture(true, true, true) {
			case Failure(err):
				assertContains(err, "contradicts --auth-token-file", "non-loopback both token+insecure refused");
			case Success(_):
				throw "expected failure";
		}
	}

	static function testValidateAllowedHost():Void {
		assertTrue(validateAllowedHost("bd-myproject.beads.svc.cluster.local").match(Success(_)), "service DNS name allowed");
		assertTrue(validateAllowedHost("10.0.0.5").match(Success(_)), "ipv4 allowed");
		assertTrue(validateAllowedHost("2001:db8::1").match(Success(_)), "bare ipv6 allowed");
		assertTrue(validateAllowedHost("[2001:db8::1]").match(Success(_)), "bracketed ipv6 allowed");
		switch validateAllowedHost("   ") {
			case Failure(err):
				assertContains(err, "--allowed-host is empty", "empty allowed-host");
			case Success(_):
				throw "expected empty refusal";
		}
		switch validateAllowedHost("bad host.local") {
			case Failure(err):
				assertContains(err, "contains whitespace", "whitespace allowed-host");
			case Success(_):
				throw "expected whitespace refusal";
		}
		switch validateAllowedHost("http://example.com") {
			case Failure(err):
				assertContains(err, "looks like a URL", "URL scheme refused");
			case Success(_):
				throw "expected url refusal";
		}
		switch validateAllowedHost("user@example.com") {
			case Failure(err):
				assertContains(err, "looks like a URL", "userinfo @ refused");
			case Success(_):
				throw "expected @ refusal";
		}
		switch validateAllowedHost("service.local:8080") {
			case Failure(err):
				assertContains(err, "carries a port", "port in allowed-host refused");
			case Success(_):
				throw "expected port refusal";
		}
	}

	static function testBearerTokensAndTimingSafeCheck():Void {
		final content = "\n  alpha-token \r\n#hash-prefixed-token\n\n  beta-token\n";
		final lines = parseTokenLines(content);
		assertEq(lines.length, 3, "three non-empty lines parsed");
		assertEq(lines[0], "alpha-token", "first line trimmed");
		assertEq(lines[1], "#hash-prefixed-token", "leading # preserved as token");
		assertEq(lines[2], "beta-token", "third line trimmed");

		final digests = hashTokenLinesSha256(content);
		assertEq(digests.length, 3, "three sha256 digests");
		assertEq(digests[0].length, 64, "sha256 hex length");
		assertTrue(verifyBearerTokenAgainstDigests("alpha-token", digests), "matches first token");
		assertTrue(verifyBearerTokenAgainstDigests("#hash-prefixed-token", digests), "matches # token");
		assertTrue(verifyBearerTokenAgainstDigests("beta-token", digests), "matches rotated token");
		assertTrue(!verifyBearerTokenAgainstDigests("gamma-token", digests), "rejects unknown token");
		assertTrue(!verifyBearerTokenAgainstDigests("", digests), "rejects empty token");
		assertTrue(!verifyBearerTokenAgainstDigests("alpha-token", []), "rejects empty digest list");

		assertTrue(constantTimeEqualStrings("abcdef", "abcdef"), "ct eq true");
		assertTrue(!constantTimeEqualStrings("abcdef", "abcdeg"), "ct eq diff last byte");
		assertTrue(!constantTimeEqualStrings("abc", "abcd"), "ct eq diff length");

		assertEq(extractBearerCredential("Bearer my-secret"), "my-secret", "standard Bearer");
		assertEq(extractBearerCredential("bearer my-secret"), "my-secret", "lowercase bearer");
		assertTrue(extractBearerCredential("Basic abc") == null, "Basic rejected");
		assertTrue(extractBearerCredential("Bearer ") == null, "empty Bearer rejected");
		assertTrue(extractBearerCredential("Bearer a b") == null, "space in credential rejected");
		assertTrue(extractBearerCredential("") == null, "empty header rejected");
	}

	static function testHostPolicyAndDnsRebinding():Void {
		assertEq(hostOnly("LocalHost:8080"), "localhost", "hostOnly strips port and lowercases");
		assertEq(hostOnly("[::1]:9090"), "::1", "hostOnly strips ipv6 brackets and port");
		assertEq(hostOnly("[2001:DB8::1]"), "2001:db8::1", "hostOnly strips ipv6 brackets without port");

		final bindLoop = switch validateBindAddr("127.0.0.2:8080", false) {
			case Success(v): v;
			case Failure(e): throw e;
		};
		final policyLoop = buildHostPolicy(bindLoop, ["bd.svc.cluster.local"]);
		assertTrue(hostPolicyAllows(policyLoop, "127.0.0.1:8080"), "127.0.0.1 allowed");
		assertTrue(hostPolicyAllows(policyLoop, "[::1]:8080"), "::1 allowed");
		assertTrue(hostPolicyAllows(policyLoop, "localhost:8080"), "localhost allowed");
		assertTrue(hostPolicyAllows(policyLoop, "127.0.0.2:8080"), "bind alt loopback allowed");
		assertTrue(hostPolicyAllows(policyLoop, "BD.SVC.CLUSTER.LOCAL:80"), "allowed-host case-insensitive exact match");
		assertTrue(!hostPolicyAllows(policyLoop, "sub.bd.svc.cluster.local"), "no wildcard subdomain matching");
		assertTrue(!hostPolicyAllows(policyLoop, "evil.example:8080"), "DNS rebinding host rejected");
		assertTrue(!hostPolicyAllows(policyLoop, "10.0.0.5:8080"), "unlisted IP rejected on specific bind");

		final bindAny = switch validateBindAddr("0.0.0.0:8080", true) {
			case Success(v): v;
			case Failure(e): throw e;
		};
		final policyAny = buildHostPolicy(bindAny, []);
		assertTrue(policyAny.allowAnyIp, "0.0.0.0 enables any-ip");
		assertContains(policyAny.label, "any-ip", "label includes any-ip");
		assertTrue(hostPolicyAllows(policyAny, "10.20.30.40:8080"), "wildcard bind allows any numeric IP");
		assertTrue(!hostPolicyAllows(policyAny, "attacker.example:8080"), "wildcard bind still blocks unknown DNS name");
	}

	static function testProjectStampAndCapabilities():Void {
		assertTrue(checkProjectStamp("", "proj-1", "req-1").match(ProjectStampAllowed), "absent Bd-Project-Id allowed");
		assertTrue(checkProjectStamp("proj-1", "proj-1", "req-1").match(ProjectStampAllowed), "matching Bd-Project-Id allowed");
		switch checkProjectStamp("proj-other", "proj-1", "req-42") {
			case ProjectStampRejected(problem):
				assertEq(problem.status, 400, "mismatch status 400");
				assertEq(problem.code, "invalid_argument", "mismatch code");
				assertEq(problem.param, "Bd-Project-Id", "mismatch param");
				assertEq(problem.reason, "project_mismatch", "mismatch reason");
				assertEq(problem.serverProjectId, "proj-1", "mismatch server_project_id");
				assertContains(problem.detail, 'project "proj-other"', "mismatch detail");
			case ProjectStampAllowed:
				throw "expected project mismatch";
		}
		assertTrue(checkProjectStamp("proj-any", "", "req-2").match(ProjectStampRejected(_)), "non-empty stamp rejected when server has no project id");

		final caps = slice1Capabilities();
		assertEq(caps.length, 5, "Slice 1 advertises exactly 5 capabilities");
		assertEq(caps.join(","), "issues.claim,issues.get,issues.list,project.enforce,ready.list", "exact sorted capabilities array");
	}

	static function testClaimActorAndPathAndContentType():Void {
		final ok = validateClaimActorProblem("  worker-7  ", "r1");
		assertTrue(ok.problem == null, "valid actor accepted");
		assertEq(ok.trimmed, "worker-7", "actor trimmed");

		final empty = validateClaimActorProblem("   \t ", "r1");
		assertTrue(empty.problem != null, "whitespace actor rejected");
		assertEq(empty.problem.detail, "`actor` is empty after trimming", "empty actor detail");

		final longAscii = [for (_ in 0...257) "a"].join("");
		final tooLong = validateClaimActorProblem(longAscii, "r1");
		assertTrue(tooLong.problem != null, ">256 byte actor rejected");
		assertContains(tooLong.problem.detail, "257 bytes; the limit is 256", "byte limit detail");

		final exact256Ascii = [for (_ in 0...256) "a"].join("");
		final tooManyChars = validateClaimActorProblem(exact256Ascii, "r1");
		assertTrue(tooManyChars.problem != null, "256-char actor hits VARCHAR(255) cap");
		assertContains(tooManyChars.problem.detail, "256 characters; storage holds at most 255", "char limit detail");

		final withNewline = validateClaimActorProblem("alice\nbd: forged", "r1");
		assertTrue(withNewline.problem != null
			&& withNewline.problem.detail == "`actor` must not contain control characters", "C0 newline rejected");
		final withNel = validateClaimActorProblem("alice\u0085mallory", "r1");
		assertTrue(withNel.problem != null, "C1 NEL U+0085 rejected");
		final withLineSep = validateClaimActorProblem("alice\u2028mallory", "r1");
		assertTrue(withLineSep.problem != null, "U+2028 line separator rejected");

		assertTrue(validateIssuePathId("bd-123"), "normal issue id valid");
		assertTrue(!validateIssuePathId(""), "empty issue id invalid");
		assertTrue(!validateIssuePathId("bd-1\n2"), "control char in id invalid");
		assertTrue(!validateIssuePathId(exact256Ascii), "256-char id invalid");

		assertTrue(parseCustomMethodSegment("bd-42:claim").match(CustomMethodClaim("bd-42")), ":claim parsed");
		assertTrue(parseCustomMethodSegment(":claim").match(CustomMethodUnrouted), "empty id :claim unrouted");
		assertTrue(parseCustomMethodSegment("bd-42:close").match(CustomMethodUnrouted), "unimplemented suffix unrouted in Slice 1");
		assertTrue(parseCustomMethodSegment(exact256Ascii + ":claim").match(CustomMethodInvalidId), "overlong id :claim -> invalid id 404");

		assertTrue(isJsonContentType("application/json"), "plain application/json");
		assertTrue(isJsonContentType("Application/JSON; charset=utf-8"), "case + charset json");
		assertTrue(!isJsonContentType("text/plain"), "text/plain rejected");
		assertTrue(!isJsonContentType("application/x-www-form-urlencoded"), "form content-type rejected");
		assertTrue(!isJsonContentType(""), "empty content-type rejected");
	}

	static function testCursorAndQueryParsing():Void {
		final tok = encodeCursorToken("2026-04-01T12:00:00Z", "bd-99");
		assertTrue(StringTools.startsWith(tok, "v1."), "cursor starts with v1.");
		final dec = decodeCursorToken(tok);
		assertTrue(dec != null, "cursor round-trip decodes");
		assertEq(dec.createdAt, "2026-04-01T12:00:00Z", "cursor timestamp");
		assertEq(dec.id, "bd-99", "cursor id");
		assertTrue(decodeCursorToken("v2." + tok.substr(3)) == null, "wrong cursor version rejected");
		assertTrue(decodeCursorToken("v1.!!!invalid!!!") == null, "bad base64 cursor rejected");
		assertTrue(decodeCursorToken("") == null, "empty cursor rejected");

		final q = parseRawQueryString("status=open&label=a+b&label=c%2Fd&z=1&a=2");
		assertEq(q.get("status")[0], "open", "query status");
		assertEq(q.get("label").length, 2, "repeated query param");
		assertEq(q.get("label")[0], "a b", "+ decoded to space");
		assertEq(q.get("label")[1], "c/d", "%2F decoded");
		assertEq(firstUnknownQueryParam(q, ["status", "label"]), "a", "deterministic lexicographically first unknown param");
		assertTrue(firstUnknownQueryParam(q, ["status", "label", "a", "z"]) == null, "all params known");

		final qEmptyKey = parseRawQueryString("=1");
		assertEq(firstUnknownQueryParam(qEmptyKey, []), "", "empty key ?=1 reported as empty string");
	}

	static function testServeJsonAndProblemRendering():Void {
		assertEq(renderHealthJson(), '{"status":"ok"}\n', "health json");
		final ctxJson = renderContextJson({
			bdVersion: "1.2.1",
			backend: "dolt",
			doltMode: "server",
			database: "beads",
			beadsDir: "/repo/.beads",
			repoRoot: "/repo",
			projectId: "p-1",
			schemaVersion: 1,
			capabilities: slice1Capabilities()
		});
		final ctxObj = parseObj(ctxJson);
		assertEq(jsonStr(ctxObj, "api_version"), "v0", "context api_version");
		assertEq(jsonInt(ctxObj, "schema_version"), 1, "context schema_version");
		assertEq(jsonStr(ctxObj, "project_id"), "p-1", "context project_id");
		assertEq(jsonArr(ctxObj, "capabilities").length, 5, "context capabilities count");

		final unauth = problemUnauthenticated("req-u");
		assertEq(unauth.wwwAuthenticate, "Bearer", "401 WWW-Authenticate");
		final unauthObj = parseObj(renderServeProblemJson(unauth));
		assertEq(jsonInt(unauthObj, "status"), 401, "401 status");
		assertEq(jsonStr(unauthObj, "code"), "unauthenticated", "401 code");
		assertEq(jsonStr(unauthObj, "detail"), "missing or invalid bearer token", "401 detail");

		final busy = problemBusy("req-b");
		assertEq(busy.retryAfterSeconds, 1, "503 busy Retry-After");
		final dbDown = problemDbUnavailable("req-d");
		assertEq(dbDown.retryAfterSeconds, 5, "503 db_unavailable Retry-After");

		final claimed = problemAlreadyClaimed("alice", "req-c", "in_progress");
		final claimedJson = renderServeProblemJson(claimed);
		final claimedObj = parseObj(claimedJson);
		assertEq(jsonInt(claimedObj, "status"), 409, "409 status");
		assertEq(jsonStr(claimedObj, "code"), "already_claimed", "409 code");
		assertEq(jsonStr(claimedObj, "detail"), "issue is claimed by another actor", "409 already_claimed static detail");
		assertEq(jsonStr(claimedObj, "assignee"), "alice", "409 assignee");
		assertEq(jsonStr(claimedObj, "issue_status"), "in_progress", "409 issue_status");

		final notClaimable = problemNotClaimable("closed", "req-nc");
		final notClaimableObj = parseObj(renderServeProblemJson(notClaimable));
		assertEq(jsonInt(notClaimableObj, "status"), 409, "409 not_claimable status");
		assertEq(jsonStr(notClaimableObj, "code"), "not_claimable", "409 not_claimable code");
		assertEq(jsonStr(notClaimableObj, "detail"), "issue is not in a claimable state", "409 not_claimable static detail");
		assertEq(jsonStr(notClaimableObj, "issue_status"), "closed", "409 not_claimable issue_status");

		// [P2-1] 5xx storage error classification matches upstream internal/httpapi/problem.go.
		final canceledProb = classifyServeStorageFailure("context canceled", "req-cancel");
		assertEq(canceledProb.status, 500, "context canceled -> 500");
		assertEq(canceledProb.code, "internal", "context canceled -> internal");
		final deadlineProb = classifyServeStorageFailure("context deadline exceeded", "req-dl");
		assertEq(deadlineProb.status, 500, "context deadline exceeded -> 500");
		assertEq(deadlineProb.code, "internal", "context deadline exceeded -> internal");
		final deadlockProb = classifyServeStorageFailure("Error 1213 (40001): Deadlock found when trying to get lock", "req-ser");
		assertEq(deadlockProb.status, 503, "deadlock -> 503");
		assertEq(deadlockProb.code, "busy", "deadlock -> busy");
		assertEq(deadlockProb.retryAfterSeconds, 5, "deadlock -> Retry-After 5");
		final lockWaitProb = classifyServeStorageFailure("Error 1205: Lock wait timeout exceeded", "req-lw");
		assertEq(lockWaitProb.status, 503, "lock wait -> 503");
		assertEq(lockWaitProb.code, "busy", "lock wait -> busy");
		assertEq(lockWaitProb.retryAfterSeconds, 5, "lock wait -> Retry-After 5");
		final connRefusedProb = classifyServeStorageFailure("dial tcp 127.0.0.1:3307: connect: connection refused", "req-conn");
		assertEq(connRefusedProb.status, 503, "connection refused -> 503");
		assertEq(connRefusedProb.code, "db_unavailable", "connection refused -> db_unavailable");
		assertEq(connRefusedProb.retryAfterSeconds, 5, "connection refused -> Retry-After 5");
		final syntaxProb = classifyServeStorageFailure("Error 1064: You have an error in your SQL syntax", "req-sql");
		assertEq(syntaxProb.status, 500, "non-connectivity SQL error -> 500");
		assertEq(syntaxProb.code, "internal", "non-connectivity SQL error -> internal");

		// [P2-1] Go encoding/json HTML escaping in problem+json and context JSON.
		final htmlProb = problemInvalidArgument("q<1>&", "invalid_value", "a < b & c > d", "req-html");
		final htmlProbJson = renderServeProblemJson(htmlProb);
		assertContains(htmlProbJson, "\\u003c", "problem+json escapes <");
		assertContains(htmlProbJson, "\\u003e", "problem+json escapes >");
		assertContains(htmlProbJson, "\\u0026", "problem+json escapes &");
		final htmlCtxJson = renderContextJson({
			schemaVersion: 1,
			capabilities: slice1Capabilities(),
			bdVersion: "1.2.1",
			backend: "dolt",
			doltMode: "server",
			database: "db<1>&2",
			beadsDir: "/tmp/.beads",
			repoRoot: "/tmp",
			projectId: "p<1>"
		});
		assertContains(htmlCtxJson, "db\\u003c1\\u003e\\u00262", "context JSON escapes HTML chars");

		assertTrue(renderPostureWarning("127.0.0.1:8080", false, false, false) == null, "loopback has no warning");
		assertContains(renderPostureWarning("0.0.0.0:8080", true, true, false), "NO TLS", "non-loopback bearer warning");
		assertContains(renderPostureWarning("0.0.0.0:8080", true, false, true), "--insecure-no-auth binds 0.0.0.0:8080 beyond loopback",
			"non-loopback insecure warning");
	}

	static function testHelpPagesAndRefusalConstants():Void {
		assertEq(ERR_SERVE_EMBEDDED,
			'operation "serve" not supported by the embedded-dolt backend: bd serve requires a Dolt SQL server; this workspace uses embedded Dolt',
			"exact serve embedded refusal");
		assertContains(ERR_SERVE_READONLY, "bd serve is unavailable under strict readonly (--readonly, or readonly in config)", "exact serve readonly refusal");
		assertEq(ERR_DOLT_START_EMBEDDED, "'bd dolt start' is not supported in embedded mode (no Dolt server)", "dolt start embedded");
		assertEq(ERR_DOLT_STOP_EMBEDDED, "'bd dolt stop' is not supported in embedded mode (no Dolt server)", "dolt stop embedded");
		assertEq(ERR_DOLT_TEST_EMBEDDED, "'bd dolt test' is not supported in embedded mode (no Dolt server)", "dolt test embedded");
		assertEq(ERR_DOLT_SET_EMBEDDED, "'bd dolt set' is not supported in embedded mode (no Dolt server)", "dolt set embedded");
		assertEq(ERR_DOLT_KILLALL_EMBEDDED, "'bd dolt killall' is not supported in embedded mode (no Dolt server)", "dolt killall embedded");

		final gf = "Global Flags:\n      --json   Output in JSON format\n";
		assertContains(serveHelp(gf), "bd serve [flags]", "serveHelp usage");
		assertContains(serveHelp(gf), "--allow-non-loopback", "serveHelp flags");
		assertContains(doltStartHelp(gf), "bd dolt start [flags]", "doltStartHelp usage");
		assertContains(doltStopHelp(gf), "bd dolt stop [flags]", "doltStopHelp usage");
		assertContains(doltStopHelp(gf), "--force", "doltStopHelp force flag");
		assertContains(doltTestHelp(gf), "bd dolt test [flags]", "doltTestHelp usage");
		assertContains(doltSetHelp(gf), "bd dolt set <key> <value> [flags]", "doltSetHelp usage");
		assertContains(doltSetHelp(gf), "--update-config", "doltSetHelp update-config flag");
		assertContains(doltKillallHelp(gf), "bd dolt killall [flags]", "doltKillallHelp usage");
	}

	static function testDoltServerLifecyclePureRules():Void {
		final isAbs = (p:String) -> StringTools.startsWith(p, "/");
		// GH#3545 host ownership checks
		assertTrue(DoltServerLifecycle.validateStartHostOwnership("127.0.0.1", false) == null, "start local 127.0.0.1");
		assertTrue(DoltServerLifecycle.validateStartHostOwnership("localhost", false) == null, "start localhost");
		assertTrue(DoltServerLifecycle.validateStartHostOwnership("::1", false) == null, "start ::1");
		assertTrue(DoltServerLifecycle.validateStartHostOwnership("db.remote.internal", true) == null, "start proxied bypasses remote check");
		assertContains(DoltServerLifecycle.validateStartHostOwnership("192.168.1.50", false),
			"the configured Dolt server host is remote (192.168.1.50); 'bd dolt start' only manages a local server.", "start remote host refused");
		assertContains(DoltServerLifecycle.validateStopHostOwnership("db.remote.internal", false),
			"the configured Dolt server host is remote (db.remote.internal); 'bd dolt stop' only manages a local server.", "stop remote host refused");

		// dolt set key/value validation
		switch DoltServerLifecycle.validateDoltSetKeyValue("mode", "embedded", true, "beads", isAbs) {
			case DoltSetInvalid(msg):
				assertEq(msg, "mode is not yet configurable; embedded mode is coming soon", "mode refusal");
			case _:
				throw "expected mode refusal";
		}
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("database", "", true, "beads", isAbs).match(DoltSetInvalid("database name cannot be empty")),
			"empty database refused");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("database", "myproj", true, "beads", isAbs)
			.match(DoltSetValid("dolt.database", "myproj", false, null)),
			"valid database");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("host", "", true, "beads", isAbs).match(DoltSetInvalid("host cannot be empty")),
			"empty host refused");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("host", "10.0.0.9", true, "beads", isAbs)
			.match(DoltSetValid("dolt.host", "10.0.0.9", false, null)),
			"valid host");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("port", "0", true, "beads", isAbs)
			.match(DoltSetInvalid("port must be a valid port number (1-65535)")),
			"port 0 refused");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("port", "70000", true, "beads", isAbs)
			.match(DoltSetInvalid("port must be a valid port number (1-65535)")),
			"port 70000 refused");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("port", "3307", true, "beads", isAbs).match(DoltSetValid("dolt.port", "3307", false, null)),
			"valid port");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("socket", "", true, "beads", isAbs).match(DoltSetValid("dolt.socket", "", false, null)),
			"empty socket clears");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("user", "", true, "beads", isAbs).match(DoltSetInvalid("user cannot be empty")),
			"empty user refused");
		switch DoltServerLifecycle.validateDoltSetKeyValue("data-dir", "/abs/dolt", true, "mydb", isAbs) {
			case DoltSetSilentStderr(stderr):
				assertContains(stderr, "setting data-dir in server mode is not supported (GH#2438)", "GH#2438 server-mode refusal");
				assertContains(stderr, "'mydb'", "GH#2438 names current database");
			case _:
				throw "expected GH#2438 silent stderr";
		}
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("data-dir", "relative/dir", false, "mydb", isAbs)
			.match(DoltSetInvalid("data-dir must be an absolute path")),
			"relative data-dir refused");
		switch DoltServerLifecycle.validateDoltSetKeyValue("data-dir", "/var/lib/dolt", false, "mydb", isAbs) {
			case DoltSetValid("dolt.data-dir", "/var/lib/dolt", false, note):
				assertContains(note, "export BEADS_DOLT_DATA_DIR=/var/lib/dolt", "GH#2251 persistence note");
			case _:
				throw "expected valid abs data-dir with note";
		}
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("shared-server", "TRUE", true, "beads", isAbs)
			.match(DoltSetValid("dolt.shared-server", "true", true, null)),
			"shared-server normalized lowercase");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("shared-server", "maybe", true, "beads", isAbs)
			.match(DoltSetInvalid("shared-server must be 'true' or 'false'")),
			"invalid shared-server");
		switch DoltServerLifecycle.validateDoltSetKeyValue("password", "secret", true, "beads", isAbs) {
			case DoltSetSilentStderr(stderr):
				assertContains(stderr, "unknown key 'password'", "password rejected as unknown key");
				assertContains(stderr, "Valid keys: database, host, port, socket, user, data-dir, shared-server", "lists valid keys");
			case _:
				throw "expected unknown key stderr";
		}

		// Metadata mutation + JSON rendering + audit log
		final meta = new Map<String, String>();
		meta.set("backend", "dolt");
		meta.set("dolt_mode", "server");
		final updated = DoltServerLifecycle.applyDoltSetToMetadata(meta, "port", "3308");
		assertEq(updated.get("dolt_server_port"), "3308", "metadata port updated");
		final renderedMeta = DoltServerLifecycle.renderMetadataJsonFromFields(updated);
		final metaObj = parseObj(renderedMeta);
		assertEq(jsonStr(metaObj, "database"), "beads.db", "default database preserved when absent");
		assertEq(jsonInt(metaObj, "dolt_server_port"), 3308, "metadata port serialized as int");

		// [P0-1] Shared configfile.Config serializer/patcher: all 4 ints, both bools, omitempty,
		// unknown top-level key preservation, struct field order, HTML escaping, and fail-closed on corrupt JSON.
		final richExisting = '{\n' + '  "database": "dolt",\n' + '  "backend": "dolt",\n' + '  "deletions_retention_days": 7,\n'
			+ '  "dolt_mode": "server",\n' + '  "dolt_server_host": "127.0.0.1",\n' + '  "dolt_server_port": 3307,\n' + '  "dolt_server_tls": true,\n'
			+ '  "dolt_remotesapi_port": 8080,\n' + '  "dolt_team_server": false,\n' + '  "stale_closed_issues_days": 30,\n'
			+ '  "custom_tag": "a < b & c > d",\n' + '  "custom_nested": {"keep": true, "n": 42}\n' + '}';
		switch DoltServerLifecycle.patchMetadataJsonForSet(richExisting, "port", "3309", isAbs) {
			case Failure(err):
				throw 'unexpected patch failure: $err';
			case Success(patched):
				final obj = parseObj(patched);
				assertEq(jsonStr(obj, "database"), "dolt", "patched database kept");
				assertEq(jsonInt(obj, "deletions_retention_days"), 7, "deletions_retention_days serialized as JSON number");
				assertEq(jsonInt(obj, "dolt_server_port"), 3309, "dolt_server_port updated as JSON number");
				assertEq(jsonInt(obj, "dolt_remotesapi_port"), 8080, "dolt_remotesapi_port preserved as JSON number");
				assertEq(jsonInt(obj, "stale_closed_issues_days"), 30, "stale_closed_issues_days preserved as JSON number");
				assertEq(jsonBool(obj, "dolt_server_tls"), true, "dolt_server_tls true preserved as JSON bool");
				assertTrue(JsonValue.objectField(obj, "dolt_team_server") == null, "dolt_team_server false omitted (omitempty)");
				assertEq(jsonStr(obj, "custom_tag"), "a < b & c > d", "unknown string key preserved");
				assertContains(patched, '"custom_tag": "a \\u003c b \\u0026 c \\u003e d"', "Go HTML escaping applied");
				final nested = jsonObj(obj, "custom_nested");
				assertEq(jsonBool(nested, "keep"), true, "unknown nested object bool preserved");
				assertEq(jsonInt(nested, "n"), 42, "unknown nested object int preserved");
				assertTrue(patched.indexOf('"database"') < patched.indexOf('"backend"'), "struct field order: database < backend");
				assertTrue(patched.indexOf('"dolt_server_port"') < patched.indexOf('"dolt_remotesapi_port"'),
					"struct field order: dolt_server_port < dolt_remotesapi_port");
				assertTrue(patched.indexOf('"dolt_remotesapi_port"') < patched.indexOf('"stale_closed_issues_days"'),
					"struct field order: dolt_remotesapi_port < stale_closed_issues_days");
		}

		// Zero ints and false bools omitted (omitempty); absent metadata synthesizes default database.
		switch DoltServerLifecycle.patchMetadataJsonForSet(null, "host", "127.0.0.1", isAbs) {
			case Failure(err):
				throw 'unexpected absent metadata patch failure: $err';
			case Success(created):
				final obj = parseObj(created);
				assertEq(jsonStr(obj, "database"), "beads.db", "absent metadata synthesizes beads.db default");
				assertEq(jsonStr(obj, "dolt_server_host"), "127.0.0.1", "absent metadata sets host");
				assertTrue(JsonValue.objectField(obj, "dolt_server_port") == null, "zero dolt_server_port omitted");
				assertTrue(JsonValue.objectField(obj, "stale_closed_issues_days") == null, "zero stale_closed_issues_days omitted");
				assertTrue(JsonValue.objectField(obj, "dolt_remotesapi_port") == null, "zero dolt_remotesapi_port omitted");
				assertTrue(JsonValue.objectField(obj, "dolt_server_tls") == null, "false dolt_server_tls omitted");
		}

		final zeroFields = new Map<String, String>();
		zeroFields.set("database", "dolt");
		zeroFields.set("deletions_retention_days", "0");
		zeroFields.set("dolt_server_port", "0");
		zeroFields.set("dolt_remotesapi_port", "0");
		zeroFields.set("stale_closed_issues_days", "0");
		zeroFields.set("dolt_server_tls", "false");
		zeroFields.set("dolt_team_server", "false");
		zeroFields.set("z_extra", "last");
		zeroFields.set("a_extra", "first");
		final zeroRendered = DoltServerLifecycle.renderMetadataJsonFromFields(zeroFields);
		final zeroObj = parseObj(zeroRendered);
		assertTrue(JsonValue.objectField(zeroObj, "deletions_retention_days") == null, "render omits zero deletions_retention_days");
		assertTrue(JsonValue.objectField(zeroObj, "dolt_server_port") == null, "render omits zero dolt_server_port");
		assertTrue(JsonValue.objectField(zeroObj, "dolt_remotesapi_port") == null, "render omits zero dolt_remotesapi_port");
		assertTrue(JsonValue.objectField(zeroObj, "stale_closed_issues_days") == null, "render omits zero stale_closed_issues_days");
		assertTrue(JsonValue.objectField(zeroObj, "dolt_server_tls") == null, "render omits false dolt_server_tls");
		assertTrue(JsonValue.objectField(zeroObj, "dolt_team_server") == null, "render omits false dolt_team_server");
		assertTrue(zeroRendered.indexOf('"a_extra"') < zeroRendered.indexOf('"z_extra"'), "extra keys sorted in ascending order");

		// Unicode line/paragraph separator escaping (\u2028 / \u2029).
		final sepFields = new Map<String, String>();
		sepFields.set("database", "a" + String.fromCharCode(0x2028) + "b" + String.fromCharCode(0x2029) + "c");
		final sepRendered = DoltServerLifecycle.renderMetadataJsonFromFields(sepFields);
		assertContains(sepRendered, "\\u2028", "U+2028 escaped");
		assertContains(sepRendered, "\\u2029", "U+2029 escaped");

		// Fail-closed refusal on corrupt or wrong-typed metadata.json.
		assertTrue(DoltServerLifecycle.patchMetadataJsonForSet("{corrupt", "port", "3308", isAbs).match(Failure(_)), "corrupt metadata.json fails closed");
		assertTrue(DoltServerLifecycle.patchMetadataJsonForSet("[]", "port", "3308", isAbs).match(Failure(_)), "non-object metadata.json fails closed");
		assertTrue(DoltServerLifecycle.patchMetadataJsonForSet('{"database":"dolt","dolt_server_port":"bad"}', "host", "127.0.0.1", isAbs).match(Failure(_)),
			"wrong-typed metadata.json fails closed");

		final auditLine = DoltServerLifecycle.formatDoltConfigAuditEntry("2026-04-01T00:00:00Z", "alice\ninjected", "port", "3308\r\nforged", "/repo/.beads");
		assertContains(auditLine, "2026-04-01T00:00:00Z", "audit timestamp");
		assertContains(auditLine, "actor=alice", "audit actor");
		assertContains(auditLine, "key=port", "audit key");
		assertTrue(auditLine.indexOf("\n") == auditLine.length - 1 && auditLine.indexOf("\r") < 0, "audit entry strips embedded CR/LF");
		assertTrue(DoltServerLifecycle.validateStartMode(true) != null, "proxied mode start refused");
		assertTrue(DoltServerLifecycle.validateStartMode(false) == null, "direct mode start allowed");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("host", "-evil", true, "beads", isAbs).match(DoltSetInvalid(_)), "leading-dash host rejected");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("user", "-u", true, "beads", isAbs).match(DoltSetInvalid(_)), "leading-dash user rejected");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("socket", "--flag", true, "beads", isAbs).match(DoltSetInvalid(_)),
			"leading-dash socket rejected");
		assertTrue(DoltServerLifecycle.validateDoltSetKeyValue("database", "bad;db", true, "beads", isAbs).match(DoltSetInvalid(_)),
			"invalid SQL database name rejected");

		// Process table parsing & orphan PID selection ([P1-3] exact subcommand matching)
		final psOut = [
			"    1 S  dolt sql-server -H 127.0.0.1 -P 3307",
			"  101 S  dolt sql-server -H 127.0.0.1 -P 3307",
			"  150 S  grep dolt sql-server -H 127.0.0.1",
			"  202 Z  dolt sql-server -H 127.0.0.1 -P 3308",
			"  250 X  dolt sql-server -H 127.0.0.1 -P 3308",
			"  303 S  dolt status",
			"  310 S  dolt commit -m \"fix sql-server config\"",
			"  311 S  dolt sql -q \"SELECT 'sql-server'\"",
			"  312 S  dolt --data-dir sql-server commit -m \"init\"",
			"  313 S  dolt -u root sql -q \"SELECT 'sql-server'\"",
			"  404 S+ /usr/local/bin/dolt sql-server -H 127.0.0.1 -P 3309",
			"  505 S  dolt --prof cpu --prof-path /tmp/prof sql-server -H 127.0.0.1 -P 3310",
			"  606 S  dolt --data-dir /var/dolt --config /etc/dolt.yaml -u root -p secret --no-tls sql-server",
			"  707 S  dolt --data-dir=/var/dolt -- sql-server -P 3311"
		].join("\n");
		final pids = DoltServerLifecycle.parseDoltProcessPids(psOut);
		assertEq(pids.length, 5, "matches only real dolt sql-server subcommands (with or without top-level flags)");
		assertEq(pids[0], 101, "plain dolt sql-server pid");
		assertEq(pids[1], 404, "absolute path dolt sql-server pid");
		assertEq(pids[2], 505, "top-level --prof/--prof-path dolt sql-server pid");
		assertEq(pids[3], 606, "top-level --data-dir/--config/-u/-p/--no-tls dolt sql-server pid");
		assertEq(pids[4], 707, "top-level --flag=val and -- dolt sql-server pid");

		final orphans = DoltServerLifecycle.selectOrphanDoltPids([101, 404, 505, 606], 505, 101, pid -> pid == 404);
		assertEq(orphans.length, 1, "only orphan in owned dir selected");
		assertEq(orphans[0], 404, "orphan pid 404");

		final args = DoltServerLifecycle.buildDoltServerArgs("127.0.0.1", 3307, true, "/tmp/prof");
		assertEq(args.join(" "), "sql-server -H 127.0.0.1 -P 3307 --loglevel=debug --prof cpu --prof-path /tmp/prof", "debug args");
		assertEq(DoltServerLifecycle.parsePidFileText(" 4242 \n"), 4242, "parsePidFileText");
		assertEq(DoltServerLifecycle.parsePortFileText("3307\n"), 3307, "parsePortFileText");
		assertTrue(DoltServerLifecycle.lsofOutputMatchesDir("p404\nfcwd\nn/repo/.beads/dolt\n", "/repo/.beads/dolt"), "lsof cwd match");
		assertTrue(!DoltServerLifecycle.lsofOutputMatchesDir("p404\nfcwd\nn/other/.beads/dolt\n", "/repo/.beads/dolt"), "lsof other repo preserved");
		assertTrue(DoltServerLifecycle.portSourceLabels().length >= 3, "port source labels non-empty");
	}

	static function testProxiedControlClientPureRules():Void {
		assertTrue(ProxiedControlClient.canForceStopUnverified(ProxiedUnverifiable("legacy pidfile")), "unverifiable is force-stop eligible");
		assertTrue(!ProxiedControlClient.canForceStopUnverified(ProxiedStopped), "stopped not force-stop eligible");
		assertTrue(!ProxiedControlClient.canForceStopUnverified(ProxiedFailed("EPERM")), "generic failure not force-stop eligible");

		assertEq(ProxiedControlClient.normalizeForceStopExecutable("/usr/local/bin/bd"), "bd", "normalize unix bd path");
		assertEq(ProxiedControlClient.normalizeForceStopExecutable("/usr/local/bin/bd (deleted)"), "bd", "normalize deleted linux exe");
		assertEq(ProxiedControlClient.normalizeForceStopExecutable("C:\\bin\\dolt.exe"), "dolt", "normalize windows dolt.exe");
		assertTrue(ProxiedControlClient.isAllowedForceStopExecutable("bd"), "bd allowed");
		assertTrue(ProxiedControlClient.isAllowedForceStopExecutable("dolt"), "dolt allowed");
		assertTrue(!ProxiedControlClient.isAllowedForceStopExecutable("python3"), "python3 refused");

		// [P0-2] requireUnverifiableRecord + ProcidMatched refusal + ProcidNotMatched quarantine-without-kill rules
		final rootHash = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
		final otherRootHash = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
		final v2Proxy:ProxyPidFile = {
			pid: 4242,
			port: 3307,
			upstreamId: "local",
			schema: 2,
			kind: "db-proxy",
			birth: "darwin-v1:1700000000.123",
			rootId: rootHash,
			controlPort: 4407
		};
		final v2Backend:ProxyPidFile = {
			pid: 4243,
			port: 3308,
			upstreamId: "",
			schema: 2,
			kind: ProxiedControlClient.KIND_BACKEND,
			birth: "darwin-v1:1700000000.456",
			rootId: rootHash,
			controlPort: 0
		};
		final legacyV1:ProxyPidFile = {
			pid: 4244,
			port: 3307,
			upstreamId: "",
			schema: 1,
			kind: "",
			birth: "",
			rootId: "",
			controlPort: 0
		};

		// Valid v2 proxy & backend records that are verifiable and live MUST be refused (direct to proxy.Shutdown).
		switch ProxiedControlClient.classifyForceStopRecord(v2Proxy, "db-proxy", rootHash, (_, _) -> ProcidMatched) {
			case ForceStopRefuse(msg):
				assertContains(msg, "use proxy.Shutdown", "live verifiable v2 proxy refuses force-stop");
			case _:
				throw "expected ForceStopRefuse for live verifiable v2 proxy";
		}
		switch ProxiedControlClient.classifyForceStopRecord(v2Backend, ProxiedControlClient.KIND_BACKEND, rootHash, (_, _) -> ProcidMatched) {
			case ForceStopRefuse(msg):
				assertContains(msg, "use proxy.Shutdown", "live verifiable v2 backend refuses force-stop");
			case _:
				throw "expected ForceStopRefuse for live verifiable v2 backend";
		}

		// Valid v2 record with ProcidNotMatched (exited or recycled PID) MUST quarantine without SIGKILL.
		assertTrue(ProxiedControlClient.classifyForceStopRecord(v2Proxy, "db-proxy", rootHash, (_, _) -> ProcidNotMatched).match(ForceStopProcessGone),
			"v2 record with ProcidNotMatched quarantines without SIGKILL");
		final v2WrongRoot:ProxyPidFile = {
			pid: 4242,
			port: 3307,
			upstreamId: "local",
			schema: 2,
			kind: "db-proxy",
			birth: "darwin-v1:1700000000.123",
			rootId: otherRootHash,
			controlPort: 4407
		};
		assertTrue(ProxiedControlClient.classifyForceStopRecord(v2WrongRoot, "db-proxy", rootHash, (_, _) -> ProcidNotMatched).match(ForceStopProcessGone),
			"v2 wrong-root record with ProcidNotMatched still quarantines without SIGKILL");

		// Valid v2 record when Procid is unavailable proceeds to unverified ps + workspace checks.
		assertTrue(ProxiedControlClient.classifyForceStopRecord(v2Proxy, "db-proxy", rootHash, (_, _) -> ProcidUnverifiable("unsupported"))
			.match(ForceStopProceedUnverified),
			"v2 record with ProcidUnverifiable proceeds to unverified checks");

		// Valid v2 record when workspace root identity cannot be resolved fails closed.
		switch ProxiedControlClient.classifyForceStopRecord(v2Proxy, "db-proxy", null, (_, _) -> ProcidMatched) {
			case ForceStopRefuse(msg):
				assertContains(msg, "resolve workspace identity", "unresolved workspace root fails closed");
			case _:
				throw "expected ForceStopRefuse when expectedRootId is null";
		}

		// Legacy v1 record proceeds to unverified checks.
		var verifyCalledForLegacy = false;
		assertTrue(ProxiedControlClient.classifyForceStopRecord(legacyV1, "db-proxy", rootHash,
			(_, _) -> {
				verifyCalledForLegacy = true;
				return ProcidMatched;
			}).match(ForceStopProceedUnverified), "legacy v1 record proceeds to unverified checks");
		assertTrue(!verifyCalledForLegacy, "legacy v1 record does not require procid birth check");

		// Record equality helper for on-disk match check before remove/quarantine.
		assertTrue(ProxiedControlClient.pidFilesEqual(v2Proxy, v2Proxy), "pidFilesEqual identical");
		assertTrue(!ProxiedControlClient.pidFilesEqual(v2Proxy, v2WrongRoot), "pidFilesEqual detects changed rootId");

		final identLine = ProxiedControlClient.formatControlIdentLine("sec", "deadbeef");
		assertEq(identLine, "IDENT sec deadbeef\n", "IDENT wire line");
		final shutdownLine = ProxiedControlClient.formatControlShutdownLine("sec", "cafebabe");
		assertEq(shutdownLine, "SHUTDOWN sec cafebabe\n", "SHUTDOWN wire line");
		assertEq(ProxiedControlClient.quarantineRecordName("proxy.pid", 1700000000), "proxy.pid.stale-1700000000", "quarantine filename");
		final paths = ProxiedControlClient.controlFilePaths("/root", (a, b) -> '$a/$b');
		assertTrue(paths.length >= 2, "controlFilePaths returns expected records");
	}

	static function testWriteTransportClassification():Void {
		assertEq(WriteTransportAccess.classifyMode(false, false), TransportEmbedded, "embedded mode");
		assertEq(WriteTransportAccess.classifyMode(true, false), TransportDirectServer, "direct server mode");
		assertEq(WriteTransportAccess.classifyMode(false, true), TransportProxiedServer, "proxied server mode");
		assertEq(WriteTransportAccess.modeLabel(TransportEmbedded), "embedded", "embedded label");
		assertEq(WriteTransportAccess.modeLabel(TransportDirectServer), "direct-server", "direct-server label");
		assertEq(WriteTransportAccess.modeLabel(TransportProxiedServer), "proxied-server", "proxied-server label");
		assertTrue(!WriteTransportAccess.usesSqlServer(TransportEmbedded), "embedded usesSqlServer=false");
		assertTrue(WriteTransportAccess.usesSqlServer(TransportDirectServer), "direct usesSqlServer=true");
		assertTrue(WriteTransportAccess.usesSqlServer(TransportProxiedServer), "proxied usesSqlServer=true");
	}

	static function testServeAndDoltServerCommands():Void {
		// ServeCommand pure validation
		final defReq = ServeCommand.defaultInvocation();
		switch ServeCommand.validateServeInvocation(defReq, true, "") {
			case Failure(err):
				assertEq(err, ERR_SERVE_READONLY, "ServeCommand readonly refusal");
			case Success(_):
				throw "expected readonly refusal";
		}
		switch ServeCommand.validateServeInvocation(defReq, false, "/etc/beads/tokens") {
			case Success(plan):
				assertEq(plan.bind.raw, "127.0.0.1:0", "default bind addr");
				assertEq(plan.effectiveTokenFile, "/etc/beads/tokens", "BEADS_SERVE_TOKEN_FILE fallback");
				assertTrue(plan.postureWarning == null, "loopback no posture warning");
			case Failure(err):
				throw 'unexpected failure: $err';
		}
		assertEq(ServeCommand.resolveEffectiveTokenFile("", true, "/env/tok"), "", "explicit empty flag overrides env");

		final nonLoopReq:ServeInvocation = {
			addr: "0.0.0.0:9000",
			allowNonLoopback: true,
			authTokenFile: "/run/secrets/tok",
			authTokenFileExplicit: true,
			insecureNoAuth: false,
			allowedHosts: ["bd.internal"]
		};
		switch ServeCommand.validateServeInvocation(nonLoopReq, false, "") {
			case Success(plan):
				assertContains(plan.postureWarning, "NO TLS", "non-loopback warning attached");
				assertEq(plan.allowedHosts.length, 1, "allowed host preserved");
			case Failure(err):
				throw 'unexpected failure: $err';
		}

		// DoltServerCommand embedded refusals + human & JSON renderers
		assertEq(DoltServerCommand.embeddedRefusal(DoltStart), ERR_DOLT_START_EMBEDDED, "DoltStart refusal");
		assertEq(DoltServerCommand.embeddedRefusal(DoltStop), ERR_DOLT_STOP_EMBEDDED, "DoltStop refusal");
		assertEq(DoltServerCommand.embeddedRefusal(DoltTest), ERR_DOLT_TEST_EMBEDDED, "DoltTest refusal");
		assertEq(DoltServerCommand.embeddedRefusal(DoltSet), ERR_DOLT_SET_EMBEDDED, "DoltSet refusal");
		assertEq(DoltServerCommand.embeddedRefusal(DoltKillall), ERR_DOLT_KILLALL_EMBEDDED, "DoltKillall refusal");

		final startText = DoltServerCommand.renderDoltStartHuman({
			running: true,
			pid: 9001,
			port: 3307,
			dataDir: "/repo/.beads/dolt",
			logPath: "/repo/.beads/dolt-server.log",
			sharedServer: true,
			debugMode: true,
			profileDir: "/repo/.beads/profiles"
		});
		assertContains(startText, "Dolt server started (PID 9001, port 3307)", "start PID/port line");
		assertContains(startText, "Mode: shared server", "start shared mode");
		assertContains(startText, "Debug: on (loglevel=debug, --prof cpu)", "start debug line");

		final normalStop = DoltServerCommand.buildNormalStopResult(false, true);
		assertEq(DoltServerCommand.renderDoltStopHuman(normalStop), "Dolt server stopped.\n", "normal stop human");
		final normalStopObj = parseObj(DoltServerCommand.renderDoltStopJson(normalStop));
		assertEq(jsonBool(normalStopObj, "stopped"), true, "normal stop json stopped");
		assertEq(jsonBool(normalStopObj, "verified"), true, "normal stop json verified");

		final forcedStop = DoltServerCommand.buildForcedStopResult("legacy pidfile", {
			recordFound: true,
			recordPath: "/root/proxy.pid",
			lockWasHeld: true,
			pid: 777,
			executable: "python3",
			processWasGone: false,
			signalSent: false,
			quarantinedPath: "",
			backend: {
				recordFound: true,
				recordPath: "/root/dolt.pid",
				lockWasHeld: false,
				pid: 888,
				executable: "dolt",
				processWasGone: true,
				signalSent: false,
				quarantinedPath: "/root/dolt.pid.stale-100"
			}
		}, "refused to signal non-bd/dolt process");
		final forcedHuman = DoltServerCommand.renderDoltStopHuman(forcedStop);
		assertContains(forcedHuman, "Verified shutdown refused: legacy pidfile", "forced human verified error");
		assertContains(forcedHuman, "Force stop refused; the recorded process was left alone.", "forced human refused");
		assertContains(forcedHuman, "Executable: python3 (not bd/dolt)", "forced human exe mismatch");
		assertContains(forcedHuman, "Backend record quarantined: /root/dolt.pid.stale-100", "forced human backend quarantine");

		final forcedJsonObj = parseObj(DoltServerCommand.renderDoltStopJson(forcedStop, true));
		assertEq(jsonInt(forcedJsonObj, "schema_version"), 1, "stop json envelope schema_version");
		final forcedData = jsonObj(forcedJsonObj, "data");
		assertEq(jsonBool(forcedData, "stopped"), false, "forced refused stopped=false");
		assertEq(jsonBool(forcedData, "executable_verified"), false, "forced refused executable_verified=false");
		assertEq(jsonBool(forcedData, "process_left_alone"), true, "forced refused process_left_alone=true");

		final styles = TerminalStyles.plain(_ -> new PlainTextStyle());
		assertContains(DoltServerCommand.renderDoltTestHuman("127.0.0.1", 3307, true, styles), "✓ Connection successful", "test human pass");
		assertContains(DoltServerCommand.renderDoltTestHuman("127.0.0.1", 3307, false, styles), "Start the server with: bd dolt start", "test human fail");
		final testJsonText = DoltServerCommand.renderDoltTestJson("127.0.0.1", 3307, true);
		assertEq(testJsonText, '{\n  "connection_ok": true,\n  "host": "127.0.0.1",\n  "port": 3307,\n  "schema_version": 1\n}\n',
			"test json exact pretty format");
		final testJsonObj = parseObj(testJsonText);
		assertEq(jsonBool(testJsonObj, "connection_ok"), true, "test json ok");
		assertEq(jsonInt(testJsonObj, "port"), 3307, "test json port");
		assertEq(jsonInt(testJsonObj, "schema_version"), 1, "test json schema_version");

		final setApplied:DoltSetApplyResult = {
			key: "port",
			value: "3308",
			location: "metadata.json",
			yamlKey: "dolt.port",
			yamlUpdated: true,
			yamlWarning: null,
			noteStderr: null
		};
		final setHuman = DoltServerCommand.renderDoltSetHuman(setApplied, styles);
		assertContains(setHuman, "Set port = 3308 (in metadata.json)", "set human metadata");
		assertContains(setHuman, "Set dolt.port = 3308 (in config.yaml)", "set human config.yaml");
		final setJsonObj = parseObj(DoltServerCommand.renderDoltSetJson(setApplied));
		assertEq(jsonBool(setJsonObj, "config_yaml_updated"), true, "set json config_yaml_updated");
		assertEq(jsonStr(setJsonObj, "location"), "metadata.json", "set json location");

		// [P0-1] Single (non-duplicated) yamlWarning prefix
		final setWarnRaw = DoltServerCommand.renderDoltSetHuman({
			key: "port",
			value: "3308",
			location: "metadata.json",
			yamlKey: "dolt.port",
			yamlUpdated: false,
			yamlWarning: "permission denied",
			noteStderr: null
		}, styles);
		assertContains(setWarnRaw, "Warning: failed to update config.yaml: permission denied", "yamlWarning emitted with single prefix");
		assertTrue(setWarnRaw.indexOf("Warning: failed to update config.yaml: Warning:") < 0, "yamlWarning prefix not duplicated (raw)");
		final setWarnPrefixed = DoltServerCommand.renderDoltSetHuman({
			key: "port",
			value: "3308",
			location: "metadata.json",
			yamlKey: "dolt.port",
			yamlUpdated: false,
			yamlWarning: "Warning: failed to update config.yaml: permission denied",
			noteStderr: null
		}, styles);
		assertContains(setWarnPrefixed, "Warning: failed to update config.yaml: permission denied", "pre-prefixed yamlWarning preserved once");
		assertTrue(setWarnPrefixed.indexOf("Warning: failed to update config.yaml: Warning:") < 0, "yamlWarning prefix not duplicated (pre-prefixed)");

		final sharedOnHuman = DoltServerCommand.renderDoltSetHuman({
			key: "shared-server",
			value: "true",
			location: "config.yaml",
			yamlKey: "dolt.shared-server",
			yamlUpdated: true,
			yamlWarning: null,
			noteStderr: null
		}, styles);
		assertContains(sharedOnHuman, "Shared server mode enabled.", "shared-server true human");

		assertEq(DoltServerCommand.renderDoltKillallHuman([]), "No orphan dolt servers found.\n", "killall empty");
		assertEq(DoltServerCommand.renderDoltKillallHuman([111, 222]), "Killed 2 orphan dolt server(s): [111 222]\n", "killall multiple");
	}

	static function parseObj(raw:String):Array<JsonField> {
		return switch JsonValue.parseTyped(raw) {
			case ObjectValue(fields): fields;
			case _: throw 'expected JSON object: $raw';
		};
	}

	static function jsonStr(fields:Array<JsonField>, key:String):String {
		return switch JsonValue.objectField(fields, key) {
			case StringValue(v): v;
			case _: throw 'expected JSON string for $key';
		};
	}

	static function jsonInt(fields:Array<JsonField>, key:String):Int {
		return switch JsonValue.objectField(fields, key) {
			case NumberValue(tok):
				final parsed = Std.parseInt(tok);
				if (parsed == null)
					throw 'expected JSON int: $tok';
				parsed;
			case _: throw 'expected JSON int for $key';
		};
	}

	static function jsonBool(fields:Array<JsonField>, key:String):Bool {
		return switch JsonValue.objectField(fields, key) {
			case BooleanValue(v): v;
			case _: throw 'expected JSON bool for $key';
		};
	}

	static function jsonArr(fields:Array<JsonField>, key:String):Array<ParsedJsonValue> {
		return switch JsonValue.objectField(fields, key) {
			case ArrayValue(items): items;
			case _: throw 'expected JSON array for $key';
		};
	}

	static function jsonObj(fields:Array<JsonField>, key:String):Array<JsonField> {
		return switch JsonValue.objectField(fields, key) {
			case ObjectValue(nested): nested;
			case _: throw 'expected JSON object for $key';
		};
	}
}
