package main

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

const exceptionsText = `# Policy

## Recorded exceptions

### First exception

- **Decision:** approved by the owner on 2026-11-22.
- **Details:** waiver ` + "`waiver:first`" + ` in the manifest.

#### A subsection stays in the section

Also names waiver:first-extra.

### Second exception

- **Decision:** approved by the owner on 2026-11-23.
- **Details:** waiver ` + "`waiver:second`" + `.
`

func TestMarkdownSectionEndsAtTheNextHeadingOfTheSameLevel(t *testing.T) {
	section, ok := markdownSection(exceptionsText, "First exception")
	if !ok {
		t.Fatal("markdownSection did not find the heading")
	}
	if !strings.Contains(section, "waiver:first-extra") {
		t.Errorf("the section lost its subsection:\n%s", section)
	}
	if strings.Contains(section, "waiver:second") || strings.Contains(section, "Second exception") {
		t.Errorf("the section runs into the next one:\n%s", section)
	}
	if _, ok := markdownSection(exceptionsText, "Missing"); ok {
		t.Error("markdownSection found a heading that the text does not have")
	}
	last, _ := markdownSection(exceptionsText, "Second exception")
	if !strings.Contains(last, "2026-11-23") {
		t.Errorf("the last section lost its body:\n%s", last)
	}
}

func TestContainsTokenNeedsIDBoundaries(t *testing.T) {
	cases := []struct {
		text, token string
		want        bool
	}{
		{"waiver `waiver:first` in", "waiver:first", true},
		{"names waiver:first.", "waiver:first", true},
		{"names waiver:first-extra.", "waiver:first", false},
		{"names xwaiver:first", "waiver:first", false},
		{"names waiver:first-extra and waiver:first", "waiver:first", true},
		{"on 2026-11-22.", "2026-11-22", true},
		{"on 2026-11-221", "2026-11-22", false},
		{"anything", "", false},
	}
	for _, test := range cases {
		if got := containsToken(test.text, test.token); got != test.want {
			t.Errorf("containsToken(%q, %q) = %v; want %v", test.text, test.token, got, test.want)
		}
	}
}

func approvedWaiver(id, section, decision, review string) Waiver {
	return Waiver{ID: id, Status: waiverApproved, DecisionDate: decision, ReviewTask: "beadshx-review",
		ReviewDate: review, Source: WaiverSource{Evidence: "ev:exceptions", Section: section}}
}

func TestApprovalRecordNamesTheWaiverAndItsDecisionDate(t *testing.T) {
	cases := []struct {
		name   string
		waiver Waiver
		want   []string
	}{
		{"matching record", approvedWaiver("waiver:first", "First exception", "2026-11-22", ""), nil},
		{"another exception's record", approvedWaiver("waiver:first", "Second exception", "2026-11-23", ""),
			[]string{`waiver approval record does not name the waiver: section "Second exception" of exceptions.md does not name waiver:first`}},
		{"a longer ID does not count", approvedWaiver("waiver:first-extr", "First exception", "2026-11-22", ""),
			[]string{`waiver approval record does not name the waiver: section "First exception" of exceptions.md does not name waiver:first-extr`}},
		{"wrong decision date", approvedWaiver("waiver:first", "First exception", "2026-11-23", ""),
			[]string{`waiver approval record lacks the decision date: section "First exception" of exceptions.md does not give 2026-11-23, the decision date of waiver:first`}},
	}
	for _, test := range cases {
		c := newChecker(Manifest{}, repository{}, "2026-11-30", false)
		c.checkApprovalRecord(test.waiver, exceptionsText, "exceptions.md")
		if !reflect.DeepEqual(c.errors, test.want) {
			t.Errorf("%s: errors\n got %q\nwant %q", test.name, c.errors, test.want)
		}
	}
}

func TestReviewDateFallsWithinTwelveMonthsOfTheDecision(t *testing.T) {
	outOfRange := func(review, decision, latest string) string {
		return "waiver review date out of range: waiver:w review date " + review + " must be after its decision date " +
			decision + " and no later than " + latest
	}
	cases := []struct {
		decision, review string
		want             []string
	}{
		{"2026-11-22", "", nil},
		{"2026-11-22", "2026-11-23", nil},
		{"2026-11-22", "2027-11-22", nil},
		{"2026-11-22", "2027-11-23", []string{outOfRange("2027-11-23", "2026-11-22", "2027-11-22")}},
		{"2026-11-22", "2026-11-22", []string{outOfRange("2026-11-22", "2026-11-22", "2027-11-22")}},
		{"2028-02-29", "2029-02-28", nil},
		{"2028-02-29", "2029-03-01", []string{outOfRange("2029-03-01", "2028-02-29", "2029-02-28")}},
		{"2026-11-22", "2027-02-30", []string{"invalid date: waiver:w review date 2027-02-30 is not a calendar date"}},
		{"2026-02-30", "2026-12-01", []string{"invalid date: waiver:w decision date 2026-02-30 is not a calendar date"}},
	}
	for _, test := range cases {
		// An early as-of date keeps the expiry rule out of these cases.
		c := newChecker(Manifest{}, repository{}, "2000-01-01", true)
		c.checkReviewDate(approvedWaiver("waiver:w", "", test.decision, test.review))
		if !reflect.DeepEqual(c.errors, test.want) || len(c.warnings) != 0 {
			t.Errorf("decision %s review %s: errors %q, warnings %q; want errors %q", test.decision, test.review, c.errors, c.warnings, test.want)
		}
	}
}

func TestPastReviewDateWarnsAndFailsOnlyInReleaseQualification(t *testing.T) {
	waiver := approvedWaiver("waiver:w", "", "2026-11-22", "2026-11-23")
	expired := "waiver outlives its review condition: waiver:w review date 2026-11-23 is before 2026-11-30"

	normal := newChecker(Manifest{}, repository{}, "2026-11-30", false)
	normal.checkReviewDate(waiver)
	if len(normal.errors) != 0 || len(normal.warnings) != 1 || !strings.HasPrefix(normal.warnings[0], expired) {
		t.Errorf("normal check: errors %q, warnings %q; want one warning %q", normal.errors, normal.warnings, expired)
	}

	release := newChecker(Manifest{}, repository{}, "2026-11-30", true)
	release.checkReviewDate(waiver)
	if !reflect.DeepEqual(release.errors, []string{expired}) || len(release.warnings) != 0 {
		t.Errorf("release check: errors %q, warnings %q; want the error %q", release.errors, release.warnings, expired)
	}

	for _, asOf := range []string{"2026-11-23", "2026-11-22"} {
		current := newChecker(Manifest{}, repository{}, asOf, true)
		current.checkReviewDate(waiver)
		if len(current.errors) != 0 || len(current.warnings) != 0 {
			t.Errorf("as of %s: errors %q, warnings %q; a review date that is not past is quiet", asOf, current.errors, current.warnings)
		}
	}
}

func TestFixtureVerdict(t *testing.T) {
	reject := Fixture{Filter: ".", Expect: []string{"bad thing: x"}}
	warn := Fixture{Filter: ".", Outcome: outcomeWarn, Expect: []string{"late: x"}}
	cases := []struct {
		name               string
		fixture            Fixture
		problems, warnings []string
		outcome            string
		failures           []string
	}{
		{"rejected", reject, []string{"bad thing: x y"}, nil, "rejected", nil},
		{"accepted", reject, nil, []string{"bad thing: x"}, "",
			[]string{"compatibility manifest gate accepted the invalid fixture f"}},
		{"rejected for another reason", reject, []string{"other"}, nil, "",
			[]string{"compatibility manifest fixture f failed without: bad thing: x"}},
		{"warned", warn, nil, []string{"late: x z"}, "warned", nil},
		{"failed instead of warning", warn, []string{"late: x z"}, nil, "",
			[]string{"compatibility manifest fixture f expects the gate to pass with a warning, but it failed"}},
		{"passed without the warning", warn, nil, nil, "",
			[]string{"compatibility manifest fixture f warned without: late: x"}},
	}
	for _, test := range cases {
		outcome, failures := test.fixture.verdict("f", test.problems, test.warnings)
		if outcome != test.outcome || !reflect.DeepEqual(failures, test.failures) {
			t.Errorf("%s: verdict = %q, %q; want %q, %q", test.name, outcome, failures, test.outcome, test.failures)
		}
	}
}

func TestLoadFixtureRejectsUnknownFieldsAndOutcomes(t *testing.T) {
	directory := t.TempDir()
	write := func(name, content string) string {
		path := filepath.Join(directory, name)
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	valid := write("valid.json", `{"description": "d", "filter": ".", "release": true, "outcome": "warn", "expect": ["x"]}`)
	if fixture, err := loadFixture(valid); err != nil || !fixture.Release || fixture.Outcome != outcomeWarn {
		t.Errorf("loadFixture(valid) = %+v, %v", fixture, err)
	}
	for name, content := range map[string]string{
		"misspelled.json":  `{"description": "d", "filter": ".", "relase": true, "expect": ["x"]}`,
		"outcome.json":     `{"description": "d", "filter": ".", "outcome": "pass", "expect": ["x"]}`,
		"no-expect.json":   `{"description": "d", "filter": ".", "expect": []}`,
		"no-filter.json":   `{"description": "d", "expect": ["x"]}`,
		"two-objects.json": `{"description": "d", "filter": ".", "expect": ["x"]} {}`,
	} {
		if _, err := loadFixture(write(name, content)); err == nil {
			t.Errorf("loadFixture(%s) accepted %s", name, content)
		}
	}
}
