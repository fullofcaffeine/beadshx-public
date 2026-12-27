package main

import (
	"fmt"
	"strings"
)

// CommandStep describes one CLI invocation inside a write-parity, round-trip,
// or probe setup sequence. Arguments may contain "{{gen_id}}", which is
// substituted with the ID captured by an earlier step that sets CaptureStdoutID.
type CommandStep struct {
	Name            string
	Args            []string
	CaptureStdoutID bool
	CheckOutput     bool
}

// Scenario defines one M09 core mutation family tested by both two-clone
// differential parity and bidirectional cross-binary round trips.
//
// In differential mode, Oracle and Candidate each execute all EffectiveSteps()
// in lockstep on identical copies of the seed workspace, then both are read
// back with the oracle and compared across every table and Dolt commit using
// scripts/beadshx/logical-state.
//
// In round-trip mode:
//   - Reference: Oracle runs every step in EffectiveSteps().
//   - Forward:   Candidate and Oracle alternate across EffectiveSteps()
//     starting with Candidate (for 2-step scenarios: Candidate -> Oracle).
//   - Reverse:   Oracle and Candidate alternate across EffectiveSteps()
//     starting with Oracle (for 2-step scenarios: Oracle -> Candidate).
//
// Both Forward and Reverse must end in the exact same normalized logical state
// as Reference without any repair, export/import, or migration.
type Scenario struct {
	Name           string
	MilestoneTask  string
	Description    string
	UsesGenID      bool
	PrimaryStep    CommandStep
	FollowUpStep   CommandStep
	Steps          []CommandStep
	ReadbackChecks []CommandStep
}

// EffectiveSteps returns the ordered steps executed by the scenario.
func (sc Scenario) EffectiveSteps() []CommandStep {
	if len(sc.Steps) > 0 {
		return sc.Steps
	}
	return []CommandStep{sc.PrimaryStep, sc.FollowUpStep}
}

// FaultProbe defines one invalid, refused, stale-CAS, rollback, or duplicate
// write command tested for strict oracle/candidate exit-code parity and
// non-mutation invariants.
type FaultProbe struct {
	Name                   string
	Category               string
	MilestoneTask          string
	SetupSteps             []CommandStep
	Args                   []string
	ExpectedExitCode       int
	AllowZeroExit          bool
	AllowCoordinationTouch bool
}

// QualificationDrill defines one M09-11 multi-workspace or concurrent write
// qualification drill (concurrent claim race, two-way export/import roundtrip,
// or Dolt backup/restore drill).
type QualificationDrill struct {
	Name          string
	Category      string
	MilestoneTask string
	Description   string
}

// AllScenarios returns the ordered catalog of M09 core mutation families.
func AllScenarios() []Scenario {
	return []Scenario{
		{
			Name:          "label-add",
			MilestoneTask: "beadshx-m09-01",
			Description:   "Add multiple labels (including idempotent repeat) to a durable issue and continue on the opposite binary",
			PrimaryStep: CommandStep{
				Name: "add-alpha-beta",
				Args: []string{"label", "add", "test-aaa", "alpha,beta", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "add-gamma-idempotent-alpha",
				Args: []string{"label", "add", "test-aaa", "alpha,gamma", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "label-list", Args: []string{"label", "list", "test-aaa", "--json"}},
				{Name: "show", Args: []string{"show", "test-aaa", "--json"}},
			},
		},
		{
			Name:          "label-remove",
			MilestoneTask: "beadshx-m09-08",
			Description:   "Remove an existing label and add a replacement label across binaries",
			PrimaryStep: CommandStep{
				Name: "remove-smoke",
				Args: []string{"label", "remove", "test-aaa", "smoke", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "add-post-remove",
				Args: []string{"label", "add", "test-aaa", "post-remove", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "label-list", Args: []string{"label", "list", "test-aaa", "--json"}},
				{Name: "show", Args: []string{"show", "test-aaa", "--json"}},
			},
		},
		{
			Name:          "create-explicit-id",
			MilestoneTask: "beadshx-m09-02",
			Description:   "Create a durable issue with explicit --id on one binary and update/read it on the other",
			PrimaryStep: CommandStep{
				Name: "create-ccc",
				Args: []string{"create", "Third issue", "--id", "test-ccc", "--priority", "3", "--description", "Created explicitly", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "update-ccc",
				Args: []string{"update", "test-ccc", "--title", "Third issue refined", "--priority", "1", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "show", Args: []string{"show", "test-ccc", "--json"}},
				{Name: "list", Args: []string{"list", "--json"}},
				{Name: "ready", Args: []string{"ready", "--json"}},
			},
		},
		{
			Name:          "create-generated-id",
			MilestoneTask: "beadshx-m09-02",
			Description:   "Create an issue without --id, capture its generated ID, and attach a comment from the other binary",
			UsesGenID:     true,
			PrimaryStep: CommandStep{
				Name:            "create-gen",
				Args:            []string{"create", "Generated issue", "--priority", "2", "--description", "Generated ID body", "--labels", "gen", "--silent"},
				CaptureStdoutID: true,
			},
			FollowUpStep: CommandStep{
				Name: "comment-gen",
				Args: []string{"comments", "add", "{{gen_id}}", "Follow-up on generated issue", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "show-gen", Args: []string{"show", "{{gen_id}}", "--json"}},
				{Name: "comments-gen", Args: []string{"comments", "{{gen_id}}", "--json"}},
				{Name: "list", Args: []string{"list", "--json"}},
			},
		},
		{
			Name:          "update",
			MilestoneTask: "beadshx-m09-05",
			Description:   "Update title, description, and priority with --if-status guard across binaries",
			PrimaryStep: CommandStep{
				Name: "update-title-guarded",
				Args: []string{"update", "test-aaa", "--if-status", "open", "--title", "First issue updated", "--priority", "0", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "update-description",
				Args: []string{"update", "test-aaa", "--description", "Updated body text", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "show", Args: []string{"show", "test-aaa", "--json"}},
				{Name: "list", Args: []string{"list", "--json"}},
			},
		},
		{
			Name:          "claim-unclaim",
			MilestoneTask: "beadshx-m09-04",
			Description:   "Atomically claim an unassigned issue on one binary and release it with --if-assignee on the other",
			PrimaryStep: CommandStep{
				Name: "claim-bbb",
				Args: []string{"update", "test-bbb", "--claim", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "unclaim-bbb",
				Args: []string{"unclaim", "test-bbb", "--if-assignee", "fixture", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "show", Args: []string{"show", "test-bbb", "--json"}},
				{Name: "ready", Args: []string{"ready", "--json"}},
			},
		},
		{
			Name:          "close-reopen",
			MilestoneTask: "beadshx-m09-06",
			Description:   "Close an issue with a reason on one binary and reopen it with a reason on the other",
			PrimaryStep: CommandStep{
				Name: "close-aaa",
				Args: []string{"close", "test-aaa", "--reason", "done", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "reopen-aaa",
				Args: []string{"reopen", "test-aaa", "--reason", "needs follow-up", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "show", Args: []string{"show", "test-aaa", "--json"}},
				{Name: "status", Args: []string{"status", "--json"}},
				{Name: "ready", Args: []string{"ready", "--json"}},
			},
		},
		{
			Name:          "comment-add",
			MilestoneTask: "beadshx-m09-07",
			Description:   "Append comments sequentially across binaries and read back full comment history",
			PrimaryStep: CommandStep{
				Name: "comment-first",
				Args: []string{"comments", "add", "test-bbb", "First cross-binary comment", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "comment-second",
				Args: []string{"comments", "add", "test-bbb", "Second cross-binary comment", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "comments", Args: []string{"comments", "test-bbb", "--json"}},
				{Name: "show", Args: []string{"show", "test-bbb", "--json"}},
			},
		},
		{
			Name:          "dep-add-remove",
			MilestoneTask: "beadshx-m09-08",
			Description:   "Remove an existing blocking dependency on one binary and re-add it on the other",
			PrimaryStep: CommandStep{
				Name: "dep-remove-bbb-aaa",
				Args: []string{"dep", "remove", "test-bbb", "test-aaa", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "dep-add-bbb-aaa",
				Args: []string{"dep", "add", "test-bbb", "test-aaa", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "dep-list", Args: []string{"dep", "list", "test-bbb", "--json"}},
				{Name: "ready", Args: []string{"ready", "--json"}},
				{Name: "show", Args: []string{"show", "test-bbb", "--json"}},
			},
		},
		{
			Name:          "batch-deferred",
			MilestoneTask: "beadshx-m09-01",
			Description:   "Run a --dolt-auto-commit batch write leaving a dirty working set, then continue with an auto-committed write",
			PrimaryStep: CommandStep{
				Name: "label-add-batch",
				Args: []string{"--dolt-auto-commit", "batch", "label", "add", "test-aaa", "deferred-tag", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "label-add-commit",
				Args: []string{"label", "add", "test-aaa", "committed-tag", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "label-list", Args: []string{"label", "list", "test-aaa", "--json"}},
				{Name: "show", Args: []string{"show", "test-aaa", "--json"}},
			},
		},
		{
			Name:          "wisp-write",
			MilestoneTask: "beadshx-m09-01",
			Description:   "Mutate an ephemeral wisp (label + comment) across binaries without leaking into durable tables",
			PrimaryStep: CommandStep{
				Name: "wisp-label-add",
				Args: []string{"label", "add", "test-wisp-1", "ephemeral-tag", "--json"},
			},
			FollowUpStep: CommandStep{
				Name: "wisp-comment-add",
				Args: []string{"comments", "add", "test-wisp-1", "Ephemeral note", "--json"},
			},
			ReadbackChecks: []CommandStep{
				{Name: "wisp-label-list", Args: []string{"label", "list", "test-wisp-1", "--json"}},
				{Name: "wisp-show", Args: []string{"show", "test-wisp-1", "--json"}},
			},
		},
		{
			Name:          "lifecycle-stitched",
			MilestoneTask: "beadshx-m09-11",
			Description:   "Full stitched write lifecycle: create -> show -> ready -> claim -> update (notes/priority/assignee) -> comment -> label -> dep -> close -> final read (show/ready/status/events)",
			Steps: []CommandStep{
				{
					Name:        "create",
					Args:        []string{"create", "Stitched lifecycle issue", "--id", "test-life", "--priority", "2", "--description", "Initial lifecycle body", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "show-initial",
					Args:        []string{"show", "test-life", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "ready-initial",
					Args:        []string{"ready", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "claim",
					Args:        []string{"update", "test-life", "--claim", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "update-fields",
					Args:        []string{"update", "test-life", "--notes", "Lifecycle progress note", "--priority", "1", "--assignee", "worker2", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "comment-add",
					Args:        []string{"comments", "add", "test-life", "Lifecycle audit comment", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "label-add",
					Args:        []string{"label", "add", "test-life", "qualified,m09", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "dep-add",
					Args:        []string{"dep", "add", "test-bbb", "test-life", "--json"},
					CheckOutput: true,
				},
				{
					Name:        "close",
					Args:        []string{"--actor", "worker2", "close", "test-life", "--reason", "Completed stitched lifecycle qualification", "--json"},
					CheckOutput: true,
				},
			},
			ReadbackChecks: []CommandStep{
				{Name: "show-final", Args: []string{"show", "test-life", "--json"}},
				{Name: "ready-final", Args: []string{"ready", "--json"}},
				{Name: "status-final", Args: []string{"status", "--json"}},
				{Name: "events-final", Args: []string{"history", "test-life", "--events", "--json"}},
			},
		},
	}
}

// DefaultFaultProbes returns invalid, refused, stale-CAS, rollback, and
// duplicate-request probes that enforce strict oracle/candidate exit-code
// parity and zero unexpected database mutation.
func DefaultFaultProbes() []FaultProbe {
	claimAliceSetup := []CommandStep{
		{Name: "claim-aaa-alice", Args: []string{"--actor", "alice", "update", "test-aaa", "--claim", "--json"}},
	}
	closeSetup := []CommandStep{
		{Name: "close-aaa", Args: []string{"close", "test-aaa", "--reason", "pre-closed", "--json"}},
	}

	return []FaultProbe{
		// Base fault refusals
		{
			Name:          "readonly-label-add",
			Category:      "fault",
			MilestoneTask: "beadshx-m09-01",
			Args:          []string{"--readonly", "label", "add", "test-aaa", "denied"},
		},
		{
			Name:          "readonly-update",
			Category:      "fault",
			MilestoneTask: "beadshx-m09-05",
			Args:          []string{"--readonly", "update", "test-aaa", "--title", "denied"},
		},
		{
			Name:          "missing-issue-update",
			Category:      "fault",
			MilestoneTask: "beadshx-m09-05",
			Args:          []string{"update", "test-missing-999", "--title", "nope"},
		},
		{
			Name:          "empty-label-add",
			Category:      "fault",
			MilestoneTask: "beadshx-m09-01",
			Args:          []string{"label", "add", "test-aaa", ","},
		},
		{
			Name:          "self-cycle-dep-add",
			Category:      "fault",
			MilestoneTask: "beadshx-m09-08",
			Args:          []string{"dep", "add", "test-aaa", "test-aaa"},
		},

		// Stale revision / CAS guards
		{
			Name:             "stale-if-status-update",
			Category:         "stale-cas",
			MilestoneTask:    "beadshx-m09-11",
			Args:             []string{"update", "test-aaa", "--if-status", "closed", "--title", "stale"},
			ExpectedExitCode: 13,
		},
		{
			Name:             "stale-if-assignee-update",
			Category:         "stale-cas",
			MilestoneTask:    "beadshx-m09-11",
			SetupSteps:       claimAliceSetup,
			Args:             []string{"update", "test-aaa", "--if-assignee", "bob", "--title", "stale-assignee"},
			ExpectedExitCode: 13,
		},
		{
			Name:          "stale-unclaim-if-assignee",
			Category:      "stale-cas",
			MilestoneTask: "beadshx-m09-11",
			SetupSteps:    claimAliceSetup,
			Args:          []string{"--actor", "supervisor", "unclaim", "test-aaa", "--if-assignee", "bob"},
		},

		// Duplicate / idempotent / conflict request semantics
		{
			Name:          "duplicate-explicit-create",
			Category:      "duplicate",
			MilestoneTask: "beadshx-m09-11",
			Args:          []string{"create", "Duplicate explicit", "--id", "test-aaa", "--json"},
		},
		{
			Name:          "idempotent-same-actor-claim",
			Category:      "duplicate",
			MilestoneTask: "beadshx-m09-11",
			SetupSteps:    claimAliceSetup,
			Args:          []string{"--actor", "alice", "update", "test-aaa", "--claim", "--json"},
			AllowZeroExit: true,
		},
		{
			Name:          "conflict-other-actor-claim",
			Category:      "duplicate",
			MilestoneTask: "beadshx-m09-11",
			SetupSteps:    claimAliceSetup,
			Args:          []string{"--actor", "bob", "update", "test-aaa", "--claim", "--json"},
		},
		{
			Name:                   "repeat-close-closed",
			Category:               "duplicate",
			MilestoneTask:          "beadshx-m09-11",
			SetupSteps:             closeSetup,
			Args:                   []string{"close", "test-aaa", "--reason", "repeat close", "--json"},
			AllowZeroExit:          true,
			AllowCoordinationTouch: true,
		},
		{
			Name:          "repeat-label-add",
			Category:      "duplicate",
			MilestoneTask: "beadshx-m09-11",
			Args:          []string{"label", "add", "test-aaa", "smoke", "--json"},
			AllowZeroExit: true,
		},
		{
			Name:          "repeat-dep-add",
			Category:      "duplicate",
			MilestoneTask: "beadshx-m09-11",
			Args:          []string{"dep", "add", "test-bbb", "test-aaa", "--json"},
			AllowZeroExit: true,
		},

		// Rollback / atomicity probes
		{
			Name:          "rollback-invalid-parent-create",
			Category:      "rollback",
			MilestoneTask: "beadshx-m09-11",
			Args:          []string{"create", "Orphan child", "--parent", "test-missing-parent-999", "--json"},
		},
		{
			Name:          "rollback-invalid-metadata-update",
			Category:      "rollback",
			MilestoneTask: "beadshx-m09-11",
			Args:          []string{"update", "test-aaa", "--metadata", "{not-valid-json", "--json"},
		},
		{
			Name:          "rollback-blocked-close",
			Category:      "rollback",
			MilestoneTask: "beadshx-m09-11",
			Args:          []string{"close", "test-bbb", "--reason", "attempt blocked close", "--json"},
		},
		{
			Name:          "rollback-invalid-dep-create",
			Category:      "rollback",
			MilestoneTask: "beadshx-m09-11",
			Args:          []string{"create", "Must roll back", "--id", "test-roll1", "--deps", "blocked-by:test-missing-999", "--json"},
		},
	}
}

// DefaultQualificationDrills returns the M09-11 concurrency, export/import,
// and backup/restore qualification drills.
func DefaultQualificationDrills() []QualificationDrill {
	return []QualificationDrill{
		{
			Name:          "concurrent-claim-race",
			Category:      "concurrency",
			MilestoneTask: "beadshx-m09-11",
			Description:   "Spawn two concurrent candidate --claim processes with distinct actors and prove strictly one winner, identical dual readback, and valid logical state",
		},
		{
			Name:          "export-import-roundtrip",
			Category:      "export-import",
			MilestoneTask: "beadshx-m09-11",
			Description:   "Mutate workspace with candidate, export --all, import - across candidate and oracle directions, and prove logical-state equality",
		},
		{
			Name:          "backup-restore-drill",
			Category:      "backup-restore",
			MilestoneTask: "beadshx-m09-11",
			Description:   "Mutate workspace with candidate, run Dolt backup sync + force-restore drill, verify dual readback and logical-state equality with honest binary roles",
		},
	}
}

// SelectScenarios resolves a comma-separated list of core write scenarios or "all".
func SelectScenarios(spec string) ([]Scenario, error) {
	scenarios, drills, err := SelectTargets(spec)
	if err != nil {
		return nil, err
	}
	if len(scenarios) == 0 && len(drills) > 0 {
		return nil, nil
	}
	return scenarios, nil
}

// SelectTargets resolves a comma-separated list of scenario and/or drill names,
// or "all" for the complete catalog.
func SelectTargets(spec string) ([]Scenario, []QualificationDrill, error) {
	allScenarios := AllScenarios()
	allDrills := DefaultQualificationDrills()
	trimmed := strings.TrimSpace(spec)
	if trimmed == "" || trimmed == "all" {
		return allScenarios, allDrills, nil
	}

	scenariosByName := make(map[string]Scenario, len(allScenarios))
	for _, sc := range allScenarios {
		scenariosByName[sc.Name] = sc
	}
	drillsByName := make(map[string]QualificationDrill, len(allDrills))
	for _, d := range allDrills {
		drillsByName[d.Name] = d
	}

	seenScenario := make(map[string]bool)
	seenDrill := make(map[string]bool)
	var selectedScenarios []Scenario
	var selectedDrills []QualificationDrill
	for _, raw := range strings.Split(trimmed, ",") {
		name := strings.TrimSpace(raw)
		if name == "" {
			continue
		}
		if sc, ok := scenariosByName[name]; ok {
			if !seenScenario[name] {
				seenScenario[name] = true
				selectedScenarios = append(selectedScenarios, sc)
			}
			continue
		}
		if d, ok := drillsByName[name]; ok {
			if !seenDrill[name] {
				seenDrill[name] = true
				selectedDrills = append(selectedDrills, d)
			}
			continue
		}
		return nil, nil, fmt.Errorf("unknown scenario %q (run --list to inspect available scenarios and drills)", name)
	}
	if len(selectedScenarios) == 0 && len(selectedDrills) == 0 {
		return nil, nil, fmt.Errorf("empty scenario selection %q", spec)
	}
	return selectedScenarios, selectedDrills, nil
}
