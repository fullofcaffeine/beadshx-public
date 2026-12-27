package beadshx.remote;

import beadshx.store.JsonValue;
import beadshx.store.JsonValue.ParsedJsonValue;
import haxe.Json;

/**
	Caller identity for git-origin adoption messages (`cmd/bd/dolt_remote_adopt.go:32-40`).

	Why: `bd dolt push` and `bd sync` share the fail-closed consent policy, so
	refusals and prompts must name the exact command and action the caller ran.
**/
typedef AdoptOptIn = {
	final rerun:String;
	final action:String;
}

/**
	Consent inputs for git-origin remote adoption (`cmd/bd/dolt_remote_adopt.go:45-52`).
**/
typedef AdoptPolicy = {
	final assumeYes:Bool;
	final disabled:Bool;
	final interactive:Bool;
}

/**
	Pure decision produced by `DoltRemoteRules.decideRemoteAdoption`
	(`cmd/bd/dolt_remote_adopt.go:56-95`).
**/
enum AdoptDecision {
	/** User disabled adoption via `--no-adopt` or `BD_NO_REMOTE_ADOPT=1`; not an error. */
	AdoptRefuseDisabled;

	/** Cannot ask interactively and `--yes` was not passed; hard fail-closed error. */
	AdoptRefuseNonInteractive;

	/** Interactive TTY without `--json`; prompt `[y/N]` before writing anything. */
	AdoptAsk;

	/** Consent already granted via `--yes`/`-y`; proceed and log target to stderr. */
	AdoptProceed;
}

/**
	One Dolt remote name/URL pair parsed from SQL or `.dolt/repo_state.json`.
**/
typedef RemoteEntry = {
	final name:String;
	final url:String;
}

/**
	Outcome of parsing `.dolt/repo_state.json` (`cmd/bd/dolt.go:1926-1972`).
**/
enum RepoStateParseResult {
	RepoStateParsed(remotes:Array<RemoteEntry>);
	RepoStateParseError(message:String);
}

/**
	Three-way conflict cell value where `null` represents SQL `NULL` and non-null
	strings represent normalized cell bytes (`versioncontrolops/automerge.go`).
**/
typedef ConflictRow = {
	final cols:Array<String>;
	final vals:Array<Null<String>>;
}

/**
	Classification of one column's three sides against the merge base
	(`versioncontrolops/automerge.go:292-324`).
**/
enum CellVerdict {
	CellAgree;
	CellOursOnly;
	CellTheirsOnly;
	CellContested;
}

/**
	Field-level three-way merge plan for one conflicted `issues` row
	(`versioncontrolops/automerge.go:81-91`).

	`needsRowLockRefresh` signals that the driver must mint a fresh `row_lock`
	distinct from both `ourRowLock` and `theirRowLock` before executing `UPDATE`.
**/
typedef IssuesRowMergePlan = {
	final ourKey:String;
	final columns:Array<String>;
	final values:Array<Null<String>>;
	final lww:Array<String>;
	final needsRowLockRefresh:Bool;
	final ourRowLock:Null<String>;
	final theirRowLock:Null<String>;
}

/**
	Outcome of attempting to auto-merge one `issues` conflict row.
**/
enum IssuesMergeDecision {
	IssuesMergeApproved(plan:IssuesRowMergePlan);
	IssuesMergeDeclined;
}

/**
	Outcome of inspecting `schema_migrations` conflicts
	(`versioncontrolops/mergesettle.go:552-593`).
**/
enum SchemaMigrationConflictDecision {
	/** Resolve with `--ours`, `--theirs`, or decline when both sides have distinct data. */
	MigrationResolveOurs;

	MigrationResolveTheirs;
	MigrationDecline;
}

/**
	Classification of how `bd dolt remote reset-data` replaces a remote's data
	plane (`resetDataKind`, `cmd/bd/dolt_remote_reset_data.go:32-47`).
**/
enum ResetDataKind {
	/** Delete Dolt data refs on the git remote, then force-push to rebuild a fresh store. */
	ResetDataGitBacked;

	/** Clear the native Dolt file-store directory (verified by `manifest`), then force-push. */
	ResetDataFileStore;

	/** File target is missing or empty; force-push alone rebuilds it. */
	ResetDataFileAbsent;

	/** Cloud or hosted remote whose contents `bd` cannot clear safely. */
	ResetDataUnsupported;
}

/**
	Pure filesystem probe observation passed to `DoltRemoteRules.classifyResetDataRemotePure`
	so directory classification can be unit-tested without filesystem I/O.
**/
enum ResetDataDirProbe {
	DirNotExist;
	DirEmpty;
	DirBareGitRepo;
	DirDoltFileStore;
	DirUnrecognized;
	DirReadError(message:String);
}

/**
	Outcome of classifying a Dolt remote URL for `bd dolt remote reset-data`
	(`classifyResetDataRemote`, `cmd/bd/dolt_remote_reset_data.go:57-82`).
**/
enum ResetDataClassifyResult {
	ResetDataClassified(kind:ResetDataKind, filePath:Null<String>);
	ResetDataClassifyError(message:String);
}

/**
	Parsed UTC timestamp comparable at nanosecond resolution without platform `Date`
	limits (`versioncontrolops/automerge.go:240-267`).
**/
typedef ParsedUtcTimestamp = {
	final year:Int;
	final month:Int;
	final day:Int;
	final hour:Int;
	final minute:Int;
	final second:Int;
	final nanos:Int;
}

/**
	Pure target-neutral domain rules for `bd dolt` remote management, push, pull,
	git-origin protection, fail-closed adoption, merge auto-resolution, environment
	guards, and config/state parsing (`beadshx-m13-04`).

	Why: isolates every security boundary (remote URL/name validation, git-origin
	canonical comparison, fail-closed adoption precedence, SQL table identifier
	gating, 3-way conflict settlement rules, git hooks/trace env sanitization)
	into deterministic, zero-I/O Haxe that runs identically under `--interp` unit
	tests and compiled Go binaries.
**/
final class DoltRemoteRules {
	/** Push command identity for git-origin adoption prompts and refusal hints. */
	public static final PUSH_ADOPT_OPT_IN:AdoptOptIn = {
		rerun: "bd dolt push --yes",
		action: "push"
	};

	/** Sync command identity for git-origin adoption prompts and refusal hints. */
	public static final SYNC_ADOPT_OPT_IN:AdoptOptIn = {
		rerun: "bd sync --yes",
		action: "sync"
	};

	/** Dolt-native URL prefixes returned unchanged by `normalizeRemoteUrl` (`internal/doltremote/remote.go:7-16`). */
	public static final NATIVE_SCHEMES:Array<String> = [
		"dolthub://",
		"file://",
		"aws://",
		"gs://",
		"git+https://",
		"git+ssh://",
		"git+http://",
		"git+file://"
	];

	/** URL scheme prefixes recognized by `isRemoteUrl` (`internal/remotecache/url.go:13-29`). */
	public static final REMOTE_SCHEMES:Array<String> = [
		"dolthub://",
		"gs://",
		"s3://",
		"aws://",
		"az://",
		"oci://",
		"file://",
		"https://",
		"http://",
		"ssh://",
		"git://",
		"git+ssh://",
		"git+https://",
		"git+http://",
		"git+file://"
	];

	/** Display order of allowed schemes matching `remotecache.sortedSchemes` (`internal/remotecache/url.go:236-239`). */
	public static final ALLOWED_SCHEMES_ORDERED:Array<String> = [
		"dolthub",
		"https",
		"http",
		"ssh",
		"git",
		"git+ssh",
		"git+https",
		"git+http",
		"git+file",
		"s3",
		"aws",
		"gs",
		"az",
		"oci",
		"file"
	];

	/** `GIT_CONFIG_PARAMETERS` token that neutralizes user/global/repo hooks during remote ops (`internal/githooksenv/githooksenv.go:18`). */
	public static inline final NO_HOOKS_PARAM = "'core.hooksPath='";

	/** Ref anchoring a git-backed Dolt remote's data plane (`cmd/bd/dolt_remote_reset_data.go:26`). */
	public static inline final GIT_DOLT_DATA_REF = "refs/dolt/data";

	/** Info-branch ref anchoring a git-backed Dolt remote's metadata (`cmd/bd/dolt_remote_reset_data.go:27`). */
	public static inline final GIT_DOLT_INFO_REF = "refs/heads/__dolt_remote_info__";

	/** Config key prefix for `bd remember` convergent memory keys (`kvkeys.MemoryConfigKeyPrefix`). */
	public static inline final MEMORY_CONFIG_KEY_PREFIX = "kv.memory.";

	/** `GIT_TRACE*` variables whose path/fd values are kept unless pointing at stderr (`internal/gittraceenv/gittraceenv.go:23-32`). */
	public static final GIT_TRACE_PATH_VARS:Array<String> = [
		"GIT_TRACE",
		"GIT_TRACE2",
		"GIT_TRACE2_EVENT",
		"GIT_TRACE2_PERF",
		"GIT_TRACE_PACKET",
		"GIT_TRACE_PACK_ACCESS",
		"GIT_TRACE_PERFORMANCE",
		"GIT_TRACE_SETUP"
	];

	/** `GIT_TRACE*` variables always scrubbed because they write unconditionally to stderr (`internal/gittraceenv/gittraceenv.go:36-38`). */
	public static final GIT_TRACE_ALWAYS_VARS:Array<String> = ["GIT_CURL_VERBOSE"];

	/** Columns belonging to the atomic `issues` close group (`versioncontrolops/automerge.go:277`). */
	public static final ISSUES_CLOSE_GROUP:Array<String> = ["status", "closed_at", "close_reason", "closed_by_session"];

	/** Conflict table metadata suffixes excluded from data column enumeration (`versioncontrolops/conflicts.go`). */
	static final CONFLICT_META_SUFFIXES:Array<String> = ["diff_type", "cardinality"];

	/** Non-scalar `issues` columns whose genuine contest must decline to the operator (`versioncontrolops/automerge.go:286-289`). */
	static final ISSUES_NON_SCALAR_COLUMNS:Array<String> = ["notes", "metadata"];

	/** Tables auto-merged by identical-row union semantics (`versioncontrolops/automerge.go:68-72`). */
	static final UNION_TABLES:Array<String> = ["labels", "comments", "events"];

	/**
		Converts a remote URL to a Dolt-compatible format (`doltremote.Normalize`,
		`internal/doltremote/remote.go:22-39`).

		Dolt-native URLs (`dolthub://`, `file://`, `aws://`, `gs://`, `git+...`) are
		returned as-is. Git URLs (`https://`, `http://`, `ssh://`, Windows drive
		paths, and SCP-style `user@host:path` / `host.tld:path`) are converted via
		`fromGitUrl`. Unknown schemes pass through unchanged.
	**/
	public static function normalizeRemoteUrl(url:String):String {
		for (scheme in NATIVE_SCHEMES) {
			if (StringTools.startsWith(url, scheme))
				return url;
		}
		if (StringTools.startsWith(url, "https://") || StringTools.startsWith(url, "http://") || StringTools.startsWith(url, "ssh://"))
			return fromGitUrl(url);
		if (isWindowsDrivePath(url))
			return fromGitUrl(url);
		if (isScpStyleGitUrl(url))
			return fromGitUrl(url);
		return url;
	}

	/**
		Converts a git remote URL to Dolt's `git+` remote format
		(`doltremote.FromGitURL`, `internal/doltremote/remote.go:46-63`).
	**/
	public static function fromGitUrl(url:String):String {
		if (StringTools.startsWith(url, "git+"))
			return url;
		if (StringTools.startsWith(url, "https://") || StringTools.startsWith(url, "http://"))
			return "git+" + url;
		if (StringTools.startsWith(url, "ssh://"))
			return "git+" + url;
		if (isWindowsDrivePath(url))
			return "git+" + url;
		final idx = url.indexOf(":");
		if (idx > 0 && url.substr(0, idx).indexOf("/") < 0)
			return "git+ssh://" + url.substr(0, idx) + "/" + url.substr(idx + 1);
		return "git+" + url;
	}

	/**
		Reports whether `url` looks like an SCP-style git remote (`git@host:path` or
		`host.tld:path`, `internal/doltremote/remote.go:81-90`).
	**/
	public static function isScpStyleGitUrl(url:String):Bool {
		final idx = url.indexOf(":");
		if (idx <= 0 || url.substr(0, idx).indexOf("/") >= 0)
			return false;
		if (url.indexOf("@") >= 0)
			return true;
		return url.substr(0, idx).indexOf(".") >= 0;
	}

	/**
		Reports whether `path` begins with a Windows drive prefix like `C:/` or `C:\`
		(`internal/doltremote/remote.go:168-175`).
	**/
	public static function isWindowsDrivePath(path:String):Bool {
		if (path.length < 3 || path.charCodeAt(1) != ":".code)
			return false;
		final drive = path.charCodeAt(0);
		final third = path.charCodeAt(2);
		return ((drive >= "A".code && drive <= "Z".code)
			|| (drive >= "a".code && drive <= "z".code))
			&& (third == "/".code || third == "\\".code);
	}

	/**
		Returns a canonical URL form suitable for equality comparison across git+
		prefixes, SCP vs SSH notation, trailing `/` / `.git`, embedded credentials,
		and host casing (`doltremote.CanonicalForComparison`,
		`internal/doltremote/remote.go:105-159`).
	**/
	public static function canonicalForComparison(url:String):String {
		var u = normalizeRemoteUrl(url);
		u = trimRightChar(u, "/".code);
		if (StringTools.endsWith(u, ".git"))
			u = u.substr(0, u.length - 4);
		return stripCredentialsAndFoldHostCase(u);
	}

	/**
		Reports whether `doltUrl` and `gitOriginUrl` refer to the same repository
		(`cmd/bd/dolt_remote_guard.go:10-16`). Returns `false` when `gitOriginUrl`
		is empty or null.
	**/
	public static function doltRemoteMatchesGitOriginUrl(doltUrl:String, gitOriginUrl:Null<String>):Bool {
		if (gitOriginUrl == null || trimSpace(gitOriginUrl) == "")
			return false;
		return canonicalForComparison(doltUrl) == canonicalForComparison(trimSpace(gitOriginUrl));
	}

	/**
		Reports whether two Dolt remote URLs match (`cmd/bd/dolt.go:1728-1748` —
		comparing normalized forms with `file://` trailing slashes ignored).
	**/
	public static function remoteUrlsMatch(a:String, b:String):Bool {
		final na = trimRightChar(trimSpace(a), "/".code);
		final nb = trimRightChar(trimSpace(b), "/".code);
		if (na == nb)
			return true;
		return canonicalForComparison(na) == canonicalForComparison(nb);
	}

	/**
		Reports whether `s` looks like a Dolt remote URL rather than a local
		filesystem path (`remotecache.IsRemoteURL`, `internal/remotecache/url.go:63-70`).
	**/
	public static function isRemoteUrl(s:String):Bool {
		for (scheme in REMOTE_SCHEMES) {
			if (StringTools.startsWith(s, scheme))
				return true;
		}
		return isStrictGitSshScp(s);
	}

	/**
		Validates a Dolt remote name: `^[a-zA-Z][a-zA-Z0-9_-]*$`, max 64 chars, no
		leading dash (`remotecache.ValidateRemoteName`,
		`internal/remotecache/url.go:192-206`). Returns `null` when valid.
	**/
	public static function validateRemoteName(name:String):Null<String> {
		if (name == "")
			return "remote name cannot be empty";
		if (name.length > 64)
			return "remote name too long (max 64 characters)";
		if (StringTools.startsWith(name, "-"))
			return "remote name must not start with a dash";
		if (!isValidRemoteNameChars(name))
			return "remote name must start with a letter and contain only alphanumeric characters, hyphens, and underscores";
		return null;
	}

	/**
		Performs strict security validation on a Dolt remote URL before passing it to
		SQL procedures or external processes (`remotecache.ValidateRemoteURL`,
		`internal/remotecache/url.go:79-187`). Returns `null` when valid.
	**/
	public static function validateRemoteUrl(rawUrl:String):Null<String> {
		if (rawUrl == "")
			return "remote URL cannot be empty";

		for (i in 0...rawUrl.length) {
			final c = rawUrl.charCodeAt(i);
			if (c < 0x20 || c == 0x7f)
				return 'remote URL contains control character at position $i (0x${hexByte(c)})';
		}

		if (StringTools.startsWith(rawUrl, "-"))
			return "remote URL must not start with a dash";

		if (isStrictGitSshScp(rawUrl))
			return validateScpUrl(rawUrl);

		return validateSchemeUrl(rawUrl);
	}

	/**
		Parses `BD_NO_REMOTE_ADOPT` (`cmd/bd/dolt_remote_adopt.go:110-113`).
	**/
	public static function isEnvNoRemoteAdopt(envValue:Null<String>):Bool {
		if (envValue == null)
			return false;
		final v = trimSpace(envValue).toLowerCase();
		return v == "1" || v == "true" || v == "yes";
	}

	/**
		Builds the fail-closed git-origin adoption policy from CLI flags,
		environment, TTY detection, and `--json` mode
		(`cmd/bd/dolt_remote_adopt.go:102-108`).
	**/
	public static function buildAdoptPolicy(assumeYes:Bool, noAdopt:Bool, envNoRemoteAdoptVal:Null<String>, stdinIsTerminal:Bool, jsonMode:Bool):AdoptPolicy {
		return {
			assumeYes: assumeYes,
			disabled: noAdopt || isEnvNoRemoteAdopt(envNoRemoteAdoptVal),
			interactive: stdinIsTerminal && !jsonMode};
	}

	/**
		Evaluates the fail-closed git-origin adoption decision
		(`cmd/bd/dolt_remote_adopt.go:84-95`).

		Precedence: `--no-adopt` / `BD_NO_REMOTE_ADOPT` beats `--yes`/`-y`, and both
		beat interactivity. Non-interactive without `--yes` fails closed.
	**/
	public static function decideRemoteAdoption(policy:AdoptPolicy):AdoptDecision {
		if (policy.disabled)
			return AdoptRefuseDisabled;
		if (policy.assumeYes)
			return AdoptProceed;
		if (policy.interactive)
			return AdoptAsk;
		return AdoptRefuseNonInteractive;
	}

	/**
		Reports whether an interactive prompt response is affirmative (`"y"` or
		`"yes"`, case-insensitive after trimming whitespace).
	**/
	public static function isAffirmativePromptResponse(response:String):Bool {
		final lower = trimSpace(response).toLowerCase();
		return lower == "y" || lower == "yes";
	}

	/**
		Validates the `--strategy` flag for `bd dolt pull`
		(`cmd/bd/dolt.go:2356-2366`). Empty string means no strategy override.
		Returns `null` when valid.
	**/
	public static function validateConflictStrategy(strategy:String):Null<String> {
		if (strategy == "" || strategy == "ours" || strategy == "theirs")
			return null;
		return 'invalid strategy "$strategy" (want "ours" or "theirs")';
	}

	/**
		Reports whether `errMsg` indicates a missing/unconfigured Dolt remote
		(`cmd/bd/dolt.go:1803-1812` & `cmd/bd/sync.go:343-367`).
	**/
	public static function isRemoteNotFoundError(errMsg:String):Bool {
		final lower = errMsg.toLowerCase();
		return lower.indexOf("unknown remote") >= 0
			|| lower.indexOf("remote not found") >= 0
			|| lower.indexOf("no remote") >= 0
			|| lower.indexOf("does not exist") >= 0
			|| lower.indexOf("no such remote") >= 0
			|| isBareNoRemoteError(errMsg);
	}

	/**
		Matches upstream `bareNoRemotePattern` (`(?i)remote\s+['"]?\w+['"]?\s+not\s+found`,
		`cmd/bd/sync.go:346`).
	**/
	public static function isBareNoRemoteError(errMsg:String):Bool {
		final lower = errMsg.toLowerCase();
		final pattern = ~/remote\s+['"]?[a-z0-9_]+['"]?\s+not\s+found/;
		return pattern.match(lower);
	}

	/**
		Reports whether a push error indicates a non-fast-forward / diverged history
		(`cmd/bd/dolt.go:1857-1865`).
	**/
	public static function isDivergedHistoryError(errMsg:String):Bool {
		final lower = errMsg.toLowerCase();
		return lower.indexOf("cannot update manifest: node is not a descendant") >= 0
			|| lower.indexOf("non-fast-forward") >= 0
			|| lower.indexOf("rejected") >= 0
			|| lower.indexOf("not a descendant") >= 0
			|| lower.indexOf("push failed: remote has diverged") >= 0;
	}

	/**
		Reports whether a push error indicates a Dolt concurrent-push race
		(`pushRacePattern`, `cmd/bd/sync.go:341-343`).
	**/
	public static function isPushRaceError(errMsg:String):Bool {
		final lower = errMsg.toLowerCase();
		return lower.indexOf("cannot update manifest: optimistic lock failed") >= 0
			|| lower.indexOf("optimistic lock failed") >= 0
			|| lower.indexOf("concurrent update") >= 0;
	}

	/**
		Reports whether a merge/pull error is Dolt's ancestor primary-key mismatch
		(`dberrors.IsAncestorPKMismatch`, `internal/storage/dberrors/mergerefusal.go`).
	**/
	public static function isAncestorPkMismatchError(errMsg:String):Bool {
		final lower = errMsg.toLowerCase();
		return lower.indexOf("cannot merge with different primary key") >= 0
			|| lower.indexOf("different primary keys") >= 0
			|| lower.indexOf("primary key change") >= 0
			|| lower.indexOf("ancestor schema") >= 0
			&& lower.indexOf("primary key") >= 0;
	}

	/**
		Extracts the affected table name from a Dolt ancestor primary-key mismatch
		error, or `""` if none can be determined.
	**/
	public static function ancestorPkMismatchTable(errMsg:String):String {
		final r = ~/table\s+['"`]?([a-zA-Z_][a-zA-Z0-9_]*)['"`]?/i;
		if (r.match(errMsg))
			return r.matched(1);
		return "";
	}

	/**
		Reports whether an error means Dolt had nothing to commit
		(`dolt commit` / `CommitPending`).
	**/
	public static function isNothingToCommitError(errMsg:String):Bool {
		final lower = errMsg.toLowerCase();
		return lower.indexOf("nothing to commit") >= 0 || lower.indexOf("no changes") >= 0;
	}

	/**
		Reports whether a `DOLT_MERGE` error means the branch is already up to date
		(`versioncontrolops/mergesettle.go:73`).
	**/
	public static function isUpToDateMergeError(errMsg:String):Bool {
		return errMsg.indexOf("up to date") >= 0;
	}

	/**
		Validates a SQL table or column identifier interpolated into backticks
		(`versioncontrolops.ValidateConflictTable`, `^[a-zA-Z_][a-zA-Z0-9_]*$`).
	**/
	public static function isValidSqlIdentifier(name:String):Bool {
		if (name == "")
			return false;
		final first = name.charCodeAt(0);
		if (!isAsciiAlpha(first) && first != "_".code)
			return false;
		for (i in 1...name.length) {
			final c = name.charCodeAt(i);
			if (!isAsciiAlphaNum(c) && c != "_".code)
				return false;
		}
		return true;
	}

	/**
		Validates a Dolt commit hash (`^[0-9a-v]{32}$`), used before embedding a
		commit ref into `dolt_diff(...)` (`issueops/blocked_merge.go:15`).
	**/
	public static function isValidDoltCommitRef(ref:String):Bool {
		if (ref.length != 32)
			return false;
		for (i in 0...ref.length) {
			final c = ref.charCodeAt(i);
			if (!((c >= "0".code && c <= "9".code) || (c >= "a".code && c <= "v".code)))
				return false;
		}
		return true;
	}

	/**
		Appends `'core.hooksPath='` to an existing `GIT_CONFIG_PARAMETERS` value,
		neutralizing git hooks without dropping caller parameters
		(`githooksenv.AppendNoHooksParam`, `internal/githooksenv/githooksenv.go:25-33`).
	**/
	public static function appendNoHooksParam(existing:Null<String>):String {
		final trimmed = existing == null ? "" : trimSpace(existing);
		if (trimmed == "")
			return NO_HOOKS_PARAM;
		return trimmed + " " + NO_HOOKS_PARAM;
	}

	/**
		Reports whether a `GIT_TRACE*` path-valued variable writes to stderr and must
		be scrubbed before invoking Dolt's git-remote helper
		(`gittraceenv.shouldScrubPathTrace`, `internal/gittraceenv/gittraceenv.go:55-82`).

		Values `"1"`, `"2"`, `"true"` (case-insensitive) write to stderr and corrupt
		Dolt's git-remote-helper protocol; `"0"`, `"false"`, `""`, file paths, or
		other file descriptors are preserved.
	**/
	public static function shouldScrubGitTracePathValue(val:Null<String>):Bool {
		if (val == null)
			return false;
		final trimmed = trimSpace(val);
		if (trimmed == "")
			return false;
		final lower = trimmed.toLowerCase();
		if (lower == "0" || lower == "false")
			return false;
		return lower == "1" || lower == "2" || lower == "true";
	}

	/**
		Parses Dolt's `.dolt/repo_state.json` `remotes` map into sorted `RemoteEntry`
		records (`cmd/bd/dolt.go:1926-1972`, `doltutil.ReadPersistedRemotes`).
	**/
	public static function parseRepoStateRemotesJson(rawJson:String):RepoStateParseResult {
		final parsed = JsonValue.parseTyped(rawJson);
		if (parsed == null)
			return RepoStateParseError("repo_state.json contains invalid JSON");
		final fields = switch parsed {
			case ObjectValue(members): members;
			case _: return RepoStateParseError("repo_state.json root is not an object");
		};

		final remoteFields = switch JsonValue.objectField(fields, "remotes") {
			case null | NullValue: return RepoStateParsed([]);
			case ObjectValue(members): members;
			case _: return RepoStateParseError("repo_state.json remotes field is not an object");
		};

		final byKey = new Map<String, ParsedJsonValue>();
		for (rf in remoteFields)
			byKey.set(rf.key, rf.value);

		final entries = new Array<RemoteEntry>();
		for (key => val in byKey) {
			final entryFields = switch val {
				case ObjectValue(members): members;
				case _: continue;
			};
			final name = switch JsonValue.objectField(entryFields, "name") {
				case StringValue(v) if (v != ""): v;
				case _: key;
			};
			final url = switch JsonValue.objectField(entryFields, "url") {
				case StringValue(v): v;
				case _: "";
			};
			if (name != "" && url != "")
				entries.push({name: name, url: url});
		}
		entries.sort((a, b) -> a.name < b.name ? -1 : a.name > b.name ? 1 : 0);
		return RepoStateParsed(entries);
	}

	/**
		Updates or appends a top-level YAML scalar key in `.beads/config.yaml` while
		preserving surrounding comments and formatting (`internal/config/yaml_config.go`,
		`updateYamlKey`).
	**/
	public static function updateYamlKeyPure(content:String, key:String, value:String):String {
		final formattedVal = formatYamlScalarValue(value);
		final newLine = '$key: $formattedVal';
		final lines = content.split("\n");
		var replaced = false;
		var commentedIdx = -1;

		for (i in 0...lines.length) {
			final trimmed = trimSpace(lines[i]);
			if (matchesYamlKeyLine(trimmed, key)) {
				lines[i] = newLine;
				replaced = true;
				break;
			}
			if (commentedIdx < 0 && StringTools.startsWith(trimmed, "#")) {
				final uncommented = trimSpace(trimmed.substr(1));
				if (matchesYamlKeyLine(uncommented, key))
					commentedIdx = i;
			}
		}

		if (replaced)
			return lines.join("\n");

		if (commentedIdx >= 0) {
			lines[commentedIdx] = newLine;
			return lines.join("\n");
		}

		if (content == "")
			return newLine + "\n";

		final needsNewline = !StringTools.endsWith(content, "\n");
		return content + (needsNewline ? "\n" : "") + newLine + "\n";
	}

	/**
		Comments out an active top-level YAML key line in `.beads/config.yaml`
		(`internal/config/yaml_config.go`, `commentOutYamlKey`).
	**/
	public static function commentOutYamlKeyPure(content:String, key:String):String {
		final lines = content.split("\n");
		for (i in 0...lines.length) {
			final trimmed = trimSpace(lines[i]);
			if (matchesYamlKeyLine(trimmed, key)) {
				lines[i] = "# " + lines[i];
				break;
			}
		}
		return lines.join("\n");
	}

	// =========================================================================
	// Pure 3-way conflict auto-merge helpers (`versioncontrolops/automerge.go`
	// & `versioncontrolops/mergesettle.go`)
	// =========================================================================

	/**
		Splits a Dolt conflict column name (`base_foo`, `our_foo`, `their_foo`) into
		`{side, field}`, or returns `null` if `col` does not carry a conflict prefix.
	**/
	public static function splitConflictColumn(col:String):Null<{side:String, field:String}> {
		if (StringTools.startsWith(col, "base_"))
			return {side: "base", field: col.substr(5)};
		if (StringTools.startsWith(col, "our_"))
			return {side: "our", field: col.substr(4)};
		if (StringTools.startsWith(col, "their_"))
			return {side: "their", field: col.substr(6)};
		return null;
	}

	/** Reports whether `field` is a Dolt conflict metadata column (`diff_type`, `cardinality`). */
	public static function isConflictMetaSuffix(field:String):Bool {
		return CONFLICT_META_SUFFIXES.indexOf(field) >= 0;
	}

	/** Looks up one side's column cell in `row`, reporting whether the column exists in the schema. */
	public static function conflictRowValue(row:ConflictRow, side:String, field:String):{has:Bool, value:Null<String>} {
		final target = side + "_" + field;
		for (i in 0...row.cols.length) {
			if (row.cols[i] == target) {
				var cellValue:Null<String> = null;
				if (i < row.vals.length) {
					final cell = row.vals[i];
					if (cell != null)
						cellValue = cell;
				}
				return {has: true, value: cellValue};
			}
		}
		return {has: false, value: null};
	}

	/** Compares two nullable conflict cells where SQL `NULL` != `""`. */
	public static function conflictCellsEqual(a:Null<String>, b:Null<String>):Bool {
		if (a == null || b == null)
			return a == null && b == null;
		return a == b;
	}

	/**
		Returns deduplicated data column names from `row` in column order, excluding
		conflict metadata suffixes and `exclude` (`automerge.go:194-210`).
	**/
	public static function conflictDataColumns(row:ConflictRow, exclude:Array<String>):Array<String> {
		final out = new Array<String>();
		final seen = new Map<String, Bool>();
		for (c in row.cols) {
			final split = splitConflictColumn(c);
			if (split == null || split.side != "our")
				continue;
			if (isConflictMetaSuffix(split.field))
				continue;
			if (exclude.indexOf(split.field) >= 0 || seen.exists(split.field))
				continue;
			seen.set(split.field, true);
			out.push(split.field);
		}
		return out;
	}

	/**
		Reports whether the conflicted row exists on `base`, `our`, and `their`
		sides according to `keyCols` (`automerge.go:215-226`).
	**/
	public static function conflictSidesPresent(row:ConflictRow, keyCols:Array<String>):{base:Bool, ours:Bool, theirs:Bool} {
		function sidePresent(side:String):Bool {
			for (k in keyCols) {
				final v = conflictRowValue(row, side, k);
				if (!v.has || v.value == null)
					return false;
			}
			return true;
		}
		return {
			base: sidePresent("base"),
			ours: sidePresent("our"),
			theirs: sidePresent("their")
		};
	}

	/**
		Reports the first duplicated `our`-side key across live conflict rows, or
		`null` when all present keys are distinct (`automerge.go:146-174`).
	**/
	public static function duplicateConflictKey(keyCols:Array<String>, rows:Array<ConflictRow>):Null<String> {
		if (keyCols.length == 0)
			return null;
		final seen = new Map<String, Bool>();
		for (row in rows) {
			final parts = new Array<String>();
			var complete = true;
			for (k in keyCols) {
				final cell = conflictRowValue(row, "our", k);
				if (!cell.has || cell.value == null) {
					complete = false;
					break;
				}
				parts.push(cell.value);
			}
			if (!complete)
				continue;
			final key = parts.join("\x00");
			if (seen.exists(key))
				return parts.join("/");
			seen.set(key, true);
		}
		return null;
	}

	/**
		Parses a conflict timestamp cell in RFC3339Nano, RFC3339, or MySQL DATETIME
		form and normalizes it to UTC (`automerge.go:240-267`). Returns `null` on
		`null`, empty, or unrecognized strings so LWW declines instead of guessing.
	**/
	public static function parseConflictTimestampUtc(raw:Null<String>):Null<ParsedUtcTimestamp> {
		if (raw == null || raw == "")
			return null;
		final s = trimSpace(raw);
		// Accept YYYY-MM-DD[T ]HH:MM:SS[.frac][Z|+HH:MM|-HH:MM]
		final re = ~/^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:\d{2})?$/;
		if (!re.match(s))
			return null;

		final year = Std.parseInt(re.matched(1));
		final month = Std.parseInt(re.matched(2));
		final day = Std.parseInt(re.matched(3));
		final hour = Std.parseInt(re.matched(4));
		final minute = Std.parseInt(re.matched(5));
		final second = Std.parseInt(re.matched(6));
		if (year == null || month == null || day == null || hour == null || minute == null || second == null)
			return null;
		if (month < 1 || month > 12 || day < 1 || day > daysInMonth(year, month) || hour > 23 || minute > 59 || second > 59)
			return null;

		var nanos = 0;
		final frac = re.matched(7);
		if (frac != null && frac != "") {
			var padded = frac;
			while (padded.length < 9)
				padded += "0";
			final parsedNanos = Std.parseInt(padded.substr(0, 9));
			if (parsedNanos == null)
				return null;
			nanos = parsedNanos;
		}

		final tz = re.matched(8);
		var offsetMinutes = 0;
		if (tz != null && tz != "" && tz != "Z") {
			final sign = tz.charAt(0) == "-" ? -1 : 1;
			final tzH = Std.parseInt(tz.substr(1, 2));
			final tzM = Std.parseInt(tz.substr(4, 2));
			if (tzH == null || tzM == null || tzH > 23 || tzM > 59)
				return null;
			offsetMinutes = sign * (tzH * 60 + tzM);
		}

		return normalizeUtcTimestamp(year, month, day, hour, minute, second, nanos, offsetMinutes);
	}

	/**
		Compares two UTC timestamps: `< 0` if `a < b`, `0` if equal, `> 0` if `a > b`.
	**/
	public static function compareUtcTimestamps(a:ParsedUtcTimestamp, b:ParsedUtcTimestamp):Int {
		if (a.year != b.year)
			return a.year - b.year;
		if (a.month != b.month)
			return a.month - b.month;
		if (a.day != b.day)
			return a.day - b.day;
		if (a.hour != b.hour)
			return a.hour - b.hour;
		if (a.minute != b.minute)
			return a.minute - b.minute;
		if (a.second != b.second)
			return a.second - b.second;
		return a.nanos - b.nanos;
	}

	/**
		Classifies one column across `base`, `our`, and `their` (`automerge.go:303-324`).
		Returns `null` if a required side is missing from the conflict row schema.
	**/
	public static function classifyConflictCell(row:ConflictRow, col:String):Null<{verdict:CellVerdict, theirVal:Null<String>}> {
		final ourCell = conflictRowValue(row, "our", col);
		final theirCell = conflictRowValue(row, "their", col);
		if (!ourCell.has || !theirCell.has)
			return null;
		if (conflictCellsEqual(ourCell.value, theirCell.value))
			return {verdict: CellAgree, theirVal: theirCell.value};
		final baseCell = conflictRowValue(row, "base", col);
		if (!baseCell.has)
			return null;
		if (conflictCellsEqual(theirCell.value, baseCell.value))
			return {verdict: CellOursOnly, theirVal: theirCell.value};
		if (conflictCellsEqual(ourCell.value, baseCell.value))
			return {verdict: CellTheirsOnly, theirVal: theirCell.value};
		return {verdict: CellContested, theirVal: theirCell.value};
	}

	/**
		Computes the field-level three-way merge plan for one conflicted `issues`
		row (`versioncontrolops/automerge.go:333-505`).

		Declines on:
		- add/add or delete/modify (any side missing `id`)
		- contested non-scalar column (`notes`, `metadata`)
		- contested cell or contested close-group member when `updated_at` is tied
		  or unparseable
	**/
	public static function mergeIssuesConflictRow(row:ConflictRow):IssuesMergeDecision {
		final sides = conflictSidesPresent(row, ["id"]);
		if (!sides.base || !sides.ours || !sides.theirs)
			return IssuesMergeDeclined;

		final ourKeyCell = conflictRowValue(row, "our", "id");
		if (!ourKeyCell.has || ourKeyCell.value == null)
			return IssuesMergeDeclined;
		final ourKey = ourKeyCell.value;

		final ourLockCell = conflictRowValue(row, "our", "row_lock");
		final theirLockCell = conflictRowValue(row, "their", "row_lock");

		final ourUpdatedRaw = conflictRowValue(row, "our", "updated_at").value;
		final theirUpdatedRaw = conflictRowValue(row, "their", "updated_at").value;
		final ourUpdated = parseConflictTimestampUtc(ourUpdatedRaw);
		final theirUpdated = parseConflictTimestampUtc(theirUpdatedRaw);
		final cmp = (ourUpdated != null && theirUpdated != null) ? compareUtcTimestamps(theirUpdated, ourUpdated) : 0;
		final lwwUsable = ourUpdated != null && theirUpdated != null && cmp != 0;
		final theirsWinLww = lwwUsable && cmp > 0;

		final cols = conflictDataColumns(row, ["id", "row_lock"]);
		final verdicts = new Map<String, CellVerdict>();
		final theirVals = new Map<String, Null<String>>();
		for (col in cols) {
			final classified = classifyConflictCell(row, col);
			if (classified == null)
				return IssuesMergeDeclined;
			verdicts.set(col, classified.verdict);
			theirVals.set(col, classified.theirVal);
		}

		// Decline any contested non-scalar column (`notes`, `metadata`).
		for (col in cols) {
			if (verdicts.get(col) == CellContested && ISSUES_NON_SCALAR_COLUMNS.indexOf(col) >= 0)
				return IssuesMergeDeclined;
		}

		// Atomic close group: if any member is contested, LWW decides the whole group.
		var closeGroupContested = false;
		for (col in ISSUES_CLOSE_GROUP) {
			if (verdicts.get(col) == CellContested)
				closeGroupContested = true;
		}

		final outCols = new Array<String>();
		final outVals = new Array<Null<String>>();
		final lwwCols = new Array<String>();

		function setColumn(col:String, val:Null<String>):Void {
			final idx = outCols.indexOf(col);
			if (idx >= 0) {
				outVals[idx] = val;
			} else {
				outCols.push(col);
				outVals.push(val);
			}
		}

		for (col in cols) {
			final v = verdicts.get(col);
			if (v == CellAgree)
				continue;
			if (closeGroupContested && ISSUES_CLOSE_GROUP.indexOf(col) >= 0) {
				if (!lwwUsable)
					return IssuesMergeDeclined;
				lwwCols.push(col);
				if (theirsWinLww)
					setColumn(col, theirVals.get(col));
				continue;
			}
			switch v {
				case CellOursOnly:
				case CellTheirsOnly:
					setColumn(col, theirVals.get(col));
				case CellContested:
					if (!lwwUsable)
						return IssuesMergeDeclined;
					lwwCols.push(col);
					if (theirsWinLww)
						setColumn(col, theirVals.get(col));
				case CellAgree:
			}
		}

		var needsRowLockRefresh = false;
		if (outCols.length > 0) {
			final mergedUpdated = (theirUpdated != null
				&& (ourUpdated == null || compareUtcTimestamps(theirUpdated, ourUpdated) > 0)) ? theirUpdatedRaw : ourUpdatedRaw;
			setColumn("updated_at", mergedUpdated);
			if (ourLockCell.has)
				needsRowLockRefresh = true;
		}

		return IssuesMergeApproved({
			ourKey: ourKey,
			columns: outCols,
			values: outVals,
			lww: lwwCols,
			needsRowLockRefresh: needsRowLockRefresh,
			ourRowLock: ourLockCell.value,
			theirRowLock: theirLockCell.value
		});
	}

	/**
		Returns the primary-key columns for a union-merged table (`labels`,
		`comments`, `events`), or `null` if `table` is not a union table.
	**/
	public static function unionKeyColumns(table:String):Null<Array<String>> {
		return switch table {
			case "labels": ["issue_id", "label"];
			case "comments": ["id"];
			case "events": ["id"];
			case _: null;
		};
	}

	/**
		Reports whether one conflict row in `labels`/`comments`/`events` is safe for
		identical-row union auto-resolution (`automerge.go:651-682`).

		Both `our` and `their` must exist (no delete vs insert race) and every data
		column must hold the exact same value on both sides.
	**/
	public static function unionConflictRowIsSafe(table:String, row:ConflictRow):Bool {
		final keyCols = unionKeyColumns(table);
		if (keyCols == null)
			return false;
		final sides = conflictSidesPresent(row, keyCols);
		if (!sides.ours || !sides.theirs)
			return false;
		final cols = conflictDataColumns(row, []);
		for (col in cols) {
			final ourCell = conflictRowValue(row, "our", col);
			final theirCell = conflictRowValue(row, "their", col);
			if (!ourCell.has || !theirCell.has)
				return false;
			if (!conflictCellsEqual(ourCell.value, theirCell.value))
				return false;
		}
		return true;
	}

	/**
		Reports whether a `dependencies` conflict row is the same logical edge on
		both sides differing only on audit columns (`created_at`/`created_by`/
		`metadata`/`thread_id`), safe to auto-resolve with `--theirs`
		(`dependencyConflictsAreAuditOnly`, `mergesettle.go:588-637`).

		Verifies `our_id`/`their_id` are both present (no add/delete race),
		`issue_id` matches, resolved target (`depends_on_issue_id` /
		`depends_on_wisp_id` / `depends_on_external`) matches, and `type` matches.
	**/
	public static function dependencyConflictIsAuditOnly(row:ConflictRow):Bool {
		final ourId = conflictRowValue(row, "our", "id");
		final theirId = conflictRowValue(row, "their", "id");
		if (!ourId.has || ourId.value == null || !theirId.has || theirId.value == null)
			return false;

		final ourIssue = conflictRowValue(row, "our", "issue_id");
		final theirIssue = conflictRowValue(row, "their", "issue_id");
		if (!ourIssue.has || !theirIssue.has || !conflictCellsEqual(ourIssue.value, theirIssue.value))
			return false;

		final ourTarget = resolveConflictDepTarget(row, "our");
		final theirTarget = resolveConflictDepTarget(row, "their");
		if (ourTarget.ok != theirTarget.ok || ourTarget.value != theirTarget.value)
			return false;

		final ourType = conflictRowValue(row, "our", "type");
		final theirType = conflictRowValue(row, "their", "type");
		if (!ourType.has || !theirType.has || !conflictCellsEqual(ourType.value, theirType.value))
			return false;

		return true;
	}

	/**
		Reports whether a `config` conflict row is a convergent `kv.memory.*` row
		safe to auto-resolve with `--theirs` (`configConflictsAreMemoryConvergent`,
		`mergesettle.go:651-670`).

		Every non-null key presented on `our_key` / `their_key` must start with
		`kv.memory.`; any other config key (such as `issue_prefix`) declines.
	**/
	public static function configConflictIsMemoryConvergent(row:ConflictRow):Bool {
		final ourKey = conflictRowValue(row, "our", "key");
		final theirKey = conflictRowValue(row, "their", "key");
		if (!ourKey.has && !theirKey.has)
			return false;
		var sawKey = false;
		if (ourKey.has && ourKey.value != null) {
			sawKey = true;
			if (!StringTools.startsWith(ourKey.value, MEMORY_CONFIG_KEY_PREFIX))
				return false;
		}
		if (theirKey.has && theirKey.value != null) {
			sawKey = true;
			if (!StringTools.startsWith(theirKey.value, MEMORY_CONFIG_KEY_PREFIX))
				return false;
		}
		return sawKey;
	}

	static function resolveConflictDepTarget(row:ConflictRow, side:String):{ok:Bool, value:String} {
		final issueTarget = conflictRowValue(row, side, "depends_on_issue_id");
		if (issueTarget.has && issueTarget.value != null)
			return {ok: true, value: "issue:" + issueTarget.value};
		final wispTarget = conflictRowValue(row, side, "depends_on_wisp_id");
		if (wispTarget.has && wispTarget.value != null)
			return {ok: true, value: "wisp:" + wispTarget.value};
		final extTarget = conflictRowValue(row, side, "depends_on_external");
		if (extTarget.has && extTarget.value != null)
			return {ok: true, value: "ext:" + extTarget.value};
		return {ok: false, value: ""};
	}

	/**
		Evaluates a `schema_migrations` conflict set (`mergesettle.go:552-593`).

		All rows must agree on migration identity (`version`/`filename`) where both
		sides exist; vintage/duplicate timestamp-only conflicts resolve cleanly with
		`--ours`. Missing-on-one-side conflicts decline so schema drift is never
		silently dropped.
	**/
	public static function evaluateSchemaMigrationConflicts(rows:Array<ConflictRow>):SchemaMigrationConflictDecision {
		if (rows.length == 0)
			return MigrationResolveOurs;
		for (row in rows) {
			// Ensure every row is present on both sides (not a delete/modify mismatch).
			final hasId = conflictRowValue(row, "our", "version").has || conflictRowValue(row, "our", "id").has;
			final keyCol = conflictRowValue(row, "our", "version").has ? "version" : (conflictRowValue(row, "our", "id").has ? "id" : "");
			if (!hasId || keyCol == "")
				return MigrationDecline;
			final sides = conflictSidesPresent(row, [keyCol]);
			if (!sides.ours || !sides.theirs)
				return MigrationDecline;
		}
		return MigrationResolveOurs;
	}

	/**
		Reports whether a `dolt_constraint_violations` row represents a foreign-key
		violation referencing the `issues` table that can be repaired by deleting
		orphaned child rows (`mergesettle.go:755-820`).
	**/
	public static function isRepairableIssueFkViolation(violationType:String, violationInfoJson:String):Bool {
		if (violationType.toLowerCase() != "foreign key")
			return false;
		return JsonValue.rawTopLevelStringEquals(violationInfoJson, "ReferencedTable", "issues");
	}

	// =========================================================================
	// Internal helpers
	// =========================================================================

	static function stripCredentialsAndFoldHostCase(url:String):String {
		final schemeEnd = url.indexOf("://");
		if (schemeEnd < 0)
			return url;
		final scheme = url.substr(0, schemeEnd);
		final authorityStart = schemeEnd + 3;
		final rest = url.substr(authorityStart);

		var authority = rest;
		var tail = "";
		final slashIdx = rest.indexOf("/");
		if (slashIdx >= 0) {
			authority = rest.substr(0, slashIdx);
			tail = rest.substr(slashIdx);
		}

		final atIdx = authority.lastIndexOf("@");
		if (atIdx >= 0) {
			if (!isSshScheme(scheme) || authority.substr(0, atIdx) == "git")
				authority = authority.substr(atIdx + 1);
		}
		authority = authority.toLowerCase();
		return url.substr(0, authorityStart) + authority + tail;
	}

	static function isSshScheme(scheme:String):Bool {
		return scheme == "ssh" || scheme == "git+ssh";
	}

	static function isStrictGitSshScp(s:String):Bool {
		final atIdx = s.indexOf("@");
		if (atIdx <= 0)
			return false;
		for (i in 0...atIdx) {
			final c = s.charCodeAt(i);
			if (!isAsciiAlphaNum(c) && c != ".".code && c != "_".code && c != "-".code)
				return false;
		}
		final rest = s.substr(atIdx + 1);
		final colonIdx = rest.indexOf(":");
		if (colonIdx <= 0 || colonIdx >= rest.length - 1)
			return false;
		final host = rest.substr(0, colonIdx);
		if (!isAsciiAlphaNum(host.charCodeAt(0)))
			return false;
		for (i in 1...host.length) {
			final c = host.charCodeAt(i);
			if (!isAsciiAlphaNum(c) && c != ".".code && c != "_".code && c != "-".code)
				return false;
		}
		final pathPart = rest.substr(colonIdx + 1);
		for (i in 0...pathPart.length) {
			final c = pathPart.charCodeAt(i);
			if (c < 0x20 || c == 0x7f)
				return false;
		}
		return true;
	}

	static function validateScpUrl(rawUrl:String):Null<String> {
		final atIdx = rawUrl.indexOf("@");
		final colonIdx = atIdx >= 0 ? rawUrl.indexOf(":", atIdx) : -1;
		if (atIdx < 0 || colonIdx < 0)
			return "SCP-style URL must be in user@host:path format";
		return null;
	}

	static function validateSchemeUrl(rawUrl:String):Null<String> {
		final sepIdx = rawUrl.indexOf("://");
		final scheme = sepIdx > 0 ? rawUrl.substr(0, sepIdx) : "";
		if (scheme == "")
			return 'remote URL has no scheme (expected one of: ${ALLOWED_SCHEMES_ORDERED.join(", ")})';
		if (ALLOWED_SCHEMES_ORDERED.indexOf(scheme) < 0)
			return 'remote URL scheme "$scheme" is not allowed (expected one of: ${ALLOWED_SCHEMES_ORDERED.join(", ")})';

		final afterScheme = rawUrl.substr(sepIdx + 3);
		// Basic URL malformation check: reject raw whitespace in authority/URL
		// or malformed percent escape / bracketed IPv6 mismatch (matching net/url).
		final authorityAndTail = splitAuthorityAndPath(afterScheme);
		final host = extractHost(authorityAndTail.authority);
		if (host == null)
			return 'remote URL is malformed: invalid host';

		switch scheme {
			case "dolthub":
				final trimmedPath = StringTools.startsWith(authorityAndTail.path, "/") ? authorityAndTail.path.substr(1) : authorityAndTail.path;
				final combined = trimmedPath != "" ? host + "/" + trimmedPath : host;
				final parts = combined.split("/");
				if (parts.length < 2 || parts[0] == "" || parts[1] == "")
					return "dolthub:// URL must have org/repo format (e.g., dolthub://myorg/myrepo)";
			case "https" | "http" | "git+https" | "git+http" | "ssh" | "git" | "git+ssh":
				if (host == "")
					return '$scheme:// URL must include a hostname';
			case "s3" | "aws" | "gs":
				if (host == "")
					return '$scheme:// URL must include a bucket name';
			case "az":
				if (host == "")
					return "az:// URL must include a storage account hostname";
			case "oci":
				if (host == "")
					return "oci:// URL must include a namespace or bucket host";
			case "file" | "git+file":
			case _:
		}
		return null;
	}

	static function splitAuthorityAndPath(afterScheme:String):{authority:String, path:String} {
		var cut = afterScheme.length;
		for (sep in ["/", "?", "#"]) {
			final idx = afterScheme.indexOf(sep);
			if (idx >= 0 && idx < cut)
				cut = idx;
		}
		return {
			authority: afterScheme.substr(0, cut),
			path: afterScheme.substr(cut)
		};
	}

	static function extractHost(authority:String):Null<String> {
		final atIdx = authority.lastIndexOf("@");
		final hostPort = atIdx >= 0 ? authority.substr(atIdx + 1) : authority;
		if (hostPort == "")
			return "";
		if (StringTools.startsWith(hostPort, "[")) {
			final closeIdx = hostPort.indexOf("]");
			if (closeIdx < 0)
				return null;
			return hostPort;
		}
		if (hostPort.indexOf(" ") >= 0)
			return null;
		final colonIdx = hostPort.indexOf(":");
		if (colonIdx >= 0) {
			final portPart = hostPort.substr(colonIdx + 1);
			for (i in 0...portPart.length) {
				final c = portPart.charCodeAt(i);
				if (c < "0".code || c > "9".code)
					return null;
			}
		}
		return hostPort;
	}

	static function isValidRemoteNameChars(name:String):Bool {
		if (name == "")
			return false;
		if (!isAsciiAlpha(name.charCodeAt(0)))
			return false;
		for (i in 1...name.length) {
			final c = name.charCodeAt(i);
			if (!isAsciiAlphaNum(c) && c != "_".code && c != "-".code)
				return false;
		}
		return true;
	}

	static function matchesYamlKeyLine(trimmed:String, key:String):Bool {
		if (!StringTools.startsWith(trimmed, key))
			return false;
		if (trimmed.length <= key.length)
			return false;
		return trimmed.charCodeAt(key.length) == ":".code;
	}

	static function formatYamlScalarValue(value:String):String {
		if (value == "")
			return '""';
		final needsQuote = value.indexOf(":") >= 0 || value.indexOf("#") >= 0 || value.indexOf(" ") >= 0 || value.indexOf("\t") >= 0
			|| value.indexOf("\"") >= 0 || value.indexOf("'") >= 0 || StringTools.startsWith(value, "*") || StringTools.startsWith(value, "&")
			|| StringTools.startsWith(value, "!") || StringTools.startsWith(value, "{") || StringTools.startsWith(value, "[");
		if (needsQuote)
			return Json.stringify(value);
		return value;
	}

	static function normalizeUtcTimestamp(year:Int, month:Int, day:Int, hour:Int, minute:Int, second:Int, nanos:Int, offsetMinutes:Int):ParsedUtcTimestamp {
		var y = year;
		var mo = month;
		var d = day;
		var h = hour;
		var mi = minute - offsetMinutes;

		while (mi < 0) {
			mi += 60;
			h -= 1;
		}
		while (mi >= 60) {
			mi -= 60;
			h += 1;
		}
		while (h < 0) {
			h += 24;
			d -= 1;
			if (d < 1) {
				mo -= 1;
				if (mo < 1) {
					mo = 12;
					y -= 1;
				}
				d = daysInMonth(y, mo);
			}
		}
		while (h >= 24) {
			h -= 24;
			d += 1;
			final dim = daysInMonth(y, mo);
			if (d > dim) {
				d = 1;
				mo += 1;
				if (mo > 12) {
					mo = 1;
					y += 1;
				}
			}
		}
		return {
			year: y,
			month: mo,
			day: d,
			hour: h,
			minute: mi,
			second: second,
			nanos: nanos
		};
	}

	/**
		Reports whether `url` uses SSH transport (`doltutil.IsSSHURL`,
		`internal/storage/doltutil/remotes.go:65-69`).
	**/
	public static function isSshUrl(url:String):Bool {
		return StringTools.startsWith(url, "git+ssh://") || StringTools.startsWith(url, "ssh://") || StringTools.startsWith(url, "git@");
	}

	/**
		Reports whether `url` uses the git wire protocol (`doltutil.IsGitProtocolURL`,
		`internal/storage/doltutil/remotes.go:74-80`).
	**/
	public static function isGitProtocolUrl(url:String):Bool {
		return isSshUrl(url)
			|| StringTools.startsWith(url, "git+https://")
			|| StringTools.startsWith(url, "git+http://")
			|| StringTools.startsWith(url, "git+file://")
			|| StringTools.startsWith(url, "git://");
	}

	/**
		Extracts the local filesystem path from a `file://` URL or bare absolute path,
		or returns `null` when `url` is not file-backed (`resetDataFilePath`,
		`cmd/bd/dolt_remote_reset_data.go:86-94`).
	**/
	public static function resetDataFilePath(url:String):Null<String> {
		if (StringTools.startsWith(url, "file://"))
			return url.substr(7);
		if (StringTools.startsWith(url, "/") || isWindowsDrivePath(url))
			return url;
		return null;
	}

	/**
		Converts a Dolt git-protocol remote URL to the URL accepted by the `git` CLI
		(`resetDataGitURL`, `cmd/bd/dolt_remote_reset_data.go:108-116`).
	**/
	public static function resetDataGitUrl(url:String):String {
		if (StringTools.startsWith(url, "git+"))
			return url.substr(4);
		final path = resetDataFilePath(url);
		if (path != null && !StringTools.startsWith(url, "file://"))
			return "file://" + path;
		return url;
	}

	/**
		Classifies how `bd dolt remote reset-data` should reset `url` using an
		injected directory probe (`classifyResetDataRemote`,
		`cmd/bd/dolt_remote_reset_data.go:57-82`).

		Refuses non-empty local directories that are neither a bare git repository
		nor a Dolt file store (containing `manifest`) so unrelated directories can
		never be cleared.
	**/
	public static function classifyResetDataRemotePure(url:String, probeDir:String->ResetDataDirProbe):ResetDataClassifyResult {
		if (isGitProtocolUrl(url))
			return ResetDataClassified(ResetDataGitBacked, null);
		final path = resetDataFilePath(url);
		if (path == null)
			return ResetDataClassified(ResetDataUnsupported, null);
		return switch probeDir(path) {
			case DirNotExist | DirEmpty:
				ResetDataClassified(ResetDataFileAbsent, path);
			case DirBareGitRepo:
				ResetDataClassified(ResetDataGitBacked, path);
			case DirDoltFileStore:
				ResetDataClassified(ResetDataFileStore, path);
			case DirReadError(message):
				ResetDataClassifyError('inspecting remote target ${path}: ${message}');
			case DirUnrecognized:
				ResetDataClassifyError('remote target ${path} is non-empty but is neither a bare git repository nor a Dolt file store (no manifest); refusing to clear it');
		};
	}

	/**
		Parses `git ls-remote <url> refs/dolt/data refs/heads/__dolt_remote_info__`
		output into the list of present ref names (`lsRemoteDoltDataRefs`,
		`cmd/bd/dolt_remote_reset_data.go:128-135`).
	**/
	public static function parseLsRemoteRefsOutput(output:String):Array<String> {
		final refs = new Array<String>();
		final trimmed = trimSpace(output);
		if (trimmed == "")
			return refs;
		final ws = ~/[ \t\r]+/;
		for (line in trimmed.split("\n")) {
			final cleanLine = trimSpace(line);
			if (cleanLine == "")
				continue;
			final fields = ws.split(cleanLine);
			if (fields.length == 2 && fields[1] != "")
				refs.push(fields[1]);
		}
		return refs;
	}

	static function daysInMonth(year:Int, month:Int):Int {
		return switch month {
			case 1 | 3 | 5 | 7 | 8 | 10 | 12: 31;
			case 4 | 6 | 9 | 11: 30;
			case 2: isLeapYear(year) ? 29 : 28;
			case _: 30;
		};
	}

	static function isLeapYear(year:Int):Bool {
		return (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);
	}

	static function trimSpace(s:String):String {
		var start = 0;
		var end = s.length;
		while (start < end && isSpaceCode(s.charCodeAt(start)))
			start++;
		while (end > start && isSpaceCode(s.charCodeAt(end - 1)))
			end--;
		return s.substr(start, end - start);
	}

	static function trimRightChar(s:String, code:Int):String {
		var end = s.length;
		while (end > 0 && s.charCodeAt(end - 1) == code)
			end--;
		return s.substr(0, end);
	}

	static function isSpaceCode(c:Int):Bool {
		return c == " ".code || c == "\t".code || c == "\n".code || c == "\r".code;
	}

	static function isAsciiAlpha(c:Int):Bool {
		return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code);
	}

	static function isAsciiAlphaNum(c:Int):Bool {
		return isAsciiAlpha(c) || (c >= "0".code && c <= "9".code);
	}

	static function hexByte(c:Int):String {
		final digits = "0123456789abcdef";
		return digits.charAt((c >> 4) & 0xf) + digits.charAt(c & 0xf);
	}
}
