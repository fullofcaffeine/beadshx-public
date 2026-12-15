package main

import (
	"bytes"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const repositoryRoot = "../../.."

// replaceOnce replaces the first old in an island file and fails when old is
// absent, so a moved anchor cannot make a test pass silently.
func replaceOnce(t *testing.T, repository, file, old, replacement string) {
	t.Helper()
	path := filepath.Join(repository, islandRoot, file)
	source, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", file, err)
	}
	if !bytes.Contains(source, []byte(old)) {
		t.Fatalf("%s does not contain %q", file, old)
	}
	updated := strings.Replace(string(source), old, replacement, 1)
	if err := os.WriteFile(path, []byte(updated), 0o600); err != nil {
		t.Fatalf("write %s: %v", file, err)
	}
}

func appendTo(t *testing.T, repository, file, text string) {
	t.Helper()
	path := filepath.Join(repository, islandRoot, file)
	source, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read %s: %v", file, err)
	}
	if err := os.WriteFile(path, append(source, []byte(text)...), 0o600); err != nil {
		t.Fatalf("write %s: %v", file, err)
	}
}

func runGuard(t *testing.T, repository string, update bool) (string, error) {
	t.Helper()
	var stdout bytes.Buffer
	err := run(repository, update, &stdout)
	return stdout.String(), err
}

func requireFailure(t *testing.T, repository string, wants ...string) {
	t.Helper()
	_, err := runGuard(t, repository, false)
	if err == nil {
		t.Fatal("island guard accepted the changed islands")
	}
	for _, want := range wants {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("error does not mention %q:\n%v", want, err)
		}
	}
}

func TestCommittedIslandsMatchTheBaseline(t *testing.T) {
	if _, err := runGuard(t, repositoryRoot, false); err != nil {
		t.Fatalf("island guard rejected the committed islands: %v", err)
	}
}

func TestAddedLineFails(t *testing.T) {
	repository := syntheticRepository(t)
	appendTo(t, repository, "alpha/alpha.go", "// one more handwritten line\n")
	requireFailure(t, repository, "grew from", "port the behavior to Haxe")
}

func TestAddedImportFails(t *testing.T) {
	repository := syntheticRepository(t)
	replaceOnce(t, repository, "alpha/alpha.go", "import \"strings\"\n", "import (\n\t_ \"net/http\"\n\t\"strings\"\n)\n")
	requireFailure(t, repository, `new import "net/http"`)
}

func TestMigratingConfigLoadFails(t *testing.T) {
	repository := syntheticRepository(t)
	replaceOnce(t, repository, "alpha/alpha.go", "import \"strings\"\n",
		"import (\n\t\"github.com/steveyegge/beads/internal/configfile\"\n\t\"strings\"\n)\n")
	appendTo(t, repository, "alpha/alpha.go",
		"\nfunc guardProbe() { _, _ = configfile.Load(\"\") }\n")
	requireFailure(t, repository, "alpha/alpha.go", "calls configfile.Load")
}

func TestAliasedMigratingConfigLoadFails(t *testing.T) {
	repository := syntheticRepository(t)
	replaceOnce(t, repository, "alpha/alpha.go", "import \"strings\"\n",
		"import (\n\tcf \"github.com/steveyegge/beads/internal/configfile\"\n\t\"strings\"\n)\n")
	appendTo(t, repository, "alpha/alpha.go", "\nfunc guardProbe() { _, _ = cf.Load(\"\") }\n")
	requireFailure(t, repository, "alpha/alpha.go", "calls configfile.Load")
}

func TestWritableEmbeddedOpenFails(t *testing.T) {
	repository := syntheticRepository(t)
	replaceOnce(t, repository, "alpha/alpha.go", "import \"strings\"\n",
		"import (\n\t\"github.com/steveyegge/beads/internal/storage/embeddeddolt\"\n\t\"strings\"\n)\n")
	appendTo(t, repository, "alpha/alpha.go",
		"\nfunc guardProbe() { _, _ = embeddeddolt.Open(nil, \"\", \"\", \"\") }\n")
	requireFailure(t, repository, "alpha/alpha.go", "embeddeddolt.Open")
}

func TestWritableServerOpenFails(t *testing.T) {
	repository := syntheticRepository(t)
	replaceOnce(t, repository, "alpha/alpha.go", "import \"strings\"\n",
		"import (\n\t\"github.com/steveyegge/beads/internal/storage/dolt\"\n\t\"strings\"\n)\n")
	appendTo(t, repository, "alpha/alpha.go",
		"\nfunc guardProbe() { _, _ = dolt.NewFromConfigWithOptions(nil, &dolt.Config{ReadOnly: false}) }\n")
	requireFailure(t, repository, "alpha/alpha.go", "dolt.NewFromConfigWithOptions", "ReadOnly: true")
}

func TestShrinkFailsUntilUpdateLowersTheBaseline(t *testing.T) {
	repository := syntheticRepository(t)
	replaceOnce(t, repository, "alpha/alpha.go", "// Upper returns s in upper case.\n", "")
	requireFailure(t, repository, "the islands shrank (", "baseline lines; 0 imports no longer used)",
		"lower the baseline in this commit: go run ./scripts/beadshx/island-guard --update")
	if _, err := runGuard(t, repository, true); err != nil {
		t.Fatalf("update refused a shrink: %v", err)
	}
	if _, err := runGuard(t, repository, false); err != nil {
		t.Fatalf("baseline was not lowered: %v", err)
	}
}

func TestUnusedImportFailsUntilUpdateLowersTheBaseline(t *testing.T) {
	repository := syntheticRepository(t)
	baseline := filepath.Join(repository, baselinePath)
	source, err := os.ReadFile(baseline)
	if err != nil {
		t.Fatal(err)
	}
	stale := strings.Replace(string(source), "\"imports\": [\n", "\"imports\": [\n    \"archive/tar\",\n", 1)
	if stale == string(source) {
		t.Fatal("baseline does not list imports")
	}
	if err := os.WriteFile(baseline, []byte(stale), 0o600); err != nil {
		t.Fatal(err)
	}
	requireFailure(t, repository, "1 imports no longer used", "--update")
	if _, err := runGuard(t, repository, true); err != nil {
		t.Fatalf("update refused to drop an unused import: %v", err)
	}
	if _, err := runGuard(t, repository, false); err != nil {
		t.Fatalf("baseline was not lowered: %v", err)
	}
}

// syntheticIslands is a small island tree: two packages, one test file.
var syntheticIslands = map[string]string{
	"alpha/alpha.go": "package alpha\n\nimport \"strings\"\n\n// Upper returns s in upper case.\n" +
		"func Upper(s string) string { return strings.ToUpper(s) }\n\n// Twice returns s twice.\n" +
		"func Twice(s string) string { return s + s }\n",
	"alpha/alpha_test.go": "package alpha\n\nimport \"testing\"\n\nfunc TestUpper(t *testing.T) {\n" +
		"\tif Upper(\"a\") != \"A\" {\n\t\tt.Fatal(\"Upper\")\n\t}\n}\n",
	"beta/beta.go": "package beta\n\nimport \"fmt\"\n\n// Two prints two.\nfunc Two() { fmt.Println(2) }\n",
}

// syntheticBaseline records syntheticIslands: 9 + 6 non-test lines.
const syntheticBaseline = `{
  "schemaVersion": 1,
  "root": "internal/beadshx",
  "files": [
    "internal/beadshx/alpha/alpha.go",
    "internal/beadshx/alpha/alpha_test.go",
    "internal/beadshx/beta/beta.go"
  ],
  "nonTestLines": 15,
  "imports": [
    "fmt",
    "strings"
  ]
}
`

// syntheticRepository writes syntheticIslands and syntheticBaseline into a
// temporary repository.
func syntheticRepository(t *testing.T) string {
	t.Helper()
	repository := t.TempDir()
	for file, source := range syntheticIslands {
		writeIslandFile(t, repository, file, source)
	}
	target := filepath.Join(repository, baselinePath)
	if err := os.MkdirAll(filepath.Dir(target), 0o750); err != nil {
		t.Fatalf("create baseline directory: %v", err)
	}
	if err := os.WriteFile(target, []byte(syntheticBaseline), 0o600); err != nil {
		t.Fatalf("write baseline: %v", err)
	}
	return repository
}

func writeIslandFile(t *testing.T, repository, file, source string) {
	t.Helper()
	path := filepath.Join(repository, islandRoot, file)
	if err := os.MkdirAll(filepath.Dir(path), 0o750); err != nil {
		t.Fatalf("create %s: %v", filepath.Dir(file), err)
	}
	if err := os.WriteFile(path, []byte(source), 0o600); err != nil {
		t.Fatalf("write %s: %v", file, err)
	}
}

func readBaseline(t *testing.T, repository string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(repository, baselinePath))
	if err != nil {
		t.Fatalf("read baseline: %v", err)
	}
	return string(data)
}

func TestSameIslandFilesPassAndReportTheIslands(t *testing.T) {
	repository := syntheticRepository(t)
	output, err := runGuard(t, repository, false)
	if err != nil {
		t.Fatalf("island guard rejected the recorded files: %v", err)
	}
	for _, want := range []string{
		"native islands: PASS (3 Go files, none new; 15 non-test lines; 2 imports;",
		"\n  remaining island internal/beadshx/alpha: 1 non-test file (9 lines), 1 test file (9 lines)\n",
		"\n  remaining island internal/beadshx/beta: 1 non-test file (6 lines), 0 test files (0 lines)\n",
	} {
		if !strings.Contains(output, want) {
			t.Errorf("report does not contain %q:\n%s", want, output)
		}
	}
}

func TestNewNonTestFileWithoutNewLinesFails(t *testing.T) {
	repository := syntheticRepository(t)
	replaceOnce(t, repository, "alpha/alpha.go",
		"\n// Twice returns s twice.\nfunc Twice(s string) string { return s + s }\n", "")
	writeIslandFile(t, repository, "alpha/twice.go", "package alpha\n\nfunc Twice(s string) string { return s + s }\n")
	requireFailure(t, repository, "new Go file internal/beadshx/alpha/twice.go", "ADR 0010")
	if _, err := runGuard(t, repository, false); err != nil && strings.Contains(err.Error(), "grew from") {
		t.Fatalf("the moved lines should keep the line count:\n%v", err)
	}
}

func TestNewTestFileFails(t *testing.T) {
	repository := syntheticRepository(t)
	writeIslandFile(t, repository, "beta/beta_test.go", "package beta\n")
	requireFailure(t, repository, "new Go file internal/beadshx/beta/beta_test.go", "ADR 0010")
}

func TestRemovedFileFailsUntilUpdateRemovesIt(t *testing.T) {
	repository := syntheticRepository(t)
	if err := os.Remove(filepath.Join(repository, islandRoot, "alpha/alpha_test.go")); err != nil {
		t.Fatal(err)
	}
	requireFailure(t, repository, "the islands shrank (1 Go file removed; 15 of 15 baseline lines; 0 imports no longer used)",
		"lower the baseline in this commit: go run ./scripts/beadshx/island-guard --update")
	if _, err := runGuard(t, repository, true); err != nil {
		t.Fatalf("update refused to remove a file: %v", err)
	}
	want := strings.Replace(syntheticBaseline, "    \"internal/beadshx/alpha/alpha_test.go\",\n", "", 1)
	if got := readBaseline(t, repository); got != want {
		t.Fatalf("update should remove only the file from the baseline:\n%s", got)
	}
	if _, err := runGuard(t, repository, false); err != nil {
		t.Fatalf("baseline was not lowered: %v", err)
	}
}

func TestUpdateNeverAddsAFile(t *testing.T) {
	repository := syntheticRepository(t)
	writeIslandFile(t, repository, "beta/beta_test.go", "package beta\n")
	if _, err := runGuard(t, repository, true); err == nil {
		t.Fatal("update added a new test file")
	}
	// A rename removes a recorded file, so an update would write; it still
	// may not add the new name.
	if err := os.Rename(filepath.Join(repository, islandRoot, "beta/beta.go"),
		filepath.Join(repository, islandRoot, "beta/renamed.go")); err != nil {
		t.Fatal(err)
	}
	_, err := runGuard(t, repository, true)
	if err == nil || !strings.Contains(err.Error(), "new Go file internal/beadshx/beta/renamed.go") {
		t.Fatalf("update accepted a renamed file: %v", err)
	}
	if got := readBaseline(t, repository); got != syntheticBaseline {
		t.Fatalf("refused update still changed the baseline:\n%s", got)
	}
}

func TestUnrecordedFilesFailUntilUpdateRecordsThem(t *testing.T) {
	repository := syntheticRepository(t)
	start := strings.Index(syntheticBaseline, "  \"files\"")
	end := strings.Index(syntheticBaseline, "  \"nonTestLines\"")
	unrecorded := syntheticBaseline[:start] + syntheticBaseline[end:]
	if err := os.WriteFile(filepath.Join(repository, baselinePath), []byte(unrecorded), 0o600); err != nil {
		t.Fatal(err)
	}
	requireFailure(t, repository, "does not list the island Go files", "--update")
	if _, err := runGuard(t, repository, true); err != nil {
		t.Fatalf("update refused to record the files: %v", err)
	}
	if got := readBaseline(t, repository); got != syntheticBaseline {
		t.Fatalf("update recorded a different baseline:\n%s", got)
	}
}

func TestUpdateRefusesGrowth(t *testing.T) {
	repository := syntheticRepository(t)
	before, err := os.ReadFile(filepath.Join(repository, baselinePath))
	if err != nil {
		t.Fatal(err)
	}
	appendTo(t, repository, "alpha/alpha.go", "// one more handwritten line\n")
	if _, err := runGuard(t, repository, true); err == nil {
		t.Fatal("update raised the baseline")
	}
	after, err := os.ReadFile(filepath.Join(repository, baselinePath))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, after) {
		t.Fatal("refused update still changed the baseline")
	}
}

func TestZeroIslandsPassAndRefuseAnyNewFile(t *testing.T) {
	repository := syntheticRepository(t)
	if err := os.RemoveAll(filepath.Join(repository, islandRoot)); err != nil {
		t.Fatal(err)
	}
	requireFailure(t, repository, "the islands shrank (3 Go files removed; 0 of 15 baseline lines; 2 imports no longer used)", "--update")
	if _, err := runGuard(t, repository, true); err != nil {
		t.Fatalf("update refused zero islands: %v", err)
	}
	output, err := runGuard(t, repository, false)
	if err != nil {
		t.Fatalf("zero islands failed: %v", err)
	}
	if !strings.Contains(output, "native islands: PASS (0 Go files, none new; 0 non-test lines; 0 imports;") {
		t.Fatalf("unexpected zero-island report:\n%s", output)
	}
	writeIslandFile(t, repository, "newfacade/facade.go", "package newfacade\n")
	requireFailure(t, repository, "new Go file internal/beadshx/newfacade/facade.go", "ADR 0010")
}
