package main

// The dependency-graph check enforces clause 2 of ADR 0010 and the extern
// ratchet of its Enforcement section.
//
// Why: the bdhx release may contain only Go that haxe.go generated from
// authored Haxe, the hxrt runtime that the compiler copies, the Go standard
// library and independent third-party modules. No upstream Beads package may
// be in its graph. Until zero, the islands under internal/beadshx and the
// Haxe externs over upstream packages still reach upstream Beads. That
// remainder is recorded and may only shrink.
//
// What: the check lists the graph of the bdhx main package and classifies each
// package. It fails when a package has no class, when generated Go imports an
// upstream package directly that the baseline does not list, when an island
// is new, when an island or an extern package reaches an upstream package that
// the baseline does not list for it, and when an upstream package is reached
// outside the islands and extern packages. It also counts the externs over
// upstream packages in authored Haxe and fails when the count rises. The
// ratchet is as strict as the island ratchet: the check also fails while the
// baseline is above the graph, until --update lowers it in the same commit.
//
// How: `go list -deps -json` runs inside generated/go (with GOWORK=off and
// -mod=readonly) once for each build target in graphTargets, and the graphs
// are merged by import path. A package is haxe.go-generated Go or the runtime
// only when each of its Go files is in the module-relative ownership manifest
// that haxe.go writes. An island is a package under internal/beadshx. An
// upstream Beads package is any other package of module
// github.com/steveyegge/beads. An extern package is an upstream package that a
// generated or runtime package imports. An extern is one @:go.import or
// @:native metadata in authored Haxe under src whose first argument names an
// upstream package; lines that start a comment are skipped.

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strings"
)

const (
	graphBaselinePath = "compatibility/native-islands/dependency-graph.json"
	haxeSourceRoot    = "src"
	bdhxModuleRoot    = "generated/go"
	ownershipPath     = "generated/go/bdhx/.reflaxe-go-owned.json"
	generateCommand   = "./scripts/beadshx/generate-source.sh"

	beadsModule     = "github.com/steveyegge/beads"
	bdhxModule      = "github.com/fullofcaffeine/beadshx/generated/go"
	generatedImport = bdhxModule + "/bdhx"
	runtimeImport   = bdhxModule + "/hxrt"
	islandImport    = beadsModule + "/" + islandRoot

	goListFields = "ImportPath,Standard,Module,Imports,GoFiles,CgoFiles,Error"
)

// graphTargets fix the listed graph on every host. They cover the CGO and
// no-CGO builds (ADR 0010 clause 8) and the platform files of each release
// operating system.
var graphTargets = []struct{ goos, cgo string }{
	{"darwin", "1"}, {"darwin", "0"},
	{"freebsd", "1"}, {"freebsd", "0"},
	{"linux", "1"}, {"linux", "0"},
	{"windows", "1"}, {"windows", "0"},
}

// externBinding matches metadata that binds a Haxe extern to a Go package.
var externBinding = regexp.MustCompile(`@:(?:go\.import|native)\s*\(\s*"([^"]*)"`)

type packageClass string

const (
	unclassified    packageClass = ""
	generatedClass  packageClass = "generated"
	runtimeClass    packageClass = "runtime"
	standardClass   packageClass = "standard"
	thirdPartyClass packageClass = "third-party"
	islandClass     packageClass = "island"
	upstreamClass   packageClass = "upstream"
)

type graphBaseline struct {
	SchemaVersion   int                 `json:"schemaVersion"`
	MainPackage     string              `json:"mainPackage"`
	Islands         map[string][]string `json:"islands"`
	ExternPackages  map[string][]string `json:"externPackages"`
	UpstreamExterns int                 `json:"upstreamExterns"`
}

type goModule struct {
	Path    string
	Version string
	Replace *goModule
}

type goPackageError struct {
	Err string
}

// goPackage holds the fields of `go list -json` that the check reads.
type goPackage struct {
	ImportPath string
	Standard   bool
	Module     *goModule
	Imports    []string
	GoFiles    []string
	CgoFiles   []string
	Error      *goPackageError
}

// packageLister returns the packages of the bdhx graph, possibly once for
// each of several build targets.
type packageLister func(repository string) ([]goPackage, error)

type graphMeasurement struct {
	total          int
	counts         map[packageClass]int
	islands        map[string][]string
	externPackages map[string][]string
	failures       []string
}

func runGraph(repository string, update bool, stdout io.Writer, list packageLister) error {
	recordedPath := filepath.Join(repository, graphBaselinePath)
	recorded, err := loadGraphBaseline(recordedPath)
	if err != nil {
		return err
	}
	owned, err := loadOwnedFiles(repository)
	if err != nil {
		return err
	}
	externs, err := countUpstreamExterns(filepath.Join(repository, haxeSourceRoot))
	if err != nil {
		return err
	}
	listed, err := list(repository)
	if err != nil {
		return err
	}
	current := measureGraph(listed, owned)

	islandGrowth, islandShrink := compareReach("island", "island %s is not in the baseline; ADR 0010 allows no new island",
		recorded.Islands, current.islands)
	externGrowth, externShrink := compareReach("extern package",
		"generated Go imports upstream Beads package %s directly; the baseline does not list it",
		recorded.ExternPackages, current.externPackages)
	failures := slices.Concat(current.failures, islandGrowth, externGrowth)
	if externs > recorded.UpstreamExterns {
		failures = append(failures, fmt.Sprintf("externs over upstream Beads packages rose from %d to %d in authored Haxe under %s",
			recorded.UpstreamExterns, externs, haxeSourceRoot))
	}
	if len(failures) > 0 {
		return fmt.Errorf("%s\nADR 0010 clause 2 allows no upstream Beads package in the bdhx graph; the islands and externs "+
			"that still reach one may only shrink. Port the behavior to Haxe instead. Raising %s needs an owner decision and a hand edit",
			strings.Join(failures, "\n"), graphBaselinePath)
	}

	shrinks := slices.Concat(islandShrink, externShrink)
	if externs < recorded.UpstreamExterns {
		shrinks = append(shrinks, fmt.Sprintf("externs over upstream Beads packages fell from %d to %d",
			recorded.UpstreamExterns, externs))
	}
	if update && len(shrinks) > 0 {
		next := graphBaseline{SchemaVersion: 1, MainPackage: generatedImport, Islands: current.islands,
			ExternPackages: current.externPackages, UpstreamExterns: externs}
		if err := writeBaseline(recordedPath, next); err != nil {
			return err
		}
		_, err := fmt.Fprintf(stdout, "dependency graph: baseline lowered to %d islands, %d extern packages and %d externs; "+
			"commit %s with this change\n", len(current.islands), len(current.externPackages), externs, graphBaselinePath)
		return err
	}
	if len(shrinks) > 0 {
		return fmt.Errorf("the upstream reach shrank:\n%s\nlower the baseline in this commit: %s",
			strings.Join(shrinks, "\n"), updateCommand)
	}
	_, err = fmt.Fprintf(stdout, "dependency graph: PASS (%d packages: %d generated, %d runtime, %d standard, %d third-party, "+
		"%d island, %d upstream, all behind %d islands and %d extern packages; %d externs over upstream Beads packages)\n",
		current.total, current.counts[generatedClass], current.counts[runtimeClass], current.counts[standardClass],
		current.counts[thirdPartyClass], current.counts[islandClass], current.counts[upstreamClass],
		len(current.islands), len(current.externPackages), externs)
	return err
}

// listGraph runs `go list -deps -json` on the bdhx main package once for each
// build target.
func listGraph(repository string) ([]goPackage, error) {
	var listed []goPackage
	for _, target := range graphTargets {
		command := exec.Command("go", "list", "-mod=readonly", "-deps", "-json="+goListFields, "-tags=gms_pure_go", "./bdhx")
		command.Dir = filepath.Join(repository, bdhxModuleRoot)
		command.Env = append(os.Environ(), "GOWORK=off", "GOOS="+target.goos, "GOARCH=amd64", "CGO_ENABLED="+target.cgo)
		var stderr bytes.Buffer
		command.Stderr = &stderr
		output, err := command.Output()
		if err != nil {
			return nil, fmt.Errorf("go list for %s/amd64 with CGO_ENABLED=%s: %w\n%s",
				target.goos, target.cgo, err, strings.TrimSpace(stderr.String()))
		}
		packages, err := decodePackages(bytes.NewReader(output))
		if err != nil {
			return nil, err
		}
		listed = append(listed, packages...)
	}
	return listed, nil
}

// decodePackages reads the stream of JSON objects that `go list -json` prints.
func decodePackages(reader io.Reader) ([]goPackage, error) {
	decoder := json.NewDecoder(reader)
	var packages []goPackage
	for {
		var pkg goPackage
		err := decoder.Decode(&pkg)
		if errors.Is(err, io.EOF) {
			return packages, nil
		}
		if err != nil {
			return nil, fmt.Errorf("decode go list output: %w", err)
		}
		packages = append(packages, pkg)
	}
}

func loadGraphBaseline(path string) (graphBaseline, error) {
	// #nosec G304 -- the path is the fixed baseline inside the repository.
	data, err := os.ReadFile(path)
	if err != nil {
		return graphBaseline{}, fmt.Errorf("read baseline: %w", err)
	}
	var recorded graphBaseline
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(&recorded); err != nil {
		return graphBaseline{}, fmt.Errorf("parse %s: %w", graphBaselinePath, err)
	}
	if recorded.SchemaVersion != 1 || recorded.MainPackage != generatedImport || recorded.UpstreamExterns < 0 ||
		!validReach(recorded.Islands, isIsland) || !validReach(recorded.ExternPackages, isUpstream) {
		return graphBaseline{}, fmt.Errorf("%s must have schemaVersion 1, mainPackage %q, island keys under %s, "+
			"upstream extern-package keys, sorted lists of distinct upstream packages and a non-negative upstreamExterns",
			graphBaselinePath, generatedImport, islandImport)
	}
	return recorded, nil
}

func validReach(reach map[string][]string, validEntry func(string) bool) bool {
	for entry, packages := range reach {
		if !validEntry(entry) || !sort.StringsAreSorted(packages) {
			return false
		}
		for index, path := range packages {
			if !isUpstream(path) || (index > 0 && packages[index-1] == path) {
				return false
			}
		}
	}
	return true
}

// loadOwnedFiles returns the repository paths that haxe.go generated or copied.
func loadOwnedFiles(repository string) (map[string]bool, error) {
	// #nosec G304 -- the path is the fixed ownership manifest inside the repository.
	data, err := os.ReadFile(filepath.Join(repository, ownershipPath))
	if errors.Is(err, fs.ErrNotExist) {
		return nil, fmt.Errorf("the generated Go is missing (%s); run %s first", ownershipPath, generateCommand)
	}
	if err != nil {
		return nil, fmt.Errorf("read ownership manifest: %w", err)
	}
	var manifest struct {
		Files []struct {
			Path string `json:"path"`
		} `json:"files"`
	}
	if err := json.Unmarshal(data, &manifest); err != nil {
		return nil, fmt.Errorf("parse %s: %w", ownershipPath, err)
	}
	owned := map[string]bool{}
	for _, file := range manifest.Files {
		owned[file.Path] = true
	}
	return owned, nil
}

func measureGraph(listed []goPackage, owned map[string]bool) graphMeasurement {
	packages := mergePackages(listed)
	result := graphMeasurement{
		total:          len(packages),
		counts:         map[packageClass]int{},
		islands:        map[string][]string{},
		externPackages: map[string][]string{},
	}
	if _, ok := packages[generatedImport]; !ok {
		result.failures = append(result.failures, "go list did not list the main package "+generatedImport)
		return result
	}
	paths := sortedKeys(packages)
	classes := map[string]packageClass{}
	for _, path := range paths {
		pkg := packages[path]
		if pkg.Error != nil {
			result.failures = append(result.failures, fmt.Sprintf("go list reports an error for %s: %s", path, pkg.Error.Err))
		}
		for _, imported := range pkg.Imports {
			if _, ok := packages[imported]; !ok && imported != "C" {
				result.failures = append(result.failures, fmt.Sprintf("go list did not list %s, which %s imports", imported, path))
			}
		}
		class, reason := classify(pkg, owned)
		if class == unclassified {
			result.failures = append(result.failures, fmt.Sprintf("package %s is not classified: %s", path, reason))
			continue
		}
		classes[path] = class
		result.counts[class]++
	}

	for _, path := range paths {
		switch classes[path] {
		case islandClass:
			result.islands[path] = upstreamReach(packages, classes, path)
		case generatedClass, runtimeClass:
			for _, imported := range packages[path].Imports {
				if classes[imported] == upstreamClass {
					result.externPackages[imported] = upstreamReach(packages, classes, imported)
				}
			}
		}
	}

	covered := map[string]bool{}
	for _, reach := range result.islands {
		for _, path := range reach {
			covered[path] = true
		}
	}
	for entry, reach := range result.externPackages {
		covered[entry] = true
		for _, path := range reach {
			covered[path] = true
		}
	}
	for _, path := range paths {
		if classes[path] == upstreamClass && !covered[path] {
			result.failures = append(result.failures, fmt.Sprintf(
				"upstream Beads package %s is reached outside the islands and extern packages (imported by %s)",
				path, strings.Join(importers(packages, path), ", ")))
		}
	}
	return result
}

// mergePackages joins the graphs of several build targets by import path.
func mergePackages(listed []goPackage) map[string]*goPackage {
	merged := map[string]*goPackage{}
	for _, pkg := range listed {
		existing, ok := merged[pkg.ImportPath]
		if !ok {
			copied := pkg
			merged[pkg.ImportPath] = &copied
			continue
		}
		existing.Standard = existing.Standard || pkg.Standard
		if existing.Module == nil {
			existing.Module = pkg.Module
		}
		if existing.Error == nil {
			existing.Error = pkg.Error
		}
		existing.Imports = union(existing.Imports, pkg.Imports)
		existing.GoFiles = union(existing.GoFiles, pkg.GoFiles)
		existing.CgoFiles = union(existing.CgoFiles, pkg.CgoFiles)
	}
	return merged
}

// classify returns the class of pkg, or unclassified and the reason.
func classify(pkg *goPackage, owned map[string]bool) (packageClass, string) {
	path := pkg.ImportPath
	switch {
	case pkg.Standard:
		return standardClass, ""
	case within(path, generatedImport):
		return ownedClass(pkg, owned, generatedClass)
	case within(path, runtimeImport):
		return ownedClass(pkg, owned, runtimeClass)
	case within(path, bdhxModule):
		return unclassified, "it is in the bdhx module but is neither the haxe.go output nor its runtime"
	case isIsland(path):
		return islandClass, ""
	case within(path, beadsModule):
		return upstreamClass, ""
	case pkg.Module == nil:
		return unclassified, "it is neither in the standard library nor in a module"
	case pkg.Module.Replace != nil && pkg.Module.Replace.Version == "":
		return unclassified, fmt.Sprintf("module %s is replaced by the local directory %s, so it is not an independent module",
			pkg.Module.Path, pkg.Module.Replace.Path)
	case pkg.Module.Replace != nil:
		return unclassified, fmt.Sprintf("module %s is replaced by %s@%s, violating the no-module-replacements lock",
			pkg.Module.Path, pkg.Module.Replace.Path, pkg.Module.Replace.Version)
	default:
		return thirdPartyClass, ""
	}
}

// ownedClass returns class when haxe.go owns every Go file of pkg.
func ownedClass(pkg *goPackage, owned map[string]bool, class packageClass) (packageClass, string) {
	directory := strings.TrimPrefix(pkg.ImportPath, bdhxModule+"/")
	var foreign []string
	for _, file := range slices.Concat(pkg.GoFiles, pkg.CgoFiles) {
		if path := directory + "/" + file; !owned[path] {
			foreign = append(foreign, path)
		}
	}
	if len(foreign) > 0 {
		sort.Strings(foreign)
		return unclassified, fmt.Sprintf("haxe.go did not write %s (not in %s)", strings.Join(foreign, ", "), ownershipPath)
	}
	return class, ""
}

// upstreamReach returns the sorted upstream packages that entry reaches,
// without entry itself.
func upstreamReach(packages map[string]*goPackage, classes map[string]packageClass, entry string) []string {
	reached := []string{}
	visited := map[string]bool{entry: true}
	queue := []string{entry}
	for len(queue) > 0 {
		pkg := packages[queue[0]]
		queue = queue[1:]
		for _, imported := range pkg.Imports {
			if visited[imported] || packages[imported] == nil {
				continue
			}
			visited[imported] = true
			queue = append(queue, imported)
			if classes[imported] == upstreamClass {
				reached = append(reached, imported)
			}
		}
	}
	sort.Strings(reached)
	return reached
}

// compareReach returns the growth of current over recorded, and the entries
// and packages that recorded lists but current no longer has.
func compareReach(kind, newEntry string, recorded, current map[string][]string) (growth, shrinks []string) {
	for _, entry := range sortedKeys(current) {
		recordedReach, ok := recorded[entry]
		if !ok {
			growth = append(growth, fmt.Sprintf(newEntry, entry))
			continue
		}
		added, removed := difference(recordedReach, current[entry])
		for _, path := range added {
			growth = append(growth, fmt.Sprintf("%s %s now reaches upstream Beads package %s", kind, entry, path))
		}
		for _, path := range removed {
			shrinks = append(shrinks, fmt.Sprintf("%s %s no longer reaches %s", kind, entry, path))
		}
	}
	for _, entry := range sortedKeys(recorded) {
		if _, ok := current[entry]; !ok {
			shrinks = append(shrinks, fmt.Sprintf("%s %s left the graph", kind, entry))
		}
	}
	return growth, shrinks
}

// countUpstreamExterns counts the externs over upstream Beads packages in the
// Haxe files under root.
func countUpstreamExterns(root string) (int, error) {
	count := 0
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if entry.IsDir() || filepath.Ext(path) != ".hx" {
			return nil
		}
		// #nosec G304 -- the walk stays inside the authored Haxe tree.
		source, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		for _, line := range strings.Split(string(source), "\n") {
			trimmed := strings.TrimSpace(line)
			if strings.HasPrefix(trimmed, "//") || strings.HasPrefix(trimmed, "/*") || strings.HasPrefix(trimmed, "*") {
				continue
			}
			for _, match := range externBinding.FindAllStringSubmatch(line, -1) {
				if isUpstream(match[1]) {
					count++
				}
			}
		}
		return nil
	})
	if err != nil {
		return 0, fmt.Errorf("scan %s: %w", haxeSourceRoot, err)
	}
	return count, nil
}

func importers(packages map[string]*goPackage, path string) []string {
	var found []string
	for importer, pkg := range packages {
		if slices.Contains(pkg.Imports, path) {
			found = append(found, importer)
		}
	}
	sort.Strings(found)
	return found
}

func isIsland(path string) bool {
	return within(path, islandImport)
}

// isUpstream reports whether path names an upstream Beads package: module
// github.com/steveyegge/beads outside internal/beadshx.
func isUpstream(path string) bool {
	return within(path, beadsModule) && !isIsland(path)
}

func within(path, root string) bool {
	return path == root || strings.HasPrefix(path, root+"/")
}

func union(left, right []string) []string {
	joined := slices.Concat(left, right)
	sort.Strings(joined)
	return slices.Compact(joined)
}

func sortedKeys[V any](values map[string]V) []string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}
