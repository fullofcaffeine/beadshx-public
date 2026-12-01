package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// commandRegistrySource declares the command registry. test/command_registry
// prints it as JSON, and the gate names it in every registry problem.
const commandRegistrySource = "src/beadshx/cli/CommandRegistry.hx"

// rootCommand is the command that runs without a name, so it has no path in
// the registry.
const rootCommand = "cmd:bd"

// CommandRegistry is the command ownership registry of BHX-M06-03: the
// command paths that bdhx's parser accepts, as test/command_registry prints
// them from src/beadshx/cli/CommandRegistry.hx. A path is the words of a
// command: "dep list" is cmd:bd/dep/list.
type CommandRegistry struct {
	Commands   []string                   `json:"commands"`
	Aliases    []CommandRegistryAlias     `json:"aliases"`
	Extensions []CommandRegistryExtension `json:"extensions"`
}

// CommandRegistryAlias is an upstream alias of an owned command. Name
// replaces the last word of Command.
type CommandRegistryAlias struct {
	Name    string `json:"name"`
	Command string `json:"command"`
}

// CommandRegistryExtension is a BeadsHX command that upstream does not have,
// with the approved waiver that covers it.
type CommandRegistryExtension struct {
	Path   string `json:"path"`
	Waiver string `json:"waiver"`
}

// loadCommandRegistry decodes the printed registry. Strict decoding makes a
// new table, such as one for delegated commands, fail until the gate checks
// it.
func loadCommandRegistry(path string) (CommandRegistry, error) {
	content, err := os.ReadFile(filepath.Clean(path))
	if err != nil {
		return CommandRegistry{}, err
	}
	decoder := json.NewDecoder(bytes.NewReader(content))
	decoder.DisallowUnknownFields()
	var registry CommandRegistry
	if err := decoder.Decode(&registry); err != nil {
		return CommandRegistry{}, err
	}
	switch {
	case decoder.More():
		return CommandRegistry{}, errors.New("trailing data after the registry object")
	case registry.Commands == nil || registry.Aliases == nil || registry.Extensions == nil:
		return CommandRegistry{}, errors.New("the registry needs the commands, aliases and extensions tables")
	}
	return registry, nil
}

// commandPathID is the manifest command ID of a registry path.
func commandPathID(path string) string {
	return rootCommand + "/" + strings.ReplaceAll(path, " ", "/")
}

// aliasID is the command ID that an alias of the command gives: the alias
// replaces the last part of the ID.
func aliasID(command, alias string) string {
	return command[:strings.LastIndex(command, "/")+1] + alias
}

// checkCommandRegistry fails unless the command paths that bdhx's parser
// accepts are exactly the manifest's started commands (partial or
// implemented), the manifest's aliases of those commands, and extensions
// that an approved waiver covers. A not_started command must stay unknown to
// bdhx; scripts/beadshx/test-command-registry.sh proves the binary's
// refusals.
func (c *checker) checkCommandRegistry(registry CommandRegistry) {
	fail := func(format string, args ...any) {
		c.fail(format+" (%s)", append(args, commandRegistrySource)...)
	}
	c.requireSorted("command registry commands", registry.Commands)
	accepted := map[string]bool{}
	for _, path := range registry.Commands {
		id := commandPathID(path)
		accepted[id] = true
		command, ok := c.commands[id]
		switch {
		case !ok:
			fail("bdhx accepts %s, which the manifest does not list", id)
		case command.ImplementationState == "not_started":
			fail("bdhx accepts %s, which the manifest marks not_started", id)
		}
	}
	aliases := map[string]bool{}
	for _, alias := range registry.Aliases {
		owner := commandPathID(alias.Command)
		aliases[owner+" "+alias.Name] = true
		command, ok := c.commands[owner]
		switch {
		case !ok || !contains(command.Aliases, alias.Name):
			fail("bdhx accepts %s as an alias of %s, which the manifest does not give it", alias.Name, owner)
		case command.ImplementationState == "not_started":
			fail("bdhx accepts %s, the manifest's alias of %s, which the manifest marks not_started", alias.Name, owner)
		}
	}
	upstream := map[string]bool{}
	for _, command := range c.manifest.Commands {
		upstream[command.ID] = true
		for _, alias := range command.Aliases {
			upstream[aliasID(command.ID, alias)] = true
		}
		switch {
		case command.ImplementationState == "not_started" && command.ID == rootCommand:
			fail("bdhx runs the root command %s, which the manifest marks not_started", rootCommand)
			continue
		case command.ImplementationState == "not_started" || command.ID == rootCommand:
			continue
		case !accepted[command.ID]:
			fail("bdhx does not accept %s, which the manifest marks %s", command.ID, command.ImplementationState)
		}
		for _, alias := range command.Aliases {
			if !aliases[command.ID+" "+alias] {
				fail("bdhx does not accept %s, the manifest's alias of %s", alias, command.ID)
			}
		}
	}
	for _, extension := range registry.Extensions {
		if upstream[commandPathID(extension.Path)] {
			fail("bdhx extension %s is an upstream command or alias; the registry must list it as a command or an alias", extension.Path)
		}
		if waiver, ok := c.waivers[extension.Waiver]; !ok || waiver.Status != waiverApproved {
			fail("bdhx accepts the extension %s, but %s is not an approved waiver", extension.Path, extension.Waiver)
		}
	}
}

// readCommandRegistry loads the -command-registry file, or returns the
// problem that stops the registry check. The gate fails closed: a run
// without the registry fails.
func readCommandRegistry(path string) (CommandRegistry, string) {
	if path == "" {
		return CommandRegistry{}, "command registry: the gate needs -command-registry; scripts/beadshx/check-compatibility-manifest.sh prints it from " + commandRegistrySource
	}
	registry, err := loadCommandRegistry(path)
	if err != nil {
		return CommandRegistry{}, fmt.Sprintf("command registry is unreadable: %s: %v", path, err)
	}
	return registry, ""
}
