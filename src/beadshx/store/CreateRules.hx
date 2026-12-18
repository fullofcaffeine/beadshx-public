package beadshx.store;

import beadshx.domain.CustomStatus as DomainCustomStatus;
import beadshx.domain.HierarchicalIssueId;
import beadshx.domain.IssueId;
import beadshx.domain.IssuePriority;
import beadshx.domain.IssueStatus;
import beadshx.domain.IssueType;
import beadshx.domain.MoleculeType;
import beadshx.domain.StatusCategory;
import beadshx.domain.StorageClass;
import beadshx.domain.WispType;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.CustomConfig.isGoSpace;
import haxe.Int64;
import haxe.crypto.Sha256;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/** One dependency edge requested at issue creation time (`issueops.CreateDependency`). */
typedef CreateDependencyInput = {
	final targetId:String;
	final depType:String;
	final reverse:Bool;
	final ?metadata:String;
	final ?threadId:String;
}

/** Fanout gate dependency requested via `--waits-for` / `--waits-for-gate`. */
typedef CreateWaitsForInput = {
	final spawnerId:String;
	final gate:String;
}

/** Scalar and metadata fields for creating a single issue (`types.Issue` subset). */
typedef CreateIssueInput = {
	final id:String;
	final title:String;
	final description:String;
	final design:String;
	final acceptanceCriteria:String;
	final notes:String;
	final specId:String;
	final status:String;
	final priority:Int;
	final issueType:String;
	final assignee:String;
	final owner:String;
	final estimatedMinutes:OptionalInt;
	final createdBy:String;
	final externalRef:Null<String>;
	final sourceRepo:String;
	final sourceSystem:String;
	final metadata:Null<String>;
	final labels:Array<String>;
	final ephemeral:Bool;
	final noHistory:Bool;
	final storageClass:String;
	final wispType:String;
	final molType:String;
	final eventKind:String;
	final actor:String;
	final target:String;
	final payload:String;
	final dueAt:Null<String>;
	final deferUntil:Null<String>;
	final idPrefix:String;
	final prefixOverride:String;
}

/** Full request for creating one issue with optional parent, deps, and waits-for gate. */
typedef CreateIssueRequest = {
	final actor:String;
	final issue:CreateIssueInput;
	final parentId:String;
	final inheritLabelsFromParent:Bool;
	final dependencies:Array<CreateDependencyInput>;
	final waitsFor:Null<CreateWaitsForInput>;
	final forceIdPrefix:Bool;
	final idPrefixOverride:String;
	final yamlCustomStatuses:Array<String>;
	final yamlCustomTypes:Array<String>;
	final yamlInfraTypes:Array<String>;
}

/** One item in a batch create request (`issueops.BatchCreateItem`). */
typedef CreateBatchItemInput = {
	final issue:CreateIssueInput;
	final dependencies:Array<CreateDependencyInput>;
}

/** Request for creating multiple issues atomically (`issueops.CreateBatchRequest`). */
typedef CreateBatchRequest = {
	final actor:String;
	final items:Array<CreateBatchItemInput>;
	final forceIdPrefix:Bool;
	final provenance:String;
	final yamlCustomStatuses:Array<String>;
	final yamlCustomTypes:Array<String>;
	final yamlInfraTypes:Array<String>;
}

/** Parsed issue template from a structured markdown file (`cmd/bd/markdown.go`). */
typedef MarkdownIssueTemplate = {
	final title:String;
	final description:String;
	final design:String;
	final acceptanceCriteria:String;
	final priority:Int;
	final issueType:String;
	final assignee:String;
	final labels:Array<String>;
	final dependencies:Array<String>;
}

/** Result of parsing a markdown batch document. */
typedef MarkdownParseResult = {
	final templates:Array<MarkdownIssueTemplate>;
	final warnings:Array<String>;
}

/** Result of parsing a hierarchical child ID (`parent.childNum`). */
typedef HierarchicalChildMatch = {
	final parentId:String;
	final childNum:Int;
}

/**
	Pure, target-neutral rules for `bd create` and atomic batch create.

	Why: keeps ID hashing, adaptive hash length, `ComputeContentHash`, prefix
	validation, field bounds, dependency spec parsing/deduping, storage-class
	normalization, and markdown batch parsing 100% deterministic and testable
	without native Go or SQL dependencies, while matching upstream Go byte-for-byte.
**/
final class CreateRules {
	public static inline final MAX_FIELD_RUNES = 255;
	public static inline final MAX_TITLE_BYTES = 500;
	public static inline final MAX_DEP_TYPE_LEN = 32;
	public static inline final WAITS_FOR_ALL_CHILDREN = "all-children";
	public static inline final WAITS_FOR_ANY_CHILDREN = "any-children";
	public static inline final DEFAULT_MIN_HASH_LENGTH = 3;
	public static inline final DEFAULT_MAX_HASH_LENGTH = 8;
	public static inline final DEFAULT_MAX_COLLISION_PROB = 0.25;

	static inline final BASE36_ALPHABET = "0123456789abcdefghijklmnopqrstuvwxyz";
	static inline final HEX = "0123456789abcdef";

	static final DEFAULT_INFRA_TYPES:Array<String> = ["agent", "role", "message"];

	static final WELL_KNOWN_DEP_TYPES:Array<String> = [
		"blocks",
		"parent-child",
		"conditional-blocks",
		"waits-for",
		"related",
		"discovered-from",
		"replies-to",
		"relates-to",
		"duplicates",
		"supersedes",
		"authored-by",
		"assigned-to",
		"approved-by",
		"attests",
		"tracks",
		"until",
		"caused-by",
		"validates",
		"delegated-from"
	];

	/** Upstream `domain.DefaultInfraTypes()`. */
	public static function defaultInfraTypes():Array<String> {
		return DEFAULT_INFRA_TYPES.copy();
	}

	/**
		Upstream `idgen.EncodeBase36` (`internal/idgen/hash.go:16-43`):
		interprets `numBytes` (1..5) big-endian unsigned bytes starting at
		`offset` as an integer, encodes in lowercase base36 (`0-9a-z`),
		truncates to the least-significant `length` characters when longer, and
		left-pads with `'0'` when shorter.
	**/
	public static function encodeBase36(bytes:Bytes, offset:Int, numBytes:Int, length:Int):String {
		var value = Int64.ofInt(0);
		for (i in 0...numBytes)
			value = Int64.or(Int64.shl(value, 8), Int64.ofInt(bytes.get(offset + i)));

		final thirtySix = Int64.ofInt(36);
		var digits = "";
		if (Int64.isZero(value)) {
			digits = "0";
		} else {
			final chars = new Array<String>();
			while (!Int64.isZero(value)) {
				final dm = Int64.divMod(value, thirtySix);
				chars.push(BASE36_ALPHABET.charAt(Int64.toInt(dm.modulus)));
				value = dm.quotient;
			}
			chars.reverse();
			digits = chars.join("");
		}

		if (digits.length > length)
			return digits.substr(digits.length - length);
		if (digits.length < length)
			return StringTools.lpad(digits, "0", length);
		return digits;
	}

	/**
		Upstream `idgen.GenerateHashID` (`internal/idgen/hash.go:53-86`):
		hashes `"title|description|creator|timestampNanos|nonce"` with SHA-256,
		maps `length` (3→2, 4→3, 5→4, 6→4, 7→5, 8→5, else→3) to leading byte
		count, base36-encodes to `length` chars, and formats `"prefix-hash"`.
	**/
	public static function generateHashId(prefix:String, title:String, description:String, creator:String, timestampNanos:Int64, length:Int, nonce:Int):String {
		final content = '$title|$description|$creator|${Int64.toStr(timestampNanos)}|$nonce';
		final hash = Sha256.make(Bytes.ofString(content));
		final numBytes = switch length {
			case 3: 2;
			case 4: 3;
			case 5: 4;
			case 6: 4;
			case 7: 5;
			case 8: 5;
			case _: 3;
		};
		final shortHash = encodeBase36(hash, 0, numBytes, length);
		return '$prefix-$shortHash';
	}

	/**
		Upstream `issueops.ComputeAdaptiveLength` (`internal/storage/issueops/helpers.go:384-395`):
		birthday-paradox hash length keeping collision probability <= `maxCollisionProb`.
	**/
	public static function computeAdaptiveLength(numIssues:Int, minLength:Int, maxLength:Int, maxCollisionProb:Float):Int {
		final n:Float = numIssues;
		for (length in minLength...(maxLength + 1)) {
			final totalPossibilities = Math.pow(36.0, length);
			final exponent = -(n * n) / (2.0 * totalPossibilities);
			final prob = 1.0 - Math.exp(exponent);
			if (prob <= maxCollisionProb)
				return length;
		}
		return maxLength;
	}

	/**
		Upstream `types.Issue.ComputeContentHash` (`internal/types/types.go:195-283`):
		SHA-256 over all substantive fields in exact canonical order with `\x00`
		terminators, returning 64-char lowercase hex.
	**/
	public static function computeContentHash(issue:CreateIssueInput, status:String):String {
		final buffer = new BytesBuffer();
		inline function writeField(value:String):Void {
			buffer.add(Bytes.ofString(value));
			buffer.addByte(0);
		}
		writeField(issue.title);
		writeField(issue.description);
		writeField(issue.design);
		writeField(issue.acceptanceCriteria);
		writeField(issue.notes);
		writeField(issue.specId);
		writeField(status);
		writeField(Std.string(issue.priority));
		writeField(issue.issueType);
		writeField(issue.assignee);
		writeField(issue.owner);
		writeField(issue.createdBy);
		writeField(issue.externalRef != null ? issue.externalRef : "");
		writeField(issue.sourceSystem);
		writeField(""); // Pinned (always false on create)
		writeField(issue.metadata != null ? issue.metadata : "");
		writeField(""); // IsTemplate (always false on create)
		// BondedFrom is empty on create
		writeField(""); // AwaitType
		writeField(""); // AwaitID
		writeField("0"); // Timeout nanoseconds
		// Waiters is empty on create
		writeField(issue.molType);
		writeField(""); // WorkType
		writeField(issue.eventKind);
		writeField(issue.actor);
		writeField(issue.target);
		writeField(issue.payload);

		final sum = Sha256.make(buffer.getBytes());
		return bytesToHex(sum);
	}

	/**
		Upstream `issueops.issueCreateCoordinationKey` (`internal/storage/issueops/create_only_guard.go:36-40`):
		`issue-create/v1/<3-hex-shard>` derived from SHA-256(id).
	**/
	public static function issueCreateCoordinationKey(id:String):String {
		final sum = Sha256.make(Bytes.ofString(id));
		final shard = (sum.get(0) << 4) | (sum.get(1) >> 4);
		final hex = new StringBuf();
		hex.addChar(HEX.charCodeAt((shard >> 8) & 0x0f));
		hex.addChar(HEX.charCodeAt((shard >> 4) & 0x0f));
		hex.addChar(HEX.charCodeAt(shard & 0x0f));
		return 'issue-create/v1/${hex.toString()}';
	}

	/**
		Upstream `types.CheckFieldLen` (`internal/types/types.go:298-303`):
		counts UTF-8 runes and refuses > 255 runes.
	**/
	public static function checkFieldLen(name:String, value:String):Null<String> {
		final count = utf8RuneCount(value);
		if (count > MAX_FIELD_RUNES)
			return 'field exceeds maximum length: $name is $count characters (max $MAX_FIELD_RUNES)';
		return null;
	}

	/** Counts UTF-8 runes matching Go's `unicode/utf8.RuneCountInString`. */
	public static function utf8RuneCount(value:String):Int {
		final bytes = Bytes.ofString(value);
		final len = bytes.length;
		var index = 0;
		var count = 0;
		while (index < len) {
			final b0 = bytes.get(index);
			if (b0 < 0x80) {
				index += 1;
			} else if ((b0 & 0xe0) == 0xc0 && index + 1 < len && isUtf8Continuation(bytes.get(index + 1))) {
				final cp = ((b0 & 0x1f) << 6) | (bytes.get(index + 1) & 0x3f);
				index += cp >= 0x80 ? 2 : 1;
			} else if ((b0 & 0xf0) == 0xe0
				&& index + 2 < len
				&& isUtf8Continuation(bytes.get(index + 1))
				&& isUtf8Continuation(bytes.get(index + 2))) {
				final cp = ((b0 & 0x0f) << 12) | ((bytes.get(index + 1) & 0x3f) << 6) | (bytes.get(index + 2) & 0x3f);
				index += (cp >= 0x800 && !(cp >= 0xd800 && cp <= 0xdfff)) ? 3 : 1;
			} else if ((b0 & 0xf8) == 0xf0
				&& index + 3 < len
				&& isUtf8Continuation(bytes.get(index + 1))
				&& isUtf8Continuation(bytes.get(index + 2))
				&& isUtf8Continuation(bytes.get(index + 3))) {
				final cp = ((b0 & 0x07) << 18) | ((bytes.get(index + 1) & 0x3f) << 12) | ((bytes.get(index + 2) & 0x3f) << 6) | (bytes.get(index + 3) & 0x3f);
				index += (cp >= 0x10000 && cp <= 0x10ffff) ? 4 : 1;
			} else {
				index += 1;
			}
			count += 1;
		}
		return count;
	}

	/** Upstream `issueops.ValidateIssueIDPrefix` (`internal/storage/issueops/create.go:568-581`). */
	public static function validateIssueIdPrefix(id:String, prefix:String, allowedPrefixes:String):Null<String> {
		final cleanPrefix = StringTools.endsWith(prefix, "-") ? prefix.substr(0, prefix.length - 1) : prefix;
		if (StringTools.startsWith(id, cleanPrefix + "-"))
			return null;
		if (allowedPrefixes != "") {
			for (raw in allowedPrefixes.split(",")) {
				final allowed = goTrimSpace(raw);
				if (allowed != "" && StringTools.startsWith(id, allowed + "-"))
					return null;
			}
		}
		return 'prefix mismatch: issue ID $id does not match configured prefix $cleanPrefix';
	}

	/** Upstream `issueops.ParseHierarchicalID` (`internal/storage/issueops/create.go:585-596`). */
	public static function parseHierarchicalChildNumber(id:String):Null<HierarchicalChildMatch> {
		final hierarchical = HierarchicalIssueId.parse(IssueId.ofStored(id));
		if (hierarchical == null)
			return null;
		final num = hierarchical.childNumber();
		if (num == null)
			return null;
		return {
			parentId: hierarchical.parent().toString(),
			childNum: Int64.toInt(num)
		};
	}

	/**
		Whether `status` is a built-in status or appears in `customStatuses`
		(`types.Status.IsValidWithCustom`).
	**/
	public static function isValidStatusWithCustom(status:String, customStatuses:Array<String>):Bool {
		final domainStatuses = [
			for (name in customStatuses)
				({
					name:IssueStatus.ofStored(name), category:StatusCategory.UNSPECIFIED
				} : DomainCustomStatus)
		];
		return switch IssueStatus.parse(status, domainStatuses) {
			case Valid(_): true;
			case Invalid(_): false;
		};
	}

	/**
		Upstream `types.Issue.ValidateWithCustom` (`internal/types/types.go:377-435`)
		and `ValidatePublicCreateRequest` field bounds.
	**/
	public static function validateIssueForCreate(issue:CreateIssueInput, status:String, customStatuses:Array<String>, customTypes:Array<String>):Null<String> {
		final titleBytes = Bytes.ofString(issue.title).length;
		if (titleBytes == 0)
			return "title is required";
		if (titleBytes > MAX_TITLE_BYTES)
			return 'title must be $MAX_TITLE_BYTES characters or less (got $titleBytes)';
		if (issue.priority < 0 || issue.priority > 4)
			return 'priority must be between 0 and 4 (got ${issue.priority})';

		if (!isValidStatusWithCustom(status, customStatuses))
			return 'invalid status: $status';

		switch IssueType.parse(issue.issueType, customTypes) {
			case Valid(_):
			case Invalid(_):
				return 'invalid issue type: ${issue.issueType}';
		}

		switch issue.estimatedMinutes {
			case IntAbsent:
			case IntPresent(minutes) if (minutes < 0):
				return "estimated_minutes cannot be negative";
			case IntPresent(_):
		}

		if (issue.metadata != null && issue.metadata != "") {
			switch JsonValue.parse(issue.metadata, "metadata") {
				case Success(_):
				case Failure(_):
					return "metadata must be valid JSON";
			}
		}

		if (issue.ephemeral && issue.noHistory)
			return "ephemeral and no_history are mutually exclusive";

		final sc = StorageClass.ofStored(issue.storageClass);
		if (!sc.isValid())
			return 'invalid storage class "${issue.storageClass}" (must be versioned, unversioned, or ephemeral)';
		if (issue.storageClass != "") {
			final wispPlane = issue.ephemeral || issue.noHistory;
			if (wispPlane && issue.storageClass != "ephemeral")
				return 'storage class "${issue.storageClass}" conflicts with ephemeral/no_history (wisp-plane records are storage class ephemeral)';
			if (!wispPlane && issue.storageClass == "ephemeral")
				return "storage class ephemeral requires the ephemeral flag (create with --ephemeral)";
		}

		final assigneeErr = checkFieldLen("assignee", issue.assignee);
		if (assigneeErr != null)
			return assigneeErr;
		final ownerErr = checkFieldLen("owner", issue.owner);
		if (ownerErr != null)
			return ownerErr;
		for (label in issue.labels) {
			final labelErr = checkFieldLen("label", label);
			if (labelErr != null)
				return labelErr;
		}
		return null;
	}

	/** Upstream `resolveStorageClass` (`cmd/bd/create.go:697-716`). */
	public static function resolveStorageClass(explicit:String, configDefault:String, issueType:String):StoreResult<String> {
		final raw = explicit != "" ? explicit : configDefault;
		if (raw == "")
			return Success("");
		return switch StorageClass.parse(raw) {
			case Valid(sc):
				Success(sc.normalize().toString());
			case Invalid(_):
				final base = 'invalid storage class "$raw" (must be versioned, unversioned, or ephemeral)';
				Failure(explicit == "" ? 'config storage-class.$issueType: $base' : base);
		};
	}

	/** Upstream `canonicalDependencyType` (`cmd/bd/create_deps.go:168-175`). */
	public static function canonicalDependencyType(raw:String):String {
		return switch raw {
			case "depends-on" | "blocked-by": "blocks";
			case _: raw;
		};
	}

	/** Upstream `types.DependencyType.IsWellKnown`. */
	public static function isWellKnownDepType(depType:String):Bool {
		return WELL_KNOWN_DEP_TYPES.indexOf(depType) >= 0;
	}

	/** Upstream `createDepsAcceptedTypeList` (`cmd/bd/create.go:844-851`). */
	public static function acceptedDepTypeList():String {
		final names = ["blocked-by", "depends-on"].concat(WELL_KNOWN_DEP_TYPES);
		names.sort((a, b) -> a < b ? -1 : a == b ? 0 : 1);
		return names.join(", ");
	}

	/** Upstream `parseDepSpecs` + `dedupeDepSpecs` (`cmd/bd/create_deps.go:45-193`). */
	public static function parseDepSpecs(rawSpecs:Array<String>):StoreResult<Array<CreateDependencyInput>> {
		final parsed = new Array<CreateDependencyInput>();
		for (item in rawSpecs) {
			final raw = goTrimSpace(item);
			if (raw == "")
				continue;
			final colon = raw.indexOf(":");
			if (colon < 0) {
				parsed.push({
					targetId: raw,
					depType: "blocks",
					reverse: false
				});
				continue;
			}
			final rawType = goTrimSpace(raw.substr(0, colon));
			final target = goTrimSpace(raw.substr(colon + 1));
			final canonical = canonicalDependencyType(rawType);
			if (canonical == "" || canonical.length > MAX_DEP_TYPE_LEN)
				return Failure('invalid dependency type "$canonical" (must be non-empty, max $MAX_DEP_TYPE_LEN chars); valid types: ${acceptedDepTypeList()}');
			if (!isWellKnownDepType(canonical))
				return Failure('unknown dependency type "$canonical"; valid types: ${acceptedDepTypeList()}');
			parsed.push({
				targetId: target,
				depType: canonical,
				reverse: rawType == "blocks"
			});
		}

		// Dedupe identical (reverse, targetId) pairs and reject conflicting types (GH#4626).
		final seen = new Map<String, String>();
		final out = new Array<CreateDependencyInput>();
		for (spec in parsed) {
			final key = (spec.reverse ? "true" : "false") + "|" + spec.targetId;
			if (!seen.exists(key)) {
				seen.set(key, spec.depType);
				out.push(spec);
			} else if (seen.get(key) != spec.depType) {
				final prev = seen.get(key);
				return
					Failure('--deps cannot attach both "$prev" and "${spec.depType}" to the same target "${spec.targetId}": a target can only carry one dependency type at a time. Pick one type, or open a separate issue for the second relationship (GH#4626)');
			}
		}
		return Success(out);
	}

	/** Upstream `buildWaitsFor` (`cmd/bd/create_deps.go:199-214`). */
	public static function buildWaitsFor(spawnerId:String, gate:String, gateExplicit:Bool):StoreResult<Null<CreateWaitsForInput>> {
		final trimmed = goTrimSpace(spawnerId);
		if (trimmed == "") {
			if (gateExplicit)
				return Failure("--waits-for-gate requires --waits-for (no spawner ID specified)");
			return Success(null);
		}
		final resolvedGate = gate == "" ? WAITS_FOR_ALL_CHILDREN : gate;
		if (resolvedGate != WAITS_FOR_ALL_CHILDREN && resolvedGate != WAITS_FOR_ANY_CHILDREN)
			return Failure('invalid --waits-for-gate value "$resolvedGate" (valid: all-children, any-children)');
		return Success({spawnerId: trimmed, gate: resolvedGate});
	}

	/** Upstream `discoveredFromParentSpec` (`cmd/bd/create_deps.go:240-247`). */
	public static function discoveredFromParent(specs:Array<CreateDependencyInput>):String {
		for (spec in specs)
			if (spec.depType == "discovered-from" && spec.targetId != "")
				return spec.targetId;
		return "";
	}

	/** Upstream `mergeCreateLabels` (`cmd/bd/create.go:763-784`). */
	public static function mergeCreateLabels(labels:Array<String>, inheritedLabels:Array<String>):Array<String> {
		final merged = new Array<String>();
		final seen = new Map<String, Bool>();
		for (label in labels) {
			if (!seen.exists(label)) {
				seen.set(label, true);
				merged.push(label);
			}
		}
		for (label in inheritedLabels) {
			if (!seen.exists(label)) {
				seen.set(label, true);
				merged.push(label);
			}
		}
		return merged;
	}

	/**
		Upstream `isTestIssue` (`cmd/bd/detect_pollution.go:25-31`):
		matches `^(test|benchmark|sample|tmp|temp|debug|dummy)[-_\s]` case-insensitively.
	**/
	public static function isTestIssue(title:String):Bool {
		final lower = title.toLowerCase();
		final prefixes = ["test", "benchmark", "sample", "tmp", "temp", "debug", "dummy"];
		for (prefix in prefixes) {
			if (StringTools.startsWith(lower, prefix) && lower.length > prefix.length) {
				final nextCode = lower.charCodeAt(prefix.length);
				if (nextCode == "-".code || nextCode == "_".code || isGoSpace(nextCode))
					return true;
			}
		}
		return false;
	}

	/**
		Upstream `validation.LintIssue` for `--validate` / `validation.on-create`:
		checks whether `description` (or `acceptanceCriteria` for Acceptance
		Criteria) contains each required Markdown heading for `issueType`.
	**/
	public static function lintIssueForCreate(issueType:String, description:String, acceptanceCriteria:String):Null<String> {
		final required = IssueType.ofStored(issueType).requiredSections();
		if (required.length == 0)
			return null;
		final lowerDesc = description.toLowerCase();
		final missing = new Array<String>();
		for (section in required) {
			if (section.heading == "## Acceptance Criteria" && goTrimSpace(acceptanceCriteria) != "")
				continue;
			final headingLower = section.heading.toLowerCase();
			final bareTitle = StringTools.startsWith(headingLower, "## ") ? headingLower.substr(3) : headingLower;
			final found = lowerDesc.indexOf(headingLower) >= 0 || lowerDesc.indexOf("### " + bareTitle) >= 0;
			if (!found)
				missing.push(section.heading);
		}
		if (missing.length == 0)
			return null;
		return 'missing required section(s) for $issueType: ${missing.join(", ")}';
	}

	/** Upstream `validateMarkdownPath` (`cmd/bd/markdown.go:107-121`) pure path checks. */
	public static function validateMarkdownPathSyntax(path:String):Null<String> {
		if (path.indexOf("..") >= 0)
			return "invalid file path: directory traversal not allowed";
		final lower = path.toLowerCase();
		if (!StringTools.endsWith(lower, ".md") && !StringTools.endsWith(lower, ".markdown"))
			return "invalid file type: only .md and .markdown files are supported";
		return null;
	}

	/**
		Upstream `parseMarkdownFile` (`cmd/bd/markdown.go:166-304`):
		splits markdown on `## Title` (H2) issues and `### Section` (H3) fields
		(`Priority`, `Type`, `Description`, `Design`, `Acceptance Criteria`/`Acceptance`,
		`Assignee`, `Labels`, `Dependencies`/`Deps`).
	**/
	public static function parseMarkdownBatch(content:String):StoreResult<MarkdownParseResult> {
		final templates = new Array<MarkdownIssueTemplate>();
		final warnings = new Array<String>();

		var hasCurrent = false;
		var title = "";
		var description = "";
		var design = "";
		var acceptanceCriteria = "";
		var priority = 2;
		var issueType = "task";
		var assignee = "";
		var labels:Array<String> = [];
		var dependencies:Array<String> = [];

		var currentSection = "";
		final sectionLines = new Array<String>();

		function finalizeSection():Void {
			if (!hasCurrent || currentSection == "")
				return;
			final text = goTrimSpace(sectionLines.join("\n"));
			sectionLines.resize(0);
			if (text == "")
				return;
			switch currentSection.toLowerCase() {
				case "priority":
					switch IssuePriority.parse(text) {
						case Valid(p): priority = p.toInt();
						case Invalid(_):
					}
				case "type":
					switch IssueType.parseCoreText(text) {
						case Valid(t): issueType = t.toString();
						case Invalid(_):
							warnings.push('Warning: invalid issue type \'$text\' in \'$title\', using default \'task\'');
							issueType = "task";
					}
				case "description":
					description = text;
				case "design":
					design = text;
				case "acceptance criteria" | "acceptance":
					acceptanceCriteria = text;
				case "assignee":
					assignee = text;
				case "labels":
					labels = parseMarkdownStringList(text);
				case "dependencies" | "deps":
					dependencies = parseMarkdownStringList(text);
				case _:
			}
		}

		function flushIssue():Void {
			finalizeSection();
			if (!hasCurrent)
				return;
			templates.push({
				title: title,
				description: description,
				design: design,
				acceptanceCriteria: acceptanceCriteria,
				priority: priority,
				issueType: issueType,
				assignee: assignee,
				labels: labels,
				dependencies: dependencies
			});
		}

		final normalized = StringTools.replace(content, "\r\n", "\n");
		final lines = normalized.split("\n");
		// Drop trailing empty element produced by a final newline, matching bufio.Scanner.
		if (lines.length > 0 && lines[lines.length - 1] == "")
			lines.pop();

		for (line in lines) {
			final h2 = matchMarkdownHeading(line, 2);
			if (h2 != null) {
				flushIssue();
				hasCurrent = true;
				title = goTrimSpace(h2);
				description = "";
				design = "";
				acceptanceCriteria = "";
				priority = 2;
				issueType = "task";
				assignee = "";
				labels = [];
				dependencies = [];
				currentSection = "";
				sectionLines.resize(0);
				continue;
			}
			final h3 = matchMarkdownHeading(line, 3);
			if (h3 != null) {
				finalizeSection();
				currentSection = goTrimSpace(h3);
				continue;
			}
			if (!hasCurrent)
				continue;
			if (currentSection != "") {
				sectionLines.push(line);
			} else if (line != "") {
				if (description != "")
					description += "\n";
				description += line;
			}
		}
		flushIssue();

		if (templates.length == 0)
			return Failure("no issues found in markdown file (expected ## Issue Title format)");
		return Success({templates: templates, warnings: warnings});
	}

	/** Upstream `parseMarkdownDependencies` (`cmd/bd/markdown.go:439-466`). */
	public static function parseMarkdownDependencies(deps:Array<String>, templateTitle:String):StoreResult<Array<CreateDependencyInput>> {
		final out = new Array<CreateDependencyInput>();
		for (item in deps) {
			final raw = goTrimSpace(item);
			if (raw == "")
				continue;
			var depType = "blocks";
			var target = raw;
			final colon = raw.indexOf(":");
			if (colon >= 0) {
				depType = goTrimSpace(raw.substr(0, colon));
				target = goTrimSpace(raw.substr(colon + 1));
			}
			if (depType == "" || depType.length > MAX_DEP_TYPE_LEN)
				return Failure('invalid dependency type "$depType" for issue "$templateTitle"');
			out.push({
				targetId: target,
				depType: depType,
				reverse: false
			});
		}
		return Success(out);
	}

	/** Upstream `ValidatePublicCreateRequest` dependency & waits-for validation (`public_create.go:142-210`). */
	public static function validateCreateDependencies(issueId:String, parentId:String, dependencies:Array<CreateDependencyInput>,
			waitsFor:Null<CreateWaitsForInput>):Null<String> {
		final parentErr = checkFieldLen("parent ID", parentId);
		if (parentErr != null)
			return 'create: $parentErr';

		final edges = new Array<{src:String, dst:String, depType:String}>();
		final newMarker = issueId != "" ? issueId : "__NEW_ISSUE__";
		inline function endpointFor(id:String):String {
			return (issueId != "" && id == issueId) ? newMarker : id;
		}

		if (parentId != "")
			edges.push({src: newMarker, dst: endpointFor(parentId), depType: "parent-child"});

		for (index in 0...dependencies.length) {
			final dep = dependencies[index];
			final targetLenErr = checkFieldLen("dependency target ID", dep.targetId);
			if (targetLenErr != null)
				return 'create: dependency $index: $targetLenErr';
			if (dep.targetId == "" || dep.depType == "" || dep.depType.length > MAX_DEP_TYPE_LEN)
				return "create: dependency target and type are required";
			if (dep.metadata != null && dep.metadata != "") {
				switch JsonValue.parse(dep.metadata, "dependency metadata") {
					case Success(_):
					case Failure(_):
						return 'create: dependency $index metadata must be valid JSON';
				}
			}
			if (dep.threadId != null && dep.threadId != "") {
				final threadLenErr = checkFieldLen("dependency thread_id", dep.threadId);
				if (threadLenErr != null)
					return 'create: dependency $index: $threadLenErr';
			}
			final from = dep.reverse ? endpointFor(dep.targetId) : newMarker;
			final to = dep.reverse ? newMarker : endpointFor(dep.targetId);
			edges.push({src: from, dst: to, depType: dep.depType});
		}

		if (waitsFor != null) {
			final spawnerErr = checkFieldLen("waits-for spawner ID", waitsFor.spawnerId);
			if (spawnerErr != null)
				return 'create: $spawnerErr';
			if (waitsFor.spawnerId == ""
				|| (waitsFor.gate != "" && waitsFor.gate != WAITS_FOR_ALL_CHILDREN && waitsFor.gate != WAITS_FOR_ANY_CHILDREN))
				return "create: waits-for spawner and gate are invalid";
			edges.push({src: newMarker, dst: endpointFor(waitsFor.spawnerId), depType: "waits-for"});
		}

		final seen = new Map<String, String>();
		for (edge in edges) {
			if (edge.src == edge.dst) {
				final label = edge.src == newMarker ? issueId : edge.src;
				return 'cannot add self-dependency: $label';
			}
			final key = edge.src + "\x1f" + edge.dst;
			if (seen.exists(key)) {
				final prev = seen.get(key);
				final srcLabel = edge.src == newMarker ? issueId : edge.src;
				final dstLabel = edge.dst == newMarker ? issueId : edge.dst;
				if (prev == edge.depType)
					return 'create: duplicate dependency $srcLabel -> $dstLabel';
				return 'dependency $srcLabel -> $dstLabel already exists with type "$prev" (requested "${edge.depType}")';
			}
			seen.set(key, edge.depType);
		}
		return null;
	}

	/** Validates mol_type string, matching `types.MolType.IsValid`. */
	public static function validateMolType(raw:String):Null<String> {
		return switch MoleculeType.parse(raw) {
			case Valid(_): null;
			case Invalid(_): 'invalid mol-type "$raw" (must be swarm, patrol, or work)';
		};
	}

	/** Validates wisp_type string, matching `types.WispType.IsValid`. */
	public static function validateWispType(raw:String):Null<String> {
		return switch WispType.parse(raw) {
			case Valid(_): null;
			case Invalid(_): 'invalid wisp-type "$raw" (must be heartbeat, ping, patrol, gc_report, recovery, error, or escalation)';
		};
	}

	static function matchMarkdownHeading(line:String, hashes:Int):Null<String> {
		final prefix = hashes == 2 ? "##" : "###";
		if (!StringTools.startsWith(line, prefix) || line.length <= prefix.length)
			return null;
		// `^##\s+(.+)$` requires whitespace immediately after `##`, so `###` does not match H2.
		if (!isGoSpace(line.charCodeAt(prefix.length)))
			return null;
		var index = prefix.length;
		while (index < line.length && isGoSpace(line.charCodeAt(index)))
			index++;
		if (index >= line.length)
			return null;
		return line.substr(index);
	}

	static function parseMarkdownStringList(content:String):Array<String> {
		final items = new Array<String>();
		var start = 0;
		for (i in 0...(content.length + 1)) {
			final atEnd = i == content.length;
			final isSep = atEnd || content.charAt(i) == "," || content.charAt(i) == " " || content.charAt(i) == "\n";
			if (isSep) {
				if (i > start) {
					final piece = goTrimSpace(content.substring(start, i));
					if (piece != "")
						items.push(piece);
				}
				start = i + 1;
			}
		}
		return items;
	}

	static inline function isUtf8Continuation(byte:Int):Bool {
		return (byte & 0xc0) == 0x80;
	}

	static function bytesToHex(bytes:Bytes):String {
		final out = new StringBuf();
		for (i in 0...bytes.length) {
			final value = bytes.get(i);
			out.addChar(HEX.charCodeAt((value >> 4) & 0x0f));
			out.addChar(HEX.charCodeAt(value & 0x0f));
		}
		return out.toString();
	}
}
