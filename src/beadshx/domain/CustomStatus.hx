package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;
import beadshx.store.CustomConfig.goTrimSpace;

/**
	A user-defined status with its category (upstream types.CustomStatus,
	internal/types/types.go:585-589).

	Custom statuses come from three places: the status.custom setting, which
	`parseCustomStatusConfig` checks; the custom_statuses table; and the
	fallback of ParseStatusFallback, which keeps each name of an invalid
	setting. The last two can hold names and categories that status.custom
	would refuse, so `customStatusOfStored` keeps any bytes.
**/
typedef CustomStatus = {
	final name:IssueStatus;
	final category:StatusCategory;
}

/** A custom status as the store or the configuration fallback returns it, with its exact bytes. */
function customStatusOfStored(name:String, category:String):CustomStatus {
	return {name: IssueStatus.ofStored(name), category: StatusCategory.ofStored(category)};
}

/**
	Upstream ParseCustomStatusConfig (internal/types/types.go:603-662): the
	comma-separated `name` or `name:category` entries of a status.custom
	value, each trimmed with Go's strings.TrimSpace, in their order. An empty
	entry is skipped; a name without a category is `unspecified`. The first
	refused entry decides the failure, in upstream's order of checks: the
	category, then the name's form, a built-in name, a repeated name; then more
	than 50 statuses. An empty or blank value has no custom statuses.
**/
function parseCustomStatusConfig(value:String):IssueParse<Array<CustomStatus>> {
	final statuses = new Array<CustomStatus>();
	final trimmed = goTrimSpace(value);
	if (trimmed == "")
		return Valid(statuses);
	final seen = new Map<String, Bool>();
	for (entry in trimmed.split(",")) {
		final part = goTrimSpace(entry);
		if (part == "")
			continue;
		// Split on the first colon only.
		final colon = part.indexOf(":");
		final name = colon < 0 ? part : part.substr(0, colon);
		var category = StatusCategory.UNSPECIFIED;
		if (colon >= 0) {
			final categoryText = part.substr(colon + 1);
			if (categoryText == "")
				return Invalid(CustomStatusCategoryEmpty(part));
			category = StatusCategory.ofStored(categoryText);
			if (!category.isAssignable())
				return Invalid(CustomStatusCategoryInvalid(categoryText, name));
		}
		if (!isStatusName(name))
			return Invalid(CustomStatusNameInvalid(name));
		// Upstream compares strings.ToLower(name), which the name pattern already makes lower case.
		if (IssueStatus.ofStored(name).isBuiltIn())
			return Invalid(CustomStatusBuiltInCollision(name));
		if (seen.exists(name))
			return Invalid(CustomStatusDuplicate(name));
		seen.set(name, true);
		statuses.push({name: IssueStatus.ofStored(name), category: category});
	}
	return statuses.length > 50 ? Invalid(CustomStatusesTooMany(statuses.length)) : Valid(statuses);
}

/** Upstream CustomStatusNames (internal/types/types.go:664-675): the names, in order. */
function customStatusNames(statuses:Array<CustomStatus>):Array<String> {
	return [for (status in statuses) status.name.toString()];
}

/** Upstream CustomStatusesByCategory (internal/types/types.go:677-686): the statuses of one category, in order. */
function customStatusesByCategory(statuses:Array<CustomStatus>, category:StatusCategory):Array<CustomStatus> {
	return [
		for (status in statuses)
			if (status.category.toString() == category.toString()) status
	];
}

/** Upstream statusNameRegexp `^[a-z][a-z0-9_-]*$` (internal/types/types.go:591-592), on ASCII codes, so any other letter fails. */
private function isStatusName(name:String):Bool {
	if (name == "")
		return false;
	for (index in 0...name.length) {
		final code = name.charCodeAt(index);
		final lower = code >= "a".code && code <= "z".code;
		if (!lower && (index == 0 || !(code >= "0".code && code <= "9".code || code == "_".code || code == "-".code)))
			return false;
	}
	return true;
}
