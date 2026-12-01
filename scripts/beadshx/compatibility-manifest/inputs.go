package main

import (
	"bytes"
	"compress/gzip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// repository reads files below one checkout root. Manifest paths are
// repository-relative, so every read goes through it.
type repository struct {
	root      string
	overrides map[string]string
}

func (r repository) abs(path string) string {
	if override, ok := r.overrides[path]; ok {
		return override
	}
	return filepath.Join(r.root, filepath.FromSlash(path))
}

func (r repository) read(path string) ([]byte, error) {
	return os.ReadFile(filepath.Clean(r.abs(path)))
}

func (r repository) isDir(path string) bool {
	info, err := os.Stat(filepath.Clean(r.abs(path)))
	return err == nil && info.IsDir()
}

func sha256Hex(content []byte) string {
	sum := sha256.Sum256(content)
	return hex.EncodeToString(sum[:])
}

func decodeJSON(content []byte, encoding string) (any, error) {
	if encoding == "gzip-json" {
		reader, err := gzip.NewReader(bytes.NewReader(content))
		if err != nil {
			return nil, err
		}
		inflated, err := io.ReadAll(reader)
		if err != nil {
			return nil, err
		}
		content = inflated
	}
	decoder := json.NewDecoder(bytes.NewReader(content))
	decoder.UseNumber()
	var value any
	if err := decoder.Decode(&value); err != nil {
		return nil, err
	}
	return value, nil
}

// jsonPointer resolves an RFC 6901 pointer.
func jsonPointer(document any, pointer string) (any, bool) {
	if pointer == "" {
		return document, true
	}
	current := document
	for _, raw := range strings.Split(strings.TrimPrefix(pointer, "/"), "/") {
		token := strings.ReplaceAll(strings.ReplaceAll(raw, "~1", "/"), "~0", "~")
		switch node := current.(type) {
		case map[string]any:
			next, ok := node[token]
			if !ok {
				return nil, false
			}
			current = next
		case []any:
			index, err := strconv.Atoi(token)
			if err != nil || index < 0 || index >= len(node) {
				return nil, false
			}
			current = node[index]
		default:
			return nil, false
		}
	}
	return current, true
}

// collectionRecords lists the records of a top-level inventory collection,
// keyed by record ID: array elements by id or profileId, an object that has
// its own id as one record, and any other object by key.
func collectionRecords(document any, collection string) (map[string]any, bool) {
	root, ok := document.(map[string]any)
	if !ok {
		return nil, false
	}
	value, ok := root[collection]
	if !ok {
		return nil, false
	}
	records := map[string]any{}
	switch node := value.(type) {
	case []any:
		for _, element := range node {
			object, ok := element.(map[string]any)
			if !ok {
				continue
			}
			for _, key := range []string{"id", "profileId"} {
				if id, ok := object[key].(string); ok {
					records[id] = object
					break
				}
			}
		}
	case map[string]any:
		if id, ok := node["id"].(string); ok {
			records[id] = node
		} else {
			for key, element := range node {
				records[key] = element
			}
		}
	default:
		return nil, false
	}
	return records, true
}

func splitSourceRef(ref string) (inventory, collection, id string, ok bool) {
	inventory, rest, found := strings.Cut(ref, "#")
	if !found {
		return "", "", "", false
	}
	collection, id, found = strings.Cut(rest, "/")
	if !found {
		return inventory, rest, "", true
	}
	return inventory, collection, id, true
}

// inventoryCommand is the part of an M02-01 command record the gate joins.
type inventoryCommand struct {
	ID       string   `json:"id"`
	Aliases  []string `json:"aliases"`
	Hidden   bool     `json:"hidden"`
	Runnable bool     `json:"runnable"`
}

type commandInventory struct {
	Snapshots []struct {
		Profile    string             `json:"profile"`
		Activation string             `json:"activation"`
		Commands   []inventoryCommand `json:"commands"`
	} `json:"snapshots"`
}

// inventoryView is the command set of the M02-01 inventory.
type inventoryView struct {
	commands  map[string]inventoryCommand
	instances map[string]map[string]bool // command -> "profile/activation"
}

func loadCommandInventory(content []byte) (inventoryView, error) {
	reader, err := gzip.NewReader(bytes.NewReader(content))
	if err != nil {
		return inventoryView{}, err
	}
	inflated, err := io.ReadAll(reader)
	if err != nil {
		return inventoryView{}, err
	}
	var inventory commandInventory
	if err := json.Unmarshal(inflated, &inventory); err != nil {
		return inventoryView{}, err
	}
	view := inventoryView{commands: map[string]inventoryCommand{}, instances: map[string]map[string]bool{}}
	for _, snapshot := range inventory.Snapshots {
		for _, command := range snapshot.Commands {
			if _, ok := view.commands[command.ID]; !ok {
				view.commands[command.ID] = command
				view.instances[command.ID] = map[string]bool{}
			}
			view.instances[command.ID][snapshot.Profile+"/"+snapshot.Activation] = true
		}
	}
	return view, nil
}

// commandTrees builds the command tree of each inventory profile from the
// union of its activations. A flag has a no-option default when cobra lets
// it stand without a value.
func commandTrees(content []byte) (map[string]*commandTree, error) {
	reader, err := gzip.NewReader(bytes.NewReader(content))
	if err != nil {
		return nil, err
	}
	inflated, err := io.ReadAll(reader)
	if err != nil {
		return nil, err
	}
	var inventory struct {
		Snapshots []struct {
			Profile  string `json:"profile"`
			Commands []struct {
				ID                string   `json:"id"`
				Name              string   `json:"name"`
				Path              string   `json:"path"`
				Aliases           []string `json:"aliases"`
				Runnable          bool     `json:"runnable"`
				EffectiveFlagRefs []string `json:"effectiveFlagRefs"`
			} `json:"commands"`
			FlagDeclarations []struct {
				ID              string  `json:"id"`
				Name            string  `json:"name"`
				Shorthand       *string `json:"shorthand"`
				NoOptionDefault *string `json:"noOptionDefault"`
			} `json:"flagDeclarations"`
		} `json:"snapshots"`
	}
	if err := json.Unmarshal(inflated, &inventory); err != nil {
		return nil, err
	}
	type flagInfo struct {
		name, short string
		noValue     bool
	}
	trees := map[string]*commandTree{}
	byPath := map[string]map[string]*commandNode{}
	for _, snapshot := range inventory.Snapshots {
		flags := map[string]flagInfo{}
		for _, declaration := range snapshot.FlagDeclarations {
			info := flagInfo{name: declaration.Name}
			if declaration.Shorthand != nil {
				info.short = *declaration.Shorthand
			}
			info.noValue = declaration.NoOptionDefault != nil && *declaration.NoOptionDefault != ""
			flags[declaration.ID] = info
		}
		if byPath[snapshot.Profile] == nil {
			byPath[snapshot.Profile] = map[string]*commandNode{}
			trees[snapshot.Profile] = &commandTree{}
		}
		nodes := byPath[snapshot.Profile]
		for _, command := range snapshot.Commands {
			node, ok := nodes[command.Path]
			if !ok {
				node = &commandNode{id: command.ID, name: command.Name, aliases: command.Aliases,
					runnable: command.Runnable, long: map[string]bool{}, short: map[string]bool{}}
				nodes[command.Path] = node
			}
			for _, ref := range command.EffectiveFlagRefs {
				flag, ok := flags[ref]
				if !ok {
					return nil, fmt.Errorf("command %s names undeclared flag %s", command.ID, ref)
				}
				node.long[flag.name] = flag.noValue
				if flag.short != "" {
					node.short[flag.short] = flag.noValue
				}
			}
		}
	}
	for profile, nodes := range byPath {
		for _, path := range sortedKeys(nodes) {
			index := strings.LastIndex(path, " ")
			if index < 0 {
				trees[profile].root = nodes[path]
				continue
			}
			owner, ok := nodes[path[:index]]
			if !ok {
				return nil, fmt.Errorf("command path %s has no parent in profile %s", path, profile)
			}
			owner.children = append(owner.children, nodes[path])
		}
		if trees[profile].root == nil {
			return nil, fmt.Errorf("profile %s has no root command", profile)
		}
	}
	return trees, nil
}

var whitespaceRun = regexp.MustCompile(`\s+`)

func normalizeSpace(text string) string {
	return strings.TrimSpace(whitespaceRun.ReplaceAllString(text, " "))
}

func markdownHeadings(text string) map[string]bool {
	headings := map[string]bool{}
	for _, line := range strings.Split(text, "\n") {
		if strings.HasPrefix(line, "#") {
			headings[strings.TrimSpace(strings.TrimLeft(line, "#"))] = true
		}
	}
	return headings
}

// markdownSection returns the body of the first heading with this text, up
// to the next heading of the same or a higher level. Like markdownHeadings,
// it takes every line that starts with "#" as a heading.
func markdownSection(text, heading string) (string, bool) {
	lines := strings.Split(text, "\n")
	for start, line := range lines {
		level := headingLevel(line)
		if level == 0 || strings.TrimSpace(strings.TrimLeft(line, "#")) != heading {
			continue
		}
		end := start + 1
		for end < len(lines) {
			if next := headingLevel(lines[end]); next > 0 && next <= level {
				break
			}
			end++
		}
		return strings.Join(lines[start+1:end], "\n"), true
	}
	return "", false
}

func headingLevel(line string) int {
	return len(line) - len(strings.TrimLeft(line, "#"))
}

// containsToken reports whether token occurs in text with no ID character
// (a letter, a digit, '-', '_' or ':') right before or after it, so that
// waiver:a does not match inside waiver:a-b.
func containsToken(text, token string) bool {
	if token == "" {
		return false
	}
	for offset := 0; ; {
		index := strings.Index(text[offset:], token)
		if index < 0 {
			return false
		}
		start := offset + index
		end := start + len(token)
		if (start == 0 || !isIDByte(text[start-1])) && (end == len(text) || !isIDByte(text[end])) {
			return true
		}
		offset = start + 1
	}
}

func isIDByte(b byte) bool {
	return b == '-' || b == '_' || b == ':' || b >= '0' && b <= '9' || b >= 'a' && b <= 'z' || b >= 'A' && b <= 'Z'
}

var taskReference = regexp.MustCompile(`beadshx-[a-z0-9]+(?:[.-][a-z0-9]+)*`)

func taskReferences(text string) []string {
	seen := map[string]bool{}
	for _, match := range taskReference.FindAllString(text, -1) {
		seen[strings.TrimRight(match, ".-")] = true
	}
	return sortedKeys(seen)
}

func sortedKeys[V any](values map[string]V) []string {
	keys := make([]string, 0, len(values))
	for key := range values {
		keys = append(keys, key)
	}
	sort.Strings(keys)
	return keys
}

func stringValue(value any) string {
	switch typed := value.(type) {
	case string:
		return typed
	case json.Number:
		return typed.String()
	case bool:
		return strconv.FormatBool(typed)
	case nil:
		return ""
	default:
		return fmt.Sprint(typed)
	}
}

func stringList(value any) []string {
	items, ok := value.([]any)
	if !ok {
		return nil
	}
	out := make([]string, 0, len(items))
	for _, item := range items {
		out = append(out, stringValue(item))
	}
	return out
}
