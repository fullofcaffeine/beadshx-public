package main

import (
	"fmt"
	"regexp"
	"sort"
	"strings"
)

// gitTraceLine is one line that GIT_TRACE writes: the wall-clock time with
// microseconds, git's own source file and line, padding, then "trace: " and
// the message, such as "built-in: git rev-parse HEAD".
var gitTraceLine = regexp.MustCompile(`^\d{2}:\d{2}:\d{2}\.\d{6} [^ ]+:\d+ +trace: (.+)$`)

// applyGitTraceProcesses rewrites a GIT_TRACE log as the number of times that
// each message occurs: one line "N <message>" for each distinct message,
// sorted by message. Only the time, the source location and the order of the
// lines go; each message stays as git wrote it. An empty log stays empty. A
// line in another form is refused.
func applyGitTraceProcesses(input []byte, _ Options) ([]byte, error) {
	counts := make(map[string]int)
	for index, line := range splitLines(input) {
		if !strings.HasSuffix(line, "\n") {
			return nil, rejectf("line %d of the GIT_TRACE log does not end with a line feed", index+1)
		}
		match := gitTraceLine.FindStringSubmatch(lineContent(line))
		if match == nil {
			return nil, rejectf("line %d is not a GIT_TRACE line: %q", index+1, lineContent(line))
		}
		counts[match[1]]++
	}
	messages := make([]string, 0, len(counts))
	for message := range counts {
		messages = append(messages, message)
	}
	sort.Strings(messages)
	var output strings.Builder
	for _, message := range messages {
		fmt.Fprintf(&output, "%d %s\n", counts[message], message)
	}
	return []byte(output.String()), nil
}
