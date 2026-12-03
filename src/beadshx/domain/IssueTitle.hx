package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;
import haxe.io.Bytes;

/**
	The title of an issue.

	Why: upstream bounds a title in bytes, not characters, and a plain string
	hid whether a value had been checked. What: the exact bytes of the title;
	upstream never trims it. How: `parse` checks a new title as
	types.ValidateIssueTitle does; `ofStored` takes the title that the store
	returned. The description, design, acceptance criteria and notes have no
	upstream bound (they are LONGTEXT columns), so they stay plain strings;
	IssueTemplate checks their sections.
**/
abstract IssueTitle(String) {
	private inline function new(value:String) {
		this = value;
	}

	/** Upstream ValidateIssueTitle (internal/types/types.go:335-345): not empty, and at most 500 bytes. */
	public static function parse(raw:String):IssueParse<IssueTitle> {
		if (raw == "")
			return Invalid(TitleMissing);
		final bytes = Bytes.ofString(raw).length;
		return bytes > 500 ? Invalid(TitleTooLong(bytes)) : Valid(new IssueTitle(raw));
	}

	/** A title that the store returned, with its exact bytes. */
	public static inline function ofStored(raw:String):IssueTitle {
		return new IssueTitle(raw);
	}

	public inline function toString():String {
		return this;
	}
}
