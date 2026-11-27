package main

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
)

// testTree is a small cobra tree: a runnable root with --db (takes a
// value), --json and -C; list; dep (runnable) with tree; config (a group)
// with get; and help.
func testTree() *commandTree {
	node := func(id, name string, runnable bool, children ...*commandNode) *commandNode {
		return &commandNode{id: id, name: name, runnable: runnable, children: children,
			long:  map[string]bool{"db": false, "json": true, "directory": false, "help": true},
			short: map[string]bool{"C": false, "h": true}}
	}
	tree := node("cmd:bd/dep/tree", "tree", true)
	tree.long["max-depth"] = false
	return &commandTree{root: node("cmd:bd", "bd", true,
		node("cmd:bd/list", "list", true),
		node("cmd:bd/dep", "dep", true, tree),
		node("cmd:bd/config", "config", false, node("cmd:bd/config/get", "get", true)),
		node("cmd:bd/help", "help", true))}
}

func knownWords(text string) []expandedWord {
	var out []expandedWord
	for _, field := range strings.Fields(text) {
		if field == "?" {
			out = append(out, expandedWord{text: "\x000\x00", raw: `"$id"`})
			continue
		}
		out = append(out, expandedWord{text: field, raw: field})
	}
	return out
}

func TestCommandTreeFindFollowsCobra(t *testing.T) {
	cases := []struct{ arguments, command, problem string }{
		{"list --json", "cmd:bd/list", ""},
		{"--db x list", "cmd:bd/list", ""},
		{"--json list", "cmd:bd/list", ""},
		{"-C . list", "cmd:bd/list", ""},
		// An unknown flag takes the next word as its value, unless only one word is left.
		{"--all list", "cmd:bd", ""},
		{"--all bogus list", "cmd:bd/list", ""},
		{"--all -- list", "cmd:bd/list", ""},
		{"-- list", "cmd:bd", ""},
		{"frobnicate", "cmd:bd", ""},
		{"dep --max-depth x tree t", "cmd:bd/dep/tree", ""},
		{"dep --bogus tree", "cmd:bd/dep", ""},
		{"help list", "cmd:bd/help", ""},
		// An unknown word is data under a runnable command, unknown at the root or under a group.
		{"dep ?", "cmd:bd/dep", ""},
		{"list ?", "cmd:bd/list", ""},
		{"?", "", `its command depends on "$id"`},
		{"config ?", "", `its command depends on "$id"`},
	}
	tree := testTree()
	for _, test := range cases {
		command, problem := tree.find(knownWords(test.arguments))
		if command != test.command || problem != test.problem {
			t.Errorf("find(%q) = %q, %q; want %q, %q", test.arguments, command, problem, test.command, test.problem)
		}
	}
}

// suitePrelude defines the test helpers on lines 1 to 23, so a test body
// starts on line 24.
const suitePrelude = `compare_case() {
	local name="$1" comparison="$2"
	shift 2
	run "$@"
}
compare_pair() {
	local group="$1" name="$2"
	shift 2
	run "$@"
}
compare_env() {
	local name="$1" comparison="$2" environment="$3"
	shift 3
	compare_case "$name" "$comparison" "$@"
}
compare_alias() {
	compare_case "$@"
}
expect_refusal() {
	local name="$1" message="$2"
	shift 2
	run "$@"
}
`

func testHelpers() map[string]helperSpec {
	return map[string]helperSpec{
		"compare_case":   {Family: "database", Names: 1, Argv: 2},
		"compare_pair":   {Family: "store-failure", Names: 2, Argv: 2},
		"compare_env":    {Family: "database", Names: 1, Argv: 3},
		"compare_alias":  {Family: "database", Names: 1, Argv: 2},
		"expect_refusal": {Family: "candidate-only", Refusal: true, Names: 1, Argv: 2},
	}
}

func readTestSuite(t *testing.T, body string, bindings ...loopBinding) *suiteReading {
	t.Helper()
	reading, err := readSuite(suitePrelude+body, testHelpers(), bindings, testTree())
	if err != nil {
		t.Fatal(err)
	}
	return reading
}

func caseSummary(reading *suiteReading) []string {
	var out []string
	for _, run := range reading.cases {
		if run.Problem != "" {
			out = append(out, fmt.Sprintf("%d: %s", run.Line, run.Problem))
			continue
		}
		out = append(out, run.ID+" "+run.Command)
	}
	return out
}

func TestReadSuiteExpandsLoopsArraysAndTrims(t *testing.T) {
	reading := readTestSuite(t, `compare_case plain exact list --json
compare_alias aliased exact -C . list
compare_env with-env exact NAME=value dep tree "$id"
for command in list help; do
	compare_case "loop-$command" exact "$command"
done
for scenario in one two; do
	compare_pair "$scenario" count list
done
index=0
for remote in 'a b' c; do
	index=$((index + 1))
	compare_case "counted-$index" exact config get "$remote"
done
entries=(
	"tree:dep tree $id"
	"get:config get key"
)
for entry in "${entries[@]}"; do
	name="${entry%%:*}"
	read -r -a arguments <<<"${entry#*:}"
	compare_case "entry-$name" exact --json "${arguments[@]}"
done
expect_refusal refused "no" config get
`)
	want := []string{
		"database/plain cmd:bd/list",
		"database/aliased cmd:bd/list",
		"database/with-env cmd:bd/dep/tree",
		"database/loop-list cmd:bd/list",
		"database/loop-help cmd:bd/help",
		"store-failure/one/count cmd:bd/list",
		"store-failure/two/count cmd:bd/list",
		"database/counted-1 cmd:bd/config/get",
		"database/counted-2 cmd:bd/config/get",
		"database/entry-tree cmd:bd/dep/tree",
		"database/entry-get cmd:bd/config/get",
		"candidate-only/refused cmd:bd/config/get",
	}
	if got := caseSummary(reading); !reflect.DeepEqual(got, want) {
		t.Fatalf("cases:\n got %q\nwant %q", got, want)
	}
	if !reading.cases[len(reading.cases)-1].Refusal {
		t.Fatal("the refusal helper's case is not a refusal")
	}
	wantCounts := map[string]int{"database": 9, "store-failure": 2, "candidate-only": 1}
	if !reflect.DeepEqual(reading.counts, wantCounts) || len(reading.problems) != 0 {
		t.Fatalf("counts = %v, problems = %q", reading.counts, reading.problems)
	}
}

const conditionalLoop = `for sql in "$ahead" "$behind"; do
	mode=ahead
	[[ "$sql" == "$behind" ]] && mode=behind
	compare_case "schema-$mode" exact list
done
`

func TestReadSuiteNeverGuessesAConditionalValue(t *testing.T) {
	reading := readTestSuite(t, conditionalLoop)
	want := []string{
		`27: its scenario name depends on "schema-$mode"`,
		`27: its scenario name depends on "schema-$mode"`,
	}
	if got := caseSummary(reading); !reflect.DeepEqual(got, want) {
		t.Fatalf("cases:\n got %q\nwant %q", got, want)
	}
}

func TestReadSuiteAppliesALoopBinding(t *testing.T) {
	binding := loopBinding{Loop: `for sql in "$ahead" "$behind"`, Values: map[string][]string{"mode": {"ahead", "behind"}}}
	reading := readTestSuite(t, conditionalLoop, binding)
	want := []string{"database/schema-ahead cmd:bd/list", "database/schema-behind cmd:bd/list"}
	if got := caseSummary(reading); !reflect.DeepEqual(got, want) || len(reading.problems) != 0 {
		t.Fatalf("cases = %q, problems = %q", got, reading.problems)
	}
}

func TestReadSuiteRejectsABadLoopBinding(t *testing.T) {
	cases := map[string]struct {
		binding loopBinding
		problem string
	}{
		"value not assigned": {
			loopBinding{Loop: `for sql in "$ahead" "$behind"`, Values: map[string][]string{"mode": {"ahead", "sideways"}}},
			"the loop at line 24 never assigns mode=sideways",
		},
		"value count": {
			loopBinding{Loop: `for sql in "$ahead" "$behind"`, Values: map[string][]string{"mode": {"ahead"}}},
			"mode has 1 values, but the loop at line 24 runs 2 times",
		},
		"stale header": {
			loopBinding{Loop: `for sql in "$other"`, Values: map[string][]string{"mode": {"ahead"}}},
			`stale loop binding: no top-level for loop of the suite has the header "for sql in \"$other\""`,
		},
	}
	for name, test := range cases {
		reading := readTestSuite(t, conditionalLoop, test.binding)
		if !strings.Contains(strings.Join(reading.problems, "\n"), test.problem) {
			t.Errorf("%s: problems = %q, want %q", name, reading.problems, test.problem)
		}
	}
}

func TestReadSuiteFindsUndeclaredHelpersAndWrongArgumentCounts(t *testing.T) {
	helpers := testHelpers()
	helpers["compare_env"] = helperSpec{Family: "database", Names: 1, Argv: 2}
	reading, err := readSuite(suitePrelude+"battery() {\n\tcompare_case \"$1\" exact list\n}\nbattery one\n", helpers, nil, testTree())
	if err != nil {
		t.Fatal(err)
	}
	want := []string{
		"undeclared suite helper: function battery runs helper compare_case, but the suite evidence does not declare it",
		"helper compare_env declares 2 arguments before the bd arguments, but its body shifts 3",
	}
	if !reflect.DeepEqual(reading.problems, want) {
		t.Fatalf("problems:\n got %q\nwant %q", reading.problems, want)
	}
}

func TestReadSuiteForgetsWhatAFunctionMayChange(t *testing.T) {
	reading := readTestSuite(t, `choose() { choice=help; }
choice=list
choose
compare_case changed exact "$choice"
`)
	if got := caseSummary(reading); len(got) != 1 || !strings.Contains(got[0], `its command depends on "$choice"`) {
		t.Fatalf("cases = %q", got)
	}
}

func TestReadSuiteCannotCountRunsInAWhileLoop(t *testing.T) {
	reading := readTestSuite(t, "while read -r name; do\n\tcompare_case fixed exact list\ndone <cases\n")
	if got := caseSummary(reading); len(got) != 1 || !strings.Contains(got[0], "while or until loop at line 24") {
		t.Fatalf("cases = %q", got)
	}
}

func TestTrimNeedsTheKnownTextToDecide(t *testing.T) {
	unknown := "\x000\x00"
	cases := []struct {
		text, operator, pattern, want string
		ok                            bool
	}{
		{"name:dep list", "%%", ":*", "name", true},
		{"name:dep list", "#", "*:", "dep list", true},
		{"a.b.c", "%", ".*", "a.b", true},
		{"a.b.c", "##", "*.", "c", true},
		{"name:dep " + unknown, "%%", ":*", "name", true},
		{"name:dep " + unknown, "#", "*:", "dep " + unknown, true},
		// The unknown part might hold the delimiter, so the known text cannot decide.
		{unknown + ":x", "%%", ":*", "", false},
		{"x:" + unknown, "%", ":*", "", false},
		{"x" + unknown, "%%", "x?", "", false},
	}
	for _, test := range cases {
		got, ok := trim(test.text, test.operator, test.pattern)
		if got != test.want || ok != test.ok {
			t.Errorf("trim(%q, %s, %q) = %q, %t; want %q, %t", test.text, test.operator, test.pattern, got, ok, test.want, test.ok)
		}
	}
}
