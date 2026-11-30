package timeparsingoracle_test

import (
	"bufio"
	"fmt"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/steveyegge/beads/internal/timeparsing"
)

// readLines returns the lines of a corpus file without their line feeds.
func readLines(t *testing.T, path string) []string {
	t.Helper()
	data, err := os.ReadFile(path) // #nosec G304 -- fixed corpus files of this package.
	if err != nil {
		t.Fatal(err)
	}
	text := strings.TrimSuffix(string(data), "\n")
	return strings.Split(text, "\n")
}

// observe prints one outcome as the Haxe contract prints it: the time in RFC
// 3339 with nanoseconds and its location name, or the error text.
func observe(value time.Time, err error) string {
	if err != nil {
		return "err\t" + err.Error()
	}
	return "ok\t" + value.Format(time.RFC3339Nano) + "\t" + value.Location().String()
}

// TestPinnedTimeParsingObserver writes upstream Beads v1.2.1's time parsing
// outcomes for every pair of a fixed now and a corpus case. A case is a
// function name, a tab and a Go-quoted input. The contract runner sets TZ, so
// a now whose offset is the local zone's parses as Local.
func TestPinnedTimeParsingObserver(t *testing.T) {
	path := os.Getenv("BEADSHX_TIME_OBSERVATIONS")
	if path == "" {
		t.Skip("set BEADSHX_TIME_OBSERVATIONS to capture the pinned time parsing outcomes")
	}
	cases := readLines(t, "cases.txt")
	nows := readLines(t, "nows.txt")
	file, err := os.Create(path) // #nosec G304 -- the runner names a fresh file in its disposable fixture.
	if err != nil {
		t.Fatal(err)
	}
	writer := bufio.NewWriter(file)
	written := 0
	for index, text := range nows {
		now, err := time.Parse(time.RFC3339Nano, text)
		if err != nil {
			t.Fatalf("now %q: %v", text, err)
		}
		for _, line := range cases {
			function, quoted, found := strings.Cut(line, "\t")
			if !found {
				t.Fatalf("case without a tab: %q", line)
			}
			input, err := strconv.Unquote(quoted)
			if err != nil {
				t.Fatalf("case %q: %v", line, err)
			}
			var outcome string
			switch function {
			case "compact":
				outcome = observe(timeparsing.ParseCompactDuration(input, now))
			case "relative":
				outcome = observe(timeparsing.ParseRelativeTime(input, now))
			default:
				t.Fatalf("unknown function %q", function)
			}
			if _, err := fmt.Fprintf(writer, "%d\t%s\t%s\t%s\n", index, function, quoted, outcome); err != nil {
				t.Fatal(err)
			}
			written++
		}
	}
	if err := writer.Flush(); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	if written != len(nows)*len(cases) || len(nows) < 5 || len(cases) < 150 {
		t.Fatalf("wrote %d outcomes for %d nows and %d cases", written, len(nows), len(cases))
	}
}
