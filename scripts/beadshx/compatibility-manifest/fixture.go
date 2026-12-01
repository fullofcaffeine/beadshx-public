package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// Fixture outcomes. A fixture expects the gate to reject the filtered
// manifest unless it says that the gate passes with a warning.
const (
	outcomeReject = "reject"
	outcomeWarn   = "warn"
)

// Fixture is one negative case of compatibility/testdata/invalid. The shell
// harness applies its jq filters; the gate (-fixture) applies its options
// and checks its outcome. Strict decoding makes a misspelled option fail
// instead of being ignored.
type Fixture struct {
	Description     string   `json:"description"`
	Filter          string   `json:"filter"`
	InventoryFilter string   `json:"inventoryFilter,omitempty"`
	CheckReport     bool     `json:"checkReport,omitempty"`
	Release         bool     `json:"release,omitempty"`
	Outcome         string   `json:"outcome,omitempty"`
	Expect          []string `json:"expect"`
}

func loadFixture(path string) (Fixture, error) {
	content, err := os.ReadFile(filepath.Clean(path))
	if err != nil {
		return Fixture{}, err
	}
	decoder := json.NewDecoder(bytes.NewReader(content))
	decoder.DisallowUnknownFields()
	var fixture Fixture
	if err := decoder.Decode(&fixture); err != nil {
		return Fixture{}, fmt.Errorf("fixture %s: %w", path, err)
	}
	switch {
	case decoder.More():
		return Fixture{}, fmt.Errorf("fixture %s: trailing data after the fixture object", path)
	case fixture.Filter == "":
		return Fixture{}, fmt.Errorf("fixture %s: no filter", path)
	case len(fixture.Expect) == 0:
		return Fixture{}, fmt.Errorf("fixture %s: no expected message", path)
	case fixture.Outcome != "" && fixture.Outcome != outcomeReject && fixture.Outcome != outcomeWarn:
		return Fixture{}, fmt.Errorf("fixture %s: outcome %q is not %s or %s", path, fixture.Outcome, outcomeReject, outcomeWarn)
	}
	return fixture, nil
}

// verdict compares one gate run with the fixture. It returns the outcome
// that the harness counts ("rejected" or "warned"), or the reasons why the
// fixture does not hold.
func (f Fixture) verdict(name string, problems, warnings []string) (string, []string) {
	if f.Outcome == outcomeWarn {
		if len(problems) > 0 {
			return "", []string{fmt.Sprintf("compatibility manifest fixture %s expects the gate to pass with a warning, but it failed", name)}
		}
		if missing := missingMessages(name, "warned", f.Expect, warnings); len(missing) > 0 {
			return "", missing
		}
		return "warned", nil
	}
	if len(problems) == 0 {
		return "", []string{"compatibility manifest gate accepted the invalid fixture " + name}
	}
	if missing := missingMessages(name, "failed", f.Expect, problems); len(missing) > 0 {
		return "", missing
	}
	return "rejected", nil
}

func missingMessages(name, verb string, expected, printed []string) []string {
	text := strings.Join(printed, "\n")
	var missing []string
	for _, message := range expected {
		if !strings.Contains(text, message) {
			missing = append(missing, fmt.Sprintf("compatibility manifest fixture %s %s without: %s", name, verb, message))
		}
	}
	return missing
}
