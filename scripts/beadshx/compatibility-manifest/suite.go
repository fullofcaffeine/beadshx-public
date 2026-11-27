package main

import (
	"fmt"
	"sort"
	"strconv"
	"strings"
)

// This file lists the scenarios that a differential suite runs and the
// command that each one runs. It walks the top level of the suite in source
// order, as Bash would, and expands what it can prove from the source:
// quoting, line continuations, for loops over literal words or literal
// arrays, plain assignments, ${v#pattern}-style trims, $((v + n)), and
// read -a from a here-string. A variable that the walk cannot prove is
// unknown; a scenario whose name or command depends on one is unattributed,
// and the gate fails. The manifest can pin such a variable per loop
// iteration only with a value that the loop body assigns literally.

// helperSpec says how one suite helper names its scenario and where the bd
// arguments start.
type helperSpec struct {
	Family  string
	Refusal bool
	Names   int    // leading arguments that form the scenario name
	Argv    int    // arguments before the bd arguments; -1 for no arguments
	Command string // the command of a helper that takes no arguments
}

// loopBinding pins variables of the loops with this header, one value per
// iteration.
type loopBinding struct {
	Loop   string
	Values map[string][]string
}

// suiteCase is one scenario run.
type suiteCase struct {
	ID      string
	Family  string
	Refusal bool
	Command string
	Line    int
	Site    string
	Problem string
}

// suiteReading is what the walk found.
type suiteReading struct {
	cases    []suiteCase
	problems []string
	counts   map[string]int
	defined  map[string]bool
}

// expandedWord is one word after expansion. Text that the walk cannot prove
// is a marker: NUL, an index into the walker's unknown list, NUL. A word
// with a marker is unknown; spread means it may be any number of words.
type expandedWord struct {
	text   string
	spread bool
	raw    string
}

func (w expandedWord) known() bool {
	return !w.spread && !strings.ContainsRune(w.text, 0)
}

// shellValue is a scalar (one word) or an array.
type shellValue struct {
	words  []expandedWord
	array  bool
	pinned bool
}

// environment holds the variables that the walk knows; a missing name is
// unknown.
type environment map[string]shellValue

type suiteWalker struct {
	helpers   map[string]helperSpec
	bindings  map[string]loopBinding
	used      map[string]bool
	functions map[string]*functionNode
	assigns   map[string]map[string]bool
	tree      *commandTree
	reading   *suiteReading
	unknowns  []string
}

// readSuite parses a suite and lists its scenario runs.
func readSuite(source string, helpers map[string]helperSpec, bindings []loopBinding, tree *commandTree) (*suiteReading, error) {
	root, err := parseShell(source)
	if err != nil {
		return nil, err
	}
	walker := &suiteWalker{
		helpers:   helpers,
		bindings:  map[string]loopBinding{},
		used:      map[string]bool{},
		functions: map[string]*functionNode{},
		tree:      tree,
		reading:   &suiteReading{counts: map[string]int{}, defined: map[string]bool{}},
	}
	for _, binding := range bindings {
		walker.bindings[binding.Loop] = binding
	}
	collectFunctions(root, walker.functions)
	for name := range walker.functions {
		walker.reading.defined[name] = true
	}
	walker.checkFunctions()
	walker.checkHelperArguments()
	walker.assigns = functionAssignments(walker.functions)
	walker.walk(root, environment{}, false, "")
	for _, binding := range bindings {
		if !walker.used[binding.Loop] {
			walker.reading.problems = append(walker.reading.problems,
				fmt.Sprintf("stale loop binding: no top-level for loop of the suite has the header %q", binding.Loop))
		}
	}
	return walker.reading, nil
}

func collectFunctions(node shellNode, functions map[string]*functionNode) {
	visitNodes(node, func(child shellNode) bool {
		if function, ok := child.(*functionNode); ok {
			functions[function.name] = function
		}
		return true
	})
}

// visitNodes calls visit for each node, depth first, while visit returns true.
func visitNodes(node shellNode, visit func(shellNode) bool) {
	if node == nil || !visit(node) {
		return
	}
	switch typed := node.(type) {
	case *listNode:
		for _, item := range typed.items {
			visitNodes(item, visit)
		}
	case *andOrNode:
		visitNodes(typed.first, visit)
		for _, item := range typed.rest {
			visitNodes(item, visit)
		}
	case *pipelineNode:
		for _, item := range typed.commands {
			visitNodes(item, visit)
		}
	case *forNode:
		visitNodes(typed.body, visit)
	case *whileNode:
		visitNodes(typed.condition, visit)
		visitNodes(typed.body, visit)
	case *ifNode:
		for index := range typed.conditions {
			visitNodes(typed.conditions[index], visit)
			visitNodes(typed.bodies[index], visit)
		}
		if typed.elseBody != nil {
			visitNodes(typed.elseBody, visit)
		}
	case *caseNode:
		for _, arm := range typed.arms {
			visitNodes(arm, visit)
		}
	case *groupNode:
		visitNodes(typed.body, visit)
	case *functionNode:
		visitNodes(typed.body, visit)
	}
}

func commandName(command *simpleCommand) (string, int) {
	for index, word := range command.words {
		if _, _, ok := word.assignment(); ok {
			continue
		}
		name, ok := word.literal()
		if !ok {
			return "", index
		}
		return name, index
	}
	return "", len(command.words)
}

// checkFunctions requires that a suite function that runs a helper is a
// helper itself; otherwise its calls would run scenarios the walk misses.
func (w *suiteWalker) checkFunctions() {
	for _, name := range sortedKeys(w.functions) {
		if _, ok := w.helpers[name]; ok {
			continue
		}
		calls := map[string]bool{}
		visitNodes(w.functions[name].body, func(node shellNode) bool {
			if command, ok := node.(*simpleCommand); ok {
				if called, _ := commandName(command); called != "" {
					if _, helper := w.helpers[called]; helper {
						calls[called] = true
					}
				}
			}
			return true
		})
		for _, helper := range sortedKeys(calls) {
			w.reading.problems = append(w.reading.problems,
				fmt.Sprintf("undeclared suite helper: function %s runs helper %s, but the suite evidence does not declare it", name, helper))
		}
	}
}

// checkHelperArguments confirms the declared argument count of each helper
// against its body: its first shift, or the helper that it passes "$@" to.
func (w *suiteWalker) checkHelperArguments() {
	for _, name := range sortedKeys(w.helpers) {
		spec := w.helpers[name]
		if _, ok := w.functions[name]; !ok || spec.Argv < 0 {
			continue
		}
		shifted, ok := w.helperShift(name, map[string]bool{})
		switch {
		case !ok:
			w.reading.problems = append(w.reading.problems, fmt.Sprintf(
				"helper %s declares %d arguments before the bd arguments, but its body has no literal shift and passes \"$@\" to no helper", name, spec.Argv))
		case shifted != spec.Argv:
			w.reading.problems = append(w.reading.problems, fmt.Sprintf(
				"helper %s declares %d arguments before the bd arguments, but its body shifts %d", name, spec.Argv, shifted))
		}
	}
}

func (w *suiteWalker) helperShift(name string, seen map[string]bool) (int, bool) {
	if seen[name] {
		return 0, false
	}
	seen[name] = true
	function := w.functions[name]
	result, found, stop := 0, false, false
	visitNodes(function.body, func(node shellNode) bool {
		if stop {
			return false
		}
		if nested, ok := node.(*functionNode); ok && nested != function {
			return false
		}
		command, ok := node.(*simpleCommand)
		if !ok {
			return true
		}
		called, index := commandName(command)
		_, helper := w.helpers[called]
		switch {
		case called == "shift":
			stop, result, found = true, 1, true
			if len(command.words) > index+1 {
				text, literal := command.words[index+1].literal()
				count, err := strconv.Atoi(text)
				result, found = count, literal && err == nil
			}
		case helper && len(command.words) == index+2 && command.words[index+1].raw == `"$@"`:
			stop = true
			result, found = w.helperShift(called, seen)
		}
		return !stop
	})
	return result, found
}

// functionAssignments lists, for each function, the global variables that it
// or a function it calls assigns.
func functionAssignments(functions map[string]*functionNode) map[string]map[string]bool {
	direct := map[string]map[string]bool{}
	calls := map[string]map[string]bool{}
	for name, function := range functions {
		direct[name] = map[string]bool{}
		calls[name] = map[string]bool{}
		local := map[string]bool{}
		visitNodes(function.body, func(node shellNode) bool {
			command, ok := node.(*simpleCommand)
			if !ok {
				return true
			}
			called, index := commandName(command)
			for _, word := range command.words[:index] {
				if variable, _, ok := word.assignment(); ok && index == len(command.words) {
					direct[name][variable] = true
				}
			}
			switch called {
			case "local", "declare", "typeset":
				for _, word := range command.words[index+1:] {
					if variable, _, ok := word.assignment(); ok {
						local[variable] = true
					} else if text, ok := word.literal(); ok && isName(text) {
						local[text] = true
					}
				}
			case "read", "mapfile", "readarray", "export", "readonly", "unset", "printf":
				for _, variable := range namedVariables(command.words[index+1:]) {
					direct[name][variable] = true
				}
			default:
				if _, ok := functions[called]; ok {
					calls[name][called] = true
				}
			}
			return true
		})
		for variable := range local {
			delete(direct[name], variable)
		}
	}
	result := map[string]map[string]bool{}
	for name := range functions {
		seen := map[string]bool{}
		names := map[string]bool{}
		var visit func(string)
		visit = func(function string) {
			if seen[function] {
				return
			}
			seen[function] = true
			for variable := range direct[function] {
				names[variable] = true
			}
			for callee := range calls[function] {
				visit(callee)
			}
		}
		visit(name)
		result[name] = names
	}
	return result
}

// namedVariables lists the plain NAME and NAME=value words of a builtin call.
func namedVariables(words []shellWord) []string {
	var names []string
	for _, word := range words {
		if variable, _, ok := word.assignment(); ok {
			names = append(names, variable)
		} else if text, ok := word.literal(); ok && isName(text) {
			names = append(names, text)
		}
	}
	return names
}

func (env environment) copy() environment {
	out := make(environment, len(env))
	for key, value := range env {
		out[key] = value
	}
	return out
}

func (env environment) assign(name string, value shellValue, conditional bool) {
	if current, ok := env[name]; ok && current.pinned {
		return
	}
	if conditional {
		delete(env, name)
		return
	}
	env[name] = value
}

func (env environment) forget(name string) {
	if current, ok := env[name]; ok && current.pinned {
		return
	}
	delete(env, name)
}

// walk evaluates a node. conditional is true where the node may not run, so
// its assignments make a variable unknown. uncounted names why the runs of a
// scenario here cannot be counted.
func (w *suiteWalker) walk(node shellNode, env environment, conditional bool, uncounted string) {
	switch typed := node.(type) {
	case *listNode:
		for _, item := range typed.items {
			w.walk(item, env, conditional, uncounted)
		}
	case *andOrNode:
		w.walk(typed.first, env, conditional, uncounted)
		for _, item := range typed.rest {
			w.walk(item, env, true, uncounted)
		}
	case *pipelineNode:
		for _, item := range typed.commands {
			w.walk(item, env.copy(), conditional, uncounted)
		}
	case *groupNode:
		if typed.subshell {
			w.walk(typed.body, env.copy(), conditional, uncounted)
		} else {
			w.walk(typed.body, env, conditional, uncounted)
		}
	case *functionNode:
		// A definition runs nothing; checkFunctions covers its body.
	case *ifNode:
		w.walk(typed.conditions[0], env, conditional, uncounted)
		for index, body := range typed.bodies {
			if index > 0 {
				w.walk(typed.conditions[index], env, true, uncounted)
			}
			w.walk(body, env, true, uncounted)
		}
		if typed.elseBody != nil {
			w.walk(typed.elseBody, env, true, uncounted)
		}
	case *caseNode:
		for _, arm := range typed.arms {
			w.walk(arm, env, true, uncounted)
		}
	case *whileNode:
		reason := fmt.Sprintf("it runs in the while or until loop at line %d, whose runs the gate cannot count", typed.line)
		w.walk(typed.condition, env, true, reason)
		w.walk(typed.body, env, true, reason)
	case *forNode:
		w.walkFor(typed, env, conditional, uncounted)
	case *simpleCommand:
		w.simple(typed, env, conditional, uncounted)
	}
}

func (w *suiteWalker) walkFor(loop *forNode, env environment, conditional bool, uncounted string) {
	var items []expandedWord
	countKnown := true
	for _, word := range loop.words {
		expanded := w.expand(word, env)
		for _, item := range expanded {
			if item.spread {
				countKnown = false
			}
		}
		items = append(items, expanded...)
	}
	binding, bound := w.bindings[loop.header]
	if bound {
		w.used[loop.header] = true
		w.checkBinding(loop, binding, len(items), countKnown)
	}
	assigned := assignedInBody(loop.body)
	if !countKnown {
		reason := fmt.Sprintf("the for loop at line %d has an unknown number of words", loop.line)
		env.forget(loop.variable)
		for name := range assigned {
			env.forget(name)
		}
		w.walk(loop.body, env, true, reason)
		return
	}
	for index, item := range items {
		env.assign(loop.variable, shellValue{words: []expandedWord{item}}, false)
		if bound {
			for _, name := range sortedKeys(binding.Values) {
				if values := binding.Values[name]; index < len(values) {
					env[name] = shellValue{words: []expandedWord{{text: values[index], raw: values[index]}}, pinned: true}
				}
			}
		}
		w.walk(loop.body, env, conditional, uncounted)
		if bound {
			for name := range binding.Values {
				delete(env, name)
			}
		}
	}
	env.forget(loop.variable)
	for name := range assigned {
		env.forget(name)
	}
}

// checkBinding requires one value per iteration, each assigned literally in
// the loop body.
func (w *suiteWalker) checkBinding(loop *forNode, binding loopBinding, iterations int, countKnown bool) {
	if !countKnown {
		w.reading.problems = append(w.reading.problems,
			fmt.Sprintf("loop binding %q: the loop at line %d has an unknown number of words", binding.Loop, loop.line))
		return
	}
	literal := literalAssignments(loop.body)
	for _, name := range sortedKeys(binding.Values) {
		values := binding.Values[name]
		if len(values) != iterations {
			w.reading.problems = append(w.reading.problems,
				fmt.Sprintf("loop binding %q: %s has %d values, but the loop at line %d runs %d times", binding.Loop, name, len(values), loop.line, iterations))
		}
		for _, value := range values {
			if !literal[name][value] {
				w.reading.problems = append(w.reading.problems,
					fmt.Sprintf("loop binding %q: the loop at line %d never assigns %s=%s", binding.Loop, loop.line, name, value))
			}
		}
	}
}

// literalAssignments lists the literal values assigned to each variable in a
// loop body, outside nested loops and functions.
func literalAssignments(body shellNode) map[string]map[string]bool {
	values := map[string]map[string]bool{}
	visitNodes(body, func(node shellNode) bool {
		switch typed := node.(type) {
		case *forNode, *whileNode, *functionNode:
			return false
		case *simpleCommand:
			if _, index := commandName(typed); index == len(typed.words) {
				for _, word := range typed.words {
					if name, value, ok := word.assignment(); ok {
						if text, ok := value.literal(); ok {
							if values[name] == nil {
								values[name] = map[string]bool{}
							}
							values[name][text] = true
						}
					}
				}
			}
		}
		return true
	})
	return values
}

// assignedInBody lists the variables that a loop body may assign.
func assignedInBody(body shellNode) map[string]bool {
	names := map[string]bool{}
	visitNodes(body, func(node shellNode) bool {
		command, ok := node.(*simpleCommand)
		if !ok {
			return true
		}
		called, index := commandName(command)
		for _, word := range command.words[:index] {
			if name, _, ok := word.assignment(); ok {
				names[name] = true
			}
		}
		switch called {
		case "read", "mapfile", "readarray", "local", "declare", "typeset", "export", "readonly", "unset":
			for _, name := range namedVariables(command.words[index+1:]) {
				names[name] = true
			}
		}
		return true
	})
	return names
}

func (w *suiteWalker) simple(command *simpleCommand, env environment, conditional bool, uncounted string) {
	name, index := commandName(command)
	if index == len(command.words) {
		for _, word := range command.words {
			variable, value, _ := word.assignment()
			env.assign(variable, w.assignedValue(value, env), conditional)
		}
		return
	}
	arguments := command.words[index+1:]
	switch name {
	case "read":
		w.read(command, arguments, env, conditional)
		return
	case "local", "declare", "typeset", "export", "readonly", "unset", "mapfile", "readarray":
		for _, variable := range namedVariables(arguments) {
			env.forget(variable)
		}
		return
	}
	if spec, ok := w.helpers[name]; ok {
		w.site(command, name, spec, env, uncounted)
		return
	}
	if _, ok := w.functions[name]; ok {
		for variable := range w.assigns[name] {
			env.forget(variable)
		}
	}
}

func (w *suiteWalker) assignedValue(value shellWord, env environment) shellValue {
	if value.array != nil {
		out := shellValue{array: true, words: []expandedWord{}}
		for _, item := range value.array {
			out.words = append(out.words, w.expand(item, env)...)
		}
		return out
	}
	return shellValue{words: []expandedWord{w.expandJoined(value, env)}}
}

// read handles read -r -a NAME <<<WORD, the one form that the suite uses to
// fill a variable from data.
func (w *suiteWalker) read(command *simpleCommand, arguments []shellWord, env environment, conditional bool) {
	var options, names []string
	for _, word := range arguments {
		text, ok := word.literal()
		if !ok {
			for _, variable := range namedVariables(arguments) {
				env.forget(variable)
			}
			return
		}
		if strings.HasPrefix(text, "-") {
			options = append(options, text)
		} else {
			names = append(names, text)
		}
	}
	var input *shellWord
	for _, redirect := range command.redirects {
		if redirect.text == "<<<" {
			target := redirect.word
			input = &target
		}
	}
	array := len(options) == 2 && options[0] == "-r" && options[1] == "-a" && len(names) == 1
	if !array || input == nil {
		for _, variable := range names {
			env.forget(variable)
		}
		return
	}
	word := w.expandJoined(*input, env)
	if word.spread {
		env.forget(names[0])
		return
	}
	env.assign(names[0], shellValue{array: true, words: w.fields(word.text)}, conditional)
}

func (w *suiteWalker) site(command *simpleCommand, helper string, spec helperSpec, env environment, uncounted string) {
	_, index := commandName(command)
	result := suiteCase{Family: spec.Family, Refusal: spec.Refusal, Line: command.line, Site: command.text()}
	w.reading.counts[spec.Family]++
	defer func() {
		if result.Problem == "" && uncounted != "" {
			result.Problem = uncounted
		}
		w.reading.cases = append(w.reading.cases, result)
	}()
	if spec.Argv < 0 {
		result.ID = spec.Family + "/" + helper
		result.Command = spec.Command
		return
	}
	var words []expandedWord
	for _, word := range command.words[index+1:] {
		words = append(words, w.expand(word, env)...)
	}
	needed := max(spec.Names, spec.Argv)
	for position, word := range words {
		if position >= needed {
			break
		}
		if word.spread {
			result.Problem = fmt.Sprintf("its argument %s expands to an unknown number of words", word.raw)
			return
		}
	}
	if len(words) < needed {
		result.Problem = fmt.Sprintf("it passes %d arguments, but %s needs at least %d", len(words), helper, needed)
		return
	}
	names := make([]string, 0, spec.Names)
	for _, word := range words[:spec.Names] {
		if !word.known() {
			result.Problem = fmt.Sprintf("its scenario name depends on %s", word.raw)
			return
		}
		names = append(names, word.text)
	}
	result.ID = spec.Family + "/" + strings.Join(names, "/")
	result.Command, result.Problem = w.tree.find(words[spec.Argv:])
}

// unknown returns the marker of text that the walk cannot prove.
func (w *suiteWalker) unknown(raw string) string {
	w.unknowns = append(w.unknowns, raw)
	return "\x00" + strconv.Itoa(len(w.unknowns)-1) + "\x00"
}

// describe names the first unknown part of a text.
func (w *suiteWalker) describe(text string) string {
	start := strings.IndexByte(text, 0)
	if start < 0 {
		return text
	}
	end := strings.IndexByte(text[start+1:], 0)
	index, err := strconv.Atoi(text[start+1 : start+1+end])
	if err != nil || index >= len(w.unknowns) {
		return text
	}
	return w.unknowns[index]
}

// fields splits text at whitespace as an unquoted expansion does. A field
// with an unknown part may become any number of words.
func (w *suiteWalker) fields(text string) []expandedWord {
	var out []expandedWord
	for _, field := range strings.Fields(text) {
		word := expandedWord{text: field, raw: field}
		if strings.ContainsRune(field, 0) {
			word.spread = true
			word.raw = w.describe(field)
		}
		out = append(out, word)
	}
	return out
}

// expandJoined expands a word without field splitting, as in an assignment.
func (w *suiteWalker) expandJoined(word shellWord, env environment) expandedWord {
	var text strings.Builder
	for _, part := range word.parts {
		text.WriteString(w.expandPart(part, env))
	}
	return expandedWord{text: text.String(), raw: word.raw}
}

func (w *suiteWalker) expandPart(part wordPart, env environment) string {
	switch part.kind {
	case partLiteral:
		return part.text
	case partParam:
		return w.expandParameter(part.text, env)
	case partArith:
		if value, ok := expandArithmetic(part.text, env); ok {
			return value
		}
		return w.unknown("$((" + part.text + "))")
	default:
		return w.unknown(part.text)
	}
}

// expand returns the words that one source word becomes.
func (w *suiteWalker) expand(word shellWord, env environment) []expandedWord {
	if len(word.parts) == 1 && word.parts[0].kind == partParam {
		part := word.parts[0]
		name, isArray := strings.CutSuffix(part.text, "[@]")
		if isArray || part.text == "@" || part.text == "*" {
			value, known := env[name]
			if !isArray || !isName(name) || !known {
				return []expandedWord{{spread: true, raw: word.raw}}
			}
			if part.quoted {
				out := make([]expandedWord, 0, len(value.words))
				for _, item := range value.words {
					item.raw = word.raw
					out = append(out, item)
				}
				return out
			}
			var out []expandedWord
			for _, item := range value.words {
				if item.spread {
					out = append(out, item)
					continue
				}
				out = append(out, w.fields(item.text)...)
			}
			return out
		}
	}
	joined := w.expandJoined(word, env)
	for _, part := range word.parts {
		if part.kind == partLiteral || part.quoted {
			return []expandedWord{joined}
		}
	}
	// An unquoted expansion splits into fields, and an empty one is no word.
	return w.fields(joined.text)
}

// expandParameter expands NAME, NAME[n] and the four pattern trims.
func (w *suiteWalker) expandParameter(expression string, env environment) string {
	raw := "${" + expression + "}"
	name := expression
	operator, pattern := "", ""
	for index := 1; index < len(expression); index++ {
		if expression[index] == '#' || expression[index] == '%' {
			operator = expression[index : index+1]
			if index+1 < len(expression) && expression[index+1] == expression[index] {
				operator += operator
			}
			name, pattern = expression[:index], expression[index+len(operator):]
			break
		}
	}
	element := 0
	if open := strings.IndexByte(name, '['); open > 0 && strings.HasSuffix(name, "]") {
		index, err := strconv.Atoi(name[open+1 : len(name)-1])
		if err != nil || index < 0 {
			return w.unknown(raw)
		}
		name, element = name[:open], index
	}
	value, ok := env[name]
	if !isName(name) || !ok || element >= len(value.words) || value.words[element].spread {
		return w.unknown(raw)
	}
	text := value.words[element].text
	if operator == "" {
		return text
	}
	if result, ok := trim(text, operator, pattern); ok {
		return result
	}
	return w.unknown(raw)
}

// trim applies ${v#p}, ${v##p}, ${v%p} or ${v%%p}. On text with unknown
// parts it supports only a literal delimiter: *X for # and ##, X* for % and
// %%, and only when the known text decides the match.
func trim(text, operator, pattern string) (string, bool) {
	if strings.ContainsAny(pattern, "$`\\[\"'") {
		return "", false
	}
	if !strings.ContainsRune(text, 0) {
		switch operator {
		case "#":
			for end := 0; end <= len(text); end++ {
				if globMatch(pattern, text[:end]) {
					return text[end:], true
				}
			}
		case "##":
			for end := len(text); end >= 0; end-- {
				if globMatch(pattern, text[:end]) {
					return text[end:], true
				}
			}
		case "%":
			for start := len(text); start >= 0; start-- {
				if globMatch(pattern, text[start:]) {
					return text[:start], true
				}
			}
		case "%%":
			for start := 0; start <= len(text); start++ {
				if globMatch(pattern, text[start:]) {
					return text[:start], true
				}
			}
		}
		return text, true
	}
	firstUnknown := strings.IndexByte(text, 0)
	lastKnown := strings.LastIndexByte(text, 0) + 1
	var delimiter string
	switch operator {
	case "#", "##":
		delimiter = strings.TrimPrefix(pattern, "*")
		if len(delimiter) != len(pattern)-1 {
			return "", false
		}
	default:
		delimiter = strings.TrimSuffix(pattern, "*")
		if len(delimiter) != len(pattern)-1 {
			return "", false
		}
	}
	if delimiter == "" || strings.ContainsAny(delimiter, "*?") {
		return "", false
	}
	switch operator {
	case "#", "%%":
		index := strings.Index(text, delimiter)
		if index < 0 || index+len(delimiter) > firstUnknown {
			return "", false
		}
		if operator == "#" {
			return text[index+len(delimiter):], true
		}
		return text[:index], true
	default:
		index := strings.LastIndex(text, delimiter)
		if index < lastKnown {
			return "", false
		}
		if operator == "##" {
			return text[index+len(delimiter):], true
		}
		return text[:index], true
	}
}

// globMatch matches a pattern of literal characters, * and ?.
func globMatch(pattern, text string) bool {
	if pattern == "" {
		return text == ""
	}
	switch pattern[0] {
	case '*':
		for index := 0; index <= len(text); index++ {
			if globMatch(pattern[1:], text[index:]) {
				return true
			}
		}
		return false
	case '?':
		return text != "" && globMatch(pattern[1:], text[1:])
	default:
		return text != "" && text[0] == pattern[0] && globMatch(pattern[1:], text[1:])
	}
}

// expandArithmetic evaluates N, NAME, and NAME + N.
func expandArithmetic(expression string, env environment) (string, bool) {
	fields := strings.Fields(strings.ReplaceAll(expression, "+", " + "))
	if len(fields)%2 == 0 {
		return "", false
	}
	total := 0
	for index, field := range fields {
		if index%2 == 1 {
			if field != "+" {
				return "", false
			}
			continue
		}
		number, err := strconv.Atoi(field)
		if err != nil {
			value, ok := env[strings.TrimPrefix(field, "$")]
			if !ok || len(value.words) != 1 || !value.words[0].known() {
				return "", false
			}
			number, err = strconv.Atoi(value.words[0].text)
			if err != nil {
				return "", false
			}
		}
		total += number
	}
	return strconv.Itoa(total), true
}

// commandTree is the pinned command tree of one profile.
type commandTree struct {
	root *commandNode
}

type commandNode struct {
	id       string
	name     string
	aliases  []string
	runnable bool
	children []*commandNode
	long     map[string]bool // long flag name -> has a no-option default
	short    map[string]bool // shorthand -> has a no-option default
}

// find resolves bd arguments to a command as cobra's Command.Find does. An
// unknown word is data, never a flag. Where it would choose a subcommand of
// a runnable command other than the root, it is an argument of that command;
// at the root or under a command group, the command is unknown.
func (t *commandTree) find(arguments []expandedWord) (string, string) {
	if t == nil || t.root == nil {
		return "", "no command inventory for the suite profile"
	}
	node := t.root
	for {
		stripped := node.stripFlags(arguments)
		if len(stripped) == 0 {
			return node.id, ""
		}
		next := stripped[0]
		if !next.known() {
			if len(node.children) == 0 || (node.runnable && node != t.root) {
				return node.id, ""
			}
			return "", fmt.Sprintf("its command depends on %s", next.raw)
		}
		child := node.findNext(next.text)
		if child == nil {
			return node.id, ""
		}
		arguments = node.argsMinusFirstX(arguments, next.text)
		node = child
	}
}

func (n *commandNode) consumesValue(word string) bool {
	if strings.Contains(word, "=") {
		return false
	}
	if strings.HasPrefix(word, "--") {
		return !n.long[word[2:]]
	}
	return strings.HasPrefix(word, "-") && len(word) == 2 && !n.short[word[1:]]
}

func (n *commandNode) stripFlags(arguments []expandedWord) []expandedWord {
	var commands []expandedWord
	for len(arguments) > 0 {
		word := arguments[0]
		arguments = arguments[1:]
		switch {
		case !word.known():
			commands = append(commands, word)
		case word.text == "--":
			return commands
		case n.consumesValue(word.text):
			if len(arguments) <= 1 {
				return commands
			}
			arguments = arguments[1:]
		case word.text != "" && !strings.HasPrefix(word.text, "-"):
			commands = append(commands, word)
		}
	}
	return commands
}

func (n *commandNode) argsMinusFirstX(arguments []expandedWord, x string) []expandedWord {
	for position := 0; position < len(arguments); position++ {
		word := arguments[position]
		switch {
		case !word.known():
		case word.text == "--":
			return arguments
		case n.consumesValue(word.text):
			position++
		case !strings.HasPrefix(word.text, "-") && word.text == x:
			out := make([]expandedWord, 0, len(arguments)-1)
			out = append(out, arguments[:position]...)
			return append(out, arguments[position+1:]...)
		}
	}
	return arguments
}

func (n *commandNode) findNext(name string) *commandNode {
	for _, child := range n.children {
		if child.name == name {
			return child
		}
		for _, alias := range child.aliases {
			if alias == name {
				return child
			}
		}
	}
	return nil
}

// sortCases orders cases by ID and line.
func sortCases(cases []suiteCase) {
	sort.SliceStable(cases, func(i, j int) bool {
		if cases[i].ID != cases[j].ID {
			return cases[i].ID < cases[j].ID
		}
		return cases[i].Line < cases[j].Line
	})
}
