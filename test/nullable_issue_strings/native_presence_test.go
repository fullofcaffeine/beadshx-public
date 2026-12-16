package nullableissuestrings_test

import (
	"testing"

	"github.com/steveyegge/beads/internal/types"
)

// TestUpstreamIssueZeroNullableStrings verifies that upstream's Issue struct
// represents external_ref and compacted_at_commit as nil-by-default *string
// pointers (kept in the root module so bdhx's Go module never imports upstream).
func TestUpstreamIssueZeroNullableStrings(t *testing.T) {
	var issue types.Issue
	if issue.ExternalRef != nil {
		t.Fatalf("upstream zero ExternalRef = %q, want nil", *issue.ExternalRef)
	}
	if issue.CompactedAtCommit != nil {
		t.Fatalf("upstream zero CompactedAtCommit = %q, want nil", *issue.CompactedAtCommit)
	}
}
