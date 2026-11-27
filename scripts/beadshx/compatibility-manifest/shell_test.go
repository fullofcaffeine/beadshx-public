package main

import (
	"reflect"
	"strings"
	"testing"
)

func wordTexts(t *testing.T, source string) []string {
	t.Helper()
	tokens, err := lexShell(source)
	if err != nil {
		t.Fatalf("lexShell(%q): %v", source, err)
	}
	var out []string
	for _, token := range tokens {
		switch token.kind {
		case tokenWord:
			var parts []string
			for _, part := range token.word.parts {
				switch part.kind {
				case partLiteral:
					parts = append(parts, part.text)
				case partParam:
					parts = append(parts, "${"+part.text+"}")
				case partArith:
					parts = append(parts, "$(("+part.text+"))")
				default:
					parts = append(parts, "<opaque>")
				}
			}
			out = append(out, strings.Join(parts, ""))
		case tokenRedirect:
			out = append(out, "redirect "+token.text)
		default:
			out = append(out, "op "+strings.ReplaceAll(token.text, "\n", `\n`))
		}
	}
	return out
}

func TestLexShellQuotingAndExpansions(t *testing.T) {
	source := `helper 'single $x' "double $name ${v%%:*}" $'a\tb\x41' "$(cmd "x)")" $((n + 1)) plain\ word`
	want := []string{"helper", "single $x", "double ${name} ${v%%:*}", "a\tbA", "<opaque>", "$((n + 1))", "plain word"}
	if got := wordTexts(t, source); !reflect.DeepEqual(got, want) {
		t.Fatalf("words:\n got %q\nwant %q", got, want)
	}
}

func TestLexShellJoinsContinuationsAndSkipsComments(t *testing.T) {
	source := "helper one \\\n\ttwo # a comment with 'a quote\nnext\n"
	want := []string{"helper", "one", "two", `op \n`, "next", `op \n`}
	if got := wordTexts(t, source); !reflect.DeepEqual(got, want) {
		t.Fatalf("words:\n got %q\nwant %q", got, want)
	}
}

func TestLexShellRedirectionsKeepTheirTargetsOutOfTheWords(t *testing.T) {
	source := "helper a >/dev/null 2>&1; read -r -a items <<<\"$text\"\n"
	want := []string{"helper", "a", "redirect >", "redirect >&", "op ;", "read", "-r", "-a", "items", "redirect <<<", `op \n`}
	if got := wordTexts(t, source); !reflect.DeepEqual(got, want) {
		t.Fatalf("words:\n got %q\nwant %q", got, want)
	}
}

func TestLexShellSkipsHereDocumentBodies(t *testing.T) {
	source := "cat <<'EOF'\nhelper inside the body\nEOF\nvalue=$(\n\tcat <<'EOF'\nit's (not) code\nEOF\n)\nhelper after\n"
	got := wordTexts(t, source)
	for _, word := range got {
		if strings.Contains(word, "inside") || strings.Contains(word, "not") {
			t.Fatalf("here-document body leaked into the words: %q", got)
		}
	}
	if got[len(got)-3] != "helper" || got[len(got)-2] != "after" {
		t.Fatalf("lost the command after the here-documents: %q", got)
	}
}

func TestLexShellReadsArrayAssignments(t *testing.T) {
	tokens, err := lexShell("items=(\n\t\"a:b c\" # comment\n\tplain\n)\n")
	if err != nil {
		t.Fatal(err)
	}
	name, value, ok := tokens[0].word.assignment()
	if !ok || name != "items" || len(value.array) != 2 {
		t.Fatalf("assignment = %q %+v %t", name, value, ok)
	}
	if first, _ := value.array[0].literal(); first != "a:b c" {
		t.Fatalf("first item = %q", first)
	}
}

func TestLexShellCountsLines(t *testing.T) {
	source := "first\nvalue=\"$(printf '%s' \\\n\tcontinued)\"\nmulti 'line\nstring'\ntarget\n"
	tokens, err := lexShell(source)
	if err != nil {
		t.Fatal(err)
	}
	for _, token := range tokens {
		if token.kind == tokenWord && token.word.raw == "target" && token.line != 6 {
			t.Fatalf("target is on line %d, want 6", token.line)
		}
	}
}

func TestLexShellReportsUnterminatedQuotes(t *testing.T) {
	_, err := lexShell("helper 'open\n")
	if err == nil || !strings.Contains(err.Error(), "line 1: unterminated single quote") {
		t.Fatalf("err = %v", err)
	}
}

func TestParseShellStructure(t *testing.T) {
	source := `setup() { prepare "$1"; }
helper_body() {
	local name="$1"
	shift
	run "$@"
}
for item in a 'b c' \
	d; do
	helper "$item"
done
if [[ -n "$x" && ( "$y" == z ) ]]; then
	helper one
elif other; then
	helper two
else
	helper three
fi
case "$mode" in
json | text) helper four ;;
*) ;;
esac
while read -r line; do helper five; done < <(list)
( helper six ) | cat
`
	root, err := parseShell(source)
	if err != nil {
		t.Fatal(err)
	}
	functions := map[string]*functionNode{}
	collectFunctions(root, functions)
	if len(functions) != 2 || functions["setup"] == nil || functions["helper_body"] == nil {
		t.Fatalf("functions = %v", functions)
	}
	var loop *forNode
	var helpers []string
	visitNodes(root, func(node shellNode) bool {
		switch typed := node.(type) {
		case *forNode:
			loop = typed
		case *simpleCommand:
			if name, index := commandName(typed); name == "helper" {
				text, _ := typed.words[index+1].literal()
				helpers = append(helpers, text)
			}
		}
		return true
	})
	if loop == nil || loop.variable != "item" || len(loop.words) != 3 || loop.header != "for item in a 'b c' d" {
		t.Fatalf("loop = %+v", loop)
	}
	want := []string{"", "one", "two", "three", "four", "five", "six"}
	if !reflect.DeepEqual(helpers, want) {
		t.Fatalf("helper calls = %q, want %q", helpers, want)
	}
}

func TestParseShellReportsUnclosedLoops(t *testing.T) {
	_, err := parseShell("for item in a b; do\n\thelper \"$item\"\n")
	if err == nil || !strings.Contains(err.Error(), `expected "done"`) {
		t.Fatalf("err = %v", err)
	}
}
