package main

import (
	"fmt"
	"strings"
)

// CommandStep describes one CLI invocation inside a write-parity or round-trip
// scenario. Arguments may contain "{{gen_id}}", which is substituted with the
// ID captured by an earlier step that sets CaptureStdoutID.
type CommandStep struct {
	Name            string
	Args            []string
	CaptureStdoutID bool
}

// Scenario defines one M09 core mutation family tested by both two-clone
// differential parity and bidirectional cross-binary round trips.
//
// In differential mode, Oracle and Candidate each execute PrimaryStep followed
// by FollowUpStep on identical copies of the seed workspace, then both are
// read back with the oracle and compared across every table and Dolt commit
// using scripts/beadshx/logical-state.
//
// In round-trip mode:
//   - Reference: Oracle runs PrimaryStep, then Oracle runs FollowUpStep.
//   - Forward:   Candidate runs PrimaryStep, Oracle reads back & runs FollowUpStep,
//     then Candidate and Oracle both read back.
//   - Reverse:   Oracle runs PrimaryStep, Candidate reads back & runs FollowUpStep,
//     then Oracle and Candidate both read back.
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
	ReadbackChecks []CommandStep
}

// FaultProbe defines one invalid or refused write command that must exit
// non-zero and leave the logical database state byte-for-byte / row-for-row
// and commit-for-commit identical to the pre-call baseline (no normalization).
type FaultProbe struct {
	Name string
	Args []string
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
	}
}

// DefaultFaultProbes returns invalid or refused write commands that must exit
// non-zero and leave the database state strictly unchanged (zero diff with no
// normalization rules).
func DefaultFaultProbes() []FaultProbe {
	return []FaultProbe{
		{
			Name: "readonly-label-add",
			Args: []string{"--readonly", "label", "add", "test-aaa", "denied"},
		},
		{
			Name: "readonly-update",
			Args: []string{"--readonly", "update", "test-aaa", "--title", "denied"},
		},
		{
			Name: "missing-issue-update",
			Args: []string{"update", "test-missing-999", "--title", "nope"},
		},
		{
			Name: "stale-if-status-update",
			Args: []string{"update", "test-aaa", "--if-status", "closed", "--title", "stale"},
		},
		{
			Name: "empty-label-add",
			Args: []string{"label", "add", "test-aaa", ","},
		},
		{
			Name: "self-cycle-dep-add",
			Args: []string{"dep", "add", "test-aaa", "test-aaa"},
		},
	}
}

// SelectScenarios resolves a comma-separated list of scenario names or "all".
func SelectScenarios(spec string) ([]Scenario, error) {
	all := AllScenarios()
	trimmed := strings.TrimSpace(spec)
	if trimmed == "" || trimmed == "all" {
		return all, nil
	}
	byName := make(map[string]Scenario, len(all))
	for _, sc := range all {
		byName[sc.Name] = sc
	}
	seen := make(map[string]bool)
	var selected []Scenario
	for _, raw := range strings.Split(trimmed, ",") {
		name := strings.TrimSpace(raw)
		if name == "" {
			continue
		}
		sc, ok := byName[name]
		if !ok {
			return nil, fmt.Errorf("unknown scenario %q (run --list to inspect available scenarios)", name)
		}
		if !seen[name] {
			seen[name] = true
			selected = append(selected, sc)
		}
	}
	if len(selected) == 0 {
		return nil, fmt.Errorf("empty scenario selection %q", spec)
	}
	return selected, nil
}
