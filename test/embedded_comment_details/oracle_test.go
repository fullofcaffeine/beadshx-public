package embeddedcommentdetails_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	embedded "github.com/dolthub/driver/v2"
	"github.com/steveyegge/beads/internal/storage/embeddeddolt"
	"github.com/steveyegge/beads/issueops"
)

type embeddedComment struct {
	ID        string `json:"id"`
	Author    string `json:"author"`
	Text      string `json:"text"`
	CreatedAt string `json:"createdAt"`
}

type embeddedCommentResult struct {
	Error    string            `json:"error"`
	Count    int64             `json:"count"`
	Omitted  bool              `json:"omitted"`
	Comments []embeddedComment `json:"comments"`
}

type embeddedCommentObservation struct {
	Label  string                `json:"label"`
	Result embeddedCommentResult `json:"result"`
}

func openCommentDatabase(t *testing.T, directory, database string) (*sql.DB, *embedded.Connector) {
	t.Helper()
	connector, err := embedded.NewConnector(embedded.Config{
		Directory:       directory,
		CommitName:      "fixture",
		CommitEmail:     "fixture@invalid",
		Database:        database,
		MultiStatements: true,
	})
	if err != nil {
		t.Fatal(err)
	}
	db := sql.OpenDB(connector)
	db.SetMaxOpenConns(1)
	return db, connector
}

func requireDisposableWorkspace(t *testing.T) string {
	t.Helper()
	workspace := os.Getenv("BEADSHX_EMBEDDED_COMMENT_WORKSPACE")
	if workspace == "" {
		t.Skip("set BEADSHX_EMBEDDED_COMMENT_WORKSPACE to run the embedded comment oracle")
	}
	if _, err := os.Stat(filepath.Join(workspace, ".beadshx-disposable-fixture")); err != nil {
		t.Fatalf("missing disposable marker in %s: %v", workspace, err)
	}
	return workspace
}

// TestEmbeddedCommentDetailsOracle seeds a disposable embedded Dolt workspace
// through the pinned upstream authority and writes the ordered upstream
// expectations for all 8 comment-detail cases.
func TestEmbeddedCommentDetailsOracle(t *testing.T) {
	workspace := requireDisposableWorkspace(t)
	observationsPath := os.Getenv("BEADSHX_EMBEDDED_COMMENT_OBSERVATIONS")
	if observationsPath == "" {
		t.Skip("set BEADSHX_EMBEDDED_COMMENT_OBSERVATIONS to capture the pinned oracle")
	}

	beadsDir := filepath.Join(workspace, ".beads")
	directory := filepath.Join(beadsDir, "embeddeddolt")
	if err := os.MkdirAll(directory, 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(beadsDir, "metadata.json"), []byte(`{"dolt_database":"beads"}`), 0o600); err != nil {
		t.Fatal(err)
	}

	store, err := embeddeddolt.Open(context.Background(), beadsDir, "beads", "main")
	if err != nil {
		t.Fatal(err)
	}
	if err := store.Close(); err != nil {
		t.Fatal(err)
	}

	db, connector := openCommentDatabase(t, directory, "beads")
	connection, err := db.Conn(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	execute := func(query string, args ...any) {
		t.Helper()
		if _, err := connection.ExecContext(context.Background(), query, args...); err != nil {
			t.Fatalf("setup %s: %v", query, err)
		}
	}
	for _, row := range []struct{ table, id string }{
		{"issues", "durable-id"},
		{"wisps", "durable-id"},
		{"wisps", "wisp-id"},
	} {
		execute("INSERT INTO "+row.table+" (id,title,description,design,acceptance_criteria,notes,status,priority,issue_type,created_at,updated_at) VALUES (?,?,'','','','','open',2,'task','2026-01-02 03:04:05','2026-01-02 03:04:05')", row.id, "comment fixture")
	}
	for _, row := range []struct{ table, id, issue string }{
		{"comments", "d-1", "durable-id"},
		{"comments", "d-2", "durable-id"},
		{"wisp_comments", "wrong-d", "durable-id"},
		{"wisp_comments", "w-1", "wisp-id"},
		{"wisp_comments", "w-2", "wisp-id"},
	} {
		execute("INSERT INTO "+row.table+" (id,issue_id,author,text,created_at) VALUES (?,?,? ,?,'2026-01-02 03:04:05')", row.id, row.issue, "fixture author", row.id+" body")
	}
	if err := connection.Close(); err != nil {
		t.Fatal(err)
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	if err := connector.Close(); err != nil {
		t.Fatal(err)
	}

	file, err := os.Create(observationsPath)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if err := file.Close(); err != nil {
			t.Error(err)
		}
	}()
	encoder := json.NewEncoder(file)

	for _, viaStore := range []bool{false, true} {
		for _, id := range []string{"durable-id", "wisp-id"} {
			for _, include := range []bool{false, true} {
				label := id + "/omit"
				if include {
					label = id + "/include"
				}
				if viaStore {
					label = "store/" + label
				} else {
					label = "scalar/" + label
				}
				t.Run(label, func(t *testing.T) {
					ctx := context.Background()
					roStore, err := embeddeddolt.OpenReadOnly(ctx, beadsDir, "beads", "main")
					if err != nil {
						t.Fatalf("open embedded oracle: %v", err)
					}
					defer func() { _ = roStore.Close() }()
					reader, err := roStore.IssueReader()
					if err != nil {
						t.Fatalf("issue reader: %v", err)
					}
					detail, err := reader.Get(ctx, issueops.GetRequest{ID: id, IncludeComments: include})
					if err != nil {
						t.Fatalf("upstream issue reader: %v", err)
					}
					var commentCount int64
					if detail.CommentCount != nil {
						commentCount = *detail.CommentCount
					}
					want := embeddedCommentResult{
						Count:    commentCount,
						Omitted:  detail.CommentsOmitted != nil && *detail.CommentsOmitted,
						Comments: []embeddedComment{},
					}
					for _, c := range detail.Comments {
						want.Comments = append(want.Comments, embeddedComment{
							ID:        c.ID,
							Author:    c.Author,
							Text:      c.Text,
							CreatedAt: c.CreatedAt.Format(time.RFC3339Nano),
						})
					}
					if err := encoder.Encode(embeddedCommentObservation{Label: label, Result: want}); err != nil {
						t.Fatal(err)
					}
				})
			}
		}
	}
}

// TestEmbeddedCommentDetailsReadOnlyVerify confirms through the independent
// driver that the Haxe observer did not mutate the disposable database.
func TestEmbeddedCommentDetailsReadOnlyVerify(t *testing.T) {
	workspace := requireDisposableWorkspace(t)
	directory := filepath.Join(workspace, ".beads", "embeddeddolt")
	db, connector := openCommentDatabase(t, directory, "beads")
	defer func() {
		if err := db.Close(); err != nil {
			t.Error(err)
		}
		if err := connector.Close(); err != nil {
			t.Error(err)
		}
	}()
	for _, row := range []struct {
		table, id string
		count     int
	}{
		{"comments", "durable-id", 2},
		{"wisp_comments", "durable-id", 1},
		{"wisp_comments", "wisp-id", 2},
		{"comments", "wisp-id", 0},
	} {
		var count int
		if err := db.QueryRow("SELECT COUNT(*) FROM "+row.table+" WHERE issue_id = ?", row.id).Scan(&count); err != nil {
			t.Fatal(err)
		}
		if count != row.count {
			t.Fatalf("read-only count %s/%s=%d want %d", row.table, row.id, count, row.count)
		}
	}
}
