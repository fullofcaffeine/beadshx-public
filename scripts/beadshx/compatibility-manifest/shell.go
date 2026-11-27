package main

import (
	"fmt"
	"strconv"
	"strings"
)

// This file reads the subset of Bash that the differential suite uses, so
// the gate can list every scenario that the suite runs without running it.
// The lexer keeps the quoting of each word; the parser builds the command
// structure: lists, pipelines, for, while, until, if, case, groups,
// subshells and function definitions. Anything outside the subset is a parse
// error, never a silent guess.

type partKind int

const (
	partLiteral partKind = iota // text without expansion
	partParam                   // $name, $1, ${...}: the text is the expression
	partArith                   // $((...)): the text is the expression
	partOpaque                  // $(...), `...`, <(...): never expanded
)

// wordPart is one piece of a word.
type wordPart struct {
	kind   partKind
	text   string
	quoted bool
}

// shellWord is one word with its quoting. An array assignment keeps its
// items; its parts hold the "name=" prefix.
type shellWord struct {
	parts []wordPart
	raw   string
	line  int
	array []shellWord
}

// literal returns the word's text when it has no expansion.
func (w shellWord) literal() (string, bool) {
	if w.array != nil {
		return "", false
	}
	var out strings.Builder
	for _, part := range w.parts {
		if part.kind != partLiteral {
			return "", false
		}
		out.WriteString(part.text)
	}
	return out.String(), true
}

// unquotedLiteral reports a plain word such as a reserved word: literal and
// without any quoting.
func (w shellWord) unquotedLiteral() (string, bool) {
	for _, part := range w.parts {
		if part.quoted {
			return "", false
		}
	}
	return w.literal()
}

// assignment splits NAME=value. The name and the "=" must be unquoted
// literal text at the start of the word.
func (w shellWord) assignment() (name string, value shellWord, ok bool) {
	if len(w.parts) == 0 || w.parts[0].kind != partLiteral || w.parts[0].quoted {
		return "", shellWord{}, false
	}
	head := w.parts[0].text
	index := strings.IndexByte(head, '=')
	if index <= 0 || !isName(head[:index]) {
		return "", shellWord{}, false
	}
	value = shellWord{raw: w.raw[index+1:], line: w.line, array: w.array}
	if rest := head[index+1:]; rest != "" {
		value.parts = append(value.parts, wordPart{kind: partLiteral, text: rest})
	}
	value.parts = append(value.parts, w.parts[1:]...)
	return head[:index], value, true
}

func isName(text string) bool {
	if text == "" {
		return false
	}
	for index, char := range text {
		if char != '_' && (char < 'a' || char > 'z') && (char < 'A' || char > 'Z') && (index == 0 || char < '0' || char > '9') {
			return false
		}
	}
	return true
}

type tokenKind int

const (
	tokenWord     tokenKind = iota
	tokenOperator           // ; ;; & && || | ( ) and newline
	tokenRedirect           // a redirection with its target word
)

type shellToken struct {
	kind tokenKind
	text string // operator or redirection text
	word shellWord
	line int
}

type shellLexer struct {
	source   string
	position int
	line     int
	tokens   []shellToken
	heredocs []heredoc
	current  *shellWord
	start    int
}

type heredoc struct {
	delimiter string
	stripTabs bool
}

// lexShell splits a Bash source into tokens.
func lexShell(source string) ([]shellToken, error) {
	lexer := &shellLexer{source: source, line: 1}
	if err := lexer.run(); err != nil {
		return nil, err
	}
	return lexer.tokens, nil
}

func (l *shellLexer) errorf(format string, args ...any) error {
	return fmt.Errorf("line %d: %s", l.line, fmt.Sprintf(format, args...))
}

func (l *shellLexer) word() *shellWord {
	if l.current == nil {
		l.current = &shellWord{line: l.line}
		l.start = l.position
	}
	return l.current
}

func (l *shellLexer) addPart(part wordPart) {
	word := l.word()
	if part.kind == partLiteral && part.text == "" && len(word.parts) > 0 {
		// An empty quoted string only matters when it is the whole word.
		return
	}
	if part.kind == partLiteral && len(word.parts) > 0 {
		last := &word.parts[len(word.parts)-1]
		if last.kind == partLiteral && last.quoted == part.quoted {
			last.text += part.text
			return
		}
	}
	word.parts = append(word.parts, part)
}

func (l *shellLexer) flush() {
	if l.current == nil {
		return
	}
	l.current.raw = l.source[l.start:l.position]
	l.tokens = append(l.tokens, shellToken{kind: tokenWord, word: *l.current, line: l.current.line})
	l.current = nil
}

func (l *shellLexer) emitOperator(text string) {
	l.flush()
	l.tokens = append(l.tokens, shellToken{kind: tokenOperator, text: text, line: l.line})
}

func (l *shellLexer) peek(offset int) byte {
	if l.position+offset < len(l.source) {
		return l.source[l.position+offset]
	}
	return 0
}

func (l *shellLexer) run() error {
	for l.position < len(l.source) {
		char := l.source[l.position]
		switch {
		case char == ' ' || char == '\t' || char == '\r':
			l.flush()
			l.position++
		case char == '\n':
			l.emitOperator("\n")
			l.position++
			l.line++
			if err := l.skipHeredocs(); err != nil {
				return err
			}
		case char == '#' && l.current == nil:
			for l.position < len(l.source) && l.source[l.position] != '\n' {
				l.position++
			}
		case char == '\\':
			if l.peek(1) == '\n' {
				l.position += 2
				l.line++
				continue
			}
			l.word()
			l.addPart(wordPart{kind: partLiteral, text: string(l.peek(1))})
			l.position += 2
		case char == '\'':
			l.word()
			text, err := l.singleQuoted()
			if err != nil {
				return err
			}
			l.addPart(wordPart{kind: partLiteral, text: text, quoted: true})
		case char == '"':
			l.word()
			if err := l.doubleQuoted(); err != nil {
				return err
			}
		case char == '$':
			l.word()
			if err := l.dollar(false); err != nil {
				return err
			}
		case char == '`':
			l.word()
			text, err := l.backquoted()
			if err != nil {
				return err
			}
			l.addPart(wordPart{kind: partOpaque, text: text})
		case char == ';':
			switch {
			case l.peek(1) == ';' && l.peek(2) == '&':
				l.emitOperator(";;&")
				l.position += 3
			case l.peek(1) == ';' || l.peek(1) == '&':
				l.emitOperator(";" + string(l.peek(1)))
				l.position += 2
			default:
				l.emitOperator(";")
				l.position++
			}
		case char == '&':
			switch l.peek(1) {
			case '&':
				l.emitOperator("&&")
				l.position += 2
			case '>':
				if err := l.redirect(); err != nil {
					return err
				}
			default:
				l.emitOperator("&")
				l.position++
			}
		case char == '|':
			if l.peek(1) == '|' || l.peek(1) == '&' {
				l.emitOperator("|" + string(l.peek(1)))
				l.position += 2
			} else {
				l.emitOperator("|")
				l.position++
			}
		case char == '(':
			if l.current != nil && l.arrayAssignmentPending() {
				if err := l.arrayItems(); err != nil {
					return err
				}
				continue
			}
			l.emitOperator("(")
			l.position++
		case char == ')':
			l.emitOperator(")")
			l.position++
		case char == '<' || char == '>':
			if l.peek(1) == '(' {
				l.word()
				l.position++
				text, err := l.balanced('(', ')')
				if err != nil {
					return err
				}
				l.addPart(wordPart{kind: partOpaque, text: text})
				continue
			}
			if l.current != nil {
				if digits, ok := l.current.literal(); ok && digits != "" && strings.Trim(digits, "0123456789") == "" {
					// A file descriptor prefix such as 2> belongs to the redirection.
					l.current = nil
				}
			}
			if err := l.redirect(); err != nil {
				return err
			}
		default:
			l.word()
			l.addPart(wordPart{kind: partLiteral, text: string(char)})
			l.position++
		}
	}
	l.flush()
	if len(l.heredocs) > 0 {
		return l.errorf("unterminated here-document %s", l.heredocs[0].delimiter)
	}
	return nil
}

// arrayAssignmentPending reports a word that is NAME= so far.
func (l *shellLexer) arrayAssignmentPending() bool {
	text, ok := l.current.unquotedLiteral()
	return ok && strings.HasSuffix(text, "=") && isName(strings.TrimSuffix(text, "="))
}

// arrayItems reads the items of NAME=( ... ) into the current word.
func (l *shellLexer) arrayItems() error {
	assignment := l.current
	start := l.start
	l.current = nil
	l.position++
	firstToken := len(l.tokens)
	for {
		for l.position < len(l.source) {
			char := l.source[l.position]
			if char == '\n' {
				l.line++
			} else if char != ' ' && char != '\t' {
				break
			}
			l.position++
		}
		if l.position >= len(l.source) {
			return l.errorf("unterminated array assignment")
		}
		char := l.source[l.position]
		if char == ')' {
			l.position++
			break
		}
		if char == '#' {
			for l.position < len(l.source) && l.source[l.position] != '\n' {
				l.position++
			}
			continue
		}
		if char == '(' || char == ';' || char == '&' || char == '|' || char == '<' || char == '>' {
			return l.errorf("unsupported operator %q in an array assignment", string(char))
		}
		if err := l.oneWord(); err != nil {
			return err
		}
	}
	items := make([]shellWord, 0, len(l.tokens)-firstToken)
	for _, token := range l.tokens[firstToken:] {
		items = append(items, token.word)
	}
	l.tokens = l.tokens[:firstToken]
	assignment.array = items
	if assignment.array == nil {
		assignment.array = []shellWord{}
	}
	l.current = assignment
	l.start = start
	return nil
}

// oneWord reads one word that ends at whitespace or an operator character.
func (l *shellLexer) oneWord() error {
	for l.position < len(l.source) {
		char := l.source[l.position]
		switch {
		case strings.IndexByte(" \t\r\n;&|()", char) >= 0 || ((char == '<' || char == '>') && l.peek(1) != '('):
			l.flush()
			return nil
		case char == '\\':
			if l.peek(1) == '\n' {
				l.position += 2
				l.line++
				continue
			}
			l.word()
			l.addPart(wordPart{kind: partLiteral, text: string(l.peek(1))})
			l.position += 2
		case char == '\'':
			l.word()
			text, err := l.singleQuoted()
			if err != nil {
				return err
			}
			l.addPart(wordPart{kind: partLiteral, text: text, quoted: true})
		case char == '"':
			l.word()
			if err := l.doubleQuoted(); err != nil {
				return err
			}
		case char == '$':
			l.word()
			if err := l.dollar(false); err != nil {
				return err
			}
		case char == '`':
			l.word()
			text, err := l.backquoted()
			if err != nil {
				return err
			}
			l.addPart(wordPart{kind: partOpaque, text: text})
		case (char == '<' || char == '>') && l.peek(1) == '(':
			l.word()
			l.position++
			text, err := l.balanced('(', ')')
			if err != nil {
				return err
			}
			l.addPart(wordPart{kind: partOpaque, text: string(char) + text})
		default:
			l.word()
			l.addPart(wordPart{kind: partLiteral, text: string(char)})
			l.position++
		}
	}
	l.flush()
	return nil
}

func (l *shellLexer) singleQuoted() (string, error) {
	start := l.position + 1
	end := strings.IndexByte(l.source[start:], '\'')
	if end < 0 {
		return "", l.errorf("unterminated single quote")
	}
	text := l.source[start : start+end]
	l.line += strings.Count(text, "\n")
	l.position = start + end + 1
	return text, nil
}

func (l *shellLexer) doubleQuoted() error {
	l.position++
	for {
		if l.position >= len(l.source) {
			return l.errorf("unterminated double quote")
		}
		char := l.source[l.position]
		switch char {
		case '"':
			l.position++
			// An empty quoted string is still a word part.
			l.addPart(wordPart{kind: partLiteral, quoted: true})
			return nil
		case '\\':
			next := l.peek(1)
			switch next {
			case '\n':
				l.line++
				l.position += 2
			case '"', '\\', '$', '`':
				l.addPart(wordPart{kind: partLiteral, text: string(next), quoted: true})
				l.position += 2
			default:
				l.addPart(wordPart{kind: partLiteral, text: "\\", quoted: true})
				l.position++
			}
		case '$':
			if err := l.dollar(true); err != nil {
				return err
			}
		case '`':
			text, err := l.backquoted()
			if err != nil {
				return err
			}
			l.addPart(wordPart{kind: partOpaque, text: text, quoted: true})
		default:
			if char == '\n' {
				l.line++
			}
			l.addPart(wordPart{kind: partLiteral, text: string(char), quoted: true})
			l.position++
		}
	}
}

func (l *shellLexer) backquoted() (string, error) {
	start := l.position
	l.position++
	for l.position < len(l.source) {
		switch l.source[l.position] {
		case '\\':
			if l.peek(1) == '\n' {
				l.line++
			}
			l.position += 2
			continue
		case '`':
			l.position++
			return l.source[start:l.position], nil
		case '\n':
			l.line++
		}
		l.position++
	}
	return "", l.errorf("unterminated backquote")
}

// dollar reads one expansion that starts at $.
func (l *shellLexer) dollar(quoted bool) error {
	next := l.peek(1)
	switch {
	case next == '{':
		l.position++
		text, err := l.balanced('{', '}')
		if err != nil {
			return err
		}
		l.addPart(wordPart{kind: partParam, text: text[1 : len(text)-1], quoted: quoted})
	case next == '(' && l.peek(2) == '(':
		l.position++
		text, err := l.balanced('(', ')')
		if err != nil {
			return err
		}
		if !strings.HasPrefix(text, "((") || !strings.HasSuffix(text, "))") {
			l.addPart(wordPart{kind: partOpaque, text: "$" + text, quoted: quoted})
			return nil
		}
		l.addPart(wordPart{kind: partArith, text: strings.TrimSpace(text[2 : len(text)-2]), quoted: quoted})
	case next == '(':
		l.position++
		text, err := l.balanced('(', ')')
		if err != nil {
			return err
		}
		l.addPart(wordPart{kind: partOpaque, text: "$" + text, quoted: quoted})
	case next == '\'' && !quoted:
		l.position++
		text, err := l.ansiQuoted()
		if err != nil {
			return err
		}
		l.addPart(wordPart{kind: partLiteral, text: text, quoted: true})
	case next == '"' && !quoted:
		l.position++
		return l.doubleQuoted()
	case next == '_' || (next >= 'a' && next <= 'z') || (next >= 'A' && next <= 'Z'):
		start := l.position + 1
		end := start
		for end < len(l.source) && isName(l.source[start:end+1]) {
			end++
		}
		l.addPart(wordPart{kind: partParam, text: l.source[start:end], quoted: quoted})
		l.position = end
	case next != 0 && strings.IndexByte("0123456789@*#?$!-", next) >= 0:
		l.addPart(wordPart{kind: partParam, text: string(next), quoted: quoted})
		l.position += 2
	default:
		l.addPart(wordPart{kind: partLiteral, text: "$", quoted: quoted})
		l.position++
	}
	return nil
}

// ansiQuoted reads $'...' and decodes its escapes.
func (l *shellLexer) ansiQuoted() (string, error) {
	l.position++
	var out strings.Builder
	for l.position < len(l.source) {
		char := l.source[l.position]
		switch char {
		case '\'':
			l.position++
			return out.String(), nil
		case '\\':
			next := l.peek(1)
			if replacement, known := map[byte]string{
				'n': "\n", 't': "\t", 'r': "\r", '\\': "\\", '\'': "'", '"': "\"", '?': "?", 'a': "\a", 'b': "\b",
				'e': "\x1b", 'E': "\x1b", 'f': "\f", 'v': "\v",
			}[next]; known {
				out.WriteString(replacement)
				l.position += 2
				continue
			}
			// \xHH, \uHHHH, \UHHHHHHHH and \NNN (octal) take up to so many digits.
			base, limit, skip := 16, 0, 2
			switch {
			case next == 'x':
				limit = 2
			case next == 'u':
				limit = 4
			case next == 'U':
				limit = 8
			case next >= '0' && next <= '7':
				base, limit, skip = 8, 3, 1
			default:
				return "", l.errorf("unsupported escape \\%c in $'...'", next)
			}
			digits := l.position + skip
			end := digits
			for end < len(l.source) && end-digits < limit && isDigit(l.source[end], base) {
				end++
			}
			value, err := strconv.ParseUint(l.source[digits:end], base, 32)
			if err != nil {
				return "", l.errorf("bad escape in $'...': %s", l.source[l.position:end])
			}
			if next == 'u' || next == 'U' {
				out.WriteRune(rune(value))
			} else {
				out.WriteByte(byte(value))
			}
			l.position = end
		default:
			if char == '\n' {
				l.line++
			}
			out.WriteByte(char)
			l.position++
		}
	}
	return "", l.errorf("unterminated $'...'")
}

func isDigit(char byte, base int) bool {
	value, err := strconv.ParseUint(string(char), base, 8)
	return err == nil && value < uint64(base)
}

// balanced reads from an opening bracket to its match, past nested quotes
// and brackets, and returns the text with both brackets.
func (l *shellLexer) balanced(open, closing byte) (string, error) {
	start := l.position
	depth := 0
	for l.position < len(l.source) {
		char := l.source[l.position]
		switch {
		case char == '\\':
			if l.peek(1) == '\n' {
				l.line++
			}
			l.position += 2
			continue
		case char == '\'' && open == '(':
			if _, err := l.singleQuoted(); err != nil {
				return "", err
			}
			continue
		case char == '"':
			saved := l.current
			l.current = &shellWord{}
			err := l.doubleQuoted()
			l.current = saved
			if err != nil {
				return "", err
			}
			continue
		case char == '\n':
			l.line++
			l.position++
			if err := l.skipHeredocs(); err != nil {
				return "", err
			}
			continue
		case char == '#' && open == '(' && l.position > start && strings.IndexByte(" \t\n", l.source[l.position-1]) >= 0:
			for l.position < len(l.source) && l.source[l.position] != '\n' {
				l.position++
			}
			continue
		case char == '<' && open == '(' && l.peek(1) == '<' && l.peek(2) != '<':
			if err := l.nestedHeredoc(); err != nil {
				return "", err
			}
			continue
		case char == open:
			depth++
		case char == closing:
			depth--
			if depth == 0 {
				l.position++
				return l.source[start:l.position], nil
			}
		}
		l.position++
	}
	return "", l.errorf("unterminated %c", open)
}

// redirect reads a redirection operator and its target word.
func (l *shellLexer) redirect() error {
	l.flush()
	operators := []string{"<<<", "<<-", "&>>", "<<", "<&", "<>", ">>", ">&", ">|", "&>", "<", ">"}
	operator := ""
	for _, candidate := range operators {
		if strings.HasPrefix(l.source[l.position:], candidate) {
			operator = candidate
			break
		}
	}
	line := l.line
	l.position += len(operator)
	for l.position < len(l.source) && (l.source[l.position] == ' ' || l.source[l.position] == '\t') {
		l.position++
	}
	if err := l.oneWord(); err != nil {
		return err
	}
	if len(l.tokens) == 0 || l.tokens[len(l.tokens)-1].kind != tokenWord {
		return l.errorf("redirection %s has no target", operator)
	}
	target := l.tokens[len(l.tokens)-1].word
	l.tokens = l.tokens[:len(l.tokens)-1]
	if operator == "<<" || operator == "<<-" {
		delimiter := ""
		for _, part := range target.parts {
			delimiter += part.text
		}
		l.heredocs = append(l.heredocs, heredoc{delimiter: delimiter, stripTabs: operator == "<<-"})
	}
	l.tokens = append(l.tokens, shellToken{kind: tokenRedirect, text: operator, word: target, line: line})
	return nil
}

// nestedHeredoc records a here-document inside $(...), whose body the next
// newline skips.
func (l *shellLexer) nestedHeredoc() error {
	l.position += 2
	stripTabs := l.peek(0) == '-'
	if stripTabs {
		l.position++
	}
	for l.position < len(l.source) && (l.source[l.position] == ' ' || l.source[l.position] == '\t') {
		l.position++
	}
	start := l.position
	for l.position < len(l.source) && strings.IndexByte(" \t\n;&|()<>", l.source[l.position]) < 0 {
		l.position++
	}
	delimiter := strings.NewReplacer("'", "", "\"", "", "\\", "").Replace(l.source[start:l.position])
	if delimiter == "" {
		return l.errorf("here-document without a delimiter")
	}
	l.heredocs = append(l.heredocs, heredoc{delimiter: delimiter, stripTabs: stripTabs})
	return nil
}

// skipHeredocs drops the bodies of here-documents that started on the line
// that just ended.
func (l *shellLexer) skipHeredocs() error {
	for len(l.heredocs) > 0 {
		document := l.heredocs[0]
		l.heredocs = l.heredocs[1:]
		for {
			if l.position >= len(l.source) {
				return l.errorf("unterminated here-document %s", document.delimiter)
			}
			end := strings.IndexByte(l.source[l.position:], '\n')
			if end < 0 {
				end = len(l.source) - l.position
			}
			text := l.source[l.position : l.position+end]
			l.position += end
			if l.position < len(l.source) {
				l.position++
			}
			l.line++
			if document.stripTabs {
				text = strings.TrimLeft(text, "\t")
			}
			if text == document.delimiter {
				break
			}
		}
	}
	return nil
}

// Shell syntax tree.

type shellNode interface{ firstLine() int }

// simpleCommand is a command with words and redirections. text is its source
// with continuations joined and whitespace collapsed.
type simpleCommand struct {
	words     []shellWord
	redirects []shellToken
	line      int
}

type listNode struct {
	items []shellNode
	line  int
}

// andOrNode is a && b || c: rest runs only on a condition.
type andOrNode struct {
	first shellNode
	rest  []shellNode
	line  int
}

type pipelineNode struct {
	commands []shellNode
	line     int
}

type forNode struct {
	variable string
	words    []shellWord
	header   string
	body     *listNode
	line     int
}

type whileNode struct {
	condition *listNode
	body      *listNode
	line      int
}

type ifNode struct {
	conditions []*listNode
	bodies     []*listNode
	elseBody   *listNode
	line       int
}

type caseNode struct {
	arms []*listNode
	line int
}

type groupNode struct {
	body     *listNode
	subshell bool
	line     int
}

type functionNode struct {
	name string
	body shellNode
	line int
}

func (n *simpleCommand) firstLine() int { return n.line }
func (n *listNode) firstLine() int      { return n.line }
func (n *andOrNode) firstLine() int     { return n.line }
func (n *pipelineNode) firstLine() int  { return n.line }
func (n *forNode) firstLine() int       { return n.line }
func (n *whileNode) firstLine() int     { return n.line }
func (n *ifNode) firstLine() int        { return n.line }
func (n *caseNode) firstLine() int      { return n.line }
func (n *groupNode) firstLine() int     { return n.line }
func (n *functionNode) firstLine() int  { return n.line }

// text joins the raw words of a command into one normalized line.
func (n *simpleCommand) text() string {
	raw := make([]string, 0, len(n.words))
	for _, word := range n.words {
		raw = append(raw, word.raw)
	}
	return normalizeSpace(strings.ReplaceAll(strings.Join(raw, " "), "\\\n", " "))
}

type shellParser struct {
	tokens   []shellToken
	position int
}

// parseShell parses a Bash source into its top-level command list.
func parseShell(source string) (*listNode, error) {
	tokens, err := lexShell(source)
	if err != nil {
		return nil, err
	}
	parser := &shellParser{tokens: tokens}
	list, err := parser.list(nil)
	if err != nil {
		return nil, err
	}
	if parser.position < len(parser.tokens) {
		return nil, parser.errorf("unexpected %s", parser.describe())
	}
	return list, nil
}

func (p *shellParser) errorf(format string, args ...any) error {
	line := 0
	if p.position < len(p.tokens) {
		line = p.tokens[p.position].line
	} else if len(p.tokens) > 0 {
		line = p.tokens[len(p.tokens)-1].line
	}
	return fmt.Errorf("line %d: %s", line, fmt.Sprintf(format, args...))
}

func (p *shellParser) describe() string {
	if p.position >= len(p.tokens) {
		return "end of file"
	}
	token := p.tokens[p.position]
	if token.kind == tokenWord {
		return fmt.Sprintf("word %q", token.word.raw)
	}
	return fmt.Sprintf("%q", token.text)
}

func (p *shellParser) operator(texts ...string) bool {
	if p.position >= len(p.tokens) || p.tokens[p.position].kind != tokenOperator {
		return false
	}
	for _, text := range texts {
		if p.tokens[p.position].text == text {
			return true
		}
	}
	return false
}

// reserved reports a reserved word at the current token.
func (p *shellParser) reserved(words ...string) bool {
	if p.position >= len(p.tokens) || p.tokens[p.position].kind != tokenWord {
		return false
	}
	text, ok := p.tokens[p.position].word.unquotedLiteral()
	if !ok {
		return false
	}
	for _, word := range words {
		if text == word {
			return true
		}
	}
	return false
}

func (p *shellParser) skipNewlines() {
	for p.operator("\n") {
		p.position++
	}
}

func (p *shellParser) expectReserved(word string) error {
	p.skipNewlines()
	if !p.reserved(word) {
		return p.errorf("expected %q, found %s", word, p.describe())
	}
	p.position++
	return nil
}

// list parses commands until a terminator reserved word or operator.
func (p *shellParser) list(terminators []string) (*listNode, error) {
	list := &listNode{}
	if p.position < len(p.tokens) {
		list.line = p.tokens[p.position].line
	}
	for {
		for p.operator("\n", ";", "&") {
			p.position++
		}
		if p.position >= len(p.tokens) || p.operator(")", ";;", ";&", ";;&") || p.reserved(terminators...) {
			return list, nil
		}
		item, err := p.andOr()
		if err != nil {
			return nil, err
		}
		list.items = append(list.items, item)
	}
}

func (p *shellParser) andOr() (shellNode, error) {
	first, err := p.pipeline()
	if err != nil {
		return nil, err
	}
	node := &andOrNode{first: first, line: first.firstLine()}
	for p.operator("&&", "||") {
		p.position++
		p.skipNewlines()
		next, err := p.pipeline()
		if err != nil {
			return nil, err
		}
		node.rest = append(node.rest, next)
	}
	if len(node.rest) == 0 {
		return first, nil
	}
	return node, nil
}

func (p *shellParser) pipeline() (shellNode, error) {
	if p.reserved("!") {
		p.position++
	}
	first, err := p.command()
	if err != nil {
		return nil, err
	}
	node := &pipelineNode{commands: []shellNode{first}, line: first.firstLine()}
	for p.operator("|", "|&") {
		p.position++
		p.skipNewlines()
		next, err := p.command()
		if err != nil {
			return nil, err
		}
		node.commands = append(node.commands, next)
	}
	if len(node.commands) == 1 {
		return first, nil
	}
	return node, nil
}

func (p *shellParser) command() (shellNode, error) {
	if p.position >= len(p.tokens) {
		return nil, p.errorf("expected a command, found end of file")
	}
	line := p.tokens[p.position].line
	var node shellNode
	var err error
	switch {
	case p.reserved("for"):
		node, err = p.forLoop()
	case p.reserved("while", "until"):
		node, err = p.whileLoop()
	case p.reserved("if"):
		node, err = p.ifStatement()
	case p.reserved("case"):
		node, err = p.caseStatement()
	case p.reserved("{"):
		p.position++
		var body *listNode
		body, err = p.list([]string{"}"})
		if err == nil {
			err = p.expectReserved("}")
		}
		node = &groupNode{body: body, line: line}
	case p.operator("("):
		p.position++
		var body *listNode
		body, err = p.list(nil)
		if err == nil && !p.operator(")") {
			err = p.errorf("expected \")\", found %s", p.describe())
		}
		p.position++
		node = &groupNode{body: body, subshell: true, line: line}
	case p.reserved("function"):
		p.position++
		node, err = p.functionBody(line)
	case p.isFunctionDefinition():
		node, err = p.functionBody(line)
	default:
		return p.simple()
	}
	if err != nil {
		return nil, err
	}
	// Redirections after a compound command do not change its structure.
	for p.position < len(p.tokens) && p.tokens[p.position].kind == tokenRedirect {
		p.position++
	}
	return node, nil
}

func (p *shellParser) isFunctionDefinition() bool {
	if p.position+2 >= len(p.tokens) || p.tokens[p.position].kind != tokenWord {
		return false
	}
	name, ok := p.tokens[p.position].word.unquotedLiteral()
	next, after := p.tokens[p.position+1], p.tokens[p.position+2]
	return ok && isFunctionName(name) && next.kind == tokenOperator && next.text == "(" &&
		after.kind == tokenOperator && after.text == ")"
}

func isFunctionName(name string) bool {
	return name != "" && strings.Trim(name, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-:.") == ""
}

func (p *shellParser) functionBody(line int) (shellNode, error) {
	name, _ := p.tokens[p.position].word.unquotedLiteral()
	p.position++
	if p.operator("(") {
		p.position += 2
	}
	p.skipNewlines()
	body, err := p.command()
	if err != nil {
		return nil, err
	}
	return &functionNode{name: name, body: body, line: line}, nil
}

func (p *shellParser) forLoop() (shellNode, error) {
	start := p.position
	line := p.tokens[p.position].line
	p.position++
	if p.position >= len(p.tokens) || p.tokens[p.position].kind != tokenWord {
		return nil, p.errorf("expected a loop variable, found %s", p.describe())
	}
	variable, ok := p.tokens[p.position].word.unquotedLiteral()
	if !ok || !isName(variable) {
		return nil, p.errorf("unsupported for loop: %s", p.describe())
	}
	p.position++
	node := &forNode{variable: variable, line: line}
	p.skipNewlines()
	if p.reserved("in") {
		p.position++
		for p.position < len(p.tokens) && p.tokens[p.position].kind == tokenWord {
			node.words = append(node.words, p.tokens[p.position].word)
			p.position++
		}
	} else {
		// for name; do ... loops over the positional parameters.
		node.words = []shellWord{{parts: []wordPart{{kind: partParam, text: "@", quoted: true}}, raw: `"$@"`, line: line}}
	}
	header := make([]string, 0, p.position-start)
	for _, token := range p.tokens[start:p.position] {
		header = append(header, token.word.raw)
	}
	node.header = normalizeSpace(strings.Join(header, " "))
	if !p.operator(";", "\n") {
		return nil, p.errorf("expected \";\" or a newline after the for loop words, found %s", p.describe())
	}
	p.position++
	if err := p.expectReserved("do"); err != nil {
		return nil, err
	}
	body, err := p.list([]string{"done"})
	if err != nil {
		return nil, err
	}
	node.body = body
	return node, p.expectReserved("done")
}

func (p *shellParser) whileLoop() (shellNode, error) {
	line := p.tokens[p.position].line
	p.position++
	condition, err := p.list([]string{"do"})
	if err != nil {
		return nil, err
	}
	if err := p.expectReserved("do"); err != nil {
		return nil, err
	}
	body, err := p.list([]string{"done"})
	if err != nil {
		return nil, err
	}
	return &whileNode{condition: condition, body: body, line: line}, p.expectReserved("done")
}

func (p *shellParser) ifStatement() (shellNode, error) {
	node := &ifNode{line: p.tokens[p.position].line}
	p.position++
	for {
		condition, err := p.list([]string{"then"})
		if err != nil {
			return nil, err
		}
		if err := p.expectReserved("then"); err != nil {
			return nil, err
		}
		body, err := p.list([]string{"elif", "else", "fi"})
		if err != nil {
			return nil, err
		}
		node.conditions = append(node.conditions, condition)
		node.bodies = append(node.bodies, body)
		p.skipNewlines()
		switch {
		case p.reserved("elif"):
			p.position++
			continue
		case p.reserved("else"):
			p.position++
			elseBody, err := p.list([]string{"fi"})
			if err != nil {
				return nil, err
			}
			node.elseBody = elseBody
		}
		return node, p.expectReserved("fi")
	}
}

func (p *shellParser) caseStatement() (shellNode, error) {
	node := &caseNode{line: p.tokens[p.position].line}
	p.position++
	if p.position >= len(p.tokens) || p.tokens[p.position].kind != tokenWord {
		return nil, p.errorf("expected a case word, found %s", p.describe())
	}
	p.position++
	if err := p.expectReserved("in"); err != nil {
		return nil, err
	}
	for {
		p.skipNewlines()
		if p.reserved("esac") {
			p.position++
			return node, nil
		}
		if p.operator("(") {
			p.position++
		}
		// Patterns: words separated by |, ended by ).
		for {
			if p.position >= len(p.tokens) || p.tokens[p.position].kind != tokenWord {
				return nil, p.errorf("expected a case pattern, found %s", p.describe())
			}
			p.position++
			if p.operator("|") {
				p.position++
				continue
			}
			break
		}
		if !p.operator(")") {
			return nil, p.errorf("expected \")\" after a case pattern, found %s", p.describe())
		}
		p.position++
		arm, err := p.list([]string{"esac"})
		if err != nil {
			return nil, err
		}
		node.arms = append(node.arms, arm)
		if p.operator(";;", ";&", ";;&") {
			p.position++
		}
	}
}

// simple parses words and redirections. A command that starts with [[ keeps
// every token up to ]], whose operators are test operators.
func (p *shellParser) simple() (shellNode, error) {
	node := &simpleCommand{line: p.tokens[p.position].line}
	if p.reserved("[[") {
		for p.position < len(p.tokens) {
			token := p.tokens[p.position]
			p.position++
			if token.kind == tokenWord {
				node.words = append(node.words, token.word)
				if text, ok := token.word.unquotedLiteral(); ok && text == "]]" {
					return node, nil
				}
			}
		}
		return nil, p.errorf("unterminated [[")
	}
	for p.position < len(p.tokens) {
		token := p.tokens[p.position]
		switch token.kind {
		case tokenWord:
			node.words = append(node.words, token.word)
		case tokenRedirect:
			node.redirects = append(node.redirects, token)
		default:
			if len(node.words) == 0 && len(node.redirects) == 0 {
				return nil, p.errorf("unexpected %s", p.describe())
			}
			return node, nil
		}
		p.position++
	}
	return node, nil
}
