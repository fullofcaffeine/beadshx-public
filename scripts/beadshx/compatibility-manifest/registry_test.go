package main

import (
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

// registryManifest has a started root, two started commands (one with an
// alias), a not-started command with an alias, and an approved and a
// pending waiver.
func registryManifest() Manifest {
	return Manifest{
		Commands: []Command{
			{ID: "cmd:bd", ImplementationState: "partial"},
			{ID: "cmd:bd/create", Aliases: []string{"new"}, ImplementationState: "not_started"},
			{ID: "cmd:bd/dep", ImplementationState: "partial"},
			{ID: "cmd:bd/dep/list", ImplementationState: "implemented"},
			{ID: "cmd:bd/dep/remove", Aliases: []string{"rm"}, ImplementationState: "not_started"},
			{ID: "cmd:bd/status", Aliases: []string{"stats"}, ImplementationState: "partial"},
		},
		Waivers: []Waiver{
			{ID: "waiver:approved", Status: waiverApproved},
			{ID: "waiver:pending", Status: "pending"},
		},
	}
}

func matchingRegistry() CommandRegistry {
	return CommandRegistry{
		Commands:   []string{"dep", "dep list", "status"},
		Aliases:    []CommandRegistryAlias{{Name: "stats", Command: "status"}},
		Extensions: []CommandRegistryExtension{{Path: "snapshot", Waiver: "waiver:approved"}},
	}
}

func TestCommandRegistryMustEqualTheStartedCommands(t *testing.T) {
	const source = " (src/beadshx/cli/CommandRegistry.hx)"
	cases := []struct {
		name     string
		manifest func(*Manifest)
		registry func(*CommandRegistry)
		want     []string
	}{
		{"equal sets", nil, nil, nil},
		{"accepted but not started",
			nil,
			func(r *CommandRegistry) { r.Commands = []string{"create", "dep", "dep list", "status"} },
			[]string{"bdhx accepts cmd:bd/create, which the manifest marks not_started" + source}},
		{"nested path accepted but not started",
			nil,
			func(r *CommandRegistry) { r.Commands = []string{"dep", "dep list", "dep remove", "status"} },
			[]string{"bdhx accepts cmd:bd/dep/remove, which the manifest marks not_started" + source}},
		{"started but not accepted",
			func(m *Manifest) { m.Commands[1].ImplementationState = "partial" },
			nil,
			[]string{
				"bdhx does not accept cmd:bd/create, which the manifest marks partial" + source,
				"bdhx does not accept new, the manifest's alias of cmd:bd/create" + source,
			}},
		{"nested path started but not accepted",
			nil,
			func(r *CommandRegistry) { r.Commands = []string{"dep", "status"} },
			[]string{"bdhx does not accept cmd:bd/dep/list, which the manifest marks implemented" + source}},
		{"a path that the manifest does not list",
			nil,
			func(r *CommandRegistry) { r.Commands = []string{"dep", "dep list", "frobnicate", "status"} },
			[]string{"bdhx accepts cmd:bd/frobnicate, which the manifest does not list" + source}},
		{"unsorted and duplicate paths",
			nil,
			func(r *CommandRegistry) { r.Commands = []string{"dep list", "dep", "status", "status"} },
			[]string{
				"unsorted IDs in command registry commands: dep must come before dep list",
				"duplicate ID in command registry commands: status",
			}},
		{"alias missing",
			nil,
			func(r *CommandRegistry) { r.Aliases = nil },
			[]string{"bdhx does not accept stats, the manifest's alias of cmd:bd/status" + source}},
		{"alias that the manifest does not give",
			nil,
			func(r *CommandRegistry) {
				r.Aliases = append(r.Aliases, CommandRegistryAlias{Name: "st", Command: "status"})
			},
			[]string{"bdhx accepts st as an alias of cmd:bd/status, which the manifest does not give it" + source}},
		{"alias of a command that is not started",
			nil,
			func(r *CommandRegistry) {
				r.Aliases = append(r.Aliases, CommandRegistryAlias{Name: "rm", Command: "dep remove"})
			},
			[]string{"bdhx accepts rm, the manifest's alias of cmd:bd/dep/remove, which the manifest marks not_started" + source}},
		{"extension without an approved waiver",
			nil,
			func(r *CommandRegistry) { r.Extensions[0].Waiver = "waiver:pending" },
			[]string{"bdhx accepts the extension snapshot, but waiver:pending is not an approved waiver" + source}},
		{"extension with an unknown waiver",
			nil,
			func(r *CommandRegistry) { r.Extensions[0].Waiver = "waiver:missing" },
			[]string{"bdhx accepts the extension snapshot, but waiver:missing is not an approved waiver" + source}},
		{"extension that names an upstream alias",
			nil,
			func(r *CommandRegistry) { r.Extensions[0].Path = "new" },
			[]string{"bdhx extension new is an upstream command or alias; the registry must list it as a command or an alias" + source}},
		{"root not started",
			func(m *Manifest) { m.Commands[0].ImplementationState = "not_started" },
			nil,
			[]string{"bdhx runs the root command cmd:bd, which the manifest marks not_started" + source}},
	}
	for _, test := range cases {
		manifest := registryManifest()
		if test.manifest != nil {
			test.manifest(&manifest)
		}
		registry := matchingRegistry()
		if test.registry != nil {
			test.registry(&registry)
		}
		c := newChecker(manifest, repository{}, "2026-12-01", false)
		c.indexIDs()
		c.errors = nil
		c.checkCommandRegistry(registry)
		if !reflect.DeepEqual(c.errors, test.want) {
			t.Errorf("%s: errors\n got %q\nwant %q", test.name, c.errors, test.want)
		}
	}
}

func TestLoadCommandRegistryRejectsUnknownFields(t *testing.T) {
	directory := t.TempDir()
	valid := filepath.Join(directory, "valid.json")
	if err := os.WriteFile(valid, []byte(`{"commands": ["dep"], "aliases": [{"name": "stats", "command": "status"}], "extensions": []}`), 0o600); err != nil {
		t.Fatal(err)
	}
	registry, err := loadCommandRegistry(valid)
	if err != nil {
		t.Fatalf("loadCommandRegistry: %v", err)
	}
	want := CommandRegistry{Commands: []string{"dep"}, Aliases: []CommandRegistryAlias{{Name: "stats", Command: "status"}}, Extensions: []CommandRegistryExtension{}}
	if !reflect.DeepEqual(registry, want) {
		t.Errorf("loadCommandRegistry = %+v; want %+v", registry, want)
	}
	for name, content := range map[string]string{
		"unknown field":  `{"commands": [], "aliases": [], "extensions": [], "delegated": []}`,
		"missing table":  `{"commands": [], "aliases": []}`,
		"trailing value": `{"commands": [], "aliases": [], "extensions": []} {}`,
	} {
		path := filepath.Join(directory, "invalid.json")
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		if _, err := loadCommandRegistry(path); err == nil {
			t.Errorf("%s: loadCommandRegistry accepted %s", name, content)
		}
	}
}
