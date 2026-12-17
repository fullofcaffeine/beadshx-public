package unitofwork_test

import (
	"crypto/sha256"
	"database/sql"
	"fmt"
	"testing"

	"github.com/steveyegge/beads/internal/storage/depid"
	"github.com/steveyegge/beads/internal/storage/rowid"
)

// TestDerivedRowIdMatchesUpstream pins the exact upstream rowid.Digest and
// rowid.New outputs for durable (NULL old/new) and wisp (empty-string old/new)
// label_added events so Haxe's DerivedRowId stays byte-for-byte identical.
func TestDerivedRowIdMatchesUpstream(t *testing.T) {
	str := func(s string) sql.NullString { return sql.NullString{String: s, Valid: true} }
	nilStr := sql.NullString{}

	durableDigest := rowid.Digest([]sql.NullString{
		str("bd-1"), str("label_added"), str("alice"),
		nilStr, nilStr, str("Added label: bug"), str("2026-01-02 03:04:05"),
	})
	wispDigest := rowid.Digest([]sql.NullString{
		str("bd-1"), str("label_added"), str("alice"),
		str(""), str(""), str("Added label: café"), str("2026-01-02 03:04:05"),
	})

	const (
		wantDurableDigest = "50e803ed9b45484bd95ef67d88bd990c5438f9b439a9351549f9d1feec1dd48e"
		wantDurableID0    = "2a955a41-1d91-513a-88db-5e794d8e4db0"
		wantDurableID1    = "5b3a9793-19c5-5865-ae6f-00e4c34833a3"
		wantWispDigest    = "8e185ac6c79a4fb9f2c98ca957851c67f6e6194cfbec4be1aba13a1ae68a58ee"
		wantWispID0       = "ab2b8886-405b-5d68-bf01-033b771103b2"
	)

	if durableDigest != wantDurableDigest {
		t.Fatalf("durableDigest = %q, want %q", durableDigest, wantDurableDigest)
	}
	if got := rowid.New("events", 0, durableDigest); got != wantDurableID0 {
		t.Fatalf("durableId0 = %q, want %q", got, wantDurableID0)
	}
	if got := rowid.New("events", 1, durableDigest); got != wantDurableID1 {
		t.Fatalf("durableId1 = %q, want %q", got, wantDurableID1)
	}
	if wispDigest != wantWispDigest {
		t.Fatalf("wispDigest = %q, want %q", wispDigest, wantWispDigest)
	}
	if got := rowid.New("wisp_events", 0, wispDigest); got != wantWispID0 {
		t.Fatalf("wispId0 = %q, want %q", got, wantWispID0)
	}
}

// TestDerivedDepIdAndCoordinationKeyMatchesUpstream pins upstream depid.New and
// dependencyCoordinationKey outputs so Haxe's DerivedRowId stays byte-for-byte
// identical for dependency primary keys and parent-child conflict shards.
func TestDerivedDepIdAndCoordinationKeyMatchesUpstream(t *testing.T) {
	const (
		wantDepID    = "8a99e46e-d1a3-5f36-9430-3894622c06c5"
		wantCoordKey = "dependency-coordination/v1/dependencies/65e"
	)
	if gotDepID := depid.New("test-bbb", "test-aaa"); gotDepID != wantDepID {
		t.Fatalf("depid.New(test-bbb, test-aaa) = %q, want %q", gotDepID, wantDepID)
	}
	sum := sha256.Sum256([]byte("test-aaa"))
	shard := uint16(sum[0])<<4 | uint16(sum[1])>>4
	if gotKey := fmt.Sprintf("dependency-coordination/v1/dependencies/%03x", shard); gotKey != wantCoordKey {
		t.Fatalf("coordKey(test-aaa) = %q, want %q", gotKey, wantCoordKey)
	}
}
