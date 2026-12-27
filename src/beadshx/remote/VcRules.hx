package beadshx.remote;

/**
	Snapshot of the issue columns returned by Dolt's `dolt_diff(from, to, 'issues')`
	table function (`internal/storage/issueops/diff.go:67-102`).

	Why: upstream builds a partial `*types.Issue` with only `ID`, `Title`,
	`Description`, `Status`, and `Priority` populated; modeling that exact slice
	keeps `VcView` pure and target-neutral across `--interp` and compiled Go.
**/
typedef DiffIssueSnapshot = {
	final id:String;
	final title:String;
	final description:String;
	final status:String;
	final priority:Int;
}

/**
	One issue-level difference returned by `bd diff <from-ref> <to-ref>`
	(`internal/storage/versioned.go:19-24`).
**/
typedef DiffEntry = {
	final issueId:String;
	final diffType:String;
	final oldValue:Null<DiffIssueSnapshot>;
	final newValue:Null<DiffIssueSnapshot>;
}

/**
	Pure target-neutral domain rules and validation helpers for version-control
	commands (`bd branch`, `bd diff`, `bd vc status`, `bd vc commit`,
	`bd vc merge`; `beadshx-m13-05` Slice 1).

	Why: isolating ref validation (`issueops.ValidateRef`), branch-name sanity
	checks, merge-strategy validation, autocommit conflict detection, stdin
	newline trimming, short commit hashes, and modified-field summaries lets
	pure `--interp` unit tests verify every security and formatting boundary
	without a live Dolt database.
**/
final class VcRules {
	/** Maximum length allowed for a Dolt ref in `AS OF` / `dolt_diff` queries (`internal/storage/issueops/as_of.go:23`). */
	public static inline final MAX_REF_LEN = 128;

	/**
		Validates a Dolt commit hash or branch ref before interpolating it into
		`dolt_diff('<from>', '<to>', 'issues')` (`internal/storage/issueops/as_of.go:19-30`).

		Accepts non-empty strings up to 128 characters matching `^[a-zA-Z0-9_./-]+$`
		and rejects leading `-` so refs can never be parsed as Dolt CLI flags.
		Returns `null` when valid, or an error message when invalid.

		@param ref Commit hash, branch name, or Dolt ref to validate.
		@return `null` when valid, or an error message when invalid.
	**/
	public static function validateRef(ref:String):Null<String> {
		if (ref == "")
			return "ref cannot be empty";
		if (ref.length > MAX_REF_LEN)
			return "ref too long";
		if (StringTools.startsWith(ref, "-"))
			return "ref must not start with a dash";
		for (i in 0...ref.length) {
			final c = ref.charCodeAt(i);
			if (!isValidRefChar(c))
				return 'invalid ref format: ${ref}';
		}
		return null;
	}

	/**
		Validates a branch name for basic syntax safety: non-empty, at most 128
		characters, no leading dash, no whitespace or ASCII control characters,
		and no `..` traversal sequence. Returns `null` when valid.
	**/
	public static function validateBranchName(name:String):Null<String> {
		if (name == "")
			return "branch name cannot be empty";
		if (name.length > MAX_REF_LEN)
			return "branch name too long";
		if (StringTools.startsWith(name, "-"))
			return "branch name must not start with a dash";
		if (name.indexOf("..") >= 0)
			return 'invalid branch name: ${name}';
		for (i in 0...name.length) {
			final c = name.charCodeAt(i);
			if (c <= 0x20 || c == 0x7f)
				return 'invalid branch name: ${name}';
		}
		return null;
	}

	/**
		Validates a `--strategy` argument for `bd vc merge`
		(`versioncontrolops.ValidateConflictStrategy`, `internal/storage/versioncontrolops/conflicts.go:65-72`).

		Only `"ours"` and `"theirs"` are accepted (unlike `DoltRemoteRules.validateConflictStrategy`,
		an empty string is also rejected when this validator is called directly).
		Returns `null` when valid.
	**/
	public static function validateMergeStrategy(strategy:String):Null<String> {
		if (strategy == "ours" || strategy == "theirs")
			return null;
		return 'invalid strategy "${strategy}" (want "ours" or "theirs")';
	}

	/**
		Reports whether a `DOLT_MERGE` error is Dolt's autocommit rejection of a
		conflicted merge (`versioncontrolops.isMergeConflictAutocommitError`,
		`internal/storage/versioncontrolops/version_control.go:129-135`).
	**/
	public static function isMergeConflictAutocommitError(errMsg:String):Bool {
		if (errMsg == null || errMsg == "")
			return false;
		final lower = errMsg.toLowerCase();
		return lower.indexOf("merge conflict") >= 0 && lower.indexOf("autocommit") >= 0;
	}

	/**
		Formats the escape-hatch error appended by `versioncontrolops.Merge` when
		a bare autocommit `DOLT_MERGE` hits real conflicts
		(`internal/storage/versioncontrolops/version_control.go:114-116`).
	**/
	public static function formatMergeAutocommitConflictError(branch:String, rawErr:String):String {
		return 'merge branch ${branch}: ${rawErr} (resolve with: bd vc merge ${branch} --strategy ours|theirs)';
	}

	/**
		Validates `bd vc commit` message/stdin mutual exclusion
		(`cmd/bd/vc.go:193-196`). Returns `null` when valid.
	**/
	public static function validateCommitFlagCombination(message:String, stdinFlag:Bool):Null<String> {
		if (stdinFlag && message != "")
			return "cannot specify both --stdin and -m/--message";
		return null;
	}

	/**
		Trims trailing `\n` characters only, matching Go's
		`strings.TrimRight(string(b), "\n")` in `bd vc commit --stdin`
		(`cmd/bd/vc.go:201`, `cmd/bd/vc_test.go:105-111`).
	**/
	public static function trimTrailingNewlines(text:String):String {
		var end = text.length;
		while (end > 0 && text.charCodeAt(end - 1) == "\n".code)
			end--;
		return end == text.length ? text : text.substr(0, end);
	}

	/**
		Returns the 8-character prefix displayed in human `bd vc status` and
		`bd vc commit` output (`cmd/bd/vc.go:251,297`), safely returning the full
		string when shorter than 8 characters.
	**/
	public static function shortCommitHash(hash:String):String {
		return hash.length >= 8 ? hash.substr(0, 8) : hash;
	}

	/**
		Computes the human-readable list of changed fields for one modified issue
		in `bd diff` (`cmd/bd/diff.go:101-116`), preserving upstream's exact field
		order (`title`, `status`, `priority`, `description`).
	**/
	public static function diffModifiedChanges(oldVal:DiffIssueSnapshot, newVal:DiffIssueSnapshot):Array<String> {
		final changes = new Array<String>();
		if (oldVal.title != newVal.title)
			changes.push("title");
		if (oldVal.status != newVal.status)
			changes.push('status: ${oldVal.status} -> ${newVal.status}');
		if (oldVal.priority != newVal.priority)
			changes.push('priority: P${oldVal.priority} -> P${newVal.priority}');
		if (oldVal.description != newVal.description)
			changes.push("description");
		return changes;
	}

	static function isValidRefChar(c:Int):Bool {
		return (c >= "a".code && c <= "z".code) || (c >= "A".code && c <= "Z".code) || (c >= "0".code && c <= "9".code) || c == "_".code || c == ".".code
			|| c == "/".code || c == "-".code;
	}
}
