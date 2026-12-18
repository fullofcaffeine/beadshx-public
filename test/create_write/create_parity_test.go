package createwrite_test

import (
	"encoding/json"
	"testing"
	"time"

	"github.com/steveyegge/beads/internal/idgen"
	"github.com/steveyegge/beads/internal/storage/issueops"
	"github.com/steveyegge/beads/internal/types"
)

// TestCreateHashAndContentParityMatchesUpstream pins upstream idgen.GenerateHashID,
// issueops.ComputeAdaptiveLength, and types.Issue.ComputeContentHash outputs so
// Haxe's CreateRules stay byte-for-byte identical to upstream Go.
func TestCreateHashAndContentParityMatchesUpstream(t *testing.T) {
	ts := time.Date(2026, 4, 1, 12, 0, 0, 123456789, time.UTC)

	hashCases := []struct {
		length int
		nonce  int
		want   string
	}{
		{3, 0, "bd-3id"},
		{4, 0, "bd-syo7"},
		{5, 0, "bd-hyk7f"},
		{6, 0, "bd-jhyk7f"},
		{7, 0, "bd-ynprowd"},
		{8, 0, "bd-aynprowd"},
		{4, 3, "bd-jfqt"},
	}
	for _, tc := range hashCases {
		got := idgen.GenerateHashID("bd", "Fix café parser", "Details here", "alice", ts, tc.length, tc.nonce)
		if got != tc.want {
			t.Fatalf("GenerateHashID(len=%d, nonce=%d) = %q, want %q", tc.length, tc.nonce, got, tc.want)
		}
	}

	cfg := issueops.AdaptiveIDConfig{MinLength: 3, MaxLength: 8, MaxCollisionProbability: 0.25}
	adaptiveCases := []struct {
		n    int
		want int
	}{
		{0, 3},
		{10, 3},
		{100, 3},
		{500, 4},
		{2000, 5},
		{15000, 6},
		{100000, 7},
	}
	for _, tc := range adaptiveCases {
		if got := issueops.ComputeAdaptiveLength(tc.n, cfg); got != tc.want {
			t.Fatalf("ComputeAdaptiveLength(%d) = %d, want %d", tc.n, got, tc.want)
		}
	}

	minimal := &types.Issue{
		Title:     "Hello world",
		Status:    types.StatusOpen,
		Priority:  2,
		IssueType: types.TypeTask,
		CreatedBy: "alice",
	}
	const wantMinimalHash = "518255b64be0571e5d4783ab6e5d73fc26463a0dcb74c3a98651d6c210b3681c"
	if got := minimal.ComputeContentHash(); got != wantMinimalHash {
		t.Fatalf("minimal ComputeContentHash = %q, want %q", got, wantMinimalHash)
	}

	ext := "gh-42"
	rich := &types.Issue{
		Title:              "Rich issue — café",
		Description:        "Line 1\nLine 2",
		Design:             "Design note",
		AcceptanceCriteria: "- passes",
		Notes:              "Extra note",
		SpecID:             "spec-9",
		Status:             types.StatusDeferred,
		Priority:           1,
		IssueType:          types.TypeFeature,
		Assignee:           "bob",
		Owner:              "owner@example.com",
		CreatedBy:          "alice",
		ExternalRef:        &ext,
		Metadata:           json.RawMessage(`{"k":"v"}`),
		MolType:            types.MolTypeWork,
		EventKind:          "patrol.muted",
		Actor:              "agent:1",
		Target:             "bd-1",
		Payload:            `{"ok":true}`,
	}
	const wantRichHash = "c8cc4654914a305242bdfc8f80e8321fb23b6e9d6de8fd71b834a520365e7a69"
	if got := rich.ComputeContentHash(); got != wantRichHash {
		t.Fatalf("rich ComputeContentHash = %q, want %q", got, wantRichHash)
	}
}
