package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;

/**
	The assignee or the owner of an issue: an actor name, or empty for none.

	Why: upstream bounds these names at their VARCHAR(255) columns and compares
	two spellings of one identity as equal, and a plain string said neither.
	What: the exact bytes of the name. How: `parse` checks a new name as
	types.CheckFieldLen does, with the field name that its message shows;
	`ofStored` takes the name that the store returned. `canonicalActor` and
	`actorMatches` are upstream's identity comparison.
**/
abstract IssueActor(String) {
	private inline function new(value:String) {
		this = value;
	}

	/** Upstream CheckFieldLen (internal/types/types.go:287-303) for `field`, such as `assignee` or `owner`. */
	public static function parse(raw:String, field:String):IssueParse<IssueActor> {
		final failure = checkFieldLength(field, raw);
		return failure == null ? Valid(new IssueActor(raw)) : Invalid(failure);
	}

	/** A name that the store returned, with its exact bytes. */
	public static inline function ofStored(raw:String):IssueActor {
		return new IssueActor(raw);
	}

	/** Upstream's unassigned issue: the empty name. A blank name is a name. */
	public inline function isUnassigned():Bool {
		return this == "";
	}

	public inline function toString():String {
		return this;
	}
}

/**
	Upstream CheckFieldLen (internal/types/types.go:287-303): null when `value`
	has at most 255 characters. It counts runes, not bytes, so 255 two-byte
	characters fit. Haxe's String length counts runes here.
**/
function checkFieldLength(field:String, value:String):Null<IssueFailure> {
	return value.length > 255 ? FieldTooLong(field, value.length) : null;
}

/**
	Upstream CanonicalActor (internal/validation/issue.go:74-111): every run of
	`.`, `_` and `-` becomes one `_`, so that two layers' spellings of one
	identity, such as `gastown.mayor` and `gastown__mayor`, compare equal. The
	empty name stays empty.
**/
function canonicalActor(name:String):String {
	if (name == "")
		return "";
	final canonical = new StringBuf();
	var inSeparator = false;
	for (index in 0...name.length) {
		final character = name.charAt(index);
		if (character == "." || character == "_" || character == "-") {
			if (!inSeparator)
				canonical.add("_");
			inSeparator = true;
		} else {
			canonical.add(character);
			inSeparator = false;
		}
	}
	return canonical.toString();
}

/** Upstream ActorMatches (internal/validation/issue.go:119-121): the same bytes, or the same canonical identity. */
function actorMatches(assignee:String, actor:String):Bool {
	return assignee == actor || canonicalActor(assignee) == canonicalActor(actor);
}
