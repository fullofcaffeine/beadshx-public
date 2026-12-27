// Command write-roundtrip runs BeadsHX M09 differential write-parity,
// bidirectional cross-binary write round trips (candidate->oracle and
// oracle->candidate), strict failed-write / stale-CAS / duplicate / rollback
// probes, and M09-11 concurrency, export/import, and backup/restore drills over
// disposable embedded Dolt workspaces (BHX-M09-10 / BHX-M09-11 / ADR 0009).
package main

import (
	"context"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"
)

func main() {
	os.Exit(runCLI(context.Background(), os.Args[1:], os.Stdout, os.Stderr))
}

func runCLI(ctx context.Context, args []string, stdout, stderr io.Writer) int {
	fs := flag.NewFlagSet("write-roundtrip", flag.ContinueOnError)
	fs.SetOutput(stderr)

	var (
		oracleBin       = fs.String("oracle", "", "path to pinned upstream oracle binary (bd-upstream)")
		candidateBin    = fs.String("candidate", "", "path to candidate binary (bdhx)")
		logicalStateBin = fs.String("logical-state", "", "path to built scripts/beadshx/logical-state binary")
		guardScript     = fs.String("guard", "", "path to scripts/beadshx/assert-disposable-workspace.sh")
		scenariosSpec   = fs.String("scenarios", "all", "comma-separated scenario/drill names or 'all'")
		modesSpec       = fs.String("modes", "differential,roundtrip,fault-injection,qualification", "comma-separated modes: differential,roundtrip,fault-injection,qualification")
		workRoot        = fs.String("work-root", "", "optional disposable root directory (defaults to a fresh mktemp directory)")
		reportPath      = fs.String("report", "", "optional path to write structured JSON summary")
		expectFail      = fs.Bool("expect-fail", false, "require every selected mutating scenario to fail while refusal fault-injection still passes (M09 red-baseline proof)")
		keepWork        = fs.Bool("keep-work", false, "retain temporary disposable workspace on exit")
		listOnly        = fs.Bool("list", false, "list all declared M09 write scenarios, probes, and drills and exit")
	)

	if err := fs.Parse(args); err != nil {
		return 2
	}
	if *listOnly {
		for _, sc := range AllScenarios() {
			_, _ = fmt.Fprintf(stdout, "%-24s %-16s %s\n", sc.Name, sc.MilestoneTask, sc.Description)
		}
		for _, d := range DefaultQualificationDrills() {
			_, _ = fmt.Fprintf(stdout, "%-24s %-16s [drill:%s] %s\n", d.Name, d.MilestoneTask, d.Category, d.Description)
		}
		for _, p := range DefaultFaultProbes() {
			_, _ = fmt.Fprintf(stdout, "%-24s %-16s [probe:%s] %s\n", p.Name, p.MilestoneTask, p.Category, strings.Join(p.Args, " "))
		}
		return 0
	}

	scenarios, drills, err := SelectTargets(*scenariosSpec)
	if err != nil {
		_, _ = fmt.Fprintf(stderr, "write-roundtrip: %v\n", err)
		return 2
	}
	modes, err := parseModes(*modesSpec)
	if err != nil {
		_, _ = fmt.Fprintf(stderr, "write-roundtrip: %v\n", err)
		return 2
	}
	if *oracleBin == "" || *candidateBin == "" || *logicalStateBin == "" || *guardScript == "" {
		_, _ = fmt.Fprintln(stderr, "write-roundtrip: --oracle, --candidate, --logical-state, and --guard are required")
		return 2
	}

	summary, err := runHarness(ctx, Config{
		OracleBin:       *oracleBin,
		CandidateBin:    *candidateBin,
		LogicalStateBin: *logicalStateBin,
		GuardScript:     *guardScript,
		WorkRoot:        *workRoot,
		Scenarios:       scenarios,
		Drills:          drills,
		Modes:           modes,
		ExpectFail:      *expectFail,
		KeepWork:        *keepWork,
		ReportPath:      *reportPath,
	}, stdout)
	if err != nil {
		//nolint:gosec // G705: plain CLI stderr output, no browser context
		_, _ = fmt.Fprintf(stderr, "write-roundtrip: FAIL (%d/%d passed): %v\n", summary.Passed, summary.Total, err)
		return 1
	}
	//nolint:gosec // G705: plain CLI stdout output, no browser context
	_, _ = fmt.Fprintf(stdout, "write-roundtrip: PASS (%d/%d checks passed, expect-fail=%v)\n", summary.Passed, summary.Total, summary.ExpectFail)
	return 0
}

func parseModes(spec string) ([]Mode, error) {
	var modes []Mode
	seen := make(map[Mode]bool)
	for _, raw := range strings.Split(spec, ",") {
		m := Mode(strings.TrimSpace(raw))
		if m == "" {
			continue
		}
		switch m {
		case ModeDifferential, ModeRoundTrip, ModeFaultInjection, ModeQualification:
			if !seen[m] {
				seen[m] = true
				modes = append(modes, m)
			}
		default:
			return nil, fmt.Errorf("unknown mode %q (want differential, roundtrip, fault-injection, or qualification)", m)
		}
	}
	if len(modes) == 0 {
		return nil, fmt.Errorf("at least one mode is required")
	}
	return modes, nil
}
