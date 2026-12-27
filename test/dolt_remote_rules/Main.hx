import beadshx.remote.DoltRemoteRules;
import beadshx.remote.DoltRemoteRules.AdoptDecision;
import beadshx.remote.DoltRemoteRules.ConflictRow;
import beadshx.remote.DoltRemoteRules.IssuesMergeDecision;
import beadshx.remote.DoltRemoteRules.RepoStateParseResult;
import beadshx.remote.DoltRemoteRules.SchemaMigrationConflictDecision;

/** Pure target-neutral unit test suite for `beadshx.remote.DoltRemoteRules` (`beadshx-m13-04`). */
class Main {
	static var passed:Int = 0;

	static function assertTrue(cond:Bool, label:String):Void {
		if (!cond)
			throw 'FAIL: $label';
		passed++;
	}

	static function assertEq<T>(actual:T, expected:T, label:String):Void {
		if (actual != expected)
			throw 'FAIL ($label): expected <$expected>, got <$actual>';
		passed++;
	}

	static function main():Void {
		testUrlNormalization();
		testCanonicalComparisonAndGitOriginGuard();
		testRemoteNameAndUrlValidation();
		testAdoptionPolicy();
		testStrategyAndErrorClassifiers();
		testEnvGuardsAndConfigHelpers();
		testThreeWayAutoMergeEngine();
		Sys.println('dolt_remote_rules: PASS ($passed assertions)');
	}

	static function testUrlNormalization():Void {
		// Native schemes pass through unchanged.
		assertEq(DoltRemoteRules.normalizeRemoteUrl("dolthub://org/repo"), "dolthub://org/repo", "dolthub passthrough");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("file:///tmp/remote"), "file:///tmp/remote", "file passthrough");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("aws://bucket/path"), "aws://bucket/path", "aws passthrough");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("gs://bucket/path"), "gs://bucket/path", "gs passthrough");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("git+https://example.invalid/o/r.git"), "git+https://example.invalid/o/r.git", "git+https passthrough");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("git+ssh://git@example.invalid/o/r.git"), "git+ssh://git@example.invalid/o/r.git", "git+ssh passthrough");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("git+http://example.invalid/o/r.git"), "git+http://example.invalid/o/r.git", "git+http passthrough");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("git+file:///tmp/bare.git"), "git+file:///tmp/bare.git", "git+file passthrough");

		// Git URLs gain git+ prefix or git+ssh:// conversion.
		assertEq(DoltRemoteRules.normalizeRemoteUrl("https://example.invalid/org/repo.git"), "git+https://example.invalid/org/repo.git", "https -> git+https");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("http://example.invalid/org/repo.git"), "git+http://example.invalid/org/repo.git", "http -> git+http");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("ssh://git@example.invalid/org/repo.git"), "git+ssh://git@example.invalid/org/repo.git", "ssh -> git+ssh");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("git@example.invalid:org/repo.git"), "git+ssh://git@example.invalid/org/repo.git", "scp user@host:path");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("example.invalid:org/repo.git"), "git+ssh://example.invalid/org/repo.git", "scp host.tld:path");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("C:/repos/beads"), "git+C:/repos/beads", "windows drive path");
		assertEq(DoltRemoteRules.normalizeRemoteUrl("alias:org/repo.git"), "alias:org/repo.git", "dotless ssh alias passthrough");
	}

	static function testCanonicalComparisonAndGitOriginGuard():Void {
		// Equivalent URLs across schemes, credentials, casing, trailing slash, and .git.
		assertEq(DoltRemoteRules.canonicalForComparison("https://Example.Invalid/org/repo.git/"),
			DoltRemoteRules.canonicalForComparison("git+https://user:pass@example.invalid/org/repo"), "https creds + case + .git + slash");
		assertEq(DoltRemoteRules.canonicalForComparison("git@Example.Invalid:org/repo.git"),
			DoltRemoteRules.canonicalForComparison("git+ssh://git@example.invalid/org/repo"), "scp vs git+ssh");
		assertEq(DoltRemoteRules.canonicalForComparison("example.invalid:org/repo.git"),
			DoltRemoteRules.canonicalForComparison("git@example.invalid:org/repo.git"), "bare host:path vs git@");

		// Distinct accounts on SSH are preserved; http vs https stays distinct.
		assertTrue(DoltRemoteRules.canonicalForComparison("git+ssh://alice@example.invalid/org/repo") != DoltRemoteRules.canonicalForComparison("git+ssh://bob@example.invalid/org/repo"),
			"non-git ssh userinfo preserved");
		assertTrue(DoltRemoteRules.canonicalForComparison("http://example.invalid/org/repo") != DoltRemoteRules.canonicalForComparison("https://example.invalid/org/repo"),
			"http vs https distinct");

		// Git origin guard.
		assertTrue(DoltRemoteRules.doltRemoteMatchesGitOriginUrl("git+https://example.invalid/org/repo", "https://example.invalid/org/repo.git"),
			"matches git origin across forms");
		assertTrue(!DoltRemoteRules.doltRemoteMatchesGitOriginUrl("file:///tmp/dolt-remote", "https://example.invalid/org/repo.git"),
			"distinct remote allowed");
		assertTrue(!DoltRemoteRules.doltRemoteMatchesGitOriginUrl("git+https://example.invalid/org/repo", null), "null origin never matches");
		assertTrue(!DoltRemoteRules.doltRemoteMatchesGitOriginUrl("git+https://example.invalid/org/repo", ""), "empty origin never matches");
		assertTrue(DoltRemoteRules.remoteUrlsMatch("file:///tmp/remote/", "file:///tmp/remote"), "file trailing slash match");
	}

	static function testRemoteNameAndUrlValidation():Void {
		// Remote names.
		assertEq(DoltRemoteRules.validateRemoteName("origin"), null, "origin valid");
		assertEq(DoltRemoteRules.validateRemoteName("upstream_2-prod"), null, "alnum + _ + - valid");
		assertTrue(DoltRemoteRules.validateRemoteName("") != null, "empty name rejected");
		assertTrue(DoltRemoteRules.validateRemoteName("-flag") != null, "leading dash rejected");
		assertTrue(DoltRemoteRules.validateRemoteName("-forigin") != null, "clustered force-push remote injection rejected");
		assertTrue(DoltRemoteRules.validateRemoteName("-porigin") != null, "clustered prune fetch remote injection rejected");
		assertTrue(DoltRemoteRules.validateRemoteName("1remote") != null, "leading digit rejected");
		assertTrue(DoltRemoteRules.validateRemoteName("bad/name") != null, "slash rejected");
		var longName = "a";
		for (_ in 0...64)
			longName += "b";
		assertTrue(DoltRemoteRules.validateRemoteName(longName) != null, "len > 64 rejected");

		// Remote URLs.
		assertEq(DoltRemoteRules.validateRemoteUrl("file:///tmp/dolt-remote"), null, "file url valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("git+file:///tmp/bare.git"), null, "git+file url valid");
		assertTrue(DoltRemoteRules.validateRemoteUrl("file://localhost/tmp/dolt-remote") != null, "file localhost authority url rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("git+file://localhost/tmp/dolt-remote") != null, "git+file localhost authority url rejected");
		assertEq(DoltRemoteRules.validateRemoteUrl("file://C:/repos/beads"), null, "file windows drive url valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("dolthub://myorg/myrepo"), null, "dolthub url valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("git+https://example.invalid/org/repo.git"), null, "git+https valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("git+ssh://git@example.invalid/org/repo.git"), null, "git+ssh valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("git@example.invalid:org/repo.git"), null, "scp valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("aws://my-bucket/path"), null, "aws valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("gs://my-bucket/path"), null, "gs valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("az://acct.blob.core.windows.net/c/p"), null, "az valid");
		assertEq(DoltRemoteRules.validateRemoteUrl("oci://ns/bucket"), null, "oci valid");

		assertTrue(DoltRemoteRules.validateRemoteUrl("") != null, "empty url rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("--upload-pack=sh") != null, "leading dash url rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("ssh://-oProxyCommand=id/repo") != null, "leading dash ssh host rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("git+ssh://git@-badhost/repo.git") != null, "leading dash host after userinfo rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("https://-bad.example/repo") != null, "leading dash https host rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("file://../escape") != null, "relative file:// traversal rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("file://relative/path") != null, "relative file:// path rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("file:///tmp/../etc") != null, "file:// .. segment traversal rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("git+file:///tmp/a/../b") != null, "git+file:// .. segment traversal rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("file://") != null, "empty file:// path rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("https://example.invalid/a\nb") != null, "newline control char rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("https://example.invalid/a\x00b") != null, "null byte rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("https://example.invalid/a\x7fb") != null, "DEL control char rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("ftp://example.invalid/repo") != null, "disallowed scheme rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("/local/path/only") != null, "missing scheme rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("dolthub://onlyorg") != null, "dolthub missing repo rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("https:///no-host") != null, "https missing host rejected");
		assertTrue(DoltRemoteRules.validateRemoteUrl("gs:///no-bucket") != null, "gs missing bucket rejected");

		assertTrue(DoltRemoteRules.isRemoteUrl("dolthub://org/repo"), "isRemoteUrl dolthub");
		assertTrue(DoltRemoteRules.isRemoteUrl("git@example.invalid:org/repo.git"), "isRemoteUrl scp");
		assertTrue(!DoltRemoteRules.isRemoteUrl("/tmp/local-dir"), "isRemoteUrl false for path");
	}

	static function testAdoptionPolicy():Void {
		// Precedence: --no-adopt / BD_NO_REMOTE_ADOPT > --yes > TTY&!json > non-TTY/JSON refusal.
		assertEq(DoltRemoteRules.decideRemoteAdoption(DoltRemoteRules.buildAdoptPolicy(true, true, null, true, false)), AdoptRefuseDisabled,
			"--no-adopt beats --yes and TTY");
		assertEq(DoltRemoteRules.decideRemoteAdoption(DoltRemoteRules.buildAdoptPolicy(true, false, "1", true, false)), AdoptRefuseDisabled,
			"BD_NO_REMOTE_ADOPT=1 beats --yes");
		assertEq(DoltRemoteRules.decideRemoteAdoption(DoltRemoteRules.buildAdoptPolicy(true, false, "YES", true, false)), AdoptRefuseDisabled,
			"BD_NO_REMOTE_ADOPT=YES beats --yes");
		assertEq(DoltRemoteRules.decideRemoteAdoption(DoltRemoteRules.buildAdoptPolicy(true, false, "0", false, true)), AdoptProceed,
			"--yes proceeds even non-TTY + --json");
		assertEq(DoltRemoteRules.decideRemoteAdoption(DoltRemoteRules.buildAdoptPolicy(false, false, null, true, false)), AdoptAsk,
			"TTY without --json prompts");
		assertEq(DoltRemoteRules.decideRemoteAdoption(DoltRemoteRules.buildAdoptPolicy(false, false, null, true, true)), AdoptRefuseNonInteractive,
			"--json forces fail-closed even on TTY");
		assertEq(DoltRemoteRules.decideRemoteAdoption(DoltRemoteRules.buildAdoptPolicy(false, false, null, false, false)), AdoptRefuseNonInteractive,
			"non-TTY without --yes fails closed");

		assertTrue(DoltRemoteRules.isAffirmativePromptResponse("y"), "y accepted");
		assertTrue(DoltRemoteRules.isAffirmativePromptResponse(" YES \n"), "YES accepted");
		assertTrue(!DoltRemoteRules.isAffirmativePromptResponse("n"), "n declined");
		assertTrue(!DoltRemoteRules.isAffirmativePromptResponse(""), "empty declined");
	}

	static function testStrategyAndErrorClassifiers():Void {
		assertEq(DoltRemoteRules.validateConflictStrategy(""), null, "empty strategy ok");
		assertEq(DoltRemoteRules.validateConflictStrategy("ours"), null, "ours strategy ok");
		assertEq(DoltRemoteRules.validateConflictStrategy("theirs"), null, "theirs strategy ok");
		assertTrue(DoltRemoteRules.validateConflictStrategy("merge") != null, "unknown strategy rejected");

		assertTrue(DoltRemoteRules.isRemoteNotFoundError("unknown remote: origin"), "unknown remote");
		assertTrue(DoltRemoteRules.isRemoteNotFoundError("remote 'origin' not found"), "remote not found");
		assertTrue(DoltRemoteRules.isRemoteNotFoundError("Error 1105: no remote"), "bare no remote");
		assertTrue(DoltRemoteRules.isRemoteNotFoundError("no such remote: origin"), "no such remote");
		assertTrue(!DoltRemoteRules.isRemoteNotFoundError("table issues does not exist"), "generic does not exist rejected");
		assertTrue(!DoltRemoteRules.isRemoteNotFoundError("branch foo does not exist"), "branch does not exist rejected");
		assertTrue(DoltRemoteRules.isBareNoRemoteError("Remote 'origin' not found"), "bare no remote regex");

		assertTrue(DoltRemoteRules.isDivergedHistoryError("Error 1105: unknown push error; no common ancestor"), "no common ancestor");
		assertTrue(DoltRemoteRules.isDivergedHistoryError("can't find common ancestor for merge"), "can't find common ancestor");
		assertTrue(DoltRemoteRules.isDivergedHistoryError("cannot find common ancestor"), "cannot find common ancestor");
		assertTrue(!DoltRemoteRules.isDivergedHistoryError("push failed: non-fast-forward"), "non-fast-forward not misclassified as diverged");
		assertTrue(!DoltRemoteRules.isDivergedHistoryError("push rejected by remote"), "rejected not misclassified as diverged");
		assertTrue(!DoltRemoteRules.isDivergedHistoryError("cannot update manifest: node is not a descendant"),
			"not a descendant not misclassified as diverged");

		assertTrue(DoltRemoteRules.isPushRaceError("cannot update manifest: optimistic lock failed"), "push race");
		assertTrue(DoltRemoteRules.isAncestorPkMismatchError("cannot merge with different primary key sets on table 'issues'"), "pk mismatch");
		assertEq(DoltRemoteRules.ancestorPkMismatchTable("cannot merge with different primary key sets on table 'issues'"), "issues", "pk mismatch table");
		assertTrue(DoltRemoteRules.isNothingToCommitError("Error 1105: nothing to commit"), "nothing to commit");
		assertTrue(DoltRemoteRules.isUpToDateMergeError("Already up to date."), "up to date");

		assertTrue(DoltRemoteRules.isValidSqlIdentifier("issues"), "valid sql table");
		assertTrue(!DoltRemoteRules.isValidSqlIdentifier("issues; DROP TABLE issues"), "sql injection rejected");
		assertTrue(DoltRemoteRules.isValidDoltCommitRef("0123456789abcdefghijklmnopqrstuv"), "valid 32-char base32 dolt hash");
		assertTrue(!DoltRemoteRules.isValidDoltCommitRef("0123456789abcdefghijklmnopqrstuw"), "non-base32 char rejected");
		assertTrue(!DoltRemoteRules.isValidDoltCommitRef("short"), "short commit ref rejected");
	}

	static function testEnvGuardsAndConfigHelpers():Void {
		assertEq(DoltRemoteRules.NO_HOOKS_PARAM, "'core.hooksPath=/dev/null'", "NO_HOOKS_PARAM targets /dev/null");
		assertEq(DoltRemoteRules.appendNoHooksParam(null), "'core.hooksPath=/dev/null'", "appendNoHooksParam null");
		assertEq(DoltRemoteRules.appendNoHooksParam("  "), "'core.hooksPath=/dev/null'", "appendNoHooksParam blank");
		assertEq(DoltRemoteRules.appendNoHooksParam("'http.sslVerify=false'"), "'http.sslVerify=false' 'core.hooksPath=/dev/null'",
			"appendNoHooksParam preserves");

		for (expectedVar in [
			"GIT_TRACE",
			"GIT_TRACE_CURL",
			"GIT_TRACE_FSMONITOR",
			"GIT_TRACE_PACKET",
			"GIT_TRACE_PACKFILE",
			"GIT_TRACE_PACK_ACCESS",
			"GIT_TRACE_PERFORMANCE",
			"GIT_TRACE_REFS",
			"GIT_TRACE_SETUP",
			"GIT_TRACE_SHALLOW",
			"GIT_TRACE2",
			"GIT_TRACE2_EVENT",
			"GIT_TRACE2_PERF"
		]) {
			assertTrue(DoltRemoteRules.GIT_TRACE_PATH_VARS.indexOf(expectedVar) >= 0, 'GIT_TRACE_PATH_VARS includes $expectedVar');
		}
		assertEq(DoltRemoteRules.GIT_TRACE_PATH_VARS.length, 13, "all 13 upstream GIT_TRACE path vars present");

		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("1"), "scrub trace 1");
		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("2"), "scrub trace 2");
		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("3"), "scrub trace fd 3");
		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("TRUE"), "scrub trace TRUE");
		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("yes"), "scrub trace yes");
		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("on"), "scrub trace on");
		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("./rel.log"), "scrub relative trace path");
		assertTrue(DoltRemoteRules.shouldScrubGitTracePathValue("af_unix:/tmp/t.sock", "GIT_TRACE"), "scrub af_unix on classic GIT_TRACE");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue("af_unix:/tmp/t2.sock", "GIT_TRACE2"), "keep af_unix on GIT_TRACE2");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue("af_unix:/tmp/t2.sock", "GIT_TRACE2_EVENT"), "keep af_unix on GIT_TRACE2_EVENT");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue("0"), "keep trace 0");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue("false"), "keep trace false");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue("/tmp/git.trace"), "keep trace absolute file path");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue("C:/temp/git.trace"), "keep trace windows absolute path");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue(""), "keep empty trace");
		assertTrue(!DoltRemoteRules.shouldScrubGitTracePathValue(null), "keep null trace");

		// External vs local managed status routing (`cmd/bd/dolt.go:1184-1218`).
		assertTrue(DoltRemoteRules.isLocalHost("127.0.0.1"), "127.0.0.1 is local");
		assertTrue(DoltRemoteRules.isLocalHost("localhost"), "localhost is local");
		assertTrue(!DoltRemoteRules.isLocalHost("db.example.invalid"), "remote host is not local");
		assertTrue(!DoltRemoteRules.shouldUseExternalDoltStatus(true, "127.0.0.1", false, false, false), "local managed server is NOT mislabeled external");
		assertTrue(DoltRemoteRules.shouldUseExternalDoltStatus(true, "127.0.0.1", false, true, false), "local server with auto-start disabled is external");
		assertTrue(DoltRemoteRules.shouldUseExternalDoltStatus(true, "db.example.invalid", false, false, false), "remote server host is external");
		assertTrue(DoltRemoteRules.shouldUseExternalDoltStatus(false, "127.0.0.1", false, false, true), "shared server overrides embedded metadata");
		assertTrue(!DoltRemoteRules.shouldUseExternalDoltStatus(false, "127.0.0.1", true, false, true), "proxied server excluded from shared external");

		// repo_state.json parsing.
		switch DoltRemoteRules.parseRepoStateRemotesJson('{"remotes":{"z":{"name":"z","url":"file:///z"},"origin":{"name":"origin","url":"file:///a"}}}') {
			case RepoStateParsed(remotes):
				assertEq(remotes.length, 2, "parsed 2 remotes");
				assertEq(remotes[0].name, "origin", "sorted origin first");
				assertEq(remotes[1].name, "z", "sorted z second");
			case RepoStateParseError(msg):
				throw 'unexpected parse error: $msg';
		}
		switch DoltRemoteRules.parseRepoStateRemotesJson("{not valid json") {
			case RepoStateParseError(_):
				passed++;
			case RepoStateParsed(_):
				throw "expected parse error for corrupt repo_state.json";
		}

		// YAML update/comment helpers.
		final updatedYaml = DoltRemoteRules.updateYamlKeyPure("# sync.remote: old\nactor: alice\n", "sync.remote", "file:///tmp/rem");
		assertTrue(updatedYaml.indexOf("sync.remote: \"file:///tmp/rem\"") >= 0, "uncomments and quotes sync.remote");
		final commented = DoltRemoteRules.commentOutYamlKeyPure(updatedYaml, "sync.remote");
		assertTrue(commented.indexOf("# sync.remote:") >= 0, "comments out sync.remote");
	}

	static function testThreeWayAutoMergeEngine():Void {
		// Timestamp parsing & comparison across RFC3339, RFC3339Nano, MySQL DATETIME, offsets.
		final t1 = DoltRemoteRules.parseConflictTimestampUtc("2026-04-01 10:00:00");
		final t2 = DoltRemoteRules.parseConflictTimestampUtc("2026-04-01T12:00:00+02:00");
		final t3 = DoltRemoteRules.parseConflictTimestampUtc("2026-04-01T10:00:00.000001Z");
		assertTrue(t1 != null && t2 != null && t3 != null, "timestamps parsed");
		assertEq(DoltRemoteRules.compareUtcTimestamps(t1, t2), 0, "offset normalized to UTC equals");
		assertTrue(DoltRemoteRules.compareUtcTimestamps(t3, t1) > 0, "nanoseconds break ties");
		assertEq(DoltRemoteRules.parseConflictTimestampUtc("not-a-date"), null, "unparseable timestamp rejected");

		// Disjoint field merge on `issues` (ours changed title, theirs changed priority, both bumped updated_at).
		final disjointRow:ConflictRow = {
			cols: [
				        "base_id",         "our_id",         "their_id",
				     "base_title",      "our_title",      "their_title",
				  "base_priority",   "our_priority",   "their_priority",
				"base_updated_at", "our_updated_at", "their_updated_at",
				  "base_row_lock",   "our_row_lock",   "their_row_lock"
			],
			vals: [
				               "bd-1",                "bd-1",                "bd-1",
				                "Old",          "Ours Title",                 "Old",
				                  "2",                   "2",                   "1",
				"2026-04-01 10:00:00", "2026-04-01 10:05:00", "2026-04-01 10:06:00",
				                 "10",                  "11",                  "12"
			]
		};
		switch DoltRemoteRules.mergeIssuesConflictRow(disjointRow) {
			case IssuesMergeApproved(plan):
				assertEq(plan.ourKey, "bd-1", "disjoint key");
				assertTrue(plan.columns.indexOf("priority") >= 0, "absorbs their priority");
				assertTrue(plan.columns.indexOf("title") < 0, "keeps our title untouched");
				assertTrue(plan.columns.indexOf("updated_at") >= 0, "explicitly writes max updated_at");
				assertEq(plan.values[plan.columns.indexOf("updated_at")], "2026-04-01 10:06:00", "max updated_at is theirs");
				assertTrue(plan.needsRowLockRefresh, "remints row_lock when writing merged columns");
			case IssuesMergeDeclined:
				throw "expected disjoint issues merge to approve";
		}

		// Atomic close group: ours closed, theirs moved to in_progress with newer timestamp -> theirs wins whole close group.
		final closeGroupRow:ConflictRow = {
			cols: [
				          "base_id",           "our_id",           "their_id",
				      "base_status",       "our_status",       "their_status",
				   "base_closed_at",    "our_closed_at",    "their_closed_at",
				"base_close_reason", "our_close_reason", "their_close_reason",
				  "base_updated_at",   "our_updated_at",   "their_updated_at"
			],
			vals: [
				               "bd-2",                "bd-2",              "bd-2",
				               "open",              "closed",       "in_progress",
				                 null, "2026-04-01 10:05:00",                null,
				                   "",                "done",                  "",
				"2026-04-01 10:00:00", "2026-04-01 10:05:00", "2026-04-01 10:07:00"
			]
		};
		switch DoltRemoteRules.mergeIssuesConflictRow(closeGroupRow) {
			case IssuesMergeApproved(plan):
				assertEq(plan.values[plan.columns.indexOf("status")], "in_progress", "theirs wins status");
				assertEq(plan.values[plan.columns.indexOf("closed_at")], null, "close group atomically clears closed_at");
				assertEq(plan.values[plan.columns.indexOf("close_reason")], "", "close group atomically clears close_reason");
				assertTrue(!plan.needsRowLockRefresh, "pre-0054 schema without row_lock skips remint");
			case IssuesMergeDeclined:
				throw "expected atomic close group to resolve with newer timestamp";
		}

		// Declines: contested notes, contested metadata, tied updated_at, add/add, delete/modify.
		final contestedNotes:ConflictRow = {
			cols: [
				        "base_id",         "our_id",       "their_id",
				     "base_notes",      "our_notes",    "their_notes",
				"base_updated_at", "our_updated_at", "their_updated_at"
			],
			vals: [
				               "bd-3",                "bd-3",              "bd-3",
				               "base",           "ours note",       "theirs note",
				"2026-04-01 10:00:00", "2026-04-01 10:05:00", "2026-04-01 10:08:00"
			]
		};
		assertEq(DoltRemoteRules.mergeIssuesConflictRow(contestedNotes), IssuesMergeDeclined, "contested notes declines");

		final tiedTimestamp:ConflictRow = {
			cols: [
				        "base_id",         "our_id",       "their_id",
				     "base_title",      "our_title",    "their_title",
				"base_updated_at", "our_updated_at", "their_updated_at"
			],
			vals: [
				               "bd-4",                "bd-4",              "bd-4",
				               "base",                   "A",                 "B",
				"2026-04-01 10:00:00", "2026-04-01 10:05:00", "2026-04-01 10:05:00"
			]
		};
		assertEq(DoltRemoteRules.mergeIssuesConflictRow(tiedTimestamp), IssuesMergeDeclined, "tied updated_at declines");

		final addAddRow:ConflictRow = {
			cols: ["base_id", "our_id", "their_id", "base_title", "our_title", "their_title"],
			vals: [null, "bd-5", "bd-5", null, "A", "B"]
		};
		assertEq(DoltRemoteRules.mergeIssuesConflictRow(addAddRow), IssuesMergeDeclined, "add/add declines");

		// Duplicate key detection.
		assertEq(DoltRemoteRules.duplicateConflictKey(["id"], [disjointRow, disjointRow]), "bd-1", "duplicate conflict key detected");

		// Union tables (`labels`, `comments`, `events`).
		final labelIdentical:ConflictRow = {
			cols: [
				"base_issue_id",
				"our_issue_id",
				"their_issue_id",
				"base_label",
				"our_label",
				"their_label"
			],
			vals: [null, "bd-1", "bd-1", null, "bug", "bug"]
		};
		assertTrue(DoltRemoteRules.unionConflictRowIsSafe("labels", labelIdentical), "identical label row union safe");
		final labelDeleteRace:ConflictRow = {
			cols: [
				"base_issue_id",
				"our_issue_id",
				"their_issue_id",
				"base_label",
				"our_label",
				"their_label"
			],
			vals: ["bd-1", "bd-1", null, "bug", "bug", null]
		};
		assertTrue(!DoltRemoteRules.unionConflictRowIsSafe("labels", labelDeleteRace), "label delete/insert race declined");

		// Dependencies audit-only vs semantic diff (using natural edge columns).
		final depAudit:ConflictRow = {
			cols: [
				"our_id",
				"their_id",
				"our_issue_id",
				"their_issue_id",
				"our_depends_on_issue_id",
				"their_depends_on_issue_id",
				"our_depends_on_wisp_id",
				"their_depends_on_wisp_id",
				"our_depends_on_external",
				"their_depends_on_external",
				"our_type",
				"their_type",
				"our_created_by",
				"their_created_by"
			],
			vals: [
				"dep-1", "dep-1", "bd-1", "bd-1", "bd-2", "bd-2", null, null, null, null, "blocks", "blocks", "alice", "bob"
			]
		};
		assertTrue(DoltRemoteRules.dependencyConflictIsAuditOnly(depAudit), "audit-only dependency conflict safe");
		final depDiffType:ConflictRow = {
			cols: [
				"our_id",
				"their_id",
				"our_issue_id",
				"their_issue_id",
				"our_depends_on_issue_id",
				"their_depends_on_issue_id",
				"our_depends_on_wisp_id",
				"their_depends_on_wisp_id",
				"our_depends_on_external",
				"their_depends_on_external",
				"our_type",
				"their_type"
			],
			vals: [
				"dep-1",
				"dep-1",
				"bd-1",
				"bd-1",
				"bd-2",
				"bd-2",
				null,
				null,
				null,
				null,
				"blocks",
				"parent-child"
			]
		};
		assertTrue(!DoltRemoteRules.dependencyConflictIsAuditOnly(depDiffType), "different dependency type declined");
		final depAddDelete:ConflictRow = {
			cols: [
				"our_id",
				"their_id",
				"our_issue_id",
				"their_issue_id",
				"our_depends_on_issue_id",
				"their_depends_on_issue_id",
				"our_type",
				"their_type"
			],
			vals: ["dep-1", null, "bd-1", null, "bd-2", null, "blocks", null]
		};
		assertTrue(!DoltRemoteRules.dependencyConflictIsAuditOnly(depAddDelete), "dependency add/delete declined");

		// Config `kv.memory.*` vs `issue_prefix`.
		final memCfg:ConflictRow = {
			cols: ["our_key", "their_key", "our_value", "their_value"],
			vals: ["kv.memory.notes", "kv.memory.notes", "a", "b"]
		};
		final prefixCfg:ConflictRow = {
			cols: ["our_key", "their_key", "our_value", "their_value"],
			vals: ["issue_prefix", "issue_prefix", "bd", "hx"]
		};
		assertTrue(DoltRemoteRules.configConflictIsMemoryConvergent(memCfg), "kv.memory.* config safe");
		assertTrue(!DoltRemoteRules.configConflictIsMemoryConvergent(prefixCfg), "issue_prefix config declined");

		// Schema migrations (#4259 schema-fork guard + vintage content_hash backfill).
		final migRow:ConflictRow = {
			cols: ["our_version", "their_version"],
			vals: ["0054", "0054"]
		};
		assertEq(DoltRemoteRules.evaluateSchemaMigrationConflicts([migRow]), MigrationResolveOurs, "schema_migrations resolves ours");

		final migEqualHash:ConflictRow = {
			cols: ["our_version", "their_version", "our_content_hash", "their_content_hash"],
			vals: ["54", "54", "sha256-same", "sha256-same"]
		};
		assertEq(DoltRemoteRules.evaluateSchemaMigrationConflicts([migEqualHash]), MigrationResolveOurs, "equal content_hash resolves ours");

		final migOursHasHash:ConflictRow = {
			cols: ["our_version", "their_version", "our_content_hash", "their_content_hash"],
			vals: ["54", "54", "sha256-ours", null]
		};
		assertEq(DoltRemoteRules.evaluateSchemaMigrationConflicts([migOursHasHash]), MigrationResolveOurs, "ours hash with null theirs resolves ours");

		final migNeedsBackfill:ConflictRow = {
			cols: ["our_version", "their_version", "our_content_hash", "their_content_hash"],
			vals: ["54", "54", null, "sha256-theirs"]
		};
		switch DoltRemoteRules.evaluateSchemaMigrationConflicts([migNeedsBackfill]) {
			case MigrationResolveOursWithBackfill(backfills):
				assertEq(backfills.length, 1, "one backfill entry emitted");
				assertEq(backfills[0].version, "54", "backfill version matches");
				assertEq(backfills[0].contentHash, "sha256-theirs", "backfill content_hash carries theirs");
			case _:
				throw "expected MigrationResolveOursWithBackfill when our_content_hash is null and theirs is populated";
		}

		final migForkSkew:ConflictRow = {
			cols: ["our_version", "their_version", "our_content_hash", "their_content_hash"],
			vals: ["54", "54", "sha256-fork-a", "sha256-fork-b"]
		};
		assertEq(DoltRemoteRules.evaluateSchemaMigrationConflicts([migForkSkew]), MigrationDecline, "#4259 differing non-empty hashes must decline");

		final migVersionMismatch:ConflictRow = {
			cols: ["our_version", "their_version", "our_content_hash", "their_content_hash"],
			vals: ["54", "55", "sha256-a", "sha256-a"]
		};
		assertEq(DoltRemoteRules.evaluateSchemaMigrationConflicts([migVersionMismatch]), MigrationDecline, "differing versions must decline");

		final migDeleteRace:ConflictRow = {
			cols: ["our_version", "their_version", "our_content_hash", "their_content_hash"],
			vals: ["54", null, "sha256-a", null]
		};
		assertEq(DoltRemoteRules.evaluateSchemaMigrationConflicts([migDeleteRace]), MigrationDecline, "missing side in schema_migrations must decline");

		// FK cascade repair detection.
		assertTrue(DoltRemoteRules.isRepairableIssueFkViolation("foreign key", '{"ReferencedTable":"issues"}'), "repairable issues FK violation");
		assertTrue(!DoltRemoteRules.isRepairableIssueFkViolation("unique index", '{"ReferencedTable":"issues"}'), "non-FK violation declined");
		assertTrue(!DoltRemoteRules.isRepairableIssueFkViolation("foreign key", '{"ReferencedTable":"other"}'), "non-issues FK declined");
	}
}
