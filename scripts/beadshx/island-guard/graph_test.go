package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

const (
	fakeBeads     = "github.com/steveyegge/beads"
	fakeBdhx      = "github.com/fullofcaffeine/beadshx/generated/go"
	fakeMain      = fakeBdhx + "/bdhx"
	fakeRuntime   = fakeBdhx + "/hxrt"
	fakeReadonly  = fakeBeads + "/internal/beadshx/readonlyfacade"
	fakeWatch     = fakeBeads + "/internal/beadshx/watchfacade"
	fakeIssueops  = fakeBeads + "/issueops"
	fakeStorage   = fakeBeads + "/internal/storage"
	fakeEmbedded  = fakeBeads + "/internal/storage/embeddeddolt"
	fakeTypes     = fakeBeads + "/internal/types"
	fakeConfig    = fakeBeads + "/internal/config"
	fakeCobra     = "github.com/spf13/cobra"
	upstreamHaxe  = "src/beadshx/nativeextern/issueops/Reader.hx"
	updateMessage = "lower the baseline in this commit: go run ./scripts/beadshx/island-guard --update"
)

// listedPackage is one package of a synthetic `go list -deps -json` stream.
// It renders with the field names that go list prints.
type listedPackage struct {
	path     string
	standard bool
	module   map[string]any
	imports  []string
	files    []string
	cgoFiles []string
	err      string
}

func (p listedPackage) object() map[string]any {
	object := map[string]any{"ImportPath": p.path, "Dir": "/ignored/" + p.path}
	if p.standard {
		object["Standard"] = true
	}
	if p.module != nil {
		object["Module"] = p.module
	}
	if len(p.imports) > 0 {
		object["Imports"] = p.imports
	}
	if len(p.files) > 0 {
		object["GoFiles"] = p.files
	}
	if len(p.cgoFiles) > 0 {
		object["CgoFiles"] = p.cgoFiles
	}
	if p.err != "" {
		object["Error"] = map[string]any{"Err": p.err}
	}
	return object
}

func bdhxMainModule() map[string]any {
	return map[string]any{"Path": fakeBdhx, "Main": true, "GoVersion": "1.26"}
}

func mainModule() map[string]any {
	return map[string]any{"Path": fakeBeads, "Main": false, "GoVersion": "1.26"}
}

func standard(path string, imports ...string) listedPackage {
	return listedPackage{path: path, standard: true, imports: imports}
}

func beadsPackage(path string, imports ...string) listedPackage {
	return listedPackage{path: path, module: mainModule(), imports: imports, files: []string{"package.go"}}
}

// graphFixture is a small repository and two go list streams, one without
// and one with CGO, as the real lister merges several build targets.
type graphFixture struct {
	repository string
	streams    [][]listedPackage
}

func newGraphFixture(t *testing.T) *graphFixture {
	t.Helper()
	// Each stream gets its own slices, so a change to one never aliases another.
	common := func() []listedPackage {
		return []listedPackage{
			standard("fmt"),
			{path: fakeRuntime, module: bdhxMainModule(), imports: []string{"fmt"}, files: []string{"hxrt.go"}},
			beadsPackage(fakeTypes, "fmt"),
			beadsPackage(fakeStorage, fakeTypes),
			beadsPackage(fakeIssueops, fakeTypes),
			beadsPackage(fakeWatch, "fmt"),
			{path: fakeCobra, module: map[string]any{"Path": fakeCobra, "Version": "v1.10.1"}, imports: []string{"fmt"},
				files: []string{"cobra.go"}},
			{path: fakeMain, module: bdhxMainModule(),
				imports: []string{"fmt", fakeCobra, fakeRuntime, fakeReadonly, fakeWatch, fakeIssueops},
				files:   []string{"haxego_generated_main.go"}},
		}
	}
	withoutCgo := append(common(), beadsPackage(fakeReadonly, "fmt", fakeStorage))
	readonlyCgo := beadsPackage(fakeReadonly, "C", "fmt", fakeEmbedded, fakeStorage)
	readonlyCgo.cgoFiles = []string{"embedded_cgo.go"}
	withCgo := append(common(), beadsPackage(fakeEmbedded, fakeStorage), readonlyCgo)

	repository := t.TempDir()
	writeFile(t, repository, graphBaselinePath, `{
  "schemaVersion": 1,
  "mainPackage": "github.com/fullofcaffeine/beadshx/generated/go/bdhx",
  "islands": {
    "github.com/steveyegge/beads/internal/beadshx/readonlyfacade": [
      "github.com/steveyegge/beads/internal/storage",
      "github.com/steveyegge/beads/internal/storage/embeddeddolt",
      "github.com/steveyegge/beads/internal/types"
    ],
    "github.com/steveyegge/beads/internal/beadshx/watchfacade": []
  },
  "externPackages": {
    "github.com/steveyegge/beads/issueops": [
      "github.com/steveyegge/beads/internal/types"
    ]
  },
  "upstreamExterns": 1
}
`)
	writeFile(t, repository, "generated/go/bdhx/.reflaxe-go-owned.json", `{
  "schemaVersion": 1,
  "packageDir": "bdhx",
  "files": [
    {"path": "bdhx/haxego_generated_main.go", "sha256": "0"},
    {"path": "hxrt/hxrt.go", "sha256": "0"}
  ]
}
`)
	writeFile(t, repository, upstreamHaxe, `package beadshx.nativeextern.issueops;

/** Reads issues through @:go.import("github.com/steveyegge/beads/internal/types"). */
@:go.import("github.com/steveyegge/beads/issueops")
@:go.name("Reader")
extern interface Reader {}
`)
	writeFile(t, repository, "src/beadshx/store/Store.hx", `package beadshx.store;

// @:go.import("github.com/steveyegge/beads/internal/storage")
@:go.import("github.com/steveyegge/beads/internal/beadshx/readonlyfacade")
@:go.name("Info")
extern class NativeInfo {}

@:go.import("database/sql")
@:go.name("DB")
extern class DB {}

final hint = "see github.com/steveyegge/beads/cmd/bd in the upstream tree";
`)
	return &graphFixture{repository: repository, streams: [][]listedPackage{withoutCgo, withCgo}}
}

func writeFile(t *testing.T, repository, relative, content string) {
	t.Helper()
	path := filepath.Join(repository, relative)
	if err := os.MkdirAll(filepath.Dir(path), 0o750); err != nil {
		t.Fatalf("create %s: %v", filepath.Dir(relative), err)
	}
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatalf("write %s: %v", relative, err)
	}
}

// lister renders each stream as go list prints it and decodes it again.
func (f *graphFixture) lister(t *testing.T) packageLister {
	t.Helper()
	return func(string) ([]goPackage, error) {
		var listed []goPackage
		for _, stream := range f.streams {
			var text bytes.Buffer
			for _, pkg := range stream {
				encoded, err := json.MarshalIndent(pkg.object(), "", "\t")
				if err != nil {
					t.Fatalf("encode %s: %v", pkg.path, err)
				}
				text.Write(encoded)
				text.WriteByte('\n')
			}
			decoded, err := decodePackages(&text)
			if err != nil {
				return nil, err
			}
			listed = append(listed, decoded...)
		}
		return listed, nil
	}
}

func (f *graphFixture) run(t *testing.T, update bool) (string, error) {
	t.Helper()
	var stdout bytes.Buffer
	err := runGraph(f.repository, update, &stdout, f.lister(t))
	return stdout.String(), err
}

func (f *graphFixture) requireFailure(t *testing.T, wants ...string) {
	t.Helper()
	_, err := f.run(t, false)
	if err == nil {
		t.Fatal("dependency-graph check accepted the changed graph")
	}
	for _, want := range wants {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("error does not mention %q:\n%v", want, err)
		}
	}
}

func (f *graphFixture) requirePass(t *testing.T) string {
	t.Helper()
	stdout, err := f.run(t, false)
	if err != nil {
		t.Fatalf("dependency-graph check rejected the graph: %v", err)
	}
	return stdout
}

// change applies edit to path in every stream and fails when no stream has it.
func (f *graphFixture) change(t *testing.T, path string, edit func(*listedPackage)) {
	t.Helper()
	found := false
	for _, stream := range f.streams {
		for index := range stream {
			if stream[index].path == path {
				edit(&stream[index])
				found = true
			}
		}
	}
	if !found {
		t.Fatalf("no stream lists %s", path)
	}
}

func (f *graphFixture) add(pkg listedPackage, importers ...string) {
	for index := range f.streams {
		copied := pkg
		copied.imports = slices.Clone(pkg.imports)
		f.streams[index] = append(f.streams[index], copied)
	}
	for _, importer := range importers {
		for _, stream := range f.streams {
			for position := range stream {
				if stream[position].path == importer {
					stream[position].imports = append(stream[position].imports, pkg.path)
				}
			}
		}
	}
}

// remove drops path from every stream and from every import list.
func (f *graphFixture) remove(path string) {
	for index, stream := range f.streams {
		kept := stream[:0]
		for _, pkg := range stream {
			if pkg.path == path {
				continue
			}
			pkg.imports = slices.DeleteFunc(slices.Clone(pkg.imports), func(imported string) bool { return imported == path })
			kept = append(kept, pkg)
		}
		f.streams[index] = kept
	}
}

func (f *graphFixture) baseline(t *testing.T) []byte {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(f.repository, graphBaselinePath))
	if err != nil {
		t.Fatal(err)
	}
	return data
}

func TestDecodePackagesReadsAGoListStream(t *testing.T) {
	stream := `{
	"Dir": "/root/issueops",
	"ImportPath": "github.com/steveyegge/beads/issueops",
	"Module": {"Path": "github.com/steveyegge/beads", "Main": true, "GoVersion": "1.26.11"},
	"GoFiles": ["reader.go"],
	"Imports": ["fmt", "github.com/steveyegge/beads/internal/types"]
}
{
	"ImportPath": "fmt",
	"Standard": true,
	"Imports": ["errors"]
}
`
	packages, err := decodePackages(strings.NewReader(stream))
	if err != nil {
		t.Fatalf("decode: %v", err)
	}
	if len(packages) != 2 {
		t.Fatalf("decoded %d packages, want 2", len(packages))
	}
	first := packages[0]
	if first.ImportPath != fakeIssueops || first.Module == nil || first.Module.Path != fakeBeads ||
		!slices.Equal(first.Imports, []string{"fmt", fakeTypes}) || !slices.Equal(first.GoFiles, []string{"reader.go"}) {
		t.Errorf("first package decoded as %+v", first)
	}
	if !packages[1].Standard {
		t.Error("fmt did not decode as a standard package")
	}
}

func TestGraphCleanPasses(t *testing.T) {
	f := newGraphFixture(t)
	stdout := f.requirePass(t)
	for _, want := range []string{
		"dependency graph: PASS",
		"10 packages",
		"1 generated, 1 runtime, 1 standard, 1 third-party, 2 island, 4 upstream",
		"1 externs over upstream Beads packages",
	} {
		if !strings.Contains(stdout, want) {
			t.Errorf("summary does not mention %q:\n%s", want, stdout)
		}
	}
}

func TestGraphUnexpectedUpstreamPackageFails(t *testing.T) {
	t.Run("imported by generated Go", func(t *testing.T) {
		f := newGraphFixture(t)
		f.change(t, fakeMain, func(pkg *listedPackage) { pkg.imports = append(pkg.imports, fakeStorage) })
		f.requireFailure(t, "generated Go imports upstream Beads package "+fakeStorage+" directly")
	})
	t.Run("imported by the runtime", func(t *testing.T) {
		f := newGraphFixture(t)
		f.change(t, fakeRuntime, func(pkg *listedPackage) { pkg.imports = append(pkg.imports, fakeTypes) })
		f.requireFailure(t, "generated Go imports upstream Beads package "+fakeTypes+" directly")
	})
	t.Run("through a third-party module", func(t *testing.T) {
		f := newGraphFixture(t)
		f.add(beadsPackage(fakeConfig, "fmt"), fakeCobra)
		f.requireFailure(t, fakeConfig+" is reached outside the islands and extern packages")
	})
	t.Run("through a new island", func(t *testing.T) {
		f := newGraphFixture(t)
		island := fakeBeads + "/internal/beadshx/newfacade"
		f.add(beadsPackage(island, fakeTypes), fakeMain)
		f.requireFailure(t, "island "+island+" is not in the baseline")
	})
}

func TestGraphBaselineGrowthFails(t *testing.T) {
	t.Run("an island reaches a new upstream package", func(t *testing.T) {
		f := newGraphFixture(t)
		f.add(beadsPackage(fakeConfig, "fmt"), fakeStorage)
		f.requireFailure(t, "island "+fakeReadonly+" now reaches upstream Beads package "+fakeConfig)
	})
	t.Run("an extern package reaches a new upstream package", func(t *testing.T) {
		f := newGraphFixture(t)
		f.add(beadsPackage(fakeConfig, "fmt"), fakeIssueops)
		f.requireFailure(t, "extern package "+fakeIssueops+" now reaches upstream Beads package "+fakeConfig)
	})
	t.Run("the reply names the rule", func(t *testing.T) {
		f := newGraphFixture(t)
		f.add(beadsPackage(fakeConfig, "fmt"), fakeStorage)
		f.requireFailure(t, "ADR 0010", "needs an owner decision and a hand edit")
	})
}

func TestGraphUnclassifiedPackageFails(t *testing.T) {
	t.Run("a package outside every module", func(t *testing.T) {
		f := newGraphFixture(t)
		f.add(listedPackage{path: "example.com/loose", files: []string{"loose.go"}}, fakeCobra)
		f.requireFailure(t, "example.com/loose is not classified")
	})
	t.Run("handwritten Go in the generated package", func(t *testing.T) {
		f := newGraphFixture(t)
		f.change(t, fakeMain, func(pkg *listedPackage) { pkg.files = append(pkg.files, "handwritten.go") })
		f.requireFailure(t, fakeMain+" is not classified", "bdhx/handwritten.go")
	})
	t.Run("handwritten Go in the runtime", func(t *testing.T) {
		f := newGraphFixture(t)
		f.change(t, fakeRuntime, func(pkg *listedPackage) { pkg.cgoFiles = append(pkg.cgoFiles, "native.go") })
		f.requireFailure(t, fakeRuntime+" is not classified", "hxrt/native.go")
	})
	t.Run("another package in the bdhx module", func(t *testing.T) {
		f := newGraphFixture(t)
		extra := fakeBdhx + "/extra"
		f.add(listedPackage{path: extra, module: bdhxMainModule(), imports: []string{"fmt"}, files: []string{"extra.go"}}, fakeMain)
		f.requireFailure(t, extra+" is not classified")
	})
	t.Run("a module replaced by a local directory", func(t *testing.T) {
		f := newGraphFixture(t)
		f.change(t, fakeCobra, func(pkg *listedPackage) {
			pkg.module = map[string]any{"Path": fakeCobra, "Version": "v1.10.1",
				"Replace": map[string]any{"Path": "./third_party/cobra"}}
		})
		f.requireFailure(t, fakeCobra+" is not classified", "local directory")
	})
	t.Run("a module replaced by another module version", func(t *testing.T) {
		f := newGraphFixture(t)
		f.change(t, fakeCobra, func(pkg *listedPackage) {
			pkg.module = map[string]any{"Path": fakeCobra, "Version": "v1.10.1",
				"Replace": map[string]any{"Path": "example.invalid/cobra", "Version": "v1.10.2"}}
		})
		f.requireFailure(t, fakeCobra+" is not classified", "no-module-replacements")
	})
	t.Run("a go list error", func(t *testing.T) {
		f := newGraphFixture(t)
		f.change(t, fakeWatch, func(pkg *listedPackage) { pkg.err = "no required module provides package" })
		f.requireFailure(t, fakeWatch, "no required module provides package")
	})
	t.Run("a missing main package", func(t *testing.T) {
		f := newGraphFixture(t)
		f.remove(fakeMain)
		f.requireFailure(t, "go list did not list the main package "+fakeMain)
	})
}

func TestGraphExternCountRiseFails(t *testing.T) {
	t.Run("a second go.import", func(t *testing.T) {
		f := newGraphFixture(t)
		writeFile(t, f.repository, "src/beadshx/nativeextern/issueops/Writer.hx", `package beadshx.nativeextern.issueops;

@:go.import("github.com/steveyegge/beads/issueops") @:go.name("Writer")
extern interface Writer {}
`)
		f.requireFailure(t, "externs over upstream Beads packages rose from 1 to 2")
	})
	t.Run("a native binding", func(t *testing.T) {
		f := newGraphFixture(t)
		writeFile(t, f.repository, "src/beadshx/store/Types.hx", `package beadshx.store;

@:native( "github.com/steveyegge/beads/internal/types" )
extern class Issue {}
`)
		f.requireFailure(t, "externs over upstream Beads packages rose from 1 to 2")
	})
}

func TestGraphUpdateNeverRaisesTheBaseline(t *testing.T) {
	cases := map[string]func(t *testing.T, f *graphFixture){
		"a new upstream import": func(t *testing.T, f *graphFixture) {
			f.change(t, fakeMain, func(pkg *listedPackage) { pkg.imports = append(pkg.imports, fakeStorage) })
		},
		"a wider island reach": func(t *testing.T, f *graphFixture) {
			f.add(beadsPackage(fakeConfig, "fmt"), fakeStorage)
		},
		"a new island": func(t *testing.T, f *graphFixture) {
			f.add(beadsPackage(fakeBeads+"/internal/beadshx/newfacade"), fakeMain)
		},
		"an extern count rise": func(t *testing.T, f *graphFixture) {
			writeFile(t, f.repository, "src/beadshx/Extra.hx",
				"@:go.import(\"github.com/steveyegge/beads/issueops\")\nextern class Extra {}\n")
		},
		"a rise next to a shrink": func(t *testing.T, f *graphFixture) {
			f.remove(fakeWatch)
			writeFile(t, f.repository, "src/beadshx/Extra.hx",
				"@:go.import(\"github.com/steveyegge/beads/issueops\")\nextern class Extra {}\n")
		},
	}
	for name, grow := range cases {
		t.Run(name, func(t *testing.T) {
			f := newGraphFixture(t)
			before := f.baseline(t)
			grow(t, f)
			if _, err := f.run(t, true); err == nil {
				t.Fatal("update accepted growth")
			}
			if !bytes.Equal(before, f.baseline(t)) {
				t.Fatalf("refused update still changed the baseline:\n%s", f.baseline(t))
			}
		})
	}
}

func TestGraphShrinkFailsUntilUpdateLowersTheBaseline(t *testing.T) {
	cases := map[string]struct {
		shrink func(t *testing.T, f *graphFixture)
		gone   string
	}{
		"an island leaves the graph": {
			shrink: func(_ *testing.T, f *graphFixture) { f.remove(fakeWatch) },
			gone:   fakeWatch,
		},
		"an island reaches less": {
			shrink: func(t *testing.T, f *graphFixture) {
				f.change(t, fakeReadonly, func(pkg *listedPackage) {
					pkg.imports = slices.DeleteFunc(pkg.imports, func(path string) bool { return path == fakeEmbedded })
				})
				f.remove(fakeEmbedded)
			},
			gone: fakeEmbedded,
		},
		"an extern package leaves the graph": {
			shrink: func(_ *testing.T, f *graphFixture) { f.remove(fakeIssueops) },
			gone:   fakeIssueops,
		},
		"an extern is ported": {
			shrink: func(t *testing.T, f *graphFixture) {
				if err := os.Remove(filepath.Join(f.repository, upstreamHaxe)); err != nil {
					t.Fatal(err)
				}
			},
			gone: `"upstreamExterns": 0`,
		},
	}
	for name, test := range cases {
		t.Run(name, func(t *testing.T) {
			f := newGraphFixture(t)
			test.shrink(t, f)
			f.requireFailure(t, "shrank", updateMessage)
			stdout, err := f.run(t, true)
			if err != nil {
				t.Fatalf("update refused a shrink: %v", err)
			}
			if !strings.Contains(stdout, "baseline lowered") {
				t.Errorf("update did not report the lowered baseline:\n%s", stdout)
			}
			f.requirePass(t)
			lowered := string(f.baseline(t))
			if strings.HasPrefix(test.gone, `"`) {
				if !strings.Contains(lowered, test.gone) {
					t.Errorf("lowered baseline lacks %s:\n%s", test.gone, lowered)
				}
			} else if strings.Contains(lowered, test.gone) {
				t.Errorf("lowered baseline still lists %s:\n%s", test.gone, lowered)
			}
		})
	}
}

func TestCommittedExternsMatchTheBaseline(t *testing.T) {
	recorded, err := loadGraphBaseline(filepath.Join(repositoryRoot, graphBaselinePath))
	if err != nil {
		t.Fatalf("committed baseline: %v", err)
	}
	count, err := countUpstreamExterns(filepath.Join(repositoryRoot, haxeSourceRoot))
	if err != nil {
		t.Fatalf("count externs: %v", err)
	}
	if count != recorded.UpstreamExterns {
		t.Fatalf("authored Haxe has %d externs over upstream Beads packages; the baseline records %d",
			count, recorded.UpstreamExterns)
	}
}

func TestCommittedGeneratedModuleRefusesUpstreamImport(t *testing.T) {
	goModBytes, err := os.ReadFile(filepath.Join(repositoryRoot, bdhxModuleRoot, "go.mod"))
	if err != nil {
		t.Fatalf("read %s/go.mod: %v", bdhxModuleRoot, err)
	}
	goMod := string(goModBytes)
	if !strings.Contains(goMod, "module "+bdhxModule+"\n") {
		t.Fatalf("%s/go.mod does not declare module %s", bdhxModuleRoot, bdhxModule)
	}
	if strings.Contains(goMod, beadsModule) {
		t.Fatalf("%s/go.mod must not reference upstream %s", bdhxModuleRoot, beadsModule)
	}
	for _, line := range strings.Split(goMod, "\n") {
		trimmed := strings.TrimSpace(line)
		if trimmed == "replace" || strings.HasPrefix(trimmed, "replace ") || strings.HasPrefix(trimmed, "replace\t") || strings.HasPrefix(trimmed, "replace(") {
			t.Fatalf("%s/go.mod declares a module replacement: %s", bdhxModuleRoot, trimmed)
		}
	}

	// Parse the committed generated/go/go.mod with `go mod edit -json` so the
	// module path, absence of replacements, and absence of any upstream Beads
	// requirement are verified structurally without requiring third-party
	// modules (such as CGO-only go-icu-regex) to exist in GOMODCACHE.
	modEditCmd := exec.Command("go", "mod", "edit", "-json", filepath.Join(repositoryRoot, bdhxModuleRoot, "go.mod"))
	modEditCmd.Env = append(os.Environ(), "GOWORK=off", "GOPROXY=off")
	modEditOut, err := modEditCmd.CombinedOutput()
	if err != nil {
		t.Fatalf("go mod edit -json %s/go.mod: %v\n%s", bdhxModuleRoot, err, modEditOut)
	}
	var parsedMod struct {
		Module struct {
			Path string `json:"Path"`
		} `json:"Module"`
		Go      string `json:"Go"`
		Require []struct {
			Path string `json:"Path"`
		} `json:"Require"`
		Replace []struct {
			Old struct {
				Path string `json:"Path"`
			} `json:"Old"`
		} `json:"Replace"`
	}
	if err := json.Unmarshal(modEditOut, &parsedMod); err != nil {
		t.Fatalf("decode %s/go.mod json: %v", bdhxModuleRoot, err)
	}
	if parsedMod.Module.Path != bdhxModule {
		t.Fatalf("%s/go.mod declares module %q, want %q", bdhxModuleRoot, parsedMod.Module.Path, bdhxModule)
	}
	if len(parsedMod.Replace) != 0 {
		t.Fatalf("%s/go.mod declares %d module replacements, want 0", bdhxModuleRoot, len(parsedMod.Replace))
	}
	for _, req := range parsedMod.Require {
		if req.Path == beadsModule || strings.HasPrefix(req.Path, beadsModule+"/") || strings.HasPrefix(beadsModule, req.Path+"/") {
			t.Fatalf("%s/go.mod requires upstream-overlapping module %s", bdhxModuleRoot, req.Path)
		}
	}

	if _, err := os.ReadFile(filepath.Join(repositoryRoot, bdhxModuleRoot, "go.sum")); err != nil {
		t.Fatalf("read %s/go.sum: %v", bdhxModuleRoot, err)
	}
	probeDir := t.TempDir()
	writeFile(t, probeDir, "go.mod", fmt.Sprintf("module %s\n\ngo %s\n", parsedMod.Module.Path, parsedMod.Go))
	writeFile(t, probeDir, "probe/probe.go", "package probe\n\nimport _ \"github.com/steveyegge/beads/internal/types\"\n")
	cmd := exec.Command("go", "list", "-deps", "-mod=readonly", "./probe")
	cmd.Dir = probeDir
	cmd.Env = append(os.Environ(), "GOWORK=off", "GOPROXY=off")
	output, err := cmd.CombinedOutput()
	if err == nil {
		t.Fatalf("Go accepted an upstream internal import inside the isolated bdhx module:\n%s", output)
	}
	if !strings.Contains(string(output), "cannot find module providing package github.com/steveyegge/beads/internal/types") &&
		!strings.Contains(string(output), "no required module provides package github.com/steveyegge/beads/internal/types") {
		t.Fatalf("unexpected Go refusal for missing upstream module:\n%s", output)
	}

	// Even if a local module resolved github.com/steveyegge/beads, Go's own
	// internal-package visibility rule must still reject internal/... imports
	// from the separate bdhx module path.
	absRepoRoot, err := filepath.Abs(repositoryRoot)
	if err != nil {
		t.Fatalf("resolve repository root: %v", err)
	}
	internalProbeDir := t.TempDir()
	writeFile(t, internalProbeDir, "go.mod", fmt.Sprintf(
		"module %s\n\ngo 1.26.11\n\nrequire %s v0.0.0\n\nreplace %s => %s\n",
		bdhxModule, beadsModule, beadsModule, absRepoRoot,
	))
	writeFile(t, internalProbeDir, "probe/probe.go", "package probe\n\nimport _ \"github.com/steveyegge/beads/internal/types\"\n")
	internalCmd := exec.Command("go", "build", "./probe")
	internalCmd.Dir = internalProbeDir
	internalCmd.Env = append(os.Environ(), "GOWORK=off", "GOPROXY=off")
	internalOut, internalErr := internalCmd.CombinedOutput()
	if internalErr == nil {
		t.Fatalf("Go internal-package rule failed to reject upstream internal import:\n%s", internalOut)
	}
	if !strings.Contains(string(internalOut), "use of internal package github.com/steveyegge/beads/internal/types not allowed") {
		t.Fatalf("unexpected Go internal-package refusal:\n%s", internalOut)
	}
}
