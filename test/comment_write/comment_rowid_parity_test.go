package commentwrite_test

import (
	"database/sql"
	"testing"

	"github.com/steveyegge/beads/internal/storage/rowid"
)

// TestCommentDerivedRowIdMatchesUpstream pins the exact upstream rowid.Digest
// and rowid.New outputs for durable comments and wisp_comments rows so Haxe's
// SqlCommentWriter + DerivedRowId stay byte-for-byte identical to issueops.
func TestCommentDerivedRowIdMatchesUpstream(t *testing.T) {
	str := func(s string) sql.NullString { return sql.NullString{String: s, Valid: true} }

	durableDigest := rowid.Digest([]sql.NullString{
		str("bd-4vzs.71.1"), str("alice"), str("Evidence line 1\nLine 2 — café"), str("2026-04-01 12:00:00"),
	})
	durableID := rowid.New("comments", 0, durableDigest)

	wispDigest := rowid.Digest([]sql.NullString{
		str("bd-wisp-q7za"), str("bob"), str("ephemeral note"), str("2026-04-01 12:00:01"),
	})
	wispID := rowid.New("wisp_comments", 0, wispDigest)

	const (
		wantDurableDigest = "ca82ce2908e9fdec054916d218802eee7ba7aed118d8e2c0bb19e9f15f35d010"
		wantDurableID     = "0fddc991-7483-5b1f-a517-69489fccd40a"
		wantWispDigest    = "bb0ce71897b6b455b5439f4a48cb9b0716ae55d87e3d981261b7afa9c05919a2"
		wantWispID        = "78bce3b0-ff24-574e-b243-6c02e18d365c"
	)

	if durableDigest != wantDurableDigest {
		t.Fatalf("durableDigest = %q, want %q", durableDigest, wantDurableDigest)
	}
	if durableID != wantDurableID {
		t.Fatalf("durableID = %q, want %q", durableID, wantDurableID)
	}
	if wispDigest != wantWispDigest {
		t.Fatalf("wispDigest = %q, want %q", wispDigest, wantWispDigest)
	}
	if wispID != wantWispID {
		t.Fatalf("wispID = %q, want %q", wispID, wantWispID)
	}
}
