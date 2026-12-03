package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;
import beadshx.store.CustomConfig.goTrimSpace;

/**
	A section that an issue type asks its description to have (upstream
	types.RequiredSection, internal/types/types.go:797-802).
**/
typedef RequiredSection = {
	/** The Markdown heading, such as `## Steps to Reproduce`. */
	final heading:String;

	/** What the section should say. */
	final hint:String;
}

/**
	The type of an issue, such as `bug`, `task`, `event` or a custom type.

	Why: a plain string could hold any text, and nothing said whether it was a
	core work type, the internal `event` type, a configured custom type or a
	stored value. What: the exact bytes of one type, with upstream's built-in
	types as constants (types.IssueType, internal/types/types.go:704-760).
	How: `parse` checks a type as upstream's issue check does; `parseCoreText`
	reads a type that a user typed, as validation.ParseIssueType does;
	`ofStored` takes a type that the store returned, which upstream never
	checks again. A custom type is a name of the effective types.custom list
	(see beadshx.store.CustomConfig.effectiveCustomTypes).
**/
abstract IssueType(String) {
	public static final BUG = new IssueType("bug");
	public static final FEATURE = new IssueType("feature");
	public static final TASK = new IssueType("task");
	public static final EPIC = new IssueType("epic");
	public static final CHORE = new IssueType("chore");
	public static final DECISION = new IssueType("decision");
	public static final MESSAGE = new IssueType("message");

	/** Swarm coordination (`bd mol pour`, `bd mol wisp`, `bd mol bond`). */
	public static final MOLECULE = new IssueType("molecule");

	/** Async coordination (`bd gate`, formula gate steps). */
	public static final GATE = new IssueType("gate");

	/** A timeboxed investigation. */
	public static final SPIKE = new IssueType("spike");

	public static final STORY = new IssueType("story");

	/** Marks the completion of a set of issues; it holds no work itself. */
	public static final MILESTONE = new IssueType("milestone");

	/** The audit trail of `bd set-state`: built in, but not a core work type (internal/types/types.go:724-728). */
	public static final EVENT = new IssueType("event");

	private inline function new(value:String) {
		this = value;
	}

	/** Upstream AllIssueTypes, in its order: the core types, without `event` (internal/types/types.go:739-745). */
	public static function coreTypes():Array<IssueType> {
		return [
			BUG, FEATURE, TASK, EPIC, CHORE, DECISION, MESSAGE, MOLECULE, GATE, SPIKE, STORY, MILESTONE
		];
	}

	/**
		Upstream IssueType.IsValidWithCustom (internal/types/types.go:762-775), as
		the issue check applies it (:387-389): a built-in type, `event` included,
		or exactly one of the configured custom types.
	**/
	public static function parse(raw:String, customTypes:Array<String>):IssueParse<IssueType> {
		final issueType = new IssueType(raw);
		return issueType.isBuiltIn() || customTypes.indexOf(raw) >= 0 ? Valid(issueType) : Invalid(IssueTypeInvalid(raw));
	}

	/**
		Upstream validation.ParseIssueType (internal/validation/bead.go:29-43):
		the text trimmed with Go's strings.TrimSpace and normalized, then a core
		type. The failure shows the text as given. `event` and custom types fail.
	**/
	public static function parseCoreText(content:String):IssueParse<IssueType> {
		final issueType = new IssueType(goTrimSpace(content)).normalize();
		return issueType.isCoreType() ? Valid(issueType) : Invalid(IssueTypeInvalid(content));
	}

	/** A type that the store returned. The store is the authority for its own rows, so any bytes are kept. */
	public static inline function ofStored(raw:String):IssueType {
		return new IssueType(raw);
	}

	/** Upstream IssueType.IsValid: one of the core types of `coreTypes`. */
	public function isCoreType():Bool {
		return switch this {
			case "bug" | "feature" | "task" | "epic" | "chore" | "decision" | "message" | "molecule" | "gate" | "spike" | "story" | "milestone": true;
			case _: false;
		};
	}

	/** Upstream IssueType.IsBuiltIn (internal/types/types.go:754-760): a core type or `event`. */
	public function isBuiltIn():Bool {
		return isCoreType() || this == "event";
	}

	/**
		Upstream IssueType.Normalize (internal/types/types.go:777-795): an alias
		of a core type, compared in lower case, becomes that type; any other value
		stays as it is. `bd create` uses it. Go's strings.ToLower maps U+0130 to
		`i` and the Kelvin sign to `k`, as Haxe's toLowerCase does.
	**/
	public function normalize():IssueType {
		return switch this.toLowerCase() {
			case "enhancement" | "feat": FEATURE;
			case "dec" | "adr": DECISION;
			case "investigation" | "timebox": SPIKE;
			case "user-story" | "user_story": STORY;
			case "ms": MILESTONE;
			case _: new IssueType(this);
		};
	}

	/** Upstream SetDefaults (internal/types/types.go:499-501): an empty type reads as `task`. */
	public function orDefault():IssueType {
		return this == "" ? TASK : new IssueType(this);
	}

	/**
		Upstream IssueType.RequiredSections (internal/types/types.go:804-836): the
		sections that `bd lint` and `bd create --validate` look for. Chore,
		milestone, the internal and the custom types require none.
	**/
	public function requiredSections():Array<RequiredSection> {
		return switch this {
			case "bug": [
					{heading: "## Steps to Reproduce", hint: "Describe how to reproduce the bug"},
					{heading: "## Acceptance Criteria", hint: "Define criteria to verify the fix"}
				];
			case "task" | "feature" | "story": [
					{heading: "## Acceptance Criteria", hint: "Define criteria to verify completion"}
				];
			case "epic": [{heading: "## Success Criteria", hint: "Define high-level success criteria"}];
			case "decision": [
					{heading: "## Decision", hint: "Summarize what was decided"},
					{heading: "## Rationale", hint: "Explain why this option was chosen"},
					{heading: "## Alternatives Considered", hint: "List alternatives and why they were rejected"}
				];
			case "spike": [
					{heading: "## Goal", hint: "What question does this spike answer?"},
					{heading: "## Findings", hint: "What was learned? (fill in when complete)"}
				];
			case _: [];
		};
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream utils.NormalizeIssueType (internal/utils/strings.go:5-23), the
	other alias table: `bd list` and `bd ready` expand `mr`, `feat`, `mol`,
	`enhancement`, `dec` and `adr` in `--type` and `--exclude-type`, compared
	in lower case. Any other text, `investigation` and `ms` included, stays as
	it is. `bd count --type` and `bd search --type` use neither table.
**/
function normalizeIssueTypeAlias(raw:String):String {
	return switch raw.toLowerCase() {
		case "mr": "merge-request";
		case "feat" | "enhancement": "feature";
		case "mol": "molecule";
		case "dec" | "adr": "decision";
		case _: raw;
	};
}
