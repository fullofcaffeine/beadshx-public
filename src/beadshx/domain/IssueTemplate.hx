package beadshx.domain;

import beadshx.domain.IssueType.RequiredSection;

/** The fields of an issue that upstream's LintIssue reads. `Issue` has them all. */
typedef IssueTemplateView = {
	final issueType:IssueType;
	final description:String;
	final acceptanceCriteria:String;
}

/**
	Upstream ValidateTemplate (internal/validation/template.go:35-83), which
	`bd create --validate` and `bd lint` apply: null when the description
	names every section that the type requires, else the missing sections in
	the type's order. A heading matches anywhere in the text, in any case,
	without its `## `. An epic's `Success Criteria` is also met by
	`Acceptance Criteria`. Go's strings.ToLower maps U+0130 to `i` and the
	Kelvin sign to `k`, as Haxe's toLowerCase does; no other letter lowers to
	ASCII, so the ASCII headings match alike.
**/
function checkTemplate(issueType:IssueType, description:String):Null<IssueFailure> {
	final missing = missingSections(issueType, description);
	return missing.length == 0 ? null : TemplateSectionsMissing(issueType.toString(), missing);
}

/**
	Upstream LintIssue (internal/validation/template.go:85-123): the template
	check over the description and the acceptance criteria joined by a line
	feed. A non-empty acceptance criteria field also meets the `Acceptance
	Criteria` or `Success Criteria` requirement without the heading.
**/
function lintIssue(issue:IssueTemplateView):Null<IssueFailure> {
	final text = issue.acceptanceCriteria == "" ? issue.description : issue.description + "\n" + issue.acceptanceCriteria;
	var missing = missingSections(issue.issueType, text);
	if (issue.acceptanceCriteria != "")
		missing = [
			for (section in missing)
				if (!isCriteriaHeading(section.heading)) section
		];
	return missing.length == 0 ? null : TemplateSectionsMissing(issue.issueType.toString(), missing);
}

private function missingSections(issueType:IssueType, description:String):Array<RequiredSection> {
	final lowered = description.toLowerCase();
	final missing = new Array<RequiredSection>();
	for (section in issueType.requiredSections()) {
		final heading = headingText(section.heading).toLowerCase();
		if (lowered.indexOf(heading) >= 0)
			continue;
		// GH#3834: an epic accepts Acceptance Criteria for Success Criteria.
		if (issueType.toString() == "epic" && heading == "success criteria" && lowered.indexOf("acceptance criteria") >= 0)
			continue;
		missing.push(section);
	}
	return missing;
}

/** The heading without `## `, or else without `# `, as strings.TrimPrefix twice. */
private function headingText(heading:String):String {
	final withoutLevelTwo = StringTools.startsWith(heading, "## ") ? heading.substr(3) : heading;
	return StringTools.startsWith(withoutLevelTwo, "# ") ? withoutLevelTwo.substr(2) : withoutLevelTwo;
}

private function isCriteriaHeading(heading:String):Bool {
	final text = (StringTools.startsWith(heading, "## ") ? heading.substr(3) : heading).toLowerCase();
	return text == "acceptance criteria" || text == "success criteria";
}
